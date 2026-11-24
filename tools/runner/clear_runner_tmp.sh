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

# Move the runner's leftovers out of the shared /tmp, into holding.
#
#   tools/runner/clear_runner_tmp.sh --label C2 [--record studies/<study>/waves/C2/runner-tmp.tsv]
#
# Why: every inner agent is the same runner user, and agents write to /tmp even
# with a private TMPDIR (two early runs left a CMake reference build, models, and
# diffs there). A later run of the same target could read them.
# check_containment.sh refuses to launch while any are present and no run is live.
#
# Moves every runner-owned top-level /tmp entry except empty infrastructure dirs
# (cc-socks*, claude-<uid>) and hsperfdata_runner / .bun-*.node, to
# ~/.local/share/lab-holding/tmp/<label>/ (owner-owned). Streamed as runner,
# counted, and only then deleted as runner. Refuses while any run is live.
# --record writes name, type, and bytes of what was moved (for the lab record).
set -euo pipefail
. "$(dirname "$0")/../lab_env.sh" || exit 1   # to the records root, wherever this was started (tools/lab_env.sh)
. tools/runner/paths.sh
AS=tools/runner/as_runner.sh
LABEL=""; REC=""
while [ $# -gt 0 ]; do case "$1" in
  --label) LABEL="$2"; shift 2 ;; --record) REC="$2"; shift 2 ;;
  *) echo "unknown option $1" >&2; exit 2 ;;
esac; done
[[ "$LABEL" =~ ^[A-Za-z0-9._-]+$ ]] || { echo "usage: clear_runner_tmp.sh --label ID [--record FILE]" >&2; exit 2; }
live=$(for d in runs/[0-9][0-9][0-9]-*/run; do [ -f "$d/started_at" ] && [ ! -f "$d/finished_at" ] && basename "$(dirname "$d")"; done || true)
[ -z "$live" ] || { echo "REFUSING: runs still live: $live" >&2; exit 1; }

mapfile -t ENTRIES < <("$AS" /tmp -- bash -c '
  find /tmp -mindepth 1 -maxdepth 1 -user "$(id -u)" -printf "%f\n" 2>/dev/null | while IFS= read -r e; do
    case "$e" in hsperfdata_*|.bun-*.node) continue ;; esac
    case "$e" in cc-socks*|claude-[0-9]*) [ -z "$(ls -A "/tmp/$e" 2>/dev/null)" ] && continue ;; esac
    # ⚠ Rootless podman keeps its RUNTIME state here, and it is infrastructure, not run wreckage:
    # /tmp/containers-user-<uid> and /tmp/podman-run-<uid> hold libpod's and containers' live state.
    # This exclusion list was written before inner agents ran in containers, so those two
    # were in scope: this script would have moved them into holding and then DELETED them as runner,
    # while podman was using them. Found by checking the blast radius before testing the
    # live-run guard, rather than after. They are never leftovers and are always skipped, empty or not.
    case "$e" in containers-user-[0-9]*|podman-run-[0-9]*) continue ;; esac
    printf "%s\n" "$e"
  done')
[ ${#ENTRIES[@]} -gt 0 ] || { echo "runner /tmp: nothing to move"; [ -z "$REC" ] || printf 'name\ttype\tbytes\n' > "$REC"; exit 0; }

H="$HOLDING/tmp/$LABEL"; [ ! -e "$H" ] || { echo "REFUSING: $H exists" >&2; exit 1; }
mkdir -p "$H"
if [ -n "$REC" ]; then
  "$AS" /tmp -- bash -c 'printf "name\ttype\tbytes\n"; for e in "$@"; do printf "%s\t%s\t%s\n" "$e" "$(stat -c %F "$e")" "$(du -sb -- "$e" | cut -f1)"; done' _ "${ENTRIES[@]}" > "$REC"
fi
"$AS" /tmp -- tar -cf - -- "${ENTRIES[@]}" | tar -x -C "$H"
n_src=$("$AS" /tmp -- bash -c 'find "$@" | wc -l' _ "${ENTRIES[@]}")
n_dst=$(cd "$H" && find "${ENTRIES[@]}" | wc -l)
[ "$n_src" -eq "$n_dst" ] || { echo "copy count mismatch ($n_src vs $n_dst); originals kept" >&2; exit 1; }
"$AS" /tmp -- bash -c 'chmod -R u+w -- "$@" 2>/dev/null; rm -rf -- "$@"' _ "${ENTRIES[@]}"
echo "runner /tmp: moved ${#ENTRIES[@]} entries ($n_src paths) to $H"
