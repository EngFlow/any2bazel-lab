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

# End a live run on purpose, and record why.
#
#   tools/monitor/stop_run.sh runs/NNN-slug "why: the rule it was stopped under, and who ordered it"
#
# WHEN. Stopping a run is an intervention, so it happens only under a rule stated before the run: a
# ceiling of wall-clock time the operator set in the pre-registration, or the operator's order in the
# moment. The monitor applies a spec's stall rule by itself (tools/monitor/watch_run.sh); nothing else
# watches the clock, so a ceiling is the outer agent's to keep: when it passes, run this.
#
# WHAT IT DOES, the same way the monitor stops a stalled run: SIGTERM to the run's `claude` process as
# the runner, so that the launcher records the exit and writes run/finished_at; if that has not
# appeared after 60 seconds, cgroup.kill on the run's scope. The reason goes to
# run/monitor/stopped.json. The run is then collected and judged like any other: it is a result (the
# agent did not finish in the time allowed), unless the study's void list says otherwise.
#
# It refuses a run that has not started or has already finished, and it needs a reason.
set -uo pipefail
. "$(dirname "$0")/../lab_env.sh" || exit 1   # to the records root, wherever this was started (tools/lab_env.sh)
. tools/runner/paths.sh
AS=tools/runner/as_runner.sh
D="${1:?usage: stop_run.sh runs/NNN-slug \"why\"}"; D="${D%/}"; WHY="${2:-}"
[ -n "$WHY" ] || { echo "say why: stop_run.sh $D \"the rule it is stopped under, and who ordered it\"" >&2; exit 2; }
[ -e "$D/run/started_at" ] || { echo "REFUSING: $D has not started (no run/started_at)" >&2; exit 1; }
[ ! -e "$D/run/finished_at" ] || { echo "REFUSING: $D has already finished ($(cat "$D/run/finished_at"))" >&2; exit 1; }
M="$D/run/monitor"; mkdir -p "$M"

scope=$(ls -d /sys/fs/cgroup/user.slice/user-"$(id -u)".slice/user@"$(id -u)".service/a2b.slice/a2b-run-"$(basename "$D")"-*.scope 2>/dev/null | head -1)
pids=$(for p in $(cat "$scope/cgroup.procs" 2>/dev/null); do
         [ "$(ps -o user= -p "$p" 2>/dev/null)" = runner ] && ps -o args= -p "$p" | grep -q '^claude ' && echo "$p"; done)
[ -n "$scope" ] || echo "note: no cgroup scope found for $(basename "$D"); is its launcher still alive?" >&2
python3 -c 'import json,sys,time; json.dump({"epoch": int(time.time()), "at": time.strftime("%Y-%m-%dT%H:%M:%S%z"), "by": "tools/monitor/stop_run.sh", "reason": sys.argv[1], "scope": sys.argv[2], "claude_pids": sys.argv[3].split()}, open(sys.argv[4], "w"), indent=1)' \
  "$WHY" "$scope" "$pids" "$M/stopped.json" || { echo "could not write $M/stopped.json; nothing was stopped" >&2; exit 1; }
echo "stopping $D: $WHY"
if [ -n "$pids" ]; then
  # From the runner's temp space, not its home: a command run in the home can leave state there.
  "$AS" "$RUNNER_TMP" -- kill -TERM $pids || echo "note: SIGTERM to $pids failed" >&2
else
  echo "note: no claude process of the runner's found in the run's scope" >&2
fi
outcome(){ python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); d["outcome"]=sys.argv[2]; json.dump(d, open(sys.argv[1], "w"), indent=1)' "$M/stopped.json" "$1" 2>/dev/null; }
done_ok(){ outcome "$1"; echo "stopped: $D/run/finished_at is $(cat "$D/run/finished_at"). Collect it as usual (tools/runner/collect_run.sh $D)."; exit 0; }
# The launcher writes run/exit_code when the agent exits and run/finished_at after it has recorded the
# run's end, which for a run in a container includes committing its image and can take minutes. So an
# exit code means the agent has stopped; after it, wait for finished_at without killing anything more.
killed=0
for _ in $(seq 60); do
  [ -e "$D/run/finished_at" ] && done_ok "the agent exited on SIGTERM"
  [ -e "$D/run/exit_code" ] && break
  sleep 1
done
if [ ! -e "$D/run/exit_code" ] && [ -n "$scope" ] && [ -e "$scope/cgroup.kill" ]; then
  echo 1 > "$scope/cgroup.kill" && killed=1 && echo "the agent had not exited after 60 s: cgroup.kill on $scope" >&2
fi
for _ in $(seq 600); do
  [ -e "$D/run/finished_at" ] && done_ok "$([ $killed = 1 ] && echo 'cgroup.kill, after SIGTERM was not enough' || echo 'the agent exited on SIGTERM')"
  sleep 1
done
if [ -e "$D/run/exit_code" ]; then
  outcome "the agent exited (exit code $(cat "$D/run/exit_code")), but the launcher had not written finished_at ten minutes later"
  echo "The agent has exited (run/exit_code is $(cat "$D/run/exit_code")), but $D still has no run/finished_at: its launcher is still recording the run's end, or died doing so. See RUNBOOK.md, 'If the launcher or your session dies during a run'." >&2
else
  outcome "NOT stopped: no exit code and no finished_at; signalled pids: ${pids:-none}; scope: ${scope:-none found}"
  echo "NOT STOPPED: $D has no run/exit_code and no run/finished_at. Look for the agent (ps -u runner -o pid,etime,args) and at RUNBOOK.md, 'If the launcher or your session dies during a run'." >&2
fi
exit 1
