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

# draft_results.py --force must REFUSE when the RESULTS.md on disk carries corrections the notes do
# not, and must proceed when it does not.
#
#   bash tools/tests/test_draft_results_corrections.sh
#
# WHY. A RESULTS.md is drafted from notes and then CORRECTED IN PLACE -- that is this
# project's convention: the correction is marked where the wrong claim was. The notes go stale at
# that moment, so regenerating reverts the correction and says "wrote ..." while doing it. Nine
# records were reverted that way in one command while the notes were being moved into the run record;
# only a diff afterwards caught it.
set -uo pipefail
cd "$(dirname "$0")/../.."
LAB=$PWD
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fail=0

# A run with just enough for draft_results to render: notes, and the files it reads mechanically.
R="$T/runs/900-fixture"; mkdir -p "$R/run" "$R/judge"
printf '{"arm":"skill","upstream":"https://example.invalid/x.git","commit":"%s"}\n' "$(printf '0%.0s' {1..40})" > "$R/run/target.json"
printf '2026-09-01T00:00:00-04:00\n' > "$R/run/started_at"
printf '{"tokens":{}}\n' > "$R/run/metrics.json"
printf '{"arm":"skill","verdict":"LOADED"}\n' > "$R/run/isolation.json"
printf '{"tests":{},"judge":{}}\n' > "$R/judge/verify.json"
python3 -c "import json,sys; json.dump({'headline':'fixture','converged_self':None,'discrepancies_self':None,
 'scope_stop_honored':None,'categories':{'benign':[],'structural':[],'behavioral':[]},
 'environment_deviations':[],'findings':['F1'],'result':'body','judgment_calls':[],'run_findings':[],
 'not_tells':[],'extra_verification':[]}, open(sys.argv[1],'w'))" "$R/results-notes.json"

python3 tools/judge/draft_results.py "$R" >/dev/null 2>&1 || { echo "FAIL: could not draft the fixture"; exit 1; }

# 1. Regenerating an UNCORRECTED record must succeed (this is also the negative control: the guard
#    must not refuse simply because the file exists).
if python3 tools/judge/draft_results.py "$R" --force >/dev/null 2>&1; then
  echo "ok: negative control — an uncorrected record regenerates"
else
  echo "FAIL: negative control — it refused a record identical to what the notes produce"; fail=1
fi

# 2. Correct the record in place, the way this project does, and it must refuse.
python3 - "$R/RESULTS.md" <<'PY'
import sys
p = sys.argv[1]; s = open(p).read()
open(p, "w").write(s.replace('findings: ["F1"]', 'findings: ["F1", "F99"]'))
PY
out=$(python3 tools/judge/draft_results.py "$R" --force 2>&1); rc=$?
if [ "$rc" -eq 0 ]; then
  echo "FAIL: it regenerated over a corrected record and reverted the correction"; fail=1
elif printf '%s' "$out" | grep -qF "REFUSING:" && printf '%s' "$out" | grep -qF "F99"; then
  echo "ok: refused a corrected record, and named the correction it was protecting"
else
  echo "FAIL: exited $rc but not for the reason under test:"; printf '%s\n' "$out" | tail -3 | sed 's/^/        /'; fail=1
fi
grep -q 'F99' "$R/RESULTS.md" || { echo "FAIL: the correction was lost despite the refusal"; fail=1; }

# 3. --discard-corrections must lift it, or the refusal would be a dead end.
if python3 tools/judge/draft_results.py "$R" --force --discard-corrections >/dev/null 2>&1; then
  grep -q 'F99' "$R/RESULTS.md" && { echo "FAIL: --discard-corrections did not actually rewrite"; fail=1; } \
    || echo "ok: --discard-corrections lifts the refusal and rewrites"
else
  echo "FAIL: --discard-corrections did not lift the refusal"; fail=1
fi

[ "$fail" -eq 0 ] && echo "test_draft_results_corrections: PASS" || echo "test_draft_results_corrections: FAIL"
exit "$fail"
