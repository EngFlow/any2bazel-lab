# Cold-reader review: finding the terminology a document never explains

> For the outer agent. Your operator does not need to read this. Propose the review to them
> whenever a document is about to go to readers outside the lab, and run it when they agree.

A technique for reviewing any document this project produces for an outside audience — a
report, a results write-up, a proposal. It exists because **the people who can judge whether a
document is correct are exactly the people who cannot judge whether it is readable.**

The operator proposed it, and it was validated the same night on the first lab's intermediate
report. The evidence that it works is in "Does it actually find anything?" below. The technique
is recorded here so that it can be used again without anyone having to remember it.

## The problem

Everyone who has worked on a document for hours has lost the ability to see its jargon. The
failure is not that the terms are defined nowhere, since a glossary usually exists. The failure
is that a reader meets them **in an order that defeats the document**. A term appears in the
table of contents, appears again in the first section heading, and is defined 170 lines later.

The operator's two examples from the intermediate report, both of which the report's writer and the agent
coordinating the review, who wrote this file, had read past many times:

- *"The phase B pairs at a glance"* — in the contents, then as the heading of section 1.1.
  Nothing before either place says what a phase is or what makes two runs a pair.
- *"S02"* — in the same two places, with no introduction.

## The technique

1. **Spawn a fresh-context agent.** It must not be the writer, and must not inherit the writer's
   context.
2. **Give it only the document.** Never the repository. This is the whole technique: an agent
   that reads the source material to "understand the context" acquires precisely the knowledge
   whose absence is being measured, and its review becomes worthless. Say so explicitly in its
   brief, because reading the sources is otherwise the obviously diligent thing to do.
3. **Tell it who the audience is, in both directions.** List what the reader certainly knows and
   must not be explained (for this project: Bazel, CMake, aquery, translation units, toolchains,
   hermeticity, CTest, moc), and what counts as project vocabulary worth flagging. Without the
   first list you get "you never define what Bazel is" from readers who are trying to help.
4. **Ask for a linear read**, in order, stopping at each term it cannot understand *from what it
   has already read*. Forbid skipping ahead to find the definition: the question is whether the
   document teaches in the order it is read.
5. **Ask for more than a list.** For each item, ask for the exact phrase, where it appears, what
   the reader guessed it meant, what they actually needed, and what would fix it — a gloss, a
   reordering, or a rename.
6. **Collaborate on the fixes.** The writer knows what each term must remain precise about. The
   reader knows where a term arrives unexplained. Not every flag deserves a gloss.
7. **Thank the reader**, then **repeat once with a second fresh agent** on the revised document,
   without showing it the first reader's findings.

## The test to give the reader

Not *"is this term unfamiliar"* but:

> **Is this term load-bearing at the moment I first meet it, and could I carry on correctly
> without understanding it?**

A term used once in passing and explained two paragraphs later is usually fine. A term in a
section heading that the reader must understand to know what the section is about is not. This
test keeps the exercise from making a technical document explain too much. A technical reader
is allowed to carry some terms.

## Why the second pass is not optional

The second pass is where this technique is worth the most, and the reason is not "in case the
first reader missed something".

**The first round's repairs relocate the problem before they remove it.** On the intermediate
report, the fix after the first reader's pass was a compressed term list placed before the
summary. The second reader then found that *that list itself* rested on two mechanisms defined
230 lines later. Every headline number in the report is read through that list. That gap did not
exist before the first fix. Neither the writer nor the first reader could have seen it.

Expect the second pass to be smaller and to contain at least one item of this second-order kind.
A third pass on the *same* document is probably not worth it.

## A third pass IS worth it when the document has grown — scoped, but read whole

"A third pass is probably not worth it" was written after two passes on a finished document. It was
then tested when a large new result (a replicate, and the finding that came out of it) was written
into a report that had already had two passes. The new material had never been read cold. A third
pass scoped to it returned **23 items**, which is more than the second pass's 19.

The scoping rule that made it work: **give the reader the whole document, and ask them to report only
on the new sections plus anything earlier that the new material broke.** The findings are about reading
order, so a reader who starts at the new section cannot tell you whether a term was established before
it. What you are scoping is what the reader *reports on*, never what the reader *reads*.

## Name the terms you cannot judge yourself

The generic instruction — flag what you cannot understand — finds terms the writer never noticed. It
is weaker on terms the writer *has* noticed and is unsure about, because a reader who meets a defined
term tends to accept it and move on.

