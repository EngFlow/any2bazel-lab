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

# Abandon a run whose number was allocated and which never got a manifest, and remove what its
# allocation left in the runner's home.
#
#   tools/runner/discard_unlaunched.sh runs/NNN-slug "why it is abandoned"
#
# WHEN. new_run.sh allocates the number first and then checks things that can refuse: the image, the
# clone, the submodules, Bazel files already in the tree, the dependency snapshot. A refusal there
# leaves runs/NNN-slug/ with no MANIFEST.md, and usually /home/runner/w/NNN and /home/runner/t/NNN with
# a clone and a seeded cache in them. The number is never reused, so the directory stays; this writes
# its record, run/abandoned.json with the reason, which tools/validate_runs.py accepts in place of a
# manifest, and deletes the runner-side directories, which would otherwise be found by the next
# launch's containment check.
#
# NOT FOR a run that has a manifest (set `status: abandoned` there and use to_holding.sh, which keeps
# a copy of the workspace), and never for a run that started: both are refused. Nothing an agent
# wrote is ever deleted by this script.
set -uo pipefail
. "$(dirname "$0")/../lab_env.sh" || exit 1   # to the records root, wherever this was started (tools/lab_env.sh)
. tools/runner/paths.sh
AS=tools/runner/as_runner.sh
D="${1:?usage: discard_unlaunched.sh runs/NNN-slug \"why\"}"; D="${D%/}"; WHY="${2:-}"
[ -d "$D/run" ] || { echo "no $D/run: not a run directory" >&2; exit 1; }
NNN=$(basename "$D" | cut -c1-3)
[[ "$NNN" =~ ^[0-9]{3}$ ]] || { echo "REFUSING: $D does not begin with a run number" >&2; exit 1; }
# The runner-side directories are found by the number alone, so the directory must be THE run of that
# number in this records root, not something elsewhere that happens to be named like one.
# (A2B_DISCARD_TEST_ROOT is for this tool's own test, which builds a scratch run outside any records root.)
ROOT=${A2B_DISCARD_TEST_ROOT:-$PWD}
[ "$(cd "$D" && pwd -P)" = "$(cd "$ROOT/runs/$(basename "$D")" 2>/dev/null && pwd -P)" ] \
  || { echo "REFUSING: $D is not runs/$(basename "$D") of the records root ($ROOT)" >&2; exit 1; }

for f in started_at finished_at exit_code transcript.jsonl stdout.txt; do
  [ ! -e "$D/run/$f" ] || { echo "REFUSING: $D/run/$f exists, so this run was launched. Its files are evidence: tools/runner/to_holding.sh $D" >&2; exit 1; }
done
[ ! -e "$D/MANIFEST.md" ] || { echo "REFUSING: $D has a manifest. Set 'status: abandoned' in it, with the reason as a # comment on that line, and run tools/runner/to_holding.sh $D, which keeps a copy of the workspace." >&2; exit 1; }

A="$D/run/abandoned.json"
if [ ! -s "$A" ]; then
  [ -n "$WHY" ] || { echo "say why: discard_unlaunched.sh $D \"the reason\" (it is recorded in $A)" >&2; exit 2; }
  python3 -c 'import json,sys,time; json.dump({"why": sys.argv[1], "abandoned_at": time.strftime("%Y-%m-%dT%H:%M:%S%z"), "by": "tools/runner/discard_unlaunched.sh"}, open(sys.argv[2], "w"), indent=1)' "$WHY" "$A" \
    || { echo "could not write $A" >&2; exit 1; }
  echo "recorded: $A"
else
  echo "already recorded: $A ($(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("why", "no reason given"))' "$A"))"
fi

for dir in "$RUNNER_WS/$NNN" "$RUNNER_TMP/$NNN"; do
  if ! "$AS" "$RUNNER_HOME" -- test -d "$dir"; then echo "nothing at $dir"; continue; fi
  n=$("$AS" "$dir" -- find . -mindepth 1 2>/dev/null | wc -l)
  # Bazel's seeded cache and a clone's .git hold read-only entries; make them removable first.
  "$AS" "$dir" -- bash -c 'chmod -R u+rwX . 2>/dev/null; find . -mindepth 1 -delete' \
    || { echo "could not empty $dir as runner; it is left as it is" >&2; exit 1; }
  rmdir "$dir" || { echo "could not remove $dir (now empty)" >&2; exit 1; }
  echo "removed $dir ($n entries: the allocation's clone or seeded cache, never an agent's work)"
done
[ ! -L "$D/target" ] || rm -f "$D/target"
# What new_run.sh told the image registry about this run, if it got that far.
for f in "${A2B_ENV_REGISTRY:-$HOME/.local/share/a2b-envs}/runs/$NNN" "${A2B_ENV_REGISTRY:-$HOME/.local/share/a2b-envs}/runs/$NNN.base" "${A2B_ENV_REGISTRY:-$HOME/.local/share/a2b-envs}/runs/$NNN.bazel"; do
  [ ! -e "$f" ] || { rm -f "$f" && echo "removed the image registry's entry $f"; }
done
echo "run $NNN is abandoned and has nothing left in the runner's home. Commit $D in the records root."
