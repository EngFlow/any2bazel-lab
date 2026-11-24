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

# Validate a target's build environment image BEFORE a run number exists.
#
#   tools/env/validate_target_image.sh --study DIR [options] <name> <url> <commit> [cmake args...]
#   (options come before <name>; everything after <commit> is passed to cmake)
#
# ⚠ WHY (pono). A study's prerequisite table said the image comes "from its validated probe", and pono's
# probe had validated neither the project's own setup scripts nor a full reference build. Three blockers came
# out one at a time — gettext-base, libmpfr-dev, libfl-dev — and the first two cost a RUN NUMBER each,
# because scaffold.sh allocates the number and then runs the prep. The last appeared only in the
# reference build, after the prep already ran clean.
#
# This clones the target into a scratch workspace and runs its submodule init (if it has any), a full
# configure, a full build and its ctest INSIDE the image, spending nothing that cannot be spent again.
# An image that has not been through this has not been validated, whatever the prerequisite table says.
#
# Exit 0 only if clone, submodules, configure and build succeed. ctest's result is REPORTED, not
# required: a target may legitimately have tests that cannot pass in a container (xbmc's
# TestNetwork.PingHost needs outbound ICMP; CMake's own suite checks .deb packaging), and only
# reference-PASSING tests are counted anyway. Read the count and record it in the spec.
#
# The inner script is a single-quoted heredoc with its arguments passed positionally, deliberately:
# an earlier version interpolated them into a double-quoted `bash -c` string and grew a quoting bug
# that made it exit 2 after printing success.
set -uo pipefail
case "${1:-}" in -h|--help) sed -n '16,/^SUBS=/p' "$0" | grep '^#'; exit 0 ;; esac
. "$(dirname "$0")/../lab_env.sh" || exit 1   # to the records root, wherever this was started (tools/lab_env.sh)
# Options: the validator must be able to run what the target's
# REFERENCE will run, or "IMAGE VALIDATED" describes a different build. All commands run in the clone.
#   --submodules | --submodule PATH...   as the spec's `submodules` (true, or a list of paths; the list
#                                        may name `update = none` submodules: tools/runner/init_submodules.sh)
#   --setup CMD          the spec's reference.setup, run in the clone before configuring
#   --configure-cmd CMD  the project's own configure (default: cmake -S . -B ../build <cmake args>)
#   --build-cmd CMD      the project's own build (default: cmake --build ../build -j8)
#   --ctest-dir DIR      where ctest runs, relative to the scratch dir (default: build)
#   --keep               leave the scratch workspace (/home/runner/t/imgcheck-<name>) in place afterwards;
#                        it is removed by default, because it holds a finished build of the target
#   --study DIR          the study whose envs/<name>/image.json names the image, as given to
#                        build_target_image.sh (or set A2B_STUDY); required, there is no default study
SUBS=(); SETUP=""; CONF=""; BUILDC=""; CTD=build; STUDY=${A2B_STUDY:-}; KEEP=0
while [ $# -gt 0 ]; do case "$1" in
  --study) STUDY=${2%/}; shift 2 ;;
  --submodules) SUBS=(all); shift ;;
  --submodule) SUBS+=("$2"); shift 2 ;;
  --setup) SETUP=$2; shift 2 ;;
  --configure-cmd) CONF=$2; shift 2 ;;
  --build-cmd) BUILDC=$2; shift 2 ;;
  --ctest-dir) CTD=$2; shift 2 ;;
  --keep) KEEP=1; shift ;;
  --) shift; break ;;
  -*) echo "unknown option $1" >&2; exit 2 ;;
  *) break ;;
esac; done
USAGE="usage: validate_target_image.sh --study DIR [options] <name> <url> <commit> [cmake args...]"
NAME=${1:?$USAGE}; URL=${2:?$USAGE}; COMMIT=${3:?$USAGE}
shift 3
[ -n "$STUDY" ] && [ -d "$STUDY" ] || { echo "$USAGE" >&2; echo "  name the study directory the image was built for: --study studies/<study> (or A2B_STUDY)" >&2; exit 2; }
IMG=$(python3 -c "import json,sys;print(json.load(open(sys.argv[1]))['image_id'])" "$STUDY/envs/$NAME/image.json") \
  || { echo "no image for $NAME in $STUDY — build it first (tools/env/build_target_image.sh --study $STUDY --from-probe --name $NAME)" >&2; exit 2; }

