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

# to_holding.sh's path guards must REFUSE a run whose recorded workspace or tmpdir is not where a
# run's workspace and tmpdir belong — before it moves, copies or deletes anything.
#
#   bash tools/tests/test_to_holding_guards.sh
#
# WHY THIS EXISTS. An audit asked which of the lab's 46 refusal guards had ever been
# observed firing; fifteen never had. On the same day, a guard in prune_ref_stores.sh turned out to be
# incapable of firing at all — `grep -rql`, where `-q` suppresses the output `-l` exists to produce —
# and reading the line did not reveal it. Only running it against a case it was supposed to catch did.
#
# These two guards are the most destructive ones to get wrong: everything after them moves the
# recorded workspace into holding and expunges what is left. If they cannot fire, a malformed
# target.json points that machinery at an arbitrary directory.
#
# SAFETY. The fixtures point at paths under this test's own scratch directory, so a guard that fails
# to fire touches only the scratch. Nothing here refers to a real run, a real workspace or holding.
set -uo pipefail
cd "$(dirname "$0")/../.."
LAB=$PWD
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
# A SCRATCH holding area. The negative control below gets past the path guards into the real script, which
# creates the holding dir before copying: pointed at the real holding, it left an empty lab-holding/902/
# that prune_holding.sh then counted as the newest run (a review of these tools found it).
export A2B_HOLDING="$T/holding"
fail=0

mkrun() {  # mkrun <dir> <workspace> <tmpdir>
  mkdir -p "$1/run"
  python3 -c "import json,sys; json.dump({'workspace': sys.argv[2], 'tmpdir': sys.argv[3],
              'upstream':'https://example.invalid/x.git','commit':'0'*40}, open(sys.argv[1],'w'))" \
          "$1/run/target.json" "$2" "$3"
  : > "$1/run/started_at"; : > "$1/run/finished_at"
  printf '{"arm":"skill","verdict":"LOADED"}\n' > "$1/run/isolation.json"
  mkdir -p "$1/judge"; echo '{"verification": "pending"}' > "$1/judge/parked.json"   # a parked run: the guard below lets it by
}

expect_refusal() {  # expect_refusal <label> <dir> <pattern>
  local label=$1 d=$2 pat=$3 out rc
  out=$(cd "$LAB" && timeout 60 tools/runner/to_holding.sh "$d" 2>&1); rc=$?
  if [ "$rc" -eq 0 ]; then
    echo "FAIL: $label — to_holding.sh exited 0; the guard did not fire"; fail=1; return
  fi
  if printf '%s' "$out" | grep -qF -- "$pat"; then
    echo "ok: $label — refused with: $(printf '%s' "$out" | grep -m1 -F -- "$pat" | cut -c1-72)"
  else
    echo "FAIL: $label — it exited $rc but not for the reason under test."
    printf '%s\n' "$out" | tail -3 | sed 's/^/        /'
    fail=1
  fi
}

# 0. A run that ran and was neither judged nor parked could never be judged from holding: refused.
#    Control: the same run with `status: abandoned` in its manifest gets past this guard (and is then
#    refused for its made-up workspace path, which shows it got past).
mkrun "$T/runs/899-fake" "$T/not-a-workspace/CMake" "/home/runner/t/899"; rm -f "$T/runs/899-fake/judge/parked.json"
expect_refusal "a run that ran and was neither judged nor parked" "$T/runs/899-fake" "ran and has not been judged"
printf -- '---\nstatus: abandoned   # will never be judged\n---\n' > "$T/runs/899-fake/MANIFEST.md"
expect_refusal "control: the same run, marked abandoned, gets past that guard" "$T/runs/899-fake" "REFUSING: unexpected workspace path"

# 1. A workspace path outside /home/runner/w/<NNN>/<repo>
mkrun "$T/runs/900-fake" "$T/not-a-workspace/CMake" "/home/runner/t/900"
expect_refusal "workspace outside the runner workspace root" "$T/runs/900-fake" "REFUSING: unexpected workspace path"

# 2. A workspace in the right root but a tmpdir that is not /home/runner/t/<NNN>
mkrun "$T/runs/901-fake" "/home/runner/w/901/CMake" "$T/not-a-tmpdir"
expect_refusal "tmpdir outside the runner temp root" "$T/runs/901-fake" "REFUSING: unexpected tmpdir"

# 3. NEGATIVE CONTROL. Well-formed paths must get PAST these two guards — otherwise the test above
#    would pass even if the guards refused everything, which is the failure mode that makes a guard
#    test worthless. This run is still refused (its holding dir and workspace do not exist), but it
#    must be refused for a LATER reason, never for these two.
mkrun "$T/runs/902-fake" "/home/runner/w/902/CMake" "/home/runner/t/902"
out=$(cd "$LAB" && timeout 60 tools/runner/to_holding.sh "$T/runs/902-fake" 2>&1)
if printf '%s' "$out" | grep -qE 'REFUSING: unexpected (workspace path|tmpdir)'; then
  echo "FAIL: negative control — well-formed paths were rejected by the path guards"
  printf '%s\n' "$out" | tail -3 | sed 's/^/        /'; fail=1
else
  echo "ok: negative control — well-formed paths pass the path guards"
fi

[ "$fail" -eq 0 ] && echo "test_to_holding_guards: PASS" || echo "test_to_holding_guards: FAIL"
exit "$fail"
