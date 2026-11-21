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

# bep_targets.py must count a target as built only on a successful targetCompleted, and as
# declared when it was configured or tried (an analysis failure has a targetConfigured id and no success).
# A target Bazel skipped as incompatible is neither declared nor failed; a target aborted for any other
# reason is failed.
#
#   bash tools/judge/tests/test_bep_targets.sh
set -uo pipefail
cd "$(dirname "$0")/../../.."
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
printf '%s\n' \
  '{"id":{"targetConfigured":{"label":"//a:ok"}},"configured":{}}' \
  '{"id":{"targetCompleted":{"label":"//a:ok","configuration":{"id":"x"}}},"completed":{"success":true}}' \
  '{"id":{"targetConfigured":{"label":"//a:compile_fails"}},"configured":{}}' \
  '{"id":{"targetCompleted":{"label":"//a:compile_fails","configuration":{"id":"x"}}},"completed":{}}' \
  '{"id":{"targetConfigured":{"label":"//a:analysis_fails"}},"aborted":{"reason":"ANALYSIS_FAILURE"}}' \
  '{"id":{"targetConfigured":{"label":"//a:windows_only"}},"children":[{"targetCompleted":{"label":"//a:windows_only","configuration":{"id":"x"}}}],"configured":{"targetKind":"cc_library rule"}}' \
  '{"id":{"targetCompleted":{"label":"//a:windows_only","configuration":{"id":"x"}}},"aborted":{"reason":"SKIPPED","description":"Target //a:windows_only build was skipped."}}' \
  '{"id":{"targetConfigured":{"label":"//a:interrupted"}},"configured":{}}' \
  '{"id":{"targetCompleted":{"label":"//a:interrupted","configuration":{"id":"x"}}},"aborted":{"reason":"INCOMPLETE"}}' \
  'not json' \
  | python3 tools/judge/bep_targets.py > $T/bep_out.json 2>/dev/null || { echo FAIL: tool errored; exit 1; }
python3 - "$T/bep_out.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
# //a:windows_only is the pair of events Bazel 9 wrote for a target that //... matched and the platform
# excluded, in a build that exited 0: skipped, so neither declared nor failed. Any other abort is a failure.
want = {"targets_declared": 4, "targets_built": 1, "targets_failed_count": 3, "targets_skipped_count": 1}
ok = all(d[k] == v for k, v in want.items()) and d["targets_failed"] == ["//a:analysis_fails", "//a:compile_fails", "//a:interrupted"] \
    and d["targets_skipped"] == ["//a:windows_only"]
print(("ok: " if ok else "FAIL: ") + json.dumps(d)); sys.exit(0 if ok else 1)
PY
