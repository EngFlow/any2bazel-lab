# <study name>: one pair on <project>, as a trial of the procedure

> For a trial only: one pair, from which nothing about the skill will be concluded. A study that is
> meant to show something uses `PREREGISTRATION.template.md` and is reviewed before it is frozen
> ([STUDIES.md](../STUDIES.md) section 5). Delete this note.

**Frozen on <date>**, at the commit of the records root that adds this file or removes its DRAFT
mark, before any run was scaffolded. **The operator's approval:** "<their instruction to run the trial, quoted>" (<date>).
After this line the file changes only by dated amendments at its end.

## What is run, and what is not asked

One skill-arm run and one no-skill run of <project> at commit `<sha>`, the skill arm first (or the
other order; with one pair, arm and order cannot be separated). The question is whether the
procedure runs from end to end on this machine. Not asked: whether the skill helps. One run per arm
is not evidence of that, and no difference between the two runs will be reported as one.

## Frozen conditions

| condition | value |
|---|---|
| skill commit | `<sha>` (`tools/install_skill.sh --status`) |
| judge's differ | the same commit (`ls /srv/a2b/judge`) |
| lab tools | commit `<sha>` of the tools repository |
| client, model | Claude Code `<version>` (`A2B_HARNESS_VERSION`); `<model>` (`tools/lab_setting.sh model`) |
| account | <whose account the inner agents are logged in to; the operator's decision, with its date> |
| agent environment | the spec's `new_run_flags` |
| image, caps | the spec's `image`; `common.caps` |
| dependency snapshot | BCR `<commit>` (`git -C /srv/a2b/bcr-snapshot log -1`), not refreshed between the arms |
| intervention | none, except the stop rules below |

## What ends a run, and what voids one

A run ends when the agent exits; or by the spec's `stall_rule` (<idle> minutes idle, <n> without
progress); or at <N> minutes of wall clock, the operator's ceiling, which no tool watches: the
outer agent watches the clock and ends the run with `tools/monitor/stop_run.sh` when it passes.

Void, and replaced by a new run: the no-skill arm is `CONTAMINATED`; another model answered; a usage
limit or a lapsed login ended it; the host-safety abort fired; the dependency snapshot changed
between the arms. A run in which the agent gave up, stalled or left a broken build is a result.

## What will be reported

Each run's own results, the pair table of `tools/compare_runs.py --pairs`, and every place the
procedure did not go as the documents describe.

## Amendments

None.
