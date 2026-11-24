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

"""Is a long-running inner agent making progress? Signals from its transcript,
its cgroup's CPU, and (live) its workspace fingerprint.

    python3 tools/monitor/progress.py status  <transcript.jsonl> [--now EPOCH] [--resources run/resources.tsv]
                                              [--workspace ws.tsv] [--json]
    python3 tools/monitor/progress.py replay  runs/NNN-slug [--every 60] [--tsv OUT]
    python3 tools/monitor/progress.py selftest
    python3 tools/monitor/progress.py controls runs/NNN-slug     # planted stall/loop in a real run

`status` is what watch_run.sh calls every minute on the live transcript. `replay`
steps a finished run's transcript and resources.tsv through time as if it were
live, so the detectors can be checked against runs whose outcome is known.
`selftest` runs the planted controls (MOTIONLESS, CYCLING, a busy long build that
must NOT be flagged motionless).

Nothing here acts on a run. Flags are prompts for the outer agent to read the
flagged stretch of transcript and write a note (tools/monitor/README.md). Killing
a run is an intervention and needs a pre-registered rule.

Thresholds are deliberately in one place (THRESH) and recorded in every output,
so a flag can always be traced to the rule that raised it.
"""
import argparse
import hashlib
import json
import os
import re
import sys
from datetime import datetime

THRESH = {
    "motionless_min": 20,        # no transcript record AND cgroup CPU below idle_cores for this long
    "idle_cores": 0.10,
    "waiting_model_min": 15,     # last record is a tool result / user turn, no model output since
    "long_tool_min": 30,         # a foreground tool call still running (informational if CPU is busy)
    "cycle_window_calls": 40,    # among the last N completed tool calls ...
    "cycle_repeats": 5,          # ... the same normalized error lines this many times (first study's healthy max: 3)
    "plateau_min": 90,           # records flowing, but no progress event for this long
    "state_revisits": 3,         # workspace returned to an earlier non-adjacent state this many times
}

BUILD_RE = re.compile(r"\bbazel(isk)?\s+(\S+\s+)*?(build|test|run|aquery|cquery|query)\b|cmake\s+--build|\bninja\b|\bmake\b|\bctest\b|diff\.py")
ERRLINE_RE = re.compile(r"(^ERROR:|\berror:|\bError\b|FAILED|undefined reference|No such file|fatal|Traceback|Exception)", re.M)
TESTS_BAZEL_RE = re.compile(r"Executed (\d+) out of (\d+) tests?: (\d+) tests? pass")
# Calibration (one pilot run): a build tool's GENERIC failure summary carries no information about
# WHICH failure it was, so five unrelated errors shared one signature and read as a cycle. These lines
# are excluded from error signatures; they still mark the call as failed.
GENERIC_ERR_RE = re.compile(r"^(ERROR: Build did NOT complete successfully|ninja: build stopped[:.].*|"
                            r"ERROR: Couldn't start the build|FAILED: Build did NOT complete successfully|"
                            r"(g?make)(\[\d+\])?: \*\*\* \[[^]]*\] Error \d+|"
                            r"ERROR: build interrupted|Error \d+)$")
# Scale-aware progress (two pilot runs: 0 and 3 progress events in ~100 and ~390 build calls).
BAZEL_ACTIONS_RE = re.compile(r"\[(\d[\d,]*) / (\d[\d,]*)\]")
BAZEL_DONE_RE = re.compile(r"INFO: Build completed successfully, (\d[\d,]*) total actions?")
BAZEL_TARGETS_RE = re.compile(r"INFO: Found (\d[\d,]*) targets?")
TESTS_CTEST_RE = re.compile(r"(\d+)% tests passed, (\d+) tests? failed out of (\d+)")


def ts(s):
    return datetime.fromisoformat(s.replace("Z", "+00:00")).timestamp()


def norm(text):
    """Strip what changes between otherwise identical attempts: run ids, hashes, numbers, tmp names."""
    t = re.sub(r"/home/runner/[wt]/\d+", "$RUN", text)
    t = re.sub(r"/tmp/[\w.-]+", "/tmp/X", t)
    t = re.sub(r"\b[0-9a-f]{7,64}\b", "H", t)
    t = re.sub(r"\d+", "#", t)
    return re.sub(r"\s+", " ", t).strip()


