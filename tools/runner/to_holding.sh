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

# Move a finished run's runner-side state out of the runner's reach, into the
# owner's holding area. Do this after verification and bundling, and before
# any later run on the same target (check_containment.sh refuses otherwise).
#
#   tools/runner/to_holding.sh [--force-unmeasured] runs/NNN-slug
#
# Moves, to ~/.local/share/lab-holding/NNN/:
#   workspace/<repo>   /home/runner/w/NNN/<repo>
#   tmp/               /home/runner/t/NNN  (private TMPDIR: scratchpad, reference build),
#                      EXCEPT tmp/cache: the run's cold cache (Bazel output base,
#                      repository cache, downloads) is measured, recorded in
#                      target.json, and deleted, not kept
#   claude-project/    /home/runner/.claude/projects/<slug>
#   workspace-siblings/  anything else the agent created in /home/runner/w/NNN beside
#                      the repo (one run: its CMake reference builds in _a2b/; another:
#                      models and a diff written to ..). ⚠ Before this, the final rmdir
#                      failed on them and left the run half-moved.
# First it stops the workspace's Bazel server and expunges its output base (as
# runner), which frees disk; outputs are reproducible from the bundle.
#
# Copy-then-delete: streamed as runner through as_runner.sh, extracted as the
# owner (so holding is owner-owned and deletable later), counted, and only then
# deleted as runner. Paths are validated against the expected shapes first.
set -euo pipefail

# Some of what judging measures needs the live workspace: `configuration_kept` (judge/measures.json)
# cannot be taken once the run is in holding. An early pilot lost exactly
# that on both of its runs. So a run that has been judged is refused unless that measure was taken.
# A run that was launched and never judged is refused too, unless tools/runner/park_run.sh has taken
# what needs the live tree (judge/parked.json): moved here without that, it could never be judged,
# because only a parked run can be restored. A run that never started, or that its manifest calls
# abandoned, has nothing to judge and goes through.
check_measures(){
  local d=$1 mf
  if [ ! -f "$d/judge/verify.json" ]; then
    [ -f "$d/judge/parked.json" ] && return 0          # parked: captured, to be judged from holding
    [ -e "$d/run/started_at" ] || return 0             # never launched
    grep -qE '^status: *abandoned' "$d/MANIFEST.md" 2>/dev/null && return 0
    echo "REFUSING: $d ran and has not been judged (no judge/verify.json), and it was not parked." >&2
    echo "  Moved to holding like this it could never be judged. Judge it first (tools/judge/verify_run.sh $d)," >&2
    echo "  or park it to judge later (tools/runner/park_run.sh $d). If it will never be judged, say so in its" >&2
    echo "  manifest (status: abandoned, with the reason) and run this again." >&2
    return 1
  fi
  local miss=""
  mf=$(judge_file "$d" measures.json)     # or the file a run measured under the first lab's name carries
  [ -f "$mf" ] || miss="$miss judge/measures.json"
  python3 -c "import json,sys; d=json.load(open(sys.argv[1])); sys.exit(0 if d['configuration_kept']['value'] is not None else 1)" "$mf" 2>/dev/null \
    || miss="$miss configuration_kept(non-null)"
  [ -n "$miss" ] && { echo "REFUSING: $d was judged but is missing:$miss" >&2
                      echo "  These need the live workspace. Run tools/judge/verify_run.sh first, or pass --force-unmeasured if the run is genuinely unjudgeable." >&2
                      return 1; }
  return 0
}
. "$(dirname "$0")/../lab_env.sh" || exit 1   # to the records root, wherever this was started (tools/lab_env.sh)
is_force_unmeasured "${1:-}" && { shift; check_measures(){ echo "WARNING: --force-unmeasured: moving without the live-workspace measures" >&2; return 0; }; }
. tools/runner/paths.sh
AS=tools/runner/as_runner.sh
D="${1:?usage: to_holding.sh [--force-unmeasured] runs/NNN-slug}"; D="${D%/}"
J="$D/run/target.json"; [ -f "$J" ] || { echo "no $J" >&2; exit 1; }
check_measures "$D" || exit 1
WS=$(python3 -c "import json;print(json.load(open('$J'))['workspace'])")
TMPD=$(python3 -c "import json;print(json.load(open('$J')).get('tmpdir',''))")
NNN=$(basename "$D" | cut -c1-3); REPO=$(basename "$WS"); SLUG=$(slug_of "$WS")

[[ "$WS" =~ ^$RUNNER_WS/[0-9]{3}/[^/]+$ ]] || { echo "REFUSING: unexpected workspace path $WS" >&2; exit 1; }
[[ "$TMPD" =~ ^$RUNNER_TMP/[0-9]{3}$ ]] || { echo "REFUSING: unexpected tmpdir $TMPD" >&2; exit 1; }
[ "$(basename "$(dirname "$WS")")" = "$NNN" ] || { echo "REFUSING: $WS is not run $NNN's" >&2; exit 1; }
[ -f "$D/run/started_at" ] && [ ! -f "$D/run/finished_at" ] && { echo "REFUSING: run $NNN is still in progress" >&2; exit 1; }
HF="$HOLDING/$NNN"; [ ! -e "$HF" ] || { echo "REFUSING: $HF already exists" >&2; exit 1; }
# Copy into $HF.partial and give it its final name only once every copy is counted. A review found that
# creating $HF first meant any later failure left it behind, every retry refused "already exists", and
# prune_holding.sh counted the empty directory as the newest run. A .partial is only ever copies (the
# originals are deleted after the rename), so a retry may clear it.
H="$HF.partial"
if [ -e "$H" ]; then echo "clearing an earlier attempt's $H (copies only; originals untouched)"; rm -rf "$H"; fi

