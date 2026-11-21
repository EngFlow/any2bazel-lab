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

# Scaffold one study run from a target spec: new_run.sh, the target's pre-launch
# prep (as runner), and a MANIFEST with no TODOs, so every replicate of a target
# is prepared identically.
#
#   tools/wave/scaffold.sh --spec studies/<study>/targets.json --target G \
#       [--arm skill|no-skill] [--phase 1] [--wave C2] [--image IMAGE]
#   --image: run inside that build environment (new_run.sh --image; tools/env/README.md)
#
# Prints the run dir on the last line ("RUN runs/NNN-slug").
#
# Prep (spec `prep.command`) runs in the workspace as runner, logged to
# run/prep.log, timed, and recorded in run/target.json `study.prep`, with a content
# hash of `prep.manifest_paths` so replicates can be compared. It happens before
# launch and outside the run's cgroup; its network use is the project's own
# dependency setup (pono: pinned git clones), as in two early runs.
set -uo pipefail
. "$(dirname "$0")/../lab_env.sh" || exit 1   # to the records root, wherever this was started (tools/lab_env.sh)
SPEC=""; TGT=""; ARM=skill; PHASE=""; WAVE=""; IMAGE=""; PAIRED=""; CAPS=""
while [ $# -gt 0 ]; do case "$1" in
  --spec) SPEC="$2"; shift 2 ;; --target) TGT="$2"; shift 2 ;; --arm) ARM="$2"; shift 2 ;;
  --phase) PHASE="$2"; shift 2 ;; --wave) WAVE="$2"; shift 2 ;; --image) IMAGE="$2"; shift 2 ;;
  --paired-with) PAIRED="$2"; shift 2 ;; --caps) CAPS="$2"; shift 2 ;;
  *) echo "unknown option $1" >&2; exit 2 ;;
esac; done
[ -f "$SPEC" ] && [ -n "$TGT" ] || { echo "usage: scaffold.sh --spec FILE --target ID [--arm A] [--phase N] [--wave ID]" >&2; exit 2; }
AS=tools/runner/as_runner.sh
# Everything the manifest takes from the spec is read and rendered now, before a run number is spent.
tools/wave/manifest_fill.py --check "$SPEC" "$TGT" || exit 2
eval "$(python3 - "$SPEC" "$TGT" <<'EOF_PY'
import json, shlex, sys
spec = json.load(open(sys.argv[1])); t = spec["targets"].get(sys.argv[2])
if t is None:
    print(f'echo "no target {sys.argv[2]} in spec" >&2; exit 2'); sys.exit()
print(f"URL={shlex.quote(t['upstream'])}; COMMIT={shlex.quote(t['commit'])}")
print("FLAGS=(" + " ".join(shlex.quote(f) for f in t["new_run_flags"]) + ")")
print("SPEC_IMAGE=" + shlex.quote(t.get("image") or ""))
print("SPEC_CAPS=" + shlex.quote((json.load(open(sys.argv[1])).get("common") or {}).get("caps") or ""))
sm = t.get("submodules")
print("SPEC_SUBMODULES=" + ("1" if sm else "0"))
# A LIST names exactly the submodules to initialise, including `update = none` ones (blender's
# lib/linux_x64); `true` means everything upstream initialises by default.
print("SPEC_SUBPATHS=(" + " ".join(shlex.quote(x) for x in (sm if isinstance(sm, list) else [])) + ")")
print("SPEC_LFS=" + shlex.quote(t.get("lfs") or ""))
print("SPEC_AGENTCFG=" + ("1" if t.get("upstream_agent_config") else "0"))
print(f"PREP={shlex.quote((t.get('prep') or {}).get('command') or '')}")
print("PREP_PATHS=(" + " ".join(shlex.quote(p) for p in (t.get('prep') or {}).get('manifest_paths', [])) + ")")
EOF_PY
)"

# The image is a property of the TARGET, not of the operator's command line. A spec that names one is
# authoritative, and a run that would silently fall back to the host is refused — the study freezes "one
# container image per target", and a forgotten --image was the way to break it quietly.
if [ -n "$SPEC_IMAGE" ]; then
  if [ -z "$IMAGE" ]; then IMAGE=$SPEC_IMAGE
  elif [ "$IMAGE" != "$SPEC_IMAGE" ]; then
    echo "REFUSING: --image $IMAGE differs from the spec's image $SPEC_IMAGE for $TGT" >&2; exit 1
  fi
  # ⚠ The spec's image must be the image that was VALIDATED (cmake). validate_target_image.sh
  # reads <study>/envs/<name>/image.json; this script reads the spec's `image`. Nothing made them agree,
  # and on cmake they did not: the spec still named the shared 788a025e2422 while cmake's own image
  # 14a3c49a8b65 had been built and validated a month earlier. The stale one has no OpenSSL headers, so
  # the reference build could not even configure -- discovered only after a run number had been spent.
  # A run created against an image nobody validated is worse than a refused one.
  ENVNAME=$(printf '%s' "$SPEC_IMAGE" | sed -n 's|^localhost/a2b-env-\([^:]*\):.*|\1|p')
  ENVJSON="$(dirname "$SPEC")/envs/$ENVNAME/image.json"
  if [ -z "$ENVNAME" ] || [ ! -f "$ENVJSON" ]; then
    echo "note: could not check the spec's image against a validated record (env name '${ENVNAME:-?}', looked for $ENVJSON)" >&2
  else
    VALIDATED=$(python3 -c "import json,sys;print(json.load(open(sys.argv[1]))['tag'])" "$ENVJSON")
    # ⚠ And the IMAGE, not only its tag. A tag is the hash of the Containerfile,
    # which names `a2b-base:current`, so rebuilding the base gives the same tag to a different, never
    # validated image. The validator used image.json's image_id; the run must get that one.
    VID=$(python3 -c "import json,sys;print(json.load(open(sys.argv[1]))['image_id'])" "$ENVJSON")
    NOWID=$(tools/env/registry.sh resolve "$SPEC_IMAGE")
    if [ "$NOWID" != "$VID" ]; then
      echo "REFUSING: the tag $SPEC_IMAGE now names image ${NOWID:0:12}, but the image validated for $TGT is ${VID:0:12}" >&2
      echo "  ($ENVJSON). The base was probably rebuilt: re-validate, or restore the validated image." >&2; exit 1
    fi
    if [ "$VALIDATED" != "$SPEC_IMAGE" ]; then
      echo "REFUSING: the spec names image $SPEC_IMAGE for $TGT, but the validated image recorded in" >&2
      echo "  $ENVJSON is $VALIDATED." >&2
      echo "  The validator reads that file; this script reads the spec. Point the spec at the validated" >&2
      echo "  image (or re-validate the one the spec names) before spending a run number." >&2
      exit 1
    fi
  fi
