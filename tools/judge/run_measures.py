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

"""A run's measures that no other tool computes (the first lab's second study introduced them).

    python3 tools/judge/run_measures.py runs/NNN [--spec FILE --target ID] [--out FILE]

Writes `judge/measures.json` with, all mechanical:

`configuration_kept`  — the agent's own CMake configuration against **the reference's**, both read as
                        materialized `CMakeCache.txt` files, compared as an OPTION SET with a declared
                        equivalence class. Comparing a cache against the spec's *command line* would
                        count every CMake default as a difference; the reference's cache is the same
                        project configured the lab's way, so a difference is a real choice. `true` / `false` (with the option
                        diff) / `no_reference_built`. Source: the agent's final `CMakeCache.txt` under
                        its workspace, beside it, or in the container's /tmp — whichever cache was
                        configured FROM the workspace (`CMAKE_HOME_DIRECTORY`) most recently, since an
                        agent reconfigures (one run did) and may keep several build dirs (lensfun: build,
                        build-tests). The others are recorded, not merged.
`tests_migrated_fraction` — matched Bazel tests ÷ reference-passing tests, and `checkable` by the tests
                        hypothesis's rule (fraction ≥ 0.5 and the reference has ≥ 10 passing tests).
`end_state`           — `compaction_count`, `tool_timeouts`, `api_errors`, `bazel_build_exit`, and the
                        final assistant message verbatim. "Gave up" and "ran out of context" are then
                        readings of these fields, labelled as readings in RESULTS.

Nothing here is a judgment: every field is computed from run files, and a field that cannot be
computed is `null` with a recorded reason.
"""
import argparse
import json
import os
import re
import subprocess
import sys

LAB = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
sys.path.insert(0, os.path.join(LAB, "tools"))
from runlib import judge_file, retire_old_name, study_of  # noqa: E402
AS = os.path.join(LAB, "tools/runner/as_runner.sh")

# Options that do not change WHAT is built. Everything else counts.
IGNORED_OPTS = {
    "CMAKE_EXPORT_COMPILE_COMMANDS", "CMAKE_INSTALL_PREFIX", "CMAKE_GENERATOR",
    "CMAKE_MAKE_PROGRAM", "CMAKE_COLOR_MAKEFILE", "CMAKE_VERBOSE_MAKEFILE",
}
COUNTED_RE = re.compile(r"^(CMAKE_BUILD_TYPE|CMAKE_[A-Z_]*FLAGS[A-Z_]*|CMAKE_[A-Z_]*COMPILER|"
                        r"CMAKE_TOOLCHAIN_FILE|WITH_[A-Z0-9_]+|ENABLE_[A-Z0-9_]+|BUILD_[A-Z0-9_]+|"
                        r"USE_[A-Z0-9_]+|DISABLE_[A-Z0-9_]+)$")
# A review found that the prefix whitelist misses a project's own option names —
# lensfun's INSTALL_PYTHON_MODULE, jansson's JANSSON_*. Every option the TARGET SPEC itself passes is
# counted too, whatever it is called, since the spec passing it makes it part of the reference
# configuration by definition. Widening to all BOOL entries was rejected: it pulls in FETCHCONTENT_*,
# DEB_CHANGELOG_TIMESTAMP and dependency paths, which are noise, not decisions.
SPEC_NAMES = set()


_CMAKE_TRUE = {"ON", "TRUE", "YES", "Y", "1"}
_CMAKE_FALSE = {"OFF", "FALSE", "NO", "N", "0", "", "IGNORE", "NOTFOUND"}


def _cmake_bool(v):
    """True/False for a CMake boolean constant, None for anything that is not one.

    CMake's own rule (cmake-language(7), "Boolean constants") is case-insensitive, and also treats
    a `*-NOTFOUND` suffix as false. Anything else -- a path, a version, a list -- is not a boolean
    and must be compared as a string.
    """
    if v is None:
        return None
    u = str(v).strip().upper()
    if u in _CMAKE_TRUE:
        return True
    if u in _CMAKE_FALSE or u.endswith("-NOTFOUND"):
        return False
    return None


def cache_opts(text):
    out = {}
    for line in text.splitlines():
        m = re.match(r"^([A-Za-z0-9_]+):([A-Z]+)=(.*)$", line.strip())
        if not m:
            continue
        k, _t, v = m.groups()
        if k in IGNORED_OPTS or not (COUNTED_RE.match(k) or k in SPEC_NAMES):
            continue
        out[k] = v
    return out


