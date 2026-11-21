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

"""Ask each Bazel test binary which test cases it registers, and keep the answer verbatim.

    tools/judge/test_case_index.py runs/NNN-slug

WHY (the first lab added this by an amendment to a pre-registration). A migration may declare ONE `cc_test` for a suite that CMake
registers case by case with CTest — openttd's Catch2 suite is 99 ctest entries against a single Bazel
target. `verify_run.sh` matches ctest names to Bazel *labels*, so all 95 reference-passing cases came
back unmatched and the suite read as unmigrated. Asked directly, the binary registers those exact 95
names and passes all of them.

The rule allows such a case to be matched to the target whose binary registers it, and requires the
registration list to come **from the binary**, never from source files or the target's name. That
constraint is the whole point: the weak version of this rule — assume an aggregated target covers
whatever its `srcs` contain — would score a migration that silently dropped half its cases exactly
like one that kept them all.

So this tool runs the binary and stores what it said, unparsed, beside a small index. The digest is
the index; the record is the raw output (RUNBOOK, "Keep the literal record").

Frameworks asked, in order. A binary that answers none is recorded as such, not guessed at:
  Catch2     --list-tests      (exits with the CASE COUNT, not 0)
  GoogleTest --gtest_list_tests
  Boost.Test --list_content    (writes to STDERR, exits non-zero)
"""
import json
import os
import re
import subprocess
import sys

LAB = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
AS = os.path.join(LAB, "tools", "runner", "as_runner.sh")


def as_runner(cwd, *cmd, timeout=600):
    try:
        p = subprocess.run([AS, cwd, "--"] + list(cmd), capture_output=True, text=True, timeout=timeout)
        return p.returncode, p.stdout, p.stderr
    except Exception as e:  # noqa: BLE001
        return 1, "", f"{type(e).__name__}: {e}"


def parse_catch2(text):
    """Catch2's --list-tests: a case name at exactly two spaces, WRAPPED at the terminal width.

    ⚠ Catch2 wraps a long name onto continuation lines indented FOUR spaces, and openttd has several:

        ```
          PartialPixelSlopeAdditionTest - A one corner slope, plus the opposite three
            corner slope results in a flat but elevated slope
        ```

    Treating every indented line as a name gave 101 "cases" for a binary that reports 95 — six of
    them fragments, and the six real names truncated, so none of them would ever match a ctest entry.
    Two-space lines start a name; deeper lines continue it.
    """
    names = []
    for line in text.splitlines():
        if not line.strip() or line.strip().startswith(("[", "-")):
            continue
        if re.match(r"^ {2}\S", line):
            names.append(line.strip())
        elif re.match(r"^ {3,}\S", line) and names:
            names[-1] += " " + line.strip()
    return names


def parse_boost(text):
    """Boost.Test's --list_content: suite names ending in `*`, cases indented under them.

    Boost writes the listing to STDERR and exits non-zero, which is why this tool captures both
    streams and does not gate on the exit status — the same trap Catch2 set by exiting with its case
    count.
    """
    names, suite = [], None
    for line in text.splitlines():
        if not line.strip():
            continue
        stripped = line.rstrip()
        if re.match(r"^\S.*\*?\s*$", line) and not line.startswith((" ", "\t")):
            suite = stripped.rstrip("*").strip()
        elif suite and re.match(r"^[ \t]+\S", line):
            names.append(suite + "/" + stripped.strip().rstrip("*").strip())
    return names


def parse_gtest(text):
    """GoogleTest's --gtest_list_tests: `Suite.` then indented `case`."""
    names, suite = [], None
    for line in text.splitlines():
        if re.match(r"^\S.*\.\s*$", line):
            suite = line.strip()
        elif suite and re.match(r"^\s+\S", line):
            names.append(suite + line.strip().split("#")[0].strip())
    return names


USAGE_NOISE = re.compile(r"Unknown option|unrecognized option|unknown option|Usage:|"
                         r"--help\b.*(display|show) (this )?help", re.I)


