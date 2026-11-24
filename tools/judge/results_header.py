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

"""Write the measured fields of a run's RESULTS.md front matter from the run's own records.

    tools/judge/results_header.py runs/NNN-slug            # print the header it would write
    tools/judge/results_header.py runs/NNN-slug --write    # replace the measured fields in RESULTS.md

Every measured field comes from this run's files: judge/verify.json and judge/from-record.json (the
lab's judge and its build from the record), run/metrics.json and run/elapsed_seconds (the session), run/agent-parity/diff.json (the
agent's own last diff), migration.patch. The fields an author decides (headline, scope_stop_honored,
environment_deviations, findings, exclusions, and the classification of the judge's causes under
`categories`) are kept from the existing RESULTS.md, or left TODO; a file with no classification
gets the rule table's. The judge's numbers are the ones for the run's arm: a skill arm's own config
and the same without its suppressions, a no-skill arm's path-identity config.

Why it exists: one study's results files were first written by copying the baseline run's header
and replacing some fields by hand; the rest silently kept the baseline's judge numbers, tests and
generated-file counts. A header drafted from the run's own records cannot carry another run's numbers.

An author's note on a measured line survives regeneration if it is written as a trailing `# note: ...`
comment (for example why a judge's `fail` is not a defect of the migration, with its `[ran V####]`).
Other trailing comments are the tool's own and are rewritten.

`converged_from_artifacts` re-runs the differ the agent used (its run's skill version, from the
any2bazel checkout) on the judge's own extracted models with the agent's config: pass if that agrees with
the agent's last diff on convergence, fail if it does not, n/a if the agent left no diff.
"""
import json
import os
import re
import subprocess
import sys
import tempfile

LAB = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
SKILL_REPO = os.environ.get("ANY2BAZEL_SRC") or os.path.expanduser("~/projects/any2bazel")
JUDGMENT = ("headline", "scope_stop_honored", "environment_deviations", "findings", "exclusions", "reason_not_run",
            "behavior_equivalent", "converged_self", "discrepancies_self")  # behavior_equivalent is used only where the judge leaves it to a person


def j(p):
    try:
        return json.load(open(p))
    except (OSError, ValueError):
        return None


def yv(v):
    if v is None:
        return "null"
    if isinstance(v, bool):
        return "true" if v else "false"
    return json.dumps(v) if isinstance(v, (str, list, dict)) else str(v)


def rerun_agent_differ(d, sha):
    jd = f"{d}/judge"
    cm, bz, cfg = f"{jd}/model.cmake.json", f"{jd}/model.bazel.json", f"{jd}/config.own.json"
    if not all(os.path.exists(p) for p in (cm, bz, cfg)) or not sha:
        return None
    with tempfile.TemporaryDirectory() as t:
        # Not there, or without that commit (ANY2BAZEL_SRC is read from the environment, which a shell
        # that is not interactive may not have): the check is "untested", not a traceback.
        if subprocess.run(f"git -C {SKILL_REPO} archive {sha} scripts 2>/dev/null | tar -x -C {t} 2>/dev/null", shell=True).returncode \
                or not os.path.exists(f"{t}/scripts/diff.py"):
            print(f"results_header: cannot read the skill's scripts at {sha[:12]} from {SKILL_REPO} (ANY2BAZEL_SRC); "
                  "converged_from_artifacts is 'untested'", file=sys.stderr)
            return None
        p = subprocess.run([sys.executable, f"{t}/scripts/diff.py", cm, bz, cfg], capture_output=True, text=True,
                           env={**os.environ, "PYTHONHASHSEED": "0", "PYTHONDONTWRITEBYTECODE": "1"})
    try:
        return json.loads(p.stdout)
    except ValueError:
        return None


