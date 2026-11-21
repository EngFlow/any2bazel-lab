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

# Owner-private registry: which build environment (podman image id) a run or a reference uses.
# as_runner.sh reads it before switching to runner; runner can't read or write it.
#
#   tools/env/registry.sh set-run NNN IMAGE_ID      # the image the run's commands execute in
#   tools/env/registry.sh set-base NNN IMAGE_ID     # the target image before the run (references use it)
#   tools/env/registry.sh set-ref REF_ID IMAGE_ID
#   tools/env/registry.sh get-run NNN | get-base NNN | get-ref REF_ID
#   tools/env/registry.sh resolve IMAGE             # tag or id -> full image id (as runner)
set -euo pipefail
. "$(dirname "$0")/../lab_env.sh" || exit 1   # to the records root, wherever this was started (tools/lab_env.sh)
REG=${A2B_ENV_REGISTRY:-$HOME/.local/share/a2b-envs}
mkdir -p "$REG/runs" "$REG/refs"; chmod 700 "$REG"
key(){ [[ "$1" =~ ^[0-9]{3}$|^[0-9a-f]{24}$ ]] || { echo "bad key $1" >&2; exit 2; }; }
img(){ [[ "$1" =~ ^[0-9a-f]{64}$ ]] || { echo "registry stores full image ids, got '$1' (use resolve)" >&2; exit 2; }; }
case "${1:-}" in
  set-run)  key "$2"; img "$3"; echo "$3" > "$REG/runs/$2" ;;
  set-base) key "$2"; img "$3"; echo "$3" > "$REG/runs/$2.base" ;;
  set-ref)  key "$2"; img "$3"; echo "$3" > "$REG/refs/$2" ;;
  get-run)  key "$2"; cat "$REG/runs/$2" 2>/dev/null ;;
  get-base) key "$2"; cat "$REG/runs/$2.base" 2>/dev/null ;;
  get-ref)  key "$2"; cat "$REG/refs/$2" 2>/dev/null ;;
  resolve)  tools/runner/as_runner.sh /home/runner -- a2b-podman image inspect --format '{{.Id}}' "$2" 2>/dev/null | tail -1 ;;
  *) echo "usage: registry.sh set-run|set-base|set-ref|get-run|get-base|get-ref|resolve ..." >&2; exit 2 ;;
esac
