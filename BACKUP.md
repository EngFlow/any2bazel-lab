# What lives here, and why that is sufficient

> What a run's record must hold, and why that is enough. **It is about the records root**, the
> directory of your own that holds your experiments' records, not about this repository of tools:
> "this repository" and "this repo" below mean the records root, kept as a git repository.

**Goal:** if this machine's disk died tomorrow and only this repository
survived, nothing about the experiments would be lost.

This document is the strategy for meeting that, and the rule to follow when
adding a run. The decisions at the bottom say what is yours to do or decide, what
the tools do by default, and what the first lab chose.

---

## The principle

Store what is **irreplaceable**. Store a **recipe** for what is reproducible.
Store **nothing** that is neither.

Applied to a migration run, three categories:

| category | example | policy |
|---|---|---|
| **irreplaceable** | the transcript, the migration output, `diff.json`, the results write-up | **store verbatim** |
| **reproducible from a pointer** | the upstream source tree | **store URL + commit** |
| **derived and worthless later** | `bazel-out/`, `build-cmake/`, caches | **discard** |

**`verification/` is in the first category.** A check's literal command and literal
output — `tools/vlog.sh`, `verification/log.ndjson` and `verification/out/` — are irreplaceable in the
way a transcript is: the machine state that produced them is gone within hours, and a summary of what
a check printed is not the same evidence as what it printed. The directory is append-only and small
(each entry capped at 256 KiB). See RUNBOOK, "Keep the literal record; digest it as late as possible".

## What that buys

The first lab's first two runs took 89 MB on disk while they ran and 3.6 MB in
the repo: 25× smaller, and the 3.6 MB is the part that cannot be regenerated.
lensfun's `build-cmake/` alone was 44 MB of CMake scratch. Larger runs are larger
on both sides (a pono run: 4.8 MB in the repo, including its judge inputs; 2.4 GB
in holding, mostly prebuilt dependencies).

## The per-run layout

```
runs/NNN-target/
  MANIFEST.md          why this target, what it tests, what was withheld
  RESULTS.md           the write-up: setup, verification, findings, limits
                       (its header feeds RESULTS_INDEX.md)
  migration.bundle     the migration output — authoritative (exact bytes, file
                       modes, binaries, deletions). Thin against the upstream commit.
  migration.patch      the same output as a diff — human-readable cross-check
  migration-extra.json, migration-submodules.patch, migration-lfs.tar
                       what a bundle cannot hold: changes inside submodules and the new bytes of
                       changed LFS files (make_bundle.sh writes them only when they exist)
  NO-MIGRATION-OUTPUT  in place of a bundle, when the agent changed nothing, and why (one run's
                       skill arm stopped at the scope check). verify_backup.sh accepts a run without
                       output ONLY with this marker, since a lost bundle looks the same
  REDACTIONS.md        what was redacted from a committed file, with the original's sha256; the
                       original stays in holding (one run: the AWS documentation example key)
  run/
    target.json        upstream, commit, skill SHA, workspace, tmpdir, tool versions; under `study`,
                       the spec, target, arm, phase, wave and prep of a run made from a study's spec
    prompt.expected    what new_run.sh generated; prompt.txt is what the launcher sent
    prompt.txt         verbatim, checked against the canonical prompt (templates/prompt.txt)
    launch.sh          the exact launcher (preflight, containment, caps, runner)
    stdout.txt, stderr.txt   the agent's final summary, and errors
    exit_code, elapsed_seconds, started_at, finished_at
    transcript.jsonl   the full session — the primary source
    metrics.json       tokens, tool calls, diff rounds (tools/metrics.py)
    isolation.json     the skill-isolation verdict, and any human review of it
    resources.json     cgroup peaks: memory, CPU, processes, leftovers
    resources.tsv      the resource time series
    skill-snapshot/    SKILL.md and SHA as installed (skill arms)
    artifacts/         small files from the agent's scratchpad (diff.json, models, …)
    prep.log           the target's dependency preparation, when the spec has a `prep`
  results-notes.json   the OUTER AGENT'S JUDGMENT that RESULTS.md was drafted from: the
                       cause classification, what the run does not tell us, which verifications were
                       accepted on reading. Everything else in RESULTS.md is read mechanically from
                       the files below; this is the part that is decided. Keep it here, in the
                       run's record: the first lab at first left it in a session scratch directory,
                       and 44 runs' RESULTS.md could not be regenerated (recovered for 22).
                       ⚠ It is the DRAFT INPUT, not the authority. A RESULTS.md is corrected in
                       place, so the notes go stale the moment one is; draft_results.py refuses to
                       regenerate over a record that differs from what its notes produce.
  judge/               the lab's own parity measurement: configs, models, diffs,
                       generated-file and runtime comparisons (BASELINE §5); verify.json, the
                       mechanical verification, and measures.json (configuration_kept, the share
                       of tests migrated, how the session ended)
  reference/           reference-build script, log, CMakeCache (when not trivial)
```

## Reconstructing a run from this repo alone

