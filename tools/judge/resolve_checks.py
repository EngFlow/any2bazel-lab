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

"""Resolve the `check:` causes mechanically, so a classification is never a judgment made after
seeing the run.

    python3 tools/judge/resolve_checks.py runs/NNN [--variant V] [--judge-dir SUB] [--out FILE]

Four causes in `causes.py` are classified conditionally. This resolves each from artifacts, writes
`judge/checks.<variant>.json`, and says what the cause's class becomes:

| cause | check | structural/benign if | else |
|---|---|---|---|
| `pie` | `file(1)` on every Bazel-built executable in the run's workspace | all still PIE | behavioral |
| `exports-defines` | grep the repo for the macro name | no source references it | behavioral |
| `std` | the models' compile args: is the project's own `-std=` later on the same line? | yes (last wins) | behavioral |
| `isa-flags` | the flag is implied by the target architecture (x86-64 implies SSE/SSE2) | implied | behavioral |
| `rpath` | `ldd` on every Bazel-built executable | nothing "not found" | behavioral |
| `configure-check-defines` | both sides' generated config headers carry the same value | same | behavioral |

**A check that cannot be run leaves the cause at its stricter class** and says so, which for every one
of these is `behavioral`. That is deliberate: an unrunnable check must not quietly downgrade a cause.

Runs as runner where it touches a workspace. Read-only: it never edits a run's records.
"""
import argparse
import collections
import json
import os
import re
import subprocess
import sys

STRUCTURAL = "structural"

LAB = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
sys.path.insert(0, os.path.join(LAB, "tools"))
from runlib import study_of  # noqa: E402
AS = os.path.join(LAB, "tools/runner/as_runner.sh")


def as_runner(cwd, *cmd):
    try:
        p = subprocess.run([AS, cwd, "--"] + list(cmd), capture_output=True, text=True, timeout=900)
        return p.returncode, p.stdout
    except Exception as e:  # noqa: BLE001 - a failed check must be reported, never fatal
        return 1, f"{type(e).__name__}: {e}"


def live_capture(D, name, cache={}):
    """Raw text of one file written by `tools/judge/capture_live.py`, or None.

    The capture is taken while the run's workspace is live and read here after it is gone, so a run
    can be PARKED (moved to holding immediately) and analysed later instead of holding up the next
    launch. Used only as a FALLBACK: when the live tree is present its probes are authoritative and
    this is never consulted, which is what makes the change a no-op on every run recorded before it.
    """
    if not D:
        return None
    key = (D, name)
    if key not in cache:
        try:
            cache[key] = open(os.path.join(D, "judge", "live-capture", name)).read()
        except OSError:
            cache[key] = None
    return cache[key]


# ⚠ Found by an audit of these checks. The scan used to take the FIRST 200
# executable-mode files under bazel-bin and only then ask `file` what they were. On a CMake run
# all 200 were scripts and text, `pie` could not run, and the cause stayed behavioral. Filter first,
# truncate after: walk every candidate, keep only what `file` calls an ELF executable, stop at 200.
# `bazel-bin` is a convenience symlink a migration may rename: one run's .bazelrc sets
# --symlink_prefix=bzl-, and every scan found "no bazel-bin". `bazel info bazel-bin` is the fallback.
ELF_SCAN = ('B=$(readlink -e bazel-bin 2>/dev/null) || B=$(bazel info bazel-bin 2>/dev/null) || exit 1; [ -d "$B" ] || exit 1; n=0; '
            'while IFS= read -r -d "" f; do case "$(file -bL "$f" 2>/dev/null)" in '
            '*ELF*executable*) printf "%s\\n" "$f"; n=$((n+1)); [ "$n" -ge 200 ] && break ;; esac; '
            'done < <(find -L "$B" -maxdepth 8 -type f -executable -not -path "*/_objs/*" '
            '-not -path "*.runfiles/*" -not -path "*/_solib*" -not -name "*.a" -not -name "*.so*" '
            '-not -name "*.params" -print0 2>/dev/null)')


def bazel_executables(ws, D=None):
    """The Bazel-built EXECUTABLES of a run, and where the list came from.

    Shared by `pie` and by `ldd_evidence`, which both used to take the first N executable-mode files
    under `bazel-bin` — a sample that on a graphicsgems run was shell scripts, `ar` archives and shared objects,
    with no executable in it at all (see check_pie). Returns ([paths], source) or ([], reason).
    """
    if D:
        try:
            paths = []
            for line in open(f"{D}/judge/verify/runtime-pairs.tsv"):
                parts = line.rstrip("\n").split("\t")
                if len(parts) >= 2 and parts[1].strip():
                    paths.append(parts[1].strip())
            if paths:
                return paths, "the runtime harness's own Bazel executables"
        except OSError:
            pass
    rc, out = as_runner(ws, "bash", "-c", ELF_SCAN)
    paths = [l for l in out.splitlines() if l.strip()]
    return paths, ("a bazel-bin scan, ELF executables only" if paths else "bazel-bin holds no ELF executable")


