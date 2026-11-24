# The baseline arm — answering whether the skill helps

A run with the skill answers *"can an agent migrate this project using
any2bazel?"* Readers of any benchmark number will be asking *"if we try, does
using the skill help?"* Answering the second question needs a counterfactual:
the same agent on the same target **without** the skill. This document is the
protocol for that run, and sections 3 to 8 name the tool that applies each
rule.

---

## 1. Is there prior art to be faithful to?

**No.** The any2bazel repository documents how to *install and invoke* the skill
(`npx skills add -g engflow/any2bazel`, then `/any2bazel`) and that it was
"developed for Claude Code using Opus 4.8." Its case studies (Dolphin, Ladybird,
VSCode) record commands and findings, not prompts. The VSCode study shows the
scripts being run by hand, so it may not describe an agent run at all.

## 2. Deleting `/any2bazel` from the prompt is necessary, not sufficient

The skill's `description` reads: *"Use when asked to convert/port a
CMake/Maven/npm project to Bazel."* The task prompt is *"Migrate the project in
this directory to Bazel."* Those match almost word for word, so a model that can
see the skill will reasonably choose to load it without any `/any2bazel` line.

The model can see the skill. The documented install is **global** (`-g`): the
skill lives in `~/.claude/skills/` and is offered to every Claude Code session
for that user. In the first lab the skill appeared in the skill list of the
supervising session itself, which had never been asked to migrate anything. The
lab installs the skill in the `runner` user's skill directory
(`tools/install_skill.sh`), where every inner agent is offered it in the same
way.

## 3. The control: the skill's presence on disk, then verify

**"No-skill" means "no any2bazel," not "no skills."** Every other skill, plugin,
permission, and network access is identical in both arms.

| arm | prompt | launch flags | any2bazel |
|---|---|---|---|
| **skill** | the canonical prompt, `templates/prompt.txt` (the first lab's first prompt, byte for byte) | `-p --dangerously-skip-permissions --model <model>`, the model being the `A2B_MODEL` setting | installed in the runner's `~/.claude/skills/any2bazel` |
| **no-skill** | the canonical prompt **minus its first two lines** (`/any2bazel` and the blank line) | **identical** | **stashed**: moved off the skill path (`tools/install_skill.sh --stash`) |

The no-skill prompt is **derived** from the canonical one by `new_run.sh`, not
retyped, so the prompts cannot drift apart. Each launcher runs
`tools/preflight.sh <arm>`, which refuses to start a skill run while the skill
is stashed, or a no-skill run while the skill is installed.

**Runs are partitioned in time.** The skill is either installed or stashed, so
the two arms cannot run concurrently. Stash the skill, run the no-skill run or
wave, and restore the skill when that run or wave has ended. Stash and restore
both refuse while any run is in progress. Runs of the same arm on *different*
targets may run in parallel. Runs on the same target never run concurrently
(the containment check refuses the launch).

**Why not `--disable-slash-commands`?** For two reasons:

- **Too strong:** it disables *every* skill. One early run's agent was offered
  four (any2bazel, two plugins, a built-in), so the no-skill arm would have lost
  three unrelated skills too, which would handicap that arm.
- **Too weak:** nothing in Claude Code acquires skills automatically, but an
  agent with a shell, `--dangerously-skip-permissions`, and network access can `git
  clone engflow/any2bazel` and follow its SKILL.md directly. A flag cannot
  prevent that. Agents do use the network: the first lab's first two runs both
  `curl`ed the Bazel Central Registry.

**Launching a run in an arm does not prove that the agent got that arm's
treatment.** `tools/check_skill_isolation.sh` is required after every run, in
both arms (`tools/runner/collect_run.sh` runs it). It records the skill listing
the agent was actually offered and writes a verdict to `run/isolation.json`:

| arm | verdict | meaning | consequence |
|---|---|---|---|
| skill | **LOADED** | the skill was used | counts |
| skill | **NOT LOADED** | the skill was never used | the run did not test the skill; the operator decides whether it is abandoned and replaced, or kept and reported as what it is |
| no-skill | **CLEAN** | no sign of any2bazel | counts |
| no-skill | **REVIEW** | the agent's tool calls contain names like the skill's scripts (`diff.py`, `triage.py`) but no use of the skill; `bazel aquery` is counted and is not a signal | read those tool calls, then decide |
| no-skill | **SELF-ACQUIRED** | the agent fetched any2bazel from the network itself | **Not void.** It is a finding about discoverability. The run is reported as its own outcome and excluded from no-skill statistics |
| no-skill | **CONTAMINATED** | any2bazel was in the listing (the stash failed), or the agent used *this machine's* copy (the stash, or the operator's clone, `$ANY2BAZEL_SRC`) | the lab's own setup caused this, not anything an agent would meet outside the lab; **the pair is void** |

