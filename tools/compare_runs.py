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

"""Tabulate runs and summarize them by arm, target, skill version, or model.

    tools/compare_runs.py                          # one row per run, markdown
    tools/compare_runs.py --by arm                 # median / range / mean±sd per arm
    tools/compare_runs.py --by target,arm          # per target, per arm
    tools/compare_runs.py --pairs                  # skill vs no-skill on the same target
    tools/compare_runs.py --where arm=skill --where skill=d4a3d243 --format csv
    tools/compare_runs.py --columns all --format json

Reads, per run: MANIFEST.md and RESULTS.md headers, run/target.json,
run/metrics.json, run/isolation.json. A value missing from every source is shown
as blank, never as 0.

By default only COMPARABLE runs are summarized: status complete, and an
isolation verdict matching the arm (LOADED for skill, CLEAN for no-skill). Other
runs still appear in the per-run table, with the reason in `excluded`.
`--include-unverified` overrides this, and says so in the output.

It also warns whenever a summary mixes things that should be held constant:
skill SHA, model, CLI version, or offered toolchain.
"""
from __future__ import annotations

import argparse
import csv
import glob
import json
import os
import re
import statistics
import sys
from collections import defaultdict

import yaml

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from lab_env import records_root  # noqa: E402

ROOT = records_root(None)   # the records root where one is set; else the root this file was reached under

# (column, how to compute it from the merged sources). Order is display order.
COLUMNS = {
    "run":           lambda s: s["id"],
    "target":        lambda s: target_name(s),
    "arm":           lambda s: g(s, "man", "arm") or g(s, "tj", "arm"),
    "paired_with":   lambda s: g(s, "man", "paired_with"),
    "status":        lambda s: g(s, "man", "status"),
    "excluded":      lambda s: s["excluded"],
    "isolation":     lambda s: g(s, "iso", "verdict"),
    "skill":         lambda s: short(g(s, "tj", "skill_sha") or g(s, "man", "skill", "sha")),
    "model":         lambda s: g(s, "met", "model") or g(s, "man", "runner", "model"),
    "cli":           lambda s: g(s, "met", "cli_version") or g(s, "man", "runner", "cli"),
    "toolchain":     lambda s: toolchain(s),
    "commit":        lambda s: short(g(s, "man", "target", "commit")),
    "tus":           lambda s: num(g(s, "man", "target", "scale", "translation_units")),
    "targets":       lambda s: num(g(s, "man", "target", "scale", "targets")),
    "triggers":      lambda s: ",".join(t.get("trigger", "?") for t in (g(s, "man", "scope_triggers") or [])),
    # Source coverage: the share of the reference's compiled sources the migration also compiles
    # (tools/judge/source_coverage.py). The same denominator in both arms, so the one measure of
    # completeness that can be set side by side.
    "coverage":      lambda s: num(g(s, "cov", "coverage")),
    # The agent's OWN parity diff (null when it ran none), and the lab's judge counted without the
    # agent's suppressions. Neither count is comparable across arms (JUDGE.md): the arms' configs come
    # from different places. They are here to be read within an arm.
    "converged":     lambda s: g(s, "res", "outcome", "converged_self"),
    "discrepancies": lambda s: num(g(s, "res", "outcome", "discrepancies_self")),
    "judge_errors":  lambda s: num(g(s, "res", "judge", "errors_no_suppressions")),
    "kind":          lambda s: g(s, "res", "outcome", "migration_kind"),
    "behavior":      lambda s: g(s, "res", "outcome", "behavior_equivalent"),
    "diff_rounds":   lambda s: num(g(s, "res", "metrics", "diff_rounds") or g(s, "met", "diff_py_invocations")),
    "tool_calls":    lambda s: num(g(s, "met", "tool_calls") or g(s, "res", "metrics", "tool_calls")),
    "api_calls":     lambda s: num(g(s, "met", "api_calls") or g(s, "res", "metrics", "api_calls")),
    "wall_s":        lambda s: num(g(s, "res", "metrics", "wall_clock_s") or s["elapsed"]),
    "output_tok":    lambda s: num(g(s, "met", "tokens", "output")),
    "thinking_tok":  lambda s: num(g(s, "met", "tokens", "thinking")),
    "cache_read_tok": lambda s: num(g(s, "met", "tokens", "read")),
    "usd":           lambda s: num(g(s, "met", "notional_usd")),
    "rebuild":       lambda s: g(s, "res", "verification", "independent_rebuild"),
    "tests":         lambda s: g(s, "res", "verification", "independent_tests"),
    "gen_bytediff":  lambda s: g(s, "res", "verification", "generated_file_bytediff"),
    "findings":      lambda s: ",".join(g(s, "res", "findings") or g(s, "man", "findings") or []),
}
DEFAULT = ["run", "target", "arm", "isolation", "skill", "converged", "discrepancies",
           "diff_rounds", "tool_calls", "wall_s", "usd", "rebuild", "tests", "gen_bytediff", "excluded"]
