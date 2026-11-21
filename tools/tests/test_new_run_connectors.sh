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

# new_run.sh adds ENABLE_CLAUDEAI_MCP_SERVERS=false to every agent's environment, and refuses a
# --claude-env that tries to set it otherwise. The snippet is extracted from new_run.sh
# itself and exercised here, so the test cannot drift from the code; running new_run.sh would
# allocate a run number, which is never reused.
set -uo pipefail
cd "$(dirname "$0")/../.."
fail=0
check() { if [ "$2" = "$3" ]; then echo "ok    $1"; else echo "FAIL  $1: expected '$3', got '$2'"; fail=1; fi; }
SNIP=$(awk '/^case " \$AGENT_ENV " in$/,/^esac$/' tools/new_run.sh)
[ -n "$SNIP" ] || { echo "FAIL  could not extract the snippet from new_run.sh"; exit 1; }
run() { AGENT_ENV="$1" bash -c "$SNIP"$'\n''echo "$AGENT_ENV"' 2>&1; echo "rc=$?"; }
check "CONTROL: an empty env gains the switch"          "$(run '' | head -1)" "ENABLE_CLAUDEAI_MCP_SERVERS=false"
check "an env with other keys keeps them and gains the switch" "$(run 'CLAUDE_CODE_DISABLE_BACKGROUND_TASKS=1 BASH_DEFAULT_TIMEOUT_MS=7200000' | head -1)" \
  "CLAUDE_CODE_DISABLE_BACKGROUND_TASKS=1 BASH_DEFAULT_TIMEOUT_MS=7200000 ENABLE_CLAUDEAI_MCP_SERVERS=false"
check "an explicit =false is kept once, not doubled"     "$(run 'ENABLE_CLAUDEAI_MCP_SERVERS=false' | head -1)" "ENABLE_CLAUDEAI_MCP_SERVERS=false"
check "PLANTED: an attempt to re-enable is refused"       "$(run 'X=1 ENABLE_CLAUDEAI_MCP_SERVERS=true' | tail -1)" "rc=2"
[ "$fail" -eq 0 ] && echo "all pass" || { echo "FAILURES"; exit 1; }