fi
# Likewise the caps: a property of the STUDY, taken from the spec, written into launch.sh and recorded
# in target.json. Forgetting them used to mean an XL run silently executing under the default 24 GiB cap.
if [ -n "$SPEC_CAPS" ]; then
  if [ -z "$CAPS" ]; then CAPS=$SPEC_CAPS
  elif [ "$CAPS" != "$SPEC_CAPS" ]; then
    echo "REFUSING: --caps $CAPS differs from the spec's caps $SPEC_CAPS" >&2; exit 1
  fi
fi
# Learned on FreeCAD: submodules are a per-target property of the SPEC, never an
# operator's choice on the day — the tree the agent receives has to be the same in both arms.
SUBFLAG=()
if [ ${#SPEC_SUBPATHS[@]} -gt 0 ]; then for sp in "${SPEC_SUBPATHS[@]}"; do SUBFLAG+=(--submodule "$sp"); done
elif [ "${SPEC_SUBMODULES:-0}" = 1 ]; then SUBFLAG=(--submodules); fi
[ -n "${SPEC_LFS:-}" ] && SUBFLAG+=(--lfs "$SPEC_LFS")
[ "${SPEC_AGENTCFG:-0}" = 1 ] && SUBFLAG+=(--allow-upstream-agent-config)
OUTP=$(tools/new_run.sh --arm "$ARM" --commit "$COMMIT" ${IMAGE:+--image "$IMAGE"} ${PAIRED:+--paired-with "$PAIRED"} ${CAPS:+--caps "$CAPS"} ${SUBFLAG[@]+"${SUBFLAG[@]}"} "${FLAGS[@]}" "$URL" 2>&1); rc=$?
printf '%s\n' "$OUTP" | grep -vE '^\s+[0-9]\.|^next:|^  tools/|^\s*$|fill the TODOs before launching' >&2
D=$(printf '%s\n' "$OUTP" | sed -n 's/^allocated \(runs\/[^ ]*\).*/\1/p')
[ $rc -eq 0 ] && [ -n "$D" ] || { echo "new_run.sh failed (rc $rc)" >&2; exit 1; }
WS=$(python3 -c "import json;print(json.load(open('$D/run/target.json'))['workspace'])")

PREP_JSON=null
if [ -n "$PREP" ]; then
  echo "prep: $PREP (as runner, in $WS)" >&2
  t0=$SECONDS
  "$AS" "$WS" -- bash -c "$PREP" > "$D/run/prep.log" 2>&1; prc=$?
  dt=$((SECONDS - t0))
  hash=$("$AS" "$WS" -- bash -c 'find "$@" -type f -print0 2>/dev/null | LC_ALL=C sort -z | xargs -0 sha256sum | sha256sum | cut -c1-64' _ "${PREP_PATHS[@]}")
  files=$("$AS" "$WS" -- bash -c 'find "$@" -type f 2>/dev/null | wc -l' _ "${PREP_PATHS[@]}")
  PREP_JSON=$(python3 -c "import json,sys; print(json.dumps({'command': sys.argv[1], 'exit': int(sys.argv[2]), 'seconds': int(sys.argv[3]), 'manifest_paths': sys.argv[6:], 'content_sha256': sys.argv[4], 'files': int(sys.argv[5]), 'log': 'run/prep.log'}))" "$PREP" "$prc" "$dt" "$hash" "$files" "${PREP_PATHS[@]}")
  echo "prep: exit $prc in ${dt}s; $files files, content ${hash:0:12}" >&2
  [ $prc -eq 0 ] || { echo "PREP FAILED: $D is not launchable (see $D/run/prep.log); mark it abandoned" >&2; exit 1; }
  # The prep runs as runner, and some tools write straight to ~ whatever XDG says (pono's wget leaves
  # ~/.wget-hsts). Containment refuses a launch while the runner's home differs
  # from its baseline, so archive what the prep added, beside the run's holding, before the launch.
  if ! tools/runner/runner_home.sh check >/dev/null 2>&1; then
    tools/runner/runner_home.sh archive "${A2B_HOLDING:-$HOME/.local/share/lab-holding}/runner-home-prep-$(basename "$D" | cut -c1-3)" >&2 \
      || echo "WARNING: the runner's home still differs from its baseline after the prep; containment will refuse the launch" >&2
  fi
fi

tools/wave/manifest_fill.py "$SPEC" "$TGT" "$D" "$ARM" "$PHASE" "$WAVE" "$PREP_JSON" || exit 1
echo "wrote $D/MANIFEST.md, filled from the spec (no TODO left)" >&2
echo "RUN $D"
