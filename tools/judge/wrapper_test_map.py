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

"""Draft judge/test-map.json for a reference whose ctest entries all run a WRAPPER script on the real test
binary, so neither the ctest name nor the ctest command's executable names the test.

    python3 tools/judge/wrapper_test_map.py runs/NNN [--write]

WHY (yugabyte-db). ADD_YB_TEST (cmake_modules/YugabyteTesting.cmake) names each test
`<prefix>_<binary>` and registers it as `build-support/run-test.sh <build>/tests-<prefix>/<binary>`. The
judge matches a ctest entry to a Bazel test by normalised name, then by the executable the command runs;
here the executable is always run-test.sh, so one run's 664 Bazel tests matched none of the reference's
574 passing ones.

The rule, read from the REFERENCE's own add_test lines: the command's first argument after the wrapper is
the binary; a Bazel test target matches when its name is that binary's name and, if several do, when its
package's last directory is the ctest prefix. Exactly one candidate, or no entry. Every entry carries its
reason, as test-map.json requires, and the map is the same rule for both arms of a target.
Dry run by default: prints counts and a sample; --write writes judge/test-map.json.
"""
import argparse, json, os, re, subprocess, sys

LAB = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
AS = os.path.join(LAB, "tools", "runner", "as_runner.sh")
RUNNER_TMP = "/home/runner/t"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("run")
    ap.add_argument("--write", action="store_true")
    a = ap.parse_args()
    J = os.path.join(a.run.rstrip("/"), "judge")
    ref = json.load(open(os.path.join(J, "reference", "reference.json")))
    store, bdir = f"{RUNNER_TMP}/ref-{ref['store_id']}", ref["build_dir"]
    b = f"{store}/ref/{bdir}"
    out = subprocess.run([AS, store, "--", "bash", "-c",
                          f'cd "{b}" && grep -rh "^add_test" --include=CTestTestfile.cmake .'],
                         capture_output=True, text=True).stdout
    tests = {}
    for line in out.splitlines():
        m = re.match(r'add_test\((?:\[=\[)?([^\] "]+)(?:\]=\])?\s+"([^"]+)"\s+"([^"]+)"', line)
        if m:
            tests[m.group(1)] = (m.group(2), m.group(3))
    labels = [l.strip() for l in open(os.path.join(J, "verify", "bazel-test-targets.txt")) if l.startswith("//")]
    by_name = {}
    for l in labels:
        by_name.setdefault(l.split(":")[-1], []).append(l)
    ctest = {t["name"]: t["status"] for t in (ref.get("ctest") or {}).get("tests", [])}
    tmap, none, ambiguous = {}, [], []
    for name, (wrapper, arg) in sorted(tests.items()):
        if not arg.startswith(b + "/"):
            none.append(name); continue
        rel = os.path.relpath(arg, b)                       # tests-<prefix>/<binary>
        d, binary = os.path.split(rel)
        prefix = d[len("tests-"):] if d.startswith("tests-") else d
        c = by_name.get(binary, [])
        if len(c) > 1:
            c = [l for l in c if l[2:].split(":")[0].split("/")[-1] == prefix]
        if len(c) == 1:
            tmap[name] = {"labels": c, "reason": f"ctest runs {os.path.basename(wrapper)} on {rel}; the one Bazel test "
                          f"named {binary} (package {c[0][2:].split(':')[0]}) [wrapper_test_map.py]"}
        elif c:
            ambiguous.append((name, c))
        else:
            none.append(name)
    passing = [n for n, s in ctest.items() if s == "passed"]
    print(f"ctest entries {len(tests)} (wrapper commands); Bazel test targets {len(labels)}")
    print(f"mapped {len(tmap)}, of which reference-passing {sum(1 for n in tmap if ctest.get(n) == 'passed')} of {len(passing)}; "
          f"no candidate {len(none)}; ambiguous {len(ambiguous)}")
    for n, c in ambiguous[:5]:
        print(f"  ambiguous: {n}: {c}")
    for n in none[:8]:
        print(f"  no candidate: {n}")
    for n in list(tmap)[:3]:
        print(f"  e.g. {n} -> {tmap[n]['labels'][0]}")
    if a.write:
        p = os.path.join(J, "test-map.json")
        if os.path.exists(p):
            sys.exit(f"REFUSING: {p} exists; this tool drafts a map, it does not merge one")
        json.dump(tmap, open(p, "w"), indent=1)
        print(f"wrote {p}")


if __name__ == "__main__":
    main()