def reference_pie(D):
    """{executable name: True if PIE} for the REFERENCE's executables, from its store, or {}.

    The reference's EXECUTABLE targets come from its File API codemodel; `file` is asked about each
    artifact inside the store, as runner (so inside the target image for a container run)."""
    try:
        ref = json.load(open(f"{D}/judge/reference/reference.json"))
        store = f"/home/runner/t/ref-{ref['store_id']}"; b = f"{store}/ref/{ref['build_dir']}"
    except (OSError, ValueError, KeyError, TypeError):
        return {}
    rc, out = as_runner(store, "python3", "-c", r"""
import glob, json, os, subprocess, sys
b = sys.argv[1]
for rep in glob.glob(os.path.join(b, ".cmake/api/v1/reply/codemodel-v2-*.json")):
    d = os.path.dirname(rep)
    for t in json.load(open(rep))["configurations"][0]["targets"]:
        j = json.load(open(os.path.join(d, t["jsonFile"])))
        if j.get("type") != "EXECUTABLE" or j.get("isGeneratorProvided"):
            continue
        for a in j.get("artifacts") or []:
            p = a["path"] if os.path.isabs(a["path"]) else os.path.join(b, a["path"])
            if os.path.exists(p):
                k = subprocess.run(["file", "-bL", p], capture_output=True, text=True).stdout
                if "ELF" in k and "executable" in k:
                    print(os.path.basename(p) + "\t" + ("pie" if "pie executable" in k else "nopie"))
""", b)
    return {l.split("\t")[0]: l.split("\t")[1] == "pie" for l in out.splitlines() if "\t" in l}


def compare_pie(bazel, reference):
    """Compare each Bazel executable's PIE status with its reference counterpart (same name). One with
    no counterpart is compared with the reference's executables only when those all agree. Returns
    (ok, detail): ok None when there is nothing to compare against."""
    uniform = set(reference.values())
    mism, matched, unpaired, compared = [], 0, 0, 0
    for name, pie in sorted(bazel.items()):
        if name in reference:
            matched += 1; compared += 1
            if pie != reference[name]:
                mism.append(f"{name} ({'PIE' if pie else 'not PIE'}; reference {'PIE' if reference[name] else 'not PIE'})")
        elif len(uniform) == 1:
            unpaired += 1; compared += 1
            if pie != next(iter(uniform)):
                mism.append(f"{name} ({'PIE' if pie else 'not PIE'}; every reference executable is "
                            f"{'PIE' if next(iter(uniform)) else 'not PIE'})")
    if not compared:
        return None, (f"no Bazel executable could be compared: {len(bazel)} Bazel, {len(reference)} reference "
                      f"executables, no name in common and the reference's PIE status is mixed or unknown")
    head = (f"{compared} Bazel executables compared with the reference ({matched} by name, {unpaired} against "
            f"the reference's uniform status)")
    return (not mism), (head + ("; all agree" if not mism else f"; {len(mism)} differ, e.g. " + "; ".join(mism[:4])))


def check_pie(ws, res, D=None):
    """Are the Bazel-built EXECUTABLES still position-independent (the evidence for elevating `pie`)?

    ⚠ learned the hard way. This took the first 40 executable-mode files under
    `bazel-bin` at maxdepth 4 and asked `file` about them. On graphicsgems that sample was 24 shell
    scripts, 8 `ar` archives and 8 ELF **shared objects** — of 1,059 candidates, and **not one
    executable**. The check then reported "0/0 Bazel-built executables are PIE", `passed: False`, and
    **elevated `pie` from structural to behavioral**, which is exactly the class the study counts. The run's
    real binaries were `pie executable` all along; the runtime harness had just run 32 of them.

    Two changes: the executables are taken from the pairing the runtime comparison already resolved
    (`judge/verify/runtime-pairs.tsv`, second column) when it exists, and a sample containing no ELF
    executable at all is `None` — "could not determine" — never a failure.
    """
    if not workspace_usable(ws):
        # A parked run: the tree is gone, but the capture taken while it was live still answers this.
        # ⚠ This branch used to return immediately, and the self-test caught it: `rpath` and `pthread`
        # fell back correctly while `pie` silently became "could not run". `pie` IS elevation
        # evidence, so parking would have quietly moved causes between classes.
        cap = live_capture(D, "file.txt")
        if cap:
            kinds = [l for l in cap.splitlines() if "ELF" in l]
            exe = [k for k in kinds if "executable" in k]
            if exe:
                # The capture lists `file -bL` results in the order of enumeration.txt, so pair them.
                enum = [l.strip() for l in (live_capture(D, "enumeration.txt") or "").splitlines()
                        if l.strip() and not l.startswith("#")]
                lines = [l for l in cap.splitlines() if l.strip()]
                bazel = ({os.path.basename(p): "pie executable" in k for p, k in zip(enum, lines)
                          if "ELF" in k and "executable" in k} if len(enum) == len(lines) else {})
                reference = reference_pie(D) if D else {}
                if bazel and reference:
                    ok, detail = compare_pie(bazel, reference)
                    return res("pie", ok, detail + " (Bazel: the live capture taken before this run was parked; "
                                                   "reference: its store's executables)")
                pie = sum(1 for k in exe if "pie executable" in k)
                return res("pie", None,
                           f"{pie}/{len(exe)} Bazel-built executables are PIE (from the live capture); the "
                           f"comparison with the reference could not be made")
            return res("pie", None, f"no ELF executable among {len(kinds)} ELF files in the live "
                                    f"capture; PIE is undetermined, not failed")
        return res("pie", None, "the workspace cannot be entered")
    paths, src = [], "bazel-bin scan"
    if D:
        p = f"{D}/judge/verify/runtime-pairs.tsv"
        try:
            for line in open(p):
                parts = line.rstrip("\n").split("\t")
                if len(parts) >= 2 and parts[1].strip():
                    paths.append(parts[1].strip())
            if paths:
                src = "the runtime harness's own Bazel executables"
        except OSError:
            paths = []
    if paths:
        rc, out = as_runner(ws, "bash", "-c",
                            'printf "%s\\n" "$@" | xargs -r -d "\\n" file -b 2>/dev/null', "_", *paths)
    else:
        # No pairing available: scan widely and keep only what `file` calls an executable.
        rc, out = as_runner(ws, "bash", "-c", ELF_SCAN + ' | xargs -r -d "\\n" file -bL 2>/dev/null')
    kinds = [l for l in out.splitlines() if "ELF" in l]
    if not kinds:
        # The live tree told us nothing (parked run: bazel-bin's output base is expunged). Fall back
        # to the capture taken while it was live. Never reached while the tree is present.
        cap = live_capture(D, "file.txt")
        if cap:
            kinds = [l for l in cap.splitlines() if "ELF" in l]
            src = "the live capture taken before this run was parked"
    exe = [k for k in kinds if "executable" in k]
    if not exe:
        return res("pie", None,
                   f"no ELF executable among {len(kinds)} ELF files examined ({src}); "
                   f"PIE is undetermined, not failed")
    # The check first asked whether the Bazel executables are STILL PIE, assuming a PIE
    # reference. Blender's reference links every executable -no-pie, so a blender run's check elevated on the
    # one Bazel executable that AGREED with it. The comparison is with the reference, executable by
    # executable. Named output (`file` without -b) so each result can be paired.
    rc, named = as_runner(ws, "bash", "-c", ELF_SCAN + ' | xargs -r -d "\\n" file -L 2>/dev/null')
    bazel = {}
    for l in named.splitlines():
        if ":" in l and "ELF" in l and "executable" in l:
            path, kind = l.split(":", 1)
            bazel[os.path.basename(path.strip())] = "pie executable" in kind
    reference = reference_pie(D) if D else {}
    if bazel and reference:
        ok, detail = compare_pie(bazel, reference)
        return res("pie", ok, detail + f" (Bazel: {src}; reference: its store's executables)")
    pie = sum(1 for k in exe if "pie executable" in k)
    return res("pie", None if not reference else pie == len(exe),
               f"{pie}/{len(exe)} Bazel-built executables are PIE (from {src}); "
               + ("the reference's executables could not be read, so the comparison with the reference could not be made"
                  if not reference else "no named Bazel executable list to pair"))


