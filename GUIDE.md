# A guide to the lab's vocabulary

[README.md](README.md) says what the lab is and where to start. This file defines the words that the
tools and the other documents use without explaining them. The entries are in the order you are
likely to need them. The file assumes you know Bazel, CMake and C++ builds.

## People and agents

- **Operator.** The person who runs the lab on a machine and answers for what the lab does. The
  operator sets a study's design, makes the rulings the tools cannot make, and is the only one who
  pushes or publishes.
- **Outer agent.** The AI agent that runs the lab for the operator: it chooses targets, builds
  references, launches inner agents, measures their work and writes the records. It never helps an
  inner agent.
- **Inner agent.** The AI agent that does a migration. It runs unattended, with one fixed prompt, in
  an isolated environment, and it cannot see the lab.
- **Skill.** A packaged set of instructions and scripts that an AI coding agent loads for a task.
  `any2bazel` is one.

## The design

- **Arm.** One of the two conditions: the **skill arm** has `any2bazel` installed, and the
  **no-skill arm** does not. The two arms' prompts are identical except that the skill arm's prompt
  has one extra line, which invokes the skill. Deleting that line is not enough on its own to keep
  the skill out of the no-skill arm, because the skill can load itself when a task matches its
  description. So in the no-skill arm the skill is also **removed from disk**
  ([BASELINE.md](BASELINE.md)).
- **Target.** A project being migrated, at a pinned commit.
- **Tier.** A target's size, by translation units (TUs) compiled: S < 150, M 150–799, L 800–2,999,
  XL 3,000–9,999, XXL 10,000 and up. The first lab, the lab these tools were written in, ran nothing
  at XXL.
- **Run.** One inner agent migrating one target once. It is numbered (`runs/076-cmake-noskill`) and
  never renumbered.
- **Pair.** The two arms' runs on the same target at the same commit, back to back, in the same
  environment. The pair is the unit of comparison.
- **Study.** A set of runs made to answer a question fixed beforehand ([STUDIES.md](STUDIES.md)).
- **Pre-registration, amendment.** A **pre-registration** is a study's design, hypotheses and
  measures, written down and frozen before the study runs. A later change is a dated **amendment**
  appended at the end. The frozen text is never edited.
- **Judged in part.** A run coded `none` (see "Migration kind") because some of its Bazel targets
  fail to build can still be judged on the Bazel targets that do build
  (`verify_run.sh --steps partial`). The run's `verify.json` then has a `partial` entry that names
  what was left out. "Judged in part" is not the migration kind "partial". It is also not
  `behavior_equivalent: partial`, which means that some reference tests have no Bazel counterpart.
- **Record build.** The migration built again from its stored git bundle, on a fresh clone, in the
  run's base image, which is the image the inner agent was given (`build_from_record.sh`;
  `rebuild_from_record` in a results file). It shows that the record is enough to reproduce the
  build. The judge's build of the live tree does not show that.
- **Replicate.** One of several runs of the same arm on the same target at the same commit.
- **Protocol test, trial.** A pair that is run to see that the procedure works. Nothing about the
  skill is concluded from it.
- **Containment.** The measures that keep an inner agent from seeing anything about the experiment,
  which includes the lab's files, other runs, the skill's source and a finished build.
  `tools/check_containment.sh` tests containment before every launch, from the agent's own position.
- **Isolation verdict.** Whether a run had the skill it was meant to have and no other.
  `tools/runner/collect_run.sh` reads the transcript and reports `LOADED`, `CLEAN`, or one of the
  verdicts that need a decision ([BASELINE.md](BASELINE.md) section 3).
- **Slice.** The systemd unit, `a2b.slice`, that holds every run's processes. The caps that apply to
  all runs together are set on it.
- **Owner.** In the tools' messages, the operator's account on the lab machine, as distinct from the
  runner's account. "As the owner" means as yourself, not through `as_runner.sh`.
- **Client, harness.** The program the inner agent runs in: Claude Code, at the version that
  `A2B_HARNESS_VERSION` declares. The tools say "harness" where the documents say "client".
- **Scope trigger.** A construct in the project that the skill's own text about its scope addresses
  (a generated header, a custom command, a required external package). The outer agent counts a
  target's scope triggers before the target's runs, so that what an inner agent did about them can
  be compared with what the skill says.
- **Path map, path identity.** The two builds put the same file at different paths (a generated
  header under `build/` and under `bazel-out/`). The judge needs to know which paths are the same
  file, and that knowledge is **path identity**. A target's `path_map` is the part of path identity
  that the lab writes in the spec, before the runs. It is usually `null`.
