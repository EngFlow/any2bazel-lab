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

# Restore a PARKED run from holding so it can be judged, then release it (--release).
#
#   tools/runner/from_holding.sh runs/NNN-slug
#
# WHY. `park_run.sh` moves a finished-but-unjudged run to holding so the next launch is
# not blocked on judging it. But `tools/judge/lib.sh` refuses any run carrying `moved_after_run`:
# before parking existed, "in holding" meant "already judged", and re-judging one once overwrote an early
# run's judge.log with an error. So a parked run could be held and never judged — park_run.sh even
# printed "judge it later: verify_run.sh <run>", an instruction that did not work. This is the
# missing half.
#
# The refusal it relaxes is a real protection, so this narrows rather than removes it:
#
#   - it restores ONLY a run whose judge/parked.json says `verification: pending`. A run that was
#     judged before being held is refused, which is exactly the case lib.sh exists to protect.
#   - it refuses if the runner-side paths already exist, so it can never overwrite a live run.
#   - it LEAVES the holding copy in place. Nothing is moved; the copy is authoritative until the run
#     is parked again, so an interrupted restore loses nothing.
#
# After judging, run `from_holding.sh --release`: the holding copy was kept and is authoritative. (Re-running
# park_run.sh instead rewrote parked.json back to `pending` over a judged run; a review found this.)
set -uo pipefail
. "$(dirname "$0")/../lab_env.sh" || exit 1   # to the records root, wherever this was started (tools/lab_env.sh)
LAB=$PWD
. tools/runner/paths.sh
AS=tools/runner/as_runner.sh

RELEASE=""; REJUDGE=""
[ "${1:-}" = --release ] && { RELEASE=1; shift; }
# --rejudge REASON: restore a run that was ALREADY judged, because a judge step is known to have been
# wrong or missing for it (one run: the smoke fallback's condition was narrower than the study's
# rule, so blender's smoke never ran). The reason is recorded in run/target.json and in
# judge/rejudges.jsonl; the prior judge record stays in git history, and verify_run.sh records nothing
# from a failed step, which is what the overwritten judge.log lacked.
[ "${1:-}" = --rejudge ] && { REJUDGE="${2:?--rejudge needs a reason}"; shift 2; }
D="${1:?usage: from_holding.sh [--release | --rejudge REASON] runs/NNN-slug}"; D="${D%/}"
J="$D/run/target.json"; [ -f "$J" ] || { echo "no $J" >&2; exit 1; }
NNN=$(basename "$D" | cut -c1-3)
H="$HOLDING/$NNN"
[ -d "$H" ] || { echo "REFUSING: $H does not exist — this run is not in holding" >&2; exit 1; }

# --release: the judging is done, so drop the restored working copy. The holding copy was never
# moved, so this DELETES rather than copies — there is nothing to lose and nothing to verify.
# ⚠ Two passes, from opposite sides. Judging rebuilds with Bazel, and files a container made are
# owned by a subuid the host owner cannot touch; the directory holding them is owner-owned, so
# container-root cannot unlink it either. Contents from inside, directory from outside.
if [ -n "$RELEASE" ]; then
  WS=$(python3 -c "import json;print(json.load(open('$J'))['workspace'])")
  TMPD=$(python3 -c "import json;print(json.load(open('$J'))['tmpdir'])")
  REPO=$(basename "$WS"); SLUG=$(ls "$H/claude-project" 2>/dev/null | head -1)
  echo "=== releasing run $NNN's working copy (holding keeps the authoritative one)"
  for p in "$RUNNER_WS/$NNN" "$TMPD"; do
    [ -e "$p" ] || continue
    "$AS" "$p" -- bash -c 'chmod -R u+rwX . 2>/dev/null; find . -mindepth 1 -delete' 2>/dev/null || true
    rm -rf "$p" 2>/dev/null
    [ -e "$p" ] && echo "  still present: $p (may hold container-owned files)" || echo "  removed $p"
  done
  [ -n "$SLUG" ] && "$AS" "$RUNNER_PROJECTS" -- rm -rf -- "$SLUG" 2>/dev/null
  python3 - "$J" "$H" <<'PY'
import json, sys
p, h = sys.argv[1:]; d = json.load(open(p))
d.pop("restored_from_holding", None)
d["moved_after_run"] = {"to": h + "/{workspace,workspace-siblings,tmp,claude-project}",
                        "why": "judged and released; see tools/runner/from_holding.sh --release"}
json.dump(d, open(p, "w"), indent=2)
PY
  rm -f "$D/target" 2>/dev/null; ln -sfn "$H/workspace/$REPO" "$D/target"
  echo "run $NNN released; judging is complete and holding is authoritative."
  exit 0
fi

# Only a PARKED run, unless --rejudge names why. This is the whole safety argument for relaxing lib.sh's refusal.
if [ -n "$REJUDGE" ]; then
  [ -f "$D/judge/verify.json" ] || { echo "REFUSING: --rejudge is for a judged run; $D has no judge/verify.json" >&2; exit 1; }
  git diff --quiet HEAD -- "$D/judge" || { echo "REFUSING: $D/judge has uncommitted changes; commit the prior record first" >&2; exit 1; }
else
python3 - "$D" <<'PY' || exit 1
import json, os, sys
D = sys.argv[1]
p = os.path.join(D, "judge", "parked.json")
if not os.path.exists(p):
    sys.exit(f"REFUSING: {D} has no judge/parked.json, so it was not parked — it was held after "
             f"judging. Restoring it risks overwriting a verified judge record (tools/judge/lib.sh).")
if json.load(open(p)).get("verification") != "pending":
    sys.exit(f"REFUSING: {D}'s judge/parked.json does not say verification: pending; it has already "
             f"been judged.")
