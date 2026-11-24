# Target registry

Copy this file to `targets/REGISTRY.md` in your records root. It records every project the lab has
considered as a target: the ones used, the ones screened and waiting, and the ones rejected with the
reason, so that a project is screened once and a rejection is not rediscovered.
[STUDIES.md](../STUDIES.md) in the tools repository, "Choose and screen targets", says what to
screen for. No tool reads this file. A study's own targets are fixed in its
`studies/<study>/targets.json`, which the tools do read.

Say at the top where candidates came from (the search, its date, its filters), so that the set can
be judged as a sample.

## Used

One row per project, with every run made on it. Translation units are the count the reference build
compiled, not an estimate from the source tree.

| target | tier | TUs | scope triggers | runs |
|---|---|---|---|---|

## Screened, not yet used

Say which checks every row passed. The first lab's were: no Bazel files anywhere in the tree, not
only at the root; not a module in the Bazel Central Registry; active, not archived, not a fork; a
license recorded. "Probed" means the project's own build was run on this machine, in its container,
by `tools/probe/probe_cmake.sh`.

| target | build system | size | tests | generated code | probed, and what it needs | why it is interesting |
|---|---|---|---|---|---|---|

## Rejected

| target | why |
|---|---|

## What the set does not cover

Which kinds of project no target represents yet: a size tier, generated code that feeds the main
build, a real test suite, a build system the skill does not claim, a project on which a migration is
expected to fail. A claim drawn from the runs does not extend to these.
