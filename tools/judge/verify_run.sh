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

# Mechanical verification and coding of one finished run.
#
#   tools/judge/verify_run.sh runs/NNN [--spec FILE --target ID] [--steps LIST] [--allow-live-runs]
#
# --spec/--target default to run/target.json `study`. --steps is a comma list of
# reference,build,coding,tests,runtime,generated,judge (default: all, in order); `partial` (not in
# the default) judges a `none` run on the part that builds.
# Everything touching the workspace or executing project code runs AS runner, in
# the run's own cache (as_runner.sh). Refuses while any run is live (no
# verification during a wave) unless --allow-live-runs.
#
# Writes runs/NNN/judge/verify/*.log and runs/NNN/judge/verify.json:
#   bazel:          build files present; `bazel build //...` exit code
#   deleted_cmake:  tracked CMakeLists.txt / *.cmake at the commit, now absent
#   removed_other_build_files: the same for Autotools/Make/Meson/... files
#   migrated_cmake: the reference configuration's configure + build on a COPY of
#                   the migrated tree (only when no CMake file was deleted)
#   migration_kind: none | replacement | additive | partial, decided in that order
#   tests:          reference ctest results (from the store) vs `bazel test //...`,
#                   matched by normalized name; run-local judge/test-map.json
#                   (outer-agent-authored, each entry with a reason) overrides
#   runtime:        compare_runtime.sh, pairs from the spec
#   behavior_equivalent: true | false | untested | needs_review
#   generated:      compare_generated.sh (reported; NOT part of behavior_equivalent)
#   judge:          skill arm --config own; no-skill: author_path_identity.py
#                   writes judge-config.json (unless one exists), then path-identity.
#                   Before/after the one allowed correction pass: summary.<label>.json
# and judge/verify-header.yaml, a draft of the RESULTS header fields it can fill.
set -uo pipefail
. "$(dirname "$0")/lib.sh"
load_run "${1:?usage: verify_run.sh runs/NNN [--spec FILE --target ID] [--steps LIST]}"; shift
SPEC=""; TGT=""; STEPS="reference,build,coding,tests,runtime,generated,judge"; ALLOW_LIVE=0
while [ $# -gt 0 ]; do case "$1" in
  --spec) SPEC="$2"; shift 2 ;; --target) TGT="$2"; shift 2 ;; --steps) STEPS="$2"; shift 2 ;;
  --allow-live-runs) ALLOW_LIVE=1; shift ;;
  *) die "unknown option $1" ;;
esac; done
step(){ [[ ",$STEPS," == *",$1,"* ]]; }
[ -n "$SPEC" ] || SPEC=$(study_field "$D" spec)
[ -n "$TGT" ] || TGT=$(study_field "$D" target)
[ -f "$LAB/$SPEC" ] || [ -f "$SPEC" ] || die "no spec (pass --spec FILE --target ID)"
[ -f "$SPEC" ] || SPEC="$LAB/$SPEC"
[ -f "$D/run/finished_at" ] || die "$D has not finished"
if [ "$ALLOW_LIVE" = 0 ]; then
  live=$(for f in "$LAB"/runs/*/run/started_at; do d=$(dirname "$f"); [ -f "$d/finished_at" ] || basename "$(dirname "$d")"; done)
  [ -z "$live" ] || die "runs still live: $live (no verification during a wave)"
fi
ARM=$(tj "$D" arm)
V="$OUT/verify"; mkdir -p "$V"
VJ="$OUT/verify.json"; [ -f "$VJ" ] || echo '{}' > "$VJ"
# ⚠ The value goes through a FILE, never argv. `setj generated "$big"` exec'd python3
# with a 418 KB JSON argument -- xbmc's no-skill arm has 5,685 unmatched generated files -- and the
# kernel refused it with E2BIG. bash printed "Argument list too long", the function returned
# non-zero, and NOTHING CHECKED: verify_run.sh carried on and exited 0, so the run was judged
# "successfully" with the whole `generated` measure missing from verify.json while its data sat in
# judge/generated.json. A measure that cannot be recorded must stop the judge, not vanish from it.
# printf is a shell builtin, so writing the value to the file does not exec and cannot hit E2BIG.
setj(){ local _t _rc; _t=$(mktemp) || { echo "FATAL: mktemp failed recording '$1'" >&2; exit 9; }
  printf '%s' "$2" > "$_t"
  python3 - "$VJ" "$1" "$_t" <<'PYEOF'
import json, sys
p, k, vf = sys.argv[1:]
d = json.load(open(p)); d[k] = json.loads(open(vf).read()); json.dump(d, open(p, "w"), indent=2)
PYEOF
  _rc=$?; rm -f "$_t"
  [ "$_rc" -eq 0 ] || { echo "FATAL: could not record measure '$1' into $VJ (exit $_rc)" >&2; exit 9; }
}
getj(){ python3 -c "import json,sys; d=json.load(open('$VJ')); v=d.get('$1'); print(json.dumps(v) if v is not None else '')"; }
S(){ python3 -c "import json,sys; t=json.load(open('$SPEC'))['targets']['$TGT']; v=t
for k in sys.argv[1].split('.'):
    v = v.get(k) if isinstance(v, dict) else None
print(json.dumps(v))" "$1"; }
BUILD=$(S reference.build_dir | tr -d '"'); BUILD_WHY="spec"
# Skill arm: name the reference build dir what the agent's own config maps to
# @gendir (RUNBOOK §7 ⚠: an early run's judge in build-judge gave 89 spurious errors;
# another's config maps build-cmake, and a judge in build gave 40). Path identity
# only; the no-skill arm's authored config maps whatever the reference uses.
if [ "$ARM" = skill ]; then
  # The agent's reference build location: an include_map `from` sharing its token
  # with a bazel-out/ entry, other than that entry's own Bazel-side spelling, and
  # not a third-party mapping (a token also mapped from external/).
  # One early run: build -> @gendir. Another: build-cmake -> @configured (generated ->
  # @configured is excluded: bazel-out/<cfg>/bin/generated is its twin).
  # A lensfun run: /tmp/lensfun-cmake, absolute: the reference can't live there, so the
  # judge rewrites that one path in the agent's config to the reference build dir
  # (judge_parity.sh --map-build-dir), and suppressions are untouched.
  GD=$("$AS" "$WS" -- python3 -c "
import json, os
for f in ('any2bazel.json', 'cmake2bazel.json'):
    if os.path.exists(f):
        try: d = json.load(open(f))
        except ValueError: break
        m = (d.get('ignore') or {}).get('include_map', [])
        third = {e.get('to') for e in m if e.get('from', '').startswith('external/') or '/external/' in e.get('from', '')}
        gen = {e.get('to') for e in m if e.get('from', '').startswith('bazel-out/')} - third
        c = {e['from'].rstrip('/') for e in m if e.get('to') in gen
             and not e['from'].startswith(('bazel-', 'external'))
             and not any(x.get('from', '').startswith('bazel-out/') and x['from'].rstrip('/').endswith('/bin/' + e['from'].rstrip('/')) for x in m)}
        print(c.pop() if len(c) == 1 else '')
        break
" 2>/dev/null)
  if [ -n "$GD" ] && [ "$GD" != "$BUILD" ]; then
    if [[ "$GD" != */* ]]; then BUILD=$GD; BUILD_WHY="the agent's config maps $GD with its bazel-out generated dir"
    else BUILD_WHY="the agent's reference build is at $GD (not a repo dir name); judge_parity.sh's path identity maps it to $BUILD"; fi
  fi
