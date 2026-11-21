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

"""Author a no-skill run's judge config by a fixed checklist.

    python3 tools/judge/author_path_identity.py runs/NNN --build-dir build \
        [--repo-mapping FILE] > runs/NNN/judge/judge-config.json

Inputs, all available BEFORE any diff runs (judge_parity.sh --config extract):
  runs/NNN/judge/model.cmake.json   the reference's targets, TUs, include dirs
  runs/NNN/judge/model.bazel.json   the migration's targets, TUs, include dirs
  --repo-mapping FILE               `bazel mod dump_repo_mapping ""` (apparent -> canonical)

It emits PATH IDENTITY only, the same kinds of entries a skill-arm agent writes
into its own config: the generated-files dir, where third-party headers live on
each side, generated TU names, target renames, and FetchContent third-party
targets. Never a define, flag, or link suppression (judge_parity.sh refuses one).

The checklist, in order (each step is a heuristic, recorded in `_author`):
  1. generated dir: <build-dir> and the dominant bazel-out/<cfg>/bin -> @gendir
  2. include dirs present on only one side after step 1 are grouped by ROOT:
     Bazel external/<repo> (and its bin twin), Bazel _virtual_includes/<lib>;
     reference build/_deps/<name>-src, or the dir minus trailing include/src/lib
     components. Roots pair across sides by shared name tokens (generic tokens
     like deps/local/install/include ignored), best score first, one-to-one.
     Each pair maps both roots to @<token>.
  2b. roots still unpaired pair by CONTENT: the names inside each root and its
     include/ (e.g. deps/install/include holds btor2parser/, as does Bazel's
     external/+http_archive+btor2tools), from a listing made as runner
     (--emit-dirs, then --dir-listing). Generic names (include, lib, CMakeFiles,
     pkgconfig, ...) don't count.
  3. target_map: each reference production target to the one Bazel target whose
     name matches exactly, or after normalizing case, -/_, a lib prefix, and a
     -bin/-lib/-static/-shared suffix. Ambiguous or absent: left unmapped.
  4. exclude_targets: reference targets whose every TU is under
     <build-dir>/_deps/ (FetchContent third party).
  5. source_map: generated TUs (reference under <build-dir>/, Bazel under the
     bin dir) with the same file stem on both sides -> @gendir/<stem>.
  include_tests stays false (the tool's default, and every skill-arm config so far).

ONE recorded correction pass is allowed after the first judge, restricted
to path-identity entries; results are reported before and after it.
"""
import argparse
import collections
import json
import os
import re
import sys

GENERIC = {"deps", "dep", "local", "install", "include", "includes", "inc", "src", "source", "lib", "libs",
           "external", "http", "archive", "git", "repository", "new", "bin", "build", "out", "bazel",
           "virtual", "usr", "opt", "third", "party", "thirdparty", "vendor", "contrib", "extern", "k8",
           "fastbuild", "dbg", "api", "main", "cmake", "the", "x86", "64", "linux", "gnu", "tests", "test"}
LEAF = {"include", "includes", "inc", "src", "source", "lib", "api", "public"}
INC_FLAGS = ("-I", "-iquote", "-isystem", "-idirafter")


def tokens(path):
    return {t for t in re.split(r"[/+_.\-\s]+|(?<=[a-z])(?=\d)", path.lower()) if t and not t.isdigit() and t not in GENERIC and len(t) > 1}


def compile_actions(model):
    for name, t in model["targets"].items():
        for a in t.get("actions", []):
            if a.get("mnemonic") == "CppCompile":
                yield name, t, a


def rel(path, root):
    """As canonicalize.py's _to_repo_relative: absolute paths under the repo root
    become repo-relative; others stay as they are."""
    n = os.path.normpath(path.strip())
    if os.path.isabs(n):
        r = os.path.relpath(n, root)
        return n if r.startswith("..") else r
    return n


TOOLCHAIN = re.compile(r"^(?:bazel-out/[^/]+/bin/)?external/(bazel_tools|local_config_\w+|rules_(cc|python|flex|bison|m4|foreign_cc|shell|java|license)[^/]*|platforms)(/|$)|^\.$")


