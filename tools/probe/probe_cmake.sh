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

# Feasibility probe of a CMake project for a study: does it build on this host,
# as runner, under the lab's per-run caps, and how big is it really?
#
#   tools/probe/probe_cmake.sh --name duckdb --url https://github.com/duckdb/duckdb.git \
#       [--commit SHA] --out studies/<study>/probes [--jobs N] [--timeout-min 120] \
#       [--configure-args "-DFOO=OFF ..."] [--keep]
#       [--prepare CMD] [--configure-cmd CMD] [--build-dir DIR] [--build-target T]
#
# Projects that only build through their own scripts (dependency downloads, a
# pinned toolchain, generated inputs) use the optional steps, all run AS runner in
# the probe's work dir (source in ./src), with ./.tools/bin first on PATH:
#   --prepare CMD        before configure, e.g. fetch third-party archives
#   --configure-cmd CMD  replaces `cmake -S src -B build ...`; must leave a CMake
#                        build tree in --build-dir (default: build)
#   --build-target T     build only T (the project's documented target)
#   --build-cmd CMD      replaces `cmake --build` when the project's build must go through its own
#                        driver (yugabyte-db's yb_build.sh sets the environment its sub-builds need)
#   --container BASE     run prepare/configure/build/measure inside a per-probe image built
#                        FROM BASE (e.g. localhost/a2b-base:current, tools/env/) plus
#   --packages "P..."    apt packages for this target, installed in the image, not the host.
#   --build-dep "SRC..." Ubuntu's own build dependencies for these source packages (deb-src
#                        lines from the base image's snapshot are enabled in the image)
#   --image-run CMD      one extra RUN line in the image (e.g. a directory a build expects)
#                        The Containerfile, image id and the image's full package list
#                        (packages.txt) are recorded; the clone still happens on the host.
# Every step's command, exit and seconds are recorded in probe.json. Downloads
# they make are outside the lab's npm/BCR cooldowns: recorded, not blocked.
#
# Everything that runs project code runs AS runner (as_runner.sh), in
# /home/runner/t/probe-<name>, inside run_capped.sh (24G / 16 cores by default), so
# the numbers are what an inner run's reference build would face.
#
# Writes <out>/<name>/: probe.json (commit, configure/build exit and seconds, peak
# memory incl. and excluding page cache, CPU seconds, translation units from
# compile_commands.json, CMake targets from the File API, ctest test count, tree
# and build sizes, missing-package hints from the configure log), configure.log
# tail, build.log tail. Deletes the probe dir afterwards unless --keep.
# Unity builds (DuckDB's ub_*.cpp) make compile_commands count merged files: read
# translation_units together with the screen's first-party source count.
# ⚠ EDITING: this script runs for hours in background queues, and bash reads a script
# as it executes. Replace it atomically (write a new file, rename over it), never in
# place; an in-place edit once corrupted the plugdata probe running at the time.
set -uo pipefail
. "$(dirname "$0")/../lab_env.sh" || exit 1   # to the records root, wherever this was started (tools/lab_env.sh)
. tools/runner/paths.sh
AS=tools/runner/as_runner.sh
NAME=""; URL=""; COMMIT=""; OUTROOT=${A2B_STUDY:+${A2B_STUDY%/}/probes}; JOBS=$(nproc); TMO=120; CARGS=""; KEEP=0
PREP=""; CONFCMD=""; BDIR=build; BTARGET=""; BUILDCMD=""; CONTAINER=""; PKGS=""; BDEPS=""; IMGRUN=""
while [ $# -gt 0 ]; do case "$1" in
  --name) NAME="$2"; shift 2 ;; --url) URL="$2"; shift 2 ;; --commit) COMMIT="$2"; shift 2 ;;
  --out) OUTROOT="$2"; shift 2 ;; --jobs) JOBS="$2"; shift 2 ;; --timeout-min) TMO="$2"; shift 2 ;;
  --configure-args) CARGS="$2"; shift 2 ;; --keep) KEEP=1; shift ;;
  --prepare) PREP="$2"; shift 2 ;; --configure-cmd) CONFCMD="$2"; shift 2 ;;
  --build-dir) BDIR="$2"; shift 2 ;; --build-target) BTARGET="$2"; shift 2 ;; --build-cmd) BUILDCMD="$2"; shift 2 ;;
  --container) CONTAINER="$2"; shift 2 ;; --packages) PKGS="$2"; shift 2 ;;
  --build-dep) BDEPS="$2"; shift 2 ;; --image-run) IMGRUN="$2"; shift 2 ;;
  *) echo "unknown option $1" >&2; exit 2 ;;
