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

# Build a target's build environment image (stage 2) and record it in the study.
#
#   tools/env/build_target_image.sh --study studies/<study> --name mysql-server \
#       [--base localhost/a2b-base:current] [--packages "P..."] [--build-dep "SRC..."] [--image-run CMD]
#       [--env VAR=VALUE]   repeatable; becomes an ENV line, so EVERY process in the container sees it
#                           -- the reference build, its ctest, and both arms' agents alike. Use it only
#                           for a property of the ENVIRONMENT, never to convey anything about Bazel or
#                           the migration. qgis needed QT_QPA_PLATFORM=offscreen: without it Qt cannot
#                           load a platform plugin and 928 of 977 reference tests fail on
#                           "could not connect to display". Setting it only for the
#                           lab's own ctest would be ASYMMETRIC -- the reference's tests would pass
#                           while a migration's identical tests failed for an environmental reason,
#                           which is the artifact found on xbmc.
#       [--run-script FILE]  a committed script, COPYed into the build and run as root after the packages
#                        (yugabyte-db: pinned tools and a hash-checked /opt/yb-build). Readable in the repo,
#                        unlike a one-line --image-run; recorded in image.json with its sha256.
#       [--from-probe]   take BOTH from <study>/probes-container/<name>/Containerfile — the probe's
#                        build-dep line is NOT in probe.json's package list (found on xbmc)
#
# Same Containerfile shape as a container probe (tools/probe/probe_cmake.sh --container), so a
# target's validated probe environment carries over verbatim. Writes <study>/envs/<name>/:
#   Containerfile, packages.txt (the image's full dpkg list), image.json (tag, id, base id, built_at)
# Image tag: localhost/a2b-env-<name>:<first 12 of the Containerfile's sha256>.
set -euo pipefail
. "$(dirname "$0")/../lab_env.sh" || exit 1   # to the records root, wherever this was started (tools/lab_env.sh)
STUDY=""; NAME=""; BASE=localhost/a2b-base:current; PKGS=""; BDEPS=""; IMGRUN=""; FROM_PROBE=0; ENVS=(); RSCRIPT=""
while [ $# -gt 0 ]; do case "$1" in
  --study) STUDY=${2%/}; shift 2 ;; --name) NAME=$2; shift 2 ;; --base) BASE=$2; shift 2 ;;
  --packages) PKGS=$2; shift 2 ;; --build-dep) BDEPS=$2; shift 2 ;; --image-run) IMGRUN=$2; shift 2 ;;
  --env) [[ "$2" == *=* ]] || { echo "--env needs VAR=VALUE, got '$2'" >&2; exit 2; }; ENVS+=("$2"); shift 2 ;;
  --from-probe) FROM_PROBE=1; shift ;;
  --run-script) RSCRIPT=$2; [ -f "$RSCRIPT" ] || { echo "no such script $RSCRIPT" >&2; exit 2; }; shift 2 ;;
  *) echo "unknown option $1" >&2; exit 2 ;;
esac; done
[ -d "$STUDY" ] && [[ "$NAME" =~ ^[a-z0-9._-]+$ ]] || { echo "usage: --study DIR --name NAME [...]" >&2; exit 2; }

# --from-probe: take the packages AND the build-dep line from the target's container probe.
#
# ⚠ learned the hard way (xbmc). `probe.json` records `environment.packages` — the
# EXPLICIT list — and not the `apt-get build-dep <pkg>` line that may sit above it in the probe's
# Containerfile. xbmc's probe build-deps `kodi`, which is where its python3-dev came from; an image
# built from the packages list alone configured straight into "PYTHON enabled but not found", on a
# target whose probe had recorded configure exit 0. Of six probes in one study phase, two carry such a line
# (xbmc: kodi, mysql-server: mysql-8.0), so this is not a one-off.
if [ "$FROM_PROBE" = 1 ]; then
  PF="$STUDY/probes-container/$NAME/Containerfile"
  [ -f "$PF" ] || { echo "no probe Containerfile at $PF" >&2; exit 2; }
  [ -n "$PKGS" ] || PKGS=$(sed -n 's/.*--no-install-recommends \(.*\) && rm -rf.*/\1/p' "$PF" | head -1)
  [ -n "$BDEPS" ] || BDEPS=$(sed -n 's/.*build-dep -y -q \([a-z0-9.+ -]*[a-z0-9.+-]\).*/\1/p' "$PF" | head -1)
  echo "from probe: packages='$PKGS' build-dep='${BDEPS:-none}'" >&2
  # ⚠ Any OTHER RUN line in the probe's Containerfile was silently dropped: yugabyte's
  # `RUN locale-gen en_US.UTF-8 && … /opt/yb-build` never reached its image. Refuse unless the caller
  # carries it forward explicitly with --image-run (or deliberately replaces it).
  OTHER=$(grep '^RUN ' "$PF" | grep -v -e 'apt-get install -y -q --no-install-recommends' -e 'apt-get build-dep -y -q' || true)
  if [ -n "$OTHER" ] && [ -z "$IMGRUN" ] && [ -z "$RSCRIPT" ]; then
    echo "REFUSING: the probe's Containerfile has RUN line(s) --from-probe does not carry:" >&2
    printf '  %s\n' "$OTHER" >&2
    echo "  Pass them (or their replacement) with --image-run, so the image is what was validated." >&2; exit 2
  fi
