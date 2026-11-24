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

# `submodules` is a per-target property of the SPEC, honoured by new_run.sh in both arms.
#
# ⚠ WHY (FreeCAD). A plain clone leaves submodules empty, and FreeCAD's configure stops at
# "The OndselSolver git submodule is not available". Inside a run that failure would have been recorded
# as something the AGENT did: the lab would have handed it a tree the project cannot build, then
# measured the result. The opposite error matters too — initialising submodules on a project that does
# not need them changes the tree the agent sees, and both arms must receive the same one.
#
#   tools/tests/test_submodules.sh
set -uo pipefail
cd "$(dirname "$0")/../.."
fail=0
check() { if [ "$2" = "$3" ]; then echo "ok    $1"; else echo "FAIL  $1: expected '$3', got '$2'"; fail=1; fi; }

# --- the flag exists and reaches the clone --------------------------------------------------------
check "new_run.sh accepts --submodules" \
  "$(grep -c -- '--submodules) SUBMODULES=1' tools/new_run.sh)" "1"
check "it refuses when the project has no .gitmodules" \
  "$(grep -c 'REFUSING: --submodules was given but' tools/new_run.sh)" "1"
check "it fails the run when submodule init fails, rather than launching a broken tree" \
  "$(grep -c 'the run is not launchable' tools/new_run.sh)" "1"
check "it records what it did in target.json" \
  "$(grep -c 'submodules_initialised' tools/new_run.sh)" "1"
check "and NOTES an uninitialised .gitmodules instead of letting configure say it later" \
  "$(grep -c 'has .gitmodules and the spec does not set' tools/new_run.sh)" "1"

# --- the spec drives it, not the operator ---------------------------------------------------------
check "scaffold.sh reads the spec's submodules field" \
  "$(grep -c 'SPEC_SUBMODULES' tools/wave/scaffold.sh)" "2"
check "and passes --submodules only when the spec sets it" \
  "$(grep -c 'SUBFLAG=(--submodules)' tools/wave/scaffold.sh)" "1"

# --- end to end on a real repo with a real submodule -----------------------------------------------
# A local pair of repos, so this needs no network and no run number.
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
git init -q "$T/sub" && (cd "$T/sub" && git config user.email t@t && git config user.name t &&
  echo hello > file.txt && git add . && git commit -qm init)
git init -q "$T/main" && (cd "$T/main" && git config user.email t@t && git config user.name t &&
  echo main > main.txt && git add . && git commit -qm init &&
  git -c protocol.file.allow=always submodule add -q "$T/sub" vendor/sub 2>/dev/null &&
  git commit -qm sub)
check "the fixture has a .gitmodules" "$( [ -f "$T/main/.gitmodules" ] && echo yes || echo no)" "yes"

git clone -q "$T/main" "$T/plain"
check "a PLAIN clone leaves the submodule empty — the FreeCAD failure" \
  "$( [ -z "$(ls -A "$T/plain/vendor/sub" 2>/dev/null)" ] && echo empty || echo populated)" "empty"

git clone -q "$T/main" "$T/withsub"
(cd "$T/withsub" && git -c protocol.file.allow=always submodule update --init --recursive -q 2>/dev/null)
check "and initialising it populates the tree the project needs" \
  "$( [ -f "$T/withsub/vendor/sub/file.txt" ] && echo populated || echo empty)" "populated"

[ "$fail" = 0 ] && echo "test_submodules: PASS" || { echo "test_submodules: FAIL"; exit 1; }
