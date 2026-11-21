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

# Machine-wide sampler for one turn or wave of concurrent runs.
#
#   tools/wave/sampler.sh <wave-dir>        # runs until <wave-dir>/.stop exists
#
# Every A2B_SAMPLE_SECS (default 5) appends a row to <wave-dir>/host.tsv:
#   a2b.slice (all runs together): memory.current, swap, cpu usage, throttled
#     usec and nr_throttled (cpu.stat), cumulative pressure-stall totals
#     (cpu/memory/io, some/full)
#   the host: /proc/pressure/{cpu,memory,io} "some" totals, MemAvailable, load1,
#     disk read/write sectors and free GB for $HOME's disk, network rx/tx bytes
#     (all interfaces but lo)
# Slice memory.peak is a lifetime value (it includes earlier runs and tests), so
# the peak for this wave is the maximum sampled memory.current.
#
# HOST-SAFETY ABORT, automatic: if MemAvailable stays below 2 GiB for 60 s,
# or free disk falls below 50 GB, the sampler writes <wave-dir>/abort.json and
# kills everything in a2b.slice (cgroup.kill). That is the only intervention the
# pre-registration allows, and a script applies it faster than the outer agent.
# A2B_ABORT_MEM_KB / A2B_ABORT_DISK_GB / A2B_ABORT_SECS override, for controls.
set -uo pipefail
W="${1:?usage: sampler.sh <wave-dir>}"; W="${W%/}"; mkdir -p "$W"
EVERY=${A2B_SAMPLE_SECS:-5}
ABORT_MEM_KB=${A2B_ABORT_MEM_KB:-2097152}; ABORT_DISK_GB=${A2B_ABORT_DISK_GB:-50}; ABORT_SECS=${A2B_ABORT_SECS:-60}
SL="/sys/fs/cgroup/user.slice/user-$(id -u).slice/user@$(id -u).service/a2b.slice"
DEV=$(lsblk -no PKNAME "$(df --output=source "$HOME" | tail -1)" 2>/dev/null | head -1)
TSV="$W/host.tsv"

tot(){ awk -v k="$2" '$1==k{sub("total=","",$5); print $5}' "$1" 2>/dev/null; }
stat(){ awk -v k="$2" '$1==k{print $2}' "$1" 2>/dev/null; }
net(){ local rx=0 tx=0 i; for i in /sys/class/net/*; do [ "$(basename "$i")" = lo ] && continue
         rx=$((rx + $(cat "$i/statistics/rx_bytes"))); tx=$((tx + $(cat "$i/statistics/tx_bytes"))); done; echo "$rx $tx"; }

[ -d "$SL" ] || { echo "sampler: no $SL (tools/caps/install_slice.sh)" >&2; exit 1; }
printf 'epoch\tslice_mem\tslice_swap\tslice_cpu_usec\tslice_throttled_usec\tslice_cpu_some\tslice_cpu_full\tslice_mem_some\tslice_mem_full\tslice_io_some\tslice_io_full\thost_cpu_some\thost_mem_some\thost_io_some\thost_mem_avail_kb\tload1\tdisk_rd\tdisk_wr\tdisk_free_gb\tnet_rx\tnet_tx\tslice_oom_kill\tslice_nr_throttled\tslice_period_usec\tslice_anon_shmem\n' > "$TSV"
low_since=""
while [ ! -e "$W/.stop" ]; do
  now=$(date +%s)
  avail=$(awk '/^MemAvailable/{print $2}' /proc/meminfo)
  free=$(df -BG --output=avail "$HOME" | tail -1 | tr -dc 0-9)
  read -r rd wr < <(awk -v d="$DEV" '$3==d{print $6, $10}' /proc/diskstats)
  read -r rx tx < <(net)
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$now" \
    "$(cat "$SL/memory.current")" "$(cat "$SL/memory.swap.current" 2>/dev/null)" \
    "$(stat "$SL/cpu.stat" usage_usec)" "$(stat "$SL/cpu.stat" throttled_usec)" \
    "$(tot "$SL/cpu.pressure" some)" "$(tot "$SL/cpu.pressure" full)" \
    "$(tot "$SL/memory.pressure" some)" "$(tot "$SL/memory.pressure" full)" \
    "$(tot "$SL/io.pressure" some)" "$(tot "$SL/io.pressure" full)" \
    "$(tot /proc/pressure/cpu some)" "$(tot /proc/pressure/memory some)" "$(tot /proc/pressure/io some)" \
    "$avail" "$(cut -d' ' -f1 /proc/loadavg)" "${rd:-}" "${wr:-}" "$free" "$rx" "$tx" \
    "$(stat "$SL/memory.events" oom_kill)" "$(stat "$SL/cpu.stat" nr_throttled)" "$(cut -d' ' -f2 "$SL/cpu.max")" \
    "$(awk '$1=="anon"||$1=="shmem"{s+=$2} END{print s+0}' "$SL/memory.stat")" >> "$TSV"

  reason=""
  if [ "$avail" -lt "$ABORT_MEM_KB" ]; then
    low_since=${low_since:-$now}; [ $((now - low_since)) -ge "$ABORT_SECS" ] && reason="MemAvailable ${avail} kB < ${ABORT_MEM_KB} kB for $((now - low_since)) s"
  else low_since=""; fi
  [ "$free" -lt "$ABORT_DISK_GB" ] && reason="free disk ${free} GB < ${ABORT_DISK_GB} GB"
  if [ -n "$reason" ] && [ ! -e "$W/abort.json" ]; then
    printf '{"epoch": %s, "reason": "%s", "action": "cgroup.kill on a2b.slice"}\n' "$now" "$reason" > "$W/abort.json"
    echo "sampler: HOST-SAFETY ABORT: $reason" >&2
    echo 1 > "$SL/cgroup.kill"
  fi
  for _ in $(seq $((EVERY * 2))); do [ -e "$W/.stop" ] && break; sleep 0.5; done
done
rm -f "$W/.stop"
