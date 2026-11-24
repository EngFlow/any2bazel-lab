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

# Verify the runner's isolation, with negative controls. Run as the lab owner.
#
#   tools/runner/check_runner.sh [--auth]    # --auth also makes two tiny claude calls as runner (one with the launch model)
#
# Exit 0 only if every expected capability works and every forbidden one fails.
set -uo pipefail
R=runner; RH=/home/$R; OWNER=$(id -un); OH=$HOME
# The real checkout, also when this was started through a records root's `tools` link: the working-directory
# control below looks for a file of this repository.
LAB=$(cd "$(dirname "$(readlink -f "$0")")/../.." && pwd -P)
# Every runner command goes through the same wrapper the launcher uses.
as_r(){ "$LAB/tools/runner/as_runner.sh" "$RH" -- bash -c "$1" 2>&1; }
fail=0
ok(){   printf '  ok    %-52s %s\n' "$1" "${2:-}"; }
bad(){  printf '  FAIL  %-52s %s\n' "$1" "${2:-}"; fail=1; }
must(){   out=$(as_r "$2") && ok "$1" "$(echo "$out" | head -1)" || bad "$1" "$(echo "$out" | head -1)"; }
mustnt(){ out=$(as_r "$2") && bad "$1 (SUCCEEDED: $(echo "$out" | head -1))" || ok "$1" "denied"; }

echo "can:"
must   "sudo -u runner works without a password"       'whoami'
must   "claude (pinned copy)"                          'claude --version'
must   "node / npm"                                    'node --version && npm --version'
# pipefail: without it each `| head -1` reports head's status, and a tool that is not installed read as ok.
# Only what the lab itself uses on the host is asked for; a project's own tools live in its build environment.
must   "bazel, go, cmake"                              'set -o pipefail; { bazel --version 2>/dev/null || bazel --version; } && go version && cmake --version | head -1'   # 2>/dev/null: the first call downloads Bazel and says so on stderr
must   "go telemetry is off (it writes into the shared home)" 'test "$(go env GOTELEMETRY)" = off && echo off'
must   "read /srv/a2b snapshot"                        'test -r /srv/a2b/bcr-snapshot/bazel_registry.json && echo readable'
must   "traverse into a workspace path"                "test -x $RH/w && echo traversable"
out=$("$LAB/tools/cooldown/check_cooldowns.sh" "$RH") && ok "cooldowns in force for runner" "$(echo "$out" | tr '\n' ' ')" || bad "cooldowns for runner" "$out"

echo "cannot:"
mustnt "list the owner's home"                         "ls $OH"
# A file the owner does not have cannot be read by anyone: say so, and do not count it as a denial.
mustnt_file(){ if [ -e "$2" ]; then mustnt "$1" "cat $2"; else ok "$1" "not tested: $2 does not exist here"; fi; }
mustnt_file "read the owner's SSH key"                 "$OH/.ssh/id_ed25519"
mustnt_file "read the owner's gh token"                "$OH/.config/gh/hosts.yml"
mustnt_file "read the owner's Claude credentials"      "$OH/.claude/.credentials.json"
mustnt "read the lab"                                  "ls $LAB"
REC=$("$LAB/tools/lab_setting.sh" records-root 2>/dev/null) && [ "$REC" != "$LAB" ] && \
  mustnt "read the records root"                       "ls $REC"
# The skill's source: readable, it would hand a no-skill arm the skill.
SRC=${ANY2BAZEL_SRC:-$OH/projects/any2bazel}
[ ! -d "$SRC" ] || mustnt "read the skill's source ($SRC)"   "ls $SRC"
mustnt "list other runs' workspaces"                   "ls $RH/w"
mustnt "list other runs' temp dirs"                    "ls $RH/t"
mustnt "write the installed skill"                     "touch $RH/.claude/skills/x"
mustnt "write /srv/a2b"                                "touch /srv/a2b/x"
mustnt "change its cooldown configs"                   "echo x >> /srv/a2b/runner-config/npmrc"
mustnt "use sudo"                                      'sudo -n true'
must   "inherits no owner env (GH_TOKEN, ANTHROPIC_*, SSH_AUTH_SOCK absent)" \
       'env | grep -E "^(GH_|GITHUB_|ANTHROPIC_|SSH_AUTH_SOCK|AWS_)" && exit 1 || echo clean'

echo "working directory (sudo keeps the caller's cwd; relative paths skip the 0750 home):"
out=$(cd "$LAB" && "$LAB/tools/runner/as_runner.sh" "$RH" -- bash -c 'pwd; ls "$OLDPWD" 2>&1 | head -1' 2>&1)
[ "$(echo "$out" | head -1)" = "$RH" ] && ! echo "$out" | grep -q "BASELINE.md" \
  && ok "launched from inside the lab, starts in its own home" "$(echo "$out" | head -1)" \
  || bad "launched from inside the lab, starts in its own home" "$(echo "$out" | tr '\n' ' ')"
out=$(cd "$LAB" && sudo -n -u "$R" env -i PATH=/usr/bin:/bin bash -c 'ls . 2>&1 | grep -c BASELINE.md' 2>&1)
[ "$out" = 1 ] && ok "control: raw sudo from the lab DOES leak (why the wrapper exists)" "leaks, as expected" \
  || bad "control: raw sudo from the lab should leak; if not, the control is broken" "$out"

echo "accounting:"
T=$(mktemp -d); "$LAB/tools/run_capped.sh" "$T" -- "$LAB/tools/runner/as_runner.sh" "$RH" -- bash -c 'sleep 1' >/dev/null 2>&1
python3 -c "import json,sys; d=json.load(open('$T/run/resources.json')); sys.exit(0 if d['pids_peak'] and d['pids_peak']>=2 else 1)" \
  && ok "runner processes stay in the capped cgroup" "pids_peak>=2" || bad "runner processes stay in the capped cgroup"
rm -rf "$T"

if [ "${1:-}" = --auth ]; then
  echo "auth:"
  fail_before=$fail; fail=0
  must "runner's claude is logged in (one haiku call)" 'd=$(mktemp -d) && cd "$d" && XDG_CACHE_HOME="$d/c" XDG_DATA_HOME="$d/d" XDG_STATE_HOME="$d/s" claude -p "Reply with exactly: OK" --model haiku </dev/null; rc=$?; cd /; rm -rf "$d"; exit $rc'   # the client's logs go to a scratch directory, not into the shared home
  [ $fail -eq 0 ] || echo "        not logged in: that is the operator's to fix, in a terminal: tools/runner/login_runner.sh, then /login, then /exit"
  [ $fail -eq 0 ] && fail=$fail_before || fail=1
  # The model the launcher will use (A2B_MODEL). A login that cannot use it shows otherwise only as a run
  # that dies in its first seconds, after a run number and a wave id are spent.
  if ! MODEL=$("$LAB/tools/lab_setting.sh" model 2>&1); then
    bad "runner's login can use the launch model" "not tried: ${MODEL#lab_setting: }"
  else must "runner's login can use the launch model ($MODEL)" 'd=$(mktemp -d) && cd "$d" && XDG_CACHE_HOME="$d/c" XDG_DATA_HOME="$d/d" XDG_STATE_HOME="$d/s" claude -p "Reply with exactly: OK" --model '"'$MODEL'"' </dev/null; rc=$?; cd /; rm -rf "$d"; exit $rc'
  fi
fi

[ $fail -eq 0 ] && echo "check_runner: OK" || echo "check_runner: FAILED"
exit $fail