def ldd_evidence(ws, D=None, cache={}):
    """The elevation evidence, computed ONCE and shared by `rpath` and `pthread`. Deriving pthread's
    verdict from whether the *rpath* cause happened to be present made pthread behavioral whenever
    rpath was absent — and the only container run at the time has no rpath cause, while the next study
    is all containers. Found by two reviewers."""
    if "v" in cache:
        return cache["v"]

    def from_capture(why):
        """Count the same thing from the parked run's verbatim ldd capture. See capture_live.py."""
        cap = live_capture(D, "ldd.txt")
        if not cap:
            return None
        n = miss = 0
        for block in cap.split("===== ")[1:]:
            head, _, body = block.partition("\n")
            first = body.split("\n", 1)[0] if body else ""
            # ⚠ Found by an audit of these checks: `file` calls a shell script "POSIX shell script,
            # ASCII text executable", so testing for "executable" alone counted scripts. ELF only.
            if "ELF" not in first or "executable" not in first:
                continue
            n += 1
            if "not found" in body:
                miss += 1
        if not n:
            return None
        cache["v"] = (miss == 0, f"{miss} of {n} executables have a library ldd cannot resolve "
                                 f"(from the live capture taken before this run was parked; {why})")
        return cache["v"]

    if not workspace_usable(ws):
        v = from_capture("the workspace cannot be entered")
        if v:
            return v
        cache["v"] = (None, "the workspace cannot be entered")
        return cache["v"]
    paths, src = bazel_executables(ws, D)
    if not paths:
        v = from_capture(src)
        if v:
            return v
        cache["v"] = (None, f"no Bazel-built executable to run ldd on ({src})")
        return cache["v"]
    rc, out = as_runner(ws, "bash", "-c",
                        'miss=0; n=0; for f in "$@"; do [ -f "$f" ] || continue; '
                        'case "$(file -bL "$f")" in *ELF*executable*) ;; *) continue ;; esac; '
                        'n=$((n+1)); ldd "$f" 2>/dev/null | grep -q "not found" && miss=$((miss+1)); done; '
                        'echo "checked=$n missing=$miss"', "_", *paths)
    m = re.search(r"checked=(\d+) missing=(\d+)", out)
    if not m:
        v = from_capture("could not run ldd on the built executables")
        cache["v"] = v or (None, "could not run ldd on the built executables")
    elif int(m.group(1)) == 0:
        # ⚠ Found by an audit of these checks. This used to return `miss == 0 and n > 0`, which is
        # False when n is 0 — "no executable was examined" read as "an executable failed", and the
        # check ELEVATED. That is the 0/0 defect fixed for `pie`, surviving here: two
        # runs (pthread) and a third (rpath) were elevated on "0 of 0 executables", while `pie`
        # on the same runs answered from the live capture. Zero examined is "could not determine",
        # and the capture is asked before giving up, exactly as check_pie does.
        v = from_capture(f"{src} yielded no ELF executable")
        cache["v"] = v or (None, f"no ELF executable among the candidates ({src}); undetermined, not failed")
    else:
        n, miss = int(m.group(1)), int(m.group(2))
        cache["v"] = (miss == 0,
                      f"{miss} of {n} executables have a library ldd cannot resolve (from {src})")
    return cache["v"]


# --- tu-absent -----------------------------------------------------------------------------------
_FETCHED_RE = re.compile(r"(?:^|/)_deps/([A-Za-z0-9_.+-]+)-src/")
_VENDORED_RE = re.compile(r"(?:^|/)(?:third_party|vendor|subprojects|external)/([A-Za-z0-9_.+-]+)/")


def _norm_version(v):
    """`v1.18.0`, `1.18.0.bcr.1` and `1.18.0` are the same release packaged three ways."""
    v = (v or "").strip().lstrip("vV")
    return re.sub(r"\.bcr\.\d+$", "", v)


