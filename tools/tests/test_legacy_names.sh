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

# The names the first lab's records used are still READ, and never WRITTEN.
#
#   bash tools/tests/test_legacy_names.sh
#
# WHY. The tools were written inside one lab, whose stored runs carry names taken from its own studies
# and amendments: the key `s01` in run/target.json, judge/s02.json with its summary under `s02` in
# verify.json, judge/tests.a15.json, the option --force-s02. The tools now write `study`,
# judge/measures.json, `measures`, judge/tests.cases.json and --force-unmeasured, and that lab's
# records, about a hundred runs, must go on reading (STUDIES.md section 9).
#
# What is built: scratch runs whose records carry ONLY the old names. What must hold:
#   - each is read through the old name: the study record by the shell and the Python readers and by
#     run_measures.py; the measures file by sync_measures.py, by run_measures.py's guard against
#     replacing a live measurement, and by to_holding.sh's gate; --force-s02 is still taken;
#   - a tool that writes writes the new name and leaves no old one: manifest_fill.py, run_measures.py,
#     sync_measures.py, case_level_tests.py;
#   - the old names are in one place for each language (tools/runlib.py, tools/lab_env.sh) and nowhere
#     else in the tools.
# Control: where a record has both names, the new one is read.
#
# SAFETY. to_holding.sh is run only on scratch runs whose recorded workspace is not a runner
# workspace, so it stops at its path guard, as tools/tests/test_to_holding_guards.sh arranges, and the
# holding area is a scratch directory. Nothing runs as the runner.
set -uo pipefail
cd "$(dirname "$0")/../.."
LAB=$PWD
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export A2B_HOLDING="$T/holding"
fail=0
ok(){ echo "ok: $1"; }; bad(){ echo "FAIL: $1"; fail=1; }
is(){ if [ "$2" = "$3" ]; then ok "$1"; else bad "$1: expected '$3', got '$2'"; fi; }   # is <label> <got> <want>
jq_py(){ python3 -c 'import json, sys
v = json.load(open(sys.argv[1]))
for k in sys.argv[2:]:
    v = v.get(k, "<absent>") if isinstance(v, dict) else "<absent>"
print(v)' "$@"; }
. tools/lab_env.sh --locate     # study_field, judge_file; A2B_LAB, the checkout that has templates/

# A spec whose target has no test suite: run_measures.py says so only if it finds the spec.
echo '{"targets": {"X": {"tests": null, "reference": {"cmake_args": []}}}}' > "$T/spec.json"

# mkold <name> <configuration_kept value, as JSON> [embedded fraction]: a run with only the old names.
mkold(){
  local d="$T/runs/$1"; mkdir -p "$d/run" "$d/judge"
  cat > "$d/run/target.json" <<J
{"workspace": "$T/not-a-workspace/x", "tmpdir": "/home/runner/t/${1%%-*}", "upstream": "u", "commit": "c", "arm": "skill",
 "s01": {"spec": "$T/spec.json", "target": "X", "arm": "skill", "phase": 1, "wave": "W1",
         "prep": {"command": "sh get.sh", "exit": 0}}}
J
  cat > "$d/judge/s02.json" <<J
{"run": "$1", "configuration_kept": {"value": $2, "decided_differently": null},
 "tests_migrated_fraction": {"value": 0.75, "checkable": true},
 "end_state": {"compaction_count": 0, "final_message": "done"}}
J
  cat > "$d/judge/verify.json" <<J
{"migration_kind": "additive",
 "s02": {"configuration_kept": $2, "configuration_differs": null, "tests_migrated_fraction": ${3:-0.75},
         "checkable": true, "end_state": {"compaction_count": 0}}}
J
  echo '{"rule": "as the first lab wrote it", "matched_cases": 7}' > "$d/judge/tests.a15.json"
  : > "$d/run/started_at"; : > "$d/run/finished_at"
}
mkold 001-old '"true"'
OLD="$T/runs/001-old"

echo "--- a record with only the old names is read"
is "shell: study_field reads the spec from the old key" "$(study_field "$OLD" spec)" "$T/spec.json"
is "shell: study_field reads the target" "$(study_field "$OLD/" target)" "X"
is "shell: study_field reads a nested field" "$(study_field "$OLD" prep command)" "sh get.sh"
is "shell: a field the record does not have prints nothing" "$(study_field "$OLD" nosuch field)" ""
is "shell: a run with no target.json prints nothing" "$(study_field "$T/runs/none" spec)" ""
is "shell: judge_file finds the measures under the old file name" "$(judge_file "$OLD" measures.json)" "$OLD/judge/s02.json"
is "shell: judge_file finds the case-level tests under the old file name" "$(judge_file "$OLD/" tests.cases.json)" "$OLD/judge/tests.a15.json"
is "shell: judge_file leaves any other name alone" "$(judge_file "$OLD" verify.json)" "$OLD/judge/verify.json"
is "python: study_of, judge_file and named read the old names" "$(python3 - "$OLD" <<'PY'
import json, sys
sys.path.insert(0, "tools")
import runlib
d = sys.argv[1]
t = json.load(open(f"{d}/run/target.json"))
v = json.load(open(f"{d}/judge/verify.json"))
print(runlib.study_of(t).get("target"), runlib.study_of(t)["prep"]["command"],
      runlib.judge_file(d, "measures.json")[len(d):], runlib.judge_file(d + "/", "tests.cases.json")[len(d):],
      runlib.named(v, "measures")["tests_migrated_fraction"], runlib.study_of({"workspace": "w"}), sep="|")
PY
)" "X|sh get.sh|/judge/s02.json|/judge/tests.a15.json|0.75|{}"

