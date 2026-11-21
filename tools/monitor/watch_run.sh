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

# Watch one live inner run for progress, without touching it (tools/monitor/README.md).
#
#   tools/monitor/watch_run.sh runs/NNN-slug        # launch_wave.sh starts one per run
#
# Every A2B_MONITOR_SECS (default 60) until run/finished_at exists:
#   1. append the new bytes of the agent's live transcript to a machine-local copy
#      ($A2B_MONITOR_STATE/NNN/transcript.jsonl), read as runner through as_runner.sh
#   2. fingerprint the workspace as runner (ws_fingerprint.py, read-only toward git)
#   3. run progress.py status over the copy, run/resources.tsv and the fingerprints
# Writes run/monitor/: progress.tsv (one row per sample), ws.tsv (fingerprints),
# status.json (latest), flags.jsonl (a line whenever the set of flags changes).
# The outer agent's readings of flagged stretches go in run/monitor/notes.md by hand.
#
# ZERO INTERVENTION, with one pre-declared exception: the stall rule. When the
# study's spec sets `common.stall_rule` ({"idle_min": 60, "no_progress_min": 240}) and
# tools/monitor/stall_rule.py says the run has stalled, this writes run/monitor/stall.json and stops the
# agent: SIGTERM to its claude process, as runner; if the run has not ended a minute later, cgroup.kill
# on the run's own scope. Otherwise nothing here signals, pauses, or writes into the run. The transcript
# copy is machine-local (collect_run.sh still collects the real one).
set -uo pipefail
. "$(dirname "$0")/../lab_env.sh" || exit 1   # to the records root, wherever this was started (tools/lab_env.sh)
. tools/runner/paths.sh
AS=tools/runner/as_runner.sh
D="${1:?usage: watch_run.sh runs/NNN-slug}"; D="${D%/}"
J="$D/run/target.json"; [ -f "$J" ] || { echo "no $J" >&2; exit 1; }
WS=$(python3 -c "import json;print(json.load(open('$J'))['workspace'])")
N=$(basename "$D" | cut -c1-3)
SLUG=$(slug_of "$WS")
EVERY=${A2B_MONITOR_SECS:-60}
ST="${A2B_MONITOR_STATE:-$HOME/.local/state/a2b-monitor}/$N"; mkdir -p "$ST" "$D/run/monitor"
M="$D/run/monitor"; COPY="$ST/transcript.jsonl"; SRC_F="$ST/source"
[ -f "$M/progress.tsv" ] || printf 'epoch\tstate\trecords\ttool_calls\tsince_record_min\tcpu_cores\tbuild_calls\tbuild_failed\tprogress_events\tsince_progress_min\tws_changed\tws_bazel\tws_states_2h\tws_revisits_2h\tcompactions\tflags\n' > "$M/progress.tsv"
[ -f "$M/ws.tsv" ] || printf 'epoch\tstate_hash\tbazel_state_hash\tchanged_paths\tbazel_files_changed\thead\tpartial\tseconds\n' > "$M/ws.tsv"
touch "$COPY"; last_flags=""
SPEC=$(study_field "$D" spec)
read -r STALL_IDLE STALL_NOPROG < <(python3 -c "
import json,sys
try: r=json.load(open(sys.argv[1]))['common'].get('stall_rule') or {}
except Exception: r={}
print(r.get('idle_min',''), r.get('no_progress_min',''))" "$SPEC")
stop_for_stall(){   # $1: the reason stall_rule.py printed
  local scope pids
  scope=$(ls -d /sys/fs/cgroup/user.slice/user-"$(id -u)".slice/user@"$(id -u)".service/a2b.slice/a2b-run-"$(basename "$D")"-*.scope 2>/dev/null | head -1)
  pids=$(for p in $(cat "$scope/cgroup.procs" 2>/dev/null); do
           [ "$(ps -o user= -p "$p" 2>/dev/null)" = runner ] && ps -o args= -p "$p" | grep -q '^claude ' && echo "$p"; done)
  python3 -c 'import json,sys,time; json.dump({"epoch": int(time.time()), "rule": "stall_rule.py", "reason": sys.argv[1], "scope": sys.argv[2], "claude_pids": sys.argv[3].split()}, open(sys.argv[4], "w"), indent=1)' \
    "$1" "$scope" "$pids" "$M/stall.json"
  echo "STALL RULE: stopping $D: $1" >&2
  [ -n "$pids" ] && "$AS" "$RUNNER_HOME" -- kill -TERM $pids
  for _ in $(seq 60); do [ -e "$D/run/finished_at" ] && return; sleep 1; done
  [ -n "$scope" ] && echo 1 > "$scope/cgroup.kill" && echo "STALL RULE: the agent had not exited after 60 s; cgroup.kill on $scope" >&2
}

while :; do
  finished=0; [ -e "$D/run/finished_at" ] && finished=1   # one last sample after the run ends
  now=$(date +%s)
  # 1. transcript: newest session file; restart the copy if Claude Code switched files
  T=$("$AS" "$RUNNER_HOME" -- bash -c 'ls -t -- "$1"/*.jsonl 2>/dev/null | head -1' _ "$RUNNER_PROJECTS/$SLUG" 2>/dev/null)
  if [ -n "$T" ]; then
    [ "$(cat "$SRC_F" 2>/dev/null)" = "$T" ] || { : > "$COPY"; echo "$T" > "$SRC_F"; }
    have=$(stat -c %s "$COPY")
    "$AS" "$RUNNER_HOME" -- tail -c +"$((have + 1))" -- "$T" >> "$COPY" 2>/dev/null
  fi
  # 2. workspace fingerprint
  if fp=$("$AS" "$WS" -- timeout 90 python3 - < tools/monitor/ws_fingerprint.py 2>/dev/null) && [ -n "$fp" ]; then
    python3 -c 'import json,sys; d=json.loads(sys.argv[1]); print("\t".join(map(str,[sys.argv[2],d["state_hash"],d["bazel_state_hash"],d["changed_paths"],d["bazel_files_changed"],d["head"],d["partial"],d["seconds"]])))' "$fp" "$now" >> "$M/ws.tsv"
  fi
  # 3. assess
  python3 tools/monitor/progress.py status "$COPY" --now "$now" --resources "$D/run/resources.tsv" --workspace "$M/ws.tsv" --json > "$M/status.json.tmp" 2>> "$ST/errors.log" \
    && mv "$M/status.json.tmp" "$M/status.json"
  python3 - "$M" <<'PY'
import json, sys
m = sys.argv[1]; s = json.load(open(f"{m}/status.json")); w = s.get("workspace") or {}
row = [s["now"], s["state"], s["records"], s["tool_calls"], s["minutes_since_record"], s["cpu_cores_recent"], s["build_calls"],
       s["build_calls_failed"], s["progress_events"], s["minutes_since_progress"], w.get("changed_paths"), w.get("bazel_files"),
       w.get("distinct_states_2h"), w.get("revisits_2h"), s["compactions"], ",".join(f["flag"] for f in s["flags"])]
open(f"{m}/progress.tsv", "a").write("\t".join("" if v is None else str(v) for v in row) + "\n")
PY
  flags=$(python3 -c 'import json,sys; print(",".join(sorted({f["flag"] for f in json.load(open(sys.argv[1]))["flags"]})))' "$M/status.json" 2>/dev/null)
  if [ "$flags" != "$last_flags" ]; then
    python3 -c 'import json,sys; s=json.load(open(sys.argv[1])); print(json.dumps({"epoch": s["now"], "flags": s["flags"], "state": s["state"], "records": s["records"]}))' "$M/status.json" >> "$M/flags.jsonl"
    last_flags=$flags
  fi
  if [ "$finished" = 0 ] && [ -n "$STALL_IDLE" ] && [ ! -e "$M/stall.json" ] \
     && why=$(python3 tools/monitor/stall_rule.py "$M/progress.tsv" "$STALL_IDLE" "$STALL_NOPROG"); then
    stop_for_stall "$why"
  fi
  [ "$finished" = 1 ] && break
  for _ in $(seq "$EVERY"); do [ -e "$D/run/finished_at" ] && break; sleep 1; done
done
