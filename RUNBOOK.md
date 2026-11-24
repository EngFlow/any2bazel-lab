# Runbook — supervising an any2bazel experiment

> The operating procedure for supervising a run, written by and for the lab's outer agents. New here? Start at [README.md](README.md); [GUIDE.md](GUIDE.md) defines the terms.

You are the **outer agent**. You do not migrate anything. You choose a target,
establish ground truth, launch an isolated inner agent, refuse to help it, and
then verify what it claims against artifacts.

The rules below were learned in the first lab's runs. Those marked **⚠** are mistakes that were
actually made there, and they are cheap to repeat. Where a rule tells what happened, the runs and
records it speaks of are the first lab's; they are not in this repository.

**Where you stand.** In the records root (`tools/lab_setting.sh records-root`), which holds `runs/`,
`verification/` and a link named `tools` to the lab's tools. Every path below is relative to it. The
documents, this one included, are in the lab's own repository.

## The whole sequence, for one run

| step | command | section |
|---|---|---|
| choose the target; screen scope triggers | — | §1 |
| **For a study run from a target spec, use the spec-driven path instead of the two manual rows `new_run.sh` and "fill the manifest's TODOs"** | `tools/wave/scaffold.sh`, `tools/wave/launch_wave.sh` | "One pair, end to end" |
| check preconditions | `tools/preflight.sh [skill\|no-skill]` | §3 |
| allocate and scaffold | `tools/new_run.sh [--arm no-skill] [--paired-with NNN] [--commit SHA] <url>` | §4 |
| reference build, **as runner**, into the reference store | `tools/judge/prepare_reference.sh runs/NNN-slug` (never into the run's TMPDIR: see §2) | §2 |
| fill the manifest's TODOs (intent, withheld, triggers, reference build) | — | §1, §5 |
| launch, in the background; do not intervene | `tools/wave/launch_wave.sh … runs/NNN-slug` (a bare `run/launch.sh` refuses without the wave) | §6 |
| collect evidence and run the automatic checks | `tools/runner/collect_run.sh runs/NNN-slug` | §7 step 0 |
| verify: rebuild, tests, judge, generated files, runtime, **as runner** | see §7 | §7 |
| capture the migration (for an agent that changed nothing it exits 1 with "nothing to bundle": then write `runs/NNN-slug/NO-MIGRATION-OUTPUT` yourself, the reason on its first line) | `tools/make_bundle.sh runs/NNN-slug` | §9 |
| build the migration **from its record, in its base image** (after `make_bundle` and `verify_backup`; any time later, even from holding) | `tools/judge/build_from_record.sh runs/NNN-slug` | §9 |
| move runner-side state out of reach (or park unjudged: `park_run.sh`; restore to judge: `from_holding.sh`, then `--release`) | `tools/runner/to_holding.sh runs/NNN-slug` | §9 |
| write RESULTS, promote findings, regenerate the index | `python3 tools/build_index.py && python3 tools/validate_runs.py` | §10 |
| apply holding retention (BACKUP decision 5); it deletes all but the two newest runs' holdings, so `--dry-run` first, and in a study create `studies/<study>/HOLD-UNTIL-TALLY` before it | `tools/runner/prune_holding.sh [--dry-run]` | — |

The rows `new_run.sh` and "fill the manifest's TODOs" are the manual form, used by the lab's first
four runs, before any study. `scaffold.sh` now does both from a study's target spec (its
`targets.json`); the reference build stays a separate command. The next section is that path, for a
pair.

## One pair, end to end

**Every run belongs to a study, a single pair included.** `launch_wave.sh` takes `--study`, and the
image, the reference's configuration and the judge's test settings all come from the study's
`targets.json`. The smallest study is a directory `studies/<name>/` holding a `targets.json` with one
target (start from `templates/targets.example.json`) and a `PREREGISTRATION.md`
(`templates/PREREGISTRATION.template.md`; [STUDIES.md](STUDIES.md) section 5). For a trial of the
procedure, a pre-registration of a few lines is enough: what will be run, and that nothing will be
concluded from it.

The commands for one pair, in order. A later pair on the same target repeats the two arm blocks; on a
new target, all three. The skill arm goes first here; decide the order beforehand and write it down
(STUDIES.md section 6). For the other order, swap the arm blocks and put `--paired-with` on the
second scaffold.

```bash
S=studies/<name>; T=<target>                                      # T: lower-case letters, digits, . _ - only
tools/preflight.sh skill                                          # before anything is spent
ls ~/.cache/bcr-snapshot/modules | grep -i <the project's name>   # must print nothing: a project that is already a module in
#   the Bazel Central Registry has a public Bazel build, and a "migration" of it may be recalled, not made
#   (the other screens are in STUDIES.md section 2: no Bazel files in its tree, a test suite, builds on Linux)

# The target, once. Nothing here costs a run number ("Preparing a new target, end to end", below).
tools/probe/probe_cmake.sh --name $T --url <url> --commit <sha> --container localhost/a2b-base:current \
    [--packages "..."] [--configure-args "..."] --out $S/probes-container
#   it exits 0 whatever happened: read configure.exit and build.exit in $S/probes-container/$T/probe.json
tools/env/build_target_image.sh --study $S --name $T --from-probe      # the first word of its last line is the tag for the spec's `image`
tools/env/validate_target_image.sh --study $S $T <url> <sha> [cmake args...]      # its options go before $T
#   it prints IMAGE VALIDATED even with reference tests failing, and shows what they printed: a missing
#   package looks like a broken test, so read it, add the package to the probe, and build and validate again
#   ... then write the target's entry in $S/targets.json, and freeze the pre-registration.

# The skill arm.
tools/install_skill.sh --status                                   # must say installed
tools/wave/scaffold.sh --spec $S/targets.json --target $T --arm skill --phase 1 --wave <wave id>
#   its last line is "RUN runs/NNN-slug"; from here a mistake costs a run number
tools/judge/prepare_reference.sh runs/NNN-slug                    # the reference, as runner, into the reference store (section 2)
#   decide the spec's path_map now, from the reference alone, and commit it; null is the usual answer
#   ("Author the target's `path_map` between the reference and the first launch", below)
tools/judge/selfcheck_reference.sh runs/NNN-slug                  # the judge, on the reference against itself: "identical", 0 errors,
#   and "planted control detected=True". FAILED means the judge cannot be trusted on this target: do not launch.
#   The two checks the launcher will make, made now, while a refusal costs nothing (a refused launch
#   spends its wave id), and the machine shown to be quiet ("Before launching", below):
tools/preflight.sh skill && tools/check_containment.sh "$(readlink runs/NNN-slug/target)"
tools/runner/as_runner.sh /home/runner/t -- a2b-podman ps; ps -eo user,pcpu,comm --sort=-pcpu | head -5; cat /proc/loadavg
nohup setsid tools/wave/launch_wave.sh --study $S --id <wave id> --phase 1 runs/NNN-slug > runs/NNN-slug/run/launch_wave.log 2>&1 &
#   IN THE BACKGROUND, as written: it returns when the run ends (section 6), which can be hours, and
#   a command tool that times out would kill it. Wait for the wave to end: its log ends with the
#   wave's summary, and `ended_at` appears in $S/waves/<wave id>/wave.json. (Behind with_group.sh the
#   shell may report the job done at once while the wave goes on; watch the file.) If the log ends
#   with a line beginning REFUSING, the wave never started and `ended_at` will not come. The log must say
#   "launch.sh exited 0". 90, 91 or 92 there means preflight, containment or the wave check refused:
#   the log ends "REFUSED AT LAUNCH", the reason is in $S/waves/<wave id>/launch-NNN.log, and
#   run/finished_at is never written. A refused run has not started: fix the cause and launch it
#   again under a new wave id.
tools/runner/collect_run.sh runs/NNN-slug                         # isolation must be LOADED (BASELINE.md section 3)
python3 tools/wave/summarize.py $S/waves/<wave id>                # again, now that the transcript is collected
tools/judge/verify_run.sh runs/NNN-slug                           # section 7; again after test_case_index.py if tests came back unmatched
#   if the judge coded the run `migration_kind: none` because `bazel build //...` failed on some targets:
#   tools/judge/verify_run.sh runs/NNN-slug --steps partial      (below, "A build that fails in part")
python3 tools/judge/source_coverage.py runs/NNN-slug
#   (collect_run.sh has set `status: complete` in the manifest; a run you will not use, mark `abandoned` by hand)
tools/make_bundle.sh runs/NNN-slug && A2B_ONLY_RUN=NNN-slug tools/verify_backup.sh      # section 9
tools/judge/build_from_record.sh runs/NNN-slug
#   write runs/NNN-slug/results-notes.json: your judgments, which no tool makes (below), then:
python3 tools/judge/draft_results.py runs/NNN-slug                # section 10
python3 tools/judge/results_header.py runs/NNN-slug --write       # refresh the measured header fields; needed if the record build came after the draft
tools/runner/to_holding.sh runs/NNN-slug
#   required: the other arm's launch is refused until then. It refuses a run that ran and has not
#   been judged, because a run moved unjudged could never be judged (if judging must wait, use
#   park_run.sh instead, which takes what needs the live tree first).

# The no-skill arm, only once nothing is running.
tools/wave/scaffold.sh --spec $S/targets.json --target $T --arm no-skill --paired-with NNN --phase 1 --wave <second wave id>
tools/judge/prepare_reference.sh runs/MMM-slug-noskill            # finds the first arm's store, if nothing changed
tools/install_skill.sh --stash
tools/preflight.sh no-skill && tools/check_containment.sh "$(readlink runs/MMM-slug-noskill/target)"      # and the quiet check
nohup setsid tools/wave/launch_wave.sh --study $S --id <second wave id> --phase 1 runs/MMM-slug-noskill > runs/MMM-slug-noskill/run/launch_wave.log 2>&1 &
#   ... and ONLY when that wave has ended (`ended_at` in its wave.json), never on the next line:
tools/install_skill.sh --restore                                  # it refuses while a wave's launcher is alive
tools/runner/collect_run.sh runs/MMM-slug-noskill
#   CLEAN counts. For any other verdict see "When a check asks for a decision", below.
#   summarize, verify, coverage, status, bundle, record build, notes, results, holding: as for the first arm

python3 tools/build_index.py && python3 tools/validate_runs.py
python3 tools/compare_runs.py --pairs
```

Wrap each command whose output you will cite in `tools/vlog.sh` ("Keep the literal record", below;
it prints an id and keeps the output, which `tools/vlog.sh --show V####` prints), and commit in the records root after each block: everything under `studies/<name>/`, `runs/NNN-slug/`
and `verification/`, and `conditions/`, `RESULTS_INDEX.md` and `SKILL_VERSIONS.md` when they change
(`git add -A` is right; the root's `.gitignore` leaves out what is this machine's).
[BASELINE.md](BASELINE.md) says what must stay identical between the two arms and why the arms are
never concurrent.

