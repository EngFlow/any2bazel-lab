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

# normalized_away.py reports differences that reach NO parity number. Its two failure modes are
# opposite: missing a difference the differ hid (the whole point), or double-counting one the differ
# already reported (which would inflate a number a report quotes).
#
#   tools/judge/tests/test_normalized_away.sh
set -uo pipefail
. "$(dirname "$0")/../../lab_env.sh" --locate; cd "$LAB"   # the records root if one is set, else this checkout
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fail=0
check() { if [ "$2" = "$3" ]; then echo "ok    $1"; else echo "FAIL  $1: expected '$3', got '$2'"; fail=1; fi; }
q() { python3 -c "import json,sys;print(json.load(open('$1'))$2)"; }

mk() { printf '{"targets":{"t":{"actions":[{"mnemonic":"CppCompile","arguments":%s}]}}}' "$2" > "$1"; }

# --- a planted pair: CMake at -O3, Bazel at -O2 with a warning demoted, and no diff reporting either
mk "$T/o3.json" '["-O3","-c","a.c"]'
mk "$T/o2.json" '["-O2","-Wno-error=sign-compare","-c","a.c"]'
python3 tools/judge/normalized_away.py --models "$T/o3.json" "$T/o2.json" > "$T/p.json"
check "the CMake side's -O3 is reported as normalized away" \
  "$(q "$T/p.json" "['buckets']['ignorable']['-O3']['side']")" "cmake"
check "the Bazel side's -O2 likewise" \
  "$(q "$T/p.json" "['buckets']['ignorable']['-O2']['side']")" "bazel"
check "a -Wno-error= demotion is reported as a tolerated Bazel-side addition" \
  "$(q "$T/p.json" "['buckets']['bazel_only_tolerated']['-Wno-error=sign-compare']['side']")" "bazel"

# --- a token the differ DID report must not be counted again here
mk "$T/a.json" '["-Werror","-O3","-c","a.c"]'
mk "$T/b.json" '["-O2","-c","a.c"]'
cat > "$T/d.json" <<'JSON'
{"discrepancies": [{"kind": "flags_diff", "severity": "error", "cmake_only": ["-Werror"], "bazel_only": []}]}
JSON
python3 tools/judge/normalized_away.py --models "$T/a.json" "$T/b.json" --diff "$T/d.json" > "$T/o.json"
check "a token already reported as a discrepancy is not double-counted" \
  "$(q "$T/o.json" "['buckets'].get('bazel_only_tolerated',{}).get('-Werror') is None and '-Werror' not in json.load(open('$T/o.json'))['buckets'].get('ignorable',{})")" "True"
check "but the optimization difference beside it IS reported" \
  "$(q "$T/o.json" "['buckets']['ignorable']['-O3']['side']")" "cmake"

# --- identical command lines must produce nothing at all
mk "$T/same.json" '["-O2","-c","a.c"]'
python3 tools/judge/normalized_away.py --models "$T/same.json" "$T/same.json" > "$T/s.json"
check "identical sides report no hidden difference" "$(q "$T/s.json" "['summary']")" "{}"

# --- the cannot-run path must not read as 'nothing hidden'
python3 tools/judge/normalized_away.py --models "$T/missing.json" "$T/a.json" > /dev/null 2>&1
check "an unreadable model exits 2, not 0 with an empty report" "$?" "2"

[ "$fail" = 0 ] && echo "test_normalized_away: PASS" || { echo "test_normalized_away: FAIL"; exit 1; }
