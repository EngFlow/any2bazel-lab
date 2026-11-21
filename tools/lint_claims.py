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

"""Refuse abstracted verification claims in the documents that carry this lab's evidence.

    python3 tools/lint_claims.py [PATH...]        # default: the scope list below

WHY (the lab's operator, on a review document):

    "Verified by the outer agent" ought to be, if present at all, a preamble for the next part
    which specified explicitly what that verification consisted of. I would prefer verbose,
    literal records of what verification consisted of. Digesting that verification data into
    e.g. a summary for human eyes ought to occur as late as possible.

The failure this catches is not a lie. It is an *abstraction*: "verified" reads identically whether
a reviewer ran a program and showed its output or whether I typed three greps and forgot them. In
that file the two cases sat in the same column until two counsels pulled them apart.

So a past-tense verification claim in a scoped file must carry, on its own line or the next, one of:

  [ran V0007]            an entry in the verification log — tools/vlog.sh holds the literal
                         command and its literal output
  a path that exists     the artifact the claim reads off (runs/042-.../judge/measures.json)
  `backticked command`   the command itself, written out
  accepted on reading    the honest label for "I read it and believed it, I did not run it"
  [unverified]           the honest label for a claim not checked at all

The scope is deliberately narrow and explicit (SCOPE below). This rule is not retrofitted across
the whole back catalogue: it applies where evidence claims are being made now, and the list grows
as studies produce documents.

Exit 0 clean, 1 with violations, 2 on usage error.
"""
import json
import os
import re
import sys

# What is linted when no file is named: every run's RESULTS.md, unless the records root's
# conditions/history.json gives its own list as "claims_lint_scope" (tools/runlib.py, history). A lab
# that adopted this lint part-way lists there the documents and the runs written since.
SCOPE = ["runs/*/RESULTS.md"]

# Past-tense/passive claims that something WAS established. Present-tense descriptions of what a
# tool does ("verify_run.sh verifies...") are not claims about an outcome and are not linted.
CLAIM = re.compile(
    r"\b(?:re-)?(?:verified|confirmed|validated|proven|proved|demonstrated|checked|reproduced)\b",
    re.I,
)
# Prose that is *about* the rule or the vocabulary rather than making a claim.
META = re.compile(r"accepted on reading|\[unverified\]|\[ran V\d+\]|lint_claims|vlog\.sh", re.I)
# Hypothetical, conditional or instructional: no outcome is being asserted.
HYPOTHETICAL = re.compile(
    r"\b(?:would|should|could|must|might|if|whether|unless|suppose|hypothetical|ought)\b", re.I)
# "verified by X" NAMES the method, which is what the rule asks for — unless X is an agent, which is
# the exact abstraction that started this ("verified by the outer agent").
BY_AGENT = re.compile(
    r"(?:verified|confirmed|validated|checked|reproduced)\s+by\s+[`'\"]?"
    r"(?:the\s+)?(?:outer\s+agent|agent|me|us|myself|Claude|the\s+author|hand)\b", re.I)
REPORTED = re.compile(
    r"\b(?:argument|claim|assertion|argues?|argued|claims?|claimed|says?|said|notes?|noted|"
    r"reports?|reported|believes?|believed|asserts?|asserted)\b[^.]{0,40}\bthat\b", re.I)
BY_METHOD = re.compile(
    r"(?:verified|confirmed|validated|checked|reproduced|proven|proved|demonstrated)\s+by\s+[`'\"]?\w+", re.I)
CITE_RAN = re.compile(r"\[ran V\d{4}\]")
CITE_READ = re.compile(r"\[read: ([^\]]+)\]")
BACKTICK = re.compile(r"`([^`]+)`")
PATHISH = re.compile(r"\b(?:runs|tools|studies|verification)/[\w./*-]+")


def has_evidence(text: str, root: str) -> bool:
    if CITE_RAN.search(text) or "accepted on reading" in text.lower() or "[unverified]" in text:
        return True
    for m in CITE_READ.finditer(text):
        if os.path.exists(os.path.join(root, m.group(1).strip())):
            return True
    for m in PATHISH.finditer(text):
        p = m.group(0).rstrip(".,;:)")
        if os.path.exists(os.path.join(root, p)) or "*" in p:
            return True
    # A command written out in backticks is itself the literal record, if it looks like one.
    for m in BACKTICK.finditer(text):
        tok = m.group(1).strip().split()
        if tok and (tok[0] in ("git", "grep", "ls", "python3", "bazel", "cmake", "ctest", "ldd",
                               "sha256sum", "diff", "find", "jq", "bash", "sed", "awk", "readelf")
                    or tok[0].startswith("tools/")):
            return True
    return False


def expand(patterns, root):
    import glob
    out = []
    for p in patterns:
        hits = sorted(glob.glob(os.path.join(root, p)))
        out.extend(hits)
    return out


def main(argv):
    sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
    from lab_env import records_root
    root = records_root(None)   # the records root where one is set; else the root this file was reached under
    from runlib import history
    files = argv[1:] or expand(history(root).get("claims_lint_scope") or SCOPE, root)
    if not files:
        print("lint_claims: nothing in scope exists yet", file=sys.stderr)
        return 0
    violations = []
    for f in files:
        if not os.path.exists(f):
            print(f"lint_claims: {f} does not exist", file=sys.stderr)
            return 2
        lines = open(f).read().splitlines()
        in_fence = False
        for i, line in enumerate(lines):
            if line.lstrip().startswith("```"):
                in_fence = not in_fence
                continue
            if in_fence or line.lstrip().startswith(">"):
                continue  # fenced output is itself literal; quoted blocks are someone else's words
            m = CLAIM.search(line)
            if not m or META.search(line):
                continue
            # A claim word inside quotes is being discussed, not asserted.
            if re.search(r'["“‘\']\w*' + re.escape(m.group(0)) + r'\w*["”’\']', line, re.I):
                continue
            if HYPOTHETICAL.search(line):
                continue
            # Someone else's claim, reported and attributed, is not this document asserting it.
            if REPORTED.search(line[:m.start()]):
                continue
            window = "\n".join(lines[i:i + 2])
            wide = "\n".join(lines[i:i + 3])
            # The by-clause often wraps to the next line, so test it against the window.
            if BY_METHOD.search(wide) and not BY_AGENT.search(wide):
                continue
            if not has_evidence(window, root):
                violations.append((os.path.relpath(f, root), i + 1, line.strip()))
    for f, n, line in violations:
        print(f"{f}:{n}: verification claim with no evidence beside it")
        print(f"    {line[:150]}")
    if violations:
        print(f"\n{len(violations)} claim(s) to either cite or label. "
              f"Cite with [ran V####] (tools/vlog.sh), a path, or the command; "
              f"label honestly with 'accepted on reading' or [unverified].")
        return 1
    print(f"lint_claims: {len(files)} file(s) in scope, every verification claim carries its evidence")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
