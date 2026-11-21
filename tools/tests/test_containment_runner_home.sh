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

# check_containment.sh refuses a launch while the runner's shared home differs from its baseline
# (tools/runner/runner_home.sh), and says nothing about it when the home is clean. Uses scratch run 996
# and a single planted file in the REAL runner home, removed again on exit. Needs a recorded baseline.
set -uo pipefail
LAB=$(cd "$(dirname "$0")/../.." && pwd); cd "$LAB"; AS=tools/runner/as_runner.sh; fail=0
ok(){ echo "ok: $1"; }; bad(){ echo "FAIL: $1"; fail=1; }
tools/runner/runner_home.sh check >/dev/null 2>&1 || { echo "SKIP: the runner home does not match its baseline right now (tools/runner/runner_home.sh check)"; exit 2; }
W=/home/runner/w/996; T=/home/runner/t/996; PLANT=.a2b-containment-test-plant
for d in "$W" "$T"; do [ ! -e "$d" ] || { echo "SKIP: $d exists"; exit 2; }; done
trap '"$AS" /home/runner -- rm -f "$PLANT"; "$AS" "$W" -- rm -rf repo 2>/dev/null; rmdir "$W" "$T" 2>/dev/null' EXIT
install -d -m 2770 "$W" "$T"; "$AS" "$W" -- mkdir repo
line(){ tools/check_containment.sh "$W/repo" 2>&1 | grep -F "runner's home differs"; }
[ -z "$(line)" ] && ok "control: a clean home raises nothing" || bad "clean home flagged: $(line)"
"$AS" /home/runner -- touch "$PLANT"
l=$(line); [ -n "$l" ] && ok "planted file in the runner home: containment flags it" || bad "dirty home not flagged"
printf '%s' "$l" | grep -qF "$PLANT" && ok "the flag names the planted path" || bad "flag does not name the path: $l"
[ "$fail" -eq 0 ] && echo "test_containment_runner_home: PASS" || echo "test_containment_runner_home: FAIL"
exit "$fail"
