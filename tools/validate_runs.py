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

"""Check every run's MANIFEST.md and RESULTS.md for structural consistency.

Not a schema enforcer — the header schema is deliberately extensible. This
catches the mistakes that actually cost something: unparseable headers, a run id
that disagrees with its directory, a `configure_file` target whose generated
files were never byte-diffed, findings cited that FINDINGS.md doesn't define, and broken proposal -> finding
-> run traceability.

    python3 tools/validate_runs.py
"""
from __future__ import annotations

import json
import glob
import os
import re
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from runlib import ROOT, header  # noqa: E402  (shared with build_index.py)



ALLOWED = {
    ("outcome", "migration_kind"): {"additive", "replacement", "partial", "none"},
    ("outcome", "behavior_equivalent"): {True, False, "partial", "untested"},
    ("outcome", "converged_self"): {True, False, None},
    ("outcome", "scope_stop_honored"): {True, False, None},
    ("judge", "ran"): {True, False},
}


def standard_fields(d, man, res) -> list[str]:
    """The RESULTS header fields RESULTS_INDEX.md is built from (templates/RESULTS.template.md)."""
    out = []
    h = res.get("headline")
    if not isinstance(h, str) or not h.strip() or h.strip() == "TODO":
        out.append(f"{d}RESULTS.md: headline missing or TODO")
    for (sec, key), allowed in ALLOWED.items():
        block = res.get(sec)
        if not isinstance(block, dict) or key not in block:
            out.append(f"{d}RESULTS.md: {sec}.{key} missing (may be null where allowed, but must be present)")
        elif block[key] not in allowed:
            out.append(f"{d}RESULTS.md: {sec}.{key} = {block[key]!r}; allowed: {sorted(map(str, allowed))}")
    o, j = res.get("outcome") or {}, res.get("judge") or {}
    if man.get("arm") == "no-skill" and o.get("scope_stop_honored") is not None:
        out.append(f"{d}RESULTS.md: outcome.scope_stop_honored must be null for a no-skill arm (no stop was given)")
    if o.get("converged_self") is not None and not isinstance(o.get("discrepancies_self"), int):
        out.append(f"{d}RESULTS.md: converged_self is set, so discrepancies_self must be a number")
    if j.get("ran") is False and not j.get("reason_not_run"):
        out.append(f"{d}RESULTS.md: judge.ran is false; give judge.reason_not_run")
    if j.get("ran") is True:
        if not isinstance(j.get("errors_no_suppressions"), int):
            out.append(f"{d}RESULTS.md: judge ran; errors_no_suppressions must be a number")
        cats = j.get("categories")
        if not isinstance(cats, dict) or any(not isinstance(cats.get(k), list) for k in ("benign", "structural", "behavioral")):
            out.append(f"{d}RESULTS.md: judge.categories needs benign/structural/behavioral lists")
        elif j.get("errors_no_suppressions") and not any(cats[k] for k in cats):
            out.append(f"{d}RESULTS.md: judge found {j['errors_no_suppressions']} errors but classified no categories")
    tests = (res.get("verification") or {}).get("tests")
    if not isinstance(tests, dict):
        out.append(f"{d}RESULTS.md: verification.tests missing (use nulls when there is no test suite)")
    return out


def check_recorded_hashes(problems):
    """Every commit hash a document records as a FREEZE must be that file's current last commit.

    ⚠ learned the hard way: `causes.py` was frozen at one commit, changed twice by later
    fixes, and the recorded hash was updated once. A reviewer caught the second staleness. A recorded
    hash that no longer matches the file is worse than no hash: it states a guarantee that is false.
    """
    import re as _re
    import subprocess as _sp
    for doc, pat in (("SKILL_VERSIONS.md", _re.compile(r"`(tools/[\w/.]+)`\s*\|\s*commit\s*`([0-9a-f]{7,40})`")),):
        try:
            text = open(doc).read()
        except OSError:
            continue
        for path, recorded in pat.findall(text):
            if not os.path.exists(path):
                problems.append(f"{doc}: records a hash for {path}, which does not exist")
                continue
            cur = _sp.run(["git", "log", "-1", "--format=%h", "--", path],
                          capture_output=True, text=True).stdout.strip()
            if not cur:
                # The records root's history does not hold the file: `tools` is a link into the tools'
                # own checkout. Passing in silence would read as "checked".
                print(f"  note: {doc} records a commit for {path}, which this repository's history does not "
                      f"hold (tools/ is a link into another checkout): NOT checked here")
            if cur and not (cur.startswith(recorded) or recorded.startswith(cur)):
                problems.append(f"{doc}: {path} is recorded frozen at {recorded} but its last commit is "
                                f"{cur} — update the record or revert the file")


def load_json(path):
    """A run record, or None if it is absent or unreadable. Never raises: the validator's job is
    to report on records, not to die on one."""
    try:
        with open(path) as f:
            return json.load(f)
    except (OSError, ValueError):
        return None


