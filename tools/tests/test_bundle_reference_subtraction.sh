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

# make_bundle.sh must subtract what the project's OWN build and test run does to its tree, as the reference
# store shows it, and keep everything else as agent work (the operator's rulings, first for untracked files,
# later for tracked ones).
#
#   bash tools/tests/test_bundle_reference_subtraction.sh
#
# The fixture: upstream tracks keep.txt and del.txt. The reference store's "test run" modifies keep.txt,
# deletes del.txt and generates gen.json. The agent writes BUILD.bazel and ran the same tests.
#   PLANTED: the agent's tree has exactly the reference's mutations -> the patch holds BUILD.bazel only.
#   CONTROL: the agent changed keep.txt DIFFERENTLY -> that change is kept.
set -uo pipefail
LAB=$(cd "$(dirname "$0")/../.." && pwd); cd "$LAB"; AS=tools/runner/as_runner.sh; fail=0
ok(){ echo "ok: $1"; }; bad(){ echo "FAIL: $1"; fail=1; }
ID=bundletest0000000000000a; R=/home/runner/t/bundletest-sub; S=/home/runner/t/ref-$ID
for p in "$R" "$S"; do [ ! -e "$p" ] || { echo "SKIP: $p exists"; exit 2; }; done
T=$(mktemp -d)
trap 'for p in "$R" "$S"; do "$AS" /home/runner -- bash -c "chmod -R u+rwX $p 2>/dev/null; rm -rf $p/*" 2>/dev/null; rm -rf "$p" 2>/dev/null; done; rm -rf "$T"' EXIT
export GIT_CONFIG_COUNT=2 GIT_CONFIG_KEY_0=user.email GIT_CONFIG_VALUE_0=t@t GIT_CONFIG_KEY_1=user.name GIT_CONFIG_VALUE_1=t
git init -q -b main "$T/up" && (cd "$T/up" && echo base > keep.txt && echo base > del.txt && git add . && git commit -qm up)
SHA=$(git -C "$T/up" rev-parse HEAD)
install -d -m 2770 "$R" "$S"; cp -r "$T/up/.git" "$R/up.git"; chmod -R g+rX "$R"
"$AS" "$R" -- bash -c 'set -e; cp -r up.git u2 && rm -rf up.git && mv u2 up.git && git clone -q up.git ws' > /dev/null 2>&1 || { echo "SKIP: fixture"; exit 2; }
"$AS" "$S" -- bash -c "git clone -q $R/up.git ref && cd ref && echo post-test > keep.txt && rm del.txt && echo '{}' > gen.json" || { echo "SKIP: store"; exit 2; }
mklab(){ rm -rf "$T/lab"; mkdir -p "$T/lab/tools/runner" "$T/lab/runs/999-t/run" "$T/lab/runs/999-t/judge/reference"
         cp tools/make_bundle.sh tools/lab_env.sh tools/lab_setting.sh "$T/lab/tools/"; cp tools/runner/as_runner.sh "$T/lab/tools/runner/"
         : > "$T/lab/.a2b-records"   # the scratch lab is its own records root (tools/lab_env.sh)
         ln -sfn "$R/ws" "$T/lab/runs/999-t/target"; echo "{\"commit\": \"$SHA\"}" > "$T/lab/runs/999-t/run/target.json"
         echo "{\"store_id\": \"$ID\"}" > "$T/lab/runs/999-t/judge/reference/reference.json"; }
files(){ grep '^diff --git' "$1" | sed 's|^diff --git a/\([^ ]*\) .*|\1|' | LC_ALL=C sort | tr '\n' ' '; }

"$AS" "$R/ws" -- bash -c "echo b > BUILD.bazel && echo post-test > keep.txt && rm del.txt && echo '{}' > gen.json"
mklab; out=$(cd "$T/lab" && bash tools/make_bundle.sh runs/999-t 2>&1); rc=$?
[ $rc -eq 0 ] && [ "$(files "$T/lab/runs/999-t/migration.patch")" = "BUILD.bazel " ] \
  && ok "PLANTED: the reference's own test-run mutations (a modified and a deleted tracked file, a generated one) are subtracted" \
  || bad "planted: rc=$rc files: $(files "$T/lab/runs/999-t/migration.patch" 2>/dev/null) $out"

"$AS" "$R/ws" -- bash -c "echo agent-change > keep.txt"
mklab; out=$(cd "$T/lab" && bash tools/make_bundle.sh runs/999-t 2>&1); rc=$?
[ $rc -eq 0 ] && [ "$(files "$T/lab/runs/999-t/migration.patch")" = "BUILD.bazel keep.txt " ] && printf '%s' "$out" | grep -q "kept (tracked" \
  && ok "CONTROL: a tracked file the agent changed differently is kept, and reported" \
  || bad "control: rc=$rc files: $(files "$T/lab/runs/999-t/migration.patch" 2>/dev/null) $out"
[ "$fail" -eq 0 ] && echo "test_bundle_reference_subtraction: PASS" || echo "test_bundle_reference_subtraction: FAIL"
exit "$fail"
