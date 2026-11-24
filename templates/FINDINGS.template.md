# Findings

Copy this file to `FINDINGS.md` in your records root. It holds what your runs established, one entry
per finding, numbered F1, F2, ... in the order the entries are added and never renumbered.
[STUDIES.md](../STUDIES.md) in the tools repository says where findings sit in a study.

Each heading names where the finding's evidence is: the run or runs it rests on, or, for a finding
made outside a run (while validating a target's image, or auditing a tool), the verification-log
entry that holds the command and its output. A run's `MANIFEST.md` and `RESULTS.md` list the
findings it contributed to in their `findings:` header field. Findings about the skill are what a
proposal in `SKILL-FEEDBACK.md` may cite.

Status labels: **established** (verified from artifacts), **observed** (seen once, not yet
reproduced), **open** (a question raised, not answered).

An entry is not rewritten when later runs change it. Add a dated update under it, and when a
statement in it turns out to be wrong, mark the place and name the entry in `ERRATA.md` that
corrects it.

What `tools/validate_runs.py` checks, exactly:

- A finding exists if a line starts with `### F` and a number. Findings cited by a run's header or
  by a proposal must exist.
- In a heading of the form `### F7 — title`, with a space, an em dash and a space after the id, the
  rest of the line must contain `run 012` or `runs 012, 013` (three-digit run numbers), or
  `[ran V0123]` or `[ran V0123, V0124]` (four-digit verification ids). A heading with neither is
  reported as a problem.
- A heading that puts anything but ` — ` after the id is reported as a problem, because its
  evidence could not be checked.
- Nothing else. The status label and the body are not read.

<!-- An entry. It is indented here so that the validator does not count it; yours starts at the
     left margin.

    ### F1 — What was established, as one sentence · **observed** · run 012

    What happened, with the numbers, in which runs and on which projects. What it does not show.

    **Consequence:** what the lab now does differently, or which proposal it feeds.

    > **Update (the date):** what later runs added, with their numbers.

A finding from outside a run ends its heading with the verification entry instead:

    ### F2 — What was established · **established** · the target's image validation [ran V0123]
-->

---

## About the skill

## About cost and process

## Open questions
