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

"""The reference side of case matching: the cases each reference-passing ctest entry runs, by asking the
REFERENCE's own binary, restricted by the entry's own filter.

    python3 tools/judge/reference_case_index.py runs/NNN-slug

Reads the lab's reference store (as runner; the store is not written: listings run from a scratch
directory beside it and their output goes to the lab side), and writes judge/reference-cases/:
  index.json      per entry: command, framework, filter, the cases it runs (or null: one case, and why)
  <exe>.<flag>.txt  each binary's raw listing, verbatim (RUNBOOK, "Keep the literal record")

The test registrations are read from the build tree's CMake test files, every `add_test` in
CTestTestfile.cmake and in the `*_tests.cmake` files gtest_discover_tests writes. `ctest --show-only`
would give the same, but it writes into the build tree, which the store's manifest covers.

The listing flags and parsers are test_case_index.py's, so the reference side and the Bazel side name
cases identically. That is what lets a case be matched by name at all.
"""
import fnmatch
import json
import os
import re
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
LAB = os.path.abspath(os.path.join(HERE, "..", ".."))
sys.path.insert(0, HERE)
from test_case_index import parse_catch2, parse_gtest, parse_qtest, parse_boost, looks_like_usage  # noqa: E402

AS = os.path.join(LAB, "tools", "runner", "as_runner.sh")
RUNNER_TMP = "/home/runner/t"
INTERPRETERS = {"python", "python3", "cmake", "ctest", "bash", "sh", "perl", "env", "blender", "xvfb-run",
                "valgrind", "run-test.sh", "node", "java"}
# ⚠ GoogleTest FIRST. A GoogleTest binary ignores a flag it does not know and RUNS ITS WHOLE SUITE, so asking
# it `--list-tests` first (test_case_index.py's order) runs every test in the reference store. Catch2, QtTest
# and Boost.Test reject an unknown flag and exit, so they are safe to ask second.
FLAGS = (("--gtest_list_tests", parse_gtest, "googletest"), ("--list-tests", parse_catch2, "catch2"),
         ("-functions", parse_qtest, "qtest"), ("--list_content", parse_boost, "boost.test"))


# CMake's create_test_sourcelist driver (cmake's kwsys tests) answers an unknown argument with
# "Available tests:" and numbered names, which parse_catch2 reads as a Catch2 listing ("0. testEncode").
# It is a usage message, not a case list: each entry runs one named test, so the entry is one case.
DRIVER = re.compile(r"^Available tests:\s*$|is an invalid test name", re.M)


def as_runner(cwd, *cmd, timeout=120):
    try:
        p = subprocess.run([AS, cwd, "--", *cmd], capture_output=True, text=True, timeout=timeout, errors="replace")
        return p.returncode, p.stdout, p.stderr
    except subprocess.TimeoutExpired:
        return 124, "", "timeout"


def cmake_tokens(s):
    """CMake's argument syntax: bracket arguments [=*[...]=*], quoted "..." with escapes, unquoted words."""
    out, i, n = [], 0, len(s)
    while i < n:
        c = s[i]
        if c.isspace():
            i += 1
            continue
        m = re.match(r"\[(=*)\[", s[i:])
        if m:
            close = "]" + m.group(1) + "]"
            j = s.find(close, i + len(m.group(0)))
            j = n if j < 0 else j
            out.append(s[i + len(m.group(0)):j]); i = j + len(close)
        elif c == '"':
            j, buf = i + 1, []
            while j < n and s[j] != '"':
                if s[j] == "\\" and j + 1 < n:
                    buf.append(s[j + 1]); j += 2
                else:
                    buf.append(s[j]); j += 1
            out.append("".join(buf)); i = j + 1
        else:
            j = i
            while j < n and not s[j].isspace():
                j += 1
            out.append(s[i:j]); i = j
    return out


def calls(text, name):
    """Every `name(...)` call's argument text, bracket- and quote-aware for the closing parenthesis."""
    for m in re.finditer(r"(?im)^\s*" + name + r"\s*\(", text):
        i, depth, n = m.end(), 1, len(text)
        start = i
        while i < n and depth:
            bm = re.match(r"\[(=*)\[", text[i:])
            if bm:
                j = text.find("]" + bm.group(1) + "]", i + len(bm.group(0)))
                i = n if j < 0 else j + len(bm.group(1)) + 2
                continue
            c = text[i]
            if c == '"':
                i += 1
                while i < n and text[i] != '"':
                    i += 2 if text[i] == "\\" else 1
            elif c == "(":
                depth += 1
            elif c == ")":
                depth -= 1
            i += 1
        yield text[start:i - 1]


