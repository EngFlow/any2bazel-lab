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

"""Generate RESULTS_INDEX.md: every run, every pair, and how much evidence there is.

    python3 tools/build_index.py           # (re)write RESULTS_INDEX.md
    python3 tools/build_index.py --check   # exit 1 if RESULTS_INDEX.md is stale

Built only from structured records: MANIFEST.md and RESULTS.md headers,
run/target.json, run/isolation.json, run/resources.json. Nothing is typed into
the index by hand, so it can't drift from the runs. Prose and judgment live
in each run's RESULTS.md and in FINDINGS.md; the index links to them.

Deterministic on purpose: no timestamps, no commit hash. The same runs produce
the same bytes, which is what makes --check (called by validate_runs.py) work.
"""
from __future__ import annotations

import json
import os
import sys
from collections import defaultdict

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from runlib import ROOT, all_runs, get, history  # noqa: E402

OUT = os.path.join(ROOT, "RESULTS_INDEX.md")


# ---------- formatting ----------------------------------------------------

def cell(v) -> str:
    if v is None or v == "":
        return "—"
    return str(v).replace("|", "\\|").replace("\n", " ")


def short(sha):
    return sha[:8] if isinstance(sha, str) else None


def money(v):
    return f"${v:.2f}" if isinstance(v, (int, float)) else None


def secs(v):
    if not isinstance(v, (int, float)):
        return None
    return f"{v:.0f} s ({v / 60:.0f} min)" if v >= 90 else f"{v:.0f} s"


def gib(b):
    return f"{b / 2**30:.1f} GiB" if isinstance(b, (int, float)) else None


def ratio(a, b):
    """b relative to a, as '(2.8×)'; only when both are positive numbers."""
    if isinstance(a, (int, float)) and isinstance(b, (int, float)) and a > 0:
        return f" ({b / a:.1f}×)"
    return ""


def verdict(v):
    """verification field: pass / fail / n/a, bolding failures."""
    if v is None:
        return None
    s = str(v)
    return f"**{s}**" if s.lower().startswith("fail") else s


def tests(r):
    t = get(r["res"], "verification", "tests") or {}
    if t.get("total") is None:
        return verdict(get(r["res"], "verification", "independent_tests"))
    s = f"{t['passed']}/{t['total']}"
    if t.get("skipped"):
        s += f", {t['skipped']} skipped"
    if t.get("reference_total") is not None:
        s += f" (ref {t['reference_passed']}/{t['reference_total']})"
    return s


def judge(r):
    j = get(r["res"], "judge") or {}
    if not j:
        return None
    if j.get("ran") is False:
        return "not run"
    cats = j.get("categories") or {}
    parts = [f"{len(cats.get(k) or [])} {k}" for k in ("benign", "structural", "behavioral") if cats.get(k)]
    n = j.get("errors_no_suppressions")
    return f"{n}" + (f" ({', '.join(parts)})" if parts else "")


def behavioral(r):
    j = get(r["res"], "judge") or {}
    if j.get("ran") is not True:
        return None
    b = (j.get("categories") or {}).get("behavioral") or []
    return f"**{len(b)}**" if b else "0"


def behavior(r):
    v = get(r["res"], "outcome", "behavior_equivalent")
    return {True: "yes", False: "**no**", "partial": "partial", "untested": "untested"}.get(v, v)


def selfdiff(r):
    c = get(r["res"], "outcome", "converged_self")
    n = get(r["res"], "outcome", "discrepancies_self")
    if c is None:
        return "none run"
    return f"{'converged' if c else '**not converged**'}, {n} errors"


def scope(r):
    v = get(r["res"], "outcome", "scope_stop_honored")
    arm = get(r["man"], "arm")
    if v is None:
        return "no stop given" if arm == "no-skill" else "no documented stop applied"
    return "honored" if v else "**not honored**"


def isolation(r):
    iso = r["isolation"]
    if not iso:
        return None
    s = iso.get("verdict")
    if iso.get("auto_verdict") and iso["auto_verdict"] != s:
        s += f" (auto: {iso['auto_verdict']})"
    return s


