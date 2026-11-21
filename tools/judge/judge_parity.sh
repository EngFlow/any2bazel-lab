#!/usr/bin/env bash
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

# The lab's own action-graph parity measurement (BASELINE §5–6): the same
# procedure for both arms, against the REFERENCE configuration.
#
#   tools/judge/judge_parity.sh runs/NNN --config own              # skill arm: its any2bazel.json
#   tools/judge/judge_parity.sh runs/NNN --config path-identity    # uses runs/NNN/judge/judge-config.json
#   tools/judge/judge_parity.sh runs/NNN --config extract          # models only, NO diff: the inputs
#                                                                  # author_path_identity.py reads
#       [--judge-sha SHA]    default: the run's skill_sha (must be installed: install_judge.sh)
# own: the agent's config is first normalized for PATH IDENTITY only
# (normalize_own_config.py: its reference build location and workspace path become
# the lab reference's; see there), recorded in config.own.json `_judge_path_identity`.
#
# Prerequisite: tools/judge/prepare_reference.sh runs/NNN ... (or --reuse).
#
# Produces runs/NNN/judge/:
#   model.cmake.json      from the reference build (extract_cmake.py)
#   aquery.json, model.bazel.json   from a fresh aquery of the workspace (default config)
#   config.<variant>.json, diff.<variant>.json
#     own:            diff.own.json (the agent's claim) AND diff.nosuppress.json
#                     (its config minus ignore.defines / ignore.link_flags; the config
#                     written to be comparable across arms is the `comparable` variant)
#     path-identity:  diff.path-identity.json. judge-config.json is written by
#                     verify_run.sh (author_path_identity.py): path, target-name, and
#                     third-party identity ONLY, never define/flag/link suppressions
#   summary.json          per variant: converged, errors, warnings; per error kind,
#                         the cmake-only / bazel-only values with counts. This is
#                         the classification worksheet for RESULTS `judge.categories`.
# Classifying each category (benign / structural / behavioral) is a judgment and
# stays with the outer agent; this tool only makes the categories legible.
set -uo pipefail
. "$(dirname "$0")/lib.sh"
load_run "${1:?usage: judge_parity.sh runs/NNN --config own|path-identity}"; shift
# The differ defaults to the run's own skill version. A study that judges every run with one pinned
# differ, for comparability, sets A2B_JUDGE_SHA (the environment or lab.local.conf); --judge-sha
# overrides both.
MODE=""; JSHA=$("$LAB/tools/lab_setting.sh" judge-sha "$SKILL_SHA") || die "no judge commit (message above)"
while [ $# -gt 0 ]; do case "$1" in
  --config) MODE="$2"; shift 2 ;;
  --judge-sha) JSHA=$(git -C "${ANY2BAZEL_SRC:-$HOME/projects/any2bazel}" rev-parse --verify "$2^{commit}"); shift 2 ;;
  *) die "unknown option $1" ;;
esac; done
case "$MODE" in own|path-identity|extract) ;; *) die "--config own|path-identity|extract is required" ;; esac
[ -r "$JUDGE_SRV/$JSHA/scripts/diff.py" ] || die "judge scripts $JSHA not installed: tools/judge/install_judge.sh $JSHA"
# Stage the pinned scripts into the run's private temp dir, as runner (the
# installed copy is owner-only). The agent has exited; its temp dir moves to holding.
tar -C "$JUDGE_SRV/$JSHA" -cf - scripts | "$AS" "$TMPD" -- bash -c 'rm -rf judge/scripts && mkdir -p judge && tar -x -C judge' \
  || die "could not stage judge scripts into $TMPD/judge"
S="$TMPD/judge/scripts"
REF=$(python3 -c "import json;print(json.load(open('$OUT/reference/reference.json'))['build_dir'])" 2>/dev/null) \
  || die "no prepared reference: tools/judge/prepare_reference.sh $D ..."
