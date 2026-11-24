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

# Install the any2bazel skill at an exact commit, as a copy, and stamp it.
#
#   tools/install_skill.sh [<commit-ish>]     # default: HEAD of $ANY2BAZEL_SRC (SETUP.md)
#   tools/install_skill.sh --stash            # before no-skill runs: move it off the runner's skill path
#   tools/install_skill.sh --restore          # before skill runs: move it back, verified
#   tools/install_skill.sh --status           # installed | stashed | missing, with SHA
#
# The no-skill arm means "any2bazel is not on the skill path"; every other skill,
# plugin, and permission stays identical. So skill and no-skill runs are
# PARTITIONED IN TIME: stash, run all no-skill runs, restore. Both --stash and
# --restore refuse while any run is in progress, and each launcher refuses if the
# skill's state doesn't match its arm (tools/preflight.sh <arm>). See BASELINE.md.
#
# The copy comes from `git archive <sha>`, never from the working tree, so local
# edits or a half-finished pull in that checkout cannot leak into a run.
# Two stamps are written:
#   .installed-from-sha   the commit            (recorded in every run's target.json)
#   .installed-tree-hash  hash of the contents  (tools/preflight.sh re-checks it,
#                                                so hand edits to the copy are caught)
# Then append a line to SKILL_VERSIONS.md — the tool prints it for you.
set -euo pipefail
SRC=${ANY2BAZEL_SRC:-$HOME/projects/any2bazel}
# The copy inner agents load lives in the RUNNER's skills dir (owner-writable,
# runner-readable; SECURITY.md §3). The owner's own ~/.claude/skills is the owner's
# interactive environment and is not managed here.
DEST=${A2B_SKILLS_DIR:-/home/runner/.claude/skills}/any2bazel
[ -d "$(dirname "$DEST")" ] || { echo "$(dirname "$DEST") missing: set up the runner (tools/runner/README.md)" >&2; exit 1; }
# LAB is the records root where one is set (the live-run check below looks under it), else this
# script's own root.
. "$(dirname "$0")/lab_env.sh" --locate

# Outside ~/.claude, and not named for the tool, so a casual `find -name` for
# the skill's name doesn't land on it. tools/check_skill_isolation.sh still flags
# any use of it.
. "$LAB/tools/runner/paths.sh"
STASH=$SKILL_STASH

# Swapping the skill under a running inner agent changes its treatment mid-run.
refuse_if_live() {
  live=$(for d in "$LAB"/runs/*/run; do
    [ -f "$d/started_at" ] && [ ! -f "$d/finished_at" ] && basename "$(dirname "$d")"; done || true)
  if [ -n "$live" ]; then
    echo "refusing: run(s) still in progress: $live" >&2
    echo "(a crashed run with no finished_at blocks this too — mark it abandoned and add finished_at)" >&2
    exit 1
  fi
  # A wave whose launcher is alive is live from its first second, before any run has written started_at.
  # A launch started in the background returns at once, and a --restore typed on the next line would
  # otherwise put the skill back just as a no-skill agent starts.
  for f in "$LAB"/studies/*/waves/*/.launcher.pid; do
    [ -f "$f" ] && kill -0 "$(cat "$f" 2>/dev/null)" 2>/dev/null || continue
    echo "refusing: the wave in $(dirname "$f") is still being launched or run (its launcher, pid $(cat "$f"), is alive). Wait for ended_at in its wave.json." >&2
    exit 1
  done
}

case "${1:-}" in
  --status)
    if [ -d "$DEST" ]; then echo "installed $(cut -c1-12 "$DEST/.installed-from-sha" 2>/dev/null)"
    elif [ -d "$STASH" ]; then echo "stashed $(cut -c1-12 "$STASH/.installed-from-sha" 2>/dev/null)"
    else echo "missing"; fi
    exit 0 ;;
  --stash)
    refuse_if_live
    [ -d "$DEST" ] || { echo "nothing to stash: $DEST absent ($("$0" --status))" >&2; exit 1; }
    [ ! -e "$STASH" ] || { echo "refusing: $STASH already exists" >&2; exit 1; }
    mkdir -p "$(dirname "$STASH")" && mv "$DEST" "$STASH"
    echo "stashed any2bazel $(cut -c1-12 "$STASH/.installed-from-sha") -> $STASH  (no-skill window open)"
    exit 0 ;;
  --restore)
    refuse_if_live
    [ -d "$STASH" ] || { echo "nothing to restore: $STASH absent ($("$0" --status))" >&2; exit 1; }
    [ ! -e "$DEST" ] || { echo "refusing: $DEST exists and a stash exists too; resolve by hand" >&2; exit 1; }
    [ "$("$LAB/tools/skill_tree_hash.sh" "$STASH")" = "$(cat "$STASH/.installed-tree-hash")" ] \
      || { echo "refusing: stashed copy no longer matches its content stamp" >&2; exit 1; }
    mv "$STASH" "$DEST"
    echo "restored any2bazel $(cut -c1-12 "$DEST/.installed-from-sha")  (skill window open)"
    exit 0 ;;
esac

SHA=$(git -C "$SRC" rev-parse --verify "${1:-HEAD}^{commit}")
refuse_if_live
[ ! -e "$STASH" ] || { echo "refusing: a stashed copy exists at $STASH; --restore or remove it first" >&2; exit 1; }

tmp=$(mktemp -d "$(dirname "$DEST")/.any2bazel-install.XXXXXX")
git -C "$SRC" archive "$SHA" | tar -x -C "$tmp"
echo "$SHA" > "$tmp/.installed-from-sha"
"$LAB/tools/skill_tree_hash.sh" "$tmp" > "$tmp/.installed-tree-hash"

old=$(cat "$DEST/.installed-from-sha" 2>/dev/null || echo none)
[ -d "$DEST" ] && mv "$DEST" "$tmp.old"
# mktemp -d creates mode 0700, and the runner reads the skill through GROUP
# permission. Without this, a skill-arm run silently had no skill (found while
# integrating the runner).
chgrp -R "$(stat -c %G "$(dirname "$DEST")")" "$tmp"
chmod -R u+rwX,g+rX,g-w,o-rwx "$tmp"
mv "$tmp" "$DEST"
rm -rf "$tmp.old"

echo "installed any2bazel ${SHA:0:12} (was ${old:0:12})"
echo "add this row to SKILL_VERSIONS.md in your records root; say in the second column why the version changed."
echo "If the file does not exist yet, start it with the two header lines:"
echo "| date | what, and why | skill commit | that commit's subject |"
echo "|---|---|---|---|"
echo "| $(date +%F) | installed | \`${SHA:0:8}\` | $(git -C "$SRC" log -1 --format=%s "$SHA") |"
