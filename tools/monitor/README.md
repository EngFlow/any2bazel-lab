# Progress monitor for long-running inner agents

**Why.** Large targets may run for hours. The lab's operator asked for a way to
tell an inner agent that is **stuck and motionless** from one that is **busy but
cycling**, without an up-front wall-clock limit, and suspected that no purely
mechanical rule can settle it. This design agrees:
- **Cheap mechanical signals raise flags.**
- **The outer agent reads the flagged stretch of transcript and writes what it
  sees.**
- **Nothing acts on the run, with one exception a study opts into:** where the run's target spec has a
  `common.stall_rule`, `watch_run.sh` stops a run that has been idle, or without progress, for the
  minutes the rule names.

## Pieces

| tool | does |
|---|---|
| `watch_run.sh runs/NNN` | every 60 s until the run's `finished_at`: copies new transcript bytes (as runner), fingerprints the workspace (as runner), runs `progress.py status`; writes `run/monitor/` |
| `ws_fingerprint.py` | piped to `python3 -` as runner inside the workspace: a hash of HEAD plus every changed or untracked non-ignored file's content, a hash of the Bazel files alone, counts. Skips build trees (a dir with `CMakeCache.txt`, `bazel-*`) |
| `progress.py status` | assesses one moment: state, flags, evidence |
| `progress.py replay runs/NNN` | steps a finished run through time as if live; reports flags and **how close the run came to each threshold** |
| `progress.py selftest` / `controls runs/NNN` | planted controls, synthetic and on real transcripts (below) |
| `status.sh [--all]` | one line per watched run |
| `stop_run.sh runs/NNN "why"` | ends a live run on purpose (the operator's ceiling, or their order), the way `watch_run.sh` stops a stalled one; records the reason in `run/monitor/stopped.json` |

`launch_wave.sh` starts one watcher per run.

**Records.** Each run's `run/monitor/` holds:
- **`progress.tsv`:** one row per minute.
- **`ws.tsv`:** fingerprints.
- **`status.json`:** the latest assessment.
- **`flags.jsonl`:** a line whenever the set of flags changes.
- **`notes.md`:** the outer agent's readings.

All of it is small and belongs in the repo. The transcript copy is machine-local
(`~/.local/state/a2b-monitor/NNN/`); `collect_run.sh` still collects the real
transcript.

## Signals

| signal | from | tells |
|---|---|---|
| minutes since the last transcript record | transcript | the agent wrote nothing (model call, long tool, or dead) |
| tool call in flight, and for how long | transcript: `tool_use` without `tool_result` | what it is waiting on (`cmake --build`, `bazel test`) |
| outstanding background tasks | `backgroundTaskId` / async `agentId` without a `<task-notification>` | a silent agent may be legitimately waiting |
| cgroup CPU, recent average | `run/resources.tsv` (run_capped.sh) | silent but busy (a build) vs silent and idle |
| build-like calls, failed | Bash commands matching bazel/cmake/ninja/make/ctest/diff.py | the iteration loop |
| **progress events** | a failing build command later succeeds; fewer error lines on a repeated build; a new maximum of tests passing | the agent demonstrably got further |
| error signature | normalized error lines of a failing call (run ids, hashes, numbers, tmp names stripped) | the same failure recurring |
| workspace state revisits | `ws.tsv`: returns to an earlier state, A→B→A | undoing and redoing |
| compactions, API errors | `compact_boundary` / `isCompactSummary`; `api_error` | context loss is a plausible cause of cycling |

## Flags (thresholds in `progress.py` `THRESH`, recorded in every status)

| flag | rule | meaning |
|---|---|---|
| **MOTIONLESS** | no record for 20 min **and** cgroup CPU < 0.1 cores over that time | stuck and motionless |
| **CYCLING** | the same error lines ≥ 5× in the last 40 tool calls, with no progress event since the 5th-latest; **or** ≥ 3 workspace-state revisits in 2 h with no progress event for 45 min | busy but going round |
| WAITING_MODEL | last record is a tool result, nothing since for 15 min, no tool in flight | a slow or stalled model call |
| LONG_TOOL | a foreground tool call running ≥ 30 min (CPU shown) | informational: often a legitimate build |
| PLATEAU | records flowing, no progress event for 90 min | weak: progress events are sparse (below) |

## When a flag is raised (outer agent)

1. **Read the transcript copy** from the first flagged minute back to the last
   progress event.
2. **Write a timestamped entry in `run/monitor/notes.md`:**
   - which flag
   - what the agent was doing, quoting commands and error lines
   - whether it looks like a cycle, a legitimate long step, or a stall
   - what would change the reading
3. **Do nothing to the run** unless a rule stated before the launch says to. Ending a run is an
   intervention. Two rules exist: a spec's `stall_rule`, which `watch_run.sh` applies by itself,
   and the operator's ceiling, which the outer agent applies with `stop_run.sh` when it passes.

**To be woken by flags** while runs are live, point the Monitor tool (or a
background shell) at `tail -F runs/*/run/monitor/flags.jsonl`.

## Validation (2026-09-14)

**Synthetic controls,** `progress.py selftest` (all pass):

| control | expected | result |
|---|---|---|
| steady builds with falling error counts | no flags | none |
| transcript stops, CPU idle, observed 35 min later | MOTIONLESS | raised |
| one foreground build running 40 min at 8 cores | LONG_TOOL, **not** MOTIONLESS | as expected |
| the same failing build, 6×, errors differing only in numbers and run paths | CYCLING | raised |
| 6 failing builds with a different error each | no CYCLING | none |
| workspace alternating A/B for 2 h, no progress | CYCLING (state revisits) | raised |

**Planted controls in real transcripts,** `progress.py controls runs/NNN`. Run
on all 30 runs with `resources.tsv`; all pass:
- **as recorded:** no flags at the end
- **transcript cut at mid-run, CPU flat, observed 25 min later:** MOTIONLESS
- **the same cut with CPU busy:** not MOTIONLESS
- **the run's own first real failure appended 5×:** CYCLING

**Replay of the first study's runs as if live:** no flag in any run. That silence
is weak evidence: those runs were short, so thresholds were never approached. How
close each came:

| max over a run | first study's range | threshold |
|---|---|---|
| minutes without a transcript record | 0.1–4.7 (one run) | 20 (with idle CPU) |
| same error lines, in 40 calls | 0–2 (3 if failures with no error lines had shared one signature) | 5 |
| minutes without a progress event | 2–30 (the same run) | 90 (PLATEAU) |
| foreground tool running, minutes | 0–4.7 | 30 (LONG_TOOL) |

**Live path, end to end** (a fake run whose workspace and runner transcript
were real, sampled every 4 s):
- **Stale transcript and idle CPU:** MOTIONLESS.
- **A new record appended as runner:** cleared on the next sample. PLATEAU is
  expected, since the transcript's progress events were 13 h old.
- **Transcript copy:** incremental, and byte-identical to the source.
- **Workspace hash:** returned to the same value on A→B→A, and skipped the
  build tree.
- **The fingerprint never rewrote `.git/index`.** Control: a plain
  `git status` without `GIT_OPTIONAL_LOCKS=0` did.

## Known limits

- **Thresholds are provisional.** The first lab's first study never approached them. Before a
  study freezes a `stall_rule`, replay a finished run at the study's largest tier
  (`progress.py replay`) and set `no_progress_min` above the longest gap between progress events
  it shows: a rule tighter than a healthy run's longest quiet stretch stops healthy runs, and can
  bind one arm more than the other.
- **Progress events are sparse.** The first study's runs had 0–3 each, because
  the parser doesn't read the skill's `diff.py` counts or most test output
  formats. So PLATEAU will be noisy on long runs. Adding the parity diff count
  (skill arm) and ctest/bazel test totals per call is the next improvement.
- **Compaction detection is unvalidated.** No run of the first study compacted.
- **Subagent transcripts** (sidechains) aren't read. Their launch and
  completion are counted as background tasks.
- **Thinking is redacted.** Flags and notes describe actions, never
  intent.
- **Work outside the workspace isn't fingerprinted.** The fingerprint covers
  the workspace; agents also build in their temp dir and beside the repo.
