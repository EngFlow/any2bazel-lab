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

# Put the supply-chain cooldowns in force for the current user. Idempotent;
# edits only its own lines and keeps everything else in ~/.npmrc and ~/.bazelrc.
#
#   tools/cooldown/setup_cooldowns.sh [days]      # default 7
#
# What it does (SECURITY.md §1):
#   ~/.npmrc          min-release-age=<days>
#   ~/.bazelrc        common --registry=file://$HOME/.cache/bcr-snapshot
#   ~/.cache/bcr-snapshot   created or refreshed at the newest BCR commit >= <days> old
# Then runs check_cooldowns.sh, which must pass.
#
# The runner user's cooldowns are set by tools/runner/setup_runner.sh and
# tools/runner/sync_runner_tools.sh instead: its configs are root-owned.
set -euo pipefail
DAYS=${1:-7}
LAB=$(cd "$(dirname "$0")/../.." && pwd)
SNAP="$HOME/.cache/bcr-snapshot"
LINE="common --registry=file://$SNAP"

touch "$HOME/.npmrc" && chmod go-rwx "$HOME/.npmrc"
if grep -q '^min-release-age *=' "$HOME/.npmrc"; then
  sed -i "s/^min-release-age *=.*/min-release-age=$DAYS/" "$HOME/.npmrc"
else
  printf 'min-release-age=%s\n' "$DAYS" >> "$HOME/.npmrc"
fi
echo "~/.npmrc: min-release-age=$DAYS"

touch "$HOME/.bazelrc"
other=$(grep -E '^\s*(common|build|fetch|query|sync)\s+--registry=' "$HOME/.bazelrc" | grep -vxF "$LINE" || true)
if [ -n "$other" ]; then
  echo "REFUSING: ~/.bazelrc already sets a different registry:" >&2
  echo "$other" >&2
  echo "Remove or comment out that line (it would override or conflict), then re-run." >&2
  exit 1
fi
if ! grep -qxF "$LINE" "$HOME/.bazelrc"; then
  printf '\n# Supply-chain cooldown (any2bazel-lab SECURITY.md): modules resolve from a BCR\n# snapshot >= %s days old. Refresh: %s/tools/cooldown/refresh_bcr_snapshot.sh\n%s\n' \
    "$DAYS" "$LAB" "$LINE" >> "$HOME/.bazelrc"
fi
echo "~/.bazelrc: $LINE"

"$LAB/tools/cooldown/refresh_bcr_snapshot.sh" "$SNAP" "$DAYS"
"$LAB/tools/cooldown/check_cooldowns.sh" "$HOME" | tr '|' '\t'
