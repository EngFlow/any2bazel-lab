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

"""Path-normalized byte comparison of generated source files: reference (CMake)
build vs Bazel outputs. Run AS RUNNER; tools/judge/compare_generated.sh pipes it.

    python3 - --ref-src DIR --ref-build DIR --ws DIR [--bazel-bin DIR] [--pair CMAKE_REL:BAZEL_REL ...]

Without --pair, discovers generated files: sources and headers present in the
reference build dir (outside CMakeFiles/ and _deps/) and absent from the source
tree, matched in bazel-bin by relative path, then by unique basename, then by
basename with .cpp<->.cc / .hpp<->.hh swapped.

WHY NORMALIZE. bison and flex embed their own output path in `\\file`
comments, `#line` directives and include guards. CMake passes absolute paths and
Bazel relative ones, so raw bytes always differ. After normalization, one pono run's
four bison/flex outputs were identical; another's (a different bison) were not.

WHY A CONTROL. A normalization that hides real changes is worse than none. For
every pair, a copy of the Bazel file with one planted line change must show MORE
differences than the real comparison, or the pair is reported CONTROL-FAILED.

METRIC. `normalized_diff_lines` counts changed lines in a difflib unified diff
(n=0). Different diff algorithms align shifted blocks differently, so it is not
comparable with `diff`-format counts (e.g. one run's hand-made 2670/1640/231).
Verdicts are comparable; line counts only within this tool.

Output: one line per pair, then `SUMMARY <json>`.
"""
import argparse
import difflib
import json
import os
import re
import sys

EXTS = (".c", ".cc", ".cpp", ".cxx", ".h", ".hh", ".hpp", ".hxx", ".inc", ".def")
SWAP = {".cpp": ".cc", ".cc": ".cpp", ".hpp": ".hh", ".hh": ".hpp"}


def normalizer(ref_src, ref_build, ws, bazel_bin):
    subs = []
    for path, tok in sorted([(ref_build, "@GEN@"), (bazel_bin, "@GEN@"), (ref_src, "@SRC@"), (ws, "@SRC@")],
                            key=lambda x: -len(x[0])):
        if path:
            subs.append((re.escape(path.rstrip("/")) + "/", tok + "/"))
    subs.append((r"bazel-out/[^/\"\s]+/bin/", "@GEN@/"))
    guard = re.compile(r"\b[A-Z0-9_]*_([A-Z0-9]+_(?:H|HH|HPP|HXX)_INCLUDED)\b")

    def norm(text):
        for pat, tok in subs:
            text = re.sub(pat, tok, text)
        text = text.replace('"@SRC@/', '"')          # absolute vs relative source paths
        return guard.sub(r"@GUARD@_\1", text).splitlines()
    return norm


def ndiff(a, b):
    return sum(1 for l in difflib.unified_diff(a, b, lineterm="", n=0)
               if l[:1] in "+-" and not l.startswith(("+++", "---")))


