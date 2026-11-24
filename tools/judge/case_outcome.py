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

"""The per-case decision for a test case matched inside an aggregated Bazel target, and the
reference-side evidence it needs. Imported by verify_run.sh's tests step; tested by
tools/judge/tests/test_case_outcome.sh with synthetic logs.

A gtest SKIP exits 0, so ctest records a skipped reference case as PASSED. A case the migration skips
therefore matches only when the reference's OWN log shows that same case skipped (skip -> skip); a case the
reference ran and passed, and the migration skips, did not pass (pass -> skip). With no reference log the
case is neither: it is unmatched, and the verdict becomes needs_review. (The first rule
accepted any migration-side skip; an outside review found the premise unenforced. xbmc's one accepted skip
was genuinely skip -> skip.)
"""
import re

NO_REFERENCE_LOG = "__NO_REFERENCE_LOG__"
_SKIP = re.compile(r"^\[  SKIPPED \] (\S+)", re.M)


_BLOCK = re.compile(r"^=+ Test output for (//\S+?):\n(.*?)^=+$", re.M | re.S)
_CASE = re.compile(r"^\[\s+(OK|FAILED|SKIPPED)\s+\] (\S+?\.\S+?)(?: \(\d+ ms\))?$", re.M)


def bazel_case_status(log_text):
    """{target: {case: 'OK'|'FAILED'|'SKIPPED'}} from the gtest lines inside each `Test output for` block
    of a `bazel test --test_output=errors` log (the output of the targets that failed)."""
    out = {}
    for blk in _BLOCK.finditer(log_text):
        d = out.setdefault(blk.group(1), {})
        for m in _CASE.finditer(blk.group(2)):
            d[m.group(2)] = m.group(1)
    return out


def reference_skips(log_text):
    """Case names gtest reports skipped in a ctest LastTest.log. The summary line `[  SKIPPED ] 1 test,
    listed below:` is not a case (it has no `.`), and is dropped."""
    return {m.group(1) for m in _SKIP.finditer(log_text) if "." in m.group(1)}


def decide(statuses, name, ref_skipped):
    """statuses: the case's gtest outcome in each matched target ('OK', 'FAILED', 'SKIPPED').
    ref_skipped: reference_skips() of the reference log, or {NO_REFERENCE_LOG} when there is none.
    Returns 'ok', 'fail', or 'unmatched' (no evidence either way)."""
    if NO_REFERENCE_LOG in ref_skipped and "SKIPPED" in statuses and all(x in ("OK", "SKIPPED") for x in statuses):
        return "unmatched"
    ok = all(x == "OK" or (x == "SKIPPED" and name in ref_skipped) for x in statuses)
    return "ok" if ok else "fail"
