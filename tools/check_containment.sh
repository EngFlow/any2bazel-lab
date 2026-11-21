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

# Is the inner agent's workspace free of context it must not inherit or see?
#
#   tools/check_containment.sh <workspace>      # /home/runner/w/NNN/<repo>
#
# Two halves:
#   PROBE (runs AS runner, via as_runner.sh): records what the runner can
#     actually see — listings of every ancestor, of shared scratch (/tmp, its
#     /tmp/claude-<uid>), of its ~/.claude/projects, and whether it can list the
#     workspace and temp roots; plus CLAUDE.md files it would auto-load.
#   CLASSIFY (runs as the owner, with the lab's run records):
#     LEAK  -> launch refused (exit 1)
#     NOTE  -> recorded, allowed
#
# What counts as a LEAK, and why:
#   - CLAUDE.md / CLAUDE.local.md / .claude in any ancestor, or ~/.claude/CLAUDE.md:
#     Claude Code auto-loads them (a clone inside the lab once would have
#     inherited the lab's findings).
#   - an entry anywhere visible whose name names the experiment (any2bazel,
#     skill-stash): a hint to a no-skill agent.
#   - the runner can LIST /home/runner/w or /home/runner/t: concurrent runs
#     would see each other (both roots must be traverse-only).
#   - session leftovers (Claude Code keys ~/.claude/projects and scratchpads on
#     the workspace path) of a FINISHED run: move it to holding first. Once,
#     an early run's finished pono migration was one `ls ..` away.
#   - another LIVE run on the SAME upstream: a repeat or the other arm could
#     read an in-progress migration of the same project.
#   - runner-owned files in the shared /tmp while NO run is live. Every run is the
#     same runner user, and agents write to /tmp despite a private TMPDIR (two
#     early runs: a CMake reference build, models and diffs). Leftovers from a
#     finished run are visible to the next run of the same target:
#     tools/runner/clear_runner_tmp.sh. Infrastructure entries (empty cc-socks*,
#     claude-<uid>, hsperfdata_runner, .bun-*.node) are ignored.
# NOTE: live runs on OTHER targets. Allowed, so different targets can run in
#     parallel; the runner can see their session-dir names, not their workspaces,
#     and whatever they write to /tmp (the same-wave /tmp NOTE below).
#
# Not checked, deliberately: search from anywhere can find files the runner may
# read (e.g. /srv/a2b). check_skill_isolation.sh flags any USE of skill material.
set -uo pipefail
WS=$(realpath -m "${1:?usage: check_containment.sh <workspace>}")
# LAB is the records root, wherever this was started from: every other run is looked for under it. A
# check that looked beside the tools' own checkout would find no runs and pass.
. "$(dirname "$0")/lab_env.sh" --locate
. "$LAB/tools/runner/paths.sh"
bad=0
flag(){ echo "  LEAK: $*"; bad=1; }
note(){ echo "  note: $*"; }
EXP='any2bazel|skill-stash'

case "$WS" in "$RUNNER_WS"/[0-9][0-9][0-9]/*) ;; *)
  echo "  LEAK: workspace $WS is not under $RUNNER_WS/NNN/ (inner agents must run as runner)"; exit 1 ;; esac
ME=$(echo "$WS" | sed -E "s#^$RUNNER_WS/([0-9]{3})/.*#\1#")
echo "$WS" | grep -qiE 'any2bazel|skill|lab' && flag "workspace path names the experiment: $WS"

# The probe starts in the run's temp dir, so for a container run (stage 2) as_runner.sh runs it
# inside the run's image and it sees exactly what the agent will: the container's own /tmp,
# the mounted home. Paths are absolute, so a host run's probe is unchanged.
PROBE=$("$LAB/tools/runner/as_runner.sh" "$RUNNER_TMP/$ME" -- bash -s -- "$WS" "$RUNNER_WS" "$RUNNER_TMP" <<'PROBE_EOF'
ws=$1; wsroot=$2; troot=$3
list(){ local tag=$1 d=$2 out; if out=$(ls -A "$d" 2>/dev/null); then
          [ -n "$out" ] && printf '%s\n' "$out" | while IFS= read -r e; do printf '%s\t%s\t%s\n' "$tag" "$d" "$e"; done
          printf 'CANLIST\t%s\n' "$d"
        else printf 'DENY\t%s\n' "$d"; fi; }
d=$(dirname "$ws")
while :; do
  list ANC "$d"
  for f in CLAUDE.md CLAUDE.local.md .claude; do
    [ -e "$d/$f" ] && [ "$d/$f" != "$HOME/.claude" ] && printf 'HAS\t%s\n' "$d/$f"
  done
  [ "$d" = / ] && break; d=$(dirname "$d")
done
[ -e "$HOME/.claude/CLAUDE.md" ] && printf 'HAS\t%s\n' "$HOME/.claude/CLAUDE.md"
for s in /tmp "/tmp/claude-$(id -u)" "$HOME/.claude/projects"; do [ -d "$s" ] && list SCR "$s"; done
list ROOT "$wsroot"; list ROOT "$troot"
find /tmp -mindepth 1 -maxdepth 1 -user "$(id -u)" -printf '%f\n' 2>/dev/null | while IFS= read -r e; do
  if [ -d "/tmp/$e" ] && [ -z "$(ls -A "/tmp/$e" 2>/dev/null)" ]; then printf 'RTMP\t%s\tempty\n' "$e"; else printf 'RTMP\t%s\tfull\n' "$e"; fi
done
PROBE_EOF
) || { echo "  LEAK: could not run the containment probe as runner"; exit 1; }
[ -n "${A2B_CONTAINMENT_DEBUG:-}" ] && printf "%s\n" "$PROBE" >&2

# Map a session slug (-home-runner-w-NNN-<repo>) to a run and its state.
run_state(){  # nnn -> "finished|live|unknown <upstream>"
  local d; d=$(ls -d "$LAB"/runs/"$1"-*/run 2>/dev/null | head -1)
  [ -n "$d" ] || { echo "unknown -"; return; }
  local up; up=$(python3 -c "import json;print(json.load(open('$d/target.json')).get('upstream','-'))" 2>/dev/null)
  if [ -f "$d/finished_at" ]; then echo "finished $up"
  elif [ -f "$d/started_at" ]; then echo "live $up"
  else echo "unstarted $up"; fi
}
MYUP=$(run_state "$ME" | cut -d' ' -f2)
LIVE_OTHERS=$(for d in "$LAB"/runs/[0-9][0-9][0-9]-*/run; do n=$(basename "$(dirname "$d")" | cut -c1-3); [ "$n" = "$ME" ] && continue
  [ -f "$d/started_at" ] && [ ! -f "$d/finished_at" ] && printf '%s ' "$n"; done)
