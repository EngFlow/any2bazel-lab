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

"""Where a run's notional cost and wall time went, by activity.

    tools/cost_breakdown.py runs/NNN-slug [runs/MMM-slug ...]      # one table per run
    tools/cost_breakdown.py --json runs/NNN-slug ...

Cost is computed per API call exactly as tools/metrics.py computes it for the whole run (deduplicated by
message id, the same list prices and cache multipliers), so the per-activity costs add up to the run's
`notional_usd`. Each call is attributed to the activity of the tool call(s) it issued; a call that issued
several tools is split equally between them; a call that issued none is "reasoning/report".

Each call's cost is mostly the context it re-reads (`cache_read`), so a run's cost is roughly
calls x average context. Both are reported, so a cost difference can be read as "more steps" or "a longer
memory per step", which have different causes.

Wall time is split into tool time (tool_use to its tool_result) and model time (everything else).

The activity is a classification of the tool call by ordered rules on the tool name and, for Bash, the
command text (ACTIVITIES below): the first rule that matches wins. It is a reading aid, not a measurement
of intent; check a surprising row against the transcript.
"""
import json
import re
import sys
from collections import defaultdict
from datetime import datetime

sys.path.insert(0, __file__.rsplit("/", 1)[0])
from metrics import PRICE, READ, W1H, W5M  # noqa: E402

# (activity, tool names or None for any, regex on Bash command or None). Order matters.
ACTIVITIES = [
    ("wait", {"Bash"}, r"^\s*(?:cd [^;&]+[;&]+\s*)?sleep \d|;\s*sleep \d+\s*;|^\s*while .*pgrep|^\s*until |pgrep -f|^\s*wait\b"),
    ("bazel test", {"Bash"}, r"\bbazel\b[^|;&]*\btest\b"),
    ("bazel build/run", {"Bash"}, r"\bbazel\b[^|;&]*\b(build|run)\b"),
    ("parity loop (aquery, extract, diff)", {"Bash"},
     r"aquery|extract_bazel|extract_cmake|extract_configure|scripts/diff\.py|triage\.py"),
    ("reference build (cmake, make, ctest)", {"Bash"},
     r"(^|[\s;&(])(cmake|ninja|make|ctest|yb_build\.sh|\./configure(\.sh)?)\b"),
    ("run programs, compare outputs", {"Bash"},
     r"bazel-bin/|\./build[^/\s]*/|\bcmp\b|\bdiff\b(?!\.py)|timeout \d+ \./"),
    ("vendor or fetch dependencies", {"Bash"}, r"\b(curl|wget|sha256sum|http_archive|tar -?x)"),
    ("read skill docs", None, r"\.claude/skills/any2bazel"),
    ("write or edit files", {"Write", "Edit", "MultiEdit", "NotebookEdit"}, None),
    ("write or edit files", {"Bash"},
     r"cat\s*>+\s*\S|tee\s|sed -i|python3 - <<|\.write_text\(|open\([^)]*['\"]w|mkdir -p|\bmv\b|\bcp\b"),
    ("read and explore", {"Read", "Grep", "Glob", "LS"}, None),
    ("read and explore", {"Bash"}, r"^\s*(cd\s+\S+\s*&&\s*)?(ls|cat|grep|rg|find|head|tail|sed -n|wc|jq|python3 -c|which|file|nm|readelf|ldd)\b"),
    ("git", {"Bash"}, r"\bgit\b"),
]
RX = [(a, t, re.compile(r) if r else None) for a, t, r in ACTIVITIES]


def classify(name, inp):
    cmd = inp.get("command") if isinstance(inp, dict) else None
    text = cmd if isinstance(cmd, str) else json.dumps(inp)
    for act, tools, rx in RX:
        if tools is not None and name not in tools:
            continue
        if rx is None or rx.search(text):
            return act
    return "other"


def ts(r):
    t = r.get("timestamp")
    return datetime.fromisoformat(t.replace("Z", "+00:00")).timestamp() if t else None


