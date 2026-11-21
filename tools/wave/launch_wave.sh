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

# Launch a turn or wave: several prepared runs AT ONCE, with the machine-wide
# sampler around them.
#
#   tools/wave/launch_wave.sh --study studies/<study> --id C2 --phase 1 \
#       [--quota-window-start 2026-09-14T09:00] [--note TEXT] runs/NNN-a runs/NNN-b ...
#
# --quota-window-start records, in wave.json and waves.tsv, when the account's current usage window
# began, if you know it: nothing reads it but a person working out afterwards whether a run that
# stopped on a usage limit had a whole window to itself. wave.json also gets
# `operator_reported_desktop_unusable: null`, a place for the operator to write by hand that the
# machine could not be used for anything else during the wave; summarize.py counts a wave so marked
# as one that overran the machine.
#
# Each run must be scaffolded by new_run.sh, have its MANIFEST filled, and not be
# started. All runs in a wave share one arm (the skill is on disk or not for the
# whole machine) and must be on different upstreams (containment refuses a live
# run of the same project anyway).
#
# Each run also gets a progress monitor (tools/monitor/watch_run.sh -> run/monitor/).
# Writes <study>/waves/<id>/: wave.json, host.tsv (sampler.sh), launch-NNN.log, monitor-NNN.log,
# summary.json (summarize.py); appends a row to <study>/waves.tsv.
# Run it in the background: it returns when every run has exited.
#
# Afterwards, per run: tools/runner/collect_run.sh, then re-run
#   python3 tools/wave/summarize.py <study>/waves/<id>
# so the quota and transcript checks are complete. No verification while any
# wave is running (outer-agent load).
set -uo pipefail
. "$(dirname "$0")/../lab_env.sh" || exit 1   # to the records root, wherever this was started (tools/lab_env.sh)
ROOT=$PWD
STUDY=""; ID=""; PHASE=""; QWS=""; NOTE=""; DEFER=""
while [ $# -gt 0 ]; do case "$1" in
  --study) STUDY="${2%/}"; shift 2 ;; --id) ID="$2"; shift 2 ;; --phase) PHASE="$2"; shift 2 ;;
  --quota-window-start) QWS="$2"; shift 2 ;; --note) NOTE="$2"; shift 2 ;;
  --deferred-reason) DEFER="$2"; shift 2 ;;
  -*) echo "unknown option $1" >&2; exit 2 ;; *) break ;;
esac; done
[ -n "$STUDY" ] && [ -n "$ID" ] && [ -n "$PHASE" ] && [ $# -ge 1 ] \
  || { echo "usage: launch_wave.sh --study DIR --id ID --phase N [--quota-window-start ISO] [--note TEXT] runs/NNN-... ..." >&2; exit 2; }
[[ "$PHASE" =~ ^[0-9]+$ ]] || { echo "REFUSING: --phase takes a whole number, got '$PHASE' (nothing was started; the wave id is still free)" >&2; exit 2; }
W="$STUDY/waves/$ID"
[ ! -e "$W" ] || { echo "REFUSING: $W exists (wave ids are never reused)" >&2; exit 1; }

RUNS=(); ARMS=(); UPS=()
for d in "$@"; do
  d="${d%/}"; [ -x "$d/run/launch.sh" ] || { echo "REFUSING: $d has no run/launch.sh" >&2; exit 1; }
  [ ! -e "$d/run/started_at" ] || { echo "REFUSING: $d was already started" >&2; exit 1; }
  grep -q TODO "$d/MANIFEST.md" && { echo "REFUSING: $d/MANIFEST.md still has TODOs" >&2; exit 1; }
  RUNS+=("$d")
  ARMS+=("$(python3 -c "import json;print(json.load(open('$d/run/target.json'))['arm'])")")
  UPS+=("$(python3 -c "import json;print(json.load(open('$d/run/target.json'))['upstream'])")")
done
[ "$(printf '%s\n' "${ARMS[@]}" | sort -u | wc -l)" -eq 1 ] || { echo "REFUSING: mixed arms in one wave: ${ARMS[*]}" >&2; exit 1; }
[ "$(printf '%s\n' "${UPS[@]}" | sort -u | wc -l)" -eq "${#UPS[@]}" ] || { echo "REFUSING: two runs of the same upstream in one wave" >&2; exit 1; }
ARM=${ARMS[0]}
ST=$(tools/install_skill.sh --status)
case "$ARM:$ST" in skill:installed*|no-skill:stashed*) ;; *)
  echo "REFUSING: arm $ARM but skill status is '$ST' (tools/install_skill.sh --stash/--restore)" >&2; exit 1 ;; esac

