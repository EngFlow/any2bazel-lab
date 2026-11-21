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

"""How an inner agent spent time and calls on things other than the migration, read from its run's records.

    python3 tools/run_habits.py [--json] runs/NNN-slug ...

Per run:

- sleeps: Bash calls containing `sleep N`; their count, the sum and the largest N.
- pgrep_f: Bash calls that wait on `pgrep -f`, which matches the waiting shell's own command line.
- idle_after_work_min: for each Bash call that ran 60 s or more, the time from the run's cgroup last being
  busy (>= 0.5 cores, from run/resources.tsv) to the call returning, summed. A foreground build that ends
  when it ends scores ~0; `sleep 600` after a 30 s build scores ~9.5 min. Needs the sampler; null without it.
- long_calls: Bash calls of 60 s or more, and how many of those were waits on a backgrounded command
  (a sleep, a pgrep or a `kill -0` loop) rather than the work itself.
- jq_detour_calls: calls that check for, install, download or build jq.
- param_file_refusals: tool results in which the toolchain refused `--features=-linker_param_file`
  ("unconditionally implies feature 'linker_param_file'"), i.e. an aquery or build the agent had to redo.
- skill_source_reads: Bash calls that print a skill script's source (cat/sed/head of skills/any2bazel/scripts).

Calls are deduplicated by tool_use id. Timestamps come from the transcript's assistant (call) and user
(result) records.
"""
import datetime
import json
import os
import re
import sys

SLEEP = re.compile(r"\bsleep\s+(\d+(?:\.\d+)?)")
PGREP_F = re.compile(r"\bpgrep\s+(?:-\w*\s+)*-\w*f")
KILL0 = re.compile(r"\bkill\s+-0\b")
JQ = re.compile(r"(?:which|command -v|install|apt-get|apt|dnf|yum|curl|wget|pip3?)\b[^\n|;&]*\bjq\b|\bjq-linux|jqlang/jq")
SKILL_SRC = re.compile(r"\b(?:cat|sed|head|tail|less|awk|nl)\b[^\n]*skills/any2bazel/scripts/\w+\.py")
REFUSAL = "unconditionally implies feature 'linker_param_file'"


def ts(s):
    return datetime.datetime.fromisoformat(s.replace("Z", "+00:00")).timestamp()


def busy_times(path, cores=0.5):
    """Epoch seconds of sampler intervals in which the cgroup used at least `cores` CPUs."""
    if not os.path.exists(path):
        return None
    rows = []
    with open(path) as f:
        head = f.readline().rstrip("\n").split("\t")
        ie, ic = head.index("epoch"), head.index("cpu_usec")
        for line in f:
            p = line.rstrip("\n").split("\t")
            try:
                rows.append((float(p[ie]), float(p[ic])))
            except (ValueError, IndexError):
                continue
    out = []
    for (t0, c0), (t1, c1) in zip(rows, rows[1:]):
        if t1 > t0 and (c1 - c0) / 1e6 / (t1 - t0) >= cores:
            out.append(t1)
    return out


def audit(d):
    calls, results = {}, {}
    refusals = 0
    for line in open(f"{d}/run/transcript.jsonl"):
        try:
            o = json.loads(line)
        except ValueError:
            continue
        c = (o.get("message") or {}).get("content")
        if not isinstance(c, list):
            continue
        for x in c:
            if x.get("type") == "tool_use" and x.get("name") == "Bash" and x["id"] not in calls:
                calls[x["id"]] = (ts(o["timestamp"]), (x.get("input") or {}).get("command", "") or "")
            elif x.get("type") == "tool_result" and x.get("tool_use_id") not in results:
                results[x["tool_use_id"]] = ts(o["timestamp"])
                if REFUSAL in json.dumps(x.get("content")):
                    refusals += 1
    busy = busy_times(f"{d}/run/resources.tsv")
    sleeps, pgrep, jq, src, long_calls, long_waits, idle = [], 0, 0, 0, 0, 0, 0.0
    for cid, (t0, cmd) in calls.items():
        sl = [float(n) for n in SLEEP.findall(cmd)]
        if sl:
            sleeps.append(max(sl) if re.search(r"\b(for|while|until)\b", cmd) else sum(sl))
        if PGREP_F.search(cmd):
            pgrep += 1
        if JQ.search(cmd):
            jq += 1
        if SKILL_SRC.search(cmd):
            src += 1
        t1 = results.get(cid)
        if t1 is None or t1 - t0 < 60:
            continue
        long_calls += 1
        if sl or PGREP_F.search(cmd) or KILL0.search(cmd):
            long_waits += 1
        if busy is not None:
            inside = [b for b in busy if t0 < b <= t1]
            idle += t1 - (inside[-1] if inside else t0)
    return {
        "run": os.path.basename(d.rstrip("/")),
        "bash_calls": len(calls),
        "sleeps": len(sleeps), "sleep_total_s": round(sum(sleeps)), "sleep_max_s": round(max(sleeps, default=0)),
        "pgrep_f": pgrep,
        "long_calls": long_calls, "long_calls_waiting": long_waits,
        "idle_after_work_min": round(idle / 60, 1) if busy is not None else None,
        "jq_detour_calls": jq,
        "param_file_refusals": refusals,
        "skill_source_reads": src,
    }


def main():
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    rows = [audit(d) for d in args]
    if "--json" in sys.argv:
        print(json.dumps(rows, indent=1))
        return
    keys = [k for k in rows[0] if k != "run"] if rows else []
    print("run".ljust(24) + "".join(k.replace("_", " ")[:12].rjust(13) for k in keys))
    for r in rows:
        print(r["run"][:23].ljust(24) + "".join(str(r[k]).rjust(13) for k in keys))


if __name__ == "__main__":
    main()
