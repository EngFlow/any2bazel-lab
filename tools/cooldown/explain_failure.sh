#!/usr/bin/env bash
# Copyright 2026 EngFlow Inc.
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

# Did our supply-chain cooldown cause this failure, or is the thing really missing?
#
#   tools/cooldown/explain_failure.sh <log-or-transcript>...
#
# WHY THIS EXISTS. The cooldown's errors are indistinguishable from "does not
# exist" (verified 2026-09-13):
#   npm:   "No matching version found for vite@8.3.0 with a date before …"
#          is printed identically for vite@8.3.0 (published 3 days earlier) and
#          vite@99.0.0 (nonexistent), followed by npm's misleading "requesting a
#          package version that doesn't exist".
#   Bazel: "module bazel_bats@0.40.0 not found in registries" is printed
#          identically for 0.40.0 (published after the snapshot) and 99.0.0.
# So this tool decides from REGISTRY METADATA ONLY: publication dates and
# existence. It never downloads or builds the dependency. Re-running the build
# with the cooldown off to "see if that fixes it" would execute exactly the
# fresh code the cooldown exists to keep out, so that call is the human's.
#
# Verdicts, one line per distinct failure:
#   COOLDOWN-BLOCKED  exists publicly, newer than our cooldown allows -> ESCALATE to a human
#   NOT-COOLDOWN      does not exist publicly either -> a project or agent problem
#   UNDETERMINED      metadata unreachable -> treat as COOLDOWN-BLOCKED until checked
# Exit: 0 = nothing cooldown-related found; 4 = at least one COOLDOWN-BLOCKED or UNDETERMINED.
set -uo pipefail
[ $# -gt 0 ] || { echo "usage: explain_failure.sh <log-or-transcript>..." >&2; exit 2; }
# The snapshot the FAILING BUILD resolved against. Every agent, reference and verification build runs as
# runner, whose registry is /srv/a2b/bcr-snapshot; the owner's own (~/.bazelrc) is a different commit
# (8eb6b894 against 1dc802fa at one point), so reading it judged a runner's block against the wrong
# snapshot, as a review of these tools found. A2B_BCR_SNAPSHOT overrides, for a log the owner produced.
SNAP=${A2B_BCR_SNAPSHOT:-}
if [ -z "$SNAP" ]; then
  SNAP=$(sed -n 's#^common --registry=file://\(.*\)$#\1#p' /srv/a2b/runner-config/bazelrc 2>/dev/null | tail -1)
  [ -n "$SNAP" ] || SNAP=$(sed -n 's#^common --registry=file://\(.*\)$#\1#p' "$HOME/.bazelrc" 2>/dev/null | tail -1)
fi
now=$(date +%s)
esc=0; found=0

days_ago(){ echo $(( (now - $(date -d "$1" +%s)) / 86400 )); }

# npm: "No matching version found for <spec> with a date before" and
# "No versions available for <pkg>" (ENOVERSIONS, for ranges).
for spec in $(cat "$@" | grep -oE "No matching version found for [^ ]+ with a date before|No versions available for [^ \"\\\\]+" \
               | sed -E 's/^No matching version found for ([^ ]+) with.*/\1/; s/^No versions available for //' | sort -u); do
  found=1
  # Package name without the version: "@scope/pkg@1.2" -> "@scope/pkg", "pkg@1.2" -> "pkg".
  case "$spec" in @*) name="@$(echo "${spec#@}" | cut -d@ -f1)";; *) name=${spec%%@*};; esac
  # --min-release-age=0 / --before unset: metadata lookup only, nothing installed.
  # Output is a string (one match), a list (several), or an {"error": …} object.
  pub=$(npm view --min-release-age=0 --json "$spec" version 2>/dev/null | python3 -c '
import json, sys
try: d = json.load(sys.stdin)
except ValueError: sys.exit()
if isinstance(d, str): print(d)
elif isinstance(d, list) and d and all(isinstance(x, str) for x in d): print(d[-1])')
  if [ -n "$pub" ]; then
    when=$(npm view --min-release-age=0 --json "$name" time 2>/dev/null | python3 -c "import json,sys; print(json.load(sys.stdin).get('$pub',''))" 2>/dev/null)
    echo "COOLDOWN-BLOCKED  npm  $spec -> $pub published ${when:-?} ($( [ -n "$when" ] && days_ago "$when" || echo ?) days ago). ESCALATE: a human decides whether to allow it."
    esc=1
  elif npm view --min-release-age=0 --json "$name" name >/dev/null 2>&1; then
    echo "NOT-COOLDOWN      npm  $spec -> package exists, but no version matches that spec at all."
  elif curl -sf -o /dev/null --max-time 10 https://registry.npmjs.org/; then
    echo "NOT-COOLDOWN      npm  $spec -> no such package on the public registry."
  else
    echo "UNDETERMINED      npm  $spec -> registry unreachable; treat as cooldown-blocked until checked."; esc=1
  fi
done

# Bazel: "module <name>@<version> not found in registries"
for mv in $(cat "$@" | grep -oE "module [A-Za-z0-9_.+-]+@[A-Za-z0-9_.+-]+ not found in registries" | awk '{print $2}' | sort -u); do
  found=1; m=${mv%@*}; v=${mv##*@}
  in_snap=no; [ -n "$SNAP" ] && [ -f "$SNAP/modules/$m/$v/source.json" ] && in_snap=yes
  added=""
  if [ -n "$SNAP" ] && git -C "$SNAP" cat-file -e "origin/main:modules/$m/$v/source.json" 2>/dev/null; then
    added=$(git -C "$SNAP" log origin/main --format=%cI --diff-filter=A -1 -- "modules/$m/$v/source.json")
  elif curl -sf -o /dev/null --max-time 10 "https://bcr.bazel.build/modules/$m/$v/source.json"; then
    added="(public; date unknown: snapshot history too short)"
  fi
  if [ "$in_snap" = yes ]; then
    echo "NOT-COOLDOWN      bazel $mv -> present in the snapshot; the failure is something else (check other registries/flags)."
  elif [ -n "$added" ]; then
    case "$added" in \(*) ago="?";; *) ago=$(days_ago "$added");; esac
    echo "COOLDOWN-BLOCKED  bazel $mv -> in the public BCR since $added ($ago days ago), not in our snapshot. ESCALATE: a human decides."
    esc=1
  elif curl -sf -o /dev/null --max-time 10 https://bcr.bazel.build/; then
    echo "NOT-COOLDOWN      bazel $mv -> not in the public BCR either."
  else
    echo "UNDETERMINED      bazel $mv -> BCR unreachable; treat as cooldown-blocked until checked."; esc=1
  fi
done

[ $found -eq 0 ] && echo "no cooldown-shaped failures found (npm notarget/ENOVERSIONS, bazel 'not found in registries')"
[ $esc -eq 1 ] && exit 4 || exit 0
