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

# The runner's home directory is SHARED by every run, reference and verification: every container mounts
# /home/runner read-write. At first nothing cleaned it, and test suites and agents had left
# ~/.config/{QGIS,FreeCAD,openttd}, 413 entries in ~/.local/share, ~/.bitcoin, a buildifier in ~/bin
# (a pilot run), and one run's 6.3 GB Bazel output base in ~/.cache/qgis_ob — state a pair's second
# arm, or a later run on the same target, could read (a review of these tools found it).
#
# Two defences:
#   1. as_runner.sh points XDG_CONFIG_HOME / XDG_DATA_HOME / XDG_STATE_HOME into the run's own temp dir
#      (and a reference store's own dir), as it already did XDG_CACHE_HOME. Most programs honour them.
#   2. THIS TOOL catches what does not — programs that write straight to ~ (bitcoin's ~/.bitcoin, GRASS's
#      ~/.grass8) or pick their own path (an agent's --output_base=~/.cache/...):
#
#   tools/runner/runner_home.sh baseline            record the home as it is now as the clean state
#   tools/runner/runner_home.sh check               exit 1 and list what differs from the baseline
#   tools/runner/runner_home.sh archive DEST        copy every ADDED path to DEST/runner-home/ (owner-
#                                                   owned), verify the copy, then remove it from the home;
#                                                   CHANGED or REMOVED baseline paths are copied/reported
#                                                   and make it exit 1, because reverting them needs a human
#
# check_containment.sh refuses a launch while `check` fails; to_holding.sh archives into the run's
# holding directory. Never subtree-listed (they change legitimately and are handled elsewhere):
# .claude/ and .claude.json (sessions: to_holding.sh), w/ and t/ (workspaces: to_holding.sh),
# .cache/bazelisk/ (the Bazel launcher's downloads; clearing it would make preflight fetch a release).
set -uo pipefail
cd "$(dirname "$0")/../.."
HOMEDIR=${A2B_RUNNER_HOME:-/home/runner}
STATE=${A2B_RUNNER_HOME_STATE:-$HOME/.local/share/a2b-runner-home}
BASE="$STATE/baseline.tsv"
# In tests (A2B_RUNNER_HOME_DIRECT=1) the home is a scratch dir the caller owns; otherwise every read and
# write of the real one goes through as_runner.sh, the only sanctioned way to act as runner.
R(){ if [ "${A2B_RUNNER_HOME_DIRECT:-0}" = 1 ]; then (cd "$HOMEDIR" && "$@"); else tools/runner/as_runner.sh "$HOMEDIR" -- "$@"; fi; }

# path <TAB> type <TAB> content id (sha256 for files, target for links), sorted. One find lists every
# path, a second feeds the files to sha256sum in batches, and awk joins them; an unreadable file keeps an
# empty id. One sha256sum per file, as this once did, took 61 s on a home in which a run had left 62,000
# files (6.5 GB), and once 98 minutes on the live home, for a reason not established. Batched, it takes 8 s
# and writes the same bytes.
LISTING=$(cat <<'EOS'
P=( -path ./.claude -o -path ./.claude.json -o -path ./w -o -path ./t -o -path ./.cache/bazelisk )
{ find . -mindepth 1 \( "${P[@]}" \) -prune -o -printf 'L\t%P\t%y\t%l\n'
  find . -mindepth 1 \( "${P[@]}" \) -prune -o -type f -print0 | xargs -0 -r sha256sum -- 2>/dev/null \
    | sed -n -E 's/^([0-9a-f]{64})  \.\/(.*)$/H\t\1\t\2/p'
} | awk -F'\t' '$1=="H"{h[$3]=$2; next} $1=="L"{n++; p[n]=$2; y[n]=$3; l[n]=$4}
     END{for(i=1;i<=n;i++) printf "%s\t%s\t%s\n", p[i], y[i], (y[i]=="f" ? h[p[i]] : l[i])}' | LC_ALL=C sort
EOS
)
listing(){ R bash -c "$LISTING"; }