**Names you choose.** The study's directory: the part before its first hyphen becomes the label in
each results file's title (`T01-trial` gives "T01"). A wave id: any short name not used before in the
study, such as `P1-skill`; once its directory under `waves/` exists it is never reused, a launch
that was refused there included. `--phase` is a whole number
for a stage of your study that nothing reads; use 1.

**While a run is live,** keep a login session of yours open on the machine and do no builds or
verification on it. That includes the other runs of the same wave: collect, bundle and park a run
that has finished only when the whole wave has ended. The run's processes are in your user's
systemd slice, which systemd stops when your last session there ends: `loginctl show-user "$USER"
-p Sessions -p Linger` shows the sessions that are keeping it up, and `Linger=yes` (the operator's
to set: `loginctl enable-linger`) keeps it up without one. The monitor writes the run's state to `runs/NNN-slug/run/monitor/`
(`status.json`, and a line a minute in `progress.tsv`); reading those is all the watching a run
needs.

**Before each launch, bring `STATUS.md` in the records root up to date and commit it:** the run, the
time it starts, the clock time at which its ceiling passes, the command that ends it
(`tools/monitor/stop_run.sh`), and in a no-skill window the line "the skill is stashed; restore it
first". It is what a session that takes over needs most if yours ends while the run is live.

**If the launcher or your session dies during a run,** the run has `run/started_at` and no
`run/finished_at`, and every later stash and restore, and every launch on the same target, refuses
until that is settled. Look for
the agent first: `ps -u runner -o pid,etime,args | grep '[c]laude'`. If it is still running, the run
is unsupervised (no monitor, no host sampler): record that, let it finish or have the operator say
to end it, and treat it as a run whose conditions did not hold. If it is gone, write the time into
`run/finished_at` by hand, collect the run as usual, and record in its manifest what happened; whether
it counts is the operator's decision.

**Ending a live run on purpose** is `tools/monitor/stop_run.sh runs/NNN-slug "why"`: for the
operator's ceiling when it passes, or on their order. It stops the agent the way the monitor stops a
stalled one, records the reason in `run/monitor/stopped.json`, and leaves a finished run to collect
and judge like any other. A run stopped at its ceiling is a result, not a void run.

**When a check asks for a decision.** The tools stop at these and say a person must look. Who
decides, and where the decision is recorded:

| what the tool says | who decides, and by what | where it is recorded |
|---|---|---|
| isolation `REVIEW` (no-skill arm: skill-like names, no skill use) | you: read the tool calls it lists in the transcript. If none ran or read the skill's own scripts or text, it is `CLEAN`; otherwise `CONTAMINATED` | in `run/isolation.json`: keep the tool's verdict as `auto_verdict`, set `verdict`, and add `review` (date, who, what you read). Until then `compare_runs.py --pairs` leaves the run out |
| isolation `SELF-ACQUIRED` (no-skill arm fetched the skill itself) | nobody: it is a result, reported as its own outcome and left out of no-skill statistics | the run's RESULTS, as a finding |
| isolation `NOT LOADED` (skill arm never used the skill) | the operator: the run did not test the skill. It is abandoned and replaced, or kept and reported as what it is | the manifest's status line and the study's amendments |
| isolation `CONTAMINATED` | nobody: the pair is void (BASELINE.md section 3) | `status: abandoned` with the reason; a new pair |
| `collect_run.sh` exits 2 (a frozen condition did not hold, a cooldown was bypassed, the transcript shows another model or an API failure) | the operator, on your account of what did not hold: whether the run counts | an amendment to the pre-registration, and the run's RESULTS |
| the wave summary's "transcript names another concurrent run's paths" | you: read the tool calls it names. If the agent only saw a path (a process listing), record it; if it read the other run's files, both runs are void | the run's RESULTS, and an amendment if a run is voided |
| a secrets hit in the transcript | the operator, before anything is committed: what the string is, and whether it must be removed | `REDACTIONS.md` beside the run ([BACKUP.md](BACKUP.md)) |
| `behavior_equivalent: needs_review` in `judge/verify.json` | you. `verify.json`'s `tests` says why, usually reference tests that pass and have no Bazel test of the same name; "When reference tests come back unmatched", below, says what to do. If no Bazel test runs a reference test, the answer is `partial`, or `false` if what is missing is most of the suite | `results-notes.json`, with the review described in `extra_verification` |

**A build that fails in part.** When `bazel build //...` fails, the judge codes the run
`migration_kind: none` and does not compare anything, and source coverage then has no figure: a
migration that builds 280 of 283 targets reads like one that builds nothing. `tools/judge/verify_run.sh
runs/NNN-slug --steps partial` judges the part that builds (every target except the ones that
failed, which it lists in `judge/verify.json` under `partial`), after which `source_coverage.py`
has a figure. Decide in the pre-registration, before any run, how such a run counts on each measure
and that this step is run on every run coded `none`; the first lab decided it after seeing three
such runs, and had to report its main result both ways (STUDIES.md section 8, lesson 4).

**When reference tests come back unmatched.** The judge matches each reference test that passes to
a Bazel test by name, and says `needs_review` with an `unmatched` count when it finds none. Three
causes, in the order to check them:

- *The agent named its tests differently* (`<name>_test`, a prefix, another case): the commonest, and
  it can leave every test unmatched. Read the migration's test rule for each: if it runs the same
  program with the same arguments as the reference's `add_test`, say so in
  `runs/NNN-slug/judge/test-map.json`, one entry per reference test:
  `{"<ctest name>": {"labels": ["//tests:<name>_test"], "reason": "what you read, and where"}}`.
  The reason is the evidence, so quote the two commands. Then `tools/judge/verify_run.sh
  runs/NNN-slug --steps tests`. A map entry for a Bazel test that does something else is a false
  record; where you cannot show they are the same, leave the test unmatched.
