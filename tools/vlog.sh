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

# The literal verification log: run a command, keep what it actually printed, forever.
#
#   tools/vlog.sh [--tag TAG] [--note TEXT] -- <command...>
#   tools/vlog.sh --show V0007            # print one entry in full
#   tools/vlog.sh --list [N]              # the last N index rows
#
# WHY THIS EXISTS. A review document once said ten reviewer findings
# were "verified by the outer agent". About half of them were: the reviewers had run something and
# shown it. The rest I had accepted after a few greps taken in about a minute, and nothing recorded
# what those greps were or what they printed. The sentence read identically in both cases.
#
# The rule that follows: **a verification is an artifact or it did not happen**, and the artifact is
# the literal command and its literal output — not a sentence summarising them. Digest for human eyes
# as late as possible, and cite the entry rather than re-describing it.
#
# What it writes (append-only; entries are never edited or deleted):
#   verification/log.ndjson      one JSON object per entry: id, ts, tag, user, cwd, cmd, exit,
#                                seconds, out_bytes, truncated, note
#   verification/out/<id>.txt    stdout and stderr, interleaved as they were produced
#
# The exit status is this script's exit status, so `vlog.sh -- cmd && ...` behaves like `cmd && ...`
# and a failed check cannot read as a pass. Nothing here is wrapped in `|| true` or `2>/dev/null`:
# this is the tool that exists to stop exactly that.
set -uo pipefail
. "$(dirname "$0")/lab_env.sh" || exit 1   # to the records root, wherever this was started (tools/lab_env.sh)
V=${A2B_VLOG_DIR:-verification}
MAX=$((256 * 1024))

case "${1:-}" in
  --show)
    id=${2:?usage: vlog.sh --show ID}
    python3 - "$V" "$id" <<'EOF_PY'
import json, sys
v, wanted = sys.argv[1], sys.argv[2]
for line in open(f"{v}/log.ndjson"):
    e = json.loads(line)
    if e["id"] != wanted:
        continue
    print(f"{e['id']}  {e['ts']}  tag={e['tag']}  user={e['user']}  exit={e['exit']}  {e['seconds']}s")
    if e.get("note"):
        print(f"note: {e['note']}")
    print(f"cwd:  {e['cwd']}")
    print(f"cmd:  {e['cmd']}")
    print("--- output " + ("(TRUNCATED)" if e["truncated"] else "") + " ---")
    sys.stdout.write(open(f"{v}/out/{e['id']}.txt").read())
    sys.exit(0)
print(f"no entry {wanted}", file=sys.stderr)
sys.exit(1)
EOF_PY
    exit $? ;;
  --list)
    n=${2:-20}
    [ -f "$V/log.ndjson" ] || { echo "no verification log yet" >&2; exit 1; }
    python3 - "$V" "$n" <<'EOF_PY'
import json, sys
rows = [json.loads(l) for l in open(f"{sys.argv[1]}/log.ndjson")]
for e in rows[-int(sys.argv[2]):]:
    cmd = e["cmd"] if len(e["cmd"]) <= 78 else e["cmd"][:75] + "..."
    print(f"{e['id']}  {e['ts'][:19]}  exit {e['exit']:<3} {e['tag']:<16} {cmd}")
EOF_PY
    exit $? ;;
esac

TAG=misc; NOTE=""
while [ $# -gt 0 ]; do case "$1" in
  --tag) TAG="$2"; shift 2 ;;
  --note) NOTE="$2"; shift 2 ;;
  --) shift; break ;;
  *) echo "usage: vlog.sh [--tag TAG] [--note TEXT] -- <command...>" >&2; exit 2 ;;
esac; done
[ $# -ge 1 ] || { echo "usage: vlog.sh [--tag TAG] [--note TEXT] -- <command...>" >&2; exit 2; }

install -d "$V/out"
touch "$V/log.ndjson"
# The id must clear BOTH the index and any output file already on disk: a vlog killed mid-command
# (Ctrl-C, pkill, a 24-hour stop) leaves an out/ file with no index row, and reusing its id would
# overwrite the only record of what that command printed before it died.
# ⚠ The id must be RESERVED, not merely computed. Computing it from the index and the out/ listing
# is not concurrency-safe: the index line is written only when a command finishes, so two vlogs
# running at once pick the same id and the second truncates the first's output file. That happened
# once — a long-running image validation lost its record to a short command started while it
# ran. The reservation below creates the file with O_EXCL, so only one caller can win an id.
ID=$(python3 -c "
import glob, os, re
n = sum(1 for _ in open('$V/log.ndjson'))
f = [int(re.sub(r'\\D', '', x.rsplit('/', 1)[-1]) or 0) for x in glob.glob('$V/out/V*.txt')]
i = max([n] + f)
while True:
    i += 1
    try:
        os.close(os.open('$V/out/V%04d.txt' % i, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o644))
        print('V%04d' % i)
        break
    except FileExistsError:
        continue")
OUT="$V/out/$ID.txt"

t0=$SECONDS
"$@" > "$OUT" 2>&1; rc=$?   # OUT was reserved above, so this cannot clobber another run
dt=$((SECONDS - t0))

python3 - "$V" "$ID" "$TAG" "$NOTE" "$rc" "$dt" "$MAX" "$@" <<'EOF_PY'
import datetime, json, os, shlex, sys
v, eid, tag, note = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
rc, secs, mx = int(sys.argv[5]), int(sys.argv[6]), int(sys.argv[7])
cmd = sys.argv[8:]
p = f"{v}/out/{eid}.txt"
n = os.path.getsize(p)
truncated = n > mx
if truncated:
    with open(p, "r", errors="replace") as f:
        head = f.read(mx)
    with open(p, "w") as f:
        f.write(head)
        f.write(f"\n\n[vlog: output truncated at {mx} bytes; {n} bytes were produced]\n")
json.dump({
    "id": eid,
    "ts": datetime.datetime.now().astimezone().isoformat(timespec="seconds"),
    "tag": tag,
    "user": os.environ.get("USER", "?"),
    "cwd": os.getcwd(),
    "cmd": " ".join(shlex.quote(c) for c in cmd),
    "exit": rc,
    "seconds": secs,
    "out_bytes": n,
    "truncated": truncated,
    "note": note or None,
}, open(f"{v}/log.ndjson", "a"))
open(f"{v}/log.ndjson", "a").write("\n")
EOF_PY

echo "vlog $ID: exit $rc in ${dt}s -> $OUT  (cite as [ran $ID])" >&2
exit $rc
