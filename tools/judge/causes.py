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

"""Group a parity diff into CAUSES, and classify each one.

    python3 tools/judge/causes.py runs/NNN [--variant NAME] [--judge-dir SUB] [--out FILE] [--quiet]

**Why.** A judge error is one translation unit times one category, so a single build decision on a
4,700-TU project reads as thousands of errors, and the total tracks project size and scope as much as
migration quality. One MySQL run's 4,928 errors are
six decisions; another run's 10,045 are eight. The count is a within-run regression signal, not a
cross-arm score.

This groups the errors of one diff by the DECISION behind them and classifies each as
**benign** (no effect on the built artifact), **structural** (same code, arranged or spelled
differently) or **behavioral** (changes what the compiler or linker produces), following
the classes pre-registered for the lab's first study and extending them where a later pilot required.

Nothing is hidden: tokens matching no rule are reported as `unclassified`, which is where review
belongs. A rule never *suppresses* an error; it only names and classifies it.

Two classifications are evidence-dependent and are marked `check:`:
  - `-fPIE`/`-fPIC` differences: structural only if the built binaries are still PIE (`file`).
  - `<target>_EXPORTS` defines: benign only if no source reads the macro (grep).
This tool says which check is owed; `resolve_checks.py` performs them.

Output: a table on stdout and, with --out, the same as JSON.
"""
import argparse
import collections
import json
import os
import re
import sys

BENIGN, STRUCTURAL, BEHAVIORAL = "benign", "structural", "behavioral"
ORDER = {BEHAVIORAL: 0, STRUCTURAL: 1, BENIGN: 2, "unclassified": 3}

# How avoidable a cause is by the migration, recorded beside its count: a difference
# the agent could have avoided and one inherited from the toolchain mean different things.
#   "choice"    — follows from a decision the migration made (scope, linking, configure options)
#   "inherited" — comes from the Bazel toolchain's defaults or a dependency's declared linkopts
#   "mixed"     — either, depending on the case; the run's RESULTS says which
AVOIDABILITY = {
    "dynamic-exports": "choice",
    "codegen-flags": "choice", "build-type": "choice", "feature-defines": "choice",
    "configure-check-defines": "choice", "tu-absent": "choice", "target-absent": "choice",
    "tu-grouping": "choice", "target-grouping": "choice", "header-only": "choice",
    "tu-basename-only": "unknown", "target-basename-only": "unknown",
    "link-deps": "choice", "config-mechanism": "choice", "include-roots": "choice",
    "rpath": "choice",          # measured: Bazel emits it only when the binary links a .so
    "pthread": "inherited",     # measured: present on pono's links, absent on jansson's and MySQL's
    "fortify-default": "inherited", "fortify-level": "choice", "driver": "inherited",
    "std": "inherited", "warnings": "mixed", "link-line-compile-flags": "inherited",
    "link-hardening": "mixed", "section-flags": "mixed", "tls-model": "mixed", "pie": "mixed",
    "isa-flags": "mixed", "exports-defines": "inherited", "path-defines": "mixed",
    "forced-include": "mixed", "ndebug-link": "inherited", "unclassified": "unknown",
    # Gap-fill: families added later, for values no rule named
    "library-config": "choice", "library-compat": "choice", "source-acceptance": "inherited",
    "codegen-layout": "choice", "linkage-defines": "choice", "platform-defaults": "inherited",
}

