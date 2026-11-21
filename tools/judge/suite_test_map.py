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

"""Draft judge/test-map.json for data-driven ctest suites run by one Bazel test each.

    python3 tools/judge/suite_test_map.py runs/NNN --logs LOGS.txt [--write]

For ctest names `<suite>__<case>[__strip]` (jansson's test/suites), map every case
of a suite to the one Bazel test whose log reports `<suite>: N/N passed` with N
equal to the reference's number of `<suite>__*` ctest cases. Anything else is left
unmapped (and verify_run.sh keeps saying needs_review). It never maps on name alone.

LOGS.txt is yours to make, while the run's workspace is live: one line per Bazel test, its label, a
tab, and the last summary line of that test's own log (as the runner, the file
bazel-testlogs/<package>/<name>/test.log under the workspace). The three summary forms this tool
knows are in the code below; a suite runner that prints another needs its pattern added.
The outer agent still reads the suite runner once per run, since the count
equality shows coverage but not how the cases were run; the check is recorded in
the reason.
"""
import argparse
import collections
import json
import re
import sys


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("run")
    ap.add_argument("--logs", required=True)
    ap.add_argument("--runner-read", default="", help="what the outer agent checked in the suite runner script")
    ap.add_argument("--write", action="store_true")
    a = ap.parse_args()
    D = a.run.rstrip("/")
    names = [l.split("\t")[0] for l in open(f"{D}/judge/verify/ctest-commands.tsv") if "\t" in l]
    per_suite = collections.Counter(n.split("__")[0] for n in names if "__" in n)
    logs = {}
    for l in open(a.logs):
        if "\t" in l:
            label, line = l.rstrip("\n").split("\t", 1)
            # "valid: 68/68 passed" (two jansson runs) or "test/suites/valid: 68 runs, 0 failures" (a third)
            m = re.search(r"([\w-]+):\s*(\d+)/(\d+)\s+passed", line)
            if m and m.group(2) == m.group(3):
                logs[m.group(1)] = (label, int(m.group(3)))
            m = re.search(r"(?:[\w./-]*/)?([\w-]+):\s*(\d+) runs, 0 failures", line)
            if m:
                logs[m.group(1)] = (label, int(m.group(2)))
            # "valid: 68 passed, 0 failed" (a later run)
            m = re.search(r"([\w-]+):\s*(\d+) passed, 0 failed", line)
            if m:
                logs[m.group(1)] = (label, int(m.group(2)))
    out, report = {}, []
    for suite, n in sorted(per_suite.items()):
        if suite in logs and logs[suite][1] == n:
            label = logs[suite][0]
            for name in names:
                if name.split("__")[0] == suite and "__" in name:
                    out[name] = {"labels": [label], "reason": (
                        f"data-driven suite case; {label}'s test.log reports {suite}: {n}/{n} passed, equal to the reference's "
                        f"{n} '{suite}__*' ctest cases" + (f"; {a.runner_read}" if a.runner_read else "") +
                        " (tools/judge/suite_test_map.py)")}
            report.append(f"{suite}: {n} cases -> {label}")
        else:
            report.append(f"{suite}: {n} cases NOT mapped (log: {logs.get(suite)})")
    print("\n".join(report))
    if a.write:
        json.dump(out, open(f"{D}/judge/test-map.json", "w"), indent=1)
        print(f"wrote {D}/judge/test-map.json ({len(out)} entries)")


if __name__ == "__main__":
    sys.exit(main())
