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

# Run a command in its own resource-capped cgroup, sample its usage, and record
# exact per-run peaks.
#
#   tools/run_capped.sh <run-dir> -- <command> [args...]
#
# Limits (env, with defaults):
#   A2B_MEM_MAX=24G  A2B_SWAP_MAX=4G  A2B_CPU_QUOTA=1600%  A2B_TASKS_MAX=8192
#   A2B_CAPS=width1  -> the whole slice, for a run alone (the slice's caps: tools/lab_setting.sh slice-caps)
#   A cap larger than the slice's is lowered to the slice's, and the record shows the lowered value.
#   A2B_SAMPLE_SECS=5
# Every run's scope lives under a2b.slice, which caps ALL runs together
# (the operator's settings, installed by tools/caps/install_slice.sh), so a batch of
# runs cannot starve the machine.
#
# Writes to <run-dir>/run/:
#   resources.tsv   time series, one row per sample: the run's cgroup
#                   (memory, swap, cpu, pids) and the whole machine (available
#                   memory, load, disk I/O, free disk). Disk I/O is machine-wide,
#                   because the io controller is not delegated to user cgroups.
#                   The last five columns are the run cgroup's cumulative
#                   pressure-stall totals (µs; cpu/memory/io.pressure), so the
#                   stall in any window is a difference of two rows.
#   resources.json  limits, exact peaks from the kernel (memory.peak, pids.peak,
#                   cpu.stat, memory.events incl. oom_kill), pressure stall
#                   (PSI) over the whole run, wall time, and any
#                   processes still alive after the command exited (Bazel
#                   servers, stray daemons), which are recorded and then
#                   terminated.
#
# Works for commands that `sudo -u` to another user: sudo's PAM stack here
# (common-session-noninteractive) does not include pam_systemd, so children
# stay in this cgroup. See SECURITY.md.
# ⚠ EDITING: runs for hours; replace atomically (write a new file, rename), never in place.
set -uo pipefail
D="${1:?usage: run_capped.sh <run-dir> -- <command...>}"; D="${D%/}"; shift
[ "${1:-}" = "--" ] && shift
[ $# -gt 0 ] || { echo "no command given" >&2; exit 2; }
mkdir -p "$D/run"

# Presets. default: one of up to 4 concurrent runs. width1: a run alone in the slice gets the whole
# slice, so a large build never fails on a cap that only exists to share the machine. Explicit A2B_*
# values still win. The slice's own caps are the operator's settings (tools/lab_setting.sh slice-caps).
read -r SL_MEM SL_SWAP SL_CPU SL_TASKS < <("$(dirname "$0")/lab_setting.sh" slice-caps) || true
[ -n "${SL_TASKS:-}" ] || { echo "run_capped: the slice's caps could not be read (message above)" >&2; exit 2; }
case "${A2B_CAPS:-default}" in
  default) : ;;
  width1) : "${A2B_MEM_MAX:=$SL_MEM}" "${A2B_SWAP_MAX:=$SL_SWAP}" "${A2B_CPU_QUOTA:=$SL_CPU}" "${A2B_TASKS_MAX:=$SL_TASKS}" ;;
  *) echo "run_capped: unknown A2B_CAPS=${A2B_CAPS}" >&2; exit 2 ;;
