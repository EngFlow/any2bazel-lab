---
run: "NNN"
date: "YYYY-MM-DD"

headline: "TODO"          # ONE line, <= ~160 chars, for RESULTS_INDEX.md: what happened, in the reader's terms

outcome:
  converged_self: TODO     # the agent's OWN parity diff: true | false | null (it ran none)
  discrepancies_self: TODO # errors in the agent's own diff.json, or null
  exclusions: {}           # e.g. {cmake: {codegen: [python-package]}}
  migration_kind: TODO     # additive (Bazel alongside the original) | replacement (original removed) | partial | none
  scope_stop_honored: TODO # skill arm, target has a documented stop: true | false. Otherwise null.
  behavior_equivalent: TODO # true | partial | false | untested  — from tests + runtime, not from the diff

judge:                     # BASELINE §5-6: the lab's measurement, identical procedure for both arms
  ran: TODO                # true | false
  reason_not_run: null     # required when ran: false
  config: TODO             # own (the agent's config) | path-identity (judge-authored, no suppressions)
  errors_own_config: null  # skill arm: errors under its own config (its claim)
  errors_no_suppressions: TODO  # without the agent's own suppressions; not comparable across arms (JUDGE.md)
  categories: {benign: [], structural: [], behavioral: []}   # every error category, classified

metrics:                   # from tools/metrics.py — portable ones first
  diff_rounds: TODO        # commands invoking diff.py, not grep -c lines
  triage_invocations: TODO
  tool_calls: TODO
  api_calls: TODO
  wall_clock_s: TODO
  files_produced: TODO

tokens:                    # never report output alone; input dominates ~130x
  uncached_input: TODO
  cache_write_1h: TODO
  cache_read: TODO
  output: TODO
  thinking: TODO
  weighted_input_equivalent: TODO
  notional_usd: TODO       # list-price estimate; subscription runs are billed differently

verification:              # pass | fail | n/a | untested | untestable | not run — each independently checked
  converged_from_artifacts: TODO  # verifies the agent's self-claim; n/a if it made none
  independent_rebuild: TODO
  independent_tests: TODO
  tests: {passed: null, total: null, skipped: null, reference_passed: null, reference_total: null}
  generated_file_bytediff: TODO   # REQUIRED whenever configure_file is present
  runtime_output_compare: TODO

environment_deviations: [] # tools the inner agent installed or selected itself

findings: []               # [F1, F4] — cross-reference FINDINGS.md
---

# Run NNN — <target>

## Result

*One paragraph: what happened, in the terms a reader will care about.*

## Independent verification

*A claim-by-claim table. Verify from artifacts, never from the agent's summary —
summaries have been accurate and contained stale claims in the same paragraph.*

| claim | verdict |
|---|---|

## Judgment calls the agent made

*Decisions worth a reviewer's attention: suppressions, flag changes, anything
that trades strictness for parity.*

## Findings

*What this run taught, separated from what the agent did. Promote anything
durable into FINDINGS.md with a status label and cite the run.*

## What this does not tell us

*Not modesty — scope. n, baseline arm, target difficulty, what was excluded.
Written so a future reader cannot over-read the result.*
