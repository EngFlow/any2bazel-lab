#!/usr/bin/env python3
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

"""Capture the evidence that only exists while a run's workspace is live — verbatim.

    tools/judge/capture_live.py runs/NNN-slug

WHY THIS EXISTS. Verification had to run BETWEEN every two launches, because
the measures that need the live workspace were taken by judging, and the next run's containment check refuses to
launch while the finished run's leftovers are visible. That made judging a serial link in the chain:
nothing could start until the previous run had been fully analysed.

The gate was never about analysis. It was about **capture**: `to_holding.sh` expunges the Bazel
output base, so `file` and `ldd` on the built executables, and `configuration_kept`, cannot be
retaken afterwards. Analysis can happen whenever.

So this tool does the capture and nothing else. It takes seconds, it runs the SAME enumeration the
checks themselves use (imported, not reimplemented — a second copy would drift), and it writes the
raw output of each command rather than a verdict. `resolve_checks.py` reads these files later, when
the tree is gone.

That ordering is the RUNBOOK's rule applied to scheduling ("Keep the literal record; digest it as
late as possible"): the literal record is taken while it can be, and the digesting — diffs, causes,
check verdicts — is deferred, because deferring it costs nothing and blocking on it costs days.

What is NOT captured here is anything derivable from files that survive in holding: source greps,
the model JSONs, the transcript. Those are analysis inputs and they keep.
"""
import json
import os
import subprocess
import sys
import datetime

LAB = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
sys.path.insert(0, os.path.join(LAB, "tools", "judge"))
AS = os.path.join(LAB, "tools", "runner", "as_runner.sh")

from resolve_checks import bazel_executables, workspace_usable  # noqa: E402


def as_runner(cwd, *cmd, timeout=900):
    """Run verbatim as runner and return (rc, stdout, stderr). Never raises."""
    try:
        p = subprocess.run([AS, cwd, "--"] + list(cmd), capture_output=True, text=True, timeout=timeout)
        return p.returncode, p.stdout, p.stderr
    except Exception as e:  # noqa: BLE001 - a failed capture must be reported, never fatal
        return 1, "", f"{type(e).__name__}: {e}"