esac
MEM=${A2B_MEM_MAX:-24G}; SWAP=${A2B_SWAP_MAX:-4G}; CPU=${A2B_CPU_QUOTA:-1600%}
TASKS=${A2B_TASKS_MAX:-8192}; EVERY=${A2B_SAMPLE_SECS:-5}
# A scope inside the slice cannot have more than the slice, whatever its own cap says. On a machine
# smaller than the defaults assume, lower the cap to the slice's, so that resources.json records the
# limit the run really had.
b(){ numfmt --from=iec "$1" 2>/dev/null || echo 0; }
[ "$(b "$MEM")" -le "$(b "$SL_MEM")" ] || { echo "run_capped: memory cap $MEM lowered to the slice's $SL_MEM" >&2; MEM=$SL_MEM; }
[ "$(b "$SWAP")" -le "$(b "$SL_SWAP")" ] || { echo "run_capped: swap cap $SWAP lowered to the slice's $SL_SWAP" >&2; SWAP=$SL_SWAP; }
[ "${CPU%\%}" -le "${SL_CPU%\%}" ] || { echo "run_capped: CPU cap $CPU lowered to the slice's $SL_CPU" >&2; CPU=$SL_CPU; }
[ "$TASKS" -le "$SL_TASKS" ] || { echo "run_capped: task cap $TASKS lowered to the slice's $SL_TASKS" >&2; TASKS=$SL_TASKS; }
UNIT="a2b-run-$(basename "$D" | tr -c 'A-Za-z0-9-' '-' | sed 's/-*$//')-$(date +%s)"
CG="/sys/fs/cgroup/user.slice/user-$(id -u).slice/user@$(id -u).service/a2b.slice/$UNIT.scope"
EXITF="$D/run/.capped_exit"; rm -f "$EXITF"
TSV="$D/run/resources.tsv"; JSON="$D/run/resources.json"
DEV=$(lsblk -no PKNAME "$(df --output=source "$HOME" | tail -1)" 2>/dev/null | head -1)

# The scope's last process is a sentinel `sleep`, so the cgroup (and its peak
# counters) survives the command, and leftovers can be inspected before exit.
T0=$(date +%s.%N)
# OOMPolicy=continue: systemd's default (stop) tears the whole scope down on an
# OOM kill, taking the sentinel and the peak counters with it. --collect:
# don't leave failed units behind.
systemd-run --user --scope --quiet --collect --slice=a2b.slice --unit="$UNIT" \
  -p OOMPolicy=continue -p MemoryMax="$MEM" -p MemorySwapMax="$SWAP" -p CPUQuota="$CPU" -p TasksMax="$TASKS" \
  bash -c '"$@"; echo $? > "'"$EXITF"'"; exec sleep infinity' _ "$@" &
for _ in $(seq 100); do { [ -d "$CG" ] || [ -f "$EXITF" ]; } && break; sleep 0.1; done
[ -d "$CG" ] || [ -f "$EXITF" ] || { echo "run_capped: cgroup $CG never appeared" >&2; exit 3; }

printf 'epoch\tmem_bytes\tswap_bytes\tcpu_usec\tpids\tsys_mem_avail_kb\tload1\tdisk_rd_sectors\tdisk_wr_sectors\tdisk_free_gb\tpsi_cpu_some_usec\tpsi_mem_some_usec\tpsi_mem_full_usec\tpsi_io_some_usec\tpsi_io_full_usec\tmem_anon_shmem_bytes\n' > "$TSV"
# PSI: pressure stall information. "some" = time at least one of the cgroup's
# runnable tasks was waiting for the resource; "full" = time all of them were.
# This is the direct measure of a bottleneck.
psi() { awk -v k="$2" '$1==k{sub("total=","",$5); print $5}' "$CG/$1.pressure" 2>/dev/null; }
sample() {
  local cpu mavail load rd wr
  cpu=$(awk '/^usage_usec/{print $2}' "$CG/cpu.stat" 2>/dev/null)
  mavail=$(awk '/^MemAvailable/{print $2}' /proc/meminfo)
  load=$(cut -d' ' -f1 /proc/loadavg)
  read -r rd wr < <(awk -v d="$DEV" '$3==d{print $6, $10}' /proc/diskstats)
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$(date +%s)" \
    "$(cat "$CG/memory.current" 2>/dev/null)" "$(cat "$CG/memory.swap.current" 2>/dev/null)" \
    "$cpu" "$(cat "$CG/pids.current" 2>/dev/null)" "$mavail" "$load" "${rd:-}" "${wr:-}" \
    "$(df -BG --output=avail "$HOME" | tail -1 | tr -dc 0-9)" \
    "$(psi cpu some)" "$(psi memory some)" "$(psi memory full)" "$(psi io some)" "$(psi io full)" \
    "$(awk '$1=="anon"||$1=="shmem"{s+=$2} END{print s+0}' "$CG/memory.stat" 2>/dev/null)" >> "$TSV"
}
# Sample every $EVERY s, but notice completion within 0.5 s so wall_s is accurate.
next=0
# If the whole scope was killed (the wave sampler's host-safety abort kills
# a2b.slice), no exit file is ever written: the emptied scope is collected and
# its cgroup disappears. Stop waiting then, and record exit 137.
while [ ! -f "$EXITF" ] && [ -d "$CG" ]; do
  [ "$(date +%s)" -ge "$next" ] && { sample; next=$(( $(date +%s) + EVERY )); }
  sleep 0.5