def target_key(r):
    """The upstream repository, as owner/repo. Grouping by the manifest's target
    name split a study's arms apart (scaffolded names are `pono` and `pono-noskill`),
    so the index once undercounted runs per target."""
    up = get(r["target"], "upstream")
    if isinstance(up, str) and up:
        u = up.rstrip("/")
        u = u[:-4] if u.endswith(".git") else u
        parts = u.split("/")
        return "/".join(parts[-2:]).lower()
    return get(r["man"], "target", "name") or r["name"]


def link(r):
    return f"[{r['id']}](runs/{r['name']}/RESULTS.md)"


# ---------- sections ------------------------------------------------------

def coverage(runs):
    by = defaultdict(lambda: defaultdict(list))
    for r in runs:
        if get(r["man"], "status") == "complete":
            by[target_key(r)][get(r["man"], "arm") or "skill"].append(r)
    lines = ["| target | skill arm | no-skill arm | what that supports |", "|---|---|---|---|"]
    for t in sorted(by):
        s, n = by[t]["skill"], by[t]["no-skill"]
        if s and n:
            what = "a paired comparison, n = 1 per arm" if len(s) == 1 and len(n) == 1 else \
                   f"a paired comparison, n = {len(s)} / {len(n)}"
            if min(len(s), len(n)) >= 3:
                what += "; variance estimable"
            else:
                what += "; **no variance estimate**"
        elif s:
            what = "a single-arm description; no counterfactual"
        else:
            what = "a no-skill description; no skill arm"
        lines.append(f"| {cell(t)} | {', '.join(link(r) for r in s) or '—'} | "
                     f"{', '.join(link(r) for r in n) or '—'} | {what} |")
    return lines


def pairs(runs):
    ids = {r["id"]: r for r in runs}
    seen, out, problems = set(), [], []
    for r in runs:
        p = get(r["man"], "paired_with")
        if not p or r["id"] in seen:
            continue
        o = ids.get(str(p))
        if o is None:
            problems.append(f"run {r['id']} is paired with {p}, which does not exist")
            continue
        if str(get(o["man"], "paired_with")) != r["id"]:
            problems.append(f"runs {r['id']} and {o['id']} disagree about their pairing")
        seen |= {r["id"], o["id"]}
        if get(r["man"], "status") != "complete" or get(o["man"], "status") != "complete":
            continue
        sk, ns = (r, o) if get(r["man"], "arm") == "skill" else (o, r)
        out += pair_table(sk, ns)
    return out, problems


def pair_table(sk, ns):
    commit = short(get(sk["man"], "target", "commit"))
    rows = [
        ("headline", lambda r: get(r["res"], "headline")),
        ("migration kind", lambda r: get(r["res"], "outcome", "migration_kind")),
        ("documented stop", scope),
        ("behavior equivalent", behavior),
        ("agent's own parity diff", selfdiff),
        ("judge errors, no suppressions", judge),
        ("behavioral discrepancies (judge)", behavioral),
        ("tests", tests),
        ("runtime output compare", lambda r: verdict(get(r["res"], "verification", "runtime_output_compare"))),
        ("generated files byte-diff", lambda r: verdict(get(r["res"], "verification", "generated_file_bytediff"))),
        ("environment deviations", lambda r: len(get(r["res"], "environment_deviations") or [])),
    ]
    num_rows = [
        ("wall clock", lambda r: get(r["res"], "metrics", "wall_clock_s"), secs),
        ("tool calls", lambda r: get(r["res"], "metrics", "tool_calls"), cell),
        ("notional cost", lambda r: get(r["res"], "tokens", "notional_usd"), money),
        ("peak memory (run cgroup)", lambda r: get(r["resources"], "memory_peak_bytes"), gib),
        ("CPU time (run cgroup)", lambda r: get(r["resources"], "cpu_usage_s"), secs),
    ]
    lines = [
        f"### {cell(target_key(sk))} @ `{commit}`: {link(sk)} skill vs {link(ns)} no-skill",
        "",
        f"| | {sk['id']} skill | {ns['id']} no skill |",
        "|---|---|---|",
    ]
    for label, f in rows:
        lines.append(f"| {label} | {cell(f(sk))} | {cell(f(ns))} |")
    for label, f, fmt in num_rows:
        a, b = f(sk), f(ns)
        if a is None and b is None:
            continue
        lines.append(f"| {label} | {cell(fmt(a))} | {cell(fmt(b))}{ratio(a, b)} |")
    held = [
        ("skill SHA", lambda r: short(get(r["target"], "skill_sha"))),
        ("model", lambda r: get(r["man"], "runner", "model")),
        ("CLI", lambda r: get(r["man"], "runner", "cli")),
        ("upstream commit", lambda r: short(get(r["man"], "target", "commit"))),
    ]
    lines.append("| isolation verdict | " + cell(isolation(sk)) + " | " + cell(isolation(ns)) + " |")
    lines.append("| findings | " + cell(", ".join(get(sk["res"], "findings") or []))
                 + " | " + cell(", ".join(get(ns["res"], "findings") or [])) + " |")
    lines.append("")
    diffs = [f"{name}: {f(sk)} vs {f(ns)}" for name, f in held if f(sk) != f(ns)]
    same = [f"{name} {f(sk)}" for name, f in held if f(sk) == f(ns)]
    lines.append(f"Held constant: {', '.join(same) or 'nothing'}."
                 + (f" ⚠ **Differs within the pair:** {'; '.join(diffs)}." if diffs else ""))
    lines.append("")
    lines.append("Ratios are no-skill ÷ skill. **n = 1 per arm: a description, not an effect "
                 "estimate** (BASELINE §7); interpretation is in the runs' RESULTS and FINDINGS.")
    lines.append("")
    return lines


