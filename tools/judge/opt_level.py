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

"""opt_level_compare: what optimization and debug level each side actually compiles at.

    python3 tools/judge/opt_level.py runs/NNN [--judge-dir SUB] [--out FILE]
    python3 tools/judge/opt_level.py --models A.json B.json          # ad hoc, prints JSON

WHY THIS IS A SEPARATE TOOL (found by an adversarial review).
The lab's parity differ is the skill's own, pinned, and its `canonicalize.py` discards
`-O*` and `-g*` on both sides via IGNORABLE_FLAG_PREFIXES. So **an optimization-level difference is
invisible to the parity diff**: one run's CMake side compiles at `-O3`, its Bazel side at `-O2`, and
the diff reports zero discrepancies. Part of "20 skill runs, no behavioral cause" is that
blindness.

Patching the pinned differ would break the frozen judge for the whole study. So this tool reads the levels
straight out of the two extracted models' raw `arguments` — which the differ never touches — and
reports them beside the parity result, per run.

What it does NOT do: decide anything. It produces the histogram; the cause classification and the RESULTS
prose read it. A difference here is a real behavioral difference in the built artifact (speed, inlining,
assertions via `-DNDEBUG` are a separate cause id), and it is reported as such rather than scored.

Output (`judge/opt_level.json` by default):
  {"cmake": {"opt": {"-O2": 140, "(none)": 3}, "debug": {...}, "actions": 143},
   "bazel": {...},
   "opt_sets_equal": false, "debug_sets_equal": true,
   "cmake_dominant_opt": "-O2", "bazel_dominant_opt": "-O0", "differs": true}

Exit 0 on success, 2 when a model is missing or unreadable — never a silent "they match".
"""
import collections
import json
import os
import re
import sys

OPT = re.compile(r"^-O(?:[0-3sgzf]?[\w-]*)?$")   # -O, -O0..-O3, -Os, -Ofast, -Og, -Oz
DBG = re.compile(r"^-g(?:[0-3]|gdb|line-tables-only|split-dwarf|dwarf.*)?$")
COMPILE_MNEMONICS = {"CppCompile", "CCompile", "CppCompileAction"}


def levels(model: dict) -> dict:
    """Histogram of the optimization and debug flag on each compile action.

    The LAST occurrence wins, as it does for the compiler itself: `-O2 ... -O0` compiles at -O0, and a
    tool that reported "-O2 is present" would be reporting something the build never did.
    """
    opt = collections.Counter()
    dbg = collections.Counter()
    n = 0
    for t in (model.get("targets") or {}).values():
        for a in t.get("actions") or []:
            args = a.get("arguments") or []
            if a.get("mnemonic") not in COMPILE_MNEMONICS and "-c" not in args:
                continue
            n += 1
            o = [x for x in args if OPT.match(x)]
            d = [x for x in args if DBG.match(x)]
            opt[o[-1] if o else "(none)"] += 1
            dbg[d[-1] if d else "(none)"] += 1
    return {"opt": dict(opt.most_common()), "debug": dict(dbg.most_common()), "actions": n}


def compare(cm: dict, bz: dict) -> dict:
    a, b = levels(cm), levels(bz)
    out = {"cmake": a, "bazel": b}
    out["opt_sets_equal"] = set(a["opt"]) == set(b["opt"])
    out["debug_sets_equal"] = set(a["debug"]) == set(b["debug"])
    out["cmake_dominant_opt"] = next(iter(a["opt"]), None)
    out["bazel_dominant_opt"] = next(iter(b["opt"]), None)
    out["differs"] = not (out["opt_sets_equal"] and out["debug_sets_equal"])
    # The case worth naming loudly: both sides compile everything at one level, and the levels differ.
    out["uniform_and_different"] = (
        len(a["opt"]) == 1 and len(b["opt"]) == 1 and out["cmake_dominant_opt"] != out["bazel_dominant_opt"]
    )
    return out


def load(p: str) -> dict:
    try:
        return json.load(open(p))
    except (OSError, ValueError) as e:
        print(f"opt_level: cannot read {p}: {e}", file=sys.stderr)
        sys.exit(2)


def main(argv):
    if "--models" in argv:
        i = argv.index("--models")
        cm, bz = argv[i + 1], argv[i + 2]
        print(json.dumps(compare(load(cm), load(bz)), indent=1))
        return 0
    if len(argv) < 2 or argv[1].startswith("-"):
        print(__doc__.strip().splitlines()[2], file=sys.stderr)
        return 2
    d = argv[1].rstrip("/")
    sub = ""
    if "--judge-dir" in argv:
        sub = "/" + argv[argv.index("--judge-dir") + 1]
    j = f"{d}/judge{sub}"
    out = argv[argv.index("--out") + 1] if "--out" in argv else f"{j}/opt_level.json"
    res = compare(load(f"{j}/model.cmake.json"), load(f"{j}/model.bazel.json"))
    os.makedirs(os.path.dirname(out) or ".", exist_ok=True)
    json.dump(res, open(out, "w"), indent=1)
    c, b = res["cmake_dominant_opt"], res["bazel_dominant_opt"]
    print(f"opt_level: cmake {c} ({res['cmake']['actions']} actions), bazel {b} "
          f"({res['bazel']['actions']}), differs={res['differs']} -> {out}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
