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

"""What the differ normalized away: real command differences that no parity number reports.

    python3 tools/judge/normalized_away.py runs/NNN [--judge-dir SUB] [--out FILE]
    python3 tools/judge/normalized_away.py --models A.json B.json [--diff D.json]

WHY. The skill's claim is action-level parity — "iterating until Bazel's build
actions match the reference build", "every TU compiled with equivalent flags/defines/includes". Two
words carry the exceptions: *equivalent*, not identical, and *correctness-relevant*. Operationally
that means three whole classes of real difference never reach a parity number:

  1. the ignore list      `canonicalize.py`'s IGNORABLE_FLAG_PREFIXES — `-O*`, `-g*`, dep-file
                          bookkeeping, sysroot selection (every project with a level to preserve
                          had it changed, in both arms, across two studies)
  2. driver mechanics     `-c`, `-o`, `-x`, wrapper paths — hardcoded as universal facts
  3. the asymmetry        anything the Bazel side ADDS (`diff.py` errors only on a CMake flag
                          missing from the Bazel side; extra Bazel flags are tolerated, by design and
                          by documentation)

Each exclusion is defensible on its own. Together they mean "0 discrepancies" is a narrower statement
than a reader will take it for, and **a reader is entitled to decide for themselves** whether a
migration that changed the optimization level, or added a flag, migrated the project. This tool
restores that choice: it reports the differences, bucketed by the reason they were excluded, and
classifies nothing.

The prefix lists are IMPORTED from the pinned differ, never copied, so this cannot drift from the tool
it is describing. If the skill's idea of noise changes, so does this report.

Output (`judge/normalized_away.json`):
  {"buckets": {"ignorable": {"-O3": {"side": "cmake", "actions": 94}, ...},
               "driver_mechanics": {...}, "bazel_only_tolerated": {...}, "other": {...}},
   "reported_in_diff": ["-Werror", ...],      # tokens that DID reach a discrepancy; excluded here
   "summary": {"ignorable": 2, "bazel_only_tolerated": 19, ...}}

Limitation, stated because it bounds the number: tokens are counted over the project-wide vocabulary
of compile and link actions, not per aligned TU. A token that is a real discrepancy on some TUs and
normalized on others is credited to the discrepancy and not counted here — so this **under**-reports.
"""
import argparse
import collections
import importlib.util
import json
import os
import sys

REF_DIFFER_SHA = "210b25a1159039e98640b4c4ece1252daff13c7b"   # as in tools/judge/lib.sh
_RUN_SKILL_SHA = ""   # set by main() from the run under analysis


def pinned_path():
    """canonicalize.py of the differ to read the prefix lists from, chosen as tools/judge/lib.sh's
    ref_judge_sha does: the study's pinned judge (A2B_JUDGE_SHA), else the reference differ where it is
    installed, else the run's own skill version."""
    import subprocess
    setting = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "lab_setting.sh")
    fallback = REF_DIFFER_SHA if os.path.exists(f"/srv/a2b/judge/{REF_DIFFER_SHA}/scripts/canonicalize.py") else _RUN_SKILL_SHA
    r = subprocess.run([setting, "judge-sha"] + ([fallback] if fallback else []), capture_output=True, text=True)
    if r.returncode != 0:
        print(f"normalized_away: {r.stderr.strip()}", file=sys.stderr)
        sys.exit(2)
    return f"/srv/a2b/judge/{r.stdout.strip()}/scripts/canonicalize.py"


def load_canonicalize(path=None):
    """Import the PINNED differ's own prefix lists, so this report cannot drift from it."""
    path = path or pinned_path()
    spec = importlib.util.spec_from_file_location("pinned_canonicalize", path)
    if spec is None or spec.loader is None:
        print(f"normalized_away: cannot load {path}", file=sys.stderr)
        sys.exit(2)
    m = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(m)
    return m


def vocabulary(model):
    """Every flag-shaped token in the model's compile and link actions, with how many actions carry it."""
    compile_v, link_v = collections.Counter(), collections.Counter()
    for t in (model.get("targets") or {}).values():
        for a in t.get("actions") or []:
            args = a.get("arguments") or []
            mn = a.get("mnemonic") or ""
            is_compile = mn in ("CppCompile", "CCompile") or "-c" in args
            for tok in args:
                if not tok.startswith("-"):
                    continue
                (compile_v if is_compile else link_v)[tok] += 1
    return compile_v, link_v


def reported_tokens(diff):
    """Tokens that reached a discrepancy. They are already visible; this report is about the rest."""
    seen = set()
    for d in (diff or {}).get("discrepancies") or []:
        for k in ("cmake_only", "bazel_only"):
            for t in d.get(k) or []:
                seen.add(t)
    return seen


