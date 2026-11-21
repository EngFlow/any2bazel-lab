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

"""Path identity for a skill-arm agent's own config (judge_parity.sh --config own).

    python3 -c "$(cat normalize_own_config.py)" CONFIG WORKSPACE REF_ROOT REF_BUILD MODEL_BAZEL MODEL_CMAKE

The agent's any2bazel.json was written against ITS reference build, wherever the
agent put it. The judge compares against the LAB's reference (BASELINE §6). So the
paths that name the agent's own environment are rewritten to the lab's, and
nothing else changes: no entry is removed, no suppression added.

  1. The agent's reference build location(s), found from its config: absolute dirs
     mapped to the same token as its bazel-out/ generated dir, and the prefix before
     /_deps/ in FetchContent paths. Rewritten to REF_BUILD, keeping any trailing
     slash (a jansson run's entry had one).
  2. The workspace's absolute path, anywhere in the config's strings (a pono run
     ignored the define PONO_SRC_DIR=/home/runner/w/NNN/pono), becomes REF_ROOT.
  3. If no include_map entry then covers REF_BUILD, and none covers the Bazel
     bin dir itself, add REF_BUILD -> bazel-out/<cfg>/bin (that run built its CMake
     reference INSIDE a Bazel-shaped dir, so it needed no mapping at all). Its
     generated TUs then get the matching per-file source_map pairs (same stem,
     REF_BUILD/ vs the bin dir) unless the agent's config already maps them.
  1c. A RELATIVE build dir inside the workspace, mapped
     to the same token as its bazel-out/ dir and holding a CMakeCache.txt there, is
     rewritten to REF_BUILD too, including where ignore.flags spells it.
Each rewrite is listed in `_judge_path_identity`.
Validated against eight early runs (tools/judge/README.md).
"""
import collections
import json
import re
import sys

cfg_p, ws, ref_root, ref_build, model_bazel, model_cmake = sys.argv[1:7]
# The target spec's path map, passed in by judge_parity.sh (this script runs as runner
# inside the container and cannot read the lab's spec). It is the BASELINE — the lab's own
# reference-side path identity, authored before either arm ran — and the agent's own entries are kept
# on top of it, never replaced: a skill-arm agent declares its path identity as part of its product.
SPEC_PM = json.loads(sys.argv[7]) if len(sys.argv) > 7 and sys.argv[7].strip() else {}
import os
d = json.load(open(cfg_p))
ig = d.setdefault("ignore", {})
notes = []
SYSTEM = ("/usr/", "/lib", "/opt/", "/etc/", "/nix/", "/bin/", "/sbin/")

# 1. the agent's reference build location(s), from evidence in its own config:
#    a. absolute dirs it maps to the SAME token as a bazel-out/ path (its generated
#       dir: /tmp/lensfun-cmake, /tmp/jansson-cmake/,
#       /home/runner/w/NNN/_a2b/build and build-tests);
#    b. the prefix before /_deps/ in FetchContent paths (/tmp/pono-cmake).
#    ⚠ An earlier heuristic took an absolute path's first two components; on one
#    run that was /home/runner, which rewrote nonsense paths.
def absolute_nonsystem(f):
    return f.startswith("/") and not f.startswith(SYSTEM) and not (f.rstrip("/") + "/").startswith(ws.rstrip("/") + "/")
entries = [e for k in ("include_map", "source_map") for e in ig.get(k, [])]
gen_tokens = {e.get("to") for e in entries if e.get("from", "").startswith("bazel-out/")}
roots = set()
for e in entries:
    f = e.get("from", "")
    if not absolute_nonsystem(f):
        continue
    if e.get("to") in gen_tokens:
        mapped_dir = f.rstrip("/")
        # A mapped dir that is a SUBDIRECTORY of the agent's build dir (a jansson run:
        # /tmp/jansson-cmake/include and .../private_include) has a same-named
        # counterpart inside the lab reference's build dir: its parent is the root.
        if os.path.isdir(os.path.join(ref_root, ref_build, os.path.basename(mapped_dir))):
            mapped_dir = os.path.dirname(mapped_dir)
        roots.add(mapped_dir)
    elif "/_deps/" in f:
        roots.add(f.split("/_deps/")[0])
# 1c. a RELATIVE build dir inside the workspace (a MySQL run: _cmake_build), mapped to the same token as
#     its bazel-out/ dir. Evidence required: that dir holds a CMakeCache.txt in the workspace.
rel_roots = set()
for e in entries:
    f = e.get("from", "")
    if f.startswith("/") or f.startswith("bazel-") or e.get("to") not in gen_tokens:
        continue
    first = f.split("/", 1)[0]
    if first and first != ref_build and os.path.isfile(os.path.join(ws, first, "CMakeCache.txt")):
        rel_roots.add(first)
