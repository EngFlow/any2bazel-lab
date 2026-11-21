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

# Initialise a target's git submodules the way its spec says, and PROVE they are populated.
# Run in the repository root. Shared by new_run.sh (the arms' workspace), validate_target_image.sh
# (before a run number exists) and prepare_reference.sh (the reference store), so all three receive
# the same tree. Passed to them as a script body, never read from the lab inside a container.
#
#   init_submodules.sh all            every submodule upstream initialises by default (--recursive)
#   init_submodules.sh PATH [PATH...] exactly these, INCLUDING ones upstream marks `update = none`
#
# ⚠ WHY (blender). `git submodule update --init --recursive` silently SKIPS a submodule
# whose .gitmodules entry says `update = none`, and exits 0. blender's prebuilt dependency set,
# lib/linux_x64, is exactly such a submodule (its other three platforms' sets too), so the old
# `--submodules` reported "initialised" over an empty directory and the agent would have been handed a
# tree its project cannot configure, in the agent's name. `--checkout` overrides `update = none` for the
# paths named; naming them is a spec decision, because it changes the tree both arms receive.
set -uo pipefail
[ $# -gt 0 ] || { echo "usage: init_submodules.sh all | PATH..." >&2; exit 2; }
[ -f .gitmodules ] || { echo "REFUSING: no .gitmodules in $(pwd)" >&2; exit 1; }
declared=$(git config -f .gitmodules --get-regexp '^submodule\..*\.path$' | awk '{print $2}')
mode_of(){ git config -f .gitmodules --get "submodule.$(git config -f .gitmodules --get-regexp '^submodule\..*\.path$' | awk -v p="$1" '$2==p{sub(/^submodule\./,"",$1); sub(/\.path$/,"",$1); print $1}').update" 2>/dev/null || echo checkout; }
populated(){ [ -n "$(git -C "$1" rev-parse --show-toplevel 2>/dev/null)" ] && [ "$(git -C "$1" rev-parse --show-toplevel)" = "$(cd "$1" && pwd -P)" ] \
             && [ -n "$(ls -A "$1" | grep -vx .git)" ]; }

if [ "$1" = all ]; then
  git submodule update --init --recursive || { echo "submodule init FAILED" >&2; exit 1; }
  want=()
  for p in $declared; do [ "$(mode_of "$p")" = none ] || want+=("$p"); done
else
  for p in "$@"; do printf '%s\n' "$declared" | grep -qxF -- "$p" || { echo "REFUSING: $p is not a submodule in .gitmodules" >&2; exit 1; }; done
  git submodule update --init --checkout --recursive -- "$@" || { echo "submodule init FAILED for: $*" >&2; exit 1; }
  want=("$@")
fi

bad=(); for p in ${want[@]+"${want[@]}"}; do populated "$p" || bad+=("$p"); done
[ ${#bad[@]} -eq 0 ] || { echo "SUBMODULES NOT POPULATED after init: ${bad[*]}" >&2; exit 1; }
skipped=(); for p in $declared; do printf '%s\n' "${want[@]}" | grep -qxF -- "$p" || skipped+=("$p"); done
echo "submodules: ${#want[@]} initialised and populated${want[*]:+ (${want[*]})}; ${#skipped[@]} left empty${skipped[*]:+ (${skipped[*]}: upstream marks update = none, or the spec did not name them)}"
