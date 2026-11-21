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

# Runtime output comparison, reference binaries vs Bazel binaries, as runner.
#
#   tools/judge/compare_runtime.sh runs/NNN --ref-bin REL --bazel-bin REL --cases FILE [--timeout SECS]
#   tools/judge/compare_runtime.sh runs/NNN --pairs FILE --cases FILE [--timeout SECS]
#
#   --ref-bin REL    path relative to the reference build dir   (e.g. pono)
#   --bazel-bin REL  path relative to the workspace             (e.g. bazel-bin/pono)
#   --pairs FILE     many binaries: one "REF_REL<TAB>BAZEL_REL" per line (e.g. all of
#                    graphicsgems' executables); every case runs against every pair
#   --cases FILE     one case per line: the arguments to pass. {ref} expands to the
#                    reference source dir (for sample inputs). '#' lines are comments.
#                    A line "@noargs" runs the binary with no arguments.
#
# Every case runs each binary TWICE, so each outcome is one of three, never two:
#   identical          both sides deterministic, and equal
#   nondeterministic   a side differs from itself (timing, addresses): not a defect
#   DIFFERENT          both deterministic, and unequal: a candidate migration defect
# Output and exit code are both compared. Normalized to '@': the reference and
# workspace dirs, the work dir, and each binary's own directory (a Bazel binary
# resolves into the run's output base, so argv[0] differs by location only).
# stdin is /dev/null (⚠ the harness script itself arrives on stdin; a binary that
# reads stdin would otherwise consume it). Output is capped at 1 MiB per run
# (graphicsgems' Sturm prints unboundedly from an uninitialized loop bound).
#
# Harness controls (RUNBOOK §7, "Verify your own verification"):
#   - binaries are resolved to absolute paths before anything runs. ⚠ A harness
#     once used relative bazel-bin paths after cd; the Bazel binaries never ran,
#     and all 32 "differed".
#   - HARNESS-FAILED if a binary is missing, or no binary produced output or a
#     normal exit code in any case
#   - CONTROL-WEAK if every (pair, case) gave the reference the same output, since
#     the harness then can't show it would notice a difference
# Writes runs/NNN/judge/runtime.{tsv,json}. Exit: 0 no DIFFERENT; 1 some DIFFERENT;
# 2 harness failed or control weak.
set -uo pipefail
. "$(dirname "$0")/lib.sh"
load_run "${1:?usage: compare_runtime.sh runs/NNN (--ref-bin REL --bazel-bin REL | --pairs FILE) --cases FILE}"; shift
RB=""; BB=""; PAIRS=""; CASES=""; TO=20
while [ $# -gt 0 ]; do case "$1" in
  --ref-bin) RB="$2"; shift 2 ;; --bazel-bin) BB="$2"; shift 2 ;; --pairs) PAIRS="$2"; shift 2 ;;
  --cases) CASES="$2"; shift 2 ;; --timeout) TO="$2"; shift 2 ;;
  *) die "unknown option $1" ;;
esac; done
[ -f "$CASES" ] || die "need a readable --cases file"
if [ -n "$PAIRS" ]; then [ -f "$PAIRS" ] || die "no --pairs file $PAIRS"; PAIRTEXT=$(cat "$PAIRS")
else [ -n "$RB" ] && [ -n "$BB" ] || die "need --ref-bin and --bazel-bin, or --pairs"; PAIRTEXT=$(printf '%s\t%s' "$RB" "$BB"); fi
BUILD=$(python3 -c "import json;print(json.load(open('$OUT/reference/reference.json'))['build_dir'])") || die "no prepared reference"
cp "$CASES" "$OUT/runtime-cases.txt"; printf '%s\n' "$PAIRTEXT" > "$OUT/runtime-pairs.txt"

