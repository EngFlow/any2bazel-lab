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

# tools/runner/init_submodules.sh on a local fixture shaped like blender: one ordinary submodule and one
# marked `update = none` (lib/linux_x64). Runs the real helper, no network, no run number.
set -uo pipefail
LAB=$(cd "$(dirname "$0")/../.." && pwd); H="$LAB/tools/runner/init_submodules.sh"; fail=0
ok(){ echo "ok: $1"; }; bad(){ echo "FAIL: $1"; fail=1; }
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export GIT_CONFIG_COUNT=3 GIT_CONFIG_KEY_0=protocol.file.allow GIT_CONFIG_VALUE_0=always \
       GIT_CONFIG_KEY_1=user.email GIT_CONFIG_VALUE_1=t@t GIT_CONFIG_KEY_2=user.name GIT_CONFIG_VALUE_2=t
for s in a big; do git init -q -b main "$T/$s" && (cd "$T/$s" && echo "$s" > f.txt && git add . && git commit -qm "$s"); done
git init -q -b main "$T/up" && (cd "$T/up" && echo up > u.txt && git add . && git commit -qm up &&
  git submodule add -q "$T/a" vendor/a && git submodule add -q "$T/big" lib/linux_x64 &&
  git config -f .gitmodules submodule.lib/linux_x64.update none && git add -A && git commit -qm subs)
fresh(){ rm -rf "$T/ws"; git clone -q "$T/up" "$T/ws"; }

fresh; (cd "$T/ws" && git submodule update --init --recursive -q) 2>/dev/null
[ -z "$(ls -A "$T/ws/lib/linux_x64")" ] && ok "the defect: plain --init --recursive leaves the update=none submodule EMPTY" || bad "fixture: update=none was populated by a plain init"

fresh; out=$(cd "$T/ws" && bash "$H" all 2>&1); rc=$?
[ $rc -eq 0 ] && [ -f "$T/ws/vendor/a/f.txt" ] && ok "all: exit 0, the ordinary submodule populated" || bad "all: rc=$rc out=$out"
printf '%s' "$out" | grep -q "1 left empty (lib/linux_x64" && ok "all: says out loud that lib/linux_x64 was left empty" || bad "all: did not report the skipped submodule: $out"

fresh; out=$(cd "$T/ws" && bash "$H" lib/linux_x64 2>&1); rc=$?
[ $rc -eq 0 ] && [ -f "$T/ws/lib/linux_x64/f.txt" ] && ok "named path: the update=none submodule IS populated" || bad "named: rc=$rc out=$out"
[ -z "$(ls -A "$T/ws/vendor/a")" ] && ok "named path: an unnamed submodule is left alone (the tree is exactly what the spec says)" || bad "named: vendor/a was populated too"

fresh; out=$(cd "$T/ws" && bash "$H" lib/nope 2>&1); rc=$?
[ $rc -ne 0 ] && printf '%s' "$out" | grep -q "not a submodule" && ok "refuses a path that is not a submodule" || bad "undeclared path: rc=$rc"

fresh; mv "$T/big" "$T/big.gone"; out=$(cd "$T/ws" && bash "$H" lib/linux_x64 2>&1); rc=$?; mv "$T/big.gone" "$T/big"
[ $rc -ne 0 ] && ok "a submodule that cannot be fetched fails (exit $rc), not an empty success" || bad "unfetchable submodule reported success: $out"

rm -rf "$T/ws"; git clone -q "$T/a" "$T/ws"; out=$(cd "$T/ws" && bash "$H" all 2>&1); rc=$?
[ $rc -ne 0 ] && ok "refuses a repository with no .gitmodules" || bad "no .gitmodules accepted"

[ "$fail" -eq 0 ] && echo "test_init_submodules: PASS" || echo "test_init_submodules: FAIL"
exit "$fail"
