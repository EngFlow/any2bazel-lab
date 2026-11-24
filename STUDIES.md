# Preparing and running a study

This document is for an operator, and the operator's AI agent, who have finished
[SETUP.md](SETUP.md), can make and judge one run by [RUNBOOK.md](RUNBOOK.md), and now want a set of
runs that supports a claim. [GUIDE.md](GUIDE.md) defines the vocabulary. Paths that begin
`studies/`, `runs/` or `conditions/` are in your records root, where you work. In the records root,
`tools/` is the link to this repository's tools.

"The first lab" is the lab that wrote these tools, over three studies and about a hundred runs. Its
records are not published. What it learned about study design is in section 8. What the tools still
assume about the first lab's own studies is in section 9. Read that section before you trust the
tools on your study. What the tools do not yet do for a study of several targets is in section 10.

## 1. What a study is

A study is a set of runs made to answer a question that was written down before the first run was
made. Writing the question down fixes which runs will be made, what will be measured on each, and
what result would count for or against each claim, before any result can influence those choices.
Decide first which comparison the runs are for. The first lab ran three designs:

| design | supports | does not support |
|---|---|---|
| a few small projects, three runs per arm on each | how much each arm varies from run to run, and whether the arms differ on those projects | anything about larger projects |
| many projects across the size tiers, one pair each | a pattern across projects: in how many pairs one arm did better on a stated measure | a claim about any one project, or how often an outcome recurs |
| a changed skill, one skill-arm run per project, against earlier skill-arm runs on the same projects | whether each change does what it was written to do, and whether any run got worse | how often a change works; anything about the skill compared with no skill |

A study's files are in `studies/<study>/`: its pre-registration, its target spec `targets.json`, and
what the tools write there (`probes-container/`, `envs/`, `waves/`, `waves.tsv`).

## 2. Choose and screen targets

GUIDE.md gives the size tiers. Keep the results of your screening, rejections included, in
`targets/REGISTRY.md` ([template](templates/REGISTRY.template.md)). What made a project a bad
target for the first lab:

- It already has a Bazel build. `tools/new_run.sh` refuses a tree that contains `BUILD`,
  `BUILD.bazel`, `MODULE.bazel`, `WORKSPACE*`, a `CLAUDE.md` or a `.claude/` directory. Check also
  that the project is not a module in the Bazel Central Registry (`ls ~/.cache/bcr-snapshot/modules`
  lists the modules by name). Where a public Bazel build exists, an agent may recall that build
  instead of making a migration. Bazel files inside vendored third-party code are a different case,
  admitted with `--allow-vendored-bazel DIR`. The first lab screened 799 repositories and dropped
  15 for Bazel files. In at least 9 of those, the files belonged to a vendored dependency.
- Its repository's name contains `lab`, `skill` or `any2bazel` (for example `gitlab-runner` or
  `matlab-tools`). The inner agent's workspace path ends in the repository's name, and the
  containment check takes a path that contains such a word to name the experiment, so
  `tools/new_run.sh` refuses the project. Use a fork under another name.
- It does not build natively on Linux.
- It has no test suite. The lab can then check that a migration builds and how its commands
  compare, but not that the migration behaves like the original.
- It is too small to tell the arms apart on the measure you care about. On three of the first
  lab's four smallest projects, every run in both arms compiled 100% of the reference's sources.
- Its reference build leaves no room under the caps for an agent's own build beside it.
- A faithful checkout is not possible. One of blender's 6,892 git-lfs files was missing from the
  server, and FreeCAD does not configure without its submodules. Each case is handled by a spec
  field (section 3), which is decided before the runs and applied to both arms.

Probe a project before spending a run on it (RUNBOOK.md, "Preparing a new target, end to end"):

```
tools/probe/probe_cmake.sh --name <name> --url <url> --commit <sha> \
    --container localhost/a2b-base:current --packages "<apt packages>" \
    --out studies/<study>/probes-container
tools/env/build_target_image.sh --study studies/<study> --name <name> --from-probe
tools/env/validate_target_image.sh --study studies/<study> <name> <url> <sha> [cmake args...]
```

