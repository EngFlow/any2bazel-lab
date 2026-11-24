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

# tools/wave/manifest_fill.py writes a study's spec into a new run's manifest, and is asked first
# (--check) whether it can, before scaffold.sh spends a run number. Planted defects:
#   - a spec whose scope triggers quote text with an em dash, a backslash, a quote and "\n" in it:
#     the fill once crashed on the first of these, after the number was allocated, and would have
#     silently rewritten the others. Every value must read back from the manifest exactly;
#   - a spec with a field missing, and one naming no such target: --check must exit 2 and say which.
# Control: the example spec passes --check and fills the template with no TODO left.
set -uo pipefail
LAB=$(cd "$(dirname "$(readlink -f "$0")")/../.." && pwd -P)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
FILL="$LAB/tools/wave/manifest_fill.py"; fail=0
ok(){ echo "ok: $1"; }; bad(){ echo "FAIL: $1"; fail=1; }

"$FILL" --check "$LAB/templates/targets.example.json" lensfun && ok "the example spec passes --check" || bad "the example spec fails --check"

# A spec with awkward text in every field the fill writes.
python3 - "$LAB/templates/targets.example.json" "$T" <<'EOF_PY'
import copy, json, sys
spec = json.load(open(sys.argv[1])); t = spec["targets"]["lensfun"]
t["scope_triggers"][0]["skill_position"] = '**NOT yet supported — warn the user** (a\\b, "quoted", two\nlines, \\1 \\g<0>)'
t["scope_triggers"][0]["note"] = 'café \\u0041'
t["reference"]["setup"] = 'printf "%s\\n" über'
json.dump(spec, open(f"{sys.argv[2]}/awkward.json", "w"), ensure_ascii=False)
bad = copy.deepcopy(spec); del bad["targets"]["lensfun"]["scale"]
json.dump(bad, open(f"{sys.argv[2]}/noscale.json", "w"))
bad = copy.deepcopy(spec); bad["targets"]["lensfun"]["reference"]["build_dir"] = None
json.dump(bad, open(f"{sys.argv[2]}/nobuilddir.json", "w"))
EOF_PY

"$FILL" --check "$T/awkward.json" lensfun && ok "a spec with non-ASCII text and backslashes passes --check" || bad "--check refuses non-ASCII text or backslashes"

mkdir -p "$T/runs/001-x/run"
cp "$LAB/templates/MANIFEST.template.md" "$T/runs/001-x/MANIFEST.md"
echo '{"workspace": "/nowhere"}' > "$T/runs/001-x/run/target.json"
PREP='{"command": "sh get.sh \"a b\" \\\\ —", "exit": 0, "seconds": 3, "manifest_paths": [], "content_sha256": "abababababababababababababababababababababababababababababababab", "files": 7, "log": "run/prep.log"}'
if "$FILL" "$T/awkward.json" lensfun "$T/runs/001-x" skill 1 W1 "$PREP"; then ok "the fill completes"; else bad "the fill failed (rc $?)"; fi

python3 - "$T/awkward.json" "$T/runs/001-x" "$PREP" <<'EOF_PY' && ok "every value reads back from the manifest exactly" || bad "a value was altered on the way into the manifest"
import json, re, sys
spec = json.load(open(sys.argv[1])); t = spec["targets"]["lensfun"]; d = sys.argv[2]; prep = json.loads(sys.argv[3])
m = open(f"{d}/MANIFEST.md").read()
got = lambda key: [json.loads(v) for v in re.findall(rf"^ *(?:- )?{key}: (\".*\")$", m, re.M)]
rc = 0
def same(name, a, b):
    global rc
    if a != b:
        print(f"  {name}: wrote {a!r}, spec has {b!r}"); rc = 1
same("skill_position", got("skill_position"), [s["skill_position"] for s in t["scope_triggers"]])
same("note", got("note"), [s["note"] for s in t["scope_triggers"]])
same("trigger", got("trigger"), [s["trigger"] for s in t["scope_triggers"]])
r = t["reference"]
cfg = r["configure_cmd"] or ("cmake " + " ".join(r["cmake_args"]) if r["cmake_args"] else "cmake (defaults)")
same("reference config", got("config"), [r["setup"] + " && " + cfg])
same("prep command", got("command"), [prep["command"]])
if "TODO" in m:
    print("  TODO left in the manifest"); rc = 1
study = json.load(open(f"{d}/run/target.json"))["study"]
same("target.json study", {k: study[k] for k in ("spec", "target", "arm", "phase", "wave")},
     {"spec": sys.argv[1], "target": "lensfun", "arm": "skill", "phase": 1, "wave": "W1"})
same("target.json study.prep", study["prep"], prep)
sys.exit(rc)
EOF_PY

out=$("$FILL" --check "$T/noscale.json" lensfun 2>&1); rc=$?
[ $rc -eq 2 ] && grep -q "'scale'" <<<"$out" && ok "--check exits 2 and names the missing field" || bad "--check on a spec without 'scale': rc $rc, said: $out"
out=$("$FILL" --check "$T/nobuilddir.json" lensfun 2>&1); rc=$?
[ $rc -eq 2 ] && grep -q "build_dir" <<<"$out" && ok "--check exits 2 for a reference with no build directory (the judge would name its store null)" || bad "--check on a null build_dir: rc $rc, said: $out"
out=$("$FILL" --check "$T/awkward.json" nosuch 2>&1); rc=$?
[ $rc -eq 2 ] && grep -q "no target 'nosuch'" <<<"$out" && ok "--check exits 2 for a target the spec does not have" || bad "--check on an unknown target: rc $rc, said: $out"

# scaffold.sh asks before it allocates: the check comes before the call that spends a number.
c=$(grep -n 'manifest_fill.py --check' "$LAB/tools/wave/scaffold.sh" | head -1 | cut -d: -f1)
n=$(grep -n 'tools/new_run.sh ' "$LAB/tools/wave/scaffold.sh" | grep -v '^\s*#' | head -1 | cut -d: -f1)
[ -n "$c" ] && [ -n "$n" ] && [ "$c" -lt "$n" ] && ok "scaffold.sh checks the spec (line $c) before new_run.sh (line $n)" || bad "scaffold.sh does not check the spec before allocating (check line '${c:-none}', new_run line '${n:-none}')"

[ $fail -eq 0 ] && echo "PASS" || { echo "FAILED"; exit 1; }