- *One Bazel test runs many reference cases* (an aggregated suite):
  `tools/judge/test_case_index.py runs/NNN-slug`, then judge again ("The full cycle for a parked
  run"). Where a Bazel test runs a few reference cases each (a case and its variant, say), the map
  may give one label to several reference tests; the evidence is then a line per case from that
  test's own log, read as the runner in the live workspace. `tools/judge/suite_test_map.py` drafts
  such a map where the names follow `<suite>__<case>`.
- *The agent did not port the test:* nothing to map. It stays unmatched, and the run's
  `behavior_equivalent` is `partial`.

**What to look at before the run goes to holding,** because holding removes the built tree:

- *Generated files that differ.* `judge/generated.txt` prints the differing lines only for a small
  difference. For a large one, compare the two files yourself, as the runner, in the live
  workspace (the pair's paths are in `judge/generated.json`; the reference's copy is under the
  run's `judge/ref` link), and record what you compared and that it was a reading, not a proof.
- *The agent's own last diff.* `collect_run.sh` copies `diff*.json` from the workspace's top level
  into `run/agent-parity/`. An agent in a container that kept its diff in the container's own `/tmp`
  leaves nothing to collect, and `converged_self` then has to be read from the transcript: say so
  in the notes.

**The notes file.** `runs/NNN-slug/results-notes.json` carries what is a judgment, and
`draft_results.py` stops without it. `templates/results-notes.example.json` is a filled one, from a
skill-arm run, and says where each judgment is read from. At least: `headline`; `result` (a paragraph); and `categories`,
with the lists `benign`, `structural` and `behavioral`, which sort the judge's causes and are not all
empty if the judge found errors. For a skill arm also `converged_self` and `discrepancies_self`, read
from `run/agent-parity/`, and `scope_stop_honored`; on a no-skill arm `scope_stop_honored` is `null`.
When `judge/verify.json` says `needs_review`, give `behavior_equivalent` (`true`, `false` or
`"partial"`) and describe the review in `extra_verification`. The keys are listed at the head of
`tools/judge/draft_results.py`; one more, `judge_reason_not_run`, says why where the judge has no
numbers. After the first draft, a change goes into the notes and `RESULTS.md`
together, or the tool refuses to regenerate. `results_header.py --write` rewrites only the measured
lines of the header and keeps your classification, headline and notes; after it, the draft tool
refuses to overwrite the file, which is right: the header tool's version is the later one.

**A reference build that failed** leaves its store in the runner's space with no record, and the
retry refuses while it is there. `tools/judge/prune_ref_stores.sh` lists stores no record claims;
`--remove` deletes them (it needs two passes, one from inside a container, which it makes).
Leftovers of a finished run in `/tmp` that containment complains of go with
`tools/runner/clear_runner_tmp.sh --label <a name for the archive>`.

**A run that will not be launched keeps its number,** and what its allocation left in the runner's
home has to go before the next launch.

- *It has a manifest* (the prep failed, or you saw a mistake in the spec): set `status: abandoned` in
  `MANIFEST.md`, with the reason as a `#` comment on that line, and run `tools/runner/to_holding.sh
  runs/NNN-slug`, which works on a run that never started.
- *It has none* (`new_run.sh` refused after allocating: Bazel files already in the tree, an image the
  runner does not have, a failed clone or submodule): `tools/runner/discard_unlaunched.sh runs/NNN-slug
  "the reason"`, which records `run/abandoned.json` in the manifest's place and removes the
  runner-side directories.

**The reference the judge uses may not be the one you built before the launch.** A reference store is
keyed by, among other things, the build directory, which `verify_run.sh` takes from the agent's own
configuration when it has one; so judging can build a second store for the same commit, and the
selfcheck before the launch covered the first. If `judge/verify.json` gives a
`reference_build_dir_why` (under `meta`) other than `spec`, selfcheck the store the judge used, which
`judge/reference/reference.json` now names (`store_id`, `build_dir`). This form works on a held run
too:
`tools/judge/selfcheck_reference.sh --store <store_id> --build-dir <build_dir> --out runs/NNN-slug/judge/reference/selfcheck.judged.json`.
"Telling a working container from a hung one", at the end of this document, says how the id is
formed and what a second store costs.

---

## The role, in one paragraph

The inner agent's job is to migrate. Your job is to produce a **trustworthy
measurement** of what happened. Those goals conflict: anything you do to help
the inner agent succeed makes the result less trustworthy. When in doubt, do
less and record more.

---

## 1. Choose the target deliberately

Pick for what it will *test*, and write that down before launching. A target
chosen because it will succeed measures the happy path; say so in the manifest.

Check the target against the skill's documented scope (`SKILL.md` → *Scope*) and
record every trigger you find:

```bash
# UPPERCASE matters — CMake commands are case-insensitive and projects shout.
grep -rniE --include=CMakeLists.txt --include='*.cmake' \
  'add_custom_command|add_custom_target|configure_file|find_package|swig|bison|flex' <a clone of the target>
```

For a target whose build system the skill doesn't claim (Autotools, Meson, Make,
Gradle, …), record the build system itself as the first
trigger, and screen that system's equivalents: `AC_CONFIG_FILES`, `.y`/`.l`
rules, `configure_file()` in `meson.build`, generator tasks.

⚠ **learned the hard way:** a case-sensitive grep on lensfun reported zero
`configure_file` calls. The project writes `CONFIGURE_FILE`. Always `-i`.

Record each one in the manifest's `scope_triggers:` list — `trigger`, `count`,
and `skill_position` (quote what `SKILL.md` says about it). Then fill the
free-form **Intent** and **What would make this run informative either way**
sections. If only one outcome would teach you something, say so now; that is a
design weakness worth naming before it becomes a disappointment afterwards.

## 2. Establish the reference build — always, before anything else

This separates *"the target is broken"* from *"the tool is broken."* Without it
a failed run is uninterpretable.

**Run it as runner, never as yourself.** Configuring and building executes the
target's code: CMake scripts, generators, `contrib/setup-*.sh` scripts that
download and compile dependencies. Do that as the owner, and a hostile project
runs with your SSH key and gh token in reach (SECURITY.md §3). The tool builds it
in the reference store, a directory of the runner's that no agent can find:

```bash
tools/judge/prepare_reference.sh runs/NNN-slug      # as runner, in the target's image, into the reference store
```

⚠ **Never build a reference in `/home/runner/t/NNN` before the run launches.** That directory is the
agent's own TMPDIR, and a reference there hands the agent a finished CMake build with its compile
commands. This procedure once said to build `ref/` there. `check_containment.sh` now refuses a launch
while the TMPDIR holds anything but `cache/`, `tmp/` and `xdg/`.

Record (the judge's `judge/reference/reference.json` holds these for a run made from a spec, and the
manifest's `reference_build` entry points there; check them, and add what is unusual): exit codes,
target count, TU count, and **the exact configuration**
(`grep -E '^(BUILD_|INSTALL_)' runs/NNN-slug/judge/reference/CMakeCache.txt`). If some targets fail,
determine whether the failure is in the code under migration or in an auxiliary
target, and record which — a Python packaging side-target failing on a missing
host module is not the same as the library not compiling.

**Never build in the run's workspace either.** The inner agent
must receive a pristine tree; a stray `build/` directory changes what it sees and
`new_run.sh` will not have caught it (it only screens for Bazel files and
`CLAUDE.md`).

Record the outcome in the manifest's `reference_build:` list — one entry per
configuration tried, each with its `config` and `result`.

### A dependency failure: is it the project, or our cooldown?

On **any** dependency-resolution failure in a reference build, run:

```bash
tools/cooldown/explain_failure.sh <build-log>...
```

The lab machine enforces supply-chain cooldowns (SECURITY.md §1), and ⚠ **their errors are
indistinguishable from "does not exist."** npm prints `No matching version found for vite@8.3.0 with
a date before …` for a version published 3 days ago *and* for one that never existed, and then adds
"a package version that doesn't exist". Bazel prints `module X@V not found in registries` for both.
The tool decides from registry metadata only, without downloading or building anything:

| verdict | meaning | what you do |
|---|---|---|
| `NOT-COOLDOWN` | doesn't exist publicly either | a genuine project problem; handle it as usual (record it, try another config, or reject the target) |
| `COOLDOWN-BLOCKED` | exists publicly, newer than the cooldown allows | **stop and escalate to the operator.** Set `status: blocked-cooldown` in the manifest and record the dependency, version, and publish date from the tool's output. Do not continue with this target |
| `UNDETERMINED` | registry unreachable | treat as `COOLDOWN-BLOCKED` until checked |

**Never loosen the cooldown yourself, and never "just try" the build with it
off to see whether that's the cause.** That executes exactly the fresh code the
cooldown exists to keep out. Whether to allow a specific dependency, wait out
the window, or drop the target is the operator's call.

The same tool runs **after every inner run** on the transcript (§7). An inner
agent that hit the cooldown and worked around it (an older version, a
different module) is an `environment_deviations` entry in RESULTS. One that
*bypassed* it (`--registry=https://bcr.bazel.build`, `--min-release-age=0`, a
project `.npmrc` override) is a policy violation to raise with the operator.

## 3. Preflight — auth is a precondition nobody documents

`tools/preflight.sh` checks everything a launch needs: the runner's login (its refresh token, read as
runner); the runner's reachability, tools, and isolation; that the skill is installed, unmodified,
and readable by runner for a skill arm, or stashed for a no-skill arm; both users' cooldowns; and
free disk. Every generated `launch.sh` runs it first.

⚠ A `-p` run with expired credentials fails in seconds with a message that is easy to mistake for a
tool problem. The first lab's first run died in 3 seconds on an OAuth token that had expired 30 days
earlier; the refresh token had lapsed too, so starting a session did not re-authenticate and a
`/login` was needed.

When it reports the runner's login expired, the fix is the operator's, not yours: ask them to run
`tools/runner/login_runner.sh` in a terminal ([CLAUDE.md](CLAUDE.md), "What only the operator can
do"). Run preflight before a batch, while they can still be asked.

**The runner's client is frozen** at the version you declare (`A2B_HARNESS_VERSION`,
`tools/lab_setting.sh`), and preflight compares the two. Refresh only the BCR snapshots, between
targets: `tools/runner/sync_runner_tools.sh --snapshot-only` for the runner's and
`tools/cooldown/refresh_bcr_snapshot.sh` for your own, which preflight holds to the same 30 days. Preflight warns when a pair started now
could straddle the snapshot's 30-day expiry.

## 4. Allocate the run directory with the tool

For a study's run, `tools/wave/scaffold.sh` makes the run from the target spec, calling `new_run.sh`
itself, and the commands in order are in "One pair, end to end". This section says what the
allocation does and why it is a tool's job.

**Do not choose a directory by hand.** The manual form:

```bash
tools/new_run.sh [--arm no-skill] [--commit SHA] <upstream-url> [slug]
```

It allocates `runs/NNN-slug/` and clones the target **as the runner user** into
`/home/runner/w/NNN/<repo>/` (symlinked as `runs/NNN-slug/target`). It creates
the run's private temp dir `/home/runner/t/NNN`, records `run/target.json`
(upstream, commit, skill SHA, offered tool versions, workspace, tmpdir),
generates `run/launch.sh`, and writes a `MANIFEST.md` skeleton from
`templates/`. The launcher runs preflight and containment, then
`run_capped.sh` → `as_runner.sh` → `env TMPDIR=<private> claude …`.

**Everything that touches a runner workspace goes through
`tools/runner/as_runner.sh`,** never raw `sudo -u runner`, which inherits your
working directory and leaks (SECURITY.md §3). That includes every command that
*executes* the project: reference builds, verification builds, tests, runtime
comparisons. ⚠ It includes a read such as `podman ps` too: a bare `sudo -u runner` bypasses
`as_runner.sh`'s per-run XDG directories and writes into the runner's home (it did).

**The runner's home is a measured environment.** Runs and reference stores have their own
`XDG_CONFIG/DATA/STATE/CACHE_HOME`; `tools/runner/runner_home.sh` checks the home against its
baseline, `to_holding.sh` archives what a run left there, and containment refuses a launch until it
is clean. A program can still write straight into the home: a test binary's `--version` can
(`bitcoind` wrote `~/.bitcoin`). After any scratch work as runner outside a run (validations,
discovery), run `runner_home.sh check` and `archive <holding dir>` before the next launch.

**Why a tool rather than a rule.** Properties it enforces that are easy to get
wrong by hand:

| property | how it is enforced |
|---|---|
| **unique run number, even in parallel** | `tools/alloc_run_number.sh` reads the highest number and creates `runs/NNN-slug` under one lock. An earlier scheme (`mkdir` of the bare number, then a rename) let a racing allocation take a number the rename had just freed: six allocators at once produced a duplicate in 28 of 40 trials. |
| **fresh project-memory namespace** | project memory is keyed on cwd. A never-before-used path gets an empty namespace automatically; you do not have to reason about it. |
| **no inherited context** | the workspace is the runner's, under a path that doesn't name the experiment. `launch.sh` runs `tools/check_containment.sh`, which probes **as runner** and refuses the launch for any of: an inherited `CLAUDE.md`/`.claude/`; anything visible naming the experiment; the runner being able to list the workspace or temp roots; a finished run's session leftovers; another live run on the same target. Live runs on *other* targets are allowed (noted), so different targets can run in parallel. ⚠ Claude Code loads `CLAUDE.md` from **every parent directory**, so a clone under `runs/NNN-slug/target/`, where the first version of this tool put it, would have handed every inner agent the lab's findings. |
| **pristine target tree** | the tool **refuses to continue** if the clone contains any `BUILD`, `BUILD.bazel`, `MODULE.bazel`, `WORKSPACE*`, or `CLAUDE.md`. An upstream project's own agent configuration (`.claude/`, `CLAUDE.md`) is kept as shipped when the spec says `upstream_agent_config: true`. |
| **byte-identical prompt** | the launcher's embedded prompt is diffed against `run/prompt.expected`, which is the canonical prompt, `templates/prompt.txt` (skill arm) or that prompt minus its first two lines (no-skill arm); a mismatch prints the diff. |
| **symmetric pairing, filled facts** | `--paired-with` writes the pairing into both runs; skill SHA, CLI, prompt lineage, and tool versions are filled into the manifest from `target.json`. |

Never renumber or reuse a run directory. An abandoned run keeps its number and
gets `status: abandoned` in its manifest — the gap is information.

One thing the tool does *not* do: install the skill. That is
`tools/install_skill.sh <sha>` — a copy from `git archive`, never a symlink and
never `cp` from the clone, which you or anyone may have pulled. `git pull` in
the operator's clone (`$ANY2BAZEL_SRC`) changes nothing about runs; only an install does, and every
install gets a line in `SKILL_VERSIONS.md`, a table you keep in your records root (the tool prints the line).

## 4a. Choose the arm

Every run is a **skill** arm or a **no-skill** arm (`tools/new_run.sh --arm
no-skill`). A no-skill run exists only as the counterfactual to a skill run on
the same target: pass `--paired-with`, and the same `--commit`. The no-skill
treatment is `tools/install_skill.sh --stash`, so the arms run in separate
windows and the launcher refuses the wrong one. The full protocol, including why
deleting `/any2bazel` is not enough, is [BASELINE.md](BASELINE.md).

## 5. The prompt is the contamination channel

Keep it **byte-identical across runs** and diff it to prove that:

```bash
diff <(sed -n '/read -r -d/,/^EOP$/p' runs/001-*/run/launch.sh) \
     <(sed -n '/read -r -d/,/^EOP$/p' runs/002-*/run/launch.sh)
```

You will know things the inner agent must not be told: which pitfalls exist, why
this target was chosen, that `aquery` must mirror the real build, that
`triage.py` should precede hand-reading the worklist. **Every one of those is a
hint that inflates the result.** If the agent skips a documented step, that is a
finding about the skill's instructions — not something for you to correct.

Write down what you withheld, in the manifest. A reader six months from now
cannot reconstruct your restraint from the prompt alone.

## 6. Launch and do not intervene

Launch only through `tools/wave/launch_wave.sh`, which starts the monitor and the host sampler; a
generated `launch.sh` refuses otherwise.

The launcher runs the agent inside a resource-capped cgroup (`tools/run_capped.sh`;
limits and rationale in SECURITY.md §2). `run/resources.json` is the source for
any claim about memory, CPU, pressure stall, or leftover processes. The
`resources.tsv` time series is what a study of parallel runs aggregates.

Run in the background — a migration exceeds any foreground limit.

**Concurrency.** The tools let different targets run at the same time, and refuse two runs of the
same target, because a repeat or the other arm could read the in-progress migration. Run one at a
time all the same, unless you have decided otherwise for a study: two live runs share the runner's
home directory ([SECURITY.md](SECURITY.md), "Not solved: concurrent runs"), and each competes with
the other for the machine being measured.

**Zero intervention.** If it stalls, let it stall and report that. If you nudge
it, the run measures you. Decide the intervention policy *before* launching and
record it; deciding in the moment is how a measurement becomes an anecdote.

Non-interactive mode has a real behavioral consequence: the skill's step 1 says
to surface scope findings *and confirm before proceeding*. A `-p` agent has
nobody to ask. **An early run showed it proceeds** — the confirm gate is advisory,
not enforcing. Expect this; it is not a malfunction.

---

## 7. Verify — the part that matters

**Do not trust the agent's summary.** One early run's summary contained an accurate,
sharply-reasoned caveat *and* a stale verification claim, in the same paragraph. That most summaries
are largely accurate is not a reason to skip this.

For a study's run, `tools/judge/verify_run.sh` does the rebuild, the tests, the judge and the
generated-file comparison (steps 2, 3, 4 and 6; its build does not run `bazel clean` first), and step
7 where the spec has a `runtime` entry; the commands in order are in "One pair, end to end". This
list says what each step is for, and gives its manual form. Verify from artifacts, in this order:

0. **`tools/runner/collect_run.sh runs/NNN-slug`**, first, before anything else. It
   copies the transcript and scratchpad artifacts out of the runner's reach,
   writes metrics, and runs the isolation check, `cooldown/explain_failure.sh`,
   and the cooldown-bypass grep. Exit 2 means a person must look ("When a check asks for a
   decision", in "One pair, end to end"; for a dependency failure, §2, "A dependency failure").
   A no-skill run that loaded the skill, or a skill run that never did, voids
   everything after it.
1. **`diff.json`** (skill arms; the agent's own claim) — `converged`,
   discrepancy count by severity, exclusions, suppressions.
2. **Independent clean rebuild**, as runner:
   `tools/runner/as_runner.sh /home/runner/w/NNN/<repo> -- bash -c 'bazel clean && bazel build //...'`.
   Compare the target/action counts to what was claimed.
3. **Independent test run**, as runner: `… -- bazel test //...`. Check failures against the
   reference build: a test that fails identically under `ctest` is an
   environment gap, not a migration defect.
4. **The judge**, both arms, same procedure (BASELINE §5–6; "Running the judge"
   below). Record both suppressed and unsuppressed counts and classify every
   category.
5. **On a large target, check the parity verdict is stable**:
   `tools/judge/hashseed_sweep.sh --seeds 10 runs/NNN-slug`. `diff.py` compares one arbitrary variant of a
   source compiled into several libraries, chosen by hash order, so a single number can move by
   ~100 errors between identical runs. `--differ variant` runs the variant-aware wrapper, which is
   stable. If the arm migrated a **different CMake configuration** than the reference, also
   record `tools/judge/judge_alt_reference.sh runs/NNN-slug --label agent-scope -- <its cmake args>`: the
   default reference stays the measure, and the second number separates scope choice from migration
   quality.
6. **Byte-diff every generated file.** ⚠ This is the check that found a real defect ("Convergence
   does not cover generated files", below).
7. **Runtime output comparison** where binaries are runnable, as runner, with
   self-runs and a positive control ("Verify your own verification" below).

### Convergence does not cover generated files

`converged: true` is a statement about **action-graph parity** — command lines.
A value baked into a generated header never reaches a command line and is
therefore structurally invisible to the differ.

One early run converged with `config.h` genuinely differing between the two
builds (`GLIB_VERSION_2_40` vs `2_26`). The macro appeared in **zero** action
argv tokens. Nothing was wrong with the differ; that is the boundary of what it
measures.

```bash
tools/judge/compare_generated.sh runs/NNN-slug
```

It discovers every generated source and header in the reference build, pairs
each with its Bazel output, and compares them after normalizing embedded paths.
Each pair carries a planted-change control. It exits 1 on any divergence or
unmatched file, and 2 if a control fails. Run it on **every** experiment whose
target generates files. `tools/validate_runs.py` rejects a results document
that leaves `generated_file_bytediff: n/a` on a `configure_file` target.

A divergence is not automatically a defect: judge whether the differing value
changes behavior or only warnings, and record that judgment. In the run above
it was `GLIB_VERSION_MIN_REQUIRED`, which gates glib deprecation warnings — real
divergence, low severity.

### Running the judge on both arms (BASELINE §5–6)

`tools/judge/` does this, as runner, with results in `runs/NNN-slug/judge/`. For a
CMake target:

```bash
tools/judge/install_judge.sh <skill-sha>                 # once per SHA: pinned differ copy in /srv/a2b/judge
tools/judge/prepare_reference.sh runs/NNN-slug [--setup '<deps cmd>'] [--configure-cmd './configure.sh'] [--build-target T] [-- <cmake args>]
tools/runner/as_runner.sh /home/runner/w/NNN/<repo> -- bazel build //...
tools/judge/judge_parity.sh runs/NNN-slug --config own                # skill arm: own config + no-suppressions
tools/judge/judge_parity.sh runs/MMM --config path-identity      # no-skill arm: runs/MMM/judge/judge-config.json
tools/judge/compare_generated.sh runs/NNN-slug                        # generated files, path-normalized, with controls
tools/judge/compare_runtime.sh runs/NNN-slug --ref-bin <rel> --bazel-bin bazel-bin/<rel> --cases <file>
```

- **`prepare_reference.sh`** builds the reference once per upstream, commit and
  configuration into the **reference store** (`/home/runner/t/ref-<id>`, an
  unguessable name, tamper-checked on every reuse) and links it as the run's
  `judge/ref`. It runs any setup and configures with the File API query and a
  trace, using the **reference** configuration (BASELINE §6), then runs ctest.
  It records `reference.json` (with ctest results), `CMakeCache.txt`, and `ctest.xml`.
  A reference suite the project itself runs in parallel takes the spec's `ctest_jobs` (yugabyte-db:
  8, as its own docs say); it is part of the store id when set.
- **`verify_run.sh`** does all of the below from a target spec and
  codes the run mechanically (`migration_kind`, `behavior_equivalent`), writing
  `judge/verify.json` and a draft header. See `tools/judge/README.md`. `--steps <list>` runs only
  the steps named. Its smoke fallback fires when no reference test is matched, not only when there
  are no Bazel test targets; `--steps smoke` runs it alone.
- **`judge_parity.sh`** extracts both models, diffs them, and writes
  `summary.json`: per variant, error kinds and the cmake-only / bazel-only
  values with counts. Classifying each category as benign, structural, or
  behavioral stays yours; put the result in RESULTS `judge.categories`. For a
  no-skill arm the judge's config holds path, target-name and third-party
  identity only, and `verify_run.sh` writes it itself from the two models
  (`author_path_identity.py`); a config with any define, flag or link
  suppression is refused. JUDGE.md allows one recorded correction to it, with
  the before and after numbers kept; make none unless the numbers show the
  authored paths are wrong.
- **`compare_generated.sh`** discovers generated sources and headers and
  compares them after normalizing embedded paths. Every pair carries a
  planted-change control.
- **`compare_runtime.sh`** runs each binary twice per case and gives a
  three-way verdict. Its harness controls: the binaries must actually run, and
  different cases must produce different outputs.

⚠ **The reference's build directory must have the name the agent's config expects**, usually
`build`. `any2bazel.json` maps generated paths by the build directory's *name* (`build` →
`@gendir`): on a pono run, a judge in `build-judge` reported 89 spurious include errors against a
migration that was actually at parity. `verify_run.sh` applies this itself. For a skill arm it reads
the name from the agent's config and records it in `judge/verify.json` (`reference_build_dir`,
`reference_build_dir_why`), which can mean a second reference store ("One pair, end to end", its last
paragraph). Running `prepare_reference.sh` by hand, pass the name as `--build-dir`; the default is
`build`.

⚠ **Raw byte-diffs always fail for codegen.** bison and flex embed their output path in `#line`
directives and include guards, so raw bytes differ between CMake (absolute paths) and Bazel
(relative). `compare_generated.sh` normalizes the paths, and proves per file that the normalization
still catches a planted change. It was checked against the hand results of two of the first lab's
early runs (`tools/judge/README.md`).

⚠ **Shared libraries: run something.** The CMake model has no link action for
`.so` targets, so link-level defects pass a clean diff. One run's `libpono.so`
did.

⚠ **Never assume `bazel-bin` exists.** A migration may set `--symlink_prefix` (a blender run did).
The judge tools fall back to `bazel info bazel-bin`.

### Verify your own verification

Before believing a comparison result, prove the harness works: run each side
against **itself** and confirm it reports "identical." A comparison that cannot
detect sameness cannot be trusted to detect difference.

Distinguish three outcomes, never two: **identical**, **nondeterministic**
(differs against itself — timing, uninitialized memory, addresses), and
**genuinely different**. Only the third is a migration defect.

⚠ The first lab's first runtime-comparison harness reported all 32 binaries differing: it used
relative `bazel-bin/...` paths after `cd /tmp`, so the Bazel binaries never ran. The second attempt
hit a `sed` buffer limit, and the third emitted 5 GB of output from a program with an uninitialized
loop bound. Three broken harnesses before a working one, and the tool under test was fine each time.
`tools/judge/compare_runtime.sh` carries these controls now.

### When the clone cannot be faithful: decide it per project, by testing

Some targets cannot be checked out exactly as upstream has them: a git-lfs object that 404s, a
submodule whose remote is gone, a vendored archive behind a dead link. **The question is not "is the
clone perfect" but "does the imperfection reach anything we measure"** — and that is a property of the
project, not a general policy.

**The rule.** If, for a given project, a missing object does not affect *the project build* or *the
things compared between the original and migrated builds*, it does not block the run. If it does,
then in this order of preference: (a) solve the problem of the missing object for the current
revision; (b) find a revision that fully resolves; (c) give up the project.

**The test, which is mechanical, not a judgment.** Ask three questions in order, and record each
answer with its evidence:

1. **Does the reference build succeed without it?** Build the project from a clone made with
   `GIT_LFS_SKIP_SMUDGE=1` (the validator has no option for this: clone it yourself, in the image).
   If the build fails, the content is a build input and options (a), (b), (c) apply.
2. **Does it reach the comparison?** The parity judge compares compile and link *command lines* and
   generated files. Content that never becomes a command-line argument, a compiled source, or a
   configure-generated file cannot move a parity number — but content that is *compiled in* (icons,
   datafiles, embedded resources) does. Check the extracted `model.cmake.json` for the paths.
3. **Does it reach behavior?** If the reference's own ctest suite passes without it, it is outside
   the behavior measure, which counts reference-*passing* tests.

**Prefer (a) — and note that (a) is often narrower than it looks.** "Solve the missing object" rarely
means restoring it: if *one* object of thousands is gone, fetch every other one and skip that single
path (`git lfs pull --exclude=<path>`). The tree is then faithful except for the one artifact upstream
itself has lost, which is a far smaller deviation than skipping all LFS content — and it is recorded
in the spec either way, applied identically in both arms. ⚠ The spec's `lfs: "skip"` reaches the two
arms' clones only: `validate_target_image.sh` and the reference store clone without it, so a target
that needs it must have a `reference.setup` that leaves the reference's tree as the arms' is, and is
validated by hand. Try the reference build before spending a run number on such a target.

Whatever is decided, it is a **spec field** (`lfs`, `submodules`), never an operator's choice on the
day: the tree the agent receives has to be identical in both arms, and the prompt is byte-identical
precisely so the input is too. `submodules` is `true` for everything upstream initializes by default,
or a list of paths (`"submodules": ["lib/linux_x64"]`), which initializes exactly those, including
ones upstream marks `update = none`, in both arms, the validator and the reference store
(`tools/runner/init_submodules.sh`, which proves each is populated). With `submodules: true` the
arms' clones are initialized but the reference store is not: put `git submodule update --init
--recursive` in `reference.setup`, and give the validator `--submodules` and the same `--setup`. Check for stray Bazel files
after the init.

### Preparing a new target, end to end

The order matters, and every step before the scaffold costs time rather than a run number. Without
it pono spent three run numbers: two discovering packages one at a time, and one on an image tag the
spec no longer matched.

```
1. probe        tools/probe/probe_cmake.sh --container ... --out studies/<study>/probes-container   (or reuse an existing probe)
2. image        tools/env/build_target_image.sh --study studies/<study> --from-probe --name <t>
3. VALIDATE     tools/env/validate_target_image.sh --study <dir> <t> <url> <commit> [cmake args...]
4. spec         author the entry in studies/<study>/targets.json
5. scaffold     tools/wave/scaffold.sh --spec ... --target <ID> --arm skill --phase N --wave <id>
6. reference    tools/judge/prepare_reference.sh runs/NNN-slug
7. PATH MAP     author it in the spec, from the reference alone  (see below)
8. selfcheck    tools/judge/selfcheck_reference.sh runs/NNN-slug
9. launch       tools/wave/launch_wave.sh ...
```

**Steps 2 and 3 are the ones that get skipped and shouldn't.**

- `--from-probe` reads the probe's **Containerfile**, not its `probe.json`. The JSON records the
  explicit package list and **not** an `apt-get build-dep <pkg>` line above it. xbmc's probe
  build-deps `kodi`, which is where its `python3-dev` came from; an image built from the package list
  alone configured straight into "PYTHON enabled but not found" on a target whose probe had recorded
  configure exit 0.
- Validation runs the target's **own setup, a full configure, a full build and its ctest** inside the
  image, in a scratch workspace, before a run number exists (`scaffold.sh` allocates the number and
  then runs the prep, so a prep that fails there retires a number). A probe is not a validation:
  pono's probe never ran its `contrib/setup-*.sh`, and FreeCAD's configured in 13 seconds without
  reaching the code path that fails. An image that has not run the project's own setup and a full
  reference build has not been validated, whatever a prerequisite table says. ⚠ pono's image, built
  from its probe and recorded as complete, was rebuilt three times: it could not run the project's
  setup (no `envsubst`), then could not configure bitwuzla (`libmpfr6` without its headers), then
  could not compile pono's SMV frontend (`FlexLexer.h`, which Ubuntu ships in `libfl-dev`, not in
  `flex`). The last blocker appeared only in the reference build, after the prep had run clean.
- **Validate what the reference will run.** `validate_target_image.sh --submodule(s) --setup
  --configure-cmd --build-cmd --ctest-dir`; it also reports what `new_run.sh` would refuse, before a
  number exists. A driver-script build (yugabyte's `yb_build.sh`) is spec `reference.build_cmd` plus
  `reference.trace: false`.
- **Images:** a multi-step recipe is a committed script (`build_target_image.sh --run-script`), with
  every download pinned by SHA-256; tools go in `/usr/local/bin` (an image's `ENV PATH` never takes
  effect). `--from-probe` refuses a probe `RUN` line it would drop. `scaffold.sh` checks the validated
  image ID, not just its tag.

**What each step tends to reveal**, so you know what you are looking for:

| step | what it finds |
|---|---|
| 3 | missing packages, missing submodules, a test binary outside the default target (xbmc's `kodi-test`, pono's `check`), tests that need the network and cannot pass in a container |
| 4 | the scope-trigger counts, the ctest count, which generated headers `config_headers` should name |
| 6 | the include roots the path map needs, and whether the reference builds at all under the spec's args |

**Before the run number exists, everything is cheap.** After it, an image change means re-registering
the run (`tools/env/registry.sh set-run` / `set-base`) and updating `run/target.json`'s
`environment`, not spending another number; after the launch, the image is a frozen condition and a
change is an amendment. Record in the target spec what was retired and why (`_image_history`) and
what was actually run inside the current image (`_image_validated`): a tag alone does not say which
of several builds was the one that worked.

### Author the target's `path_map` between the reference and the first launch

The lab's reference-side path map must be **authored from the reference alone, before either arm
runs**, so that at a large target the judge is not tuned on the arm it is judging. A pilot showed the
cost of not having one: one run's authored config needed a correction pass worth 854 errors.

That creates a step with only one place it can go. The reference does not exist until
`prepare_reference.sh` has run, and the map must exist before the first launch — so it sits **between
them**, and the per-target sequence is:

```
scaffold  ->  prepare_reference  ->  AUTHOR THE PATH MAP  ->  selfcheck  ->  launch arm 1
```

1. **Look only at the reference.** Its include roots, its generated-file directory, its
   FetchContent/third-party layout. Not at any migration, not at the other arm, not at a previous
   run's config for this target.
2. **Write it into the target's spec**, not into a run — `path_map` in `studies/<study>/targets.json`
   — so both arms read the same one and it is committed before the first launch.
3. **Path identity only.** `include_map`, `source_map`, `target_map`, `dep_map` and nothing else.
   `tools/judge/spec_path_map.py` refuses a map carrying `defines`, `flags`, `link_flags` or
   `exclude_targets` and prints nothing, because such an entry would apply to **both arms at once**,
   be written before anyone could see what it hides, and bypass `judge_parity.sh`'s refusal of
   suppressions in an authored config.
4. **Then check it is used.** The no-skill arm's config records it in `_author`; the skill arm's
   records each entry it contributed as `spec path_map baseline`. If neither says so, the map is
   not being applied and the run is measuring something else.
5. **A `null` map is a decision, not an omission.** It is the default answer (below, "The default
   answer for a `path_map` is NULL"), and it is written down with the condition that would falsify
   it. A target whose map nobody has considered is not "simple", it is **unprepared**.

### A check is evidence only if it could have come out the other way

**Before recording any check as rigor, state what result would make it fire, and confirm that result
is possible and distinguishable from the alternative.**

⚠ Three of the first lab's target specs recorded, as the falsification condition for a null
`path_map`, *"the signal is `include-roots` appearing as a cause."* It cannot discriminate:
`include-roots` fires on **no-skill arms regardless of whether a spec map exists** (openttd's
no-skill arm shows 513 errors while openttd *has* an authored map), and skill arms showed 0 on six
of seven runs either way. The cause measures the **arm's own path-identity work**, not the spec
map's adequacy, so the condition would have read the same whether the decision it "tested" was right
or wrong. The workable condition for a null `path_map`: does a **generated** include root appear
among the differing roots in either arm's diff? That is readable per run from `judge/diff.*.json`,
and it separates the spec map's job from the arm's. It is the defect of a tool whose check cannot
fail (`verify_backup` collapsing diff's exit 1 and exit 2, `check_pie` reporting an empty
enumeration as a result, a `pgrep` that matched itself), arriving in the method instead of the
tooling.

**A convenient number is not a measure of the thing you want just because it is available and
correlates.** Before using one as a proxy, say what it counts, and check its extremes for values the
real quantity cannot take. ⚠ To ask whether two arms attempted the same job, the first lab reached
for the compile-action ratio, which was already in the models. It counts PIC and non-PIC objects of
one source as two units of work, so it read openttd's two arms as 1.92× apart when their source sets
are **identical**. The tell was in the same table: gdal's no-skill arm scored **108.3% "coverage" of
the reference**, and a coverage figure above 100% is proof the quantity is not coverage. The
replacement is `tools/judge/source_coverage.py`, which was proven against itself before use:
identity 100%, a truncated migration 68.7% (so the check can fail), and one generated file under two
`bazel-out` configs merging to one source.

### Path identity cannot always be authored from the reference alone — and null fails safely

A target's `path_map` must be authored from the REFERENCE ALONE, before either arm runs, so the judge
is not tuned on the arm it judges. That is sound for the common case and **structurally insufficient
for some targets**, xbmc being the first.

Its CMake build inserts an extra level: generated roots are `build/build/include`,
`build/build/swig`. Two migration layouts are equally plausible and mutually exclusive:

| the migration generates at… | what the mechanism does | what an entry does |
|---|---|---|
| `<bin>/build/include` (mirrors CMake's tail) | already matches | **breaks it** |
| `<bin>/include` (drops the level) | mismatches | **fixes it** |

There is no entry that is right for both, and the rule forbids looking at either arm to find out.

**Choose null, because the failure modes are not symmetric.** An absent entry cannot bind wrongly —
it costs include-root errors that are visible in the diff and attributable. A wrong entry
**manufactures** errors, which is what openttd's first map did: twelve entries, a `bazel-bin` prefix
that never occurs, and per-root tokens that overrode the mechanism's own mapping for exactly the paths
needing it.

**Record the undecidability in the spec**, with the layouts enumerated and a falsification condition
readable from `judge/diff.*.json` — "do differing include roots contain `build/build`?" — rather than
from a cause count.

### The default answer for a `path_map` is NULL — and a null needs a falsification condition

**Start from null and require a reason to add anything.** Four of the first lab's targets, four
`path_map` decisions, and three of them are null: mysql-server (41 generated include roots), bitcoin
(5), gdal (9). In each, every generated root mirrors the source tree, so `author_path_identity.py`'s
own `{build: "@gendir", BIN: "@gendir"}` seeding reaches path identity with no spec entry at all.

openttd is the exception, and it has a structural reason: its CMake build writes generated
headers into `build/generated/<X>` where `<X>` is the source path with `src/` stripped, so the two
trees disagree about *shape* rather than merely about prefix. One entry fixes it. Its first map was
written the other way round, twelve entries before anyone asked whether any were needed (the next
section).

**A null is a decision only if it can be falsified.** Record in the spec, beside the null, what would
show it was wrong (a `_path_map_note` key will do; the tools ignore keys they do not know). Not
"`include-roots` appearing as a cause": three specs recorded that condition and it cannot
discriminate, as "A check is evidence only if it could have come out the other way" (above) shows;
that section gives the condition that can. A null map with no such note is indistinguishable from a
target nobody prepared.

### A `path_map` entry must be tested against the mechanism it layers onto

1. **Read the mechanism before adding to it.** A spec map *layers onto* `author_path_identity.py`,
   which already canonicalizes the generated directories. Ask what is left over, not what is there.
2. **Test the map on synthetic paths before committing it** — `mapped()` is six lines; copy it and
   run both sides through. Most targets need **no** generated-dir entry at all: mysql-server's 41
   generated roots all reach identity with no spec map, because its `build/X` mirrors `X` exactly.
   A target needs an entry only where the two trees disagree about *structure*.
3. **Prefer one prefix entry to many leaf entries.** Leaf entries defeat the prefix extension that
   makes the mechanism general, and each one is a separate chance to be wrong.

⚠ openttd's first `path_map` listed its six generated include roots, gave each its own token, and
guessed the Bazel side as `bazel-bin/...`. It was committed, and a run launched on it. It was wrong
in both halves, and it would have **manufactured** parity errors rather than removing them:

- Bazel's include arguments carry `bazel-out/<config>/bin/...`, **not** `bazel-bin/...`, so every
  Bazel-side entry was unreachable.
- `author_path_identity.py` already seeds `imap = {build: "@gendir", BIN: "@gendir"}` and matches by
  **longest prefix** (its `mapped()`). Per-root entries *override* that for exactly the paths that
  needed it — leaving the reference at `@generated_script_api` while Bazel stayed at
  `@gendir/src/script/api`.

The whole correction was **one entry**: `build/generated -> @gendir/src`. openttd's CMake build
strips the leading `src/`; Bazel keeps it; re-adding it on the reference side lets prefix extension
cover all six roots. It never names Bazel's config-dependent bin dir, so it holds under any
configuration — checked against two.

### The full cycle for a parked run

```bash
tools/runner/collect_run.sh       runs/NNN-slug   # isolation verdict — required, never skipped
#   collect_run.sh sets `status: complete`; verify_backup.sh, and so park_run.sh, refuse a run with a bundle and another status
tools/make_bundle.sh              runs/NNN-slug   # authoritative; needs the live tree
tools/verify_backup.sh                            # A2B_ONLY_RUN=NNN-slug: 27 s, not 690
tools/runner/park_run.sh          runs/NNN-slug   # capture + hold. The next run can launch NOW.
#   ... later, in a gap with nothing live ...
tools/runner/from_holding.sh      runs/NNN-slug   # restore: judging rebuilds, so it needs a tree
tools/judge/verify_run.sh         runs/NNN-slug   # judge; marks parked.json verification complete
tools/judge/test_case_index.py    runs/NNN-slug   # only if tests came back unmatched
tools/judge/verify_run.sh         runs/NNN-slug   # ⚠ AGAIN, if the line above found anything
python3 tools/judge/source_coverage.py runs/NNN-slug
tools/runner/from_holding.sh --release runs/NNN-slug   # drop the working copy; holding is authoritative
tools/runner/runner_home.sh check                 # judging ran as the runner: the home must still match
tools/judge/build_from_record.sh  runs/NNN-slug   # the bundle, on a fresh clone, in the BASE image
python3 tools/judge/draft_results.py   runs/NNN-slug   # from runs/NNN-slug/results-notes.json
python3 tools/judge/results_header.py  runs/NNN-slug --write   # last: it carries the record build's verdict
```

⚠ **The judge's own build is not the migration's.** `verify_run.sh` builds the live
tree, in the image committed from the agent's container: whatever the agent installed outside apt
(one run: FFmpeg 9 in `/usr/local`) or left in `/tmp`, and whatever the project's `.gitignore` hides from a
commit, is there. `build_from_record.sh` clones the upstream commit, checks out `migration.bundle`,
runs the target's prep, and builds `//...` in the run's base image with a fresh output base and cache. Its
verdict goes in the header as `rebuild_from_record`. It needs no live tree, so it runs on held runs too.

`--release` deletes rather than copies: the holding copy was never moved. `verify_backup.sh`
reports a status contradiction for a run that has a bundle and a manifest not saying `complete`
(`collect_run.sh` writes that), correctly.

After judging a parked run, release it with `from_holding.sh --release`, never `park_run.sh`, which
marks it unjudged again.

**Re-judging a run already in holding** is `from_holding.sh --rejudge "WHY" runs/NNN-slug`, then
`verify_run.sh --steps <only the steps in question>`, then `--release`. It refuses while the run's
`judge/` has uncommitted changes, and records the reason in `judge/rejudges.jsonl` and
`run/target.json`. A restored tree has no Bazel output base, so a step that reads built outputs needs
`build` with it (`--steps build,smoke`).

⚠ **A run with an AGGREGATED test suite must be judged twice.** `test_case_index.py` matches a
ctest case to the target whose **binary registers it**, and that answer can only come from running
the built binary — which does not exist until `verify_run.sh` has built the migration. So on the
first pass `test-cases/index.json` is absent, `verify_run.sh` reads no case index (it looks for one at
`judge/test-cases/index.json`), and every aggregated case comes back unmatched.

On xbmc's no-skill arm that is the difference between `tests_migrated_fraction: 0.0` and **1,687 of
the reference's 1,689 passing cases registered by `//:kodi_test`** — 99.9%, in a single GoogleTest
binary carrying 5,163 cases. A one-pass judging of that run records the most
wrong number available.

**So: when `tests` comes back with a large `unmatched_reference_passing` and few Bazel test targets,
run `test_case_index.py` and then `verify_run.sh` a second time.** And keep the two claims apart —
the index establishes that the cases were **migrated**, never that they **pass**: xbmc's aggregated
target registers 1,687 of them and still fails.

### Park a finished run; judge it later

Judging does not have to sit between two launches. What the next launch waits for is **capture**,
not analysis: the next run's containment check refuses to launch while a finished run's leftovers
are visible, and `to_holding.sh` expunges the Bazel output base, so `file`/`ldd` on the built
executables and `configuration_kept` cannot be retaken afterwards. `park_run.sh` takes those from
the live workspace and holds the run unjudged, so capture and analysis are separate steps:

```bash
tools/runner/collect_run.sh runs/NNN-slug     # unchanged: isolation verdict, still required
#   then make_bundle.sh and verify_backup.sh: park_run.sh refuses without a verified bundle
tools/runner/park_run.sh    runs/NNN-slug     # capture + hold. Seconds. The next run can launch NOW.
#   whenever, with nothing live: from_holding.sh, then verify_run.sh ("The full cycle for a parked run", above)
```

`park_run.sh` refuses without `run/isolation.json`, so parking cannot be used to skip the isolation
check. It writes `judge/parked.json` with `verification: pending`, and `build_index.py` renders such
a run as **parked — verification pending** in both tables — a parked run can never be
mistaken for one whose judge columns merely came out empty.

**Run `tools/judge/test_live_capture.sh` after touching `tools/judge/capture_live.py` or
`tools/judge/resolve_checks.py`.** It resolves the checks against a live tree, captures, destroys
the tree, and resolves again, requiring identical verdicts. The second resolve runs with `--force`,
so the holding guard is off and only the capture can supply the answer. ⚠ It failed the first time
it was run: `rpath` and `pthread` fell back correctly while **`pie` silently became "could not
run"**, and `pie` is elevation evidence (structural to behavioral), so parking would have quietly
moved causes between classes and changed the count a study exists to measure. The corrected fallback
changes nothing for a run judged live: the first lab re-resolved all 52 of its recorded check tables
with the code before and after, and they were byte-identical.

---

## 8. Metrics

```bash
python3 tools/metrics.py --json runs/<id>/run/transcript.jsonl > runs/<id>/run/metrics.json   # without --json it prints a human summary
```

⚠ **Deduplicate by `message.id` before summing tokens.** The transcript writes **one record per
content block**, each carrying a copy of the same `usage` object, and summing per record inflated
output tokens by **2.2×**. `metrics.py` deduplicates; hand-rolled `jq` pipelines usually do not.

Related: `grep -c` counts *lines*, not commands. A multi-line command mentioning
`diff.py` twice counts as two invocations. Count command strings.

Report tokens **by category**, never as a single number. Input dominated output
by ~130× on the first lab's runs, so an output-only figure hides where the cost is.

To see runs side by side: `tools/compare_runs.py` (per-run table),
`--by arm` or `--by target,arm` (median, range, sd), or `--pairs`.

**Prefer the portable metrics** when citing a result — diff rounds, tool calls,
API calls, wall clock. They are harness-independent. Token counts are
harness-specific and easy to compute wrong.

## 9. Capture everything before it evaporates

⚠ An agent may leave its evidence where nothing keeps it. The first lab's first run wrote its
`diff.json` and both models to the inner agent's *session-scoped* `/tmp` scratchpad, and nothing in
the repository proved the migration converged. A later agent kept them in-repo, unprompted, but you
cannot rely on that.

`tools/runner/collect_run.sh` copies the transcript and every top-level
scratchpad file under 2 MiB into `run/artifacts/`. Anything the agent wrote
elsewhere, look for as runner:

```bash
tools/runner/as_runner.sh /home/runner/t -- bash -c \
  'find /home/runner/w/NNN /home/runner/t/NNN -name diff.json -newermt "<started_at>"'
```

Then store the run per `BACKUP.md`: the migration output as a **git bundle**
(authoritative) plus a patch (readable cross-check), against the upstream URL
and commit, never the working tree:

```bash
tools/make_bundle.sh runs/NNN-slug     # reads a live runner workspace as runner
tools/verify_backup.sh                 # bundle and patch both reconstruct, and agree
```

`make_bundle.sh` handles LFS targets, and writes changes inside submodules and changed LFS files
beside the bundle (`migration-extra.json`); `verify_backup.sh` checks them.

### Backups must capture deletions

⚠ A migration may **remove** files, and its record must show that. `tools/make_bundle.sh` copies
the tree with `rsync -a --delete`; an early version lacked `--delete`, so removed files stayed in
the bundle, which went unnoticed until a run deleted the whole CMake build. After bundling, confirm
that `grep -c '^deleted file mode' runs/NNN-slug/migration.patch` matches the deletions in the
workspace.

### Before the next run on the same target

A finished migration of the same project must not be visible to the next run.
`tools/check_containment.sh` refuses to launch while a finished run's session
leftovers are visible to the runner. After `collect_run.sh`, verification, and
`make_bundle.sh`:

```bash
tools/runner/to_holding.sh runs/NNN-slug
```

It records the size of the run's cold cache (`/home/runner/t/NNN/cache`), stops
the workspace's Bazel server and expunges the output base. It then copies the
workspace, the private temp dir except the cache, and the session directory into
`~/.local/share/lab-holding/NNN/` as owner-owned files, counts them, and only
then deletes the originals as runner. The isolation check treats any use of
the holding path as contamination.

## 10. Write the results document

`tools/judge/draft_results.py` writes `RESULTS.md` from the run's records and your
`results-notes.json`, and `tools/judge/results_header.py --write` then refreshes its measured fields
("One pair, end to end"). `templates/RESULTS.template.md` shows the header's shape; do not copy it in
first, or the draft refuses to overwrite it. The
structured header carries the machine-readable facts (outcome, metrics, tokens,
per-check verification verdicts, `environment_deviations`, findings); the
free-form sections carry the argument.

The header is what `RESULTS_INDEX.md` is generated from, so its fields are
standardized, and `validate_runs.py` enforces them:

- **`headline`**: one line, in the reader's terms.
- **`outcome.converged_self`**: the agent's *own* parity diff, `null` if it
  ran none. It is not the judge's verdict. ⚠ The first lab's early records kept both under one key,
  `outcome.converged`, so the same key meant two things.
- **`outcome.migration_kind`**, **`behavior_equivalent`** (from tests and
  runtime, not from any diff), and **`scope_stop_honored`** (`null` for no-skill
  arms, or when no stop applies).
- **`judge`**: whether the BASELINE §5–6 judge ran (and if not, why);
  `errors_no_suppressions`, the count without the agent's own suppressions (not comparable across
  arms: JUDGE.md); and every error category classified as benign, structural, or behavioral.