def measured(d):
    v = j(f"{d}/judge/verify.json") or {}
    m = j(f"{d}/run/metrics.json") or {}
    t = j(f"{d}/run/target.json") or {}
    own = j(f"{d}/run/agent-parity/diff.json")
    try:
        wall = int(float(open(f"{d}/run/elapsed_seconds").read().split()[0]))
    except (OSError, ValueError, IndexError):
        wall = None
    patch = f"{d}/migration.patch"
    files = sum(1 for line in open(patch, errors="replace") if line.startswith("diff --git ")) if os.path.exists(patch) else None
    # Which of the judge's numbers describe this run depends on its arm, as in draft_results.py: a skill
    # arm is judged under its own config ("own") and with its define and link suppressions removed
    # ("nosuppress"); a no-skill arm has no config of its own and is judged under the lab's
    # path-identity config. Reading only "own" made every no-skill run read "the judge did not run".
    arm = t.get("arm") or ("no-skill" if os.path.basename(d.rstrip("/")).endswith("-noskill") else "skill")
    jd = v.get("judge") or {}
    if arm == "no-skill":
        pi = jd.get("after") or jd.get("before") or {}
        cfg, e_own, e_ns = "path-identity", None, (pi.get("path-identity") or {}).get("errors")
        cause_key = "path-identity"
    else:
        own_j = jd.get("own") or {}
        cfg, e_own, e_ns = "own", (own_j.get("own") or {}).get("errors"), (own_j.get("nosuppress") or {}).get("errors")
        cause_key = "own"
    # Used only where the results file has no classification yet: the rule table's class for each cause.
    causes = ((v.get("judge_causes") or {}).get(cause_key) or {}).get("causes") or []
    cats = {c: [f"{x['cause']} ({x['errors']})" for x in causes if x.get("class") == c]
            for c in ("benign", "structural", "behavioral")}
    tests = v.get("tests") or {}
    tb = tests.get("bazel") or {}
    gen = v.get("generated") or {}
    rt = v.get("runtime") or {}
    fr = j(f"{d}/judge/from-record.json")
    beh = (v.get("behavior_equivalent") or {}).get("value")
    exit_ = (v.get("bazel") or {}).get("build_exit")
    rerun = rerun_agent_differ(d, t.get("skill_sha")) if own else None
    if own is None:
        cfa = "n/a"
    elif rerun is None:
        cfa = "untested"
    else:
        cfa = "pass" if bool(rerun.get("converged")) == bool(own.get("converged")) else "fail"
    tok = m.get("tokens") or {}
    if v.get("migration_kind") == "none" or not v:
        gen_v = "untestable"
    else:
        gen_v = "n/a" if not gen or not gen.get("pairs") else ("pass" if not gen.get("differs") else "fail")
    return {
        "outcome": {
            "converged_self": own.get("converged") if own else None,
            "discrepancies_self": own.get("errors") if own else None,
            "migration_kind": v.get("migration_kind"),
            "behavior_equivalent": beh,
        },
        "judge": {
            "ran": e_ns is not None or e_own is not None,
            "config": cfg,
            "errors_own_config": e_own,
            "errors_no_suppressions": e_ns,
            "categories": cats,
            "_cause_key": cause_key,
        },
        "metrics": {
            "diff_rounds": m.get("diff_py_invocations"),
            "triage_invocations": m.get("triage_py_invocations"),
            "tool_calls": m.get("tool_calls"),
            "api_calls": m.get("api_calls"),
            "wall_clock_s": wall,
            "files_produced": files,
        },
        "tokens": {
            "uncached_input": tok.get("input"), "cache_write_1h": tok.get("write1h"), "cache_read": tok.get("read"),
            "output": tok.get("output"), "thinking": tok.get("thinking"),
            "weighted_input_equivalent": m.get("weighted_input_equivalent"), "notional_usd": m.get("notional_usd"),
        },
        "verification": {
            "converged_from_artifacts": cfa,
            "independent_rebuild": "n/a" if exit_ in (None, "na") else ("pass" if str(exit_) == "0" else "fail"),
            "rebuild_from_record": (fr or {}).get("verdict")
                                   or ("n/a" if v.get("migration_kind") in (None, "none") else "not run"),
            "_from_record": (fr or {}).get("targets"),
            "independent_tests": tests.get("verdict") or "n/a",
            "tests": {"passed": tb.get("passed"), "total": tb.get("total"), "skipped": tb.get("skipped"),
                      "reference_passed": tests.get("reference_passed"), "reference_total": tests.get("reference_total")},
            "generated_file_bytediff": gen_v,
            "_generated": {k: gen.get(k) for k in ("pairs", "identical", "differs")} if gen else None,
            "runtime_output_compare": rt.get("verdict") or "n/a",
            "_runtime": rt.get("verdicts"),
        },
    }