- **Converged.** The differ reports no error between the two builds' commands, under the config in
  use. When an agent says "converged", it means under the agent's own config. When the judge says
  "converged", it means under the judge's config.
- **Suppressions, own config.** A skill-arm agent writes a config for the differ. The config may
  tell the differ to ignore some differences, and those instructions are **suppressions**. The judge
  counts errors under the agent's config ("own"). It also counts them with the define and link-flag
  suppressions removed from that config ("no suppressions"). Neither count is comparable across
  arms ([JUDGE.md](JUDGE.md)).
- **Variant.** One of the configs a run is judged under: `own`, `nosuppress`, `comparable`,
  `path-identity`. Each has its own cause table in the run's `judge/` directory.
- **`needs_review`.** What the judge writes for `behavior_equivalent` when it cannot decide
  mechanically, usually because a reference test has no counterpart. The outer agent reviews it and
  records the result.
- **Seed.** The Bazel release that the lab copies into each run's cache before launch. The agent
  gets that release unless the target spec names another. **Cold cache** means that each run starts
  with nothing else in its cache.
- **Park.** To park a finished run is to move it to holding without judging it, so that the next run
  can launch. What only the live workspace can give is captured before the move. The run is restored
  and judged later.
- **Void.** A run for which a condition of its study did not hold. A void run is not a result. It is
  abandoned and replaced ([STUDIES.md](STUDIES.md) section 6).
- **`width1`.** A value of a spec's `common.caps`, under which each run may use the whole slice. It
  is the right value for runs launched one at a time. The value `default` gives each run a cap of
  its own.
- **Target spec.** A study's `targets.json`. For each target, it says where the project comes from,
  how the lab builds the original, which image the target's runs use, and what the judge compares
  ([STUDIES.md](STUDIES.md) section 3). `tools/wave/scaffold.sh` makes runs from the spec, which the
  documents call "to scaffold a run".
- **Manifest.** A run's `MANIFEST.md`, which says what was run, on what, under which conditions, and
  the run's status. It is written when the run is made, before the run's launch.
- **Probe.** A trial configure and build of a candidate target in a container, to learn its packages,
  size and tests before it is put in a spec (`tools/probe/probe_cmake.sh`).
- **Phase.** A whole number that you choose, to mark a stage of a study. The tools record it with
  each run and wave, and nothing reads it. Use 1 until you have a reason for a second phase.
- **Wave.** One or more runs launched together under a monitor and a host sampler
  (`tools/wave/launch_wave.sh`), so that what the machine was doing while they ran is on record.
- **Frozen condition.** Anything that must be the same for every run of a study: the skill's
  commit, the agent's client version and model, the prompt, the resource caps, the dependency
  snapshot. Before a launch, the tools check the conditions they are able to check: the client's
  version, the installed skill, the snapshot's age.

## The measurements

- **Reference store.** The directory where a reference build is kept. It belongs to the runner, it
  is outside every run's own space, and an inner agent cannot find or list it.
- **Reference build.** The original CMake build of the target, built by the lab and not by the
  agent. It is the ground truth everything is compared with.
- **Parity, the differ, the judge.** **Parity** means the two builds' compile and link commands
  agree, translation unit by translation unit. The skill checks a migration for parity by extracting
  both builds' commands and diffing them. The lab runs the same **differ**, independently and under
  its own configuration, as part of its **judge**, which also rebuilds the migration, runs the
  tests, and byte-compares generated files ([JUDGE.md](JUDGE.md)).
- **Parity error.** One error-severity record from any2bazel's differ (`scripts/diff.py`). It
  reports something the reference build has that the migration lacks. That is either a source file
  or build target that the reference builds and the migration does not, or, for one paired compile
  or link action, a define, compile flag, link flag or include root that is on the reference's side
  only. A record can carry several values: one unit missing three flags is one `flags_diff` error
  listing three. Reordering alone is never an error, because the differ compares sets, and compares
  include roots for presence, not search order. What the migration *adds* is at most a warning, and
  is not counted. The lab's cause tables are made from error records only, so a Bazel-only value
  appears in a cause table only when it is in the same record as something missing.
- **Error count.** How many parity errors the differ reports. It is **not** a quality score, and
  the lab never compares it across arms, because one decision can raise hundreds of errors.