- **`verification.tests`**: counts, with the reference build's counts.

After writing or changing any RESULTS or MANIFEST header:

```bash
python3 tools/build_index.py && python3 tools/validate_runs.py
```

`validate_runs.py` fails if the index is stale.

Two fields people skip, both load-bearing:

- **`verification.generated_file_bytediff`** — required whenever the target has
  a `configure_file`. Leaving it `n/a` on such a target is a protocol error, not
  an omission.
- **`environment_deviations`** — tools the inner agent installed or chose for
  itself, differing from `environment_offered` in the manifest. Not a violation;
  just something a later reader cannot recover.

Then promote anything durable into `FINDINGS.md` with a status label, and list
the finding ids back in the results header's `findings:`.

The final section ("What this does not tell us") is not modesty. One pair is n = 1 per arm: the
honest scope of any claim from it is narrow, and writing it down keeps a future reader from
over-reading the result.

**The header schema is not fixed.** Add fields when a run teaches you that
something should have been recorded, and backfill the earlier runs if it is
cheap. `environment_offered` exists because an early run raised the question of
which toolchain the inner agent actually used.

---

## Habits that each cost the first lab something

These are not steps of a run. They are rules for your own conduct while you work, and for whoever
changes the lab's tools. Each is here because breaking it cost the first lab a run, hours of an idle
machine, or a conclusion that was wrong.

