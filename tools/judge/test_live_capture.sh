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

# Prove the live-capture fallback reproduces what the LIVE probe said.
#
#   tools/judge/test_live_capture.sh
#
# The lab's rule is that a verification harness is not believed until it has been run against itself
# (CLAUDE.md, "Prove a check can fail before believing that it passed"). This is that proof for `capture_live.py` and
# the fallback it feeds in `resolve_checks.py`, and it is a SELF-TEST rather than a one-off because
# the whole point of the mechanism is that it will be relied on when the evidence is already gone.
#
# It builds a scratch run whose workspace holds real ELF executables under `bazel-bin`, then:
#   1. resolves `pie` and `rpath`/`pthread` against the LIVE tree      -> the answer to beat
#   2. captures                                                        -> capture_live.py
#   3. DESTROYS the tree (exactly what to_holding.sh's expunge does)
#   4. resolves again                                                  -> must match step 1
#
# A pass means a parked run can be judged later without losing anything. A failure means parking
# silently degrades `pie` to "undetermined" and `rpath`/`pthread` to "could not run" — which would
# quietly change the behavioral count, the very number the lab's second study exists to measure.
set -uo pipefail
. "$(dirname "$0")/../lab_env.sh" || exit 1   # to the records root, wherever this was started (tools/lab_env.sh)
LAB=$PWD
AS=tools/runner/as_runner.sh
T=${TMPDIR:-/tmp}/livecap-test.$$
WS=/home/runner/t/livecap-test
D=$T/runs/999-selftest
fail=0
say(){ printf '%s\n' "$*"; }
cleanup(){ "$AS" /home/runner -- rm -rf "$WS" 2>/dev/null; rm -rf "$T"; }
trap cleanup EXIT

mkdir -p "$D/run" "$D/judge"
install -d -m 2770 "$WS" 2>/dev/null || true
[ -d "$WS" ] || { say "could not create $WS"; exit 1; }

# A workspace shaped like a migrated one: bazel-bin holding real dynamically-linked executables.
"$AS" "$WS" -- bash -s <<'EOF' || { echo "scratch setup failed"; exit 1; }
set -e
rm -rf out ws; mkdir -p out ws
cp /bin/ls /bin/cat out/
ln -sfn "$PWD/out" ws/bazel-bin
EOF

cat > "$D/run/target.json" <<EOF
{"workspace": "$WS/ws", "upstream": "selftest", "study": {"spec": "studies/selftest"}}
EOF
date -Iseconds > "$D/run/finished_at"
cat > "$D/judge/causes.t.json" <<'EOF'
{"run":"999","variant":"t","errors":3,"causes":[
 {"cause":"pie","title":"position independence","class":"structural","why":"t","avoidability":"choice","errors":1,"tokens":{},"examples":[],"sides":["bazel"]},
 {"cause":"rpath","title":"rpath","class":"structural","why":"t","avoidability":"choice","errors":1,"tokens":{},"examples":[],"sides":["bazel"]},
 {"cause":"pthread","title":"pthread","class":"structural","why":"t","avoidability":"choice","errors":1,"tokens":{},"examples":[],"sides":["bazel"]}],
 "by_class":{}}
EOF

say "=== 1. resolve against the LIVE tree"
python3 tools/judge/resolve_checks.py "$D" --variant t > "$T/live.log" 2>&1
grep -E "^(pie|rpath|pthread) " "$T/live.log" | sed 's/^/    /'
python3 - "$D/judge/checks.t.json" "$T/live.json" <<'PY'
import json,sys
d=json.load(open(sys.argv[1]))
json.dump({k:{"verdict":v["verdict"],"ran":v.get("ran")} for k,v in d["checks"].items()}, open(sys.argv[2],"w"), indent=1)
PY

say "=== 2. capture"
python3 tools/judge/capture_live.py "$D" 2>&1 | sed 's/^/    /'
[ -s "$D/judge/live-capture/ldd.txt" ] || { say "    FAIL: ldd.txt is empty"; fail=1; }
[ -s "$D/judge/live-capture/file.txt" ] || { say "    FAIL: file.txt is empty"; fail=1; }

say "=== 3. destroy the tree (what to_holding.sh's expunge does)"
"$AS" "$WS" -- rm -rf out ws
"$AS" /home/runner -- test -e "$WS/ws" && { say "    tree still present"; fail=1; } || say "    gone"

say "=== 4. resolve again — must match step 1"
python3 tools/judge/resolve_checks.py "$D" --variant t --force > "$T/parked.log" 2>&1
grep -E "^(pie|rpath|pthread) " "$T/parked.log" | sed 's/^/    /'
python3 - "$D/judge/checks.t.json" "$T/parked.json" <<'PY'
import json,sys
d=json.load(open(sys.argv[1]))
json.dump({k:{"verdict":v["verdict"],"ran":v.get("ran")} for k,v in d["checks"].items()}, open(sys.argv[2],"w"), indent=1)
PY

say "=== verdict"
if diff -q "$T/live.json" "$T/parked.json" >/dev/null 2>&1; then
    say "    PASS: every check reaches the same verdict from the capture as from the live tree"
else
    say "    FAIL: parking changed the verdicts"
    diff "$T/live.json" "$T/parked.json" | sed 's/^/      /'
    fail=1
fi
# --force is used above precisely to DISABLE the holding guard, so this proves the capture itself
# carried the answer rather than the guard preserving the earlier record.
say "    (step 4 ran with --force, so the holding guard was off: the capture alone did the work)"
exit $fail
