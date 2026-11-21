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

# EXPLORATORY: judge a skill-arm run's parity against a reference built with a DIFFERENT configuration
# (for example the agent's own CMake options), without touching its primary judge record.
#
#   tools/judge/judge_alt_reference.sh runs/NNN --label LABEL [--primary-args "ARGS"] -- <cmake args...>
#
# --spec/--target (or the run's own target.json) supply the reference's --setup, --configure-cmd and
# build targets, and the primary cmake args for the restore. --primary-args overrides them.
#
# ⚠ Without a spec, --primary-args MUST repeat the target spec's own configure args (default "-G Ninja"). They are what
# the primary reference is re-linked with afterwards; a mismatch links a different store. The tool now
# refuses rather than leaving the wrong reference in place, but it cannot guess the right args, and it
# does not yet support targets whose reference uses --configure-cmd or --setup.
#
# Why: in a pilot run on MySQL the agent migrated a narrower configuration than the lab's default
# reference (-DWITH_ROUTER=OFF -DWITH_UNIT_TESTS=OFF -DWITH_NDB=OFF -DWITH_PACKAGE_FLAGS=OFF). Against
# the default reference almost every error is that choice. The pre-registered measure stays the
# default reference (BASELINE §6); this separates "migrated what it chose, correctly?" from "chose
# the default scope?".
#
# Steps: back up judge/; prepare_reference.sh with the alternative args (its own store, same build dir
# name); judge_parity.sh in the arm's own mode (skill: --config own, no-skill: --config path-identity,
# reusing the run's authored judge-config.json); move the parity outputs to judge/alt-LABEL/; restore judge/;
# re-link the primary reference (store reuse, manifest verified). Writes judge/alt-LABEL/alt.json.
set -uo pipefail
. "$(dirname "$0")/lib.sh"
load_run "${1:?usage: judge_alt_reference.sh runs/NNN --label LABEL [--primary-args ARGS] -- <cmake args>}"; shift
LABEL=""; PRIMARY=""; SPEC=""; TGT=""; EXTRA=()
while [ $# -gt 0 ]; do case "$1" in
  --label) LABEL=$2; shift 2 ;; --primary-args) PRIMARY=$2; shift 2 ;;
  --spec) SPEC=$2; shift 2 ;; --target) TGT=$2; shift 2 ;; --) shift; break ;; *) die "unknown option $1" ;;
esac; done
# Take the primary args and any --setup/--configure-cmd from the TARGET SPEC, so
# a target whose reference needs them (catboost, yugabyte-db, ladybird, alisql) can have an agent-scope
# reference at all, and so the restore re-links the reference the record names rather than a guess.
[ -n "$SPEC" ] || SPEC=$(study_field "$D" spec 2>/dev/null)
[ -n "$TGT" ] || TGT=$(study_field "$D" target 2>/dev/null)
if [ -n "$SPEC" ] && [ -n "$TGT" ] && [ -f "$SPEC" ]; then
  eval "$(python3 - "$SPEC" "$TGT" <<'PYEOF'
import json, shlex, sys
r = json.load(open(sys.argv[1]))["targets"][sys.argv[2]]["reference"]
pre = []
if r.get("setup"): pre += ["--setup", r["setup"]]
if r.get("configure_cmd"): pre += ["--configure-cmd", r["configure_cmd"]]
for t in r.get("build_targets") or []: pre += ["--build-target", t]
print("EXTRA=(" + " ".join(shlex.quote(x) for x in pre) + ")")
print("SPEC_PRIMARY=" + shlex.quote(" ".join(r.get("cmake_args") or [])))
print("SPEC_HAS_ARGS=1")   # the spec was READ; its cmake_args may legitimately be empty
PYEOF
)"
  # ⚠ "the spec passes no cmake args" and "there is no spec" are different, and conflating them
  # sent the restore to `-G Ninja` — a DIFFERENT primary store — for every target whose cmake_args
  # is [] (graphicsgems, jansson, pono). The restore refused both times it happened rather than
  # leaving the wrong reference linked, which is the only reason it was caught.
  [ -n "$PRIMARY" ] || { PRIMARY="$SPEC_PRIMARY"; PRIMARY_FROM_SPEC=${SPEC_HAS_ARGS:-}; }