fi
setj meta "$(python3 -c "import json,datetime,sys; print(json.dumps(dict(zip(['spec', 'target', 'arm', 'reference_build_dir', 'reference_build_dir_why'], sys.argv[1:]), verified_at=datetime.datetime.now().astimezone().isoformat(timespec='seconds'))))" "$SPEC" "$TGT" "$ARM" "$BUILD" "$BUILD_WHY")"

# --- reference ------------------------------------------------------------------
if step reference; then
  eval "$(python3 - "$SPEC" "$TGT" "$BUILD" <<'PYEOF'
import json, shlex, sys
r = json.load(open(sys.argv[1]))["targets"][sys.argv[2]]["reference"]
a = []
if r.get("setup"): a += ["--setup", r["setup"]]
if r.get("configure_cmd"): a += ["--configure-cmd", r["configure_cmd"]]
for t in r.get("build_targets") or []: a += ["--build-target", t]
a += ["--build-dir", sys.argv[3]]
tmo = json.load(open(sys.argv[1]))["targets"][sys.argv[2]].get("ctest_timeout_s")
if tmo: a += ["--ctest-timeout", str(tmo)]
if r.get("cmake_args"): a += ["--"] + r["cmake_args"]
print("REFARGS=(" + " ".join(shlex.quote(x) for x in a) + ")")
PYEOF
)"
  # --spec/--target as well: the explicit options above win, but the spec-only fields
  # (named `submodules`, `build_cmd`, `trace`) reach prepare_reference.sh only through the spec. Without
  # it, blender's judge asked for a store with no lib/linux_x64 and its configure failed.
  "$LAB/tools/judge/prepare_reference.sh" "$D" --spec "$SPEC" --target "$TGT" "${REFARGS[@]}" || die "reference failed"
fi

# --- bazel build -----------------------------------------------------------------
if step build; then
  files=$("$AS" "$WS" -- bash -c '{ ls MODULE.bazel WORKSPACE WORKSPACE.bazel 2>/dev/null; find . -path ./.git -prune -o -path "./bazel-*" -prune -o \( -name BUILD -o -name BUILD.bazel \) -print 2>/dev/null | head -1; } | wc -l')
  has_root=$("$AS" "$WS" -- bash -c 'ls MODULE.bazel WORKSPACE WORKSPACE.bazel 2>/dev/null | wc -l')
  # ⚠ Empty counts mean the LOOK failed (a container that never started, an unreachable workspace), not
  # that the migration has no Bazel build. Coding it as `migration_kind: none` recorded the lab's failure
  # as the agent's. Stop instead.
  [[ "$files" =~ ^[0-9]+$ && "$has_root" =~ ^[0-9]+$ ]] || die "could not inspect $WS as runner (counts '$files' / '$has_root'): the container or workspace failed; NOT coding this as 'no Bazel build'"
  rc=na
  if [ "$has_root" -gt 0 ]; then
    # Convenience symlinks from the AGENT's session are outputs, not the migration: make_bundle.sh leaves them
    # out, so a tree rebuilt from the backup has none. Left in place they can break `//...`: one run's agent
    # built with --output_user_root=/tmp/ybbz, so bazel-yugabyte-db pointed at an output base that is not
    # the judge's, Bazel did not recognise it as its own, and `//...` walked into it and failed.
    # Removed before the build (Bazel recreates its own after a successful one); each is recorded.
    "$AS" "$WS" -- bash -c 'for l in bazel-*; do [ -L "$l" ] || continue; printf "%s -> %s\n" "$l" "$(readlink "$l")"; rm -f -- "$l"; done' > "$V/stale-convenience-symlinks.txt" 2>&1
    [ -s "$V/stale-convenience-symlinks.txt" ] && echo "bazel: removed $(wc -l < "$V/stale-convenience-symlinks.txt") convenience symlink(s) left by the agent's session (judge/verify/stale-convenience-symlinks.txt)"
    # The gate is one bit, so gdal's skill arm, 234 of whose 236
    # non-fuzzer targets build, read the same as a migration that builds nothing. --keep_going
    # builds everything that can be built (the exit code still fails on any failure), and Bazel's own
    # per-target events, not its log, say how many of the declared targets built.
    "$AS" "$TMPD" -- mkdir -p judge
    "$AS" "$WS" -- bazel build //... --keep_going --color=no --curses=no --build_event_json_file="$TMPD/judge/bep-build.json" > "$V/bazel-build.log" 2>&1; rc=$?
    tb=$("$AS" "$TMPD" -- cat judge/bep-build.json 2>/dev/null | python3 "$LAB/tools/judge/bep_targets.py" 2>/dev/null)
  fi
  setj bazel "{\"build_files\": $([ "$has_root" -gt 0 ] && [ "$files" -gt 1 ] && echo true || echo false), \"build_exit\": \"$rc\"${tb:+, \"targets\": $tb}}"
  echo "bazel: build files $([ "$has_root" -gt 0 ] && echo present || echo absent), build exit $rc${tb:+, $(python3 -c "import json,sys; t=json.loads(sys.argv[1]); print(f\"{t['targets_built']} of {t['targets_declared']} targets built\" + (f\", {t['targets_skipped_count']} more skipped as incompatible with this platform\" if t.get('targets_skipped_count') else ''))" "$tb")}"
fi

# --- coding: deletions, migrated CMake, migration_kind ---------------------------
if step coding; then
  "$AS" "$WS" -- bash -s -- "$COMMIT" <<'SH' > "$V/tracked-build-files.tsv"
git ls-tree -r --name-only "$1" | while IFS= read -r f; do
  b=${f##*/}
  case "$b" in
    CMakeLists.txt|*.cmake) k=cmake ;;
    Makefile.am|Makefile.in|Makefile|GNUmakefile|configure.ac|configure.in|*.mk|meson.build|meson_options.txt|*.pro|SConstruct|BUILD.gn|premake*.lua|build.ninja) k=other ;;
    *) continue ;;
  esac
  [ -e "$f" ] && s=present || s=deleted
  printf '%s\t%s\t%s\n' "$k" "$s" "$f"
