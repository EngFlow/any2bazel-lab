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

# tools/make_bundle.sh on a blender-shaped fixture, through BOTH of its branches: a live runner-owned
# workspace (/home/runner/...) and a holding copy owned by the owner. The fixture has a git-lfs asset
# and an `update = none` submodule (lib/linux_x64); the "agent" writes top-level Bazel files, a nested
# .github/workflows/bazel-linux.yml (what two runs lost), a BUILD.bazel INSIDE the
# submodule, and top-level parity artifacts that must still be left out. Then it changes the LFS asset.
# Controls: an unchanged LFS file makes no diff; an untouched workspace is "nothing to bundle".
set -uo pipefail
LAB=$(cd "$(dirname "$0")/../.." && pwd); cd "$LAB"; AS=tools/runner/as_runner.sh; fail=0
ok(){ echo "ok: $1"; }; bad(){ echo "FAIL: $1"; fail=1; }
R=/home/runner/t/bundletest-mb; [ ! -e "$R" ] || { echo "SKIP: $R exists"; exit 2; }
T=$(mktemp -d)
trap '"$AS" /home/runner -- bash -c "chmod -R u+rwX $R 2>/dev/null; rm -rf $R/*" 2>/dev/null; rm -rf "$R" "$T" 2>/dev/null' EXIT
export GIT_CONFIG_COUNT=3 GIT_CONFIG_KEY_0=protocol.file.allow GIT_CONFIG_VALUE_0=always \
       GIT_CONFIG_KEY_1=user.email GIT_CONFIG_VALUE_1=t@t GIT_CONFIG_KEY_2=user.name GIT_CONFIG_VALUE_2=t
git init -q -b main "$T/lib" && (cd "$T/lib" && echo "int foo(void);" > foo.h && git add . && git commit -qm lib)
git clone -q --bare "$T/lib" "$T/lib.git"
git init -q -b main "$T/up" && (cd "$T/up" && git lfs install --local >/dev/null && git lfs track "*.blend" >/dev/null &&
  head -c 20000 /dev/urandom > startup.blend && printf 'project(p C)\n' > CMakeLists.txt &&
  git submodule add -q "file://$T/lib.git" lib/linux_x64 &&
  git config -f .gitmodules submodule.lib/linux_x64.url "file://$R/lib.git" && git config -f .gitmodules submodule.lib/linux_x64.update none &&
  git add -A && git commit -qm up) || { echo "SKIP: could not build the upstream fixture"; exit 2; }
git init -q --bare -b main "$T/up.git"; (cd "$T/up" && git push -q "file://$T/up.git" main)
SHA=$(git -C "$T/up" rev-parse HEAD)
install -d -m 2770 "$R"; cp -r "$T/lib.git" "$T/up.git" "$R/"; chmod -R g+rX "$R"
"$AS" "$R" -- bash -c 'set -e; cp -r up.git r-up.git; cp -r lib.git r-lib.git; rm -rf up.git lib.git; mv r-up.git up.git; mv r-lib.git lib.git
  L=(-c protocol.file.allow=always -c filter.lfs.smudge="git-lfs smudge -- %f" -c filter.lfs.process="git-lfs filter-process" -c filter.lfs.required=true -c filter.lfs.clean="git-lfs clean -- %f")
  git "${L[@]}" clone -q file://$PWD/up.git ws && cd ws && git config filter.lfs.process "git-lfs filter-process" && git config filter.lfs.required true && git config filter.lfs.clean "git-lfs clean -- %f" && git config filter.lfs.smudge "git-lfs smudge -- %f"
  git -c protocol.file.allow=always submodule update -q --init --checkout lib/linux_x64' > "$T/fixture.log" 2>&1 \
  || { echo "SKIP: could not build the runner-side fixture:"; tail -6 "$T/fixture.log"; exit 2; }
"$AS" "$R/ws" -- bash -c 'head -c 100 startup.blend | grep -q git-lfs' && { echo "SKIP: fixture holds an LFS pointer, not content"; exit 2; }

mklab(){ rm -rf "$T/lab"; mkdir -p "$T/lab/tools/runner" "$T/lab/runs/999-t/run"; cp tools/make_bundle.sh tools/lab_env.sh tools/lab_setting.sh "$T/lab/tools/"; cp tools/runner/as_runner.sh "$T/lab/tools/runner/"
         : > "$T/lab/.a2b-records"   # the scratch lab is its own records root (tools/lab_env.sh)
         ln -sfn "$1" "$T/lab/runs/999-t/target"; echo "{\"commit\": \"$SHA\"}" > "$T/lab/runs/999-t/run/target.json"; }
files(){ grep '^diff --git' "$1" | sed 's|^diff --git a/\([^ ]*\) .*|\1|' | LC_ALL=C sort | tr '\n' ' '; }