W=/home/runner/t/imgcheck-$NAME
# The scratch dir is made by the owner, group runner and group-writable, as a run's directories are.
# A directory the owner can enter is also what lets a HOST-side command silently `cd` into this
# workspace and appear to work: see the containment guard below.
install -d -m 2770 "$W" 2>/dev/null || true
[ -d "$W" ] || { echo "could not create $W" >&2; exit 1; }

HELPER=$(cat tools/runner/init_submodules.sh)
tools/runner/as_runner.sh "$W" -- a2b-run-env "$IMG" -- bash -s -- "$W" "$URL" "$COMMIT" "$HELPER" "$SETUP" "$CONF" "$BUILDC" "$CTD" "${#SUBS[@]}" ${SUBS[@]+"${SUBS[@]}"} "$@" <<'INNER'
set -uo pipefail
W=$1; URL=$2; COMMIT=$3; HELPER=$4; SETUP=$5; CONF=$6; BUILDC=$7; CTD=$8; NS=$9; shift 9
SUBS=("${@:1:$NS}"); shift "$NS"
cd "$W" || exit 1
# CONTAINMENT GUARD. Everything below must run INSIDE the image. It once did not: the
# script was passed as an interpolated `bash -c "…"` and a comment containing a double quote closed
# the string early, so the container ran only the clone and the HOST ran configure, build and ctest
# as uid 1000 — printing "IMAGE VALIDATED" for a host build. The heredoc form cannot split that way,
# and this line proves the claim rather than asserting it: uid 0 here is the container's root, and a
# host shell reaching this point would be uid 1000.
me=$(id -u)
[ "$me" = 0 ] || { echo "CONTAINMENT FAILURE: this script is running as uid $me, not the container's root."; exit 3; }
echo "container uid: $me"
rm -rf src build xdg
# The scratch dir is no run's, so as_runner.sh sets no per-run XDG dirs: give the target's own tests
# (blender's write ~/.cache/thumbnails) this workspace's, not the shared runner home.
mkdir -p xdg/config xdg/data xdg/state xdg/cache
export XDG_CONFIG_HOME=$W/xdg/config XDG_DATA_HOME=$W/xdg/data XDG_STATE_HOME=$W/xdg/state XDG_CACHE_HOME=$W/xdg/cache