def render(run, date, kept, me, notes):
    o, jg, mt, tk, vf = me["outcome"], me["judge"], me["metrics"], me["tokens"], me["verification"]
    L = ["---", f'run: "{run}"', f'date: "{date}"',
         "# measured fields written by tools/judge/results_header.py from this run's own records",
         "", f"headline: {kept.get('headline', 'TODO')}", "", "outcome:"]
    # The agent's own last diff: from run/agent-parity/diff.json where collection found one; otherwise
    # what the author recorded (an agent may have named its diff differently), never silently null.
    for k in ("converged_self", "discrepancies_self"):
        if o[k] is None and kept.get(k) not in (None, "null", "TODO"):
            o[k] = kept[k]
    L += [f"  converged_self: {yv(o['converged_self']) if not isinstance(o['converged_self'], str) else o['converged_self']}",
          f"  discrepancies_self: {yv(o['discrepancies_self']) if not isinstance(o['discrepancies_self'], str) else o['discrepancies_self']}",
          f"  exclusions: {kept.get('exclusions', '{}')}",
          f"  migration_kind: {o['migration_kind'] or 'TODO'}          # tools/judge/verify_run.sh",
          f"  scope_stop_honored: {kept.get('scope_stop_honored', 'null')}",
          ("  behavior_equivalent: " + (kept.get("behavior_equivalent", "TODO") + "          # the judge said needs_review"
            if o["behavior_equivalent"] == "needs_review" else f"{o['behavior_equivalent'] or 'TODO'}          # judge/verify.json")),
          "", "judge:"]
    # The classification is the author's judgment (results-notes.json, written in by draft_results.py):
    # where the file has one, it is kept. Only a file with none gets the rule table's.
    cats = kept.get("_categories")
    L += [f"  ran: {yv(jg['ran'])}", f"  config: {jg['config']}", f"  errors_own_config: {yv(jg['errors_own_config'])}",
          f"  errors_no_suppressions: {yv(jg['errors_no_suppressions'])}",
          "  categories:" if cats else
          f"  categories:                       # judge/verify.json judge_causes.{jg['_cause_key']} (errors per cause)"]
    if not jg["ran"]:
        L.insert(-1, f"  reason_not_run: {kept.get('reason_not_run', 'TODO')}")
    for c in ("benign", "structural", "behavioral"):
        L.append(f"    {c}: {cats[c]}" if cats else f"    {c}: {json.dumps(jg['categories'][c])}")
    L += ["", "metrics:"] + [f"  {k}: {yv(v)}" for k, v in mt.items()]
    L += ["", "tokens:"] + [f"  {k}: {yv(v)}" for k, v in tk.items()]
    L += ["", "verification:"]
    for k, v in vf.items():
        if k in ("_generated", "_runtime", "_from_record"):
            continue
        if k == "tests":
            L.append("  tests: {" + ", ".join(f"{a}: {yv(b)}" for a, b in v.items()) + "}")
        elif k == "generated_file_bytediff" and vf["_generated"]:
            L.append(f"  generated_file_bytediff: {v}   # {json.dumps(vf['_generated'])}")
        elif k == "rebuild_from_record" and vf["_from_record"]:
            t = vf["_from_record"]
            L.append(f"  rebuild_from_record: {v}   # tools/judge/build_from_record.sh: {t.get('targets_built')} of {t.get('targets_declared')} targets, base image")
        elif k == "runtime_output_compare" and vf["_runtime"]:
            L.append(f"  runtime_output_compare: {v}   # {json.dumps(vf['_runtime'])}")
        else:
            L.append(f"  {k}: {v}")
    L += ["", f"environment_deviations: {kept.get('environment_deviations', '[]')}", "",
          f"findings: {kept.get('findings', '[]')}", "---"]
    for i, line in enumerate(L):
        key = line.split(":", 1)[0].strip()
        if key in notes and not line.lstrip().startswith("#"):
            L[i] = f"{line}   # note: {notes[key]}" if "#" not in line else f"{line}; note: {notes[key]}"
    return "\n".join(L)


def main():
    d = sys.argv[1].rstrip("/")
    run = os.path.basename(d)[:3]
    rp = f"{d}/RESULTS.md"
    text = open(rp).read() if os.path.exists(rp) else ""
    head, body = (text.split("\n---\n", 1) + [""])[:2] if text.startswith("---") else ("", text)
    kept = {}
    for key in JUDGMENT:
        mm = re.search(rf"^\s*{key}: (.*)$", head, re.M)
        if mm:
            val = re.sub(r"\s*#\s*note: .*$", "", mm.group(1))
            kept[key] = val if key == "headline" else re.sub(r"\s+#\s.*$", "", val)
    have = {c: (re.search(rf"^    {c}: (\[.*\])\s*$", head, re.M) or [None, None])[1] for c in ("benign", "structural", "behavioral")}
    if all(have.values()) and any(x != "[]" for x in have.values()):
        kept["_categories"] = have
    notes = {mm.group(1): mm.group(2).strip()
             for mm in re.finditer(r"^\s*(\w+): [^#\n]*#(?:[^\n]*?[;#])?\s*note: (.*)$", head, re.M)}
    date = (re.search(r'^date: "(.*)"', head, re.M) or [None, "YYYY-MM-DD"])[1] if head else "YYYY-MM-DD"
    out = render(run, date, kept, measured(d), notes)
    if "--write" in sys.argv:
        open(rp, "w").write(out + "\n" + body)
        print(f"wrote {rp}")
    else:
        print(out)


if __name__ == "__main__":
    main()
