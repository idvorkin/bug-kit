# What's new finds a change's story, and says when it can't

[#221](https://github.com/idvorkin/bug-kit/issues/221), bead bug-pmpn. Stories
[032 and 039](../../stories/04-whats-new.md).

## Summary

A change was listed only when its commit named a story in its title or message, or through an issue. Commits that name
a bead, or nothing, were dropped without a word, so a build full of changes could say "nothing new". The stories
already record which commits and beads are theirs. What's new now reads that, so past changes appear without rewriting
history, and a check names a change that would still go unmentioned.

## Goals

- Every change a person can see in the app is in the feed, in words written for them.
- A forgotten change is named before it is merged or installed.

## Non-goals

- A build that fails because of What's new: the build phase still never does.
- A perfect sentence for every old commit.

## Which story, and whose words

The first of these that applies:

1. The commit's own `Whats-New: <words>` line: those words, when the commit reaches a story by any way below.
   `Whats-New: none`, with or without a reason after it: not listed.
2. A story named in the title: as before (its Summary for "Story NNN: …", otherwise the commit's words).
3. Stories whose Status line names this commit first. It built them, so each is a line, in its Summary.
   When its message also names an older story, that story gets a line in the commit's own words.
4. A story named in the message or through an issue, one whose Status names the commit later, or one that lists the
   commit's bead: one line, in the commit's own words. A fix to an old story has to say what changed; the Summary
   would only describe the story again.

How these lines are grouped, and which are folded together, is in
[the later design](2026-12-23-whats-new-rows-design.md#the-parts); a merge's own title gives no line there. Within a
change, the Summary of a story it builds is kept whatever fixes follow, also over a fix's `Whats-New:` words, which the
change's row says (bug-qnld).

When changes share a story's one line, a Summary has it before `Whats-New:` words, and those before a commit's own
title; of two alike, the newer. The other change, whichever came first, goes under another story that names it and has
no line; with none free it takes the line of a change it comes before in that order, which moves by the same rule, else
it is folded into the line that is there. A limit: a line is not moved to make room for a change that does not come
before it, even when that change reaches only that story.

Markdown marks around words (`*Other*`) are left out, since the feed is shown as plain text.

**Left out:** commits typed `test`, `docs`, `refactor`, `chore`, `build`, `ci` or `style`, even when they name a story;
reverts, unless they carry words of their own; stories in a file the app names as tooling; commits that touch only
paths the app excludes; a title about tests that only a bead ties to a story.

**A commit that is not in history** (named in a Status line before a rebase or a squash merge) is passed over. The
change is then found through its title, message, issue or bead, and the check names it when none of them does.

## The check

- It judges a change, not a commit: a branch as a whole, or each merge of a range. One line speaks for its branch, so
  review fixes and small follow-ups ask for nothing.
- It fails when a commit that changes the app needs a line and no commit of the change gives one. The commits left out
  above need none, with two exceptions: a revert, since taking something away can be seen too, and a title about tests
  that only a bead ties to a story, since the title may be wrong. Merges, the gate's `no-mistakes(...)` commits and
  Status notes need none either, but a merge with a story number in its own title does when nothing it brought gives a
  line.
- When no commit of a change to the app gives a line, a commit with words in a `Whats-New:` line fails the check too,
  whatever its type or story, a merge or an empty commit as well (bug-f3uz). Only the gate's own commits are left out of
  this.
- `Whats-New: none` in any commit of the change answers for it. An empty commit can say it, so nothing is rewritten.
- It has three answers: fine, would go unmentioned, can't tell. The app decides what "can't tell" means for it.

It belongs in an app's tests and deploy recipe. It is not in the build phase: a developer's build of half-done work,
or one from a source archive, must not fail over a sentence.

## Acceptance criteria

The scenarios of stories 032 and 039.