def includes_of(args, root):
    out, i = [], 0
    while i < len(args):
        a = args[i]
        for f in INC_FLAGS:
            if a == f and i + 1 < len(args):
                out.append(args[i + 1]); i += 1; break
            if a.startswith(f) and len(a) > len(f):
                out.append(a[len(f):]); break
        i += 1
    return [r for r in (rel(o, root) for o in out) if not TOOLCHAIN.match(r)]


def sources_of(action):
    ins = [x for x in action.get("inputs", []) if re.search(r"\.(c|cc|cpp|cxx|C)$", x)]
    if ins:
        return ins
    args = action.get("arguments", [])
    return [args[i + 1] for i, a in enumerate(args) if a == "-c" and i + 1 < len(args)]


def norm_name(n):
    n = n.split(":")[-1].lower()
    n = re.sub(r"^lib(?=.)", "", n)
    n = re.sub(r"[-_](bin|lib|static|shared|exe)$", "", n)
    return re.sub(r"[^a-z0-9]", "", n)


# --- The spec's path map -------------------------------------------------------------------------
# The spec's path map is the lab's own reference-side path identity, authored from the REFERENCE
# ALONE before either arm ran and applied as the baseline in BOTH. Validation (it must be path
# identity and nothing else) lives in one place, tools/judge/spec_path_map.py, because the skill arm
# reaches it from judge_parity.sh and this arm reaches it from here.
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from spec_path_map import load as spec_path_map  # noqa: E402


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("run")
    ap.add_argument("--build-dir", default="build")
    ap.add_argument("--repo-mapping")
    ap.add_argument("--emit-dirs", action="store_true", help="print the roots step 2b needs listed, as JSON, and stop")
    ap.add_argument("--dir-listing", help="JSON {cmake: {dir: [names]}, bazel: {dir: [names]}}; each root and root/include listed separately")
    ap.add_argument("--tracked-dirs", help="directories tracked at the upstream commit, one per line: first-party, never paired in step 2b")
    a = ap.parse_args()
    J = os.path.join(a.run.rstrip("/"), "judge")
    cm = json.load(open(f"{J}/model.cmake.json"))
    bz = json.load(open(f"{J}/model.bazel.json"))
    B = a.build_dir
    notes = []

    # 1. generated dir
    bins = collections.Counter()
    for _, _, act in compile_actions(bz):
        for x in act.get("arguments", []) + act.get("outputs", []):
            m = re.match(r"(bazel-out/[^/]+/bin)(/|$)", x)
            if m:
                bins[m.group(1)] += 1
    BIN = bins.most_common(1)[0][0] if bins else "bazel-out/k8-fastbuild/bin"
    imap = {B: "@gendir", BIN: "@gendir"}
    notes.append(f"bin dir {BIN} (of {dict(bins)})")

    def mapped(p):
        best = max((f for f in imap if p == f or p.startswith(f + "/")), key=len, default=None)
        return imap[best] + p[len(best):] if best else p

    ref_incs = {i for _, _, act in compile_actions(cm) for i in includes_of(act.get("arguments", []), cm["repo_root"])}
    bz_incs = {i for _, _, act in compile_actions(bz) for i in includes_of(act.get("arguments", []), bz["repo_root"])}
    ref_only = {p for p in ref_incs if mapped(p) not in {mapped(q) for q in bz_incs}}
    bz_only = {p for p in bz_incs if mapped(p) not in {mapped(q) for q in ref_incs}}

    # 2. third-party roots
    apparent = {}
    if a.repo_mapping and os.path.exists(a.repo_mapping):
        try:
            rm = json.load(open(a.repo_mapping))
            apparent = {v: k for k, v in rm.items() if k}
        except ValueError:
            notes.append("repo mapping unreadable")

    def bz_root(p):
        m = re.match(rf"((?:{re.escape(BIN)}/)?external/[^/]+/_virtual_includes/[^/]+)", p) or \
            re.match(rf"({re.escape(BIN)}/(?:.*/)?_virtual_includes/[^/]+)", p)
        if m:
            return m.group(1), "virtual"
        m = re.match(rf"(?:{re.escape(BIN)}/)?(external/[^/]+)", p)
        if m:
            return m.group(1), "external"
        return p, "other"

    def ref_root(p, full=False):
        if full:
            return p
        m = re.match(rf"({re.escape(B)}/_deps/[^/]+)", p)
        if m:
            return m.group(1)
        parts = p.split("/")
        while len(parts) > 1 and parts[-1].lower() in LEAF:
            parts.pop()
        return "/".join(parts)

    bz_roots = {}
    for p in bz_only:
        r, kind = bz_root(p)
        bz_roots[r] = kind
    cands = []
    for r, kind in bz_roots.items():
        canon = r.split("/")[1] if r.startswith("external/") else ""
        btok = tokens(r) | tokens(apparent.get(canon, ""))
        for p in ref_only:
            rr = ref_root(p, full=(kind == "virtual"))
            score = len(btok & tokens(rr))
            if score:
                cands.append((score, -len(rr), r, rr, sorted(btok & tokens(rr))))
    used_b, used_r, pairs = set(), set(), []
    for score, _, r, rr, shared in sorted(cands, reverse=True):
        if r in used_b or rr in used_r:
            continue
        used_b.add(r); used_r.add(rr)
        tok = "@" + (shared[0] if len(shared) == 1 else "_".join(shared))
        pairs.append((rr, r, tok))
        imap[rr] = tok
        imap[r] = tok
        if r.startswith("external/"):
            imap[f"{BIN}/{r}"] = tok
    un_r = sorted({ref_root(p) for p in ref_only} - used_r)
    un_b = sorted(set(bz_roots) - used_b)
    notes.append(f"{len(pairs)} third-party root pairs by name")
    if a.emit_dirs:
        json.dump({"cmake": un_r, "bazel": un_b, "cmake_root": cm["repo_root"]}, sys.stdout, indent=1)
        return
    # 2b. content
    GEN_NAMES = {"include", "lib", "lib64", "bin", "share", "cmake", "pkgconfig", "cmakefiles", "src", "doc",
                 "docs", "license", "license.txt", "copying", "readme", "readme.md", "build", "_virtual_includes",
                 "external", "local", "install", "deps", "config.h", "version.h", "build.bazel", "build", "workspace",
                 "module.bazel", "tests", "test", "cmakelists.txt", "makefile", "makefile.am", "makefile.in",
                 "configure", "configure.ac", ".gitignore", "meson.build", "examples", "scripts", "contrib"}
    listing = json.load(open(a.dir_listing)) if a.dir_listing and os.path.exists(a.dir_listing) else {}
    tracked = {l.strip().rstrip("/") for l in open(a.tracked_dirs)} if a.tracked_dirs and os.path.exists(a.tracked_dirs) else set()
    cl, bl = listing.get("cmake", {}), listing.get("bazel", {})
    names = lambda lst, d: {x.lower() for x in lst.get(d, [])} - GEN_NAMES
    content = []
    for r in un_b:
        for rs in (r, r + "/include"):
            bn = names(bl, rs)
            for rr in un_r:
                if rr in tracked:
                    continue
                for rrs in (rr, rr + "/include"):
                    shared = bn & names(cl, rrs)
                    if shared:
                        # prefer the deepest pair of equal depth: root<->root or include<->include
                        depth_match = (rs.endswith("/include")) == (rrs.endswith("/include"))
                        content.append((len(shared), depth_match, r, rr, rs, rrs, sorted(shared)))
    for score, _, r, rr, rs, rrs, shared in sorted(content, reverse=True):
        if r in used_b or rr in used_r:
            continue
        used_b.add(r); used_r.add(rr)
        # map the level at which the names matched, so e.g. deps/install/include and
        # _virtual_includes/btor2parser both become the same token
        r, rr = rs, rrs
        canon = r.split("/")[1] if r.startswith("external/") else r.rsplit("/", 1)[-1]
        name = re.sub(r"[^a-z0-9_]", "", (apparent.get(canon) or canon.split("+")[-1]).lower()) or re.sub(r"[^a-z0-9_]", "_", shared[0])
        tok = "@" + name
        pairs.append((rr, r, tok))
        imap[rr] = tok; imap[r] = tok
        if r.startswith("external/"):
            imap[f"{BIN}/{r}"] = tok
        notes.append(f"content pair {rr} <-> {r} as {tok} (shared: {shared[:5]})")
    notes.append(f"unpaired after content: reference {sorted(set(un_r) - used_r)} (tracked, first-party: {sorted(set(un_r) & tracked)}), bazel {sorted(set(un_b) - used_b)}"
                 + ("" if listing else " (no --dir-listing: step 2b skipped)"))

    # 3. target_map, 4. exclude_targets
    def production(model):
        return {n for n, t in model["targets"].items() if t.get("role") == "production"
                and any(x.get("mnemonic") == "CppCompile" for x in t.get("actions", []))}
    exclude = sorted(n for n, t in cm["targets"].items()
                     if [s for _, _, act in [(None, None, x) for x in t.get("actions", []) if x.get("mnemonic") == "CppCompile"] for s in sources_of(act)]
                     and all(s.startswith(f"{B}/_deps/") for x in t.get("actions", []) if x.get("mnemonic") == "CppCompile" for s in sources_of(x)))
    bz_names = production(bz)
    tmap, ambiguous = {}, []
    kind = lambda model, n: "exe" if model["targets"][n].get("kind") == "executable" else "lib"
    by_norm = collections.defaultdict(list)
    for b in bz_names:
        by_norm[(norm_name(b), kind(bz, b))].append(b)
    for c in sorted(production(cm) - set(exclude)):
        exact = [b for b in bz_names if b.split(":")[-1] == c and kind(bz, b) == kind(cm, c)]
        cand = exact if len(exact) == 1 else by_norm.get((norm_name(c), kind(cm, c)), [])
        if len(cand) == 1:
            label = cand[0][2:] if cand[0].startswith("//") else cand[0]
            if label != c:
                tmap[c] = label
        else:
            ambiguous.append((c, cand))
    counts = collections.Counter(tmap.values())
    for c in [c for c, v in tmap.items() if counts[v] > 1]:
        ambiguous.append((c, [tmap.pop(c)]))
    notes.append(f"target_map {len(tmap)}; unmapped/ambiguous: {ambiguous}")

    # 5. source_map
    def gen_sources(model, prefix):
        out = {}
        for _, _, act in compile_actions(model):
            for s in sources_of(act):
                s = rel(s, model["repo_root"])
                if s.startswith(prefix + "/") and "/external/" not in s and "/_deps/" not in s:
                    out.setdefault(os.path.splitext(os.path.basename(s))[0], set()).add(s)
        return out
    gc, gb = gen_sources(cm, B), gen_sources(bz, BIN)
    smap = []
    for stem in sorted(set(gc) & set(gb)):
        if len(gc[stem]) == 1 and len(gb[stem]) == 1:
            smap += [{"from": next(iter(gc[stem])), "to": f"@gendir/{stem}"},
                     {"from": next(iter(gb[stem])), "to": f"@gendir/{stem}"}]
    notes.append(f"source_map {len(smap) // 2} generated TU pairs")

    # The spec's own path map is the BASELINE, and the checklist's heuristics are layered on top
    # of it. Spec entries win where both name the same `from`: the lab authored them from the
    # reference before either arm ran, which is the whole point of having them.
    pm, pm_note = spec_path_map(a.run)
    notes.append(pm_note)
    spec_imap = {e["from"]: e["to"] for e in (pm.get("include_map") or []) if e.get("from")}
    imap = {**imap, **spec_imap}
    spec_smap = [e for e in (pm.get("source_map") or []) if e.get("from")]
    have = {e["from"] for e in smap}
    smap = spec_smap + [e for e in smap if e["from"] not in {x["from"] for x in spec_smap}]
    tmap = {**tmap, **(pm.get("target_map") or {})}

    cfg = {
        "_judge": "Authored by tools/judge/author_path_identity.py (a fixed checklist) from the extracted models, before any diff. PATH IDENTITY ONLY.",
        "_author": notes,
        "include_tests": False,
        "target_map": tmap,
        "exclude_targets": exclude,
        "ignore": {
            "include_map": [{"from": f, "to": t} for f, t in sorted(imap.items(), key=lambda x: (-len(x[0]), x[0]))],
            "source_map": smap,
        },
    }
    if pm.get("dep_map"):
        cfg["dep_map"] = pm["dep_map"]
    json.dump(cfg, sys.stdout, indent=1)
    print(file=sys.stdout)
    for n in notes:
        print("author: " + n, file=sys.stderr)


if __name__ == "__main__":
    main()
