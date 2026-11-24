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

# `configure-check-defines` is decided from the two generated config headers the
# target spec names, instead of defaulting to behavioral.
#
# The rule: structural only when both sides carry the SAME value for the macro — a differing
# `HAVE_*` compiles a different `#ifdef` branch. So the dangerous failure is calling two headers equal
# when they are not, and every way of being unable to tell must stay behavioral.
#
#   tools/judge/tests/test_config_headers.sh
set -uo pipefail
cd "$(dirname "$0")/../../.."
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fail=0
check() { if [ "$2" = "$3" ]; then echo "ok    $1"; else echo "FAIL  $1: expected '$3', got '$2'"; fail=1; fi; }

# --- the value reader, against the shapes CMake and autotools actually emit ----------------------
val() { python3 - "$1" "$2" <<'PY'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("rc", "tools/judge/resolve_checks.py")
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
print(repr(m._macro_value(open(sys.argv[1]).read(), sys.argv[2])))
PY
}
cat > "$T/h.h" <<'H'
/* generated — do not edit */
#define HAVE_EXT_BACKTRACE 1
#define HAVE_BARE
/* #undef HAVE_SYSTEM_TIRPC */
#define HAVE_TRAILING 1 /* a comment */
H
check "a valued define reads its value"      "$(val "$T/h.h" HAVE_EXT_BACKTRACE)" "'1'"
check "a bare define reads as empty"         "$(val "$T/h.h" HAVE_BARE)"          "''"
check "CMake's commented-out undef reads as absent" "$(val "$T/h.h" HAVE_SYSTEM_TIRPC)" "None"
check "a trailing comment is not part of the value" "$(val "$T/h.h" HAVE_TRAILING)" "'1'"
check "an unmentioned macro reads as absent"  "$(val "$T/h.h" HAVE_NOTHING)"      "None"

# --- the check itself, on a synthetic run whose headers and command lines we control ----------------
# ⚠ Rewritten after an audit of the checks. The cause is raised by COMMAND-LINE defines, so
# each side's effective value is its command-line define on that unit, else its header's value. The
# first case below is the rule's "same configuration expressed two ways" — the reference passes
# -DHAVE_EXT_BACKTRACE, the migration defines it in its header — which the header-only check read as
# a difference.
mk() {  # mk <dir> <cmake header body> <bazel header body> <cmake_only token>
  rm -rf "$1"; mkdir -p "$1/judge/reference" "$1/run" "$1/ws" "$1/store/ref"
  cat > "$1/spec.json" <<'JSON'
{"targets": {"X": {"config_headers": [{"cmake": "include/cfg.h", "bazel": "gen/cfg.h"}]}}}
JSON
  cat > "$1/run/target.json" <<JSON
{"upstream":"u","commit":"c","arm":"skill","workspace":"$1/ws","study":{"spec":"$1/spec.json","target":"X"}}
JSON
  echo '{"store_id": "deadbeefdeadbeefdeadbeef"}' > "$1/judge/reference/reference.json"
  mkdir -p "$1/ws/gen" "$1/refroot/include"
  printf '%s\n' "$2" > "$1/refroot/include/cfg.h"
  printf '%s\n' "$3" > "$1/ws/gen/cfg.h"
  cat > "$1/judge/diff.v.json" <<JSON
{"discrepancies": [{"kind": "defines_diff", "severity": "error", "target": "t", "tu": "a.c",
  "cmake_only": ["$4"], "bazel_only": []}]}
JSON
  cat > "$1/judge/causes.v.json" <<'JSON'
{"run": "x", "variant": "v", "errors": 1,
 "causes": [{"cause": "configure-check-defines", "title": "configure checks", "class": "structural",
             "why": "check: structural only when both sides carry the same configuration",
             "avoidability": "choice", "errors": 1,
             "tokens": {"HAVE_EXT_BACKTRACE": 1}, "sides": ["cmake"], "examples": []}],
 "by_class": {"structural": 1}}
JSON
}
run_check() { A2_REFROOT="$1/refroot" python3 - "$1" <<'PY'
import importlib.util, json, os, sys, tempfile
spec = importlib.util.spec_from_file_location("rc", "tools/judge/resolve_checks.py")
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
D = sys.argv[1]
def fake(cwd, *cmd):                       # read files directly; no runner, no container
    if cmd[-1] == "printf a2b-ok":
        return (0, "a2b-ok") if os.path.isdir(cwd) else (1, "")
    if cmd[:2] == ("bash", "-c") and len(cmd) >= 4:
        path = os.path.join(os.environ["A2_REFROOT"] if "ref-" in cwd else cwd, cmd[-1])
        try:
            return 0, open(path).read()
        except OSError:
            return 1, ""
    return 1, ""
m.as_runner = fake
out = tempfile.mktemp(suffix=".json")
sys.argv = ["resolve_checks.py", D, "--variant", "v", "--out", out]
import contextlib, io
with contextlib.redirect_stdout(io.StringIO()):
    m.main()
c = json.load(open(out))["checks"]["configure-check-defines"]
os.unlink(out)
print(f'{c["class_after"]}|{c["verdict"]}')
if os.environ.get("SHOW"): print(c["detail"], file=sys.stderr)
PY
}

