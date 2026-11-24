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

# Preconditions for launching a run. Exits non-zero with an actionable message.
#
#   tools/preflight.sh [skill|no-skill]     # default: skill
#
# The arm decides what "correct" means for the skill: installed for skill runs,
# stashed (off the skill path) for no-skill runs. See BASELINE.md.
# The first run died in 3 seconds on item 1; that is why this exists.
set -uo pipefail
cd "$(dirname "$0")/.."
. tools/runner/paths.sh
AS=tools/runner/as_runner.sh
fail=0
say(){ printf '  %-34s %s\n' "$1" "$2"; }

# Inner agents run as the runner user, so what matters is checked AS runner:
# its login, its tools, its skill dir, its cooldowns.
if "$AS" "$RUNNER_HOME" -- true 2>/dev/null; then say "runner user" "reachable via as_runner.sh"
else say "runner user" "UNREACHABLE -> tools/runner/README.md (setup), then check_runner.sh"; fail=1; fi
# The owner reads the runner's files through group runner. A session older than the root step lacks it,
# and then several lines below fail on files that are there.
if tools/runner/with_group.sh --needed; then
  say "this session's groups" "WITHOUT group runner, which $(id -un) was given after this session began -> log out and in again, or run each lab command through tools/runner/with_group.sh (the lines below may fail for this reason alone)"; fail=1
fi

# The access token lives hours and the CLI refreshes it at startup; only a
# lapsed REFRESH token needs a human. That is what killed the first run. Failing on an
# expired access token alone blocked an early run's launch for no reason. The
# credentials file is runner's own (0600), so it is read as runner.
if out=$("$AS" "$RUNNER_HOME" -- python3 -c '
import json, datetime as dt, sys, os
d = json.load(open(os.path.expanduser("~/.claude/.credentials.json")))["claudeAiOauth"]
now = dt.datetime.now(); r = d.get("refreshTokenExpiresAt")
if not d.get("refreshToken") or (r and dt.datetime.fromtimestamp(r / 1000) <= now): sys.exit(1)
exp = dt.datetime.fromtimestamp(d["expiresAt"] / 1000) <= now
print("OK" + ("  (access token expired; refreshed at launch)" if exp else ""))' 2>/dev/null); then
  say "runner OAuth refresh token" "$out"
else
  say "runner OAuth refresh token" "EXPIRED or missing -> the operator, in a terminal: tools/runner/login_runner.sh, then /login, then /exit"; fail=1
fi

for t in claude cmake bazel git jq python3; do
  v=$("$AS" "$RUNNER_HOME" -- bash -c "command -v $t >/dev/null && $t --version 2>&1 | head -1" 2>/dev/null)
  if [ -n "$v" ]; then say "$t (as runner)" "$v"; else say "$t (as runner)" "MISSING from runner's PATH"; fail=1; fi
done
say "  (a run in an image)" "gets the image's cmake, git, jq and python3, not these: tools/env/validate_target_image.sh checks each target's image"
cv=$("$AS" "$RUNNER_HOME" -- /srv/a2b/bin/claude --version 2>/dev/null | cut -d' ' -f1)
if [ -z "$RUNNER_CLAUDE_FROZEN" ]; then say "runner claude CLI" "'${cv:-unreadable}', but NO version is declared -> set A2B_HARNESS_VERSION (lab.local.conf.example): $(tools/lab_setting.sh harness-version 2>&1 | head -1)"; fail=1
elif [ "$cv" = "$RUNNER_CLAUDE_FROZEN" ]; then say "runner claude CLI" "$cv (the declared version, A2B_HARNESS_VERSION)"
else say "runner claude CLI" "'${cv:-unreadable}' is NOT the declared $RUNNER_CLAUDE_FROZEN (A2B_HARNESS_VERSION) -> ln -sfn claude-$RUNNER_CLAUDE_FROZEN /srv/a2b/bin/claude, or tools/runner/sync_runner_tools.sh"; fail=1; fi
if lm=$(tools/lab_setting.sh model 2>&1); then say "launch model" "$lm (A2B_MODEL)"
else say "launch model" "NOT SET -> ${lm#lab_setting: }"; fail=1; fi
# Listing the owner's home, not reading one named key: a key that does not exist is unreadable to everyone.
if "$AS" "$RUNNER_HOME" -- ls "$HOME" >/dev/null 2>&1; then
  say "runner isolation" "BROKEN: runner can list the owner's home -> tools/runner/check_runner.sh"; fail=1
else say "runner isolation" "runner cannot list the owner's home (full suite: tools/runner/check_runner.sh)"; fi

ARM=${1:-skill}
SK=$RUNNER_SKILLS/any2bazel
state=$(tools/install_skill.sh --status)
if [ "$ARM" = no-skill ]; then
  case "$state" in
    stashed*) say "skill (no-skill arm)" "stashed, off the skill path: OK" ;;
    installed*) say "skill (no-skill arm)" "INSTALLED -> tools/install_skill.sh --stash"; fail=1 ;;
    *) say "skill (no-skill arm)" "missing entirely — OK for isolation, but record why"; ;;
  esac
