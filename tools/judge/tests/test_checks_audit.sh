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

# An audit of the judge's checks found defects; each fix gets a planted
# case it must catch AND a control it must pass, because a check that refuses everything also "catches"
# every planted case.
#
#   - std compared per translation unit, not against the reference's standards anywhere
#   - zero executables examined is "undetermined", never "failed"
#   - a shell script is not an executable for ldd's purposes
#
#   tools/judge/tests/test_checks_audit.sh
set -uo pipefail
. "$(dirname "$0")/../../lab_env.sh" --locate; cd "$LAB"   # the records root if one is set, else this checkout
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fail=0
check() { if [ "$2" = "$3" ]; then echo "ok    $1"; else echo "FAIL  $1: expected '$3', got '$2'"; fail=1; fi; }

# --- std per TU ------------------------------------------------------------------------------------
std_verdict() {   # $1 = the Bazel side's -std for a.c ; the reference compiles a.c at c11, b.c at gnu11
  mkdir -p "$T/s/judge"
  cat > "$T/s/judge/model.cmake.json" <<'JSON'
{"targets": {"t": {"actions": [
  {"mnemonic": "CppCompile", "arguments": ["-std=c11", "-c", "a.c"]},
  {"mnemonic": "CppCompile", "arguments": ["-std=gnu11", "-c", "b.c"]}]}}}
JSON
  cat > "$T/s/judge/model.bazel.json" <<JSON
{"targets": {"t": {"actions": [
  {"mnemonic": "CppCompile", "arguments": ["-std=$1", "-c", "a.c"]},
  {"mnemonic": "CppCompile", "arguments": ["-std=gnu11", "-c", "b.c"]}]}}}
JSON
  python3 - "$T/s/judge" <<'PY'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("rc", "tools/judge/resolve_checks.py")
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
got = {}
m.check_std(sys.argv[1], lambda c, ok, d, downgrade_to=None: got.update(ok=ok), "v", probe_dir=None)
print({True: "confirmed", False: "elevated", None: "could not run"}[got["ok"]])
PY
}
check "PLANTED: a.c at gnu11 where the reference compiles a.c at c11 elevates (the old check passed it)" \
  "$(std_verdict gnu11)" "elevated"
check "CONTROL: a.c at c11, matching its own reference TU, is confirmed" "$(std_verdict c11)" "confirmed"

# --- ldd evidence ----------------------------------------------------------------------------------
ldd() {   # $1 = capture content ("" for none) ; $2 = what the live probe prints
  rm -rf "$T/d"; mkdir -p "$T/d/judge/live-capture"
  [ -n "$1" ] && printf '%b' "$1" > "$T/d/judge/live-capture/ldd.txt"
  python3 - "$T/d" "$2" <<'PY'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("rc", "tools/judge/resolve_checks.py")
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
m.workspace_usable = lambda ws: True
m.bazel_executables = lambda ws, D=None: (["/x/some-script"], "a bazel-bin scan")
m.as_runner = lambda cwd, *cmd: (0, sys.argv[2])
ok, why = m.ldd_evidence("/ws", sys.argv[1], cache={})
print(ok)
PY
}
ELF_OK='===== /x/a\nfile: ELF 64-bit LSB pie executable, x86-64\n\tlibc.so.6 => /lib/libc.so.6\n'
ELF_MISS='===== /x/a\nfile: ELF 64-bit LSB pie executable, x86-64\n\tlibfoo.so => not found\n'
SCRIPT='===== /x/s\nfile: POSIX shell script, ASCII text executable\n'
check "PLANTED: 0 of 0 live, no capture -> undetermined (None), not failed" \
  "$(ldd '' 'checked=0 missing=0')" "None"
check "CAPTURED: 0 of 0 live, a capture with a resolvable ELF executable -> answered from it (True)" \
  "$(ldd "$ELF_OK" 'checked=0 missing=0')" "True"
check "CONTROL: a capture with an unresolved library still fails (False)" \
  "$(ldd "$ELF_MISS" 'checked=0 missing=0')" "False"
check "CONTROL: a live executable with an unresolved library still fails" \
  "$(ldd '' 'checked=3 missing=1')" "False"
check "CONTROL: live executables all resolved passes" "$(ldd '' 'checked=3 missing=0')" "True"
check "PLANTED: a capture holding only a shell script is not evidence (None)" \
  "$(ldd "$SCRIPT" 'checked=0 missing=0')" "None"

# --- the executable scan filters for ELF BEFORE it truncates ---------------------------------------
scan() {   # $1 = "with-elf" or "no-elf": 3000 executable scripts, and optionally one real ELF binary
  rm -rf "$T/b"; mkdir -p "$T/b/out/deep/x"
  for i in $(seq 1 3000); do printf '#!/bin/sh\n' > "$T/b/out/s$i.sh"; done; chmod +x "$T"/b/out/*.sh
  [ "$1" = with-elf ] && cp /bin/true "$T/b/out/deep/x/realbin"
  ln -s "$T/b/out" "$T/b/bazel-bin"
  python3 - "$T/b" <<'PY'
import importlib.util, subprocess, sys
spec = importlib.util.spec_from_file_location("rc", "tools/judge/resolve_checks.py")
m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
out = subprocess.run(["bash", "-c", m.ELF_SCAN], cwd=sys.argv[1], capture_output=True, text=True).stdout.split()
print(",".join(sorted(p.rsplit("/", 1)[-1] for p in out)) or "none")
PY
}
check "PLANTED: one ELF binary among 3000 executable scripts is found" "$(scan with-elf)" "realbin"
check "CONTROL: 3000 scripts and no ELF binary yield nothing (never a script)" "$(scan no-elf)" "none"

[ "$fail" -eq 0 ] && echo "all pass" || { echo "FAILURES"; exit 1; }
