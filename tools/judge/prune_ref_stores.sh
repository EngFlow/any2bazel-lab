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

# Remove reference-store directories that no registry record and no run record claims.
#
#   tools/judge/prune_ref_stores.sh            # LIST only (the default; nothing is removed)
#   tools/judge/prune_ref_stores.sh --remove   # remove the ones listed
#
# WHY. `prepare_reference.sh` builds into /home/runner/t/ref-<id> and writes its record to
# ~/.local/share/a2b-refstore/<id>.json only when the build and its ctest finish. A build that is
# interrupted leaves the directory with no record, and prepare_reference.sh then REFUSES to reuse it
# ("exists without a record; a crashed build?") — correctly, but the directory stays forever. Five had
# accumulated, one of them 1.4 GB, all from builds killed part-way.
#
# ⚠ TWO SAFETY CHECKS, because a reference store is what makes a judged run re-verifiable.
#   1. No registry record. That alone is not enough: a record could be lost while runs still cite the id.
#   2. No run or study file mentions the id anywhere — checked with grep over runs/ and studies/, not
#      only over judge/reference/reference.json, so a citation in any RESULTS.md or note also protects it.
# A store failing either check is left alone and said so.
#
# ⚠ REMOVAL IS TWO PASSES, from opposite sides, for the reason from_holding.sh --release documents:
# a reference build runs the project's own test suite, and ctest leaves read-only directories owned by
# a container subuid that neither the owner nor the runner can unlink. Contents come out from inside a
# container as root; the emptied directory goes from outside as its owner.
set -uo pipefail
. "$(dirname "$0")/../lab_env.sh" || exit 1   # to the records root, wherever this was started (tools/lab_env.sh)
LAB=$PWD
. tools/runner/paths.sh 2>/dev/null || RUNNER_TMP=/home/runner/t
REG="${A2B_REFSTORE_REGISTRY:-$HOME/.local/share/a2b-refstore}"
REMOVE=0
[ "${1:-}" = --remove ] && REMOVE=1

shopt -s nullglob
found=0; orphans=(); kept=0
for d in "$RUNNER_TMP"/ref-*; do
  [ -d "$d" ] || continue
  found=$((found + 1))
  id=$(basename "$d" | sed 's/^ref-//')
  if [ -f "$REG/$id.json" ]; then kept=$((kept + 1)); continue; fi
  # Second check: is the id cited anywhere in the repository's records?
  # ⚠ Use grep's EXIT STATUS, not its output. The first version of this line was
  #     grep -rql "$id" runs/ studies/ | head -1 | grep -q .
  # and `-q` suppresses the very output `-l` exists to produce, so the pipeline always saw nothing
  # and the guard NEVER FIRED. Caught by the negative control below rather than by reading it: with
  # one record moved aside, the tool offered to delete a 3 GB store that 20 files cite. A safety
  # check that cannot fail closed is worse than no safety check, because it is trusted.
  if grep -rqs -- "$id" runs/ studies/ 2>/dev/null; then
    echo "KEEPING ref-$id: no registry record, but the id is cited in a run or study file." >&2
    echo "  That is a lost record, not an orphan store. Investigate rather than prune." >&2
    kept=$((kept + 1)); continue
  fi
  orphans+=("$d")
done

printf '%s reference store(s): %s claimed, %s orphaned\n' "$found" "$kept" "${#orphans[@]}"
[ ${#orphans[@]} -eq 0 ] && { echo "nothing to prune"; exit 0; }
total=0
for d in "${orphans[@]}"; do
  sz=$(du -sm "$d" 2>/dev/null | cut -f1); total=$((total + ${sz:-0}))
  printf '  %-34s %6s MB\n' "$(basename "$d")" "${sz:-?}"
done
printf 'total %s MB\n' "$total"

if [ "$REMOVE" -ne 1 ]; then
  echo
  echo "Nothing removed. Re-run with --remove to delete the stores listed above."
  exit 0
fi

IMG=$(python3 -c "import json,glob,sys
for p in sorted(glob.glob('studies/*/envs/*/image.json')):   # any study's image serves: it is only a root shell
    print(json.load(open(p))['image_id']); break" 2>/dev/null)
[ -n "$IMG" ] || IMG=$(tools/runner/as_runner.sh /home/runner -- a2b-podman image inspect --format '{{.Id}}' localhost/a2b-base:current 2>/dev/null | tail -1)
for d in "${orphans[@]}"; do
  echo "=== removing $(basename "$d")"
  # pass 1: contents, from inside a container as root
  if [ -n "$IMG" ]; then
    tools/runner/as_runner.sh "$RUNNER_TMP" -- a2b-run-env "$IMG" -- bash -c \
      "chmod -R u+rwX '$d' 2>/dev/null; find '$d' -mindepth 1 -delete 2>/dev/null; true" >/dev/null 2>&1
  fi
  tools/runner/as_runner.sh "$RUNNER_TMP" -- bash -c "find '$d' -mindepth 1 -delete 2>/dev/null; true" >/dev/null 2>&1
  # pass 2: the emptied directory, from outside as its owner
  rmdir "$d" 2>/dev/null
  if [ -e "$d" ]; then
    echo "  STILL PRESENT: $d — leftover container-owned files; run again or inspect" >&2
  else
    echo "  removed"
  fi
done