python3 tools/judge/sync_measures.py --check "$OLD" > "$T/o" 2>&1 \
  && ok "sync_measures.py --check: the old file and the old key are read, and agree" \
  || bad "sync_measures.py --check failed on an old record that agrees: $(cat "$T/o")"
mkold 002-stale '"true"' 0.0
python3 tools/judge/sync_measures.py --check "$T/runs/002-stale" > "$T/o" 2>&1 \
  && bad "sync_measures.py --check passed an old record whose two copies disagree" \
  || { grep -q "judge/s02.json on tests_migrated_fraction" "$T/o" && ok "sync_measures.py --check: a stale old copy is caught, and the file is named as it is" \
       || bad "the stale old copy was caught without naming the file and field: $(cat "$T/o")"; }

# run_measures.py's guard: this run's configuration_kept was measured live, and its workspace is gone.
python3 tools/judge/run_measures.py "$OLD" > "$T/o" 2>&1; rc=$?
{ [ "$rc" = 2 ] && grep -q "REFUSING to overwrite $OLD/judge/s02.json" "$T/o"; } \
  && ok "run_measures.py refuses to replace a live measurement held under the old file name" \
  || bad "run_measures.py did not refuse (exit $rc): $(tail -2 "$T/o")"
[ ! -e "$OLD/judge/measures.json" ] && ok "and wrote nothing" || bad "run_measures.py wrote a file although it refused"

# to_holding.sh's gate. A run that gets past it is then refused for its made-up workspace path.
gate(){ (cd "$LAB" && timeout 60 tools/runner/to_holding.sh "$@" 2>&1); }
out=$(gate "$OLD")
{ printf '%s' "$out" | grep -qF "REFUSING: unexpected workspace path" && ! printf '%s' "$out" | grep -qF "was judged but is missing"; } \
  && ok "to_holding.sh: a run measured under the old file name passes the gate on the measures" \
  || bad "to_holding.sh did not accept the old measures file: $(printf '%s' "$out" | tail -2)"
mkold 004-null null
out=$(gate "$T/runs/004-null")
{ printf '%s' "$out" | grep -qF "was judged but is missing: configuration_kept(non-null)" && ! printf '%s' "$out" | grep -qF "unexpected workspace path"; } \
  && ok "to_holding.sh: the old file is read, not just found (a null configuration_kept in it is refused)" \
  || bad "to_holding.sh on a null configuration_kept under the old name: $(printf '%s' "$out" | tail -2)"
out=$(gate --force-s02 "$T/runs/004-null")
{ printf '%s' "$out" | grep -qF "WARNING: --force-unmeasured" && printf '%s' "$out" | grep -qF "unexpected workspace path"; } \
  && ok "to_holding.sh still takes --force-s02, and calls it --force-unmeasured" \
  || bad "--force-s02 was not taken: $(printf '%s' "$out" | tail -2)"
out=$(gate --force-unmeasured "$T/runs/004-null")
printf '%s' "$out" | grep -qF "unexpected workspace path" && ok "to_holding.sh takes --force-unmeasured" \
  || bad "--force-unmeasured was not taken: $(printf '%s' "$out" | tail -2)"

echo "--- a tool that writes writes the new name, and no old one"
# sync_measures.py, repairing the stale copy: the summary goes under `measures`, in place of `s02`.
cp "$T/runs/002-stale/judge/s02.json" "$T/s02.before"
python3 tools/judge/sync_measures.py "$T/runs/002-stale" > /dev/null 2>&1 || bad "sync_measures.py exited non-zero"
is "sync_measures.py writes the summary under the new key, with the file's value" \
   "$(jq_py "$T/runs/002-stale/judge/verify.json" measures tests_migrated_fraction)" "0.75"
