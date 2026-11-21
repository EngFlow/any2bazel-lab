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

# tools/judge/results_header.py --write refreshes the measured fields of a results file that
# draft_results.py wrote. Two defects it had, found by following the runbook on a real pair:
#   - it read only a skill arm's numbers, so a NO-SKILL run's header came out "ran: false, config: own,
#     reason_not_run: TODO" although the judge had run;
#   - it replaced the author's classification of the judge's causes with the rule table's for the
#     agent's own config, which is empty when that config has 0 errors, and the validator then fails a
#     run whose no-suppressions count is not 0.
# Planted: one run of each arm, shaped like the judge's real output. Control: a results file with no
# classification yet gets the rule table's.
set -uo pipefail
LAB=$(cd "$(dirname "$(readlink -f "$0")")/../.." && pwd -P)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
cd "$T"; fail=0
ok(){ echo "ok: $1"; }; bad(){ echo "FAIL: $1"; fail=1; }
H="$LAB/tools/judge/results_header.py"

mk(){  # mk DIR ARM VERIFY_JSON  -> a run with a drafted RESULTS.md carrying an author's categories
  mkdir -p "$1/run" "$1/judge"
  printf '{"arm": "%s"}\n' "$2" > "$1/run/target.json"
  printf '%s\n' "$3" > "$1/judge/verify.json"
  echo '{"tool_calls": 5}' > "$1/run/metrics.json"; echo 60 > "$1/run/elapsed_seconds"
  cat > "$1/RESULTS.md" <<'MD'
---
run: "000"
date: "2026-01-01"

headline: "a drafted headline"

outcome:
  migration_kind: additive

judge:
  ran: true
  config: placeholder
  errors_own_config: null
  errors_no_suppressions: 1
  categories:
    benign: ["driver: the author's words (26)"]
    structural: ["rpath: the author's words (4)"]
    behavioral: []

environment_deviations: []

findings: []
---

# body
MD
}
field(){ sed -n "s/^  $2: *\([^ ]*\).*/\1/p" "$1/RESULTS.md" | head -1; }

mk runs/001-x skill '{"migration_kind": "additive", "judge": {"own": {"own": {"errors": 0}, "nosuppress": {"errors": 30}, "comparable": {"errors": 94}}},
  "judge_causes": {"own": {"causes": []}, "nosuppress": {"causes": [{"cause": "rpath", "errors": 30, "class": "structural"}]}}}'
python3 "$H" runs/001-x --write >/dev/null || bad "the tool failed on a skill run"
[ "$(field runs/001-x ran)" = true ] && [ "$(field runs/001-x config)" = own ] && [ "$(field runs/001-x errors_own_config)" = 0 ] && [ "$(field runs/001-x errors_no_suppressions)" = 30 ] \
  && ok "skill arm: own config 0 errors, 30 without suppressions" || bad "skill arm header: $(sed -n '/^judge:/,/^$/p' runs/001-x/RESULTS.md | tr '\n' '|')"
grep -qF "    benign: [\"driver: the author's words (26)\"]" runs/001-x/RESULTS.md && grep -qF "    structural: [\"rpath: the author's words (4)\"]" runs/001-x/RESULTS.md \
  && ok "skill arm: the author's classification is kept, though the own-config cause table is empty" || bad "the author's categories were replaced: $(grep -A3 'categories:' runs/001-x/RESULTS.md | tr '\n' '|')"

mk runs/002-x-noskill no-skill '{"migration_kind": "additive", "judge": {"before": {"path-identity": {"errors": 154}, "comparable": {"errors": 154}}},
  "judge_causes": {"path-identity": {"causes": [{"cause": "driver", "errors": 76, "class": "benign"}]}}}'
python3 "$H" runs/002-x-noskill --write >/dev/null || bad "the tool failed on a no-skill run"
[ "$(field runs/002-x-noskill ran)" = true ] && [ "$(field runs/002-x-noskill config)" = path-identity ] && [ "$(field runs/002-x-noskill errors_no_suppressions)" = 154 ] \
  && [ "$(field runs/002-x-noskill errors_own_config)" = null ] && ! grep -q reason_not_run runs/002-x-noskill/RESULTS.md \
  && ok "no-skill arm: the judge ran, under the path-identity config, 154 errors, no reason_not_run" || bad "no-skill arm header: $(sed -n '/^judge:/,/^$/p' runs/002-x-noskill/RESULTS.md | tr '\n' '|')"
grep -qF "the author's words (26)" runs/002-x-noskill/RESULTS.md && ok "no-skill arm: the author's classification is kept" || bad "no-skill categories replaced"

# A corrected judge (after the one allowed correction pass) is the number that counts.
printf '%s\n' '{"migration_kind": "additive", "judge": {"before": {"path-identity": {"errors": 154}}, "after": {"path-identity": {"errors": 120}}}}' > runs/002-x-noskill/judge/verify.json
python3 "$H" runs/002-x-noskill --write >/dev/null
[ "$(field runs/002-x-noskill errors_no_suppressions)" = 120 ] && ok "no-skill arm: the corrected judge's number is taken where there is one" || bad "after-correction number not taken: $(field runs/002-x-noskill errors_no_suppressions)"

# Control: no classification in the file yet -> the rule table's, for the arm's own cause table.
mk runs/003-y-noskill no-skill '{"migration_kind": "additive", "judge": {"before": {"path-identity": {"errors": 76}}},
  "judge_causes": {"path-identity": {"causes": [{"cause": "driver", "errors": 76, "class": "benign"}]}}}'
sed -i 's/^    benign: .*/    benign: []/; s/^    structural: .*/    structural: []/' runs/003-y-noskill/RESULTS.md
python3 "$H" runs/003-y-noskill --write >/dev/null
grep -qF '    benign: ["driver (76)"]' runs/003-y-noskill/RESULTS.md && ok "control: a file with no classification gets the rule table's" || bad "control: $(grep -A3 'categories:' runs/003-y-noskill/RESULTS.md | tr '\n' '|')"

# Never judged: says so, and asks for the reason.
mkdir -p runs/004-z/run runs/004-z/judge; echo '{"arm": "skill"}' > runs/004-z/run/target.json; echo '{}' > runs/004-z/judge/verify.json
python3 "$H" runs/004-z --write >/dev/null
[ "$(field runs/004-z ran)" = false ] && grep -q 'reason_not_run: TODO' runs/004-z/RESULTS.md && ok "control: a run with no judge numbers reads ran: false and asks for the reason" || bad "unjudged run: $(sed -n '/^judge:/,/^$/p' runs/004-z/RESULTS.md | tr '\n' '|')"

grep -qF '# body' runs/001-x/RESULTS.md && grep -qF 'headline: "a drafted headline"' runs/001-x/RESULTS.md && ok "the body and the headline are untouched" || bad "body or headline lost"
[ $fail -eq 0 ] && echo "PASS" || { echo "FAILED"; exit 1; }