done
sample 2>/dev/null
if [ -f "$EXITF" ]; then RC=$(cat "$EXITF"); else RC=137; echo "run_capped: scope was killed from outside (no exit status); recording 137" >&2; fi
T1=$(date +%s.%N)

# Everything still in the cgroup except the sentinel is a leftover.
SENT=$(pgrep -f -x 'sleep infinity' | while read -r p; do grep -qx "$p" "$CG/cgroup.procs" && echo "$p"; done | head -1)
LEFT=$(grep -vx "${SENT:-none}" "$CG/cgroup.procs" 2>/dev/null || true)
LEFTJSON=$(for p in $LEFT; do ps -o pid=,user=,etimes=,rss=,args= -p "$p" 2>/dev/null; done | python3 -c '
import json,sys
print(json.dumps([dict(zip(["pid","user","elapsed_s","rss_kb","args"], l.strip().split(None,4))) for l in sys.stdin if l.strip()]))')
# Terminate leftovers gracefully, as their OWNER: this script runs as the lab
# owner, who cannot signal the runner's processes (found in the runner e2e test:
# a runner daemon was recorded but survived). cgroup.kill below is the backstop.
if [ -n "$LEFT" ]; then
  for p in $LEFT; do
    u=$(ps -o user= -p "$p" 2>/dev/null | tr -d ' ')
    if [ "$u" = "$(id -un)" ]; then kill -TERM "$p" 2>/dev/null
    elif [ "$u" = runner ]; then "$(dirname "$0")/runner/as_runner.sh" / -- kill -TERM "$p" 2>/dev/null
    fi
  done
  for _ in $(seq 20); do sleep 1; grep -qvx "${SENT:-none}" "$CG/cgroup.procs" 2>/dev/null || break; done
fi

python3 - "$CG" "$JSON" "$UNIT" "$MEM" "$SWAP" "$CPU" "$TASKS" "$RC" "$T0" "$T1" "$LEFTJSON" "$TSV" <<'PY'
import json, sys
cg, out, unit, mem, swap, cpu, tasks, rc, t0, t1, left, tsv = sys.argv[1:]
def kv(name):
    try: return {k: int(v) for k, v in (l.split() for l in open(f"{cg}/{name}"))}
    except OSError: return {}
def one(name):
    try: return int(open(f"{cg}/{name}").read().split()[0])
    except (OSError, ValueError): return None
rows = open(tsv).read().splitlines()[1:]
def period_s():
    try: return int(open(f"{cg}/cpu.max").read().split()[1]) / 1e6
    except (OSError, ValueError, IndexError): return 0.1   # systemd's CPUQuota period default
def busy_wall(threshold_cores=0.5):
    pts = [(int(r.split("\t")[0]), int(r.split("\t")[3])) for r in rows
           if r.split("\t")[0].isdigit() and r.split("\t")[3].isdigit()]
    busy = 0
    for (t0_, c0), (t1_, c1) in zip(pts, pts[1:]):
        if t1_ > t0_ and (c1 - c0) / 1e6 / (t1_ - t0_) >= threshold_cores:
            busy += t1_ - t0_
    return busy
col = lambda i: [int(r.split("\t")[i]) for r in rows if r.split("\t")[i].isdigit()]
avail = col(5); load = [float(r.split("\t")[6]) for r in rows]
cs = kv("cpu.stat"); wall = float(t1) - float(t0)
def pressure(res):
    # The scope's cgroup is new, so its totals cover exactly this run.
    try: lines = dict((l.split()[0], l.split()) for l in open(f"{cg}/{res}.pressure"))
    except OSError: return None
    r = {}
    for k in ("some", "full"):
        if k in lines:
            tot = int(lines[k][4].split("=")[1]) / 1e6
            r[f"{k}_s"] = round(tot, 1)
            r[f"{k}_pct_of_wall"] = round(100 * tot / wall, 2) if wall else None
    return r
json.dump({
  "unit": unit,
  "limits": {"memory_max": mem, "swap_max": swap, "cpu_quota": cpu, "tasks_max": tasks},
  "exit_code": int(rc),
  "wall_s": round(wall, 1),
  "memory_peak_bytes": one("memory.peak"),   # includes page cache
  "memory_nonreclaimable_peak_bytes": max([int(r.split("\t")[15]) for r in rows if len(r.split("\t")) > 15 and r.split("\t")[15].isdigit()], default=None),   # anon+shmem, sampled
  "swap_peak_bytes": one("memory.swap.peak"),
  "pids_peak": one("pids.peak"),
  "cpu_usage_s": round(cs.get("usage_usec", 0) / 1e6, 1),
  "cpu_user_s": round(cs.get("user_usec", 0) / 1e6, 1),
  "cpu_system_s": round(cs.get("system_usec", 0) / 1e6, 1),
  "cpu_avg_cores": round(cs.get("usage_usec", 0) / 1e6 / wall, 2) if wall else None,
  # throttled_usec is summed over CPUs, so it can exceed wall time (a 16-core
  # cap on 24 busy threads: 319 s in 40 s). For "how long did the cap bind",
  # use cpu_cap_bound_s: enforcement periods in which the quota ran out, times
  # the period length.
  "cpu_throttled_s": round(cs.get("throttled_usec", 0) / 1e6, 1),
  "cpu_nr_periods": cs.get("nr_periods"),
  "cpu_nr_throttled": cs.get("nr_throttled"),
  "cpu_cap_bound_s": round(cs.get("nr_throttled", 0) * period_s(), 1),
  # Wall time the run was doing local work: sample intervals averaging >= 0.5
  # cores. The agent's own process idles far below that while waiting on the
  # API; builds and tests, including ones started in the background, exceed it.
  "cpu_busy_wall_s": busy_wall(),
  "memory_events": kv("memory.events"),
  "pressure": {res: pressure(res) for res in ("cpu", "memory", "io")},
  "machine_min_mem_avail_kb": min(avail) if avail else None,
  "machine_max_load1": max(load) if load else None,
  "samples": len(rows),
  "leftover_processes": json.loads(left or "[]"),
  "cgroup_present_at_end": __import__("os").path.isdir(cg),
}, open(out, "w"), indent=2)
PY

# Backstop: kill everything still in the cgroup, whoever owns it (the cgroup is
# delegated to this user, so cgroup.kill needs no privilege), sentinel included.
LEFT3=$(grep -vx "${SENT:-none}" "$CG/cgroup.procs" 2>/dev/null || true)
[ -n "$LEFT3" ] && echo "run_capped: $(echo $LEFT3 | wc -w) process(es) ignored SIGTERM; killed via cgroup.kill" >&2
if [ -w "$CG/cgroup.kill" ]; then echo 1 > "$CG/cgroup.kill"; else kill "$SENT" 2>/dev/null; fi
wait 2>/dev/null
rm -f "$EXITF"
exit "$RC"