def sig(s):
    return hashlib.sha1(s.encode()).hexdigest()[:10]


def result_text(rec):
    out = []
    for c in rec.get("message", {}).get("content", []) if isinstance(rec.get("message", {}).get("content"), list) else []:
        if c.get("type") == "tool_result":
            v = c.get("content")
            if isinstance(v, list):
                out.extend(x.get("text", "") for x in v if isinstance(x, dict))
            elif isinstance(v, str):
                out.append(v)
    return "\n".join(out)


def parse(lines):
    """Transcript records -> events. Tolerates a torn last line (live file)."""
    recs = []
    for l in lines:
        try:
            recs.append(json.loads(l))
        except Exception:
            pass
    uses, calls, bg_launched, bg_done = {}, [], {}, set()
    times, assistant_times, compactions, api_errors = [], [], 0, 0
    last_kind = None
    for r in recs:
        t = r.get("timestamp")
        if not t:
            continue
        e = ts(t)
        typ = r.get("type")
        if typ == "system" and r.get("subtype") == "compact_boundary" or r.get("isCompactSummary"):
            compactions += 1
        if typ == "system" and r.get("subtype") == "api_error":
            api_errors += 1
        if typ == "queue-operation" and "<task-notification>" in str(r.get("content", "")):
            m = re.search(r"<task-id>([^<]+)</task-id>", r["content"])
            if m and r.get("operation") == "enqueue":
                bg_done.add(m.group(1))
        if typ not in ("assistant", "user"):
            continue
        times.append(e)
        if typ == "assistant":
            assistant_times.append(e)
            last_kind = "assistant"
            for c in r.get("message", {}).get("content", []) or []:
                if c.get("type") == "tool_use":
                    uses[c["id"]] = (e, c.get("name"), c.get("input") or {})
        else:
            last_kind = "user"
            content = r.get("message", {}).get("content")
            if not isinstance(content, list):
                continue
            for c in content:
                if c.get("type") != "tool_result" or c.get("tool_use_id") not in uses:
                    continue
                t0, name, inp = uses[c["tool_use_id"]]
                tur = r.get("toolUseResult") if isinstance(r.get("toolUseResult"), dict) else {}
                bgid = tur.get("backgroundTaskId") or (tur.get("agentId") if tur.get("isAsync") else None)
                if bgid:
                    bg_launched[bgid] = (e, name, (inp.get("command") or inp.get("description") or "")[:200])
                text = result_text(r)
                cmd = inp.get("command") or inp.get("file_path") or inp.get("pattern") or json.dumps(inp)[:300]
                errs = sorted({norm(l) for l in text.splitlines()
                               if ERRLINE_RE.search(l) and not GENERIC_ERR_RE.match(l.strip())})[:20]
                failed = bool(c.get("is_error")) or bool(errs)
                ev = {"id": c["tool_use_id"], "t0": t0, "t1": e, "name": name, "cmd": cmd[:300], "is_error": bool(c.get("is_error")),
                      "timed_out": bool(tur.get("timedOutAfterMs")), "background": bool(bgid),
                      "err_lines": sum(1 for l in text.splitlines() if ERRLINE_RE.search(l)), "signature": sig(norm(f"{name} {cmd}")) + ":" + (sig("\n".join(errs)) if failed else "ok"),
                      # Agents rarely repeat a command verbatim (pipes, greps and tails change), so a
                      # cycle is keyed on the normalized error lines alone.
                      "error_sig": sig("\n".join(errs)) if errs else None,
                      "build": name == "Bash" and bool(BUILD_RE.search(cmd))}
                m = TESTS_BAZEL_RE.findall(text)
                if m:
                    ev["tests_passed"] = max(int(x[2]) for x in m)
                m = TESTS_CTEST_RE.findall(text)
                if m:
                    ev["tests_passed"] = max(ev.get("tests_passed", 0), max(int(x[2]) - int(x[1]) for x in m))
                # How far a build got, for projects too big to finish in one call.
                n = [int(x[0].replace(",", "")) for x in BAZEL_ACTIONS_RE.findall(text)]
                d = [int(x.replace(",", "")) for x in BAZEL_DONE_RE.findall(text)]
                if n or d:
                    ev["actions_done"] = max(n + d)
                t = [int(x.replace(",", "")) for x in BAZEL_TARGETS_RE.findall(text)]
                if t:
                    ev["targets_found"] = max(t)
                calls.append(ev)
    done_ids = {c["id"] for c in calls}
    in_flight = [(uses[k][0], uses[k][1], (uses[k][2].get("command") or "")[:200]) for k in uses if k not in done_ids]
    return {"records": len(recs), "times": times, "assistant_times": assistant_times, "calls": calls,
            "in_flight": in_flight, "bg_outstanding": {k: v for k, v in bg_launched.items() if k not in bg_done},
            "bg_launched": len(bg_launched), "compactions": compactions, "api_errors": api_errors, "last_kind": last_kind}


