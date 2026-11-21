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

# Pin a copy of the any2bazel differ scripts for JUDGING, independent of what
# inner agents load (and of the no-skill stash).
#
#   tools/judge/install_judge.sh <commit-ish>        # -> /srv/a2b/judge/<sha>/
#
# From `git archive`, like install_skill.sh. The judge SHA is recorded in every
# judge summary.
#
# OWNER-ONLY: /srv/a2b/judge is mode 0700. The runner must not be able to
# read any2bazel's scripts during a no-skill run: one run ran `ls /srv/a2b`
# while looking for the lab's cooldown policy, one step from a runner-readable
# copy. judge_parity.sh stages the scripts into a run's private temp dir at
# verification time, after the agent has exited.
set -euo pipefail
. "$(dirname "$0")/lib.sh"
SRC=${ANY2BAZEL_SRC:-$HOME/projects/any2bazel}
SHA=$(git -C "$SRC" rev-parse --verify "${1:?usage: install_judge.sh <commit-ish>}^{commit}")
DEST="$JUDGE_SRV/$SHA"
if [ -d "$DEST/scripts" ]; then echo "judge $SHA already installed at $DEST"; exit 0; fi
mkdir -p "$JUDGE_SRV"; tmp=$(mktemp -d "$JUDGE_SRV/.install.XXXXXX")
git -C "$SRC" archive "$SHA" scripts | tar -x -C "$tmp"
chmod -R u+rwX,go-rwx "$tmp"
mv "$tmp" "$DEST"
chmod 0700 "$JUDGE_SRV"
"$AS" "$RUNNER_HOME" -- test ! -r "$DEST/scripts/diff.py" || die "runner CAN read $DEST: it must not"
echo "installed judge scripts $SHA -> $DEST"