is "and leaves no copy under the old key" "$(jq_py "$T/runs/002-stale/judge/verify.json" s02)" "<absent>"
is "and keeps the record's other fields" "$(jq_py "$T/runs/002-stale/judge/verify.json" migration_kind)" "additive"
{ cmp -s "$T/s02.before" "$T/runs/002-stale/judge/s02.json" && [ ! -e "$T/runs/002-stale/judge/measures.json" ]; } \
  && ok "and does not touch the measures file itself" || bad "sync_measures.py changed or created a measures file"
python3 tools/judge/sync_measures.py --check "$T/runs/002-stale" > /dev/null 2>&1 && ok "--check passes afterwards" || bad "--check fails after the sync"

# run_measures.py on a run whose old file holds nothing live: it writes judge/measures.json.
mkold 003-remeasure '"no_reference_built"'
R="$T/runs/003-remeasure"; cp "$R/judge/s02.json" "$T/s02.before"
python3 tools/judge/run_measures.py "$R" > "$T/o" 2>&1; rc=$?
{ [ "$rc" = 0 ] && [ -f "$R/judge/measures.json" ]; } && ok "run_measures.py writes judge/measures.json" \
  || bad "run_measures.py wrote no judge/measures.json (exit $rc): $(tail -2 "$T/o")"
{ [ ! -e "$R/judge/s02.json" ] && grep -q "superseded by" "$T/o"; } && ok "and removes the old file, saying so: one record, not two" || bad "run_measures.py left judge/s02.json beside the new file, or removed it without a word"
# The spec says this target has no test suite. Found through the old key, that is `checkable: False`
# with no error; not found, it is an error ("verify.json has no tests section").
is "run_measures.py found the run's spec through the old key" \
   "$(jq_py "$R/judge/measures.json" tests_migrated_fraction checkable)/$(jq_py "$R/judge/measures.json" tests_migrated_fraction error)" "False/None"
is "from then on the new file is the one read" "$(judge_file "$R" measures.json)" "$R/judge/measures.json"

# manifest_fill.py on a run whose target.json already has the old key: `study`, and the old key gone.
M="$T/runs/008-fill"; mkdir -p "$M/run"; cp "$A2B_LAB/templates/MANIFEST.template.md" "$M/MANIFEST.md"
echo '{"workspace": "/nowhere", "s01": {"spec": "an earlier fill", "target": "earlier"}}' > "$M/run/target.json"
tools/wave/manifest_fill.py "$A2B_LAB/templates/targets.example.json" lensfun "$M" skill 1 W1 '{"command": "true", "exit": 0, "seconds": 1, "manifest_paths": [], "content_sha256": "abababababababababababababababababababababababababababababababab", "files": 1}' > "$T/o" 2>&1 \
  || bad "manifest_fill.py failed: $(tail -2 "$T/o")"
is "manifest_fill.py records the run's study under the new key" "$(jq_py "$M/run/target.json" study target)/$(jq_py "$M/run/target.json" study wave)" "lensfun/W1"
is "and leaves no record under the old key" "$(jq_py "$M/run/target.json" s01)" "<absent>"
grep -q "run/target.json study.prep" "$M/MANIFEST.md" && ok "and the manifest names the new key" || bad "the manifest does not name study.prep"

# case_level_tests.py: judge/tests.cases.json. No tool reads this file back; the old one is removed when the new is written.
C="$T/runs/005-cases"; mkdir -p "$C/judge/reference-cases" "$C/run"
echo '{"tests": {"rows": [{"ctest": "suite", "reference": "passed", "bazel": {"//:suite": "PASSED"}, "ok": true, "match": "name"}]}}' > "$C/judge/verify.json"
echo '{"entries": {"suite": {"cases": ["a", "b"]}}}' > "$C/judge/reference-cases/index.json"
echo '{"rule": "as the first lab wrote it"}' > "$C/judge/tests.a15.json"; cp "$C/judge/tests.a15.json" "$T/a15.before"
python3 tools/judge/case_level_tests.py "$C" > "$T/o" 2>&1 || bad "case_level_tests.py failed: $(tail -2 "$T/o")"
is "case_level_tests.py writes judge/tests.cases.json" "$(jq_py "$C/judge/tests.cases.json" matched_cases)" "2"
{ [ ! -e "$C/judge/tests.a15.json" ] && grep -q "superseded by" "$T/o"; } && ok "and removes the old file, saying so" || bad "case_level_tests.py left judge/tests.a15.json beside the new file, or removed it without a word"
grep -qiE "a15|prereg" "$C/judge/tests.cases.json" || grep -v "superseded by" "$T/o" | grep -qiE "a15|prereg" && bad "case_level_tests.py still writes or prints the first lab's label for its rule" \
  || ok "and neither its file nor its output carries the first lab's label for the rule"