The probe builds the project once in a container, under the default per-run caps, and records
translation units, CMake targets, the ctest count, build time and peak memory. `--from-probe` reads
the probe's `Containerfile` from `studies/<study>/probes-container/<name>/`, so give the probe the
`--out` shown above. The validator runs the setup, a full configure, a full build and ctest on a
fresh clone inside the image. Give it the `--setup`, `--configure-cmd`, `--build-cmd` and
`--submodule` values the spec's `reference` will carry, or it validates a different build. Record
the failing tests the validator prints, because only tests the reference passes are counted later.

A probe is not a validation. The probe of the project pono passed, and pono's image then cost three
run numbers before an agent ran: two for packages that only the project's own setup scripts needed,
and one because the spec still named the previous image. Before `tools/wave/scaffold.sh` has run, a
mistake costs time. After it has run, a mistake costs a run number, and a number is never reused.

## 3. The target spec and the image

`studies/<study>/targets.json` holds what every run of the study has in common, and one entry per
target. [templates/targets.example.json](templates/targets.example.json) is a complete spec with one
small target, lensfun. The tools ignore keys they do not know, and the first lab kept its notes in
the file under keys beginning with `_`.

| key | what it holds | read by |
|---|---|---|
| `common.intent`, `common.withheld`, `common.informative` | the prose of every run's `MANIFEST.md`: why the run is made, what the prompt does not tell the agent, what either outcome would show | `tools/wave/scaffold.sh` |
| `common.caps` | `width1` (a run alone gets the whole slice) or `default` | `scaffold.sh`, which refuses a different `--caps`; `tools/run_capped.sh`, through the launcher |
| `common.stall_rule` | `idle_min` and `no_progress_min`: when present, the monitor stops a run that has been idle, or without a progress event, for that many minutes | `tools/monitor/watch_run.sh` |
| `upstream`, `commit` | the clone URL and the pinned commit. The runner clones it with no key or token, so give an `https://` address of a public repository. Spell the URL the same way every time. The URL is part of the reference store's identity, so another spelling builds a second reference | `scaffold.sh` |
| `image` | the tag of the target's validated image | `scaffold.sh`, which refuses a tag or image id that differs from `studies/<study>/envs/<name>/image.json`, and only prints a note when that file is absent |
| `new_run_flags` | options passed to `tools/new_run.sh` as written: `--claude-env "K=V ..."` (the agent's environment), `--allow-vendored-bazel DIR`, `--allow-target-claude-md` | `scaffold.sh` |
| `submodules`, `lfs`, `upstream_agent_config` | for the first key, `true` or a list of submodule paths; for the second, `"skip"` to leave git-lfs files as pointers; for the third, `true` to keep agent configuration the project itself ships | `scaffold.sh`; `tools/judge/prepare_reference.sh` (a list of submodules) |
| `prep` | `command` and `manifest_paths`: the project's own dependency setup, run as the runner before launch, logged, timed and content-hashed | `scaffold.sh` |
| `purpose`, `scale`, `scope_triggers` | what the target is in the study for; the target's size, as `translation_units` (the figure the probe's `probe.json` gives) and `targets` (the sum of that file's `cmake_targets`); each construct the skill's scope text speaks to, with `trigger`, `count`, `note` and `skill_position`. The last of these quotes the SKILL.md of the commit you froze (the example's quotations are from `c1ca1b4`; replace them with the words of the commit you install) | `scaffold.sh`, which writes them into the manifest. From the manifest, `tools/validate_runs.py` requires a generated-file comparison of a run whose triggers name `configure_file` |
| `reference` | how the lab builds the original: `setup`, `configure_cmd`, `cmake_args` and `build_dir` (all four present; the first three may be `null` or empty), and optionally `build_targets`, `build_cmd`, `trace` | `scaffold.sh`, `prepare_reference.sh`, `tools/judge/verify_run.sh`, `tools/judge/judge_alt_reference.sh`, `tools/judge/run_measures.py` |
| `tests`, `ctest_timeout_s`, `ctest_jobs` | `{"ctest": true}`, or `null` for a project with no suite; the timeout (default 600 s); `ctest -j`, only where the project runs its own suite in parallel | `verify_run.sh`, `prepare_reference.sh`, `run_measures.py` |
| `runtime` | `null`, or how to compare program output: `mode` (`all-executables` or `cases`), `cases`, `timeout`, `ref_bin`, `bazel_target_name` | `verify_run.sh` |
| `smoke` | `command`: a command the judge runs in the migrated workspace when a migration matches none of the reference's tests | `verify_run.sh`, `tools/judge/resolve_checks.py` |
| `path_map` | `null`, or the lab's own path identity for the target (`include_map`, `source_map`, `target_map`, `dep_map`), written from the reference alone before either arm runs | `tools/judge/spec_path_map.py`, which refuses any other key |
| `config_headers` | pairs of `cmake` and `bazel` paths of generated configuration headers, or `[]` for a project with none; where the key is absent, the check that reads them says it could not run | `resolve_checks.py` |

RUNBOOK.md says how to decide a `path_map`: start from `null`, as lensfun's is, and add an entry
only for a reason found in the reference. [JUDGE.md](JUDGE.md) says what each measure is for.

Each target builds in its own container image: the lab's base image plus what the project needs.
`tools/env/build_target_image.sh` writes the `Containerfile`, the image's package list and
`image.json` (tag, image id, base image id) into `studies/<study>/envs/<name>/`. The tag is
`localhost/a2b-env-<name>:` followed by the first twelve hex digits of the Containerfile's SHA-256.
[templates/Containerfile.example](templates/Containerfile.example) is the file that tool wrote for
lensfun, which is why the example spec can name its tag. Do not write a Containerfile by hand. The
image is local to the machine. The files in that directory and `conditions/base-images.tsv` are the
image's record ([tools/env/README.md](tools/env/README.md)).

## 4. Freeze the conditions

A frozen condition is the same for every run of the study, so that a difference between two runs
is not a difference between two setups. Set each before the first run, and write its value in the
pre-registration and in `SKILL_VERSIONS.md` ([template](templates/SKILL_VERSIONS.template.md)).

| condition | where it is set | what holds it |
|---|---|---|
| skill commit | `tools/install_skill.sh <commit>` | each run records `skill_sha`; `tools/preflight.sh` fails if the installed copy no longer matches its own stamp. Nothing compares the installed copy with the commit your study froze |
| the judge's differ | `tools/judge/install_judge.sh <commit>`; `A2B_JUDGE_SHA` in `lab.local.conf` when the differ's commit is not each run's own skill commit (`tools/lab_setting.sh judge-sha`) | each judge summary records the commit it used |
| the lab's own tools | the commit this checkout is at | each run's `run/target.json` and each wave's `wave.json` record it as `tools_commit` (`-dirty` if the checkout had changes). No tool refuses a change, so do not pull during a study |
| client version | `A2B_HARNESS_VERSION` (`tools/lab_setting.sh harness-version`) | `preflight.sh` refuses to launch with another version |
| model | `A2B_MODEL` in `lab.local.conf` (`tools/lab_setting.sh model`) | each run records it; `tools/runner/collect_run.sh` compares every model named in the transcript with it; `tools/runner/check_runner.sh --auth` shows the runner's login can use it |
| prompt | [templates/prompt.txt](templates/prompt.txt); the no-skill prompt is that file minus its first two lines | `new_run.sh` derives each launcher's prompt from it and prints the difference if there is one |
| caps | `common.caps` in the spec; the slice's caps from `A2B_SLICE_*` (`tools/lab_setting.sh slice-caps`, `tools/caps/install_slice.sh`) | `run/resources.json` records the limits each run had |
| agent environment | `--claude-env` in the spec's `new_run_flags` | recorded in `run/target.json`; `new_run.sh` always adds the switch that keeps account connectors out |
| Bazel version | `USE_BAZEL_VERSION` in the spec's `--claude-env`; the seeded release (`A2B_BAZEL_VERSION` and `A2B_BAZEL_SHA256`, `tools/lab_setting.sh bazel-seed`) where the spec names none | `preflight.sh` checks the seeded binary's hash; `new_run.sh` puts the release in the agent's environment and says so when it is the seeded one. Each run records its release and where the release came from (`bazel_release` in `run/target.json`, and the manifest). Every lab command for that run, the judge's build included, uses that release (`tools/runner/as_runner.sh`) |
| dependency snapshot | the runner's Bazel Central Registry snapshot; `conditions/frozen_snapshots.txt` to keep one past 30 days ([format](tools/cooldown/frozen_snapshots.example.txt)) | each run records `bcr_snapshot`; `preflight.sh` refuses a snapshot younger than 7 days, or older than 30 unless it is listed as frozen |
| image per target | the spec's `image` | `scaffold.sh` (section 3) |

Every agent is told which Bazel release to use. A spec names it (`USE_BAZEL_VERSION` in
`--claude-env`, as the example has); where a spec names none, `new_run.sh` gives the agent the
seeded release and says so. No agent gets Bazelisk's choice of the newest release unless its
study asks for that, because the newest release changes between two arms launched days apart. A
study that does want the newest release can name
`latest`, which Bazelisk resolves each time it runs, the judge's builds included. No run has been
made that way. The first lab's second study ran Bazel 9.2.0 only because that was the newest
release. By the first lab's third study, Bazelisk resolved "latest" to 9.3.0, and the lab kept the
condition by adding `USE_BAZEL_VERSION=9.2.0` to every run's environment. The third study also kept
the second study's registry snapshot, by then 38 days old, so that a newer module version could not
be mistaken for an effect of the skill. Otherwise refresh the snapshot only between targets
(`tools/runner/sync_runner_tools.sh --snapshot-only`), never between the two arms of a pair. After
each run, `tools/runner/collect_run.sh` compares the run with what the spec froze
(`tools/runner/frozen_conditions.py`). It checks every variable of the spec's `--claude-env` and
the spec's caps, that a snapshot was recorded and a container committed, that the client version is
the declared version, and that no account connector appears in the transcript. A mismatch fails
the collection.

## 5. Pre-register

Write the design in `studies/<study>/PREREGISTRATION.md` before the first run, from
[templates/PREREGISTRATION.template.md](templates/PREREGISTRATION.template.md): the question and
what is not asked; the frozen conditions; the targets and why each is there; how many runs, and
what ends or voids one; each measure and its unit; each hypothesis with the result that supports it
and the result that refutes it; what the study cannot show. Have it reviewed by someone, or some
agent, who is asked to break it. The operator approves it, and the approval is quoted at the top
with its date. Commit it before any run is scaffolded. No tool checks that the file is frozen: the
commit is the evidence.

A trial of the procedure (one pair, nothing to be concluded) needs a shorter pre-registration, from
[templates/PREREGISTRATION.trial.template.md](templates/PREREGISTRATION.trial.template.md), which is
a page long. The trial's pre-registration still names what is frozen, what ends a run, and the
operator's approval. For a trial, the approval can be the operator's instruction to run it, quoted.
No review is needed where no conclusion will be drawn.

After the freeze, nothing in the frozen sections is edited, with three exceptions. The exceptions
are part of the procedure and do not change the design: the state column of the template's checklist
of what is ready, a target's `path_map` (decided once its reference exists, before its first
launch), and notes keys beginning with `_` in the spec. Any other change is an amendment appended at
the end. An amendment is dated, names the sections it touches and the runs it affects, and says
whether it was made before or after its effect on the results was known. Changing a frozen condition
voids comparison across the change.

## 6. Run it

For each target: scaffold the first arm, build the reference, author the `path_map`, check the
judge against the reference, launch.

```
tools/wave/scaffold.sh --spec studies/<study>/targets.json --target <id> --arm skill --phase 1 --wave <wave>
tools/judge/prepare_reference.sh runs/NNN-slug
tools/judge/selfcheck_reference.sh runs/NNN-slug
nohup setsid tools/wave/launch_wave.sh --study studies/<study> --id <wave> --phase 1 runs/NNN-slug \
    > runs/NNN-slug/run/launch_wave.log 2>&1 &      # in the background: it returns when the wave ends
```

`scaffold.sh` allocates the run number, clones the target, applies the spec's image, caps,
submodules and agent environment, runs the `prep`, and fills the manifest. The second arm is
scaffolded with `--arm no-skill --paired-with NNN`. `--phase` takes a whole number. A wave is one or
more runs started together, and a generated `run/launch.sh` refuses to start outside one.
`launch_wave.sh` refuses mixed arms, two runs of one project, an unfilled manifest, and a skill
whose state on disk does not match the arm. It starts a progress monitor per run and a host
sampler, which kills every run if available memory stays under 2 GiB for 60 s or free disk falls
below 50 GB. It writes `studies/<study>/waves/<wave>/`, appends a row to `waves.tsv`, and calls
`tools/wave/summarize.py` (section 9). A wave id is never reused.

Run one at a time unless you have measured that your machine carries more. The first lab ran up to
four small projects at once in its first study and one at a time afterwards: a pilot on MySQL
peaked at 59.7 GiB, 92% of its memory cap, and two live runs still share the runner's home
directory ([SECURITY.md](SECURITY.md)). If you run more than one at a time:

- A target's probe records its reference build's peak memory (`memory_nonreclaimable_peak_gib` in
  `probe.json`), and an agent runs its own builds on top of whatever else the agent is doing. As a
  first estimate, two runs fit if twice the sum of the two targets' peaks is under the slice's cap.
  Then measure.
- `common.caps` is one value for the whole spec, and under `width1` each run may use the whole
  slice, so two runs at once share the slice and neither has a cap of its own. The value `default`
  gives each run a cap of its own.
- Keep the width the same for every run of a target, in both arms. A run that had the machine to
  itself and one that shared it are not replicates of each other.
- What one run leaves in the runner's home cannot be told from what another run of the same wave
  left. The tools archive both under whichever run goes to holding first.

The skill is either on the machine or not, so the arms are separated in time. Run
`tools/install_skill.sh --stash` before no-skill runs and `--restore` after them. The tool refuses
both while a run is live. Run a pair's two arms back to back, on the same dependency snapshot, and
move the first to holding before the second launches; the containment check refuses the launch
otherwise. Decide the order of the arms and write it down. The first lab's first study alternated
which arm went first. In its second study the skill arm ran first in every pair, which that study's
pre-registration had not specified, so in that study the arm and the order cannot be separated.

While a run is live, the lab does no verification and no builds. `tools/judge/verify_run.sh`
refuses while any run is unfinished, but nothing stops a reference build or an image validation,
and nothing checks that the machine is quiet before a launch. The first lab launched one run with
an image-validation build still going, and voided the run 128 seconds later instead of asking every
later reader to trust that the load did not matter.

A run is void when a condition of the study did not hold for it: the no-skill agent used this
machine's copy of the skill (`tools/runner/collect_run.sh` reports `CONTAMINATED`), another model
answered, a usage limit or a lapsed login ended it, the host-safety abort fired, the machine or the
launcher went down under it, or the dependency snapshot changed between the arms of its pair. A run
in which the agent gave up, declined, stalled, left a broken build, or was stopped at the ceiling is
a result. Write both lists in the pre-registration. The tools have no status for a void run: set
its manifest's `status: abandoned`, say why, keep its number, and scaffold a new run to replace it.

With one run per arm the unit is the pair, and a void run voids its pair, so replace both runs.
With several runs per arm the unit is the cell, which is a target's runs in one arm. In that case
replace the void run alone, and say in the pre-registration that this is the rule.
`compare_runs.py` groups by target and arm either way. A no-skill run that fetched the skill by
itself (`SELF-ACQUIRED`) is reported as its own outcome and left out of the no-skill cell. Say
beforehand whether the cell is then refilled.

The things below will come up in a study of more than a few days. Decide each beforehand where you
can:

- **The dependency snapshot** is refused once it is 30 days old. If the study will last longer than
  that, list the snapshot in `conditions/frozen_snapshots.txt` before the first run, as a frozen
  condition. Refreshing the snapshot part-way changes what every later run resolves against, and
  is an amendment.
- **The runner's login** can lapse at any time, and nothing says when it will: preflight shows only
  whether it is valid now. Ask the operator to renew it before a long unattended stretch.
- **A reference test that fails only sometimes** changes which tests count, run by run, because the
  reference's tests are run once per reference store. If you see one, have the operator rule that
  it is excluded for every run of the target, by an amendment marked as made after results were
  known.
- **A change to a target's spec after runs are judged** (for example, a `path_map` found wrong)
  means judging those runs again. The change is an amendment, and both sets of numbers are
  reported.
- **Adding a target part-way** is an amendment made knowing the results so far. The added target's
  runs are reported apart from the runs of the pre-registered targets, unless the pre-registration
  allowed for the addition.
- **Disk.** Runs in holding are kept until the tally (`HOLD-UNTIL-TALLY`), and each run in a
  container leaves an image under `/srv/a2b`. If free disk reaches the floor mid-study, the first
  things that can go are reference stores that no run still claims
  (`tools/judge/prune_ref_stores.sh`). Lowering the floor is the operator's decision.
- **Cost.** A run's cost is known only after the run is collected (`run/metrics.json`), and
  `tools/metrics.py` prices only the models in its table. Budget from a pilot on your largest
  target, not from the first lab's figures, and keep a running total in the study's records.

## 7. Judge and write up

How to judge one run is in RUNBOOK.md section 7 and [JUDGE.md](JUDGE.md). Two things change in a
study. First, judging need not sit between launches. `tools/runner/park_run.sh` captures what only
the live workspace can give and moves the run to holding unjudged, and
`tools/runner/from_holding.sh` restores the run for `verify_run.sh` later (RUNBOOK.md, "The full
cycle for a parked run"). Second, holding must keep every run until the analysis is committed. A
file named `HOLD-UNTIL-TALLY` in `studies/<study>/` makes `tools/runner/prune_holding.sh` keep the
runs.

The tools do not compute a study's verdicts. `tools/compare_runs.py --by target,arm` and `--pairs`
tabulate complete runs whose isolation verdict matches their arm. You write the script that tallies
the runs against your decision rules. Commit the script before you run it, and run it once, when
the pre-registration says. `tools/validate_runs.py` runs any `studies/*/check_*.py` and reports one
that exits non-zero. A script that re-derives a results document's numbers belongs there.

What the runs establish goes in `FINDINGS.md` ([template](templates/FINDINGS.template.md)), each
entry naming the runs or the verification-log entry it rests on. `validate_runs.py` checks that
form, and that every finding cited by a run or by a proposal to change the skill exists. Every
correction to a record goes in `ERRATA.md` ([template](templates/ERRATA.template.md)) and is marked
where the wrong statement stood. No tool reads the errata. The first lab started its errata file
late: by then 76 of its 463 commits said they corrected, retracted or reversed something, and seven
corrections were marked in the documents themselves. A study's `RESULTS.md` lists deviations from
the pre-registration first. [REPORT-WRITING.md](REPORT-WRITING.md) is for a report meant for
readers outside the lab.

When your lab adopts a rule part-way, record the run from which the rule holds in
`conditions/history.json` ([example](templates/history.example.json); `tools/runlib.py`, function
`history`). The tools apply every rule to every run unless that file gives a starting point. Its
keys are these: `scaffold_required_from`, the run number from which `collect_run.sh` fails a run
not made from a spec; `frozen_checks_from`, the first run held to its spec's frozen conditions;
`connector_check_from`, the run before which runs may show account connectors in their transcripts;
`claims_lint_scope`, the files `tools/lint_claims.py` checks when given none; `index_notes`,
two passages that say how the early runs' conditions differed, which `tools/build_index.py` places
in the run index it writes; `wave_machine`, the machine and caps of waves made before
`tools/wave/launch_wave.sh` recorded them in each wave; and `wave_field_aliases`, the earlier names
under which a lab's early waves recorded a field.

## 8. What the first lab learned about study design

1. **One run per arm per project gives a pattern across projects, not a test.** The second study
   had fourteen pairs, rules written as proportions of pairs, no significance tests, and a floor of
   ten pairs below which nothing would be decided. Write rules that every outcome maps onto, and
   count the runs each rule applies to. A review of that study's original rules found four of six
   hypotheses undecidable as written. One of them, rewritten after the review, could be decided on only one
   of the study's eight largest projects, and was refuted on that one run.
2. **Measure run-to-run variation before reading a difference between arms; it depends on the
   project.** MySQL has two complete runs per arm, at one commit and in one image. The two no-skill
   runs compiled 9.4% and 98.8% of the reference's sources, took 22 and 313 minutes, and cost
   $14.56 and $73.42. The arms differed by less. (The first pair did not record its dependency
   snapshot, as lesson 8 describes, so some of this spread may come from the snapshot and not from
   the run.) On the CMake project itself, also run twice per arm, the four runs' source coverage
   differed by three files of 1,158.
3. **Parity error counts cannot be compared across arms, or trusted across runs.** The CMake
   project's two no-skill runs counted 600 and 105 errors, and almost all of the difference was one
   include directory left off 539 compile actions. The arms' path maps also come from different
   places: the agent's own declaration, and the spec's `path_map`. The lab wrote the spec's map
   from the reference before the runs, and the judge applies it when it judges the no-skill arm.
   On that project the difference between the arms' maps was worth about 960 errors, more than the
   gap between the arms (58 against 600). Compare source coverage and the set of behavioral causes
   instead. `tools/judge/cross_map_check.py` sizes the effect of the maps for a pair.
4. **A pass-or-fail gate in front of the other measures discards the near misses.** Three skill-arm
   runs failed `bazel build //...` with 280 of 283, 261 of 269 and 581 of 585 targets building
   (gdal, xbmc, MySQL), and were coded like a run that built nothing. The main hypothesis came out
   supported or inconclusive, depending on how the lab counted two of those runs and a run in which
   the agent declined to migrate. The operator ruled which reading was primary before either was
   computed, and both were reported.
5. **Decide what "a test" is on each target before the runs, because a migration can regroup
   tests.** The original build's grouping of tests need not correspond to the migrated build's. A
   project may register every test case with CMake as its own test, or one test for a whole suite,
   or one for a binary that merges many suites. The migration's Bazel test targets are grouped as
   the agent chose. The first lab counted tests by the original build's groups and matched them to
   Bazel targets by name. On projects whose groups were single cases, a run that had ported most
   of the test cases into a few Bazel targets read as having ported almost none. Count in a unit
   that survives regrouping, such as the test case, and look at the count on every target before
   the runs.
6. **A criterion written after its result is known is not a criterion; say when that happened, and
   report both ways.** The first study amended its memory rule during a wave, after a run filled
   its 24 GiB cap with 13 GiB of file cache and no memory pressure. The study labelled the
   amendment post hoc and reported every wave under both rules, as `tools/wave/summarize.py` still
   does. In the second study a rule adopted after the analysis moved the main tally from 9 pairs in
   the skill's favor to 7, and both tallies were published.
7. **Take what needs the live workspace before a run goes to holding, and do not make judging the
   gate.** The second study's pilot pair (lesson 10) lost one measure on both of its runs, because
   the runs were moved to holding before the measure was taken. Making judging a condition of
   holding then put a full analysis between every two launches, when all that the next launch
   needed was the capture. That is why `tools/runner/park_run.sh` exists.
8. **A frozen condition holds only where a tool refuses without it, and one that was not recorded
   cannot be checked later.** The second study made a monitor and a host sampler on every run a
   frozen condition. Eight runs were launched without either, and no record said so until a review
   found it. The launcher now refuses such a launch. The pilot's runs did not record their
   dependency snapshot, so they could never be fully compared with later runs on the same project.
9. **Decide beforehand what ends a run that will not end, and do not budget a changed skill from
   earlier runs.** With only a 24-hour limit in force, one run of the third study sat idle for 74
   minutes in a loop waiting on a process name that its own command line matched. The stall rule
   was added by amendment during that run. That study's first ten runs took 576 minutes and $190
   at list prices, against 180 minutes and $76 for the runs they were compared with, which were
   each project's most recent earlier run with the skill.
10. **Pilot one pair on one of the largest projects, and keep it out of the evidence.** The MySQL
    pilot changed five things in the second study's design. One of them: in the pilot, both arms
    had switched off parts of the project's default configuration, so the study measured whether
    the configuration was kept.

## 9. What in the tools is still particular to the first lab's studies

Most of the first lab's conditions are now settings or come from a study's own spec. What is left:

**Names the tools still read, and never write.** The first lab's stored runs name a few files,
keys and one option after that lab's own studies. The tools write plain names, and your records
will carry only those. The tools still read the earlier names, so that the first lab's records stay
readable. The earlier names are in one place for each language: for Python, `FIRST_LAB_NAMES` in
`tools/runlib.py`; for shell, the functions at the end of `tools/lab_env.sh`.
`tools/tests/test_legacy_names.sh` tests that the tools read them and never write them.

The rule in `run_measures.py` for when a run's tests are "checkable" comes from the first lab's
second study: at least half the reference's passing tests matched, and at least ten passing.

`tools/wave/summarize.py` calls a wave "exploded" or "notably bottlenecked" by thresholds that began
as the first study's and are now the tool's defaults. A study that wants other thresholds puts them
in `studies/<study>/wave-criteria.json` before its first wave (the tool's header lists the keys),
and each summary records the thresholds it used. The tool measures against each wave's own sizes:
`launch_wave.sh` records the machine and the caps in the wave's `wave.json`.

A single run's caps default to the first lab's, 24G of memory and 16
cores, lowered to your machine's caps where those are smaller (SETUP.md). A spec with
`"caps": "width1"`, as the example has, gives each run the whole of your machine's caps instead.
The prompt every run starts from, [templates/prompt.txt](templates/prompt.txt), is the first lab's
first prompt, byte for byte.

Smaller traces of the first lab remain. `tools/judge/draft_results.py` heads a results file with
the study directory's name up to its first hyphen (the first lab named its directories like
`S02-large`), and names no study for a run made without a spec. The rule table in
`tools/judge/causes.py` was fitted to the first lab's projects, so expect values it does not name,
and decide in the pre-registration who classifies them (JUDGE.md). The same holds for
`tools/judge/causes_consensus.py`, which holds the classes that the first lab's reviewers gave by
majority to the values no rule named.

## 10. What the tools do not yet do

The tools have carried one lab through three studies, and in trials they have carried a newcomer's
agent from a bare machine to one judged pair. This section lists the limitations we know of, as
the tools stood when they were first published. If you fix one of these, or find that you need one,
say so in an issue on the repository. The order below is a guess at what matters most, and what
operators report will change it.

### Planned, most important first

1. **A run whose build fails in part has no completeness figure unless you ask for one.** Such a
   run is judged on the part that builds only when you run
   `tools/judge/verify_run.sh --steps partial` (RUNBOOK.md, "A build that fails in part"). The
   first lab met this on three runs and had to report its main result two ways. Wanted: the judge
   does this by itself and says so in the record.
2. **A reference's tests are run once.** A test that fails only sometimes changes which tests
   count, run by run. Wanted: several runs of the reference's tests, a key in the spec to exclude
   a test, and a warning when two builds of one reference disagree.
3. **The dependency snapshot is recorded when a run is scaffolded, not when it is launched**, and
   no tool compares the snapshot between the two arms of a pair, though a change of snapshot
   between the arms voids the pair.
4. **Correcting a spec after runs are judged** has no recipe for a no-skill run, and a run does not
   record which version of its spec it was judged by.
5. **A launcher or a machine that dies under a run in a container** leaves undone what only the
   launcher does: the run's image, its exit code, the wave's row. There is no recovery script.
6. **Nothing foresees a login that is about to lapse.** `tools/preflight.sh` says only whether the
   login is valid or expired now.
7. **Disk.** Every disk check looks at the filesystem of the owner's home, while images are under
   `/srv/a2b` and workspaces under `/home/runner`. No tool prunes the images that runs leave.
8. Smaller things:
   - Only `verify_run.sh` refuses while a run is live. Reference builds, image validation and
     probes do not, and all of them load the machine a live run is being measured on.
   - Nothing compares the installed skill with the commit a study froze.
   - No tool reads `ERRATA.md` or the target registry.
   - There is no tally of a study's hypotheses, and no check that a pre-registration is frozen.
   - The judge's self-check and image validation keep little to look at after a failure.
   - There is no status for a void run. Use `abandoned`, with the reason.
   - `tools/wave/scaffold.sh` only prints a note when a target's image was never validated.
   - `tools/judge/results_header.py --write` rewrites a results file's header and drops the
     comment lines a person added to it.
   - A results file's `diff_rounds` counts the commands that name the skill's `diff.py`. That count
     is not the number of comparison rounds that an agent reports for itself, and can be several
     times that number.

### Under consideration

Nobody has asked for these, and each adds something to maintain. Say so if you want one.

- **Caps per target.** Caps are one value per spec, so a study with one large target that should
  run alone and small ones that could share the machine cannot say so.
- **A wall-clock stop.** `tools/monitor/stop_run.sh` ends a run by hand. No tool watches a ceiling
  by itself. Only a spec's stall rule, which acts on idleness or lack of progress, stops a run
  unasked, and the rule's thresholds have not been calibrated on large targets.
- **A run's cost while it is live.** A cost exists only after a run is collected, there is none
  for the outer agent's own usage, and `tools/metrics.py` prices four models (a model it does not
  know is reported as unknown, not as zero).
- **A looser test matcher.** The judge pairs a Bazel test with a reference test by name, and a
  migration that names every test `<name>_test` comes back wholly unmatched until someone writes
  a map by hand, with the evidence for each entry (RUNBOOK.md, "When reference tests come back
  unmatched"). That is deliberate: a map makes someone show the two are the same test, and a
  looser match could pair two that are not.

### Untried

- **A Console account for the runner**, billed by API usage. `tools/runner/check_runner.sh --auth`
  reads the record a subscription login leaves. What a Console login leaves there is not known
  (SETUP.md). Trying a Console login, and making the check read both records, is a contained first
  contribution.
