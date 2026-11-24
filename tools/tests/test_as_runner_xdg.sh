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

# as_runner.sh points XDG_CONFIG_HOME / XDG_DATA_HOME / XDG_STATE_HOME into a run's (or a reference
# store's) own xdg/ directory when it exists — on the host AND inside the run's container, where
# a2b-run-env must pass them through. Controls: a run WITHOUT xdg/ (every older run) is unchanged,
# and a directory that is no run's gets none. Uses scratch run number 998 and a scratch registry, so no
# real run or image registration is touched.
set -uo pipefail
LAB=$(cd "$(dirname "$0")/../.." && pwd); cd "$LAB"
AS=tools/runner/as_runner.sh; fail=0
ok(){ echo "ok: $1"; }; bad(){ echo "FAIL: $1"; fail=1; }
N=998; R=/home/runner/t/$N; OLD=/home/runner/t/997; STORE=/home/runner/t/ref-000000000000000000000998
for d in "$R" "$OLD" "$STORE"; do [ ! -e "$d" ] || { echo "SKIP: $d exists; remove it first"; exit 2; }; done
REG=$(mktemp -d); trap 'for d in "$R" "$OLD" "$STORE"; do "$AS" /home/runner -- rm -rf "$d/cache" "$d/xdg" 2>/dev/null; rmdir "$d" 2>/dev/null; done; rm -rf "$REG"' EXIT
install -d -m 2770 "$R" "$OLD" "$STORE"
"$AS" "$R" -- mkdir -p cache xdg/config xdg/data xdg/state; "$AS" "$OLD" -- mkdir -p cache; "$AS" "$STORE" -- mkdir -p xdg/config xdg/data xdg/state xdg/cache
get(){ "$AS" "$1" -- bash -c 'printf "%s|%s|%s|%s" "${XDG_CONFIG_HOME:-}" "${XDG_DATA_HOME:-}" "${XDG_STATE_HOME:-}" "${XDG_CACHE_HOME:-}"'; }

[ "$(get "$R")" = "$R/xdg/config|$R/xdg/data|$R/xdg/state|$R/cache" ] && ok "host, run with xdg/: all four point into the run" || bad "host run: got '$(get "$R")'"
[ "$(get "$OLD")" = "|||$OLD/cache" ] && ok "control: a run without xdg/ keeps only its cache (the old behavior)" || bad "old run: got '$(get "$OLD")'"
[ "$(get /home/runner)" = "|||" ] && ok "control: the runner's home gets none" || bad "home: got '$(get /home/runner)'"
[ "$(get "$STORE")" = "$STORE/xdg/config|$STORE/xdg/data|$STORE/xdg/state|$STORE/xdg/cache" ] && ok "reference store with xdg/: config/data/state AND cache point into the store" || bad "store: got '$(get "$STORE")'"

# Inside the container: register the scratch run to the base image in a SCRATCH registry. Any image
# serves; the base image is the one every set-up machine has (tools/env/build_base.sh).
IMG=$("$AS" /home/runner -- a2b-podman image inspect --format '{{.Id}}' localhost/a2b-base:current 2>/dev/null | tail -1)
[[ "$IMG" =~ ^[0-9a-f]{64}$ ]] || { bad "no base image localhost/a2b-base:current to run the container checks in (tools/env/build_base.sh)"; echo "test_as_runner_xdg: FAIL"; exit 1; }
mkdir -p "$REG/runs" "$REG/refs"; echo "$IMG" > "$REG/runs/$N"
inside=$(A2B_ENV_REGISTRY=$REG "$AS" "$R" -- bash -c 'printf "%s|%s|%s|%s|%s" "$(id -u)" "${XDG_CONFIG_HOME:-}" "${XDG_DATA_HOME:-}" "${XDG_STATE_HOME:-}" "${XDG_CACHE_HOME:-}"')
[ "$inside" = "0|$R/xdg/config|$R/xdg/data|$R/xdg/state|$R/cache" ] && ok "container (uid 0): a2b-run-env passes all four through" || bad "container: got '$inside'"
echo "$IMG" > "$REG/runs/997"
legacy=$(A2B_ENV_REGISTRY=$REG "$AS" "$OLD" -- bash -c 'printf "%s|%s|%s" "${XDG_CONFIG_HOME:-}" "${XDG_DATA_HOME:-}" "${XDG_STATE_HOME:-}"')
[ "$legacy" = "/srv/a2b/containers/runner/config|/srv/a2b/containers/runner|" ] && ok "control: a run without xdg/ keeps the XDG values it always had (podman's paths; the directory is now unmounted rather than read-only, and no run ever wrote there)" || bad "legacy container env changed: got '$legacy'"
wrote=$(A2B_ENV_REGISTRY=$REG "$AS" "$R" -- bash -c 'mkdir -p "$XDG_CONFIG_HOME/probe" && echo x > "$XDG_CONFIG_HOME/probe/f" && test -f '"$R"'/xdg/config/probe/f && echo yes')
[ "$wrote" = yes ] && ok "a write to XDG_CONFIG_HOME inside the container lands in the run's xdg/, not ~/.config" || bad "container write did not land in the run"

# The container sees what an agent needs of /srv/a2b, and not podman's image storage.
seen=$(A2B_ENV_REGISTRY=$REG "$AS" "$R" -- bash -c 'for p in /srv/a2b/containers /srv/a2b/judge /srv/a2b/containers.conf; do [ -e "$p" ] && echo "VISIBLE $p"; done
  claude --version >/dev/null 2>&1 || echo "MISSING claude"; node --version >/dev/null 2>&1 || echo "MISSING node"
  [ -f /srv/a2b/bcr-snapshot/bazel_registry.json ] || [ -d /srv/a2b/bcr-snapshot/modules ] || echo "MISSING bcr-snapshot"
  [ -r "$HOME/.bazelrc" ] && [ -r "$HOME/.npmrc" ] || echo "MISSING cooldown configs"; true')
[ -z "$seen" ] && ok "container: claude, node, the BCR snapshot and the cooldown configs present; podman storage, judge and containers.conf absent" || bad "container /srv/a2b view: $seen"

[ "$fail" -eq 0 ] && echo "test_as_runner_xdg: PASS" || echo "test_as_runner_xdg: FAIL"
exit "$fail"