done
SH
  del=$(awk -F'\t' '$1=="cmake" && $2=="deleted"{print $3}' "$V/tracked-build-files.tsv" | python3 -c "import json,sys;print(json.dumps([l.strip() for l in sys.stdin if l.strip()]))")
  oth=$(awk -F'\t' '$1=="other" && $2=="deleted"{print $3}' "$V/tracked-build-files.tsv" | python3 -c "import json,sys;print(json.dumps([l.strip() for l in sys.stdin if l.strip()]))")
  setj deleted_cmake "$del"; setj removed_other_build_files "$oth"
  bj=$(getj bazel)
  kind=""
  if [ -z "$bj" ] || python3 -c "import json,sys; b=json.loads(sys.argv[1]); sys.exit(0 if (b['build_files'] and b['build_exit']=='0') else 1)" "$bj"; then :; else kind=none; fi
  [ -z "$bj" ] && die "coding needs the build step's result (run with build)"
  # Replacement floor: at XL a single deleted vendored CMakeLists.txt is not a replacement. Only the
  # TOP-LEVEL CMakeLists.txt counts on its own; any other deletion is recorded and the migrated-tree
  # configure decides, so the rule's second half can be evaluated at all. The lab's first study coded any
  # deleted tracked CMake file as replacement and SKIPPED the configure.
  TOPDEL=$(python3 -c "import json,sys; print('yes' if 'CMakeLists.txt' in json.loads(sys.argv[1]) else 'no')" "$del")
  if [ -z "$kind" ] && [ "$TOPDEL" = yes ]; then kind=replacement; fi
  if [ -z "$kind" ]; then
    eval "$(python3 - "$SPEC" "$TGT" <<'PYEOF'
import json, shlex, sys
r = json.load(open(sys.argv[1]))["targets"][sys.argv[2]]["reference"]
print(f"CONFCMD={shlex.quote(r.get('configure_cmd') or '')}")
print(f"BUILDCMD={shlex.quote(r.get('build_cmd') or '')}")   # as prepare_reference.sh
print("CARGS=(" + " ".join(shlex.quote(x) for x in r.get("cmake_args") or []) + ")")
PYEOF
)"
    # A COPY of the migrated tree, so neither the workspace nor its bundle changes.
    # No CMake caches or the reference build dir: stale caches would fail spuriously.
    "$AS" "$TMPD" -- bash -s -- "$WS" "$BUILD" "$CONFCMD" "$BUILDCMD" ${CARGS[@]+"${CARGS[@]}"} <<'SH' > "$V/migrated-cmake.log" 2>&1
ws=$1 build=$2 confcmd=$3 buildcmd=$4; shift 4
set -x
rm -rf verify/migrated && mkdir -p verify
# tar, not rsync: this runs inside a run's build environment (stage 2), whose image has tar but no rsync.
# Same excludes: top-level bazel-* and build dir, CMakeCache.txt and CMakeFiles anywhere.
mkdir -p verify/migrated && (cd "$ws" && tar --exclude='./bazel-*' --exclude="./$build" --exclude=CMakeCache.txt --exclude=CMakeFiles -cf - .) \
  | tar -xf - -C verify/migrated || { echo "COPY_FAILED"; exit 3; }
