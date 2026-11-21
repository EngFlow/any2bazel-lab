#!/usr/bin/env python3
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

"""The stall rule: has a live run been idle, or without progress, long enough to stop it?

    tools/monitor/stall_rule.py runs/NNN-slug/run/monitor/progress.tsv IDLE_MIN NO_PROGRESS_MIN

Prints one line giving the reason and exits 0 when the run should be stopped; prints nothing and exits 1
otherwise. Read-only. The thresholds come from the study's spec (`common.stall_rule`), never from here.

- idle: every sample in the last IDLE_MIN minutes has the run's cgroup below 0.1 CPU cores, the latest
  sample has had no new transcript record for at least IDLE_MIN minutes, and the samples reach back that
  far (a monitor that started late cannot claim a stretch it did not see).
- no progress: the latest sample has had no progress event for at least NO_PROGRESS_MIN minutes.
"""
import sys

IDLE_CORES = 0.1


def main():
    path, idle_min, noprog_min = sys.argv[1], float(sys.argv[2]), float(sys.argv[3])
    rows = []
    for line in open(path):
        f = line.rstrip("\n").split("\t")
        if not f[0].isdigit() or len(f) < 10:
            continue
        try:
            rows.append((int(f[0]), float(f[4] or 0), float(f[5] or 0), float(f[9] or 0)))
        except ValueError:
            continue
    if not rows:
        sys.exit(1)
    now, since_record, _, since_progress = rows[-1]
    window = [r for r in rows if r[0] >= now - idle_min * 60]
    if (since_record >= idle_min and rows[0][0] <= now - idle_min * 60
            and window and all(r[2] < IDLE_CORES for r in window)):
        print(f"idle: no transcript record for {since_record:.0f} min, and the run below {IDLE_CORES} CPU cores "
              f"in all {len(window)} samples of the last {idle_min:.0f} min")
        return
    if since_progress >= noprog_min:
        print(f"no progress: no progress event for {since_progress:.0f} min (limit {noprog_min:.0f})")
        return
    sys.exit(1)


if __name__ == "__main__":
    main()
