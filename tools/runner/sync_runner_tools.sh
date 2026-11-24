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

# Copy the tools the runner uses into /srv/a2b, and refresh its BCR snapshot.
# No sudo: /srv/a2b is owned by the lab owner (tools/runner/setup_runner.sh).
#
#   tools/runner/sync_runner_tools.sh
#
# Copies rather than links, so the runner never reads from the owner's home, and
# pins versions: the runner's claude can't auto-update (it can't write here), so
# a CLI version change is always a deliberate re-sync, recorded in
# /srv/a2b/VERSIONS.
#   tools/runner/sync_runner_tools.sh --snapshot-only    refresh ONLY the runner's BCR snapshot
#
# ⚠ The runner's claude is a FROZEN study condition, declared as A2B_HARNESS_VERSION (tools/lab_setting.sh).
# A plain sync points it at the OWNER's current claude, so once a version is declared it refuses when
# that would move the runner off it, unless A2B_ALLOW_CLI_CHANGE=1 (a deliberate change of conditions,
# the operator's decision). With no version declared yet it syncs and says which version to declare.
# The snapshot refresh a long study needs every few weeks is --snapshot-only, which touches nothing else.
set -euo pipefail
SRV=${A2B_SRV:-/srv/a2b}
. "$(dirname "$0")/paths.sh"
[ -d "$SRV/bin" ] && [ -w "$SRV/bin" ] || { echo "$SRV/bin missing or not writable; run setup_runner.sh first" >&2; exit 1; }
LAB=$(cd "$(dirname "$0")/../.." && pwd)
case "${1:-}" in ""|--snapshot-only) ;; *) echo "usage: sync_runner_tools.sh [--snapshot-only]   (unknown argument '$1'; nothing was done)" >&2; exit 2 ;; esac
if [ "${1:-}" = --snapshot-only ]; then
  "$LAB/tools/cooldown/refresh_bcr_snapshot.sh" "$SRV/bcr-snapshot" 7
  new="bcr     $(git -C "$SRV/bcr-snapshot" log -1 --format='%h %cI')"
  { grep -v '^bcr ' "$SRV/VERSIONS"; echo "$new   (snapshot-only refresh $(date -Is))"; } > "$SRV/VERSIONS.tmp" && mv "$SRV/VERSIONS.tmp" "$SRV/VERSIONS"
  cat "$SRV/VERSIONS"; exit 0
fi

# Both must be on PATH. A shell that is not interactive has neither (SETUP.md, "Shells that are not
# interactive"), and without this check the lines below computed "." for Node's directory and copied
# the CURRENT DIRECTORY into /srv/a2b, which every run's container can read.
for t in claude node; do
  command -v "$t" >/dev/null || { echo "sync_runner_tools: $t is not on PATH (a shell that is not interactive? start with: . ~/.profile; . ~/.nvm/nvm.sh)" >&2; exit 1; }
done
CL=$(readlink -f "$(command -v claude)"); CV=$(basename "$CL")
cur=$(readlink "$SRV/bin/claude" 2>/dev/null || true)
if [ -n "$RUNNER_CLAUDE_FROZEN" ] && [ "claude-$CV" != "$cur" ] && [ "$CV" != "$RUNNER_CLAUDE_FROZEN" ] && [ "${A2B_ALLOW_CLI_CHANGE:-0}" != 1 ]; then
  echo "REFUSING: this would point the runner's claude at $CV (now: ${cur:-none}); the declared version is $RUNNER_CLAUDE_FROZEN (A2B_HARNESS_VERSION)." >&2
  echo "  To refresh only the BCR snapshot: $0 --snapshot-only.  To change the CLI deliberately: A2B_ALLOW_CLI_CHANGE=1, then declare the new version." >&2
  exit 1
fi
[ -n "$RUNNER_CLAUDE_FROZEN" ] || echo "note: no harness version is declared yet. After this sync, set A2B_HARNESS_VERSION=$CV in lab.local.conf (tools/lab_setting.sh)."
[ -x "$SRV/bin/claude-$CV" ] || install -m 0755 "$CL" "$SRV/bin/claude-$CV"
ln -sfn "claude-$CV" "$SRV/bin/claude"

ND=$(dirname "$(dirname "$(readlink -f "$(command -v node)")")"); NV=$(basename "$ND")
[[ "$NV" =~ ^v[0-9] ]] && [ -x "$ND/bin/node" ] || { echo "sync_runner_tools: cannot tell Node's directory from $(command -v node) (got '$ND'); nothing copied" >&2; exit 1; }
# The copy is named for Node's version, and npm can change inside the same Node (npm install -g npm@...).
# A copy made before that kept the old npm, and this script went on reporting it as synced.
npm_of(){ sed -n 's/^ *"version": *"\([^"]*\)".*/\1/p' "$1/lib/node_modules/npm/package.json" 2>/dev/null | head -1; }
if [ -d "$SRV/node-$NV" ] && [ "$(npm_of "$ND")" != "$(npm_of "$SRV/node-$NV")" ]; then
  kept="$SRV/node-$NV.replaced-$(date +%Y%m%dT%H%M%S)"
  [ ! -e "$SRV/node-$NV.new" ] || { echo "$SRV/node-$NV.new is left from an earlier attempt; remove it and re-run" >&2; exit 1; }
  echo "note: npm under Node $NV changed from $(npm_of "$SRV/node-$NV") to $(npm_of "$ND"); copying Node again."
  echo "  The runner's old copy is kept at $kept; delete it when no run is using it."
  cp -a "$ND" "$SRV/node-$NV.new"
  mv "$SRV/node-$NV" "$kept"
  mv "$SRV/node-$NV.new" "$SRV/node-$NV"
fi
[ -d "$SRV/node-$NV" ] || cp -a "$ND" "$SRV/node-$NV"
ln -sfn "node-$NV" "$SRV/node"

"$LAB/tools/cooldown/refresh_bcr_snapshot.sh" "$SRV/bcr-snapshot" 7

{
  echo "synced $(date -Is) from $(hostname)"
  echo "claude  $("$SRV/bin/claude" --version 2>/dev/null)"
  echo "node    $("$SRV/node/bin/node" --version)  npm $("$SRV/node/bin/node" "$SRV/node/lib/node_modules/npm/bin/npm-cli.js" --version)"
  echo "bcr     $(git -C "$SRV/bcr-snapshot" log -1 --format='%h %cI')"
  echo "bazel   $(USE_BAZEL_VERSION=$BAZEL_SEED_VERSION bazel --version 2>/dev/null)   (Bazelisk at /usr/local/bin, asked for the seeded release)"
} | tee "$SRV/VERSIONS"
