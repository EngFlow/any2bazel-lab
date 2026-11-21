# Skill versions

Copy this file to `SKILL_VERSIONS.md` in your records root. It records which commit of any2bazel was
installed when, and why it changed. Each run's `run/target.json` records its own `skill_sha`; this
file is the history that explains the changes, and the place where a study's frozen conditions are
written down together.

## How the version is controlled

There are three copies of the skill on the machine, and they are allowed to differ:

| copy | what it is | what moves it |
|---|---|---|
| `$ANY2BAZEL_SRC` (default `~/projects/any2bazel`) | your git clone, for reading and pulling | anyone, at any time; a `git pull` there changes nothing about runs |
| `/home/runner/.claude/skills/any2bazel` | what inner agents load | only `tools/install_skill.sh <commit>`, and `--stash` and `--restore` around no-skill runs |
| `/srv/a2b/judge/<commit>/` | the differ the judge runs | only `tools/judge/install_judge.sh <commit>` |

`tools/install_skill.sh` copies from `git archive <commit>`, never from the working tree, stamps the
copy with its commit and a hash of its contents, and refuses while a run is in progress.
`tools/preflight.sh` re-hashes the copy before every launch and fails if it was edited by hand.

## History

One row per install or freeze. `tools/install_skill.sh` prints the row for an install; say in the
second column why the version changed and which runs used it.

| date | what, and why | skill commit | that commit's subject |
|---|---|---|---|

## Freezes

One table per study, written before its first run. A change to any row during the study is an
amendment to the study's pre-registration and names the runs it affects.

<!-- A freeze:

### <study> freeze (YYYY-MM-DD, before any of its runs)

| what | value | why it is pinned |
|---|---|---|
| skill | `<commit>` | the version under test |
| judge's differ | `<commit>`, installed in `/srv/a2b/judge/` | one differ for every run of the study |
| client | Claude Code `<version>` (`A2B_HARNESS_VERSION`) | |
| model | `<model id>`, the full id | an alias can move during a study |
| lab tools | commit `<commit>` of the tools repository | the judge's own code and its classification rules |
| BCR snapshot | `<commit>` (its date) | the dependency versions every agent can resolve |
| Bazel | `<version>` (`A2B_BAZEL_VERSION`, and `USE_BAZEL_VERSION` in the agents' environment) | |

A row that pins one tool by itself is written with the tool's path and the word "commit", the path
and the hash each in backquotes: tools/judge/causes.py | commit <hash>. `tools/validate_runs.py` reads
rows of that form and reports one whose hash is no longer the file's last commit. It asks git in the
records root, so it can only answer where `tools/` is tracked there. Where `tools` is a link to
another repository, which is what `tools/lab_setting.sh --init-records` makes, git has no commit to
report and the check passes without saying so: compare the hash by hand, in the tools repository.
-->