echo "--- control: where a record has both names, the new one is read"
B="$T/runs/006-both"; mkold 006-both '"true"'
python3 - "$B" <<'PY'
import json, sys
d = sys.argv[1]
t = json.load(open(f"{d}/run/target.json"))
t["study"] = {"spec": "the-new-spec.json", "target": "N"}
json.dump(t, open(f"{d}/run/target.json", "w"))
m = json.load(open(f"{d}/judge/s02.json"))
m["configuration_kept"]["value"] = None            # the NEW file: not measured
m["tests_migrated_fraction"]["value"] = 0.25
json.dump(m, open(f"{d}/judge/measures.json", "w"))
v = json.load(open(f"{d}/judge/verify.json"))      # its old key agrees with the old file
v["measures"] = dict(v["s02"], configuration_kept=None, tests_migrated_fraction=0.25)   # and its new key with the new
json.dump(v, open(f"{d}/judge/verify.json", "w"))
open(f"{d}/judge/tests.cases.json", "w").write("{}")
PY
is "shell: study_field reads the new key" "$(study_field "$B" spec)/$(study_field "$B" target)" "the-new-spec.json/N"
is "shell: judge_file names the new files" "$(judge_file "$B" measures.json) $(judge_file "$B" tests.cases.json)" "$B/judge/measures.json $B/judge/tests.cases.json"
is "python: study_of, judge_file and named read the new names" "$(python3 - "$B" <<'PY'
import json, sys
sys.path.insert(0, "tools")
import runlib
d = sys.argv[1]
print(runlib.study_of(json.load(open(f"{d}/run/target.json")))["target"], runlib.judge_file(d, "measures.json")[len(d):],
      runlib.named(json.load(open(f"{d}/judge/verify.json")), "measures")["tests_migrated_fraction"], sep="|")
PY
)" "N|/judge/measures.json|0.25"
python3 tools/judge/sync_measures.py --check "$B" > "$T/o" 2>&1 && ok "sync_measures.py --check compares the new key with the new file" \
  || bad "sync_measures.py --check, both names present and the new ones agreeing: $(cat "$T/o")"
out=$(gate "$B")
printf '%s' "$out" | grep -qF "was judged but is missing: configuration_kept(non-null)" \
  && ok "to_holding.sh reads the new file: its null configuration_kept is refused, whatever the old file says" \
  || bad "to_holding.sh read the old file although the new one exists: $(printf '%s' "$out" | tail -2)"
python3 - "$B" <<'PY'
import json, sys
p = f"{sys.argv[1]}/judge/verify.json"
v = json.load(open(p)); v["measures"]["tests_migrated_fraction"] = 0.99; json.dump(v, open(p, "w"))
PY
python3 tools/judge/sync_measures.py --check "$B" > "$T/o" 2>&1 \
  && bad "sync_measures.py --check passed a stale new copy because the old copy agreed" \
  || { grep -q "judge/measures.json on tests_migrated_fraction" "$T/o" && ok "a stale copy under the new key is caught, though the old pair still agrees" \
       || bad "caught, but not as the new file's: $(cat "$T/o")"; }

echo "--- the old names are in one place for each language"
# Everything under tools/ that still spells one of them, apart from the two tables and this test.
others=$(grep -rlE --include='*.py' --include='*.sh' \
  '\bs0[12]\b|\ba15\b|s02_measures|sync_s02|check_s02|force-s02|class_before_a2|a8_consensus' tools \
  | grep -vxE 'tools/(runlib\.py|lab_env\.sh|tests/test_legacy_names\.sh)' | sort | tr '\n' ' ')
is "no tool but tools/runlib.py and tools/lab_env.sh spells an old name" "$others" ""
for f in tools/runlib.py tools/lab_env.sh; do
  grep -qE '\bs01\b' "$f" && grep -qE '\bs02\b' "$f" && grep -qE '\ba15\b' "$f" && ok "$f has them" || bad "$f does not name s01, s02 and a15: is the table still there?"
done

[ "$fail" = 0 ] && echo "test_legacy_names: PASS" || { echo "test_legacy_names: FAIL"; exit 1; }
