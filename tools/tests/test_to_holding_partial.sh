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

# tools/runner/to_holding.sh end to end on scratch run 994, into a SCRATCH holding area (A2B_HOLDING):
# a leftover .partial from a failed attempt must not block the retry; the move
# must copy everything, rename, and only then delete the originals; an existing final directory refuses.
set -uo pipefail
LAB=$(cd "$(dirname "$0")/../.." && pwd); cd "$LAB"; AS=tools/runner/as_runner.sh; fail=0
ok(){ echo "ok: $1"; }; bad(){ echo "FAIL: $1"; fail=1; }
W=/home/runner/w/994; T=/home/runner/t/994
for d in "$W" "$T"; do [ ! -e "$d" ] || { echo "SKIP: $d exists"; exit 2; }; done
tools/runner/runner_home.sh check >/dev/null 2>&1 || { echo "SKIP: the runner home is not at its baseline"; exit 2; }
S=$(mktemp -d); export A2B_HOLDING="$S/holding"; mkdir -p "$A2B_HOLDING"
trap '"$AS" "$W" -- rm -rf repo 2>/dev/null; "$AS" "$T" -- bash -c "rm -rf cache tmp xdg" 2>/dev/null; rmdir "$W" "$T" 2>/dev/null; rm -rf "$S"' EXIT
setup(){ install -d -m 2770 "$W" "$T"; "$AS" "$W" -- bash -c 'mkdir -p repo/src && echo a > repo/src/a.c && echo b > repo/BUILD.bazel'
  "$AS" "$T" -- bash -c 'mkdir -p cache/x tmp xdg/config && echo s > tmp/scratch && echo c > cache/x/blob'
  D="$S/runs/994-t"; rm -rf "$D"; mkdir -p "$D/run" "$D/judge"; : > "$D/run/started_at"; : > "$D/run/finished_at"
  echo '{"verification": "pending"}' > "$D/judge/parked.json"   # parked: to_holding.sh refuses a run that ran and was neither judged nor parked
  printf '{"workspace": "%s/repo", "tmpdir": "%s"}\n' "$W" "$T" > "$D/run/target.json"; ln -sfn "$W/repo" "$D/target"; }

setup; mkdir -p "$A2B_HOLDING/994.partial/workspace"; echo junk > "$A2B_HOLDING/994.partial/workspace/leftover"
out=$(tools/runner/to_holding.sh "$D" 2>&1); rc=$?
[ $rc -eq 0 ] && ok "a leftover .partial from a failed attempt does not block the retry" || bad "retry after partial: rc=$rc $(printf '%s' "$out" | tail -2)"
[ -f "$A2B_HOLDING/994/workspace/repo/BUILD.bazel" ] && [ -f "$A2B_HOLDING/994/tmp/tmp/scratch" ] && [ ! -e "$A2B_HOLDING/994/workspace/leftover" ] \
  && ok "holding has the workspace and TMPDIR, and none of the old partial's junk" || bad "holding content wrong: $(find "$A2B_HOLDING" | head -12 | tr '\n' ' ')"
[ ! -e "$A2B_HOLDING/994.partial" ] && ok "no .partial left behind" || bad ".partial left behind"
[ ! -e "$W" ] && [ ! -e "$T" ] && ok "originals removed after the verified copy" || bad "originals still present"
[ "$(readlink "$D/target")" = "$A2B_HOLDING/994/workspace/repo" ] && ok "the run's target now points into holding" || bad "target -> $(readlink "$D/target")"
[ ! -e "$A2B_HOLDING/994/tmp/cache" ] && ok "the cache is not copied (measured and deleted, as designed)" || bad "cache was copied"

setup; out=$(tools/runner/to_holding.sh "$D" 2>&1); rc=$?
[ $rc -ne 0 ] && printf '%s' "$out" | grep -q "already exists" && [ -f "$W/repo/BUILD.bazel" ] \
  && ok "control: an existing final holding directory refuses, originals untouched" || bad "existing holding: rc=$rc"

[ "$fail" -eq 0 ] && echo "test_to_holding_partial: PASS" || echo "test_to_holding_partial: FAIL"
exit "$fail"