def looks_like_usage(text):
    """A listing flag the binary does not know prints USAGE, and a naive parser reads it as cases.

    ⚠ QGIS's tests are Qt QTest. Given `--list_content` they answer
    "Unknown option: '--list_content'" followed by Qt's option help, and parse_boost read the
    "Unknown option" line as a SUITE and every indented help line as a CASE -- yielding the same
    invented 52 "case names" for all 183 binaries, things like
    "Unknown option: '--list_content'/-o filename,format  : Output results to file". The length
    filter passed them because they are plausible-length strings.

    Nothing matched a real ctest name here, so no number was inflated. But the rule attributes reference
    cases to the target whose binary registers them, so a parser that invents names is a mechanism
    for attributing a project's tests to a target that does not run them. Refuse the output instead.
    """
    return bool(USAGE_NOISE.search(text[:2000]))


def parse_qtest(text):
    """Qt QTest's `-functions`: one test function per line, ending in `()`.

        unzipWithSubdirs()
        specialChars()
        testZip()

    Added because QGIS (206 test targets) is QTest and this tool could not see it at all.
    """
    names = []
    for line in text.splitlines():
        t = line.strip()
        if t.endswith("()") and " " not in t and not t.startswith(("#", "*")):
            names.append(t[:-2])
    return names