### Keep the literal record; digest it as late as possible

**A verification is an artifact, or it did not happen.** Keep the command and its output, cite them,
and write the summary last. A label such as "verified by the outer agent" can be wrong in either
direction and nobody can tell afterwards; the command and its output can be re-read, disagreed with,
and re-run. Rule 7 of "What "done" means for a tool we measure with" (below) asks for an honest
label; this rule asks for the data. In the words of the first lab's operator: "I would prefer
verbose, literal records of what verification consisted of. Digesting that verification data into
e.g. a summary for human eyes ought to occur as late as possible."

1. **Run checks through `tools/vlog.sh`.** It runs the command, keeps stdout and stderr exactly as they
   were produced in `verification/out/<id>.txt`, records the command, user, cwd, exit status and
   duration in `verification/log.ndjson`, and **passes the exit status through**, so a failed check
   cannot read as a pass. It is append-only: entries are never edited or deleted, including the ones
   that turn out to say something inconvenient.

   ```bash
   tools/vlog.sh --tag backup --note "why this check exists" -- tools/verify_backup.sh
   ```

2. **Cite the entry, don't re-describe it.** `[ran V0002]` in prose beats a sentence summarising what
   V0002 printed, because the reader can call `tools/vlog.sh --show V0002` and see for themselves. The
   summary is written last, over the top of the record, and never replaces it.