echo "=== clone"
git clone -q "$URL" src || { echo "clone FAILED"; exit 1; }
cd src || exit 1
git checkout -q "$COMMIT" || { echo "checkout FAILED ($COMMIT)"; exit 1; }
if [ ${#SUBS[@]} -gt 0 ]; then
    echo "=== submodules (${SUBS[*]})"
    bash -c "$HELPER" _ "${SUBS[@]}" > /tmp/sub.log 2>&1 && tail -1 /tmp/sub.log || { echo "submodules FAILED"; tail -8 /tmp/sub.log; exit 1; }
elif [ -f .gitmodules ]; then
    echo "NOTE: .gitmodules present and no --submodules/--submodule given; left empty, as new_run.sh would leave them"
fi
# What new_run.sh's pristine-tree check would REFUSE (it runs after a run number exists, so a refusal
# there costs one; here it costs nothing). Reported, not fatal: the answer may be a spec allowance.
stray=$(find . \( -path ./.git -o -path '*/.git' \) -prune -o \( -name BUILD -o -name BUILD.bazel -o -name MODULE.bazel -o -name 'WORKSPACE*' -o -name CLAUDE.md -o -path '*/.claude/*' \) -print 2>/dev/null | head -8)
[ -z "$stray" ] || { echo "NEW_RUN WOULD REFUSE this tree without a spec allowance (--allow-vendored-bazel / --allow-target-claude-md):"; printf '  %s\n' $stray; }
if [ -n "$SETUP" ]; then echo "=== setup"; bash -c "$SETUP" > /tmp/setup.log 2>&1 && echo "setup: OK" || { echo "setup FAILED"; tail -15 /tmp/setup.log; exit 1; }; fi

echo "=== configure"
if [ -n "$CONF" ]; then bash -c "$CONF" > /tmp/conf.log 2>&1; else cmake -S . -B ../build -DCMAKE_EXPORT_COMPILE_COMMANDS=ON "$@" > /tmp/conf.log 2>&1; fi \
  && echo "configure: OK" || { echo "configure FAILED"; tail -20 /tmp/conf.log; exit 1; }

echo "=== build"
if [ -n "$BUILDC" ]; then bash -c "$BUILDC" > /tmp/build.log 2>&1; else cmake --build ../build -j8 > /tmp/build.log 2>&1; fi \
  && echo "build: OK" || { echo "build FAILED"; grep -iE "error|fatal" /tmp/build.log | tail -15; exit 1; }

echo "=== ctest"
cd "$W/$CTD" || { echo "ctest dir $W/$CTD missing"; exit 1; }
timeout 3600 ctest --timeout 300 --output-on-failure > /tmp/ctest.log 2>&1
echo "ctest exit $?"
grep -E "tests passed|Total Test time" /tmp/ctest.log
# Print the failing cases BY NAME, not just a count. Reference-failing tests are not counted, so
# the denominator depends on which ones they are; a count lets a migrated build fail a different test
# and land on the same number. The container dies with /tmp/ctest.log, so this is the only record.
echo "--- reference-failing tests (these leave the denominator) ---"
sed -n "/The following tests FAILED/,/^$/p" /tmp/ctest.log
grep -E "\(Not Run\)" /tmp/ctest.log
nfail=$(sed -n 's/.*tests passed, \([0-9][0-9]*\) tests failed out of.*/\1/p' /tmp/ctest.log | tail -1)
if [ -z "$nfail" ] && ! grep -q "No tests were found" /tmp/ctest.log; then
  # No summary line: ctest was killed (the hour's limit), crashed, or the build directory has no tests
  # where --ctest-dir points. The image builds the project; nothing is known about its tests.
  echo "--- the end of ctest's output ---"; tail -15 /tmp/ctest.log
  echo "⚠ CTEST DID NOT FINISH: no summary line. The image built the project, and its tests are NOT validated."
  echo "IMAGE BUILDS, TESTS NOT VALIDATED: clone, submodules, configure and build ran in the image; ctest did not complete"
elif [ "${nfail:-0}" -gt 0 ]; then
  # This log dies with the container and the workspace is removed, so what the failing tests said is
  # shown now: it is the only way to tell a test that is broken upstream from one that lacks a package.
  echo "--- what the failing tests printed (first 150 lines of ctest's output on failure) ---"
  grep -vE "^ *Start +[0-9]+:|Passed +[0-9.]+ sec$|^Test project |^$" /tmp/ctest.log | sed '/tests passed, /,$d' | head -150
  echo "⚠ $nfail REFERENCE TEST(S) FAIL IN THIS IMAGE. A missing package looks exactly like a test that is broken upstream:"
  echo "  read the output above, add what is missing (--packages on the probe, then build and validate again), and only"
  echo "  then record the rest as reference-failing."
  echo "IMAGE VALIDATED, with $nfail reference test(s) failing: clone, submodules, configure, build and ctest all ran in the image"
else
  echo "IMAGE VALIDATED: clone, submodules, configure, build and ctest all ran in the image"
fi
INNER
rc=$?
# The scratch workspace now holds a finished CMake build of the target, compile commands included, at
# a path that can be guessed from the target's name. Nothing may be left in the runner's space that a
# later inner agent could read to its advantage, so it goes, whatever the outcome (--keep leaves it,
# for looking at a failure; remove it before any launch).
if [ "$KEEP" = 1 ]; then
  echo "kept $W (--keep). REMOVE IT BEFORE ANY LAUNCH: run this command again without --keep, or delete it as the runner."
else
  tools/runner/as_runner.sh "$W" -- bash -c 'chmod -R u+rwX . 2>/dev/null; find . -mindepth 1 -delete' && rmdir "$W" \
    && echo "removed the scratch workspace $W" \
    || { echo "COULD NOT REMOVE $W: it holds a finished build of the target; remove it before any launch" >&2; [ $rc -ne 0 ] || rc=1; }
fi
exit $rc