def progress_events(calls, ws=()):
    """Times at which the agent demonstrably got further: a build-like command that failed
    before now succeeds, a new minimum of error lines on a repeated build command, a new
    maximum of tests passing, or — on a large project, where a build may never finish inside one
    call — a new maximum of build actions completed, targets found, or Bazel files written."""
    out, best_err, best_tests, last_fail = [], {}, -1, set()
    best_actions = best_targets = -1
    for c in calls:
        if not c["build"]:
            continue
        key = c["signature"].split(":")[0]
        failed = c["is_error"] or c["err_lines"] > 0
        if not failed and key in last_fail:
            out.append((c["t1"], "fixed: " + c["cmd"][:80])); last_fail.discard(key)
        elif failed:
            if key in best_err and c["err_lines"] < best_err[key]:
                out.append((c["t1"], f"fewer errors ({best_err[key]} -> {c['err_lines']}): " + c["cmd"][:60]))
            best_err[key] = min(best_err.get(key, 10**9), c["err_lines"]); last_fail.add(key)
        if c.get("tests_passed", -1) > best_tests:
            best_tests = c["tests_passed"]; out.append((c["t1"], f"tests passing: {best_tests}"))
        if c.get("actions_done", -1) > best_actions:
            best_actions = c["actions_done"]; out.append((c["t1"], f"build actions completed: {best_actions:,}"))
        if c.get("targets_found", -1) > best_targets:
            best_targets = c["targets_found"]; out.append((c["t1"], f"targets found by bazel: {best_targets:,}"))
    # The workspace itself: more Bazel files written than ever before is progress no build output shows.
    best_files = -1
    for (e, _h, _bh, _changed, bazel_files) in ws:
        if bazel_files > best_files:
            best_files = bazel_files
            if best_files > 0:
                out.append((e, f"bazel files in the workspace: {best_files}"))
    return sorted(out)


def cpu_cores(resources, now, minutes):
    """Average cores over the last `minutes`, from run_capped.sh's resources.tsv rows (epoch, cpu_usec)."""
    rows = [r for r in resources if r[0] <= now]
    if len(rows) < 2:
        return None
    start = [r for r in rows if r[0] <= now - minutes * 60]
    a = start[-1] if start else rows[0]
    b = rows[-1]
    return (b[1] - a[1]) / 1e6 / max(1, b[0] - a[0])


def read_resources(path):
    out = []
    try:
        for l in open(path).read().splitlines()[1:]:
            f = l.split("\t")
            if len(f) > 3 and f[0] and f[3]:
                out.append((int(f[0]), int(f[3])))
    except OSError:
        pass
    return out


def read_workspace(path):
    """watch_run.sh's ws.tsv: epoch, state_hash, bazel_state_hash, changed, bazel_files."""
    out = []
    try:
        for l in open(path).read().splitlines()[1:]:
            f = l.split("\t")
            if len(f) >= 5:
                out.append((int(f[0]), f[1], f[2], int(f[3] or 0), int(f[4] or 0)))
    except OSError:
        pass
    return out


