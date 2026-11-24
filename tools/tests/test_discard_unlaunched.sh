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

# tools/runner/discard_unlaunched.sh on scratch run 993: a run whose number was allocated and which
# never got a manifest is recorded as abandoned and its runner-side directories are removed, read-only
# entries included. It must REFUSE, and delete nothing, a run that was launched and a run that has a
# manifest; and it must not run without a reason to record.
set -uo pipefail
LAB=$(cd "$(dirname "$0")/../.." && pwd); cd "$LAB"; AS=tools/runner/as_runner.sh; fail=0
ok(){ echo "ok: $1"; }; bad(){ echo "FAIL: $1"; fail=1; }
W=/home/runner/w/993; T=/home/runner/t/993
for d in "$W" "$T"; do [ ! -e "$d" ] || { echo "SKIP: $d exists"; exit 2; }; done
tools/runner/runner_home.sh check >/dev/null 2>&1 || { echo "SKIP: the runner home is not at its baseline"; exit 2; }
S=$(mktemp -d); export A2B_DISCARD_TEST_ROOT="$S"
trap '"$AS" "$W" -- bash -c "chmod -R u+rwX . ; rm -rf repo" 2>/dev/null; "$AS" "$T" -- bash -c "chmod -R u+rwX . ; rm -rf cache tmp xdg" 2>/dev/null; rmdir "$W" "$T" 2>/dev/null; rm -rf "$S"' EXIT
setup(){  # what new_run.sh leaves when it refuses after the clone: a tree, a seeded cache with read-only entries, no manifest
  install -d -m 2770 "$W" "$T"
  "$AS" "$W" -- bash -c 'mkdir -p repo/.git/objects/ab && echo x > repo/.git/objects/ab/cd && chmod 444 repo/.git/objects/ab/cd && chmod 555 repo/.git/objects/ab && echo a > repo/a.c'
  "$AS" "$T" -- bash -c 'mkdir -p cache/bazelisk/downloads/sha256 tmp xdg/config && echo b > cache/bazelisk/downloads/sha256/bazel && chmod 555 cache/bazelisk/downloads/sha256'
  D="$S/runs/993-t"; rm -rf "$D"; mkdir -p "$D/run"; ln -sfn "$W/repo" "$D/target"; }
present(){ "$AS" /home/runner -- test -e "$W/repo/a.c" && "$AS" /home/runner -- test -e "$T/cache/bazelisk/downloads/sha256/bazel"; }

setup
out=$(tools/runner/discard_unlaunched.sh "$D" 2>&1); rc=$?
[ $rc -eq 2 ] && present && [ ! -e "$D/run/abandoned.json" ] && ok "without a reason it stops and deletes nothing" || bad "no reason given: rc=$rc $(printf '%s' "$out" | tail -1)"

: > "$D/run/started_at"
out=$(tools/runner/discard_unlaunched.sh "$D" "test" 2>&1); rc=$?
[ $rc -eq 1 ] && printf '%s' "$out" | grep -q "was launched" && present && [ ! -e "$D/run/abandoned.json" ] \
  && ok "a run that was launched is refused, nothing deleted, nothing recorded" || bad "launched run: rc=$rc $(printf '%s' "$out" | tail -1)"
rm -f "$D/run/started_at"

printf -- '---\nstatus: planned\n---\n' > "$D/MANIFEST.md"
out=$(tools/runner/discard_unlaunched.sh "$D" "test" 2>&1); rc=$?
[ $rc -eq 1 ] && printf '%s' "$out" | grep -q "has a manifest" && present && [ ! -e "$D/run/abandoned.json" ] \
  && ok "a run with a manifest is refused and sent to to_holding.sh" || bad "run with a manifest: rc=$rc $(printf '%s' "$out" | tail -1)"
rm -f "$D/MANIFEST.md"

out=$(tools/runner/discard_unlaunched.sh "$D" 'Bazel files in the tree: "BUILD" at the root' 2>&1); rc=$?
[ $rc -eq 0 ] && ok "an unlaunched run with no manifest is discarded" || bad "discard: rc=$rc $(printf '%s' "$out" | tail -3)"
[ "$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["why"])' "$D/run/abandoned.json" 2>/dev/null)" = 'Bazel files in the tree: "BUILD" at the root' ] \
  && ok "the reason is recorded exactly in run/abandoned.json" || bad "abandoned.json: $(cat "$D/run/abandoned.json" 2>&1 | head -3)"
[ ! -e "$W" ] && [ ! -e "$T" ] && ok "both runner-side directories are gone, read-only entries included" || bad "left behind: $(ls -d "$W" "$T" 2>/dev/null | tr '\n' ' ')"
[ ! -L "$D/target" ] && ok "the dangling target link is removed" || bad "target link left"

out=$(tools/runner/discard_unlaunched.sh "$D" 2>&1); rc=$?
[ $rc -eq 0 ] && printf '%s' "$out" | grep -q "already recorded" && ok "run again, it changes nothing and says so" || bad "second call: rc=$rc $(printf '%s' "$out" | tail -2)"

mkdir -p "$S/elsewhere/993-t/run"
out=$(tools/runner/discard_unlaunched.sh "$S/elsewhere/993-t" "test" 2>&1); rc=$?
[ $rc -eq 1 ] && printf '%s' "$out" | grep -q "is not runs/993-t of the records root" && [ ! -e "$S/elsewhere/993-t/run/abandoned.json" ] \
  && ok "a directory elsewhere that is only named like a run is refused" || bad "a look-alike directory: rc=$rc $(printf '%s' "$out" | tail -1)"
tools/runner/runner_home.sh check >/dev/null 2>&1 && ok "the runner's home still matches its baseline" || bad "the runner's home no longer matches its baseline"

[ "$fail" -eq 0 ] && echo "test_discard_unlaunched: PASS" || echo "test_discard_unlaunched: FAIL"
exit "$fail"