def registrations(files_text):
    tests, props = {}, {}
    for a in calls(files_text, "add_test"):
        t = cmake_tokens(a)
        if not t:
            continue
        if t[0] == "NAME" and "COMMAND" in t:
            name, cmd = t[1], t[t.index("COMMAND") + 1:]
            cut = [k for k in ("CONFIGURATIONS", "WORKING_DIRECTORY", "COMMAND_EXPAND_LISTS") if k in cmd]
            cmd = cmd[:min(cmd.index(k) for k in cut)] if cut else cmd
        else:
            name, cmd = t[0], t[1:]
        tests[name] = cmd
    for a in calls(files_text, "set_tests_properties"):
        t = cmake_tokens(a)
        if "PROPERTIES" not in t:
            continue
        k = t.index("PROPERTIES")
        kv = dict(zip(t[k + 1::2], t[k + 2::2]))
        for name in t[:k]:
            props.setdefault(name, {}).update(kv)
    return tests, props


def gtest_filter(cases, f):
    pos, _, neg = f.partition("-")
    pp = [p for p in pos.split(":") if p] or ["*"]
    nn = [p for p in neg.split(":") if p]
    return [c for c in cases if any(fnmatch.fnmatchcase(c, p) for p in pp) and not any(fnmatch.fnmatchcase(c, p) for p in nn)]


# Options that take a VALUE as the next argument; the value is not a test-name filter. ⚠ qgis passes
# `-maxwarnings 10000` to every QtTest binary, and reading `10000` as a function-name filter selected no case
# on all 387 of them (first pass).
VALUE_OPTS = {"qtest": {"-o", "-maxwarnings", "-eventdelay", "-keydelay", "-mousedelay", "-platform", "-iterations",
                        "-median", "-minimumvalue", "-minimumtotal", "-callgrind", "-perfcounter", "-seed"},
              "catch2": {"-o", "--out", "-r", "--reporter", "-d", "--durations", "-x", "--abort-x", "-w", "--warn",
                         "--order", "--rng-seed", "-v", "--verbosity", "-c", "--section", "--shard-count",
                         "--shard-index", "--colour-mode", "--benchmark-samples", "--benchmark-resamples",
                         "--benchmark-confidence-interval", "--benchmark-warmup-time", "-D", "--min-duration"}}


def positional(framework, args):
    out, skip = [], False
    for a in args:
        if skip:
            skip = False
            continue
        if a in VALUE_OPTS.get(framework, ()):
            skip = True
            continue
        if not a.startswith("-"):
            out.append(a)
    return out


def restrict(framework, cases, args):
    """The entry's own filter applied to its binary's listing: (cases, filter text) or (None, why)."""
    if framework == "googletest":
        f = [a.split("=", 1)[1] for a in args if a.startswith("--gtest_filter=")]
        live = [c for c in cases if "DISABLED_" not in c]
        return (gtest_filter(live, f[-1]) if f else live), (f[-1] if f else None)
    if framework == "boost.test":
        f = [a.split("=", 1)[1] for a in args if a.startswith("--run_test=")]
        if not f:
            return cases, None
        specs = [s for s in f[-1].split(",") if s]
        if any(ch in f[-1] for ch in "*@!:"):
            return None, f"Boost run_test spec {f[-1]!r} uses syntax this rule does not evaluate"
        return [c for c in cases if any(c == s or c.startswith(s + "/") for s in specs)], f[-1]
    if framework in ("catch2", "qtest"):
        pos = positional(framework, args)
        if not pos:
            return cases, None
        if framework == "catch2" and any(("[" in a) or a.startswith("~") or "," in a for a in pos):
            return None, f"Catch2 test spec {pos!r} uses tags, exclusions or alternation, which this rule does not evaluate"
        return [c for c in cases if any(fnmatch.fnmatchcase(c, p) for p in pos)], " ".join(pos)
    return None, "no framework"