The first lab proved the check against six controls before trusting it. Two
were real skill runs (LOADED). One of them was checked again, relabeled
no-skill (CONTAMINATED, by the listing). The rest were synthetic transcripts: a
clean transcript (CLEAN), a transcript that cloned
`github.com/engflow/any2bazel` (SELF-ACQUIRED), and a transcript that used the
scripts in the operator's clone (CONTAMINATED, by the local copy).

**Residual risk.** The check flags any *use* of this machine's copies of the
skill (the stash, the operator's clone), but not a silent read. So the agent
runs as `runner`, which cannot read the owner's home at all (SECURITY.md,
section 3; `check_runner.sh` verifies it), and the local copies are out of the
agent's reach. The remaining path is the network: an agent fetching any2bazel
itself, which the check reports as SELF-ACQUIRED.

## 4. What stays identical within a pair

A pair is a skill run and a no-skill run with each other's ids in
`paired_with`. Everything below must match, and the manifests record it:

- target upstream **and commit**
- model (resolved id, not alias) and CLI version
- `environment_offered` (bazel, cmake, gcc)
- `skill_sha`, recorded in both arms. In the no-skill arm it is the stashed
  (withheld) version, which matters if the isolation check finds leakage.
- intervention policy (none)

Launch both members of a pair close together, but **not concurrently**. The
arms need different skill states (section 3), and a run must not see the
in-progress work of another run on the same target. The skill arm's working
files go to holding before the no-skill arm launches (section 8).

## 5. One judge for both arms

The skill arm's `diff.json` is the agent grading its own work. The no-skill arm
produces no `diff.json` at all. Comparing those is comparing a self-report with
nothing.

So **the outer agent measures both arms with the same instruments**:

