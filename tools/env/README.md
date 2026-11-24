# Build environments (per-target rootless containers)

**Why.** Each target builds in its own environment, and its package list is committed with it. On
a shared host, every package installed for one project changes other projects' builds: staging
the first lab's second study on the host needed seven rounds of `sudo apt install`, and
`libvdpau-dev` from a build-dep set broke plugdata's link.

**What runs in them.** Probes, reference builds, inner runs and the judge. A run or a reference
store is registered to an image in an owner-private registry. `tools/runner/as_runner.sh` reads
the registry before it switches to the runner, and runs the command inside that image; a
directory with no registered image runs on the host. The agent may install packages inside its
container: what it installed is committed as the run's final image, which the judge's
verification builds use, and the reference keeps the untouched target image. (The tools' comments
call inner runs and the judge in containers "stage 2"; stage 1 was probes and reference builds.)

## Pieces

| file | does |
|---|---|
| `build_base.sh [--snapshot ID]` | mmdebstrap (unshare mode, as runner) builds Ubuntu 24.04 from **snapshot.ubuntu.com** at a date ≥ 7 days old (default: 8 days ago), with apt inside pinned to the same snapshot. Imports it as `localhost/a2b-base:noble-<ID>`, tagged `:current`, and records it in `conditions/base-images.tsv` in the records root. No registry pulls. |
| `build_target_image.sh --study DIR --name N …` | a target's image: the base plus its packages. Writes the `Containerfile`, `packages.txt` and `image.json` into `<study>/envs/<name>/` |
| `validate_target_image.sh --study DIR <name> <url> <commit> [cmake args]` | clone, submodules, a full configure, build and ctest inside the image, before a run number exists |
| `a2b-in-env IMAGE WORKDIR -- CMD` | runs CMD as container root (runner on the host). WORKDIR is bind-mounted at the same path, so logs and `compile_commands.json` match a host build. |
| `a2b-run-env [--keep NAME] IMAGE -- CMD` | runs CMD for a run or a reference inside its image, with `/home/runner` mounted at the same path. Called by `as_runner.sh`, never directly |
| `registry.sh` | the owner-private registry (`~/.local/share/a2b-envs`): which image a run or a reference uses. The runner can't read or write it |
| `finalize_run_env.sh runs/NNN-slug` | after a run (its `launch.sh` calls it): commits the agent's container as `localhost/a2b-run-NNN:final`, registers it as the run's image, and writes `run/environment.json` with the packages the agent added, removed or changed |
| `a2b-podman ...` | podman with the lab's storage and configuration |
| `containers.conf` | `cgroups = "disabled"`: container processes stay in the caller's cgroup, so `run_capped.sh` caps and accounts them |
| `install_env_tools.sh` | installs `a2b-in-env`, `a2b-run-env`, `a2b-podman` and `containers.conf` into `/srv/a2b` and creates runner's storage, without sudo |

**Probe with an environment:**

```
tools/probe/probe_cmake.sh --name gdal --url ... --container localhost/a2b-base:current --packages "libproj-dev ..."
```

The probe builds a per-probe image, `FROM base` plus the packages. It runs
prepare, configure, build and measure inside that image, and records:
- the `Containerfile`
- the image id
- the image's full package list (`packages.txt`)
- `environment` in `probe.json`

The clone still happens on the host, as runner.

**The environment is what its package list says, nothing more.** The first lab checked this by
building in containers what it had built on its host, at the same commits. jansson gave the same
34 TUs and 215 passing tests, with its files owned by runner on the host and the build's CPU
accounted in the run's cgroup. plugdata, whose link had failed on the host, built with only the
apt list from its CI workflow (2,617 TUs). GDAL built 1,554 TUs against the host's 1,575, because
only its core dependencies were listed, so fewer optional drivers.

## Layout and permissions

- **Storage:** `/srv/a2b/containers/runner/` (0711, runner). Its parent
  `/srv/a2b/containers` is 3771, owner-owned with group runner.
- **Why not `/home/runner/t`:** rootless podman makes every parent of its
  storage traversable for the mapped uids (e.g. apt's `_apt` sandbox user). It
  can't do that under the owner-controlled `/home/runner/t`, which failed with
  `chmod /home/runner/t/...: operation not permitted`. Runner's home stays 0750.
- **The container's root** is runner on the host. Other container uids map to
  runner's subuid range 165536–231071.

## Known limits

- **Images are machine-local.** The durable record is the Containerfile,
  `packages.txt`, the base snapshot id and `conditions/base-images.tsv` in the records root.
- **The snapshot is a cooldown for apt only.** Downloads a project or agent
  makes (FetchContent, pip, vcpkg) are outside it.
- **Containers mount `/home/runner`,** so a run would see whatever earlier work left there.
  `tools/runner/runner_home.sh` holds the home to a baseline, which a launch checks
  ([SECURITY.md](../../SECURITY.md), "The runner's shared home, and what a container sees").
- **Warnings:** podman prints session-bus and lingering warnings when run
  through `as_runner.sh`; they're expected.
