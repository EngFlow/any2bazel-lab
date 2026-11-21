# Setting up the lab on a machine

How to prepare a Linux machine to run any2bazel migration experiments with these tools. Each step ends
with a command that shows it worked. **Do them in order.** Preflight, the last step, checks the conditions a launch depends on
and names the fix for most of what is missing.

Last run from scratch on Ubuntu 24.04 (noble); the lab's own runs were made on Pop!_OS 24.04, which has
the same base. You need an x86-64 machine, an account with `sudo`, a Claude account that the agents
under test will be logged in to (the first lab used a subscription; the lab's login check has not
been tried with a Console account billed by API usage), and
100 GB of disk still free after setup, which itself uses about 5 GB. That floor is preflight's, and
`A2B_MIN_FREE_GB` in `lab.local.conf` (step 4) lowers it, though not usefully below 50: a wave of
runs stops itself under 50 GB free. No minimum of memory or cores is enforced: step 6 works the caps out from the machine, and a
run's build needs whatever the project under test needs.

**What ends up where.** This repository holds the tools and documents. Your experiments' records
(`runs/`, `verification/`, the run index, each study's working files) live in a separate directory,
the *records root*, which is usually a git repository of your own (step 4). The records root holds a
link named `tools` to this repository's `tools/`, so it is the place you work once setup is done:
there, `tools/new_run.sh` and `runs/NNN-slug` are the paths every document uses. Everything durable is
in those two directories, **except**:
- `~/.local/share/lab-holding/`: finished runs' workspaces, scratchpads, and session dirs, kept for
  re-verification. Every run's bundle, patch, transcript, and results are in the records root, so
  losing holding loses convenience, not evidence.
- What setup and the tools keep on the machine and can make again, at the cost of the time it took:
  `/srv/a2b` (the runner's client and Node, the build images, the judge's copies of the skill's
  scripts), `/home/runner/t/ref-*` (reference builds) with their records in
  `~/.local/share/a2b-refstore`, `~/.local/share/a2b-envs` (which image each run uses: without it a
  container run's commands would run on the host), and `~/.local/share/a2b-runner-home` (the
  baseline of the runner's home).
- `~/.local/share/skill-stash/runner`: during a no-skill window, the only installed copy of the
  skill. `tools/install_skill.sh --restore` puts it back; the source is the skill's clone.
- `/home/runner/w` and `/home/runner/t/NNN` (live runs' workspaces and temp dirs), `~/.cache/bazel`,
  and the Claude memory directory: scratch.

**If an AI agent is following this document for you,** it will do everything here except what it must
leave to you: your own Claude login in step 2, which it needs before it can start; the runner's
Claude login in step 7; and, if your `sudo` asks for a password, the root commands of steps 1, 2
and 7, which it hands you as a list. It stops at each and tells you what to type
([CLAUDE.md](CLAUDE.md), "What only the operator can do"). Run the root commands in a terminal of
your own, where `sudo` asks you for the password. The agent never needs it; do not give it one. The logins are a `/login` in a terminal,
finished in your browser; no password or token passes through the agent. Step 7 also says to log out
and in again; an agent cannot, and uses a wrapper instead. Before the runner's login, decide three
things, which the agent will ask you with the login: which account the agents under test use
(anything they run can read that login: [SECURITY.md](SECURITY.md), "The runner's Claude
credentials"), which model, and a ceiling of time or cost per run.

Terms used below: the **runner** is a second,
unprivileged user that the agents under test run as, so they cannot reach your credentials; a
**cooldown** is the rule that builds only use dependency versions published at least seven days ago;
a **build environment** is the per-project container a run builds in; the **BCR** is the Bazel
Central Registry, where Bazel modules are published, of which the lab keeps dated local copies; the
**judge** is the lab's own copy of the skill's comparison scripts (its *differ*), installed where the
runner cannot read it, with which a finished run is checked.

**Shells that are not interactive.** Go and Claude Code reach your PATH through `~/.profile`, and Node
through `~/.bashrc` (nvm). A command run as `ssh host cmd`, from cron, or by an agent's command tool
reads neither file, and finds only `bazel`. Start such commands with `. ~/.profile; . ~/.nvm/nvm.sh`.
Where the session also lacks the runner's group (step 7), the two go together, in this order:
`. ~/.profile; . ~/.nvm/nvm.sh; tools/runner/with_group.sh <command>`.

## 1. System packages (sudo)

```bash
sudo apt update
sudo apt install -y git git-lfs jq curl rsync python3 python3-yaml python-is-python3 cmake ninja-build sysstat \
  podman uidmap passt fuse-overlayfs mmdebstrap
```

The second line is what the build environments need (step 8). The compilers and libraries a project
under test needs do not go on the host: they go in that project's build environment.

Check, which prints `all installed`:

```bash
dpkg -s git git-lfs jq curl rsync python3 python3-yaml python-is-python3 cmake ninja-build sysstat \
  podman uidmap passt fuse-overlayfs mmdebstrap >/dev/null && echo all installed
```

## 2. Toolchains not from apt

The versions are the ones the lab last ran with. Newer ones should work; whichever you install are
conditions of your runs, so note them.

**Bazel, through Bazelisk**, at `/usr/local/bin/bazel`:

```bash
curl -fsSLo /tmp/bazelisk https://github.com/bazelbuild/bazelisk/releases/download/v1.28.1/bazelisk-linux-amd64
sha256sum /tmp/bazelisk      # 22e7d3a188699982f661cf4687137ee52d1f24fec1ec893d91a6c4d791a75de8, the digest GitHub shows for this asset
sudo install -m 0755 /tmp/bazelisk /usr/local/bin/bazel
```

Do not run a bare `bazel version` to try it: with no version named, Bazelisk downloads and runs the
newest Bazel release, which can be hours old. Name the release instead, which also fetches the one
the lab seeds. The tools copy it from your Bazelisk downloads into every run's own cache, so that a
run using that release finds it there and downloads nothing. It is the release an agent is given
unless its study's spec names another (`USE_BAZEL_VERSION` in its `--claude-env`;
[STUDIES.md](STUDIES.md) section 4):

```bash
USE_BAZEL_VERSION=9.2.0 bazel version     # 9.2.0 is the default; step 4 says how to choose another
```

Check: it shows `Bazelisk version`, and the `Build label` is `9.2.0`.

The same holds for your own commands later: Bazelisk takes the newest release unless
`USE_BAZEL_VERSION` or a project's `.bazelversion` names one; if the seven-day cooldown matters to
you there too, export `USE_BAZEL_VERSION` in your profile. The lab's own commands always name one.
Everything it runs as the runner (its checks, the reference tools, the judge's build of a migration)
uses the release recorded for the run it is working on, which is the one the study's spec gives the
agent, and otherwise this seeded release (`tools/runner/as_runner.sh` says how).

**Go**, in `/usr/local/go`:

```bash
curl -fsSLo /tmp/go.tgz https://go.dev/dl/go1.26.0.linux-amd64.tar.gz
sha256sum /tmp/go.tgz        # compare with https://go.dev/dl/
sudo tar -C /usr/local -xzf /tmp/go.tgz
echo 'export PATH=$PATH:/usr/local/go/bin' >> ~/.profile && . ~/.profile
```

Check: `go version`.

**Node**, through nvm, and then a newer npm. The `min-release-age` cooldown needs npm 11.13 or later;
Node 24.13.0 brings 11.6, which accepts the setting and ignores it:

```bash
curl -fsSLo /tmp/nvm-install.sh https://raw.githubusercontent.com/nvm-sh/nvm/v0.40.3/install.sh
bash /tmp/nvm-install.sh && . ~/.nvm/nvm.sh
nvm install 24.13.0
npm install -g npm@11.21.2     # any version from 11.13 on that is at least seven days old
```

Check: `node --version; npm --version` shows npm 11.13 or later.

**Claude Code**, the native install, at a version you choose (it becomes a condition of your runs in
step 4):

```bash
curl -fsSL https://claude.ai/install.sh | bash -s <version>     # omit `-s <version>` for the current one
. ~/.profile    # the installer puts claude in ~/.local/bin, which a shell opened earlier does not have on its PATH
claude          # then /login, then /exit
```

The client updates itself unless told not to, and the version is a condition of your runs: add
`export DISABLE_AUTOUPDATER=1` to `~/.profile` now. If it has moved by step 7, that step's sync
refuses, and says how to declare the new version.

The installer may tell you that `~/.local/bin` is not on your PATH and suggest a line for `~/.bashrc`.
On Ubuntu the stock `~/.profile` already adds that directory once it exists, which is why re-reading
it is enough.

Check: `claude --version` prints the version, and `claude -p "Reply with exactly: OK" --model haiku`
prints `OK`, which shows the login worked.

This login is yours: for you, and for an agent of yours that operates the lab. The agents under test
use the runner's login (step 7), and none of the lab's checks looks at yours.

## 3. Repositories

Clone both anywhere the runner user (step 7) will not be able to read: under your home directory,
which Ubuntu 24.04 creates closed to other users (mode 0750), or under another directory that is.
The same goes for the records root of step 4. `tools/runner/check_runner.sh` fails if the runner can
list any of the three. The commands below use `~/projects`.

```bash
mkdir -p ~/projects && cd ~/projects
git clone git@github.com:EngFlow/any2bazel-lab.git    # these tools and documents
git clone git@github.com:EngFlow/any2bazel.git        # the skill under test
```

These are SSH addresses, which need an SSH key registered with GitHub; `https://github.com/EngFlow/...`
works without one.

The tools find their own repository from where they are, so the lab can live anywhere that meets
the condition above. They find the
skill's clone through `ANY2BAZEL_SRC`, which defaults to `~/projects/any2bazel`; if yours is elsewhere,
set it in your shell profile:

```bash
export ANY2BAZEL_SRC=/path/to/any2bazel
```

Every command from here on runs from the lab's root (`cd any2bazel-lab`).

## 4. Local settings: the records root, the client version and the model

```bash
cp lab.local.conf.example lab.local.conf
tools/lab_setting.sh --init-records ~/projects/any2bazel-lab-records
git -C ~/projects/any2bazel-lab-records init
```

The second command creates the directory, marks it as a records root, and puts the `tools` link in
it (with a `.gitignore` line for the link, since the tools are another repository). Setup goes on from
the lab's root; after step 11 you work in the records root. Either place works for any command: a
tool that handles records goes to the records root by itself, so that nothing is ever created beside
the tools.

Then edit `lab.local.conf`, which git ignores:
- `A2B_RECORDS_ROOT`: the absolute path you just created.
- `A2B_HARNESS_VERSION`: the Claude Code version your runs will use, the first field of
  `claude --version`. The tools refuse to launch on any other version until you change this line, so
  that a client update cannot change a study's conditions unnoticed.
- `A2B_MODEL`: the model the agents under test are launched with, as the full id that
  `claude --model` takes. There is no default, and the tools refuse to launch until it is set. It is
  the operator's choice, one of the three they make with the runner's login (step 7). An agent
  following this document leaves the line empty until the operator has answered, and
  `tools/preflight.sh` says `launch model NOT SET` until then.

The same file holds the optional settings, each explained beside its line: the
resource caps (step 6), the Bazel release each run starts with (step 2), and the free-disk floor.
The floor, and the 100 GB above, are of the filesystem your home directory is on; the build images
(`/srv/a2b`) and the runs' workspaces (`/home/runner`) are not looked at separately.

`--init-records` also writes a short `CLAUDE.md` there, which sends an agent started in the records root to this
repository's instructions. `templates/` here has starting files for the records an operator keeps by
hand (`FINDINGS.md`, `ERRATA.md`, `SKILL_VERSIONS.md`, `SKILL-FEEDBACK.md`, `targets/REGISTRY.md`);
copy each into the records root when you first need it.

The records root is yours to version. Commit what the tools write there as you go: `.a2b-records` now,
`conditions/` after step 8, and each run's record later. Git needs a name and an email for those
commits. If `git config --global user.name` prints nothing, set both first
(`git config --global user.name "..."`, `git config --global user.email "..."`); any value will do
for commits that stay on this machine.

Check: `tools/lab_setting.sh records-root && tools/lab_setting.sh harness-version` prints both.

## 5. Supply-chain cooldowns for your account (SECURITY.md §1)

```bash
tools/cooldown/setup_cooldowns.sh
```

This ends by printing `npm min-release-age 7 days`, `npm version` with your npm's version, and
`bazel registry BCR snapshot, 7 days old` (or a few days more: it is the age of the newest registry
commit that is at least 7 days old). The first line reads `~/.npmrc`. The second is what shows the
setting is obeyed: an npm older than 11.13 accepts it and ignores it, and the check fails on one.

## 6. Resource caps (SECURITY.md §2)

All runs together are capped, so that a batch of them cannot starve the rest of the machine. The caps
are worked out from this machine unless you set them: an eighth of its memory (at least 4 GiB) and an
eighth of its cores (at least 2) are left for everything else. To choose your own, set the
`A2B_SLICE_...` lines in `lab.local.conf` first.

```bash
tools/caps/install_slice.sh --print     # the caps it will install
tools/caps/install_slice.sh
```

A single run gets 24G of memory and 16 cores at most by default, or the whole of the caps above where
those are smaller (`tools/run_capped.sh` says how to change that).

Check: `systemctl --user show a2b.slice -p LoadState -p MemoryMax -p CPUQuotaPerSecUSec` prints
`LoadState=loaded` and the two caps as numbers. `infinity` means the unit is not installed: systemd
reports `loaded` for a slice it has never been given. (The slice's cgroup under `/sys/fs/cgroup` exists only while the
slice is active. systemd starts it with each run, and it is gone again after a logout, so the cgroup
is not the thing to look at.)

## 7. The runner user (SECURITY.md §3)

Follow [tools/runner/README.md](tools/runner/README.md) through `check_runner.sh --auth` printing
`check_runner: OK`. It creates the runner, its cooldown configs and its own BCR snapshot, and has you
log the runner in to Claude. On Ubuntu 24.04 and later, which restrict unprivileged user namespaces,
its root step also installs an AppArmor profile that lets the lab's private-`/tmp` wrapper, and
nothing else, create them (`tools/runner/apparmor/a2b-private-tmp`).

The root step adds you to group `runner`, and a session that was already open does not have the group
until you log out and in. If yours cannot do that (an agent's session, a terminal multiplexer), run
every lab command from here on, in this step, the later ones and the runbook, through
`tools/runner/with_group.sh`, for example `tools/runner/with_group.sh tools/preflight.sh`. Without it
the tools fail on files that are there. `tools/preflight.sh` says when a session is in this state.

**While the runner's login is pending,** go on: steps 8, 9 and 10 do not need it, nor do a target's
probe, image and validation (RUNBOOK.md). The baseline of step 10 does not cover the runner's login,
so it comes out the same recorded before or after it. What waits for the login is this step's last
check (`check_runner.sh --auth`), step 11, and every launch. Step 9 needs a commit of the skill
before the operator may have named one: install the head of the clone they gave you, and put it to
them with the login as a proposal; another choice is one more `install_skill.sh`.

**Keep the checks.** From step 4 on there is a records root, and with it `tools/vlog.sh`, which runs
a command and keeps its literal output under a number. Run each step's check through it (and the
checks of steps 1 to 3 again, once it exists), so that "setup passed" is a set of records and not a
sentence, for you and for whoever takes the work over.

## 8. Build environments

```bash
tools/env/install_env_tools.sh      # the container tools, and the runner's container storage
tools/env/build_base.sh             # the base image: Ubuntu 24.04 from a dated archive snapshot, with a compiler, CMake and the
                                    # tools the skill lists as prerequisites (python3, curl, jq); recorded in the records root
tools/runner/install_private_tmp.sh
```

`install_env_tools.sh` may print `Failed to add pause process to systemd sandbox cgroup`; it is a
warning from podman about a shell with no session bus, and nothing depends on it. `build_base.sh` may
print `dpkg: warning: failed to open configuration file '/home/runner/.dpkg.cfg'`, which is as harmless.

Check: `tools/runner/as_runner.sh /home/runner -- a2b-podman images` lists `localhost/a2b-base`, and
the last command printed `installed /srv/a2b/bin/a2b-private-tmp ... (self-test: ...)` and exited 0.
[tools/env/README.md](tools/env/README.md) explains the layout and how a project's own environment is
built on the base.

## 9. The skill, at the commit your runs should use

It installs into the runner's skills directory, so it needs step 7 first.

```bash
tools/install_skill.sh <sha>        # a commit of the any2bazel clone
tools/judge/install_judge.sh <sha>  # the judge's pinned copy of the skill's differ (tools/judge/README.md)
```

Use the same commit for both unless a study of yours pins the judge to another. `install_skill.sh`
ends by printing a table row for `SKILL_VERSIONS.md`, with the header to start the file with: keep it
in your records root.

Check: `tools/install_skill.sh --status` prints `installed` and the commit, and `ls /srv/a2b/judge`
lists the judge's commit.

## 10. The runner's home, as it should stay

Every run shares the runner's home directory, so the lab records what it holds now and checks before
a launch that nothing has been added.

```bash
tools/runner/runner_home.sh baseline
```

Check: `tools/runner/runner_home.sh check` prints `runner home: matches the baseline`. It should go
on printing that after `tools/runner/check_runner.sh --auth`. When the runner's login lapses
(preflight's line `runner OAuth refresh token` reads `EXPIRED or missing`), log it in again with
`tools/runner/login_runner.sh` and not with a bare `sudo -u runner -i claude`: an interactive session
writes logs into the runner's home, and the wrapper keeps them out. Like the first login, that is the
operator's to do, in a terminal.

## 11. Everything at once

```bash
tools/preflight.sh
```

It must end with `preflight: OK`. A line that fails names its fix. From here, work in your records
root (`cd "$(tools/lab_setting.sh records-root)"`). [RUNBOOK.md](RUNBOOK.md), in this repository, is
the procedure for a run; its commands are typed there.
