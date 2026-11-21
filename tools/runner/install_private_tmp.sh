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

# Install tools/runner/a2b-private-tmp where the runner can execute it, and prove
# it isolates /tmp (as runner). No sudo: /srv/a2b is owner-owned.
#
#   tools/runner/install_private_tmp.sh
#
# Prints the installed sha256, which new_run.sh records in run/target.json.
set -euo pipefail
cd "$(dirname "$0")/../.."
. tools/runner/paths.sh
DST=${A2B_SRV:-/srv/a2b}/bin/a2b-private-tmp
install -m 0755 tools/runner/a2b-private-tmp "$DST"
sha=$(sha256sum "$DST" | cut -d' ' -f1)

# Control: a file written to /tmp inside must land in the private dir and not
# in the host /tmp; uid must stay the runner's.
T="$RUNNER_TMP/pt-selftest-$$"; install -d -m 2770 "$T"
# A failed self-test must not leave its directory behind in the runner's temp space.
trap 'tools/runner/as_runner.sh "$T" -- bash -c "rm -rf tmp" 2>/dev/null; rmdir "$T" 2>/dev/null' EXIT
name="a2b-pt-probe-$$"
out=$(tools/runner/as_runner.sh "$T" -- bash -c 'mkdir -m 700 tmp && "$1" "$PWD/tmp" -- bash -c "id -u; echo x > /tmp/$2; ls -A /tmp"' _ "$DST" "$name") || { echo "self-test FAILED: $out" >&2; exit 1; }
inner_uid=$(sed -n 1p <<< "$out")
ok=1
[ "$inner_uid" = "$RUNNER_UID" ] || { echo "self-test FAILED: uid inside is $inner_uid, not $RUNNER_UID" >&2; ok=0; }
tools/runner/as_runner.sh "$T" -- test -f "tmp/$name" || { echo "self-test FAILED: file not in the private dir" >&2; ok=0; }
[ ! -e "/tmp/$name" ] || { echo "self-test FAILED: file leaked into the host /tmp" >&2; ok=0; }
tools/runner/as_runner.sh "$T" -- bash -c 'rm -rf tmp'; rmdir "$T"
trap - EXIT   # cleaned up; left in place, the trap ran again on the removed directory and its failure became this script's status
[ $ok = 1 ] || exit 1
echo "installed $DST sha256 $sha (self-test: uid $inner_uid, private /tmp, host /tmp untouched)"