# Token families. Each rule: id, title, class, pred(token, ctx), why. `ctx` carries the error's kind
# and BOTH sides' token sets, because the same token means different things in different places: the
# Bazel toolchain adding `_FORTIFY_SOURCE` where CMake has none is a default (benign), while the
# two sides disagreeing about the LEVEL changes the generated code. Compile-only flags repeated on a
# link line do nothing unless LTO is on.
# FIRST MATCH WINS per token; across an error's tokens the MOST SEVERE matching class wins, so an
# error is never classified more mildly than one of its values deserves. `driver` is a CATCH-ALL and
# must therefore stay near the end: while it sat above the linker rules it swallowed `-Wl,-z,relro`,
# `-Wl,--gc-sections` and `-Wl,-rpath` as benign (found by adversarial review).
FORTIFY = re.compile(r"^-?[DU]?_FORTIFY_SOURCE(=\d)?$")
LINK_RELEVANT = ("-flto", "-fopenmp", "-pthread", "-static", "-fsanitize", "-shared", "-rdynamic")
COMPILE_ONLY_ON_LINK = ("-W", "-pedantic", "-D", "-U", "-fexceptions", "-fno-exceptions", "-frtti",
                        "-fno-rtti", "-fvisibility", "-fstack-protector", "-fcf-protection",
                        "-fstack-clash-protection", "-std=", "-fno-builtin", "-ffat-lto-objects",
                        "-mno-omit-leaf-frame-pointer", "-fno-omit-frame-pointer", "-fomit-frame-pointer")


def _is_linker(t):
    """-Wl,… and -Xlinker are LINKER options, not warning or compile flags, despite the -W prefix."""
    return t.startswith(("-Wl,", "-Xlinker", "-Wa,", "-Wp,"))


def _lto_in_play(ctx):
    return any(t.startswith("-flto") for t in ctx["cmake"] | ctx["bazel"])


