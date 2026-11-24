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

# tools/env/finalize_run_env.sh with a stubbed podman (A2B_AS) and registry (A2B_REGSH): a failed commit,
# an image with no id, or a failed registration must KEEP the agent's container, write no
# environment.json, and exit non-zero. Control: everything succeeds, the container is removed only then.
set -uo pipefail
LAB=$(cd "$(dirname "$0")/../.." && pwd); cd "$LAB"; fail=0
ok(){ echo "ok: $1"; }; bad(){ echo "FAIL: $1"; fail=1; }
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
ID64=$(printf 'a%.0s' $(seq 64)); BASE64=$(printf 'b%.0s' $(seq 64))
cat > "$T/as" <<STUB
#!/usr/bin/env bash
# fake as_runner: \$1 dir, \$2 --, then a2b-podman <verb> ...
shift 2; [ "\$1" = a2b-podman ] && shift
echo "\$*" >> "$T/calls"
case "\$1" in
  container) exit 0 ;;
  commit)  [ "\${FAIL:-}" = commit ] && exit 125; exit 0 ;;
  image)   [ "\${FAIL:-}" = noid ] && { echo ""; exit 0; }; echo "$ID64" ;;
  run)     printf 'pkg\t1.0\n' ;;
  rm)      echo removed >> "$T/removed" ;;
esac
STUB
cat > "$T/reg" <<STUB
#!/usr/bin/env bash
case "\$1" in get-base) echo "$BASE64" ;; set-run) [ "\${FAIL:-}" = register ] && exit 2; echo "\$3" > "$T/registered" ;; esac
STUB
chmod +x "$T/as" "$T/reg"
try(){ rm -f "$T/removed" "$T/registered" "$T/calls"; rm -rf "$T/runs"; mkdir -p "$T/runs/977-x/run"
  FAIL=$1 A2B_AS="$T/as" A2B_REGSH="$T/reg" bash tools/env/finalize_run_env.sh "$T/runs/977-x" > "$T/out" 2>&1; echo $?; }
for f in commit noid register; do
  rc=$(try $f)
  [ "$rc" -ne 0 ] && [ ! -e "$T/removed" ] && [ ! -e "$T/runs/977-x/run/environment.json" ] \
    && ok "failure at '$f': exit $rc, container KEPT, no environment.json" || bad "failure at '$f': rc=$rc removed=$([ -e "$T/removed" ] && echo yes) env=$([ -e "$T/runs/977-x/run/environment.json" ] && echo yes)"
done
rc=$(try none)
[ "$rc" -eq 0 ] && [ -e "$T/removed" ] && [ "$(cat "$T/registered" 2>/dev/null)" = "$ID64" ] && grep -q "\"final_image_id\": \"$ID64\"" "$T/runs/977-x/run/environment.json" \
  && ok "control: success registers the image, writes environment.json, and only then removes the container" || bad "control: rc=$rc $(cat "$T/out")"
[ "$fail" -eq 0 ] && echo "test_finalize_run_env: PASS" || echo "test_finalize_run_env: FAIL"
exit "$fail"