for root in sorted(rel_roots):
    n = 0
    for e in ig.get("include_map", []) + ig.get("source_map", []):
        f = e.get("from", "")
        if f == root or f.startswith(root + "/"):
            e["from"] = ref_build + f[len(root):]; n += 1
    # the same path spelled inside flags (MySQL: "-include _cmake_build/plugin/x/.../mysqlxmessages_export.h")
    for k in ("flags", "link_flags"):
        for i, x in enumerate(ig.get(k, [])):
            y = re.sub(r"(^|[\s=])" + re.escape(root) + "/", lambda m: m.group(1) + ref_build + "/", x)
            if y != x:
                ig[k][i] = y; n += 1
    if n:
        notes.append(f"{n} entries: agent reference build dir {root}/ (relative, has CMakeCache.txt) -> {ref_build}")
for root in sorted(roots, key=len, reverse=True):
    n = 0
    for e in entries:
        f = e.get("from", "")
        if f.rstrip("/") == root or f.startswith(root + "/"):
            e["from"] = ref_build + f[len(root):]; n += 1
    if n:
        notes.append(f"{n} entries: agent reference build location {root} -> {ref_build}")

# 2. the workspace path, in any string
ws_r = ws.rstrip("/")
def sub(x):
    global nws
    if isinstance(x, str) and ws_r in x:
        nws += 1
        return x.replace(ws_r, ref_root.rstrip("/"))
    if isinstance(x, list):
        return [sub(v) for v in x]
    if isinstance(x, dict):
        return {k: sub(v) for k, v in x.items()}
    return x
nws = 0
d = {k: (sub(v) if not k.startswith("_") else v) for k, v in d.items()}
ig = d.setdefault("ignore", {})
if nws:
    notes.append(f"{nws} strings: workspace path {ws_r} -> {ref_root}")

# 3. generated dir with no mapping at all
bins = collections.Counter()
try:
    for t in json.load(open(model_bazel))["targets"].values():
        for a in t.get("actions", []):
            for x in a.get("arguments", []) + a.get("outputs", []):
                m = re.match(r"(bazel-out/[^/]+/bin)(/|$)", x)
                if m:
                    bins[m.group(1)] += 1
except (OSError, ValueError, KeyError):
    pass
BIN = bins.most_common(1)[0][0] if bins else None
im = ig.get("include_map", [])
covers = lambda p: any(e.get("from", "").rstrip("/") == p for e in im)
if BIN and not covers(ref_build) and not covers(BIN):
    im.append({"from": ref_build, "to": BIN, "_judge": "added: no entry maps the reference build dir or the Bazel bin dir"})
    ig["include_map"] = im
    notes.append(f"added include_map {ref_build} -> {BIN}")
    def tus(p, prefix):
        out = collections.defaultdict(set)
        try:
            for t in json.load(open(p))["targets"].values():
                for a in t.get("actions", []):
                    if a.get("mnemonic") != "CppCompile":
                        continue
                    args = a.get("arguments", [])
                    srcs = a.get("inputs") or [args[i + 1] for i, x in enumerate(args) if x == "-c" and i + 1 < len(args)]
                    for s in srcs:
                        if s.startswith(prefix + "/") and "/external/" not in s and "/_deps/" not in s \
                                and re.search(r"\.(c|cc|cpp|cxx)$", s):
                            out[s[len(prefix) + 1:].rsplit(".", 1)[0]].add(s)
        except (OSError, ValueError, KeyError):
            pass
        return out
    gc, gb = tus(model_cmake, ref_build), tus(model_bazel, BIN)
    sm = ig.setdefault("source_map", [])
    mapped = {e.get("from") for e in sm}
    added = 0
    for stem in sorted(set(gc) & set(gb)):
        if len(gc[stem]) == 1 and len(gb[stem]) == 1:
            c, b = next(iter(gc[stem])), next(iter(gb[stem]))
            if c not in mapped and b not in mapped:
                sm += [{"from": c, "to": f"@gendir/{stem}", "_judge": "added"}, {"from": b, "to": f"@gendir/{stem}", "_judge": "added"}]
                added += 1
    if added:
        notes.append(f"added source_map for {added} generated TU(s) under {ref_build}/ and {BIN}/")

# Merge the spec's baseline UNDER the agent's own entries: an agent `from` already present wins,
# because that is the claim the skill arm actually made and the judge is judging it.
if SPEC_PM:
    added = collections.Counter()
    for key in ("include_map", "source_map"):
        entries = SPEC_PM.get(key) or []
        if not entries:
            continue
        have = {e.get("from") for e in ig.setdefault(key, [])}
        for e in entries:
            if e.get("from") and e["from"] not in have:
                ig[key].append({**e, "_judge": "spec path_map baseline"})
                added[key] += 1
    for key in ("target_map", "dep_map"):
        entries = SPEC_PM.get(key) or {}
        if entries:
            base = d.setdefault(key, {})
            for k, v in entries.items():
                if k not in base:
                    base[k] = v
                    added[key] += 1
    notes.append("spec path_map baseline: " + (
        ", ".join(f"{k} +{v}" for k, v in sorted(added.items())) if added
        else "every entry already present in the agent's config"))

d["_judge_path_identity"] = notes or ["no rewrite needed"]
json.dump(d, open(cfg_p, "w"), indent=1)
print("path identity: " + "; ".join(d["_judge_path_identity"]), file=sys.stderr)