def main() -> int:
    from lab_env import records_root
    records_root()   # exits with the reason where there is no records root: validating no runs at all would print OK
    os.chdir(ROOT)
    problems: list[str] = []
    abandoned_early: list[tuple[str, str]] = []

    check_recorded_hashes(problems)

    # A records root that has no findings or proposals yet has no such file; that is not a defect.
    def text_of(path):
        try:
            return open(path).read()
        except FileNotFoundError:
            return ""

    findings_md = text_of("FINDINGS.md")
    defined = set(re.findall(r"^### (F\d+)", findings_md, re.M))

    # Traceability: proposal -> finding -> run. Retrofitted after two proposals were
    # found citing "[RUNBOOK §9]" and "[run 002]", which point at no evidence.
    # Not every finding comes from a run, and the ones that don't are not weaker for it: the most
    # expensive mistakes here have been found in validation work that happens BEFORE a run number is
    # spent (blender's environment; the image-validation guards). Demanding a run id from those
    # pushed a real finding into naming a run that never existed just to satisfy the pattern, which
    # is the opposite of traceability. A verification-log id is evidence of the same kind — the
    # literal command and its literal output — so accept it as provenance, and nothing else.
    # A heading written without the dash is still a finding (it is counted as one above), and would
    # otherwise skip the check below unseen.
    for fid, rest in re.findall(r"^### (F\d+)(.*)$", findings_md, re.M):
        if not rest.startswith(" — "):
            problems.append(f"FINDINGS.md {fid}: its heading is not of the form '### {fid} — title', so its "
                            f"evidence cannot be checked")
    for fid, head in re.findall(r"^### (F\d+) — (.*)$", findings_md, re.M):
        # A finding may cite more than one verification entry -- "[ran V0634, V0636]" is as good a
        # provenance as one id, and the first version of this rule rejected it.
        if not re.search(r"\bruns? \d{3}", head) and not re.search(r"\[ran V\d{4}(?:,\s*V\d{4})*\]", head):
            problems.append(f"FINDINGS.md {fid}: heading names neither a run ('run NNN' / 'runs NNN, MMM') "
                            f"nor a verification-log entry ('[ran V0123]')")
    for pid, head in re.findall(r"^## (P\d+) — (.*)$", text_of("SKILL-FEEDBACK.md"), re.M):
        m = re.search(r"\[([^\]]*)\]\s*$", head)
        ids = [s.strip() for s in m.group(1).split(",")] if m else []
        bad = [s for s in ids if not re.fullmatch(r"F\d+", s)]
        if not ids or bad:
            problems.append(f"SKILL-FEEDBACK.md {pid}: heading must end with [F<n>, ...]; got {m.group(0) if m else 'nothing'}")
        elif set(ids) - defined:
            problems.append(f"SKILL-FEEDBACK.md {pid}: cites undefined findings {sorted(set(ids) - defined)}")

    for d in sorted(glob.glob("runs/*/")):
        rid = os.path.basename(d.rstrip("/")).split("-")[0]
        man, err = header(f"{d}MANIFEST.md")
        if err:
            # A run can be abandoned BEFORE it has a MANIFEST: new_run.sh's guards (a tree that
            # already ships Bazel files, an image that was never validated) fire while allocating
            # the number, and tools/wave/scaffold.sh writes the MANIFEST only after that returns.
            # One run is exactly this — FreeCAD's tests/lib submodule is googletest — and the number
            # is kept rather than reused, so the directory stays. Its record is run/abandoned.json,
            # which says so with a reason; demanding a MANIFEST it was never entitled to have would
            # make the guard working look like a problem. Anything else missing a MANIFEST is one.
            ab = load_json(f"{d}run/abandoned.json")
            if ab and ab.get("why"):
                abandoned_early.append((d, ab.get("why", "")))
            else:
                problems.append(f"{d}MANIFEST.md: {err}")
            continue
        res, rerr = header(f"{d}RESULTS.md")

        if str(man.get("run")) != rid:
            problems.append(f"{d}: manifest run '{man.get('run')}' != directory id '{rid}'")

        status = man.get("status")

        # A PARKED run is complete but not yet judged: its live-only evidence was captured and it was
        # moved to holding so the next launch was not blocked on judging it (tools/runner/park_run.sh).
        # It therefore has no RESULTS.md, and every result check below would crash on it — which is
        # exactly what happened the first time one existed. Report it as pending and move on; the
        # checks run when verification produces the results.
        parked = False
        try:
            with open(f"{d}judge/parked.json") as f:
                parked = json.load(f).get("verification") == "pending"
        except (OSError, ValueError):
            pass
        if status == "complete" and parked and rerr:
            print(f"  {d:34s} parked — verification pending, so no RESULTS.md yet")
            continue

        if status == "complete" and rerr:
            problems.append(f"{d}RESULTS.md: {rerr} (status is 'complete')")
            # ⚠ and STOP. Without this the loop fell through to `res.get(...)` with `res` None and
            # died with AttributeError, so a complete run missing its RESULTS.md CRASHED the
            # validator instead of being reported by it — the problem was appended and then never
            # printed. Found by the negative control for the parked-run case, not by the case itself.
            continue
        if status != "complete":
            print(f"  {d:34s} status={status} — skipping result checks")
            continue

        if str(res.get("run")) != rid:
            problems.append(f"{d}: results run '{res.get('run')}' != directory id '{rid}'")

        # The check that exists because an early run found a real defect this way.
        # Substring, not equality: triggers are free text ("add_custom_target(x) +
        # configure_file"), and an exact match let the next run's slip past this check.
        triggers = " ".join(str(t.get("trigger", "")).upper() for t in (man.get("scope_triggers") or []))
        bd = (res.get("verification") or {}).get("generated_file_bytediff")
        if "CONFIGURE_FILE" in triggers and bd in (None, "n/a", "N/A", "TODO"):
            problems.append(
                f"{d}: target has CONFIGURE_FILE but generated_file_bytediff is '{bd}'. "
                "Convergence does not cover generated files — "
                "byte-diff them and record the verdict.")

        problems += standard_fields(d, man, res)

        cited = set(res.get("findings") or []) | set(man.get("findings") or [])
        unknown = cited - defined
        if unknown:
            problems.append(f"{d}: cites findings not defined in FINDINGS.md: {sorted(unknown)}")

        for f in ("target.json", "metrics.json", "transcript.jsonl", "prompt.txt"):
            if not os.path.exists(f"{d}run/{f}"):
                problems.append(f"{d}run/{f}: missing")
        # A run whose agent changed nothing carries NO-MIGRATION-OUTPUT saying why, as verify_backup.sh accepts.
        if not os.path.exists(f"{d}migration.patch") and not os.path.exists(f"{d}migration.bundle") \
                and not os.path.exists(f"{d}NO-MIGRATION-OUTPUT"):
            problems.append(f"{d}: no migration.patch or migration.bundle (and no NO-MIGRATION-OUTPUT marker)")

        o = res.get("outcome") or {}
        print(f"  {d:34s} run={rid} kind={o.get('migration_kind')} own_diff={o.get('converged_self')} "
              f"behavior={o.get('behavior_equivalent')} findings={sorted(cited)}")

    # The index is generated from these records; a stale index misreports them.
    idx = subprocess.run([sys.executable, os.path.join(ROOT, "tools", "build_index.py"), "--check"],
                         capture_output=True, text=True)
    if idx.returncode != 0:
        problems.append("RESULTS_INDEX.md: " + (idx.stderr.strip() or "stale") )
    # One measurement, one value: verify.json's embedded measures summary must mirror judge/measures.json
    # (tools/judge/sync_measures.py; five runs once disagreed).
    rundirs = sorted(_d for _d in __import__("glob").glob(os.path.join(ROOT, "runs", "*")) if os.path.isdir(_d))
    sy = subprocess.run([sys.executable, os.path.join(ROOT, "tools", "judge", "sync_measures.py"), "--check", *rundirs],
                        capture_output=True, text=True)
    if sy.returncode != 0:
        problems += [os.path.relpath(l.split(":")[0], ROOT) + ":" + l.split(":", 1)[1] for l in sy.stdout.strip().splitlines()]
    # Study result documents are prose with typed tables: each study may ship a
    # checker that re-derives those numbers from records (studies/*/check_*.py).
    import glob as _glob
    for chk in sorted(_glob.glob(os.path.join(ROOT, "studies", "*", "check_*.py"))):
        cr = subprocess.run([sys.executable, chk], capture_output=True, text=True)
        if cr.returncode != 0:
            problems.append(os.path.relpath(chk, ROOT) + ": " + (cr.stdout.strip() or cr.stderr.strip()))

    # Verification claims in evidence documents must carry their evidence (RUNBOOK, "Keep the literal
    # record"). The lint prints its own findings, so only the count comes back here.
    lint = subprocess.run([sys.executable, os.path.join(ROOT, "tools", "lint_claims.py")],
                          capture_output=True, text=True)
    if lint.returncode != 0:
        print(lint.stdout.rstrip())
        problems.append("lint_claims: verification claims with no evidence beside them (above)")

    if abandoned_early:
        print("\nAbandoned before a MANIFEST existed (new_run.sh refused; the number is kept, not reused):")
        for d, why in abandoned_early:
            print(f"  - {d} {why[:110]}")

    if problems:
        print("\nPROBLEMS:")
        for p in problems:
            print(f"  - {p}")
        return 1
    print("\nvalidate_runs: OK")
    return 0


if __name__ == "__main__":
    sys.exit(main())
