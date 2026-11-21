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

"""Extract run metrics from a Claude Code transcript.

THE ONE THING TO KNOW: the transcript writes **one record per content block**,
and every record carries a *copy* of the same `usage` object. A message with a
thinking block and a tool_use block appears twice. Summing usage per record
therefore double-counts — by 2.2x on a real measured run.

Deduplicate by `message.id` first. This script does. Anything that doesn't is
wrong, and wrong in a direction that silently inflates cost.

TIME. Only `transcript_span_s` (first to last timestamp). The transcript can't
split it into local and model time: tool_use records are stamped before their
input finishes streaming (one run: a `cat > file` "took" 15 s), and builds the
agent starts in the background return at once (two early runs: 2 and 3, including
the test runs). Local compute comes from the run's cgroup instead:
`run/resources.json` `cpu_busy_wall_s` and `cpu_usage_s`.

Usage:
    python3 tools/metrics.py runs/002-lensfun/run/transcript.jsonl [--json]
"""
from __future__ import annotations

import argparse
import json
import sys
from collections import Counter
from datetime import datetime

# Anthropic list prices, USD per million tokens. Update when pricing moves;
# these produce a *notional* figure — subscription runs are not billed this way.
PRICE = {"claude-opus-5": (5.0, 25.0), "claude-fable-5": (10.0, 50.0),
         "claude-sonnet-5": (3.0, 15.0), "claude-haiku-4-5": (1.0, 5.0)}

# Cache multipliers against base input price.
W5M, W1H, READ = 1.25, 2.0, 0.10


def load(path: str) -> list[dict]:
    out = []
    for line in open(path, errors="ignore"):
        line = line.strip()
        if line:
            try:
                out.append(json.loads(line))
            except json.JSONDecodeError:
                pass
    return out


def _ts(r: dict):
    t = r.get("timestamp")
    try:
        return datetime.fromisoformat(t.replace("Z", "+00:00")).timestamp() if t else None
    except ValueError:
        return None


def span(records: list[dict]) -> float:
    stamps = [t for t in map(_ts, records) if t is not None]
    return round(max(stamps) - min(stamps), 1) if stamps else 0.0


def collect(records: list[dict]) -> dict:
    seen: dict[str, dict] = {}
    tool_calls = 0
    tool_names: Counter = Counter()
    models: set[str] = set()
    versions: set[str] = set()
    commands: list[str] = []

    for r in records:
        if r.get("version"):
            versions.add(r["version"])
        if r.get("type") != "assistant":
            continue
        msg = r.get("message") or {}
        if msg.get("model"):
            models.add(msg["model"])
        # dedupe: one entry per API call, keyed by message id
        mid = msg.get("id")
        if mid and mid not in seen:
            seen[mid] = msg.get("usage") or {}
        for block in msg.get("content") or []:
            if block.get("type") == "tool_use":
                tool_calls += 1
                tool_names[block.get("name", "?")] += 1
                cmd = (block.get("input") or {}).get("command")
                if isinstance(cmd, str):
                    commands.append(cmd)

    u = {"input": 0, "write5m": 0, "write1h": 0, "read": 0, "output": 0, "thinking": 0}
    for usage in seen.values():
        cc = usage.get("cache_creation") or {}
        u["input"] += usage.get("input_tokens") or 0
        u["write5m"] += cc.get("ephemeral_5m_input_tokens") or 0
        u["write1h"] += cc.get("ephemeral_1h_input_tokens") or 0
        u["read"] += usage.get("cache_read_input_tokens") or 0
        u["output"] += usage.get("output_tokens") or 0
        u["thinking"] += ((usage.get("output_tokens_details") or {})
                          .get("thinking_tokens") or 0)

    weighted = (u["input"] + u["write5m"] * W5M + u["write1h"] * W1H + u["read"] * READ)
    model = sorted(models)[0] if models else "unknown"
    priced = model in PRICE
    pin, pout = PRICE.get(model, (0.0, 0.0))
    if not priced:
        print(f"metrics: no list price for model {model!r} in tools/metrics.py (PRICE): notional_usd is null, not zero. "
              "Add the model's input and output prices per million tokens there.", file=sys.stderr)

    return {
        "model": model,
        "models": sorted(models),
        "cli_version": sorted(versions)[-1] if versions else None,
        "api_calls": len(seen),
        "assistant_records": sum(1 for r in records if r.get("type") == "assistant"),
        "tool_calls": tool_calls,
        "tool_breakdown": dict(tool_names),
        "diff_py_invocations": sum(1 for c in commands if "diff.py" in c),
        "triage_py_invocations": sum(1 for c in commands if "triage.py" in c),
        "used_cmake_trace": any("trace-expand" in c for c in commands),
        "tokens": u,
        "weighted_input_equivalent": round(weighted),
        "notional_usd": round(weighted * pin / 1e6 + u["output"] * pout / 1e6, 2) if priced else None,
        "notional_usd_note": ("list-price estimate; subscription runs are not billed this way" if priced
                              else f"no list price for {model} in tools/metrics.py"),
        "transcript_span_s": span(records),
    }


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("transcript")
    ap.add_argument("--json", action="store_true")
    args = ap.parse_args()

    m = collect(load(args.transcript))
    if args.json:
        print(json.dumps(m, indent=2))
        return 0

    t = m["tokens"]
    print(f"model          {m['model']}  (CLI {m['cli_version']})")
    print(f"API calls      {m['api_calls']}   "
          f"[{m['assistant_records']} transcript records — dedup ratio "
          f"{m['assistant_records'] / max(m['api_calls'], 1):.2f}x]")
    print(f"tool calls     {m['tool_calls']}  {m['tool_breakdown']}")
    print(f"diff.py        {m['diff_py_invocations']}   "
          f"triage.py {m['triage_py_invocations']}   "
          f"cmake --trace used: {m['used_cmake_trace']}")
    print(f"\ntokens")
    print(f"  uncached input   {t['input']:>10,}  x1.00")
    print(f"  cache write 5m   {t['write5m']:>10,}  x{W5M}")
    print(f"  cache write 1h   {t['write1h']:>10,}  x{W1H}")
    print(f"  cache read       {t['read']:>10,}  x{READ}")
    print(f"  output           {t['output']:>10,}   (thinking {t['thinking']:,} = "
          f"{100 * t['thinking'] / max(t['output'], 1):.0f}%)")
    print(f"\nweighted input-equivalent  {m['weighted_input_equivalent']:,}")
    print(f"notional cost              ${m['notional_usd']}  ({m['notional_usd_note']})")
    print(f"transcript span            {m['transcript_span_s']} s")
    return 0


if __name__ == "__main__":
    sys.exit(main())
