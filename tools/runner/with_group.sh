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

# Run one command with the owner's membership of group "runner" in force.
#
#   tools/runner/with_group.sh tools/preflight.sh
#   tools/runner/with_group.sh tools/runner/check_runner.sh --auth
#   tools/runner/with_group.sh bash          # a whole shell: every command typed in it has the group
#
# WHY. setup_runner.sh adds the owner to group "runner", and the lab's tools read the runner's files
# through that group. A session that began before the root step does not have the group until its
# user logs out and in again, and some sessions cannot do that (an AI agent's, a terminal multiplexer's,
# a remote job's). In such a session the tools fail on files that are there: "not set in
# /home/runner/.npmrc", "cannot read ...". This wrapper applies the group for one command, with the
# command's arguments, exit status, input and environment (PATH included) unchanged.
#
# In a session that already has the group it runs the command directly, so it is safe to use always.
# `--needed` prints nothing and exits 0 when this session lacks a group its user has been given
# (so a tool can say so), 1 otherwise.
set -uo pipefail
GROUP=runner
has_now(){ id -nG | tr ' ' '\n' | grep -qx "$GROUP"; }                 # this process
has_in_db(){ id -nG "$(id -un)" 2>/dev/null | tr ' ' '\n' | grep -qx "$GROUP"; }   # the group database
if [ "${1:-}" = --needed ]; then
  ! has_now && has_in_db; exit $?
fi
case "${1:-}" in -h|--help) sed -n '16,31p' "$0"; exit 0 ;; esac
[ $# -gt 0 ] || { sed -n '16,20p' "$0" >&2; exit 2; }
if has_now; then exec "$@"; fi
has_in_db || { echo "with_group: user $(id -un) is not in group $GROUP; run sudo tools/runner/setup_runner.sh first (tools/runner/README.md)" >&2; exit 1; }
# sg hands its command to /bin/sh as one string. The arguments travel in the environment instead,
# quoted by bash for bash, so nothing in them is read by sh.
A2B_WITH_GROUP_ARGV=$(printf '%q ' "$@")
export A2B_WITH_GROUP_ARGV
exec sg "$GROUP" -c 'exec bash -c '\''eval "set -- $A2B_WITH_GROUP_ARGV"; unset A2B_WITH_GROUP_ARGV; exec "$@"'\'' _'
