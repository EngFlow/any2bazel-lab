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

# Shared locations for running inner agents as the runner user. Sourced, not run.
# See SECURITY.md §3 and tools/runner/README.md.
RUNNER=runner
RUNNER_HOME=/home/runner
RUNNER_WS=/home/runner/w          # workspaces: /home/runner/w/NNN/<repo>
RUNNER_TMP=/home/runner/t         # per-run private TMPDIR: /home/runner/t/NNN
RUNNER_SKILLS=/home/runner/.claude/skills
RUNNER_PROJECTS=/home/runner/.claude/projects
RUNNER_UID=$(id -u "$RUNNER" 2>/dev/null || echo 0)
HOLDING=${A2B_HOLDING:-$HOME/.local/share/lab-holding}
# Where install_skill.sh --stash puts the runner's skill during a no-skill window.
# Owner-private (the runner cannot read the owner's home). Single definition:
# new_run.sh reads the withheld version's stamp from here.
SKILL_STASH=${A2B_SKILL_STASH:-$HOME/.local/share/skill-stash/runner}
# Per-run cold caches: XDG_CACHE_HOME=$RUNNER_TMP/NNN/cache
# holds that run's Bazel output base, install base, repository cache, Bazelisk
# and pip/npm caches. as_runner.sh sets it for any command in a run's space.
# The Bazel binary is pre-seeded from the owner's Bazelisk cache (owner-writable
# only, never the runner's), verified against the release checksum.
# Which release is the operator's setting (A2B_BAZEL_VERSION and A2B_BAZEL_SHA256, tools/lab_setting.sh),
# 9.2.0 by default. If the setting is refused, its message has just been printed, and the hash below is
# one no file can have, so that no check of the seed passes by comparing two empty strings.
read -r BAZEL_SEED_VERSION BAZEL_SEED_SHA256 < <("$(dirname "${BASH_SOURCE[0]}")/../lab_setting.sh" bazel-seed) || true
: "${BAZEL_SEED_VERSION:=unset}" "${BAZEL_SEED_SHA256:=the-bazel-seed-setting-was-refused}"
BAZEL_SEED_SRC=${A2B_BAZEL_SEED_SRC:-$HOME/.cache/bazelisk/downloads}
run_cache_of(){ echo "$RUNNER_TMP/$1/cache"; }   # NNN -> cache dir
# Claude Code keys a session's project dir and scratchpad on its cwd, '/' -> '-'.
slug_of(){ echo "$1" | tr '/' '-'; }
# The version of the inner agent's client is a FROZEN condition of a study, declared by the operator
# as A2B_HARNESS_VERSION (tools/lab_setting.sh). Empty here when it is not declared: preflight.sh then
# refuses a launch, and it refuses on any other version. sync_runner_tools.sh refuses to move the
# runner's client off the declared version. The lab's second study froze 2.1.270 this way after the
# owner's own client moved on mid-study and an old sync would have repointed the runner's at it.
RUNNER_CLAUDE_FROZEN=$("$(dirname "${BASH_SOURCE[0]}")/../lab_setting.sh" harness-version 2>/dev/null || true)
