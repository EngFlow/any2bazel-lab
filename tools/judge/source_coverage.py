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

"""How much of the reference's source did this migration actually compile?

    tools/judge/source_coverage.py runs/NNN-slug [...]     # one or many
    tools/judge/source_coverage.py --all                   # every run with both models

WHY. The question "did the two arms attempt the same job?" was being answered with
the **compile-action ratio**, and that ratio does not answer it. Bazel emits one action per *object*,
so a PIC and a non-PIC object of one source count as two units of work. On openttd it read the two
arms as 1.92x apart when their source sets are identical — 534 files each, 522 of them compiled twice
in the no-skill arm. On gdal's no-skill arm it read 108.3% "coverage" of the reference, a figure that
cannot be true of a coverage measure and should have condemned it on sight.

So count **distinct compiled sources**, and report coverage as the share of the REFERENCE's sources
that appear in the migration's. That denominator is the same for both arms of a target by
construction — it is the same reference model — which is the property the action ratio lacked.

This tool only reads models already stored by `judge_parity.sh`. It runs no build, needs no live
tree, and changes no existing measure: it is additive. Nothing here
is a verdict — `coverage` is a number to report beside the parity counts, not a pass mark.

⚠ Two normalisations, both necessary, both narrow:
  - `bazel-out/<cfg>/...` is rewritten to `bazel-out/<cfg>/...` so that one generated file does not
    read as two sources merely because the arms compiled in different configurations (openttd's
    `generated/rev.cpp` under k8-fastbuild vs k8-opt was exactly this).
  - Nothing else is rewritten. In particular no attempt is made to match a generated file on one side
    to its counterpart on the other; those surface honestly as reference-only or migration-only.
"""
import argparse
import collections
import glob
import json
import os
import re
import sys

CFG = re.compile(r"^bazel-out/[^/]+/")


def compiled_sources(model_path):
    """Distinct sources with a compile action, and how many actions each got."""
    with open(model_path) as f:
        targets = json.load(f)["targets"]
    counts = collections.Counter()
    actions = 0
    for t in targets.values():
        for a in (t.get("actions") or []):
            args = a.get("arguments") or []
            actions += 1
            for i, x in enumerate(args):
                if x == "-c" and i + 1 < len(args):
                    counts[CFG.sub("bazel-out/<cfg>/", args[i + 1])] += 1
                    break
    return counts, actions


def report(run_dir):
    j = os.path.join(run_dir, "judge")
    mb, mc = os.path.join(j, "model.bazel.json"), os.path.join(j, "model.cmake.json")
    if not (os.path.exists(mb) and os.path.exists(mc)):
        return None  # no comparable build: migration_kind none, or never judged
    bazel, b_actions = compiled_sources(mb)
    ref, c_actions = compiled_sources(mc)
    covered = set(bazel) & set(ref)
    out = {
        "reference_sources": len(ref),
        "migration_sources": len(bazel),
        "covered": len(covered),
        "coverage": round(len(covered) / len(ref), 4) if ref else None,
        "migration_only": len(set(bazel) - set(ref)),
        "reference_only": len(set(ref) - set(bazel)),
        "compile_actions": {"reference": c_actions, "migration": b_actions},
        "action_ratio_DO_NOT_USE_AS_SCOPE": round(b_actions / c_actions, 3) if c_actions else None,
        "duplication": {
            "reference": dict(sorted(collections.Counter(ref.values()).items())),
            "migration": dict(sorted(collections.Counter(bazel.values()).items())),
        },
        "_note": ("coverage = share of the REFERENCE's distinct compiled sources that the migration "
                  "also compiles. The same denominator in both arms of a target. The action ratio "
                  "counts a PIC and a non-PIC object of one source as two, so it is recorded here only "
                  "to be labelled unusable."),
    }
    with open(os.path.join(j, "source-coverage.json"), "w") as f:
        json.dump(out, f, indent=1)
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("runs", nargs="*")
    ap.add_argument("--all", action="store_true")
    a = ap.parse_args()
    runs = sorted(glob.glob("runs/[0-9][0-9][0-9]-*")) if a.all else a.runs
    if not runs:
        sys.exit("usage: source_coverage.py runs/NNN-slug [...] | --all")

    print(f"{'run':30} {'ref src':>8} {'mig src':>8} {'covered':>8} {'coverage':>9} "
          f"{'mig-only':>9} {'act ratio':>10}")
    shown = 0
    for r in runs:
        out = report(r.rstrip("/"))
        if out is None:
            if not a.all:
                print(f"{os.path.basename(r):30}  no comparable build (no stored models)")
            continue
        shown += 1
        print(f"{os.path.basename(r):30} {out['reference_sources']:8} {out['migration_sources']:8} "
              f"{out['covered']:8} {out['coverage']:8.1%} {out['migration_only']:9} "
              f"{out['action_ratio_DO_NOT_USE_AS_SCOPE']:9.2f}x")
    if not shown:
        print("(no run had both models stored)")
    else:
        print("\nact ratio is printed only to show how far it diverges from coverage. "
              "Do not use it as scope.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