```bash
R=runs/002-lensfun
url=$(python3 -c "import json;print(json.load(open('$R/run/target.json'))['upstream'])")
sha=$(python3 -c "import json;print(json.load(open('$R/run/target.json'))['commit'])")
git clone "$url" /tmp/recon && git -C /tmp/recon checkout "$sha"
git -C /tmp/recon fetch "$PWD/$R/migration.bundle" migration:migration
git -C /tmp/recon checkout migration
```

`tools/verify_backup.sh` does this for every completed run — bundle first, patch
as a cross-check — and asserts the two agree. Run it before trusting a backup.

### Why both a bundle and a patch

The **bundle is authoritative**: it is a git object stream, so file modes,
binary files, and exact bytes survive. A patch only carries binaries if whoever
generated it remembered `--binary` — a silent failure mode waiting for the first
target whose migration emits one.

The **patch is the human-readable cross-check**. It costs little and makes the
migration reviewable in a diff viewer without unbundling anything.

Counter-intuitively the bundle is also *smaller* — 36 KB vs 122 KB for the first lab's
first run — because it is thin (only the migration commit, not upstream history) and
git compresses it. There is no size argument for preferring the patch.

Generate with `tools/make_bundle.sh runs/NNN-target` while the working tree still
exists. It clones to a scratch directory, so the run's own tree is never mutated.

## The one external dependency, and how it is handled

Both the bundle and the patch are **thin**: they carry the migration, not the
upstream history, and reconstruct only if the upstream commit remains fetchable.
Repositories do disappear.

If an upstream vanishes, what is lost is the *baseline source*, not the work: the
migration output is fully self-contained in the bundle, and `RESULTS.md` and the
transcript remain readable. The finding survives; only the ability to rebuild and
re-verify is gone.

**Belt-and-braces, per run:** a *full* bundle of the upstream at the pinned
commit removes the dependency entirely, at roughly 11 MB (graphicsgems) or 30 MB
(lensfun) each:

```bash
git -C <clone> bundle create runs/NNN-target/upstream-full.bundle --all
```

That is 300× the thin bundle, so it is **not** the default. Use it when a target
looks likely to disappear — low stars, single maintainer, long dormant — and
record the choice in the manifest. A target's stars and last-push date inform
that call.

## What is deliberately excluded

| excluded | why |
|---|---|
| upstream source tree | reconstructible from `target.json` |
| `bazel-out/`, `bazel-bin/`, `bazel-*` symlinks | build cache |
| what the project's own build and tests write into its tree | not agent work: a generated or modified file is subtracted when the reference store's own run leaves it in exactly the same state, untracked or tracked. A different state is kept, and reported, as agent work |
| `build-cmake/` | CMake scratch; regenerate from the recorded configure line |
| the any2bazel skill itself | separate repo; pinned by SHA in each manifest |
| runner workspaces and `~/.local/share/lab-holding/` | machine-local working space — everything durable is copied here first |

## Secrets

`tools/runner/collect_run.sh` scans every run for credential-shaped strings
(`tools/scan_secrets.sh`). Two standing rules:

- **Re-scan before committing any new run** — `tools/scan_secrets.sh runs/NNN-slug`. Targets
  with `.env` files or CI configs are likelier to surface something.
- **Transcripts contain absolute home paths** (~240 occurrences per run). Not
  secrets. Whether they are published as they are is your operator's decision;
  the first lab's ruled them publishable.

---

## Decisions

1. **Yours to do: give the records root a remote, private unless you have decided otherwise.**
   No tool creates one. Transcripts carry about 240 absolute home paths per run, and what may
   be published from a run is a decision of its own. The operator pushes; agents never do.
2. **Transcripts: kept verbatim, indefinitely.** They are the primary source: every
   re-analysis in the first lab (token accounting, whether `triage.py` ran, whether the
   `--trace` argument was passed) came from re-reading them, not from the summaries.
   ~600 KB per run then; ~30 MB at 50 runs, trivial for git.
3. **One copy of a finished run's working state, and it is not the record.** It goes to
   `~/.local/share/lab-holding/NNN/` (`tools/runner/to_holding.sh`) once the record is complete.
   Two sources of truth is the failure mode being avoided.
4. **Migration output is stored as a git bundle**, with the patch retained as a
   cross-check (`tools/make_bundle.sh`; "Why both a bundle and a patch", above).
5. **Holding retention: a deletion you start, with the tool's defaults.** A finished run's
   holding stays until you run `tools/runner/prune_holding.sh [--keep N] [--dry-run]`. It keeps the N
   newest runs in holding regardless (default 2), and deletes an older one only if its manifest
   says `status: complete`, `validate_runs.py` reports no problem for it, its `RESULTS.md` has a
   written headline, and its bundle and patch reconstruct and agree. Anything else is kept, with
   the reason printed. `--dry-run` prints what would be deleted and deletes nothing: run it
   first. A file named `HOLD-UNTIL-TALLY` in a study's directory keeps every run of that study,
   whose trees its analysis may still read; delete the file once the analysis is committed. The
   rule is the first lab's operator's: a holding may go once its backup verifies and its
   RESULTS is written, and the most recent few are kept regardless.
