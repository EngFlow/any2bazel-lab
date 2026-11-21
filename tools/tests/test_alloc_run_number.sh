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

# tools/alloc_run_number.sh under contention: six allocations at once, 30 trials, never a duplicate
# number. Positive control first: the OLD scheme (mkdir NNN, then rename to NNN-slug), raced the same
# way, must produce a duplicate in some trial, or this test could not tell a race from its absence.
set -uo pipefail
LAB=$(cd "$(dirname "$0")/../.." && pwd); A="$LAB/tools/alloc_run_number.sh"; fail=0
ok(){ echo "ok: $1"; }; bad(){ echo "FAIL: $1"; fail=1; }
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
old_alloc(){  # new_run.sh's old scheme, verbatim in substance
  local R=$1 slug=$2 last n cand
  last=$(ls -1 "$R" 2>/dev/null | grep -oE '^[0-9]{3}' | sort -n | tail -1 || true); n=$(( 10#${last:-0} + 1 ))
  for _ in $(seq 1 100); do cand=$(printf '%03d' "$n")
    if mkdir "$R/$cand" 2>/dev/null; then mv "$R/$cand" "$R/$cand-$slug"; return; fi; n=$((n+1)); done; }
dups(){ ls -1 "$1" | grep -oE '^[0-9]{3}' | sort | uniq -d | wc -l; }
race(){  # $1 = old|new, $2 = trials; prints the number of trials with a duplicate
  local k=0 t R; for t in $(seq 1 "$2"); do R="$T/$1-$t"; mkdir -p "$R/076-seed"
    for s in a b c d e f; do if [ "$1" = old ]; then old_alloc "$R" "$s" & else A2B_RUNS_DIR=$R "$A" "$s" >/dev/null & fi; done; wait
    [ "$(dups "$R")" -gt 0 ] && k=$((k+1)); done; echo "$k"; }

o=$(race old 30); [ "$o" -gt 0 ] && ok "positive control: the old scheme duplicated a number in $o of 30 trials" || echo "note: the old scheme raced clean this time (0 of 30); the control is weak on this machine"
n=$(race new 30); [ "$n" -eq 0 ] && ok "the locked allocator: no duplicate in 30 trials of six concurrent allocations" || bad "the locked allocator duplicated in $n of 30 trials"
R="$T/new-1"; [ "$(ls -1 "$R" | grep -c '^0[78][0-9]-')" -eq 7 ] && [ -d "$R/077-a" -o -d "$R/077-b" -o -d "$R/077-c" -o -d "$R/077-d" -o -d "$R/077-e" -o -d "$R/077-f" ] \
  && ok "numbers are consecutive from the highest existing one (076 -> 077..082)" || bad "unexpected numbering: $(ls "$R" | tr '\n' ' ')"
A2B_RUNS_DIR="$T/x" "$A" "Bad Slug" >/dev/null 2>&1 && bad "accepted a malformed slug" || ok "refuses a malformed slug"

[ "$fail" -eq 0 ] && echo "test_alloc_run_number: PASS" || echo "test_alloc_run_number: FAIL"
exit "$fail"