So name them. On the third pass the brief called out two words by name. The result was the same for
both, and would not have come from the generic prompt: **each held at first meeting and failed later.**

- *"weight"* (a parity error count as a weight on a cause) was read correctly where it was defined.
  Further in, the reader found it stretched three ways. Among them, it was used to mean an arm's
  *total*, which is not a weight on a cause at all and is the exact usage the ruling behind the word
  was meant to stop.
- *"replicate"* was clear at first meeting, then found used at two different strengths for two
  different things, with its *verb* form used for the opposite sense.

**A term that survives its own definition can still fail everywhere else it appears**, and only a
reader told to watch it will follow it that far.

## What this is actually good for, which is more than readability

This file introduced the technique as a way to find undefined jargon. Three passes in, the reviewer
also caught **three factual claims the artifacts did not support**. The report's writer had the whole
repository, and the reviewer had only the document. Each time, the document said something the
reviewer could check against another part of the document, and the other part disagreed:

- a mechanism attributed to the wrong cause, where the repository's own earlier finding said the
  measurement ran the other way;
- a "28 of 28" that a later section contradicted with "22 of 28";
- an omitted third item in a list of three, which was the largest of them.

All three were corrected at the source after being re-measured. **The reviewer is not a proofreader;
it is the only participant reading the document as a whole with no stake in its conclusions.** Brief
it to report contradictions between sections as well as terms it cannot understand. That is nearly
free, and on this evidence it is where the expensive findings come from.

## Does it actually find anything?

On the intermediate report (a ~540 KB single-file technical report, thirteen sections):

| pass | items | character |
|---|---|---|
| first | **55** | four terms never defined anywhere; two names carrying two meanings each; ~15 project terms used 170 lines before the glossary; one reader carried a **wrong** reading of a classification for 800 lines because its defining sentence sat in a late section |
| second | **19**, of which **3 new** | including the second-order gap described above; two senses of "target" (the project vs a Bazel target); and the term list belonging *before* the contents rather than after, since headings are the first vocabulary a reader meets |
| third, scoped to material added after the first two | **23**, plus two named-term reports and **three factual errors** | the document had grown by a major result; see "A third pass IS worth it" above |

The writer's own judgment afterwards was that the report was better rather than over-explained.
The writer declined two of the readers' suggestions: renaming entries away from the names the
repository uses, and dropping a word from file names. Its grounds were that agreeing with the
file a reader will open matters more than a cleaner document. **That kind of refusal is a sign
the technique is being used well rather than obeyed.**

## Practical notes

- Give the reader a **flattened, readable copy** of the rendered document, not the source. For
  the first lab's reports a small script made this copy from the report's build. It is not in
  this repository; write one for your own document. It should produce the page as a reader meets
  it. Keep any such generator in sync with the build, or a reader will report problems in text
  nobody will ship.
- Number the items and keep them in reading order, because the findings are about reading order.
- The reader's "what I guessed it meant" is often more useful than the flag itself: a wrong guess
  that survives for hundreds of lines is a worse defect than an unfamiliar word.
- This is cheap. Two passes cost a fraction of writing the document, and they run unattended.

## When to use it

Any document leaving this project for readers who did not build it. It is **not** for internal
records — the findings log, run records and the runbook are written for people who have the context,
and glossing them would be noise.

## If the document renders, check it rendered — a static check is not a check

After three cold-reader passes there were two independent static link audits, the coordinating
agent's and the writer's. Both reported that every internal link resolved. The report was then served over HTTP
and read from the **live DOM**. It had **five broken links**.

They were invisible for a structural reason worth remembering. The links are built by the page's own
script at render time, so they are not in the file as `href="#..."`. A grep sees 148 link targets, all
resolving, while the rendered page has 665 links across 168 distinct link targets. One broken link
pointed at `#case-mysql-server` where the section's anchor is `#case-mysql`. Four pointed at case
sections for projects (the lab's targets) that have no case section at all.

**The check that works** takes two minutes. Serve the directory (`python3 -m http.server`), open
the page, and run this in the console:

    [...document.querySelectorAll('a[href^="#"]')]
      .map(a => a.getAttribute('href').slice(1))
      .filter(id => id && !document.getElementById(id))

Also look for empty tables (a `tbody tr` count of zero) and for any console errors. Force a reload
after rebuilding. A cached copy will report the old result, which it did here before the fix was
believed.

**The fix belongs in the generator, not the data.** The page now resolves each case link against the
live DOM and emits plain text when no such section exists, so the links and the sections cannot drift
apart again.