# Measured BEFORE the expunge: the disk the run and its verification actually used.
CACHE_BYTES=""
if "$AS" "$TMPD" -- test -d cache 2>/dev/null; then
  CACHE_BYTES=$("$AS" "$TMPD" -- du -sb cache | cut -f1)
  echo "cache: $(numfmt --to=iec "$CACHE_BYTES") (recorded; deleted, not kept)"
fi

if "$AS" "$WS" -- test -e MODULE.bazel -o -e WORKSPACE -o -e WORKSPACE.bazel 2>/dev/null; then
  "$AS" "$WS" -- bash -c 'bazel shutdown >/dev/null 2>&1; bazel clean --expunge >/dev/null 2>&1' || true
  echo "bazel: server stopped, output base expunged"
fi

mkdir -p "$H/workspace" "$H/tmp" "$H/claude-project"
count(){ "$AS" "$1" -- find . -path ./cache -prune -o -print 2>/dev/null | wc -l; }

mapfile -t SIBS < <("$AS" "$RUNNER_WS/$NNN" -- find . -mindepth 1 -maxdepth 1 ! -name "$REPO" -printf '%f\n')
if [ ${#SIBS[@]} -gt 0 ]; then
  mkdir -p "$H/workspace-siblings"
  "$AS" "$RUNNER_WS/$NNN" -- tar -cf - -- "${SIBS[@]}" | tar -x -C "$H/workspace-siblings"
  [ "$("$AS" "$RUNNER_WS/$NNN" -- bash -c 'find "$@" | wc -l' _ "${SIBS[@]}")" -eq "$(cd "$H/workspace-siblings" && find "${SIBS[@]}" | wc -l)" ] \
    || { echo "workspace-siblings copy count mismatch; originals kept" >&2; exit 1; }
  echo "workspace siblings: ${SIBS[*]} (copied)"
fi
"$AS" "$RUNNER_WS/$NNN" -- tar -cf - -- "$REPO" | tar -x -C "$H/workspace"
[ "$(count "$WS")" -eq "$(cd "$H/workspace/$REPO" && find . | wc -l)" ] || { echo "workspace copy count mismatch; originals kept" >&2; exit 1; }
echo "workspace: copied $(du -sh "$H/workspace" | cut -f1)"

"$AS" "$TMPD" -- tar --exclude=./cache -cf - . | tar -x -C "$H/tmp"
[ "$(count "$TMPD")" -eq "$(cd "$H/tmp" && find . | wc -l)" ] || { echo "tmp copy count mismatch; originals kept" >&2; exit 1; }

if "$AS" "$RUNNER_HOME" -- test -d "$RUNNER_PROJECTS/$SLUG" 2>/dev/null; then
  "$AS" "$RUNNER_PROJECTS" -- tar -cf - -- "$SLUG" | tar -x -C "$H/claude-project"
  [ "$(count "$RUNNER_PROJECTS/$SLUG")" -eq "$(cd "$H/claude-project/$SLUG" && find . | wc -l)" ] \
    || { echo "claude-project copy count mismatch; originals kept" >&2; exit 1; }
fi

# All three copies verified: give holding its final name BEFORE deleting any original.
mv "$H" "$HF" || { echo "could not rename $H to $HF; originals kept" >&2; exit 1; }
H=$HF
# Delete the originals as runner, then the owner-created run directories.
"$AS" "$RUNNER_WS/$NNN" -- bash -c 'chmod -R u+w -- "$@" 2>/dev/null; rm -rf -- "$@"' _ "$REPO" ${SIBS[@]+"${SIBS[@]}"}
# Bazel output bases contain read-only directories: the run's cache, and any the
# agent made itself (one run put a second output base under its private /tmp,
# tmp/fresh_ob, and the delete stopped there with the copy already verified).
"$AS" "$TMPD" -- bash -c 'chmod -R u+rwX . 2>/dev/null; find . -mindepth 1 -delete'
# From the runner's home, by full path: the projects directory does not exist until the runner's claude has
# run once, and a run abandoned before its launch has no session there.
[ -z "$SLUG" ] || "$AS" "$RUNNER_HOME" -- rm -rf -- "$RUNNER_PROJECTS/$SLUG"
rmdir "$RUNNER_WS/$NNN" "$TMPD"

ln -sfn "$H/workspace/$REPO" "$D/target"
python3 - "$J" "$H" "$CACHE_BYTES" <<'EOF_PY'
import json, sys
p, h, cache = sys.argv[1:]; d = json.load(open(p))
d["moved_after_run"] = {"to": h + "/{workspace,workspace-siblings,tmp,claude-project}",
                        "why": "out of the runner's reach before later runs; see tools/runner/to_holding.sh"}
if cache:
    d["moved_after_run"]["cache_bytes_deleted"] = int(cache)
json.dump(d, open(p, "w"), indent=2)
EOF_PY
# The shared runner home (tools/runner/runner_home.sh): whatever this run, its reference or its judging
# wrote there outside its own xdg/ goes to holding with the run, and the list of it into the run's
# record, so the next run starts from the baseline. Not fatal here: containment refuses the next launch
# while the home still differs, which is where it has to hold.
# Its output is shown as it comes: a run can leave gigabytes there (one left 6.7 GB), and the archive's first
# line says how much.
if tools/runner/runner_home.sh archive "$H" 2>&1 | tee "$H/runner-home.log" | sed -n '1,4p'; then
  :
else
  echo "⚠ runner home: NOT back at its baseline after archiving (see $H/runner-home.log); the next launch will be refused until it is" >&2
fi
[ -f "$H/runner-home/changes.tsv" ] && cp "$H/runner-home/changes.tsv" "$D/run/runner-home-changes.tsv"
echo "moved run $NNN to $H"
