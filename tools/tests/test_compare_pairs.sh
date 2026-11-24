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

# tools/compare_runs.py --pairs puts a project's two arms in one row. new_run.sh names a no-skill
# run's manifest target `<target>-noskill`, and the tool once grouped by that name, so no pair ever
# shared a row. Planted: a pair as new_run.sh writes it (target names "thing" and "thing-noskill").
# Control: a skill-arm run of a project whose own name ends in -noskill keeps its name.
set -uo pipefail
LAB=$(cd "$(dirname "$(readlink -f "$0")")/../.." && pwd -P)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export A2B_LAB_CONF="$T/conf"; unset A2B_RECORDS_ROOT
"$LAB/tools/lab_setting.sh" --init-records "$T/rec" >/dev/null
printf 'A2B_RECORDS_ROOT=%s\n' "$T/rec" > "$T/conf"
cd "$T/rec"; fail=0
ok(){ echo "ok: $1"; }; bad(){ echo "FAIL: $1"; fail=1; }

mkrun(){  # mkrun NNN-slug TARGET_NAME ARM VERDICT
  mkdir -p "runs/$1/run"
  printf -- '---\nrun: "%s"\ntarget:\n  name: "%s"\narm: %s\nstatus: complete\n---\n' "${1%%-*}" "$2" "$3" > "runs/$1/MANIFEST.md"
  printf -- '---\noutcome:\n  rebuild_from_record: pass\n---\n' > "runs/$1/RESULTS.md"
  printf '{"verdict": "%s"}\n' "$4" > "runs/$1/run/isolation.json"
  echo '{}' > "runs/$1/run/target.json"
}
mkrun 001-thing          thing          skill    LOADED
mkrun 002-thing-noskill  thing-noskill  no-skill CLEAN
mkrun 003-odd-noskill    odd-noskill    skill    LOADED

out=$(python3 tools/compare_runs.py --pairs --format csv 2>/dev/null)
row=$(printf '%s\n' "$out" | awk -F, '$1 == "thing"')
[ "$(printf '%s\n' "$row" | cut -d, -f2,3)" = "1,1" ] && ok "the pair shares one row: 1 skill run, 1 no-skill run" \
  || bad "the pair does not share a row; --pairs printed: $out"
printf '%s\n' "$out" | awk -F, '$1 == "thing-noskill"' | grep -q . && bad "a row named thing-noskill remains" || ok "no row is named for the arm"
printf '%s\n' "$out" | awk -F, '$1 == "odd-noskill" && $2 == 1' | grep -q . && ok "control: a skill run of a project named odd-noskill keeps its name" \
  || bad "control: the skill run of odd-noskill lost its name; printed: $out"

[ $fail -eq 0 ] && echo "PASS" || { echo "FAILED"; exit 1; }