def _declared_modules(D):
    """`bazel_dep(name = "X", version = "V")` from the run's committed patch, so this works for a run
    already in holding — the patch is in the repo, the workspace is not."""
    mods = {}
    for src in (f"{D}/migration.patch",):
        try:
            text = open(src, errors="replace").read()
        except OSError:
            continue
        for m in re.finditer(r'bazel_dep\(\s*name\s*=\s*"([^"]+)"\s*,\s*version\s*=\s*"([^"]+)"', text):
            mods[m.group(1)] = m.group(2)
    return mods


def _cmake_pins(D):
    """`FetchContent_Declare(<name> ... GIT_TAG <sha> # <version>)` from the pristine target tree."""
    pins = {}
    for root, _dirs, files in os.walk(f"{D}/target"):
        if "/.git" in root:
            continue
        for f in files:
            if f != "CMakeLists.txt" and not f.endswith(".cmake"):
                continue
            try:
                text = open(os.path.join(root, f), errors="replace").read()
            except OSError:
                continue
            for m in re.finditer(r"FetchContent_Declare\s*\(\s*([A-Za-z0-9_.+-]+)(.{0,600}?)\)",
                                 text, re.S):
                name, body = m.group(1), m.group(2)
                v = re.search(r"GIT_TAG\s+\S+\s*#\s*([vV]?[0-9][\w.+-]*)", body)
                if not v:
                    v = re.search(r"URL\s+\S*?[-/]([0-9][\w.]*)\.(?:tar|zip)", body)
                if v:
                    pins[name.lower()] = v.group(1)
    return pins


def check_tu_absent(D, J, variant, res):
    """`tu-absent` is STRUCTURAL when every absent translation unit is a dependency's source that
    the Bazel side obtains as an external module AT THE SAME VERSION.

    This check DOWNGRADES where the others elevate, so it fails closed the other way: anything it
    cannot establish leaves the cause behavioral. In particular a version it cannot read is not a
    version it can call equal.
    """
    try:
        diff = json.load(open(f"{J}/diff.{variant}.json"))
    except (OSError, ValueError):
        return res("tu-absent", None, f"no diff.{variant}.json to read the absent sources from",
                   downgrade_to=STRUCTURAL)
    absent = [str(d.get("tu") or "") for d in diff.get("discrepancies") or []
              if d.get("kind") == "missing_tu"]
    if not absent:
        return res("tu-absent", None, "no missing_tu discrepancies in this diff", downgrade_to=STRUCTURAL)
    deps, own = {}, []
    for path in absent:
        m = _FETCHED_RE.search(path) or _VENDORED_RE.search(path)
        if m:
            deps.setdefault(m.group(1).lower(), []).append(path)
        else:
            own.append(path)
    if own:
        return res("tu-absent", False,
                   f"{len(own)} of {len(absent)} absent sources are not a fetched dependency's "
                   f"(e.g. {own[0]}): this is the project's own code",
                   downgrade_to=STRUCTURAL)
    mods = {k.lower(): v for k, v in _declared_modules(D).items()}
    pins = _cmake_pins(D)
    ok, why = True, []
    for dep, paths in sorted(deps.items()):
        mod_v = mods.get(dep)
        if mod_v is None:
            ok = False
            why.append(f"{dep}: {len(paths)} sources, but no bazel_dep declares it")
            continue
        pin = pins.get(dep)
        if pin is None:
            ok = False
            why.append(f"{dep}: module {mod_v} declared, but the CMake pin could not be read — "
                       f"an unread version is not an equal one")
            continue
        if _norm_version(pin) != _norm_version(mod_v):
            ok = False
            why.append(f"{dep}: CMake pins {pin}, the module declares {mod_v} — different versions")
        else:
            why.append(f"{dep}: {len(paths)} sources, module {mod_v} == CMake pin {pin}")
    return res("tu-absent", ok, "; ".join(why), downgrade_to=STRUCTURAL)


# --- configure-check-defines ----------------------------------------------------------------------
_DEFINE_RE_CACHE = {}


def _macro_value(text, macro):
    """What a generated config header says about one macro: its value, "" for a bare #define, or None
    for absent / commented-out (`/* #undef X */`, which is what CMake writes for a failed check)."""
    key = macro
    rx = _DEFINE_RE_CACHE.get(key)
    if rx is None:
        rx = re.compile(r"^[ \t]*#[ \t]*define[ \t]+" + re.escape(macro) + r"(?:[ \t]+(.*?))?[ \t]*$",
                        re.M)
        _DEFINE_RE_CACHE[key] = rx
    hits = rx.findall(text)
    if not hits:
        return None
    v = hits[-1].strip()
    return re.sub(r"\s*/\*.*?\*/\s*$", "", v).strip()


def _norm_def(v):
    """A define's effective value for #ifdef and #if: None when undefined; a bare `-DX` or `#define X`
    is the value 1 to gcc's command line and empty in a header, and both satisfy #ifdef, so a bare
    define is normalised to "1"."""
    if v is None:
        return None
    v = v.strip()
    return v if v else "1"


def _header_value(text, macro):
    v = _macro_value(text, macro)
    return None if v is None else _norm_def(v)


