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

# tools/runner/runner_home.sh on a scratch home (A2B_RUNNER_HOME_DIRECT=1), never the real one.
# Planted defects it must catch: a new top-level dot-dir (the ~/.bitcoin shape), a new file deep in
# ~/.cache (the qgis_ob shape), and a CHANGED baseline file (an agent editing ~/.bashrc). Controls: a
# clean home passes; excluded subtrees (.claude, w/, t/, .cache/bazelisk) may change freely; and the
# archive's copy is complete before anything is removed.
set -uo pipefail
LAB=$(cd "$(dirname "$0")/../.." && pwd)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export A2B_RUNNER_HOME="$T/home" A2B_RUNNER_HOME_STATE="$T/state" A2B_RUNNER_HOME_DIRECT=1
H=$A2B_RUNNER_HOME; RH="$LAB/tools/runner/runner_home.sh"; fail=0
ok(){ echo "ok: $1"; }; bad(){ echo "FAIL: $1"; fail=1; }

mkdir -p "$H"/{.config/go,.cache/bazelisk,.claude/projects,w,t}; echo a > "$H/.bashrc"; echo g > "$H/.config/go/env"
"$RH" check >/dev/null 2>&1; [ $? -ne 0 ] && ok "no baseline: check does not pass" || bad "check passed with no baseline"
"$RH" baseline >/dev/null
"$RH" check >/dev/null && ok "control: a clean home matches" || bad "clean home reported as differing"

# Excluded subtrees change freely.
mkdir -p "$H/w/077/repo" "$H/t/077" "$H/.claude/projects/x" "$H/.cache/bazelisk/downloads"; echo s > "$H/.claude.json"
"$RH" check >/dev/null && ok "control: .claude, w/, t/, .cache/bazelisk changes are ignored" || bad "an excluded subtree was reported"

# Planted: an added dot-dir, an added deep cache tree, a changed baseline file.
mkdir -p "$H/.bitcoin/wallets" "$H/.cache/qgis_ob/execroot"; echo w > "$H/.bitcoin/settings.json"; echo o > "$H/.cache/qgis_ob/execroot/f"
echo EDITED > "$H/.bashrc"
out=$("$RH" check 2>&1); rc=$?
[ $rc -eq 1 ] && ok "planted changes: check exits 1" || bad "check exited $rc on a dirty home"
for want in "ADDED	.bitcoin" "ADDED	.cache/qgis_ob" "CHANGED	.bashrc"; do
  printf '%s\n' "$out" | grep -qF "$want" && ok "reports: $want" || bad "missing from report: $want"
done
printf '%s\n' "$out" | grep -qF ".bitcoin/wallets" && bad "added paths not collapsed to their top-most new path" || ok "added paths collapsed to the top-most new path"

# Archive: added paths copied then removed; the changed file is copied and makes it exit 1.
"$RH" archive "$T/hold" >/dev/null 2>&1; rc=$?
[ $rc -eq 1 ] && ok "archive exits 1 while a baseline file is changed" || bad "archive exited $rc with a changed baseline file"
[ -f "$T/hold/runner-home/.bitcoin/settings.json" ] && [ -f "$T/hold/runner-home/.cache/qgis_ob/execroot/f" ] && ok "added paths copied to holding" || bad "added paths not in holding"
[ ! -e "$H/.bitcoin" ] && [ ! -e "$H/.cache/qgis_ob" ] && ok "added paths removed from the home" || bad "added paths still in the home"
[ "$(cat "$T/hold/runner-home/.changed/.bashrc" 2>/dev/null)" = EDITED ] && ok "changed file copied for a human" || bad "changed file not copied"
[ "$(cat "$H/.bashrc")" = EDITED ] && ok "changed file NOT silently reverted" || bad "changed file was touched"
echo a > "$H/.bashrc"
"$RH" check >/dev/null && ok "after the human revert, the home matches again" || bad "still differs after revert"

# The listing hashes files in batches and joins the hashes back by path: a name with a space, a link and
# an unreadable file must each keep their own line, and a change to the first must still be seen.
mkdir -p "$H/a dir"; echo one > "$H/a dir/a file"; ln -s .bashrc "$H/link"; echo x > "$H/locked"; chmod 000 "$H/locked"
"$RH" baseline >/dev/null
B="$A2B_RUNNER_HOME_STATE/baseline.tsv"
grep -qP '^a dir/a file\tf\t[0-9a-f]{64}$' "$B" && grep -qP '^link\tl\t\.bashrc$' "$B" && grep -qP '^locked\tf\t$' "$B" \
  && ok "baseline lines: a spaced name hashed, a link's target, an unreadable file with an empty id" || bad "baseline lines are not as expected: $(grep -P '^(a dir/a file|link|locked)\t' "$B" | tr '\n' '|')"
echo two > "$H/a dir/a file"
out=$("$RH" check 2>&1)
printf '%s\n' "$out" | grep -qF "CHANGED	a dir/a file" && ok "a changed file with a space in its name is reported" || bad "changed spaced-name file not reported"
chmod 600 "$H/locked"

[ "$fail" -eq 0 ] && echo "test_runner_home: PASS" || echo "test_runner_home: FAIL"
exit "$fail"
