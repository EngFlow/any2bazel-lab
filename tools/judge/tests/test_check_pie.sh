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

# A rule the first lab added by an amendment to a pre-registration:
# the pie check compares each Bazel executable's PIE status with the
# REFERENCE's, not with "PIE". The check had assumed a PIE reference; blender's is -no-pie throughout, so one
# run's check elevated on the one executable that agreed with it.
#
#   bash tools/judge/tests/test_check_pie.sh
set -uo pipefail
cd "$(dirname "$0")/../../.."
python3 - <<'PY'
import sys
sys.path.insert(0, "tools/judge")
from resolve_checks import compare_pie
fail = 0
def check(bazel, ref, want, what):
    global fail
    ok, detail = compare_pie(bazel, ref)
    good = ok is want
    print(("ok: " if good else "FAIL: ") + f"{what} -> {ok}: {detail}")
    fail |= not good
nopie = {"blender": False, "datatoc": False, "makesdna": False}
check({"blender": False}, nopie, True, "a -no-pie reference and a matching -no-pie executable agree (the earlier check elevated this)")
check({"blender": False, "datatoc": True}, nopie, False, "a PIE tool where the reference's is not differs")
check({"blender": True, "t_test": True}, {"blender": True}, True, "PIE matches PIE; an unpaired PIE test matches a uniform PIE reference")
check({"t_test": True}, {"a": True, "b": False}, None, "nothing to compare when no name matches and the reference is mixed")
sys.exit(fail)
PY
