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

# Maintain a local copy of the Bazel Central Registry, frozen at least N days in
# the past, for use as --registry=file://<dir>.
#
#   tools/cooldown/refresh_bcr_snapshot.sh [dir] [days]    # defaults: ~/.cache/bcr-snapshot 7
#
# Why: a module version published to the BCR less than N days ago is invisible
# to Bazel builds that use the snapshot. That is a supply-chain cooldown: most
# malicious releases are caught and yanked within days. Archives are still
# downloaded from their upstream URLs, but each is checked against the
# `integrity` hash the registry recorded as of the snapshot, so newer content
# can't be substituted.
#
# Not covered: anything fetched outside the registry (http_archive with a URL
# in MODULE.bazel, curl, git clone), and agents who read bcr.bazel.build
# directly to pick "latest" versions (two early runs did) — those versions won't
# resolve against the snapshot, and the agent will have to adapt.
set -euo pipefail
DIR=${1:-$HOME/.cache/bcr-snapshot}; DAYS=${2:-7}
URL=https://github.com/bazelbuild/bazel-central-registry.git
if [ ! -d "$DIR/.git" ]; then
  git clone -q --shallow-since="$((DAYS + 21)) days ago" --no-checkout "$URL" "$DIR"
else
  git -C "$DIR" fetch -q --shallow-since="$((DAYS + 21)) days ago" origin main
fi
C=$(git -C "$DIR" rev-list -1 --before="$DAYS days ago" origin/main)
[ -n "$C" ] || { echo "no commit older than $DAYS days in fetched history" >&2; exit 1; }
git -C "$DIR" -c advice.detachedHead=false checkout -q --force "$C"
echo "BCR snapshot: $DIR @ ${C:0:12} ($(git -C "$DIR" log -1 --format=%cI "$C"))"
