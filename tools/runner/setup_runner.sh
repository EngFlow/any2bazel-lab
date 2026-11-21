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

# One-time host setup for running inner agents as an unprivileged user.
# Needs root, so the operator runs it, from the lab's root:
#
#   sudo tools/runner/setup_runner.sh
#
# Idempotent: re-running converges to the same state. Every change is listed
# below; nothing else on the system is touched. Undo: tools/runner/README.md.
#
# Design (SECURITY.md §3):
#   runner                 a normal user: locked password, no extra groups, no sudo,
#                          no SSH key, no gh token; gets its own Claude login
#   /home/runner           runner:runner 0750, readable by group runner (the lab owner joins it)
#   /home/runner/w         OWNER:runner 3710: workspaces. The runner may TRAVERSE into
#                          its own run's directory but cannot LIST siblings, so
#                          concurrent runs can't see each other. Sticky: no deleting
#                          others' entries.
#   /home/runner/t         OWNER:runner 3710: per-run private temp dirs (same reason)
#   /home/runner/.claude/skills  OWNER:runner 2750: the owner installs or stashes the
#                          skill; the runner can only read it
#   /home/runner/.npmrc, .bazelrc  symlinks to root-owned cooldown configs in /srv/a2b
#   /srv/a2b               OWNER-owned 0755: the tool copies (claude, node), the BCR
#                          snapshot, and the runner configs. The runner reads, never writes.
#   /etc/sudoers.d/a2b-runner   OWNER may run commands AS runner (never as root)
#                          without a password. The lab's launcher uses this.
#   /etc/apparmor.d/a2b-private-tmp   ONLY where AppArmor restricts unprivileged user
#                          namespaces (Ubuntu 24.04 and later): a profile that lets the lab's
#                          private-/tmp wrapper, and nothing else, create them
#                          (tools/runner/apparmor/a2b-private-tmp).
set -euo pipefail
[ "$(id -u)" -eq 0 ] || { echo "run with sudo" >&2; exit 1; }
OWNER=${SUDO_USER:-}; [ -n "$OWNER" ] && [ "$OWNER" != root ] \
  || { echo "run via sudo from the lab owner's account, not from a root shell" >&2; exit 1; }
R=runner; RH=/home/$R

say(){ printf '  %-44s %s\n' "$1" "$2"; }

if ! id "$R" >/dev/null 2>&1; then
  useradd --create-home --user-group --shell /bin/bash "$R"; say "user $R" "created"
else say "user $R" "exists"; fi
passwd -l "$R" >/dev/null; say "password" "locked (no direct login)"
extra=$(id -Gn "$R" | tr ' ' '\n' | grep -vx "$R" || true)
[ -z "$extra" ] || { echo "REFUSING: $R is in extra groups: $extra" >&2; exit 1; }
say "groups of $R" "$(id -Gn "$R")"

usermod -aG "$R" "$OWNER"; say "$OWNER joins group $R" "done (takes effect in new logins)"

chown "$R:$R" "$RH"; chmod 0750 "$RH"
install -d -o "$OWNER" -g "$R" -m 3710 "$RH/w" "$RH/t"
install -d -o "$R" -g "$R" -m 2750 "$RH/.claude"
install -d -o "$OWNER" -g "$R" -m 2750 "$RH/.claude/skills"
say "directories" "$RH/{w,t} 3710, .claude 2750, .claude/skills 2750"

install -d -o "$OWNER" -g "$OWNER" -m 0755 /srv/a2b /srv/a2b/bin /srv/a2b/runner-config
for f in npmrc bazelrc; do
  [ -e /srv/a2b/runner-config/$f ] || install -o root -g root -m 0644 /dev/null /srv/a2b/runner-config/$f
done
chown root:root /srv/a2b/runner-config; chmod 0755 /srv/a2b/runner-config
printf 'min-release-age=7\nprefix=%s/.npm-global\n' "$RH" > /srv/a2b/runner-config/npmrc
printf '# Supply-chain cooldown for the runner (SECURITY.md §1)\ncommon --registry=file:///srv/a2b/bcr-snapshot\n' > /srv/a2b/runner-config/bazelrc
ln -sfn /srv/a2b/runner-config/npmrc "$RH/.npmrc"; ln -sfn /srv/a2b/runner-config/bazelrc "$RH/.bazelrc"
chown -h root:root "$RH/.npmrc" "$RH/.bazelrc"
say "cooldown configs" "root-owned in /srv/a2b/runner-config, symlinked into $RH"

# Go counts its own commands in files under ~/.config/go/telemetry unless it is told not to. The runner's
# home is shared by every run and checked against a baseline (runner_home.sh), and `go version` alone
# changed a file there. Setting GOTELEMETRY in the environment does not stop it (Go reports that
# variable, it does not read it); this command does, by writing one file, `mode`.
GO=$(command -v go || echo /usr/local/go/bin/go)
if [ -x "$GO" ] && runuser -u "$R" -- env -i HOME="$RH" PATH=/usr/bin:/bin "$GO" telemetry off; then
  say "go telemetry (runner)" "off"
else
  say "go telemetry (runner)" "NOT turned off (no go at $GO?). After installing Go, run this script again"
fi

printf '%s ALL=(%s) NOPASSWD: ALL\n' "$OWNER" "$R" > /etc/sudoers.d/a2b-runner.tmp
chmod 0440 /etc/sudoers.d/a2b-runner.tmp
# (set -e does not fire inside an && chain, so check explicitly.)
if ! visudo -cf /etc/sudoers.d/a2b-runner.tmp >/dev/null; then
  rm -f /etc/sudoers.d/a2b-runner.tmp; echo "REFUSING: generated sudoers rule failed visudo" >&2; exit 1
fi
mv /etc/sudoers.d/a2b-runner.tmp /etc/sudoers.d/a2b-runner
say "sudoers" "$OWNER may run as $R (not root), no password"

LAB=$(cd "$(dirname "$(readlink -f "$0")")/../.." && pwd)
if [ "$(sysctl -n kernel.apparmor_restrict_unprivileged_userns 2>/dev/null)" = 1 ]; then
  install -o root -g root -m 0644 "$LAB/tools/runner/apparmor/a2b-private-tmp" /etc/apparmor.d/a2b-private-tmp
  if apparmor_parser -r /etc/apparmor.d/a2b-private-tmp; then
    say "AppArmor" "user namespaces are restricted here; profile for the private-/tmp wrapper loaded"
  else
    echo "REFUSING to go on: the AppArmor profile for the private-/tmp wrapper did not load" >&2; exit 1
  fi
else say "AppArmor" "no restriction on unprivileged user namespaces here; no profile needed"; fi

echo
echo "Next, as $OWNER (no sudo needed):"
echo "  1. log out and back in so the group membership applies (a session that cannot,"
echo "     an agent's for one: run each lab command through tools/runner/with_group.sh)"
echo "  2. $LAB/tools/runner/sync_runner_tools.sh"
echo "  3. tools/runner/login_runner.sh    # a person, in a terminal: starts the runner's claude; /login, then /exit"
echo "  4. $LAB/tools/runner/check_runner.sh --auth"
