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

# Install the parent cgroup that caps all runs together (SECURITY.md §2). No sudo.
#   tools/caps/install_slice.sh            install, or re-install after changing a setting
#   tools/caps/install_slice.sh --print    show the unit it would install, and change nothing
#
# The caps are the operator's settings A2B_SLICE_MEM_MAX, A2B_SLICE_SWAP_MAX, A2B_SLICE_CPU_QUOTA and
# A2B_SLICE_TASKS_MAX (tools/lab_setting.sh; lab.local.conf.example). Unset, they are worked out from
# this machine: an eighth of its memory (at least 4 GiB) and an eighth of its cores (at least 2) are
# left for everything that is not a run.
set -euo pipefail
LAB=$(cd "$(dirname "$0")/../.." && pwd); DST="$HOME/.config/systemd/user/a2b.slice"
read -r MEM SWAP CPU TASKS < <("$LAB/tools/lab_setting.sh" slice-caps) || true
[ -n "${TASKS:-}" ] || { echo "install_slice: the caps could not be read (message above)" >&2; exit 1; }
unit(){ cat <<EOF
# Parent cgroup for every any2bazel-lab run (tools/run_capped.sh). Caps all runs TOGETHER, so that a
# batch of them cannot starve the rest of the machine. Written by tools/caps/install_slice.sh from the
# lab's settings; change the settings and re-run it, not this file. See SECURITY.md section 2.
[Slice]
MemoryMax=$MEM
MemorySwapMax=$SWAP
CPUQuota=$CPU
TasksMax=$TASKS
EOF
}
if [ "${1:-}" = --print ]; then unit; exit 0; fi
mkdir -p "$(dirname "$DST")"
if [ -e "$DST" ] && ! unit | cmp -s - "$DST"; then
  echo "note: replacing a different $DST (old copy kept as $DST.bak)"; cp "$DST" "$DST.bak"
fi
unit > "$DST.tmp" && chmod 0644 "$DST.tmp" && mv "$DST.tmp" "$DST"
systemctl --user daemon-reload
systemctl --user start a2b.slice
echo "a2b.slice: memory $MEM, swap $SWAP, CPU $CPU, tasks $TASKS (100% of CPU is one core)"
systemctl --user show a2b.slice -p LoadState -p MemoryMax -p CPUQuotaPerSecUSec