fi
[ -n "$PRIMARY" ] || [ -n "${PRIMARY_FROM_SPEC:-}" ] || PRIMARY="-G Ninja"
# ⚠ The BUILD DIR must be the one this run was actually judged with, not the spec's default. One run's
# agent mapped `build-cmake` to its generated dir, so verify_run.sh built the reference there and
# recorded it in judge/verify.json `meta.reference_build_dir`; this tool took `build` from the spec,
# produced a THIRD store, and its restore then found a different reference linked than the record
# named (it refused, which is why this was caught). A judge whose build dir is not the name the
# agent's config maps is the 89-spurious-errors trap in RUNBOOK §7 — so an alt reference built in the
# wrong directory is not comparable with the primary result it is meant to be read beside.
JBD=$(python3 -c "
import json
try: print((json.load(open('$OUT/verify.json')).get('meta') or {}).get('reference_build_dir') or '')
except Exception: print('')" 2>/dev/null)
if [ -n "$JBD" ]; then
  EXTRA=(${EXTRA[@]+"${EXTRA[@]}"} --build-dir "$JBD")
  echo "alt reference: building in '$JBD', the build dir this run was judged with" >&2
fi
[[ "$LABEL" =~ ^[a-z0-9-]+$ ]] && [ $# -gt 0 ] || die "--label and cmake args after -- are required"
[ -f "$D/run/finished_at" ] || die "run not finished"
ALT="$OUT/alt-$LABEL"; [ ! -e "$ALT" ] || die "REFUSING: $ALT exists"
BK=$(mktemp -d); trap 'rm -rf "$BK"' EXIT
cp -a "$OUT/." "$BK/"
PRIMARY_ID=$(python3 -c "import json;print(json.load(open('$OUT/reference/reference.json'))['store_id'])" 2>/dev/null || true)
restore(){ find "$OUT" -mindepth 1 -maxdepth 1 ! -name "alt-*" -exec rm -rf {} +; cp -a "$BK/." "$OUT/"
           # shellcheck disable=SC2086
           "$LAB/tools/judge/prepare_reference.sh" "$D" ${EXTRA[@]+"${EXTRA[@]}"} -- $PRIMARY > /dev/null || echo "WARNING: primary reference re-link failed" >&2
           # The primary reference MUST be the one the restored record names: a --primary-args mismatch
           # would silently leave a DIFFERENT store linked, and every later judge step would use it.
           got=$("$AS" "$TMPD" -- readlink -f judge/ref 2>/dev/null || true)
           case "$got" in *"ref-$PRIMARY_ID"*) ;; *) die "RESTORE FAILED: judge/ref is $got, not the primary store ref-$PRIMARY_ID. Re-link it with tools/judge/verify_run.sh $D --steps reference before judging again." ;; esac; }
t0=$(date +%s)
"$LAB/tools/judge/prepare_reference.sh" "$D" ${EXTRA[@]+"${EXTRA[@]}"} -- "$@" || { restore; die "alternative reference failed"; }
t1=$(date +%s)
MODE=own; [ "$(tj "$D" arm)" = skill ] || MODE=path-identity
"$LAB/tools/judge/judge_parity.sh" "$D" --config "$MODE" > "$BK.parity.log" 2>&1; prc=$?
if [ $prc -ne 0 ] && ! [ -s "$OUT/diff.$MODE.json" ]; then tail -5 "$BK.parity.log" >&2; restore; die "parity failed against the alternative reference (no diff produced)"; fi
mkdir -p "$ALT.tmp"
for f in reference model.cmake.json model.bazel.json config.own.json config.nosuppress.json config.path-identity.json diff.own.json diff.nosuppress.json diff.path-identity.json summary.json extract_cmake.log; do
  [ -e "$OUT/$f" ] && cp -a "$OUT/$f" "$ALT.tmp/"
done
mv "$BK.parity.log" "$ALT.tmp/parity.log"
restore
mv "$ALT.tmp" "$ALT"
python3 - "$ALT" "$LABEL" "$prc" "$((t1 - t0))" "$@" <<'PY'
import json, sys, datetime
alt, label, prc, secs, *args = sys.argv[1:]
s = {}
try: s = json.load(open(f"{alt}/summary.json"))
except Exception: pass
json.dump({"label": label, "exploratory": True, "cmake_args": args, "config_mode": s.get("config_mode"), "parity_exit": int(prc), "reference_seconds": int(secs),
           "summary": s, "at": datetime.datetime.now().astimezone().isoformat(timespec="seconds"),
           "_note": "not a pre-registered measure; the primary judge record (judge/verify.json) uses the default reference"},
          open(f"{alt}/alt.json", "w"), indent=2)
print(json.dumps({"label": label, "parity_exit": int(prc), "reference_seconds": int(secs), "variants": s.get("variants")}))
PY
