# How the lab judges a migration, and why it is built this way

This file is for a contributor who needs to trust, change, or extend the judge
tools. The *procedure* is in RUNBOOK.md, section 7. *Each tool, and what it was
validated on,* is in `tools/judge/README.md`. The *decisions* are in
BASELINE.md, sections 5 and 6, and in the cause table in
`tools/judge/causes.py`. This file is the reasoning that connects them.

## The problem the judge solves

An inner agent ends every run with a confident summary. The lab can't use that
summary as the measurement:

- **Summaries are unreliable in both directions.** One early run's summary was
  accurate and contained a stale claim in the same paragraph. Another run's
  summary said that its generated `config.h` was byte-identical to CMake's.
  Against the reference configuration, it isn't.
- **The skill's own check is part of the treatment.** any2bazel ships a parity
  differ, and a skill-arm agent runs it under a config that the agent itself
  wrote, suppressions included. "0 errors" means "0 errors after the agent
  decided what to ignore".
- **The no-skill arm has no check at all.** It produces no diff to compare.

So the lab measures every run itself, **with the same procedure for both arms**,
against a reference that the lab built. That is the judge. Anything that
differs by arm is either a treatment effect or a measurement bug, and a
measurement bug must be ruled out.

## What it measures, and why each measure exists

| question | why this question | tool |
|---|---|---|
| Did the agent keep, replace, or break the original build? | The skill can change *what done means*: in the first lab's first pair, on pono, one arm reached parity alongside CMake and the other replaced CMake. | `verify_run.sh` records which tracked CMake files were deleted, and builds the reference CMake configuration on a copy of the migrated tree |
| Does it behave the same? | Parity of compile commands says nothing about behavior: a shared library missing a link dependency still "matches". | tests (reference ctest vs `bazel test`), `compare_runtime.sh` |
| Does it compile and link the same? | This is the finest-grained comparison available. Within one arm, error counts are weights on the causes behind them. Across arms, only source coverage and the set of behavioral causes are compared. | `judge_parity.sh` (any2bazel's own differ, pinned) |
| Are the generated files the same? | Parity can't see them: a configure-time header can differ while every compile command matches. | `compare_generated.sh` |

`behavior_equivalent` is computed from the tests and the runtime comparison
only. Generated-file divergence is reported beside it, not inside it. Otherwise
one benign difference (a GLib deprecation macro) would decide a behavioral
verdict.

## Design choices, and the reasons for them

**One reference, in one configuration, for both arms** (BASELINE.md,
section 6). Each agent configures its own CMake build, and the agents choose
differently (tests on or off, build dir inside the repo or out). Judging each
run against its own agent's choice would make the numbers incomparable. The lab
builds the reference once for each target and configuration that the study's
`targets.json` gives, and judges every run of that target against it.

**The reference is built once and tamper-checked.** It lives at an unguessable
path under a directory the runner can't list. The runner could still write to
it. So each time the reference is reused, the judge compares the tree's paths
and sizes with those recorded, and refuses on a difference. This check has
limits. It does not see a change that keeps every size. And it takes a
difference confined to files that git ignores in a clean checkout for churn,
and re-records it. If the reference changed between runs, part of the
difference between those runs would come from the measurement, not from the
runs.

**Two parity numbers for the skill arm, one for the no-skill arm.**
- **Skill arm, "own":** the agent's config as written. This reproduces the
  agent's claim.
- **Skill arm, "no suppressions":** the same config minus its define and
  link-flag ignores. This number is not comparable across arms, because the two
  arms' path maps come from different places: the skill arm's is the agent's
  own, and the no-skill arm's is one authored by fixed rules. On the CMake
  project itself that difference alone was worth about 960 errors, while one
  arm's count moved 5.7× between its two runs there. An error count is a weight
  within one arm. The cross-arm comparison is source coverage and the set of
  behavioral causes, read from the `variant.comparable` cause tables.
- **No-skill arm:** no config exists, so `author_path_identity.py` writes one by
  fixed rules, from inputs that exist before any diff runs. The config has path
  identity only (generated dir, third-party include roots, target renames, and
  the third-party targets it leaves out) and never a define, flag or link
  suppression. Writing the config *after* seeing the diff would let the judge
  tune the result of the arm it is judging. So the rule allows exactly one
  correction pass, which is recorded, and the judge reports the result before
  and after that pass.

**Classification is pre-committed.** Errors are grouped by cause, and each cause
is classed benign, structural, or behavioral by the rule table in
`tools/judge/causes.py`, the same way in both arms. A study's pre-registration
states which version of the table it uses, and who classifies the causes that
no rule names. Classification is judgment. Committing to the rules before the
runs keeps that judgment from bending toward a result.

**Mechanical wherever possible, recorded wherever not.**
- `migration_kind` and `behavior_equivalent` are computed by rules.
- **Where a rule can't decide,** the tool says `needs_review` instead of guessing,
  and the outer agent's decision is written down with its evidence. Two
  examples: the mapping of jansson's 196 suite cases to the 4 Bazel test
  runners that run them (recorded in `judge/test-map.json`), and an inspection
  of `/tmp` across runs (recorded in the wave's `wave.json`).

**A failing build still says how much built.** `bazel build //...` returns
one bit, so a migration one fuzzer short of passing was indistinguishable from
one that builds nothing. The judge runs the build with `--keep_going`, and
reads from Bazel's own per-target events how many of the declared targets
built. It reports that count beside the exit code, which is unchanged.

**Tests are compared at the granularity they were matched.** A Bazel test binary
that aggregates a suite is matched to the cases it registers. The judge learns
which cases those are by asking the binary. Each matched case then passes or
fails by its own line in the output, not by its target's status.

**Everything executes as the runner.** Verifying a run means building and
running the project's code, which is as untrusted as the agent's. Each run also
uses its own cold cache, so a run's verification build can't warm the cache
for the next run.

## Why it is hard to get right

**Path identity is almost the whole difficulty.** A diff can't tell "different
flag" from "same directory, spelled differently", and agents spell directories
in many ways. Each of these produced tens to 176 phantom errors until the judge
handled it:

| agent's choice | seen in |
|---|---|
| CMake build dir named `build-cmake`, mapped to a custom token | a lensfun run |
| reference build in `/tmp/lensfun-cmake` | another lensfun run |
| the same with a trailing slash, `/tmp/jansson-cmake/` | a jansson run |
| CMake reference built inside a Bazel-shaped `bazel-out/k8-opt/bin`, so no mapping at all | one run |
| the workspace's absolute path inside an ignored define | the same run |
| a **relative** build dir inside the workspace (`_cmake_build`), mapped to the Bazel bin token | a run at XL |

`normalize_own_config.py` rewrites only paths that name the agent's own
environment, and records every rewrite in `judge/config.own.json`.

**The judge's own tools can fail silently, so every comparison carries its own
control.**

| failure the control guards against | control |
|---|---|
| a normalization that hides real changes | a planted one-line change in each generated-file pair must show up |
| non-determinism mistaken for a defect | each binary runs twice; a side that differs from itself is *nondeterministic*, not DIFFERENT |
| a runtime comparison that never ran the binaries | a missing binary fails the comparison; if the reference's outputs are all identical, the control is reported *weak* |
| a reference store someone modified | the tamper check: a hash of the tree's paths and sizes, compared at each reuse |
| a verdict that depends on Python's hash order | the hash-seed sweep: the differ, run on the same saved models of both builds' commands under many seeds, must give one error count and one error set |

**Bugs these controls and validations caught, each of which would have produced a
confident wrong answer:**
- **A script that ended itself.** `exec </dev/null` ran inside a script that
  `bash` was reading from stdin, so the shell read no further. The runtime
  result was empty.
- **Wrong normalization order.** The directory was normalized before the
  binary, which gave false DIFFERENT verdicts on usage lines that print
  `argv[0]`.
- **Tests not built.** pono's tests are `EXCLUDE_FROM_ALL`, so the reference ran
  1 of 27 tests until pono's spec named `build_targets: [check]`.
- **Name mismatch.** A lensfun ctest named `Auxiliary` runs `tests/test_auxfun`,
  so matching also uses the ctest command.
- **A symlinked reference.** With paths made relative to the reference's
  unresolved path, the comparison gave 234 errors instead of 173.
- **A verdict drawn at random.** When a source is compiled into several
  libraries, `diff.py` compares only one of those compilations (variants),
  chosen arbitrarily by string hash order. At XL, one run ranged over
  4,715–4,817 errors across seeds. `tools/judge/variant_parity.py` compares
  every variant by best match, and gives one count under every seed.
- **A scope choice mistaken for a defect.** The same run's agent migrated a
  narrower CMake configuration than the lab's reference. Judged against the
  default reference, the run had 4,928 errors. Judged against a reference built
  with the agent's own options, it had 13 errors. The default reference stays
  the measure (BASELINE.md, section 6), and
  `tools/judge/judge_alt_reference.sh` records the other number beside it, so
  the two questions stay separate.

**Trust comes from reproducing known answers.** Before the first lab's first
study, its first four runs were rebuilt from their bundles, and the tools
reproduced every number verified by hand, after the fixes above. One caveat:
the tool that writes the no-skill config was developed *on* the one no-skill
run among them, so its matching that run is a reproduction, not an independent
test.

## Lifecycle

1. **Pin the differ, once per skill SHA.** `install_judge.sh` puts any2bazel's
   scripts in `/srv/a2b/judge/<sha>`, independent of the no-skill stash. That
   copy is frozen for a study.
2. **Build the reference, once per target and configuration.**
   `prepare_reference.sh` (called by `verify_run.sh`) builds the reference into
   the reference store, runs ctest, and records a tree hash.
3. **Per run, after collection, with no wave live.** A verification load during a
   wave would distort the capacity measurements. `verify_run.sh`:
   1. links the reference
   2. builds with Bazel
   3. codes `migration_kind`
   4. runs tests and runtime
   5. codes `behavior_equivalent`
   6. compares generated files
   7. judges parity

   It writes `judge/verify.json`, `judge/measures.json` and a draft header.
4. **The outer agent's step, recorded.** Resolve `needs_review` (test maps, the no-skill
   correction pass), and classify what the table left `unclassified`, as the
   study's pre-registration says.
5. **Write up.** `draft_results.py` fills RESULTS.md from the artifacts plus the
   outer agent's notes; mechanical fields are never retyped.
6. **Freeze the record.** Make the bundle, then run `to_holding.sh`. After that
   the judge tools refuse the run, because a re-judge after holding once
   overwrote a run's record.

## Changing the judge

A change to what the judge measures, mid-study, is an amendment: dated, with its
reason and the runs it affects. Before trusting a change, re-run it where
a known answer exists:
- **A run still in holding:** reconstruct it from its bundle (the recipe is in
  [BACKUP.md](BACKUP.md), "Reconstructing a run from this repo alone").
- **A config-only change:** run a static no-op check. The old code and the new,
  on earlier runs' stored configs, must give identical output.