def discover(ref_src, ref_build, bazel_bin):
    pairs, unmatched = [], []
    bazel_files = {}
    for root, dirs, files in os.walk(bazel_bin, followlinks=False):
        dirs[:] = [d for d in dirs if d not in ("_objs", "external", "_virtual_includes") and not d.endswith(".runfiles")]
        for f in files:
            if f.endswith(EXTS):
                rel = os.path.relpath(os.path.join(root, f), bazel_bin)
                bazel_files.setdefault(f, []).append(rel)
    for root, dirs, files in os.walk(ref_build):
        dirs[:] = [d for d in dirs if d not in ("CMakeFiles", "_deps", ".cmake")]
        for f in files:
            if not f.endswith(EXTS):
                continue
            rel = os.path.relpath(os.path.join(root, f), ref_build)
            if os.path.exists(os.path.join(ref_src, rel)):
                continue
            if os.path.exists(os.path.join(bazel_bin, rel)):
                pairs.append((rel, rel)); continue
            stem, ext = os.path.splitext(f)
            cands = bazel_files.get(f, []) or bazel_files.get(stem + SWAP.get(ext, ext), [])
            if len(cands) == 1:
                pairs.append((rel, cands[0]))
            else:
                unmatched.append((rel, len(cands)))
    return pairs, unmatched


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--ref-src", required=True)
    ap.add_argument("--ref-build", required=True)
    ap.add_argument("--ws", required=True)
    ap.add_argument("--bazel-bin")
    ap.add_argument("--pair", action="append", default=[])
    a = ap.parse_args()
    ref_src, ref_build, ws = (os.path.realpath(p) for p in (a.ref_src, a.ref_build, a.ws))
    bazel_bin = os.path.realpath(a.bazel_bin or os.path.join(ws, "bazel-bin"))
    if not a.bazel_bin and not os.path.isdir(bazel_bin):
        # A migration may rename the convenience symlink (one did: --symlink_prefix=bzl-).
        import subprocess
        info = subprocess.run(["bazel", "info", "bazel-bin"], cwd=ws, capture_output=True, text=True)
        if info.returncode == 0 and info.stdout.strip():
            bazel_bin = os.path.realpath(info.stdout.strip())
    if not os.path.isdir(bazel_bin):
        sys.exit(f"no bazel-bin at {bazel_bin}: build the workspace first")
    norm = normalizer(ref_src, ref_build, ws, bazel_bin)
    if a.pair:
        pairs, unmatched = [tuple(p.split(":", 1)) for p in a.pair], []
    else:
        pairs, unmatched = discover(ref_src, ref_build, bazel_bin)

    results = []
    for c_rel, b_rel in pairs:
        c_path, b_path = os.path.join(ref_build, c_rel), os.path.join(bazel_bin, b_rel)
        ca, ba = open(c_path, errors="replace").read(), open(b_path, errors="replace").read()
        raw_same = ca == ba
        # A pair matched by extension swap (smvparser.cpp <-> smvparser.cc) names
        # itself differently in its own #line directives: a naming choice, not
        # content. Map the Bazel file's own name to the reference's. Tested: a pono
        # run's parser renamed .cc with its self-references changed compares
        # identical with this mapping and DIFFERS (286 changed lines) without it.
        cb, bb_ = os.path.basename(c_rel), os.path.basename(b_rel)
        if cb != bb_ and os.path.splitext(cb)[0] == os.path.splitext(bb_)[0]:
            ba = re.sub(r"(?<![\w.])" + re.escape(bb_) + r"\b", cb, ba)
        nc, nb = norm(ca), norm(ba)
        d = ndiff(nc, nb)
        planted = list(nb) or [""]
        planted[len(planted) // 2] += " /* @PLANTED@ */"
        control_ok = ndiff(nc, planted) > d
        # The control guards against a normalization that makes files LOOK identical.
        # For a pair that already differs, a planted line can fall in a region that
        # differs anyway (two runs: another bison's location.hh, another template),
        # so a failed control there is uninformative, not a failure: still DIFFERS.
        if d == 0:
            verdict = "identical" if control_ok else "CONTROL-FAILED"
        else:
            verdict = "DIFFERS"
        results.append({"cmake": c_rel, "bazel": b_rel, "raw_identical": raw_same,
                        "control": "ok" if control_ok else ("uninformative (pair already differs)" if d else "FAILED"),
                        "normalized_diff_lines": d, "lines": [len(nc), len(nb)], "verdict": verdict})
        print(f"{verdict:14s} {c_rel} <-> {b_rel}  raw={'same' if raw_same else 'differs'} normalized_diff_lines={d} lines={len(nc)}/{len(nb)}")
        if verdict == "DIFFERS" and d <= 20:
            for l in difflib.unified_diff(nc, nb, lineterm="", n=0):
                if l[:1] in "+-" and not l.startswith(("+++", "---")):
                    print("      " + l[:160])
    for rel, n in unmatched:
        print(f"{'UNMATCHED':14s} {rel}  ({'no' if n == 0 else n} Bazel candidates)")
    summary = {"pairs": len(results),
               "identical": sum(r["verdict"] == "identical" for r in results),
               "differs": sum(r["verdict"] == "DIFFERS" for r in results),
               "control_failed": sum(r["verdict"] == "CONTROL-FAILED" for r in results),
               "unmatched": [u[0] for u in unmatched], "results": results}
    print("SUMMARY " + json.dumps(summary))


if __name__ == "__main__":
    main()
