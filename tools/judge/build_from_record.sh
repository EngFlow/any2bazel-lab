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

# Build a run's migration from its RECORD, in its BASE image: what anyone taking the migration would get.
#
#   tools/judge/build_from_record.sh runs/NNN-slug [--keep] [--setup 'CMD']
#
# The judge's own build (verify_run.sh) runs in the run's live workspace, in the image committed from the
# agent's container. Both can hold things the migration does not:
#   - files the agent installed into its container outside apt (one run built FFmpeg 9 into /usr/local, and
#     its tree does not compile without it), or left in /tmp, and which environment.json does not list;
#   - files the project's .gitignore hides from a commit (one run's build_defs/).
# This tool asks the question both miss. It clones the upstream commit, checks out migration.bundle, runs the
# target's prep (the same command scaffold.sh ran before launch), and runs `bazel build //... --keep_going`
# as runner in a container from the run's BASE image (the registry's NNN.base: the image the agent was
# given), with a fresh output base and a fresh cache (USE_BAZEL_VERSION from the run's agent_env).
#
# Writes runs/NNN/judge/from-record.json (exit, targets declared/built from Bazel's own events, image, prep,
# seconds) and runs/NNN/judge/from-record.log (the build log). Reconstruction and build happen under
# /home/runner/t/NNN-record, removed afterwards unless --keep.
#
# --setup CMD: a setup step the MIGRATION documents (its own configure or generator, e.g. one yugabyte-db run's
# `./bazel/configure.sh`), run after the prep and before the build. The verdict without it is the default
# (plain `bazel build //...`); with it, the record says which command was run and why it was needed.
#
# Not handled, and said so in the record rather than guessed at: runs with submodule patches or LFS objects
# beside the bundle (migration-extra.json), and runs with no bundle.
set -uo pipefail
. "$(dirname "$0")/../lab_env.sh" || exit 1   # to the records root, wherever this was started (tools/lab_env.sh)
D=${1:?usage: build_from_record.sh runs/NNN-slug [--keep] [--setup CMD]}; D=$(cd "${D%/}" && pwd) || exit 1; shift
KEEP=""; SETUP=""
while [ $# -gt 0 ]; do case "$1" in --keep) KEEP=--keep; shift ;; --setup) SETUP=$2; shift 2 ;; *) echo "bad arg $1" >&2; exit 2 ;; esac; done
N=$(basename "$D" | cut -c1-3); AS="$LAB/tools/runner/as_runner.sh"
mkdir -p "$D/judge"
REG=${A2B_ENV_REGISTRY:-$HOME/.local/share/a2b-envs}
SUF=""; [ -n "$SETUP" ] && SUF=".with-setup"
OUTJ="$D/judge/from-record$SUF.json"; OUTL="$D/judge/from-record$SUF.log"
say(){ printf '%s\n' "$*"; }
record(){ python3 - "$OUTJ" "$@" <<'EOF'
import json, sys
out, *kv = sys.argv[1:]
d = {}
for a in kv:
    k, v = a.split("=", 1)
    try: d[k] = json.loads(v)
    except ValueError: d[k] = v
json.dump(d, open(out, "w"), indent=1)
EOF
}
tj(){ python3 -c "import json,sys; t=json.load(open('$D/run/target.json')); v=t; [v:=v.get(k) if isinstance(v,dict) else None for k in sys.argv[1].split('.')]; print('' if v is None else (json.dumps(v) if isinstance(v,(dict,list)) else v))" "$1"; }

[ -f "$D/migration.bundle" ] || { record verdict=n/a "reason=no migration.bundle"; say "$N: no bundle, n/a"; exit 0; }
[ -f "$D/migration-extra.json" ] && { record verdict=untestable "reason=submodule or LFS extras beside the bundle (migration-extra.json); not reconstructed by this tool"; say "$N: extras, untestable"; exit 0; }
BASE=$(cat "$REG/runs/$N.base" 2>/dev/null || tj environment.image_id)
[[ "$BASE" =~ ^[0-9a-f]{64}$ ]] || { record verdict=untestable "reason=no base image id"; say "$N: no base image"; exit 0; }
URL=$(tj upstream); SHA=$(tj commit); PREP=$(study_field "$D" prep command); BZV=$(tj agent_env.USE_BAZEL_VERSION)
SUBP=$(tj submodule_paths); SUBI=$(tj submodules_initialised)
. "$LAB/tools/runner/paths.sh"
R=$RUNNER_TMP/$N-record
[ -e "$R" ] && { say "$N: $R exists; refusing to overwrite"; exit 1; }

t0=$(date +%s)
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
# The owner clones (as verify_backup.sh does) and streams the tree to the runner; the runner never reads the lab.
git clone -q "$URL" "$tmp/src" && git -C "$tmp/src" checkout -q "$SHA" \
  && git -C "$tmp/src" fetch -q "$D/migration.bundle" migration:migration && git -C "$tmp/src" checkout -q migration \
  || { record verdict=untestable "reason=could not reconstruct from the bundle"; say "$N: reconstruct failed"; exit 1; }
if [ "$SUBI" = True ] || [ "$SUBI" = true ]; then
  if [ -n "$SUBP" ] && [ "$SUBP" != null ]; then
    for p in $(python3 -c "import json,sys; print(' '.join(json.loads(sys.argv[1])))" "$SUBP"); do
      git -C "$tmp/src" -c submodule."$p".update=checkout submodule update -q --init -- "$p" || { record verdict=untestable "reason=submodule $p"; exit 1; }
    done
  else git -C "$tmp/src" submodule update -q --init --recursive || { record verdict=untestable "reason=submodules"; exit 1; }; fi
fi
# As new_run.sh does: owner-created, setgid group runner, so runner can create inside; a cold cache with only
# the Bazel binary seeded, from the owner's hash-checked copy.
install -d -m 2770 "$R" || { say "$N: cannot create $R"; exit 1; }
"$AS" "$R" -- mkdir -p src cache/bazelisk/downloads || { say "$N: runner cannot write $R"; exit 1; }
SEEDBIN="$BAZEL_SEED_SRC/sha256/$BAZEL_SEED_SHA256/bin/bazel"
[ "$(sha256sum "$SEEDBIN" 2>/dev/null | cut -d' ' -f1)" = "$BAZEL_SEED_SHA256" ] || { say "$N: Bazel seed missing or wrong hash"; exit 1; }
tar -C "$BAZEL_SEED_SRC" -cf - "sha256/$BAZEL_SEED_SHA256/bin/bazel" "metadata/bazelbuild/bazel-$BAZEL_SEED_VERSION-linux-x86_64" \
  | "$AS" "$R" -- tar -x -C cache/bazelisk/downloads || { say "$N: could not seed the cache"; exit 1; }
tar -C "$tmp/src" -cf - . | "$AS" "$R/src" -- tar -xf - || { say "$N: could not stream the tree to $R/src"; exit 1; }
rm -rf "$tmp/src"

say "$N: building from the record in base image ${BASE:0:12} (prep: ${PREP:-none})"
"$AS" /home/runner -- a2b-run-env "$BASE" -- bash -c '
  R=$1; PREP=$2; BZV=$3
  export XDG_CACHE_HOME=$R/cache
  [ -n "$BZV" ] && export USE_BAZEL_VERSION=$BZV
  cd "$R/src" || exit 90
  if [ -n "$PREP" ]; then bash -c "$PREP" > "$R/prep.log" 2>&1 || { echo "PREP_EXIT=$?"; exit 91; }; fi
  if [ -n "$5" ]; then bash -c "$5" > "$R/setup.log" 2>&1 || { echo "SETUP_EXIT=$?"; exit 92; }; fi
  timeout "$4" bazel --output_base="$R/ob" build //... --keep_going --color=no --curses=no \
    --build_event_json_file="$R/bep.json" > "$R/build.log" 2>&1
  echo "BUILD_EXIT=$?"
  bazel --output_base="$R/ob" shutdown > /dev/null 2>&1
' _ "$R" "$PREP" "$BZV" "${A2B_FROM_RECORD_TIMEOUT:-7200}" "$SETUP" > "$tmp/run.out" 2>&1
rc_line=$(grep -E '^(BUILD|PREP|SETUP)_EXIT=' "$tmp/run.out" | tail -1)
"$AS" "$R" -- cat build.log > "$OUTL" 2>/dev/null
targets=$("$AS" "$R" -- cat bep.json 2>/dev/null | python3 tools/judge/bep_targets.py 2>/dev/null)
secs=$(( $(date +%s) - t0 ))
case "$rc_line" in
  BUILD_EXIT=0) verdict=pass ;;
  BUILD_EXIT=124) verdict=untestable ;;   # timeout(1): the build did not finish in A2B_FROM_RECORD_TIMEOUT
  BUILD_EXIT=*) verdict=fail ;;
  PREP_EXIT=*) verdict=untestable ;;
  SETUP_EXIT=*) verdict=fail ;;   # the migration's own documented setup failed on a clean machine
  *) verdict=untestable ;;
