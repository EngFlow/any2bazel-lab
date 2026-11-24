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

# After a containerized run: keep what the agent did to its environment, and make the judge use it.
#
#   tools/env/finalize_run_env.sh runs/NNN-slug        # launch.sh calls this after the agent exits
#
# The agent's container (named a2b-run-NNN, kept by a2b-run-env --keep) is committed as
# localhost/a2b-run-NNN:final, registered as the run's image (verification builds use it), and
# removed. The reference keeps using the untouched target image (registry.sh get-base).
# Writes run/environment.json: base and final image ids, and the packages the agent added,
# removed or changed (dpkg lists before and after), as data for the dependency-handling thread.
set -uo pipefail
. "$(dirname "$0")/../lab_env.sh" || exit 1   # to the records root, wherever this was started (tools/lab_env.sh)
D=${1%/}; N=$(basename "$D" | cut -c1-3)
AS=${A2B_AS:-tools/runner/as_runner.sh}; REGSH=${A2B_REGSH:-tools/env/registry.sh}   # overridable for tests only
BASE=$($REGSH get-base "$N") || { echo "run $N has no base image in the registry" >&2; exit 1; }
NAME=a2b-run-$N
if ! "$AS" /home/runner -- a2b-podman container exists "$NAME" 2>/dev/null; then
  echo "no container $NAME (did the launch keep it?)" >&2; exit 1
fi
FINAL="localhost/a2b-run-$N:final"
# ⚠ Every step is checked, and the agent's container is removed ONLY after its image is committed,
# inspected and registered. With no checks, a failed commit went on
# to delete the container, wrote environment.json with an empty final image and every package
# "removed", and exited 0; collect_run.sh saw the file and reported the container finalized.
"$AS" /home/runner -- a2b-podman commit -q "$NAME" "$FINAL" > /dev/null \
  || { echo "podman commit FAILED; the container $NAME is KEPT, nothing registered" >&2; exit 1; }
FID=$("$AS" /home/runner -- a2b-podman image inspect --format '{{.Id}}' "$FINAL" | tail -1)
[[ "$FID" =~ ^[0-9a-f]{64}$ ]] || { echo "committed image $FINAL has no id ('$FID'); the container $NAME is KEPT" >&2; exit 1; }
q(){ "$AS" /home/runner -- a2b-podman run --rm --network=none "$1" dpkg-query -W -f '${Package}\t${Version}\n' 2>/dev/null | sort; }
q "$BASE" > "$D/run/.pkgs-before"; q "$FID" > "$D/run/.pkgs-after"
[ -s "$D/run/.pkgs-before" ] && [ -s "$D/run/.pkgs-after" ] \
  || { echo "could not list packages of the base or final image; the container $NAME is KEPT" >&2; exit 1; }
$REGSH set-run "$N" "$FID" || { echo "could not register $FID for run $N; the container $NAME is KEPT" >&2; exit 1; }
"$AS" /home/runner -- a2b-podman rm "$NAME" > /dev/null || echo "note: committed and registered, but removing $NAME failed; remove it by hand" >&2
python3 - "$D/run/environment.json" "$BASE" "$FID" "$D/run/.pkgs-before" "$D/run/.pkgs-after" <<'PY'
import json, sys
p, base, final, bf, af = sys.argv[1:]
rd = lambda f: dict(l.rstrip("\n").split("\t", 1) for l in open(f) if "\t" in l)
b, a = rd(bf), rd(af)
json.dump({"kind": "container", "base_image_id": base, "final_image_id": final,
           "agent_package_changes": {"added": {k: a[k] for k in sorted(set(a) - set(b))},
                                     "removed": sorted(set(b) - set(a)),
                                     "changed": {k: [b[k], a[k]] for k in sorted(set(a) & set(b)) if a[k] != b[k]}}},
          open(p, "w"), indent=2)
c = json.load(open(p))["agent_package_changes"]
print(f"environment: agent added {len(c['added'])}, removed {len(c['removed'])}, changed {len(c['changed'])} packages; final image {final[:12]}")
PY
rm -f "$D/run/.pkgs-before" "$D/run/.pkgs-after"
