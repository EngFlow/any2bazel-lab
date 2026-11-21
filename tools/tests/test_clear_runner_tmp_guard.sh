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

# clear_runner_tmp.sh must REFUSE while any run is live.
#
#   bash tools/tests/test_clear_runner_tmp_guard.sh
#
# WHY. This script moves the runner's /tmp leftovers into holding and then deletes
# them as runner. An inner agent writes to /tmp during a run, so doing that mid-run destroys evidence
# the run is still producing. The guard is one line and had never been observed firing.
#
# A live run is a run directory with run/started_at and no run/finished_at, so the fixture is two
# files. The test creates run 999 (a number no real run is expected to use — allocation is
# sequential), asserts the refusal, and removes it again. A trap removes it even if the
# assertion fails, because a stray run/started_at left behind would make every later launcher and
# validator believe a run is in progress.
set -uo pipefail
# The fixture goes among the REAL records, where the script under test looks for live runs. A scratch
# records root would hide a real live run from it, and its negative control would then clear that
# run's /tmp.
. "$(dirname "$0")/../lab_env.sh" --locate; cd "$LAB"
[ -f .a2b-records ] || { echo "SKIP: no records root is set, so there is nowhere to plant a live run (tools/lab_setting.sh)"; exit 2; }
FAKE="$LAB/runs/999-guard-test-fixture"
cleanup() { rm -rf "$FAKE"; }
trap cleanup EXIT
fail=0

[ -e "$FAKE" ] && { echo "FAIL: $FAKE already exists; refusing to overwrite"; exit 1; }
mkdir -p "$FAKE/run"
: > "$FAKE/run/started_at"        # started and not finished == live

out=$(timeout 120 tools/runner/clear_runner_tmp.sh --label guard-test 2>&1); rc=$?
if [ "$rc" -eq 0 ]; then
  echo "FAIL: it exited 0 with a live run present — the guard did not fire"; fail=1
elif printf '%s' "$out" | grep -qF "REFUSING: runs still live"; then
  echo "ok: refused while a run was live — $(printf '%s' "$out" | grep -m1 -F 'REFUSING' | cut -c1-70)"
else
  echo "FAIL: it exited $rc, but not for the reason under test:"
  printf '%s\n' "$out" | tail -3 | sed 's/^/        /'; fail=1
fi

# NEGATIVE CONTROL. Mark the same run finished and the guard must STOP refusing — otherwise a script
# that refused unconditionally would pass the assertion above. It may still decline for another
# reason (nothing to move, or a label collision); it must not decline for THIS one.
: > "$FAKE/run/finished_at"
out=$(timeout 120 tools/runner/clear_runner_tmp.sh --label guard-test-control 2>&1)
if printf '%s' "$out" | grep -qF "REFUSING: runs still live"; then
  echo "FAIL: negative control — still reported a live run after it finished"
  printf '%s\n' "$out" | tail -3 | sed 's/^/        /'; fail=1
else
  echo "ok: negative control — no live-run refusal once the run finished"
fi

[ "$fail" -eq 0 ] && echo "test_clear_runner_tmp_guard: PASS" || echo "test_clear_runner_tmp_guard: FAIL"
exit "$fail"
