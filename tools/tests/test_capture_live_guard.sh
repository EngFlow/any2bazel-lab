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

# capture_live.py must REFUSE a run that has not finished.
#
#   bash tools/tests/test_capture_live_guard.sh
#
# WHY. This script captures the probes that need the live workspace — `file` and
# `ldd` on the built executables — before to_holding.sh expunges the Bazel output base. Running it
# DURING a run would read a tree the inner agent is still writing, and the protocol forbids the outer agent
# touching a live run at all. The guard is the mechanism behind that rule, and it had never been
# observed firing.
set -uo pipefail
cd "$(dirname "$0")/../.."
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fail=0

mkdir -p "$T/run"
python3 -c "import json,sys; json.dump({'workspace': sys.argv[1] + '/ws'}, open(sys.argv[2],'w'))" "$T" "$T/run/target.json"
: > "$T/run/started_at"          # started, not finished == live

out=$(timeout 60 python3 tools/judge/capture_live.py "$T" 2>&1); rc=$?
if [ "$rc" -eq 0 ]; then
  echo "FAIL: it exited 0 on an unfinished run — the guard did not fire"; fail=1
elif printf '%s' "$out" | grep -qF "REFUSING: run has not finished"; then
  echo "ok: refused an unfinished run — exit $rc"
else
  echo "FAIL: exited $rc, but not for the reason under test:"; printf '%s\n' "$out" | tail -2 | sed 's/^/        /'; fail=1
fi

# It must also not have created its output directory on the way to refusing: a half-made
# judge/live-capture/ would make a later reader think evidence had been taken.
if [ -e "$T/judge/live-capture" ]; then
  echo "FAIL: it created judge/live-capture/ before refusing"; fail=1
else
  echo "ok: nothing written before the refusal"
fi

# NEGATIVE CONTROL. Marking it finished must stop THIS refusal. The script will still fail (the
# workspace does not exist), but not here — otherwise a script that refused everything would pass.
: > "$T/run/finished_at"
out=$(timeout 60 python3 tools/judge/capture_live.py "$T" 2>&1)
if printf '%s' "$out" | grep -qF "REFUSING: run has not finished"; then
  echo "FAIL: negative control — still reported the run unfinished after finished_at existed"; fail=1
else
  echo "ok: negative control — the unfinished-run refusal stops once the run has finished"
fi

[ "$fail" -eq 0 ] && echo "test_capture_live_guard: PASS" || echo "test_capture_live_guard: FAIL"
exit "$fail"