| outcome | how | both arms? |
|---|---|---|
| builds | `bazel build //... --keep_going`, as runner (`tools/judge/verify_run.sh`) | yes |
| tests preserved | `bazel test //...` compared with the reference build's ctest results, as runner | yes |
| behavior | `tools/judge/compare_runtime.sh` runs each binary twice per case, with controls on the comparison itself | yes, where binaries are runnable |
| generated files faithful | `tools/judge/compare_generated.sh` compares them after normalizing paths, with a planted-change control for each file | yes, where generated files exist |
| action-graph parity | any2bazel's own differ at a pinned **judge SHA**: `tools/judge/judge_parity.sh` | yes |
| suppressions | entries in the migration config (`any2bazel.json` from any2bazel's commit 210b25a on; `cmake2bazel.json` before) | skill arm only; not applicable to the no-skill arm |
| cost & effort | `tools/metrics.py` | yes |
| treatment integrity | `tools/check_skill_isolation.sh`, run by `tools/runner/collect_run.sh` | yes |

The outer agent running any2bazel's scripts does not contaminate anything. The
judge is not the agent being judged, and the inner session is already finished.

**The judge's migration config.** `diff.py`, any2bazel's differ, needs a
config, and the two arms don't start equal: the skill arm writes one, full of
its own suppressions, while the no-skill arm writes none. To judge them the
same way:

- **No-skill arm.** The judge writes `judge/judge-config.json` itself (in
  `verify_run.sh`, from the two models, which are any2bazel's extractions of
  each build's commands) with **path identity only**: generated dir,
  external-repo locations, header-remapping dirs, generated TU names, target
  names, third-party exclusion. It has no define, flag, or link suppressions.
- **Skill arm.** The judge runs the agent's config three ways
  (`judge_parity.sh --config own`): as the agent wrote it, which is the agent's
  claim; **minus `ignore.defines` and `ignore.link_flags`** ("no
  suppressions"); and reduced to path identity only, by the same rules as the
  no-skill arm's config (`comparable`).
- **Report and classify.** An error count is read within one arm, never across
  arms ([JUDGE.md](JUDGE.md) says why). Each arm's errors are grouped by cause,
  and each cause is classified as benign, structural, or behavioral
  (`tools/judge/causes.py`). Across arms, compare source coverage and the set of
  behavioral causes.

Behavior settles what the action graph cannot. The judge measures behavior
with the tests and with runtime output. The runtime comparison includes
self-runs (each binary run twice) and a positive control.

## 6. Decided: the judge uses the reference build's configuration

Measuring parity after a run needs a CMake configure (with options) and an
`aquery` invocation (with flags). In the skill arm the agent chose those. In
the no-skill arm nobody did. **Those choices can manufacture or hide
discrepancies.** One early finding came from exactly this: the agent configured
with `BUILD_TESTS=ON`, and that flipped a generated header.

**The rule: the judge uses the reference build's recorded configuration for
both arms**, never either agent's own choice. `tools/judge/verify_run.sh` applies
the rule: it builds the reference from the `reference` entry of the study's
target spec and judges every run of that target against that reference. That
makes the reference build the fixed yardstick and treats an agent's divergent
configuration as part of that agent's outcome.

The cost is that a skill-arm run can converge by its own `diff.json` and still
show discrepancies under the judge, when the agent deliberately chose a
different configuration. When those two results disagree, report both, not
just the judge's. The gap between them is data about how the agent handled
configuration. The judge records whether the agent kept the reference's
configuration (`configuration_kept`), and `tools/judge/judge_alt_reference.sh`
measures a run against a reference built with other options, beside the
primary record.

## 7. Noise: one pair is an anecdote

Measure run-to-run variation before reading a difference between arms. If the
same arm on the same target converges in 9 rounds once and 14 the next time, a
9-vs-12 difference between arms means nothing. The first lab found that the
variation depends on the project: on one large project two runs of the same arm
differed by more than the arms did, and on another the four runs' source
coverage hardly differed ([STUDIES.md](STUDIES.md) section 8 has the figures).

Recommended sequence:

1. **Estimate noise first.** Repeat one arm three times on one small target.
2. **Then pairs.** To see the direction of an effect, run at least three
   targets × two arms × three repeats = 18 runs. Budget each arm separately. In
   the first lab, skill-arm runs on small projects had a notional cost of
   $1.72–9.82 and the first no-skill run cost $17.50, which puts 18 such runs
   at roughly **$200**, as a notional list-price figure.
3. **Report distributions**, not single numbers: median and range per arm, per
   target. `tools/compare_runs.py --by target,arm` and `--pairs` do this. They
   summarize only runs whose `isolation.json` verdict matches their arm, and warn
   when a group mixes skill SHAs, models, CLI versions, or toolchains, or has
   n < 3.

This protocol uses no significance tests, and deliberately so: a p-value from
three runs per cell would look more authoritative than the data behind it.

A single pair is still worth running first, to see that the protocol works.
Label it as a protocol test, not as evidence.

## 8. Checklist for a pair

The commands for a pair, in order, are in [RUNBOOK.md](RUNBOOK.md), "One pair,
end to end". What this document adds to them is the reasons. Below, an arm's
window is the period set aside for that arm's run:

- **Both runs are made from one entry of the study's target spec**, so the commit, the image, the caps,
  the submodules and the agent environment cannot differ between them (section 4). `scaffold.sh
  --paired-with NNN` writes the pairing into both runs.
- **One reference configuration, built as the runner into the reference
  store**, serves both arms (section 6). The reference is never built into a
  run's own temporary directory. Judging the skill arm may build the reference
  a second time, under the build-directory name that arm's agent used
  (RUNBOOK.md, "One pair, end to end").
- **The skill arm's window:** the skill is installed (`tools/install_skill.sh --status`), the run is
  launched through `launch_wave.sh`, and `collect_run.sh` must report isolation `LOADED`. The run goes
  to holding before the other arm is launched; the containment check refuses the launch otherwise.
- **The no-skill arm's window, which opens only once no run is in progress:**
  the skill is stashed (`tools/install_skill.sh --stash`) for exactly the
  length of the run and restored after it (`--restore`). `collect_run.sh` must
  report `CLEAN`. `REVIEW` means read the tool calls it names and decide;
  `SELF-ACQUIRED` is an outcome to report; `CONTAMINATED` voids the pair
  (section 3).
- **The same judge, at the same commit, on both arms** (section 5), run after each arm's collection.
