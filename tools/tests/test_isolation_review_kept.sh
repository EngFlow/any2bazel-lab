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

# tools/check_skill_isolation.sh writes run/isolation.json each time a run is collected. A REVIEW
# verdict is resolved by a person, who records `verdict` and `review` in that file; collecting the run
# again used to overwrite both. Planted: a no-skill run whose transcript has a skill-like name and no
# skill use (REVIEW), then a recorded review, then a second check. Control: with no review recorded the
# file is exactly what the check writes.
set -uo pipefail
LAB=$(cd "$(dirname "$(readlink -f "$0")")/../.." && pwd -P)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fail=0; ok(){ echo "ok: $1"; }; bad(){ echo "FAIL: $1"; fail=1; }
D="$T/runs/001-x-noskill"; mkdir -p "$D/run"
echo '{"arm": "no-skill"}' > "$D/run/target.json"
printf '%s\n' '{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Bash","input":{"command":"python3 tools/diff.py a b"}}]}}' > "$D/run/transcript.jsonl"
get(){ python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get(sys.argv[2]))' "$D/run/isolation.json" "$1"; }

"$LAB/tools/check_skill_isolation.sh" "$D" >/dev/null 2>&1; rc=$?
[ $rc -eq 2 ] && [ "$(get verdict)" = REVIEW ] && [ "$(get auto_verdict)" = None ] && ok "a skill-like name with no skill use reads REVIEW, exit 2" || bad "first check: rc $rc, $(cat "$D/run/isolation.json" 2>&1 | cut -c1-200)"
case "$(cat "$D/run/isolation.json")" in '{"arm":"no-skill","verdict":"REVIEW","strong":{"command":0,'*'}') true ;; *) false ;; esac && [ ! -e "$D/run/isolation.json.new" ] && ok "control: the file is the compact record the check always wrote" || bad "format changed: $(head -c 80 "$D/run/isolation.json")"

python3 - "$D/run/isolation.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1])); d["auto_verdict"] = d["verdict"]; d["verdict"] = "CLEAN"
d["review"] = "2026-01-01, outer agent. The one call is a diff.py of the agent's own; no skill script or text."
json.dump(d, open(sys.argv[1], "w"))
PY
out=$("$LAB/tools/check_skill_isolation.sh" "$D" 2>&1); rc=$?
[ "$(get verdict)" = CLEAN ] && [ "$(get auto_verdict)" = REVIEW ] && get review | grep -q "the agent's own" \
  && ok "a second check keeps the reviewed verdict and the review, with its own answer as auto_verdict" || bad "the review was lost: $(cat "$D/run/isolation.json" | cut -c1-300)"
printf '%s' "$out" | grep -q "reviewed by a person" && ok "and says that it did" || bad "no note about the kept review: $out"
[ $rc -eq 0 ] && ok "a run reviewed as CLEAN no longer exits 2 when collected again" || bad "a reviewed run still exits $rc"
[ $fail -eq 0 ] && echo "PASS" || { echo "FAILED"; exit 1; }