3. **`tools/lint_claims.py` enforces this** in the documents that carry evidence (every run's RESULTS, or the list a lab
   gives as `claims_lint_scope` in its records' `conditions/history.json`). A past-tense claim —
   verified, confirmed, validated, checked, reproduced — must sit beside one of: `[ran V####]`, a path
   that exists, the command in backticks, `accepted on reading`, or `[unverified]`. It runs in
   `validate_runs.py`, so it fails the same check everything else does.

   It is a **checklist, not an oracle**: on its first pass over three of the first lab's documents
   it raised 13 items of which 5 were real, and after four rules for reported speech, hypotheticals,
   quoted words and named methods, 3 of 3 were. Expect to tune it when it cries wolf; do not silence
   a claim by rewording it into a form the regex misses.

4. **This applies to the lab's own adjudications, not just the agents'.** The case that produced the
   rule was the outer agent checking a reviewer's findings with a few greps and writing "verified":
   the abstraction the lab exists to catch in inner agents.

### Before launching, prove the machine is quiet — the freeze is binary

⚠ **Cost one run.** Before every launch, show that nothing of yours is still running on the machine;
the rule is **"no verification or builds while a run is live"**, and the first lab's study had
frozen it as a condition in its pre-registration. A run was launched there with a cmake
image-validation build still going, and was voided 128 seconds later.

The load was almost certainly harmless: load1 read 0.90–1.17 through the run's first minute. That is
not the point. **The freeze is a binary condition, not a budget.** Keeping the run would have
required every later reader to trust the outer agent's judgment that the interference did not
matter, which is the abstracted verification claim the lab does not make. Void it and lose $5,
rather than carry an asterisk through the whole study.

Two habits that would have prevented it:

1. **Check for finished work before relaunching it.** The build was redundant: cmake's image had
   already validated in-container (exit 0, `container uid: 0`), and the validation was started again
   without reading the earlier attempt's record. A long job that "seems to have vanished" has
   usually finished; `verification/log.ndjson` says so in one line.
2. **Make "quiet" an artifact, not an impression**, immediately before the launch, through
   `tools/vlog.sh`: `tools/runner/as_runner.sh /home/runner/t -- a2b-podman ps` lists no container
   (run from the runner's temp space, never from its home), `ps -eo user,pcpu,comm --sort=-pcpu`
   shows no compiler, linker, `ninja`, `ctest`, `cmake` or `bazel`, and the first number of
   `/proc/loadavg` is under 1. And when checking, remember that
   `pgrep -f <pattern>` matches your own command line — 3627178 in this incident was the checking
   shell itself.

### The heartbeat: arm the next one FIRST, and keep exactly one in flight

This applies only where the agent's client wakes the agent when a background command ends (Claude
Code does) and the operator wants work to go on unattended, without typing "keep going".
`tools/loop/heartbeat.sh [seconds]`, started in the background, sleeps, prints the lab's state, and
by ending wakes you. It is a **chain**: a wake that does not arm its successor ends it silently.
⚠ **Seven hours lost** in the first lab: two heartbeats were briefly in flight, both fired, both
were answered, neither armed a successor, and the lab sat idle with a judged run waiting.

1. **Arm the next heartbeat as the FIRST action of the wake**, before reading results or doing any
   work. Arming it afterwards works right up until a turn ends before you get there.
2. **Keep exactly one in flight.** Two is how you lose track of whether one is armed; the second
   firing looks like the first and invites the assumption that the chain is alive.
3. **When the two rules conflict, "exactly one" wins.** A wake that arrives while a successor is
   already armed needs no new one: the chain's purpose is that *a* successor exists, not one per
   notification.
4. **The heartbeat is not a progress signal.** Its BUSY check knows only about named lab tools, so
   ad-hoc work reads as IDLE. It answers "is a known lab tool running", not "is the machine quiet";
   the pre-launch quiet check (above) is the stricter one and is what gates a launch.

### Never wait on `pgrep -f` for a string your own command line contains

⚠ `pgrep -f` matches full command lines, including that of the shell running the wait, which
contains the string `verify_run.sh`. So this loop sees itself and **never terminates**:

```bash
until ! pgrep -f verify_run.sh >/dev/null; do sleep 30; done      # WRONG
```

`pkill -f <pattern>` fails the same way in the other direction: it kills the shell that sent it.

**Wait on the artifact, not on the process.** The artifact is what the next step reads, and the test
cannot match itself:

```bash
until [ -f runs/NNN-slug/judge/verify.json ]; do sleep 30; done         # right
until [ -f "$OUT" ] && grep -q 'IMAGE VALIDATED' "$OUT"; do sleep 60; done
```

When you must wait on a process, capture its PID when you start it and wait on that (`wait $pid`, or
`kill -0 $pid`), never on a pattern. Before reporting "still running", check that the check can say
"no": `pgrep -af <pattern>` and read what it matched. Where a pattern cannot be avoided:

- **Match on `ps` output with a bracket class**, which cannot match the grep's own line:
  `ps -u "$USER" -o args= | grep -cE "[v]erify_run[.]sh"`.
- **Put the pattern inside a script file, not on the command line.** A process running
  `heartbeat.sh 180` has none of the pattern in its `args`, so nothing can self-match. The same goes
  for a shell that EDITS such a script: a heredoc containing the literal pattern makes the editing
  command match too.

What it cost the first lab: 49 such loops spinning, some for more than 24 hours, while **no lab work
was running at all**; an image validation reported as "still running" four times after it had ended;
and 49 "Background command failed" notifications when the loops were killed, none a real failure.
The rule was broken three more times in one evening after it was written down: the natural way to
write the check is to name the thing you are waiting for.

### Never edit a script a job is currently executing

⚠ Bash reads a script **incrementally**, so an edit shifts every byte offset after the running
interpreter's position and the job goes on from the wrong place. In the first lab
`validate_target_image.sh` was edited during a 30-minute image validation: the job printed
`IMAGE VALIDATED` from inside the container and then died with `line 96: INNER: command not found`.
`bash -n` on the file afterwards was clean: the file was never broken, the *execution* was.

Success printed and a nonzero exit is also the symptom of the quoting bug in "A containment claim
must be proven by the contained process, not by the launcher" (below), an unrelated cause. Do not
diagnose this class from the symptom: check first whether the script changed under the process
(`stat -c %y "$(readlink -f <script>)"` against the job's start time; `git log` misses an edit that
is not committed, and prints nothing for a path behind the records root's `tools` link). The evidence such a run
produced may still be good, but its **exit status is not**, so it cannot be cited. Re-run it.

### Never clean a directory a job you launched is using

⚠ Check for live work in a path *before* deleting it; residue is never so urgent that it cannot wait
for that check. In the first lab a scratch tree was removed with `rm -rf` while a revalidation
started ninety seconds earlier was building in it, and the build kept running against a tree that no
longer existed.

Cleanup across a uid boundary also needs **two passes, from opposite sides**. Files a container made
are owned by a subuid the host owner cannot touch (`podman unshare` cannot reach them either), and
container-root cannot remove owner-owned files or unlink an owner-owned directory (the owner is
unmapped inside the container). Clear the contents from inside the container first, then the
directory from outside.

### What "done" means for a tool we measure with

A measurement tool is done when a real run has produced its output and someone has read it. ⚠ Five
adversarial reviews of one of the first lab's pre-registrations produced **17 findings, every one
true**, and almost all were the same kind of thing: a measurement tool written, reported as done,
and **never executed against a real run**. A flake re-run grepped a lab file *as the runner*,
through a doubled path, with both failures swallowed, and could never have fired for any run.
`configuration_kept` searched only the workspace, where one of the two pilot runs had built its
reference *beside* it. A before/after snapshot copied the tables **before** regenerating them, so
the file named `after` held the *before* data, and that was the **second** failed attempt at the
same fix. A `check:` resolver reported "benign, no source references this macro" when it could not
run the grep at all.

"Verify your own verification" (section 7) already says to prove a harness works before believing
it. The failure was not applying that to the lab's own instruments. So, concretely:

1. **"Done" means an artifact.** A tool is done when a real run has produced its output file and
   someone has read it. Not when it is written, not when `bash -n` passes, not when it is committed.
   A prerequisite table entry should cite the artifact path, not the commit.
2. **Every measurement tool carries two controls**, the same pair the judge already uses: a **planted
   defect it must detect** (a check that cannot fail is vacuous) and a **cannot-run path that must not
   read as a pass** (the direction that silently weakens a result).
3. **Never suppress a measurement tool's errors.** `|| true` and `2>/dev/null` around a tool that
   produces evidence turn "this never ran" into "this found nothing". `verify_run.sh` still has
   some; each is a place a measure can vanish without a trace.
4. **A fix is a change, and gets the same treatment.** Three of one review round's seven findings
   were defects introduced by the previous round's repairs. Repair under time pressure is where the
   error rate is highest, which is exactly when validation gets skipped.
5. **Distrust your own summary the way you distrust the agent's.** One agent's report contained
   an accurate claim and a stale one in the same paragraph. So did the outer agent's own reports to
   the operator, repeatedly.
6. **A simulation of the code is not the code.** The third attempt at one ten-line fix was confirmed by
   writing a Python analogue of the shell and reading it — which is the same error one level up. Run
   the artifact under test. `tools/judge/tests/` exists for exactly this, and every entry in it earns
   its place by having caught something.
7. **Write "accepted on reading", not "verified", when that is what happened.** Two review rounds were
   adjudicated in about a minute of greps and recorded as "verified by the outer agent". Half were; the
   rest were accepted on reading. The distinction costs one word and is the difference between a record
   a reader can trust and one they cannot.

### A containment claim must be proven by the contained process, not by the launcher

1. **Never pass a multi-line script as an interpolated `bash -c "…"`.** Use `bash -s` with a
   single-quoted heredoc and positional arguments. A future comment cannot break it. `bash -c "$VAR"`
   — one word, already-built — is fine; every other launcher in the lab uses that form.
2. **Have the contained process assert its own containment, and make the assertion fatal.**
   `validate_target_image.sh` runs `id -u` inside and exits 3 unless it is the container's root. The
   claim is then an artifact in the log (`container uid: 0`), not a property of the launcher's
   intent.
3. **Prove the guard both ways.** Same test on the host as the owner must refuse: uid
   1000 → `CONTAINMENT FAILURE`; inside the image → 0.
4. **Ownership is the cheap forensic.** In a scratch workspace, anything the container made is
   runner-owned; anything the host made is owner-owned. `ls -ld */build` answers "where did this
   actually run?" in one line, after the fact. (The validator removes its scratch workspace when
   it ends; `--keep` leaves it for this kind of look, and it must then be removed before any launch.)

⚠ What happened in the first lab: `validate_target_image.sh` passed its inner script as an
interpolated `bash -c "…"`, and a comment added to that script contained a double quote
(`... FreeCAD's configure stops at "The OndselSolver git submodule`). The quote closed the string
early. The container ran the clone and exited; **`cd $W`, configure, build and ctest were then
executed by the outer host shell as uid 1000**. The script printed `IMAGE VALIDATED: … all ran in
the image` for a build that ran on the host, and the ownership of what it left behind said so:
`imgcheck-cmake/build` owned by the host owner, `src` by `runner`. Three conclusions rested on such
validations and all three were wrong: that cmake's image "needed no extra package" (it fails in the
container without `libssl-dev`); freecad's "VTK not found while `libvtk9-dev` IS in the image"; and
openttd's "dubious ownership", explained with an invented uid-mapping story and a `chown 0:0 .` fix
that returns EPERM and does nothing. A wrong mechanism with a fix that appears to work is worse than
an open question.

