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

# tests_migrated_fraction must distinguish three states that all used to look alike:
#   checkable: false  — the target has no reference test suite (the tests hypothesis excludes it by definition)
#   checkable: null + error — the test data could not be read (a broken measurement)
#   checkable: true/false with a value — a real measurement
#
# Found by reading one run's artifacts (graphicsgems, no ctest): it reported
# `checkable: null, why: "no test data in judge/verify.json (KeyError)"`, which reads like a failure
# on a target that is outside that hypothesis on purpose. Its denominator depends on the difference.
#
#   tools/judge/tests/test_tests_fraction.sh
set -uo pipefail
cd "$(dirname "$0")/../../.."
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fail=0
check() { if [ "$2" = "$3" ]; then echo "ok    $1"; else echo "FAIL  $1: expected '$3', got '$2'"; fail=1; fi; }

mk() {  # mk <dir> <spec tests json> <verify tests json>
  mkdir -p "$1/run" "$1/judge"
  cat > "$1/spec.json" <<EOF
{"targets": {"X": {"tests": $2}}}
EOF
  cat > "$1/run/target.json" <<EOF
{"upstream": "u", "commit": "c", "arm": "skill", "workspace": "$1/ws", "study": {"spec": "$1/spec.json", "target": "X"}}
EOF
  cat > "$1/judge/verify.json" <<EOF
{"tests": $3}
EOF
}
q() { python3 -c "
import json,sys
d=json.load(open('$1/judge/measures.json'))['tests_migrated_fraction']
print(d[sys.argv[1]])" "$2"; }

run() { python3 tools/judge/run_measures.py "$1" --out "$1/judge/measures.json" > /dev/null 2>&1; }

# 1. no test suite at all — excluded from the tests hypothesis, not a failure
mk "$T/none" null null
run "$T/none"
check "a target with no test suite is checkable:false" "$(q "$T/none" checkable)" "False"
check "and carries no error" "$(q "$T/none" error)" "None"

# 2. a target that HAS tests but whose verify.json has none — a failed measurement
mk "$T/broken" '{"ctest": "ctest"}' null
run "$T/broken"
check "a test-bearing target with no test data is checkable:None" "$(q "$T/broken" checkable)" "None"
check "and says the data is missing" "$(q "$T/broken" error)" "missing"

# 3. a real measurement
mk "$T/real" '{"ctest": "ctest"}' '{"reference_passed": 20, "bazel": {"total": 18}, "unmatched_reference_passing": ["a", "b"]}'
run "$T/real"
check "a real fraction is computed" "$(q "$T/real" value)" "0.9"
check "and is checkable" "$(q "$T/real" checkable)" "True"

# 4. unreadable verify.json must not read as either of the above
mk "$T/unreadable" '{"ctest": "ctest"}' null
echo 'not json' > "$T/unreadable/judge/verify.json"
run "$T/unreadable"
check "unreadable test data is checkable:None with a named error" "$(q "$T/unreadable" checkable)" "None"
check "and names the exception (JSONDecodeError is a ValueError subclass)" "$(q "$T/unreadable" error)" "JSONDecodeError"

# --- the holding guard: a live measurement must not be overwritten by a dead one
mk "$T/held" null null
run "$T/held"
python3 - "$T/held" <<'PY'
import json, sys
p = f"{sys.argv[1]}/judge/measures.json"
d = json.load(open(p)); d["configuration_kept"] = {"value": "true", "why": "measured live"}
json.dump(d, open(p, "w"))
PY
rm -rf "$T/held/ws"
python3 tools/judge/run_measures.py "$T/held" --out "$T/held/judge/measures.json" > /dev/null 2>&1
check "re-running on a held run refuses rather than erasing configuration_kept" "$?" "2"
check "and the live value survives" "$(python3 -c "
import json;print(json.load(open('$T/held/judge/measures.json'))['configuration_kept']['value'])")" "true"
python3 tools/judge/run_measures.py "$T/held" --out "$T/held/judge/measures.json" --force > /dev/null 2>&1
check "--force still overwrites, for when it is meant" "$(python3 -c "
import json;print(json.load(open('$T/held/judge/measures.json'))['configuration_kept']['value'])")" "None"

[ "$fail" = 0 ] && echo "test_tests_fraction: PASS (with guard)" || { echo "test_tests_fraction: FAIL"; exit 1; }