NUMERIC = ["coverage", "discrepancies", "judge_errors", "diff_rounds", "tool_calls", "api_calls", "wall_s",
           "output_tok", "thinking_tok", "cache_read_tok", "usd"]
RATES = ["converged", "rebuild", "tests", "gen_bytediff"]   # reported as pass-rate k/n
HELD_CONSTANT = ["skill", "model", "cli", "toolchain"]


def g(s, src, *path):
    v = s.get(src) or {}
    for p in path:
        if not isinstance(v, dict):
            return None
        v = v.get(p)
    return v


def short(sha):
    return sha[:8] if isinstance(sha, str) else None


def num(v):
    return v if isinstance(v, (int, float)) and not isinstance(v, bool) else None


def toolchain(s):
    e = g(s, "tj", "environment_offered") or g(s, "man", "environment_offered") or {}
    ver = lambda x: (re.search(r"\d+(\.\d+)+", str(x)) or [None])[0]
    parts = [f"{k}{ver(e.get(k))}" for k in ("bazel", "cmake", "gcc") if e.get(k)]
    return " ".join(parts) or None


def header(path):
    try:
        m = re.match(r"^---\n(.*?)\n---", open(path, errors="ignore").read(), re.S)
        return (yaml.safe_load(m.group(1)) or {}) if m else {}
    except (OSError, yaml.YAMLError):
        return {}


def load_json(path):
    try:
        return json.load(open(path))
    except (OSError, ValueError):
        return {}


def load(root):
    rows = []
    for d in sorted(glob.glob(os.path.join(root, "runs", "*", ""))):
        rid = os.path.basename(d.rstrip("/")).split("-")[0]
        s = {
            "id": rid,
            "man": header(os.path.join(d, "MANIFEST.md")),
            "res": header(os.path.join(d, "RESULTS.md")),
            "tj": load_json(os.path.join(d, "run", "target.json")),
            "met": load_json(os.path.join(d, "run", "metrics.json")),
            "iso": load_json(os.path.join(d, "run", "isolation.json")),
            "cov": load_json(os.path.join(d, "judge", "source-coverage.json")),
        }
        try:
            s["elapsed"] = int(open(os.path.join(d, "run", "elapsed_seconds")).read().strip())
        except (OSError, ValueError):
            s["elapsed"] = None
        s["excluded"] = exclusion_reason(s)
        rows.append({c: f(s) for c, f in COLUMNS.items()})
    return rows


def exclusion_reason(s):
    arm = g(s, "man", "arm") or g(s, "tj", "arm") or "skill"
    status = g(s, "man", "status")
    if status != "complete":
        return f"status={status}"
    want = {"skill": "LOADED", "no-skill": "CLEAN"}.get(arm)
    got = g(s, "iso", "verdict")
    if got is None:
        return "isolation unchecked"
    if got != want:
        return f"isolation {got}"
    return ""


