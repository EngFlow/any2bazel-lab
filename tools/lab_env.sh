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

# Sourced by a tool that reads or writes records. It puts the tool in the RECORDS ROOT, wherever the
# tool was started from.
#
#   . "$(dirname "$0")/lab_env.sh" || exit 1             # from tools/x.sh
#   . "$(dirname "$0")/../lab_env.sh" || exit 1          # from tools/<dir>/x.sh
#   . "$LAB/tools/lab_env.sh" --locate                   # set LAB only; no cd, never fails
#
# The arrangement. The tools and documents are one repository, and an operator's records (runs/,
# verification/, a study's files) are another directory, the records root (tools/lab_setting.sh). The
# records root holds a link named `tools` to this repository's tools/, which
# `tools/lab_setting.sh --init-records` makes. So inside the records root every path the tools and
# the documents use is what it always was: tools/new_run.sh, runs/NNN-slug, verification/. A tool
# started there finds itself there. A tool started from the tools' own checkout would find no runs
# beside it, and one that creates records would create them in the wrong place; this file sends it to
# the records root instead.
#
# After it:
#   the working directory is the records root (not with --locate)
#   LAB       the records root: $LAB/tools/... and $LAB/runs/... both resolve
#   A2B_LAB   the tools' own checkout, for what lives only there (templates/, lab.local.conf)
#   study_field, judge_file, is_force_unmeasured   functions for reading a run's records by the names
#             the tools write, or by the first lab's names where a record has only those (at the end)
#
# It fails, with the reason, when no records root is set, or when the records root has no `tools` link
# to this checkout. With --locate it does not fail: LAB is then the root the tool was started under,
# which is what a test working on scratch directories wants.
_a2b_t=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)                  # .../tools, as the tool was reached
A2B_LAB=$(cd -P "$_a2b_t" && cd .. && pwd)                            # the checkout that directory is really in
_a2b_root=$(dirname "$_a2b_t")
if [ -f "$_a2b_root/.a2b-records" ]; then
  LAB=$_a2b_root
elif _a2b_r=$("$_a2b_t/lab_setting.sh" records-root 2>/dev/null) && [ "$_a2b_r/tools" -ef "$_a2b_t" ]; then
  LAB=$_a2b_r
elif [ "${1:-}" = --locate ]; then
  LAB=$_a2b_root
else
  if _a2b_r=$("$_a2b_t/lab_setting.sh" records-root); then    # not silenced this time: its message is the reason
    echo "lab_env: the records root $_a2b_r has no \`tools\` link to $A2B_LAB/tools. Make it: $A2B_LAB/tools/lab_setting.sh --init-records $_a2b_r" >&2
  fi
  unset _a2b_t _a2b_root _a2b_r
  return 1
fi
if [ "${1:-}" != --locate ]; then cd "$LAB" || return 1; fi
unset _a2b_t _a2b_root _a2b_r

# --- Names the first lab's records used ---------------------------------------------------------------
# These tools were written inside one lab, and that lab's stored runs carry names taken from its own
# studies and amendments: the key `s01` in run/target.json, the files judge/s02.json and
# judge/tests.a15.json, the flag --force-s02. The tools never WRITE those names. They READ the new name
# first, and the old one where a record has only that, so the first lab's records, and any made with the
# tools before the names changed, still read. These three functions are the only place in the shell
# tools that knows the old names; the Python tools' copy is FIRST_LAB_NAMES in tools/runlib.py. They are
# here because every shell tool that reads a run, tools/judge/lib.sh included, already sources this file.

# study_field RUN FIELD...: a field of the run's study record in run/target.json (key `study`; in the
# first lab's records `s01`), which tools/wave/scaffold.sh writes: spec, target, arm, phase, wave, prep.
# Nothing is printed for a field the run does not have, or a run made without a spec.
#   study_field runs/NNN-slug spec          study_field runs/NNN-slug prep command
study_field(){
  python3 -c '
import json, sys
try:
    t = json.load(open(sys.argv[1]))
except (OSError, ValueError):
    t = {}
v = None
if isinstance(t, dict):
    v = t["study"] if "study" in t else t.get("s01")
for k in sys.argv[2:]:
    v = v.get(k) if isinstance(v, dict) else None
print("" if v is None else (json.dumps(v) if isinstance(v, (dict, list)) else v))' "${1%/}/run/target.json" "${@:2}"
}

# judge_file RUN NAME: the path of the run's judge/NAME. Where that does not exist and the file the
# first lab's records used for it does, that file's path. For reading; a tool that writes names its file.
judge_file(){
  local j="${1%/}/judge" old=""
  case "$2" in
    measures.json)    old=s02.json ;;
    tests.cases.json) old=tests.a15.json ;;
  esac
  if [ -n "$old" ] && [ ! -e "$j/$2" ] && [ -e "$j/$old" ]; then echo "$j/$old"; else echo "$j/$2"; fi
}

# is_force_unmeasured ARG: is ARG the option --force-unmeasured of tools/runner/to_holding.sh and
# park_run.sh? The first lab's name for it, --force-s02, is still taken, and is not advertised.
is_force_unmeasured(){ [ "${1:-}" = --force-unmeasured ] || [ "${1:-}" = --force-s02 ]; }
