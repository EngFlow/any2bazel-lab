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

# Capture a run's migration output as a git bundle, thin against the upstream
# commit. Preserves exact bytes, file modes, and binary files — which a patch
# does not unless every producer remembers --binary.
#
#   tools/make_bundle.sh runs/NNN-target
#
# The bundle is thin: it carries only the migration commit, not upstream
# history, so it stays small. Unbundling requires the upstream commit, which is
# recorded in run/target.json.
set -euo pipefail
. "$(dirname "$0")/lab_env.sh" || exit 1   # to the records root, wherever this was started (tools/lab_env.sh)
# ⚠ git-lfs (blender). The scratch clone below comes from a bundle FILE, which has no LFS
# store, and the owner's git sets filter.lfs.required: every checkout of an LFS target died, exit 128.
# With smudge skipped the clone holds pointers; the real bytes then arrive by
# rsync, and `git add` runs the clean filter, which turns an UNCHANGED file back into the identical
# pointer (no diff) and a CHANGED one into a new pointer, whose bytes are kept separately below.
export GIT_LFS_SKIP_SMUDGE=1
D="${1:?usage: tools/make_bundle.sh runs/NNN-target}"; D="${D%/}"
[ -d "$D/target" ] || { echo "no working tree at $D/target — bundle needs one" >&2; exit 1; }

SHA=$(python3 -c "import json;print(json.load(open('$D/run/target.json'))['commit'])")
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
git -C "$D/target" worktree list >/dev/null 2>&1 || true

# Commit the migration on a scratch branch inside a clone, so the run's own tree
# is never mutated.
# Anchored at the top ('/…'), as the tar step's './…' excludes are. Unanchored, they matched at any
# depth and silently dropped agent files: two runs lost the .github/workflows/bazel-linux.yml
# their agents wrote. `.git` stays unanchored on purpose: no nested repository's metadata
# (a submodule's gitfile, a vendored checkout's .git) belongs in the migration commit.
EXCL=(--exclude .git --exclude '/bazel-*' --exclude '/build-cmake'
      --exclude '/aquery.json' --exclude '/model.*.json' --exclude '/diff.json')