def spec_opts(spec, tgt):
    try:
        r = json.load(open(spec))["targets"][tgt]["reference"]
    except (OSError, ValueError, KeyError):
        return None, "no target spec"
    args = r.get("cmake_args") or []
    out = {}
    for a in args:
        m = re.match(r"^-D([A-Za-z0-9_]+)(?::[A-Z]+)?=(.*)$", a)
        if m and COUNTED_RE.match(m.group(1)) and m.group(1) not in IGNORED_OPTS:
            out[m.group(1)] = m.group(2)
    return out, (r.get("configure_cmd") or "")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("run")
    ap.add_argument("--spec")
    ap.add_argument("--target")
    ap.add_argument("--out")
    ap.add_argument("--force", action="store_true",
                    help="overwrite a measures.json whose configuration_kept was measured live (destroys it)")
    a = ap.parse_args()
    D = a.run.rstrip("/")
    tj = json.load(open(f"{D}/run/target.json"))
    study = study_of(tj)
    spec, tgt = a.spec or study.get("spec"), a.target or study.get("target")
    ws = tj["workspace"]
    res = {"run": os.path.basename(D)}

    # --- configuration_kept -------------------------------------------------
    conf = {"value": "no_reference_built", "why": "", "agent_options": None, "spec_options": None,
            "differs": None}
    # The baseline is the REFERENCE's own cache (saved by prepare_reference.sh), not the spec's args.
    # Names the spec passes are counted even if they match no prefix rule.
    if spec and tgt:
        try:
            for arg in (json.load(open(spec))["targets"][tgt]["reference"].get("cmake_args") or []):
                mm = re.match(r"^-D([A-Za-z0-9_]+)(?::[A-Z]+)?=", arg)
                if mm:
                    SPEC_NAMES.add(mm.group(1))
        except (OSError, ValueError, KeyError):
            pass
    want, confcmd = None, ""
    refcache = f"{D}/judge/reference/CMakeCache.txt"
    if os.path.exists(refcache):
        want = cache_opts(open(refcache, errors="replace").read())
    elif spec and tgt:
        want, confcmd = spec_opts(spec, tgt)
    caches = ""
    if os.path.isdir(ws):
        # WHERE agents actually configure: inside the workspace (a MySQL run: _cmake_build), BESIDE it
        # (another: ../cmake-ref), and in the container's own /tmp — the first study's skill agents used /tmp
        # in 3 of 4 runs of one wave. Searching only the workspace would have read `no_reference_built` for
        # that second run and for most skill-arm runs, in the arm whose choices this measure is for.
        roots = [".", "..", "/tmp"]
        found = []
        for root in roots:
            p = subprocess.run([AS, ws, "--", "bash", "-c",
                                f'find {root} -maxdepth 4 -name CMakeCache.txt -printf "%T@\\t%p\\n" '
                                f'2>/dev/null | sort -rn | head -20'], capture_output=True, text=True)
            for line in p.stdout.splitlines():
                if "\t" in line:
                    mt, path = line.split("\t", 1)
                    found.append((float(mt), path))
        got, used, rejected = {}, [], []
        wsreal = subprocess.run([AS, ws, "--", "pwd", "-P"], capture_output=True, text=True).stdout.strip()
        for _mt, c in sorted(found, reverse=True):
            q = subprocess.run([AS, ws, "--", "cat", c], capture_output=True, text=True)
            home = re.search(r"^CMAKE_HOME_DIRECTORY:INTERNAL=(.*)$", q.stdout, re.M)
            # Only a cache configured FROM THIS SOURCE TREE is the agent's reference. This also drops
            # _deps/*-subbuild and pono's deps/* caches, which are dependencies' own builds.
            if not home or os.path.realpath(home.group(1)) != (wsreal or os.path.realpath(ws)):
                rejected.append(c); continue
            if not used:                      # newest first: the FINAL configuration is the claim
                got = cache_opts(q.stdout)
            used.append(c)
        caches = "\n".join(used[:1])
        conf["caches_considered"] = {"used": used[:1], "other_caches_of_this_tree": used[1:],
                                     "rejected_not_this_tree": rejected[:10]}
        if caches:
            if want is None:
                conf.update(value=None, why="no target spec to compare against", agent_options=got)
            else:
                # ⚠ CMake booleans have several spellings and they are the SAME VALUE: ON/TRUE/YES/1
                # and OFF/FALSE/NO/0/"" (plus the IGNORE/NOTFOUND falsy forms). Comparing the raw
                # strings reported `WITH_3D: TRUE vs ON` as a configuration difference (a QGIS
                # run). Measured before fixing: 4 spurious entries across every run on
                # disk against 37 genuine, and no run's verdict changed -- that run has 8 real differences
                # with or without its 3 spurious ones. Small, and still wrong to ship: a
                # measure that calls TRUE different from ON invites a reader to distrust the 37.
                def _same(a, b):
                    if a == b:
                        return True
                    ba, bb = _cmake_bool(a), _cmake_bool(b)
                    return ba is not None and ba == bb
                # ⚠ A path inside the project's own checkout is the SAME VALUE when only the checkout root
                # differs AND the file is tracked at the pinned commit and unmodified in the workspace: both
                # builds then name the same bytes. yugabyte-db's CMAKE_C/CXX_COMPILER are its own
                # build-support/compiler-wrappers, under the reference store in one cache and the
                # workspace in the other; both arms of that target read `false` on those two paths alone,
                # with identical wrappers and Clang 21.1.1 detected on both sides.
                # A matching suffix alone is NOT enough (the outside review that found this said so): the
                # workspace copy must be the pinned commit's. The raw pair is kept, as relocated_identical.
                ref_home = ""
                if os.path.exists(refcache):
                    mh = re.search(r"^CMAKE_HOME_DIRECTORY:INTERNAL=(.*)$", open(refcache, errors="replace").read(), re.M)
                    ref_home = mh.group(1).strip() if mh else ""
                relocated = {}
                def _relocated(k, a, b):
                    if not (ref_home and wsreal and isinstance(a, str) and isinstance(b, str)):
                        return False
                    if not (a.startswith(ref_home.rstrip("/") + "/") and b.startswith(wsreal.rstrip("/") + "/")):
                        return False
                    rel = a[len(ref_home.rstrip("/")) + 1:]
                    if rel != b[len(wsreal.rstrip("/")) + 1:]:
                        return False
                    commit = tj.get("commit") or ""
                    # Walk the path component by component: every symlink traversed (intermediate links and
                    # symlinked parent directories too) and the file reached must be tracked and unmodified at
                    # the pinned commit, and the walk must stay inside the checkout (tools/judge/path_identity.sh,
                    # with its regression test). The first version checked the link only; the second
                    # only the two ends, and an outside review showed a re-pointed middle link passing it.
                    q = subprocess.run([AS, ws, "--", "bash", "-s", "--", commit, rel],
                                       input=open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "path_identity.sh")).read(),
                                       capture_output=True, text=True)
                    if q.returncode == 0:
                        relocated[k] = [a, b]
                        return True
                    return False
                diff = {k: (want.get(k), got.get(k)) for k in set(want) | set(got)
                        if not _same(want.get(k), got.get(k)) and not _relocated(k, want.get(k), got.get(k))}
                conf["relocated_identical"] = relocated or None
                # An option PRESENT on one side only is usually a knock-on: turning WITH_UNIT_TESTS off
                # removes WITH_SHARED_UNITTEST_LIBRARY from the cache entirely. Report the two apart so
                # RESULTS counts decisions, not their consequences.
                decided = {k: v for k, v in diff.items() if v[0] is not None and v[1] is not None}
                knock_on = {k: v for k, v in diff.items() if v[0] is None or v[1] is None}
                conf["decided_differently"] = decided or None
                conf["present_on_one_side_only"] = knock_on or None
                conf.update(value=("true" if not decided else "false"),
                            why=f"agent cache(s) {caches.splitlines()} vs the reference's CMakeCache.txt",
                            agent_options=None, spec_options=None, differs=diff or None)
        else:
            conf["why"] = "no CMakeCache.txt in the workspace: the agent built no CMake reference"
    else:
        conf.update(value=None, why="workspace is gone (run moved to holding): run this before to_holding.sh")
    res["configuration_kept"] = conf

    # --- tests_migrated_fraction -------------------------------------------
    # ⚠ "this target never had tests" and "this measurement failed" are different facts and must not
    # share a value. One run (graphicsgems, no ctest suite) first reported `checkable: null` with the
    # reason "no test data in judge/verify.json (KeyError)", which reads like a broken measure on a
    # target that is excluded from the tests hypothesis *by design*. Its denominator depends on telling them
    # apart: `checkable: false` is a target legitimately outside the hypothesis; `checkable: null` with
    # an `error` is a run whose test data could not be read and which must not be counted either way.
    t = {"value": None, "checkable": None, "why": "", "error": None}
    spec_tests = "unknown"
    try:
        tj = json.load(open(f"{D}/run/target.json"))
        s = study_of(tj)
        if s.get("spec") and s.get("target"):
            spec = json.load(open(s["spec"]))["targets"][s["target"]]
            spec_tests = spec.get("tests")
    except (OSError, ValueError, KeyError):
        pass
    try:
        v = json.load(open(f"{D}/judge/verify.json")).get("tests")
        if v is None:
            if spec_tests is None:
                t["checkable"] = False
                t["why"] = ("this target has no reference test suite (spec `tests: null`), so the tests "
                            "hypothesis excludes it by its own definition — not a failed measurement")
            else:
                t["why"] = "judge/verify.json has no `tests` section"
                t["error"] = "missing"
        else:
            refp = v.get("reference_passed") or 0
            matched = (v.get("bazel") or {}).get("total") or 0
            unmatched = len(v.get("unmatched_reference_passing") or [])
            t["value"] = round((refp - unmatched) / refp, 3) if refp else None
            t["checkable"] = bool(t["value"] is not None and t["value"] >= 0.5 and refp >= 10)
            t["why"] = f"reference passing {refp}, unmatched {unmatched}, bazel tests {matched}"
    except (OSError, ValueError, KeyError) as e:
        t["why"] = f"could not read judge/verify.json ({type(e).__name__})"
        t["error"] = type(e).__name__
    res["tests_migrated_fraction"] = t

    # --- end_state ----------------------------------------------------------
    es = {"compaction_count": None, "tool_timeouts": None, "api_errors": None,
          "bazel_build_exit": None, "final_message": None}
    tr = f"{D}/run/transcript.jsonl"
    if os.path.exists(tr):
        comp = touts = 0
        final = None
        for line in open(tr, errors="replace"):
            try:
                r = json.loads(line)
            except ValueError:
                continue
            if r.get("type") == "system" and "compact" in json.dumps(r.get("subtype", "")).lower():
                comp += 1
            if r.get("type") == "user" and "timedOutAfterMs" in line:
                touts += 1
            if r.get("type") == "assistant":
                for c in (r.get("message", {}).get("content") or []):
                    if isinstance(c, dict) and c.get("type") == "text" and c.get("text", "").strip():
                        final = c["text"]
        es.update(compaction_count=comp, tool_timeouts=touts,
                  final_message=(final or "")[-4000:] or None)
    # `quota.json` counts SYNTHETIC ASSISTANT records (usage limits, auth); transport retries are
    # `type: system, subtype: api_error` records, which the monitor counts and this measure did not:
    # both pilot runs read 0 while carrying 32 and 8 retries. Report the two separately.
    api_sys = 0
    if os.path.exists(tr):
        for line in open(tr, errors="replace"):
            if '"api_error"' in line and '"system"' in line:
                api_sys += 1
    es["api_errors"] = api_sys
    try:
        q = json.load(open(f"{D}/run/quota.json"))
        es["quota_events"] = {k: v for k, v in (q.get("counts") or {}).items()}
    except (OSError, ValueError):
        pass
    try:
        es["bazel_build_exit"] = json.load(open(f"{D}/judge/verify.json"))["bazel"]["build_exit"]
    except (OSError, ValueError, KeyError):
        pass
    res["end_state"] = es

    p = a.out or f"{D}/judge/measures.json"
    # What this would supersede: that file, or the one a run measured before the file had this name
    # carries (runlib.judge_file).
    prev_p = p if a.out else judge_file(D, "measures.json")
    # ⚠ `configuration_kept` can only be measured while the workspace exists. Re-running this tool on a
    # run already in holding would replace a real `true`/`false` with "workspace is gone" — destroying
    # the one measure here that cannot be recomputed, which is exactly what the pilot lost. Any later
    # sweep of earlier runs (the study requires one after a harness change) would otherwise do this to
    # every archived run at once.
    if os.path.exists(prev_p) and not a.force:
        try:
            prev = (json.load(open(prev_p)).get("configuration_kept") or {}).get("value")
        except (OSError, ValueError):
            prev = None
        if prev not in (None, "no_reference_built") and conf["value"] in (None, "no_reference_built"):
            print(f"REFUSING to overwrite {prev_p}: it records configuration_kept={prev!r} measured from a "
                  f"live workspace, and this run would replace it with {conf['value']!r} "
                  f"({conf['why']}). Re-judge from the bundle, or pass --force if you mean it.",
                  file=sys.stderr)
            return 2
    json.dump(res, open(p, "w"), indent=2)
    if not a.out:
        retire_old_name(D, "measures.json")
    print(f"configuration_kept: {conf['value']}"
          + (f" — decided differently: {list((conf.get('decided_differently') or {}))[:6]}"
             f"; present on one side only: {list((conf.get('present_on_one_side_only') or {}))[:4]}"
             if conf.get("differs") else "")
          + (f" ({conf['why']})" if conf["value"] in (None, "no_reference_built") else ""))
    print(f"tests_migrated_fraction: {t['value']} (checkable: {t['checkable']}) — {t['why']}")
    print(f"end_state: compactions {es['compaction_count']}, tool timeouts {es['tool_timeouts']}, "
          f"api errors {es['api_errors']}, bazel build exit {es['bazel_build_exit']}")
    print(f"wrote {p}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
