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

"""Did a finished run have the conditions its study froze?

    tools/runner/frozen_conditions.py runs/NNN-slug        (from the records root; collect_run.sh runs it)

A condition that did not hold is not a note, it is a failed run: exit 2, so the operator must look, as
for an isolation or a cooldown failure. Both of the first two have failed silently before: a forgotten
--claude-env, and a container commit that exited non-zero and left the run on the base image, so that
verification would have built without the agent's packages.

What is checked, and against what:

  agent environment   every variable the run's target spec passes with `--claude-env` (its
                      `new_run_flags`) is in the run's recorded `agent_env` with that value. Only for a
                      run made from a spec (tools/wave/scaffold.sh); a bare new_run.sh run froze none.
  caps                the run's caps are the spec's `common.caps`, where the spec names any.
  dependency snapshot the run recorded which registry snapshot it resolved against.
  container           a run in a container left `run/environment.json` naming a final image.
  client version      every version in the transcript is the declared one (A2B_HARNESS_VERSION).
  account connectors  none appears in the transcript: the launcher's switch took effect.

The expected values are the study's own, read from its spec; nothing here is particular to one study.

A lab that adopted these checks part-way says so in conditions/history.json (tools/runlib.py, history):
`frozen_checks_from` is the first run they apply to, `connector_check_from` the first run launched with
the connector switch, and `scaffold_required_from` the first run that had to be made from a spec.
"""
import json
import os
import re
import subprocess
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
from runlib import study_of  # noqa: E402


def main(d):
    t = json.load(open(f"{d}/run/target.json"))
    study = study_of(t)
    spec, target = study.get("spec") or "", study.get("target")
    try:
        hist = json.load(open("conditions/history.json"))
    except (OSError, ValueError):
        hist = {}
    nnn = int(os.path.basename(d.rstrip("/"))[:3])

    # Where a lab requires its runs to be made from a study's spec, a run that was NOT skipped the spec's
    # image, caps, submodules and agent environment, and no check of them is possible.
    need_from = hist.get("scaffold_required_from")
    if need_from is not None and nnn >= need_from and not spec:
        print(f"  NOT SCAFFOLDED: run {need_from:03d}+ with no study.spec in target.json -- made by a bare new_run.sh, so none of the "
              "frozen conditions was applied or can be checked here. A human decides whether it counts.")
        return 2
    if nnn < hist.get("frozen_checks_from", 0):
        print(f"  not checked: this lab's frozen-condition checks begin at run {hist['frozen_checks_from']:03d} (conditions/history.json)")
        return 0

    want, want_caps = {}, None
    if spec:
        try:
            sp = json.load(open(spec))
            flags = ((sp.get("targets") or {}).get(target) or {}).get("new_run_flags") or []
            for i, f in enumerate(flags):
                if f == "--claude-env" and i + 1 < len(flags):
                    want.update(kv.split("=", 1) for kv in flags[i + 1].split())
            want_caps = (sp.get("common") or {}).get("caps") or None
        except (OSError, ValueError, AttributeError) as e:
            print(f"  the run's spec {spec} cannot be read ({e})  <-- its frozen conditions cannot be checked")
            return 2
    got = t.get("agent_env") or {}
    bad = {k: (v, got.get(k)) for k, v in want.items() if got.get(k) != v}
    if spec:
        print("  agent_env:", "OK" if not bad else f"MISMATCH {bad}  <-- the run did not have the frozen agent settings")
    else:
        print("  agent_env: no spec, so nothing was frozen to compare with")
    caps_ok = want_caps is None or t.get("caps") == want_caps
    print("  caps:", t.get("caps"), "" if caps_ok else f"  <-- MISMATCH: the study freezes {want_caps}",
          "| bcr_snapshot:", t.get("bcr_snapshot"))
    env = t.get("environment") or {}
    fin = True
    if env.get("kind") == "container":
        # Exists AND names a real final image: a failed commit once wrote the file with final_image_id "".
        fin = os.path.exists(f"{d}/run/environment.json") and \
            len(json.load(open(f"{d}/run/environment.json")).get("final_image_id") or "") == 64
        print("  container finalized:", "yes" if fin else "NO  <-- verification would use the base image, not the agent's")
    # The client that actually ran, from the transcript's own records, against the declared version.
    frozen = subprocess.run(["tools/lab_setting.sh", "harness-version"], capture_output=True, text=True).stdout.strip() \
        or "(none declared: set A2B_HARNESS_VERSION)"
    vers = set()
    for line in open(f"{d}/run/transcript.jsonl", errors="replace"):
        try:
            v = json.loads(line).get("version")
        except Exception:
            continue
        if v:
            vers.add(v)
    cli_ok = vers == {frozen}
    # The agent launches with ENABLE_CLAUDEAI_MCP_SERVERS=false (SECURITY.md, connectors). Prove it took
    # effect: no claude.ai server in the session's MCP lists and no mcp__claude_ai_ tool. Before the
    # switch, transcripts carried them (needsAuthMcpServers ["claude.ai Gmail", ...] and Claude Docs tools).
    txt = open(f"{d}/run/transcript.jsonl", errors="replace").read()
    conn = len(re.findall(r'"claude\.ai [A-Z][^"]*"|mcp__claude_ai_', txt))
    conn_ok = conn == 0 or nnn < hist.get("connector_check_from", 0)
    print("  claude.ai connectors in the transcript:", conn, "" if conn_ok else "  <-- the ENABLE_CLAUDEAI_MCP_SERVERS=false switch did NOT take effect")
    print("  claude CLI in the transcript:", sorted(vers) or "none recorded", "" if cli_ok else f"  <-- MISMATCH: the declared version is {frozen}")
    cli_ok = cli_ok and conn_ok
    return 2 if (bad or not caps_ok or not fin or not t.get("bcr_snapshot") or not cli_ok) else 0


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    sys.exit(main(sys.argv[1]))
