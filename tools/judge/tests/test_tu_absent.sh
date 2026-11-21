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

# A rule the first lab added by an amendment to a pre-registration:
# `tu-absent` is STRUCTURAL when every absent translation unit is a
# dependency's source that the Bazel side obtains as an external module AT THE SAME VERSION.
#
# This is the lab's only DOWNGRADING check, so its dangerous failure is the opposite of the others':
# it could make a real behavioral difference look structural. Every way it must refuse is planted.
#
#   tools/judge/tests/test_tu_absent.sh
set -uo pipefail
. "$(dirname "$0")/../../lab_env.sh" --locate; cd "$LAB"   # the records root if one is set, else this checkout
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fail=0
check() { if [ "$2" = "$3" ]; then echo "ok    $1"; else echo "FAIL  $1: expected '$3', got '$2'"; fail=1; fi; }

# --- a synthetic run, so every refusal can be planted ---------------------------------------------
mk() {  # mk <dir> <absent tu> <patch bazel_dep line> <cmake FetchContent version>
  rm -rf "$1"; mkdir -p "$1/judge" "$1/run" "$1/target"
  echo '{"upstream":"u","commit":"c","arm":"skill","workspace":"/nonexistent"}' > "$1/run/target.json"
  cat > "$1/judge/diff.v.json" <<JSON
{"errors": 1, "discrepancies": [{"kind": "missing_tu", "severity": "error", "target": "<libraries>",
 "tu": "$2", "detail": "source compiled in cmake but not bazel"}]}
JSON
  cat > "$1/judge/causes.v.json" <<'JSON'
{"run": "x", "variant": "v", "errors": 1,
 "causes": [{"cause": "tu-absent", "title": "sources not compiled at all", "class": "behavioral",
             "why": "code in the reference build that the migration does not build",
             "avoidability": "choice", "errors": 1, "tokens": {}, "sides": [], "examples": []}],
 "by_class": {"behavioral": 1}}
JSON
  printf '%s\n' "$3" > "$1/migration.patch"
  cat > "$1/target/CMakeLists.txt" <<CM
FetchContent_Declare(
  fmt
  GIT_REPOSITORY https://github.com/fmtlib/fmt
  GIT_TAG 1be298e1bd68957e4cd352e1f676f00e07dcfb57 # $4
)
CM
}
after() { python3 -c "
import json;print(json.load(open('$1'))['checks']['tu-absent']['class_after'])"; }

DEP='bazel_dep(name = "fmt", version = "12.2.0")'

# 1. the good case, synthetically: fetched source, module declared, versions equal
mk "$T/good" "build/_deps/fmt-src/src/format.cc" "$DEP" "12.2.0"
python3 tools/judge/resolve_checks.py "$T/good" --variant v --out "$T/good.json" > /dev/null 2>&1
check "a fetched source with a matching module downgrades" "$(after "$T/good.json")" "structural"

# 2. VERSION MISMATCH must refuse
mk "$T/vers" "build/_deps/fmt-src/src/format.cc" "$DEP" "11.0.0"
python3 tools/judge/resolve_checks.py "$T/vers" --variant v --out "$T/vers.json" > /dev/null 2>&1
check "a version mismatch does NOT downgrade" "$(after "$T/vers.json")" "behavioral"

# 3. NO MODULE DECLARED must refuse
mk "$T/nomod" "build/_deps/fmt-src/src/format.cc" "# no bazel_dep here" "12.2.0"
python3 tools/judge/resolve_checks.py "$T/nomod" --variant v --out "$T/nomod.json" > /dev/null 2>&1
check "an undeclared dependency does NOT downgrade" "$(after "$T/nomod.json")" "behavioral"

# 4. THE PROJECT'S OWN SOURCE must refuse — the case the amendment exists to keep behavioral
mk "$T/own" "src/engine/solver.cpp" "$DEP" "12.2.0"
python3 tools/judge/resolve_checks.py "$T/own" --variant v --out "$T/own.json" > /dev/null 2>&1
check "the project's own absent source does NOT downgrade" "$(after "$T/own.json")" "behavioral"
check "and says so plainly" \
  "$(python3 -c "
import json
print('own code' in json.load(open('$T/own.json'))['checks']['tu-absent']['detail'])")" "True"

# 5. ONE own source among fetched ones must refuse: "every absent TU" means every one
mk "$T/mixed" "build/_deps/fmt-src/src/format.cc" "$DEP" "12.2.0"
python3 - "$T/mixed/judge/diff.v.json" <<'PY'
import json, sys
p = sys.argv[1]; d = json.load(open(p))
d["discrepancies"].append({"kind": "missing_tu", "severity": "error", "target": "<libraries>",
                           "tu": "src/engine/solver.cpp"})
json.dump(d, open(p, "w"))
PY
python3 tools/judge/resolve_checks.py "$T/mixed" --variant v --out "$T/mixed.json" > /dev/null 2>&1
check "one own source among fetched ones does NOT downgrade" "$(after "$T/mixed.json")" "behavioral"

# 6. the cannot-run path must not downgrade either
mk "$T/nodiff" "build/_deps/fmt-src/src/format.cc" "$DEP" "12.2.0"
rm "$T/nodiff/judge/diff.v.json"
python3 tools/judge/resolve_checks.py "$T/nodiff" --variant v --out "$T/nodiff.json" > /dev/null 2>&1
check "an unreadable diff leaves the cause behavioral" "$(after "$T/nodiff.json")" "behavioral"

# --- the holding guard: a verdict measured while the workspace was live must survive a re-resolve
# Found by that amendment's own sweep: re-resolving held runs would have replaced `confirmed` with "could not
# run" on 22 recorded tables across seven runs, destroying measurements that cannot be retaken.
mk "$T/held" "build/_deps/fmt-src/src/format.cc" "$DEP" "12.2.0"
python3 tools/judge/resolve_checks.py "$T/held" --variant v --out "$T/held/judge/checks.v.json" > /dev/null 2>&1
python3 - "$T/held/judge/checks.v.json" <<'PY'
import json, sys
p = sys.argv[1]; d = json.load(open(p))
d["checks"]["pie"] = {"ran": True, "passed": True, "detail": "32/32 measured while live",
                      "class_before": "structural", "class_after": "structural", "verdict": "confirmed"}
json.dump(d, open(p, "w"))
PY
python3 tools/judge/resolve_checks.py "$T/held" --variant v --out "$T/held/judge/checks.v.json" > /dev/null 2>&1
check "a live-measured verdict survives a re-resolve on a held run" \
  "$(python3 -c "
import json;print(json.load(open('$T/held/judge/checks.v.json'))['checks']['pie']['verdict'])")" "confirmed"
check "and is labelled as kept rather than re-measured" \
  "$(python3 -c "
import json;d=json.load(open('$T/held/judge/checks.v.json'));print('pie' in (d.get('kept_from_recorded_run') or []))")" "True"
check "--force still overwrites, for when it is meant" \
  "$(python3 tools/judge/resolve_checks.py "$T/held" --variant v --out "$T/held/judge/checks.v.json" --force > /dev/null 2>&1; python3 -c "
import json;print(json.load(open('$T/held/judge/checks.v.json'))['checks']['pie']['ran'])")" "False"

[ "$fail" = 0 ] && echo "test_tu_absent: PASS" || { echo "test_tu_absent: FAIL"; exit 1; }