mk "$T/moved" '/* no mention */' '#define HAVE_EXT_BACKTRACE 1' 'HAVE_EXT_BACKTRACE'
check "PLANTED: -D on the reference's command line, #define in the migration's header -> structural" \
  "$(run_check "$T/moved")" "structural|confirmed"

mk "$T/diff" '/* no mention */' '/* #undef HAVE_EXT_BACKTRACE */' 'HAVE_EXT_BACKTRACE'
check "CONTROL: the reference defines it and the migration nowhere -> elevated" \
  "$(run_check "$T/diff")" "behavioral|elevated"

mk "$T/vdiff" '/* no mention */' '#define HAVE_EXT_BACKTRACE 0' 'HAVE_EXT_BACKTRACE=1'
check "CONTROL: a differing VALUE is elevated" "$(run_check "$T/vdiff")" "behavioral|elevated"

mk "$T/unreadable" '/* no mention */' '#define HAVE_EXT_BACKTRACE 1' 'HAVE_EXT_BACKTRACE'
rm "$T/unreadable/ws/gen/cfg.h"
check "an unreadable header stays behavioral, never 'equal'" \
  "$(run_check "$T/unreadable")" "behavioral|could not run — cause stays at the stricter class"

mk "$T/both" '/* x */' '/* x */' 'HAVE_EXT_BACKTRACE'
rm "$T/both/ws/gen/cfg.h" "$T/both/refroot/include/cfg.h"
check "PLANTED (message): both unreadable names both, not only 'the reference's'" \
  "$(SHOW=1 run_check "$T/both" 2>&1 >/dev/null | grep -c "the reference's include/cfg.h; the migration's gen/cfg.h")" "1"

mk "$T/capture" '/* no mention */' '#define HAVE_EXT_BACKTRACE 1' 'HAVE_EXT_BACKTRACE'
mkdir -p "$T/capture/judge/live-capture/config-headers/gen"
mv "$T/capture/ws/gen/cfg.h" "$T/capture/judge/live-capture/config-headers/gen/cfg.h"; rm -rf "$T/capture/ws"
check "a parked run is answered from its captured header" "$(run_check "$T/capture")" "structural|confirmed"

mk "$T/nospec" '/* x */' '/* x */' 'HAVE_EXT_BACKTRACE'
python3 -c "import json,sys;json.dump({'targets': {'X': {}}}, open(sys.argv[1], 'w'))" "$T/nospec/spec.json"
check "a spec naming no config_headers stays behavioral" \
  "$(run_check "$T/nospec")" "behavioral|could not run — cause stays at the stricter class"

mk "$T/none" '/* x */' '/* x */' 'HAVE_EXT_BACKTRACE'
python3 -c "import json,sys;json.dump({'targets': {'X': {'config_headers': []}}}, open(sys.argv[1], 'w'))" "$T/none/spec.json"
check "a spec DECLARING no config header decides from the command line alone (elevated here)" \
  "$(run_check "$T/none")" "behavioral|elevated"

[ "$fail" = 0 ] && echo "test_config_headers: PASS" || { echo "test_config_headers: FAIL"; exit 1; }