def matched_prefix(tok, prefixes):
    """The prefix that matched, so value-carrying tokens collapse to one entry.

    `-frandom-seed=` is derived from the output path, so a project produces one distinct token per
    action — 182 of them on pono. Counting those as 182 differences would drown the summary that a
    report is meant to quote. They are one difference: "Bazel seeds randomness per output".
    """
    for p in prefixes:
        if tok.startswith(p) and tok != p:
            return p + "*"
    return tok


def bucket_of(tok, C, is_link):
    ig = C.IGNORABLE_LINK_PREFIXES if is_link else C.IGNORABLE_FLAG_PREFIXES
    if tok.startswith(tuple(ig)):
        return "ignorable"
    pair = C._LINK_PAIR_FLAGS if is_link else C._DRIVER_PAIR_FLAGS
    if tok in pair:
        return "driver_mechanics"
    if tok.startswith(tuple(C.BAZEL_NOISE_FLAG_PREFIXES)):
        return "toolchain_noise"
    if tok.startswith(tuple(C.BAZEL_TOLERATED_FLAG_PREFIXES)):
        return "toolchain_tolerated"
    return "other"


def analyse(cmake, bazel, diff):
    C = load_canonicalize()
    reported = reported_tokens(diff)
    buckets = collections.defaultdict(dict)
    for is_link in (False, True):
        cv = vocabulary(cmake)[1 if is_link else 0]
        bv = vocabulary(bazel)[1 if is_link else 0]
        for tok in sorted(set(cv) ^ set(bv)):          # present on exactly one side
            if tok in reported:
                continue                                # already visible as a discrepancy
            side = "cmake" if tok in cv else "bazel"
            b = bucket_of(tok, C, is_link)
            if b == "other" and side == "bazel":
                b = "bazel_only_tolerated"              # additions never raise, whatever they are
            shown = tok
            if b == "toolchain_noise":
                shown = matched_prefix(tok, C.BAZEL_NOISE_FLAG_PREFIXES)
            elif b == "toolchain_tolerated":
                shown = matched_prefix(tok, C.BAZEL_TOLERATED_FLAG_PREFIXES)
            key = f"{shown} [link]" if is_link else shown
            if key in buckets[b]:
                buckets[b][key]["actions"] += (cv if side == "cmake" else bv)[tok]
                buckets[b][key]["tokens"] = buckets[b][key].get("tokens", 1) + 1
                continue
            buckets[b][key] = {"side": side, "actions": (cv if side == "cmake" else bv)[tok]}
    summary = {k: len(v) for k, v in sorted(buckets.items())}
    return {"buckets": {k: buckets[k] for k in sorted(buckets)},
            "reported_in_diff": sorted(reported),
            "summary": summary,
            "note": ("Differences present in the raw build commands that reach no parity number. "
                     "Bucket names are the differ's own reasons. Counted over the project-wide token "
                     "vocabulary, so a token that is a real discrepancy on some TUs is credited there "
                     "and not here: this under-reports.")}


def load(p):
    try:
        return json.load(open(p))
    except (OSError, ValueError) as e:
        print(f"normalized_away: cannot read {p}: {e}", file=sys.stderr)
        sys.exit(2)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("run", nargs="?")
    ap.add_argument("--models", nargs=2)
    ap.add_argument("--diff")
    ap.add_argument("--judge-dir", default="")
    ap.add_argument("--out")
    a = ap.parse_args()
    if a.models:
        res = analyse(load(a.models[0]), load(a.models[1]), load(a.diff) if a.diff else None)
        print(json.dumps(res, indent=1))
        return 0
    if not a.run:
        print("usage: normalized_away.py runs/NNN [--out FILE]", file=sys.stderr)
        return 2
    d = a.run.rstrip("/")
    global _RUN_SKILL_SHA
    try:
        _RUN_SKILL_SHA = (load(f"{d}/run/target.json").get("skill_sha") or "").strip()
    except (OSError, ValueError):
        _RUN_SKILL_SHA = ""
    j = f"{d}/judge" + (f"/{a.judge_dir}" if a.judge_dir else "")
    diff = None
    for cand in ("diff.variant.comparable.json", "diff.comparable.json", "diff.variant.own.json",
                 "diff.own.json", "diff.variant.path-identity.json", "diff.path-identity.json"):
        if os.path.exists(f"{j}/{cand}"):
            diff = load(f"{j}/{cand}")
            break
    if diff is None:
        print(f"normalized_away: no diff.*.json in {j}; judge the run first", file=sys.stderr)
        return 2
    res = analyse(load(f"{j}/model.cmake.json"), load(f"{j}/model.bazel.json"), diff)
    out = a.out or f"{j}/normalized_away.json"
    os.makedirs(os.path.dirname(out) or ".", exist_ok=True)
    json.dump(res, open(out, "w"), indent=1)
    print(f"normalized_away: {res['summary']} -> {out}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
