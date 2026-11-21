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

# Build the pristine REFERENCE a judge compares against, as runner, with the
# CMake File API query and a configure trace (what extract_cmake.py needs), and
# the reference's own test results.
#
#   tools/judge/prepare_reference.sh runs/NNN [--setup CMD] [--build-dir NAME] \
#       [--configure-cmd CMD | -- <cmake configure args...>]
#   tools/judge/prepare_reference.sh runs/NNN --reuse runs/MMM     # the older form: share a pair's reference
#
#   --setup CMD          run in the fresh source tree first (e.g. dependency scripts)
#   --configure-cmd CMD  the project's own configure (e.g. ./configure.sh); the
#                        tool then re-runs cmake on the same build dir to capture
#                        the trace with the SAME cache. Otherwise pass cmake args.
#   --build-target T     also build target T after the default build (repeatable);
#                        for tests that are EXCLUDE_FROM_ALL (pono: `check`). Its
#                        exit code is recorded but not fatal, so a failing test
#                        target still leaves the ctest results to read.
#   --build-dir NAME     default "build". ⚠ It must be the name the agent's config
#                        maps (include_map "build" -> @gendir): a judge in
#                        "build-judge" reported 89 spurious errors (RUNBOOK §7).
#
# REFERENCE STORE. A reference depends only on upstream, commit, and
# configuration, so it is built ONCE and shared by every run of that target:
#   /home/runner/t/ref-<id>/ref/        the checkout and its build dir
#   ~/.local/share/a2b-refstore/<id>.json   owner-side record: config, exit
#                                       codes, ctest results, tree manifest hash
# <id> is an HMAC of the configuration under an owner-private salt, so the path
# can't be guessed, and /home/runner/t is not listable by the runner: an inner
# agent can't find a reference build. Because the runner could still write to
# it, every reuse re-hashes the tree (paths and sizes; ctest's Testing/
# excluded) and REFUSES on any change. Earlier references lived inside a run's
# temp dir and vanished with to_holding.sh; the store survives it.
#
# Every run gets: /home/runner/t/NNN/judge/ref -> the store's ref/ (the judge
# tools resolve it with realpath), and runs/NNN/judge/reference/{reference.json,
# CMakeCache.txt,ref.log,ctest.xml}.
#
# BASELINE §6: the judge uses the REFERENCE configuration for both arms.
set -uo pipefail
. "$(dirname "$0")/lib.sh"
load_run "${1:?usage: prepare_reference.sh runs/NNN ...}"; shift
SETUP=""; BUILD=build; BUILD_GIVEN=0; CONFCMD=""; REUSE=""; BTARGETS=(); CTEST_TIMEOUT=600; SPEC=""; TGT=""
while [ $# -gt 0 ]; do case "$1" in
  --spec) SPEC="$2"; shift 2 ;;
  --target) TGT="$2"; shift 2 ;;
  --setup) SETUP="$2"; shift 2 ;;
  --build-dir) BUILD="$2"; BUILD_GIVEN=1; shift 2 ;;
  --build-target) BTARGETS+=("$2"); shift 2 ;;
  --configure-cmd) CONFCMD="$2"; shift 2 ;;
  --reuse) REUSE="$2"; shift 2 ;;
  --ctest-timeout) CTEST_TIMEOUT="$2"; shift 2 ;;
  --) shift; break ;;
  *) die "unknown option $1" ;;
esac; done

