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

# tools/wave/summarize.py measures a wave against the machine and caps THAT WAVE ran under, and by
# criteria a study may replace. It once had one lab's machine and one study's thresholds built in.
# Checked here: the sizes come from the wave's own record; failing that from the records root's
# conditions/history.json; failing that from this machine, and the source is named each time; a
# study's wave-criteria.json replaces a default; an unknown key in it is refused, not ignored.
set -uo pipefail
LAB=$(cd "$(dirname "$(readlink -f "$0")")/../.." && pwd -P)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export A2B_LAB_CONF="$T/conf"; unset A2B_RECORDS_ROOT A2B_MIN_FREE_GB
"$LAB/tools/lab_setting.sh" --init-records "$T/rec" >/dev/null
printf 'A2B_RECORDS_ROOT=%s\nA2B_MIN_FREE_GB=60\n' "$T/rec" > "$T/conf"
cd "$T/rec"; mkdir -p studies/x/waves/w1 conditions; fail=0
ok(){ echo "ok: $1"; }; bad(){ echo "FAIL: $1"; fail=1; }
q(){ python3 - "$@" <<'PY'
import json, os, sys
sys.path.insert(0, os.path.join(os.environ["LABDIR"], "tools", "wave"))
import summarize as s
what, wave = sys.argv[1], json.loads(sys.argv[2])
if what == "sizes":
    z, src = s.sizes(wave); print(f"{z['host_cores']}|{z['host_mem']}|{z['slice_cores']:g}|{z['slice_mem']}|{z['run_cores']:g}|{src.split(':')[0].split(' (')[0]}")
else:
    t, src = s.criteria("studies/x/waves/w1"); print(f"{t['min_free_gb']}|{t['mem_some_pct']}|{src.split(',')[0]}")
PY
}
export LABDIR="$LAB"
W='{"machine": {"cores": 8, "mem_bytes": 16000000000, "slice_mem_max": "11G", "slice_cpu_quota": "600%"}}'
[ "$(q sizes "$W")" = "8|16000000000|6|11811160064|6|the wave's own record" ] && ok "sizes come from the wave's own record; a run with no cap of its own has the slice's" || bad "from the wave: $(q sizes "$W")"
echo '{"wave_machine": {"cores": 4, "mem_bytes": 8000000000, "slice_mem_max": "6G", "slice_cpu_quota": "300%", "run_mem_max": "2G", "run_cpu_quota": "100%"}}' > conditions/history.json
[ "$(q sizes '{}')" = "4|8000000000|3|6442450944|1|conditions/history.json" ] && ok "a wave that recorded none takes them from conditions/history.json" || bad "from history: $(q sizes '{}')"
[ "$(q sizes "$W" | cut -d'|' -f1)" = 8 ] && ok "and the wave's own record still wins over history" || bad "history overrode the wave's record"
echo '{}' > conditions/history.json
out=$(q sizes '{}'); case "$out" in "$(nproc)|"*"|this machine and its settings as they are NOW") ok "with neither, this machine's, and the source says NOW" ;; *) bad "fallback: $out" ;; esac
[ "$(q criteria '{}')" = "60|2.0|the tool's defaults" ] && ok "criteria are the defaults; the free-disk floor is the lab's setting" || bad "defaults: $(q criteria '{}')"
echo '{"about": "this study runs small targets", "mem_some_pct": 5.0}' > studies/x/wave-criteria.json
[ "$(q criteria '{}')" = "60|5.0|the tool's defaults" ] && ok "a study's wave-criteria.json replaces a default" || bad "override: $(q criteria '{}')"
echo '{"mem_some_percent": 5.0}' > studies/x/wave-criteria.json
out=$(q criteria '{}' 2>&1); case "$out" in *"keys this tool does not know: ['mem_some_percent']"*) ok "an unknown key in it is refused" ;; *) bad "unknown key accepted: $out" ;; esac
if grep -nE '\b(32|28|91|64) *\* *GIB|HOST_CORES *= *[0-9]|SLICE_MEM *= *[0-9]' "$LAB/tools/wave/summarize.py" >/dev/null; then bad "a machine size is built into summarize.py"; else ok "no machine size is built into the tool"; fi
[ $fail -eq 0 ] && echo "PASS" || { echo "FAILED"; exit 1; }
