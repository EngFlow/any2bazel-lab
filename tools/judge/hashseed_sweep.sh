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

# Is a recorded parity verdict stable under Python's hash randomization?
#
#   tools/judge/hashseed_sweep.sh [--seeds N] [--out FILE] [--judge-dir SUB] runs/NNN...
#   --judge-dir SUB: models and configs from runs/NNN/judge/SUB (e.g. alt-agent-scope)
#   --differ variant: run tools/judge/variant_parity.py (best-match variant pairing) instead of diff.py
#
# Why: diff.py's _union_tus pools library TUs with dict.setdefault while iterating a *set* of target
# names, so when one source is compiled into several libraries with different flags, which variant
# gets compared depends on string hash order, i.e. on PYTHONHASHSEED (reported by a MySQL run's agent,
# confirmed in the code at 210b25a). The judge never pinned the seed.
#
# For each run with saved judge models (judge/model.{cmake,bazel}.json) and configs
# (judge/config.*.json), re-runs the pinned diff.py as runner with PYTHONHASHSEED=0..N-1 and compares
# the error/warning counts, and the set of error discrepancies, with the recorded judge/diff.*.json.
# Models are only data here; nothing from a workspace executes.
set -uo pipefail
. "$(dirname "$0")/../lab_env.sh" || exit 1   # to the records root, wherever this was started (tools/lab_env.sh)
. tools/judge/lib.sh
SEEDS=20; OUTF=""; SUB=""; DIFFER=diff
while [ $# -gt 0 ]; do case "$1" in
  --seeds) SEEDS=$2; shift 2 ;; --out) OUTF=$2; shift 2 ;; --judge-dir) SUB=/$2; shift 2 ;; --differ) DIFFER=$2; shift 2 ;; *) break ;;
esac; done
[ $# -ge 1 ] || die "usage: hashseed_sweep.sh [--seeds N] [--out FILE] runs/NNN..."
# One differ for every run swept (lib.sh, REF_DIFFER_SHA): the pinned one, the reference one, or the only one installed.
JSHA=$(ref_judge_sha) || die "no judge commit (message above)"
[ -r "$JUDGE_SRV/$JSHA/scripts/diff.py" ] || die "judge scripts $JSHA not installed: tools/judge/install_judge.sh $JSHA"
export JSHA
W=$RUNNER_TMP/hashseed-sweep
[ ! -e "$W" ] || die "REFUSING: $W exists"
install -d -m 2770 "$W"
tar -C "$JUDGE_SRV/$JSHA" -cf - scripts | "$AS" "$W" -- tar -x
"$AS" "$W" -- bash -c 'cat > variant_parity.py' < tools/judge/variant_parity.py
for D in "$@"; do
  D=${D%/}; n=$(basename "$D")
  [ -f "$D/judge$SUB/model.cmake.json" ] && [ -f "$D/judge$SUB/model.bazel.json" ] || { echo "skip $n: no saved models" >&2; continue; }
  tar -C "$D/judge$SUB" -cf - model.cmake.json model.bazel.json $(cd "$D/judge$SUB" && ls config.*.json) \
    | "$AS" "$W" -- bash -c "mkdir -p 'runs/$n' && tar -x -C 'runs/$n'"
done
RES=$("$AS" "$W" -- python3 - "$SEEDS" "$DIFFER" <<'PY'
import glob, json, os, subprocess, sys, hashlib
seeds = int(sys.argv[1]); differ = sys.argv[2]; res = {}
for r in sorted(glob.glob("runs/*")):
    n = os.path.basename(r); res[n] = {}
    for cfg in sorted(glob.glob(f"{r}/config.*.json")):
        v = os.path.basename(cfg)[len("config."):-len(".json")]
        per = []
        for s in range(seeds):
            cmd = [sys.executable, "scripts/diff.py"] if differ == "diff" else [sys.executable, "variant_parity.py", "scripts"]
            p = subprocess.run(cmd + [f"{r}/model.cmake.json", f"{r}/model.bazel.json", cfg],
                               capture_output=True, text=True, env={**os.environ, "PYTHONHASHSEED": str(s)})
            try:
                d = json.loads(p.stdout)
            except Exception:
                per.append({"seed": s, "parse_error": p.stderr[-300:]}); continue
            errs = sorted(json.dumps(x, sort_keys=True) for x in d.get("discrepancies", []) if x.get("severity") == "error")
            per.append({"seed": s, "errors": d.get("errors"), "warnings": d.get("warnings"),
                        "error_set": hashlib.sha256("\n".join(errs).encode()).hexdigest()[:12]})
        res[n][v] = per
print(json.dumps(res))
PY
)
"$AS" "$W" -- bash -c 'rm -rf scripts runs variant_parity.py'; rmdir "$W"
python3 - "$RES" "${OUTF:-/dev/null}" "$SUB" "$@" <<'PY'
import json, sys, os, hashlib
res = json.loads(sys.argv[1]); outf = sys.argv[2]; sub = sys.argv[3]; runs = sys.argv[4:]
summary = {}
for D in runs:
    D = D.rstrip("/"); n = os.path.basename(D)
    for v, per in res.get(n, {}).items():
        rec = None
        try:
            rd = json.load(open(f"{D}/judge{sub}/diff.{v}.json"))
            errs_r = sorted(json.dumps(x, sort_keys=True) for x in rd.get("discrepancies", []) if x.get("severity") == "error")
            rec = {"errors": rd.get("errors"), "warnings": rd.get("warnings"), "error_set": hashlib.sha256("\n".join(errs_r).encode()).hexdigest()[:12]}
        except Exception:
            pass
        errs = sorted({p.get("errors") for p in per if "errors" in p}, key=lambda x: (x is None, x))
        sets = {p.get("error_set") for p in per if "error_set" in p}
        stable = len(errs) == 1 and len(sets) == 1
        recorded_in_range = rec is not None and rec["errors"] in errs
        same_set = rec is not None and sets == {rec["error_set"]}
        summary.setdefault(n, {})[v] = {"seeds": len(per), "error_counts": errs, "distinct_error_sets": len(sets),
                                        "recorded": rec, "stable": stable, "recorded_seen": recorded_in_range, "same_error_set_as_recorded": same_set}
        flag = "stable" if stable else "UNSTABLE"
        print(f"{n:28s} {v:14s} {flag:8s} errors over seeds {errs} ({len(sets)} distinct error sets); recorded {rec and rec['errors']}"
              + ("" if recorded_in_range or rec is None else "  RECORDED VALUE NOT REPRODUCED")
              + ("  (identical error set)" if same_set else ""))
if outf != "/dev/null":
    json.dump({"judge_sha": os.environ["JSHA"], "summary": summary, "per_seed": res}, open(outf, "w"), indent=1)
PY
