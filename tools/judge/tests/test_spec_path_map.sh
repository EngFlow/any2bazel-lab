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

# The target spec's `path_map` is the shared path-identity BASELINE, in
# BOTH arms — the no-skill arm through author_path_identity.py, the skill arm through
# normalize_own_config.py — so that at XL the judge is not tuned on the arm it is judging.
#
# The dangerous failure is a `path_map` that carries a suppression: it would apply to both arms at
# once, be written before anyone could see what it hides, and bypass judge_parity.sh's refusal of
# suppressions in an authored config. That refusal is the first thing tested here.
#
#   tools/judge/tests/test_spec_path_map.sh
set -uo pipefail
cd "$(dirname "$0")/../../.."
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fail=0
check() { if [ "$2" = "$3" ]; then echo "ok    $1"; else echo "FAIL  $1: expected '$3', got '$2'"; fail=1; fi; }

mkrun() {  # mkrun <dir> <path_map json>
  rm -rf "$1"; mkdir -p "$1/run"
  cat > "$1/spec.json" <<JSON
{"targets": {"X": {"path_map": $2}}}
JSON
  cat > "$1/run/target.json" <<JSON
{"upstream":"u","commit":"c","arm":"skill","workspace":"$1/ws","study":{"spec":"$1/spec.json","target":"X"}}
JSON
}

# --- 1. a map that is path identity is returned -------------------------------------------------
mkrun "$T/ok" '{"include_map": [{"from": "build/gen", "to": "@gendir"}], "target_map": {"a": "//:a"}}'
out=$(python3 tools/judge/spec_path_map.py "$T/ok" 2>/dev/null); rc=$?
check "a path-identity map is accepted" "$rc" "0"
check "and comes back intact" \
  "$(echo "$out" | python3 -c "import json,sys; d=json.load(sys.stdin); print(d['include_map'][0]['to'], d['target_map']['a'])")" \
  "@gendir //:a"

# --- 2. THE REFUSAL: a suppression in the baseline ------------------------------------------------
for bad in '{"flags": ["-fvisibility=hidden"]}' \
           '{"defines": ["NDEBUG"]}' \
           '{"link_flags": ["-fno-common"]}' \
           '{"exclude_targets": ["benchmark"]}' \
           '{"include_map": [{"from": "a", "to": "b"}], "flags_prefixes": ["-W"]}'; do
  mkrun "$T/bad" "$bad"
  out=$(python3 tools/judge/spec_path_map.py "$T/bad" 2>/dev/null); rc=$?
  key=$(echo "$bad" | python3 -c "import json,sys;print(sorted(json.load(sys.stdin))[0])")
  check "a path_map carrying $key is REFUSED" "$rc" "2"
  check "  and prints nothing on stdout, so a caller cannot use it" "$out" ""
done

# --- 3. no map, or no spec, is not an error -------------------------------------------------------
mkrun "$T/none" 'null'
check "a spec with no path_map returns an empty map, exit 0" \
  "$(python3 tools/judge/spec_path_map.py "$T/none" 2>/dev/null)" "{}"
rm -rf "$T/nospec"; mkdir -p "$T/nospec/run"
echo '{"upstream":"u","commit":"c","arm":"skill","workspace":"/x"}' > "$T/nospec/run/target.json"
check "a run with no spec at all returns an empty map, exit 0" \
  "$(python3 tools/judge/spec_path_map.py "$T/nospec" 2>/dev/null)" "{}"

# --- 4. the SKILL arm applies the baseline under the agent's own entries ---------------------------
mkrun "$T/skill" '{"include_map": [{"from": "lab/baseline", "to": "@lab"}, {"from": "agent/dir", "to": "@overridden"}], "target_map": {"fromspec": "//:spec"}}'
mkdir -p "$T/skill/ws"
cat > "$T/skill/cfg.json" <<'JSON'
{"target_map": {"own": "//:own"},
 "ignore": {"include_map": [{"from": "agent/dir", "to": "@agent"}], "source_map": []}}
JSON
echo '{"targets": {}, "repo_root": "/x"}' > "$T/skill/mb.json"
echo '{"targets": {}, "repo_root": "/x"}' > "$T/skill/mc.json"
python3 tools/judge/normalize_own_config.py "$T/skill/cfg.json" "$T/skill/ws" "/refroot" "build" \
    "$T/skill/mb.json" "$T/skill/mc.json" "$(python3 tools/judge/spec_path_map.py "$T/skill" 2>/dev/null)" \
    > /dev/null 2>&1
q() { python3 -c "
import json,sys
d=json.load(open('$T/skill/cfg.json'))
print(eval(sys.argv[1], {'d': d}))" "$1"; }
check "the spec's baseline entry is added to the agent's config" \
  "$(q "[e['to'] for e in d['ignore']['include_map'] if e['from']=='lab/baseline'][0]")" "@lab"
check "the AGENT's own entry wins where both name the same path" \
  "$(q "[e['to'] for e in d['ignore']['include_map'] if e['from']=='agent/dir'][0]")" "@agent"
check "the spec's target_map is merged in" "$(q "d['target_map']['fromspec']")" "//:spec"
check "and the agent's own target_map survives" "$(q "d['target_map']['own']")" "//:own"
check "the added entries are labelled as the spec's, not the agent's" \
  "$(q "[e.get('_judge') for e in d['ignore']['include_map'] if e['from']=='lab/baseline'][0]")" \
  "spec path_map baseline"
check "and the rewrite says what it took from the spec" \
  "$(q "any('spec path_map baseline' in n for n in d['_judge_path_identity'])")" "True"

[ "$fail" = 0 ] && echo "test_spec_path_map: PASS" || { echo "test_spec_path_map: FAIL"; exit 1; }