### Restoring a parked run: ownership, and what a count cannot prove

`tools/judge/lib.sh` refuses any run carrying `moved_after_run`, because re-judging a held run once
overwrote a run's judge.log. So a parked run is judged only after `tools/runner/from_holding.sh` has
restored it: it restores **only** a run whose `parked.json` says `verification: pending` (or one
named with `--rejudge`), keeps the holding copy, and counts the restored tree against it. ⚠ Two
traps it hit, both worth knowing before writing anything similar:

1. **Extract with `--no-same-owner`.** The holding copy is owner-owned; extracting it through
   `as_runner`'s user namespace wrote the files as **uid 166535**, which is neither runner nor
   anything git accepts. git then refused the tree, and judging reported `deleted CMake files: []`
   **from a command that had failed** — indistinguishable in the output from a tree with nothing
   deleted. It set `migration_kind` to `partial`; re-judged on a correct tree it is `additive`.
2. **A count proves presence, not usability.** The entry count passed — 4908 = 4908 — because every
   file *was* there. `from_holding.sh` also runs `git status` in the restored tree and refuses if
   it fails. Whenever a check counts things, ask what it would still pass on.

Cleaning up a restored tree afterwards needs the two passes of "Never clean a directory a job you
launched is using" (above).

**`as_runner.sh` already enters the run's image** when the directory is a registered run, so do not
wrap a command in `a2b-run-env` yourself — inside a container there is no `podman`, and the failure
reads as a missing binary rather than as double-wrapping.

