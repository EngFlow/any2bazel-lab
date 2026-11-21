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

# Start Claude Code as the runner, in a terminal, to log it in, without leaving anything in the runner's
# shared home except the login itself.
#
#   tools/runner/login_runner.sh        # then /login, then /exit
#
# An interactive session writes more than credentials: logs for each connector of the account under
# ~/.cache/claude-cli-nodejs, and a desktop entry under ~/.local/share. Every run shares that home and
# the lab compares it with a baseline before a launch (runner_home.sh), so a plain
# `sudo -u runner -i claude` after the baseline was recorded made the next launch refuse. This starts
# the client with its cache, data and state directories in a scratch directory in the runner's temp
# space, deletes that when the session ends, and then checks the home. The credentials themselves are
# in ~/.claude, which the baseline does not cover.
set -uo pipefail
cd "$(dirname "$0")/../.."
. tools/runner/paths.sh
[ -t 0 ] && [ -t 1 ] || { echo "login_runner: this starts an interactive client and needs a terminal: a person runs it (CLAUDE.md, 'What only the operator can do')" >&2; exit 2; }
# A terminal opened before setup_runner.sh added its user to group runner cannot create the scratch
# directory below. Apply the group and start again, so that any terminal of the operator's will do.
if tools/runner/with_group.sh --needed; then exec tools/runner/with_group.sh tools/runner/login_runner.sh "$@"; fi
S="$RUNNER_TMP/login-$$"; install -d -m 2770 "$S" || exit 1
sudo -n -u "$RUNNER" -i env DISABLE_AUTOUPDATER=1 \
  XDG_CACHE_HOME="$S/cache" XDG_DATA_HOME="$S/data" XDG_STATE_HOME="$S/state" /srv/a2b/bin/claude "$@"
rc=$?
tools/runner/as_runner.sh "$S" -- bash -c 'chmod -R u+rwX . 2>/dev/null; find . -mindepth 1 -delete'; rmdir "$S" \
  || echo "login_runner: could not remove $S; remove it by hand" >&2
out=$(tools/runner/runner_home.sh check 2>&1) && echo "$out" || {
  case "$out" in
    *NO-BASELINE*) echo "runner home: no baseline recorded yet (SETUP.md records it in a later step)" ;;
    *) echo "$out"; echo "login_runner: the session left the paths above in the runner's home. If they are the client's own, move them out with: tools/runner/runner_home.sh archive <a directory of yours>" >&2 ;;
  esac; }
exit $rc
