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

# A rule the first lab added by an amendment to a pre-registration, and its prerequisite:
# causes.py records which side each cause's
# tokens came from, and caps an ADDITION-ONLY cause at structural when its avoidability is `inherited`.
#
# The two ways this can be wrong are opposite, so both are planted:
#   - it fails to cap a toolchain addition  -> a behavioral cause the main hypothesis would count for nothing
#   - it caps a cause it should not         -> a real behavioral difference disappears
#
#   tools/judge/tests/test_addition_cap.sh
set -uo pipefail
. "$(dirname "$0")/../../lab_env.sh" --locate; cd "$LAB"   # the records root if one is set, else this checkout
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fail=0
check() { if [ "$2" = "$3" ]; then echo "ok    $1"; else echo "FAIL  $1: expected '$3', got '$2'"; fail=1; fi; }

# --- two planted runs -----------------------------------------------------------------------------
# One has a codegen flag on the Bazel side only (an addition-only cause). The other has one on each
# side, and its Bazel-side token is a name no rule will ever match, so that cause reads as cmake-side.
mkrun() {   # mkrun <dir> <cmake_only, a JSON list> <bazel_only, a JSON list>
  mkdir -p "$1/judge" "$1/run"
  echo '{"upstream":"u","commit":"c","arm":"skill","workspace":"/nonexistent"}' > "$1/run/target.json"
  cat > "$1/judge/diff.both.json" <<JSON
{"errors": 1, "discrepancies": [
  {"kind": "flags_diff", "severity": "error", "target": "t", "tu": "a.c",
   "cmake_only": $2, "bazel_only": $3}]}
JSON
}
mkrun "$T/add"  '[]'           '["-fopenmp"]'
mkrun "$T/both" '["-fopenmp"]' '["-fcap-test-flag-no-rule-names"]'
# codegen <dir> <avoidability to give codegen-flags, or - to leave the rule table as it is>
# prints the codegen-flags cause as class/class_before_cap/sides
codegen() { CAP_TEST_RUN="$1" CAP_TEST_AVOID="$2" python3 - <<'PY'
import importlib.util, json, os, sys, tempfile
spec = importlib.util.spec_from_file_location("c", "tools/judge/causes.py")
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
if os.environ["CAP_TEST_AVOID"] != "-": m.AVOIDABILITY["codegen-flags"] = os.environ["CAP_TEST_AVOID"]
out = tempfile.mktemp(suffix=".json")
sys.argv = ["causes.py", os.environ["CAP_TEST_RUN"], "--variant", "both", "--quiet", "--out", out]
m.main()
d = json.load(open(out)); os.unlink(out)
c = [x for x in d["causes"] if x["cause"] == "codegen-flags"]
print(f'{c[0]["class"]}/{c[0].get("class_before_cap", "-")}/{c[0]["sides"]}' if c else "ABSENT")
PY
}

# --- the sides are recorded, and the rule table as it stands caps nothing ---------------------------
check "an addition-only cause records the Bazel side alone, and STAYS behavioral while its avoidability is a choice" \
  "$(codegen "$T/add" -)" "behavioral/-/['bazel']"
check "a cause with a CMake-side token records that side" "$(codegen "$T/both" -)" "behavioral/-/['cmake']"

# --- the cap's reach today, stated rather than assumed --------------------------------------------
# Every cause the rule table classifies BEHAVIORAL currently has avoidability `choice`, so the cap
# cannot fire on any existing rule. It is a guardrail for rules added later and for the blind
# post-hoc pass's classifications. This test asserts that fact, so the day it stops being true the
# test says so instead of silently changing a result.
check "no current rule is both behavioral and inherited (so the cap is prospective)" \
  "$(python3 - <<'PY'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("c", "tools/judge/causes.py")
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
beh = {r[0] for r in m.RULES if r[2] == m.BEHAVIORAL} | {
    c for c, v in m.AVOIDABILITY.items() if False}
beh |= {k for k, v in m.KIND_RULES.items() if v[2] == m.BEHAVIORAL}
print(sorted(c for c in beh if m.AVOIDABILITY.get(c) == "inherited") or "none")
PY
)" "none"

# --- the cap itself, exercised by making one rule inherited -------------------------------------
# The cap has no live case, so it is tested directly: codegen-flags is made `inherited` in a copy of
# the module, and the addition-only run is classified again. A guardrail that has never been shown
# to fire is not a guardrail.
check "with codegen-flags made inherited, the addition-only cause IS capped, and says what it was" \
  "$(codegen "$T/add" inherited)" "structural/behavioral/['bazel']"

# --- the other direction: the SAME cause, made inherited, is NOT capped when CMake carries a token
# The cap must turn on WHICH SIDE the tokens came from, not on avoidability alone.
check "a cause carrying a CMake-side token is NOT capped, even when made inherited" \
  "$(codegen "$T/both" inherited)" "behavioral/-/['cmake']"

[ "$fail" = 0 ] && echo "test_addition_cap: PASS" || { echo "test_addition_cap: FAIL"; exit 1; }