def fmt(v):
    if v is None:
        return ""
    if isinstance(v, float):
        return f"{v:.2f}" if abs(v) < 100 else f"{v:,.0f}"
    if isinstance(v, int) and not isinstance(v, bool):
        return f"{v:,}" if abs(v) >= 10000 else str(v)
    return str(v)


def emit(rows, cols, fmt_name, out=sys.stdout):
    if fmt_name == "json":
        json.dump([{c: r.get(c) for c in cols} for r in rows], out, indent=1, default=str)
        out.write("\n")
    elif fmt_name == "csv":
        w = csv.writer(out)
        w.writerow(cols)
        for r in rows:
            w.writerow(["" if r.get(c) is None else r.get(c) for c in cols])
    else:
        cells = [[fmt(r.get(c)) for c in cols] for r in rows]
        widths = [max([len(c)] + [len(row[i]) for row in cells]) for i, c in enumerate(cols)]
        line = lambda xs: "| " + " | ".join(x.ljust(w) for x, w in zip(xs, widths)) + " |"
        out.write(line(cols) + "\n")
        out.write("|" + "|".join("-" * (w + 2) for w in widths) + "|\n")
        for row in cells:
            out.write(line(row) + "\n")


def present(v):
    return v not in (None, "n/a", "N/A", "TODO")


def median(vals):
    m = statistics.median(vals)
    return int(m) if float(m).is_integer() else m


def rate(rs, c):
    vals = [r[c] for r in rs if present(r.get(c))]
    return (sum(map(passed, vals)), len(vals))


def passed(v):
    if v is True:
        return True
    return isinstance(v, str) and v.lower().startswith("pass")


def summarize(rows, keys, metrics, raw=False):
    groups = defaultdict(list)
    for r in rows:
        groups[tuple(r.get(k) for k in keys)].append(r)
    out = []
    for gk, rs in sorted(groups.items(), key=lambda kv: [str(x) for x in kv[0]]):
        row = dict(zip(keys, gk))
        row["n"] = len(rs)
        for c in RATES:
            k, n = rate(rs, c)
            row[c] = ({"passed": k, "n": n} if raw else f"{k}/{n}") if n else None
        for c in metrics:
            vals = [r[c] for r in rs if r.get(c) is not None]
            if not vals:
                row[c] = None
                continue
            st = {"n": len(vals), "median": median(vals), "min": min(vals), "max": max(vals),
                  "sd": statistics.stdev(vals) if len(vals) > 1 else None}
            if raw:
                row[c] = st
            elif len(vals) == 1:
                row[c] = fmt(vals[0])
            else:
                row[c] = f"{fmt(st['median'])} [{fmt(st['min'])}–{fmt(st['max'])}] sd {fmt(float(st['sd']))}"
        out.append(row)
    return out


def target_name(s):
    """The target, the same in both arms. new_run.sh names a no-skill run's directory and manifest
    `<target>-noskill`, so the suffix is the arm and not part of the target: with it left on, no pair
    ever shared a row of --pairs, and --by target,arm listed every project twice."""
    name = g(s, "man", "target", "name")
    arm = g(s, "man", "arm") or g(s, "tj", "arm")
    if isinstance(name, str) and arm == "no-skill" and name.endswith("-noskill"):
        return name[:-len("-noskill")]
    return name


def pairs(rows):
    """Median per (target, arm), then skill minus no-skill per target."""
    by = defaultdict(lambda: defaultdict(list))
    for r in rows:
        by[r["target"]][r["arm"]].append(r)
    out = []
    for target, arms in sorted(by.items(), key=lambda kv: str(kv[0])):
        sk, ns = arms.get("skill", []), arms.get("no-skill", [])
        row = {"target": target, "n_skill": len(sk), "n_noskill": len(ns)}
        for c in RATES:
            (ka, na), (kb, nb) = rate(sk, c), rate(ns, c)
            row[c] = f"{ka}/{na} vs {kb}/{nb}" if na or nb else None
        for c in ["coverage", "tool_calls", "wall_s", "usd"]:
            a = [r[c] for r in sk if r.get(c) is not None]
            b = [r[c] for r in ns if r.get(c) is not None]
            if a and b:
                ma, mb = median(a), median(b)
                row[c] = f"{fmt(ma)} vs {fmt(mb)} (Δ {fmt(ma - mb)})"
            else:
                row[c] = "—"
        out.append(row)
    return out


