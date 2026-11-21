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

"""Usage limits, rate limits, overloads, and auth failures in a finished run.

    python3 tools/runner/detect_api_events.py runs/NNN-slug     # writes run/quota.json

A run ENDED by a usage or rate limit makes its turn or wave quota-limited
(void, repeated in a fresh window); events the run survived are recorded and
don't void anything.

Sources:
  - transcript: Claude Code writes an API failure as a synthetic assistant
    record (`isApiErrorMessage: true`, model `<synthetic>`) with an `error`
    category. Seen so far: `authentication_failed` (401, expired
    OAuth) and `server_error` (529 Overloaded).
  - stdout/stderr: only if the run exited non-zero, since a normal final
    summary could mention "rate limit" in passing.

kind: quota (usage/rate limit, 429), service (5xx, overloaded), auth (401/403),
other. verdict: none | nonfatal (events, but the run continued past the last
one) | fatal (the run's last assistant record is an event, or it exited non-zero
with a matching message).
"""
import json
import re
import sys

QUOTA = re.compile(r"usage limit|limit reached|rate[ _-]?limit|\b429\b|quota", re.I)
SERVICE = re.compile(r"overloaded|\b5\d\d\b|server[ _]error", re.I)
AUTH = re.compile(r"authenticat|\b401\b|\b403\b|oauth", re.I)


def kind_of(text, err=""):
    s = f"{err} {text}"
    if QUOTA.search(s):
        return "quota"
    if AUTH.search(s):
        return "auth"
    if SERVICE.search(s):
        return "service"
    return "other"


def main():
    d = sys.argv[1].rstrip("/")
    events, last_is_event = [], False
    try:
        lines = open(f"{d}/run/transcript.jsonl", errors="replace").read().splitlines()
    except OSError:
        lines = []
    for line in lines:
        try:
            r = json.loads(line)
        except json.JSONDecodeError:
            continue
        if r.get("type") != "assistant":
            continue
        msg = r.get("message") or {}
        is_ev = r.get("isApiErrorMessage") is True or msg.get("model") == "<synthetic>"
        last_is_event = is_ev
        if is_ev:
            c = msg.get("content")
            text = c[0].get("text", "") if isinstance(c, list) and c and isinstance(c[0], dict) else str(c)
            events.append({"timestamp": r.get("timestamp"), "error": r.get("error"),
                           "kind": kind_of(text, r.get("error") or ""), "text": text[:300]})

    try:
        rc = int(open(f"{d}/run/exit_code").read().strip())
    except (OSError, ValueError):
        rc = None
    stdio = []
    if rc not in (0, None):
        for name in ("stdout.txt", "stderr.txt"):
            try:
                tail = open(f"{d}/run/{name}", errors="replace").read()[-4000:]
            except OSError:
                continue
            for l in tail.splitlines():
                if QUOTA.search(l) or SERVICE.search(l) or AUTH.search(l):
                    stdio.append({"file": name, "kind": kind_of(l), "line": l[:300]})

    fatal = last_is_event or bool(stdio)
    fatal_kind = None
    if fatal:
        src = (events[-1]["kind"] if last_is_event else None) or (stdio[-1]["kind"] if stdio else None)
        fatal_kind = src
    out = {
        "verdict": "fatal" if fatal else ("nonfatal" if events else "none"),
        "fatal_kind": fatal_kind,
        "exit_code": rc,
        "events": events,
        "stdio_matches": stdio,
        "counts": {k: sum(e["kind"] == k for e in events) for k in ("quota", "service", "auth", "other")},
    }
    json.dump(out, open(f"{d}/run/quota.json", "w"), indent=2)
    print(f"api events: {out['verdict']}" + (f" ({fatal_kind})" if fatal_kind else "")
          + f"  counts={out['counts']}")
    # 0 none/nonfatal service; 3 fatal or any quota event (a human decides)
    return 3 if fatal or out["counts"]["quota"] else 0


if __name__ == "__main__":
    sys.exit(main())