def check_configure_defines(D, J, spec, tgt, tokens, res, variant="variant.comparable"):
    """`configure-check-defines` — a `HAVE_*` define present on ONE side's command line for a
    translation unit. The rule: STRUCTURAL only when the two sides are "the same configuration expressed
    two ways", BEHAVIORAL otherwise, because a differing HAVE_* compiles a different #ifdef branch.

    ⚠ Found by an audit of these checks. The first version compared
    the macro's value in the two generated HEADERS only. But the cause is raised by COMMAND-LINE
    defines, so the move the rule calls structural — a define the reference passes on its command line
    that the migration puts in its config header — read as a difference. And the check never ran in
    production: wrong reference paths in the spec, guessed Bazel paths that do not survive holding,
    a message that blamed "the reference's" header when neither was read, and an early return on the
    first unreadable pair.

    Now, per discrepant translation unit and per macro, each side's EFFECTIVE value is its
    command-line value on that unit if it has one, else the value in its config header(s). Equal on
    every unit → structural; any difference → behavioral; any value that needed a header that could
    not be read → could not run. Assumed, and stated: every unit sees its side's config header.

    Headers: the spec's `config_headers` [{cmake, bazel}], overridden per run by
    `judge/config-headers.json` (same shape, each pair with its `_why`, outer-agent-authored). The
    migration's header is read from the live workspace, else from `judge/live-capture/config-headers/`
    + the pair's `bazel` path (a copy taken while the tree existed). A spec that declares
    `config_headers: []` means "this project has none: values come only from the command line".
    """
    macros = sorted({re.sub(r"=.*$", "", t) for t in tokens if re.match(r"^[A-Z_][A-Z0-9_]*(=.*)?$", t)})
    if not macros:
        return res("configure-check-defines", None, "no macro-shaped tokens in this cause")
    pairs, declared_none = None, False
    try:
        local = json.load(open(f"{J}/config-headers.json"))
        pairs = local.get("pairs") if isinstance(local, dict) else local
    except (OSError, ValueError):
        pass
    if pairs is None:
        try:
            t = json.load(open(spec))["targets"][tgt]
            if "config_headers" in t:
                pairs = t.get("config_headers") or []
                declared_none = t.get("config_headers") == []
        except (OSError, ValueError, KeyError):
            pairs = None
    if pairs is None:
        return res("configure-check-defines", None,
                   f"the target spec names no `config_headers`; {len(macros)} macro(s) "
                   f"({', '.join(macros[:4])}) cannot be compared")
    try:
        ws = json.load(open(f"{D}/run/target.json"))["workspace"]
        store = json.load(open(f"{D}/judge/reference/reference.json"))["store_id"]
    except (OSError, ValueError, KeyError) as e:
        return res("configure-check-defines", None, f"cannot locate the two sides ({type(e).__name__})")
    refroot = f"/home/runner/t/ref-{store}/ref"

    def read(path, root):
        rc, out = as_runner(root, "bash", "-c", 'cat -- "$1" 2>/dev/null', "_", path)
        return out if rc == 0 and out.strip() else None

    ws_ok = workspace_usable(ws) if pairs else False
    ref_texts, mig_texts, unread = [], [], []
    for p in pairs:
        c = read(p.get("cmake", ""), refroot)
        if c is None:
            unread.append(f"the reference's {p.get('cmake')}")
        else:
            ref_texts.append(c)
        m = read(p.get("bazel", ""), ws) if ws_ok else None
        if m is None:
            try:
                m = open(os.path.join(D, "judge", "live-capture", "config-headers", p.get("bazel", ""))).read()
            except OSError:
                m = None
        if m is None:
            unread.append(f"the migration's {p.get('bazel')}")
        else:
            mig_texts.append(m)

    def header_val(texts, macro):
        vals = {_header_value(t, macro) for t in texts}
        vals.discard(None)
        return vals.pop() if len(vals) == 1 else (None if not vals else "|".join(sorted(vals)))

    try:
        diff = json.load(open(f"{J}/diff.{variant}.json"))
    except (OSError, ValueError):
        return res("configure-check-defines", None, f"no diff.{variant}.json to read the defines from")
    same = differ = 0
    examples = []
    for d in diff.get("discrepancies") or []:
        cm = {re.sub(r"^-D", "", str(t)) for t in (d.get("cmake_only") or [])}
        bz = {re.sub(r"^-D", "", str(t)) for t in (d.get("bazel_only") or [])}
        for mac in macros:
            c_cmd = [t for t in cm if re.sub(r"=.*$", "", t) == mac]
            b_cmd = [t for t in bz if re.sub(r"=.*$", "", t) == mac]
            if not c_cmd and not b_cmd:
                continue
            if unread and not declared_none:
                return res("configure-check-defines", None,
                           f"could not read {'; '.join(unread)} — an unread header is not an equal one")
            rv = _norm_def(c_cmd[0].partition("=")[2]) if c_cmd else header_val(ref_texts, mac)
            bv = _norm_def(b_cmd[0].partition("=")[2]) if b_cmd else header_val(mig_texts, mac)
            if rv == bv:
                same += 1
            else:
                differ += 1
                if len(examples) < 4:
                    examples.append(f"{mac} on {d.get('tu') or d.get('target')}: reference {rv!r} vs migration {bv!r}")
    if not same and not differ:
        return res("configure-check-defines", None, "no discrepancy carries these macros")
    basis = ("the spec declares no config header" if declared_none
             else f"{len(pairs)} header pair(s), command line first")
    return res("configure-check-defines", differ == 0,
               f"{same + differ} unit×macro comparisons ({basis}): {same} the same configuration "
               f"expressed two ways, {differ} different" + (": " + "; ".join(examples) if examples else ""))


def check_linkage(cause, ws, smoke_ok, res, D=None):
    """`rpath` and `pthread` are structural unless ldd cannot resolve a library OR the smoke test
    failed. Both triggers, for both causes."""
    ok, detail = ldd_evidence(ws, D)
    if ok is None:
        return res(cause, None, detail)
    if smoke_ok is False:
        return res(cause, False, detail + "; the smoke test failed")
    return res(cause, ok, detail + ("" if smoke_ok is None else "; the smoke test passed"))


def workspace_usable(ws):
    """Can we actually run commands in the workspace? An empty grep from a workspace we cannot enter
    reads exactly like 'no source references the macro' — the opposite of the stated rule."""
    rc, out = as_runner(ws, "bash", "-c", "printf a2b-ok")
    return rc == 0 and out.strip().endswith("a2b-ok")


