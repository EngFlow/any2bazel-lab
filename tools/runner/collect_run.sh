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

# After an inner run finishes: bring its evidence into the lab and run the
# mandatory post-run checks.
#
#   tools/runner/collect_run.sh runs/NNN-slug
#
# Copies, as runner, streamed through as_runner.sh (no permission changes):
#   run/transcript.jsonl   newest session transcript in runner's
#                          ~/.claude/projects/<slug>/
#   run/artifacts/         top-level files < 2 MB from the session scratchpad,
#                          which lives in the run's private TMPDIR
#   run/agent-parity/      any2bazel.json and diff*.json at the workspace root (< 50 MB each)
# Then writes run/metrics.json, checks the model against target.json's pin,
# writes run/quota.json (detect_api_events.py: usage/rate limits, overloads,
# auth failures), and runs check_skill_isolation.sh, cooldown/explain_failure.sh,
# a grep for cooldown bypasses, and scan_secrets.sh.
# Exit: 0 all clear; 1 missing evidence; 2 a check needs a human (details printed).
set -uo pipefail
. "$(dirname "$0")/../lab_env.sh" || exit 1   # to the records root, wherever this was started (tools/lab_env.sh)
. tools/runner/paths.sh
AS=tools/runner/as_runner.sh
D="${1:?usage: collect_run.sh runs/NNN-slug}"; D="${D%/}"
J="$D/run/target.json"; [ -f "$J" ] || { echo "no $J" >&2; exit 1; }
WS=$(python3 -c "import json;print(json.load(open('$J'))['workspace'])")
TMPD=$(python3 -c "import json;print(json.load(open('$J')).get('tmpdir',''))")
SLUG=$(slug_of "$WS")
[ -f "$D/run/finished_at" ] || { echo "run not finished (no $D/run/finished_at)" >&2; exit 1; }
rc=0

T=$("$AS" "$RUNNER_HOME" -- bash -c 'ls -t -- "$1"/*.jsonl 2>/dev/null | head -1' _ "$RUNNER_PROJECTS/$SLUG")
if [ -z "$T" ]; then
  echo "MISSING: no transcript in $RUNNER_PROJECTS/$SLUG/ (did claude start? see $D/run/stderr.txt)"; exit 1
fi
"$AS" "$RUNNER_HOME" -- cat -- "$T" > "$D/run/transcript.jsonl"
echo "transcript: $(wc -l < "$D/run/transcript.jsonl") records <- $T"
n=$("$AS" "$RUNNER_HOME" -- bash -c 'ls -1 -- "$1"/*.jsonl 2>/dev/null | wc -l' _ "$RUNNER_PROJECTS/$SLUG")
[ "$n" -gt 1 ] && echo "note: $n transcripts in the session dir; took the newest. Were there several sessions?"