fi
AS=tools/runner/as_runner.sh
E="$STUDY/envs/$NAME"; mkdir -p "$E"
{ printf 'FROM %s\n' "$BASE"
  for e in ${ENVS+"${ENVS[@]}"}; do printf 'ENV %s\n' "$e"; done
  [ -z "$BDEPS" ] || printf 'RUN sed -n "s/^deb /deb-src /p" /etc/apt/sources.list >> /etc/apt/sources.list && apt-get update -q && apt-get build-dep -y -q %s && rm -rf /var/lib/apt/lists/*\n' "$BDEPS"
  [ -z "$PKGS" ] || printf 'RUN apt-get update -q && apt-get install -y -q --no-install-recommends %s && rm -rf /var/lib/apt/lists/*\n' "$PKGS"
  [ -z "$IMGRUN" ] || printf 'RUN %s\n' "$IMGRUN"
  [ -z "$RSCRIPT" ] || printf 'COPY a2b-run-script.sh /tmp/a2b-run-script.sh\nRUN bash /tmp/a2b-run-script.sh && rm -f /tmp/a2b-run-script.sh\n'
} > "$E/Containerfile"
# The script is part of the image's identity: hash it into the tag along with the Containerfile.
TAGSRC=$(cat "$E/Containerfile"; [ -z "$RSCRIPT" ] || cat "$RSCRIPT")
TAG="localhost/a2b-env-$NAME:$(printf '%s' "$TAGSRC" | sha256sum | cut -c1-12)"
[ -n "$RSCRIPT" ] || TAG="localhost/a2b-env-$NAME:$(sha256sum "$E/Containerfile" | cut -c1-12)"   # unchanged for every existing image
W=/home/runner/t/envbuild-$NAME
[ ! -e "$W" ] || { echo "REFUSING: $W exists" >&2; exit 1; }
install -d -m 2770 "$W"
trap 'rmdir "$W" 2>/dev/null || true' EXIT
"$AS" "$W" -- bash -c 'cat > Containerfile' < "$E/Containerfile"
[ -z "$RSCRIPT" ] || "$AS" "$W" -- bash -c 'cat > a2b-run-script.sh' < "$RSCRIPT"
"$AS" "$W" -- a2b-podman build -q -t "$TAG" -f Containerfile . > "$E/build.log" 2>&1 || { tail -20 "$E/build.log" >&2; exit 1; }
"$AS" "$W" -- rm -f Containerfile a2b-run-script.sh
ID=$("$AS" /home/runner -- a2b-podman image inspect --format '{{.Id}}' "$TAG" | tail -1)
BID=$("$AS" /home/runner -- a2b-podman image inspect --format '{{.Id}}' "$BASE" | tail -1)
"$AS" /home/runner -- a2b-podman run --rm --network=none "$TAG" dpkg-query -W -f '${Package}\t${Version}\n' > "$E/packages.txt"
A2B_RSCRIPT="$RSCRIPT" A2B_RSCRIPT_SHA="$([ -z "$RSCRIPT" ] || sha256sum "$RSCRIPT" | cut -c1-64)" \
python3 - "$E/image.json" "$TAG" "$ID" "$BASE" "$BID" "$PKGS" "$BDEPS" "$IMGRUN" ${ENVS+"${ENVS[@]}"} <<'PY'
import json, sys, datetime, os
p, tag, iid, base, bid, pkgs, bdeps, imgrun = sys.argv[1:9]
envs = sys.argv[9:]
json.dump({"tag": tag, "image_id": iid, "base": base, "base_image_id": bid, "packages": pkgs.split(), "build_dep": bdeps.split(),
           "image_run": imgrun or None, "env": envs,
           **({"run_script": os.environ["A2B_RSCRIPT"], "run_script_sha256": os.environ["A2B_RSCRIPT_SHA"]} if os.environ.get("A2B_RSCRIPT") else {}),
           "built_at": datetime.datetime.now().astimezone().isoformat(timespec="seconds")},
          open(p, "w"), indent=2)
PY
rm -f "$E/build.log"
echo "$TAG $ID"
