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

# A generated launch.sh refuses unless tools/wave/launch_wave.sh started it (which starts the monitor and
# sampler and writes waves.tsv; ten runs were launched without it). Takes the EXACT guard lines new_run.sh emits
# (by evaluating its echo statements) and runs them: no wave -> exit 92; a wave -> proceeds and records
# it; A2B_ALLOW_UNWAVED=1 -> proceeds and records that it was unwaved. And launch_wave passes the dir.
set -uo pipefail
LAB=$(cd "$(dirname "$0")/../.." && pwd); cd "$LAB"; fail=0
ok(){ echo "ok: $1"; }; bad(){ echo "FAIL: $1"; fail=1; }
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
GEN=$(grep -E "^  echo '.*A2B_WAVE_DIR" tools/new_run.sh)
[ "$(printf '%s\n' "$GEN" | wc -l)" -eq 2 ] || { echo "FAIL: expected the two guard lines in new_run.sh"; exit 1; }
{ echo 'D=$1'; bash -c "$GEN"; echo 'echo PROCEEDED'; } > "$T/launch.sh"
mkdir -p "$T/run/run" "$T/wave"; echo '{}' > "$T/wave/wave.json"
out=$(env -u A2B_WAVE_DIR -u A2B_ALLOW_UNWAVED bash "$T/launch.sh" "$T/run" 2>&1); rc=$?
[ $rc -eq 92 ] && grep -q REFUSING "$T/run/run/stderr.txt" && ok "no wave: refused, exit 92" || bad "no wave: rc=$rc $out"
out=$(A2B_WAVE_DIR="$T/wave" bash "$T/launch.sh" "$T/run" 2>&1); rc=$?
[ $rc -eq 0 ] && [ "$out" = PROCEEDED ] && [ "$(cat "$T/run/run/wave")" = "$T/wave" ] && ok "in a wave: proceeds, run/wave records it" || bad "wave: rc=$rc $out"
out=$(A2B_WAVE_DIR="$T/nowave" bash "$T/launch.sh" "$T/run" 2>&1); rc=$?
[ $rc -eq 92 ] && ok "a wave dir with no wave.json does not count" || bad "bogus wave dir accepted: rc=$rc"
rm -f "$T/run/run/wave"; out=$(A2B_ALLOW_UNWAVED=1 bash "$T/launch.sh" "$T/run" 2>&1); rc=$?
[ $rc -eq 0 ] && grep -q "WITHOUT a wave" "$T/run/run/unwaved" && ok "override: proceeds, and run/unwaved records it" || bad "override: rc=$rc"
grep -q 'A2B_WAVE_DIR="$W" "$d/run/launch.sh"' tools/wave/launch_wave.sh && ok "launch_wave.sh passes its wave dir to every launch.sh" || bad "launch_wave.sh does not pass A2B_WAVE_DIR"
[ "$fail" -eq 0 ] && echo "test_launch_needs_wave: PASS" || echo "test_launch_needs_wave: FAIL"
exit "$fail"
