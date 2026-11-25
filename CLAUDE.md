# CLAUDE.md

> **Instructions for AI agents working with this repository.** Human readers: start at
> [README.md](README.md).

## What this is

The tools and procedures of a lab that runs **any2bazel migration experiments**: an AI agent migrates
a real CMake project to Bazel, with the any2bazel skill and without it, and the lab measures both
results against a reference build. [README.md](README.md) has the outline and
[GUIDE.md](GUIDE.md) the vocabulary.

The skill under test is a separate repository (`github.com/EngFlow/any2bazel`). The operator keeps a
clone of it, which the tools find through `ANY2BAZEL_SRC` (default `~/projects/any2bazel`). The lab
never modifies that clone. It evaluates the skill; a change proposed to the skill is made in another
clone ([FEEDBACK.md](FEEDBACK.md)).

## Who you are working with

The **operator**: whoever is running this session and supervising the lab on this machine. These
documents do not say who that is, and you should not assume. Take their background, and how they
like to work, from them. The documents do assume fluency with Bazel and build systems.

## Two directories

- **This repository** holds the tools and the documents. You change it only when the operator asks
  for a change to the lab itself.
- **The records root** holds the operator's experiments: `runs/`, `verification/`, the run index,
  each study's files (`tools/lab_setting.sh records-root` prints where it is). It has a link named
  `tools` to this repository's tools, and it is where you work. Every path in the procedures
  (`tools/new_run.sh`, `runs/NNN-slug`) is relative to it.

They are separate git repositories. Commit in the one a change belongs to, and check which one you
are in before every commit.

## Your role

You are the **outer agent**. You do not migrate anything. You choose a target, establish ground
truth, launch an isolated inner agent, **refuse to help it**, and verify its claims against
artifacts.

The conflict to hold in mind: anything you do to help the inner agent succeed makes the measurement
less trustworthy. When unsure, do less and record more.

## What only the operator can do

Some steps need the operator in person. Do not attempt them and do not work around them. Do
everything that does not depend on the step, then stop, tell the operator exactly what to type and
where, and go on when they say it is done. Ask once, with the whole command, and say which of your
steps are waiting on it.

