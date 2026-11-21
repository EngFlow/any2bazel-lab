---
run: "@ID@"
date: "@DATE@"
status: planned            # planned | launched | complete | abandoned | blocked-cooldown (RUNBOOK §2)
arm: "@ARM@"               # skill | no-skill — see BASELINE.md
paired_with: @PAIRED@       # run id of the other arm on this target, or null

target:
  name: "@SLUG@"
  upstream: "@URL@"
  commit: "@SHA@"
  scale:
    translation_units: TODO
    targets: TODO

skill:
  sha: "@SKILLSHA@"        # filled by new_run.sh; for a no-skill arm, the stashed (withheld) version

runner:
  runs_as: runner          # SECURITY.md §3
  model: "@MODEL@"         # pinned by new_run.sh; collect_run.sh checks the transcript against it
  cli: "@CLI@"             # the runner's pinned claude (/srv/a2b), filled by new_run.sh
  flags: ["-p", "--dangerously-skip-permissions", "--model @MODEL@"]
  intervention: none       # state the policy BEFORE launching

prompt:
  identical_to: "@IDENTICAL@"   # checked by new_run.sh against templates/prompt.txt

environment_offered:       # filled by new_run.sh from run/target.json
  note: >-
    Versions present at launch. The inner agent may install or select different
    ones; that is not a protocol violation, but record it in RESULTS if it does.
  bazel: "@BAZEL@"          # USE_BAZEL_VERSION in the agent's environment, from @BZFROM@
  cmake: "@CMAKE@"
  gcc: "@GCC@"

scope_triggers: []         # one entry per trigger found; [] means none
# - trigger: CONFIGURE_FILE
#   count: 2
#   skill_position: "the skill's own words about this construct, quoted from the commit installed"

reference_build: []
# - config: default
#   result: "configure OK; build fails only on <target>"
# - config: "-DFOO=OFF"
#   result: "fully green — N targets, M TUs, 0 errors"

findings: []               # filled in after the run: [F1, F4, ...]
---

# Run @ID@ — @SLUG@

## Intent

*Why this target, and what it is meant to test. Be specific: "chosen because it
sits inside the documented MVP scope, so this measures the happy path" is a
legitimate and useful statement. "Chosen because it looked interesting" is not.*

TODO

## Withheld from the prompt

*What you know that the inner agent is not being told. A reader cannot
reconstruct your restraint from the prompt alone, so enumerate it.*

TODO

## What would make this run informative either way

*State in advance what a success and a failure would each teach. If only one
outcome is interesting, say so — that is a design weakness worth recording
before it becomes a disappointment afterwards.*

TODO
