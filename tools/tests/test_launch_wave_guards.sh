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

# launch_wave.sh's pre-launch protocol guards must refuse before anything is launched.
#
#   bash tools/tests/test_launch_wave_guards.sh
#
# WHY. "Mixed arms in one wave" is the guard behind BASELINE.md's rule that the two
# arms run in SEPARATE TIME WINDOWS — the skill is either on disk or stashed, and a wave containing
# both arms would have to violate that for one of them. "Two runs of the same upstream" stops a wave
# from racing two migrations of one project against each other. Neither had been observed firing.
#
# SAFETY. Every fixture's run/launch.sh is `exit 0`, the study directory is under this test's own
# scratch, and all three guards under test run BEFORE launch_wave.sh creates the wave directory or
# starts its sampler. So a guard that failed to fire would run two no-op scripts in a temp directory
# and nothing else. Nothing here names a real run, a real wave or a real study.
set -uo pipefail
cd "$(dirname "$0")/../.."
LAB=$PWD
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fail=0

mkrun() {  # mkrun <dir> <arm> <upstream>
  mkdir -p "$1/run"
  printf '#!/bin/sh\nexit 0\n' > "$1/run/launch.sh"; chmod +x "$1/run/launch.sh"
  printf 'run: "000"\nstatus: complete\narm: "%s"\n' "$2" > "$1/MANIFEST.md"
  python3 -c "import json,sys; json.dump({'arm': sys.argv[2], 'upstream': sys.argv[3],
              'workspace': '/home/runner/w/000/x', 'tmpdir': '/home/runner/t/000'}, open(sys.argv[1],'w'))" \
          "$1/run/target.json" "$2" "$3"
}

expect() {  # expect <label> <pattern> <run dirs...>
  local label=$1 pat=$2; shift 2
  local out rc
  out=$(cd "$LAB" && timeout 120 tools/wave/launch_wave.sh --study "$T/study" --id "w$RANDOM" --phase 1 "$@" 2>&1); rc=$?
  if [ "$rc" -eq 0 ]; then
    echo "FAIL: $label — exited 0; the guard did not fire"; fail=1; return
  fi
  if printf '%s' "$out" | grep -qF -- "$pat"; then
    echo "ok: $label — $(printf '%s' "$out" | grep -m1 -F -- "$pat" | cut -c1-66)"
  else
    echo "FAIL: $label — exited $rc, but not for the reason under test:"
    printf '%s\n' "$out" | tail -3 | sed 's/^/        /'; fail=1
  fi
}

mkrun "$T/a-skill"   skill    https://example.invalid/one.git
mkrun "$T/b-noskill" no-skill https://example.invalid/two.git
mkrun "$T/c-dup"     no-skill https://example.invalid/two.git
mkrun "$T/d-started" no-skill https://example.invalid/three.git
: > "$T/d-started/run/started_at"

expect "mixed arms in one wave"        "REFUSING: mixed arms in one wave"                 "$T/a-skill" "$T/b-noskill"
expect "two runs of one upstream"      "REFUSING: two runs of the same upstream in one wave" "$T/b-noskill" "$T/c-dup"
expect "a run that was already started" "REFUSING: $T/d-started was already started"       "$T/d-started"

# NEGATIVE CONTROL. A well-formed no-skill wave of one run must get PAST all three of those guards.
# Whether it goes further depends on the machine this test runs on (launch_wave.sh may refuse a
# no-skill wave for a later reason, such as the skill being installed); the control only requires that
# none of the three guards above is the reason.
out=$(cd "$LAB" && timeout 120 tools/wave/launch_wave.sh --study "$T/study" --id "ctl$RANDOM" --phase 1 "$T/b-noskill" 2>&1)
if printf '%s' "$out" | grep -qE 'REFUSING: (mixed arms|two runs of the same upstream|.* was already started)'; then
  echo "FAIL: negative control — a well-formed single-run wave hit one of the guards under test"
  printf '%s\n' "$out" | tail -3 | sed 's/^/        /'; fail=1
else
  echo "ok: negative control — a well-formed wave passes all three guards"
fi

[ "$fail" -eq 0 ] && echo "test_launch_wave_guards: PASS" || echo "test_launch_wave_guards: FAIL"
exit "$fail"