def main():
    D = os.path.abspath(sys.argv[1].rstrip("/"))
    ref = json.load(open(os.path.join(D, "judge", "reference", "reference.json")))
    store = f"{RUNNER_TMP}/ref-{ref['store_id']}"
    build = os.path.join(store, "ref", ref["build_dir"])
    vt = (json.load(open(os.path.join(D, "judge", "verify.json"))).get("tests") or {})
    passing = [r["ctest"] for r in vt.get("rows") or [] if r.get("reference") == "passed"]
    out = os.path.join(D, "judge", "reference-cases")
    os.makedirs(out, exist_ok=True)

    _, text, err = as_runner(store, "bash", "-c",
                             'find "$1" \\( -name CTestTestfile.cmake -o -name "*_tests.cmake" -o -name "*_include.cmake" \\) -print0 '
                             '| xargs -0 cat 2>/dev/null', "_", build, timeout=300)
    tests, props = registrations(text)
    # Listings run from a scratch directory BESIDE ref/, which the store's tamper manifest does not cover (as
    # selfcheck_reference.sh stages its scripts), so a binary that writes into its working directory writes there.
    scratch = f"{store}/case-listing-scratch"
    as_runner(store, "bash", "-c", 'rm -rf case-listing-scratch && mkdir case-listing-scratch')
    listings, entries = {}, {}
    for name in passing:
        cmd = tests.get(name)
        e = {"command": cmd, "framework": None, "filter": None, "cases": None}
        if not cmd:
            e["why"] = "no add_test registration found for this name in the build tree's CMake test files"
            entries[name] = e
            continue
        exe = cmd[0]
        if os.path.basename(exe) in INTERPRETERS or os.path.basename(exe).startswith(("python", "perl")) or not os.path.isabs(exe):
            e["why"] = f"runs {os.path.basename(exe)!r}, a script or interpreter (or a relative command): one case"
            entries[name] = e
            continue
        if exe not in listings:
            pr = props.get(name, {})
            env = ["QT_QPA_PLATFORM=offscreen"] + [x for x in (pr.get("ENVIRONMENT") or "").split(";") if "=" in x]
            got = {"framework": None}
            for flag, parse, fw in FLAGS:
                rc, so, se = as_runner(scratch, "bash", "-c", 'exec timeout 20 env "$@" 2>&1', "_", *env, exe, flag, timeout=60)
                if rc == 124:  # still running at 20 s: it took the flag as "run the suite"; ask it nothing more
                    got = {"framework": None, "why": f"{flag} did not return within 20 s"}
                    break
                safe = re.sub(r"[^A-Za-z0-9_.-]", "_", os.path.relpath(exe, store))
                if looks_like_usage(so) or DRIVER.search(so):
                    continue
                names = [x for x in parse(so) if 1 < len(x) < 300]
                if names:
                    raw = f"{safe}{flag}.txt"
                    open(os.path.join(out, raw), "w").write(so)
                    got = {"framework": fw, "flag": flag, "cases": sorted(set(names)), "raw": f"judge/reference-cases/{raw}"}
                    break
            listings[exe] = got
        L = listings[exe]
        if not L["framework"]:
            e["why"] = "its binary lists no cases under any framework the judge asks: one case"
        else:
            cases, filt = restrict(L["framework"], L["cases"], cmd[1:])
            e.update(framework=L["framework"], filter=filt)
            if cases is None:
                e["why"] = filt + ": one case"
                e["filter"] = None
            elif not cases:
                e["why"] = "the filter selects none of the binary's listed cases: one case"
            else:
                e["cases"] = cases
        entries[name] = e
    as_runner(store, "bash", "-c", 'rm -rf case-listing-scratch')
    idx = {"store": ref["store_id"], "build_dir": ref["build_dir"], "entries": entries,
           "listings": {k: {kk: vv for kk, vv in v.items() if kk != "cases"} | {"n": len(v.get("cases") or [])}
                        for k, v in listings.items()},
           "note": "Each reference-passing ctest entry's cases, from its binary's own listing and "
                   "the entry's own filter; `cases: null` means the entry counts as one case, for the reason given."}
    json.dump(idx, open(os.path.join(out, "index.json"), "w"), indent=1)
    n_multi = sum(1 for e in entries.values() if e["cases"])
    n_cases = sum(len(e["cases"]) if e["cases"] else 1 for e in entries.values())
    print(f"{os.path.basename(D)}: {len(entries)} reference-passing entries, {n_multi} expanded from listings, "
          f"{n_cases} cases; {len(listings)} binaries asked, {sum(1 for v in listings.values() if v['framework'])} listed")


if __name__ == "__main__":
    main()