# The sampler reads the slice's cgroup, which exists only while the slice is active, and the slice is
# inactive after every boot and logout until something starts it. Without this the sampler exited at
# once and the wave ran with no host record and no host-safety abort, unnoticed until the summary.
systemctl --user start a2b.slice 2>/dev/null || true
SLICE_CG="/sys/fs/cgroup/user.slice/user-$(id -u).slice/user@$(id -u).service/a2b.slice"
[ -d "$SLICE_CG" ] || { echo "REFUSING: the slice that caps all runs is not active (no $SLICE_CG): tools/caps/install_slice.sh, then tools/preflight.sh" >&2; exit 1; }

mkdir -p "$W"
# While this launcher lives, the wave is live, also in the seconds before any run has written
# started_at: install_skill.sh reads this and refuses to swap the skill under it.
echo $$ > "$W/.launcher.pid"; trap 'rm -f "$W/.launcher.pid"' EXIT
TOOLS_COMMIT=$(git -C "$A2B_LAB" rev-parse HEAD 2>/dev/null || echo unknown)
[ -z "$(git -C "$A2B_LAB" status --porcelain 2>/dev/null)" ] || TOOLS_COMMIT="$TOOLS_COMMIT-dirty"
A2B_TOOLS_COMMIT="$TOOLS_COMMIT" A2B_SLICE_CAPS="$(tools/lab_setting.sh slice-caps)" python3 - "$W/wave.json" "$ID" "$PHASE" "$ARM" "$QWS" "$NOTE" "${RUNS[@]}" <<'EOF_PY'
import json, os, re, sys, datetime, subprocess
p, wid, phase, arm, qws, note, *runs = sys.argv[1:]
caps = (os.environ.get("A2B_SLICE_CAPS", "").split() + [None] * 4)[:4]
try:
    mem = int(re.search(r"MemTotal:\s+(\d+)", open("/proc/meminfo").read()).group(1)) * 1024
except (OSError, AttributeError):
    mem = None
json.dump({"id": wid, "phase": int(phase), "arm": arm, "runs": runs,
           # what tools/wave/summarize.py measures the wave against: this machine, and the caps on all runs together
           "machine": {"cores": os.cpu_count(), "mem_bytes": mem, "slice_mem_max": caps[0], "slice_swap_max": caps[1],
                       "slice_cpu_quota": caps[2], "slice_tasks_max": caps[3]},
           "quota_window_start": qws or None, "note": note or None,
           "operator_reported_desktop_unusable": None,
           "started_at": datetime.datetime.now().astimezone().isoformat(timespec="seconds"),
           # two repositories: the records root's commit (where this runs), and the tools' own
           "lab_commit": subprocess.run(["git", "rev-parse", "HEAD"], capture_output=True, text=True).stdout.strip(),
           "tools_commit": os.environ.get("A2B_TOOLS_COMMIT") or None},
          open(p, "w"), indent=2)
EOF_PY

tools/wave/sampler.sh "$W" 2> "$W/sampler.log" &
SAMPLER=$!
sleep "${A2B_SAMPLE_SECS:-5}"; sleep 1           # at least one baseline sample before any run starts
if ! kill -0 "$SAMPLER" 2>/dev/null && [ ! -e "$W/abort.json" ]; then   # it must outlive the runs; one that has exited watches nothing
  echo "REFUSING: the host sampler exited before any run started: $(cat "$W/sampler.log" 2>/dev/null)" >&2; exit 1
fi
if [ -e "$W/abort.json" ]; then                  # the host was already unsafe: start nothing
  touch "$W/.stop"; wait "$SAMPLER"; echo "REFUSING: host-safety abort before launch: $(cat "$W/abort.json")" >&2; exit 1
fi

