# Feeding results back to the skill

This page says how to turn what your runs showed into a change the skill's maintainers can
evaluate. It is one page because the method is short: say what happened, propose one change, show
that the change does what you say, and say what you did not show.

## 1. A finding first

A proposal rests on findings, and on nothing else. Before proposing anything, write down in
`FINDINGS.md`, in your records root, what the runs established: what happened, in which runs, on
which projects, with a status label and the run or verification entry it rests on.
[templates/FINDINGS.template.md](templates/FINDINGS.template.md) has the form, and
`tools/validate_runs.py` checks it. "The agent ignored the instruction to stop in 13 of the 13 runs
where it applied" is a finding. "The stop instruction is unclear" is an opinion about the cause.

## 2. One proposal, one problem

Keep proposals in `SKILL-FEEDBACK.md` in your records root, one entry each
([templates/SKILL-FEEDBACK.template.md](templates/SKILL-FEEDBACK.template.md)). An entry says:

- **what the skill says or does now**, quoted, at the commit you ran;
- **what happened in runs**, by reference to the findings, with counts: how many runs, of how many
  where it could have happened, on which projects;
- **the change you suggest**, as the words or the code you would write;
- **what it would cost** an agent or a build that follows it, if anything.

An entry's heading ends with the findings the proposal rests on, in the form `[F3]` or `[F3, F7]`.
The validator refuses a proposal that cites a run number or a document section instead, because
neither is written-up evidence.

## 3. Implement it before you argue for it

Make the change as a commit on a branch of a second clone of any2bazel, one proposal per commit.
Keep that clone apart from the one the lab installs from (`ANY2BAZEL_SRC`, which the lab never
modifies). Then run the skill's own tests. The first lab implemented twenty-five proposals this way
and found six that were wrong or incomplete as written; none of the six had looked wrong on the
page.

## 4. Run it

A proposal that has only been reasoned about is a hypothesis. Install the branch as the skill under
test (`ANY2BAZEL_SRC=<that clone> tools/install_skill.sh <commit>`). Install the judge for it too
(`ANY2BAZEL_SRC=<that clone> tools/judge/install_judge.sh <commit>`), or pin the differ your earlier
runs were judged with (`A2B_JUDGE_SHA` in `lab.local.conf`). Then run migrations with the branch:

- the projects where the problem showed, to see whether it is gone;
- projects where the change should make no difference, as controls;
- more than one run where you can afford it. One run per project shows that something can happen,
  not how often.

Write down what will count as "fixed", "not fixed" and "a new problem" before the first of those
runs, as an amendment to your study ([STUDIES.md](STUDIES.md)). Criteria written after the results
are known only describe the results.

## 5. Measure what the change costs

Ask what else your change makes an agent or a build do, and measure that too. The first lab
proposed that a migration reproduce a project's git-derived version stamp. The proposal worked: in
eight migrations the built program reported the right version, where earlier migrations had
reported the project's placeholder for "unknown". The lab measured what a stamp costs only when a
reviewer asked. In five of the eight, each new commit caused more rebuilding under Bazel than under
the project's own build, and in one, 1,701 code generator actions reran on every commit. The
revised proposal, and a script that checks the stamp's scope, came out of that measurement. The
runs had not flagged the cost, because nothing in them measured it.

## 6. What the pull request says

- The change in its final form, not the path to it.
- The evidence that it works: what was run, on what, with what result. Where there is none, say
  that there is none.
- What the runs do **not** show. If one project's result came out right for a reason other than
  your change, say so. If a check you added was never seen to catch what it is for, say so. Do not
  give a rate from one run per project.
- Nothing that asks the reader to trust the lab: no counts of command-line differences offered as
  a score, and no comparison of such counts between the two arms ([GUIDE.md](GUIDE.md), "Error
  count").

When a maintainer asks a question your runs cannot answer, that question is what your next run
should answer.