elif [ -f "$SK/SKILL.md" ]; then
  inst=$(cat $SK/.installed-from-sha 2>/dev/null || true)
  say "skill installed" "${inst:0:12}"
  if [ -f "$SK/.installed-tree-hash" ]; then
    [ "$(tools/skill_tree_hash.sh $SK)" = "$(cat $SK/.installed-tree-hash)" ] \
      && say "skill copy matches its stamp" "OK" \
      || { say "skill copy matches its stamp" "MODIFIED -> tools/install_skill.sh ${inst:0:12}"; fail=1; }
  else
    say "skill copy matches its stamp" "UNVERIFIABLE (pre-install_skill.sh copy)"
  fi
  src=${ANY2BAZEL_SRC:-$HOME/projects/any2bazel}
  head=$(git -C "$src" rev-parse HEAD 2>/dev/null || true)
  [ -n "$head" ] && [ "$head" != "$inst" ] \
    && say "  note" "$src is at ${head:0:12}; installed is older/different (fine — just intentional?)"
  if "$AS" "$RUNNER_HOME" -- test -r "$SK/SKILL.md" -a -x "$SK/scripts" 2>/dev/null; then
    say "skill readable by runner" "OK"
  else say "skill readable by runner" "NO (the run would silently have no skill) -> tools/install_skill.sh ${inst:0:12}"; fail=1; fi
  python3 "$SK/tests/test_engine.py" >/dev/null 2>&1 \
    && say "skill self-test" "OK" || { say "skill self-test" "FAILING"; fail=1; }
else
  say "skill installed" "MISSING at $SK ($state) -> tools/install_skill.sh --restore"; fail=1
fi

# Supply-chain cooldowns (SECURITY.md). Checked by the configuration that takes effect and the version of
# the npm that reads it, not by `npm config get`, which shows neither.
# The runner's cooldowns protect inner agents; the owner's protect anything the
# owner still runs.
for h in "$RUNNER_HOME" "$HOME"; do
  who=$([ "$h" = "$RUNNER_HOME" ] && echo runner || echo owner)
  tools/cooldown/check_cooldowns.sh "$h" | while IFS='|' read -r k v; do say "$k ($who)" "$v"; done
  tools/cooldown/check_cooldowns.sh "$h" >/dev/null || fail=1
done

# A pair must not straddle a snapshot refresh (that voids it), and preflight refuses a snapshot
# older than 30 days. So say it BEFORE a pair starts, while refreshing between targets is still allowed.
# Not fatal: it is a scheduling warning, not a broken condition.
if sage=$(( ( $(date +%s) - $(git -C /srv/a2b/bcr-snapshot log -1 --format=%ct HEAD 2>/dev/null || echo 0) ) / 86400 )) && [ "$sage" -ge 24 ] && [ "$sage" -le 30 ]; then
  say "  WARNING" "the runner's BCR snapshot is $sage days old and preflight refuses it after 30: do not START a pair that could outlast $(( 30 - sage )) day(s); refresh first, between targets (tools/runner/sync_runner_tools.sh --snapshot-only)"
fi

# The shared runner home (tools/runner/runner_home.sh). check_containment.sh refuses a launch while it
# differs from its baseline; a home with no baseline recorded differs.
if rh=$(tools/runner/runner_home.sh check 2>&1); then say "runner home" "matches its baseline"
elif printf '%s' "$rh" | grep -q NO-BASELINE; then
  say "runner home" "NO BASELINE recorded -> tools/runner/runner_home.sh baseline, on a home you know is clean (SETUP.md step 10)"; fail=1
else
  say "runner home" "DIFFERS from its baseline ($(printf '%s\n' "$rh" | grep -c -E '^  (ADDED|CHANGED|REMOVED)') path(s)) -> tools/runner/runner_home.sh check"; fail=1
fi

# The base image every run's environment is built on (tools/env/build_base.sh).
if bi=$("$AS" "$RUNNER_HOME" -- a2b-podman image inspect --format '{{.Id}}' localhost/a2b-base:current 2>/dev/null | tail -1) && [ -n "$bi" ]; then
  say "base image" "localhost/a2b-base:current ${bi:0:12}"
else
  say "base image" "localhost/a2b-base:current is ABSENT -> tools/env/build_base.sh"; fail=1
fi

# The resource caps (SECURITY.md section 2). The slice is started when a run is; between runs, and after
# a logout, it has no cgroup, so ask systemd for the unit and not the cgroup for its limits.
if [ "$(systemctl --user show a2b.slice -p LoadState --value 2>/dev/null)" = loaded ] \
   && [ -n "$(systemctl --user show a2b.slice -p FragmentPath --value 2>/dev/null)" ]; then
  say "resource caps (a2b.slice)" "installed: memory $(systemctl --user show a2b.slice -p MemoryMax --value | numfmt --to=iec 2>/dev/null || echo '?'), CPU $(systemctl --user show a2b.slice -p CPUQuotaPerSecUSec --value) per second"
