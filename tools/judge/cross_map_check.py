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

"""How much of a pair's parity difference is the migrations, and how much is the judge's own config?

    tools/judge/cross_map_check.py SKILL_RUN NOSKILL_RUN [...]      # one or more pairs by run number, skill arm first
    tools/judge/cross_map_check.py 073 074 075 076

The judge reduces both arms to a "comparable" config by the same rule, but the two configs do not come
from the same place: the skill arm's is reduced from the map its AGENT DECLARED, and the no-skill
arm's from the spec's `path_map`, which the lab AUTHORED FROM THE REFERENCE ALONE before either arm
ran (verify_run.sh writes that arm's config from it when the run is judged). The rule is
symmetric; the readings need not be. On cmake the skill arm's map is worth ~960 errors, which is
larger than the 542-error gap between the arms that it was invoked to explain.

This re-diffs the SKILL arm's own stored models under the NO-SKILL arm's authored include map, and
prints both numbers. It reads only stored artifacts — no rebuild, no run, nothing written to any run
directory — so it is safe to run at any time, including while a run is live.

The bazel-out configuration directory is respelled for whichever config the skill arm built at
(cmake's arm pins `-c opt` in its .bazelrc, and the authored map names `k8-fastbuild`). Without that,
every one of the arm's sources shows an unmapped root and the result is a spelling accident rather
than a measurement: on cmake it inflated 1,020 to 1,095.

⚠ THESE NUMBERS WOBBLE BY ±1, and that is the KNOWN PYTHONHASHSEED dependence, not a bug
here: the pinned differ compares one arbitrary variant of a source compiled more than once, so the
count depends on set iteration order. qgis's comparable count alternates between 8,568 and 8,569 on
identical stored inputs across repeated runs. A delta of a few errors in the table below means
nothing; use tools/judge/hashseed_sweep.sh if a delta that small ever matters. The deltas this tool
exists to find are hundreds.

RESULT IS SUPPLEMENTARY. It is not a judged variant and nothing here may be reported as a run's parity
number. What it licenses is a statement about whether the two arms' error counts can be compared to
each other AT ALL on that target: where the delta is ~0 (bitcoin, qgis) they can; where it is large
(openttd, cmake) they cannot, and the pair's cross-arm claims have to rest on source coverage and
the behavioral causes instead, neither of which passes through the map.
"""
import collections
import glob
import json
import os
import subprocess
import sys
import tempfile

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
from lab_env import records_root  # noqa: E402

ROOT = records_root(None)   # the records root where one is set; else the root this file was reached under
USAGE = """usage: tools/judge/cross_map_check.py SKILL_RUN NOSKILL_RUN [SKILL_RUN NOSKILL_RUN ...]
  Each pair is two run numbers of one target, the skill arm's first: cross_map_check.py 073 074
  For each it prints the skill arm's error count under its own map and under the no-skill arm's."""


def judge_scripts(run_dir):
    """The PINNED differ this run was judged with — never whatever is installed today."""
    sha = json.load(open(f"{run_dir}/judge/summary.json"))["judge_sha"]
    p = f"/srv/a2b/judge/{sha}/scripts/diff.py"
    if not os.path.exists(p):
        sys.exit(f"pinned judge {sha} is not installed: tools/judge/install_judge.sh {sha}")
    return p


def run_dir(n):
    g = glob.glob(os.path.join(ROOT, f"runs/{n}-*/"))
    return g[0].rstrip("/") if g else None


def diff(differ, cmake_model, bazel_model, cfg):
    with tempfile.NamedTemporaryFile("w", suffix=".json", delete=False) as f:
        json.dump(cfg, f)
        p = f.name
    try:
        r = subprocess.run([sys.executable, differ, cmake_model, bazel_model, p],
                           capture_output=True, text=True)
        if not r.stdout.strip():
            return None, (r.stderr or "no output")[-200:]
        d = json.loads(r.stdout)
        kinds = collections.Counter(x.get("kind") for x in d["discrepancies"]
                                    if x.get("severity") == "error")
        return (d["errors"], dict(kinds)), None
    finally:
        os.unlink(p)


def crossed(own, authored):
    """The authored map's substance, spelled for the arm it is being applied to."""
    x = {k: v for k, v in own.items() if k in ("target_map", "dep_map", "bazel_args")}
    im = [dict(e) for e in (authored.get("ignore") or {}).get("include_map", [])]
    tos = {e["to"] for e in im if "bazel-out" in e.get("from", "")} or {"@gendir"}
    to = sorted(tos)[0]
    for cfg in ("k8-opt", "k8-fastbuild"):
        if not any(e.get("from") == f"bazel-out/{cfg}/bin" for e in im):
            im.append({"from": f"bazel-out/{cfg}/bin", "to": to})
    x["ignore"] = {"include_map": im, "source_map": []}
    x["include_tests"] = False
    x["_judge"] = ("SUPPLEMENTARY, not a §6.2 variant: the no-skill arm's authored include_map applied "
                   "to the skill arm's models, bazel-out config dir respelled.")
    return x


def main():
    args = sys.argv[1:]
    if not args or len(args) % 2 or any(a.startswith("-") for a in args):   # no pairs named: there is no default
        print(USAGE, file=sys.stderr)
        return 2
    os.chdir(ROOT)
    pairs = [(args[i], args[i + 1]) for i in range(0, len(args), 2)]
    print(f"{'pair':12s} {'target':14s} {'own map':>9s} {'authored':>9s} {'delta':>8s}   includes_diff")
    for sk, ns in pairs:
        ds, dn = run_dir(sk), run_dir(ns)
        tgt = os.path.basename(ds).split("-", 1)[1] if ds else "?"
        need = [f"{ds}/judge/model.cmake.json", f"{ds}/judge/model.bazel.default.json",
                f"{ds}/judge/config.comparable.json", f"{dn}/judge/config.comparable.json"]
        if not (ds and dn and all(os.path.exists(p) for p in need)):
            # A skill arm that never built has no models, and that is a fact about the pair,
            # not an error here.
            print(f"{sk}/{ns:<8s} {tgt:14s} {'—':>9s} {'—':>9s} {'':>8s}   no stored models "
                  f"(did the skill arm build?)")
            continue
        differ = judge_scripts(ds)
        own = json.load(open(need[2]))
        a, ea = diff(differ, need[0], need[1], own)
        b, eb = diff(differ, need[0], need[1], crossed(own, json.load(open(need[3]))))
        if not a or not b:
            print(f"{sk}/{ns:<8s} {tgt:14s} diff failed: {ea or eb}")
            continue
        print(f"{sk}/{ns:<8s} {tgt:14s} {a[0]:>9d} {b[0]:>9d} {b[0] - a[0]:>+8d}   "
              f"{a[1].get('includes_diff', 0)} → {b[1].get('includes_diff', 0)}")
    print("\nSupplementary. Not a judged variant; never report these as a run's parity number.")
    print("Deltas of a few errors are the known PYTHONHASHSEED wobble, not signal.")
    print("A large delta means the two arms' error counts are not comparable to each other on that")
    print("target — rest the cross-arm claims on source coverage and the behavioral causes instead.")


if __name__ == "__main__":
    sys.exit(main())
