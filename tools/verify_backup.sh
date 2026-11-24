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

# Prove every run reconstructs from this repo alone. Run before trusting a backup.
#
# Checks the bundle where present (authoritative — exact bytes, modes, binaries)
# and the patch as a cross-check. If both exist they must agree.
set -uo pipefail
. "$(dirname "$0")/lab_env.sh" || exit 1   # to the records root, wherever this was started (tools/lab_env.sh)
# Bundle and patch carry git-lfs POINTERS; comparing them needs no LFS content, and fetching it would
# download blender's 6,892 LFS files twice per run checked. Changed LFS files' bytes and
# changes inside submodules live beside the bundle (make_bundle.sh), and are checked below.
export GIT_LFS_SKIP_SMUDGE=1
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
fail=0
# A2B_ONLY_RUN=<NNN-slug> restricts the check to one run (used by prune_holding.sh).
for R in runs/${A2B_ONLY_RUN:-*}/; do
  id=$(basename "$R")
  status=$(sed -n 's/^status: *\([a-z]*\).*/\1/p' "$R/MANIFEST.md" 2>/dev/null | head -1)
  # ⚠ A run whose MANIFEST still says planned/launched but which HAS a bundle is not "nothing to check
  # yet" — it is a finished run whose status was not updated, and skipping it reports OK for a backup
  # nobody verified. One run passed vacuously this way, one command before its workspace was going to
  # be moved to holding. The contradiction is the finding; say so and fail.
  case "$status" in planned|launched)
    if [ -f "$R/migration.bundle" ] || [ -f "$R/migration.patch" ]; then
      printf '  %-22s STATUS CONTRADICTION: status=%s but migration output exists — set status in %s\n' \
        "$id" "$status" "$R/MANIFEST.md"; fail=1; continue
    fi
    printf '  %-22s status=%s — no output expected yet\n' "$id" "$status"; continue ;;
  esac
  if grep -qE '^status: *abandoned' "$R/MANIFEST.md" 2>/dev/null && [ ! -f "$R/migration.bundle" ]; then
    printf '  %-22s abandoned before launch (no migration output expected)\n' "$id"; continue; fi
  # Abandoned while its number was being allocated: no manifest, and run/abandoned.json as its record
  # (tools/runner/discard_unlaunched.sh).
  if [ ! -e "$R/MANIFEST.md" ] && [ -s "$R/run/abandoned.json" ] && [ ! -f "$R/migration.bundle" ]; then
    printf '  %-22s abandoned before it had a manifest (no migration output expected)\n' "$id"; continue; fi
  # A run whose agent finished WITHOUT changing the tree (one skill arm stopped at its scope check
  # and reported) has nothing to bundle, and make_bundle.sh refuses it. The marker says so and
  # why; without it, absent output is still a failure, because that is how a lost bundle looks too.
  if [ -f "$R/NO-MIGRATION-OUTPUT" ] && [ ! -f "$R/migration.bundle" ] && [ ! -f "$R/migration.patch" ]; then
    printf '  %-22s no migration output, recorded: %s\n' "$id" "$(head -1 "$R/NO-MIGRATION-OUTPUT")"; continue; fi
  url=$(python3 -c "import json;print(json.load(open('$R/run/target.json'))['upstream'])" 2>/dev/null) || { printf '  %-22s no target.json\n' "$id"; fail=1; continue; }
  sha=$(python3 -c "import json;print(json.load(open('$R/run/target.json'))['commit'])")

  if ! git clone -q "$url" "$tmp/$id" 2>/dev/null || ! git -C "$tmp/$id" checkout -q "$sha" 2>/dev/null; then
    printf '  %-22s UPSTREAM UNREACHABLE (%s @ %s)\n' "$id" "$url" "${sha:0:12}"; fail=1; continue
  fi

  b=ok; p=ok
  if [ -f "$R/migration.bundle" ]; then
    git -C "$tmp/$id" fetch -q "$PWD/$R/migration.bundle" migration:migration 2>/dev/null \
      && git -C "$tmp/$id" checkout -q migration || b=FAILED
  else b=absent; fi

  if [ -f "$R/migration.patch" ]; then
    git clone -q "$url" "$tmp/$id-p" 2>/dev/null && git -C "$tmp/$id-p" checkout -q "$sha"
    git -C "$tmp/$id-p" apply "$PWD/$R/migration.patch" 2>/dev/null || p=FAILED
  else p=absent; fi

  agree=n/a
  if [ "$b" = ok ] && [ "$p" = ok ]; then
    # ⚠ --no-dereference, and tell diff's exit 1 (differences) from its exit 2 (TROUBLE).
    # A run on mysql-server reported agree=NO while the two trees were byte-identical: the migration
    # commits 15 symlinks under gen/ pointing at build outputs (`gen/bin -> ./runtime_output_directory`,
    # `libicui18n.so -> libicui18n.so.77.1`) which exist only in a BUILT tree. diff follows symlinks by
    # default, errored on the dangling targets on BOTH sides, and exited 2 — which this line read as
    # disagreement.
    #
    # The old form did not merely raise a false alarm: because the failure was "diff could not look",
    # it would have said NO whether or not the trees differed, so it stopped discriminating on exactly
    # the targets where the check matters most.
    diff -rq --no-dereference --exclude=.git "$tmp/$id" "$tmp/$id-p" >/dev/null 2>&1; drc=$?
    case $drc in
      0) agree=yes ;;
      1) agree=NO ;;
      *) agree="UNCHECKABLE"; echo "    diff could not compare the two trees (exit $drc); treat as unverified" >&2 ;;
    esac
  fi

  # Output the bundle cannot carry (make_bundle.sh): present, readable, and exactly what the record lists.
  x=""
  if [ -f "$R/migration-extra.json" ]; then
    x=$(python3 - "$R" <<'PY'
import json, subprocess, sys, os
r = sys.argv[1]; d = json.load(open(f"{r}/migration-extra.json")); bad = []
if d.get("lfs_changes"):
    got = subprocess.run(["tar", "-tf", f"{r}/migration-lfs.tar"], capture_output=True, text=True)
    if got.returncode or sorted(got.stdout.split()) != sorted(d["lfs_changes"]["files"]): bad.append("lfs-tar")
if d.get("submodule_changes"):
    got = subprocess.run(["git", "apply", "--numstat", f"{r}/migration-submodules.patch"], capture_output=True, text=True)
    files = sorted(l.split("\t")[2] for l in got.stdout.splitlines() if l.count("\t") >= 2)
    if got.returncode or files != sorted(d["submodule_changes"]["files"]): bad.append("submodule-patch")
print("extra=" + ("ok" if not bad else "FAILED(" + ",".join(bad) + ")"))
PY
)
  fi
  printf '  %-22s bundle=%-7s patch=%-7s agree=%s %s\n' "$id" "$b" "$p" "$agree" "$x"
  case "$x" in *FAILED*) fail=1 ;; esac
  { [ "$b" = FAILED ] || [ "$p" = FAILED ] || [ "$agree" = NO ] || [ "$agree" = UNCHECKABLE ]; } && fail=1
  { [ "$b" = absent ] && [ "$p" = absent ]; } && { echo "    no migration output stored at all"; fail=1; }
done
[ $fail -eq 0 ] && echo "verify_backup: OK" || echo "verify_backup: FAILED"
exit $fail
