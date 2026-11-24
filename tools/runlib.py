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

"""Shared loading of a run's records. Used by build_index.py and validate_runs.py.

A run directory holds two kinds of record:
  MANIFEST.md, RESULTS.md       YAML frontmatter (the structured header) + prose
  run/*.json                    machine-written: target, metrics, isolation, resources
"""
from __future__ import annotations

import glob
import json
import os
import re

import yaml

import sys  # noqa: E402

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from lab_env import records_root  # noqa: E402

# The records root where one is set; else the root this file was reached under (scratch trees in tests).
ROOT = records_root(None)


def header(path: str):
    """(dict, None) on success; (None, reason) if missing or unparseable."""
    if not os.path.exists(path):
        return None, "missing"
    m = re.match(r"^---\n(.*?)\n---", open(path, errors="ignore").read(), re.S)
    if not m:
        return None, "no YAML frontmatter"
    try:
        return yaml.safe_load(m.group(1)) or {}, None
    except yaml.YAMLError as e:
        return None, f"unparseable: {e}"


def _json(path: str) -> dict:
    try:
        return json.load(open(path))
    except (OSError, ValueError):
        return {}


# --- Names the first lab's records used ---------------------------------------------------------------
# These tools were written inside one lab, and that lab's stored runs carry names taken from its own
# studies and amendments. The tools never WRITE those names: they write the names on the left. They
# READ the name on the left first, and the name on the right where a record has only that, so the
# first lab's records, and any made with the tools before the names changed, still read. This table and
# the three functions under it are the only place in the Python tools that knows the old names; the
# shell tools' copy is at the end of tools/lab_env.sh.
FIRST_LAB_NAMES = {
    "study": "s01",                        # run/target.json: the run's study record (spec, target, arm,
                                           # phase, wave, prep), written by tools/wave/manifest_fill.py
    "measures": "s02",                     # judge/verify.json: the summary of judge/measures.json
    "measures.json": "s02.json",           # judge/: the file tools/judge/run_measures.py writes
    "tests.cases.json": "tests.a15.json",  # judge/: the file tools/judge/case_level_tests.py writes
}


def named(d, key: str, default=None):
    """d[key], or the value under the name the first lab's records used for it, or `default`."""
    if isinstance(d, dict):
        for k in (key, FIRST_LAB_NAMES.get(key)):
            if k is not None and k in d:
                return d[k]
    return default


def study_of(target) -> dict:
    """A run's study record, from its run/target.json as a dict: what tools/wave/scaffold.sh recorded of
    the spec, target, arm, phase, wave and prep. {} for a run made without a spec (a bare new_run.sh)."""
    s = named(target, "study")
    return s if isinstance(s, dict) else {}


def judge_file(run_dir: str, name: str) -> str:
    """The path of a run's judge/<name>. Where that does not exist and the file the first lab's records
    used for it does, that file's path: for reading only. A tool that writes names its file itself."""
    j = os.path.join(run_dir.rstrip("/"), "judge")
    old = FIRST_LAB_NAMES.get(name)
    if old and not os.path.exists(os.path.join(j, name)) and os.path.exists(os.path.join(j, old)):
        return os.path.join(j, old)
    return os.path.join(j, name)

def retire_old_name(run_dir: str, name: str) -> None:
    """Call after writing a run's judge/<name>. If the run also has the file the first lab's records used
    for it, remove that file and say so: the run then has one record and not two that can come to disagree.
    A document that cites the old file by name (a RESULTS.md's evidence line) needs the new name."""
    old = FIRST_LAB_NAMES.get(name)
    j = os.path.join(run_dir.rstrip("/"), "judge")
    if old and os.path.exists(os.path.join(j, name)) and os.path.exists(os.path.join(j, old)):
        os.remove(os.path.join(j, old))
        print(f"note: {j}/{old} is superseded by {j}/{name} and was removed; anything that cites the old "
              f"file by name (this run's RESULTS.md, a study's documents) needs the new name.", file=sys.stderr)


def load_run(d: str) -> dict:
    d = d.rstrip("/")
    man, _ = header(f"{d}/MANIFEST.md")
    res, _ = header(f"{d}/RESULTS.md")
    return {
        "dir": d,
        "id": os.path.basename(d).split("-")[0],
        "name": os.path.basename(d),
        "man": man or {},
        "res": res or {},
        "target": _json(f"{d}/run/target.json"),
        "metrics": _json(f"{d}/run/metrics.json"),
        "isolation": _json(f"{d}/run/isolation.json"),
        "resources": _json(f"{d}/run/resources.json"),
    }


def history(root: str = ROOT) -> dict:
    """conditions/history.json of the records root, or {}: what a lab's own past makes true of its early
    runs, kept with the records because it is about them. The tools apply every rule to every run unless
    this file says a rule began at some run. Keys the tools read:
      scaffold_required_from   int: runs from this number on must have been made from a study's spec
                               (tools/runner/collect_run.sh). Absent: no such requirement.
      frozen_checks_from       int: the first run held to its spec's frozen conditions
                               (tools/runner/frozen_conditions.py). Absent: every run is.
      connector_check_from     int: runs before it may carry account connectors in their transcripts
                               (frozen_conditions.py). Absent: every run is checked.
      claims_lint_scope        list of globs, relative to the records root, that tools/lint_claims.py
                               lints when given no files. Absent: every run's RESULTS.md.
      index_notes              {"conditions": text, "replicated": text}: two passages
                               tools/build_index.py places in the index. Absent: none.
      wave_machine             the machine and caps of waves made before tools/wave/launch_wave.sh
                               recorded them in each wave.json: {"cores", "mem_bytes", "slice_mem_max",
                               "slice_cpu_quota", and optionally "run_mem_max", "run_cpu_quota"}, in
                               the form of the settings ("64G", "2800%"). tools/wave/summarize.py.
      wave_field_aliases       {"field": ["an earlier name of it", ...]}: fields of wave.json that a
                               lab's early waves recorded under another name. summarize.py.
    """
    try:
        with open(os.path.join(root, "conditions", "history.json")) as f:
            h = json.load(f)
        return h if isinstance(h, dict) else {}
    except (OSError, ValueError):
        return {}


def all_runs(root: str = ROOT) -> list[dict]:
    return [load_run(d) for d in sorted(glob.glob(os.path.join(root, "runs", "[0-9][0-9][0-9]-*")))]


def get(d, *path, default=None):
    for p in path:
        if not isinstance(d, dict) or p not in d:
            return default
        d = d[p]
    return d