diffs(){  # prints ADDED/CHANGED/REMOVED lines; ADDED collapsed to the top-most new path
  [ -f "$BASE" ] || { echo "NO-BASELINE	$BASE"; return; }
  python3 - "$BASE" <(listing) <<'PY'
import sys
def load(p):
    d = {}
    for l in open(p):
        parts = l.rstrip("\n").split("\t")
        if len(parts) == 3: d[parts[0]] = (parts[1], parts[2])
    return d
base, now = load(sys.argv[1]), load(sys.argv[2])
added = sorted(set(now) - set(base))
top = [p for p in added if not any(p.startswith(q + "/") for q in added if q != p)]
for p in top: print(f"ADDED\t{p}")
for p in sorted(set(now) & set(base)):
    if now[p] != base[p] and base[p][0] != "d": print(f"CHANGED\t{p}")
for p in sorted(set(base) - set(now)): print(f"REMOVED\t{p}")
PY
}

case "${1:-}" in
  baseline)
    mkdir -p "$STATE"; chmod 700 "$STATE"
    listing > "$BASE.tmp" && mv "$BASE.tmp" "$BASE"
    echo "runner home baseline: $(wc -l < "$BASE") paths recorded in $BASE" ;;
  check)
    out=$(diffs)
    if [ -z "$out" ]; then echo "runner home: matches the baseline"; exit 0; fi
    echo "runner home DIFFERS from the baseline:"; printf '%s\n' "$out" | sed 's/^/  /'; exit 1 ;;
  archive)
    DEST=${2:?usage: runner_home.sh archive DEST}; out=$(diffs)
    case "$out" in NO-BASELINE*) echo "no baseline at $BASE: run 'runner_home.sh baseline' on a clean home first" >&2; exit 2 ;; esac
    [ -n "$out" ] || { echo "runner home: nothing to archive"; exit 0; }
    mkdir -p "$DEST/runner-home"; printf '%s\n' "$out" > "$DEST/runner-home/changes.tsv"
    mapfile -t ADD < <(printf '%s\n' "$out" | awk -F'\t' '$1=="ADDED"{print $2}')
    mapfile -t CHG < <(printf '%s\n' "$out" | awk -F'\t' '$1=="CHANGED"{print $2}')
    if [ ${#ADD[@]} -gt 0 ]; then
      # Said before the copy starts, so that whoever waits on it knows how much there is.
      echo "runner home: ${#ADD[@]} added path(s), $(R du -sch -- "${ADD[@]}" 2>/dev/null | tail -1 | cut -f1) in all: ${ADD[*]}"
      R tar -cf - -- "${ADD[@]}" | tar -x -C "$DEST/runner-home" || { echo "copying the added paths failed; nothing removed" >&2; exit 1; }
      want=$(R bash -c 'find "$@" | wc -l' _ "${ADD[@]}"); got=$(cd "$DEST/runner-home" && find "${ADD[@]}" | wc -l)
      [ "$want" = "$got" ] || { echo "archive count mismatch ($got of $want); nothing removed" >&2; exit 1; }
      R bash -c 'chmod -R u+rwX -- "$@" 2>/dev/null; rm -rf -- "$@"' _ "${ADD[@]}"
      echo "runner home: archived and removed ${#ADD[@]} added path(s) ($want entries) -> $DEST/runner-home/"
    fi
    if [ ${#CHG[@]} -gt 0 ]; then
      mkdir -p "$DEST/runner-home/.changed"
      R tar -cf - -- "${CHG[@]}" | tar -x -C "$DEST/runner-home/.changed"
      echo "runner home: ${#CHG[@]} baseline file(s) were CHANGED (copies in $DEST/runner-home/.changed); revert them by hand" >&2
    fi
    rest=$(diffs); [ -z "$rest" ] || { echo "runner home still differs:" >&2; printf '%s\n' "$rest" | sed 's/^/  /' >&2; exit 1; }
    echo "runner home: matches the baseline" ;;
  *) echo "usage: runner_home.sh baseline | check | archive DEST" >&2; exit 2 ;;
esac
