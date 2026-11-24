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

# path_identity.sh: a path counts as the pinned commit's file only if every symlink on its way is too.
#
#   bash tools/judge/tests/test_path_identity.sh
#
# WHY. The first check read only the named path and its final realpath. An outside review
# reproduced the gap: tracked `cc -> middle -> original`; re-point only `middle` at another tracked
# file and `cc` reads other bytes, yet both ends are unmodified. That case, a symlinked parent
# directory, and escapes from the checkout, each against a clean control.
set -uo pipefail
cd "$(dirname "$0")/../../.."
S=$PWD/tools/judge/path_identity.sh
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mk(){ rm -rf "$T/r"; mkdir -p "$T/r/real" "$T/r/other"; cd "$T/r"; git init -q; git config user.email t@t; git config user.name t
  echo original > original; echo alternative > alternative; echo a > real/f; echo b > other/f
  ln -s original middle; ln -s middle cc; ln -s real dirlink; ln -s ../outside escape
  git add -A; git commit -qm pin; C=$(git rev-parse HEAD); cd - >/dev/null; }
fail=0
t(){ (cd "$T/r" && bash "$S" "$C" "$2"); r=$?; if [ "$r" = "$3" ]; then echo "ok    $1"; else echo "FAIL  $1 (exit $r, wanted $3)"; fail=1; fi; }
mk; t "CONTROL: clean chain cc -> middle -> original" cc 0
mk; t "CONTROL: a plain tracked file" original 0
mk; echo changed >> "$T/r/original"; t "the endpoint modified" cc 1
mk; (cd "$T/r" && ln -sfn alternative middle); t "only the INTERMEDIATE link re-pointed (the reviewer's case)" cc 1
mk; t "CONTROL: through a symlinked parent directory" dirlink/f 0
mk; (cd "$T/r" && ln -sfn other dirlink); t "the symlinked parent directory re-pointed" dirlink/f 1
mk; t "a link that leaves the checkout" escape 1
mk; t "a path that climbs out with .." ../x 1
mk; echo new > "$T/r/untracked"; t "an untracked file" untracked 1
mk; (cd "$T/r" && ln -s loop2 loop1 && ln -s loop1 loop2 && git add loop1 loop2 && git commit -qm loops); C=$(cd "$T/r" && git rev-parse HEAD); t "a symlink loop" loop1 1
[ $fail -eq 0 ] && echo "all pass" || exit 1
