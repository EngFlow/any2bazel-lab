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

# Build the lab's base build environment: Ubuntu 24.04 (noble) from the Ubuntu archive
# SNAPSHOT service, at a date at least 7 days old (the lab's supply-chain cooldown), with
# apt inside the image pinned to the same snapshot. No registry pulls.
#
#   tools/env/build_base.sh [--snapshot 20260907T000000Z] [--suite noble|questing|...]
#
# Result: podman image localhost/a2b-base:noble-<snapshot> (as runner), also tagged
# localhost/a2b-base:current, and a line in conditions/base-images.tsv under the records root
# (tools/lab_setting.sh), which is where the record of this machine's images belongs (snapshot, image id,
# rootfs tar sha256, installed package count, built_at). Per-target environments add
# packages on top (tools/probe/probe_cmake.sh --container).
set -euo pipefail
cd "$(dirname "$0")/../.."
REC=$(tools/lab_setting.sh records-root) || exit 1    # before the build, not after it
SNAP=$(date -u -d '8 days ago' +%Y%m%dT000000Z); SUITE=noble
while [ $# -gt 0 ]; do case "$1" in --snapshot) SNAP=$2; shift 2 ;; --suite) SUITE=$2; shift 2 ;; *) echo "unknown $1" >&2; exit 2 ;; esac; done
[[ "$SUITE" =~ ^[a-z]+$ ]] || { echo "bad suite $SUITE" >&2; exit 2; }
[[ "$SNAP" =~ ^[0-9]{8}T[0-9]{6}Z$ ]] || { echo "bad snapshot id $SNAP" >&2; exit 2; }
AS=tools/runner/as_runner.sh
OUT=$("$AS" /home/runner -- bash -s "$SNAP" "$SUITE" <<'SH'
set -euo pipefail
SNAP=$1; SUITE=$2; C=/srv/a2b/containers/runner; cd "$C/images"
export XDG_RUNTIME_DIR=$C/run XDG_DATA_HOME=$C XDG_CONFIG_HOME=$C/config CONTAINERS_CONF=/srv/a2b/containers.conf
# mmdebstrap's unshare-mode tempdir must be reachable by the mapped uids: default /tmp, not a 0700 dir.
# The setup hook seeds the host's CA bundle: newer apt (questing) follows the snapshot service's
# redirect to https before ca-certificates is installed in the chroot.
M="http://snapshot.ubuntu.com/ubuntu/$SNAP"; S="http://snapshot.ubuntu.com/ubuntu/$SNAP"
mmdebstrap --mode=unshare --variant=apt --components=main,universe \
  --include=build-essential,cmake,ninja-build,git,git-lfs,pkg-config,python3,python3-venv,python3-pip,ca-certificates,curl,wget,jq,unzip,zip,xz-utils,file \
  --aptopt='Acquire::Retries "3"' --aptopt='Acquire::Check-Valid-Until "false"' \
  --setup-hook='mkdir -p "$1/etc/ssl/certs" && cp /etc/ssl/certs/ca-certificates.crt "$1/etc/ssl/certs/"' \
  "$SUITE" "base-$SUITE-$SNAP.tar" \
  "deb $M $SUITE main universe" "deb $M $SUITE-updates main universe" "deb $S $SUITE-security main universe" >&2
IMG=localhost/a2b-base:$SUITE-$SNAP
podman import --change 'CMD ["/bin/bash"]' "base-$SUITE-$SNAP.tar" "$IMG" >/dev/null 2>&1
# :current is the default base (noble). Other suites are per-target exceptions, tagged :<suite>.
if [ "$SUITE" = noble ]; then podman tag "$IMG" localhost/a2b-base:current; else podman tag "$IMG" "localhost/a2b-base:$SUITE"; fi
ID=$(podman image inspect --format '{{.Id}}' "$IMG")
N=$(podman run --rm --network=none "$IMG" dpkg-query -W -f '.\n' | wc -l)
printf '%s\t%s\t%s\t%s\t%s\n' "$SUITE-$SNAP" "${ID:0:12}" "$(sha256sum "base-$SUITE-$SNAP.tar" | cut -c1-16)" "$N" "$(date -Is)"
SH
)
T=$REC/conditions/base-images.tsv; mkdir -p "$REC/conditions"
[ -f "$T" ] || printf 'snapshot\timage_id\trootfs_sha256_16\tpackages\tbuilt_at\n' > "$T"
echo "$OUT" | tail -1 >> "$T"; echo "$OUT" | tail -1