def breakdown(path):
    recs = [json.loads(line) for line in open(path) if line.strip()]
    usage, model, acts_by_msg, order = {}, None, defaultdict(list), []
    tool_start, tool_act, tool_secs = {}, {}, defaultdict(float)
    first = last = None
    for r in recs:
        t = ts(r)
        if t is not None:
            first = t if first is None else first
            last = t
        if r.get("type") == "assistant":
            msg = r.get("message") or {}
            model = model or msg.get("model")
            mid = msg.get("id")
            if mid and mid not in usage:
                usage[mid] = msg.get("usage") or {}
                order.append(mid)
            for b in msg.get("content") or []:
                if b.get("type") == "tool_use":
                    a = classify(b.get("name"), b.get("input") or {})
                    acts_by_msg[mid].append(a)
                    tool_start[b["id"]], tool_act[b["id"]] = t, a
        elif r.get("type") == "user":
            for b in (r.get("message") or {}).get("content") or []:
                if isinstance(b, dict) and b.get("type") == "tool_result" and b.get("tool_use_id") in tool_start:
                    s = tool_start.pop(b["tool_use_id"])
                    if s is not None and t is not None:
                        tool_secs[tool_act[b["tool_use_id"]]] += t - s
    pin, pout = PRICE.get(model, (0.0, 0.0))
    cost, calls, ctx = defaultdict(float), defaultdict(float), []
    for mid in order:
        u = usage[mid]
        cc = u.get("cache_creation") or {}
        w = ((u.get("input_tokens") or 0) + (cc.get("ephemeral_5m_input_tokens") or 0) * W5M
             + (cc.get("ephemeral_1h_input_tokens") or 0) * W1H + (u.get("cache_read_input_tokens") or 0) * READ)
        c = w * pin / 1e6 + (u.get("output_tokens") or 0) * pout / 1e6
        ctx.append((u.get("input_tokens") or 0) + (u.get("cache_read_input_tokens") or 0)
                   + (cc.get("ephemeral_5m_input_tokens") or 0) + (cc.get("ephemeral_1h_input_tokens") or 0))
        acts = acts_by_msg.get(mid) or ["reasoning/report"]
        for a in acts:
            cost[a] += c / len(acts)
            calls[a] += 1 / len(acts)
    wall = (last - first) if first is not None else 0.0
    tool_total = sum(tool_secs.values())
    rows = {a: {"usd": round(cost[a], 2), "calls": round(calls[a], 1),
                "tool_min": round(tool_secs.get(a, 0.0) / 60, 1)} for a in set(cost) | set(tool_secs)}
    return {"run": path.split("/")[1], "usd": round(sum(cost.values()), 2), "api_calls": len(order),
            "avg_context_k": round(sum(ctx) / len(ctx) / 1000, 1) if ctx else 0,
            "max_context_k": round(max(ctx) / 1000, 1) if ctx else 0,
            "first_context_k": round(ctx[0] / 1000, 1) if ctx else 0,
            "context_after_10_calls_k": round(ctx[min(9, len(ctx) - 1)] / 1000, 1) if ctx else 0,
            "output_k": round(sum((usage[m].get("output_tokens") or 0) for m in order) / 1000, 1),
            "wall_min": round(wall / 60, 1), "tool_min": round(tool_total / 60, 1),
            "model_min": round((wall - tool_total) / 60, 1), "activities": rows}


def main():
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    out = [breakdown(f"{d.rstrip('/')}/run/transcript.jsonl") for d in args]
    if "--json" in sys.argv:
        print(json.dumps(out, indent=1))
        return
    for b in out:
        print(f"{b['run']}: ${b['usd']}, {b['api_calls']} calls x {b['avg_context_k']}K average context "
              f"(first {b['first_context_k']}K, after 10 calls {b['context_after_10_calls_k']}K, max {b['max_context_k']}K); "
              f"{b['output_k']}K output; {b['wall_min']} min = {b['tool_min']} tool + {b['model_min']} model")
        for a, r in sorted(b["activities"].items(), key=lambda kv: -kv[1]["usd"]):
            print(f"    {a:38} ${r['usd']:7.2f}  {r['calls']:6.1f} calls  {r['tool_min']:6.1f} tool-min")


if __name__ == "__main__":
    main()
