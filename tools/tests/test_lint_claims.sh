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

# tools/lint_claims.py must catch a planted abstraction and must not fire on a properly cited claim.
# A lint that cannot fail is vacuous (RUNBOOK, "What 'done' means for a tool we measure with", rule 2),
# and one that fires on everything gets switched off, which is the same as not having it.
#
#   tools/tests/test_lint_claims.sh
set -uo pipefail
cd "$(dirname "$0")/../.."
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fail=0
check() { if [ "$2" = "$3" ]; then echo "ok    $1"; else echo "FAIL  $1: expected '$3', got '$2'"; fail=1; fi; }

# --- the planted defect it MUST detect: the exact sentence that started this rule
cat > "$T/planted.md" <<'EOF'
# A document with an abstracted claim

The ten findings were verified by the outer agent.
EOF
python3 tools/lint_claims.py "$T/planted.md" > "$T/out" 2>&1
check "the planted 'verified by the outer agent' is caught" "$?" "1"
check "and it names the line" "$(grep -c 'planted.md:3' "$T/out")" "1"

# --- claims that carry their evidence must pass, each by a different route
cat > "$T/cited.md" <<'EOF'
# A document that cites

The bundle reconstructs and agrees with the patch [ran V0001].
Both arms wrote a comparable config: tools/judge/variant_diffs.sh produced it, verified.
I confirmed the count with `grep -c CMakeLists.txt` over the tree.
The reviewer's claim about basename matching was accepted on reading.
The snapshot ordering is [unverified] and stays that way until a run exercises it.
It would have been confirmed by a run, had one existed.
Counsel 1 argued that the pilot had already validated the pipeline.
EOF
python3 tools/lint_claims.py "$T/cited.md" > "$T/out2" 2>&1
check "every cited or labelled claim passes" "$?" "0"

# --- a path that does NOT exist is not evidence
cat > "$T/bogus.md" <<'EOF'
# A document citing something that isn't there

The measure was verified against runs/999-nonexistent/judge/measures.json.
EOF
python3 tools/lint_claims.py "$T/bogus.md" > /dev/null 2>&1
check "a citation to a nonexistent path is not evidence" "$?" "1"

# --- the cannot-run path must not read as a pass
python3 tools/lint_claims.py "$T/no-such-file.md" > /dev/null 2>&1
check "a missing input fails rather than reporting clean" "$?" "2"

# --- the repo's own scoped documents
python3 tools/lint_claims.py > /dev/null 2>&1
check "the documents in SCOPE are clean" "$?" "0"

[ "$fail" = 0 ] && echo "test_lint_claims: PASS" || { echo "test_lint_claims: FAIL"; exit 1; }