def warnings(rows, keys):
    """Things that vary within a group but should have been held constant."""
    groups = defaultdict(list)
    for r in rows:
        groups[tuple(r.get(k) for k in keys)].append(r)
    msgs = []
    for gk, rs in groups.items():
        label = ", ".join(f"{k}={v}" for k, v in zip(keys, gk)) or "all runs"
        for c in HELD_CONSTANT:
            if c in keys:
                continue
            vals = sorted({str(r.get(c)) for r in rs})
            if len(vals) > 1:
                ids = defaultdict(list)
                for r in rs:
                    ids[str(r.get(c))].append(r["run"])
                detail = "; ".join(f"{v}: {','.join(i)}" for v, i in sorted(ids.items()))
                msgs.append(f"{label}: mixes {c} ({detail})")
        if 0 < len(rs) < 3 and keys:
            msgs.append(f"{label}: n={len(rs)} — a description, not an estimate")
    return msgs


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--root", default=ROOT, help="lab root containing runs/ (default: this repo)")
    ap.add_argument("--where", action="append", default=[], metavar="COL=VALUE",
                    help="filter; repeatable; VALUE may be a comma list, e.g. run=001,002")
    ap.add_argument("--by", help="summarize by columns, e.g. arm or target,arm")
    ap.add_argument("--pairs", action="store_true", help="skill vs no-skill per target")
    ap.add_argument("--columns", help="comma list for the per-run table, or 'all'")
    ap.add_argument("--metrics", default="diff_rounds,tool_calls,wall_s,usd",
                    help=f"numeric columns for --by, or 'all' ({','.join(NUMERIC)})")
    ap.add_argument("--format", choices=["md", "csv", "json"], default="md")
    ap.add_argument("--include-unverified", action="store_true",
                    help="summarize runs that are incomplete or whose isolation is unverified")
    a = ap.parse_args()

    rows = load(a.root)
    for w in a.where:
        col, _, val = w.partition("=")
        if col not in COLUMNS:
            sys.exit(f"unknown column '{col}'; known: {', '.join(COLUMNS)}")
        allowed = set(val.split(","))
        rows = [r for r in rows if str(r.get(col)) in allowed
                or (col == "skill" and any(str(r.get(col) or "").startswith(v) for v in allowed))]

    if not (a.by or a.pairs):
        cols = list(COLUMNS) if a.columns == "all" else (a.columns.split(",") if a.columns else DEFAULT)
        emit(rows, cols, a.format)
        msgs = warnings(rows, [])
    else:
        dropped = [r for r in rows if r["excluded"]]
        use = rows if a.include_unverified else [r for r in rows if not r["excluded"]]
        keys = ["target", "arm"] if a.pairs else a.by.split(",")
        if a.pairs:
            table = pairs(use)
            emit(table, list(table[0]) if table else ["target"], a.format)
        else:
            metrics = NUMERIC if a.metrics == "all" else a.metrics.split(",")
            if set(metrics) - set(NUMERIC):
                sys.exit(f"--metrics: not numeric: {sorted(set(metrics) - set(NUMERIC))}")
            table = summarize(use, keys, metrics, raw=a.format == "json")
            cols = keys + ["n"] + RATES + metrics
            emit(table, cols, a.format)
        msgs = warnings(use, keys)
        if dropped and not a.include_unverified:
            msgs.append("not summarized: " + "; ".join(f"{r['run']} ({r['excluded']})" for r in dropped))
        elif a.include_unverified and dropped:
            msgs.append("--include-unverified: summary INCLUDES " + ", ".join(r["run"] for r in dropped))

    for m in msgs:
        print(f"warning: {m}", file=sys.stderr)


if __name__ == "__main__":
    main()
