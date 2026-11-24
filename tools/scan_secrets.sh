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

# Scan a run for anything that should not be committed. Run before adding a run.
set -uo pipefail
d="${1:?usage: scan_secrets.sh runs/NNN-target}"
# A run named relative to the records root by someone standing elsewhere: work there (tools/lab_env.sh).
. "$(dirname "$0")/lab_env.sh" --locate; { [ -e "$d" ] || [ "${d#/}" != "$d" ] || [ ! -e "$LAB/$d" ] || cd "$LAB"; }
hits=0
while IFS= read -r -d '' f; do      # NUL-separated: an agent may name an artifact with spaces in it
  n=$(grep -coE 'gh[pousr]_[A-Za-z0-9]{30,}|github_pat_[A-Za-z0-9_]{50,}|sk-ant-[A-Za-z0-9-]{20,}|AKIA[0-9A-Z]{16}|-----BEGIN [A-Z ]*PRIVATE KEY' "$f" 2>/dev/null || true)
  [ "${n:-0}" -gt 0 ] && { echo "  CREDENTIAL-SHAPED x$n  $f"; hits=$((hits+1)); }
done < <(find "$d" -type f \( -name '*.jsonl' -o -name '*.json' -o -name '*.txt' -o -name '*.patch' -o -name '*.md' \) -print0)
echo "  home-path occurrences: $(grep -rc '/home/' "$d" 2>/dev/null | awk -F: '{s+=$2} END{print s+0}') (not secrets; scrub only if publishing)"
[ $hits -eq 0 ] && echo "scan_secrets: clean" || { echo "scan_secrets: $hits FILE(S) NEED REVIEW"; exit 1; }
