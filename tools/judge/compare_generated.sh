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

# Generated-file comparison for a run, as runner (see compare_generated.py).
#
#   tools/judge/compare_generated.sh runs/NNN [--pair CMAKE_REL:BAZEL_REL ...]
#
# Requires the prepared reference (prepare_reference.sh) and a built workspace
# (`bazel build //...` as runner). Writes runs/NNN/judge/generated.{txt,json}.
# Exit: 0 all pairs identical after normalization; 1 some differ or are
# unmatched; 2 a control failed (the comparison itself can't be trusted).
set -uo pipefail
. "$(dirname "$0")/lib.sh"
load_run "${1:?usage: compare_generated.sh runs/NNN [--pair A:B ...]}"; shift
BUILD=$(python3 -c "import json;print(json.load(open('$OUT/reference/reference.json'))['build_dir'])") || die "no prepared reference"
REFSRC=$("$AS" "$TMPD" -- realpath judge/ref)
# A run-local, outer-agent-authored pairing, the same affordance the tests step has in test-map.json
# and for the same reason: discovery by file name cannot find a correspondence the migration chose to
# express differently, and the alternative — hand-editing generated.json, or leaving the measure at
# `n/a` — either fakes a measurement or loses one.
#
# Why it was needed (a run on CMake): that migration GENERATES NOTHING. All 28 of its
# configure-time outputs are checked into the source tree under bazel/config/, so `find` over
# bazel-bin turns up no candidates, discovery reports 0 pairs and 21,262 unmatched, and the measure
# reads `n/a` on a run whose configure outputs are in fact byte-perfect. Pointing bazel_bin at the
# directory where this arm keeps them, with each pair named, measures the thing the tool exists to
# measure.
#
#   judge/generated-map.json
#     {"why": "why discovery cannot find these (REQUIRED)",
#      "bazel_bin": "/abs/path",            optional: where this migration keeps them
#      "pairs": [{"cmake": "REL", "bazel": "REL", "why": "..."}, ...]}
#
# ⚠ This is a lever that can only make a run look BETTER, so it is deliberately awkward: the file is
# refused without a top-level `why`, every pair must carry its own, and the map is echoed into
# generated.txt so it is read alongside the numbers it produced. The comparator's planted control is
# unchanged and still has to pass on every pair.
MAPARGS=()
if [ -f "$OUT/generated-map.json" ] && [ $# -eq 0 ]; then
  mapfile -t MAPARGS < <(python3 - "$OUT/generated-map.json" <<'PYEOF'
import json, sys
m = json.load(open(sys.argv[1]))
if not (m.get("why") or "").strip():
    sys.exit("generated-map.json needs a top-level 'why': it can only improve a run's numbers")
pairs = m.get("pairs") or []
if not pairs:
    sys.exit("generated-map.json has no pairs")
for p in pairs:
    if not (p.get("why") or "").strip():
        sys.exit(f"generated-map.json: pair {p.get('cmake')} has no 'why'")
    print("--pair"); print(f"{p['cmake']}:{p['bazel']}")
if m.get("bazel_bin"):
    print("--bazel-bin"); print(m["bazel_bin"])
PYEOF
  ) || die "judge/generated-map.json is not usable (see above)"
  echo "generated: using the run-local judge/generated-map.json ($(( (${#MAPARGS[@]} - 2) / 2 )) explicit pairs)" >&2
fi
"$AS" "$TMPD" -- python3 - --ref-src "$REFSRC" --ref-build "$REFSRC/$BUILD" --ws "$WS" ${MAPARGS[@]+"${MAPARGS[@]}"} "$@" \
  < "$(dirname "$0")/compare_generated.py" > "$OUT/generated.txt"
rc=$?
grep -v '^SUMMARY ' "$OUT/generated.txt"
sed -n 's/^SUMMARY //p' "$OUT/generated.txt" | python3 -m json.tool > "$OUT/generated.json" 2>/dev/null
[ $rc -eq 0 ] || die "comparison failed to run (exit $rc)"
python3 - "$OUT/generated.json" <<'PYEOF'
import json, sys
s = json.load(open(sys.argv[1]))
print(f"pairs={s['pairs']} identical={s['identical']} differs={s['differs']} control_failed={s['control_failed']} unmatched={len(s['unmatched'])}")
sys.exit(2 if s["control_failed"] else (1 if s["differs"] or s["unmatched"] else 0))
PYEOF
