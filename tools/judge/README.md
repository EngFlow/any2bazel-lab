# Judge and verification tools

The lab's own measurement of a migration, applied identically to both arms
(BASELINE.md §5–6). Procedure: RUNBOOK.md §7. Everything that reads a runner
workspace or executes project code runs **as runner**, through
`tools/runner/as_runner.sh`. Results land in `runs/NNN/judge/`.

| tool | what it answers | output |
|---|---|---|
| `install_judge.sh <sha>` | pins the any2bazel differ scripts used for judging, independent of the no-skill stash | `/srv/a2b/judge/<sha>/scripts` |
| `prepare_reference.sh runs/NNN …` / `--reuse runs/MMM` | a pristine reference build at the run's commit, in the **reference** configuration, with File API + trace | `judge/reference/{reference.json,CMakeCache.txt,ref.log}` |
| `judge_parity.sh runs/NNN --config own\|path-identity` | action-graph parity. `own`: the agent's config, its no-suppressions variant and the comparable one. `path-identity`: an outer-agent-authored config with no suppressions, and the comparable one | `judge/{model.*,aquery.json,config.*,diff.*}.json`, `summary.json` |
| `compare_generated.sh runs/NNN` | are generated sources and headers, configure-time headers included, the same after normalizing embedded paths? | `judge/generated.{txt,json}` |
| `compare_runtime.sh runs/NNN --ref-bin … --bazel-bin … --cases FILE` | does the Bazel binary behave like the reference one? | `judge/runtime.{tsv,json}` |
| `verify_run.sh runs/NNN [--spec F --target ID]` | the mechanical verification and coding: reference (store), `bazel build`, deleted build files, the reference CMake build on a copy of the migrated tree → `migration_kind`; tests and runtime → `behavior_equivalent`; generated files; judge | `judge/verify.json`, `judge/verify/*.log`, `judge/verify-header.yaml` |
| `run_measures.py runs/NNN [--spec F --target ID]` | `configuration_kept` (the agent's own CMake configuration against the reference's), `tests_migrated_fraction` with whether the tests are checkable, and `end_state`. `verify_run.sh` runs it, and `park_run.sh` for a run parked unjudged. It refuses to replace a `configuration_kept` measured on the live workspace with one taken after the workspace is gone | `judge/measures.json` |
| `sync_measures.py [--check] runs/NNN…` | keeps the summary of those measures inside `verify.json` equal to the file; `verify_run.sh` runs it last, and `tools/validate_runs.py` runs the check | the `measures` field of `verify.json` |
| `author_path_identity.py` | a no-skill run's judge config by a fixed checklist, from the extracted models (`judge_parity.sh --config extract`), a listing of unpaired include roots, and the tracked dirs: path identity only | `judge/judge-config.json` (+ `.before.json`) |
| `normalize_own_config.py` | a skill-arm agent's own config with the paths that name its own environment rewritten to the lab's reference; see below | `judge/config.own.json` (`_judge_path_identity` lists every rewrite) |
| `variant_parity.py`, `variant_diffs.sh runs/NNN` | parity that does not depend on Python's hash seed; see below | `judge/diff.variant.<config>.json` |
| `hashseed_sweep.sh [--seeds N] [--differ variant] runs/NNN…` | is a recorded parity verdict the same under every hash seed? | stdout, or `--out FILE` |
| `causes.py runs/NNN [--variant V] [--judge-dir SUB]` | one diff's errors grouped by the decision behind them, each classed benign, structural or behavioral; see below | `judge/causes.<variant>.json` |
| `resolve_checks.py runs/NNN --variant V` | the `check:` classifications from artifacts (PIE against the reference's executables; ldd; exports grep; std; ISA; tu-absent; config headers) | `judge/checks.V.json` |
| `wrapper_test_map.py runs/NNN [--write]` | a test map when every ctest runs a wrapper script on its binary (yugabyte's `run-test.sh`), from the reference's own `add_test` lines | `judge/test-map.json` |
| `test_case_index.py` | which cases an aggregated Bazel test binary registers, asked of the binary | `judge/test-cases/index.json` |
| `reference_case_index.py runs/NNN` | which cases each passing ctest entry of the reference runs, asked of the reference's own test binaries, so the two sides name cases identically | `judge/reference-cases/index.json` |
| `case_level_tests.py runs/NNN` | the share of the reference's passing test CASES the migration also runs, and whether they pass. The main record counts ctest entries; this counts the cases inside them, which matters when a migration merges many entries into one Bazel test | `judge/tests.cases.json`; `verify.json` is not changed |
| `suite_test_map.py runs/NNN --logs F [--write]` | a draft test map when many ctest entries named `<suite>__<case>` are run by one Bazel test per suite, mapped only where the case counts agree (written for jansson's suites) | `judge/test-map.json` with `--write` |
| `judge_alt_reference.sh runs/NNN --label L -- <cmake args>` | EXPLORATORY: parity against a reference built with a different configuration, for an agent that migrated a narrower configuration than the default reference. The primary record is left as it was | `judge/alt-L/` |
| `bep_targets.py < bep.json` | targets declared, built and failed, from Bazel's own events | the `bazel.targets` field of `verify.json` |
| `source_coverage.py runs/NNN` | the share of the reference's compiled sources the migration compiles | `judge/source-coverage.json` |
| `cross_map_check.py SKILL_RUN NOSKILL_RUN [...]` | how much of two arms' count difference is their judge configs, not their migrations; pairs by run number, the skill arm's first | stdout |
| `draft_results.py runs/NNN` | a run's RESULTS.md from `judge/verify.json`, the metrics, and a notes file of the outer agent's judgments | `RESULTS.md` |

`examples/pono-runtime-cases.txt` is a case file for pono's binary;
`examples/noargs-case.txt` runs a binary with no arguments (graphicsgems).

**Reference store.** `prepare_reference.sh` builds each (upstream, commit,
configuration) once into `/home/runner/t/ref-<HMAC>`, records it owner-side in
`~/.local/share/a2b-refstore/`, and compares the tree's paths and sizes with the record before
every reuse (it refuses a difference; control: one appended byte in a generated header was
refused, and a rebuild restored it; a change that keeps every size is not seen). The runner can't list `/home/runner/t`.

## What the tools were validated on

The records are the first lab's and are not in this repository.

- **`verify_run.sh` and the tools it calls** reproduced what had been verified by hand on four
  early runs, each rebuilt from its bundle: graphicsgems and lensfun with the skill, and a pono
  pair. Error counts and their breakdown, test matches, runtime verdicts and generated-file
  verdicts all agreed. For the pono no-skill run the match is a reproduction, not an independent
  test: `author_path_identity.py` was developed against that run, and its first version gave 234
  errors where the hand result was 173.
- **Negative controls, all as expected:** a define suppression injected into `judge-config.json`
  is refused; `--config own` on a run with no agent config is a clear error; a planted one-line
  change in a generated file reads DIFFERS; a wrapper altering one binary's output gives exactly
  one DIFFERENT, one printing `$RANDOM` gives nondeterministic and not DIFFERENT, a nonexistent
  binary gives HARNESS-FAILED, and two identical cases give a WEAK control.
- **Line counts from `compare_generated.sh` are comparable only with each other.** It counts
  with difflib, which aligns shifted blocks differently from `diff`. Verdicts compare with a
  hand check; counts do not (`compare_generated.py`).

[JUDGE.md](../../JUDGE.md), "Why it is hard to get right", lists the defects these validations
found.

## Path identity for skill-arm own configs

`normalize_own_config.py` rewrites only the paths in an agent's `any2bazel.json` that name its
own environment, so that the judge does not report path-only errors: the agent's reference build
location, absolute (`/tmp/lensfun-cmake`, with or without a trailing slash) or relative inside the
workspace (rule 1c: `_cmake_build/` mapped to the same token as `bazel-out/k8-opt/bin`, including
where `ignore.flags` spells it); and the workspace's absolute path inside any string. No entry is
removed and no suppression added.

It was validated on eight of the first lab's early runs: on three it took own-config errors from
40 to 0 (lensfun), 34 to 0 (jansson) and 176 to 0 (pono), and it left configs that needed no
rewrite unchanged. Rule 1c came
from a MySQL run on which the judge showed 3,479 phantom `includes_diff` errors, one per TU; with
the rule, 54. Before a change to it is trusted, the old and new code are run on stored configs and
must give identical output.

## Hash-seed stability of parity verdicts

At 210b25a, `diff.py`'s `_union_tus` pools library TUs with `dict.setdefault` while iterating a
Python *set* of target names. When one source is compiled into several libraries with different
flags, the variant it compares depends on string hash order, so on `PYTHONHASHSEED`. **On such a
project a single `diff.py` run is not a verdict:** one MySQL run gave 4,715 to 4,817 errors over
seeds 0–9, with 10 distinct error sets.

`hashseed_sweep.sh` re-runs the pinned differ on a run's saved judge models under each seed and
compares counts and error sets with the recorded diff. On the first lab's first study (31 runs, 50
config variants, seeds 0–19) every verdict was stable: those projects have no source compiled
into more than one library with differing flags.

## Variant-aware parity

`variant_parity.py` wraps the pinned `diff.py` without editing it. Every library TU variant is
kept, and each CMake variant is compared with its best-matching Bazel variant (fewest errors,
then warnings, then a stable text order). Nothing is suppressed: a CMake variant with no good
Bazel counterpart still contributes its best pair's discrepancies. `verify_run.sh` runs it
(`variant_diffs.sh`) on every config of both arms, and `hashseed_sweep.sh --differ variant`
sweeps it.

On the first study's 50 config variants it gave the same error count and the same error set as
`diff.py`, whose path it takes where no source has several variants. On the MySQL run it gave
4,928 errors under every seed: more than `diff.py`'s range because all 1,187 CMake variants of
the 141 multi-variant sources are compared, not one each.

## Causes, not error counts

**The problem.** A judge error is one translation unit × one category. One build decision on a
4,700-TU project reads as thousands of errors, so the total tracks project size and scope as much as
migration quality, and comparing totals across arms invites "twice as good" readings that the number
cannot support.

**The tool.** `causes.py` groups one diff's errors by the **decision** behind them and classifies
each as benign, structural or behavioral. `verify_run.sh` writes `judge/causes.<variant>.json` for
every diff and a summary into `verify.json` (`judge_causes`). The rules and their reasons are in
the file. They were fitted to the first lab's projects: every value in the 34 runs of its first
study is named by a rule, and other projects will bring values that none names.

Three properties matter:
- **A rule never suppresses.** It names and classifies; every error stays counted.
- **An error is counted under every cause it touches**, and once in `by_class` under its most severe
  one, so the class totals still sum to the error count.
- **Values no rule names are reported** as `unclassified`, including when they sit beside a value that
  did match. That bucket is the review list: on MySQL it held library configuration macros
  (`RAPIDJSON_*`, `BOOST_NO_CXX98_FUNCTION_BASE`, `MYSQL_DYNAMIC_PLUGIN`).

**Classifications that need evidence** print with `check:` — `-fPIE`/`-fPIC` (structural only if the
binaries are still PIE), `<target>_EXPORTS` (benign only if no source reads the macro), `-std=`
(benign when the project's own standard comes later on the command line), instruction-set flags,
`-rpath` and `-pthread`. `resolve_checks.py` resolves what it can of them from artifacts.

**The tool proposes; the record decides.** On the first study's runs it reproduced the
classifications people had recorded, with one exception: a test target one no-skill run did not
build, which it called behavioral where the record had argued structural.

## What "no suppressions" leaves in, and the comparable config

`judge_parity.sh --config own` builds the no-suppressions variant by removing `ignore.defines` and
`ignore.link_flags` from the agent's config (BASELINE §5). The pinned differ also honors
`ignore.flags`, `ignore.flags_prefixes`, `ignore.link_flags_prefixes`, `ignore.include_prefixes`,
top-level `exclude_targets`, and `include_tests`, and those survive in it. Nor is the no-skill
arm's number free of them: `judge_parity.sh` refuses `ignore.*` keys beyond `include_map` and
`source_map` in an authored config, but `exclude_targets` is a top-level key, and
`author_path_identity.py` emits one.

So the two arms' numbers are **not built by the same rules**, and `judge_parity.sh` also writes a
`comparable` config for each arm: path identity only, every other lever dropped, `include_tests`
pinned false. In the first lab the levers were worth this much: one pono skill run read 116
without suppressions and **148** under path identity only (`ignore.flags: ["-fPIE"]` hid 32),
another 116 and **121** (`exclude_targets` hid 5), and a no-skill run 234 and **239**.

## `verify_run.sh`: cases it handles, and the runs that showed them

Each was found by a run it broke, most of them in the first lab's judging of blender and
yugabyte-db.
- **The spec reaches the reference.** `verify_run.sh` passes `--spec/--target` to
  `prepare_reference.sh`; without it blender's judge built a store without its prebuilt libraries.
- **A large authored config is staged as a file** (blender's was 274 KB; one argv string is capped at
  128 KiB).
- **Test accounting.**
  - Cached passes that Bazel's summary does not list are counted when its own totals reconcile.
  - The target list excludes `manual`-tagged tests, as `bazel test //...` does.
  - A status glued to the next `INFO:` line parses.
- **`bazel-bin` may not exist.** A migration can set `--symlink_prefix` (one did); every scan falls
  back to `bazel info bazel-bin`.
- **Stale convenience symlinks are removed before the build.** One yugabyte-db run's pointed at the
  agent's own `--output_user_root` and broke `//...`. Each removal is listed.
- **The smoke fallback** fires when no reference test is matched, not only when there are
  no Bazel tests. It runs alone as step `smoke`. A re-judge drops a smoke record the
  fallback no longer supports.
- **`rematch` step.** It re-runs only the test matching from a run's recorded logs, no Bazel command.
- **Three measures.** `pie` is compared with the reference's executables; the build records
  targets built of declared (`--keep_going` and BEP); a case matched inside an aggregated Bazel test
  passes or fails by its own gtest line, and a gtest skip on both sides matches.
- **Reference stores.**
  - `ctest_jobs` in the spec, for a project that runs its own suite in parallel (yugabyte's
    `ctest -j8`); part of the store id when set.
  - `selfcheck_reference.sh` passes a trace only when the store has one.
- **The judge's build dir is the one the agent's config maps** (lensfun: `build-cmake`, token
  `@configured`; judged in `build`, 40 spurious include errors). The skill arm's reference build dir
  follows the agent's config.