RULES = [
    # The operator's ruling. FIRST, so they win over the older, inconsistent spellings:
    # `-Wl,--export-dynamic` fell into the benign `driver` catch-all while `-rdynamic`, the same request to
    # the linker, was structural. "Being synonyms for each other, they should be treated the same, and since
    # they affect what the linker puts in its output's symbol table ... structural at least." An override
    # of `driver` for these spellings, so an amendment.
    ("dynamic-exports", "the executable's symbols exported to its dynamic symbol table", STRUCTURAL,
     lambda t, c: t in ("-rdynamic", "-export-dynamic", "--export-dynamic", "-Wl,--export-dynamic",
                        "-Wl,-export-dynamic", "-Wl,-E"),
     "changes what the linker puts in the dynamic symbol table; behavior differs only where a loaded plugin "
     "resolves symbols from the executable, which a runtime check, not this rule, has to show"),
    # Also: the two Qt module defines the blind classifiers split on, ruled with the evidence. They differ
    # only on three qgis LIBRARY units; no Qt header those units include reads them (only QtTest's and one
    # QtSql header do), and each unit preprocesses identically with and without them. The operator:
    # structural "unless the project's application or test behavior conditions on their presence".
    # And SIP_VERSION, the third value the blind classifiers split on. Its one effect on
    # compiled code is through qgis's qgis_sip.h, which redefines FINAL from `final` to `override` when it is
    # absent, so methods marked FINAL lose `final`; programs behave the same. The operator: structural.
    ("identity-strings", "version, compiler and revision strings compiled in as data", STRUCTURAL,
     lambda t, c: t.startswith("SIP_VERSION="),
     "a dependency's version passed as a define; in qgis it changes `final` to `override`, not behavior"),
    ("qt-module-defines", "Qt's per-module QT_<MODULE>_LIB defines", STRUCTURAL,
     lambda t, c: t in ("QT_WIDGETS_LIB", "QT_GUI_LIB"),
     "they record which Qt modules are linked; read only by QtTest's QTEST_MAIN and a QtSql delegate header, "
     "and inert in every unit where the two sides differ"),
    ("fortify-level", "hardening level differs (_FORTIFY_SOURCE)", BEHAVIORAL,
     lambda t, c: FORTIFY.match(t) is not None
                  and any(FORTIFY.match(x) for x in c["cmake"]) and any(FORTIFY.match(x) for x in c["bazel"])
                  and {x for x in c["cmake"] if FORTIFY.match(x)} != {x for x in c["bazel"] if FORTIFY.match(x)},
     "both sides harden, at different levels: the compiler emits different checks"),
    ("fortify-default", "the Bazel toolchain's _FORTIFY_SOURCE default", BENIGN,
     lambda t, c: FORTIFY.match(t) is not None,
     "one side's toolchain default where the other sets none"),
    ("link-line-compile-flags", "compile-only flags repeated on link lines", BENIGN,
     lambda t, c: c["kind"] == "link_flags_diff" and not _lto_in_play(c)
                  and not _is_linker(t) and t.startswith(COMPILE_ONLY_ON_LINK),
     "CMake repeats CXX_FLAGS when linking; with no LTO they have no effect"),
    ("codegen-flags", "optimization, hardening and ABI flags", BEHAVIORAL,
     lambda t, c: (t.startswith(("-flto", "-ffat-lto-objects", "-fcf-protection", "-fstack-clash-protection",
                                 "-fstack-protector", "-fno-builtin", "-fsanitize", "-fvisibility", "-fopenmp",
                                 "-fno-semantic-interposition", "-fno-strict-aliasing", "-march=", "-mtune=",
                                 "-fexceptions", "-fno-exceptions", "-frtti", "-fno-rtti", "-fno-lto",
                                 # gap-fill: floating-point contraction, sibling-call optimisation,
                                 # fat LTO objects, and char signedness where it is not the x86 default
                                 "-ffp-contract=", "-fno-optimize-sibling-calls", "-foptimize-sibling-calls",
                                 "-fno-fat-lto-objects", "-funsigned-char", "-ffast-math"))
                   or t in ("-mno-omit-leaf-frame-pointer", "-fno-omit-frame-pointer", "-fomit-frame-pointer")),
     "these change the instructions the compiler emits"),
    ("config-mechanism", "which configuration mechanism the build uses", STRUCTURAL,
     lambda t, c: re.match(r"^(HAVE_CONFIG_H|[A-Z0-9_]*(_USING_CMAKE|_USE_CMAKE|_FROM_CMAKE))(=.*)?$", t) is not None,
     "check: the two sides configure the project differently (a generated config header vs defines). "
     "Structural when the resulting configuration is the same (read the header's branches, record it), "
     "behavioral when it is not — one jansson run reached the same integer configuration"),
    ("build-type", "CMake build type (optimization and assertions)", BEHAVIORAL,
     lambda t, c: re.fullmatch(r"-O[0-3sgz]?", t) is not None
                  or t in ("NDEBUG", "-DNDEBUG", "_DEBUG", "DEBUG", "-UNDEBUG", "QT_NO_DEBUG")   # gap-fill: the last two
                  and c["kind"] != "link_flags_diff",
     "Release vs RelWithDebInfo vs Debug: different optimization and assertion state. Kept separate "
     "from codegen-flags because it is expected to be common and cause ids are counted"),
    ("configure-check-defines", "configure-check results (HAVE_*)", STRUCTURAL,
     lambda t, c: (re.match(r"^HAVE_[A-Z0-9_]+(=.*)?$", t) is not None and not t.startswith("HAVE_CONFIG_H"))
                  # gap-fill: the same probe results spelled another way (kwsys's KWSYS_*_HAS_*,
                  # SIZEOF_*, *_PRESENT, HAS_BUILTIN_*)
                  or re.match(r"^(KWSYS_\w*_HAS_\w+|SIZEOF_[A-Z0-9_]+|[A-Z0-9_]+_PRESENT|HAS_BUILTIN_[A-Z0-9_]+)(=.*)?$", t) is not None,
     "check: structural only when both sides' generated config headers carry the same value (the same "
     "configuration expressed two ways); BEHAVIORAL otherwise, since a differing HAVE_* compiles a "
     "different #ifdef branch"),
    ("feature-defines", "feature defines", BEHAVIORAL,
     lambda t, c: re.match(r"^(WITH|ENABLE|USE|DISABLE)_[A-Z0-9_]+(=.*)?$", t) is not None
                  # gap-fill: the same with a project prefix (YB_ENABLE_YSQL_DOCUMENTDB_EXT)
                  or (re.match(r"^[A-Z0-9]+_(ENABLE|DISABLE)_[A-Z0-9_]+(=.*)?$", t) is not None and "WARN" not in t),
     "a define that gates code paths"),
    ("header-only", "header-only vs compiled library defines", STRUCTURAL,
     lambda t, c: re.search(r"_HEADER_ONLY(=.*)?$", t) is not None,
     "the same library used header-only on one side and compiled on the other"),
    # --- Gap-fill. The lab's operator ruled the first five (one run's tokens); the rest are extensions
    # delegated as obvious.
    ("library-config", "a vendored library's configuration macro that changes what it compiles", BEHAVIORAL,
     lambda t, c: t in ("BOOST_MULTI_INDEX_DISABLE_SERIALIZATION",),
     "different code compiled into the artifact from a third-party library (ruled by the lab's operator)"),
    ("library-compat", "a library configuration macro selecting an implementation with the same semantics", STRUCTURAL,
     lambda t, c: t in ("BOOST_NO_CXX98_FUNCTION_BASE",),
     "selects which implementation compiles, same intended semantics (ruled by the lab's operator)"),
    ("source-acceptance", "flags that only narrow which source the compiler accepts", BENIGN,
     lambda t, c: t in ("-fno-extended-identifiers", "-fno-operator-names"),
     "no observable difference for source that compiles either way (ruled by the lab's operator, for the first)"),
    ("codegen-layout", "stack and frame layout flags", STRUCTURAL,
     lambda t, c: t.startswith("-fstack-reuse="),
     "affects stack layout, not semantics (ruled by the lab's operator)"),
    ("linkage-defines", "symbol-visibility and library-linkage decoration macros", STRUCTURAL,
     lambda t, c: re.match(r"^[A-Z0-9_]+(_DLL|_DLL_DECL|_DLL_DECLARE_FLAG|_DLL_DEFINE_FLAG|_IMPORT|_DYN_LINK|_NO_LIB"
                           r"|_SHARED_LIB|_STATIC_LIB|_SHARED|_STATIC|_NO_API_VISIBILITY_ATTRIBUTES)(=.*)?$", t) is not None,
     "how a library's symbols are declared and linked (dllimport/visibility, Boost autolink), not what "
     "code compiles; BITCOINKERNEL_STATIC ruled structural by the lab's operator, the family extends it"),
    ("include-roots", "include search roots differ", STRUCTURAL,
     lambda t, c: t.startswith(("-isystem", "-iquote", "-idirafter")) or re.match(r"^-I\S", t) is not None,
     "an include root carried as a FLAG (gdal's -isystem/usr/include/...), the same as the "
     "includes_diff kind: the headers are present, reached by a differently spelled root"),
    ("platform-defaults", "feature-test macros that are no-ops on this LP64 platform", BENIGN,
     lambda t, c: t in ("_FILE_OFFSET_BITS=64", "_LARGEFILE_SOURCE", "_LARGEFILE64_SOURCE"),
     "on x86-64 glibc off_t is already 64-bit and these only expose declarations, so code "
     "that compiles either way is identical (a stated default is not a difference)"),
    ("pie", "position-independent code flags", STRUCTURAL,
     lambda t, c: t in ("-fPIE", "-fpie", "-fPIC", "-fpic", "-pie", "-no-pie"),
     "check: structural only if the built executables are still PIE (`file`), else behavioral"),
    ("exports-defines", "CMake's automatic <target>_EXPORTS / *_STATIC_DEFINE defines", BENIGN,
     lambda t, c: re.search(r"(_EXPORTS|_STATIC_DEFINE)(=.*)?$", t) is not None or t == "PROTOBUF_USE_DLLS",
     "check: benign only if no source reads the macro (grep, recorded)"),
    ("std", "language standard flags", BENIGN, lambda t, c: t.startswith("-std="),
     "check: benign when the project's own -std comes later on the same command line (last wins)"),
    ("warnings", "warning flags", BENIGN,
     lambda t, c: not _is_linker(t) and (t.startswith(("-W", "-pedantic", "-fdiagnostics-color", "-fno-diagnostics-color"))
                                        or t in ("-w", "-Qunused-arguments", "-fcolor-diagnostics", "-fno-color-diagnostics")
                                        # gap-fill: a define whose only job is silencing deprecation warnings
                                        or re.match(r"^[A-Z0-9_]*DISABLE_DEPRECATE_WARNINGS(=.*)?$", t) is not None),
     "warnings change diagnostics, not generated code"),
    ("isa-flags", "instruction-set flags", STRUCTURAL,
     lambda t, c: re.match(r"^-m(sse[\d.]*|ssse3|avx\w*|fma|f16c|popcnt|aes|crc32|bmi\d?|cx16|lzcnt|movbe|pclmul)$", t) is not None,
     "check: benign when the target architecture already implies them (x86-64 implies SSE/SSE2), "
     "behavioral when they actually widen the instruction set"),
    ("pthread", "-pthread", STRUCTURAL,
     lambda t, c: t in ("-pthread", "-lpthread", "_REENTRANT"),   # gap-fill: -pthread defines _REENTRANT
     "check: glibc 2.34+ folds libpthread into libc, so a missing -pthread usually links the same "
     "program; confirm the binary runs (it also sets _REENTRANT at compile time)"),
    ("rpath", "runtime library search path (-rpath)", STRUCTURAL,
     lambda t, c: t.startswith("-rpath") or t.startswith("-Wl,-rpath"),
     "check: not in the pre-registered classes. The code is identical; the binary's DT_RUNPATH is not. The "
     "lab's first study recorded runs whose only link differences were rpath/-pthread as fully benign"),
    ("link-hardening", "linker hardening and symbol-binding options", STRUCTURAL,
     lambda t, c: t.startswith(("-Wl,-z,", "-Wl,--as-needed", "-Wl,-no-as-needed", "-Wl,--no-as-needed",
                                "-Wl,-Bsymbolic", "-Wl,--build-id")),
     "check: RELRO/BIND_NOW, as-needed and symbol binding change the produced binary (its DT_NEEDED "
     "set, relocation hardening and symbol interposition) without changing the compiled code. When "
     "they accompany a distribution's package-flag set, they belong to that decision"),
    ("section-flags", "function/data section flags", STRUCTURAL,
     lambda t, c: t in ("-fdata-sections", "-ffunction-sections", "-Wl,--gc-sections", "-Wl,--no-gc-sections"),
     "affects layout and dead-code stripping, not semantics"),
    ("tls-model", "TLS model", STRUCTURAL, lambda t, c: t.startswith("-ftls-model="),
     "thread-local access model; CMake removes it for some libraries"),
    ("forced-include", "forced includes (-include)", STRUCTURAL, lambda t, c: t.startswith("-include "),
     "the same generated header spelled with each build's root"),
    ("path-defines", "defines whose value is a path", BENIGN,
     lambda t, c: "=" in t and (re.search(r'="?[./]|_DIR="|SOURCE_DIR=|_PATH="', t) is not None
                                # gap-fill: escaped quotes (=\"/usr/...), and *DIR/*PATH/*BASE names
                                or re.search(r'=\\"[./]', t) is not None
                                or re.match(r'^[A-Z0-9_]*(DIR|PATH|BASE)=\\?"', t) is not None),
     "test-input and data locations differ by build root"),
    ("driver", "compiler-driver and linker invocation", BENIGN,
     lambda t, c: (t.startswith(("-Wl,", "-fuse-ld=", "-B/", "-Xlinker", "-pass-exit-codes", "-specs="))
                   or t.endswith(("/gcc", "/g++", "/clang", "/clang++")) or t == "-pipe"
                   # gap-fill: a VERSIONED compiler path (/usr/bin/gcc-14, .../bin/clang-21)
                   or re.search(r"/(gcc|g\+\+|clang|clang\+\+|cc|c\+\+)-\d+(\.\d+)*$", t) is not None),
     "how the toolchain is invoked, not what it compiles"),
    ("ndebug-link", "-DNDEBUG on link lines", BENIGN, lambda t, c: t == "-DNDEBUG",
     "no effect when linking without LTO"),
]

