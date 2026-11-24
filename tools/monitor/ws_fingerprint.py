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

# Workspace fingerprint, run AS runner inside a live workspace (watch_run.sh pipes this
# file to `python3 -` through as_runner.sh; runner cannot read the lab tree).
#
# Prints one JSON line: a hash of the agent's current source state (HEAD plus every
# changed or untracked, non-ignored file's content), a hash of just its Bazel files,
# and counts. Two samples with the same state_hash mean the workspace is byte-identical
# in everything the agent authored.
#
# READ-ONLY toward the agent. GIT_OPTIONAL_LOCKS=0 stops `git status` from taking
# index.lock or refreshing the index (an agent's own git command would otherwise fail on
# the lock); hashing uses hashlib, not `git hash-object -w`; no fsmonitor, no hooks.
# Build trees are skipped: any directory holding CMakeCache.txt, bazel-* symlinks, .git.
import hashlib
import json
import os
import subprocess
import sys
import time

T0 = time.time()
MAX_FILES, MAX_BYTES, BUDGET_S = 20000, 4 * 2**20, 20
BAZEL = ("BUILD", "BUILD.bazel", "MODULE.bazel", "WORKSPACE", "WORKSPACE.bazel", ".bazelrc", ".bazelversion")
env = dict(os.environ, GIT_OPTIONAL_LOCKS="0")


def git(*a):
    return subprocess.run(["git", "-c", "core.fsmonitor=false", "-c", "core.untrackedCache=false", *a],
                          capture_output=True, env=env, timeout=60).stdout


head = git("rev-parse", "HEAD").decode().strip()
entries = [e for e in git("status", "--porcelain=v1", "-z", "--untracked-files=normal").split(b"\0") if e]
paths, skipped, partial = [], [], False
i = 0
while i < len(entries):
    e = entries[i].decode(errors="replace"); code, path = e[:2], e[3:]
    if code[0] in "RC":  # rename/copy: the next entry is the source path
        i += 1
    i += 1
    if path.endswith("/"):  # an untracked directory, listed collapsed
        for root, dirs, files in os.walk(path):
            if "CMakeCache.txt" in files or os.path.basename(root) == ".git":
                skipped.append(root); dirs[:] = []; continue
            dirs[:] = [d for d in dirs if not d.startswith("bazel-") and d != ".git"]
            paths += [os.path.join(root, f) for f in files]
            if len(paths) > MAX_FILES:
                partial = True; break
    elif not os.path.basename(path).startswith("bazel-"):
        paths.append(path)
    if len(paths) > MAX_FILES or time.time() - T0 > BUDGET_S:
        partial = True; break

state, bazel = hashlib.sha256(head.encode()), hashlib.sha256()
nbazel = 0
for p in sorted(set(paths))[:MAX_FILES]:
    try:
        st = os.lstat(p)
        if os.path.islink(p):
            d = "link:" + os.readlink(p)
        elif not os.path.isfile(p):
            continue
        elif st.st_size > MAX_BYTES:
            d = f"big:{st.st_size}:{int(st.st_mtime)}"
        else:
            d = hashlib.sha1(open(p, "rb").read()).hexdigest()
    except OSError:
        d = "gone"
    line = f"{p}\0{d}\n".encode()
    state.update(line)
    b = os.path.basename(p)
    if b in BAZEL or b.endswith(".bzl"):
        bazel.update(line); nbazel += 1
    if time.time() - T0 > BUDGET_S:
        partial = True; break

print(json.dumps({"head": head[:12], "state_hash": state.hexdigest()[:16], "bazel_state_hash": bazel.hexdigest()[:16],
                  "changed_paths": len(set(paths)), "bazel_files_changed": nbazel, "skipped_build_trees": skipped[:10],
                  "partial": partial, "seconds": round(time.time() - T0, 2)}))
