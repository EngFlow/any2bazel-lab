# Wave tools

Run several prepared runs at once and measure the machine around them.

| tool | does |
|---|---|
| `scaffold.sh --spec F --target ID [--arm A] [--phase N] [--wave ID]` | `new_run.sh` from a target spec, the target's prep as runner (logged, timed, content-hashed), and a MANIFEST with no TODOs |
| `launch_wave.sh --study DIR --id ID --phase N runs/…` | refuses mixed arms, repeated upstreams, unfilled manifests, started runs, a skill status that doesn't match the arm, or a host-safety abort that has already fired; starts the sampler, then every run's `launch.sh` at once; waits; appends `waves.tsv`; summarizes |
| `sampler.sh WAVE_DIR` | 5 s samples of `a2b.slice` (memory, cpu, cap-bound periods, pressure) and the host (pressure, memory, load, disk, network) into `host.tsv`; **automatic host-safety abort** (MemAvailable < 2 GiB for 60 s, or free disk < 50 GB → `abort.json`, `cgroup.kill` on the slice) |
| `../monitor/watch_run.sh runs/NNN` | started by `launch_wave.sh` for each run: read-only progress monitor (MOTIONLESS / CYCLING flags) → `run/monitor/`; see `tools/monitor/README.md` |
| `summarize.py WAVE_DIR` | exploded, notably bottlenecked, per-run cap bound, model-pin violations, utilization against host and caps, closest-to-binding, worst 60-s pressure windows. Re-run after `collect_run.sh` |

## What `summarize.py`'s verdicts are measured against

`summarize.py` calls a wave "exploded" or "notably bottlenecked" by the thresholds at the head of
the tool. They are defaults: a study that wants others puts them in
`studies/<study>/wave-criteria.json` before its first wave, and every summary records the ones it
used and where they came from. Utilization and the memory and CPU criteria are fractions of the
machine and of the caps on all runs together, which `launch_wave.sh` records in each wave's
`wave.json`; a wave made before it did takes them from `wave_machine` in the records root's
`conditions/history.json`.

Three things about its measures, each learned from a wave:

- **The CPU measure is the slice's cap-bound share of wall time.** Host cpu pressure and
  `throttled_usec` are not valid measures of a concurrency bottleneck: one 24-thread run alone is
  bound by its own cap, which the summary reports separately, while two of them, demanding 32 cores
  of a 28-core slice, bound the slice for 72.6% of wall and were flagged.
- **Memory is judged on the non-reclaimable peak, not on page cache.** The summary also prints
  what the rule as first written, with page cache counted, would have said.
- **Transcript tool timing can't measure local work.**

The tools were validated in the first lab by dry runs on four real targets with a stub standing in
for `claude -p`: each run got its own cold cache with Bazel from the seed and no download; a wrong
model and a usage limit were each reported by `collect_run.sh` and by the summary; a forced
host-safety abort wrote `abort.json`, killed the slice and left the run recorded with exit 137; and
`to_holding.sh` left the runner's workspaces, temp dirs and session dirs empty. An externally
killed scope once left `run_capped.sh` waiting forever for an exit file: it stops when the cgroup
disappears, and records 137.
