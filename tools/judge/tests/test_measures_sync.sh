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

# verify.json's embedded measures summary must mirror judge/measures.json (tools/judge/sync_measures.py).
#
#   bash tools/judge/tests/test_measures_sync.sh
#
# WHY. A tests-only re-judge rewrote measures.json and left verify.json's copy stale: one run read
# tests_migrated_fraction 0.998 in one and 0.0 in the other. The report's extractor preferred
# the stale copy. This builds that exact state, and requires --check to catch it, sync to repair it,
# --check to pass afterwards, and a run with no embedded copy (a run coded none) to be caught too.
set -uo pipefail
cd "$(dirname "$0")/../../.."
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mk(){ mkdir -p "$T/$1/judge"; cat > "$T/$1/judge/measures.json" <<J
{"configuration_kept": {"value": "false", "decided_differently": {"CMAKE_BUILD_TYPE": ["", "Release"]}},
 "tests_migrated_fraction": {"value": 0.998, "checkable": true},
 "end_state": {"compaction_count": 0, "final_message": "done"}}
J
}
mk stale; echo '{"measures": {"configuration_kept": "false", "configuration_differs": {"CMAKE_BUILD_TYPE": ["", "Release"]}, "tests_migrated_fraction": 0.0, "checkable": false, "end_state": {"compaction_count": 0}}}' > "$T/stale/judge/verify.json"
mk absent; echo '{"migration_kind": "none"}' > "$T/absent/judge/verify.json"
fail=0; ok(){ echo "ok: $1"; }; no(){ echo "FAIL: $1"; fail=1; }
python3 tools/judge/sync_measures.py --check "$T/stale" > "$T/o1" && no "stale copy passed --check" || { grep -q "checkable, tests_migrated_fraction" "$T/o1" && ok "stale copy caught, both fields named" || no "stale copy caught without naming the fields: $(cat "$T/o1")"; }
python3 tools/judge/sync_measures.py --check "$T/absent" > /dev/null && no "absent copy passed --check" || ok "absent copy caught"
python3 tools/judge/sync_measures.py "$T/stale" "$T/absent" > /dev/null || no "sync exited non-zero"
python3 tools/judge/sync_measures.py --check "$T/stale" "$T/absent" > /dev/null && ok "--check passes after sync" || no "--check still fails after sync"
python3 -c "import json,sys; v=json.load(open(sys.argv[1]))['measures']; sys.exit(0 if v['tests_migrated_fraction']==0.998 and v['checkable'] is True and 'final_message' not in v['end_state'] else 1)" "$T/stale/judge/verify.json" && ok "synced values are measures.json's, final_message dropped" || no "synced values wrong"
python3 -c "import json,sys; sys.exit(0 if json.load(open(sys.argv[1]))['migration_kind']=='none' else 1)" "$T/absent/judge/verify.json" && ok "other verify.json fields untouched" || no "sync changed other fields"
exit $fail
