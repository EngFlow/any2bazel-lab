# <Study name>: <the question, in a few words>

Copy this file to `studies/<study>/PREREGISTRATION.md` in your records root and replace the text
under each heading. [STUDIES.md](../STUDIES.md) in the tools repository says how the parts fit
together. A study that tests a change against a baseline, with no hypotheses to tally, needs the
same sections except 7, and puts its weight on section 8.

> **Status.** Say which sections are frozen, on what date, at which commit of the records, and
> quote the operator's approval in their words. Say that no run of the study had started. From
> that line on, the frozen sections change only by dated amendments at the end of the file.

## 1. The question

One paragraph: what the study asks, and of which arms. Then what it does not ask, which is where a
reader is told which conclusions the runs will invite and the design cannot support. The first
lab's second study said there that it did not ask which arm is cheaper for the same work, because
the prompt lets each arm choose how much work to do.

## 2. What the pilot changed

If a pilot was run, what it changed in this design, item by item, and the statement that its runs
are not part of the study's evidence.

## 3. Frozen conditions

A table with one row per condition: its value, and the tool that enforces or records it. Skill
commit, the judge's differ, the commit of the lab's tools, the client's version, the model's full
id, the prompt, the agent's environment variables, the image per target, caps, the dependency
snapshot and when it may be refreshed, the Bazel version, what may intervene in a run, and what the
outer agent may do while a run is live. A condition with no enforcing tool should say so: the first
lab froze "a monitor on every run" with nothing that refused a run without one, and eight runs were
made without it before anyone noticed.

## 4. Targets

Where the candidates came from, the screen, and the probe measurements. The set, with each
project's tier, translation units and test count, and the reason each is in it. What was excluded
and why. What cannot be checked about which targets (a project with no test suite can show that a
migration builds, not that it behaves). The order of targets, the order of the two arms within a
pair, and what may be reordered when a target is blocked.

## 5. Runs, and what ends or voids one

How many runs per target and arm, and how many at once. What ends a run besides the agent exiting
(a wall-clock limit, a stall rule), stated as numbers. Then a table of events and outcomes: which
make a run void and re-run (contamination, the agent's process killed for memory, a usage limit, a
condition that did not hold), and which count as results (the agent gave up, its build broke, its
own build was killed for memory). The first lab wrote this table for its second study, and in its
third still had to add a stall rule by amendment, during a run that had been idle for 70 minutes.

## 6. Measures

Each measure, the tool that computes it, and its unit. Name the unit exactly: the first lab counted
tests in ctest entries, which were single cases on one project and whole suites on another, and had
to redefine the measure after the analysis. For each measure, say what value a run gets when the
measure cannot be taken, and which measures need the run's live workspace.

## 7. Hypotheses and decision rules

First the rules that apply to all of them: the unit (a completed pair), how ties count, what a
missing input does to a denominator, how a run with no working build is counted, and the smallest
number of pairs below which nothing is decided. Then a table: each statement, the result that
supports it, the result that refutes it, with thresholds as proportions. Everything between the two
is inconclusive. For each hypothesis, count the targets it can apply to before freezing. With one
run per arm per project, say here that the results are patterns across projects and that no
significance test will be made.

## 8. Criteria for a change under test

For a study of a change to the skill: one row per change, with the project it is tested on, what
earlier runs did (the baseline, cited), what result means it is fixed, and what result would be a
new problem. Then the list of ways any run can be worse than its baseline, with tolerances. Mark
which criteria a script reads from the records and which a person reads from the transcript.

## 9. Classification

Who or what classifies a difference between the two builds, by which rule table, at which commit.
What happens to a value no rule names: who classifies it, whether they know the arm, and how the
new rule is applied to every earlier run. The first lab distinguished filling a gap in the rules
from overriding a rule, and treated only the second as a change of a prior decision.

## 10. Drift

What is compared against time, and what is recorded for each run so that it can be: the start
time, the dependency snapshot, the reason for any deferral.

## 11. What will be written

The results document and its order: deviations from this design first, then each hypothesis
against its rule, with every result that goes against a hypothesis said as such, then what could
not be evaluated, per target. When the analysis is computed (once, at a stated point, by a script
committed before it runs) and what later additions are called.

## 12. What this cannot show

Threats to validity, written before the runs: the sample size per cell, how the targets were
selected, what the outer agent knows that a blind judge would not, the known defects of the
instruments, and what the inner agent can see of the lab.

## 13. Estimate

Runs, hours and notional cost, with the earlier runs the figures come from. Record the actual
figures beside them afterwards. The first lab's third study estimated 4 to 6 hours of runs and $75
to $120 from the same projects' earlier runs; its first ten runs took 9.6 hours and $190.

## 14. Before the first launch

A numbered list of what must be true, each with its state: images validated, the specs complete, the
skill installed and recorded, the operator's approval; and, filled in after each target's first run
is scaffolded (a reference needs a run directory), references built and the judge checked on each.

## 15. Decisions the operator made

Each decision the design needed, its outcome, and the operator's words where they are short.

## 16. Review record

Who or what reviewed each draft, what they found, what was accepted and what was not. The first
lab had its second study's draft reviewed five times before freezing; the first review found four
of six hypotheses undecidable as written.

## Amendments

Nothing above this line changes after the freeze. Each amendment is dated, names the sections it
touches and the runs it affects, says whether it was made before or after its effect on the results
was known, and quotes the operator's ruling. Where an amendment changes what was measured, results
are reported under both rules.

<!-- An amendment:

### A1 (YYYY-MM-DD, before run NNN): what changes, in a few words

**Touches:** the sections. **Affects:** the runs, or "no run yet".

What the frozen text says, what was observed, and the new rule. Whether any recorded result
changes, and how that was checked.
-->
