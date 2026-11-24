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

# tools/lab_setting.sh: the records root is refused unless it is set, absolute, a directory and
# marked; the environment beats the settings file; the task list defaults to STATUS.md in the root;
# the harness version is refused unless the operator declared one.
# Then tools/loop/heartbeat.sh: it reads live runs from the records root, names the configured task
# list, and still fires with no records root set.
# Everything runs against a scratch settings file and scratch roots; the checkout's own
# lab.local.conf and heartbeat state are never read or written.
set -uo pipefail
LAB=$(cd "$(dirname "$0")/../.." && pwd); S="$LAB/tools/lab_setting.sh"; H="$LAB/tools/loop/heartbeat.sh"; fail=0
ok(){ echo "ok: $1"; }; bad(){ echo "FAIL: $1"; fail=1; }
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export A2B_LAB_CONF="$T/conf"; unset A2B_RECORDS_ROOT A2B_STATUS_FILE
is(){ [ "$2" = "$3" ] && ok "$1" || bad "$1: expected '$3', got '$2'"; }
refuses(){ local what=$1 want=$2; shift 2; local out; out=$("$@" 2>&1) && { bad "$what: accepted"; return; }
           case "$out" in *"$want"*) ok "$what" ;; *) bad "$what: refused, but said '$out'" ;; esac; }

refuses "no setting at all is refused" "no records root is set" "$S" records-root
mkdir "$T/plain"
refuses "an unmarked directory is refused" "is not a records root" env A2B_RECORDS_ROOT="$T/plain" "$S" records-root
refuses "a relative path is refused" "absolute path" env A2B_RECORDS_ROOT=plain "$S" records-root
refuses "a missing directory is refused" "is not a directory" env A2B_RECORDS_ROOT="$T/none" "$S" records-root
refuses "--init-records refuses a relative path" "absolute path" "$S" --init-records rel

"$S" --init-records "$T/rec" >/dev/null && [ -f "$T/rec/.a2b-records" ] && ok "--init-records creates the directory and its marker" || bad "--init-records"
"$S" --init-records "$T/rec" | grep -q "already a records root" && ok "--init-records on an existing root changes nothing" || bad "--init-records twice"
grep -qxF 'runs/*/target' "$T/rec/.gitignore" && grep -qxF 'runs/.alloc.lock' "$T/rec/.gitignore" && [ "$(grep -cxF 'runs/*/target' "$T/rec/.gitignore")" = 1 ] \
  && ok "--init-records ignores a run's workspace link and the allocation lock, once" || bad "--init-records .gitignore: $(tr '\n' '|' < "$T/rec/.gitignore")"
refuses "no launch model set is refused: there is no default" "no model is set" env -u A2B_MODEL "$S" model
if grep -nE 'claude-[a-z]+-[0-9]' "$LAB/tools/lab_setting.sh" >/dev/null; then bad "a model id is built into lab_setting.sh"; else ok "no model id is built into lab_setting.sh"; fi
is "the launch model is a setting" "$(A2B_MODEL=some-model-9 "$S" model)" "some-model-9"
refuses "a model id with a space is refused" "model id with no spaces" env A2B_MODEL="a b" "$S" model
if grep -nE '^MODEL=[a-z]' "$LAB/tools/new_run.sh" >/dev/null; then bad "a model id is built into new_run.sh"; else ok "no model id is built into the launcher"; fi
is "the environment variable sets the root" "$(A2B_RECORDS_ROOT="$T/rec" "$S" records-root)" "$T/rec"
printf '# a comment\n  A2B_RECORDS_ROOT = %s  \n' "$T/rec" > "$T/conf"
is "the settings file sets the root, spaces around = tolerated" "$("$S" records-root)" "$T/rec"
"$S" --init-records "$T/other" >/dev/null
is "the environment beats the settings file" "$(A2B_RECORDS_ROOT="$T/other" "$S" records-root)" "$T/other"
printf 'A2B_RECORDS_ROOT=$(touch %s/EXECUTED)\n' "$T" > "$T/conf"; "$S" records-root >/dev/null 2>&1
[ ! -e "$T/EXECUTED" ] && ok "the settings file is read as text, not executed" || bad "the settings file was executed"

