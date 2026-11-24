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
# a standard the Bazel side states explicitly is not a difference when
# it is the one the reference's compiler was already using by default — and the comparison is made
# PER LANGUAGE.
#
# Two ways to be wrong, opposite in consequence:
#   - pool the languages, or ignore the default -> a behavioral cause that is not one
#   - accept any stated standard                -> a real standard change disappears
#
#   tools/judge/tests/test_explicit_std.sh
set -uo pipefail
. "$(dirname "$0")/../../lab_env.sh" --locate; cd "$LAB"   # the records root if one is set, else this checkout
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fail=0
check() { if [ "$2" = "$3" ]; then echo "ok    $1"; else echo "FAIL  $1: expected '$3', got '$2'"; fail=1; fi; }

# --- language detection: the case of the extension decides ----------------------------------------
lang() { python3 - "$1" <<'PY'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("rc", "tools/judge/resolve_checks.py")
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
print(m._lang_of({"inputs": [sys.argv[1]], "arguments": ["-c", sys.argv[1]]}))
PY
}
check "a .c source is C"                  "$(lang src/a.c)"        "c"
check "a .cc source is C++"               "$(lang src/a.cc)"       "c++"
check "an UPPERCASE .C source is C++"     "$(lang src/quadedge.C)" "c++"
check "a .cpp source is C++"              "$(lang src/a.cpp)"      "c++"

v() { python3 -c "
import json,sys;print(json.load(open(sys.argv[1]))['checks']['std'][sys.argv[2]])" "$1" "$2"; }

# --- the compiler question itself, both answers ---------------------------------------------------
q() { python3 - "$1" "$2" <<'PY'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("rc", "tools/judge/resolve_checks.py")
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
ok, who = m._std_is_the_default("/tmp", sys.argv[1], sys.argv[2])
print(ok)
PY
}
check "gnu17 IS gcc's default for C"       "$(q gnu17 c)"    "True"
check "c90 is NOT gcc's default for C"     "$(q c90 c)"      "False"
check "a standard the compiler rejects is NOT the default (fails closed)" "$(q nosuchstd c)" "False"
# The real cannot-ask path: nowhere to run the compiler. It must answer None, so the cause stays put.
check "with nowhere to ask, the answer is None, never 'same'" \
  "$(python3 - <<'PY'
import importlib.util
spec = importlib.util.spec_from_file_location("rc", "tools/judge/resolve_checks.py")
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
ok, who = m._std_is_the_default("/nonexistent-dir-for-this-test", "gnu17", "c")
print(ok)
PY
)" "None"

# --- planted runs: the reference states no C standard and gnu++11 for C++ ---------------------------
# run <name> <the Bazel side's -std for a.c> : resolves the std check on a planted run whose
# reference compiles a.c with no -std and b.cc at gnu++11, and whose Bazel side keeps b.cc as it is.
run() {
  local d="$T/$1"
  rm -rf "$d"; mkdir -p "$d/judge" "$d/run"
  echo '{"upstream":"u","commit":"c","arm":"skill","workspace":"/tmp"}' > "$d/run/target.json"
  cat > "$d/judge/model.cmake.json" <<'JSON'
{"repo_root": "/x", "targets": {"t": {"actions": [
  {"mnemonic": "CppCompile", "arguments": ["-c", "a.c"], "inputs": ["a.c"]},
  {"mnemonic": "CppCompile", "arguments": ["-std=gnu++11", "-c", "b.cc"], "inputs": ["b.cc"]}]}}}
JSON
  cat > "$d/judge/model.bazel.json" <<JSON
{"repo_root": "/x", "targets": {"t": {"actions": [
  {"mnemonic": "CppCompile", "arguments": ["-std=$2", "-c", "a.c"], "inputs": ["a.c"]},
  {"mnemonic": "CppCompile", "arguments": ["-std=gnu++11", "-c", "b.cc"], "inputs": ["b.cc"]}]}}}
JSON
  cat > "$d/judge/causes.v.json" <<JSON
{"run": "x", "variant": "v", "errors": 1,
 "causes": [{"cause": "std", "title": "language standard", "class": "benign",
             "why": "check: the project's own -std comes after the toolchain's",
             "avoidability": "inherited", "errors": 1, "tokens": {"-std=$2": 1},
             "sides": ["bazel"], "examples": []}],
 "by_class": {"benign": 1}}
JSON
  python3 tools/judge/resolve_checks.py "$d" --variant v --out "$d.json" > /dev/null 2>&1
}
# The compiler's own default for C, asked of the compiler, so that the test follows the machine's gcc.
case "$(gcc -dM -E -x c /dev/null 2>/dev/null | awk '$2 == "__STDC_VERSION__" {print $3}')" in
  201112L) DEF=gnu11 ;; 201710L) DEF=gnu17 ;; 202311L) DEF=gnu23 ;; *) DEF=gnu17 ;; esac
[ "$DEF" = gnu11 ] && OTHER=gnu17 || OTHER=gnu11

run stated-default "$DEF"
check "the compiler's default for C, stated explicitly, is not elevated" "$(v "$T/stated-default.json" verdict)" "confirmed"
check "and the cause stays benign" "$(v "$T/stated-default.json" class_after)" "benign"
check "the reference's C++ standard is not attributed to C" \
  "$(python3 -c "
import json; d=json.load(open('$T/stated-default.json'))['checks']['std']['detail']
print(\"{'c++': ['-std=gnu++11']}\" in d)")" "True"
check "the record names the compiler that answered" \
  "$(python3 -c "
import json; print('gcc' in json.load(open('$T/stated-default.json'))['checks']['std']['detail'])")" "True"

# --- a genuinely different standard must still elevate --------------------------------------------
run stated-other "$OTHER"
check "a C standard that is not the compiler's default IS still elevated, though the reference states a C++ one" \
  "$(v "$T/stated-other.json" class_after)" "behavioral"

mkdir -p "$T/run/judge" "$T/run/run"
echo '{"upstream":"u","commit":"c","arm":"skill","workspace":"/tmp"}' > "$T/run/run/target.json"
cat > "$T/run/judge/model.cmake.json" <<'JSON'
{"repo_root": "/x", "targets": {"t": {"actions": [
  {"mnemonic": "CppCompile", "arguments": ["-std=gnu++11", "-c", "a.cc"], "inputs": ["a.cc"]}]}}}
JSON
cat > "$T/run/judge/model.bazel.json" <<'JSON'
{"repo_root": "/x", "targets": {"t": {"actions": [
  {"mnemonic": "CppCompile", "arguments": ["-std=gnu++20", "-c", "a.cc"], "inputs": ["a.cc"]}]}}}
JSON
cat > "$T/run/judge/causes.v.json" <<'JSON'
{"run": "x", "variant": "v", "errors": 1,
 "causes": [{"cause": "std", "title": "language standard", "class": "benign",
             "why": "check: the project's own -std comes after the toolchain's",
             "avoidability": "inherited", "errors": 1, "tokens": {"-std=gnu++20": 1},
             "sides": ["bazel"], "examples": []}],
 "by_class": {"benign": 1}}
JSON
python3 tools/judge/resolve_checks.py "$T/run" --variant v --out "$T/real.json" > /dev/null 2>&1
check "a C++ standard the reference never uses IS still elevated" \
  "$(v "$T/real.json" class_after)" "behavioral"

[ "$fail" = 0 ] && echo "test_explicit_std: PASS" || { echo "test_explicit_std: FAIL"; exit 1; }
