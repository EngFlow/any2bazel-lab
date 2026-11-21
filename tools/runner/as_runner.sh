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

# The ONLY way lab tooling should run a command as the runner user.
#
#   tools/runner/as_runner.sh <dir> -- <command> [args...]
#
# Runs <command> as `runner`, with a clean environment, starting in <dir> (which
# must be accessible to runner: its home, or a workspace).
#
# ⚠ WHY A WRAPPER. `sudo -u runner` keeps the caller's working directory. Relative
# path lookups start from the cwd without re-checking its parents, so a runner
# process that inherits a cwd inside the owner's home can read everything reachable
# from there, even though the home (0750) blocks every absolute path. Found
# in practice: from ~/projects/any2bazel-lab, runner could `ls .`, read
# SECURITY.md and a run's stdout, and list ../any2bazel (the skill source).
# Credentials stayed safe (../.. is the 0750 home). So: leave the owner's tree
# (cd /) BEFORE sudo, then cd to <dir> as runner, and fail if that doesn't work.
#
# Environment: env -i, then only what a build needs. Nothing from the owner's
# environment (tokens, SSH_AUTH_SOCK, nvm, ...) is passed through.
#
# Per-run caches: if <dir> is inside a run's workspace or temp dir
# (/home/runner/{w,t}/NNN) and /home/runner/t/NNN/cache exists, XDG_CACHE_HOME
# points there, so the inner agent AND every later verification or judge command
# in that run use the run's own Bazel output base and caches, never the shared
# ~/.cache. (Otherwise a verification build would silently rebuild into, and
# warm, the shared cache.) Runs without a cache dir are unchanged.
#
# Build environments (stage 2, tools/env/README.md): if <dir> belongs to a run or a reference
# registered to an image in the owner-private registry (~/.local/share/a2b-envs, read HERE, before
# sudo, so runner can't change it), the command runs inside that image via a2b-run-env. Unregistered
# dirs (earlier runs, probes) run on the host as before. A2B_KEEP_CONTAINER=NAME keeps the container
# after exit (the agent's launch, so tools/env/finalize_run_env.sh can commit what it installed).
#
# Per-run config and data: if the run's temp dir has an xdg/ directory
# (new_run.sh creates it), XDG_CONFIG_HOME / XDG_DATA_HOME / XDG_STATE_HOME point into it, as
# XDG_CACHE_HOME does into cache/; likewise a reference store's own xdg/ (prepare_reference.sh). The
# shared home had accumulated state from every test suite (tools/runner/runner_home.sh). Gated on the
# directory existing, so re-judging an earlier run reproduces the environment it ran in.
#
# The Bazel release: every command the lab runs names one (USE_BAZEL_VERSION), so that nothing the lab
# does takes whatever release Bazelisk would pick that day. In a run's workspace or temp dir it is the
# release recorded for that run when it was made (the registry's runs/NNN.bazel: the one the study's
# spec gives the agent, else the lab's seeded release); anywhere else it is the seeded release
# (tools/lab_setting.sh bazel-seed). A caller can name another with A2B_USE_BAZEL_VERSION; the value
# "-" names none, for a caller that wants Bazelisk's own choice. No tool of the lab passes it: an agent
# whose spec names no release is given the seeded one by new_run.sh.
#
# ⚠ EDITING: long-running tools exec this file constantly; replace atomically, never in place.
set -euo pipefail
DIR="${1:?usage: as_runner.sh <dir> -- <command...>}"; shift
[ "${1:-}" = "--" ] && shift
[ $# -gt 0 ] || { echo "as_runner: no command" >&2; exit 2; }
REG=${A2B_ENV_REGISTRY:-$HOME/.local/share/a2b-envs}; IMG=""
if [[ "$DIR" =~ ^/home/runner/[wt]/([0-9]{3})(/|$) ]] && [ -f "$REG/runs/${BASH_REMATCH[1]}" ]; then
  IMG=$(cat "$REG/runs/${BASH_REMATCH[1]}")
elif [[ "$DIR" =~ ^/home/runner/t/ref-([0-9a-f]{24})(/|$) ]] && [ -f "$REG/refs/${BASH_REMATCH[1]}" ]; then
  IMG=$(cat "$REG/refs/${BASH_REMATCH[1]}")
fi
[ -z "$IMG" ] || [[ "$IMG" =~ ^[0-9a-f]{64}$ ]] || { echo "as_runner: bad registry entry for $DIR" >&2; exit 2; }
BZ=${A2B_USE_BAZEL_VERSION:-}
if [ -z "$BZ" ]; then
  if [[ "$DIR" =~ ^/home/runner/[wt]/([0-9]{3})(/|$) ]] && [ -f "$REG/runs/${BASH_REMATCH[1]}.bazel" ]; then
    BZ=$(cat "$REG/runs/${BASH_REMATCH[1]}.bazel")
  else
    read -r BZ _ < <("$(dirname "$(readlink -f "$0")")/../lab_setting.sh" bazel-seed 2>/dev/null) || BZ=""
  fi
fi
[ "$BZ" != - ] || BZ=""
[ -z "$BZ" ] || [[ "$BZ" =~ ^[0-9A-Za-z.+-]+$ ]] || { echo "as_runner: bad Bazel release '$BZ' for $DIR" >&2; exit 2; }
KEEP=${A2B_KEEP_CONTAINER:-}
[ -z "$KEEP" ] || [[ "$KEEP" =~ ^a2b-run-[0-9]{3}$ ]] || { echo "as_runner: bad A2B_KEEP_CONTAINER" >&2; exit 2; }
cd /
exec sudo -n -u runner env -i \
  HOME=/home/runner USER=runner LOGNAME=runner SHELL=/bin/bash \
  LANG="${LANG:-C.UTF-8}" TERM=dumb \
  PATH=/srv/a2b/bin:/srv/a2b/node/bin:/usr/local/go/bin:/usr/local/bin:/usr/bin:/bin \
  DISABLE_AUTOUPDATER=1 ${BZ:+USE_BAZEL_VERSION=$BZ} \
  bash -c 'cd -- "$1" || { echo "as_runner: cannot enter $1 as runner" >&2; exit 126; }
    if [[ "$1" =~ ^/home/runner/[wt]/([0-9]{3})(/|$) ]] && [ -d "/home/runner/t/${BASH_REMATCH[1]}/cache" ]; then
      export XDG_CACHE_HOME="/home/runner/t/${BASH_REMATCH[1]}/cache"
      x="/home/runner/t/${BASH_REMATCH[1]}/xdg"
    elif [[ "$1" =~ ^/home/runner/t/ref-([0-9a-f]{24})(/|$) ]]; then
      x="/home/runner/t/ref-${BASH_REMATCH[1]}/xdg"
      # A reference store has no run cache, so the cache its test suite writes (blender: ~/.cache/thumbnails) goes
      # into its own xdg/ too, when the store has one. NO APOSTROPHES in this block: it is single-quoted.
      [ -d "$x/cache" ] && export XDG_CACHE_HOME="$x/cache"
    fi
    if [ -n "${x:-}" ] && [ -d "$x" ]; then
      export XDG_CONFIG_HOME="$x/config" XDG_DATA_HOME="$x/data" XDG_STATE_HOME="$x/state"
    fi
    img=$2; keep=$3; shift 3
    if [ -n "$img" ]; then exec a2b-run-env ${keep:+--keep "$keep"} "$img" -- "$@"; fi
    exec "$@"' _ "$DIR" "$IMG" "$KEEP" "$@"
