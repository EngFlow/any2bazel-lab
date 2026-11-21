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

# prepare_reference.sh must not record a reference that did not finish, and must
# find ctest's results wherever the build dir is. ref_steps_missing (tools/judge/lib.sh) is the
# check itself, exercised on the exact failure shapes; the junit placement is exercised with real
# cmake and ctest on a nested build dir, in the form the build script now uses.
set -uo pipefail
LAB=$(cd "$(dirname "$0")/../../.." && pwd); . "$LAB/tools/judge/lib.sh"; fail=0
ok(){ echo "ok: $1"; }; bad(){ echo "FAIL: $1"; fail=1; }
full=$'clone=0\nconfigure=0\nbuild=0\nctest_ran=8'

[ -z "$(ref_steps_missing "$full" "" "" 0)" ] && ok "control: a complete build reports nothing missing" || bad "complete build flagged: $(ref_steps_missing "$full" "" "" 0)"
[ -z "$(ref_steps_missing $'clone=0\nsetup=0\nconfigure_cmd=0\nconfigure=0\nbuild=0' "s" "c" 0)" ] && ok "control: setup and configure_cmd present when asked for" || bad "setup/confcmd complete flagged"
m=$(ref_steps_missing "" "" "" 125); [[ "$m" == *"clone configure build"* && "$m" == *"exited 125"* ]] && ok "container never started (RC empty, exit 125): every step missing, and the exit named" || bad "empty RC: '$m'"
m=$(ref_steps_missing $'clone=0\nconfigure=0' "" "" 137); [[ "$m" == *" build"* && "$m" == *"exited 137"* ]] && ok "build killed mid-way (no build= line, exit 137): flagged" || bad "killed build: '$m'"
m=$(ref_steps_missing $'clone=0\nconfigure=0\nbuild=0' "git submodule update --init" "" 0); [[ "$m" == *setup* ]] && ok "a setup that was asked for but never reported: flagged" || bad "missing setup: '$m'"
m=$(ref_steps_missing "$full" "" "" 1); [[ "$m" == *"exited 1"* ]] && ok "every step reported but the script exited non-zero: flagged" || bad "nonzero exit: '$m'"

# junit placement: the build script's form, with a two-level build dir (yugabyte's shape).
grep -q -- '--output-junit "$top/ctest.xml"' "$LAB/tools/judge/prepare_reference.sh" && ok "prepare_reference.sh writes junit to \$top (the store), not ../../" || bad "prepare_reference.sh junit form changed"
if command -v cmake >/dev/null && command -v ctest >/dev/null; then
  T=$(mktemp -d); trap 'rm -rf "$T"' EXIT; mkdir -p "$T/store/ref"
  printf 'cmake_minimum_required(VERSION 3.20)\nproject(p NONE)\nenable_testing()\nadd_test(NAME t COMMAND true)\n' > "$T/store/ref/CMakeLists.txt"
  ( cd "$T/store" && top=$PWD && cd ref && build=build/release-clang21-dynamic-ninja &&
    cmake -S . -B "$build" >/dev/null 2>&1 && (cd "$build" && ctest --output-junit "$top/ctest.xml" >/dev/null 2>&1) )
  [ -s "$T/store/ctest.xml" ] && ok "nested build dir: ctest.xml lands in the store, where prepare_reference.sh reads it" || bad "nested build dir: no ctest.xml in the store"
else echo "note: cmake/ctest not on this host; junit placement checked by form only"; fi

[ "$fail" -eq 0 ] && echo "test_reference_steps: PASS" || echo "test_reference_steps: FAIL"
exit "$fail"
