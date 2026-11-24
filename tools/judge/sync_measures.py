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

"""Keep verify.json's embedded `measures` summary identical to judge/measures.json, which is the authority.

    python3 tools/judge/sync_measures.py runs/NNN [...]        # rewrite the embedded copy from measures.json
    python3 tools/judge/sync_measures.py --check runs/NNN [...]  # exit 1, listing every disagreement

WHY (2026-09-24, found by an outside reviewer and confirmed [ran V0850]). `run_measures.py` rewrites
judge/measures.json after the tests step, but verify_run.sh copied its fields into verify.json only inside
the judge step. A tests-only re-judge therefore left two versions of one measurement: run 080 read
tests_migrated_fraction 0.998 in the file and 0.0 in verify.json after its wrapper test map, and 042,
045, 046 and 053 disagreed the same way. The report's extractor preferred the embedded copy, so its
data carried the stale values (nothing rendered them). Now verify_run.sh calls this at its end,
whatever steps ran, and validate_runs.py calls --check over every run.

The first lab's records carry both under that lab's name for its second study, the file and the key
(tools/runlib.py, FIRST_LAB_NAMES). They are read and checked as they are; a copy this tool rewrites is
written under `measures`.
"""
import json, os, sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
from runlib import FIRST_LAB_NAMES, judge_file, named  # noqa: E402


def summary(m):
    """The embedded form: exactly what verify_run.sh has always copied."""
    return {"configuration_kept": m["configuration_kept"]["value"],
            "configuration_differs": m["configuration_kept"].get("decided_differently"),
            "tests_migrated_fraction": m["tests_migrated_fraction"]["value"],
            "checkable": m["tests_migrated_fraction"]["checkable"],
            "end_state": {k: v for k, v in m["end_state"].items() if k != "final_message"}}


def embed(v, want):
    """Put the summary in a verify.json dict under `measures`, in place of a copy under the earlier name."""
    v.pop(FIRST_LAB_NAMES["measures"], None)
    v["measures"] = want
    return v


def one(run, check):
    mp, vp = judge_file(run, "measures.json"), os.path.join(run.rstrip("/"), "judge", "verify.json")
    if not (os.path.exists(mp) and os.path.exists(vp)):
        return []
    want = summary(json.load(open(mp)))
    v = json.load(open(vp))
    have = named(v, "measures")
    if have == want:
        return []
    mn = f"judge/{os.path.basename(mp)}"
    if check:
        keys = sorted(k for k in want if (have or {}).get(k) != want[k]) if have is not None else ["(absent)"]
        return [f"{run}: verify.json's measures summary disagrees with {mn} on {', '.join(keys)}"]
    json.dump(embed(v, want), open(vp, "w"), indent=2)
    print(f"{run}: verify.json's measures summary synchronised from {mn}")
    return []


def main():
    args = sys.argv[1:]
    check = "--check" in args
    runs = [a for a in args if a != "--check"]
    if not runs:
        sys.exit(__doc__)
    problems = [p for r in runs for p in one(r, check)]
    for p in problems:
        print(p)
    sys.exit(1 if problems else 0)


if __name__ == "__main__":
    main()
