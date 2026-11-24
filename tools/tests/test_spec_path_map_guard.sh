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

# spec_path_map.py must REFUSE a spec path_map carrying anything that is not path identity, and must
# print nothing on stdout when it does.
#
#   bash tools/tests/test_spec_path_map_guard.sh
#
# WHY. The spec's path_map is the baseline applied in BOTH arms, written
# from the reference alone before either runs. That makes it the most attractive place to hide a
# suppression: judge_parity.sh refuses a define, flag or link suppression in an authored config, but
# a path_map that carried one would apply to both arms at once and would have been written before
# anyone could see what it hides. The guard is the only thing standing there, and it had never been
# observed firing.
#
# Both halves matter and are asserted separately:
#   - it must exit non-zero on a bad map, and
#   - stdout must be EMPTY, because judge_parity.sh splices this command's stdout into the config it
#     hands the differ. A guard that shouted on stderr while still printing the map would be worse
#     than no guard: the caller would use the smuggled suppression and the warning would scroll past.
set -uo pipefail
cd "$(dirname "$0")/../.."
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fail=0

spec() {  # spec <file> <json-for-path_map>
  python3 -c "import json,sys; json.dump({'targets': {'TT': {'path_map': json.loads(sys.argv[2])}}}, open(sys.argv[1],'w'))" "$1" "$2"
}
mkdir -p "$T/run"
printf '{}\n' > "$T/run/target.json"

check_refused() {  # check_refused <label> <path_map json> <expected-substring>
  local label=$1 pm=$2 want=$3 out err rc
  spec "$T/spec.json" "$pm"
  out=$(python3 tools/judge/spec_path_map.py "$T" --spec "$T/spec.json" --target TT 2>"$T/err"); rc=$?
  err=$(cat "$T/err")
  if [ "$rc" -eq 0 ]; then
    echo "FAIL: $label — exited 0; the guard did not fire"; fail=1; return
  fi
  if [ -n "$out" ]; then
    echo "FAIL: $label — it refused (exit $rc) but still printed a map on stdout: $out"; fail=1; return
  fi
  if printf '%s' "$err" | grep -qF -- "$want"; then
    echo "ok: $label — exit $rc, stdout empty, refused"
  else
    echo "FAIL: $label — refused for the wrong reason:"; printf '%s\n' "$err" | tail -2 | sed 's/^/        /'; fail=1
  fi
}

check_refused "a defines suppression"    '{"include_map": [], "defines": ["NDEBUG"]}'        "not path identity"
check_refused "a flags suppression"      '{"source_map": [], "flags": ["-Wall"]}'            "not path identity"
check_refused "a link_flags suppression" '{"target_map": {}, "link_flags": ["-Wl,-z"]}'      "not path identity"
check_refused "exclude_targets"          '{"dep_map": {}, "exclude_targets": ["//x:y"]}'     "not path identity"

# NEGATIVE CONTROL. A map made only of the four allowed keys must be ACCEPTED and printed, or the
# assertions above would pass for a script that refused everything.
spec "$T/spec.json" '{"include_map": [{"from": "build", "to": "@gendir"}], "source_map": [], "target_map": {"a": "b"}, "dep_map": {}}'
out=$(python3 tools/judge/spec_path_map.py "$T" --spec "$T/spec.json" --target TT 2>/dev/null); rc=$?
if [ "$rc" -ne 0 ]; then
  echo "FAIL: negative control — a path-identity-only map was refused (exit $rc)"; fail=1
elif ! printf '%s' "$out" | python3 -c "import json,sys; d=json.load(sys.stdin); sys.exit(0 if d.get('include_map') else 1)"; then
  echo "FAIL: negative control — accepted but did not print the map: $out"; fail=1
else
  echo "ok: negative control — a path-identity-only map is accepted and printed"
fi

[ "$fail" -eq 0 ] && echo "test_spec_path_map_guard: PASS" || echo "test_spec_path_map_guard: FAIL"
exit "$fail"
