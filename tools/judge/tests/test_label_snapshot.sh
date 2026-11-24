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

# The before/after label snapshot in verify_run.sh, executed rather than reasoned about.
#
# ⚠ This test exists because that ten-line block was got wrong three times: the first version never
# wrote a `.before.json`; the second copied the tables BEFORE regenerating them, so the file named
# `.after.json` held the before table; the third was confirmed by a Python analogue of the shell rather
# than by running the shell. Two reviewers found version two; a later one found version three.
#
#   tools/judge/tests/test_label_snapshot.sh     # exits 0 on pass
set -uo pipefail
cd "$(dirname "$0")/../../.."
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
OUT="$T/judge"; mkdir -p "$OUT"
# The block under test, extracted from the real script so the test cannot drift from it.
sed -n "/[Kk]eep this pass.s tables under its label/,/^  fi$/p" tools/judge/verify_run.sh > "$T/block.sh"
[ -s "$T/block.sh" ] || { echo "FAIL: could not extract the snapshot block from verify_run.sh"; exit 1; }
pass(){ printf '%s' "$2" > "$OUT/diff.variant.comparable.json"
        printf '%s' "$2" > "$OUT/causes.variant.comparable.json"
        OUT="$OUT" label="$1" bash -c "$(cat "$T/block.sh")"; }
pass before BEFORE
pass after AFTER
rc=0
check(){ got=$(cat "$OUT/$1" 2>/dev/null); [ "$got" = "$2" ] || { echo "FAIL: $1 is '${got:-missing}', expected '$2'"; rc=1; }; }
check diff.variant.comparable.before.json BEFORE
check diff.variant.comparable.after.json  AFTER
check diff.variant.comparable.json        AFTER
check causes.variant.comparable.before.json BEFORE
check causes.variant.comparable.after.json  AFTER
# A labelled file must never be re-snapshotted into .after.after.json
[ -e "$OUT/diff.variant.comparable.before.after.json" ] && { echo "FAIL: a labelled file was snapshotted again"; rc=1; }
[ $rc -eq 0 ] && echo "test_label_snapshot: PASS (before != after, and labelled files are not re-processed)"
exit $rc
