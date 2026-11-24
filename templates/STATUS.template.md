# Status of the lab on this machine

> Kept by the outer agent, for the operator and for whichever session takes the work over. Make it
> true before ending a session (the tools' `CLAUDE.md`, "Taking the work over, and leaving it for
> whoever does"). Dates are absolute. Delete this note.

## Waiting on the operator

- <date> · <what you need from them, the exact command or the decision with your proposal, and which
  steps wait on it; where their answer will arrive, and what a resumed session checks first.
  Nothing here: say "nothing">

## Live now

- <run or wave, when it started, its ceiling and when that passes, what to do when it ends. Nothing
  live: say so, with the date and time you checked>

## The state of the machine

- Skill: <installed at `<sha>` | stashed since <time>, for wave <id>>.
- Runner's login: <valid as of <date>, by `tools/preflight.sh`>.
- Dependency snapshot: <commit>, <N> days old on <date>; <frozen for study <name> | refresh due>.
- Setup: <each step of SETUP.md with the number of its check in `verification/`; the workarounds in
  force; every line of `lab.local.conf` that is not the default, since that file is in no repository>.
- True only of the session that wrote this: <its shell lacks a group, it runs commands through a
  wrapper, ...; a successor checks these and does not assume them>.

## The study in hand

- <study directory>: <pre-registration frozen at commit `<sha>` | being drafted>.
- Runs: <which are complete, judged, in holding; which are scaffolded and not launched; which were
  abandoned and why>.
- Next step: <the next command, and what must be true first>.
- What I was about to do, and what I decided not to do and why: <...>.
- Decisions pending, and amendments made: <each with its date>.

## Notes for whoever takes over

- <anything not in the records that the next session needs: a workaround in use, a check that is
  flaky on this machine, a ruling the operator gave in conversation and where it is now recorded>
