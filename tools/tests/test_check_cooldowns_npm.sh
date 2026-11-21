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

# tools/cooldown/check_cooldowns.sh must not call the npm cooldown in force on the strength of .npmrc
# alone. Planted defect: a home whose .npmrc sets min-release-age = 7 and whose npm is 11.6.2, which
# accepts the setting and ignores it. Controls: 11.13.0 and a later version pass; no npm at all fails.
# A scratch home and a fake npm tree only; no real npm is run and nothing outside the temp dir is read
# for the lines checked.
set -uo pipefail
LAB=$(cd "$(dirname "$0")/../.." && pwd)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
CC="$LAB/tools/cooldown/check_cooldowns.sh"; fail=0
ok(){ echo "ok: $1"; }; bad(){ echo "FAIL: $1"; fail=1; }

fake_npm(){  # fake_npm DIR VERSION: a Node prefix laid out as nvm's, with npm at the given version
  mkdir -p "$1/bin" "$1/lib/node_modules/npm/bin"
  printf '{\n  "version": "%s",\n  "name": "npm"\n}\n' "$2" > "$1/lib/node_modules/npm/package.json"
  : > "$1/lib/node_modules/npm/bin/npm-cli.js"; chmod +x "$1/lib/node_modules/npm/bin/npm-cli.js"
  ln -sfn ../lib/node_modules/npm/bin/npm-cli.js "$1/bin/npm"
}
mkdir -p "$T/home"; echo "min-release-age=7" > "$T/home/.npmrc"
BASEPATH=/usr/bin:/bin

fake_npm "$T/old" 11.6.2
out=$(PATH="$T/old/bin:$BASEPATH" "$CC" "$T/home" 2>&1); rc=$?
printf '%s\n' "$out" | grep -q '^npm min-release-age|7 days$' && ok "control: the .npmrc line still reads 7 days" || bad ".npmrc line changed: $out"
printf '%s\n' "$out" | grep -q '^npm version|11.6.2 IGNORES' && ok "planted: npm 11.6.2 is reported as ignoring the setting" || bad "npm 11.6.2 not flagged: $out"
printf '%s\n' "$out" | grep '^npm version' | grep -q 'FIX:' && ok "the failure names a fix" || bad "no fix named"
[ $rc -ne 0 ] && ok "and the check exits non-zero" || bad "exit 0 with an npm that ignores the cooldown"

for v in 11.13.0 11.21.2 12.0.1; do
  fake_npm "$T/n$v" "$v"
  out=$(PATH="$T/n$v/bin:$BASEPATH" "$CC" "$T/home" 2>&1)   # exits 1 anyway: the scratch home has no Bazel registry
  printf '%s\n' "$out" | grep -q "^npm version|$v (obeys" && ok "control: npm $v passes" || bad "npm $v not accepted"
done

if PATH=$BASEPATH command -v npm >/dev/null 2>&1; then echo "ok: (a system npm is installed here, so the no-npm case cannot be staged)"
else
  out=$(PATH="$T/none:$BASEPATH" "$CC" "$T/home" 2>&1)
  printf '%s\n' "$out" | grep -q '^npm version|no npm found' && ok "no npm on PATH: reported, not passed over" || bad "a missing npm was not reported"
fi

# The runner's npm is the copy under the runner tool directory, whatever is on the caller's PATH.
mkdir -p "$T/srv"; fake_npm "$T/srv/node-v1" 11.6.2; ln -sfn node-v1 "$T/srv/node"
out=$(A2B_SRV="$T/srv" PATH="$T/n11.21.2/bin:$BASEPATH" "$CC" /home/runner 2>&1)
printf '%s\n' "$out" | grep -q '^npm version|11.6.2 IGNORES' \
  && ok "runner: the copy under the tool directory is the one checked" || bad "runner: the tool directory's npm was not the one checked"

[ "$fail" -eq 0 ] && echo "test_check_cooldowns_npm: PASS" || echo "test_check_cooldowns_npm: FAIL"
exit "$fail"