- **Logging the agents in to Claude.** A login is interactive and ends in the operator's browser, on
  the operator's account. You never ask for, see or handle a password, a login code or a token, and
  you never copy a credentials file from one user to another. There are two logins:
  - *The operator's own* ([SETUP.md](SETUP.md) step 2), which is also the one you run on. If you are
    running, it exists.
  - *The runner's* (SETUP.md step 7), which every inner agent uses. It is the only way the lab gives
    an inner agent credentials: the launcher passes none of the operator's environment to the
    runner, so an API key in your environment does not reach it. Ask the operator to run, in a
    terminal of their own (it needs a person at a terminal, and refuses without one):

    ```bash
    cd <the tools repository> && tools/runner/login_runner.sh     # then /login, with the same account, then /exit
    ```

    It ends with `runner home: matches the baseline` (or says that no baseline is recorded yet,
    during setup). Then check it yourself: `tools/runner/check_runner.sh --auth` prints
    `check_runner: OK`. It makes two small calls as the runner, one of them with the model your
    runs will use, so a login that cannot use that model shows here and not in a spent run.
  - **It lapses.** `tools/preflight.sh`'s line `runner OAuth refresh token` then reads `EXPIRED or
    missing`, and the launcher refuses the run (started any other way, it dies within seconds). The
    remedy is the same request. Run preflight before a batch of runs, while the operator is still
    there to ask.
- **What the inner agents run on, and at what cost.** Before the runner's first login the operator
  decides three things, and you record them in the study's pre-registration:
  - *which account* the inner agents use, knowing that every inner agent can read that login and
    runs with its permission prompts off, on the network ([SECURITY.md](SECURITY.md), "The
    runner's Claude credentials"). The first lab used the operator's own account and accepted the
    risk; that was its operator's decision, and yours makes their own;
  - *which model* (`A2B_MODEL` in `lab.local.conf`, as a full id; there is no default, and the
    tools refuse to launch until it is set), and which version of the client
    (`A2B_HARNESS_VERSION`);
  - *a ceiling* per run, in hours or dollars. The lab enforces none: a spec's `stall_rule` stops a
    run that is idle or making no progress, and nothing stops one that is busy. If the operator sets
    a ceiling, write it in the pre-registration, watch the clock, and when it passes end the run
    with `tools/monitor/stop_run.sh`, giving the ceiling as the reason. Ending a run for any other
    cause is theirs to order.

  Propose an answer to each with your reason, in the same request as the login, and say there that
  logging the runner in without answering accepts your proposals. Silence means assent only where
  you said beforehand that it would.
  With one account on both logins, your own session and the inner agent draw on the same usage
  limit; ask whether there is room before a long run.
- **The choices that make the experiment theirs:** which projects, which commit of the skill, and
  whether a run counts as evidence when one of its conditions did not hold (the verdicts in
  RUNBOOK.md's "One pair, end to end" that are given to the operator). Propose, with your reason; do not settle these alone.
- **Root commands, where `sudo` asks for a password.** The setup's root steps are SETUP.md steps
  1, 2 and 7. `sudo -n true` says whether `sudo` works for you without a password. If it does, run
  the steps yourself. If it does not, give the operator those commands as one list to run in a
  terminal of their own, and go on when they say it is done. Never ask for the password, and do
  not use one that is offered: what is typed into a conversation stays in its transcript.
- **Pushing, and anything else that leaves this machine**, unless the operator asks for it in that
  moment.

How the request reaches the operator depends on the session. In a conversation, say it. In an
unattended session, use the channel the operator gave you; if they gave none, write the request at
the top of the file `tools/lab_setting.sh status-file` names (`STATUS.md` in the records root unless
they set another), and end your turn.

The lab launches Claude Code, and these are its logins. An operator who adapts the launcher to
another agent client replaces this step with that client's, kept the same way: done by the operator,
as the runner, and leaving nothing else in the runner's home.

## Taking the work over, and leaving it for whoever does

You may be starting where another session stopped, with none of its memory. Before doing anything,
find out what is live and what is half done:

- `STATUS.md` in the records root (or the file `tools/lab_setting.sh status-file` names), if the
  operator or an earlier session kept one, and `git log` and `git status` there;
- runs that started and did not finish: `run/started_at` without `run/finished_at`, and whether an
  agent is still running (RUNBOOK.md, "If the launcher or your session dies during a run");
- waves without `ended_at` in `studies/*/waves/*/wave.json`;
- whether the skill is installed or stashed (`tools/install_skill.sh --status`): a session that
  died in a no-skill window leaves it stashed;
- runs whose manifest still says `planned`: scaffolded and not launched, or finished and not yet
  judged (`run/finished_at`, `judge/verify.json`, `RESULTS.md` say how far each got);
- `tools/preflight.sh`, for everything else about the machine.

Leave the same for your successor. Keep `STATUS.md` in the records root true as you go
([templates/STATUS.template.md](templates/STATUS.template.md)): what is live, the next step, what
waits on the operator, the skill's state, and any ceiling in force. Commit after each block of work,
so that the record never depends on what you remember.

When you stop for the operator, write in `STATUS.md` where their answer will arrive (the
conversation, or a file you name) and what a session resuming the work must check first. When you
resume, or take over, make the answer part of the record as your first commit: quote it where it
belongs (a decision in the pre-registration, for instance) and clear the "waiting" entry. A note
that is true only of your own session (a workaround for its shell, a group it lacks) is marked as
such, so that a successor checks it and does not inherit it.

## Read in this order

On a machine where the lab is not set up yet, follow [SETUP.md](SETUP.md) first. Its last step,
`tools/preflight.sh`, ends `preflight: OK` when the machine is ready.

1. **[RUNBOOK.md](RUNBOOK.md)**: how to supervise a run. Read it before touching one. The rules
   marked ⚠ are mistakes that were made; they are cheap to repeat.
2. **[BASELINE.md](BASELINE.md)**: the two arms, and what keeps them comparable.
3. **[JUDGE.md](JUDGE.md)**: why the lab's own measurement is built the way it is. Read it before
   changing anything under `tools/judge/`.
4. **[SECURITY.md](SECURITY.md)**: read it before changing how inner agents are launched.
5. **[STUDIES.md](STUDIES.md)**: when the operator wants more than single runs.
6. **[BACKUP.md](BACKUP.md)**: what a run's record must hold. Follow it when adding a run.
7. **[REPORT-WRITING.md](REPORT-WRITING.md)** and **[COLD-READER-REVIEW.md](COLD-READER-REVIEW.md)**:
   when results are written up for readers outside the lab. The operator is not expected to read
   either. Propose their methods yourself when a write-up begins, and a cold-reader review before
   any document goes to outside readers.

In the records root, read what the operator's lab has already established before adding to it:
`RESULTS_INDEX.md` (every run at a glance; generated, never edited by hand), `FINDINGS.md` and
`ERRATA.md`.

## Non-negotiables

- **Never hint in the prompt.** It is byte-identical across runs; `tools/new_run.sh` proves that by
  diffing it against `templates/prompt.txt`.
- **Zero intervention** once a run is launched. Decide the policy before, not during.
- **Verify from artifacts, not summaries.** An agent's own report has been accurate and contained
  stale claims in the same paragraph.
- **Keep the literal record.** Run a check through `tools/vlog.sh`, cite it as `[ran V####]`, and
  only then summarize it. A claim of "verified" with nothing behind it is not allowed in a record;
  `tools/lint_claims.py` looks for them.
- **Prove a check can fail before believing that it passed.** Plant the defect it exists to catch,
  or run each side against itself and confirm it reports "identical".
- **Byte-compare generated files.** A converged parity diff does not cover them.
- **No builds and no verification while a run is live.** They compete with the run for the machine
  and change what is being measured.
- **Dedupe by `message.id`** before summing tokens. Use `tools/metrics.py`.
- **The operator pushes, never you**, unless they ask in that moment. Commit locally and say so.

## Worth knowing before your first run

- In unattended (`-p`) mode the skill's "confirm before starting" step is not honored, and its
  "stop and tell the user" instructions were ignored in almost every run where they applied. Expect
  the agent to proceed.
- Thinking content is redacted in transcripts. You can read an agent's actions and visible text,
  not its reasoning.
- Shared-library link lines are not in CMake's model of the build. Run a binary before believing a
  converged diff on a project that builds shared libraries.
- A run's cost is dominated by cached context, not by the project's size, until the project is very
  large. Budget each arm separately: without the skill, cost follows the work the project demands.
- Removing the skill's line from the prompt does not isolate the skill, because its description
  triggers it. "No skill" means the skill is stashed off disk (`tools/install_skill.sh --stash`),
  so the two arms run in separate time windows, and the isolation check runs after every run in
  both arms (`tools/runner/collect_run.sh`).
- On very large projects, two runs of the same arm have differed more than the two arms did. Never
  write a claim about a large project from a single pair.

## Host safety

Inner agents run as the `runner` user. Every command that touches or executes a run's workspace goes
through `tools/runner/as_runner.sh`, including reference and verification builds, and never through
a bare `sudo -u runner`. A command run as the runner in its home directory is a write, whatever it
looks like: programs leave state there, and the lab compares that home with a baseline before every
launch. Supply-chain cooldowns are in force for both users; `tools/preflight.sh` refuses to launch
without them.

## Conventions

- **Create runs with `tools/wave/scaffold.sh`** from a study's target spec, never by hand. (It calls
  `tools/new_run.sh`; a run made by `new_run.sh` alone has no spec, and the judge refuses it.) Never
  renumber or reuse a run number; an abandoned run keeps its number and gets `status: abandoned`.
