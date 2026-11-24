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

"""Targets declared, built and failed, from a Build Event Protocol JSON file on stdin.

    bazel build //... --keep_going --build_event_json_file=bep.json;  bep_targets.py < bep.json

Declared: every label Bazel configured, or tried to (an analysis failure still has a targetConfigured id),
except those it skipped. Built: every label whose targetCompleted event says success. Everything declared
and not built failed.

Skipped: a label whose targetCompleted event is `aborted` with reason SKIPPED. That is how Bazel reports a
target that `//...` matched and that is incompatible with the platform (`target_compatible_with`); the
build's exit status is 0 with such targets in it. They are listed apart and are not counted as declared:
counted as failed, they made a build that exited 0 read "54 of 55 targets built".
"""
import json
import sys


def count(lines):
    declared, built, skipped = set(), set(), set()
    for line in lines:
        try:
            e = json.loads(line)
        except ValueError:
            continue
        i = e.get("id", {})
        if "targetConfigured" in i:
            declared.add(i["targetConfigured"]["label"])
        if "targetCompleted" in i:
            lab = i["targetCompleted"]["label"]
            declared.add(lab)
            if e.get("completed", {}).get("success"):
                built.add(lab)
            elif (e.get("aborted") or {}).get("reason") == "SKIPPED":
                skipped.add(lab)
    skipped -= built            # built in one configuration, skipped in another: it built
    declared -= skipped
    failed = sorted(declared - built)
    return {"targets_declared": len(declared), "targets_built": len(built),
            "targets_failed": failed[:200], "targets_failed_count": len(failed),
            "targets_skipped": sorted(skipped)[:200], "targets_skipped_count": len(skipped)}


if __name__ == "__main__":
    print(json.dumps(count(sys.stdin)))