# The gap-fill's marginal batch, classified BLIND by three fresh agents and adopted by consensus (the
# operator: "I'm inclined to trust consensus here"). Generated data, one rule
# per family, exact tokens. Inserted after the ruled rules, before the catch-alls, where the inert hook for
# the outer agent's own recommendations (now superseded) used to load them.
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from causes_consensus import CONSENSUS  # noqa: E402
_at = next(i for i, r in enumerate(RULES) if r[0] == "pie")
RULES[_at:_at] = [(fid, title, cls, (lambda toks: lambda t, c: t in toks)(toks), why)
                  for fid, title, cls, toks, why in CONSENSUS]
for fid, *_ in CONSENSUS:
    AVOIDABILITY.setdefault(fid, "choice")

KIND_RULES = {  # kinds that are a cause on their own, refined below with the models
    "includes_diff": ("include-roots", "include search roots differ", STRUCTURAL,
                      "the dependency is present, reached by a differently spelled root"),
    "missing_dep": ("link-deps", "link dependencies differ", STRUCTURAL,
                    "the same code linked differently, or a target that was not migrated"),
}


def tus_of(target, full=False):
    """The sources a target compiles. `full=True` keeps whole paths; otherwise basenames.

    ⚠ Basenames alone cannot decide whether a source is compiled elsewhere: MySQL has 123 colliding
    basenames, and matching by basename coded 23 of one run's 475 missing sources as merely "grouped
    differently" because an unrelated file shared the name (router's parser.cc against abseil's). The
    callers below match by PATH SUFFIX and report a basename-only match as its own, ambiguous cause.
    """
    out = set()
    for a in target.get("actions", []):
        if a.get("mnemonic") != "CppCompile":
            continue
        args = a.get("arguments") or []
        for s in (a.get("inputs") or [args[i + 1] for i, x in enumerate(args) if x == "-c" and i + 1 < len(args)]):
            out.add(str(s) if full else os.path.basename(str(s)))
    return out