esac; done
[[ "$NAME" =~ ^[a-z0-9._-]+$ ]] && [ -n "$URL" ] || { echo "usage: probe_cmake.sh --name NAME --url URL --out DIR [...]" >&2; exit 2; }
[ -n "$OUTROOT" ] || { echo "probe_cmake.sh: say where the probe's record goes: --out studies/<study>/probes (or set A2B_STUDY)" >&2; exit 2; }
P="$RUNNER_TMP/probe-$NAME"; O="$OUTROOT/$NAME"
[ ! -e "$P" ] || { echo "REFUSING: $P exists" >&2; exit 1; }   # before touching the record
# A re-probe replaces the record entirely: stale files (build.failed, run/resources.json) from an
# earlier attempt once mixed into a new record (O3DE). Git keeps the history.
case "$O" in */probes/*|*/probes-container/*|/tmp/*) rm -rf -- "$O" ;; *) echo "REFUSING to clear unexpected record dir $O" >&2; exit 2 ;; esac
mkdir -p "$O/run"
install -d -m 2770 "$P"

t0=$SECONDS
mkdir_w(){ "$AS" "$P" -- mkdir -p w; }; mkdir_w
# Source and build one level down (P/w/src, P/w/build): DuckDB's clangd_cache target
# writes to <source>/../../.cache, which must stay inside the probe dir.
P0="$P"; P="$P/w"
# GIT_LFS_SKIP_SMUDGE: git-lfs is enabled system-wide (/etc/gitconfig), and a mirror
# without LFS objects (Blender's GitHub mirror) aborts the checkout. A --prepare step
# fetches LFS content when a build needs it. Any clone/checkout failure is fatal: a
# half-checked-out tree once still printed a SHA and was probed (Blender).
"$AS" "$P" -- bash -c 'set -o pipefail; export GIT_LFS_SKIP_SMUDGE=1; git clone -q --recurse-submodules --shallow-submodules "$1" src 2>&1 | tail -3 || exit 1; [ -z "$2" ] || { git -C src fetch -q --depth 1 origin "$2" && git -C src checkout -q "$2" && git -C src submodule update -q --init --recursive --depth 1 || exit 1; }; git -C src rev-parse HEAD' _ "$URL" "$COMMIT" > "$O/clone.log" 2>&1 || echo "clone-failed" >> "$O/clone.log"
SHA=$(tail -1 "$O/clone.log"); clone_s=$((SECONDS - t0))
[[ "$SHA" =~ ^[0-9a-f]{40}$ ]] || { echo "clone failed (see $O/clone.log)" >&2; SHA=""; }

conf_rc=na; build_rc=na; conf_s=0; prep_rc=na; prep_s=0; INENV=""; IMG=""; IMG_ID=""
if [ -n "$SHA" ] && [ -n "$CONTAINER" ]; then
  # Per-probe environment: BASE + this target's packages, built as runner (rootless podman).
  IMG=localhost/a2b-probe-$NAME
  { printf 'FROM %s\n' "$CONTAINER"
    [ -z "$BDEPS" ] || printf 'RUN sed -n "s/^deb /deb-src /p" /etc/apt/sources.list >> /etc/apt/sources.list && apt-get update -q && apt-get build-dep -y -q %s && rm -rf /var/lib/apt/lists/*\n' "$BDEPS"
    [ -z "$PKGS" ] || printf 'RUN apt-get update -q && apt-get install -y -q --no-install-recommends %s && rm -rf /var/lib/apt/lists/*\n' "$PKGS"
    [ -z "$IMGRUN" ] || printf 'RUN %s\n' "$IMGRUN"
  } > "$O/Containerfile"
  "$AS" "$P0" -- bash -c 'cat > Containerfile' < "$O/Containerfile"
  t0=$SECONDS
  if "$AS" "$P0" -- a2b-podman build -q -t "$IMG" -f Containerfile . > "$O/image.log" 2>&1; then
    IMG_ID=$("$AS" "$P0" -- a2b-podman image inspect --format '{{.Id}}' "$IMG" 2>/dev/null | cut -c1-12)
    "$AS" "$P0" -- a2b-podman run --rm --network=none "$IMG" dpkg-query -W -f '${Package}\t${Version}\n' > "$O/packages.txt" 2>/dev/null
    INENV="a2b-in-env $IMG $P0 --"
  else
    echo "image build failed (see $O/image.log)" >&2; SHA_OK=0
  fi
  img_s=$((SECONDS - t0)); tail -40 "$O/image.log" > "$O/image.log.tail"; rm -f "$O/image.log"
fi
TOOLPATH='export PATH="$PWD/.tools/bin:$PATH";'
if [ -n "$SHA" ] && [ "${SHA_OK:-1}" = 1 ] && [ -n "$PREP" ]; then
  t0=$SECONDS
  # Capped like the build: a prepare can compile a whole dependency stack (Velox builds ~20 libraries).
  # Its resources land in $O/prepare/run/resources.json.
  A2B_SAMPLE_SECS=10 tools/run_capped.sh "$O/prepare" -- "$AS" "$P" -- $INENV bash -c "mkdir -p .tools/bin; $TOOLPATH $PREP" > "$O/prepare.log" 2>&1
  prep_rc=$?; prep_s=$((SECONDS - t0))
  tail -60 "$O/prepare.log" > "$O/prepare.log.tail"; rm -f "$O/prepare.log"
  [ "$prep_rc" = 0 ] || SHA_OK=0
fi
if [ -n "$SHA" ] && [ "${SHA_OK:-1}" = 1 ]; then
  t0=$SECONDS
  if [ -n "$CONFCMD" ]; then
    "$AS" "$P" -- $INENV bash -c "$TOOLPATH mkdir -p \"\$1/.cmake/api/v1/query\" && touch \"\$1/.cmake/api/v1/query/codemodel-v2\"; $CONFCMD" _ "$BDIR" > "$O/configure.log" 2>&1
  else
    "$AS" "$P" -- $INENV bash -c 'export PATH="$PWD/.tools/bin:$PATH"; mkdir -p build/.cmake/api/v1/query && touch build/.cmake/api/v1/query/codemodel-v2 && cmake -S src -B build -G Ninja -DCMAKE_BUILD_TYPE=Release -DCMAKE_EXPORT_COMPILE_COMMANDS=ON $1' _ "$CARGS" > "$O/configure.log" 2>&1
  fi
  conf_rc=$?; conf_s=$((SECONDS - t0))
  if [ "$conf_rc" = 0 ]; then
    # The build, capped like an inner run; resources land in $O/run/resources.json.
    A2B_SAMPLE_SECS=10 timeout "$((TMO * 60))" tools/run_capped.sh "$O" -- \
      "$AS" "$P" -- $INENV bash -c "$TOOLPATH"' if [ -n "$4" ]; then eval "$4"; else cmake --build "$2" -j"$1" ${3:+--target "$3"}; fi > build.log 2>&1' _ "$JOBS" "$BDIR" "$BTARGET" "$BUILDCMD"
    build_rc=$?
    "$AS" "$P" -- bash -c 'grep -vE "^\[[0-9]+/[0-9]+\] " build.log | tail -300' > "$O/build.log.tail" 2>/dev/null
    # The first failures, which a tail misses when ninja keeps going for a while.
    # Ninja marks failures with FAILED:; Make builds only have compiler "error:" lines.
    "$AS" "$P" -- bash -c 'grep -m3 -A25 "^FAILED:" build.log || grep -m5 -B3 -A8 -E "(error|Error)( |:)" build.log' > "$O/build.failed" 2>/dev/null || rm -f "$O/build.failed"
    # Drivers that wrap make/python (yugabyte's build_postgres) bury the cause far from FAILED:
    # keep every error-looking line of the whole log, with a little context, capped.
    [ "$build_rc" = 0 ] || "$AS" "$P" -- bash -c 'grep -n -B3 -A3 -E ": (fatal )?error:|^error(\[E[0-9]+\])?:|make(\[[0-9]+\])?: \*\*\*|No such file or directory|command not found|cannot find|CMake Error|Traceback|Error [0-9]+$|ExternalProgramError" build.log | tail -250' > "$O/build.errors" 2>/dev/null; [ -s "$O/build.errors" ] || rm -f "$O/build.errors"
  fi
fi

"$AS" "$P" -- $INENV env BDIR="$BDIR" bash -s <<'SH' > "$O/measure.json" 2>/dev/null
python3 - <<'PY'
import json, os, glob, subprocess
B = os.environ.get("BDIR", "build")
out = {}
try:
    cc = json.load(open(os.path.join(B, "compile_commands.json"))); out["translation_units"] = len({e["file"] for e in cc})
except Exception: out["translation_units"] = None
try:
    rep = glob.glob(os.path.join(B, ".cmake/api/v1/reply/codemodel-v2-*.json"))[0]
    cm = json.load(open(rep)); ts = cm["configurations"][0]["targets"]
    kinds = {}
    for t in ts:
        d = json.load(open(os.path.join(B, ".cmake/api/v1/reply", t["jsonFile"])))
        kinds[d["type"]] = kinds.get(d["type"], 0) + 1
    out["cmake_targets"] = kinds
except Exception: out["cmake_targets"] = None
try:
    r = subprocess.run(["ctest", "-N", "--test-dir", B], capture_output=True, text=True, timeout=300)
    last = [l for l in r.stdout.splitlines() if l.startswith("Total Tests:")]
    out["ctest_tests"] = int(last[0].split(":")[1]) if last else 0
except Exception: out["ctest_tests"] = None
du = lambda p: int(subprocess.run(["du", "-sb", p], capture_output=True, text=True).stdout.split()[0]) if os.path.exists(p) else None
out["src_bytes"] = du("src"); out["build_bytes"] = du(B)
print(json.dumps(out))
PY
SH

python3 - "$O" "$NAME" "$URL" "$SHA" "$clone_s" "$conf_rc" "$conf_s" "$build_rc" "$CARGS" "$JOBS" "$PREP" "$prep_rc" "$prep_s" "$CONFCMD" "$BDIR" "$BTARGET" "$CONTAINER" "$PKGS" "$IMG_ID" "${img_s:-0}" "$BDEPS" "$IMGRUN" "$BUILDCMD" <<'PY'
import json, sys, re, time
o, name, url, sha, clone_s, conf_rc, conf_s, build_rc, cargs, jobs, prep, prep_rc, prep_s, confcmd, bdir, btarget, container, pkgs, img_id, img_s, bdeps, imgrun, buildcmd = sys.argv[1:]
m = {}
try: m = json.load(open(f"{o}/measure.json"))
except Exception: pass
res = {}
try: res = json.load(open(f"{o}/run/resources.json"))
except Exception: pass
log = open(f"{o}/configure.log", errors="replace").read() if conf_rc != "na" else ""
hints = sorted(set(re.findall(r"Could NOT find ([A-Za-z0-9_+-]+)", log)) | set(re.findall(r"No package '([^']+)' found", log)))
d = {"name": name, "url": url, "commit": sha or None, "clone_s": int(clone_s),
     "probed_at": time.strftime("%Y-%m-%dT%H:%M:%S%z"), "jobs": int(jobs),
     "environment": ({"kind": "container", "base": container, "packages": pkgs.split(), "build_dep": bdeps.split(), "image_run": imgrun or None, "image_id": img_id or None,
                      "image_build_s": int(img_s), "package_list": "packages.txt"} if container else {"kind": "host"}),
     **({"prepare": {"command": prep, "exit": prep_rc, "seconds": int(prep_s)}} if prep else {}),
     "configure": {"args": cargs, **({"command": confcmd} if confcmd else {}), "build_dir": bdir, "exit": conf_rc, "seconds": int(conf_s), "missing_hints": hints},
     "build": {"target": btarget or None, **({"command": buildcmd} if buildcmd else {}), "exit": build_rc, "wall_s": res.get("wall_s"), "cpu_s": res.get("cpu_usage_s"),
               "memory_peak_gib": round((res.get("memory_peak_bytes") or 0) / 2**30, 2),
               "memory_nonreclaimable_peak_gib": round((res.get("memory_nonreclaimable_peak_bytes") or 0) / 2**30, 2),
               "oom_kill": (res.get("memory_events") or {}).get("oom_kill"),
               "cap": (res.get("limits") or {})},
     **m}
json.dump(d, open(f"{o}/probe.json", "w"), indent=2)
print(json.dumps(d))
PY
"$AS" "$P" -- tail -60 "$P/build/CMakeFiles/CMakeError.log" > /dev/null 2>&1
tail -60 "$O/configure.log" > "$O/configure.log.tail"
# The first error is often far above the tail (ROOT prints a long summary after it).
grep -A10 "CMake Error" "$O/configure.log" 2>/dev/null | head -80 > "$O/configure.errors"; [ -s "$O/configure.errors" ] || rm -f "$O/configure.errors"
rm -f "$O/configure.log" "$O/measure.json"
[ -z "$IMG_ID" ] || "$AS" "$P0" -- a2b-podman rmi -f "$IMG" > /dev/null 2>&1 || true
if [ "$KEEP" = 0 ]; then
  # Files created inside a container by non-root container uids belong to runner's subuids:
  # delete through `podman unshare` (runner's user namespace), or they survive and block the next probe.
  if [ -n "$CONTAINER" ]; then "$AS" "$P0" -- a2b-podman unshare bash -c 'chmod -R u+rwX . 2>/dev/null; find . -mindepth 1 -delete' 2>/dev/null
  else "$AS" "$P0" -- bash -c 'chmod -R u+rwX . 2>/dev/null; find . -mindepth 1 -delete'; fi
  rmdir "$P0" 2>/dev/null || echo "WARNING: $P0 not fully removed" >&2
fi
