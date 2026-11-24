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

# Shared by tools/judge/*.sh. Sourced, not run. BASELINE.md §5–6, RUNBOOK §7.
#
# Everything that reads a runner workspace or executes project code runs AS
# runner via as_runner.sh. Lab files are unreadable to runner, so scripts are
# piped on stdin and results stream back into runs/NNN/judge/.
# LAB is the records root where one is set (verify_run.sh looks for live runs under it), else the root
# these scripts were started under. No change of directory: the run directory is the caller's argument.
. "$(dirname "${BASH_SOURCE[0]}")/../lab_env.sh" --locate
. "$LAB/tools/runner/paths.sh"
AS="$LAB/tools/runner/as_runner.sh"
JUDGE_SRV=/srv/a2b/judge            # /srv/a2b/judge/<sha>/scripts: pinned differ copies
# The differ that variant_parity.py, normalized_away.py, the hash-seed sweep and the reference self-check
# were written against: they reach into its internals, and a later differ with a different shape fails
# under them (seen with a branch that reworked how variants are paired). Those tools use, in order: the
# study's pinned judge (A2B_JUDGE_SHA, tools/lab_setting.sh); this commit, where it is installed; the
# fallback their caller gives, a run's own skill version. In the skill's main history the differ did not
# change between this commit and the one current when these tools were published.
REF_DIFFER_SHA=210b25a1159039e98640b4c4ece1252daff13c7b
ref_judge_sha(){ local fb=${1:-}; [ -r "$JUDGE_SRV/$REF_DIFFER_SHA/scripts/diff.py" ] && fb=$REF_DIFFER_SHA
                 "$LAB/tools/lab_setting.sh" judge-sha $fb; }

die(){ echo "judge: $*" >&2; exit 1; }
tj(){ python3 -c "import json,sys; d=json.load(open('$1/run/target.json')); v=d.get('$2'); print('' if v is None else v)"; }
load_run(){  # sets D, WS, TMPD, COMMIT, UPSTREAM, SKILL_SHA, JDIR (runner side), OUT (lab side)
  D="${1:?run dir}"; D="${D%/}"
  # A run named as runs/NNN-slug by someone standing somewhere else, such as the tools' own checkout:
  # it is in the records root, so work there.
  if [ ! -f "$D/run/target.json" ] && [ "${D#/}" = "$D" ] && [ -f "$LAB/$D/run/target.json" ]; then cd "$LAB" || die "cannot enter $LAB"; fi
  [ -f "$D/run/target.json" ] || die "no $D/run/target.json"
  WS=$(tj "$D" workspace); TMPD=$(tj "$D" tmpdir); COMMIT=$(tj "$D" commit)
  # The Bazel release the run's agent was given, for a run made before as_runner.sh kept one per run.
  local _bz; _bz=$(python3 -c "import json,sys; print((json.load(open(sys.argv[1])).get('agent_env') or {}).get('USE_BAZEL_VERSION') or '')" "$D/run/target.json" 2>/dev/null)
  [ -z "$_bz" ] || [ -n "${A2B_USE_BAZEL_VERSION:-}" ] || export A2B_USE_BAZEL_VERSION=$_bz
  UPSTREAM=$(tj "$D" upstream); SKILL_SHA=$(tj "$D" skill_sha)
  [[ "$WS" == "$RUNNER_WS"/* ]] || die "$D: workspace $WS is not a live runner workspace (moved to holding?)"
  [ -f "$D/run/target.json" ] && python3 -c "import json,sys; sys.exit(0 if 'moved_after_run' not in json.load(open('$D/run/target.json')) else 1)" \
    || die "$D was moved to holding (run/target.json moved_after_run); its judge record stays as verified. ⚠ A re-judge after holding once overwrote a run's judge.log with an error"
  [ -n "$TMPD" ] || die "$D: no tmpdir in target.json"
  JDIR="$TMPD/judge"; OUT="$LAB/$D/judge"; mkdir -p "$OUT"
}
# Stream a runner-side directory's contents into a lab directory.
pull(){ "$AS" "$1" -- tar -cf - . | tar -x -C "$2"; }

# ref_steps_missing RC SETUP CONFCMD AS_RUNNER_EXIT: print what a reference build did NOT report, or
# nothing if every step it was meant to run reported. The build
# script prints one `step=code` line per step, and the old test only looked for lines that were present
# and non-zero, so a container that never started (RC empty) or a build killed mid-way (no `build=`
# line) passed, and the record was written: a reference that never finished became the yardstick, and
# with `ctest: null` the tests verdict downstream read "pass".
ref_steps_missing(){
  local rc=$1 setup=$2 confcmd=$3 arc=$4 want="clone configure build" s miss=""
  [ -n "$setup" ] && want="$want setup"
  [ -n "$confcmd" ] && want="$want configure_cmd"
  for s in $want; do printf '%s\n' "$rc" | grep -qE "^$s=[0-9]+$" || miss="$miss $s"; done
  [ -n "$miss" ] && echo "no result reported for:$miss"
  [ "$arc" = 0 ] || echo "the build script itself exited $arc (container or runner failure)"
}