# Control: an untouched workspace.
mklab "$R/ws"; out=$(cd "$T/lab" && bash tools/make_bundle.sh runs/999-t 2>&1); rc=$?
[ $rc -ne 0 ] && printf '%s' "$out" | grep -q "nothing to bundle" && ok "control: untouched LFS workspace -> nothing to bundle (the LFS file makes no diff)" || bad "untouched: rc=$rc $out"

# The agent's work.
"$AS" "$R/ws" -- bash -c 'mkdir -p .github/workflows bazel-out && echo m > MODULE.bazel && echo b > BUILD.bazel && echo w > .github/workflows/bazel-linux.yml &&
  echo "cc_import(name=\"foo\")" > lib/linux_x64/BUILD.bazel && echo "{}" > diff.json && echo x > bazel-out/junk'
mklab "$R/ws"; out=$(cd "$T/lab" && bash tools/make_bundle.sh runs/999-t 2>&1); rc=$?
P="$T/lab/runs/999-t"
[ $rc -eq 0 ] && ok "live branch: exit 0 on an LFS target (was 128)" || bad "live: rc=$rc $out"
[ "$(files "$P/migration.patch")" = ".github/workflows/bazel-linux.yml BUILD.bazel MODULE.bazel " ] && ok "live: the patch holds exactly the agent's top-level and nested files" || bad "live patch files: $(files "$P/migration.patch")"
grep -q "lib/linux_x64/BUILD.bazel" "$P/migration-submodules.patch" 2>/dev/null && ok "live: the file INSIDE the submodule is captured (migration-submodules.patch)" || bad "live: submodule file not captured"
python3 -c "import json,sys;d=json.load(open('$P/migration-extra.json'));sys.exit(0 if d['submodule_changes']['files']==['lib/linux_x64/BUILD.bazel'] and d['lfs_changes'] is None else 1)" && ok "live: migration-extra.json lists it, and no LFS change" || bad "live: extra json wrong: $(cat "$P/migration-extra.json" 2>/dev/null)"
cp "$P/migration.patch" "$T/live.patch"; cp "$P/migration-submodules.patch" "$T/live-sub.patch"

# The agent changes the LFS asset: its new bytes must be kept beside the bundle.
"$AS" "$R/ws" -- bash -c 'head -c 500 /dev/urandom >> startup.blend'
want=$("$AS" "$R/ws" -- sha256sum startup.blend | cut -c1-64)
mklab "$R/ws"; out=$(cd "$T/lab" && bash tools/make_bundle.sh runs/999-t 2>&1); rc=$?
got=$(tar -xOf "$P/migration-lfs.tar" startup.blend 2>/dev/null | sha256sum | cut -c1-64)
[ $rc -eq 0 ] && [ "$got" = "$want" ] && ok "a changed LFS file's real bytes are in migration-lfs.tar (the bundle holds only its pointer)" || bad "lfs bytes: rc=$rc got=$got want=$want"

# Holding branch: the same workspace as an owner-owned copy.
mkdir -p "$T/hold"; "$AS" "$R" -- tar -C "$R" -cf - ws | tar -x -C "$T/hold"
mklab "$T/hold/ws"; out=$(cd "$T/lab" && bash tools/make_bundle.sh runs/999-t 2>&1); rc=$?
[ $rc -eq 0 ] && [ "$(files "$P/migration.patch")" = ".github/workflows/bazel-linux.yml BUILD.bazel MODULE.bazel startup.blend " ] \
  && ok "holding branch: the same files, plus the changed LFS pointer" || bad "holding: rc=$rc files: $(files "$P/migration.patch") $out"
cmp -s "$P/migration-submodules.patch" "$T/live-sub.patch" && ok "holding branch: the same submodule patch" || bad "holding: submodule patch differs"

# verify_backup.sh on that record: the extra artifacts are checked, and a tampered one fails.
cp tools/verify_backup.sh "$T/lab/tools/"; printf 'status: complete\n' > "$P/MANIFEST.md"
python3 -c "import json;p='$P/run/target.json';d=json.load(open(p));d['upstream']='file://$T/up.git';json.dump(d,open(p,'w'))"
vb=$(cd "$T/lab" && A2B_ONLY_RUN=999-t bash tools/verify_backup.sh 2>&1); rc=$?
[ $rc -eq 0 ] && printf '%s' "$vb" | grep -q "agree=yes extra=ok" && ok "verify_backup: bundle and patch agree, and the extra artifacts check out" || bad "verify_backup: rc=$rc $vb"
echo junk > "$T/junk"; tar -rf "$P/migration-lfs.tar" -C "$T" junk
vb=$(cd "$T/lab" && A2B_ONLY_RUN=999-t bash tools/verify_backup.sh 2>&1); rc=$?
[ $rc -ne 0 ] && printf '%s' "$vb" | grep -q "extra=FAILED(lfs-tar)" && ok "verify_backup: a tampered migration-lfs.tar fails" || bad "tampered lfs tar passed: rc=$rc $vb"

[ "$fail" -eq 0 ] && echo "test_make_bundle_lfs_submodules: PASS" || echo "test_make_bundle_lfs_submodules: FAIL"
exit "$fail"