REAL=$(realpath "$D/target")
AS=tools/runner/as_runner.sh   # also used by the reference-store subtraction below
case "$REAL" in
  /home/runner/*)
    # A live workspace is runner-owned. Read it AS runner (git refuses the
    # owner's "dubious ownership", and some files may be runner-private):
    # stream the repo's objects as a bundle, and the tree as a tar.
    AS=tools/runner/as_runner.sh
    "$AS" "$REAL" -- git bundle create -q - --all > "$W/base.bundle"
    git clone -q "$W/base.bundle" "$W/c"
    mkdir "$W/tree"
    "$AS" "$REAL" -- tar -cf - --exclude=./.git --exclude='./bazel-*' --exclude=./build-cmake \
        --exclude=./aquery.json --exclude='./model.*.json' --exclude=./diff.json . 2>/dev/null | tar -x -C "$W/tree" \
      || { echo "streaming the workspace as runner failed" >&2; exit 1; }
    SRC="$W/tree/" ;;
  *)
    git clone -q --shared "$D/target" "$W/c"
    SRC="$D/target/" ;;
esac
git -C "$W/c" checkout -q -B migration "$SHA"
# --delete: a migration may REMOVE files (an early run deleted the whole CMake build).
# Without it the bundle silently kept them. Excluded paths are protected from
# deletion on the receiving side, so .git survives.
rsync -a --delete "${EXCL[@]}" "$SRC" "$W/c/"
# ⚠ SUBTRACT WHAT THE PROJECT GENERATES INTO ITS OWN SOURCE TREE (the operator's ruling).
# Some projects' configure step writes into the source tree — qgis's grassprovider generates a
# 349 KB `algorithms.json` under `python/plugins/grassprovider/description/` at configure time. Those
# files are NOT agent work, but `git add -A` cannot tell them from a file the agent wrote, so the
# bundle would credit the migration with output the project produced by itself.
#
# The reference store is the authority: it is a clone of the SAME upstream commit with the SAME
# configure and build run, and no agent near it. Anything untracked there is project-generated.
#
# The subtraction is conservative in the direction that matters: a generated path is dropped ONLY if
# the agent's copy is byte-identical to the reference's. If it differs, the agent changed a generated
# file, which is real work (or a real difference) and is kept — and reported, because it is exactly
# the kind of thing a reader should see rather than have silently removed.
REFSTORE=""
if [ -f "$D/judge/reference/reference.json" ]; then
  REFSTORE=$(python3 -c "import json;d=json.load(open('$D/judge/reference/reference.json'));print('/home/runner/t/ref-'+d['store_id'] if d.get('store_id') else '')" 2>/dev/null)
fi
if [ -n "$REFSTORE" ] && "$AS" /home/runner -- test -d "$REFSTORE/ref" 2>/dev/null; then
  GEN=$("$AS" "$REFSTORE/ref" -- git status --porcelain --untracked-files=all 2>/dev/null \
        | awk '$1=="??"{ $1=""; sub(/^ /,""); print }')
  if [ -n "$GEN" ]; then
    dropped=0; kept=0
    # ⚠ Read into an ARRAY first. The obvious `while read … done <<< "$GEN"` loses entries: the
    # as_runner call inside the body reads stdin and swallows the rest of the here-string, so only
    # the first path is processed. The three-way self-test caught this — with a here-string it
    # subtracted 0 of 1 identical files while reporting success on the other two checks.
    mapfile -t GENPATHS <<< "$GEN"
    for g in "${GENPATHS[@]}"; do
      [ -n "$g" ] || continue
      [ -f "$W/c/$g" ] || continue
      a=$("$AS" "$REFSTORE/ref" -- sha256sum "$g" < /dev/null 2>/dev/null | cut -d" " -f1)
      b=$(sha256sum "$W/c/$g" < /dev/null 2>/dev/null | cut -d" " -f1)
      if [ -n "$a" ] && [ "$a" = "$b" ]; then rm -f "$W/c/$g"; dropped=$((dropped+1))
      else kept=$((kept+1)); echo "  kept (differs from the reference's): $g"; fi
    done
    [ "$dropped" -gt 0 ] && echo "  subtracted $dropped project-generated file(s) the reference also produces"
    [ "$kept" -gt 0 ] && echo "  $kept generated path(s) differ from the reference and are KEPT as agent work"
  fi
  # ⚠ TRACKED files too. Running qgis's suite MODIFIES the tracked
  # tests/testdata/landsat.tif.aux.xml and DELETES tests/testdata/project_translation/points_translation.ts;
  # an agent that runs the tests carries both into its bundle as if it had changed them. The reference
  # store shows the same mutations, because it is built by running ctest too. Same rule, same direction:
  # a change is undone only when the agent's tree is in exactly the state the reference's run left.
  TRK=$("$AS" "$REFSTORE/ref" -- git status --porcelain --untracked-files=no 2>/dev/null | awk '$1=="M"||$1=="D"{print $1"\t"substr($0,4)}')
  if [ -n "$TRK" ]; then
    undone=0; tkept=0
    mapfile -t TRKLINES <<< "$TRK"
    for line in "${TRKLINES[@]}"; do
      [ -n "$line" ] || continue
      st=${line%%$'\t'*}; g=${line#*$'\t'}
      if [ "$st" = D ]; then
        if [ ! -e "$W/c/$g" ]; then git -C "$W/c" checkout -q "$SHA" -- "$g" && undone=$((undone+1))
        else tkept=$((tkept+1)); echo "  kept (the reference's run deletes it, the agent's tree has it): $g"; fi
      else
        [ -f "$W/c/$g" ] || continue
        a=$("$AS" "$REFSTORE/ref" -- sha256sum "$g" < /dev/null 2>/dev/null | cut -d" " -f1)
        b=$(sha256sum "$W/c/$g" < /dev/null 2>/dev/null | cut -d" " -f1)
        if [ -n "$a" ] && [ "$a" = "$b" ]; then git -C "$W/c" checkout -q "$SHA" -- "$g" && undone=$((undone+1))
        else tkept=$((tkept+1)); echo "  kept (tracked, differs from the reference's post-build copy): $g"; fi
      fi
    done
    [ "$undone" -gt 0 ] && echo "  undid $undone change(s) to tracked files that the reference's own build and test run also makes"
    [ "$tkept" -gt 0 ] && echo "  $tkept tracked change(s) differ from the reference's run and are KEPT as agent work"
  fi
fi

git -C "$W/c" add -A
# ⚠ BAZEL FILES THE PROJECT'S OWN .gitignore HIDES. `git add -A` honours the
# project's .gitignore, and QGIS's `/build*` matches an agent's `build_defs/`: ten .bzl/.py files the
# migration's BUILD files load were left out of one run's bundle and patch alike, and blender's and
# yugabyte-db's lost a .bazelrc and four bazel/thirdparty files the same way. The judge built the
# live tree, so nothing failed until someone rebuilt from the record. Force-add every ignored Bazel file
# (BUILD, BUILD.bazel, *.bzl, MODULE.bazel, .bazelrc, .bazelversion) and every other ignored file in a
# directory that holds one (a package the agent made), outside bazel-* output trees, and say so: the
# migration as its author would commit it is missing these too, which is a finding about the migration.
# ⚠ NOT A CMAKE BUILD TREE. pono's CMake build fetches googletest into
# build/_deps/googletest-src, which ships its own BUILD.bazel, and the first version of this block
# force-added that whole package (502 files). Skip anything under a directory holding a CMakeCache.txt
# (a build tree; the repository root excepted, for in-source builds), and _deps/ and CMakeFiles/ anywhere.
mapfile -t CM_ROOTS < <(git -C "$W/c" ls-files --others --ignored --exclude-standard \
    | grep -E '(^|/)CMakeCache\.txt$' | xargs -r -n1 dirname | grep -v -x '\.' | sort -u)
not_in_build_tree() {
  local f r
  while IFS= read -r f; do
    for r in ${CM_ROOTS[@]+"${CM_ROOTS[@]}"}; do case "$f" in "$r"/*) continue 2 ;; esac; done
    printf '%s\n' "$f"
  done | grep -v -E '(^|/)(_deps|CMakeFiles)/'
}
mapfile -t IGN_BZL < <(git -C "$W/c" ls-files --others --ignored --exclude-standard \
    | grep -v -E '(^|/)bazel-[^/]+/' \
    | grep -E '(^|/)(BUILD|BUILD\.bazel|MODULE\.bazel|\.bazelrc|\.bazelversion)$|\.bzl$' | not_in_build_tree)
if [ ${#IGN_BZL[@]} -gt 0 ]; then
  mapfile -t IGN_DIRS < <(printf '%s\n' "${IGN_BZL[@]}" | grep -E '(^|/)(BUILD|BUILD\.bazel)$' | xargs -r -n1 dirname | sort -u)
  mapfile -t IGN_ALL < <({ printf '%s\n' "${IGN_BZL[@]}"
      for dd in ${IGN_DIRS[@]+"${IGN_DIRS[@]}"}; do
        git -C "$W/c" ls-files --others --ignored --exclude-standard -- "$dd" | grep -v -E '(^|/)(__pycache__|bazel-[^/]+)/' | not_in_build_tree
      done; } | sort -u)
  git -C "$W/c" add -f -- "${IGN_ALL[@]}"
  echo "  ⚠ ${#IGN_ALL[@]} file(s) the project's .gitignore hides were force-added (${#IGN_BZL[@]} of them Bazel files): $(printf '%s ' "${IGN_ALL[@]:0:6}")"
  echo "    The migration as committed with plain 'git add' would be missing them."
fi
# ⚠ SUBMODULES (blender). An initialised submodule is a gitlink in the
# superproject's index, so `git add -A` ignores every file under it: an agent's BUILD.bazel inside
# lib/linux_x64 (the natural way to wrap prebuilt libraries) vanished from bundle and patch alike, and
# verify_backup.sh then reported the two in agreement. Committing the directory instead would sweep in
# the submodule's whole content (gigabytes). So each submodule with ANY change against its pinned commit
# is captured as its own binary patch, made in the workspace with a TEMPORARY index (the workspace is
# never mutated), and listed in migration-extra.json. A reconstruction applies it inside that submodule.
EXTRA_SUB=()
rm -f "$D/migration-submodules.patch" "$D/migration-lfs.tar" "$D/migration-extra.json"
case "$REAL" in /home/runner/*) SUBRUN=("$AS" "$REAL" --) ;; *) SUBRUN=(env -C "$REAL") ;; esac
if [ -f "$W/c/.gitmodules" ]; then
  SUBPATCH=$("${SUBRUN[@]}" bash -c '
    git submodule foreach --quiet --recursive '"'"'
      idx=$(mktemp); cp "$(git rev-parse --git-dir)/index" "$idx" 2>/dev/null
      GIT_INDEX_FILE=$idx git add -A . >/dev/null || { rm -f "$idx"; exit 1; }
      GIT_INDEX_FILE=$idx git diff --cached --binary --src-prefix="a/$displaypath/" --dst-prefix="b/$displaypath/" HEAD || { rm -f "$idx"; exit 1; }
      rm -f "$idx"'"'"'') || { echo "could not read the submodules' state; refusing to bundle a record that may be incomplete" >&2; exit 1; }
  if [ -n "$SUBPATCH" ]; then
    printf '%s\n' "$SUBPATCH" > "$D/migration-submodules.patch"
    mapfile -t EXTRA_SUB < <(printf '%s\n' "$SUBPATCH" | sed -n 's|^diff --git a/\([^ ]*\) b/.*|\1|p')
    echo "  ⚠ ${#EXTRA_SUB[@]} file(s) changed INSIDE submodules: captured in $D/migration-submodules.patch"
  fi
fi
git -C "$W/c" -c user.name=any2bazel-lab -c user.email=lab@localhost \
    commit -q -m "any2bazel migration output for $(basename "$D")" || {
      [ ${#EXTRA_SUB[@]} -gt 0 ] || { echo "nothing to bundle — no migration output found" >&2; exit 1; }
      git -C "$W/c" -c user.name=any2bazel-lab -c user.email=lab@localhost commit -q --allow-empty \
          -m "any2bazel migration output for $(basename "$D") (all of it inside submodules: migration-submodules.patch)"; }
# ⚠ LFS-TRACKED FILES THE MIGRATION CHANGED. The commit holds their new POINTER;
# the new bytes are nowhere in the bundle. Keep them beside it.
mapfile -t EXTRA_LFS < <(git -C "$W/c" diff --name-only --diff-filter=AM "$SHA" migration \
    | git -C "$W/c" check-attr --stdin filter | awk -F': ' '$3=="lfs"{print $1}')
if [ ${#EXTRA_LFS[@]} -gt 0 ]; then
  tar -C "$W/c" -cf "$D/migration-lfs.tar" -- "${EXTRA_LFS[@]}"
  echo "  ⚠ ${#EXTRA_LFS[@]} git-lfs file(s) added or changed: their bytes are in $D/migration-lfs.tar (the bundle holds pointers)"
fi
if [ ${#EXTRA_SUB[@]} -gt 0 ] || [ ${#EXTRA_LFS[@]} -gt 0 ]; then
  python3 - "$D/migration-extra.json" "${#EXTRA_SUB[@]}" ${EXTRA_SUB[@]+"${EXTRA_SUB[@]}"} -- ${EXTRA_LFS[@]+"${EXTRA_LFS[@]}"} <<'PY'
import json, sys
p, n, *rest = sys.argv[1:]; n = int(n); sub = rest[:n]; lfs = rest[n + 1:]
json.dump({"why": "migration output the git bundle cannot carry (tools/make_bundle.sh)",
           "submodule_changes": {"patch": "migration-submodules.patch", "files": sub} if sub else None,
           "lfs_changes": {"tar": "migration-lfs.tar", "files": lfs} if lfs else None}, open(p, "w"), indent=2)
PY
fi
git -C "$W/c" bundle create -q "$PWD/$D/migration.bundle" "$SHA..migration"
echo "wrote $D/migration.bundle ($(du -h "$D/migration.bundle" | cut -f1))"
# The human-readable cross-check (BACKUP.md). Binary-safe, so verify_backup.sh can
# apply it and compare with the bundle.
git -C "$W/c" diff --binary "$SHA" migration > "$PWD/$D/migration.patch"
echo "wrote $D/migration.patch ($(du -h "$D/migration.patch" | cut -f1))"