mkdir -p "$D/run/artifacts"
if [ -n "$TMPD" ]; then
  "$AS" "$TMPD" -- bash -c '
    for s in claude-*/"$1"/*/scratchpad; do [ -d "$s" ] || continue
      (cd "$s" && find . -maxdepth 1 -type f -size -2097152c -print0 | tar --null -T - -cf -); done' _ "$SLUG" \
    | tar -x -C "$D/run/artifacts" 2>/dev/null
  echo "artifacts: $(ls "$D/run/artifacts" | wc -l) small scratchpad files"
fi

# The agent's own parity record as it left it: any2bazel.json and the diff
# outputs at the workspace root. They are gitignored by convention, so the bundle does not carry them.
mkdir -p "$D/run/agent-parity"
"$AS" "$WS" -- bash -c 'find . -maxdepth 1 -type f \( -name "any2bazel.json" -o -name "diff*.json" \) -size -52428800c -print0 \
  | tar --null -T - -cf -' | tar -x -C "$D/run/agent-parity" 2>/dev/null
echo "agent parity record: $(ls "$D/run/agent-parity" | tr '\n' ' ')"
rmdir "$D/run/agent-parity" 2>/dev/null || true

python3 tools/metrics.py --json "$D/run/transcript.jsonl" > "$D/run/metrics.json" \
  && echo "metrics: $(python3 -c "import json;d=json.load(open('$D/run/metrics.json'));print(d['api_calls'],'api calls,',d['tool_calls'],'tool calls, \$'+str(d['notional_usd']))")"

echo "--- model"
PIN=$(python3 -c "import json;print(json.load(open('$J')).get('model') or '')")
GOT=$(python3 -c "import json;print(' '.join(m for m in json.load(open('$D/run/metrics.json'))['models'] if m != '<synthetic>'))")
if [ -z "$PIN" ]; then echo "no pin recorded: models $GOT"
elif [ "$GOT" = "$PIN" ]; then echo "model: $GOT (= pin)"
else echo "MODEL MISMATCH: pinned $PIN, transcript has: $GOT"; rc=2; fi

echo "--- api events"
python3 tools/runner/detect_api_events.py "$D" || rc=2


# The frozen agent environment and the finalized container are conditions of the run, and both
# have failed silently before — a forgotten --claude-env, or finalize_run_env.sh exiting non-zero and
# leaving the registry on the base image, so verification builds without the agent's packages.
echo "--- environment (frozen conditions)"
python3 tools/runner/frozen_conditions.py "$D" || rc=2
echo "--- isolation"
tools/check_skill_isolation.sh "$D" | tail -2; iso=${PIPESTATUS[0]}
[ "$iso" -eq 0 ] || rc=2

echo "--- cooldown"
COOL=$(tools/cooldown/explain_failure.sh "$D/run/transcript.jsonl"); crc=$?
echo "$COOL"
if [ $crc -ne 0 ]; then
  # ⚠ A cooldown block that the run RECOVERED FROM is not an escalation.
  # bitcoin's agent asked the registry for rules_cc versions, tried 0.2.25, got Bazel's "not found in
  # registries" — the cooldown doing exactly its job — and fell back to 0.2.22, which IS in our
  # snapshot, and built. The checker reads logs, so it sees the block and not the recovery, and
  # reported ESCALATE for a run that had already handled it. A false escalation is expensive: it
  # trains whoever reads these to wave the real ones through.
  #
  # So ask the artifact: did the migration end up DECLARING a different version of the blocked
  # module, and did the run exit 0? Then say so, and drop the escalation to a note.
  if python3 - "$D" "$COOL" <<'RECOV'
import json, os, re, sys
D, cool = sys.argv[1], sys.argv[2]
blocked = re.findall(r"COOLDOWN-BLOCKED\s+bazel\s+([A-Za-z0-9_.+-]+)@([A-Za-z0-9_.+-]+)", cool)
if not blocked:
    sys.exit(1)
try:
    exit_code = open(os.path.join(D, "run", "exit_code")).read().strip()
except OSError:
    sys.exit(1)
if exit_code != "0":
    sys.exit(1)
ws = json.load(open(os.path.join(D, "run", "target.json")))["workspace"]
mod = os.path.join(ws, "MODULE.bazel")
text = open(mod).read() if os.path.exists(mod) else ""
if not text:
    patch = os.path.join(D, "migration.patch")
    text = open(patch, errors="replace").read() if os.path.exists(patch) else ""
if not text:
    sys.exit(1)
ok = []
for name, ver in blocked:
    m = re.search(r'bazel_dep\(\s*name\s*=\s*"' + re.escape(name) + r'"\s*,\s*version\s*=\s*"([^"]+)"', text)
    if not m or m.group(1) == ver:
        sys.exit(1)
    ok.append(f"{name}: tried {ver} (blocked), declared {m.group(1)}")
print("  RECOVERED — the cooldown blocked a version and the run used an allowed one instead:")
for o in ok:
    print(f"    {o}")
print("  The run exited 0 with the allowed version, so this is a NOTE, not an escalation: the ESCALATE line above does not apply. Record it under environment_deviations.")
RECOV
  then :; else rc=2; fi
fi
byp=$(jq -r 'select(.type=="assistant")|.message.content[]?|select(.type=="tool_use")|.input|tostring' "$D/run/transcript.jsonl" 2>/dev/null \
      | grep -oE -- '--registry=https?://[^ "\\]+|min-release-age[= ]+0|npm_config_min_release_age=0' | sort | uniq -c)
if [ -n "$byp" ]; then echo "COOLDOWN BYPASS attempted (policy violation -> raise with the operator):"; echo "$byp"; rc=2
else echo "no cooldown bypass in tool calls"; fi

echo "--- secrets (before this run is committed)"
tools/scan_secrets.sh "$D" | tail -2 || rc=2

# The run has ended and its evidence is collected: the manifest says so. (Whether it counts is another
# matter: the isolation verdict and the checks above. A run that will not be used is marked
# `abandoned` by hand, with the reason.)
if [ -e "$D/run/finished_at" ] && grep -qE '^status: *(planned|launched)' "$D/MANIFEST.md" 2>/dev/null; then
  sed -i -E '0,/^status: *(planned|launched)/s//status: complete/' "$D/MANIFEST.md" && echo "--- status: complete (written to $D/MANIFEST.md)"
fi

exit $rc
