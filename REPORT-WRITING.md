# Writing a report the lab can stand behind

> For whoever writes up a study's results for readers outside the lab. That is usually the outer
> agent, which proposes this method when a write-up begins; an operator who writes their own report
> can follow it too. It is a method and not a tool: nothing in this repository implements it, and
> each report needs its own scripts, build step and charts, written for its own study.
> [COLD-READER-REVIEW.md](COLD-READER-REVIEW.md) describes one of its steps in detail.

## Writing with clarity and precision

Write from your report's future readers' perspective. They're not deeply familiar with the multiple
valid means of interpreting your data, or the history of changes you made to your experiment's
policies. You want them to learn the most important true results that your experiment supports, so
help them get there with as few distractions as possible. Decide on a single way of interpreting
your data before writing your report, ideally even before running the experiment.

For your sake, systematize and automate that interpretation by writing scripts that derive all
quantitative facts that go into the report from your experimental data. This strategy eliminates an
entire category of mistakes that would result from writing numbers down first and then changing or
correcting calculation techniques afterwards.

## The recipe

Follow these steps in order.

1. **Write the interpretation down as a short list of decisions, and have the operator approve
   it.**

   Each decision fixes one thing about how the report reads the records: which runs count, which
   measure answers each family of questions, where each category's boundary lies, how a run with no
   build scores. Beside each decision, write what it leaves out. That is what a reader may ask
   about, and what an appendix may hold. A study's pre-registration settles most of these before
   the runs ([STUDIES.md](STUDIES.md)); what remains is whatever the runs raised that it did not
   foresee. The interpretation is the operator's to approve. Bring every later question about it
   to the operator too, with your recommendation.

2. **Write the script that derives every quantity the report may state.**

   The script reads the records, applies each decision in one marked place, and writes one file of
   facts. A decision that is applied in one place cannot be applied differently in two sections,
   and changing it changes every number that depends on it.

   For each aggregate, such as a tally of wins or an average, the script fixes the population and
   the rule for ties, and the sentence that reports the aggregate states both. If small differences
   should not count as "more", it fixes the tolerance as well. One tally in the first lab counted
   every pair in which one arm had no figure as a win for the other arm, and nothing in the
   sentence said so.

3. **Make the build fill in the numbers, and fail on a typed one.**

   The report's source is a template, and the build fills each number in from the facts file.
   Have the build fail on any digit in the prose that is not an identifier (the id of a run or a
   finding, a section number, a date, a hash), and on any number written inside one of the
   template's expressions apart from a formatting argument. Have it also list the numbers spelled
   as words ("two", "nine"), and read the list: the ones that carry data should be rendered too.

   When the first lab checked a hand-written report against its records, almost every statement
   that did not hold was in hand-typed prose, and almost none were in tables generated from the
   records.

4. **Write the report.**

   - The body states the one interpretation and no other. Even a correct qualification ("before
     the amendment the tally was…") asks the reader to hold two readings at once. At most one
     alternative goes in an appendix, kept apart from the body.
   - When a number holds for some of the runs, the sentence names which.
   - A word that claims generality, such as "typically" or "tends to", needs more than one run
     behind it.
   - The build cannot render what a measure means, who found what, or when a correction was made.
     Write these from the records, and cite them. A definition can be wrong in a way that is easy
     to miss: "each disagreement is an error", when the comparison is not symmetric; "a cause is
     one decision", when a cause can gather several decisions of one kind.
   - A statement about a person, a role or an intention needs a source. Ask the operator about
     facts about the operator.

5. **Draw the figures from the same facts file.**

   They then carry the same guarantee as the prose. Render each figure and look at it before you
   call it done, and expect each to need a layout pass. The build's check reads prose and does not
   read a string passed inside a template expression, such as a caption: keep captions free of
   numbers, or render them.

6. **Have two kinds of reviewer read it.**

   - A **cold reader** gets only the document and a stated audience
     ([COLD-READER-REVIEW.md](COLD-READER-REVIEW.md)). It finds what the document fails to teach
     in reading order, and the contradictions a careful outsider will notice. In the first lab, a
     cold reader found a report's most important omission: it did not say that its main instrument
     was the skill's own comparison script, which the agents in one arm had run repeatedly while
     they worked.
   - A **fact-checker** gets the records and the list of decisions. It finds what the records
     contradict. A different model from the writer's is worth having.

   Each finds problems the other mostly does not. A reviewer of figures gets the rendered images,
   not the code that draws them.

7. **Check each finding against the records, then fix.**

   A reviewer can be right about the problem and wrong about the fix. Reread the records before
   you write the fix as well: a sentence reworded from memory is a new claim, and it can replace a
   correct statement with a wrong one.

8. **Review again after you revise.**

   Revised text is new text. Give the revised document to a cold reader that was not shown the
   earlier findings, and have the changed passages fact-checked. Check and fix what they find as in
   step 7, and go around again until what a round finds is small and local.

## Conditions you may meet

- **The records lack something a decision needs.** Get the data, and do not soften the decision.
  If that means judging old runs again under new rules, first validate the re-judging on runs
  whose results under those rules you already have.
- **A run cannot be brought under the interpretation.** Say so in the report, and limit what the
  run is used for.
- **The study's rules changed while it ran.** Amendments, re-judging and errata leave the records
  layered in time, and a sentence written from memory quotes whichever layer was current when its
  writer last looked. Make the layer one of the decisions in step 1, normally the rules as they
  finally stood, and have the script read only that layer. The history of the rules belongs in the
  study's own records, or in the appendix.
- **A category's boundary moved during the study.** Its name then has two meanings. Define it once
  in the report, with the boundary the interpretation uses, and check every sentence that uses the
  name against that definition.
- **Writing the report exposes a flaw in a measure.** Stating one interpretation brings such flaws
  into the open. Two kinds turned up in the first lab: a count whose unit differed from project to
  project ([STUDIES.md](STUDIES.md), section 8, lesson 5), and a change the measure could not see
  (a migration that switched assertions off left the command comparison unchanged). Fix the
  measure, and do not explain around it. A measure found wrong gets a dated amendment and the
  corrected headline, with the old result kept beside it and the direction of the change stated.
  Say whether the amendment was adopted before or after its effect was known. Readers will not
  credit adherence to a procedure if the claims do not match what happened.
- **Two facts have the same value.** A sentence can then render one where it means the other, and
  the build cannot tell. In one report of the first lab, the number of pairs and the number of
  runs a check had been validated on were both 14, and a sentence used the wrong one. When you
  reread, read each number against the name of the fact it is rendered from.
- **A document about the report states numbers.** A review summary or a cover note with
  hand-typed counts is as likely to be wrong as a hand-typed report. Render its numbers, or check
  each one.
- **Automatic placement makes a figure's labels collide.** Place them by hand. That is layout and
  not data, so it does not weaken the guarantee.
- **You want to know whether the rounds of review are converging.** Compare rounds only where the
  same kind of reviewer had the same brief, by the share of statements with problems. Findings
  from differently briefed reviewers do not compare.
- **The report follows a spelling or style convention.** Settle it with the operator once, and
  apply it to the templates and the chart code as well, because they emit text too.

## Last resorts

- **A report was written by hand, and each review finds about as much as the last.** More editing
  will not change that. First sort the findings by where they landed: generated text or hand-typed,
  which section, which kind of error. If most are in hand-typed text, and come from numbers quoted
  without their conditions, start again at step 1. When you reach step 4, write anew from an
  outline: keep the earlier draft's structure, cut what the decisions make irrelevant, and write
  the text again. Editing in place carries the old conditions forward sentence by sentence.
