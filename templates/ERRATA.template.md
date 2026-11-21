# Errata

Copy this file to `ERRATA.md` in your records root. It indexes every correction made to a record:
a run's results, a finding, a study's document, a report. Each correction is also marked in place,
where the wrong statement stood. This file is the index, so that a reader can see how often the
records have been wrong, and where, without reading the commit history.

Rules:

- One entry per correction, numbered E1, E2, ... in the order the entries are added, not by the date
  of the original error.
- An entry gives the date, the records that were wrong, what was wrong, how it was found, the
  evidence (`[ran V0123]` or a path), and its status: *fixed* (the records are corrected) or
  *pending* (the error is known and the fix is not yet made).
- The marker left in place names the entry, for example `[corrected YYYY-MM-DD: ERRATA E7]`.
- Never delete an entry. If a correction is itself wrong, add an entry that says so.
- A correction to a number that a study's verdict was computed from says whether the verdict
  changes.

No tool reads this file. `tools/validate_runs.py` does not check that a marker names an entry that
exists, or that an entry's records carry a marker, so check both by hand when you add one.

<!-- An entry:

### E1: What was wrong, in a few words · YYYY-MM-DD · fixed

- **Wrong in:** the files and sections that carried the wrong statement.
- **What was wrong:** the statement, and what is true instead, with the numbers.
- **Found by:** who or what found it, and how.
- **Evidence:** `[ran V0123]`, or the path of the record that shows it.
- **Fixed:** what was changed, and where the markers are. For a *pending* entry, what remains.
-->

---

## Entries
