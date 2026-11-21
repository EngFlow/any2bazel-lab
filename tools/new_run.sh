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

# Allocate and scaffold a run directory. Parallel-safe.
#
#   tools/new_run.sh [--arm skill|no-skill] [--paired-with NNN] [--commit SHA] [--submodules | --submodule PATH...]
#                    [--allow-target-claude-md] [--image IMAGE] [--allow-vendored-bazel DIR]... <upstream-url> [slug]
#
# --claude-env "K=V ...": environment for the agent's claude process, identical for both arms of a
# study (for example CLAUDE_CODE_DISABLE_BACKGROUND_TASKS=1 plus long Bash timeouts, after a pilot run
# ended its -p session with a background build pending). Recorded in target.json `agent_env`.
# --allow-vendored-bazel DIR: Bazel files under DIR (relative to the repo root) belong to vendored
# third-party code the upstream ships (MySQL's extra/abseil, extra/protobuf, ...), not to a migration
# already done. They don't refuse the target; their count per directory is recorded in target.json.
#
# --image IMAGE (stage 2, tools/env/README.md): the run executes inside that build environment.
# The image is registered for this run number (tools/env/registry.sh); every as_runner.sh command in
# the run's space then runs in a container of it: the clone, the agent, the reference, the judge.
# The agent's container is kept after exit and committed by tools/env/finalize_run_env.sh, so
# what the agent installed is recorded and the verification builds see it.
#
# --arm defaults to "skill". See BASELINE.md. The no-skill prompt differs from the
# skill arm's by the /any2bazel line only. Launch flags are IDENTICAL; the arm's
# treatment is whether any2bazel is on the skill path (tools/install_skill.sh
# --stash / --restore), which the launcher's preflight checks.
#
# --commit pins the target; both members of a pair must use the same one.
# --allow-target-claude-md accepts a CLAUDE.md the UPSTREAM project ships (pono
# does). It is part of the real project, both arms receive it, and it is not a
# hint from us — record it in the manifest.
#
# Allocation takes a lock (tools/alloc_run_number.sh), so parallel calls get different
# numbers. Never pick a run number by hand, and never reuse or renumber one.
#
# The target is cloned AS THE RUNNER USER into /home/runner/w/NNN/<repo>, and
# runs/NNN-slug/target is a symlink to it. The inner agent runs as runner too
# (SECURITY.md §3): it cannot read the owner's credentials, the lab, or other
# runs. The path is neutral on purpose: no "any2bazel", no "noskill", no "lab".
# Each run also gets a private TMPDIR, /home/runner/t/NNN, which holds Claude
# Code's scratchpad, so concurrent runs can't list each other's.
set -euo pipefail

. "$(dirname "$0")/lab_env.sh" || exit 1   # to the records root, wherever this was started (tools/lab_env.sh)
ROOT=$PWD
. tools/runner/paths.sh
[ -d "$RUNNER_WS" ] || { echo "no runner workspace root $RUNNER_WS: set up the runner first (tools/runner/README.md)" >&2; exit 1; }

