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

"""The target spec's `path_map`, validated: the path-identity baseline both arms share.

    python3 tools/judge/spec_path_map.py runs/NNN [--spec FILE --target ID]

Prints the map as JSON on stdout (`{}` when the spec declares none), and **exits 2 with nothing on
stdout** if the map carries anything that is not path identity.

WHY IT EXISTS. The study's design asked for a per-target, reference-side path map, authored from the
REFERENCE ALONE before either arm ran and applied as the baseline in BOTH arms — so that at XL the
judge is not tuned on the arm it is judging. The pilot showed the cost of not having one: one run's
authored config needed a correction pass worth 854 errors.

WHY IT REFUSES. `judge_parity.sh` already refuses a define, flag or link suppression in an authored
config. A `path_map` that could carry one would be a way around that refusal rather than an oversight,
and it would be the most attractive place to put one, since it applies to both arms at once and is
written before anyone can see what it would hide. Only `include_map`, `source_map`, `target_map` and
`dep_map` are allowed.

Used by `judge_parity.sh` (skill arm, passed into the runner because `normalize_own_config.py` runs
inside the container and cannot read the lab's spec) and by `author_path_identity.py` (no-skill arm,
which reads it directly).
"""
import argparse
import json
import os
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
from runlib import study_of  # noqa: E402

PATH_IDENTITY_KEYS = ("include_map", "source_map", "target_map", "dep_map")


def load(run_dir, spec=None, target=None):
    """(map, note). Raises SystemExit(2) if the map is not path identity."""
    if not (spec and target):
        try:
            study = study_of(json.load(open(f"{run_dir}/run/target.json")))
            spec, target = spec or study.get("spec"), target or study.get("target")
        except (OSError, ValueError, KeyError):
            return {}, "no spec recorded for this run"
    if not (spec and target):
        return {}, "no spec recorded for this run"
    try:
        pm = (json.load(open(spec))["targets"][target] or {}).get("path_map")
    except (OSError, ValueError, KeyError):
        return {}, f"spec {spec} [{target}] unreadable"
    if not pm:
        return {}, f"spec {spec} [{target}] declares no path_map"
    bad = sorted(k for k in pm if k not in PATH_IDENTITY_KEYS)
    if bad:
        print(f"REFUSING: the spec's path_map for {target} carries {bad}, which is not path identity. "
              f"Allowed: {', '.join(PATH_IDENTITY_KEYS)}. A suppression belongs in neither arm's "
              f"baseline.", file=sys.stderr)
        raise SystemExit(2)
    n = sum(len(v) for v in pm.values() if isinstance(v, (list, dict)))
    return pm, f"spec path_map from {spec} [{target}]: {n} entries across {', '.join(sorted(pm))}"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("run")
    ap.add_argument("--spec")
    ap.add_argument("--target")
    a = ap.parse_args()
    pm, note = load(a.run.rstrip("/"), a.spec, a.target)
    print(json.dumps(pm))
    print(note, file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main())