- **Cause, and its class.** The lab groups errors by the decision behind them, called a **cause**,
  and classes each cause by what it does to the program that is built. The rules are the table in
  `tools/judge/causes.py`.
  - **behavioral**: the cause changes the compiled program's semantics, meaning what the program
    does or can do. Examples are an optimization level, a feature define and an ABI flag. The line
    is drawn at the program's behavior. It is not drawn at what a test happens to observe, so a
    behavioral cause can exist with every test passing. Nor is it drawn at the emitted code: a
    change that alters the compiled code but not the program's behavior is structural.
  - **structural**: the commands differ, but the program built is the same program, arranged or
    spelled differently.
  - **benign**: no effect on the built program at all.

  | class | clear cases | near the line, and which side they fell on |
  |---|---|---|
  | behavioral | a source not compiled at all, or a target not built (`tu-absent`, `target-absent`); a feature define dropped (in one bitcoin migration, `ENABLE_EMBEDDED_ASMAP` on 27 units); `-fopenmp` dropped | `-O3` becoming `-O2`: a correct program computes the same results, but an optimization level is behavioral by rule; `_FORTIFY_SOURCE` at a *different level* on the two sides (the compiler emits different checks) |
  | structural | an include root spelled differently while the same headers are found; a library linked static rather than shared; a library taken header-only rather than compiled (`<lib>_HEADER_ONLY`); the same sources grouped into different targets | in QGIS, `SIP_VERSION` absent, which turns `final` into `override` on 86 declarations: compiled code differs, behavior does not; `-rdynamic` missing: the symbol table differs, and behavior changes only if a plugin needs the executable's symbols |
  | benign | warning flags such as `-Wall` (diagnostics only); `-DNDEBUG` repeated on a link line; the compiler driver's path | `_FORTIFY_SOURCE` present on *one side only*, from Bazel's toolchain default: a toolchain hardening default is benign by rule, although it does add checks to the binary |

  Separately, every cause carries an **avoidability**: *choice* (the migration decided it),
  *inherited* (the toolchain imposed it) or *mixed*. Avoidability does not decide the class, with
  one exception: a difference that only *adds* something on the Bazel side, and that the migration
  could not have avoided, is structural rather than behavioral.
- **Source coverage.** The share of the reference's compiled source files that the migration also
  compiles. It is the lab's main measure of how much of a project was migrated.
- **Migration kind.** A run's migration is **additive** (Bazel was added, and the CMake build still
  works on the migrated tree), **replacement** (CMake files were removed, and the CMake build no
  longer works), **partial** (the CMake build no longer works on the migrated tree although no CMake
  file was removed), or **none** (no working Bazel build could be reconstructed from what the agent
  left). A run coded `none` also records how many of its declared Bazel targets built, so that a
  build one target short of passing can be told apart from one that builds nothing.
- **`configuration_kept`.** Whether the agent compared its migration against the project's default
  configuration, or against one it chose itself. It is in a run's `judge/measures.json`, and it can
  be measured only while the run's workspace is live.
- **Notional cost.** What a run's tokens would cost at list API prices, whatever the run was
  actually billed as.

## The records

- **Records root.** The directory that holds your experiments' records: `runs/`, `verification/`,
  the run index, each study's files. It is yours, usually a git repository, and it holds a link
  named `tools` to this repository's tools, so it is where you work ([SETUP.md](SETUP.md), step 4).
- **`[ran V0123]`.** A citation of an entry in the append-only verification log in `verification/`.
  An entry is the literal command and its full output, recorded by `tools/vlog.sh`. A statement that
  something was verified carries one of these citations, or names the file the fact was read from,
  or is marked "accepted on reading".
- **Finding.** Something the runs established, written in `FINDINGS.md` in the records root with a
  status label and the run or verification entry it rests on. **Errata** (`ERRATA.md`) index every
  correction made to a record.
- **Holding.** The place on the lab machine where a finished run's working tree is moved, out of the
  inner agents' reach. It is machine-local, and not part of the records.

## The machine

- **Runner.** The unprivileged user the inner agents run as, so that they cannot reach the
  operator's credentials, the lab, or each other's work ([SECURITY.md](SECURITY.md)).
- **Build environment.** The per-target container image a run builds in, made from the lab's **base
  image** plus what the target needs.
- **Cooldown.** The lab's supply-chain policy: builds use only dependency versions published at
  least seven days earlier. It applies to npm, and to the Bazel Central Registry (the **BCR**)
  through a dated snapshot. A dependency failure is always checked against the cooldown before it is
  blamed on an agent.
- **Caps.** Limits on memory, CPU and processes. There is one set on each run, and one on all runs
  together.

## What is in this repository, and what is not

- **In it:** the lab's tools, the procedures, and templates for an operator's own records.
- **Not in it:** any run records. Paths under `runs/`, `verification/` and `studies/`, and
  `[ran V####]` citations, refer to a records root: yours, when you follow a procedure, or the first
  lab's, when a document tells what happened there.
- **In neither this repository nor a records root:** the upstream projects themselves (a run's
  bundle needs the upstream commit to unpack), and the build trees.