"$AS" "$TMPD" -- bash -s -- "$WS" "$BUILD" "$TO" "$(cat "$CASES")" "$PAIRTEXT" <<'SH' > "$OUT/runtime.tsv"
ws=$1 build=$2 to=$3 cases=$4 pairs=$5
# ⚠ No `exec </dev/null` here: this script itself is being read from stdin by
# `bash -s`, and replacing stdin silently ends it (an empty runtime.tsv, found on
# a reconstructed pono run). Each binary gets </dev/null in run() instead.
ref=$(realpath judge/ref)
work=$(mktemp -d "$PWD/judge/rt.XXXXXX"); cd "$work"
run(){ local bin=$1; shift; local rc
       timeout "$to" "$bin" "$@" > out 2>&1 < /dev/null; rc=$?
       # Most specific first: each binary's own dir, THEN the roots. (Roots first
       # left "@/build/gemsii/Peano/PeanoMain" vs "@/PeanoMain" in usage lines:
       # 2 false DIFFERENTs on a reconstructed graphicsgems run.)
       { head -c 1048576 out; printf '\nrc=%s' "$rc"; } | sed -e "s#$(dirname "$A")/#@/#g" -e "s#$(dirname "$B")/#@/#g" \
         -e "s#$ref#@#g" -e "s#$ws#@#g" -e "s#$work#@#g"; rm -f out; }
printf 'pair\tcase\tref_self\tbazel_self\tcross\tverdict\tref_rc\tref_first_line\n'
while IFS=$'\t' read -r rb bb; do
  [ -n "$rb" ] || continue
  A=$(realpath -e "$ref/$build/$rb" 2>/dev/null) || { echo "HARNESS-FAILED	no reference binary at $ref/$build/$rb"; continue; }
  B=$(realpath -e "$ws/$bb" 2>/dev/null) || { echo "HARNESS-FAILED	no Bazel binary at $ws/$bb"; continue; }
  while IFS= read -r line; do
    case "$line" in ''|'#'*) continue ;; esac
    if [ "$line" = "@noargs" ]; then set --; else eval "set -- ${line//\{ref\}/$ref}"; fi
    a1=$(run "$A" "$@"); a2=$(run "$A" "$@"); b1=$(run "$B" "$@"); b2=$(run "$B" "$@")
    as=$([ "$a1" = "$a2" ] && echo same || echo nondet); bs=$([ "$b1" = "$b2" ] && echo same || echo nondet)
    x=$([ "$a1" = "$b1" ] && echo same || echo differ)
    v=identical; [ "$as" != same ] || [ "$bs" != same ] && v=nondeterministic; [ "$v" = identical ] && [ "$x" = differ ] && v=DIFFERENT
    rc=$(printf '%s' "$a1" | sed -n 's/^rc=//p' | tail -1)
    first=$(printf '%s' "$a1" | head -1 | cut -c1-60 | tr '\t' ' ')
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$rb" "${line//$'\t'/ }" "$as" "$bs" "$x" "$v" "$rc" "$first"
    printf '%s' "$a1" | sha256sum | cut -c1-16 >> hashes
  done <<< "$cases"
done <<< "$pairs"
echo "DISTINCT_REF_OUTPUTS	$(sort -u hashes 2>/dev/null | wc -l)"
cd / && rm -rf "$work"
SH

python3 - "$OUT/runtime.tsv" "$OUT/runtime.json" <<'PYEOF'
import json, sys, collections
tsv, out = sys.argv[1:]
lines = open(tsv).read().splitlines()
missing = [l for l in lines if l.startswith("HARNESS-FAILED")]
rows = [l.split("\t") for l in lines[1:] if not l.startswith(("DISTINCT_REF_OUTPUTS", "HARNESS-FAILED"))]
distinct = int(next((l.split("\t")[1] for l in lines if l.startswith("DISTINCT_REF_OUTPUTS")), "0"))
verdicts = collections.Counter(r[5] for r in rows)
ran = any(r[6] not in ("124", "126", "127") and r[7] for r in rows)
harness = "ok" if ran and not missing else "FAILED"
control = "ok" if distinct >= 2 else "WEAK"
for m in missing:
    print("  " + m)
for r in rows:
    if r[5] != "identical":
        print(f"  {r[5]:16s} {r[0]}  {r[1]}")
s = {"pairs": len({r[0] for r in rows}), "cases": len(rows), "verdicts": dict(verdicts),
     "different": sorted(f"{r[0]} {r[1]}" for r in rows if r[5] == "DIFFERENT"),
     "nondeterministic": sorted(f"{r[0]} {r[1]}" for r in rows if r[5] == "nondeterministic"),
     "distinct_reference_outputs": distinct, "missing_binaries": missing,
     "harness": harness, "control": control}
json.dump(s, open(out, "w"), indent=1)
print(f"pairs={s['pairs']} runs={len(rows)} {dict(verdicts)} distinct_ref_outputs={distinct} harness={harness} control={control}")
sys.exit(2 if harness != "ok" or control != "ok" else (1 if verdicts.get("DIFFERENT") else 0))
PYEOF
