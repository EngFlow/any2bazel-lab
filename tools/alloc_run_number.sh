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

# Allocate the next run number and create runs/NNN-<slug>, under a lock. Prints NNN.
#
#   tools/alloc_run_number.sh <slug>          (A2B_RUNS_DIR overrides runs/, for tests)
#
# ⚠ WHY A LOCK. The old claim was `mkdir runs/NNN` followed by a rename
# to `runs/NNN-slug`: the rename FREED the lock name, so a second allocator that had read the same highest
# number took it again. A reviewer ran that code verbatim, six allocators at once, 40 times: 28 trials
# produced a duplicate. The losing run then wrote the image registry before failing, so the winner could
# run in the other target's image. Here the read of the highest number and the creation of the directory
# happen under one flock, and the directory created is the final name.
set -euo pipefail
SLUG=${1:?usage: alloc_run_number.sh <slug>}
[[ "$SLUG" =~ ^[a-z0-9][a-z0-9-]*$ ]] || { echo "bad slug '$SLUG'" >&2; exit 2; }
# runs/ of the records root, wherever this was started from (tools/lab_env.sh); A2B_RUNS_DIR is the tests'.
if [ -n "${A2B_RUNS_DIR:-}" ]; then RUNS=$A2B_RUNS_DIR
else . "$(dirname "$0")/lab_env.sh" || exit 1; RUNS=$LAB/runs; fi
mkdir -p "$RUNS"
exec 9>"$RUNS/.alloc.lock"
flock -w 60 9 || { echo "could not take the run-allocation lock in 60 s" >&2; exit 1; }
last=$(ls -1 "$RUNS" | grep -oE '^[0-9]{3}' | sort -n | tail -1 || true)
n=$(( 10#${last:-0} + 1 ))
id=$(printf '%03d' "$n")
[ "$n" -le 999 ] || { echo "run numbers exhausted" >&2; exit 1; }
mkdir "$RUNS/$id-$SLUG"   # cannot collide under the lock; fails loudly if something else made it
echo "$id"
