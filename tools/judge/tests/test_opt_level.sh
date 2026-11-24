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

# opt_level.py exists because the pinned differ is BLIND to -O and -g. A tool that replaces a blind
# spot has to be shown to see: it must detect a planted difference and read each side's level, and
# fail loudly rather than reporting "same" when it cannot read a model.
#
#   tools/judge/tests/test_opt_level.sh
set -uo pipefail
. "$(dirname "$0")/../../lab_env.sh" --locate; cd "$LAB"   # the records root if one is set, else this checkout
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fail=0
check() { if [ "$2" = "$3" ]; then echo "ok    $1"; else echo "FAIL  $1: expected '$3', got '$2'"; fail=1; fi; }
q() { python3 -c "import json;print(json.load(open('$1'))$2)"; }

# --- a planted difference must be detected, and its absence must not
cat > "$T/a.json" <<'EOF'
{"targets": {"t": {"actions": [{"mnemonic": "CppCompile", "arguments": ["-O2", "-g", "-c", "a.c"]}]}}}
EOF
cat > "$T/same.json" <<'EOF'
{"targets": {"t": {"actions": [{"mnemonic": "CppCompile", "arguments": ["-O2", "-g", "-c", "a.c"]}]}}}
EOF
cat > "$T/planted.json" <<'EOF'
{"targets": {"t": {"actions": [{"mnemonic": "CppCompile", "arguments": ["-O0", "-g", "-c", "a.c"]}]}}}
EOF
check "identical sides report no difference" \
  "$(python3 tools/judge/opt_level.py --models "$T/a.json" "$T/same.json" | python3 -c "import json,sys;print(json.load(sys.stdin)['differs'])")" "False"
check "a planted -O2 -> -O0 is detected" \
  "$(python3 tools/judge/opt_level.py --models "$T/a.json" "$T/planted.json" | python3 -c "import json,sys;print(json.load(sys.stdin)['differs'])")" "True"
python3 tools/judge/opt_level.py --models "$T/a.json" "$T/planted.json" > "$T/p.json"
check "and each side's level is read: the first" "$(q "$T/p.json" "['cmake_dominant_opt']")" "-O2"
check "and the second" "$(q "$T/p.json" "['bazel_dominant_opt']")" "-O0"
check "and the pair is called uniform on both sides and different" "$(q "$T/p.json" "['uniform_and_different']")" "True"

# --- the compiler's own rule: the last -O wins, so a tool must not report an overridden flag
cat > "$T/last.json" <<'EOF'
{"targets": {"t": {"actions": [{"mnemonic": "CppCompile", "arguments": ["-O2", "-O0", "-c", "a.c"]}]}}}
EOF
check "the last -O wins, as it does for the compiler" \
  "$(python3 tools/judge/opt_level.py --models "$T/last.json" "$T/last.json" | python3 -c "import json,sys;print(json.load(sys.stdin)['cmake_dominant_opt'])")" "-O0"

# --- non-compile actions must not be counted
cat > "$T/link.json" <<'EOF'
{"targets": {"t": {"actions": [{"mnemonic": "CppLink", "arguments": ["-O2", "-o", "a.out"]}]}}}
EOF
check "a link action is not a compile action" \
  "$(python3 tools/judge/opt_level.py --models "$T/link.json" "$T/link.json" | python3 -c "import json,sys;print(json.load(sys.stdin)['cmake']['actions'])")" "0"

# --- the cannot-run path must not read as a pass
python3 tools/judge/opt_level.py --models "$T/missing.json" "$T/a.json" > /dev/null 2>&1
check "an unreadable model exits 2, not 0 with 'same'" "$?" "2"

[ "$fail" = 0 ] && echo "test_opt_level: PASS" || { echo "test_opt_level: FAIL"; exit 1; }
