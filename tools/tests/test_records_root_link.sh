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

# The tools and the records are two directories, joined by a `tools` link in the records root
# (tools/lab_setting.sh --init-records, tools/lab_env.sh). What must hold:
#   - a tool that creates records, started from the tools' own checkout, creates them in the records
#     root and nothing beside the tools;
#   - the same tool started in the records root, through the link, does the same;
#   - with no records root set, or a records root that lacks the link, it refuses and says why;
#   - the tools that only need to know where records are (--locate) get the records root when there is
#     one and their own root when there is not, and never fail;
#   - the Python tools follow the same rule, and the index builder and the validator refuse with no
#     records root instead of reporting on nothing.
# Scratch directories and a scratch settings file only.
set -uo pipefail
CK=$(cd "$(dirname "$(readlink -f "$0")")/../.." && pwd -P)     # the tools' real checkout, however this was reached
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export A2B_LAB_CONF="$T/conf"; unset A2B_RECORDS_ROOT A2B_RUNS_DIR
fail=0; ok(){ echo "ok: $1"; }; bad(){ echo "FAIL: $1"; fail=1; }
had_runs=0; [ -e "$CK/runs" ] && had_runs=1

: > "$T/conf"
out=$(cd "$CK" && tools/alloc_run_number.sh nolink 2>&1) && bad "allocated a run with no records root set: $out" \
  || { case "$out" in *"no records root is set"*) ok "no records root: refused, and says so" ;; *) bad "no records root: refused, but said '$out'" ;; esac; }
[ "$had_runs" = 1 ] || [ ! -e "$CK/runs" ] && ok "and nothing was created beside the tools" || bad "runs/ appeared in the tools' checkout"

"$CK/tools/lab_setting.sh" --init-records "$T/rec" >/dev/null; echo "A2B_RECORDS_ROOT=$T/rec" > "$T/conf"
[ "$T/rec/tools" -ef "$CK/tools" ] && grep -qxF /tools "$T/rec/.gitignore" && ok "--init-records links tools/ into the records root and ignores the link" || bad "--init-records left no link or no ignore line"

out=$(cd "$CK" && tools/alloc_run_number.sh fromcheckout 2>&1)
[ -d "$T/rec/runs/001-fromcheckout" ] && ok "started from the checkout: the run is created in the records root ($out)" || bad "started from the checkout: $out"
[ "$had_runs" = 1 ] || [ ! -e "$CK/runs" ] && ok "and nothing was created beside the tools" || bad "runs/ appeared in the tools' checkout"
out=$(cd "$T/rec" && tools/alloc_run_number.sh fromrecords 2>&1)
[ -d "$T/rec/runs/002-fromrecords" ] && ok "started in the records root, through the link: the next run is created there" || bad "started in the records root: $out"

loc(){ (cd "$1" && bash -c '. tools/lab_env.sh --locate; printf "%s|%s" "$LAB" "$A2B_LAB"'); }
[ "$(loc "$CK")" = "$T/rec|$CK" ] && ok "--locate from the checkout: LAB is the records root, A2B_LAB the checkout" || bad "--locate from the checkout: $(loc "$CK")"
[ "$(loc "$T/rec")" = "$T/rec|$CK" ] && ok "--locate from the records root: the same" || bad "--locate from the records root: $(loc "$T/rec")"
py(){ (cd "$1" && python3 -c 'import sys; sys.path.insert(0, "tools"); import runlib; print(runlib.ROOT)'); }
[ "$(py "$CK")" = "$T/rec" ] && [ "$(py "$T/rec")" = "$T/rec" ] && ok "the Python tools find the records root from either place" || bad "runlib.ROOT: '$(py "$CK")' and '$(py "$T/rec")'"

# A records root without the link (made by hand, or by an older --init-records).
mkdir "$T/bare"; : > "$T/bare/.a2b-records"; echo "A2B_RECORDS_ROOT=$T/bare" > "$T/conf"
out=$(cd "$CK" && tools/alloc_run_number.sh bare 2>&1) && bad "allocated in a records root with no tools link" \
  || { case "$out" in *"has no \`tools\` link"*"--init-records"*) ok "a records root without the link: refused, and names the command that makes it" ;; *) bad "no link: said '$out'" ;; esac; }
[ "$(loc "$CK")" = "$CK|$CK" ] && ok "--locate does not fail there: LAB falls back to the tool's own root" || bad "--locate without a link: $(loc "$CK")"
mkdir "$T/bare/tools"
out=$("$CK/tools/lab_setting.sh" --init-records "$T/bare" 2>&1) && bad "--init-records replaced a tools directory that was already there" \
  || { case "$out" in *"is not this checkout's tools"*) ok "--init-records will not replace a tools directory that is not the link" ;; *) bad "existing tools dir: said '$out'" ;; esac; }

: > "$T/conf"
for tool in build_index.py validate_runs.py; do
  out=$(cd "$CK" && python3 tools/$tool 2>&1) && bad "$tool reported on nothing, with no records root set" \
    || { case "$out" in *"no records root is set"*) ok "$tool with no records root: refused, and says so" ;; *) bad "$tool with no records root: said '$(printf '%s' "$out" | tail -1)'" ;; esac; }
done
[ "$had_runs" = 1 ] || [ ! -e "$CK/runs" ] && ok "and still nothing beside the tools" || bad "runs/ appeared in the tools' checkout"

[ "$fail" -eq 0 ] && echo "test_records_root_link: PASS" || echo "test_records_root_link: FAIL"
exit "$fail"
