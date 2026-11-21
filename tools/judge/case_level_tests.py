#!/usr/bin/env python3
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

"""tests_migrated_fraction and its per-run outcome, with the reference's TEST CASE as the unit.

    python3 tools/judge/case_level_tests.py runs/NNN-slug        # writes judge/tests.cases.json

Inputs, all already recorded in the run:
  judge/verify.json `tests.rows`          the frozen entry-level matching (name, executable, test-map, case in an aggregated target)
  judge/reference-cases/index.json        each reference-passing entry's cases (reference_case_index.py)
  judge/test-cases/index.json             the Bazel binaries' registered cases (test_case_index.py), if any
  judge/verify/bazel-test.log, bazel-test-rerun.log, test-rerun.json, reference-skipped-lines.txt

The rule:
  - an entry the frozen rules matched credits every one of its cases, pass or fail as that row decided;
  - otherwise each of its cases is matched when a Bazel binary registers a case of that name, and passes when
    every registering target passed (or passed on the flake re-run), else the case's own gtest line decides;
  - fraction = matched reference-passing cases / reference-passing cases; checkable at >= 0.5 with >= 10
    reference-passing cases; true at >= 99% of matched cases passing.
Nothing is written into verify.json; the entry-level record stays as it was.
"""
import json
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import case_outcome  # noqa: E402
sys.path.insert(0, os.path.join(HERE, ".."))
from runlib import retire_old_name  # noqa: E402

STATUS = re.compile(r"^(//\S+)\s+(?:\(cached\)\s+)?(PASSED|FAILED TO BUILD|FAILED|FLAKY|TIMEOUT|NO STATUS|SKIPPED|INCOMPLETE|REMOTE FAILURE)(?=INFO:|\W|$)", re.M)
PASS = {"PASSED", "FLAKY"}


def load(p, d=None):
    try:
        return json.load(open(p))
    except (OSError, ValueError):
        return d


def read(p):
    try:
        return open(p, errors="replace").read()
    except OSError:
        return ""


def main():
    D = os.path.abspath(sys.argv[1].rstrip("/"))
    J, V = os.path.join(D, "judge"), os.path.join(D, "judge", "verify")
    vt = (load(os.path.join(J, "verify.json"), {}) or {}).get("tests") or {}
    rci = load(os.path.join(J, "reference-cases", "index.json"))
    if not vt.get("rows") or rci is None:
        sys.exit(f"{os.path.basename(D)}: needs verify.json test rows and judge/reference-cases/index.json")
    bidx = ((load(os.path.join(J, "test-cases", "index.json"), {}) or {}).get("index")) or {}

    # Bazel target statuses, as verify_run.sh's tests step reads them (the same pattern), with the flake re-run.
    st = {m.group(1): m.group(2) for m in STATUS.finditer(read(os.path.join(V, "bazel-test.log")))}
    for r in vt["rows"]:  # targets verify_run.sh inferred passed from Bazel's own summary
        for lab, s in (r.get("bazel") or {}).items():
            st.setdefault(lab, s)
    passed_rerun = set((load(os.path.join(V, "test-rerun.json"), {}) or {}).get("passed_on_rerun") or [])
    case_status = {}
    for lg in ("bazel-test.log", "bazel-test-rerun.log"):
        for t, cs in case_outcome.bazel_case_status(read(os.path.join(V, lg))).items():
            case_status.setdefault(t, {}).update(cs)
    rs = read(os.path.join(V, "reference-skipped-lines.txt")) or case_outcome.NO_REFERENCE_LOG
    ref_skipped = {case_outcome.NO_REFERENCE_LOG} if case_outcome.NO_REFERENCE_LOG in rs else case_outcome.reference_skips(rs)

    def target_ok(lab):
        return st.get(lab) in PASS or lab in passed_rerun

    total = matched = failing = 0
    per_entry, fail_cases, how = [], [], {"entry": 0, "case": 0}
    for r in vt["rows"]:
        if r.get("reference") != "passed":
            continue
        e = rci["entries"].get(r["ctest"]) or {}
        cases = e.get("cases") or [r["ctest"]]
        n = len(cases)
        total += n
        if r.get("bazel"):  # matched by the frozen rules: every case credited, the row's own outcome
            matched += n; how["entry"] += n
            if not r.get("ok"):
                failing += n; fail_cases.append(r["ctest"])
            per_entry.append({"entry": r["ctest"], "cases": n, "matched": n, "by": "entry"})
            continue
        m = f = 0
        for c in cases:
            labs = bidx.get(c)
            if not labs:
                continue
            if all(target_ok(l) for l in labs):
                m += 1
                continue
            cs = [case_status.get(l, {}).get(c) if not target_ok(l) else "OK" for l in labs]
            if all(x is not None for x in cs):
                d = case_outcome.decide(cs, c, ref_skipped)
                if d == "unmatched":
                    continue
                m += 1
                if d == "fail":
                    f += 1; fail_cases.append(c)
            else:
                m += 1; f += 1; fail_cases.append(c)  # a failed target with no per-case line: the target's result
        matched += m; failing += f; how["case"] += m
        per_entry.append({"entry": r["ctest"], "cases": n, "matched": m, "by": "case" if m else "none"})
    frac = round(matched / total, 3) if total else None
    checkable = bool(frac is not None and frac >= 0.5 and total >= 10)
    pass_share = round((matched - failing) / matched, 4) if matched else None
    res = {"rule": ("the reference's test case as the unit: an entry the entry-level rules matched credits all "
                    "its cases; otherwise a case is matched when a Bazel binary registers a case of that name"),
           "reference_passing_cases": total, "matched_cases": matched,
           "matched_by": how, "failing_matched_cases": failing, "tests_migrated_fraction": frac,
           "checkable": checkable, "pass_share": pass_share,
           "true": bool(checkable and pass_share is not None and pass_share >= 0.99),
           "bazel_case_index": bool(bidx), "failing_sample": fail_cases[:20], "entries": per_entry}
    json.dump(res, open(os.path.join(J, "tests.cases.json"), "w"), indent=1)
    retire_old_name(D, "tests.cases.json")
    print(f"{os.path.basename(D):26} cases {total:>6}  matched {matched:>6} (entry {how['entry']}, case {how['case']})  "
          f"fraction {frac}  checkable {checkable}  pass {pass_share}  true {res['true']}  bazel index {bool(bidx)}")


if __name__ == "__main__":
    main()
