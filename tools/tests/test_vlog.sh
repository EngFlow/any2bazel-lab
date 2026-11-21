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

# tools/vlog.sh must: pass the command's exit status through, keep BOTH streams, truncate very large
# output while saying so, and never lose an entry. Each of those is a way a verification log could
# quietly lie about what happened, which is the one thing it exists not to do.
#
#   tools/tests/test_vlog.sh
set -uo pipefail
cd "$(dirname "$0")/../.."
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export A2B_VLOG_DIR="$T/vlog"
fail=0
check() { if [ "$2" = "$3" ]; then echo "ok    $1"; else echo "FAIL  $1: expected '$3', got '$2'"; fail=1; fi; }

tools/vlog.sh --tag t --note "success" -- echo hello >/dev/null 2>&1
check "exit 0 passes through" "$?" "0"

tools/vlog.sh --tag t -- bash -c 'echo out; echo err >&2; exit 7' >/dev/null 2>&1
check "a nonzero exit passes through (a failed check cannot read as a pass)" "$?" "7"

check "stdout kept" "$(grep -c '^out$' "$A2B_VLOG_DIR/out/V0002.txt")" "1"
check "stderr kept" "$(grep -c '^err$' "$A2B_VLOG_DIR/out/V0002.txt")" "1"

tools/vlog.sh --tag t -- bash -c 'head -c 400000 /dev/zero | tr "\0" x' >/dev/null 2>&1
sz=$(stat -c%s "$A2B_VLOG_DIR/out/V0003.txt")
check "oversized output is truncated" "$([ "$sz" -lt 300000 ] && echo yes || echo no)" "yes"
check "and says so in the file" "$(grep -c 'output truncated' "$A2B_VLOG_DIR/out/V0003.txt")" "1"
check "and in the index" "$(python3 -c "
import json;print([json.loads(l) for l in open('$A2B_VLOG_DIR/log.ndjson')][-1]['truncated'])")" "True"

check "three entries, none lost" "$(wc -l < "$A2B_VLOG_DIR/log.ndjson")" "3"
check "the recorded exit is the command's" "$(python3 -c "
import json;print([json.loads(l) for l in open('$A2B_VLOG_DIR/log.ndjson')][1]['exit'])")" "7"

# The tool's own output must be reconstructible: --show prints the literal bytes back.
check "--show returns the output" "$(tools/vlog.sh --show V0002 | grep -c '^out$')" "1"
check "--show on a missing id fails" "$(tools/vlog.sh --show V9999 >/dev/null 2>&1; echo $?)" "1"

# --- concurrency: two vlogs running at once must not share an id -----------------------------------
# ⚠ learned the hard way: the id was computed from the index plus the out/ listing, and
# the index line is written only when a command FINISHES. A short command started while a long one ran
# picked the same id and truncated the long one's output file — destroying the record of a job that
# was still running. Ids are now reserved with O_EXCL before the command starts.
tools/vlog.sh --tag conc --note "slow" -- bash -c 'sleep 3; echo SLOW-DONE' > /dev/null 2>&1 &
slow=$!
sleep 1
tools/vlog.sh --tag conc --note "fast" -- bash -c 'echo FAST-DONE' > /dev/null 2>&1
wait $slow
check "the two concurrent runs got different ids" \
  "$(grep -l 'SLOW-DONE' "$A2B_VLOG_DIR"/out/*.txt | wc -l)" "1"
check "and the slow one's output survived the fast one" \
  "$(grep -c 'SLOW-DONE' $(grep -l 'SLOW-DONE' "$A2B_VLOG_DIR"/out/*.txt))" "1"
check "both are in the index" "$(grep -c '"tag": "conc"' "$A2B_VLOG_DIR/log.ndjson")" "2"

[ "$fail" = 0 ] && echo "test_vlog: PASS" || { echo "test_vlog: FAIL"; exit 1; }