- **Launch through `tools/wave/launch_wave.sh`**, which starts the monitor and the host sampler. A
  run's `launch.sh` refuses otherwise.
- **After a run:** `tools/runner/collect_run.sh`, the judge, `tools/make_bundle.sh`, then
  `tools/runner/to_holding.sh`, in RUNBOOK's order. Measures that need the live workspace are taken
  before holding.
- **A migration is stored as a git bundle** (authoritative) and a patch (readable), against the
  upstream URL and commit, never as a working tree. `tools/verify_backup.sh` proves that both
  reconstruct and agree.
- **A correction to a record** is made in place, marked where it is made, and indexed in
  `ERRATA.md`. Nothing in a frozen pre-registration is edited; it gets a dated amendment.
- **When you change a tool,** add or extend its test under `tools/tests/` or `tools/judge/tests/`
  and run `tools/tests/run_all.sh`. A script that a job is executing is never edited in place.
- **A new source file in this repository begins with the Apache 2.0 license header,** copied from
  any tool, after the `#!` line if there is one. Documents, JSON and YAML files and everything
  under `templates/` carry none. A pull request fails without it. To check before you push, commit
  first, because the check lists the files of `HEAD`, and then run
  `bazel run //infra/internal/check_copyright_headers`. This is the one thing in the repository
  that Bazel builds.
