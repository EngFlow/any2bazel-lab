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

# Prove the judge works at a target's scale BEFORE any run relies on it: extract the reference's CMake
# model with the pinned judge scripts and diff it against itself. Anything but converged with 0
# errors means the judge is broken for this target. Records how long and how much memory it took.
#
#   tools/judge/selfcheck_reference.sh runs/NNN [--out FILE]
#   tools/judge/selfcheck_reference.sh --store STORE_ID --build-dir B --out FILE   # a store directly (e.g. a held run's)
#
# Runs as runner in the reference STORE (so, for a container run, inside the target image), in a
# scratch dir beside ref/ that the store's tamper manifest doesn't cover. The pinned judge scripts
# are staged there and deleted afterwards: they must never sit in a run's temp dir before its agent
# has exited, and the store is not findable by an agent (unlistable parent, HMAC name).
# Writes judge/reference/selfcheck.json (or --out).
set -uo pipefail
. "$(dirname "$0")/lib.sh"
if [ "${1:-}" = --store ]; then
  REC=$2; BUILD=$4; OUTF=$6
  # No run to take a skill version from (lib.sh, REF_DIFFER_SHA): the pinned judge, the reference one, or the only one installed.
  SKILL_SHA=$(ref_judge_sha) || die "no judge commit (message above)"
  [[ "$REC" =~ ^[0-9a-f]{24}$ ]] && [ "${3:-}" = --build-dir ] && [ "${5:-}" = --out ] || die "usage: --store ID --build-dir B --out FILE"
else
  load_run "${1:?usage: selfcheck_reference.sh runs/NNN [--out FILE]}"; shift
  OUTF="$OUT/reference/selfcheck.json"
  [ "${1:-}" = --out ] && OUTF=$2
  REC=$(python3 -c "import json;print(json.load(open('$OUT/reference/reference.json'))['store_id'])" 2>/dev/null) \
    || die "no prepared reference for $D (tools/judge/prepare_reference.sh)"
  BUILD=$(python3 -c "import json;print(json.load(open('$OUT/reference/reference.json'))['build_dir'])")
fi
STORE="$RUNNER_TMP/ref-$REC"
# The differ that will judge the run: the lab's pinned one where a study pins one (A2B_JUDGE_SHA), as
# judge_parity.sh takes it; else the run's own skill version.
SKILL_SHA=$("$LAB/tools/lab_setting.sh" judge-sha "$SKILL_SHA") || die "no judge commit (message above)"
[ -r "$JUDGE_SRV/$SKILL_SHA/scripts/diff.py" ] || die "judge scripts $SKILL_SHA not installed"
tar -C "$JUDGE_SRV/$SKILL_SHA" -cf - scripts | "$AS" "$STORE" -- bash -c 'rm -rf selfcheck && mkdir selfcheck && tar -x -C selfcheck' \
  || die "could not stage judge scripts into the store"
