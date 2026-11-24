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

# Heartbeat: wake the outer agent so unattended work continues without the user typing "keep going".
#
#   Bash(run_in_background=true): heartbeat.sh [seconds]
#
# ⚠ THIS IS A CHAIN. Each firing wakes the agent exactly once. If that wake does not arm a successor,
# the chain ends silently and the lab sits idle — which once cost seven hours, when two were
# in flight, both fired, both were answered, and neither armed a successor.
#
# So the output LEADS with the re-arm instruction rather than burying it under the status, and it
# reports how long the chain has actually been quiet, so a break is visible the moment it is noticed.
#
# When the lab is idle it points the agent at its task list: the file tools/lab_setting.sh status-file
# names (A2B_STATUS_FILE; default STATUS.md in the records root). Live runs are looked for under the
# records root. With no records root set the heartbeat still fires and says so: a heartbeat that
# exits is a chain that ends silently.
INTERVAL="${1:-300}"
SELF=$(readlink -f "$0")
LAB=$(cd "$(dirname "$SELF")/../.." && pwd)
STATE=${A2B_HEARTBEAT_STATE:-$(dirname "$SELF")/.heartbeat-state}   # the override is for the tests

prev=0; n=0
[ -f "$STATE" ] && read -r prev n < "$STATE" 2>/dev/null
now=$(date +%s)
gap=$(( now - prev ))
n=$(( n + 1 ))
printf '%s %s\n' "$now" "$n" > "$STATE"

sleep "$INTERVAL"
cd "$LAB" || exit 1

echo "=== heartbeat $(date +%H:%M:%S)  ·  link #$n of this chain"
echo
echo "  ┌──────────────────────────────────────────────────────────────────────────┐"
echo "  │ FIRST ACTION, BEFORE READING ANYTHING ELSE OR DOING ANY WORK:            │"
echo "  │                                                                          │"
echo "  │   Bash, run_in_background=true:                                          │"
echo "  │   $SELF $INTERVAL"
echo "  │                                                                          │"
echo "  │ Arm it FIRST. Arming it after finishing the turn's work is how the chain │"
echo "  │ died before: a turn can end before you get there. Keep exactly ONE in     │"
echo "  │ flight — two is how you lose track of whether any is armed.              │"
echo "  │                                                                          │"
echo "  │ Skip this ONLY if you intend the loop to stop, and say so to the user.   │"
echo "  └──────────────────────────────────────────────────────────────────────────┘"
echo

if [ "$prev" -gt 0 ] && [ "$gap" -gt $(( INTERVAL * 3 )) ]; then
  printf '  ⚠ CHAIN WAS BROKEN: %d minutes since the previous link, with an interval of %d s.\n' \
         "$(( gap / 60 ))" "$INTERVAL"
  printf '    The lab was idle for that time unless something else was driving it.\n\n'
fi

REC=$(tools/lab_setting.sh records-root 2>&1) || { REC_ERR=$REC; REC=""; }
TASKS=$(tools/lab_setting.sh status-file 2>/dev/null) || TASKS=""
live=""
[ -n "$REC" ] && for d in "$REC"/runs/[0-9][0-9][0-9]-*/run; do
  [ -f "$d/started_at" ] && [ ! -f "$d/finished_at" ] && live="$live runs/$(basename "$(dirname "$d")")"
done
# NOT pgrep -f: it matches its own command line. Bracket classes cannot match the grep's own line,
# and harness wrapper shells are excluded because they quote whatever is being edited.
judging=$(ps -u "$USER" -o args= | grep -v "shell-snapshots" \
  | grep -cE "[v]erify_run[.]sh|[p]repare_reference[.]sh|[m]ake_bundle[.]sh|[v]erify_backup[.]sh|[v]alidate_target_image[.]sh" || true)
# ⚠ The lab's containers are the RUNNER's (rootless podman, its own storage). The owner's `podman ps`
# cannot see them and always printed 0, so a live reference build read as IDLE (0 against
# runner's 1 for the same live container). Ask as runner, and say so when the ask itself fails.
# From the runner's temp space, never its home: a command run in the home can leave state there.
containers=$(tools/runner/as_runner.sh /home/runner/t -- a2b-podman ps -q 2>/dev/null | wc -l) || containers=0
tools/runner/as_runner.sh /home/runner/t -- true 2>/dev/null || containers="UNKNOWN (runner unreachable)"

if [ -n "$REC" ]; then echo "  records root:   $REC"; echo "  live runs:      ${live:-none}"
else echo "  records root:   NOT SET, so live runs cannot be listed. ${REC_ERR:-}"; fi
echo "  lab processes:  $judging"
echo "  containers:     $containers"
echo "  load:           $(cut -d' ' -f1-3 /proc/loadavg)"
if [ -z "$live" ] && [ "$judging" -eq 0 ] && [ "$containers" = 0 ]; then   # UNKNOWN reads as BUSY
  if [ -z "$REC" ] && [ -z "$TASKS" ]; then echo "  VERDICT: IDLE as far as can be seen without a records root — after re-arming, set one."
  elif [ -f "$TASKS" ]; then echo "  VERDICT: IDLE — after re-arming, take the next task from $TASKS"
  else echo "  VERDICT: IDLE — after re-arming, take the next task. (No task list at $TASKS; set A2B_STATUS_FILE to use one.)"; fi
else
  echo "  VERDICT: BUSY — after re-arming, start nothing that competes (no builds or"
  echo "           verification while a run is live). The work's own completion will wake you."
fi
echo
echo "  (This verdict means 'no known lab tool is running', not 'the machine is quiet'."
echo "   The pre-launch quiet check is the stricter one and is what gates a launch.)"