else
  say "resource caps (a2b.slice)" "NOT installed -> tools/caps/install_slice.sh"; fail=1
fi

# The Bazel each run starts with (tools/lab_setting.sh bazel-seed) is copied from the operator's own
# Bazelisk downloads, so it has to be there, with the checksum the setting names.
if [ "$(sha256sum "$BAZEL_SEED_SRC/sha256/$BAZEL_SEED_SHA256/bin/bazel" 2>/dev/null | cut -d' ' -f1)" = "$BAZEL_SEED_SHA256" ]; then
  say "Bazel for runs" "$BAZEL_SEED_VERSION, in your Bazelisk downloads with the expected checksum"
else
  say "Bazel for runs" "$BAZEL_SEED_VERSION is NOT in $BAZEL_SEED_SRC with checksum ${BAZEL_SEED_SHA256:0:12}... -> USE_BAZEL_VERSION=$BAZEL_SEED_VERSION bazel version (once, as yourself)"; fail=1
fi

# Disk floor: parallel Bazel builds grow output bases fast (4 runs: 7.9 GB).
free_gb=$(df -BG --output=avail "$HOME" | tail -1 | tr -dc 0-9)
"$AS" /home/runner/t -- test ! -r /srv/a2b/judge \
  && say "judge scripts (runner)" "unreadable: OK" \
  || { say "judge scripts (runner)" "READABLE: chmod 0700 /srv/a2b/judge"; fail=1; }
# "Unreadable" is also what an absent directory looks like, so ask whether a judge is there at all.
judges=$(find /srv/a2b/judge -mindepth 2 -maxdepth 2 -type d -name scripts 2>/dev/null | awk -F/ '{print substr($(NF-1),1,7)}' | sort | tr '\n' ' ')
[ -n "$judges" ] && say "judge installed" "at ${judges% }" \
  || { say "judge installed" "NONE under /srv/a2b/judge -> tools/judge/install_judge.sh <commit> (SETUP.md step 9)"; fail=1; }
PTW=/srv/a2b/bin/a2b-private-tmp
[ "$(sha256sum "$PTW" 2>/dev/null | cut -d' ' -f1)" = "$(sha256sum tools/runner/a2b-private-tmp | cut -d' ' -f1)" ] \
  && say "private /tmp wrapper" "installed, matches the repo" \
  || { say "private /tmp wrapper" "missing or differs: tools/runner/install_private_tmp.sh"; fail=1; }
# The container tools are installed copies too, and an update of this repository leaves them as they
# were: a run would go on using the old ones without a word.
stale=""
for f in a2b-run-env a2b-podman; do
  [ "$(sha256sum "/srv/a2b/bin/$f" 2>/dev/null | cut -d' ' -f1)" = "$(sha256sum "tools/env/$f" 2>/dev/null | cut -d' ' -f1)" ] || stale="$stale $f"
done
[ -z "$stale" ] && say "container tools" "installed, match the repo" \
  || { say "container tools" "missing or differ from tools/env/:$stale -> tools/env/install_env_tools.sh"; fail=1; }
# The hash says the file is the right one, not that it works: on Ubuntu 24.04 the installed wrapper
# failed for want of an AppArmor profile while this line still read "matches the repo". So run it.
# The private directory cannot itself be under /tmp, which the wrapper mounts over; use the run-temp
# space, as install_private_tmp.sh's self-test does.
PTD="$RUNNER_TMP/pt-preflight-$$"; install -d -m 2770 "$PTD" 2>/dev/null
if "$AS" "$PTD" -- bash -c 'mkdir -m 700 tmp && "$1" "$PWD/tmp" -- true; rc=$?; rmdir tmp 2>/dev/null; exit $rc' _ "$PTW" 2>/dev/null; then
  say "private /tmp wrapper runs" "OK"
else
  say "private /tmp wrapper runs" "NO -> if 'sysctl kernel.apparmor_restrict_unprivileged_userns' prints 1, re-run sudo tools/runner/setup_runner.sh (it installs the wrapper's AppArmor profile)"; fail=1
fi
rmdir "$PTD" 2>/dev/null
floor=$(tools/lab_setting.sh min-free-gb) || floor=100
[ "$free_gb" -ge "$floor" ] && say "free disk" "${free_gb} GB (floor: $floor GB)" \
  || { say "free disk" "${free_gb} GB < $floor GB floor -> free some, or lower A2B_MIN_FREE_GB in lab.local.conf knowingly"; fail=1; }

[ $fail -eq 0 ] && echo "preflight: OK" || echo "preflight: FAILED"
exit $fail