ARM=skill; PAIRED=""; COMMIT=""; ALLOW_CLAUDE_MD=0; ALLOW_AGENT_CFG=0; IMAGE=""; VENDORED=(); AGENT_ENV=""; CAPS=""; SUBMODULES=0; SUBPATHS=(); LFS=""
while [ $# -gt 0 ]; do
  case "$1" in
    --arm) ARM="$2"; shift 2 ;;
    --paired-with) PAIRED="$2"; shift 2 ;;
    --submodules) SUBMODULES=1; shift ;;
    --submodule) [[ "$2" =~ ^[A-Za-z0-9._/-]+$ ]] && [[ "$2" != /* ]] && [[ "$2" != *..* ]] || { echo "bad --submodule $2" >&2; exit 2; }
                 SUBPATHS+=("$2"); SUBMODULES=1; shift 2 ;;
    --lfs) [ "$2" = skip ] || { echo "--lfs: only 'skip' is implemented (got '$2'); record anything else in the spec, not here" >&2; exit 2; }
           LFS="$2"; shift 2 ;;
    --caps) CAPS="$2"; shift 2 ;;
    --commit) COMMIT="$2"; shift 2 ;;
    --allow-target-claude-md) ALLOW_CLAUDE_MD=1; shift ;;
    --allow-upstream-agent-config) ALLOW_CLAUDE_MD=1; ALLOW_AGENT_CFG=1; shift ;;
    --image) IMAGE="$2"; shift 2 ;;
    --claude-env) for kv in $2; do [[ "$kv" =~ ^[A-Z][A-Z0-9_]*=[A-Za-z0-9._:/-]*$ ]] || { echo "bad --claude-env entry: $kv" >&2; exit 2; }; done
                  AGENT_ENV="$2"; shift 2 ;;
    --allow-vendored-bazel) [[ "$2" =~ ^[A-Za-z0-9._/-]+$ ]] && [[ "$2" != /* ]] && [[ "$2" != *..* ]] || { echo "bad --allow-vendored-bazel $2" >&2; exit 2; }
                            VENDORED+=("${2%/}"); shift 2 ;;
    -h|--help) sed -n '16,38p' "$0"; exit 0 ;;
    *) break ;;
  esac
done
case "$ARM" in skill|no-skill) ;; *) echo "--arm must be 'skill' or 'no-skill'" >&2; exit 2 ;; esac
# Pinned model id (A2B_MODEL, tools/lab_setting.sh). Used in the launch flags, target.json, and MANIFEST.
MODEL=$(tools/lab_setting.sh model) || exit 1

URL="${1:?usage: tools/new_run.sh [--arm skill|no-skill] [--paired-with NNN] [--commit SHA] [--allow-target-claude-md] <upstream-url> [slug]}"
SLUG="${2:-$(basename "$URL" .git | tr '[:upper:]' '[:lower:]' | tr -c 'a-z0-9-' '-' | sed 's/-*$//')}"
[ "$ARM" = no-skill ] && SLUG="$SLUG-noskill"
# check_containment.sh refuses a launch whose workspace path names the experiment, and the path ends in
# the repository's name. Say so now, before a run number is spent on a run that could never launch.
if basename "$URL" .git | grep -qiE 'any2bazel|skill|lab'; then
  echo "REFUSING: the repository's name, $(basename "$URL" .git), contains 'lab', 'skill' or 'any2bazel'. The inner agent's workspace path would carry that word, and tools/check_containment.sh refuses the launch (it reads as naming the experiment). Use a mirror or fork of the project under another name." >&2
  exit 2
fi

# --- the canonical skill-arm prompt ---------------------------------------
# templates/prompt.txt is the baseline for every run: the bytes of the first lab's first run. The
# no-skill prompt is DERIVED from it by deleting the invocation line and the blank line after it,
# never retyped, so the two arms provably differ in that one respect only. It ships with the tools
# (it used to be read from that run's own record, which only the first lab has).
BASE="$A2B_LAB/templates/prompt.txt"
[ -f "$BASE" ] || { echo "missing $BASE — the canonical prompt" >&2; exit 1; }
[ "$(sed -n 1p "$BASE")" = "/any2bazel" ] && [ -z "$(sed -n 2p "$BASE")" ] \
  || { echo "$BASE no longer starts with '/any2bazel' + blank line; fix the derivation" >&2; exit 1; }

# --- what can refuse without a clone refuses now, before a number is spent ----
# Each of these is checked again where it is used, below; here they cost nothing. (The checks that
# need the target's tree, such as Bazel files already in it, cannot be made before the clone.)
pre(){ echo "REFUSING before allocating a run number: $*" >&2; exit 1; }
if [ -n "$IMAGE" ]; then
  [[ "$(tools/env/registry.sh resolve "$IMAGE" 2>/dev/null)" =~ ^[0-9a-f]{64}$ ]] || pre "image $IMAGE not found for runner (tools/env/build_target_image.sh)"
else
  [ "$(sha256sum /srv/a2b/bin/a2b-private-tmp 2>/dev/null | cut -d' ' -f1)" = "$(sha256sum tools/runner/a2b-private-tmp | cut -d' ' -f1)" ] \
    || pre "/srv/a2b/bin/a2b-private-tmp is missing or differs from tools/runner/a2b-private-tmp: tools/runner/install_private_tmp.sh"
fi
[ "$(sha256sum "$BAZEL_SEED_SRC/sha256/$BAZEL_SEED_SHA256/bin/bazel" 2>/dev/null | cut -d' ' -f1)" = "$BAZEL_SEED_SHA256" ] \
  || pre "the Bazel seed is missing or has the wrong hash (fetch it once as yourself: USE_BAZEL_VERSION=$BAZEL_SEED_VERSION bazel version)"
git -C /srv/a2b/bcr-snapshot rev-parse --short HEAD >/dev/null 2>&1 || pre "cannot read the runner's BCR snapshot (/srv/a2b/bcr-snapshot): tools/runner/sync_runner_tools.sh --snapshot-only"
case " ${AGENT_ENV:-} " in *" ENABLE_CLAUDEAI_MCP_SERVERS=false "*) ;; *" ENABLE_CLAUDEAI_MCP_SERVERS="*) pre "--claude-env may not re-enable claude.ai connectors" ;; esac

# --- allocate the next id, atomically ---------------------------------------
# Under a lock (tools/alloc_run_number.sh). The earlier `mkdir runs/NNN` + rename was not atomic: the
# rename freed the claimed name, and a racing allocation took the same number.
id=$(tools/alloc_run_number.sh "$SLUG") || { echo "could not allocate a run number" >&2; exit 1; }
D="runs/$id-$SLUG"
mkdir -p "$D/run"
echo "allocated $D  (arm: $ARM${PAIRED:+, paired with $PAIRED})"
IMAGE_ID=""
if [ -n "$IMAGE" ]; then
  IMAGE_ID=$(tools/env/registry.sh resolve "$IMAGE")
  [[ "$IMAGE_ID" =~ ^[0-9a-f]{64}$ ]] || { echo "image $IMAGE not found for runner (tools/env/build_target_image.sh)" >&2; exit 1; }
  tools/env/registry.sh set-base "$id" "$IMAGE_ID"; tools/env/registry.sh set-run "$id" "$IMAGE_ID"
  echo "environment: container, $IMAGE (${IMAGE_ID:0:12})"
fi

# --- clone the target, pristine, as runner --------------------------------
WS="$RUNNER_WS/$id/$(basename "$URL" .git)"
TMPD="$RUNNER_TMP/$id"
[ ! -e "$RUNNER_WS/$id" ] && [ ! -e "$TMPD" ] \
  || { echo "REFUSING: $RUNNER_WS/$id or $TMPD already exists (stale run? move it to holding)" >&2; exit 1; }
# Owner-created, group runner (setgid parent), group-writable: runner can
# create inside, and nobody but runner and owner can see in.
install -d -m 2770 "$RUNNER_WS/$id" "$TMPD"
AS=tools/runner/as_runner.sh
# Cold per-run cache, with only the Bazel binary pre-seeded (paths.sh). The seed
# is streamed from the owner's copy after checking its hash, so nothing a
# previous inner agent could have written reaches this run.
SEEDBIN="$BAZEL_SEED_SRC/sha256/$BAZEL_SEED_SHA256/bin/bazel"
[ "$(sha256sum "$SEEDBIN" 2>/dev/null | cut -d' ' -f1)" = "$BAZEL_SEED_SHA256" ] \
  || { rmdir "$RUNNER_WS/$id" "$TMPD"; echo "Bazel seed missing or wrong hash: $SEEDBIN (fetch it once as yourself: USE_BAZEL_VERSION=$BAZEL_SEED_VERSION bazel version)" >&2; exit 1; }
tar -C "$BAZEL_SEED_SRC" -cf - "sha256/$BAZEL_SEED_SHA256/bin/bazel" "metadata/bazelbuild/bazel-$BAZEL_SEED_VERSION-linux-x86_64" \
  | "$AS" "$TMPD" -- bash -c 'mkdir -p cache/bazelisk/downloads && tar -x -C cache/bazelisk/downloads' \
  || { echo "could not seed $TMPD/cache as runner" >&2; exit 1; }
echo "cache: cold, $TMPD/cache (Bazel $BAZEL_SEED_VERSION seeded)"
# Private /tmp: the launch runs claude under a2b-private-tmp, which
# bind-mounts this directory over /tmp for the agent and its children only.
PTW=/srv/a2b/bin/a2b-private-tmp
[ -n "$IMAGE" ] || [ "$(sha256sum "$PTW" 2>/dev/null | cut -d' ' -f1)" = "$(sha256sum tools/runner/a2b-private-tmp | cut -d' ' -f1)" ] \
  || { echo "$PTW missing or differs from tools/runner/a2b-private-tmp: tools/runner/install_private_tmp.sh" >&2; exit 1; }
"$AS" "$TMPD" -- mkdir -m 700 tmp
# Per-run config and data dirs: as_runner.sh points XDG_CONFIG_HOME,
# XDG_DATA_HOME and XDG_STATE_HOME here whenever this directory exists, so what the agent's tools and
# the project's tests write to "~/.config" and "~/.local/share" stays with this run instead of reaching
# the next one through the shared home. What ignores XDG is caught by tools/runner/runner_home.sh.
"$AS" "$TMPD" -- mkdir -p xdg/config xdg/data xdg/state
echo "config/data: per run, $TMPD/xdg (XDG_CONFIG_HOME, XDG_DATA_HOME, XDG_STATE_HOME)"
PT_SHA=$(sha256sum "$PTW" | cut -d' ' -f1)
if [ -n "$IMAGE" ]; then echo "tmp: private, the container's own /tmp"
else echo "tmp: private, $TMPD/tmp (a2b-private-tmp ${PT_SHA:0:12})"; fi
# In a container run, record the versions offered INSIDE the image, not the host's.
# The Bazel release of this run: the one the spec gives the agent (USE_BAZEL_VERSION in --claude-env),
# else the lab's seeded release, which is then added to the agent's environment and recorded with the
# rest of it (target.json `agent_env`). Without that the agent would get whatever release Bazelisk
# calls the newest on the day it runs, which can change between the two arms of a pair. Every later
# lab command in this run's space uses the same release (as_runner.sh reads this file), so the judge
# builds with the release the agent was given.
RUN_BZ=$(printf '%s\n' $AGENT_ENV | sed -n 's/^USE_BAZEL_VERSION=//p' | tail -1)
BZ_FROM="the spec's --claude-env"
if [ -z "$RUN_BZ" ]; then
  RUN_BZ=$BAZEL_SEED_VERSION; BZ_FROM="the lab's seeded release: the spec's --claude-env named none"
  AGENT_ENV="${AGENT_ENV:+$AGENT_ENV }USE_BAZEL_VERSION=$RUN_BZ"
  echo "note: the spec names no Bazel release (no USE_BAZEL_VERSION in --claude-env), so the agent gets the lab's seeded release, $RUN_BZ. It is added to the agent's environment and recorded in run/target.json. To choose another, name it in the spec's --claude-env." >&2
fi
REG=${A2B_ENV_REGISTRY:-$HOME/.local/share/a2b-envs}; mkdir -p "$REG/runs" && chmod 700 "$REG" && echo "$RUN_BZ" > "$REG/runs/$id.bazel"
ENV_OFFERED=""
if [ -n "$IMAGE" ]; then
  ENV_OFFERED=$(A2B_USE_BAZEL_VERSION="$RUN_BZ" "$AS" "$TMPD" -- bash -c 'for c in "bazel --version" "cmake --version" "gcc -dumpfullversion" "python3 --version" "claude_cli claude --version" "node --version" "bison --version" "flex --version" "ninja --version" "meson --version"; do n=${c%% *}; cmd=$c; [ "$n" = claude_cli ] && cmd=${c#claude_cli }; printf "%s\t%s\n" "$n" "$($cmd 2>/dev/null | head -1)"; done')
fi
# --- git-lfs ---------------------------------------------------------------------------------
# ⚠ learned the hard way (blender, 2026-09-19). blender tracks 6,892 files in git-lfs, and ONE of
# them 404s on the server today, so a faithful clone of its pinned commit is impossible: the clone
# succeeds and the CHECKOUT fails ("smudge filter lfs failed"), leaving a half-populated tree. Inside
# a run that would be recorded as the agent's problem. `lfs: "skip"` in the target spec clones with
# LFS content left as pointer files — a real deviation from upstream, so it is pre-registered per
# target and applied identically in both arms, never chosen on the day.
LFS_ENV=()
if [ "$LFS" = skip ]; then
  LFS_ENV=(GIT_LFS_SKIP_SMUDGE=1)
  echo "git-lfs: content NOT fetched (spec: lfs=skip); tracked files are pointer files"
fi
"$AS" "$RUNNER_WS/$id" -- env ${LFS_ENV[@]+"${LFS_ENV[@]}"} git clone -q "$URL" "$(basename "$WS")" \
  || { rmdir "$RUNNER_WS/$id" "$TMPD" 2>/dev/null
       echo "clone as runner failed (runner can't read the owner's home, and git refuses repos owned by another user). $D keeps its number; mark it abandoned or remove it if it was a test." >&2; exit 1; }
ln -s "$WS" "$D/target"
[ -z "$COMMIT" ] || "$AS" "$WS" -- env ${LFS_ENV[@]+"${LFS_ENV[@]}"} git checkout -q "$COMMIT"
SHA=$("$AS" "$WS" -- git rev-parse HEAD)
echo "cloned $URL @ ${SHA:0:12}"

# --- git submodules ------------------------------------------------------------------------------
# ⚠ learned the hard way (FreeCAD). A plain clone leaves submodules empty, and a project
# that needs them stops at configure: "The OndselSolver git submodule is not available. Please run
# git submodule update --init". Inside a RUN that failure would be recorded as something the AGENT
# did — the lab would have handed it a tree the project cannot build and then measured the result.
#
# Not done unconditionally: initialising submodules on a project that does not need them changes the
# tree the agent sees, and the prompt is byte-identical across runs precisely so the INPUT is too.
# --submodules is set from the target spec (`"submodules": true`) by tools/wave/scaffold.sh, so it is
# a per-target, pre-registered property rather than an operator's choice on the day.
if [ "$SUBMODULES" = 1 ]; then
  if ! "$AS" "$WS" -- test -f .gitmodules; then
    echo "REFUSING: --submodules was given but $URL has no .gitmodules at ${SHA:0:12}" >&2; exit 1
  fi
  # tools/runner/init_submodules.sh: `all`, or exactly the spec's named paths (which may be ones upstream
  # marks `update = none`, blender's lib/linux_x64), and it PROVES each is populated. The old
  # `git submodule update --init --recursive` skipped update=none silently and exited 0, and the count
  # below it included uninitialised entries, so it reported success over an empty directory.
  if [ ${#SUBPATHS[@]} -gt 0 ]; then SUBARGS=("${SUBPATHS[@]}"); else SUBARGS=(all); fi
  SUBOUT=$("$AS" "$WS" -- env ${LFS_ENV[@]+"${LFS_ENV[@]}"} bash -c "$(cat tools/runner/init_submodules.sh)" _ "${SUBARGS[@]}" 2>&1) \
    || { printf '%s\n' "$SUBOUT" >&2; echo "submodule init failed for $D; the run is not launchable" >&2; exit 1; }
  printf '%s\n' "$SUBOUT" | tail -1
elif "$AS" "$WS" -- test -f .gitmodules; then
  # Say it out loud rather than let a configure failure say it later, in the agent's name.
  echo "NOTE: $URL has .gitmodules and the spec does not set \`submodules\`; they are left empty." >&2
fi

CM=(-o -name CLAUDE.md); [ "$ALLOW_CLAUDE_MD" = 1 ] && CM=()
# --allow-upstream-agent-config (the operator's ruling): the UPSTREAM project ships its own coding-agent
# configuration (yugabyte-db: .claude/ with settings, a hook and skills; CLAUDE.md -> AGENTS.md). It is
# part of the real project, kept exactly as upstream ships it, identically in both arms; the spec says so.
AC=(-o -path '*/.claude/*'); [ "$ALLOW_AGENT_CFG" = 1 ] && AC=()
PRUNE=(-path '*/.git'); for v in "${VENDORED[@]}"; do PRUNE+=(-o -path "$WS/$v"); done
# `|| true`: head exits early on a big tree, and under pipefail find's SIGPIPE would abort the script (MySQL, rc 141).
stray=$(find -L "$WS" \( "${PRUNE[@]}" \) -prune -o \( -name 'BUILD' -o -name 'BUILD.bazel' -o -name 'MODULE.bazel' \
        -o -name 'WORKSPACE*' "${CM[@]}" "${AC[@]}" \) -print | head -5 || true)
VENDORED_COUNTS=""
for v in "${VENDORED[@]}"; do
  c=$(find -L "$WS/$v" \( -name 'BUILD' -o -name 'BUILD.bazel' -o -name 'MODULE.bazel' -o -name 'WORKSPACE*' \) 2>/dev/null | wc -l)
  VENDORED_COUNTS+="$v=$c "
done
[ -z "$VENDORED_COUNTS" ] || echo "vendored Bazel files allowed: $VENDORED_COUNTS"
if [ "$ALLOW_CLAUDE_MD" = 1 ] && [ -n "$(find -L "$WS" -name CLAUDE.md -not -path '*/.git/*')" ]; then
  echo "note: target ships its own CLAUDE.md (allowed) — record it in the manifest"
fi
if [ -n "$stray" ]; then
  echo "REFUSING: target already contains Bazel files, a CLAUDE.md, or project skills:" >&2
  echo "$stray" >&2
  exit 1
fi

# --- record what the inner agent is handed --------------------------------
# ⚠ Inner agents never load the account's claude.ai connectors. Before this, every transcript
# listed the account's Gmail/Calendar/Drive connectors, and the later ones a connected
# Claude Docs connector with create/update/delete tools, in sessions running with permissions
# bypassed. None was ever called (verified), but none should be reachable. The client's
# own switch is ENABLE_CLAUDEAI_MCP_SERVERS=false; a probe as runner with the pinned client showed
# four connectors without it and none with it. Lab-wide, both arms, not per spec,
# and it cannot be overridden. Recorded in target.json `agent_env` like the rest.
# The dependency universe this run resolves against. It used to fall back to "unknown", which
# collect_run.sh then accepted as recorded. No snapshot, no run.
BCR=$(git -C /srv/a2b/bcr-snapshot rev-parse --short HEAD) && [ -n "$BCR" ] \
  || { echo "cannot read the runner's BCR snapshot (/srv/a2b/bcr-snapshot); $D is not launchable" >&2; exit 1; }
case " $AGENT_ENV " in
  *" ENABLE_CLAUDEAI_MCP_SERVERS=false "*) ;;
  *" ENABLE_CLAUDEAI_MCP_SERVERS="*) echo "REFUSING: --claude-env may not re-enable claude.ai connectors" >&2; exit 2 ;;
  *) AGENT_ENV="${AGENT_ENV:+$AGENT_ENV }ENABLE_CLAUDEAI_MCP_SERVERS=false" ;;
