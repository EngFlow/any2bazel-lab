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

# Are the supply-chain cooldowns in force for the given home directory?
#
#   tools/cooldown/check_cooldowns.sh [home]      # default: $HOME
#
# Prints "label|value" lines; exits 1 if any cooldown is missing. Every failure
# names the command that fixes it. Checks the files that take effect, and the
# version of the npm that reads them: `npm config get min-release-age` shows
# neither (it has printed null where the setting worked, and 7 where it did not).
set -uo pipefail
H=${1:-$HOME}
LAB=$(cd "$(dirname "$0")/../.." && pwd)
fail=0

# The fix depends on whose home this is: the runner's configs are root-owned.
if [ "$H" = /home/runner ]; then
  FIX_ALL="sudo $LAB/tools/runner/setup_runner.sh, then $LAB/tools/runner/sync_runner_tools.sh"
  FIX_SNAP="$LAB/tools/runner/sync_runner_tools.sh"
else
  FIX_ALL="$LAB/tools/cooldown/setup_cooldowns.sh"
  FIX_SNAP="$LAB/tools/cooldown/refresh_bcr_snapshot.sh"
fi

# A home this user cannot enter says nothing about what is set in it. The usual cause is the runner's
# home (mode 0750, group runner) from a session that began before the owner was added to that group.
if [ ! -x "$H" ] || [ ! -r "$H" ]; then
  if "$LAB/tools/runner/with_group.sh" --needed; then
    echo "home|cannot read $H: this session began before $(id -un) was added to group runner, so the checks did not run. FIX: log out and in again, or run this command through $LAB/tools/runner/with_group.sh"
  else
    echo "home|cannot read $H as $(id -un) ($(stat -c '%A %U:%G' "$H" 2>/dev/null || echo 'no such directory')), so the checks did not run. FIX: $FIX_ALL"
  fi
  exit 1
fi

# npm: min-release-age (days) in the user config.
d=$(sed -n 's/^min-release-age *= *\([0-9]*\).*/\1/p' "$H/.npmrc" 2>/dev/null | tail -1)
if [ -n "$d" ] && [ "$d" -ge 7 ]; then echo "npm min-release-age|${d} days"
else echo "npm min-release-age|${d:-not set} in $H/.npmrc (need >= 7). FIX: $FIX_ALL"; fail=1; fi

# The setting is only as good as the npm that reads it. An older npm accepts min-release-age in .npmrc and
# ignores it: 11.6.2, which Node 24.13.0 brings, resolved a version one day old with the line above
# reading "7 days". 11.13 is the first version seen to obey it. So look at the npm this home would run:
# the runner's is the copy under /srv/a2b, anyone else's is the one on PATH. The version is read from
# npm's own package.json, beside the file the `npm` link points at.
if [ "$H" = /home/runner ]; then
  npm_bin="${A2B_SRV:-/srv/a2b}/node/bin/npm"
  NPM_FIX="npm install -g npm@<11.13 or later, at least 7 days old>, then $LAB/tools/runner/sync_runner_tools.sh"
else
  npm_bin=$(command -v npm 2>/dev/null || true)
  NPM_FIX="npm install -g npm@<11.13 or later, at least 7 days old>"
fi
npm_js=$(readlink -f "${npm_bin:-/nonexistent}" 2>/dev/null || true)
nv=$(sed -n 's/^ *"version": *"\([^"]*\)".*/\1/p' "$(dirname "$(dirname "${npm_js:-/nonexistent/x/y}")")/package.json" 2>/dev/null | head -1)
if [ -z "$nv" ]; then
  echo "npm version|no npm found (${npm_bin:-none on PATH; with nvm, load it first: . ~/.nvm/nvm.sh}), so nothing shows min-release-age is obeyed. FIX: SETUP.md step 2"; fail=1
elif [ "$(printf '%s\n' 11.13.0 "$nv" | sort -V | head -1)" = 11.13.0 ]; then
  echo "npm version|$nv (obeys min-release-age; 11.13 or later does)"
else
  echo "npm version|$nv IGNORES min-release-age, whatever .npmrc says (need 11.13 or later). FIX: $NPM_FIX"; fail=1
fi

# Bazel: registry pointed at a local snapshot of the BCR, and that snapshot is
# neither too fresh (defeats the cooldown) nor too stale (agents see ancient
# versions, which distorts the migration).
reg=$(sed -n 's#^common --registry=file://\(.*\)$#\1#p' "$H/.bazelrc" 2>/dev/null | tail -1)
if [ -z "$reg" ]; then
  echo "bazel registry|$H/.bazelrc has no 'common --registry=file://<snapshot>' line. FIX: $FIX_ALL"; fail=1
elif [ ! -d "$reg/.git" ]; then
  echo "bazel registry|$H/.bazelrc points at $reg, which is not a BCR snapshot clone. FIX: $FIX_SNAP"; fail=1
else
  age=$(( ( $(date +%s) - $(git -C "$reg" log -1 --format=%ct HEAD) ) / 86400 ))
  if [ "$age" -lt 7 ]; then
    echo "bazel registry|snapshot at $reg is only ${age} days old (need >= 7; someone checked out a newer commit?). FIX: $FIX_SNAP"; fail=1
  elif [ "$age" -gt 30 ] && head=$(git -C "$reg" rev-parse HEAD) \
       && frozen=$(grep -v '^#' "$("$LAB/tools/lab_setting.sh" records-root 2>/dev/null)/conditions/frozen_snapshots.txt" 2>/dev/null \
                   | awk -v h="$head" 'NF && index(h, $1) == 1 {print $2; exit}') && [ -n "$frozen" ]; then
    echo "bazel registry|BCR snapshot, ${age} days old: past the 30-day limit, but frozen for $frozen (conditions/frozen_snapshots.txt in the records root)"
  elif [ "$age" -gt 30 ]; then
    echo "bazel registry|snapshot at $reg is ${age} days old (> 30: agents would see stale versions). FIX: $FIX_SNAP  (a study that must keep it: add it to conditions/frozen_snapshots.txt in the records root, format in tools/cooldown/frozen_snapshots.example.txt)"; fail=1
  else echo "bazel registry|BCR snapshot, ${age} days old"; fi
fi

exit $fail
