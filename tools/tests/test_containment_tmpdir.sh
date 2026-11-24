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

# check_containment.sh refuses a launch while the run's TMPDIR (the agent's own) holds anything beyond the
# cache/, tmp/ and xdg/ new_run.sh creates: RUNBOOK once told operators to build the reference there
# (a review of these tools found it). Scratch run 995; control: exactly what new_run.sh creates raises nothing.
set -uo pipefail
LAB=$(cd "$(dirname "$0")/../.." && pwd); cd "$LAB"; AS=tools/runner/as_runner.sh; fail=0
ok(){ echo "ok: $1"; }; bad(){ echo "FAIL: $1"; fail=1; }
W=/home/runner/w/995; T=/home/runner/t/995
for d in "$W" "$T"; do [ ! -e "$d" ] || { echo "SKIP: $d exists"; exit 2; }; done
trap '"$AS" "$T" -- bash -c "rm -rf cache tmp xdg ref" 2>/dev/null; "$AS" "$W" -- rm -rf repo 2>/dev/null; rmdir "$W" "$T" 2>/dev/null' EXIT
install -d -m 2770 "$W" "$T"; "$AS" "$W" -- mkdir repo; "$AS" "$T" -- mkdir -p cache tmp xdg/config
line(){ tools/check_containment.sh "$W/repo" 2>&1 | grep -F "holds more than cache/"; }
[ -z "$(line)" ] && ok "control: cache/, tmp/, xdg/ raise nothing" || bad "clean TMPDIR flagged: $(line)"
"$AS" "$T" -- mkdir -p ref/build
l=$(line); [ -n "$l" ] && printf '%s' "$l" | grep -q "ref" && ok "a reference build in the TMPDIR is flagged: $(printf '%s' "$l" | sed 's/^ *//' | cut -c1-90)" || bad "ref/ not flagged"
[ "$fail" -eq 0 ] && echo "test_containment_tmpdir: PASS" || echo "test_containment_tmpdir: FAIL"
exit "$fail"