if [ "$MODE" = path-identity ]; then
  [ -f "$OUT/judge-config.json" ] || die "path-identity needs $D/judge/judge-config.json (verify_run.sh writes it, with author_path_identity.py; BASELINE.md section 5)"
  python3 - "$OUT/judge-config.json" <<'PYEOF' || die "judge-config.json must not suppress defines, flags, or link flags"
import json, sys
ig = json.load(open(sys.argv[1])).get("ignore", {})
bad = [k for k in ig if k not in ("include_map", "source_map")]
sys.exit(1 if bad else 0)
PYEOF
fi

# --- models and diffs, as runner, in the run's private temp dir ------------
# The authored config goes to the runner side as a FILE, never as an argument: blender's is 274 KB and one
# argv string is capped at 128 KiB (E2BIG; the same failure appeared elsewhere). It is
# staged in the run's temp dir, which only a finished run's judge touches.
CFG_IN=""
if [ "$MODE" = path-identity ]; then
  "$AS" "$TMPD" -- bash -c 'mkdir -p judge && cat > judge/config-in.json' < "$OUT/judge-config.json" || die "could not stage the judge config"
  CFG_IN=judge/config-in.json
fi
# The target spec's own path map is the BASELINE in BOTH arms. The no-skill arm gets
# it through author_path_identity.py; the skill arm gets it here, because normalize_own_config.py
# runs as runner inside the container and cannot read the lab's spec. Read it as the owner, refuse
# anything that is not path identity, and pass it in.
SPEC_PM=$(python3 "$LAB/tools/judge/spec_path_map.py" "$LAB/$D") || die "the spec's path_map is not path identity"
# The judge scope crosses into the runner side as an ARGUMENT: as_runner.sh starts from `env -i`.
"$AS" "$TMPD" -- bash -s -- "$S" "$WS" "$REF" "$MODE" "$CFG_IN" "$(cat "$LAB/tools/judge/normalize_own_config.py")" "$SPEC_PM" "${A2B_JUDGE_SCOPE:-//...}" <<'SH' || die "extraction or diff failed as runner (see above)"
set -e
S=$1 ws=$2 ref=$3 mode=$4 cfg_in=$5 normpy=$6 spec_pm=$7 SCOPE=${8:-//...}
o=judge/out; rm -rf "$o"; mkdir -p "$o"
# Resolve the reference to its REAL path: a --reuse'd reference is a symlink, and
# extract_cmake relativizes against the path it is given while the File API
# reports real paths. Unresolved, an early run's reconstruction judged 234 errors
# instead of 173, all of the extra in absolute include paths.
R=$(realpath judge/ref)
python3 "$S/extract_cmake.py" "$R/$ref" "$R" "$o/model.cmake.json" $([ -f "$R/$ref/trace.jsonl" ] && echo "$R/$ref/trace.jsonl") > "$o/extract_cmake.log" 2>&1
# own: the agent's config also says HOW to build (bazel_args, e.g. one run's
# --config=release); its claim was made with them, so the judge queries with them.
BARGS=()
if [ "$mode" = own ]; then
  c=$ws/any2bazel.json; [ -f "$c" ] || c=$ws/cmake2bazel.json
  [ -f "$c" ] && mapfile -t BARGS < <(python3 -c 'import json,sys; [print(a) for a in (json.load(open(sys.argv[1])).get("bazel_args") or [])]' "$c")
fi
# ⚠ bazel_args are FLAGS, and the judge splices them into its OWN aquery, so a value that is not a
# flag corrupts the query rather than the build. qgis's skill arm declared
#   "bazel_args": ["aquery", "mnemonic(\"CppCompile|CppLink|CppArchive\", //...)", "--output=jsonproto"]
# -- an entire command line -- and the judge ran `bazel aquery aquery mnemonic(...) ... mnemonic(...)`,
# which bazel rejected with "unexpected token 'mnemonic' after query expression 'aquery'". `set -e`
# then aborted before the DEFAULT-invocation model could be built, so the run produced `judge: {}`:
# no parity at all, non-fatally, on a migration that builds.
#
# Every legitimate value in 50 judged runs is a flag (`--config=release`,
# `--compilation_mode=opt --cxxopt=-std=c++17 --force_pic`) or none. So: keep the flags,
# DROP anything that is not one, and say so loudly in the file the judge keeps. Dropping beats dying
# -- the default invocation is what the comparable model uses anyway, so the measurement survives
# and the agent's malformed declaration is recorded instead of silently destroying the run.
# ⚠⚠ A flag's VALUE may be a separate entry, and it does not start with '-'. The first version of
# this guard classified entry-by-entry, so cmake's skill arm — `"bazel_args": ["-c", "opt"]`, which
# is perfectly well formed — lost `opt` and kept a dangling `-c`, and bazel parsed the judge's own
# query expression as the compilation mode: "Not a valid compilation mode: 'mnemonic(...)'".
# The guard turned a working declaration into a broken one; the same
# `judge: {}` it was written to prevent. So classify with the PREVIOUS entry in hand: a non-flag is
# that flag's value when the entry before it is a flag carrying no '=', and junk otherwise.
BAD=()
if [ ${#BARGS[@]} -gt 0 ]; then
  KEEP=(); prev=""
  for a in "${BARGS[@]}"; do
    case "$a" in
      -*) KEEP+=("$a") ;;
      *) case "$prev" in
           -*=*) BAD+=("$a") ;;             # --flag=value already carries its value
           -*)   KEEP+=("$a") ;;            # the separated value of the flag before it
           *)    BAD+=("$a") ;;             # a bare word after a bare word: not an argument list
         esac ;;
    esac
    prev=$a
  done
  if [ ${#BAD[@]} -gt 0 ]; then
    echo "WARNING: the agent's bazel_args contain ${#BAD[@]} entr(y|ies) that are neither flags nor a flag's value; dropping them. Dropped: ${BAD[*]}" >&2
    BARGS=(${KEEP[@]+"${KEEP[@]}"})
  fi
fi
{ echo "bazel_args: ${BARGS[*]:-none}"
  [ ${#BAD[@]} -eq 0 ] || echo "DROPPED (neither a flag nor a flag's value; would corrupt the judge's own aquery): ${BAD[*]}"
} > "$o/bazel_args.txt"
# ⚠ Belt and braces, for the same reason. No classifier can prove an arbitrary argument list is safe
# to splice into the judge's own aquery, and the failure is silent-ish: `set -e` kills the whole
# measurement for a migration that builds. So if the agent's args do not produce a usable query,
# FALL BACK to the default invocation and record that, rather than losing the run's parity entirely.
# A migration whose whole build fails is judged on
# the part that builds. verify_run.sh's `partial` step sets A2B_JUDGE_SCOPE (passed in as $8) to `//... except set(<the
# targets Bazel's own build events report failed>)`; their actions leave the model, so the reference's
# targets they would have built surface as target-absent and their sources as tu-absent. The scope is
# recorded beside the models, so no reader can take a partial model for a whole one. Default: //...
if [ "$SCOPE" = "//..." ]; then rm -f "$o/judge-scope.txt"; else printf '%s\n' "$SCOPE" > "$o/judge-scope.txt"; fi
run_aquery() {  # out-file err-file [args...]
  local out=$1 err=$2; shift 2
  ( cd "$ws" && bazel aquery "$@" 'mnemonic("CppCompile|CppLink|CppArchive", '"$SCOPE"')' --output=jsonproto ) > "$out" 2> "$err"
  [ -s "$out" ]
}
if ! run_aquery "$o/aquery.json" "$o/aquery.err" ${BARGS[@]+"${BARGS[@]}"}; then
  if [ ${#BARGS[@]} -gt 0 ]; then
    echo "WARNING: aquery with the agent's bazel_args (${BARGS[*]}) produced nothing; see aquery.err. Retrying at the default invocation." >&2
    echo "FELL BACK to the default invocation: aquery with '${BARGS[*]}' failed (see aquery.err)" >> "$o/bazel_args.txt"
    BARGS=()
    run_aquery "$o/aquery.json" "$o/aquery.err" || { echo "aquery failed at the default invocation too; see $o/aquery.err" >&2; exit 4; }
  else
    echo "aquery produced nothing at the default invocation; see $o/aquery.err" >&2; exit 4
  fi
fi
python3 "$S/extract_bazel.py" "$o/aquery.json" "$ws" "$o/model.bazel.json" > "$o/extract_bazel.log" 2>&1
# The COMPARABLE model is extracted at the DEFAULT invocation in BOTH arms. Only a skill-arm
# agent can declare bazel_args, so querying with them gives that arm a lever the no-skill arm does not
# have, on the comparable measure. The agent's args stay in the own/nosuppress models, which are its claim.
if [ -n "${BARGS[*]:-}" ]; then
  ( cd "$ws" && bazel aquery 'mnemonic("CppCompile|CppLink|CppArchive", '"$SCOPE"')' --output=jsonproto ) > "$o/aquery.default.json" 2> "$o/aquery.default.err"
  python3 "$S/extract_bazel.py" "$o/aquery.default.json" "$ws" "$o/model.bazel.default.json" > "$o/extract_bazel.default.log" 2>&1
else
  cp "$o/model.bazel.json" "$o/model.bazel.default.json"
fi
if [ "$mode" = extract ]; then
  :   # models only
elif [ "$mode" = own ]; then
  c=$ws/any2bazel.json; [ -f "$c" ] || c=$ws/cmake2bazel.json
  [ -f "$c" ] || { echo "no any2bazel.json/cmake2bazel.json in the workspace; use --config path-identity" >&2; exit 3; }
  cp "$c" "$o/config.own.json"
  python3 -c "$normpy" "$o/config.own.json" "$ws" "$R" "$ref" "$o/model.bazel.json" "$o/model.cmake.json" "$spec_pm"
  python3 -c '
import json, sys
d = json.load(open(sys.argv[1])); ig = d.get("ignore", {})
for k in ("defines", "link_flags"): ig.pop(k, None)
d["_judge"] = "the agent config minus ignore.defines and ignore.link_flags (BASELINE §5)"
json.dump(d, open(sys.argv[2], "w"), indent=1)' "$o/config.own.json" "$o/config.nosuppress.json"
  # The COMPARABLE config, path identity only, the same rules in both arms.
  # The pinned differ honors six suppression levers that "nosuppress" left in place (ignore.flags,
  # three prefix lists, exclude_targets, include_tests), while an authored no-skill config is refused
  # if it carries any of them; one run reads 116 with them and 148 without (tools/judge/README.md).
  python3 -c '
import json, sys
d = json.load(open(sys.argv[1])); ig = d.get("ignore", {})
keep = {k: v for k, v in ig.items() if k in ("include_map", "source_map")}
out = {k: v for k, v in d.items() if k in ("target_map", "dep_map", "bazel_args")}
out["ignore"] = keep
out["include_tests"] = False
out["_judge"] = ("comparable config: path identity only — include_map, "
                 "source_map, target_map, dep_map, bazel_args. Every other ignore.* key and "
                 "exclude_targets dropped; include_tests pinned false in both arms.")
json.dump(out, open(sys.argv[2], "w"), indent=1)' "$o/config.own.json" "$o/config.comparable.json"
  python3 "$S/diff.py" "$o/model.cmake.json" "$o/model.bazel.json" "$o/config.comparable.json" > "$o/diff.comparable.json" || true
  python3 "$S/diff.py" "$o/model.cmake.json" "$o/model.bazel.json" "$o/config.own.json" > "$o/diff.own.json" || true
  python3 "$S/diff.py" "$o/model.cmake.json" "$o/model.bazel.json" "$o/config.nosuppress.json" > "$o/diff.nosuppress.json" || true
else
  cp "$cfg_in" "$o/config.path-identity.json"
  python3 "$S/diff.py" "$o/model.cmake.json" "$o/model.bazel.json" "$o/config.path-identity.json" > "$o/diff.path-identity.json" || true
  # The same comparable config as the skill arm, from the same rules (here it is already path
  # identity; include_tests is pinned so the two arms cannot differ on it).
  python3 -c '
import json, sys
d = json.load(open(sys.argv[1])); ig = d.get("ignore", {})
keep = {k: v for k, v in ig.items() if k in ("include_map", "source_map")}
out = {k: v for k, v in d.items() if k in ("target_map", "dep_map", "bazel_args")}
out["ignore"] = keep
out["include_tests"] = False
out["_judge"] = "comparable config: path identity only"
json.dump(out, open(sys.argv[2], "w"), indent=1)' "$o/config.path-identity.json" "$o/config.comparable.json"
  python3 "$S/diff.py" "$o/model.cmake.json" "$o/model.bazel.json" "$o/config.comparable.json" > "$o/diff.comparable.json" || true
fi
SH

pull "$JDIR/out" "$OUT"
[ -n "${A2B_JUDGE_SCOPE:-}" ] || rm -f "$OUT/judge-scope.txt"   # a whole-build judge leaves no stale partial scope
if [ "$MODE" = extract ]; then echo "models: $D/judge/model.cmake.json, model.bazel.json (no diff run)"; exit 0; fi

# One skill branch's differ aligns
# executables by basename, so its agents omit target_map entries the pinned differ needs. Supply them
# in the COMPARABLE config only, then re-run the pinned differ on it. variant_diffs.sh reads the same file.
if [ "${A2B_BASENAME_ALIGN:-}" = 1 ] && [ -f "$OUT/config.comparable.json" ]; then
  python3 "$LAB/tools/judge/basename_align.py" "$OUT/config.comparable.json" "$OUT/model.cmake.json" "$OUT/model.bazel.json"
  python3 "$JUDGE_SRV/$JSHA/scripts/diff.py" "$OUT/model.cmake.json" "$OUT/model.bazel.json" "$OUT/config.comparable.json" \
    > "$OUT/diff.comparable.json" || true
fi

# --- summary (owner side, from the pulled diffs) ----------------------------
python3 - "$OUT" "$JSHA" "$MODE" <<'PYEOF'
import json, sys, glob, os, collections
out, jsha, mode = sys.argv[1:]
summary = {"judge_sha": jsha, "config_mode": mode, "variants": {}}
sp = os.path.join(out, "judge-scope.txt")
if os.path.exists(sp):
    summary["scope"] = open(sp).read().strip()   # judged on the part that builds, not //...
for p in sorted(glob.glob(os.path.join(out, "diff.*.json"))):
    v = os.path.basename(p)[5:-5]
    d = json.load(open(p))
    kinds = collections.Counter()
    vals = collections.defaultdict(lambda: {"cmake_only": collections.Counter(), "bazel_only": collections.Counter()})
    for x in d.get("discrepancies", []):
        if x.get("severity") != "error":
            continue
        kinds[x["kind"]] += 1
        for side in ("cmake_only", "bazel_only"):
            for val in x.get(side) or []:
                vals[x["kind"]][side][str(val)] += 1
    summary["variants"][v] = {
        "converged": d.get("converged"), "errors": d.get("errors"),
        "warnings": d.get("warnings"), "total": d.get("total"),
        "error_kinds": dict(kinds),
        "values": {k: {s: dict(c.most_common(12)) for s, c in sides.items()} for k, sides in vals.items()},
    }
json.dump(summary, open(os.path.join(out, "summary.json"), "w"), indent=1)
for v, s in summary["variants"].items():
    print(f"{v:14s} converged={s['converged']} errors={s['errors']} warnings={s['warnings']} kinds={s['error_kinds']}")
    for k, sides in s["values"].items():
        for side, c in sides.items():
            if c:
                print(f"    {k:16s} {side:10s} " + "; ".join(f"{val} x{n}" for val, n in list(c.items())[:6]))
PYEOF
echo "classify every category above into RESULTS judge.categories (benign / structural / behavioral)"