# A run scaffolded for one wave id and launched under another (its first launch was refused, and wave
# ids are never reused) is recorded under the wave it ran in; the id it was scaffolded with is kept.
python3 - "$ID" "${RUNS[@]}" <<'EOF_PY'
import json, sys
sys.path.insert(0, "tools")
from runlib import FIRST_LAB_NAMES, study_of
wid, *runs = sys.argv[1:]
for d in runs:
    p = f"{d}/run/target.json"
    try:
        t = json.load(open(p))
    except (OSError, ValueError):
        continue
    study = study_of(t)
    if study and study.get("wave") != wid:
        if study.get("wave"):
            study["scaffolded_for_wave"] = study["wave"]
        study["wave"] = wid
        t.pop(FIRST_LAB_NAMES["study"], None)   # a run scaffolded before the key had this name: one record, not two
        t["study"] = study
        json.dump(t, open(p, "w"), indent=2)
EOF_PY
echo "wave $ID: launching ${#RUNS[@]} runs at once (arm $ARM)"
PIDS=(); WATCH=()
for d in "${RUNS[@]}"; do
  A2B_WAVE_DIR="$W" "$d/run/launch.sh" > "$W/launch-$(basename "$d" | cut -c1-3).log" 2>&1 &   # launch.sh refuses without it
  PIDS+=($!)
  # Progress monitor (tools/monitor/README.md): read-only, exits after the run's finished_at.
  tools/monitor/watch_run.sh "$d" > "$W/monitor-$(basename "$d" | cut -c1-3).log" 2>&1 &
  WATCH+=($!)
done
RCS=()
for i in "${!PIDS[@]}"; do wait "${PIDS[$i]}"; RCS+=($?); echo "  ${RUNS[$i]}: launch.sh exited ${RCS[$i]}"; done

# Watchers take a final sample after finished_at. A launch that failed before writing
# finished_at (preflight, containment) would leave its watcher looping: stop those.
for i in "${!WATCH[@]}"; do
  [ -e "${RUNS[$i]}/run/finished_at" ] || kill "${WATCH[$i]}" 2>/dev/null
  wait "${WATCH[$i]}" 2>/dev/null
done
sleep "${A2B_SAMPLE_SECS:-5}"; sleep 1           # a trailing sample after the last exit
touch "$W/.stop"; wait "$SAMPLER"

python3 - "$W/wave.json" "${RCS[@]}" <<'EOF_PY'
import json, sys, datetime
p, *rcs = sys.argv[1:]; d = json.load(open(p))
d["ended_at"] = datetime.datetime.now().astimezone().isoformat(timespec="seconds")
d["launch_exit_codes"] = dict(zip(d["runs"], map(int, rcs)))
json.dump(d, open(p, "w"), indent=2)
EOF_PY
[ -f "$STUDY/waves.tsv" ] || printf 'id\tphase\tarm\twidth\truns\tstarted_at\tended_at\tquota_window_start\tabort\tnote\tdeferred_reason\n' > "$STUDY/waves.tsv"
python3 - "$W/wave.json" "$STUDY/waves.tsv" "$W" "${DEFER:-}" <<'EOF_PY'
import json, sys, os
d = json.load(open(sys.argv[1])); w = sys.argv[3]
row = [d["id"], d["phase"], d["arm"], len(d["runs"]), " ".join(os.path.basename(r)[:3] for r in d["runs"]),
       d["started_at"], d["ended_at"], d["quota_window_start"] or "", "yes" if os.path.exists(w + "/abort.json") else "",
       (d["note"] or "").replace("\t", " "),
       # why this wave ran when it did, if a target was deferred to let it through
       (sys.argv[4] if len(sys.argv) > 4 else "").replace("\t", " ")]
open(sys.argv[2], "a").write("\t".join(map(str, row)) + "\n")
EOF_PY
python3 tools/wave/summarize.py "$W"
# 90, 91, 92: the run's own launcher refused (preflight, containment, the wave check) and the agent
# never started. The wave is on record and its id is spent, but it must not read as a wave that ran.
refused=""
for i in "${!RCS[@]}"; do case "${RCS[$i]}" in 90|91|92) refused="$refused ${RUNS[$i]}(${RCS[$i]})" ;; esac; done
if [ -n "$refused" ]; then
  echo "REFUSED AT LAUNCH, the agent never started:$refused. The reason is in $W/launch-NNN.log. Fix it and launch the run again under a new wave id." >&2
  exit 3
fi
echo "next: tools/runner/collect_run.sh for each run, then: python3 tools/wave/summarize.py $W"