slugroot=$(slug_of "$RUNNER_WS")

while IFS=$'\t' read -r tag a b; do
  case "$tag" in
    HAS)  flag "$a would be auto-loaded by Claude Code" ;;
    ROOT) ;;  # entries of a root the runner can list: reported via CANLIST
    RTMP)
      case "$a:$b" in cc-socks*:empty|claude-[0-9]*:empty|hsperfdata_*:*|.bun-*.node:*) continue ;; esac
      if [ -n "$LIVE_OTHERS" ]; then note "/tmp/$a is runner-owned while run(s) $LIVE_OTHERS are live (same wave: allowed)"
      else flag "/tmp/$a is runner-owned and no run is live: a finished run's leftovers -> tools/runner/clear_runner_tmp.sh --label <a name for the archive>"; fi ;;
    CANLIST) case "$a" in "$RUNNER_WS"|"$RUNNER_TMP") flag "runner can LIST $a (must be traverse-only, mode 3710): concurrent runs would see each other" ;; esac ;;
    ANC|SCR)
      echo "$b" | grep -qiE "$EXP" && flag "$a/$b is visible to the runner and names the experiment"
      case "$b" in "$slugroot"-[0-9][0-9][0-9]-*)
        nnn=$(echo "$b" | sed -E "s#^$slugroot-([0-9]{3})-.*#\1#")
        [ "$nnn" = "$ME" ] && continue
        read -r st up <<< "$(run_state "$nnn")"
        case "$st" in
          finished|unknown) flag "run $nnn's session leftovers are visible: $a/$b ($st) -> tools/runner/to_holding.sh runs/$nnn-*" ;;
          live|unstarted)
            if [ "$up" = "$MYUP" ]; then flag "run $nnn on the SAME target ($up) is $st and visible: $a/$b"
            else note "run $nnn ($up) is $st; its session name is visible at $a/$b (different target: allowed)"; fi ;;
        esac ;;
      esac ;;
  esac
done <<< "$PROBE"

# Judge material in the run's own temp dir before launch (it is the agent's TMPDIR): a reference link or
# staged judge scripts would hand the agent the answer. Only verification, after the run, may create it.
if [ ! -f "$(ls -d "$LAB"/runs/"$ME"-*/run 2>/dev/null | head -1)/started_at" ] && "$LAB/tools/runner/as_runner.sh" /home/runner -- test -e "$RUNNER_TMP/$ME/judge" 2>/dev/null; then
  flag "$RUNNER_TMP/$ME/judge exists before launch: judge material in the agent's TMPDIR (remove it)"
fi

# The shared runner home must be at its baseline (tools/runner/runner_home.sh): anything a previous run,
# reference or judge wrote there outside its own xdg/ is visible to this agent.
if ! RH=$("$LAB/tools/runner/runner_home.sh" check 2>&1); then
  flag "the runner's home differs from its baseline; a previous run's state would be visible: $(printf '%s' "$RH" | sed -n 2,4p | tr -s ' \n' ' ')-> tools/runner/runner_home.sh archive <holding dir>"
fi

# Anything else in the run's TMPDIR before launch: new_run.sh creates cache/, tmp/ and xdg/ and nothing more.
# RUNBOOK once said to build the reference in it ("ref/"), which would hand the agent a finished CMake build
# (found by a review of these tools).
if [ ! -f "$(ls -d "$LAB"/runs/"$ME"-*/run 2>/dev/null | head -1)/started_at" ]; then
  extra=$("$LAB/tools/runner/as_runner.sh" /home/runner -- bash -c 'ls -A "$1" 2>/dev/null | grep -vx -e cache -e tmp -e xdg -e judge' _ "$RUNNER_TMP/$ME" | tr '\n' ' ')
  [ -z "$extra" ] || flag "$RUNNER_TMP/$ME holds more than cache/, tmp/, xdg/ before launch: $extra(the agent's TMPDIR; remove it)"
fi

# Same-target concurrency, even before the other run has created any session dir.
for d in "$LAB"/runs/[0-9][0-9][0-9]-*/run; do
  nnn=$(basename "$(dirname "$d")" | cut -c1-3); [ "$nnn" = "$ME" ] && continue
  [ -f "$d/started_at" ] && [ ! -f "$d/finished_at" ] || continue
  up=$(python3 -c "import json;print(json.load(open('$d/target.json')).get('upstream',''))" 2>/dev/null)
  [ -n "$up" ] && [ "$up" = "$MYUP" ] && flag "run $nnn on the SAME target ($up) is in progress"
done

[ $bad -eq 0 ] && echo "containment: OK ($WS)"
exit $bad