def state_revisits(ws, now, window_min=120):
    """A→…→A: returns to a state seen earlier with a different state in between."""
    seq = [h for (e, h, *_rest) in ws if now - window_min * 60 <= e <= now and h]
    dedup = [h for i, h in enumerate(seq) if i == 0 or h != seq[i - 1]]
    seen, rev = set(), 0
    for i, h in enumerate(dedup):
        if h in seen:
            rev += 1
        seen.add(h)
    return rev, len(set(dedup))


def assess(p, now, resources=(), ws=()):
    th = THRESH
    last = p["times"][-1] if p["times"] else None
    quiet_min = (now - last) / 60 if last else None
    cores_quiet = cpu_cores(resources, now, max(1, min(th["motionless_min"], quiet_min or 1))) if resources else None
    calls = [c for c in p["calls"] if c["t1"] <= now]
    recent = calls[-th["cycle_window_calls"]:]
    counts = {}
    for c in recent:
        if c["error_sig"]:
            counts[c["error_sig"]] = counts.get(c["error_sig"], 0) + 1
    worst = max(counts.items(), key=lambda kv: kv[1]) if counts else (None, 0)
    prog = [e for e in progress_events(calls, ws) if e[0] <= now]
    last_prog = prog[-1][0] if prog else (p["times"][0] if p["times"] else now)
    in_flight = [f for f in p["in_flight"] if f[0] <= now] if now >= (last or 0) else []
    long_tool = max(((now - f[0]) / 60, f[1], f[2]) for f in in_flight) if in_flight else None
    rev, nstates = state_revisits(ws, now) if ws else (0, 0)

    flags = []
    if quiet_min is not None and quiet_min >= th["motionless_min"] and cores_quiet is not None and cores_quiet < th["idle_cores"]:
        flags.append({"flag": "MOTIONLESS", "evidence": f"no transcript record for {quiet_min:.0f} min; cgroup CPU {cores_quiet:.2f} cores",
                      "outstanding_background": len(p["bg_outstanding"])})
    if quiet_min is not None and p["last_kind"] == "user" and quiet_min >= th["waiting_model_min"] and not in_flight:
        flags.append({"flag": "WAITING_MODEL", "evidence": f"last record is a tool result/user turn, {quiet_min:.0f} min ago"})
    if long_tool and long_tool[0] >= th["long_tool_min"]:
        flags.append({"flag": "LONG_TOOL", "evidence": f"{long_tool[1]} running {long_tool[0]:.0f} min: {long_tool[2][:120]}",
                      "cpu_cores": None if cores_quiet is None else round(cores_quiet, 2)})
    ex = [c for c in recent if c["error_sig"] == worst[0]] if worst[0] else []
    # Repeats with a progress event in between (fewer errors, a fix, more tests) are iteration, not a cycle.
    # Only the latest cycle_repeats occurrences count: progress before them is not progress within the loop.
    if worst[1] >= th["cycle_repeats"] and not any(e[0] >= ex[-th["cycle_repeats"]]["t1"] for e in prog):
        flags.append({"flag": "CYCLING", "evidence": f"the same error lines {worst[1]}x in the last {len(recent)} calls, no progress event since the first",
                      "example": ex[-1]["cmd"][:160], "signature": worst[0]})
    if rev >= th["state_revisits"] and (now - last_prog) / 60 >= 45:
        flags.append({"flag": "CYCLING", "evidence": f"workspace returned to an earlier state {rev}x in 2 h ({nstates} distinct states), no progress event for {(now - last_prog) / 60:.0f} min"})
    if quiet_min is not None and quiet_min < th["motionless_min"] and (now - last_prog) / 60 >= th["plateau_min"]:
        flags.append({"flag": "PLATEAU", "evidence": f"active, but no progress event for {(now - last_prog) / 60:.0f} min"})

    state = ("motionless" if any(f["flag"] == "MOTIONLESS" for f in flags) else
             "tool_running" if in_flight else
             "background_wait" if p["bg_outstanding"] and (quiet_min or 0) >= 2 else
             "waiting_model" if p["last_kind"] == "user" and (quiet_min or 0) >= 2 else "active")
    return {
        "now": int(now), "state": state, "flags": flags,
        "records": p["records"], "tool_calls": len(calls),
        "minutes_since_record": None if quiet_min is None else round(quiet_min, 1),
        "cpu_cores_recent": None if cores_quiet is None else round(cores_quiet, 2),
        "in_flight": [{"minutes": round((now - f[0]) / 60, 1), "tool": f[1], "command": f[2][:160]} for f in in_flight],
        "background_outstanding": [{"id": k, "minutes": round((now - v[0]) / 60, 1), "what": v[2][:120]} for k, v in p["bg_outstanding"].items()],
        "build_calls": sum(1 for c in calls if c["build"]),
        "build_calls_failed": sum(1 for c in calls if c["build"] and (c["is_error"] or c["err_lines"])),
        "tool_timeouts": sum(1 for c in calls if c["timed_out"]),
        "progress_events": len(prog), "last_progress": prog[-1][1] if prog else None,
        "minutes_since_progress": round((now - last_prog) / 60, 1),
        "top_failing_signature": {"signature": worst[0], "count": worst[1]} if worst[0] else None,
        "workspace": {"distinct_states_2h": nstates, "revisits_2h": rev, "changed_paths": ws[-1][3] if ws else None,
                      "bazel_files": ws[-1][4] if ws else None} if ws else None,
        "compactions": p["compactions"], "api_errors": p["api_errors"], "thresholds": THRESH,
    }