# --- the reference's configuration comes from the TARGET SPEC ----------------------------------
# ⚠ learned the hard way: the lab's rule says "prepare_reference.sh
# from the spec", and there was no way to say that. Invoked by hand without lensfun's
# `-DINSTALL_PYTHON_MODULE=OFF -DBUILD_TESTS=ON`, the build failed — loudly, this time. It could as
# easily have SUCCEEDED with the wrong configuration, and the reference is the yardstick every parity
# number in the study is measured against. --spec/--target, or the run's own `study` record, supply the
# args, the setup, the configure command, the build dir, the extra build targets and the ctest timeout.
if [ -z "$SPEC" ] && [ $# -eq 0 ] && [ -z "$CONFCMD" ] && [ -z "$REUSE" ]; then
  SPEC=$(study_field "$LAB/$D" spec)
  TGT=${TGT:-$(study_field "$LAB/$D" target)}
  [ -n "$SPEC" ] && echo "reference: taking the configuration from $SPEC [$TGT]" >&2
fi
if [ -n "$SPEC" ]; then
  [ -n "$TGT" ] || die "--spec needs --target"
  [ -f "$SPEC" ] || SPEC="$LAB/$SPEC"     # a spec named by its full path, or relative to the records root
  eval "$(python3 - "$SPEC" "$TGT" <<'EOF_PY'
import json, shlex, sys
t = json.load(open(sys.argv[1]))["targets"].get(sys.argv[2])
if t is None:
    print(f'die "no target {sys.argv[2]} in the spec"'); raise SystemExit
r = t.get("reference") or {}
print("SPEC_ARGS=(" + " ".join(shlex.quote(a) for a in (r.get("cmake_args") or [])) + ")")
print("SPEC_SETUP=" + shlex.quote(r.get("setup") or ""))
print("SPEC_CONFCMD=" + shlex.quote(r.get("configure_cmd") or ""))
print("SPEC_BUILD=" + shlex.quote(r.get("build_dir") or "build"))
# A project whose build is driven by its own script (yugabyte-db's yb_build.sh sets the compiler wrappers
# and third-party paths its build needs): build_cmd replaces `cmake --build`, and trace: false skips the
# trace re-run, which would reconfigure with the IMAGE's cmake over a cache the project's own cmake wrote.
# The trace only feeds `configured_files`, which no lab measure reads.
print("SPEC_BUILDCMD=" + shlex.quote(r.get("build_cmd") or ""))
print("SPEC_TRACE=" + ("0" if r.get("trace") is False else "1"))
print("SPEC_BTARGETS=(" + " ".join(shlex.quote(x) for x in (r.get("build_targets") or [])) + ")")
print("SPEC_CTEST=" + shlex.quote(str(t.get("ctest_timeout_s") or 600)))
# ctest -j N, only where the PROJECT runs its suite in parallel (yugabyte-db: "ctest -j8" from the build
# root, build-support/common-test-env.sh; its Jenkins path runs ctest -j). Serial by default. Part of the
# store id when set, since parallelism can change which tests pass; unset leaves every id unchanged.
print("SPEC_CTEST_JOBS=" + shlex.quote(str(t.get("ctest_jobs") or "")))
sm = t.get("submodules")
print("SPEC_SUBPATHS=(" + " ".join(shlex.quote(x) for x in (sm if isinstance(sm, list) else [])) + ")")
EOF_PY
)"
  [ -n "$SETUP" ] || SETUP=$SPEC_SETUP
  [ -n "$CONFCMD" ] || CONFCMD=$SPEC_CONFCMD
  # An EXPLICIT --build-dir wins, even when it is "build": a skill arm's judge passes the name its agent's
  # config maps, and the spec is now always passed too (verify_run.sh).
  [ "$BUILD_GIVEN" = 1 ] || BUILD=$SPEC_BUILD
  [ ${#BTARGETS[@]} -gt 0 ] || BTARGETS=(${SPEC_BTARGETS[@]+"${SPEC_BTARGETS[@]}"})
  [ "$CTEST_TIMEOUT" = 600 ] && CTEST_TIMEOUT=$SPEC_CTEST
  [ $# -gt 0 ] || set -- ${SPEC_ARGS[@]+"${SPEC_ARGS[@]}"}
fi
# Named submodules (a LIST in the spec's `submodules`, blender's lib/linux_x64): initialised in the store
# by the same helper, with the same paths, as new_run.sh does for both arms, so the reference and the
# arms get the same tree without a hand-written `setup` having to match. Part of the store id. (A spec
# with `submodules: true` still carries its own setup line, as FreeCAD's does; its store id is unchanged.)
SUBPATHS=(${SPEC_SUBPATHS[@]+"${SPEC_SUBPATHS[@]}"})
BUILDCMD=${SPEC_BUILDCMD:-}; TRACE=${SPEC_TRACE:-1}; CTEST_JOBS=${SPEC_CTEST_JOBS:-}
[ -z "$CTEST_JOBS" ] || [[ "$CTEST_JOBS" =~ ^[1-9][0-9]?$ ]] || die "ctest_jobs must be a small positive integer, not '$CTEST_JOBS'"
[ "$TRACE" = 1 ] || [ -n "$CONFCMD" ] || die "trace: false needs a configure_cmd (without one, the traced cmake IS the configure)"
mkdir -p "$OUT/reference"

if [ -n "$REUSE" ]; then
  RD="${REUSE%/}"; RT=$(tj "$RD" tmpdir); [ -f "$LAB/$RD/judge/reference/reference.json" ] || die "$RD has no prepared reference"
  [ "$(tj "$RD" commit)" = "$COMMIT" ] || die "$RD is at a different commit; a shared reference must be the same commit"
  "$AS" "$TMPD" -- bash -c 'mkdir -p judge && ln -sfn "$1/judge/ref" judge/ref' _ "$RT"
  cp "$LAB/$RD/judge/reference/"* "$OUT/reference/"
  python3 - "$OUT/reference/reference.json" "$RD" <<'PYEOF'
import json, sys; p, rd = sys.argv[1:]; d = json.load(open(p)); d["reused_from"] = rd; json.dump(d, open(p, "w"), indent=2)
PYEOF
  echo "reference: reusing $RD's (same commit $COMMIT)"; exit 0
fi

# --- store identity ----------------------------------------------------------
REG="${A2B_REFSTORE_REGISTRY:-$HOME/.local/share/a2b-refstore}"
mkdir -p "$REG"; chmod 700 "$REG"
[ -s "$REG/.salt" ] || { head -c 32 /dev/urandom | od -An -tx1 | tr -d ' \n' > "$REG/.salt"; chmod 600 "$REG/.salt"; }
# A container run's reference builds in the run's TARGET image (before any agent change), and that
# image is part of the reference's identity. Host runs add nothing, so their ids are unchanged.
BASE_IMG=$("$LAB/tools/env/registry.sh" get-base "$(basename "$D" | cut -c1-3)" || true)
ID=$(printf '%s\n' "$UPSTREAM" "$COMMIT" "$BUILD" "$SETUP" "$CONFCMD" "${BTARGETS[*]:-}" "$@" ${BASE_IMG:+"image=$BASE_IMG"} ${SUBPATHS[@]+"submodules=${SUBPATHS[*]}"} ${BUILDCMD:+"build_cmd=$BUILDCMD"} $([ "$TRACE" = 1 ] || echo trace=0) ${CTEST_JOBS:+"ctest_jobs=$CTEST_JOBS"} \
     | openssl dgst -sha256 -hmac "$(cat "$REG/.salt")" -r | cut -c1-24)
STORE="$RUNNER_TMP/ref-$ID"; REC="$REG/$ID.json"
[ -z "$BASE_IMG" ] || "$LAB/tools/env/registry.sh" set-ref "$ID" "$BASE_IMG"

manifest(){  # tree manifest hash of the store's ref/, as runner
  # ⚠ NO mtime, and NOT .git (seen on gdal). The old form hashed "%P\t%s\t%T@" — path, size and
  # MODIFICATION TIME — and reported "REFERENCE STORE TAMPERED OR CHANGED" on a store whose every
  # tracked file was identical: git had *freshened* the mtime of a pack file it read during the run
  # (same pack name, so same contents; the .idx beside it never moved), and that alone changed the
  # hash. An integrity check that fires on a read is worse than none: it trains whoever sees it to
  # dismiss the message that matters.
  #
  # Path and size over the working tree, excluding .git, is immune to that churn. The stronger
  # guarantee comes from git itself and is checked separately in verify_store(): HEAD at the pinned
  # commit with a clean `git status`, which verifies CONTENT rather than metadata.
  "$AS" "$STORE" -- bash -c 'find ref -path "*/.git" -prune -o -path "*/Testing" -prune -o -printf "%P\t%s\n" | LC_ALL=C sort | sha256sum | cut -c1-64'
}

verify_store(){  # the content check the manifest cannot make: HEAD pinned, working tree clean
  local want=$1 head status
  head=$("$AS" "$STORE/ref" -- git rev-parse HEAD 2>/dev/null)
  [ "$head" = "$want" ] || { echo "  store HEAD $head != recorded $want" >&2; return 1; }
  status=$("$AS" "$STORE/ref" -- git status --porcelain 2>/dev/null | head -5)
  [ -z "$status" ] || { echo "  store working tree is dirty:" >&2; echo "$status" >&2; return 1; }
  return 0
}
link_run(){
  # The link lives in the run's temp dir, which is the agent's TMPDIR: only after the agent has exited.
  # (Preparing a reference BEFORE a run, as a pilot does to self-check the judge, once left a link
  # to a finished CMake build in a live agent's temp dir; it was removed before that run launched.)
  if [ -f "$D/run/finished_at" ]; then
    "$AS" "$TMPD" -- bash -c 'mkdir -p judge && ln -sfn "$1/ref" judge/ref' _ "$STORE"
  else
    echo "reference: run not finished, so no judge/ref link in its temp dir (verify_run.sh links it at judging time)"
  fi
  for f in ref.log CMakeCache.txt ctest.xml; do
    "$AS" "$STORE" -- cat "$f" > "$OUT/reference/$f" 2>/dev/null || rm -f "$OUT/reference/$f"
  done
  python3 - "$REC" "$OUT/reference/reference.json" <<'PYEOF'
import json, sys
rec = json.load(open(sys.argv[1]))
json.dump({k: rec.get(k) for k in ("commit", "build_dir", "setup", "configure_cmd", "build_cmd", "trace", "cmake_args", "build_targets",
                               "exit_codes", "ctest", "store_id", "manifest_sha256", "created", "environment")},
          open(sys.argv[2], "w"), indent=2)
PYEOF
}

if [ -f "$REC" ]; then
  "$AS" "$STORE" -- test -d ref || die "store record $REC exists but $STORE/ref is gone; remove the record to rebuild"
  want=$(python3 -c "import json;print(json.load(open('$REC'))['manifest_sha256'])")
  got=$(manifest)
  if [ "$got" != "$want" ]; then
    # Before declaring tampering, ask git whether the CONTENT changed. The manifest is metadata.
    if verify_store "$COMMIT"; then
      echo "reference: manifest differs but the checkout is intact (HEAD pinned, tree clean) — metadata churn, not tampering; re-recording" >&2
      python3 - "$REC" "$got" <<'REPY'
import json, sys
p, m = sys.argv[1:]
d = json.load(open(p)); d["manifest_sha256"] = m
d.setdefault("manifest_rerecorded", []).append("metadata-only change; HEAD and working tree verified")
json.dump(d, open(p, "w"), indent=1)
REPY
    else
      die "REFERENCE STORE TAMPERED OR CHANGED: $STORE manifest $got != recorded $want, AND git reports the checkout is not intact. Do not use it; investigate, then remove $REC and $STORE to rebuild."
    fi
  fi
  link_run
  echo "reference: from store ref-$ID (manifest verified), $(python3 -c "import json;c=json.load(open('$REC'))['ctest'];print(f\"ctest {c['passed']}/{c['total']}\" if c else 'no ctest')")"
  exit 0
fi

# --- build it into the store -------------------------------------------------
[ ! -e "$STORE" ] || die "$STORE exists without a record ($REC); a crashed build? Remove it as runner, then retry"
install -d -m 2770 "$STORE"
# The reference's own config/data dirs (as_runner.sh uses them when they exist): the reference's ctest
# writes settings (QGIS, FreeCAD, openttd did) that would otherwise land in the shared runner home and be
# read by the next run. Outside ref/, so the tamper manifest and the store id are unaffected.
"$AS" "$STORE" -- mkdir -p xdg/config xdg/data xdg/state xdg/cache || die "could not create $STORE/xdg"
RC=$("$AS" "$STORE" -- bash -s -- "$UPSTREAM" "$WS" "$COMMIT" "$BUILD" "$SETUP" "$CONFCMD" "${BTARGETS[*]:-}" "${CTEST_TIMEOUT:-600}" "$(cat "$LAB/tools/runner/init_submodules.sh")" "${SUBPATHS[*]:-}" "$BUILDCMD" "$TRACE" "$CTEST_JOBS" "$@" <<'SH'
up=$1 ws=$2 commit=$3 build=$4 setup=$5 confcmd=$6 btargets=$7 ctest_timeout=$8 subhelper=$9 subpaths=${10} buildcmd=${11} trace=${12} ctest_jobs=${13}; shift 13
exec 3>&1 1>ref.log 2>&1
top=$PWD   # the store: ctest's junit goes here by ABSOLUTE path (a nested build dir lost it)
# From the run workspace's own .git (no network), then pointed back at upstream.
git clone -q --no-checkout "$ws" ref && git -C ref checkout -q "$commit" && git -C ref remote set-url origin "$up" || { echo "clone=1" >&3; exit; }
echo "clone=0" >&3
cd ref
if [ -n "$subpaths" ]; then bash -c "$subhelper" _ $subpaths; echo "submodules=$?" >&3; fi
if [ -n "$setup" ]; then bash -c "$setup"; echo "setup=$?" >&3; fi
mkdir -p "$build/.cmake/api/v1/query" && touch "$build/.cmake/api/v1/query/codemodel-v2"
if [ -n "$confcmd" ] && [ "$trace" = 0 ]; then bash -c "$confcmd"; c=$?; echo "configure_cmd=$c" >&3; echo "configure=$c" >&3
elif [ -n "$confcmd" ]; then bash -c "$confcmd"; echo "configure_cmd=$?" >&3
  # The trace re-run reuses the cache the project's own configure just wrote, so any cmake args given
  # here are -D overrides ON TOP of it. They MUST be passed: without them an alternative reference
  # (judge_alt_reference.sh) silently rebuilt the DEFAULT configuration under another label,
  # because the store id includes the args but the build ignored them. Found by a review.
  cmake -S . -B "$build" "$@" --trace-expand --trace-format=json-v1 --trace-redirect="$build/trace.jsonl"; echo "configure=$?" >&3
else
  cmake -S . -B "$build" "$@" --trace-expand --trace-format=json-v1 --trace-redirect="$build/trace.jsonl"; echo "configure=$?" >&3
fi
if [ -n "$buildcmd" ]; then bash -c "$buildcmd"; else cmake --build "$build" -j"$(nproc)"; fi; echo "build=$?" >&3
for t in $btargets; do cmake --build "$build" -j"$(nproc)" --target "$t"; echo "target_$t=$?" >&3; done
if [ -f "$build/CTestTestfile.cmake" ]; then
  (cd "$build" && ctest ${ctest_jobs:+-j "$ctest_jobs"} --timeout "${ctest_timeout:-600}" --output-junit "$top/ctest.xml"); echo "ctest_ran=$?" >&3
fi
cp "$build/CMakeCache.txt" ../CMakeCache.txt 2>/dev/null
SH
)
ARC=$?
echo "$RC"
bad=$(echo "$RC" | grep -vE '=0$' | grep -vE '^(ctest_ran|target_[^=]+)=' || true)
missing=$(ref_steps_missing "$RC" "$SETUP" "$CONFCMD" "$ARC")
[ -z "${SUBPATHS[*]:-}" ] || printf '%s\n' "$RC" | grep -qE '^submodules=[0-9]+$' || missing="${missing:+$missing; }no result reported for: submodules"
[ -z "$missing" ] || bad="${bad:+$bad; }$missing"
if [ -n "$bad" ]; then
  "$AS" "$STORE" -- cat ref.log > "$OUT/reference/ref.log"
  die "reference build step failed: $bad (log: $D/judge/reference/ref.log; $STORE kept for inspection, no record written)"
fi
# ctest.xml goes to Python as a FILE: MySQL's is 2.4 MB, and one argv string is capped at 128 KiB
# (MAX_ARG_STRLEN), so passing its content as an argument silently lost the record.
CTEST_F=$(mktemp); trap 'rm -f "$CTEST_F"' EXIT
"$AS" "$STORE" -- cat ctest.xml > "$CTEST_F" 2>/dev/null || : > "$CTEST_F"
MAN=$(manifest)
A2B_BUILDCMD="$BUILDCMD" A2B_TRACE="$TRACE" A2B_BASE_IMG="$BASE_IMG" python3 - "$REC" "$ID" "$STORE" "$MAN" "$UPSTREAM" "$COMMIT" "$BUILD" "$SETUP" "$CONFCMD" "$RC" "$CTEST_F" "${BTARGETS[*]:-}" "$@" <<'PYEOF'
import json, sys, datetime, xml.etree.ElementTree as ET
p, sid, store, man, up, commit, build, setup, confcmd, rc, ctest_file, btargets, *args = sys.argv[1:]
ctest_xml = open(ctest_file, errors="replace").read()
codes = dict(l.split("=", 1) for l in rc.split() if "=" in l)
ctest = None
if ctest_xml.strip():
    tests = []
    for tc in ET.fromstring(ctest_xml).iter("testcase"):
        st = tc.get("status") or ("failed" if tc.find("failure") is not None else
                                  "skipped" if tc.find("skipped") is not None else "run")
        # ctest writes status="fail" (not "failed") for failures: MySQL's 15 failing tests were uncounted before.
        st = {"run": "passed", "fail": "failed", "failure": "failed", "error": "failed"}.get(st, st)
        tests.append({"name": tc.get("name"), "status": st})
    ctest = {"total": len(tests), "passed": sum(t["status"] == "passed" for t in tests),
             "failed": sum(t["status"] == "failed" for t in tests),
             "skipped": sum(t["status"] in ("skipped", "disabled", "notrun") for t in tests), "tests": tests}
json.dump({"store_id": sid, "store": store, "upstream": up, "commit": commit, "build_dir": build,
           "setup": setup or None, "configure_cmd": confcmd or None, "cmake_args": args, "build_targets": btargets.split(),
           "build_cmd": __import__("os").environ.get("A2B_BUILDCMD") or None, "trace": __import__("os").environ.get("A2B_TRACE") != "0",
           "exit_codes": {k: int(v) for k, v in codes.items()}, "ctest": ctest,
           "environment": ({"kind": "container", "image_id": __import__("os").environ["A2B_BASE_IMG"]} if __import__("os").environ.get("A2B_BASE_IMG") else {"kind": "host"}),
           "manifest_sha256": man,
           "created": datetime.datetime.now().astimezone().isoformat(timespec="seconds"),
           "options": "see CMakeCache.txt (BUILD_*, WITH_*, CMAKE_BUILD_TYPE)"}, open(p, "w"), indent=2)
PYEOF
link_run
echo "reference: built into store ref-$ID; $(python3 -c "import json;c=json.load(open('$REC'))['ctest'];print(f\"ctest {c['passed']}/{c['total']} passed\" if c else 'no ctest')")"
