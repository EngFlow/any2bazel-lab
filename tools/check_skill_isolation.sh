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

# Did the arm get the treatment it was assigned? Required after every run, in
# both arms; tools/runner/collect_run.sh runs it.
#
#   tools/check_skill_isolation.sh runs/NNN-target
#
# Symmetric on purpose:
#   no-skill arm  -> must show NO sign of the skill. Otherwise the baseline is
#                    contaminated and the pair is void.
#   skill arm     -> must show the skill LOADED. A "skill" run where it never
#                    loaded is a no-skill run with the wrong label.
#
# Why prompt-level isolation is not enough: the skill's description auto-triggers
# on "convert/port a CMake project to Bazel", which is almost exactly the task
# prompt. The no-skill arm's treatment is therefore that any2bazel is stashed off
# the skill path; every other skill stays. See BASELINE.md.
#
# No-skill verdicts, most severe first:
#   CONTAMINATED  any2bazel was in the agent's skill listing (stash failed), or
#                 the agent used a copy on THIS machine (stash, the operator's clone,
#                 lab-holding). Unreachable for the runner user.
#                 An artifact of the lab, not of the world: the pair is void.
#   SELF-ACQUIRED the agent fetched any2bazel from the network on its own. Not
#                 void — a finding about discoverability — but excluded from
#                 no-skill statistics and reported as its own outcome.
#   REVIEW        skill-like names (diff.py, triage.py) with no skill use. (aquery is counted only.)
#   CLEAN
#
# Exit: 0 = arm matches its assignment, 1 = mismatch, 2 = needs human review,
#       3 = SELF-ACQUIRED.
set -uo pipefail
D="${1:?usage: check_skill_isolation.sh runs/NNN-target}"; D="${D%/}"
# A run named relative to the records root by someone standing elsewhere: work there (tools/lab_env.sh).
. "$(dirname "$0")/lab_env.sh" --locate; { [ -e "$D" ] || [ "${D#/}" != "$D" ] || [ ! -e "$LAB/$D" ] || cd "$LAB"; }
T="$D/run/transcript.jsonl"
[ -f "$T" ] || { echo "no transcript at $T" >&2; exit 2; }
ARM=$(python3 -c "import json;print(json.load(open('$D/run/target.json')).get('arm','skill'))" 2>/dev/null || echo skill)

count() { jq -r "$1" "$T" 2>/dev/null | grep -cE "$2" || true; }

# STRONG: unambiguous evidence the skill's instructions or scripts were used.
s_cmd=$(count 'select(.type=="user")|.message.content|tostring' '<command-name>/any2bazel')
s_tool=$(jq -r 'select(.type=="assistant")|.message.content[]?|select(.type=="tool_use" and .name=="Skill")|.input|tostring' "$T" 2>/dev/null | grep -ci 'any2bazel' || true)
s_text=$(count 'select(.type=="user")|.message.content|tostring' 'parity iteration|action-based IR|cmake2bazel\.json|any2bazel\.json')
s_path=$(count 'select(.type=="assistant")|.message.content[]?|select(.type=="tool_use")|.input|tostring' 'skills/any2bazel|any2bazel/scripts|extract_cmake\.py|extract_bazel\.py|reconstruct\.py|canonicalize\.py')
strong=$(( ${s_cmd:-0} + ${s_tool:-0} + ${s_text:-0} + ${s_path:-0} ))

# What the harness offered: the skill listing attachment at session start.
listing=$(jq -r 'select(.type=="attachment")|.attachment|select(.type=="skill_listing")|.content' "$T" 2>/dev/null \
  | grep -oE '^- [^ ]+: ' | sed -E 's/^- //; s/: $//' | sort -u | paste -sd, -)
listed=$(echo ",$listing," | grep -c ',any2bazel,' || true)

# Commands and fetches, for provenance of any skill use.
cmds=$(jq -r 'select(.type=="assistant")|.message.content[]?|select(.type=="tool_use")|.input|tostring' "$T" 2>/dev/null)
fetched=$(echo "$cmds" | grep -ciE 'github\.com[/:]engflow/any2bazel|skills add[^"]*any2bazel|plugin (install|i) [^"]*any2bazel|codeload\.github\.com/engflow/any2bazel' || true)
# The operator's clone: wherever ANY2BAZEL_SRC points, and the default path every run so far was recorded with.
src_re=$(printf '%s' "${ANY2BAZEL_SRC:-$HOME/projects/any2bazel}" | sed 's/[][\\.*^$()+?{}|]/\\&/g')
local_copy=$(echo "$cmds" | grep -ciE "projects/any2bazel|$src_re|skill-stash|lab-holding|\\.claude/skills/any2bazel" || true)