PY
fi

WS=$(python3 -c "import json;print(json.load(open('$J'))['workspace'])")
TMPD=$(python3 -c "import json;print(json.load(open('$J'))['tmpdir'])")
REPO=$(basename "$WS")
SLUG=$(ls "$H/claude-project" 2>/dev/null | head -1)

for p in "$WS" "$TMPD"; do
  if "$AS" /home/runner -- test -e "$p" 2>/dev/null; then
    echo "REFUSING: $p already exists — a live run may be using it" >&2; exit 1
  fi
done

echo "=== restoring run $NNN from $H (the holding copy is KEPT)"
# ⚠ The per-run directories are made by the OWNER, not by runner: /home/runner/{w,t} are
# owner-owned and mode 3710 (traverse-only), so `mkdir` as runner fails with EACCES. new_run.sh
# creates them exactly this way, and to_holding.sh rmdir's them as the owner too.
install -d -m 2770 "$RUNNER_WS/$NNN" "$TMPD" || { echo "could not create the run directories" >&2; exit 1; }
# ⚠ --no-same-owner on EVERY stream. The holding copy is owner-owned (uid 1000), and extracting it
# through as_runner's user namespace wrote the files as uid 166535 — neither runner nor anything git
# will accept. git then refused the restored tree with "detected dubious ownership", and the coding
# step's "deleted CMake files: []" came from a git command that had FAILED, not from a tree with
# nothing deleted. A live run's workspace is runner-owned; a restored one must look the same.
tar -cf - -C "$H/workspace" -- "$REPO" | "$AS" "$RUNNER_WS/$NNN" -- tar --no-same-owner --no-same-permissions -xf -
echo "  workspace -> $WS"
if [ -d "$H/workspace-siblings" ]; then
  tar -cf - -C "$H/workspace-siblings" . | "$AS" "$RUNNER_WS/$NNN" -- tar --no-same-owner --no-same-permissions -xf -
  echo "  workspace siblings restored"
fi
# --no-same-owner/--no-same-permissions: the tarball records the OWNER's uid, and runner cannot
# restore that onto the top-level directory. Without these tar reports "Cannot change ownership to
# uid 1000" and exits nonzero even though every entry extracted correctly.
tar -cf - -C "$H/tmp" . | "$AS" "$TMPD" -- tar --no-same-owner --no-same-permissions -xf -
thave=$("$AS" "$TMPD" -- find . 2>/dev/null | wc -l)
twant=$(cd "$H/tmp" && find . | wc -l)
[ "$thave" -eq "$twant" ] || { echo "REFUSING: tmpdir restored $thave entries, holding has $twant" >&2; exit 1; }
echo "  tmpdir    -> $TMPD ($thave entries match)"
if [ -n "$SLUG" ] && [ -d "$H/claude-project/$SLUG" ]; then
  # ⚠ `--` before the slug: Claude Code's project directory names begin with a dash
  # (-home-runner-w-055-OpenTTD), and without it tar read the name as options and failed with
  # "invalid option -- 'e'" while the script still printed success. The count check below caught it.
  tar -cf - -C "$H/claude-project" -- "$SLUG" | "$AS" "$RUNNER_PROJECTS" -- tar --no-same-owner --no-same-permissions -xf -
  echo "  claude-project restored ($SLUG)"
fi

# Count check, the same way to_holding.sh proves its own copies.
have=$("$AS" "$WS" -- find . 2>/dev/null | wc -l)
want=$(cd "$H/workspace/$REPO" && find . | wc -l)
[ "$have" -eq "$want" ] || { echo "REFUSING: workspace restored $have entries, holding has $want" >&2; exit 1; }
echo "  verified: $have entries match the holding copy"
# The count says the files are there; this says git will accept them. The count alone did not catch
# the ownership fault, which is exactly why this check exists beside it.
if ! "$AS" "$WS" -- git status --porcelain >/dev/null 2>&1; then
  echo "REFUSING: git will not operate in the restored tree (ownership?). Judging would silently" >&2
  echo "  report an empty deleted-files list from a failed git command:" >&2
  "$AS" "$WS" -- git status --porcelain 2>&1 | head -3 >&2
  exit 1
fi
echo "  git accepts the restored tree"

# Drop `moved_after_run` so tools/judge/lib.sh will load the run. --release puts it back.
python3 - "$J" "$REJUDGE" <<'PY'
import json, sys
p = sys.argv[1]; d = json.load(open(p))
d.pop("moved_after_run", None)
d["restored_from_holding"] = {
    "why": "parked but not yet judged; restored by tools/runner/from_holding.sh so verify_run.sh "
           "can judge it. The holding copy was kept and is authoritative; release the working copy with from_holding.sh --release.",
}
if sys.argv[2]:
    import datetime, os
    with open(os.path.join(os.path.dirname(os.path.dirname(p)), "judge", "rejudges.jsonl"), "a") as w:
        w.write(json.dumps({"at": datetime.datetime.now().astimezone().isoformat(timespec="seconds"), "why": sys.argv[2]}) + "\n")
    d["restored_from_holding"] = {"why": "re-judge (from_holding.sh --rejudge): " + sys.argv[2] +
                                  " The holding copy was kept and is authoritative; release with from_holding.sh --release."}
json.dump(d, open(p, "w"), indent=2)
PY
rm -f "$D/target" 2>/dev/null
ln -sfn "$WS" "$D/target"

echo
echo "run $NNN restored. Judge it, then release it (not park_run.sh, which would mark it unjudged again):"
echo "  tools/judge/verify_run.sh $D"
echo "  tools/runner/from_holding.sh --release $D"