printf 'A2B_RECORDS_ROOT=%s\n' "$T/rec" > "$T/conf"
is "the task list defaults to STATUS.md in the records root" "$("$S" status-file)" "$T/rec/STATUS.md"
printf 'A2B_RECORDS_ROOT=%s\nA2B_STATUS_FILE=notes/TODO.md\n' "$T/rec" > "$T/conf"
is "a relative task list is under the records root" "$("$S" status-file)" "$T/rec/notes/TODO.md"
is "an absolute task list is used as given" "$(A2B_STATUS_FILE=/elsewhere/TODO.md "$S" status-file)" "/elsewhere/TODO.md"

# the harness version: declared by the operator, never built in
: > "$T/conf"; unset A2B_HARNESS A2B_HARNESS_VERSION
refuses "no harness version is refused" "no harness version is set" "$S" harness-version
printf 'A2B_HARNESS_VERSION=\n' > "$T/conf"
refuses "an empty line in the settings file is still unset" "no harness version is set" "$S" harness-version
is "a declared version is printed" "$(A2B_HARNESS_VERSION=2.1.270 "$S" harness-version)" "2.1.270"
refuses "a version that is not a number is refused" "must be a version number" env A2B_HARNESS_VERSION=latest "$S" harness-version
refuses "a harness the tools cannot drive is refused" "only claude-code is implemented" env A2B_HARNESS=other A2B_HARNESS_VERSION=1.0 "$S" harness-version
is "paths.sh carries the declared version" "$(A2B_HARNESS_VERSION=3.4.5 bash -c ". '$LAB/tools/runner/paths.sh'; echo \$RUNNER_CLAUDE_FROZEN")" "3.4.5"
is "paths.sh carries nothing when none is declared" "$(bash -c ". '$LAB/tools/runner/paths.sh'; echo \"[\$RUNNER_CLAUDE_FROZEN]\"")" "[]"
if grep -rnE 'RUNNER_CLAUDE_FROZEN=[0-9]' "$LAB/tools" >/dev/null; then bad "a client version is built into a tool"; else ok "no client version is built into any tool"; fi
printf 'A2B_RECORDS_ROOT=%s\nA2B_STATUS_FILE=notes/TODO.md\n' "$T/rec" > "$T/conf"

# heartbeat.sh, with no wait and its own scratch state
export A2B_HEARTBEAT_STATE="$T/hb"
mkdir -p "$T/rec/runs/007-demo/run" "$T/rec/runs/008-done/run" "$T/rec/notes"
touch "$T/rec/runs/007-demo/run/started_at" "$T/rec/runs/008-done/run/started_at" "$T/rec/runs/008-done/run/finished_at"
out=$("$H" 0 2>&1)
case "$out" in *"live runs:       runs/007-demo"*) ok "heartbeat lists the live run from the records root, and not the finished one" ;; *) bad "heartbeat live runs: $(printf '%s' "$out" | grep 'live runs')" ;; esac
touch "$T/rec/runs/007-demo/run/finished_at"; echo "- next" > "$T/rec/notes/TODO.md"
out=$("$H" 0 2>&1)
if printf '%s' "$out" | grep -q "VERDICT: IDLE"; then
  case "$out" in *"take the next task from $T/rec/notes/TODO.md"*) ok "an idle heartbeat names the configured task list" ;; *) bad "idle heartbeat: $(printf '%s' "$out" | grep VERDICT)" ;; esac
else echo "note: the host is busy (lab processes or containers), so the idle message cannot be seen in this run"; fi
: > "$T/conf"
out=$("$H" 0 2>&1); rc=$?
[ "$rc" -eq 0 ] && case "$out" in *"records root:   NOT SET"*) true ;; *) false ;; esac \
  && ok "with no records root the heartbeat still fires, and says so" || bad "heartbeat without a records root: exit $rc"
case "$out" in *"FIRST ACTION"*) ok "and it still leads with the re-arm instruction" ;; *) bad "no re-arm instruction" ;; esac