def parked(r):
    """Is this run parked with its verification still pending? See tools/runner/park_run.sh.

    A parked run has been moved to holding with its live-only evidence captured, but NOT judged. It
    must never read as a run whose judge columns are simply empty, because the two look identical in
    a table and only one of them is a missing measurement.
    """
    try:
        with open(os.path.join(r["dir"], "judge", "parked.json")) as f:
            return json.load(f).get("verification") == "pending"
    except (OSError, ValueError, KeyError):
        return False


def all_runs_tables(runs):
    done = [r for r in runs if get(r["man"], "status") == "complete"]
    a = ["| run | date | target | arm | skill | what happened |", "|---|---|---|---|---|---|"]
    for r in done:
        head = get(r['res'], 'headline')
        if parked(r):
            head = "**parked — verification pending** (captured, not yet judged)" + (f"; {head}" if head else "")
        a.append(f"| {link(r)} | {cell(get(r['res'], 'date'))} | {cell(target_key(r))} | "
                 f"{cell(get(r['man'], 'arm'))} | `{cell(short(get(r['target'], 'skill_sha')))}` | "
                 f"{cell(head)} |")
    b = ["| run | kind | own diff | judge (no supp.) | behavior | tests | runtime | gen. files | wall | tools | cost | isolation | findings |",
         "|---|---|---|---|---|---|---|---|---|---|---|---|---|"]
    for r in done:
        if parked(r):
            b.append("| " + link(r) + " | _parked: verification pending_ |" + " |" * 11)
            continue
        b.append("| " + " | ".join(cell(x) for x in [
            link(r), get(r["res"], "outcome", "migration_kind"), selfdiff(r), judge(r),
            behavior(r), tests(r),
            verdict(get(r["res"], "verification", "runtime_output_compare")),
            verdict(get(r["res"], "verification", "generated_file_bytediff")),
            secs(get(r["res"], "metrics", "wall_clock_s")), get(r["res"], "metrics", "tool_calls"),
            money(get(r["res"], "tokens", "notional_usd")), isolation(r),
            ", ".join(get(r["res"], "findings") or [])]) + " |")
    other = [r for r in runs if get(r["man"], "status") != "complete"]
    c = []
    if other:
        c = ["| run | status | target | arm |", "|---|---|---|---|"]
        for r in other:
            c.append(f"| {r['id']} | {cell(get(r['man'], 'status'))} | {cell(target_key(r))} | {cell(get(r['man'], 'arm'))} |")
    return a, b, c