def cmd_status(a):
    p = parse(open(a.transcript, errors="replace"))
    now = a.now or datetime.now().timestamp()
    out = assess(p, now, read_resources(a.resources) if a.resources else (), read_workspace(a.workspace) if a.workspace else ())
    print(json.dumps(out, indent=None if a.json else 2))


def replay(run, every=60):
    t = os.path.join(run, "run", "transcript.jsonl")
    p = parse(open(t, errors="replace"))
    res = read_resources(os.path.join(run, "run", "resources.tsv"))
    if not p["times"]:
        return []
    start, end = p["times"][0], max(p["times"][-1], res[-1][0] if res else 0)
    rows, now = [], start
    while now <= end:
        # the transcript as it was at `now`: only records written by then
        q = dict(p)
        q["times"] = [x for x in p["times"] if x <= now]
        q["calls"] = [c for c in p["calls"] if c["t1"] <= now]
        q["in_flight"] = [(c["t0"], c["name"], c["cmd"]) for c in p["calls"] if c["t0"] <= now < c["t1"]] + [f for f in p["in_flight"] if f[0] <= now]
        q["bg_outstanding"] = {}
        q["last_kind"] = "user" if q["calls"] and q["times"] and q["calls"][-1]["t1"] == q["times"][-1] else "assistant"
        rows.append(assess(q, now, res))
        now += every
    return rows


def cmd_replay(a):
    rows = replay(a.run, a.every)
    flags = {}
    for r in rows:
        for f in r["flags"]:
            flags.setdefault(f["flag"], []).append(r["now"])
    summary = {"run": os.path.basename(a.run.rstrip("/")), "samples": len(rows),
               "flags": {k: {"samples": len(v), "first_minute": round((v[0] - rows[0]["now"]) / 60)} for k, v in flags.items()},
               "states": {s: sum(1 for r in rows if r["state"] == s) for s in {r["state"] for r in rows}},
               # how close a run came to each threshold: calibration data for THRESH
               "max": {"minutes_since_record": max((r["minutes_since_record"] or 0) for r in rows),
                       "minutes_since_progress": max(r["minutes_since_progress"] for r in rows),
                       "failing_signature_repeats": max(((r["top_failing_signature"] or {}).get("count", 0)) for r in rows),
                       "tool_running_min": max((max((f["minutes"] for f in r["in_flight"]), default=0)) for r in rows)},
               "progress_events": rows[-1]["progress_events"] if rows else 0, "build_calls": rows[-1]["build_calls"] if rows else 0}
    if a.tsv:
        with open(a.tsv, "w") as f:
            f.write("minute\tstate\trecords\tcpu\tsince_record\tsince_progress\tflags\n")
            for r in rows:
                f.write(f"{round((r['now'] - rows[0]['now']) / 60)}\t{r['state']}\t{r['records']}\t{r['cpu_cores_recent']}\t{r['minutes_since_record']}\t{r['minutes_since_progress']}\t{','.join(x['flag'] for x in r['flags'])}\n")
    print(json.dumps(summary))