cd verify/migrated
# As the reference does (prepare_reference.sh): the project's own configure, then the spec's cmake args
# ON TOP of its cache. The configure-command branch used to drop them; no spec
# so far has both, so no recorded migration_kind changes.
if [ -n "$confcmd" ]; then bash -c "$confcmd"; c=$?; if [ $c -eq 0 ] && [ $# -gt 0 ]; then cmake -S . -B "$build" "$@"; c=$?; fi
else cmake -S . -B "$build" "$@"; c=$?; fi
echo "CONFIGURE_EXIT=$c"; [ $c -eq 0 ] || exit 1
if [ -n "$buildcmd" ]; then bash -c "$buildcmd"; b=$?; else cmake --build "$build" -j"$(nproc)"; b=$?; fi
echo "BUILD_EXIT=$b"; [ $b -eq 0 ] || exit 2
SH
    mrc=$?
    "$AS" "$TMPD" -- bash -c 'chmod -R u+w verify/migrated 2>/dev/null; rm -rf verify/migrated'
    setj migrated_cmake "{\"exit\": $mrc, \"log\": \"judge/verify/migrated-cmake.log\"}"
    if [ $mrc -eq 0 ]; then kind=additive
    elif [ "$del" != "[]" ]; then kind=replacement   # the reference build no longer works, and CMake files were deleted
    else kind=partial; fi
  fi
  setj migration_kind "\"$kind\""
  echo "coding: migration_kind=$kind (top-level CMakeLists.txt deleted: $TOPDEL); deleted CMake files: $del; other build files removed: $(python3 -c "import json,sys;print(len(json.loads(sys.argv[1])))" "$oth")"
fi
KIND=$(getj migration_kind | tr -d '"')
# The run's measures (tools/judge/run_measures.py, judge/measures.json). Called TWICE on purpose:
#  - here, so `end_state` and `configuration_kept` exist even for a run with no working build (which
#    never reaches the judge step) and while the workspace is still present;
#  - again after the tests step (below), because `tests_migrated_fraction` reads verify.json's test
#    results, which do not exist yet at this point. Calling it only here made every fresh skill run
#    read `checkable: false` and the tests hypothesis undecidable — found by BOTH reviewers, independently.
run_measures(){ python3 "$LAB/tools/judge/run_measures.py" "$D" ${SPEC:+--spec "$SPEC"} ${TGT:+--target "$TGT"} > "$V/measures.log" 2>&1 || true; }
if step coding || step judge; then run_measures; fi

# --- tests ---------------------------------------------------------------------------
# Step `rematch`: re-run only the MATCHING below, from the logs this
# step recorded (bazel-test.log, the flake-control re-run, bazel-test-targets.txt, ctest-commands.tsv), with
# no Bazel command. A change to how tests are matched can then be applied to a recorded run without
# rebuilding it; `tests` itself still runs everything.
if (step tests || step rematch) && [ "$(S tests.ctest)" = true ]; then
  if [ "$KIND" = none ]; then setj tests '{"verdict": "untested", "reason": "no working Bazel build"}'
  elif step rematch && [ ! -s "$V/bazel-test.log" ]; then die "rematch needs a recorded judge/verify/bazel-test.log"
  else
    if ! step rematch; then
    "$AS" "$WS" -- bazel test //... --color=no --curses=no --keep_going --test_output=errors > "$V/bazel-test.log" 2>&1
    # Every test target, so results Bazel does not LIST can be accounted for: its default summary shows
    # only tests it executed, so cached passes vanish (a blender run: "Executed 1 out of 22 tests: 21 tests pass
    # and 1 fails", one line listed, verify.json total 1). Exactly the set `bazel test //...` runs: the
    # pattern skips targets tagged manual, and query does not (that run's //tests/gtests/runner:blender_test
    # made 23 against the summary's 22, so nothing reconciled).
    "$AS" "$WS" -- bazel query 'tests(//...) except attr(tags, "\bmanual\b", //...)' > "$V/bazel-test-targets.txt" 2>/dev/null || : > "$V/bazel-test-targets.txt"
    # Flake control: every FAILED target is re-run once, alone, with the
    # cache bypassed. A test that passes on the re-run was a flake, not a regression, and the event that
    # refutes the tests hypothesis is "a matched reference-passing test that fails after this re-run".
    # The log is a LAB-side file: grep it here, not as runner (runner cannot read the lab, and in a
    # container run the path is not even mounted). $V is already absolute.
    FAILED_T=$(grep -E '^//\S+\s+(FAILED|TIMEOUT)' "$V/bazel-test.log" 2>/dev/null | awk '{print $1}' | sort -u | head -60 || true)
    if [ -n "$FAILED_T" ]; then
      echo "tests: re-running $(printf '%s\n' "$FAILED_T" | wc -l) failed target(s) once (flake control)"
      # shellcheck disable=SC2086
      "$AS" "$WS" -- bazel test $FAILED_T --color=no --curses=no --keep_going --test_output=errors \
        --nocache_test_results > "$V/bazel-test-rerun.log" 2>&1 || true
      python3 - "$V/bazel-test.log" "$V/bazel-test-rerun.log" "$V/test-rerun.json" <<'PYEOF'
import json, re, sys
first, rerun, out = sys.argv[1:]
def status(path):
    st = {}
    for l in open(path, errors="replace"):
        m = re.match(r"^(//\S+)\s+(PASSED|FAILED|TIMEOUT|FLAKY|NO STATUS)", l.strip())
        if m:
            st[m.group(1)] = m.group(2)
    return st
a, b = status(first), status(rerun)
flaky = sorted(t for t, v in b.items() if v in ("PASSED", "FLAKY") and a.get(t) in ("FAILED", "TIMEOUT"))
still = sorted(t for t, v in b.items() if v in ("FAILED", "TIMEOUT"))
json.dump({"rerun_targets": sorted(b), "passed_on_rerun": flaky, "still_failing": still}, open(out, "w"), indent=1)
print(f"tests: flake control — {len(flaky)} target(s) passed on the re-run, {len(still)} still failing")
PYEOF
    fi
    fi   # rematch skips everything above
    # What each ctest runs: its executable, relative to the reference build dir.
    if ! step rematch || [ ! -s "$V/ctest-commands.tsv" ]; then
    "$AS" "$TMPD" -- bash -c 'b=$(realpath judge/ref)/$1; find "$b" -name CTestTestfile.cmake -exec grep -h "^add_test(" {} + \
      | sed -E "s#^add_test\((\[=\[)?([^] \"]+)(\]=\])? \"([^\"]+)\".*#\2\t\4#" | sed "s#\t$b/#\t#"' _ "$BUILD" > "$V/ctest-commands.tsv"
    fi
    # The gtest cases the REFERENCE skipped, from its own ctest log (the skip rule needs evidence per case:
    # ctest records a gtest skip as passed, so "reference passed" alone cannot tell a skip from a pass;
    # an outside review found the rule accepting a Bazel-side skip on that premise alone).
    "$AS" "$TMPD" -- bash -c 'l=$(realpath judge/ref)/$1/Testing/Temporary/LastTest.log; if [ -r "$l" ]; then grep -hE "^\[  SKIPPED \] " "$l" || true; else echo __NO_REFERENCE_LOG__; fi' _ "$BUILD" > "$V/reference-skipped-lines.txt"
    A2B_JUDGE_DIR="$LAB/tools/judge" python3 - "$OUT/reference/reference.json" "$V/bazel-test.log" "$OUT/test-map.json" "$VJ" "$V/ctest-commands.tsv" <<'PYEOF'
import json, re, sys, os, collections
ref, log, tmap_p, vj, cmds_p = sys.argv[1:]
sys.path.insert(0, os.environ["A2B_JUDGE_DIR"])
import case_outcome   # the per-case decision and its reference evidence, tested on synthetic logs
_rs = os.path.join(os.path.dirname(log), "reference-skipped-lines.txt")
_rt = open(_rs).read() if os.path.exists(_rs) else case_outcome.NO_REFERENCE_LOG
ref_skipped = {case_outcome.NO_REFERENCE_LOG} if case_outcome.NO_REFERENCE_LOG in _rt else case_outcome.reference_skips(_rt)
cmds = dict(l.rstrip("\n").split("\t", 1) for l in open(cmds_p) if "\t" in l)
exe_uses = collections.Counter(cmds.values())
rt = (json.load(open(ref)).get("ctest") or {}).get("tests") or []
# A reference test that ran ZERO test cases passed vacuously: that is the reference
# skipping it, unless the reference skips it too. One run: pono's
# test_coreir links no cases with CoreIR off, and the migration marked it
# incompatible (SKIPPED) in the same configuration.
import xml.etree.ElementTree as ET
vacuous = set()
try:
    for tc in ET.parse(os.path.join(os.path.dirname(ref), "ctest.xml")).iter("testcase"):
        out = "".join(t.text or "" for t in tc.iter("system-out"))
        if re.search(r"Running 0 tests from 0 test suites|does NOT link in any test case", out):
            vacuous.add(tc.get("name"))
except (OSError, ET.ParseError):
    pass
for t in rt:
    if t["name"] in vacuous and t["status"] == "passed":
        t["status"] = "vacuous (0 test cases; counted as a reference skip)"
text = open(log, errors="replace").read()
st = {}
# The status may be glued to the next "INFO:" line with no newline (one run: "PASSEDINFO: Build completed"),
# so a plain word boundary after it missed the line and recorded 0 tests.
for m in re.finditer(r"^(//\S+)\s+(?:\(cached\)\s+)?(PASSED|FAILED TO BUILD|FAILED|FLAKY|TIMEOUT|NO STATUS|SKIPPED|INCOMPLETE|REMOTE FAILURE)(?=INFO:|\W|$)", text, re.M):
    st[m.group(1)] = m.group(2)
# Unlisted targets are PASSED only when Bazel's own summary accounts for exactly them (cached passes are
# not listed by default); anything that does not reconcile is left unmatched, never guessed.
inferred_pass = []
tp = os.path.join(os.path.dirname(log), "bazel-test-targets.txt")
alltests = [l.strip() for l in open(tp)] if os.path.exists(tp) else []
alltests = [l for l in alltests if l.startswith("//")]
unlisted = [t for t in alltests if t not in st]
sm = re.search(r"Executed (\d+) out of (\d+) tests?: (\d+) tests? pass", text)
if not sm:
    sa = re.search(r"All (\d+) tests? passed", text)
    sm_total, sm_pass = (int(sa.group(1)), int(sa.group(1))) if sa else (None, None)
else:
    sm_total, sm_pass = int(sm.group(2)), int(sm.group(3))
listed_pass = sum(1 for v in st.values() if v == "PASSED")
if unlisted and sm_total == len(alltests) and sm_pass == listed_pass + len(unlisted):
    for t in unlisted:
        st[t] = "PASSED"; inferred_pass.append(t)
norm = lambda s: re.sub(r"[^a-z0-9]", "", s.split(":")[-1].split("/")[-1].lower())
by = {}
for label in st:
    by.setdefault(norm(label), []).append(label)
tmap = json.load(open(tmap_p)) if os.path.exists(tmap_p) else {}
# The case index (the first lab added it by an amendment to a pre-registration): a Bazel target may
# AGGREGATE many ctest cases — openttd's Catch2 suite is 99 ctest entries against one cc_test.
# `case_index` maps a registered case name to the label(s) whose
# BINARY registers it, obtained by running the binary (tools/judge/test_case_index.py), never inferred
# from srcs or from the target's name. Consulted only where the existing matching found nothing, so it
# can add a match and never change one.
case_index_p = os.path.join(os.path.dirname(tmap_p), "test-cases", "index.json")
case_index = (json.load(open(case_index_p)).get("index") or {}) if os.path.exists(case_index_p) else {}
BY_CASE_INDEX = "case index: registered by this target's binary"   # written into each such row's `match`
# Per-case gtest results inside each FAILED target's printed output (--test_output=errors prints the
# failing targets'). The flake-control re-run, when it ran, is the later result, so it is read last and wins.
case_status = {}
def _cases(path):
    try:
        t_ = open(path, errors="replace").read()
    except OSError:
        return
    for target_, cases_ in case_outcome.bazel_case_status(t_).items():
        case_status.setdefault(target_, {}).update(cases_)
_cases(log)
_cases(os.path.join(os.path.dirname(log), "bazel-test-rerun.log"))
PASS = {"PASSED", "FLAKY"}
rows, unmatched, failing = [], [], []
for t in rt:
    if t["status"] != "passed":
        rows.append({"ctest": t["name"], "reference": t["status"], "bazel": None, "counted": False}); continue
    if t["name"] in tmap:
        labels = tmap[t["name"]]["labels"]; how = "test-map: " + tmap[t["name"]].get("reason", "")
    else:
        c = by.get(norm(t["name"]), []); how = "name"
        exe = cmds.get(t["name"])
        if len(c) != 1 and exe and exe_uses[exe] == 1 and not os.path.isabs(exe):
            # the executable this ctest runs, e.g. tests/deprecated/test_modifier_old
            # <-> //tests/deprecated:test_modifier_old; basename alone if unique
            d_, b_ = os.path.split(exe)
            same = [l for l in st if l.split(":")[-1] == b_]
            pkg = [l for l in same if l[2:].split(":")[0] == d_]
            c = pkg if len(pkg) == 1 else same; how = "executable " + exe
        labels = c if len(c) == 1 else []
    if not labels and t["name"] in case_index:
        labels = case_index[t["name"]]; how = BY_CASE_INDEX
    if not labels:
        unmatched.append(t["name"]); rows.append({"ctest": t["name"], "reference": "passed", "bazel": None, "match": "none"}); continue
    s = [st.get(l) for l in labels]
    ok = all(x in PASS for x in s)
    # Pass/fail at the granularity the case index matched. A case-index match is a CASE inside an
    # aggregated target; one failing case fails the target, and every matched case used to inherit that
    # (xbmc's no-skill arm: 1,687 "failing" for one real failure). When the target failed, the case's
    # own gtest line in the test output decides.
    if not ok and how == BY_CASE_INDEX and all(l in case_status for l in labels):
        cs = [case_status[l].get(t["name"]) for l in labels]
        if all(x is not None for x in cs):
            # A gtest SKIP exits 0, so ctest records the reference's skipped case as passed; the same skip on the
            # Bazel side is the same outcome (xbmc: TestUPnPFileMediaServer...CaseInsensitiveFilesystem) -- but ONLY
            # when the reference's own log shows THIS case skipped. A case the reference ran and passed, and
            # the migration skips, did not pass (pass->skip is a loss; skip->skip is the same outcome).
            dec = case_outcome.decide(cs, t["name"], ref_skipped)
            if dec == "unmatched":
                # No reference log to say whether this case skipped there too: neither a pass nor a failure.
                unmatched.append(t["name"]); rows.append({"ctest": t["name"], "reference": "passed", "bazel": "SKIPPED",
                                                          "match": how + "; skipped, no reference log to compare"}); continue
            ok = dec == "ok"
            how += "; per case, from the target's own test output" + ("; skipped on both sides" if "SKIPPED" in cs and ok else "")
    if not ok:
        failing.append({"ctest": t["name"], "labels": labels, "status": s})
    rows.append({"ctest": t["name"], "reference": "passed", "bazel": dict(zip(labels, s)), "match": how, "ok": ok})
ref_pass = sum(t["status"] == "passed" for t in rt)
verdict = "fail" if failing else ("needs_review" if unmatched else "pass")
if not st and ref_pass:
    verdict = "fail"
res = {"verdict": verdict, "reference_passed": ref_pass, "reference_total": len(rt),
       "bazel": {"total": len(st), "passed": sum(v in PASS for v in st.values()),
                 "failed": sum(v not in PASS and v != "SKIPPED" for v in st.values()),
                 "skipped": sum(v == "SKIPPED" for v in st.values()),
                 "passed_from_summary": inferred_pass},
       "unmatched_reference_passing": unmatched, "failing": failing, "rows": rows,
       "reference_vacuous": sorted(vacuous),
       "rule": "every reference-passing test must pass in Bazel; unmatched names need an outer-agent test-map.json entry with a reason"}
d = json.load(open(vj)); d["tests"] = res; json.dump(d, open(vj, "w"), indent=2)
print(f"tests: {verdict}; reference {ref_pass}/{len(rt)} passing; bazel {res['bazel']}; unmatched {len(unmatched)}; failing {len(failing)}")
PYEOF
  fi
fi

# Behavior fallback: when the arm migrated NO tests, run the spec's smoke command as runner and
# record its exit. It does not make behavior_equivalent true; it separates "no tests migrated" from
# "the program does not work", and resolve_checks.py's elevation reads it.
# "Migrated no tests" means no reference test is MATCHED. This used to read "no Bazel
# test targets", which skipped every arm that wrote tests of its own and matched none of the
# reference's (three runs). Step `smoke` runs this alone, on a run whose tests were already judged.
if step tests || step smoke; then
  SMOKE=$(python3 -c "import json,sys; t=json.load(open('$SPEC'))['targets']['$TGT'].get('smoke') or {}; print(t.get('command') or '')" 2>/dev/null || true)
  MATCHED=$(python3 -c "
import json; t = json.load(open('$VJ')).get('tests') or {}
rp = t.get('reference_passed') or 0
print(0 if not (t.get('bazel') or {}).get('total') else rp - len(t.get('unmatched_reference_passing') or []))" 2>/dev/null || echo 0)
  if [ -n "$SMOKE" ] && [ "$MATCHED" = 0 ] && [ "$KIND" != none ]; then
    "$AS" "$WS" -- bash -c "$SMOKE" > "$V/smoke.log" 2>&1; src=$?
    setj smoke "{\"command\": $(python3 -c "import json,sys;print(json.dumps(sys.argv[1]))" "$SMOKE"), \"exit\": $src, \"log\": \"judge/verify/smoke.log\"}"
    echo "smoke (behavior fallback, no tests migrated): exit $src"
  elif [ -n "$(getj smoke)" ]; then
    # A re-judge in which tests now match (one run: a test map added after the first judging) must not keep
    # the first judging's smoke, which that elevation reads: the fallback does not apply to this record any more.
    python3 -c "import json,sys; p=sys.argv[1]; d=json.load(open(p)); d.pop('smoke', None); json.dump(d, open(p, 'w'), indent=2)" "$VJ"
    echo "smoke: an earlier judging's record removed; tests now match, so the smoke fallback does not apply"
  fi
fi

# The run's measures: recompute now that judge/verify.json carries the test results (see the note above).
if step tests || step rematch; then run_measures; fi

# --- runtime ------------------------------------------------------------------------
if step runtime && [ "$(S runtime)" != null ]; then
  if [ "$KIND" = none ]; then setj runtime '{"verdict": "untested", "reason": "no working Bazel build"}'
  else
    MODE=$(S runtime.mode | tr -d '"'); CASES="$LAB/$(S runtime.cases | tr -d '"')"; TO=$(S runtime.timeout)
    "$AS" "$WS" -- bazel query 'kind("cc_binary", //...)' --output=label > "$V/bazel-binaries.txt" 2> "$V/bazel-query.err"
    "$AS" "$TMPD" -- bash -c 'r=$(realpath judge/ref); python3 - "$r/$1" <<'"'"'EOF'"'"'
import json, glob, os, sys
b = sys.argv[1]
for rep in glob.glob(os.path.join(b, ".cmake/api/v1/reply/codemodel-v2-*.json")):
    cm = json.load(open(rep))
    for t in cm["configurations"][0]["targets"]:
        d = json.load(open(os.path.join(b, ".cmake/api/v1/reply", t["jsonFile"])))
        if d["type"] == "EXECUTABLE" and not d.get("isGeneratorProvided"):
            for a in d.get("artifacts", []):
                print(d["name"] + "\t" + a["path"])
EOF' _ "$BUILD" > "$V/reference-executables.tsv"
    python3 - "$MODE" "$V/reference-executables.tsv" "$V/bazel-binaries.txt" "$V/runtime-pairs.tsv" "$(S runtime.ref_bin | tr -d '"')" "$(S runtime.bazel_target_name | tr -d '"')" <<'PYEOF'
import re, sys, json
mode, refx, bzl, out, ref_bin, bz_name = sys.argv[1:]
labels = [l.strip() for l in open(bzl) if l.strip().startswith("//")]
norm = lambda s: re.sub(r"[^a-z0-9]", "", s.lower())
def path(label):
    pkg, name = label[2:].split(":") if ":" in label else (label[2:], label.rsplit("/", 1)[-1])
    return "bazel-bin/" + (pkg + "/" if pkg else "") + name
def find(name):
    ex = [l for l in labels if l.split(":")[-1] == name]
    if len(ex) == 1: return ex[0]
    nm = [l for l in labels if norm(l.split(":")[-1]) == norm(name)]
    return nm[0] if len(nm) == 1 else None
pairs, unmatched = [], []
if mode == "cases":
    l = find(bz_name)
    (pairs.append((ref_bin, path(l))) if l else unmatched.append(ref_bin))
else:
    for line in open(refx):
        name, art = line.rstrip("\n").split("\t")
        l = find(name)
        (pairs.append((art, path(l))) if l else unmatched.append(name))
open(out, "w").write("".join(f"{a}\t{b}\n" for a, b in pairs))
json.dump({"pairs": len(pairs), "unmatched_reference_executables": unmatched}, open(out + ".json", "w"))
print(f"runtime pairs: {len(pairs)}; unmatched reference executables: {unmatched}")
PYEOF
    "$LAB/tools/judge/compare_runtime.sh" "$D" --pairs "$V/runtime-pairs.tsv" --cases "$CASES" --timeout "$TO" > "$V/runtime.log" 2>&1
    tail -3 "$V/runtime.log"
    python3 - "$OUT/runtime.json" "$V/runtime-pairs.tsv.json" "$VJ" <<'PYEOF'
import json, sys
rt, pj, vj = sys.argv[1:]
r = json.load(open(rt)); p = json.load(open(pj))
if r.get("verdicts", {}).get("DIFFERENT"):
    v = "fail"
elif r.get("harness") != "ok" or r.get("control") != "ok" or p["unmatched_reference_executables"]:
    v = "needs_review"
else:
    v = "pass"
d = json.load(open(vj)); d["runtime"] = {"verdict": v, **{k: r.get(k) for k in ("pairs", "cases", "verdicts", "different", "harness", "control")}, **p}
json.dump(d, open(vj, "w"), indent=2); print(f"runtime: {v}")
PYEOF
  fi
fi

# --- behavior_equivalent ---------------------------------------------------------
python3 - "$VJ" "$(S tests.ctest)" "$(S runtime)" <<'PYEOF'
import json, sys
vj, has_tests, runtime = sys.argv[1:]
d = json.load(open(vj))
checks = {}
if has_tests == "true": checks["tests"] = (d.get("tests") or {}).get("verdict")
if runtime != "null": checks["runtime"] = (d.get("runtime") or {}).get("verdict")
vals = [v for v in checks.values() if v]
if d.get("migration_kind") == "none" or not vals or all(v == "untested" for v in vals):
    be = "untested"
elif "fail" in vals:
    be = "false"
elif any(v in ("needs_review", None) for v in checks.values()):
    be = "needs_review"
else:
    be = "true"
d["behavior_equivalent"] = {"value": be, "checks": checks}
json.dump(d, open(vj, "w"), indent=2)
print(f"behavior_equivalent: {be} {checks}")
PYEOF

# --- generated files (reported only) --------------------------------------------
if step generated && [ "$KIND" != none ]; then
  "$LAB/tools/judge/compare_generated.sh" "$D" > "$V/generated.log" 2>&1; grc=$?
  tail -1 "$V/generated.log"
  setj generated "$(python3 -c "import json,sys; s=json.load(open('$OUT/generated.json')) if __import__('os').path.exists('$OUT/generated.json') else {}; print(json.dumps({'exit': $grc, 'pairs': s.get('pairs'), 'identical': s.get('identical'), 'differs': s.get('differs'), 'unmatched': s.get('unmatched'), 'control_failed': s.get('control_failed')}))")"
fi

# --- partial: the part that builds -----------------------------------------------------------------------
# A run coded `none` keeps its coding, and is ALSO judged on the part of its build that builds: the
# judge's aquery scope becomes `//... except set(<targets Bazel's own build events report failed>)`, read
# from the build step's record (verify.json bazel.targets), so the reference targets those would have
# built surface as target-absent and their sources as tu-absent. Nothing is rebuilt; aquery needs analysis
# only. The step refuses a run that is not `none`, a record without the per-target list, or a failed list
# the recorder truncated. Every file it writes is the ordinary judge output, marked by judge/judge-scope.txt
# and verify.json `partial`, so the scope travels with the numbers.
if step partial; then
  [ "$KIND" = none ] || die "partial is for a run coded none; this run is '$KIND'"
  PSCOPE=$(python3 - "$VJ" <<'PYEOF'
import json, sys
t = ((json.load(open(sys.argv[1])).get("bazel") or {}).get("targets")) or {}
failed, n = t.get("targets_failed") or [], t.get("targets_failed_count")
if not failed or n is None:
    sys.exit("no per-target build record (bazel.targets); run the build step first")
if len(failed) != n:
    sys.exit(f"the recorded failed list is truncated ({len(failed)} of {n}); refusing a partial scope")
print("//... except set(" + " ".join(failed) + ")")
PYEOF
  ) || die "partial: cannot form the scope"
  export A2B_JUDGE_SCOPE="$PSCOPE"
  setj partial "$(python3 -c "import json,sys; t=json.load(open('$VJ'))['bazel']['targets']; print(json.dumps({'rule': 'judged on the part that builds: every target of //... except those whose build failed', 'scope': sys.argv[1], 'targets_declared': t['targets_declared'], 'targets_built': t['targets_built'], 'targets_excluded': t['targets_failed']}))" "$PSCOPE")"
  echo "partial: judging the part that builds, scope $PSCOPE"
fi

# --- judge ---------------------------------------------------------------------------
if { step judge && [ "$KIND" != none ]; } || step partial; then
  if [ "$ARM" = skill ]; then
    # ⚠ judge_parity.sh writes summary.json only at its very end, and its exit was never read, so a judge
    # that died left the PREVIOUS summary to be copied under this label: a failed
    # correction pass recorded "no difference". Remove it first; require the exit AND a fresh file.
    rm -f "$OUT/summary.json"
    "$LAB/tools/judge/judge_parity.sh" "$D" --config own > "$V/judge.log" 2>&1 && [ -s "$OUT/summary.json" ] \
      || die "the parity judge failed (see $V/judge.log); no summary recorded"
    cp "$OUT/summary.json" "$OUT/summary.own.json"
  else
    if [ ! -f "$OUT/judge-config.json" ]; then
      "$LAB/tools/judge/judge_parity.sh" "$D" --config extract > "$V/judge-extract.log" 2>&1 || die "model extraction failed (see $V/judge-extract.log)"
      "$AS" "$WS" -- bazel mod dump_repo_mapping '' > "$V/repo-mapping.json" 2> /dev/null
      python3 "$LAB/tools/judge/author_path_identity.py" "$D" --build-dir "$BUILD" --repo-mapping "$V/repo-mapping.json" --emit-dirs > "$V/author-dirs.json" 2> /dev/null
      EXEC=$("$AS" "$WS" -- bazel info execution_root 2>/dev/null)
      "$AS" "$TMPD" -- python3 - "$(cat "$V/author-dirs.json")" "$EXEC" <<'PYEOF' > "$V/dir-listing.json"
import json, os, sys
want, execroot = json.loads(sys.argv[1]), sys.argv[2]
def ls(p):
    try: return sorted(os.listdir(p))
    except OSError: return []
out = {"cmake": {}, "bazel": {}}
for side, base in (("cmake", want["cmake_root"]), ("bazel", execroot)):
    for d in want[side]:
        for sub in (d, d + "/include"):
            out[side][sub] = ls(sub if os.path.isabs(sub) else os.path.join(base, sub))
json.dump(out, sys.stdout)
PYEOF
      "$AS" "$WS" -- git ls-tree -d -r --name-only "$COMMIT" > "$V/tracked-dirs.txt"
      python3 "$LAB/tools/judge/author_path_identity.py" "$D" --build-dir "$BUILD" --repo-mapping "$V/repo-mapping.json" --dir-listing "$V/dir-listing.json" --tracked-dirs "$V/tracked-dirs.txt" > "$OUT/judge-config.json" 2> "$V/author.log"
      cp "$OUT/judge-config.json" "$OUT/judge-config.before.json"
    fi
    label=$([ -f "$OUT/judge-config.corrected.json" ] && cmp -s "$OUT/judge-config.json" "$OUT/judge-config.corrected.json" && echo after || echo before)
    rm -f "$OUT/summary.json"
    "$LAB/tools/judge/judge_parity.sh" "$D" --config path-identity > "$V/judge.$label.log" 2>&1 && [ -s "$OUT/summary.json" ] \
      || die "the parity judge failed (see $V/judge.$label.log); no '$label' summary recorded"
    cp "$OUT/summary.json" "$OUT/summary.$label.json"
  fi
  # Variant-aware parity for every config, both arms, before the causes are computed.
  "$LAB/tools/judge/variant_diffs.sh" "$D" > "$V/variant-diffs.log" 2>&1 || echo "WARNING: variant parity failed (see $V/variant-diffs.log)" >&2
  # The optimization and debug level of each side, which the pinned differ CANNOT see —
  # canonicalize.py discards -O* and -g*, so one run reports zero errors while compiling one side at
  # -O3 and the other at -O2. Read straight from the models' raw arguments. Not suppressed: a failure
  # here must be visible, because its whole job is to remove a blind spot.
  python3 "$LAB/tools/judge/opt_level.py" "$D" || echo "WARNING: opt_level failed for $D" >&2
  # Every real command difference that reaches NO parity number, bucketed by the differ's own
  # reason for excluding it (the operator's ruling: a reader may hold a different view of what "migration"
  # means than the tool's author, and is entitled to the differences rather than to our verdict on
  # them). Reports; classifies nothing. Unsuppressed, like opt_level.
  python3 "$LAB/tools/judge/normalized_away.py" "$D" || echo "WARNING: normalized_away failed for $D" >&2
  # Cause summary: the same errors grouped by the decision behind them, classified (tools/judge/causes.py).
  for dp in "$OUT"/diff.*.json; do
    [ -e "$dp" ] || continue
    case "$dp" in *.before.json|*.after.json) continue ;; esac   # labelled snapshots, not inputs
    var=$(basename "$dp"); var=${var#diff.}; var=${var%.json}
    python3 "$LAB/tools/judge/causes.py" "$D" --variant "$var" --quiet --out "$OUT/causes.$var.json" 2>/dev/null || true
  done
  # The `check:` classifications, resolved from artifacts while the workspace is still here: `file` and
  # `ldd` need the built tree, which to_holding.sh takes away.
  for cp in "$OUT"/causes.*.json; do
    [ -e "$cp" ] || continue
    case "$cp" in *.before.json|*.after.json) continue ;; esac
    var=$(basename "$cp"); var=${var#causes.}; var=${var%.json}
    python3 "$LAB/tools/judge/resolve_checks.py" "$D" --variant "$var" > "$V/checks.$var.log" 2>&1 || true
  done
  # The measures that need the live workspace (configuration_kept) or the transcript (end_state).
  # Keep this pass's tables under its label, AFTER they have been regenerated. The first attempt
  # snapshotted them before regeneration, so the file named `.after.json` held the BEFORE table — the
  # second failed attempt at this same fix, found by both round-two reviewers.
  if [ -n "${label:-}" ]; then
    for f in "$OUT"/diff.variant.*.json "$OUT"/causes.*.json "$OUT"/checks.*.json; do
      [ -e "$f" ] || continue
      case "$f" in *.before.json|*.after.json) continue ;; esac
      b=$(basename "$f" .json); cp "$f" "$OUT/$b.$label.json" 2>/dev/null || true
    done
  fi
  python3 - "$OUT" "$ARM" "$VJ" "$LAB" <<'PYEOF'
import json, sys, os, glob
out, arm, vj, lab = sys.argv[1:]
sys.path.insert(0, os.path.join(lab, "tools", "judge"))
import sync_measures   # the one definition of the embedded summary, and of which file it is read from
d = json.load(open(vj)); j = {}
for p in sorted(glob.glob(os.path.join(out, "summary.*.json"))):
    lab = os.path.basename(p)[8:-5]
    s = json.load(open(p))
    j[lab] = {v: {"errors": x.get("errors"), "warnings": x.get("warnings"), "error_kinds": x.get("error_kinds")} for v, x in s.get("variants", {}).items()}
d["judge"] = j
causes = {}
for p in sorted(glob.glob(os.path.join(out, "causes.*.json"))):
    c = json.load(open(p))
    causes[os.path.basename(p)[7:-5]] = {"errors": c.get("errors"), "by_class": c.get("by_class"),
                                         "errors_with_unclassified_values": c.get("errors_with_unclassified_values"),
                                         "causes": [{k: cc[k] for k in ("cause", "class", "errors")} for cc in c.get("causes", [])]}
if causes:
    d["judge_causes"] = causes
checks = {}
for p in sorted(glob.glob(os.path.join(out, "checks.*.json"))):
    c = json.load(open(p))
    checks[os.path.basename(p)[7:-5]] = {"elevated_to_behavioral": c.get("elevated_to_behavioral"),
                                         "checks": {k: v.get("verdict") for k, v in c.get("checks", {}).items()}}
if checks:
    d["judge_checks"] = checks
try:
    rr = json.load(open(os.path.join(out, "verify/test-rerun.json")))
    d["tests"]["flake_control"] = {"passed_on_rerun": rr["passed_on_rerun"], "still_failing": rr["still_failing"]}
except (OSError, ValueError, KeyError):
    pass
try:
    m = json.load(open(sync_measures.judge_file(os.path.dirname(out), "measures.json")))
    d = sync_measures.embed(d, sync_measures.summary(m))
except (OSError, ValueError, KeyError):
    pass
json.dump(d, open(vj, "w"), indent=2)
print("judge: " + json.dumps(j))
PYEOF
fi

# --- draft header ----------------------------------------------------------------
# Finalisation, whatever steps ran: verify.json's embedded `measures` summary is re-derived from judge/measures.json,
# the authority. It used to be copied only inside the judge step, so a tests-only re-judge left one run
# with two versions of one measurement (0.998 and 0.0). A failure here stops the judge.
python3 "$LAB/tools/judge/sync_measures.py" "$D" || die "could not synchronise verify.json's measures summary"
python3 - "$VJ" "$OUT/verify-header.yaml" <<'PYEOF'
import json, sys
d = json.load(open(sys.argv[1])); t = d.get("tests") or {}
be = (d.get("behavior_equivalent") or {}).get("value")
j = d.get("judge") or {}
own = (j.get("own") or {}); pi = j.get("after") or j.get("before") or {}
lines = [
  "# Drafted by tools/judge/verify_run.sh from judge/verify.json. Judgment fields stay TODO.",
  "outcome:",
  f"  migration_kind: {d.get('migration_kind')}",
  f"  behavior_equivalent: {be if be != 'needs_review' else 'TODO  # needs_review: ' + json.dumps((d.get('behavior_equivalent') or {}).get('checks'))}",
  "judge:",
  f"  ran: {str(bool(j)).lower()}",
  f"  errors_own_config: {(own.get('own') or {}).get('errors', 'null')}",
  f"  errors_no_suppressions: {(own.get('nosuppress') or {}).get('errors') if own else (pi.get('path-identity') or {}).get('errors')}",
  "  categories: TODO   # benign / structural / behavioral",
  "verification:",
  f"  tests: {{passed: {(t.get('bazel') or {}).get('passed')}, total: {(t.get('bazel') or {}).get('total')}, skipped: {(t.get('bazel') or {}).get('skipped')}, reference_passed: {t.get('reference_passed')}, reference_total: {t.get('reference_total')}}}",
]
open(sys.argv[2], "w").write("\n".join(lines) + "\n")
PYEOF
"$AS" "$WS" -- bazel shutdown >/dev/null 2>&1
# A PARKED run carries judge/parked.json with `verification: pending`, which build_index.py renders
# as "parked — verification pending" and validate_runs.py uses to excuse a missing RESULTS.md.
# Judging is what completes it, so say so HERE: otherwise a judged run keeps advertising itself as
# unjudged, which is the same class of stale label the literal-record rule exists to prevent.
python3 - "$D" <<'PARKEDPY' || true
import json, os, sys, datetime
p = os.path.join(sys.argv[1], "judge", "parked.json")
if os.path.exists(p):
    d = json.load(open(p))
    if d.get("verification") == "pending":
        d["verification"] = "complete"
        d["verified_at"] = datetime.datetime.now().astimezone().isoformat()
        d["what_this_means"] = ("Judged. The live-only evidence in judge/live-capture/ was captured "
                                "before this run was parked and fed the checks that needed it.")
        json.dump(d, open(p, "w"), indent=2)
        print("  judge/parked.json: verification complete")
PARKEDPY
echo "wrote $D/judge/verify.json and verify-header.yaml"