def main():
    if len(sys.argv) < 2:
        sys.exit("usage: capture_live.py runs/NNN-slug")
    D = os.path.abspath(sys.argv[1].rstrip("/"))
    tj = os.path.join(D, "run", "target.json")
    if not os.path.exists(tj):
        sys.exit(f"no {tj}")
    if not os.path.exists(os.path.join(D, "run", "finished_at")):
        sys.exit("REFUSING: run has not finished; capture belongs after the run, not during it")
    ws = json.load(open(tj))["workspace"]

    out = os.path.join(D, "judge", "live-capture")
    os.makedirs(out, exist_ok=True)
    man = {"captured_at": datetime.datetime.now().astimezone().isoformat(),
           "workspace": ws, "commands": [], "note": (
               "Raw output of the probes that need the live workspace, taken before to_holding.sh "
               "expunges the Bazel output base. resolve_checks.py reads these when the tree is gone. "
               "Verdicts are NOT stored here: this is the record, not the digest.")}

    if not workspace_usable(ws):
        man["usable"] = False
        man["why"] = "the workspace could not be entered at capture time; nothing to capture"
        json.dump(man, open(os.path.join(out, "manifest.json"), "w"), indent=2)
        print("workspace not usable: nothing captured (recorded as such)")
        return 0

    paths, src = bazel_executables(ws, D)

    # ⚠ At CAPTURE time `judge/verify/runtime-pairs.tsv` does not exist yet — verify_run.sh writes it
    # later — so bazel_executables() always falls back to its `bazel-bin` scan, which is the path
    # check_pie's own docstring records as unreliable (one run: 1,059 candidates, not one executable).
    # On openttd it returned 200 runfiles symlinks and manifests, `file` said "symbolic link to ..."
    # and "ASCII text", and `pie` degraded to "could not run" on a run whose binaries were fine.
    #
    # So do not trust a name-based scan: ASK `file` which candidates are ELF executables and keep
    # those. One extra command, and the enumeration then rests on the artifact rather than on a
    # filename heuristic — the same standard the rest of the judge is held to.
    if paths:
        rc, so, _ = as_runner(ws, "bash", "-c",
                              'for f in "$@"; do [ -f "$f" ] || continue; '
                              'case "$(file -bL "$f" 2>/dev/null)" in *"ELF"*"executable"*) printf "%s\\n" "$f" ;; esac; '
                              'done', "_", *paths)
        elf = [l for l in so.splitlines() if l.strip()]
        man["candidates_scanned"] = len(paths)
        if elf:
            paths, src = elf, f"{src}, filtered to ELF executables by `file`"
        else:
            # Widen once: the scan's exclusions may have skipped the real binaries entirely.
            rc, so, _ = as_runner(ws, "bash", "-c",
                                  'B=$(readlink -e bazel-bin 2>/dev/null) || B=$(bazel info bazel-bin 2>/dev/null) || exit 1; [ -d "$B" ] || exit 1; '
                                  'find -L "$B" -maxdepth 8 -type f -executable -not -path "*/_objs/*" '
                                  '-not -path "*.runfiles/*" -print0 2>/dev/null | head -z -n 2000 | '
                                  'while IFS= read -r -d "" f; do '
                                  'case "$(file -bL "$f" 2>/dev/null)" in *"ELF"*"executable"*) printf "%s\\n" "$f" ;; esac; done')
            wide = [l for l in so.splitlines() if l.strip()]
            if wide:
                paths, src = wide, "a widened bazel-bin scan, filtered to ELF executables by `file`"
            else:
                man["no_elf_found"] = ("neither the standard scan nor a widened one found an ELF "
                                       "executable; pie and ldd will be undetermined for this run")

    man["enumeration_source"] = src
    man["executables"] = len(paths)
    with open(os.path.join(out, "enumeration.txt"), "w") as f:
        f.write(f"# source: {src}\n")
        for p in paths:
            f.write(p + "\n")

    if not paths:
        man["usable"] = True
        man["why"] = f"no Bazel-built executable to probe ({src})"
        json.dump(man, open(os.path.join(out, "manifest.json"), "w"), indent=2)
        print(f"no executables to capture ({src})")
        return 0

    # `file -b`, one line per path, in enumeration order — exactly what check_pie parses.
    cmd = 'printf "%s\\n" "$@" | xargs -r -d "\\n" file -bL 2>/dev/null'
    rc, so, se = as_runner(ws, "bash", "-c", cmd, "_", *paths)
    open(os.path.join(out, "file.txt"), "w").write(so)
    man["commands"].append({"what": "file -bL on every enumerated executable, in order (-L: bazel-bin entries are symlinks)",
                            "argv": ["bash", "-c", cmd, "_", "<the enumerated paths>"],
                            "rc": rc, "stdout_bytes": len(so), "stderr": se.strip()[:400]})

    # Full `ldd` output per path, verbatim, with a header naming the path. ldd_evidence only counts
    # "not found" lines, but the whole output is kept: a later reader may want to see WHICH library.
    cmd = ('for f in "$@"; do [ -f "$f" ] || continue; '
           'printf "===== %s\\n" "$f"; printf "file: %s\\n" "$(file -bL "$f")"; '
           'ldd "$f" 2>&1; printf "\\n"; done')
    rc, so, se = as_runner(ws, "bash", "-c", cmd, "_", *paths)
    open(os.path.join(out, "ldd.txt"), "w").write(so)
    man["commands"].append({"what": "ldd on every enumerated executable, full output, verbatim",
                            "argv": ["bash", "-c", cmd, "_", "<the enumerated paths>"],
                            "rc": rc, "stdout_bytes": len(so), "stderr": se.strip()[:400]})
    man["usable"] = True
    json.dump(man, open(os.path.join(out, "manifest.json"), "w"), indent=2)

    print(f"captured {len(paths)} executable(s) from {src}")
    print(f"  {out}/enumeration.txt  {out}/file.txt  {out}/ldd.txt")
    return 0


if __name__ == "__main__":
    sys.exit(main())
