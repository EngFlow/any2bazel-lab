# Runner user: inner agents without the owner's credentials

Why and threat model: [SECURITY.md](../../SECURITY.md) §3.

## Setup (once)

From the lab's root:

```bash
sudo tools/runner/setup_runner.sh     # the only root step
# log out and back in, so your membership in group "runner" applies
tools/runner/sync_runner_tools.sh                       # copies claude + node to /srv/a2b, builds its BCR snapshot
tools/runner/login_runner.sh                            # a person, in a terminal: starts the runner's claude; /login with the same account, then /exit
tools/runner/check_runner.sh --auth
```

**A session that cannot log out and in** (an agent's, a terminal multiplexer's) does not get
the group. There, run every lab command through `tools/runner/with_group.sh`: the first and
third after the root step above, and every later one, for as long as that session lasts.
(`login_runner.sh` is run by a person; it applies the group itself.)

```bash
tools/runner/with_group.sh tools/runner/check_runner.sh --auth
tools/runner/with_group.sh bash       # or one shell that has the group for everything typed in it
```

It applies the group for that one command and changes nothing else about it (arguments, exit
status, PATH). `login_runner.sh` needs a terminal and a person, in any session of theirs.

Run `sync_runner_tools.sh` in a shell where `node --version` and `claude --version` work
(SETUP.md, "Shells that are not interactive"); it refuses otherwise.

`check_runner.sh` must print `check_runner: OK`. With `--auth` it also makes two small calls as the
runner, one with the model your runs will use. It proves both what the runner
can do (claude, node, bazel, go, cmake, reading the BCR snapshot, cooldowns in
force) and what it cannot: read the owner's home, SSH key, gh token, or Claude
credentials; read the lab; list other runs' workspaces or temp dirs; write the
skill, `/srv/a2b`, or its own cooldown configs; use sudo; or inherit the
owner's environment. It also checks that runner processes stay inside the
capped cgroup.

## Running anything as runner

Always use `tools/runner/as_runner.sh <dir> -- <command>`, never raw `sudo -u
runner`. Raw sudo inherits your working directory, and from inside your home
directory that lets the runner read the lab and the skill source by relative path
(SECURITY.md §3).

## Upkeep

- **Between studies:** `tools/runner/sync_runner_tools.sh` picks up a new `claude` or
  `node` if the owner's changed. Both are conditions of a study, so it is not run inside
  one; it refuses a client other than the declared version. Versions are recorded in
  `/srv/a2b/VERSIONS`.
- **Inside a study, between targets and never between the two arms of a pair:**
  `tools/runner/sync_runner_tools.sh --snapshot-only` refreshes the runner's BCR snapshot,
  which preflight refuses once it is older than 30 days (RUNBOOK.md, STUDIES.md section 4).

## Undo, completely

The runner, and what setup did as root for it:

```bash
sudo rm /etc/sudoers.d/a2b-runner
sudo apparmor_parser -R /etc/apparmor.d/a2b-private-tmp && sudo rm /etc/apparmor.d/a2b-private-tmp   # if setup installed it
sudo gpasswd -d "$USER" runner
sudo userdel -r runner        # removes /home/runner, including its workspaces and Claude login
sudo rm -rf /srv/a2b
```

What setup changed in your own account (SETUP.md, steps 5 and 6). The first two commands delete
only the lines the lab wrote, and leave the rest of both files as they are:

```bash
sed -i '/^min-release-age *=/d' ~/.npmrc
sed -i -e '/^# Supply-chain cooldown (any2bazel-lab SECURITY.md)/d' -e '/^# snapshot >= [0-9]* days old\. Refresh: /d' -e '/^common --registry=file:.*\/\.cache\/bcr-snapshot$/d' ~/.bazelrc
rm -rf ~/.cache/bcr-snapshot                                  # the registry snapshot that line pointed at
systemctl --user stop a2b.slice
rm ~/.config/systemd/user/a2b.slice && systemctl --user daemon-reload     # the caps on all runs together
```

If you had set `min-release-age` in `~/.npmrc` yourself before setup, setup changed its value and
this removes the line: put yours back. The system packages and toolchains of SETUP.md's steps 1 and
2 are ordinary software, and nothing here removes them. Your records root is yours to keep.