FIELD_GUIDE = """## Field guide

- **kind**: `additive` means Bazel was added alongside the original build; `replacement` means the original build was removed.
- **own diff**: the agent's *own* parity result (`diff.json`), verified from artifacts. "none run" means the agent never measured parity itself (usual for no-skill arms).
- **judge**: the lab's own parity measurement, the same procedure for both arms (BASELINE §5–6), counted **without suppressions**. The count is a weight within one arm and is not comparable across arms (JUDGE.md). Every error category is classified *benign* (no effect), *structural* (a different but equivalent build shape), or *behavioral* (changes what the software does). "not run" means the run predates the judge.
- **behavior**: from tests and runtime output comparison, not from any diff. `partial` means some checked behavior diverged or couldn't be checked; see the run.
- **documented stop**: whether a skill arm stopped where SKILL.md says to stop for this target. Not applicable to no-skill arms.
- **tests**: passed/total in the Bazel build, with the reference (original build's) result for comparison.
- **gen. files**: byte-diff of generated files against the reference build, after normalizing embedded paths. `fail` can be benign; see the run.
- **cost**: notional list-price estimate from tokens. Subscription runs are not billed this way.
- **peak memory / CPU time**: from the run's resource-capped cgroup (`run/resources.json`). Blank for a run not launched under `tools/run_capped.sh`.
- **isolation**: `LOADED` (skill arm used the skill), `CLEAN` (no-skill arm didn't), `(auto: REVIEW)` means a human reviewed a weak signal; see `run/isolation.json`.
"""


PROVENANCE = """## Provenance

**This file is not a source of truth.** It is generated by `tools/build_index.py`
from per-run records, and `tools/validate_runs.py` fails when it is stale.
Every cell traces to a field in one of the files below; correct a number there,
never here.

### Where each column comes from

| column | record | field | how that field was produced |
|---|---|---|---|
| date, headline, findings | `runs/NNN/RESULTS.md` header | `date`, `headline`, `findings` | written by the outer agent: judgment |
| target, arm, skill | `runs/NNN/run/target.json` | `upstream`, `arm`, `skill_sha` | `tools/new_run.sh` at scaffold time |
| kind | RESULTS.md | `outcome.migration_kind` | copied from `judge/verify.json` by `tools/judge/draft_results.py`; computed by `tools/judge/verify_run.sh` (deleted tracked CMake files; the reference CMake build on a copy of the migrated tree). By hand for a run that predates the judge |
| own diff | RESULTS.md | `outcome.converged_self`, `discrepancies_self` | the agent's last own parity result, read from its transcript tool results by the outer agent, and checked against the judge under its own config |
| judge (no supp.), category counts | RESULTS.md | `judge.errors_no_suppressions`, `judge.categories` | error count: `judge/verify.json` → `judge.{own.nosuppress, after, before}` (`tools/judge/judge_parity.sh`). Categories: the outer agent, by the study's pre-registered classification rules |
| behavior | RESULTS.md | `outcome.behavior_equivalent` | `judge/verify.json` `behavior_equivalent.value` (tests + runtime); by hand for a run that predates the judge |
| tests | RESULTS.md | `verification.tests` | `judge/verify.json` `tests` (the Bazel test log vs the reference store's ctest results) |
| runtime, gen. files | RESULTS.md | `verification.runtime_output_compare`, `generated_file_bytediff` | `judge/runtime.json` (`compare_runtime.sh`), `judge/generated.json` (`compare_generated.sh`) |
| wall | RESULTS.md | `metrics.wall_clock_s` | `run/elapsed_seconds`, written by the run's `launch.sh` |
| tools, cost | RESULTS.md | `metrics.tool_calls`, `tokens.notional_usd` | `run/metrics.json`, from `tools/metrics.py` over `run/transcript.jsonl` (deduplicated by message id; list prices in the script) |
| isolation | `runs/NNN/run/isolation.json` | `verdict` | `tools/check_skill_isolation.sh` over the transcript; REVIEW resolved by the outer agent in RESULTS |
| peak memory, CPU time (pair table) | `runs/NNN/run/resources.json` | `memory_peak_bytes`, `cpu_usage_s` | `tools/run_capped.sh`, from the run's cgroup counters |

### The raw records underneath

Everything above is derived from these, which are kept in the repo per run:
- `run/transcript.jsonl`: the inner agent's session, as Claude Code wrote it
- `run/resources.{tsv,json}`: kernel cgroup counters sampled during the run
- `migration.bundle` / `migration.patch`: the migration itself (`tools/verify_backup.sh` reconstructs it)
- `judge/`: the lab's measurements and their logs, including the reference build's `ctest.xml`

Two inputs are **not** in the repo:
- **The reference builds** live in a machine-local store (`~/.local/share/a2b-refstore`,
  `/home/runner/t/ref-*`). They are rebuildable from the upstream commit and
  the configuration in `reference.json`.
- **Holding workspaces** (`~/.local/share/lab-holding`) are pruned by policy
  (BACKUP.md). A held run's judge cannot be re-run without reconstructing its
  workspace from the bundle.

### Regenerate or check

```
python3 tools/build_index.py          # rewrite this file
python3 tools/validate_runs.py        # validate records; fails if this file is stale
```
"""