def main():
    if len(sys.argv) < 2:
        sys.exit("usage: test_case_index.py runs/NNN-slug")
    D = os.path.abspath(sys.argv[1].rstrip("/"))
    tj = os.path.join(D, "run", "target.json")
    if not os.path.exists(tj):
        sys.exit(f"no {tj}")
    ws = json.load(open(tj))["workspace"]

    out = os.path.join(D, "judge", "test-cases")
    os.makedirs(out, exist_ok=True)

    rc, so, _ = as_runner(ws, "bash", "-c", "bazel query 'tests(//...)' 2>/dev/null")
    labels = [l.strip() for l in so.splitlines() if l.strip().startswith("//")]
    man = {"workspace": ws, "targets": {}, "index": {},
           "note": ("Raw --list-tests / --gtest_list_tests output per Bazel test target, kept verbatim. "
                    "`index` maps a registered case name to the label whose binary "
                    "registers it. A binary that answers no known framework is recorded with its "
                    "output, not guessed at.")}
    if not labels:
        man["why"] = "bazel query 'tests(//...)' returned no test target"
        json.dump(man, open(os.path.join(out, "index.json"), "w"), indent=2)
        print("no Bazel test targets")
        return 0

    for label in labels:
        rel = label[2:].replace(":", "/")
        entry = {"label": label, "framework": None, "cases": 0}
        for flag, parse, fw in (("--list-tests", parse_catch2, "catch2"),
                                ("--gtest_list_tests", parse_gtest, "googletest"),
                                ("-functions", parse_qtest, "qtest"),
                                ("--list_content", parse_boost, "boost.test")):
            # Run it as `bazel test` would: from its runfiles tree, with Bazel's test environment. A
            # test target may be a WRAPPER SCRIPT around the real binary (blender's no-skill arm:
            # `atomic_test` -> `atomic_test.binary`), and the wrapper dies on an unset TEST_SRCDIR
            # before printing anything, so all 23 of its targets came back "unrecognised". Plain
            # binaries ignore these variables.
            rc, so, se = as_runner(ws, "bash", "-c",
                                   'B=$(readlink -e bazel-bin 2>/dev/null) || B=$(bazel info bazel-bin 2>/dev/null) || exit 1; R="$B/$1.runfiles"; '
                                   'T=$(mktemp -d); cd "$R/_main" 2>/dev/null || cd "$R" 2>/dev/null || true; '
                                   'TEST_SRCDIR="$R" RUNFILES_DIR="$R" TEST_WORKSPACE=_main TEST_TMPDIR="$T" '
                                   'exec "$B/$1" "$2" 2>&1', "_", rel, flag)
            safe = re.sub(r"[^A-Za-z0-9_.-]", "_", label)
            open(os.path.join(out, f"{safe}{flag}.txt"), "w").write(so)
            # ⚠ Do NOT gate on the exit status. Catch2's --list-tests exits with the NUMBER OF CASES
            # it listed (95 for openttd), so `if rc == 0` threw away a perfectly good listing and the
            # target was recorded "unrecognised" while its raw output sat beside it holding all 95
            # names. Parse the output and judge it by whether it yielded plausible names.
            if looks_like_usage(so):
                continue  # the binary does not know this flag; its help text is not a case list
            names = parse(so)
            # A framework that does not recognise the flag usually still exits 0 and prints usage or
            # runs the suite, so require plausible names rather than trusting the exit status alone.
            names = [n for n in names if 1 < len(n) < 300]
            if names:
                entry.update({"framework": fw, "cases": len(names), "flag": flag,
                              "raw": f"judge/test-cases/{safe}{flag}.txt"})
                for n in names:
                    man["index"].setdefault(n, []).append(label)
                break
        if entry["framework"] is None:
            entry["why"] = ("no known framework listing flag produced a case list; its output is kept "
                            "beside this file. The case index matches nothing on this target.")
        man["targets"][label] = entry
        print(f"  {label:40} {entry['framework'] or 'unrecognised':12} {entry['cases']} case(s)")

    # FALLBACK: ask through Bazel's own test runner. A test target can be a wrapper whose rule supplies
    # arguments (blender's no-skill arm: an sh_test running run_gtest.sh with the real binary's
    # path as its first `args` entry), so executing bazel-bin/<target> directly passes the listing flag
    # where the binary's PATH belongs and prints nothing usable. `bazel test --test_arg=<flag>` runs each
    # target exactly as `bazel test` does, rule arguments first, and the listing lands in its test.log.
    left = [l for l, e in man["targets"].items() if e["framework"] is None]
    for flag, parse, fw0 in (("--gtest_list_tests", parse_gtest, "googletest"),
                            ("--list-tests", parse_catch2, "catch2"),
                            ("-functions", parse_qtest, "qtest"),
                            ("--list_content", parse_boost, "boost.test")):
        if not left:
            break
        as_runner(ws, "bash", "-c", 'bazel test --nocache_test_results --test_output=summary '
                  '--test_arg="$1" "${@:2}" >/dev/null 2>&1; true', "_", flag, *left)
        still = []
        for label in left:
            fw = fw0
            rel = label[2:].replace(":", "/")
            _, so, _ = as_runner(ws, "bash", "-c", 'T=$(readlink -f bazel-testlogs 2>/dev/null) && cat "$T/$1/test.log" 2>/dev/null',
                                 "_", rel)
            safe = re.sub(r"[^A-Za-z0-9_.-]", "_", label)
            open(os.path.join(out, f"{safe}{flag}.via-bazel-test.txt"), "w").write(so)
            # A wrapper may not FORWARD the flag (that arm's run_gtest.sh does not), and then the target
            # simply RUNS its suite. GoogleTest's run output names every case it executes, one
            # `[ RUN      ] Suite.Case` line each: that is the binary's own answer to the question, so
            # use it when present, and parse a listing only otherwise.
            ran = re.findall(r"^\[ RUN      \] (\S+)\s*$", so, re.M)
            how = "ran (the wrapper did not forward the listing flag; [ RUN ] lines)" if ran else "listed"
            names = ran if ran else ([] if looks_like_usage(so) else [n for n in parse(so) if 1 < len(n) < 300])
            names = sorted(set(names))
            if ran:
                fw = "googletest"
            if names:
                man["targets"][label].update({"framework": fw, "cases": len(names), "flag": flag, "cases_from": how,
                                              "via": "bazel test --test_arg (the target's own test runner)",
                                              "raw": f"judge/test-cases/{safe}{flag}.via-bazel-test.txt"})
                man["targets"][label].pop("why", None)
                for n in names:
                    man["index"].setdefault(n, []).append(label)
                print(f"  {label:40} {fw:12} {len(names)} case(s), via bazel test")
            else:
                still.append(label)
        left = still

    json.dump(man, open(os.path.join(out, "index.json"), "w"), indent=2)
    print(f"wrote {out}/index.json — {len(man['index'])} distinct case names across {len(labels)} target(s)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
