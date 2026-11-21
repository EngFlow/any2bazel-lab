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

"""Fill a new run's MANIFEST.md from its study's target spec. tools/wave/scaffold.sh calls both forms.

    tools/wave/manifest_fill.py --check SPEC TARGET
        Before a run number is spent: is everything the manifest takes from the spec there, and does
        it render into templates/MANIFEST.template.md leaving no TODO? Exit 2 with the reason if not.

    tools/wave/manifest_fill.py SPEC TARGET RUNDIR ARM PHASE WAVE PREP_JSON
        After new_run.sh: record the spec, target, arm, phase, wave and prep in run/target.json
        (under the key `study`) and fill the manifest.

The --check form exists because the fill used to be the first thing to read these fields, after
new_run.sh had allocated the number: a spec with a missing field, or with a character the fill could
not write, cost a run number.
"""
import json
import os
import re
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
from runlib import FIRST_LAB_NAMES  # noqa: E402


class SpecError(Exception):
    pass


def parts(spec, tgt):
    """Everything the manifest takes from the spec, as text. Raises SpecError naming what is missing."""
    try:
        t = spec["targets"][tgt]
        c = spec["common"]
        scale = (t["scale"]["translation_units"], t["scale"]["targets"])
        if t["scope_triggers"]:
            # ensure_ascii=False: a quotation of the skill's own words is written as it reads.
            q = lambda v: json.dumps(v, ensure_ascii=False)
            triggers = "scope_triggers:\n" + "".join(
                f"  - trigger: {q(s['trigger'])}\n    count: {s['count']}\n    note: {q(s['note'])}\n"
                f"    skill_position: {q(s['skill_position'])}\n" for s in t["scope_triggers"])
        else:
            triggers = "scope_triggers: []         # none: inside the documented scope\n"
        r = t["reference"]
        if not r["build_dir"]:      # absent: KeyError, reported below. Empty or null: the judge would name its store "null"
            raise SpecError(f"reference.build_dir is empty for target {tgt!r}: name the reference's build directory, usually \"build\"")
        cfg = r["configure_cmd"] or ("cmake " + " ".join(r["cmake_args"]) if r["cmake_args"] else "cmake (defaults)")
        ref = (f"reference_build:\n  - config: {json.dumps(((r['setup'] + ' && ') if r['setup'] else '') + cfg, ensure_ascii=False)}\n"
               f"    result: \"built as runner into the reference store by tools/judge/prepare_reference.sh at verification; see judge/reference/reference.json\"\n")
        sr = c.get("stall_rule")
        if sr is not None:      # tools/monitor/watch_run.sh reads both; with one missing, the rule never fires
            for k in ("idle_min", "no_progress_min"):
                if not isinstance(sr.get(k), (int, float)) or isinstance(sr.get(k), bool) or sr[k] <= 0:
                    raise SpecError(f"common.stall_rule needs both idle_min and no_progress_min as numbers of minutes; {k} is {sr.get(k)!r} "
                                    "(leave the whole rule out for none)")
        bodies = [c["intent"] + "\n\n" + t["purpose"],
                  "\n".join(f"- {w}" for w in c["withheld"]),
                  c["informative"]]
    except KeyError as e:
        raise SpecError(f"the spec lacks {e} (for target {tgt!r}, or under \"common\"); templates/targets.example.json shows every field")
    except TypeError as e:
        raise SpecError(f"a field of the spec has the wrong shape for target {tgt!r}: {e}")
    return scale, triggers, ref, bodies


def fill(m, spec_parts, prep):
    """The manifest text with the spec's parts written in. `prep` is the prep record, or None."""
    scale, triggers, ref, bodies = spec_parts
    m = m.replace("translation_units: TODO", f"translation_units: {scale[0]}")
    m = m.replace("targets: TODO", f"targets: {scale[1]}")
    # A function as the replacement: re.sub would otherwise read the text's own backslashes as escapes.
    m = re.sub(r"scope_triggers: \[\][^\n]*\n(#[^\n]*\n)*", lambda _: triggers, m, count=1)
    m = re.sub(r"reference_build: \[\][^\n]*\n(#[^\n]*\n)*", lambda _: ref, m, count=1)
    if prep:
        m = m.replace("environment_offered:",
                      f"prep:                      # run/target.json study.prep\n  command: {json.dumps(prep['command'], ensure_ascii=False)}\n"
                      f"  result: \"exit {prep['exit']} in {prep['seconds']}s, {prep['files']} files, content {prep['content_sha256'][:12]}\"\n\n"
                      "environment_offered:", 1)
    for b in bodies:
        m = m.replace("\nTODO\n", "\n" + b + "\n", 1)
    return m


def todos(m):
    return [l for l in m.splitlines() if "TODO" in l]


def main(argv):
    if len(argv) == 4 and argv[1] == "--check":
        spec_p, tgt = argv[2:]
        try:
            spec = json.load(open(spec_p))
            if tgt not in (spec.get("targets") or {}):
                raise SpecError(f"no target {tgt!r} in {spec_p}")
            p = parts(spec, tgt)
        except (OSError, ValueError, SpecError) as e:
            print(f"scaffold: {spec_p} cannot fill a manifest: {e}", file=sys.stderr)
            return 2
        template = os.path.join(os.path.dirname(os.path.abspath(__file__)), "../../templates/MANIFEST.template.md")
        left = todos(fill(open(template).read(), p, None))
        if left:
            print(f"scaffold: {spec_p}, target {tgt!r}, leaves TODOs in the manifest template:\n" + "\n".join(left), file=sys.stderr)
            return 2
        return 0
    if len(argv) != 8:
        print(__doc__, file=sys.stderr)
        return 2
    spec_p, tgt, d, arm, phase, wave, prep = argv[1:]
    spec = json.load(open(spec_p))
    tj = f"{d}/run/target.json"
    td = json.load(open(tj))
    td.pop(FIRST_LAB_NAMES["study"], None)   # a run filled before the key had this name: one record, not two
    td["study"] = {"spec": spec_p, "target": tgt, "arm": arm, "phase": int(phase) if phase else None,
                   "wave": wave or None, "prep": json.loads(prep)}
    json.dump(td, open(tj, "w"), indent=2)
    m = fill(open(f"{d}/MANIFEST.md").read(), parts(spec, tgt), json.loads(prep))
    open(f"{d}/MANIFEST.md", "w").write(m)
    left = todos(m)
    if left:
        print("MANIFEST still has TODOs:\n" + "\n".join(left), file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
