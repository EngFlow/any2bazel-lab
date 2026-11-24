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

# Park a finished run: capture what only the live workspace can give, then move it to holding —
# WITHOUT judging it. The next run can launch immediately; the analysis happens whenever.
#
#   tools/runner/park_run.sh runs/NNN-slug
#
# WHY. Verification sat between every two launches. Not because analysis had to happen
# then, but because the measures that need the live workspace were taken by judging, and the next run's
# containment check refuses to launch while a finished run's session leftovers are visible. So
# judging became a serial link: nothing could start until the previous run had been fully analysed.
#
# The refusal was never about analysis. It was about CAPTURE: `to_holding.sh` expunges the Bazel
# output base, so `file`/`ldd` on the built executables and `configuration_kept` cannot be retaken.
# This script takes those, verbatim, in seconds — then parks. It is the lab's rule applied to
# scheduling: keep the literal record, digest it as late as possible.
#
# What this DOES NOT do, deliberately:
#   - it does not judge, diff, or classify. `verify_run.sh` still does all of that, later.
#   - it does not mark the run verified. It writes `parked.json` with `verification: pending`, and
#     `build_index.py` shows it as pending, so a parked run can never be mistaken for a judged one.
#   - it does not relax the isolation check. `collect_run.sh` still runs before this.
#
# Proof that parking loses nothing: tools/judge/test_live_capture.sh resolves the checks live,
# captures, DESTROYS the tree, resolves again, and requires identical verdicts. That
# self-test caught a real defect first time through — `pie` silently degraded — which is the whole
# reason it exists.
set -uo pipefail
. "$(dirname "$0")/../lab_env.sh" || exit 1   # to the records root, wherever this was started (tools/lab_env.sh)
LAB=$PWD

FORCE=""
is_force_unmeasured "${1:-}" && { FORCE=--force-unmeasured; shift; }
D="${1:?usage: park_run.sh [--force-unmeasured] runs/NNN-slug}"; D="${D%/}"
[ -f "$D/run/target.json" ] || { echo "no $D/run/target.json" >&2; exit 1; }
[ -f "$D/run/finished_at" ] || { echo "REFUSING: $D has not finished" >&2; exit 1; }
NNN=$(basename "$D" | cut -c1-3)

# ⚠ Parking an ALREADY-JUDGED run is never what you want, and it is silently destructive (it
# happened once). The cycle is park -> from_holding -> verify_run -> from_holding --release; running
# park_run.sh instead of --release at the end rewrites judge/parked.json to `verification: pending`
# on a run that has been judged, and replaces the end-of-run `captured` block with a scan taken
# after the judge's own builds. The index then advertises a judged run as unjudged. Nothing in the
# script noticed, because every other precondition still held.
if [ -f "$D/judge/verify.json" ]; then
  echo "REFUSING: $D has already been judged (judge/verify.json exists)." >&2
  echo "  Parking it again would reset judge/parked.json to 'verification: pending' and overwrite" >&2
  echo "  the end-of-run capture with a post-judge scan. To drop the restored working copy:" >&2
  echo "    tools/runner/from_holding.sh --release $D" >&2
  exit 1
fi

# collect_run.sh's isolation verdict is a precondition, not something parking may skip.
if [ ! -f "$D/run/isolation.json" ]; then
  echo "REFUSING: $D has no run/isolation.json — run tools/runner/collect_run.sh first." >&2
  echo "  Parking removes the workspace from view; the isolation verdict needs it." >&2
  exit 1
fi

# ⚠ The bundle is the AUTHORITATIVE record of the migration (BACKUP.md), and it must be made while
# the tree still exists. Parking is now the step that takes the tree away, so this is where the
# requirement has to be enforced — to_holding.sh never checked, and neither did the first version of
# this script. Holding keeps a copy, so a missing bundle is recoverable rather than fatal; but it
# would be discovered much later, by someone who expected the convention to hold.
if [ ! -f "$D/migration.bundle" ]; then
  # A run that produced no migration has nothing to bundle; only refuse when there IS one.
  # ⚠ Test for the migration's OWN ARTEFACTS, not for `git status` output. The first version of this
  # guard ran `[ -n "$(git status --porcelain)" ]` through a nested `bash -c` string and the
  # substitution did not survive the quoting, so the guard silently passed on a run that had 9
  # modified paths and a MODULE.bazel. Positional args and a plain `test -e` cannot break that way.
  WS=$(python3 -c "import json;print(json.load(open('$D/run/target.json'))['workspace'])" 2>/dev/null)
  if [ -n "$WS" ] && "$LAB/tools/runner/as_runner.sh" /home/runner -- \
       bash -s -- "$WS" <<'HASWORK' 2>/dev/null
ws=$1
[ -d "$ws" ] || exit 1
for f in MODULE.bazel WORKSPACE WORKSPACE.bazel BUILD BUILD.bazel; do
    [ -e "$ws/$f" ] && exit 0
