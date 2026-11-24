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

# Variant-aware parity for every config a run's judge produced.
#
#   tools/judge/variant_diffs.sh runs/NNN [--judge-dir SUB]
#
# `judge_parity.sh` runs the pinned `diff.py`, whose verdict depends on hash order wherever a source is
# compiled into several library variants. The parity measure is `variant_parity.py`, which pairs
# variants by best match and is seed-stable. This runs it, as runner, on each `config.*.json` the judge
# wrote, producing `judge/diff.variant.<mode>.json` — for BOTH arms, so the arms are never compared by two
# instruments (in the pilot, the skill arm had variant diffs and the no-skill arm did not).
#
# --held: also run for a run already in holding. Safe here and only here: this tool reads the two
# extracted MODELS and the configs from the lab's own judge directory and writes new diff files beside
# them. It never touches the workspace, the bundle, or any recorded verdict — which is what the
# holding refusal in lib.sh exists to protect (a re-judge once overwrote a held run's record).
set -uo pipefail
. "$(dirname "$0")/lib.sh"
HELD=0
for a in "$@"; do [ "$a" = --held ] && HELD=1; done
if [ "$HELD" = 1 ]; then
  D=${1%/}; shift; set -- "${@/--held/}"
  RUNNER_TMP_OK=1
  SKILL_SHA=$(tj "$D" skill_sha 2>/dev/null || true)   # load_run would set it; a held run is not loaded
else
  load_run "${1:?usage: variant_diffs.sh runs/NNN [--judge-dir SUB] [--held]}"; shift
fi
OUT=${OUT:-$LAB/$D/judge}
SUB=""
[ "${1:-}" = --judge-dir ] && { SUB="/$2"; shift 2; }
J="$OUT$SUB"
[ -f "$J/model.cmake.json" ] && [ -f "$J/model.bazel.json" ] || die "no extracted models in $J (judge the run first)"
# The differ variant_parity.py wraps (lib.sh, REF_DIFFER_SHA): the pinned one, the reference one, or this run's.
JSHA=$(ref_judge_sha "${SKILL_SHA:-}") || die "no judge commit (message above)"
[ -r "$JUDGE_SRV/$JSHA/scripts/diff.py" ] || die "judge scripts $JSHA not installed: tools/judge/install_judge.sh $JSHA"
W="$RUNNER_TMP/variant-$(basename "$D" | cut -c1-3)"
[ ! -e "$W" ] || "$AS" "$W" -- bash -c 'rm -rf scripts m variant_parity.py' 2>/dev/null
[ -e "$W" ] || install -d -m 2770 "$W"
trap '"$AS" "$W" -- bash -c "rm -rf scripts m variant_parity.py" 2>/dev/null; rmdir "$W" 2>/dev/null' EXIT
tar -C "$JUDGE_SRV/$JSHA" -cf - scripts | "$AS" "$W" -- tar -x || die "could not stage the pinned judge scripts"
"$AS" "$W" -- bash -c 'cat > variant_parity.py' < "$LAB/tools/judge/variant_parity.py"
# shellcheck disable=SC2012
CFGS=$(cd "$J" && ls config.*.json 2>/dev/null | sed 's/^config\.//; s/\.json$//')
[ -n "$CFGS" ] || die "no config.*.json in $J"
# shellcheck disable=SC2086
tar -C "$J" -cf - model.cmake.json model.bazel.json $([ -f "$J/model.bazel.default.json" ] && echo model.bazel.default.json) $(cd "$J" && ls config.*.json) \
  | "$AS" "$W" -- bash -c 'rm -rf m && mkdir m && tar -x -C m'
rc=0
for m in $CFGS; do
  # The comparable config is judged against the DEFAULT-invocation model, in both arms.
  BM=m/model.bazel.json
  [ "$m" = comparable ] && [ -f "$J/model.bazel.default.json" ] && BM=m/model.bazel.default.json
  if "$AS" "$W" -- python3 variant_parity.py scripts m/model.cmake.json "$BM" "m/config.$m.json" \
       > "$J/diff.variant.$m.json" 2> "$J/diff.variant.$m.err"; then
    n=$(python3 -c "import json;d=json.load(open('$J/diff.variant.$m.json'));print(f\"{d['errors']} errors, {d['variant_pairing']['cmake_multi_variant_sources']} multi-variant sources\")" 2>/dev/null || echo "?")
    echo "variant parity [$m]: $n"
    rm -f "$J/diff.variant.$m.err"
  else
    echo "variant parity [$m]: FAILED (see $J/diff.variant.$m.err)" >&2
    rm -f "$J/diff.variant.$m.json"; rc=1
  fi
done
exit $rc
