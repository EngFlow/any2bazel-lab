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

# Run every test in this directory, report each, and fail if any fails.
#
#   tools/tests/run_all.sh
#
# There was no runner at first: three tests existed and nothing ran them together, so
# "do the tests pass" took a manual loop and was therefore rarely asked. These tests cover the
# lab's own guards, which is the code whose silent failure costs the most (prune_ref_stores.sh
# shipped a guard that could not fire at all, found by running it rather than
# reading it).
set -uo pipefail
cd "$(dirname "$0")/../.."
# Many of the tools under test handle records and go to the records root to do it (tools/lab_env.sh).
# Where none is set (a fresh checkout, a build machine), give the suite a throwaway one, so that the
# tests run instead of each failing on "no records root is set".
if ! tools/lab_setting.sh records-root >/dev/null 2>&1; then
  SUITE_TMP=$(mktemp -d); trap 'rm -rf "$SUITE_TMP"' EXIT
  hv=$(tools/lab_setting.sh harness-version 2>/dev/null || true)
  { echo "A2B_RECORDS_ROOT=$SUITE_TMP/records"; [ -z "$hv" ] || echo "A2B_HARNESS_VERSION=$hv"; } > "$SUITE_TMP/conf"
  A2B_LAB_CONF="$SUITE_TMP/conf" tools/lab_setting.sh --init-records "$SUITE_TMP/records" >/dev/null \
    || { echo "run_all: could not make a throwaway records root" >&2; exit 1; }
  export A2B_LAB_CONF="$SUITE_TMP/conf"; unset A2B_RECORDS_ROOT
  echo "note: no records root is set; the tests use a throwaway one ($SUITE_TMP/records)"
fi
fail=0; n=0; skipped=0
for t in tools/tests/test_*.sh tools/judge/tests/test_*.sh; do   # the judge's tests too: at first the runner never ran them
  n=$((n + 1))
  printf '%-36s ' "$(basename "$t")"
  out=$(timeout 300 bash "$t" 2>&1 </dev/null); rc=$?   # </dev/null: a test must not read the caller's input (a piped script lost its remaining lines to one)
  if [ "$rc" -eq 0 ]; then
    echo "PASS"
  elif [ "$rc" -eq 2 ] && printf '%s\n' "$out" | grep -q '^SKIP'; then
    # A test that could not run on this machine says SKIP and exits 2. That is neither a pass nor a
    # failure, and it is reported as its own thing so that it can be read as neither.
    echo "SKIPPED (did not run)"
    printf '%s\n' "$out" | grep '^SKIP' | head -2 | sed 's/^/      /'
    skipped=$((skipped + 1))
  else
    echo "FAIL (exit $rc)"
    printf '%s\n' "$out" | tail -6 | sed 's/^/      /'
    fail=1
  fi
done
echo
if [ "$fail" -ne 0 ]; then s=""; [ "$skipped" -gt 0 ] && s=", and $skipped SKIPPED"; echo "$n test(s): FAILURES above$s"
elif [ "$skipped" -gt 0 ]; then echo "$n test(s): $((n - skipped)) pass, $skipped SKIPPED and so NOT RUN (above)"
else echo "$n test(s): all pass"; fi
exit "$fail"
