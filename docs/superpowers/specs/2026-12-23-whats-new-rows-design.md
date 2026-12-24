# What's new: what you can do now, then one row per change

Bead bug-hya4. Stories [100, 101 and 102](../../stories/04-whats-new.md).

## Summary

What's new lists one line per story. A day that merges ten changes can show fifty lines, which is a wall on a phone,
and a line made from a commit seldom says what the reader can now do. A day now starts with two to five plain lines
that whoever rolls out the build wrote for the reader. Under them is one row per change, closed, which opens to its
parts. Small fixes share one row.

## Goals

- The top of the list answers "what can I do now?" in words written for that question.
- A day reads at a glance: about as many rows as larger changes that arrived.
- Every part listed today is still there, one tap away.

## Non-goals

- Making the lines at the top by machine.
- New words for old commits, or a list that overrides them.
- A build that fails, or waits, because nobody wrote the lines.

## The lines at the top

They live in the app's repository, one small text file per roll-out: `docs/whats-new/2026-10-06.md`. The name is the
day it is for. A second roll-out that day is `2026-10-06-2.md`. Each line of the file is one line in the app, with or
without a `- ` in front; empty lines and headings are left out.

    - Share several photos at once, up to eight.
    - Search finds a recipe by what is in it.
    - The timer rings with the screen locked.

- The file is merged before the build, so the build carries it. Nothing else has to be changed.
- The lines stand at the top of their day, above that day's rows, with the latest roll-out's first.
- The home screen's line says the first of them, and a dismissed home row comes back for new ones.
- Updates shows a newer build's lines above its changes, so the reader sees what installing brings.
- **When there are none**, the day has just its rows, as if the feature did not exist.
- Two to five lines is advice. The build says so in its log when a file has more or fewer, and shows them all.
- A file whose name is no date is left out, and the build's log names it.

## The rows

A change is a merged pull request, with every commit its merge brought. A commit made straight on the main branch is
a change of its own, and so is each commit in a build from an unmerged branch.

Where main was merged into the branch, or into itself by a pull, main's changes and the branch's own commits each keep
their row and their day, and that merge has none. Such a merge is known by git's own title for it: "Merge branch
'main'", with or without "of <url>" or "into <branch>", or "Merge remote-tracking branch 'origin/main'", for any remote,
and the same with `master`. **A limit:** under any other title it is one change, with everything it brought.

A change belongs to the day it arrived, which is the day of its merge, even when its commits are older. Days are newest
first, and so are the changes in a day.

- **A change with several parts** is a closed row: its words, "8 parts" under them, and the sign that it opens. A tap
  opens it in place and shows the parts, each with its story's number and its link. Another tap closes it. Nothing
  is open to begin with.
- **A change with one part** is a plain row that opens its story, with the sign that it leaves the app. It has no
  story number: that says nothing to the reader, and the tap leads there.
- **A report this build fixed** is named on the closed row too, and under the part that fixed it.
- **Updates** lists a newer build's changes the same way, one line per change with its number of parts. It does not
  open there: that list is for deciding whether to install.

VoiceOver reads the row's words, its number of parts, and whether it is open. Words wrap at every text size and are
never cut.

## Small fixes

A change is a small fix when it built no story and nobody gave it a `Whats-New:` line: all it did was change what
existing stories already describe. A change that builds a story is one with a commit, or a merge, that is the first on
that story's Status line, or a commit whose title starts with "Story 012:". A story named in brackets, or a Status line
that names the commit later, does not make it one.

A day's small fixes share one row, **Fixes**, with their number under it ("7 fixes"). It is the day's last row, is
closed like the others, and opens to each fix in the words of its commit. A fix that deserves a row of its own gets one
with a `Whats-New:` line.

## The parts

Parts are the lines What's new had before: one per story, in the words chosen by
[the earlier design](2026-12-23-whats-new-finds-the-story-design.md). Within a change they stand in the order they were
made, so what the change set out to do comes before the fixes that followed. One story gives one part per change.

Two changes on one day that say the same words for the same story are one row, the newer, as long as that row, or a tap
on it, shows those words. A newer row that says its `Whats-New:` words and does not open hides its part's, so the older
change keeps its row (bug-v9g3). A change with its own
`Whats-New:` words keeps its row and all its parts. When only some of an older change's parts are said again, it keeps
its row with the others, and the part whose words the row says.

## A row's words

The first of these that applies:

1. A `Whats-New: <words>` line, the merge's own before one of its commits', the newest first.
2. The part for the story the merge names, in its title or its message. (GitHub puts the pull request's title there.)
3. The first part, since a change starts with what it set out to do.

The merge's own title, the pull request's title and the branch's name are never shown. If nothing but those exists,
the change has no part, so it has no row, and [the check](2026-12-23-whats-new-finds-the-story-design.md#the-check)
names it before it ships.

**The check warns** when a larger change has several parts and no `Whats-New:` line: it says which words the row will
show and how to give better ones. It still passes, since the change is in the list either way. It also says when a
change will be under Fixes.

## Older feeds

A feed from an older build, or one made where the history can't be read, has no changes to group by: each line is a row
of its own. An app with an older BugKit reads a new feed and shows every part as a line, as before, without the lines
at the top.

A home row that was dismissed comes back once, after the update that brings this in.

## Acceptance

- A day with a file of three lines shows them first; the same day without the file shows only its rows.
- A day of ten merged pull requests holding fifty stories shows ten rows, or fewer where some are small fixes or have
  nothing to show.
- Every line the old list had is in some row. It is in one row only, unless an older change that day keeps its row and
  needs the part again ([the parts](#the-parts)).
- A closed row, opened, shows its parts; each part opens its story. A plain row opens its story.
- No story number shows until a row is opened.
- The largest text size cuts no words.
- VoiceOver says that a row opens and how many parts it has.
- A feed from an older build shows a row for each line.