### When an adversarial review is worth its cost

Spend a review where a mistake would be expensive, and make the reviewer run things. The first lab's
measure of what one buys: five reviews, about 1.3M subagent tokens, 17 true findings, zero false
ones.

- **Review before an irreversible or expensive commitment** — a freeze, a long run sequence, a
  published claim. Not continuously.
- **Two parallel instances when the stakes are high.** They overlap on about a third of what they find
  (30% and 43% in the two measured rounds), and the unique findings are as true as the shared ones.
  Two passes find roughly 1.7× what one does, for 2× the cost. Worth it before a freeze; not worth it
  for routine work.
- **Tell the reviewer to run things.** Every highest-severity finding came from a reviewer that
  executed code or read saved artifacts, not from one that read prose.
- **Ask for a claims audit explicitly.** Two findings were false statements in documents the outer
  agent itself had written, including one in an erratum. "Check that every 'done' and 'validated' in
  this document matches the code" is a distinct, cheap, high-yield instruction.
- **Give the reviewer permission to find nothing**, and do not read a clean report as a failed one. In
  four passes none took the offer — on artifacts that always did still have defects, so the question of
  whether they *can* remains open.

## ⚠ Telling a working container from a hung one

Before killing a build as hung, look for the work itself. The first lab's outer agent killed a
legitimate reference build, which cost about 18 minutes, on two pieces of evidence that are both
worthless:

1. **`ps` on the podman *client* showed 0.0% CPU.** The client proxies; it does no work. Its CPU
   figure says nothing about the container.
2. **`as_runner.sh <dir> -- ps -e` inside the container showed nothing running.** It could not: that
   command starts a **new container with its own PID namespace**, and shows that container's own
   processes. A fresh container can never see another container's work.

**What to look at instead**, cheapest first:

- **Does the store directory grow?** — but **name the store**, do not glob. `/home/runner/t` holds
  the stores of every earlier target (thirty, by then, in the first lab), and
  `du -sh /home/runner/t/ref-* | tail -1` returns whichever sorts last: a **pono** store from three
  days earlier was read as "74 MB, not growing", and a live build taken for hung. Find the one being
  written first — `ls -dt /home/runner/t/ref-* | head -1`, or read `store_id` from the run's
  `judge/reference/reference.json` once it exists — then `du -sh` *that path* twice, a minute apart.
  A working reference build adds tens of MB a minute.
- **Host-wide compiler processes**: `ps -eo user,pcpu,comm | grep -E 'cc1plus|ld|ninja|ctest'`.
  Rootless podman's container processes are visible on the host as the `runner` user, under their
  real names. **This is the reliable signal** — it was right when the directory check misled. A
  named `ctest` or `cc1plus` owned by `runner` means work is happening, even at 0% CPU in that
  instant.
- **The run's own logs**: `judge/verify/*.log` are written as the steps proceed.
- **A long silence is normal.** `prepare_reference.sh` prints one line and then says nothing until
  the build and ctest finish. On cmake that is 15–25 minutes with no output at all.

**And know what you are about to pay for.** The reference store id hashes the *build directory*,
which `verify_run.sh` takes from **the agent's own config**. Two runs of the same arm on the same
target at the same commit can therefore need **different reference stores** — in the first lab one
agent built at `/tmp/cmbuild` (mapped to `build`), the other at `.cmake-build`. The second one is not
reusing anything; on cmake it is a full build plus 732 ctest cases. That is correct behavior, not a
fault, but it means "judging the replicate" is a 20-minute job and not a 2-minute one.

**Cleaning up after killing one is a two-pass job**, for the reason `from_holding.sh --release`
already documents: ctest leaves read-only directories owned by a container subuid. Contents from
inside a container (`chmod -R u+rwX` then `find -delete`), the now-empty directory from outside as
the owner. `prepare_reference.sh` refuses to reuse a store with no record and tells you which one —
believe it, and remove it rather than working around it.