RES=$("$AS" "$STORE" -- bash -s -- "$BUILD" <<'SH'
b=$1; S=selfcheck/scripts; o=selfcheck
R=$(realpath ref)
t0=$(date +%s.%N)
# The trace only if the store has one: a spec with `trace: false` (yugabyte-db) builds none, and passing
# the missing path made extract_cmake.py fail, as judge_parity.sh's same call had been fixed not to.
python3 - "$S/extract_cmake.py" "$R/$b" "$R" "$o/model.cmake.json" $([ -f "$R/$b/trace.jsonl" ] && echo "$R/$b/trace.jsonl") > "$o/extract.log" 2>&1 <<'PY'
import resource, runpy, sys
import os
script, *args = sys.argv[1:]
sys.argv = [script] + args
sys.path.insert(0, os.path.dirname(os.path.abspath(script)))   # the judge scripts import their siblings
try:
    runpy.run_path(script, run_name="__main__")
finally:
    print(f"MAXRSS_KB={resource.getrusage(resource.RUSAGE_SELF).ru_maxrss}", file=sys.stderr)
PY
xrc=$?; t1=$(date +%s.%N)
python3 - "$S/diff.py" "$o/model.cmake.json" "$o/model.cmake.json" > "$o/diff.json" 2> "$o/diff.err" <<'PY'
import resource, runpy, sys
import os
script, *args = sys.argv[1:]
sys.argv = [script] + args
sys.path.insert(0, os.path.dirname(os.path.abspath(script)))   # the judge scripts import their siblings
try:
    runpy.run_path(script, run_name="__main__")
finally:
    print(f"MAXRSS_KB={resource.getrusage(resource.RUSAGE_SELF).ru_maxrss}", file=sys.stderr)
PY
drc=$?; t2=$(date +%s.%N)
# Negative control: plant -DA2B_PLANTED_CONTROL into a copy, diff the copy (as the CMake side) against
# the original: the define is then "missing on the Bazel side". A judge that reports nothing here is
# vacuous, however "identical" the self-diff looked.
# The define goes into EVERY compilation of the first source, not only the first action. A project
# that compiles one source into two libraries (a shared and a static one) has two actions for it, and
# the differ compares one of them, chosen by hash order: with the define in one, the control was seen
# about half the time, and a sound judge read FAILED at random (json-c: 5 of 7 attempts).
python3 - "$o/model.cmake.json" "$o/model.planted.json" <<'PY'
import json, sys
m = json.load(open(sys.argv[1]))
def source(a):
    ins = a.get("inputs") or []
    if ins:
        return ins[0]
    args = a.get("arguments") or []
    return args[args.index("-c") + 1] if "-c" in args and args.index("-c") + 1 < len(args) else None
compiles = [a for t in m.get("targets", {}).values() for a in t.get("actions", []) if a.get("mnemonic") == "CppCompile"]
if compiles:
    key = source(compiles[0])
    for a in (compiles if key is None else [a for a in compiles if source(a) == key])[: None if key else 1]:
        a.setdefault("arguments", []).append("-DA2B_PLANTED_CONTROL")
json.dump(m, open(sys.argv[2], "w"))
PY
python3 - "$S/diff.py" "$o/model.planted.json" "$o/model.cmake.json" > "$o/diff.planted.json" 2> "$o/diff.planted.err" <<'PY'
import os, runpy, sys
script, *args = sys.argv[1:]
sys.argv = [script] + args
sys.path.insert(0, os.path.dirname(os.path.abspath(script)))
runpy.run_path(script, run_name="__main__")
PY
python3 - "$o" "$xrc" "$drc" "$t0" "$t1" "$t2" <<'PY'
import json, re, sys, os
o, xrc, drc, t0, t1, t2 = sys.argv[1:]
rss = lambda f: max([int(x) for x in re.findall(r"MAXRSS_KB=(\d+)", open(f, errors="replace").read())] or [0])
out = {"extract_exit": int(xrc), "diff_exit": int(drc), "extract_seconds": round(float(t1) - float(t0), 1),
       "diff_seconds": round(float(t2) - float(t1), 1), "extract_maxrss_mib": round(rss(f"{o}/extract.log") / 1024),
       "diff_maxrss_mib": round(rss(f"{o}/diff.err") / 1024),
       "model_bytes": os.path.getsize(f"{o}/model.cmake.json") if os.path.exists(f"{o}/model.cmake.json") else None}
try:
    m = json.load(open(f"{o}/model.cmake.json")); out["model_counts"] = {k: len(v) for k, v in m.items() if isinstance(v, (list, dict))}
except Exception as e:
    out["model_error"] = str(e)[:200]
try:
    d = json.load(open(f"{o}/diff.json"))
    out["diff"] = {k: d.get(k) for k in ("converged", "summary") if k in d}
    out["errors"] = d.get("errors"); out["warnings"] = d.get("warnings")
except Exception as e:
    out["diff_error"] = str(e)[:200]; out["diff_tail"] = open(f"{o}/diff.err", errors="replace").read()[-600:]
try:
    dp = json.load(open(f"{o}/diff.planted.json"))
    out["control_errors"] = dp.get("errors"); out["control_converged"] = dp.get("converged")
    out["control_detected"] = "A2B_PLANTED_CONTROL" in json.dumps(dp.get("discrepancies", []))
except Exception as e:
    out["control_error"] = str(e)[:200]
print(json.dumps(out))
PY
SH
)
"$AS" "$STORE" -- rm -rf selfcheck
echo "$RES" | tail -1 > "$OUTF"
python3 - "$OUTF" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
ok = (d.get("extract_exit") == 0 and d.get("diff_exit") == 0 and d.get("errors") == 0 and (d.get("diff") or {}).get("converged") is not False
      and d.get("control_detected") is True)
d["verdict"] = "identical" if ok else "FAILED: see the tool errors and diff output"
json.dump(d, open(sys.argv[1], "w"), indent=2)
print(f"selfcheck: {d['verdict']}; extract {d.get('extract_seconds')} s / {d.get('extract_maxrss_mib')} MiB, "
      f"diff {d.get('diff_seconds')} s / {d.get('diff_maxrss_mib')} MiB, errors {d.get('errors')}, planted control detected={d.get('control_detected')} ({d.get('control_errors')} error(s)), model {d.get('model_counts')}")
sys.exit(0 if ok else 1)
PY