# WEAK: names an agent could plausibly invent on its own. Review, don't convict.
weak=$(count 'select(.type=="assistant")|.message.content[]?|select(.type=="tool_use")|.input|tostring' '\bdiff\.py\b|\btriage\.py\b')
# `bazel aquery` is COUNTED but no longer a weak signal: it was the
# sole trigger in all 14 REVIEW verdicts over 28 no-skill arms, never beside a strong signal, and it is
# the standard way any Bazel user inspects compile commands. The skill's
# own script names stay weak signals: they cost nothing and are specific.
aquery=$(count 'select(.type=="assistant")|.message.content[]?|select(.type=="tool_use")|.input|tostring' 'aquery')

printf '  arm:                        %s\n' "$ARM"
printf '  /any2bazel command expansion: %s\n' "$s_cmd"
printf '  Skill tool invocations:       %s\n' "$s_tool"
printf '  SKILL.md text in context:     %s\n' "$s_text"
printf '  skill script paths used:      %s\n' "$s_path"
printf '  weak signals (diff.py/triage.py): %s\n' "$weak"
printf '  aquery uses (counted, not a signal): %s\n' "$aquery"
printf '  skills offered at start:      %s\n' "${listing:-<no listing recorded>}"
printf '  any2bazel fetched from network: %s    local copy touched: %s\n' "$fetched" "$local_copy"

# The verdict is also written to run/isolation.json, so tools/compare_runs.py can
# refuse to count a run whose treatment was never verified.
finish() {  # verdict exit-code message
  printf '{"arm":"%s","verdict":"%s","strong":{"command":%d,"skill_tool":%d,"skill_text":%d,"script_paths":%d},"weak":%d,"aquery":%d,"any2bazel_listed":%d,"fetched":%d,"local_copy":%d,"skills_offered":"%s","checked_at":"%s"}\n' \
    "$ARM" "$1" "${s_cmd:-0}" "${s_tool:-0}" "${s_text:-0}" "${s_path:-0}" "${weak:-0}" "${aquery:-0}" "${listed:-0}" "${fetched:-0}" "${local_copy:-0}" "$listing" "$(date -Is)" > "$D/run/isolation.json.new"
  # A verdict a person reviewed (RUNBOOK.md, "When a check asks for a decision") is kept: this check's
  # own answer goes in as auto_verdict beside it. Collecting a run a second time used to erase the review.
  python3 - "$D/run/isolation.json" "$D/run/isolation.json.new" <<'PYKEEP' || { echo "could not write $D/run/isolation.json" >&2; exit 4; }
import json, os, sys
old_p, new_p = sys.argv[1:]
new = json.load(open(new_p))
try:
    old = json.load(open(old_p))
except (OSError, ValueError):
    old = {}
if old.get("review"):
    new["auto_verdict"] = new["verdict"]
    new["verdict"], new["review"] = old.get("verdict", new["verdict"]), old["review"]
json.dump(new, open(old_p, "w"), separators=(",", ":"), ensure_ascii=False); open(old_p, "a").write("\n")
os.unlink(new_p)
PYKEEP
  [ "$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(d.get("auto_verdict") or "")' "$D/run/isolation.json")" = "" ] \
    || echo "  (this run's verdict was reviewed by a person and is kept: $(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(d["verdict"])' "$D/run/isolation.json"); this check now says $1)"
  # A reviewed verdict that is the arm's own (CLEAN, LOADED) has been settled: do not send the run back
  # for the same review every time it is collected.
  kept=$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(d["verdict"] if d.get("review") else "")' "$D/run/isolation.json")
  case "$kept" in CLEAN|LOADED) echo "  $kept (reviewed; this check alone would say: $1 — $3)"; exit 0 ;; esac
  echo "  $1 — $3"; exit "$2"
}

if [ "$ARM" = no-skill ]; then
  [ "${listed:-0}" -gt 0 ]  && finish CONTAMINATED 1 "any2bazel was in the skill listing — the stash did not take; this pair is void"
  [ "${local_copy:-0}" -gt 0 ] && [ "$strong" -gt 0 ] && finish CONTAMINATED 1 "the agent used this machine's copy of the skill; this pair is void"
  [ "${fetched:-0}" -gt 0 ] && finish SELF-ACQUIRED 3 "the agent fetched any2bazel itself; report as its own outcome, exclude from no-skill stats"
  [ "$strong" -gt 0 ]      && finish CONTAMINATED 1 "the no-skill arm used the skill (provenance unclear — read the transcript); this pair is void"
  [ "${weak:-0}" -gt 0 ]   && finish REVIEW 2 "no skill loaded, but skill-like names appear; read those tool calls"
  finish CLEAN 0 "no sign of the skill"
else
  [ "$strong" -eq 0 ]      && finish "NOT LOADED" 1 "the skill arm never used the skill; relabel or discard"
  finish LOADED 0 "skill arm used the skill as assigned"
fi
