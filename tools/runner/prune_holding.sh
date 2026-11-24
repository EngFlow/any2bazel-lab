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

# Apply the holding retention policy (BACKUP.md decision 5):
# a run's holding is deleted once its backup verifies and its RESULTS is written,
# except that the N most recent runs in holding are always kept.
#
#   tools/runner/prune_holding.sh [--keep N] [--dry-run]     # default --keep 2
#
# Holding (~/.local/share/lab-holding/NNN/) is machine-local convenience: the
# finished workspace, temp dir, and session dir, kept for re-verification. The
# evidence itself is in git (bundle, patch, transcript, RESULTS), so once that
# is proven to reconstruct, holding is disposable.
#
# A run is ELIGIBLE only if all hold:
#   - runs/NNN-*/MANIFEST.md says status: complete
#   - its RESULTS.md header passes validate_runs.py's checks (no problems naming it)
#   - its bundle and patch reconstruct and agree (verify_backup.sh, this run only)
# Anything else is kept, with the reason printed.
set -uo pipefail
. "$(dirname "$0")/../lab_env.sh" || exit 1   # to the records root, wherever this was started (tools/lab_env.sh)
. tools/runner/paths.sh
KEEP=2; DRY=0
while [ $# -gt 0 ]; do
  case "$1" in
    --keep) KEEP="$2"; shift 2 ;;
    --dry-run) DRY=1; shift ;;
    *) echo "usage: prune_holding.sh [--keep N] [--dry-run]" >&2; exit 2 ;;
  esac
done
[ -d "$HOLDING" ] || { echo "no holding at $HOLDING"; exit 0; }

mapfile -t ALL < <(ls -1 "$HOLDING" | grep -E '^[0-9]{3}$' | sort -n)
[ ${#ALL[@]} -gt 0 ] || { echo "holding is empty"; exit 0; }
# (${ALL[*]: -0} would expand to the WHOLE array, so 0 is special-cased.)
KEEPSET=" "; [ "$KEEP" -gt 0 ] && KEEPSET=" ${ALL[*]: -$KEEP} "
# Only the PROBLEMS section: the normal per-run listing names every run too.
VAL=$(python3 tools/validate_runs.py 2>&1 | sed -n '/^PROBLEMS:/,$p')

for n in "${ALL[@]}"; do
  size=$(du -sh "$HOLDING/$n" 2>/dev/null | cut -f1)
  if [[ "$KEEPSET" == *" $n "* ]]; then echo "keep   $n ($size): among the $KEEP most recent"; continue; fi
  d=$(ls -d runs/"$n"-* 2>/dev/null | head -1)
  if [ -z "$d" ]; then echo "keep   $n ($size): no runs/$n-* record (investigate by hand)"; continue; fi
  st=$(sed -n 's/^status: *\([a-z-]*\).*/\1/p' "$d/MANIFEST.md" | head -1)
  [ "$st" = complete ] || { echo "keep   $n ($size): status is '$st'"; continue; }
  # A study run's tree is needed until its primary tally — the `check:` scripts
  # (file/grep on the built tree) and any regenerated comparison read it. Held while the study's
  # directory has a HOLD-UNTIL-TALLY file; delete that file once the analysis is committed.
  study=$(study_field "$d" spec 2>/dev/null)
  held=""
  dir=$(dirname "${study:-.}")
  while [ -n "$study" ] && [ "$dir" != "." ] && [ "$dir" != "/" ]; do
    [ -f "$dir/HOLD-UNTIL-TALLY" ] && { held="$dir/HOLD-UNTIL-TALLY"; break; }
    dir=$(dirname "$dir")
  done
  if [ -n "$held" ]; then echo "keep   $n ($size): $held is present (study not yet tallied)"; continue; fi
  if echo "$VAL" | grep -qE -- "- ($d|$d/|${d}RESULTS|${d}MANIFEST)"; then echo "keep   $n ($size): validate_runs reports problems for $d"; continue; fi
  if ! grep -qE '^headline: *"' "$d/RESULTS.md" 2>/dev/null || grep -qE '^headline: *"?TODO' "$d/RESULTS.md" 2>/dev/null; then echo "keep   $n ($size): RESULTS.md has no written headline"; continue; fi
  if ! A2B_ONLY_RUN="$(basename "$d")" tools/verify_backup.sh >/dev/null 2>&1; then
    echo "keep   $n ($size): backup does not verify"; continue
  fi
  if [ "$DRY" = 1 ]; then echo "WOULD DELETE $n ($size): complete, validated, backup verified"
  else rm -rf -- "${HOLDING:?}/$n" && echo "delete $n ($size): complete, validated, backup verified"
  fi
done