def check_exports(ws, tokens, res):
    if not workspace_usable(ws):
        return res("exports-defines", None, "the workspace cannot be entered, so an empty grep proves nothing")
    macros = sorted({re.sub(r"=.*$", "", t) for t in tokens if t.endswith(("_EXPORTS", "_STATIC_DEFINE"))})
    if not macros:
        return res("exports-defines", None, "no macro names in this run's tokens")
    referenced = []
    for mac in macros[:20]:
        rc, out = as_runner(ws, "bash", "-c",
                            f'grep -rIl --include="*.c" --include="*.cc" --include="*.cpp" --include="*.h" '
                            f'--include="*.hpp" -w -- {mac} . 2>/dev/null | head -3')
        if out.strip():
            referenced.append(mac)
    return res("exports-defines", not referenced,
               f"{len(referenced)} of {len(macros[:20])} macros are referenced in sources"
               + (f": {referenced[:5]}" if referenced else ""))


def bazel_model(judge_dir, variant):
    """The same model the variant's diff used: default-invocation for `comparable`."""
    d = f"{judge_dir}/model.bazel.default.json"
    return d if "comparable" in (variant or "") and os.path.exists(d) else f"{judge_dir}/model.bazel.json"


def _lang_of(action):
    """c or c++ for a compile action, from its source extension. `-x` wins if present."""
    args = [str(x) for x in (action.get("arguments") or [])]
    if "-x" in args:
        i = args.index("-x")
        if i + 1 < len(args):
            v = args[i + 1]
            if v in ("c", "c++", "objective-c", "objective-c++"):
                return "c++" if v.endswith("c++") else "c"
    for src in (action.get("inputs") or []) + args:
        src = str(src)
        # ⚠ CASE MATTERS: `.C` is C++ to gcc and `.c` is C. Lowercasing first made a graphicsgems run's
        # gemsiv/delaunay/quadedge.C read as C, which put a C++ standard into the C bucket and was
        # the whole of that run's "behavioral" std cause.
        if src.endswith(".C") or src.lower().endswith((".cc", ".cpp", ".cxx", ".c++", ".cp")):
            return "c++"
        if src.endswith(".c"):
            return "c"
    return None


_BAZEL_OUT_RE = re.compile(r"^(?:bazel-out/[^/]+/bin/|build/)")


def _src_key(action):
    """The source a compile action compiles: the argument after `-c`, with the generated-file roots
    of either side (`bazel-out/<cfg>/bin/`, CMake's `build/`) stripped so the two sides can meet."""
    args = [str(x) for x in (action.get("arguments") or [])]
    if "-c" in args:
        i = args.index("-c")
        if i + 1 < len(args):
            return _BAZEL_OUT_RE.sub("", args[i + 1])
    return None


def _std_is_the_default(ws, std, lang, _cache={}):
    """Does stating `-std=<std>` differ from stating nothing, for this compiler?

    A reference that states no `-std` is not a reference with "no
    standard": it compiles at the compiler's default. On this image gcc's default C standard IS
    `gnu17` — `gcc -dM -E -x c /dev/null` and `gcc -std=gnu17 -dM -E -x c /dev/null` produce
    byte-identical preprocessor state. A migration that states it explicitly has therefore changed
    nothing, and coding that as a behavioral difference (as one run was) reports a difference in the
    written flags that does not exist in the compilation.

    Returns True (same as default), False (really different), or None (could not ask the compiler —
    the cause then stays where it is, because an unasked compiler is not an equal one).
    """
    key = (ws, std, lang)
    if key in _cache:          # one compiler question per (std, language), not one per action
        return _cache[key]
    drv = "g++" if lang == "c++" else "gcc"
    xl = "c++" if lang == "c++" else "c"
    # The question must be put to the compiler the REFERENCE used, so this runs where the reference
    # was built. The answering compiler's identity goes into the result: "gcc's default is gnu17" is
    # a statement about one compiler, and a reader should be able to see which.
    rc, out = as_runner(ws, "bash", "-c",
                        'v=$("$1" --version 2>/dev/null | head -1) || exit 1; '
                        'a=$("$1" -dM -E -x "$2" /dev/null 2>/dev/null | sort) || exit 1; '
                        'b=$("$1" "-std=$3" -dM -E -x "$2" /dev/null 2>/dev/null | sort) || exit 1; '
                        '[ -n "$a" ] || exit 1; '
                        '[ "$a" = "$b" ] && echo "SAME|$v" || echo "DIFFERENT|$v"', "_", drv, xl, std)
    if rc != 0 or "|" not in out:
        _cache[key] = (None, "the compiler could not be asked")
        return _cache[key]
    verdict, _, who = out.strip().rpartition("|")
    _cache[key] = (verdict.strip().endswith("SAME"), who.strip())
    return _cache[key]


