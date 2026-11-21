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

"""Give the pinned differ the executable alignment the skill-feedback branch's differ does itself.

    tools/judge/basename_align.py CONFIG.json MODEL.cmake.json MODEL.bazel.json   # rewrites CONFIG in place

The branch's `diff.py` aligns a CMake executable with the one Bazel executable whose label basename matches
(`BinRec` <-> `gems:BinRec`), so its agents no longer write those `target_map` entries. The lab's judge runs
the differ pinned at 210b25a, which needs them, and would report every such executable as missing. For each
CMake executable with no `target_map` entry, this adds one when exactly one Bazel executable has that
basename. An existing entry is never changed, and an ambiguous basename is left alone, as the branch leaves
it. Prints what it added. Used for the comparable configuration of the lab's third study only.
"""
import json
import sys


def executables(model):
    return {name for name, t in (model.get("targets") or {}).items() if t.get("kind") == "executable"}


def main():
    cfg_path, cm_path, bz_path = sys.argv[1:4]
    cfg = json.load(open(cfg_path))
    cm, bz = executables(json.load(open(cm_path))), executables(json.load(open(bz_path)))
    tm = dict(cfg.get("target_map") or {})
    by_base = {}
    for label in bz:
        by_base.setdefault(label.rsplit(":", 1)[-1], []).append(label)
    added = {}
    for name in sorted(cm):
        if name in tm or name in bz:
            continue
        cands = by_base.get(name, [])
        if len(cands) == 1:
            added[name] = cands[0]
    tm.update(added)
    cfg["target_map"] = tm
    if added:
        cfg["_basename_align"] = f"{len(added)} target_map entries added by tools/judge/basename_align.py"
    json.dump(cfg, open(cfg_path, "w"), indent=1)
    print(f"basename alignment: {len(added)} entries added" + "".join(f"\n  {k} -> {v}" for k, v in added.items()))


if __name__ == "__main__":
    main()