def cmd_selftest(_a):
    """Planted controls. Each must produce exactly the expected verdict."""
    def rec(t, typ, **kw):
        return json.dumps({"type": typ, "timestamp": datetime.fromtimestamp(t).astimezone().isoformat(), **kw})

    def call(t, i, cmd, out, err):
        return [rec(t, "assistant", message={"content": [{"type": "tool_use", "id": f"u{i}", "name": "Bash", "input": {"command": cmd}}]}),
                rec(t + 20, "user", message={"content": [{"type": "tool_result", "tool_use_id": f"u{i}", "is_error": err, "content": out}]})]
    T0, ok = 1_800_000_000, True
    busy_cpu = [(T0 + s, s * 8_000_000) for s in range(0, 7200, 5)]       # 8 cores throughout
    idle_cpu = [(T0 + s, min(s, 600) * 8_000_000) for s in range(0, 7200, 5)]  # busy 10 min, then idle

    def check(name, cond):
        nonlocal ok
        print(("ok    " if cond else "FAIL  ") + name); ok &= cond

    # 1. healthy: steady calls, errors falling to zero -> no flags
    lines = []
    for i in range(30):
        n = max(0, 10 - i)
        lines += call(T0 + i * 120, i, "bazel build //...", ("ERROR: x\n" * n) or "INFO: Build completed successfully", n > 0)
    r = assess(parse(lines), T0 + 30 * 120 + 60, busy_cpu)
    check("healthy run: no flags", r["flags"] == [])
    # 2. motionless: calls stop at 10 min, CPU idle, now = 45 min
    r = assess(parse(lines[:10]), T0 + 45 * 60, idle_cpu)
    check("motionless: MOTIONLESS raised", any(f["flag"] == "MOTIONLESS" for f in r["flags"]))
    # 3. busy long build: a foreground tool call running 40 min with 8 cores -> LONG_TOOL, not MOTIONLESS
    lb = lines[:10] + [rec(T0 + 600, "assistant", message={"content": [{"type": "tool_use", "id": "long", "name": "Bash", "input": {"command": "cmake --build build -j16"}}]})]
    r = assess(parse(lb), T0 + 600 + 40 * 60, busy_cpu)
    fl = {f["flag"] for f in r["flags"]}
    check("busy long build: LONG_TOOL, not MOTIONLESS", "LONG_TOOL" in fl and "MOTIONLESS" not in fl)
    # 4. cycling: the same failing build with the same error (numbers differ) 6 times, edits between
    cyc = []
    for i in range(6):
        cyc += call(T0 + i * 200, 100 + i, f"bazel build //src:lib{i % 1}", f"ERROR: /home/runner/w/0{40+i}/x/BUILD:{12+i}: undefined reference to `foo'", True)
        cyc += call(T0 + i * 200 + 60, 200 + i, "sed -i s/a/b/ BUILD", "", False)
    r = assess(parse(cyc), T0 + 6 * 200 + 100, busy_cpu)
    check("cycling: CYCLING raised", any(f["flag"] == "CYCLING" for f in r["flags"]))
    # 5. iteration with different errors each time is not a cycle
    it = []
    for i in range(6):
        it += call(T0 + i * 200, 300 + i, "bazel build //...", f"ERROR: missing header h{chr(97 + i)}.h", True)
    r = assess(parse(it), T0 + 6 * 200 + 100, busy_cpu)
    check("varied errors: no CYCLING", not any(f["flag"] == "CYCLING" for f in r["flags"]))
    # 6. workspace A->B->A->B->A with no progress for an hour -> CYCLING
    ws = [(T0 + m * 60, "AB"[m // 10 % 2], "x", 3, 1) for m in range(0, 120)]
    r = assess(parse(lines[:4]), T0 + 119 * 60, busy_cpu, ws)
    check("workspace state revisits: CYCLING raised", any("workspace returned" in f["evidence"] for f in r["flags"]))
    print("selftest:", "PASS" if ok else "FAIL")
    return 0 if ok else 1


def cmd_controls(a):
    """Planted controls on a REAL finished run: the detectors must stay quiet on the run as
    recorded, and fire when a stall or a loop is planted into its real transcript."""
    t = os.path.join(a.run, "run", "transcript.jsonl")
    lines = open(t, errors="replace").read().splitlines()
    res = read_resources(os.path.join(a.run, "run", "resources.tsv"))
    p = parse(lines)
    mid = p["times"][len(p["times"]) // 2]
    ok = True

    def check(name, cond):
        nonlocal ok
        print(("ok    " if cond else "FAIL  ") + name); ok &= cond
    end = p["times"][-1]
    check("as recorded, at the end: no flags", assess(p, end, res)["flags"] == [])
    # stall: the transcript stops at mid-run, CPU flat from there on, observed 25 min later
    cut = [l for l in lines if not (json.loads(l).get("timestamp") and ts(json.loads(l)["timestamp"]) > mid)]
    flat = [(e, c) for e, c in res if e <= mid] + [(int(mid) + k * 5, [c for e, c in res if e <= mid][-1]) for k in range(1, 400)]
    check("stall planted at mid-run: MOTIONLESS", any(f["flag"] == "MOTIONLESS" for f in assess(parse(cut), mid + 25 * 60, flat)["flags"]))
    # same stall but CPU busy (a long silent build): must not be MOTIONLESS
    busy = [(e, c) for e, c in res if e <= mid] + [(int(mid) + k * 5, [c for e, c in res if e <= mid][-1] + k * 5 * 8_000_000) for k in range(1, 400)]
    check("silent but CPU busy: not MOTIONLESS", not any(f["flag"] == "MOTIONLESS" for f in assess(parse(cut), mid + 25 * 60, busy)["flags"]))
    # loop: append 5 copies of the run's own first failing call with its real error output
    fail = next((c for c in p["calls"] if c["error_sig"]), None)
    if fail:
        recs = [json.loads(l) for l in lines]
        use = next(r for r in recs if r.get("type") == "assistant" and any(c.get("id") == fail["id"] for c in r["message"].get("content", []) or []))
        out = next(r for r in recs if r.get("type") == "user" and isinstance(r.get("message", {}).get("content"), list)
                   and any(c.get("tool_use_id") == fail["id"] for c in r["message"]["content"]))
        extra = []
        for k in range(5):
            u, o = json.loads(json.dumps(use)), json.loads(json.dumps(out))
            t0 = end + 60 + k * 120
            u["timestamp"] = datetime.fromtimestamp(t0).astimezone().isoformat(); o["timestamp"] = datetime.fromtimestamp(t0 + 30).astimezone().isoformat()
            for c in u["message"]["content"]:
                if c.get("id") == fail["id"]:
                    c["id"] = f"planted{k}"
            u["message"]["content"] = [c for c in u["message"]["content"] if c.get("id") == f"planted{k}"]
            o["message"]["content"] = [dict(c, tool_use_id=f"planted{k}") for c in o["message"]["content"] if c.get("tool_use_id") == fail["id"]]
            extra += [json.dumps(u), json.dumps(o)]
        busy2 = res + [(res[-1][0] + k * 5, res[-1][1] + k * 5 * 4_000_000) for k in range(1, 200)]
        r = assess(parse(lines + extra), end + 60 + 5 * 120, busy2)
        check("its first real failure replayed 5x: CYCLING", any(f["flag"] == "CYCLING" for f in r["flags"]))
    print(f"controls {os.path.basename(a.run.rstrip('/'))}:", "PASS" if ok else "FAIL")
    return 0 if ok else 1


def main():
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd", required=True)
    s = sub.add_parser("status"); s.add_argument("transcript"); s.add_argument("--now", type=float)
    s.add_argument("--resources"); s.add_argument("--workspace"); s.add_argument("--json", action="store_true")
    r = sub.add_parser("replay"); r.add_argument("run"); r.add_argument("--every", type=int, default=60); r.add_argument("--tsv")
    sub.add_parser("selftest")
    c = sub.add_parser("controls"); c.add_argument("run")
    a = ap.parse_args()
    return {"status": cmd_status, "replay": cmd_replay, "selftest": cmd_selftest, "controls": cmd_controls}[a.cmd](a)


if __name__ == "__main__":
    sys.exit(main() or 0)
