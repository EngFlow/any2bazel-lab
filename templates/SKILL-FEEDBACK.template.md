# Proposed changes to the skill

Copy this file to `SKILL-FEEDBACK.md` in your records root. One entry per proposal, numbered P1, P2, ...
and never renumbered. [FEEDBACK.md](../FEEDBACK.md) in the tools repository says what an entry should
carry and what to do before sending one upstream.

Each heading ends with the findings the proposal rests on, as `[F1]` or `[F1, F3]`, and nothing else:
a run number or a document section is not a finding. If the evidence has not been written up as a
finding in `FINDINGS.md`, write it up first. `tools/validate_runs.py` checks both rules.

Say at the top of the file which commit of the skill the proposals are against, and what they rest on
in total (how many runs, on how many projects, of what sizes), so that a reader can weigh them.

An entry, indented here so that the validator does not read the example as a proposal:


    ## P1 — What should change, in a few words · high | medium | low · [F1]

    What the skill says or does now, quoted, at the commit you ran.

    What happened in runs, with counts: how many runs, of how many where it could have happened, on which
    projects.

    **Suggestion:** the words or the code you would write.

    **Cost:** what following it would cost an agent or a build, and whether you measured that.

    **Status:** proposed | implemented on a branch (commit) | run (which runs, and what they showed) |
    sent upstream (link) | merged | withdrawn (why).
