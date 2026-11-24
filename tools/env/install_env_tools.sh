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

# Install the build-environment tools for the runner (no sudo; /srv/a2b is owner-owned).
#   tools/env/install_env_tools.sh
# Host prerequisites: podman uidmap passt fuse-overlayfs mmdebstrap,
# and a subuid/subgid range for runner (setup_runner.sh era: 165536:65536).
set -euo pipefail
cd "$(dirname "$0")/../.."
install -m 0755 tools/env/a2b-in-env /srv/a2b/bin/a2b-in-env
install -m 0755 tools/env/a2b-podman /srv/a2b/bin/a2b-podman
install -m 0755 tools/env/a2b-run-env /srv/a2b/bin/a2b-run-env
install -m 0644 tools/env/containers.conf /srv/a2b/containers.conf
# Parent of per-user storage: group runner may create its own dir; others may traverse.
[ -d /srv/a2b/containers ] || install -d -m 3771 -g runner /srv/a2b/containers
tools/runner/as_runner.sh /home/runner -- bash -c '
  C=/srv/a2b/containers/runner
  install -d -m 0711 "$C" && install -d -m 0700 "$C/storage" "$C/run" "$C/images" "$C/config"
  mkdir -p "$C/containers" && ln -sfn ../storage "$C/containers/storage"
  export XDG_RUNTIME_DIR=$C/run XDG_DATA_HOME=$C XDG_CONFIG_HOME=$C/config CONTAINERS_CONF=/srv/a2b/containers.conf
  podman info --format "runner podman: rootless={{.Host.Security.Rootless}} driver={{.Store.GraphDriverName}} root={{.Store.GraphRoot}}"'
