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

# tools/runner/frozen_conditions.py checks a finished run against what ITS study's spec froze, whatever
# the study is called. Planted defects it must fail on: an agent environment missing one of the spec's
# variables, caps other than the spec's, a container run with no final image, a transcript from another
# client version, an account connector in the transcript. Controls: a run that has all of them passes;
# a run made without a spec is still checked for client version and connectors; a lab's
# conditions/history.json exempts its earlier runs.
# A scratch records root; the client version is declared in a scratch settings file.
set -uo pipefail
LAB=$(cd "$(dirname "$(readlink -f "$0")")/../.." && pwd -P)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export A2B_LAB_CONF="$T/conf"; unset A2B_RECORDS_ROOT A2B_HARNESS_VERSION
"$LAB/tools/lab_setting.sh" --init-records "$T/rec" >/dev/null
printf 'A2B_RECORDS_ROOT=%s\nA2B_HARNESS_VERSION=9.8.7\n' "$T/rec" > "$T/conf"
cd "$T/rec"; fail=0
ok(){ echo "ok: $1"; }; bad(){ echo "FAIL: $1"; fail=1; }

mkdir -p studies/timing
cat > studies/timing/targets.json <<'JSON'
{"common": {"caps": "width1"},
 "targets": {"L": {"new_run_flags": ["--claude-env", "BASH_MAX_TIMEOUT_MS=14400000 USE_BAZEL_VERSION=9.2.0"]}}}
JSON
mkrun(){  # mkrun NNN-slug ENV_JSON CAPS KIND VERSION [extra transcript line]
  local d=runs/$1; mkdir -p "$d/run"
  printf '{"study": %s, "agent_env": %s, "caps": "%s", "bcr_snapshot": "abc123", "environment": {"kind": "%s"}}\n' \
    "${SPEC:-{\"spec\": \"studies/timing/targets.json\", \"target\": \"L\"\}}" "$2" "$3" "$4" > "$d/run/target.json"
  printf '{"version": "%s", "type": "user"}\n%s\n' "$5" "${6:-}" > "$d/run/transcript.jsonl"
  [ "$4" != container ] || printf '{"final_image_id": "%s"}\n' "$(printf 'a%.0s' $(seq 64))" > "$d/run/environment.json"
}
GOOD='{"BASH_MAX_TIMEOUT_MS": "14400000", "USE_BAZEL_VERSION": "9.2.0", "ENABLE_CLAUDEAI_MCP_SERVERS": "false"}'
run(){ python3 tools/runner/frozen_conditions.py "runs/$1" 2>&1; }
expect(){ local what=$1 want_rc=$2 want_text=$3 id=$4 out rc; out=$(run "$id"); rc=$?
  if [ "$rc" -eq "$want_rc" ] && printf '%s' "$out" | grep -qF -- "$want_text"; then ok "$what"; else bad "$what: exit $rc, said: $(printf '%s' "$out" | tr '\n' '|' | cut -c1-240)"; fi; }

mkrun 010-good "$GOOD" width1 container 9.8.7
expect "control: a run with everything its spec froze passes" 0 "agent_env: OK" 010-good
mkrun 011-env '{"BASH_MAX_TIMEOUT_MS": "14400000"}' width1 container 9.8.7
expect "planted: a variable of the spec's --claude-env is missing" 2 "MISMATCH {'USE_BAZEL_VERSION'" 011-env
mkrun 012-caps "$GOOD" default container 9.8.7
expect "planted: caps other than the spec's" 2 "the study freezes width1" 012-caps
mkrun 013-fin "$GOOD" width1 container 9.8.7; : > runs/013-fin/run/environment.json; echo '{"final_image_id": ""}' > runs/013-fin/run/environment.json
expect "planted: a container run with no final image" 2 "container finalized: NO" 013-fin
mkrun 014-cli "$GOOD" width1 container 9.9.9
expect "planted: the transcript is from another client version" 2 "the declared version is 9.8.7" 014-cli
mkrun 015-conn "$GOOD" width1 container 9.8.7 '{"needsAuthMcpServers": ["claude.ai Gmail"]}'
expect "planted: an account connector in the transcript" 2 "switch did NOT take effect" 015-conn

SPEC='{}' mkrun 016-bare '{"ENABLE_CLAUDEAI_MCP_SERVERS": "false"}' default host 9.8.7
expect "control: a run made without a spec passes, and says nothing was frozen to compare" 0 "no spec" 016-bare
SPEC='{}' mkrun 017-barecli '{}' default host 1.2.3
expect "planted: a run without a spec is still held to the declared client version" 2 "the declared version is 9.8.7" 017-barecli

mkdir -p studies/other; echo '{"targets": {"X": {}}}' > studies/other/targets.json
SPEC='{"spec": "studies/other/targets.json", "target": "X"}' mkrun 018-nofreeze '{}' default host 9.8.7
expect "control: a spec that freezes no environment and no caps asks for none" 0 "agent_env: OK" 018-nofreeze
SPEC='{"spec": "studies/gone/targets.json", "target": "X"}' mkrun 019-nospec '{}' default host 9.8.7
expect "planted: the run's spec is no longer there" 2 "cannot be read" 019-nospec

mkdir -p conditions; echo '{"frozen_checks_from": 12, "connector_check_from": 16, "scaffold_required_from": 17}' > conditions/history.json
expect "history: a run before the lab's first checked run is not checked" 0 "begin at run 012" 011-env
expect "history: a run from that number on still is" 2 "the study freezes width1" 012-caps
expect "history: connectors are tolerated before the run the switch began at" 0 "connectors in the transcript: 1" 015-conn
expect "history: from the run that had to be scaffolded, a run without a spec fails" 2 "NOT SCAFFOLDED" 017-barecli
expect "history: and one before it does not" 0 "no spec" 016-bare

[ "$fail" -eq 0 ] && echo "test_frozen_conditions: PASS" || echo "test_frozen_conditions: FAIL"
exit "$fail"
