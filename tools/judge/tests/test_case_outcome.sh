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

# The per-case decision on synthetic recorded logs (tools/judge/case_outcome.py, which verify_run.sh uses).
#
#   bash tools/judge/tests/test_case_outcome.sh
#
# WHY. The skip rule accepted a migration-side gtest skip for any case the reference's ctest
# recorded as passed; an outside review found that premise unenforced and suggested fixtures rather than
# waiting for a live run: pass -> skip must FAIL, skip -> skip must match, no reference log must leave the
# case unmatched. Both parsers are exercised on logs in the formats they read.
set -uo pipefail
cd "$(dirname "$0")/../../.."
python3 - <<'PY'
import sys
sys.path.insert(0, "tools/judge")
import case_outcome as c
fail = 0
def check(what, got, want):
    global fail
    print(("ok    " if got == want else "FAIL  ") + what + ("" if got == want else f" (got {got!r}, wanted {want!r})"))
    fail |= got != want
ref_log = """27/1745 Test: Suite.SkippedThere
Note: Google Test filter = Suite.SkippedThere
[ RUN      ] Suite.SkippedThere
x.cpp:500: Skipped
[  SKIPPED ] Suite.SkippedThere (0 ms)
[  PASSED  ] 0 tests.
[  SKIPPED ] 1 test, listed below:
[  SKIPPED ] Suite.SkippedThere
Test Passed.
28/1745 Test: Suite.PassedThere
[ RUN      ] Suite.PassedThere
[       OK ] Suite.PassedThere (1 ms)
Test Passed.
"""
bazel_log = """//t:all                                                                 FAILED in 2.1s
==================== Test output for //t:all:
[ RUN      ] Suite.SkippedThere
[  SKIPPED ] Suite.SkippedThere (0 ms)
[ RUN      ] Suite.PassedThere
[  SKIPPED ] Suite.PassedThere (0 ms)
[ RUN      ] Suite.Fine
[       OK ] Suite.Fine (3 ms)
[ RUN      ] Suite.Broken
[  FAILED  ] Suite.Broken (2 ms)
================================================================================
"""
rs = c.reference_skips(ref_log)
check("reference parser: the skipped case, and not the '1 test' summary line", rs, {"Suite.SkippedThere"})
st = c.bazel_case_status(bazel_log)["//t:all"]
check("bazel parser: every case's own outcome inside the target's output",
      st, {"Suite.SkippedThere": "SKIPPED", "Suite.PassedThere": "SKIPPED", "Suite.Fine": "OK", "Suite.Broken": "FAILED"})
check("skip -> skip matches", c.decide([st["Suite.SkippedThere"]], "Suite.SkippedThere", rs), "ok")
check("PLANTED: pass -> skip does NOT pass", c.decide([st["Suite.PassedThere"]], "Suite.PassedThere", rs), "fail")
check("CONTROL: pass -> pass", c.decide([st["Suite.Fine"]], "Suite.Fine", rs), "ok")
check("CONTROL: a failure fails", c.decide([st["Suite.Broken"]], "Suite.Broken", rs), "fail")
nolog = {c.NO_REFERENCE_LOG}
check("no reference log: a skip is unmatched, neither pass nor fail", c.decide(["SKIPPED"], "Suite.PassedThere", nolog), "unmatched")
check("no reference log: a failure still fails", c.decide(["FAILED"], "Suite.Broken", nolog), "fail")
check("no reference log: a pass still passes", c.decide(["OK"], "Suite.Fine", nolog), "ok")
sys.exit(fail)
PY