done
exit 1
HASWORK
  then
    echo "REFUSING: $D has uncommitted migration work but no migration.bundle." >&2
    echo "  The bundle is authoritative and needs the live tree, which parking removes:" >&2
    echo "    tools/make_bundle.sh $D && A2B_ONLY_RUN=$(basename "$D") tools/verify_backup.sh" >&2
    exit 1
  fi
  echo "note: no migration.bundle, and the workspace has no migration work to bundle"
fi

# ⚠ And the bundle must VERIFY, not merely exist. Parking takes the tree away
# and leaves the bundle as the record, so a bundle that does not reconstruct-and-agree is worse than
# none: it looks like a backup. The first guard here only checked that the file was present, and one
# run was parked while `verify_backup` was reporting `agree=NO` — because the two commands were chained
# without gating one on the other. The check is cheap with A2B_ONLY_RUN (27 s at tier M).
if [ -f "$D/migration.bundle" ] && [ -z "${A2B_SKIP_BACKUP_CHECK:-}" ]; then
  if ! A2B_ONLY_RUN="$(basename "$D")" "$LAB/tools/verify_backup.sh" >/dev/null 2>&1; then
    echo "REFUSING: $D's backup does not verify (bundle/patch failed or disagree)." >&2
    echo "  Parking would leave an unverified artifact as the only record. Investigate first:" >&2
    echo "    A2B_ONLY_RUN=$(basename "$D") tools/verify_backup.sh" >&2
    echo "  Set A2B_SKIP_BACKUP_CHECK=1 only with a recorded reason." >&2
    exit 1
  fi
fi

echo "=== 1. capture what only the live workspace can give"
python3 "$LAB/tools/judge/capture_live.py" "$D" || { echo "capture failed; NOT parking" >&2; exit 1; }

echo "=== 2. configuration_kept (live-only)"
MF=$(judge_file "$D" measures.json)
if [ -f "$MF" ] && python3 -c "
import json,sys; d=json.load(open(sys.argv[1]))
sys.exit(0 if (d.get('configuration_kept') or {}).get('value') is not None else 1)" "$MF" 2>/dev/null; then
  echo "  already measured; leaving it alone"
else
  python3 "$LAB/tools/judge/run_measures.py" "$D" || {
    echo "  could not measure configuration_kept." >&2
    [ -n "$FORCE" ] || { echo "  NOT parking. Pass --force-unmeasured if this run is genuinely unmeasurable." >&2; exit 1; }
    echo "  --force-unmeasured: parking anyway, and recording that it is missing." >&2; }
fi

echo "=== 3. record the park, so nothing can mistake this for a judged run"
mkdir -p "$D/judge"
python3 - "$D" "$(judge_file "$D" measures.json)" <<'PY'
import json, sys, os, datetime
D, measures = sys.argv[1:]
cap = os.path.join(D, "judge", "live-capture", "manifest.json")
m = json.load(open(cap)) if os.path.exists(cap) else {}
ck = None
if os.path.exists(measures):
    ck = (json.load(open(measures)).get("configuration_kept") or {}).get("value")
json.dump({
  "parked_at": datetime.datetime.now().astimezone().isoformat(),
  "verification": "pending",
  "what_this_means": (
      "This run's live-only evidence has been captured verbatim and the run moved to holding so the "
      "next launch was not blocked on judging it. It has NOT been judged. To judge it: "
      "tools/runner/from_holding.sh restores the tree (judging rebuilds, so it needs one, and "
      "tools/judge/lib.sh refuses any run still marked moved_after_run), then "
      "tools/judge/verify_run.sh, then tools/runner/from_holding.sh --release (RUNBOOK). The probes that cannot be "
      "retaken are in judge/live-capture/."),
  "captured": {"executables": m.get("executables"), "source": m.get("enumeration_source"),
               "usable": m.get("usable"), "why": m.get("why")},
  "configuration_kept": ck,
}, open(os.path.join(D, "judge", "parked.json"), "w"), indent=2)
print(f"  judge/parked.json written (configuration_kept={ck!r}, "
      f"{m.get('executables')} executable(s) captured)")
PY

echo "=== 4. move to holding"
# to_holding.sh's own gate on the measures is satisfied by step 2, or explicitly overridden by the caller.
"$LAB/tools/runner/to_holding.sh" $FORCE "$D" || { echo "to_holding failed" >&2; exit 1; }

echo
echo "parked run $NNN. The next launch is no longer waiting on it."
echo "  judge it later:  tools/runner/from_holding.sh $D   (restore: judging needs the tree)"
echo "                   tools/judge/verify_run.sh  $D"
echo "                   tools/runner/from_holding.sh --release $D   (when done: drops the working copy; holding is authoritative)"
