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

# check_isa (resolve_checks.py) must RUN on instruction-set flags, and tell baseline-implied ones from
# ones that widen the instruction set.
#
#   bash tools/judge/tests/test_check_isa.sh
#
# WHY. An earlier commit deleted ISA_IMPLIED by accident; no run had an isa-flags cause
# for five days, so nothing noticed, and the first one crashed the check, which verify_run.sh's
# `|| true` would have hidden. A check never seen to run is not known to work.
set -uo pipefail
cd "$(dirname "$0")/../../.."
python3 - <<'PY'
import sys
sys.path.insert(0, "tools/judge")
import resolve_checks as rc
fail = 0
def run(tokens):
    got = {}
    rc.check_isa(set(tokens), lambda cause, ok, detail: got.update(ok=ok, detail=detail))
    return got
for tokens, want, what in [({"-msse2", "-msse"}, True, "baseline-implied flags pass"),
                           ({"-msse4.2", "-mcx16"}, False, "flags that widen the instruction set do not"),
                           ({"-mavx2", "-msse2"}, False, "one widening flag among implied ones is enough")]:
    got = run(tokens)
    ok = got.get("ok") is want
    print(("ok: " if ok else "FAIL: ") + f"{what}: {sorted(tokens)} -> {got}")
    fail |= not ok
sys.exit(fail)
PY