# The Bazel each run starts with: a default, or a version and its checksum together.
unset A2B_BAZEL_VERSION A2B_BAZEL_SHA256 A2B_SLICE_MEM_MAX A2B_SLICE_SWAP_MAX A2B_SLICE_CPU_QUOTA A2B_SLICE_TASKS_MAX
: > "$T/conf"
is "bazel-seed: the default is 9.2.0 with its checksum" "$("$S" bazel-seed)" "9.2.0 7668a95db1250f12c40407251e4e203b4ec8bf39bc495d2f485b2d8c99048694"
refuses "a Bazel version without its checksum is refused" "go together" env A2B_BAZEL_VERSION=9.3.2 "$S" bazel-seed
refuses "a checksum without a version is refused" "go together" env A2B_BAZEL_SHA256=$(printf 'a%.0s' $(seq 64)) "$S" bazel-seed
refuses "a checksum that is not 64 hex digits is refused" "64 hex digits" env A2B_BAZEL_VERSION=9.3.2 A2B_BAZEL_SHA256=abc "$S" bazel-seed
printf 'A2B_BAZEL_VERSION=9.3.2\nA2B_BAZEL_SHA256=%s\n' "$(printf 'b%.0s' $(seq 64))" > "$T/conf"
is "bazel-seed: both from the settings file" "$("$S" bazel-seed)" "9.3.2 $(printf 'b%.0s' $(seq 64))"
# paths.sh must not leave an empty checksum behind a refused setting: two empty strings compare equal.
printf 'A2B_BAZEL_VERSION=9.3.2\n' > "$T/conf"
got=$(bash -c '. "$1/tools/runner/paths.sh" 2>/dev/null; printf "%s" "$BAZEL_SEED_SHA256"' _ "$LAB")
[ -n "$got" ] && ! [[ "$got" =~ ^[0-9a-f]{64}$ ]] && ok "paths.sh: a refused seed setting leaves a checksum no file can have" || bad "paths.sh after a refused seed setting: '$got'"

# The caps on all runs together: worked out from the machine, or as set.
: > "$T/conf"
caps(){ A2B_MEMINFO="$T/meminfo" A2B_NPROC=$2 "$S" slice-caps; }
echo "MemTotal:       96363044 kB" > "$T/meminfo"
is "slice-caps: 91 GiB and 32 cores leave 11 GiB and 4 cores" "$(caps x 32)" "80G 8G 2800% 32768"
echo "MemTotal:       16000000 kB" > "$T/meminfo"
is "slice-caps: a 15 GiB, 8-core machine keeps 4 GiB and 2 cores" "$(caps x 8)" "11G 1G 600% 32768"
echo "MemTotal:        4000000 kB" > "$T/meminfo"
is "slice-caps: a machine too small for the reserve still gets a cap of 1G and one core" "$(caps x 2)" "1G 1G 100% 32768"
printf 'A2B_SLICE_MEM_MAX=48G\nA2B_SLICE_CPU_QUOTA=1200%%\n' > "$T/conf"
echo "MemTotal:       96363044 kB" > "$T/meminfo"
is "slice-caps: settings win, and swap follows the memory that was set" "$(caps x 32)" "48G 4G 1200% 32768"
refuses "a memory cap that systemd would not take is refused" "must look like 80G" env A2B_SLICE_MEM_MAX=lots "$S" slice-caps
refuses "a CPU quota without its percent sign is refused" "must look like 2800%" env A2B_SLICE_CPU_QUOTA=28 "$S" slice-caps
out=$(A2B_MEMINFO="$T/meminfo" A2B_NPROC=32 "$LAB/tools/caps/install_slice.sh" --print)
case "$out" in *"MemoryMax=48G"*"MemorySwapMax=4G"*"CPUQuota=1200%"*"TasksMax=32768"*) ok "install_slice.sh --print shows the unit for those settings and installs nothing" ;; *) bad "install_slice.sh --print: $out" ;; esac

# The judge to compare with: the setting, else the caller's run, else the only one installed.
: > "$T/conf"; unset A2B_JUDGE_SHA; export A2B_JUDGE_DIR="$T/judges"
A=$(printf 'a%.0s' $(seq 40)); B=$(printf 'b%.0s' $(seq 40)); C=$(printf 'c%.0s' $(seq 40))
refuses "judge-sha with no judge installed and nothing set is refused" "no judge is installed" "$S" judge-sha
mkdir -p "$T/judges/$A/scripts"
is "judge-sha: the only judge installed" "$("$S" judge-sha)" "$A"
is "judge-sha: a run's own skill version comes before that" "$("$S" judge-sha "$C")" "$C"
mkdir -p "$T/judges/$B/scripts"
refuses "judge-sha with two installed and no run to ask is refused, naming the setting" "A2B_JUDGE_SHA" "$S" judge-sha
is "judge-sha: the setting comes before the run's own" "$(A2B_JUDGE_SHA=$B "$S" judge-sha "$C")" "$B"
refuses "a judge commit that is not 40 hex digits is refused" "40 hex digits" env A2B_JUDGE_SHA=210b25a "$S" judge-sha
unset A2B_JUDGE_DIR

[ "$fail" -eq 0 ] && echo "test_lab_setting: PASS" || echo "test_lab_setting: FAIL"
exit "$fail"