def check_std(judge_dir, res, variant=None, probe_dir=None):
    """Benign when the project's own -std comes AFTER the toolchain's on the same command line, and
    when a standard the Bazel side states explicitly is the one the reference's compiler was
    already using by default.

    ⚠ The comparison is PER LANGUAGE. Pooling them is what made one run behavioral: the reference
    sets `-std=gnu++11` for C++ and nothing for C, so every Bazel C action ending in `-std=gnu17`
    read as "a standard the reference never uses" — against a C++ standard.
    """
    try:
        m = json.load(open(bazel_model(judge_dir, variant)))["targets"]
    except (OSError, ValueError, KeyError):
        return res("std", None, "no Bazel model to read")
    overridden = same = 0
    for t in m.values():
        for a in t.get("actions", []):
            if a.get("mnemonic") != "CppCompile":
                continue
            stds = [str(x) for x in (a.get("arguments") or []) if str(x).startswith("-std=")]
            if len(stds) > 1:
                overridden += 1
            elif len(stds) == 1:
                same += 1
    if not overridden and not same:
        return res("std", None, "no -std flags in the Bazel model")

    by_lang = collections.defaultdict(set)
    # ⚠ Found by an audit of these checks. The comparison is per TRANSLATION UNIT, not only per
    # language. Comparing each Bazel action with the set of standards the reference uses ANYWHERE for
    # that language let a CMake run compile three of CMake's own C sources at -std=gnu11 against a
    # reference that compiles those very files at -std=c11, because the reference's bundled C
    # libraries use gnu11. The same pooling was fixed across languages; this is it across sources.
    # The language-level set remains the fallback for a source the reference does not compile.
    by_src = collections.defaultdict(set)
    try:
        for t in json.load(open(f"{judge_dir}/model.cmake.json"))["targets"].values():
            for a in t.get("actions", []):
                if a.get("mnemonic", "CppCompile") != "CppCompile":
                    continue
                stds = [str(x) for x in (a.get("arguments") or []) if str(x).startswith("-std=")]
                lang = _lang_of(a)
                if stds and lang:
                    by_lang[lang].add(stds[-1])
                k = _src_key(a)
                if k:
                    by_src[k].add(stds[-1] if stds else None)
    except (OSError, ValueError, KeyError):
        pass

    bad, by_default, undetermined, answered_by = [], [], [], set()
    per_tu = by_set = 0
    try:
        for n, t in json.load(open(bazel_model(judge_dir, variant)))["targets"].items():
            for a in t.get("actions", []):
                if a.get("mnemonic") != "CppCompile":
                    continue
                stds = [str(x) for x in (a.get("arguments") or []) if str(x).startswith("-std=")]
                if not stds:
                    continue
                lang = _lang_of(a) or "c++"
                final = stds[-1]
                k = _src_key(a)
                if k in by_src:
                    per_tu += 1
                    ref_tu = by_src[k]
                    if final in ref_tu:
                        continue
                    stated = sorted(x for x in ref_tu if x)
                    if stated and None not in ref_tu:
                        bad.append((n, final, lang, f"the reference compiles {k} with " + ", ".join(stated)))
                        continue
                    # the reference compiles this source (in at least one variant) with no -std:
                    # compare against the compiler's default, below.
                else:
                    by_set += 1
                    ref = by_lang.get(lang) or set()
                    if final in ref:
                        continue
                    if ref:
                        bad.append((n, final, lang, "the reference uses " + ", ".join(sorted(ref))))
                        continue
                # The reference states none for this language — compare against the DEFAULT.
                verdict, who = (_std_is_the_default(probe_dir, final.split("=", 1)[1], lang)
                                if probe_dir else (None, "no place to ask the compiler"))
                answered_by.add(who)
                if verdict is True:
                    by_default.append((n, final, lang))
                elif verdict is False:
                    bad.append((n, final, lang, "the reference's compiler default differs"))
                else:
                    undetermined.append((n, final, lang))
    except (OSError, ValueError, KeyError):
        pass

    if not by_lang and not by_default and not undetermined and not bad:
        return res("std", None, "the reference sets no -std at all and no Bazel action states one")
    if undetermined:
        u = undetermined[0]
        return res("std", None,
                   f"{len(undetermined)} action(s) state a standard the reference leaves to the "
                   f"compiler default (e.g. {u[0]} {u[1]}, {u[2]}), and the compiler could not be "
                   f"asked whether they are the same — the cause stays where it is")
    detail = (f"{overridden} actions carry a later -std that wins; reference uses "
              f"{ {k: sorted(v) for k, v in by_lang.items()} or '(none stated)'}; "
              f"{len(bad)} action(s) end on a standard the reference does not use for that source"
              f" ({per_tu} compared per source, {by_set} against the language-level set)"
              + (f", e.g. {bad[0][0]} {bad[0][1]} ({bad[0][3]})" if bad else ""))
    if by_default:
        detail += (f"; {len(by_default)} action(s) state explicitly what the reference's compiler was "
                   f"already using by default, e.g. {by_default[0][1]} for {by_default[0][2]}, "
                   f"as answered by {' / '.join(sorted(x for x in answered_by if x))}")
    return res("std", not bad, detail)

# x86-64's baseline instruction set implies SSE and SSE2 (one run recorded it). Deleted by accident in a later
# commit and missed for five days because no run had an isa-flags cause until one whose
# first resolution crashed on the undefined name. tools/judge/tests/test_check_isa.sh runs it.
ISA_IMPLIED = {"-msse", "-msse2"}