def suffix_match(path, paths_by_base):
    """Is `path` compiled on the other side? Exact if some candidate shares a path SUFFIX of at least
    two components (`router/src/x/parser.cc` vs `bazel-out/.../router/src/x/parser.cc`); ambiguous if
    only the basename matches."""
    base = os.path.basename(path)
    cands = paths_by_base.get(base) or set()
    if not cands:
        return "absent"
    want = path.split("/")
    for c in cands:
        got = c.split("/")
        n = 0
        while n < min(len(want), len(got)) and want[-1 - n] == got[-1 - n]:
            n += 1
        if n >= 2:
            return "present"
    return "ambiguous"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("run")
    ap.add_argument("--variant", default=None, help="own | nosuppress | path-identity | variant.own ...")
    ap.add_argument("--judge-dir", default="", help="subdirectory of judge/ (e.g. alt-agent-scope)")
    ap.add_argument("--out")
    ap.add_argument("--quiet", action="store_true")
    a = ap.parse_args()
    J = os.path.join(a.run.rstrip("/"), "judge", a.judge_dir)
    if a.variant is None:
        for v in ("variant.comparable", "comparable", "variant.nosuppress", "nosuppress",
                  "variant.path-identity", "path-identity", "own"):
            if os.path.exists(f"{J}/diff.{v}.json"):
                a.variant = v
                break
    p = f"{J}/diff.{a.variant}.json"
    if not os.path.exists(p):
        sys.exit(f"no diff at {p} (judge the run first)")
    diff = json.load(open(p))
    errs = [x for x in diff.get("discrepancies", []) if x.get("severity") == "error"]
    bazel_tus = set()
    bazel_paths = collections.defaultdict(set)
    # The comparable diff is computed against the DEFAULT-invocation model, so the classification
    # must read the same model — otherwise a source compiled only under the agent's bazel_args reads as
    # "present" for a diff that never saw it, and the cause flips class in the skill arm only.
    bmp = f"{J}/model.bazel.json"
    if "comparable" in (a.variant or "") and os.path.exists(f"{J}/model.bazel.default.json"):
        bmp = f"{J}/model.bazel.default.json"
    try:
        bm = json.load(open(bmp))["targets"]
        for t in bm.values():
            for p_ in tus_of(t, full=True):
                bazel_paths[os.path.basename(p_)].add(p_)
                bazel_tus.add(os.path.basename(p_))
    except (OSError, ValueError, KeyError):
        bm = {}
    try:
        cm = json.load(open(f"{J}/model.cmake.json"))["targets"]
    except (OSError, ValueError, KeyError):
        cm = {}

    causes = collections.OrderedDict()
    worst = collections.Counter()   # each error counted once, under its most severe cause
    with_unclassified = [0]         # errors carrying at least one value no rule names

    def add(cid, title, cls, why, err, token=None, side=None):
        c = causes.setdefault(cid, {"cause": cid, "title": title, "class": cls, "why": why,
                                    "avoidability": AVOIDABILITY.get(cid, "unknown"),
                                    "errors": 0, "tokens": collections.Counter(),
                                    "sides": collections.Counter(), "examples": []})
        c["errors"] += 1
        if token:
            c["tokens"][token] += 1
        if side:
            c["sides"][side] += 1
        where = err.get("tu") or err.get("target")
        if where and len(c["examples"]) < 3 and where not in c["examples"]:
            c["examples"].append(where)

    for e in errs:
        kind = e.get("kind")
        if kind in ("missing_tu", "missing_target"):
            # Is the code compiled somewhere on the other side under a different grouping?
            if kind == "missing_tu":
                m = suffix_match(str(e.get("tu", "")), bazel_paths)
                cid = {"present": ("tu-grouping", "sources compiled under a different name or grouping", STRUCTURAL,
                                   "the same source, by path, is compiled on the Bazel side in another target"),
                       "ambiguous": ("tu-basename-only", "a source matched only by file name — review", "unclassified",
                                     "a Bazel-compiled file shares this file's NAME but not its path: it may be "
                                     "the same source moved, or an unrelated file (MySQL has 123 colliding basenames)"),
                       "absent": ("tu-absent", "sources not compiled at all", BEHAVIORAL,
                                  "code in the reference build that the migration does not build")}[m]
            else:
                need = tus_of(cm.get(e.get("target"), {}), full=True)
                marks = {suffix_match(p_, bazel_paths) for p_ in need} if need else set()
                m = ("present" if marks == {"present"} else
                     "ambiguous" if marks and "absent" not in marks else "absent")
                cid = {"present": ("target-grouping", "targets merged or renamed, sources all present", STRUCTURAL,
                                   "every source of the reference target is compiled on the Bazel side, by path"),
                       "ambiguous": ("target-basename-only", "a target whose sources matched only by file name — review",
                                     "unclassified", "some sources matched only by name, not by path"),
                       "absent": ("target-absent", "targets not built", BEHAVIORAL,
                                  "an output of the reference build that the migration does not produce")}[m]
            add(cid[0], cid[1], cid[2], cid[3], e); worst[cid[2]] += 1
            continue
        ctx = {"kind": kind, "cmake": set(e.get("cmake_only") or []), "bazel": set(e.get("bazel_only") or [])}
        toks = [(t, "cmake") for t in ctx["cmake"]] + [(t, "bazel") for t in ctx["bazel"]]
        best = None
        matched = []
        for tok, side in sorted(toks):
            for idx, (rid, title, cls, pred, why) in enumerate(RULES):
                try:
                    ok = pred(tok, ctx)
                except Exception:
                    ok = False
                if ok:
                    matched.append((rid, title, cls, why, tok, side))
                    cand = (ORDER[cls], idx, rid, title, cls, why, tok)
                    if best is None or cand[:2] < best[:2]:
                        best = cand
                    break
        # Only flag/define kinds have token-shaped values; an includes_diff or missing_dep carries
        # PATHS, and its KIND_RULE classifies the error as a whole.
        unmatched = ([(t, sd) for t, sd in toks if not any(t == m[4] for m in matched)]
                     if kind in ("flags_diff", "defines_diff", "link_flags_diff") else [])
        if unmatched:
            # A value no rule names must never disappear behind a matched sibling in the same error.
            add("unclassified", "not matched by any rule — review", "unclassified",
                "no rule names these values; classify them by hand and add a rule", e,
                unmatched[0][0], unmatched[0][1])
            for extra, extra_side in unmatched[1:]:
                causes["unclassified"]["tokens"][extra] += 1
                causes["unclassified"]["sides"][extra_side] += 1
            with_unclassified[0] += 1
        if best:
            # Count each cause once per error, but keep EVERY token that matched it: the behavioral
            # token vocabulary is a reported measure, and deduping by rule id truncated it to the
            # alphabetically first token (found by adversarial review).
            seen_c = set()
            for rid, title, cls, why, tok, side in matched:
                if rid in seen_c:
                    causes[rid]["tokens"][tok] += 1
                    causes[rid]["sides"][side] += 1
                else:
                    seen_c.add(rid)
                    add(rid, title, cls, why, e, tok, side)
            worst[best[4]] += 1
        elif kind in KIND_RULES:
            rid, title, cls, why = KIND_RULES[kind]
            add(rid, title, cls, why, e); worst[cls] += 1
        else:
            if not unmatched:
                add("unclassified", "not matched by any rule — review", "unclassified",
                    "no rule names these values; classify them by hand and add a rule", e, kind)
            worst["unclassified"] += 1

    # --- The cap on toolchain additions (the output's `class_before_cap`) ---------------------
    # A cause whose tokens appear ONLY on the Bazel side is one built from flags the migration ADDED.
    # `diff.py` never raises an error for such a flag, so the cause has no error of its own to
    # stand on. It may still be BEHAVIORAL — the direction a build gets silently weakened is the one
    # where things are turned on (`-w` defeats a kept `-Werror` entirely) — but only when the
    # migration could have avoided it. When the cause is `inherited`, the addition is the toolchain's
    # and its class is capped at structural. Capped at structural and not benign deliberately: benign
    # means "no effect on the built artifact", and it would silently overturn the `-pthread` ruling.
    # Causes with tokens on the CMake side, or on both, are untouched.
    for c in causes.values():
        sides = set(c.get("sides") or {})
        c["sides"] = sorted(sides)
        if sides == {"bazel"} and c["class"] == BEHAVIORAL and c["avoidability"] == "inherited":
            c["class_before_cap"] = c["class"]
            c["class"] = STRUCTURAL
            c["why"] = (c["why"] + " — capped at structural: every token is one the "
                        "migration ADDED, and this cause's avoidability is `inherited`")

    rows = sorted(causes.values(), key=lambda c: (ORDER[c["class"]], -c["errors"]))
    total = len(errs)
    res = {"run": a.run, "judge_dir": a.judge_dir or ".", "variant": a.variant,
           "bazel_model": os.path.basename(bmp), "errors": total,
           "causes": [dict(c, tokens=dict(c["tokens"].most_common())) for c in rows],
           "by_class": {k: worst.get(k, 0) for k in ORDER},
           "errors_with_unclassified_values": with_unclassified[0],
           "_by_class_note": "each error counted once, under its most severe cause; a cause's own count is errors TOUCHING it, so cause counts may overlap",
           "_about": "one cause = one decision behind many errors; see tools/judge/causes.py"}
    if a.out:
        json.dump(res, open(a.out, "w"), indent=2)
    if not a.quiet:
        bc = " · ".join(f"{k} {worst.get(k, 0)}" for k in ORDER if worst.get(k))
        if with_unclassified[0]:
            bc += f" · {with_unclassified[0]} errors carry an unnamed value"
        print(f"{a.run} {a.judge_dir or ''} [{a.variant}]: {total} errors from {len(rows)} causes — {bc}")
        print(f"{'class':<13} {'touches':>8}  cause")
        for c in rows:
            print(f"{c['class']:<13} {c['errors']:>8}  {c['title']}")
            ex = ", ".join(list(c["tokens"])[:4]) or ", ".join(c["examples"][:2])
            if ex:
                print(f"{'':<13} {'':>8}    {ex[:100]}")
            if c["why"].startswith("check:"):
                print(f"{'':<13} {'':>8}    ⚠ {c['why']}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