esac
# The commit of the tools themselves is a condition of the run like the skill's: the records root is
# another repository, so its own history does not say which tools made a run.
TOOLS_COMMIT=$(git -C "$A2B_LAB" rev-parse HEAD 2>/dev/null || echo unknown)
[ -z "$(git -C "$A2B_LAB" status --porcelain 2>/dev/null)" ] || TOOLS_COMMIT="$TOOLS_COMMIT-dirty"
A2B_TOOLS_COMMIT="$TOOLS_COMMIT" \
A2B_RUN_BZ="$RUN_BZ" A2B_BZ_FROM="$BZ_FROM" A2B_IMAGE="$IMAGE" A2B_IMAGE_ID="$IMAGE_ID" A2B_ENV_OFFERED="$ENV_OFFERED" A2B_VENDORED="$VENDORED_COUNTS" A2B_AGENT_ENV="$AGENT_ENV" \
A2B_AGENT_CFG="$([ "$ALLOW_AGENT_CFG" = 1 ] && find -L "$WS" -path '*/.git' -prune -o \( -path "$WS/.claude/*" -o -name CLAUDE.md -o -name AGENTS.md -o -path "$WS/.cursor/*" \) -type f -print | wc -l)" A2B_SUBPATHS="${SUBPATHS[*]:-}" A2B_RECORD_CAPS="${CAPS:-default}" A2B_RECORD_BCR="$BCR" \
python3 - "$D" "$URL" "$SHA" "$ARM" "$PAIRED" "$WS" "$TMPD" "$RUNNER_SKILLS" "$SKILL_STASH" "$BAZEL_SEED_VERSION" "$BAZEL_SEED_SHA256" "$MODEL" "$PT_SHA" "$SUBMODULES" "$LFS" <<'PY'
import json, os, subprocess, sys, pathlib
d, url, sha, arm, paired, ws, tmpd, skills, stash, seedv, seedh, model, pt_sha, submodules, lfs = sys.argv[1:16]
def v(*cmd):
    try:
        return subprocess.run(cmd, capture_output=True, text=True, timeout=15).stdout.splitlines()[0].strip()
    except Exception:
        return None
skill = pathlib.Path(skills) / "any2bazel/.installed-from-sha"
if not skill.exists():  # no-skill window: the stashed copy is the version withheld
    skill = pathlib.Path(stash) / ".installed-from-sha"
json.dump({
    "upstream": url,
    "commit": sha,
    "arm": arm,
    "paired_with": paired or None,
    "submodules_initialised": submodules == "1",
    "submodule_paths": (os.environ.get("A2B_SUBPATHS") or "").split() or None,
    "upstream_agent_config": ({"kept": True, "files": int(os.environ["A2B_AGENT_CFG"]),
                               "why": "the upstream project ships its own coding-agent configuration; kept as shipped, both arms (the operator's ruling)"}
                              if os.environ.get("A2B_AGENT_CFG") else None),
    "lfs": lfs or None,
    "caps": os.environ.get("A2B_RECORD_CAPS") or "default",
    # The dependency universe the run resolved against. The pair rule and the drift
    # covariate both need it, and until now nothing recorded it.
    "bcr_snapshot": os.environ.get("A2B_RECORD_BCR") or None,
    "workspace": ws,
    "tmpdir": tmpd,
    "xdg": {"dir": tmpd + "/xdg", "policy": "per run: XDG_CONFIG_HOME, XDG_DATA_HOME, XDG_STATE_HOME (set by as_runner.sh)"},
    "cache": {"dir": tmpd + "/cache", "policy": "cold per run (XDG_CACHE_HOME, set by as_runner.sh)",
              "seeded": {"bazel": seedv, "sha256": seedh}},
    "model": model,
    "private_tmp": ({"dir": "the container's own /tmp"} if os.environ.get("A2B_IMAGE") else
                    {"dir": tmpd + "/tmp", "wrapper": "/srv/a2b/bin/a2b-private-tmp", "sha256": pt_sha}),
    "environment": ({"kind": "container", "image": os.environ["A2B_IMAGE"], "image_id": os.environ["A2B_IMAGE_ID"],
                     "launcher": "/srv/a2b/bin/a2b-run-env", "finalized": "run/environment.json"}
                    if os.environ.get("A2B_IMAGE") else {"kind": "host"}),
    "runs_as": "runner",
    "agent_env": dict(kv.split("=", 1) for kv in os.environ.get("A2B_AGENT_ENV", "").split()),
    "bazel_release": {"version": os.environ["A2B_RUN_BZ"], "from": os.environ["A2B_BZ_FROM"]},
    **({"vendored_bazel_files": {k: int(v) for k, v in (x.split("=") for x in os.environ["A2B_VENDORED"].split())},
        "vendored_bazel_note": "Bazel files shipped inside vendored third-party code; allowed by --allow-vendored-bazel"}
       if os.environ.get("A2B_VENDORED") else {}),
    "reconstruct": "git clone <upstream>; git checkout <commit>; "
                   "git fetch migration.bundle migration:migration && git checkout migration"
                   "   # or: git apply migration.patch",
    # Recorded for both arms. In the no-skill arm it is the stashed version that
    # was withheld, which matters if the isolation check finds leakage.
    "tools_commit": os.environ.get("A2B_TOOLS_COMMIT") or None,   # of the lab's tools; "-dirty" if the checkout had changes
    "skill_sha": skill.read_text().strip() if skill.exists() else None,
    "skill_tree_hash": (skill.parent / ".installed-tree-hash").read_text().strip()
                       if (skill.parent / ".installed-tree-hash").exists() else None,
    "environment_offered": {"note": "versions present inside the image at scaffold time; the inner agent may install others",
                            **{k: (v or None) for k, v in (l.split("\t", 1) for l in os.environ["A2B_ENV_OFFERED"].splitlines() if "\t" in l)}}
    if os.environ.get("A2B_ENV_OFFERED") else {
        "note": "versions present at launch; the inner agent may install or select "
                "different ones and that is not a protocol violation",
        "bazel": v("env", "USE_BAZEL_VERSION=" + os.environ["A2B_RUN_BZ"], "bazel", "--version"),
        "cmake": v("cmake", "--version"),
        "gcc": v("gcc", "-dumpfullversion"), "python3": v("python3", "--version"),
        "claude_cli": v("/srv/a2b/bin/claude", "--version"),   # the runner's pinned copy
        "node": v("/srv/a2b/node/bin/node", "--version"),
        "bison": v("bison", "--version"), "flex": v("flex", "--version"),
        "ninja": v("ninja", "--version"), "meson": v("meson", "--version"),
    },
}, open(f"{d}/run/target.json", "w"), indent=2)
PY
echo "recorded run/target.json"

if [ "$ARM" = skill ]; then
  tools/install_skill.sh --status | grep -q ^installed \
    || echo "WARNING: any2bazel is not installed ($(tools/install_skill.sh --status)); restore before launching" >&2
  mkdir -p "$D/run/skill-snapshot"
  cp "$RUNNER_SKILLS/any2bazel/SKILL.md" "$D/run/skill-snapshot/" 2>/dev/null || true
  cp "$RUNNER_SKILLS/any2bazel/.installed-from-sha" "$D/run/skill-snapshot/SHA" 2>/dev/null || true
  # ⚠ Do NOT announce a snapshot that did not happen. Both copies above are
  # `|| true`, so when the skill is STASHED they write nothing — and this line printed "snapshotted
  # ..." regardless, two lines after the warning saying the skill is not installed. One run was
  # scaffolded that way and carried an EMPTY skill-snapshot/ while claiming otherwise: a skill arm
  # with no record of which skill version it ran. Say what actually happened.
  if [ -s "$D/run/skill-snapshot/SKILL.md" ]; then
    echo "snapshotted run/skill-snapshot/SKILL.md"
  else
    rmdir "$D/run/skill-snapshot" 2>/dev/null
    echo "NOT SNAPSHOTTED: the skill is not on disk, so run/skill-snapshot is empty. Restore it (tools/install_skill.sh --restore) and re-take the snapshot BEFORE launching, or this run will have no record of the skill version it used." >&2
  fi
fi

# --- prompt: canonical, or derived by deleting exactly two lines ----------
if [ "$ARM" = skill ]; then cp "$BASE" "$D/run/prompt.expected"
else tail -n +3 "$BASE" > "$D/run/prompt.expected"; fi

# --- launch flags: identical for both arms ---------------------------------
# The no-skill arm once added --disable-slash-commands. Dropped: it
# removed EVERY skill (handicapping the arm) yet could not stop an agent fetching
# any2bazel itself. The treatment is now the skill's presence on disk.
# Model pinned to the full id (four early runs used an alias, which the
# client resolved to a full id in every message); collect_run.sh checks it.
FLAGS="-p --dangerously-skip-permissions --model $MODEL"

{
  echo '#!/usr/bin/env bash'
  echo "# Generated by tools/new_run.sh  (arm: $ARM). Do not edit — the prompt and"
  echo '# flags are fixed per arm so results stay comparable. See BASELINE.md.'
  echo 'set -uo pipefail'
  echo "ROOT=$ROOT"
  echo "D=\$ROOT/$D"
  echo "ARM=$ARM"
  echo '"$ROOT/tools/preflight.sh" "$ARM" || { echo "preflight failed for arm $ARM; not launching" > "$D/run/stderr.txt"; exit 90; }'
  # The protocol requires a monitor on every run and a host-safety abort, and the order logged in waves.tsv.
  # Both come only from tools/wave/launch_wave.sh, and eight runs were launched without it. So refuse unless
  # launched by a wave; A2B_ALLOW_UNWAVED=1 overrides, and says so in the run record.
  echo '[ -n "${A2B_WAVE_DIR:-}" ] && [ -f "$A2B_WAVE_DIR/wave.json" ] || [ "${A2B_ALLOW_UNWAVED:-0}" = 1 ] || { echo "REFUSING: launch through tools/wave/launch_wave.sh (monitor and host-safety sampler; waves.tsv); A2B_ALLOW_UNWAVED=1 overrides and is recorded" > "$D/run/stderr.txt"; exit 92; }'
  echo '[ -n "${A2B_WAVE_DIR:-}" ] && echo "$A2B_WAVE_DIR" > "$D/run/wave" || echo "launched WITHOUT a wave: A2B_ALLOW_UNWAVED=1" > "$D/run/unwaved"'
  echo "WS=$WS"
  echo "TMPD=$TMPD"
  echo '"$ROOT/tools/check_containment.sh" "$WS" || { echo "containment check failed; not launching" >> "$D/run/stderr.txt"; exit 91; }'
  echo "read -r -d '' PROMPT <<'EOP'"
  cat "$D/run/prompt.expected"
  echo 'EOP'
  echo 'printf '"'"'%s\n'"'"' "$PROMPT" > "$D/run/prompt.txt"'
  echo 'date -Iseconds > "$D/run/started_at"'
  echo 'sed -i -E "0,/^status: *planned/s//status: launched/" "$D/MANIFEST.md" 2>/dev/null || true   # the manifest says where the run is'
  echo 'SECONDS=0'
  echo '# Resource-capped cgroup (run/resources.{tsv,json}), as the runner user via the'
  echo '# only sanctioned wrapper, in the workspace, with a private TMPDIR. The owner'
  echo '# opens stdout/stderr; runner writes through the inherited descriptors.'
  [ -n "$IMAGE" ] || echo '# Private /tmp for the agent: a2b-private-tmp, on the runner PATH.'
  if [ -n "$IMAGE" ]; then
  echo '# Container run (stage 2): as_runner.sh runs claude inside the registered image, keeping the'
  echo '# container (A2B_KEEP_CONTAINER) so finalize_run_env.sh can commit what the agent installed.'
  echo "export A2B_CAPS=${CAPS:-default}   # recorded in target.json; the caps are a property of the RUN, not of the operator's shell"
  echo "\"\$ROOT/tools/run_capped.sh\" \"\$D\" -- bash -c 'A2B_KEEP_CONTAINER=a2b-run-$id \"\$1\" \"\$2\" -- env TMPDIR=\"\$3\"${AGENT_ENV:+ $AGENT_ENV} claude $FLAGS \"\$4\" > \"\$5/run/stdout.txt\" 2> \"\$5/run/stderr.txt\"' _ \"\$ROOT/tools/runner/as_runner.sh\" \"\$WS\" \"\$TMPD\" \"\$PROMPT\" \"\$D\""
  else
  echo "export A2B_CAPS=${CAPS:-default}   # recorded in target.json"
  echo "\"\$ROOT/tools/run_capped.sh\" \"\$D\" -- bash -c '\"\$1\" \"\$2\" -- a2b-private-tmp \"\$3/tmp\" -- env TMPDIR=\"\$3\"${AGENT_ENV:+ $AGENT_ENV} claude $FLAGS \"\$4\" > \"\$5/run/stdout.txt\" 2> \"\$5/run/stderr.txt\"' _ \"\$ROOT/tools/runner/as_runner.sh\" \"\$WS\" \"\$TMPD\" \"\$PROMPT\" \"\$D\""
  fi
  echo 'echo "$?" > "$D/run/exit_code"'
  echo 'echo "$SECONDS" > "$D/run/elapsed_seconds"'
  [ -z "$IMAGE" ] || echo '"$ROOT/tools/env/finalize_run_env.sh" "$D" > "$D/run/finalize_env.log" 2>&1'
  echo 'date -Iseconds > "$D/run/finished_at"'
} > "$D/run/launch.sh"
chmod +x "$D/run/launch.sh"

# --- prove the embedded prompt is exactly the expected one ----------------
sed -n "/^read -r -d/,/^EOP$/p" "$D/run/launch.sh" | sed '1d;$d' > "$D/run/.prompt_preview"
if diff -u "$D/run/prompt.expected" "$D/run/.prompt_preview" >&2; then
  echo "prompt: exact  ($([ "$ARM" = skill ] && echo "canonical, = $BASE" || echo "$BASE minus the /any2bazel line"))"
else
  echo "prompt: WARNING — launcher prompt differs from the expected one (diff above)" >&2
fi
rm -f "$D/run/.prompt_preview"

# --- manifest skeleton ----------------------------------------------------
# Quoted: YAML 1.1 reads a bare 003 as the integer 3.
PAIRED_Y=null; [ -n "$PAIRED" ] && PAIRED_Y="\"$PAIRED\""
jq_t(){ python3 -c "import json,sys; d=json.load(open('$D/run/target.json')); v=d
for k in sys.argv[1].split('.'): v=(v or {}).get(k)
print(v if v is not None else 'unknown')" "$1"; }
IDENTICAL="templates/prompt.txt"; [ "$ARM" = no-skill ] && IDENTICAL="templates/prompt.txt minus its first two lines (/any2bazel + blank)"
CLI_V=$(jq_t environment_offered.claude_cli | cut -d' ' -f1)
sed -e "s|@ID@|$id|g" -e "s|@SLUG@|$SLUG|g" -e "s|@URL@|$URL|g" -e "s|@SHA@|$SHA|g" \
    -e "s|@DATE@|$(date +%Y-%m-%d)|g" -e "s|@ARM@|$ARM|g" -e "s|@PAIRED@|$PAIRED_Y|g" \
    -e "s|@SKILLSHA@|$(jq_t skill_sha)|g" -e "s|@CLI@|$CLI_V|g" -e "s|@IDENTICAL@|$IDENTICAL|g" \
    -e "s|@BAZEL@|$(jq_t environment_offered.bazel)|g" -e "s|@BZFROM@|$BZ_FROM|g" -e "s|@CMAKE@|$(jq_t environment_offered.cmake)|g" \
    -e "s|@GCC@|$(jq_t environment_offered.gcc)|g" -e "s|@MODEL@|$MODEL|g" \
    "$A2B_LAB/templates/MANIFEST.template.md" > "$D/MANIFEST.md"
echo "wrote $D/MANIFEST.md — fill the TODOs before launching"

# --- pairing is symmetric: point the partner at this run too ---------------
if [ -n "$PAIRED" ]; then
  # ⚠ `ls -d runs/$PAIRED-*` exits 2 when nothing matches, and under `set -e` + `pipefail` that killed
  # the whole script here — after the run was allocated and cloned, before the pairing and before the
  # caller's MANIFEST fill, making the "no such run" warning below dead code. Cost: one run was
  # allocated by a scaffold that then died (a path was passed where a number belongs), and had to be
  # abandoned. A glob cannot fail this way.
  P=""
  for cand in runs/"$PAIRED"-*; do [ -d "$cand" ] && { P=$cand; break; }; done
  if [ -z "$P" ]; then echo "WARNING: --paired-with $PAIRED: no such run (expected a NUMBER like 042, not a path)" >&2
  else
    cur=$(sed -n 's/^paired_with: *\([^ #]*\).*/\1/p' "$P/MANIFEST.md" | tr -d '"')
    if [ "$cur" = null ] || [ -z "$cur" ]; then
      sed -i "s/^paired_with: *null\(.*\)$/paired_with: \"$id\"\1/" "$P/MANIFEST.md"
      python3 -c "import json; p='$P/run/target.json'; d=json.load(open(p)); d['paired_with']='$id'; json.dump(d, open(p,'w'), indent=2)"
      echo "paired: $P now points back at $id"
    elif [ "$cur" != "$id" ]; then
      echo "WARNING: $P is already paired with $cur; not changed. Resolve by hand." >&2
    fi
  fi
fi

cat <<EOF

next:
  1. screen for scope triggers (case-insensitive!):
       grep -rniE --include=CMakeLists.txt --include='*.cmake' 'add_custom_command|add_custom_target|configure_file|find_package|swig|bison|flex' <a clone of your own>
  2. reference: tools/judge/prepare_reference.sh $D   (the reference store; NEVER build in $TMPD, the agent's TMPDIR)
  3. fill in $D/MANIFEST.md (every TODO)
  4. tools/wave/launch_wave.sh --study <study dir> --id <wave id> --phase N $D     # in the background; a bare run/launch.sh refuses
  5. tools/runner/collect_run.sh $D      # transcript, metrics, isolation + cooldown checks
  6. verify (RUNBOOK §7; builds via tools/runner/as_runner.sh), then tools/make_bundle.sh $D
  7. tools/runner/to_holding.sh $D       # before any later run on the same target
EOF