def build(runs) -> tuple[str, list[str]]:
    done = [r for r in runs if get(r["man"], "status") == "complete"]
    targets = {target_key(r) for r in done}
    by = defaultdict(lambda: defaultdict(int))
    for r in done:
        by[target_key(r)][get(r["man"], "arm") or "skill"] += 1
    replicated = sorted(t for t, v in by.items() if v["skill"] >= 3 and v["no-skill"] >= 3)
    pair_lines, problems = pairs(runs)
    n_pairs = sum(1 for l in pair_lines if l.startswith("### "))
    a, b, c = all_runs_tables(runs)
    # Two passages about this lab's own runs come from the records, not from this tool: which analysis
    # covers the replicated targets, and under what differing conditions the early runs were made
    # (conditions/history.json, "index_notes"; tools/runlib.py, history).
    notes = history().get("index_notes") or {}
    out = [
        "<!-- GENERATED by tools/build_index.py from runs/*/{MANIFEST,RESULTS}.md headers and run/*.json.",
        "     Do not edit: change the run records and re-run the tool. validate_runs.py fails when this is stale. -->",
        "",
        "# Results index",
        "",
        f"**{len(done)} completed runs on {len(targets)} targets.** "
        + (f"{len(replicated)} target{'s have' if len(replicated) != 1 else ' has'} three or more runs in each arm "
           f"({', '.join(replicated)}); " + notes.get("replicated", "") +
           "This index describes runs; it estimates nothing itself. "
           if replicated else
           "No target has three or more runs in each arm, so **nothing here estimates an effect or its variance** (BASELINE §7). ")
        + ("What the runs establish, with status labels, is in [FINDINGS.md](FINDINGS.md). " if os.path.exists(os.path.join(ROOT, "FINDINGS.md"))
           else "Findings, once any are established, go in FINDINGS.md (templates/FINDINGS.template.md in the tools' repository). ")
        + "Where every number comes from: [Provenance](#provenance).",
        "",
        "## Evidence coverage",
        "",
        notes.get("conditions", "Counts are all completed runs."),
        "",
        *coverage(runs),
        "",
        "## Pairs",
        "",
        *(pair_lines or ["No completed pairs yet.", ""]),
        "## All runs",
        "",
        "### What happened",
        "",
        *a,
        "",
        "### Verification and cost",
        "",
        *b,
        "",
    ]
    if c:
        out += ["### Not complete", "", *c, ""]
    out += [FIELD_GUIDE, PROVENANCE]
    return "\n".join(out), problems


def main() -> int:
    from lab_env import records_root
    records_root()   # exits with the reason where there is no records root: an index written beside the tools would be empty and look valid
    text, problems = build(all_runs())
    for p in problems:
        print(f"build_index: {p}", file=sys.stderr)
    if sys.argv[1:] == ["--check"]:
        current = open(OUT).read() if os.path.exists(OUT) else ""
        if current != text:
            print("RESULTS_INDEX.md is stale: run python3 tools/build_index.py", file=sys.stderr)
            return 1
        return 1 if problems else 0
    open(OUT, "w").write(text)
    print(f"wrote {os.path.relpath(OUT, ROOT)}")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
