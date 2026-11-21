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

# One line per watched run: state, how long since the agent last wrote, CPU, progress, flags.
#
#   tools/monitor/status.sh            # runs with run/monitor/status.json and no finished_at
#   tools/monitor/status.sh --all      # include finished runs
set -uo pipefail
. "$(dirname "$0")/../lab_env.sh" || exit 1   # to the records root, wherever this was started (tools/lab_env.sh)
ALL=0; [ "${1:-}" = "--all" ] && ALL=1
printf '%-26s %-15s %8s %6s %7s %9s %8s  %s\n' run state quiet_min cores builds progress no_prog flags
for s in runs/*/run/monitor/status.json; do
  [ -f "$s" ] || continue
  d=${s%/run/monitor/status.json}
  [ "$ALL" = 0 ] && [ -e "$d/run/finished_at" ] && continue
  python3 - "$s" "$(basename "$d")" <<'PY'
import json, sys, time
s = json.load(open(sys.argv[1])); age = (time.time() - s["now"]) / 60
fl = "; ".join(f'{f["flag"]}: {f["evidence"]}' for f in s["flags"]) or "-"
stale = f" (status {age:.0f} min old)" if age > 3 else ""
print(f'{sys.argv[2][:26]:26} {s["state"]:15} {s["minutes_since_record"] or 0:8} {s["cpu_cores_recent"] or 0:6} '
      f'{s["build_calls_failed"]}/{s["build_calls"]:<5} {s["progress_events"]:9} {s["minutes_since_progress"]:8}  {fl}{stale}')
PY
done