esac
errs=$(grep -E '^ERROR: ' "$OUTL" 2>/dev/null | head -5 | python3 -c "import json,sys; print(json.dumps([l.rstrip()[:300] for l in sys.stdin]))")
record "verdict=$verdict" "exit=\"${rc_line#*=}\"" "targets=${targets:-null}" "base_image=\"$BASE\"" \
  "prep=$(python3 -c 'import json,sys; print(json.dumps(sys.argv[1] or None))' "$PREP")" "bazel_version=\"$BZV\"" \
  "seconds=$secs" "first_errors=$errs" "setup=$(python3 -c 'import json,sys; print(json.dumps(sys.argv[1] or None))' "$SETUP")" \
  "what=\"bazel build //... --keep_going, from a fresh clone of the upstream commit plus migration.bundle, after the target's prep, as runner in the run's base image, with a fresh output base and cache\""
say "$N: from the record, in the base image: $verdict (${rc_line:-no exit line}) ${targets:+targets $targets} in ${secs}s"
if [ "$KEEP" != --keep ]; then
  # Runner owns what it wrote; the owner owns $R itself.
  "$AS" "$R" -- bash -c 'chmod -R u+w . 2>/dev/null; rm -rf -- ./* ./.[!.]* 2>/dev/null; true'; rmdir "$R" 2>/dev/null \
    || say "$N: $R not fully removed (leftovers owned by runner); remove with: tools/runner/as_runner.sh $R -- rm -rf ."
fi