def check_isa(tokens, res):
    # The same pattern as causes.py's isa-flags rule (widened since): a check that
    # recognises fewer flags than the rule that raised it reports "could not run" on flags it was built for.
    isa = {t for t in tokens if re.match(r"^-m(sse[\d.]*|ssse3|avx\w*|fma|f16c|popcnt|aes|crc32|bmi\d?|cx16|lzcnt|movbe|pclmul)$", t)}
    if not isa:
        return res("isa-flags", None, "no instruction-set flags in this run's tokens")
    extra = sorted(isa - ISA_IMPLIED)
    return res("isa-flags", not extra,
               "all implied by x86-64" if not extra else f"not implied by the baseline: {extra}")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("run")
    ap.add_argument("--variant")
    ap.add_argument("--judge-dir", default="")
    ap.add_argument("--out")
    ap.add_argument("--force", action="store_true",
                    help="overwrite verdicts measured while the workspace was live (destroys them)")
    a = ap.parse_args()
    D = a.run.rstrip("/")
    J = os.path.join(D, "judge", a.judge_dir)
    if a.variant is None:
        for v in ("variant.comparable", "comparable", "variant.nosuppress", "nosuppress",
                  "variant.path-identity", "path-identity", "own"):
            if os.path.exists(f"{J}/causes.{v}.json"):
                a.variant = v
                break
    causes = json.load(open(f"{J}/causes.{a.variant}.json"))
    # The smoke-test trigger: verify_run.sh records the spec's smoke command when an arm migrated no tests.
    smoke_ok = None
    try:
        sm = json.load(open(f"{D}/judge/verify.json")).get("smoke")
        if sm:
            smoke_ok = (sm.get("exit") == 0)
    except (OSError, ValueError, KeyError):
        pass
    present = {c["cause"]: c for c in causes["causes"]}
    tokens = {t for c in causes["causes"] for t in (c.get("tokens") or {})}
    ws = json.load(open(f"{D}/run/target.json"))["workspace"]
    _study = study_of(json.load(open(f"{D}/run/target.json")))
    SPEC, TGT = _study.get("spec") or "", _study.get("target") or ""
    # Where to ask the compiler a question. The reference STORE outlives the run's workspace and
    # is registered to the same target image, so a held run can still be asked.
    PROBE = ws if os.path.isdir(ws) else None
    try:
        _st = json.load(open(f"{D}/judge/reference/reference.json"))["store_id"]
        PROBE = PROBE or f"/home/runner/t/ref-{_st}/ref"
    except (OSError, ValueError, KeyError):
        pass
    out = {"run": D, "variant": a.variant, "workspace_available": os.path.isdir(ws) or None, "checks": {}}

    def res(cause, ok, detail, downgrade_to=None):
        """`downgrade_to` inverts the direction for the `tu-absent` check, which asks whether a BEHAVIORAL cause
        is really only structural. Every check here fails closed; for an elevating check that means
        staying behavioral, and for a downgrading one it means staying behavioral too — so an
        unrunnable check never moves a cause toward looking better."""
        cls = present.get(cause, {}).get("class")
        if cause not in present:
            verdict, newcls = "not applicable", None
        elif ok is None:
            # ⚠ "the stricter class" depends on the check's DIRECTION, and conflating them weakens the
            # rule. An ELEVATING check that cannot run must leave the cause behavioral — that is the
            # whole point of failing closed. A DOWNGRADING check that cannot run must leave the cause
            # where it already is, which for `tu-absent` is behavioral too. Writing `cls` for both
            # (briefly) would have let an unrunnable `std` or `pie` check quietly keep a
            # cause benign.
            verdict = "could not run — cause stays at the stricter class"
            newcls = cls if downgrade_to else "behavioral"
        elif downgrade_to:
            verdict, newcls = ("downgraded", downgrade_to) if ok else ("confirmed", cls)
        elif ok:
            verdict, newcls = "confirmed", cls
        else:
            verdict, newcls = "elevated", "behavioral"
        out["checks"][cause] = {"ran": ok is not None, "passed": ok, "detail": detail,
                                "class_before": cls, "class_after": newcls, "verdict": verdict}
        return out["checks"][cause]

    for cause, fn in (("pie", lambda: check_pie(ws, res, D)),
                      ("rpath", lambda: check_linkage("rpath", ws, smoke_ok, res, D)),
                      ("pthread", lambda: check_linkage("pthread", ws, smoke_ok, res, D)),
                      ("exports-defines", lambda: check_exports(ws, tokens, res)),
                      ("std", lambda: check_std(J, res, a.variant, probe_dir=PROBE)), ("isa-flags", lambda: check_isa(tokens, res)),
                      ("tu-absent", lambda: check_tu_absent(D, J, a.variant, res))):
        if cause in present:
            fn()
        else:
            res(cause, None, "cause not present in this run")
            out["checks"][cause]["verdict"] = "not applicable"
            out["checks"][cause]["class_after"] = None
    # configure-check-defines needs both generated config headers; left to the per-target spec's
    # check command until one is authored, and reported as unresolved rather than assumed.
    if "configure-check-defines" in present:
        check_configure_defines(D, J, SPEC, TGT, set(present["configure-check-defines"].get("tokens") or {}), res, a.variant)
    elevated = [c for c, v in out["checks"].items() if v["verdict"] == "elevated"]
    out["elevated_to_behavioral"] = elevated
    p = a.out or f"{J}/checks.{a.variant}.json"

    # ⚠ Most of these checks need the LIVE workspace: `file` and `ldd` on the built executables, a
    # grep over the sources. Once a run is in holding the workspace is gone, so re-resolving it can
    # only ever turn a verdict that RAN into "could not run". Overwriting the record would destroy a
    # measurement that cannot be retaken — the same trap `run_measures.py` guards for
    # `configuration_kept`, found here by a sweep over recorded runs, which would
    # have replaced `confirmed` with `could not run` on 22 recorded tables across seven runs.
    # A check that ran keeps its recorded verdict; a check that can run now replaces it.
    kept = []
    if os.path.exists(p) and not a.force:
        try:
            prev = json.load(open(p))
        except (OSError, ValueError):
            prev = None
        if prev and isinstance(prev.get("checks"), dict):
            for cause, was in prev["checks"].items():
                now = out["checks"].get(cause)
                if was.get("ran") and now is not None and not now.get("ran"):
                    out["checks"][cause] = dict(was, superseded_note=(
                        "kept from the recorded run: this check needs the live workspace, which is "
                        "gone, so re-resolving could only downgrade it to 'could not run'"))
                    kept.append(cause)
            out["elevated_to_behavioral"] = [c for c, v in out["checks"].items()
                                             if v["verdict"] == "elevated"]
    if kept:
        out["kept_from_recorded_run"] = sorted(kept)
        print(f"kept {len(kept)} verdict(s) measured while the workspace was live: {', '.join(sorted(kept))}",
              file=sys.stderr)
    json.dump(out, open(p, "w"), indent=2)
    for c, v in out["checks"].items():
        if v["verdict"] != "not applicable":
            print(f"{c:26} {v['verdict']:<46} {v['detail']}")
    print(f"wrote {p}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
