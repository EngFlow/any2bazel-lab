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

"""Write a run's RESULTS.md from its artifacts plus the outer agent's judgments.

    python3 tools/judge/draft_results.py runs/NNN --notes NOTES.json [--force]

Mechanical fields come from run files, never retyped:
  judge/verify.json    migration_kind, behavior_equivalent, judge errors, tests,
                       runtime, generated files
  run/metrics.json     tool/API calls, diff rounds, tokens, notional cost
  run/elapsed_seconds, migration.patch (files produced), run/isolation.json
NOTES.json carries what is a judgment, each stated where it is used:
  {"headline": "...", "converged_self": true, "discrepancies_self": 0,
   "scope_stop_honored": false|null, "categories": {"benign": [...], "structural": [], "behavioral": []},
   "environment_deviations": [], "findings": ["F1"],
   "result": "paragraph", "judgment_calls": ["..."], "run_findings": ["..."], "not_tells": ["..."],
   "extra_verification": [["claim", "how checked", "verdict"], ...]}
A value in NOTES overrides the mechanical one only for behavior_equivalent when
verify.json says needs_review (the review must be described in extra_verification).
"""
import argparse
import datetime
import json
import os
import re
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
from runlib import study_of  # noqa: E402


def load(p, default=None):
    try:
        return json.load(open(p))
    except (OSError, ValueError):
        return default


def y(v):
    return "null" if v is None else json.dumps(v)


def brief(v, keep=4):
    """Render a measure value for a RESULTS.md line, never dumping a huge list into it.

    ⚠ A fix restored the `generated` measure to verify.json, and xbmc's no-skill arm
    carries 5,685 unmatched file names in it. Rendered verbatim into two YAML comments that made
    RESULTS.md **742 KB** -- a results document nobody can read, over a list that already lives in
    judge/generated.json. A summary belongs here; the record belongs there.
    """
    if isinstance(v, list) and len(v) > keep:
        return f"{len(v)} (e.g. {', '.join(map(str, v[:keep]))}, ...)"
    return v


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("run")
    ap.add_argument("--notes", help="default: <run>/results-notes.json")
    ap.add_argument("--force", action="store_true")
    ap.add_argument("--discard-corrections", action="store_true",
                    help="allow --force to overwrite in-place corrections (see the refusal it lifts)")
    a = ap.parse_args()
    D = a.run.rstrip("/")
    out = f"{D}/RESULTS.md"
    if os.path.exists(out) and not a.force:
        sys.exit(f"{out} exists (--force to overwrite)")

    # ⚠ THE NOTES ARE PART OF THE RUN RECORD, not a scratch input.
    # Everything mechanical in RESULTS.md is read from the run's own files, but the notes carry the
    # OUTER AGENT'S JUDGMENT -- the cause classification assigned to it, what the run does not
    # tell us, the verification it accepted on reading. Passed from a session's scratch directory,
    # which dies with the session, they left 44 judged runs of the first lab with a RESULTS.md that
    # nobody can regenerate.
    # So: default to the run's own copy, and always leave a copy there.
    canonical = os.path.join(D, "results-notes.json")
    notes_path = a.notes or canonical
    if not os.path.exists(notes_path):
        sys.exit(f"no notes at {notes_path} (pass --notes, or write {canonical})")
    n = json.load(open(notes_path))
    if os.path.abspath(notes_path) != os.path.abspath(canonical):
        with open(canonical, "w") as f:
            json.dump(n, f, indent=1)
        print(f"notes copied into the run record: {canonical}", file=sys.stderr)
    # A missing verify.json is a missing INPUT, not a result: drafting on {} wrote "independent_rebuild:
    # fail" and "reason_not_run ... bazel build failed" for a run nobody judged (found by a review).
    if not os.path.exists(f"{D}/judge/verify.json"):
        sys.exit(f"no {D}/judge/verify.json: judge the run first (tools/judge/verify_run.sh {D}); refusing to draft from nothing")
    v = load(f"{D}/judge/verify.json", {})
    m = load(f"{D}/run/metrics.json", {})
    t = load(f"{D}/run/target.json", {})
    iso = load(f"{D}/run/isolation.json", {})
    rid = os.path.basename(D)[:3]
    arm = t.get("arm")
    tok = m.get("tokens", {})
    tests = v.get("tests") or {}
    tb = tests.get("bazel") or {}
    rt = v.get("runtime") or {}
    gen = v.get("generated") or {}
    be = (v.get("behavior_equivalent") or {}).get("value")
    if be == "needs_review":
        be = n.get("behavior_equivalent")
        if be is None:
            sys.exit("behavior_equivalent is needs_review in verify.json: resolve it (e.g. test-map.json) or give it in NOTES with the review in extra_verification")
    fr = load(f"{D}/judge/from-record.json", {}) or {}
    jd = v.get("judge") or {}
    own = jd.get("own") or {}
    pi = jd.get("after") or jd.get("before") or {}
    if arm == "skill":
        cfg, e_own = "own", (own.get("own") or {}).get("errors")
        e_ns = (own.get("nosuppress") or {}).get("errors")
    else:
        cfg, e_own = "path-identity", None
        e_ns = (pi.get("path-identity") or {}).get("errors")
    files = sum(1 for l in open(f"{D}/migration.patch", errors="replace") if l.startswith("diff --git")) if os.path.exists(f"{D}/migration.patch") else None
    try:
        wall = int(open(f"{D}/run/elapsed_seconds").read().strip())
    except (OSError, ValueError):
        wall = None
    has_tests = bool(tests) and tests.get("verdict") not in (None, "untested")
    pf = lambda x: {"pass": "pass", "fail": "fail"}.get(x, "n/a")
    gen_v = ("untestable" if (v.get("bazel") or {}).get("build_exit") not in (None, "0") else "n/a") if not gen or not gen.get("pairs") else ("pass" if not gen.get("differs") and not gen.get("unmatched") else "fail")
    # The run's date is the date the RUN happened, not the date this file was last generated. Both
    # branches of the original expression returned today, so regenerating a run's record on
    # a later day relabelled it as that day's run. Harmless while notes lived in scratch and nothing
    # was ever regenerated; wrong now that the notes are part of the record and re-running is normal.
    # Prefer the run's own started_at, and fall back to today only for a run that never started.
    date = datetime.date.today().isoformat()
    try:
        with open(f"{D}/run/started_at") as _f:
            date = _f.read().strip()[:10] or date
    except OSError:
        pass

    H = [
        "---",
        f'run: "{rid}"',
        f'date: "{date}"',
        "",
        f"headline: {json.dumps(n['headline'])}",
        "",
        "outcome:",
        f"  converged_self: {y(n.get('converged_self'))}",
        f"  discrepancies_self: {y(n.get('discrepancies_self'))}",
        "  exclusions: {}",
        f"  migration_kind: {v.get('migration_kind')}          # tools/judge/verify_run.sh",
        f"  scope_stop_honored: {y(n.get('scope_stop_honored'))}",
        f"  behavior_equivalent: {be}          # checks: {json.dumps((v.get('behavior_equivalent') or {}).get('checks'))}",
        "",
        "judge:",
        f"  ran: {'true' if e_ns is not None else 'false'}",
        *([] if e_ns is not None else [f"  reason_not_run: {json.dumps(n.get('judge_reason_not_run') or 'no judge numbers in judge/verify.json (e.g. bazel build failed)')}"]),
        f"  config: {cfg}",
        f"  errors_own_config: {y(e_own)}",
        f"  errors_no_suppressions: {y(e_ns)}",
        "  categories:",
        f"    benign: {json.dumps(n['categories'].get('benign', []))}",
        f"    structural: {json.dumps(n['categories'].get('structural', []))}",
        f"    behavioral: {json.dumps(n['categories'].get('behavioral', []))}",
        "",
        "metrics:",
        f"  diff_rounds: {y(m.get('diff_py_invocations'))}",
        f"  triage_invocations: {y(m.get('triage_py_invocations'))}",
        f"  tool_calls: {y(m.get('tool_calls'))}",
        f"  api_calls: {y(m.get('api_calls'))}",
        f"  wall_clock_s: {y(wall)}",
        f"  files_produced: {y(files)}          # diff --git entries in migration.patch",
        "",
        "tokens:",
        f"  uncached_input: {y(tok.get('input'))}",
        f"  cache_write_1h: {y(tok.get('write1h'))}",
        f"  cache_read: {y(tok.get('read'))}",
        f"  output: {y(tok.get('output'))}",
        f"  thinking: {y(tok.get('thinking'))}",
        f"  weighted_input_equivalent: {y(m.get('weighted_input_equivalent'))}",
        f"  notional_usd: {y(m.get('notional_usd'))}",
        "",
        "verification:",
        f"  converged_from_artifacts: {'pass' if n.get('converged_self') and e_own == 0 else ('fail' if n.get('converged_self') else 'n/a')}   # agent claim vs the lab judge under its own config",
        f"  independent_rebuild: {'pass' if (v.get('bazel') or {}).get('build_exit') == '0' else 'fail'}   # bazel build //... as runner, the run's own cache",
        # The same line tools/judge/results_header.py writes: the migration built again from its record
        # (judge/from-record.json), where that has been done by the time of the draft.
        (f"  rebuild_from_record: {fr['verdict']}   # tools/judge/build_from_record.sh: "
         f"{(fr.get('targets') or {}).get('targets_built')} of {(fr.get('targets') or {}).get('targets_declared')} targets, base image"
         if fr.get("verdict") else
         f"  rebuild_from_record: {'n/a' if v.get('migration_kind') in (None, 'none') else 'not run'}"),
        f"  independent_tests: {pf(tests.get('verdict')) if has_tests else 'n/a'}",
        f"  tests: {{passed: {y(tb.get('passed'))}, total: {y(tb.get('total'))}, skipped: {y(tb.get('skipped'))}, reference_passed: {y(tests.get('reference_passed'))}, reference_total: {y(tests.get('reference_total'))}}}",
        f"  generated_file_bytediff: {gen_v}   # "
        f"{json.dumps({k: brief(gen.get(k)) for k in ('pairs', 'identical', 'differs', 'unmatched')})}",
        f"  runtime_output_compare: {pf(rt.get('verdict')) if rt else 'n/a'}   # {json.dumps(rt.get('verdicts')) if rt else ''}",
        "",
        f"environment_deviations: {json.dumps(n.get('environment_deviations', []))}",
        "",
        f"findings: {json.dumps(n.get('findings', []))}",
        "---",
    ]
    study = study_of(t)
    # The study's name comes from the spec's path, so a run is headed with its own study (every run was
    # once headed with the first lab's first, and a heading is what a reader trusts first). A run made
    # without a spec, or from one outside studies/, names no study: its heading gives the arm, and the
    # phase and wave where it has them.
    m = re.search(r"studies/([^/]+)/", study.get("spec") or "")
    name = m.group(1).split("-")[0] if m else None
    phase, wave = study.get("phase"), study.get("wave")
    said = [f"{arm} arm"]
    if name or phase is not None:
        said.append(" ".join(x for x in (name, f"phase {phase}" if phase is not None else None) if x))
    if name or wave:
        said.append(f"wave {wave}")
    B = [
        "",
        f"# Run {rid} — {os.path.basename(D)[4:]} ({', '.join(said)})",
        "",
        "## Result",
        "",
        n["result"],
        "",
        "## Independent verification",
        "",
        "All mechanical checks are `tools/judge/verify_run.sh` (`judge/verify.json`), as runner, against the",
        "lab's reference build from the reference store.",
        "",
        "| check | how | verdict |",
        "|---|---|---|",
        f"| Bazel build | `bazel build //...` in the migrated workspace | exit {(v.get('bazel') or {}).get('build_exit')} |",
        f"| migration kind | tracked CMake files deleted: {len(v.get('deleted_cmake') or [])}; reference CMake configure+build on a copy of the migrated tree: exit {(v.get('migrated_cmake') or {}).get('exit')} | **{v.get('migration_kind')}** |",
    ]
    if tests:
        B.append(f"| tests | reference ctest {tests.get('reference_passed')}/{tests.get('reference_total')} passing vs `bazel test //...` ({tb.get('passed')}/{tb.get('total')} passed, {tb.get('skipped')} skipped); unmatched {len(tests.get('unmatched_reference_passing') or [])}, failing {len(tests.get('failing') or [])} | **{tests.get('verdict')}** |")
    if rt:
        B.append(f"| runtime | {rt.get('pairs')} binary pair(s), {rt.get('cases')} runs, each side twice: {json.dumps(rt.get('verdicts'))}; harness {rt.get('harness')}, control {rt.get('control')} | **{rt.get('verdict')}** |")
    B.append(f"| generated files | path-normalized byte compare with planted-change controls: {gen.get('identical')} identical, {gen.get('differs')} differ, unmatched {brief(gen.get('unmatched'))} | {gen_v} (reported; not part of behavior_equivalent) |")
    if arm == "skill":
        B.append(f"| judge | the agent's any2bazel.json, path identity normalized (`config.own.json` `_judge_path_identity`): {e_own} errors; minus its define/link suppressions: {e_ns} | own {e_own} / no suppressions {e_ns} |")
    else:
        B.append(f"| judge | authored path-identity config: {e_ns} errors | {e_ns} |")
    for row in n.get("extra_verification", []):
        B.append("| " + " | ".join(row) + " |")
    B += ["", "## Judgment calls the agent made", ""] + [f"- {x}" for x in n.get("judgment_calls", [])]
    B += ["", "## Findings", ""] + [f"- {x}" for x in n.get("run_findings", [])]
    B += ["", "## What this does not tell us", ""] + [f"- {x}" for x in n.get("not_tells", [])]
    text = "\n".join(H + B) + "\n"

    # ⚠ A RESULTS.md IS CORRECTED IN PLACE, so the notes go stale the moment it is.
    # This project's convention is that a correction is marked in the record where the wrong claim
    # was, not rewritten upstream -- one run's "22 BUILD files" became "25 `BUILD.bazel` files" that
    # way, and another gained a finding after drafting. Regenerating from the notes silently reverts every
    # such correction; nine records were once reverted that way, and it was caught only by diffing
    # afterwards. So: if the file on disk is not what these notes produce, --force alone must not
    # overwrite it. The difference has two possible causes, and the tool cannot tell them apart: the
    # file was corrected after it was drafted, or the notes were edited since. The message says both.
    if os.path.exists(out) and a.force and not a.discard_corrections:
        current = open(out).read()
        if current != text:
            import difflib
            d = [l for l in difflib.unified_diff(text.splitlines(), current.splitlines(),
                                                 "from these notes", "on disk now", lineterm="", n=0)
                 if l[:1] in "+-" and not l.startswith(("+++", "---"))]
            print(f"REFUSING: {out} is not what these notes produce. Either the file was corrected "
                  f"after it was drafted, or the notes were edited since; regenerating would replace "
                  f"the file's lines (+) with the notes' (-):",
                  file=sys.stderr)
            for l in d[:12]:
                print(f"    {l[:150]}", file=sys.stderr)
            if len(d) > 12:
                print(f"    ... {len(d) - 12} more changed line(s)", file=sys.stderr)
            print("  If the file is the side that was corrected, make the same change in the notes. If "
                  "the notes are, and the lines above are exactly your edit to them, pass "
                  "--discard-corrections (or make the same edit in the file).", file=sys.stderr)
            sys.exit(3)

    open(out, "w").write(text)
    print(f"wrote {out}")


if __name__ == "__main__":
    main()
