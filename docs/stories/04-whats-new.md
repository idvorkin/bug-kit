# What's new

Part of the [BugKit stories](README.md). What's new was built in Context Grabber's native app first, as CG story 148. The reporting dialog and What's new are two halves of one loop: problems go to the developer, and what changed comes back to the person who reported them.

---

### User Story 030:

- **Summary:** What's new, by day, written by the build itself
- **From:** CG story 148 (#165), f3d2758
- **Status:**
  - `WhatsNew.build`, `WhatsNew.stories` and `WhatsNew.commits(fromLog:)` are verified on the host by `WhatsNewTests`:
    - by local day, newest first, one line per story per day when the history is not given (with it, [story 100](#user-story-100));
    - bookkeeping commits dropped;
    - summaries taken from the stories;
    - the log text parsed.
  - `scripts/whats-new.sh` ran against a real checkout on 2026-10-10.

#### Use Case:
- **As someone** who installs a new build most days
- **I want to** see what each recent day's builds changed, in plain words, newest first
- **so that** I remember what to try, and nobody has to keep a list up to date

#### Acceptance Criteria:
- **Scenario:** The list by day
- **Given:** the last thirty days hold story commits on several days, some with status follow-ups and merges
- **When:** I open *What's new*
- **Then:**
  - I see one section per day, newest first;
  - each change is a row that says what changed; one with several parts says how many and opens to them, each with its story and issue ([story 100](#user-story-100));
  - there are no status or merge lines;
  - the log has `ui` open_whats_new with the days, rows and changes.

- **Scenario:** Nothing to show
- **Given:** a build made without the project's history, or with no story change in thirty days
- **Then:** the feed is empty, there is no home row, and the list says there is nothing new, with no error

---

### User Story 031:

- **Summary:** A change opens its story
- **From:** CG #232 (5227ba9)
- **Status:** `WhatsNew.stories(fromMarkdown:file:baseURL:)` with `WhatsNewView`.
  - Verified on the host by `eachStoryLinksToItsHeading` and `bugKitsOwnStoriesParse`.
  - The view is verified by typecheck.

#### Use Case:
- **As someone** reading a change I do not understand
- **I want to** tap it and read its story
- **so that** I know what to try and what it should do

#### Acceptance Criteria:
- **Scenario:** A tap
- **Given:** the build passed `--base-url https://github.com/<owner>/<repo>/blob/main/docs/stories/`
- **When:** I tap a row with one part, or a part of an opened row
- **Then:** its story opens at its own heading (`#user-story-NNN`), and the log has `ui` open_story with the story and the address

---

### User Story 032:

- **Summary:** A commit that names its story only in its message, or through its issue or bead, or that only its story names, still shows
- **From:** CG #246 (6b1d0aa)
- **Issues:** [#221](https://github.com/idvorkin/bug-kit/issues/221), bug-pmpn, bug-qnld
- **Status:** `WhatsNew.parse(subject:body:issueStories:)` with `issueStories(fromMarkdown:)`. Verified on the host by `aSubjectWithoutAStoryFindsItInTheMessageOrThroughItsIssue`. Its words as a plain sentence ([#217](https://github.com/idvorkin/bug-kit/issues/217), bug-m0v): host `aCommitPrefixIsNotShown`, `aTrailingBeadIDIsNotShown` and `aBracketWithABeadIDGivesOnlyItsIssue`; `scripts/whats-new.sh` on six apps' real histories, 2026-12-21, before the rule for a bracket that mixes bead ids with issues or stories was added. Through the story's own commits and beads (#221), and which words stay when changes share a story's line (bug-qnld): host `WhatsNewStoryTests`, `aRowWithAFixsWordsStillOpensToTheStoryItBuilt` and `scripts/tests/test_whats_new.py`; [spec](../superpowers/specs/2026-12-23-whats-new-finds-the-story-design.md).

#### Use Case:
- **As a** developer who wrote a plain subject and named the story in the body, or only a bead, or nothing
- **I want to** have the change listed anyway
- **so that** What's new does not depend on one commit-subject style

#### Acceptance Criteria:
- **Scenario:** The story in the message
- **Given:** a commit "Cockpit: Back in the footer" whose message says "Story 200."
- **Then:** it is listed under story 200 in its own words

- **Scenario:** Through its issue
- **Given:** a commit "a stale retry no longer ends a call (#198)", where a story's Issues line lists #198
- **Then:** it is listed under that story

- **Scenario:** In a plain sentence (#217)
- **Given:** a commit "fix(chat): a sent message reads sent (bead my-app-slpk)" that belongs to a story
- **Then:** the home row, the list and Updates say "A sent message reads sent": no commit prefix, no bead id
- **And given:** a commit that is already plain, "Chat: the caret follows spoken words"
- **Then:** its words are unchanged
- **And given:** a commit of that story that ends in "(my-app-slpk, #142)", an issue beside the bead id
- **Then:** the whole bracket is left out, and the change's issue is #142

- **Scenario:** Through the bead (#221)
- **Given:** a commit "Recipes: search as I type (my-app-k3f9)", where a story's Issues or Status line lists `my-app-k3f9`
- **Then:** it is listed under that story as "Recipes: search as I type"

- **Scenario:** Through the story's own commit list (#221)
- **Given:** a commit that names nothing, and a story whose Status line names it
- **Then:** when it is the first commit the Status names, the change reads as the story's Summary, since that commit built the story; a commit that built several stories gives a line for each
- **And:** when it is a later commit of the story, the change reads in its own words
- **And given:** a fix to that story in the change that built it
- **Then:** there is one line, the Summary
- **And given:** that fix has a "Whats-New: Search as you type" line (bug-qnld)
- **Then:** the change's row says "Search as you type" and the story's part is still the Summary
- **And given:** two changes that share a story's one line
- **Then:** a Summary has it before "Whats-New:" words, and those before a commit's own title; of two alike, the newer. The other goes under another story that names it and has no line, when there is one
- **And given:** a fix to that story in a later change the same day
- **Then:** the story's row keeps the Summary, the fix is under *Fixes* in its own words ([story 102](#user-story-102)), and a dismissed home row comes back for it

- **Scenario:** The Status names a commit that is not in history (#221)
- **Given:** a rebase or a squash merge replaced the commit
- **Then:** that name is passed over, and the change is found through its title, message, issue or bead

- **Scenario:** The Status names a commit by an id made only of digits, or only of letters
- **Given:** a Status line that says "implemented in 82175502"
- **Then:** the feed and both forms of `--check` count it when a full commit id in the repository starts with 82175502, even if the commit is older than the feed or the change being checked
- **And given:** a number or a word that is no commit there, such as "20261006", the number of a CI run or "defaced"
- **Then:** it is not taken for a commit, and the commit named after it still counts as the first

- **Scenario:** Tests, docs and tooling (#221)
- **Given:** a commit typed `test:`, `docs:`, `refactor:`, `chore:`, `build:`, `ci:` or `style:`, one whose story is in a file passed as `--tooling`, or one that touches only paths the app left out
- **Then:** it is not listed, and never takes the feature's line for the day

- **Scenario:** The commit's own answer (#221)
- **Given:** a commit of a story whose message has a line "Whats-New: Recipes open twice as fast"
- **Then:** the change reads in those words; with "Whats-New: none" it is not listed

---

### User Story 039:

- **Summary:** A change to the app that What's new would not mention is named before it ships
- **From:** [#221](https://github.com/idvorkin/bug-kit/issues/221)
- **Issues:** bug-pmpn, bug-f3uz, bug-h77c
- **Status:** `whats-new.sh --check` and `WhatsNew.verdict`; verified on the host by `WhatsNewStoryTests` (the check) and `scripts/tests/test_whats_new.py` (a throwaway repository, both directions). Each app adds it to its own test and deploy recipes.

#### Use Case:
- **As a** developer about to merge or install
- **I want to** be told when a change gives no line in What's new
- **so that** a build never says "nothing new" when something is

#### Acceptance Criteria:
- **Scenario:** A branch that would go unmentioned
- **Given:** a branch that changes the app, and none of its commits reaches a story
- **When:** I run `whats-new.sh --check main..HEAD`
- **Then:** it fails, names the commits, and says how to fix it

- **Scenario:** One line is enough
- **Given:** a branch whose follow-up commits name nothing, while one commit gives a line
- **Then:** it passes and prints the lines What's new will show

- **Scenario:** Nothing to see
- **Given:** a branch of tests, docs or tooling only, or one with "Whats-New: none" in any commit's message, an empty commit added later included
- **Then:** it passes, and says which of the two it was

- **Scenario:** Words nobody would see (bug-f3uz)
- **Given:** a branch that gives no line, while one of its commits, a `refactor:` or an empty one say, has a "Whats-New: Recipes open faster" line
- **Then:** it fails and names that commit, since somebody wrote that there is something to see

- **Scenario:** A merge with a title of its own (bug-h77c)
- **Given:** a branch of tests only, merged as "Quieter checks (#9)"
- **Then:** it passes, as it does under git's own title; a commit in the branch that needs a line is still named
- **And given:** a merge with a story number in its own title, over commits that give no line
- **Then:** it fails and names the merge, since the list never shows a merge's title

- **Scenario:** Before an install
- **Given:** several merges since the last installed build
- **When:** I run it with `--each-merge` over that range
- **Then:** each merge is judged on its own, so a merge with a line does not hide one without

- **Scenario:** It cannot tell
- **Given:** no git history, a commit that is not there, or no compiler
- **Then:** it exits 3 and says it did not check; the build phase never runs the check, and still never fails a build

---

### User Story 100:

- **Summary:** A long day in What's new is one row per change, and a row opens to its parts
- **Status:** `WhatsNew.build(commits:from:history:)`, `WhatsNewChange` and `WhatsNewView`. Verified on the host by `WhatsNewRowsTests` and `scripts/tests/test_whats_new.py`; on a simulator (iPhone 17, iOS 27.3, 2026-12-23) with made-up feeds: closed, opened and closed again, the largest text size, a feed from an older build, and the row's accessibility element saying its number of parts and whether it is open. `BugKitUpdatesView` lists the same rows there. On watchOS, which has no `DisclosureGroup`, the row is a button that opens in place; that is only compiled, not run. Nobody has listened to VoiceOver read them (bug-r0kw)
- **Issues:** bug-hya4, bug-v9g3
- **Spec:** [What you can do now, then one row per change](../superpowers/specs/2026-12-23-whats-new-rows-design.md)

#### Use Case:
- **As someone** who installs a build that brought ten changes
- **I want to** see ten rows, and open the ones I care about
- **so that** I can read the day on a phone

#### Acceptance Criteria:
- **Scenario:** A day of merged pull requests
- **Given:** a day on which three pull requests were merged: one built eight stories, one built two, one fixed one
- **When:** I open *What's new*
- **Then:** the day has three rows, the newest merge first, all closed; two say how many parts they have; the third is under *Fixes* ([story 102](#user-story-102))

- **Scenario:** Opening a row
- **Given:** the row with eight parts
- **When:** I tap it
- **Then:** it opens in place to eight parts in the order they were made; each says its story and opens it; the log has `ui` open_change with the number of parts

- **Scenario:** What a row says
- **Given:** a pull request whose merge or commits have a "Whats-New: Share several photos at once" line
- **Then:** the row says those words
- **And:** without such a line it says the part for the story the merge names, else the first part; never a branch's name or a pull request's title

- **Scenario:** Several parts and no words for them all
- **Given:** a branch whose commits give two parts, and none has a "Whats-New:" line
- **When:** its tests run `whats-new.sh --check`
- **Then:** the check passes with a warning: the words the row will show, and how to give better ones

- **Scenario:** A pull request that took two days
- **Given:** its commits are from Monday and it was merged on Tuesday
- **Then:** it is one row, on Tuesday

- **Scenario:** Two pull requests built on one story in a day (bug-v9g3)
- **Given:** both commits say "Story 012: …", so both parts say the story's Summary
- **When:** the newer one has a "Whats-New: Search as you type" line and no other part, so its row shows only that
- **Then:** the day has two rows, "Search as you type" and the Summary; no change's words are missing from the day
- **And:** when the newer row says the Summary itself, or opens to it, the two are one row

- **Scenario:** With VoiceOver, or at the largest text size
- **Then:** VoiceOver says the row's words, its number of parts, and whether it is open; no words are cut

- **Scenario:** A feed without changes
- **Given:** a feed from an older build
- **Then:** each line is a row of its own

---

### User Story 101:

- **Summary:** What's new starts with a few plain lines on what I can do now
- **Status:** `WhatsNewNote`, `WhatsNew.build(…notes:)`, `scripts/whats-new.sh`, `BugKitNewerBuild.notes`. Verified on the host by `WhatsNewRowsTests` and `scripts/tests/test_whats_new.py`; on a simulator (iPhone 17, iOS 27.3, 2026-12-23) with a made-up feed, at the standard and the largest text size, and in `BugKitUpdatesView`
- **Issues:** bug-hya4
- **Spec:** [What you can do now, then one row per change](../superpowers/specs/2026-12-23-whats-new-rows-design.md)

#### Use Case:
- **As someone** who opens a new build with a minute to spare
- **I want to** read two to five lines, written for me, on what I can now do
- **so that** I know what to try without reading what each commit did

#### Acceptance Criteria:
- **Scenario:** Lines for this build
- **Given:** `docs/whats-new/2026-10-06.md` holds three lines, merged before the build
- **When:** I open *What's new*
- **Then:** Oct 6 starts with those three lines, above its rows; the home screen's line says the first of them

- **Scenario:** Nobody wrote any
- **Given:** no file for the day
- **Then:** the day has just its rows, and the build neither fails nor warns

- **Scenario:** A second build the same day
- **Given:** `2026-10-06-2.md` as well
- **Then:** its lines come first; a home row I had dismissed comes back

- **Scenario:** Before installing
- **Given:** *Updates* lists a newer build that carries lines mine doesn't
- **Then:** its lines are above its changes

---

### User Story 102:

- **Summary:** A day's small fixes share one row in What's new
- **Status:** `WhatsNewItem.fix` and `WhatsNewChange.rows`. Verified on the host by `WhatsNewRowsTests`; on a simulator (iPhone 17, iOS 27.3, 2026-12-23) with a made-up feed: closed, then opened
- **Issues:** bug-hya4
- **Spec:** [What you can do now, then one row per change](../superpowers/specs/2026-12-23-whats-new-rows-design.md)

#### Use Case:
- **As someone** reading a day of changes
- **I want to** see the small fixes as one row
- **so that** the larger changes stand out, and I can still open the fixes

#### Acceptance Criteria:
- **Scenario:** Three fixes and a feature
- **Given:** a day with one change that built a story and three that only changed what stories already describe
- **When:** I open *What's new*
- **Then:** the feature has its row, and below it *Fixes* says "3 fixes" and opens to the three, each in its own words, with its story

- **Scenario:** A fix worth its own row
- **Given:** one of the fixes has a "Whats-New:" line
- **Then:** it is a row of its own, in those words

---

### User Story 033:

- **Summary:** Dismissed with its ✕, kept in settings
- **From:** CG story 148 (adfed5a, `WhatsNewSeenUITests`)
- **Status:**
  - `WhatsNewSeen` and `WhatsNewRow`. Verified on the host by `theSeenStoreHidesTheRowUntilSomethingNewer` and `homeRowGoesOnceSeenAndComesBackForSomethingNewer`.
  - The row is verified by typecheck. On iOS its ✕ is a 44×44 pt touch target, verified in the simulator by `whatsNewDismissIsATouchSizedTarget` (#35).

#### Use Case:
- **As someone** who has read what is new
- **I want to** hide the home row until there is something newer, but still reach the list
- **so that** the home screen holds what I open, and nothing nags

#### Acceptance Criteria:
- **Scenario:** The ✕
- **Given:** the home screen shows *What's new · Oct 5 — …*
- **When:** I open it and come back, then tap its ✕, then relaunch
- **Then:**
  - opening leaves the row;
  - the ✕ removes it, and the relaunch does not bring it back until a build with a newer change;
  - the app's settings still open the list;
  - the log has `ui` dismiss_whats_new.

### User Story 034:

- **Summary:** "Fixed in this build" shows the person their own report, under the change that fixed it
- **From:** BugKit review 2026-10-26 (V1)
- **Status:** `WhatsNewTests` covers it on the host (closing keywords, issue markers, the feed, the device match); typecheck in CI. A device check is still owed: a build with `--fixed-reports` after a `Fixes #N` commit.

#### Use Case:
- **As someone** who shook the phone to report a problem
- **I want to** see, in the build that fixes it, my own words and the day I reported it
- **so that** reporting has a visible consequence, and I know what to try again

#### Acceptance Criteria:
- **Scenario:** A fix for my report
- **Given:** the build phase runs `whats-new.sh --fixed-reports`, and a commit in the window says `Fixes #12`, where issue #12 carries my report's `<!-- bug-id:… -->` marker
- **When:** I open What's new on the device that made the report
- **Then:**
  - the change shows "Fixed in this build: “<my note's first line>” (<the day I reported it>)";
  - the home row reads "What's new · Fixed in this build: “<my note>”", for the build that fixed it only: whether or not I dismissed the row, a later build's row names its own newest change unless it fixed another of my reports (`WhatsNewSeen.fixedEarlier`, `testAFixFromAnEarlierBuildIsNotHeadlinedAgain`);
  - `ui` open_whats_new logs `fixed_reports`;
  - another device, without that report, shows the change as usual;
  - nothing leaves the device: the match is against its own `bugs.jsonl`.

- **Scenario:** No `gh`
- **Given:** `gh` is missing, signed out or offline, or takes over 20 seconds
- **Then:** the feed is built without fixed reports and the build does not fail

### User Story 035:

- **Summary:** Updates: this build against the Cockpit's builds, Install the newest, and what each newer build changed
- **From:** [#151](https://github.com/idvorkin/bug-kit/issues/151)
- **Status:**
  - `BugKitUpdates` (Foundation: the Cockpit's build list, this build's commit, the comparison and each newer build's own changes) and `BugKitUpdatesView` / `BugKitUpdatesLink` (SwiftUI). Verified on the host by `UpdatesTests`; the view by typecheck.
  - Checked against the live Cockpit's `/builds/index.json` (2026-11-30): its builds decode; the newest build reads up to date; an older one reads one newer build and its stories; a commit not on the Cockpit reads not listed; no commit reads can't compare.
  - Lists main's builds only, ordered by build number (bug-e2b): see story 036's "Only main's builds".
  - Still to do: a device check (one app behind, one up to date) once an app adopts it.
  - About merged into the page, opt-in: `BugKitUpdatesPage` (its title, order and row) verified on the host by `UpdatesWithAboutTests`; the page and its row looked at in the simulator (behind, offline, with and without About), the banner by typecheck.
  - The facts for one Build entry per app: one rule for which build is newer, the newest build remembered after the banner is closed, the entry's words, and the built date. Host: `UpdateMonitorTests` (`closingTheBannerKeepsTheRowSaying415IsReady`, `rowBannerAndPageNameTheSameBuild`), `BugKitAboutTests`, `test_release_scripts.py`.
  - One Build entry on iPhone and iPad: `BugKitBuildEntry`, `BugKitBuildLink`, `BugKitBuildView` and `.bugKitUpdates(_:)`. Order, folding and words on the host: `BuildEntryTests`. On a simulator (iPhone, 2027-01-01) with a sample app: a newer build waiting, the newest installed, ahead of the Cockpit, offline, busy with a caution, a refused install and the largest text size; the newest build's Install is found by its identifier on both pages. Still to do: a device check once an app adopts it.
  - Updates and the Build page say Engine where they said Cockpit; the log keeps Cockpit, and a reason taken from it is shown with Engine. Host: `UpdatesTests` (`noCockpitOrAFailedReadIsCantReachNeverACrash`), `UpdateMonitorTests` (`upToDateNamesTheNewestBuildOnlyWhenItIsThisOne`, `aFailedCheckCountsAndKeepsTheRememberedOffer`).

#### Use Case:
- **As someone** who installs my own apps' builds over the air from the Cockpit
- **I want to** see from inside the app whether it is the newest build, install the newest with one tap, and read what each newer build changed
- **so that** I know what I'm missing and can pick a build up without going to the /builds page

#### Acceptance Criteria:
- **Scenario:** Up to date
- **Given:** the Cockpit lists this build's commit, and no build newer than this one by story 036's rule
- **When:** I open Updates (from the app's settings, next to About)
- **Then:** it says "Up to date", or "There is nothing newer to install" when a higher main build lacks a link or commit, with this build's version, build number and commit
- **And:** it calls this build the newest on the Cockpit only when it is; otherwise (a newer one has no install link, or this commit is listed again under another number) it says the Cockpit has nothing newer to install than this build

- **Scenario:** Behind
- **Given:** the Cockpit lists N builds of this app newer than this one
- **Then:**
  - it says "N newer builds are on the Engine" (or "A newer build…"), noting that the Cockpit keeps one build a day for a week, so the count is of kept builds, not commits; and an Install button for the newest build;
  - each newer build is listed, newest first, with its version, build, commit and date, and the changes it added: the stories in its bundled What's new that are neither in this build's own What's new nor in the next older build on the list;
  - each newer build can be installed from its row.

- **Scenario:** This build isn't on the Cockpit
- **Given:** no listed build has this build's commit (a local build, or one older than the page keeps)
- **Then:** it says so, and lists every build the Cockpit has, newest first, with Install ("Go back to N" for an older one)

- **Scenario:** No commit to compare
- **Given:** this build's Info.plist names no commit, or a listed build has no `sha` (its ipa named none)
- **Then:**
  - a build with no commit is never counted as newer: it is left out of the newer builds, and where every build is listed (this build not on the Cockpit, or no commit to compare) it shows "Commit unknown";
  - when this build names no commit, Updates compares by number where possible. If it can't tell which builds are newer it says so. It lists all the builds with Install where available

- **Scenario:** The app names its Cockpit by a setting
- **Given:** an app that sets only `BugKitCockpitURL` in its Info.plist (its Cockpit's http or https address) and shows the settings-only Updates row
- **When:** I open its settings
- **Then:**
  - the Updates row is there and checks that Cockpit, for this app's own bundle id, with no other code in the app;
  - an app without the setting (absent, blank, an unexpanded build setting, or not an http/https address) shows no Updates row at all, rather than a row that can only say "Can't reach the Engine"

- **Scenario:** One page for About and Updates
- **Given:** an app that gives its Updates row and its banner its About
- **When:** I open that row, or the banner's *What's new*
- **Then:**
  - the page is *About and updates*: whether a newer build waits, with Install, comes first, then the newer builds, and About's rows (name, version, commit, repository, the app's own) last, shown whether or not the Cockpit answers;
  - an app that names no Cockpit by its setting still has a row that opens About alone;
  - an app that gives no About keeps *Updates* as it was

- **Scenario:** One Build entry on iPhone and iPad
- **Given:** an app that shows BugKit's one Build entry in place of About, Updates and What's new
- **When:** I look at its row
- **Then:** it says "Build 412", or "Build 412 · 415 is ready" in the app's tint while a newer build waits, also after I closed the banner
- **And when:** I open it, or the banner's *What's new*
- **Then:** the page is "Build 412" and has, in order:
  - this build's version, number and built date (without a stamp, the matching commit and number's Cockpit date for a clean build, otherwise "Unknown"), also when the Cockpit doesn't list it;
  - "Build 415 is ready" with Install, and beside it the app's caution, what an install waits for and any install problem; with nothing newer "You have the newest", or "There is nothing newer to install" when a higher main build lacks a link or commit;
  - what's new: all that was added since my build; with nothing newer my build's latest day; "Everything new this month" opens the full list;
  - Details, closed until I tap it: commit, repository, the app's own rows, the other builds the Cockpit keeps with their Install, and licences
- **And given:** the Cockpit can't be reached
- **Then:** the second part is the copyable error with Retry, and the rest of the page still shows
- **And given:** the app names no Cockpit by its setting
- **Then:** the page has this build, what's new and Details only

- **Scenario:** This build is newer than all the Cockpit has
- **Given:** I run build 8614, which the Cockpit doesn't list, and its highest is 8587
- **When:** I open the Build page or Updates
- **Then:** it says "You have the newest", no button is called *Install the newest*, and the one for 8587 says "Go back to 8587"
- **And given:** it can't be told which is newer (no build number to compare, and this commit isn't listed)
- **Then:** it says so, and calls none the newest

- **Scenario:** The row, the banner and the page name the same build
- **Given:** the row says 415 is ready
- **When:** I open the page and the Cockpit has 416 by then
- **Then:** the page offers 416, and so do the row and the banner from then on

- **Scenario:** Only branch builds, or this is one (bug-0fb)
- **Given:** the Cockpit lists builds of this app but none of main's, or this build is one it lists as a branch's
- **When:** I open Updates
- **Then:** it says the Cockpit has only branch builds of this app (not "no builds"), or that this is a branch build and Updates offers main's builds only (not "isn't on the Engine")

- **Scenario:** No Cockpit, or it can't be read
- **Given:** the app passes its Cockpit address to the Updates row itself and has none, or (with either form of the row) the read fails or returns something unreadable
- **Then:** it says "Can't reach the Engine" with a copyable error (the address, the reason), never a wall of errors, and Retry tries again; nothing is filed automatically, since being offline is expected

- **Scenario:** A build with local changes
- **Given:** this build's commit ends in -dirty, or the Cockpit lists a build as `dirty: true` (it strips the "-dirty" from `sha`)
- **Then:** a clean listed build of the same commit counts as this build, and Updates notes that this build includes local changes; a dirty listed build is not main's, so Updates neither lists nor offers it (bug-e2b)

### User Story 036:

- **Summary:** The app checks the Cockpit by itself and a small banner offers a newer build: "Build N is ready: What's new · Install"
- **From:** every app should check the Cockpit for a newer build and offer to install it over the web; spec [2026-12-14-automatic-update-check-design.md](../superpowers/specs/2026-12-14-automatic-update-check-design.md); bead bug-kkt
- **Issues:** bug-cz4 (Install did nothing on the phone)
- **Status:**
  - `BugKitUpdateMonitor` (Foundation: the throttle, the offer rule, dismissal, the log) and `.bugKitUpdates(…)` (the banner, iOS; nothing elsewhere). Verified on the host by `UpdateMonitorTests` (macOS, so the modifier's no-op off iOS compiles); the banner by typecheck (generic iOS, watchOS and Mac Catalyst builds). Merged in [3fa41bd](https://github.com/idvorkin/bug-kit/commit/3fa41bd) (#190), released as v0.4.13; CI's Swift 6 iOS and watchOS compile passed. A remembered offer must be main's, and Updates names branch-only and branch builds (bug-0fb): host `UpdateMonitorTests`. Only main's builds, one order (bug-e2b): `CockpitBuild.isMain` (the Cockpit's `channel`, else the name), `builds(for:in:)` by build number; the uploaders' `-branch` mark; host `UpdateMonitorTests`, `UpdatesTests`, `test_ota_upload.py`, `test_release_scripts.py`. Still to do: a device check once an app with two published builds adopts it.
  - Install, judged (bug-cz4): `BugKitInstallOutcome` and `BugKitUpdates.buildsPage` (Foundation), `BugKitInstallTracker` (iOS: SwiftUI `openURL` with its result, the app resigning active as the prompt). Verified on the host by `UpdateInstallTests`; the banner and Updates by typecheck (Swift 6, iOS app and app extension). Still to do: the device check, the first `install_open`/`install_prompt` from a phone, which also shows whether the install alert makes the app resign active.

#### Use Case:
- **As someone** who installs my own apps' builds over the air from the Cockpit
- **I want** each app to notice by itself that a newer build is on the Cockpit and offer it in one tap
- **so that** I run the newest build without remembering to open Updates

#### Acceptance Criteria:
- **Scenario:** A newer build is offered
- **Given:** an app that names its Cockpit, and the Cockpit lists a build of this app's bundle id with a higher build number than this one
- **When:** the app launches, or comes back to the foreground
- **Then:** a banner at the top says "Build N is ready" with What's new (opens Updates, or the Build page of an app with one Build entry), Install (opens the build's install link, so iOS asks and installs over the web) and a close button

- **Scenario:** Install does nothing (bug-cz4)
- **Given:** I tap Install, on the banner or in Updates
- **When:** iOS refuses the install link
- **Then:** a copyable error under the banner (or at the top of Updates) names the link and the refusal, is not filed automatically, and the Cockpit's builds page opens in Safari
- **And when:** iOS takes the link but the app is still in front a few seconds later (no install prompt)
- **Then:** the same copyable error says no prompt appeared, with *Install from Safari*, which opens the builds page
- **And:** every tap logs `install_open` with the link and whether iOS took it, then `install_prompt` with whether the app left the foreground (a tap that supersedes another's wait logs the earlier one first)

- **Scenario:** Checked at most every 30 minutes
- **Given:** a check for this Cockpit and bundle ID ran, whatever its outcome (one cancelled before its answer doesn't count), less than 30 minutes ago
- **When:** the app comes back to the foreground, or another window opens
- **Then:** it doesn't check again, and the banner it last found (if any) still shows, across a relaunch too
- **And:** another Cockpit or bundle ID starts without that offer, confirmation or throttle. An earlier request finishing after a later answer leaves the page and the remembered answer alone.

- **Scenario:** Dismissed per build
- **Given:** I closed the banner for build N
- **When:** a later check finds build N again, or the app relaunches
- **Then:** no banner; once a build with another commit and a higher number is listed, the banner offers it
- **And:** the app still knows that build N waits while it runs the same commit and number or can compare N as higher

- **Scenario:** Only a truly newer build
- **Given:** the newest-sorting build on the Cockpit is an older build re-published later, or this build was installed by cable and is ahead of every listed build
- **Then:** no banner; a build whose number is not above this one's is never offered, and this build's own commit never is
- **And given:** this build has aged off the Cockpit (not listed) and the listed builds have higher numbers
- **Then:** the highest-numbered listed build is offered

- **Scenario:** Only main's builds (bug-e2b)
- **Given:** the Cockpit also lists a branch build (named `-branch` or `-dirty`, or with a channel other than `main`) with a higher build number than main's newest
- **Then:** neither the banner nor Updates offers or lists it; both name the same newest main build, ordered by build number, not by when its file was last written; a branch build an older version of the app remembered as its offer isn't shown either (bug-0fb)

- **Scenario:** Build numbers that can't be compared
- **Given:** this build or the listed ones have no whole-number build number
- **Then:** only a build Updates lists as newer than this one (its commit is listed) is offered, the newest

- **Scenario:** No Cockpit, or it can't be reached
- **Given:** the app names no Cockpit
- **Then:** no check, no banner, nothing logged
- **And given:** the check fails or the answer is unreadable
- **Then:** nothing on screen; the session log has one event with the reason and the address (the copyable error Updates shows when opened)

- **Scenario:** Every check is logged
- **When:** a check runs
- **Then:** one `updates` event names its trigger (launch, foreground, background), its outcome and the build offered; showing, opening What's new, Install and closing the banner are logged too

- **Scenario:** One line to adopt
- **Given:** an app with BugKit
- **When:** it adds `.bugKitUpdates(logger:)` (Cockpit from `BugKitCockpitURL`) or `.bugKitUpdates(cockpit:logger:)` to its root view
- **Then:** it compiles for iOS, macOS and watchOS and checks on iOS only

### User Story 037:

- **Summary:** Optionally, a notification when a newer build lands while the app is in the background
- **From:** the same request; spec [2026-12-14-automatic-update-check-design.md](../superpowers/specs/2026-12-14-automatic-update-check-design.md); bead bug-kkt
- **Status:**
  - `BugKitUpdateMonitor.backgroundCheck` (which build to announce, once) verified on the host by `UpdateMonitorTests`; the refresh scheduling and the notification by typecheck. Merged in [3fa41bd](https://github.com/idvorkin/bug-kit/commit/3fa41bd) (#190), v0.4.13; no app turns it on yet. Still to do: a device check (background refresh time is iOS's to give).

#### Use Case:
- **As someone** who leaves an app in the background for days
- **I want** an optional notification when a newer build of it reaches the Cockpit
- **so that** I can pick it up without opening the app first

#### Acceptance Criteria:
- **Scenario:** Off by default
- **Given:** an app that adopted story 036 and didn't turn notifications on
- **Then:** it never asks for notification permission and never schedules background work

- **Scenario:** Announced once
- **Given:** the app turned them on and added its background-refresh setting, and iOS gives it background time
- **When:** the Cockpit lists a newer build (story 036's rule) that I haven't dismissed and that wasn't announced before
- **Then:** one local notification, "Build N of <app> is ready"; tapping it opens the app, where the banner offers it; the same build is never announced twice

### User Story 103:

- **Summary:** An app says when it is busy, and no update offers, asks or installs then
- **From:** apps that install their own updates; bead bug-4wqy
- **Status:**
  - `BugKitBusy`, `BugKitBusyMark` and `.bugKitBusy(_:)`; the banner, Updates and the background notification obey it; `NoteDictation` and the report dialog's note mark themselves. Verified on the host by `BusyTests`, `UpdateMonitorTests` and `NoteDictationTests`. On an iPhone simulator (iOS 27.3, 2026-12-29): the modifier in a real window, and a sample app whose draft hid the banner, turned Install in Updates off and gave both back. Still to do: a real call or recording, with the first app that marks one.

#### Use Case:
- **As someone** on a call, recording, timing something or halfway through writing
- **I want** the app to keep its new version to itself until I am done
- **so that** an update never costs me what I was doing

#### Acceptance Criteria:
- **Scenario:** Busy, then done
- **Given:** the iOS banner offers build N
- **When:** a call, a recording or a timer starts, or something is written but not sent or not saved
- **Then:** the banner goes; in Updates, Install and Install from Safari are off and a line says what it waits for, while an install error stays copyable; no notification is posted
- **And when:** the last of them is over
- **Then:** the banner is back

- **Scenario:** What was busy goes away
- **Given:** a screen or a model that marked itself busy
- **When:** it is gone without saying so
- **Then:** it no longer counts; a screen that is only covered by another still does

- **Scenario:** BugKit's own work
- **Given:** a dictation is on, or the report dialog holds a note that isn't logged yet
- **Then:** the app is busy, without the app saying so

### User Story 104:

- **Summary:** iOS's install question opens by itself, once per build, when an idle app is opened
- **From:** apps that install their own updates; bead bug-4wqy
- **Status:**
  - `BugKitUpdateMonitor.takeQuestion`, `BugKitOpening` and `.bugKitUpdates(asksOnOpen:)`, off by default. The rules are verified on the host by `UpdateMonitorTests`. On an iPhone simulator (iOS 27.3, 2026-12-29) a sample app opened the install link by itself once, not again after a relaunch, and not while a draft was written; brought back from the background once the draft was gone, it did. iOS took the link, but the simulator shows no install question. Still to do: iOS's own question on a real device, with the first app that turns it on.
  - A question held back because the app was busy for a moment comes in the same opening, and an app whose first view appears when it is already in front is asked too (bug-sked): `UpdateQuestionTests`, with the real modifier in a window on a simulator.

#### Use Case:
- **As someone** whose builds are tested before I am offered them
- **I want** iOS to ask me to install a new one when I open the app
- **so that** updating is one tap and I needn't look for a button

#### Acceptance Criteria:
- **Scenario:** Off until the app turns it on
- **Given:** an app that adopted story 036 and didn't turn this on
- **Then:** the banner is all it shows

- **Scenario:** Once per build
- **Given:** the app turned it on, and the Cockpit serves a newer build
- **When:** I launch the app, or bring it back from the background, and it isn't busy
- **Then:** iOS's question opens by itself
- **And when:** I tap Cancel
- **Then:** the banner stays, and the question doesn't open by itself for that build again, also after a relaunch; a later build asks once

- **Scenario:** Already answered
- **Given:** I closed the build's banner, or tapped Install
- **Then:** the question doesn't open by itself for that build

- **Scenario:** Busy when opened
- **Given:** the app is busy (story 103) when I open it
- **Then:** no question while it is busy
- **And when:** it is idle again within 10 seconds of the opening, such as an app that first has to find out whether something is going on
- **Then:** the question opens then
- **And when:** it is busy for longer
- **Then:** no question in this opening; the next time I open it idle, it asks

- **Scenario:** The first view comes late
- **Given:** the app shows a loading screen first, and the view with the banner when it is already in front
- **Then:** the question opens as at any launch

- **Scenario:** Another window (iPad)
- **Given:** one window is in use
- **When:** a second one opens, goes to the background or comes back
- **Then:** no question: only launching the app, or bringing it back after the whole app was in the background, opens it

- **Scenario:** Never late, never about a build taken back
- **Given:** the Cockpit answers more than 10 seconds after I opened the app, or can't be reached
- **Then:** no question now; it waits for an opening with an answer from the last 30 minutes

- **Scenario:** iOS refuses the link
- **Then:** the copyable error of story 036 shows under the banner, and Safari doesn't open by itself

### User Story 110:

- **Summary:** An app can say what an install costs before it is offered, and I can put it off until I'm done
- **From:** an update that took Exercise Analyzer's watch app away for some minutes at the gym; bead bug-sked
- **Status:**
  - `BugKitInstallCaution`, `caution:` on `.bugKitUpdates(…)`, `BugKitUpdatesLink` and `BugKitUpdatesView`, and `BugKitUpdates.endInstallWait`, off by default. The wait, the once-per-opening rule and the move from one window to another are verified on the host by `UpdateMonitorTests`, the line in Updates by `InstallCautionTests`. On an iPhone simulator (iOS 27.3, 2026-12-31) `InstallCautionTests` and `UpdateQuestionTests` cover the dialog and the banner's place, and a sample app went through the flow: put off, nothing offered after a relaunch, asked again once the wait was over, and *Install now* opened the install link. Still to do: a real device with iOS's own question, with the first app that passes a caution.
  - The banner wrapped the app in a stack (bead bug-heks), and Exercise Analyzer lost the page it opens at launch: shown
    in 0 of 7 launches with the stack, in 10 of 10 without, on an iPhone simulator. The app now moves down by padding as
    high as the banner, which lies on top; `theAppMovesDownBelowACautionsBanner` still covers the banner's place. A
    small app with one `NavigationStack` showed its page either way (8 of 8), so BugKit's own tests may not catch this.
    The padding moves with an animation: without one, 52 points stayed empty under the bar of a page already open
    (`aPageAlreadyOpenStaysRightBelowItsBarWhenACautionsBannerComes`, simulator).
- **Issues:** bead bug-heks

#### Use Case:
- **As someone** whose watch app is gone for some minutes while its iPhone app is replaced
- **I want** to be told before I say yes, and to put the update off until after my workout
- **so that** an update never takes away what I came to use

#### Acceptance Criteria:
- **Scenario:** Off until the app passes one
- **Given:** an app that passes no caution
- **Then:** the banner, iOS's question, the notification and Updates are as stories 035–037 and 104 say

- **Scenario:** Opened with a newer build waiting
- **Given:** the app passes a caution and turned on iOS's question (story 104)
- **When:** I open it
- **Then:**
  - a dialog says "Build N is ready" and the app's sentence, with the later choice as the main button and *Install now*;
  - *Install now* opens iOS's question; the dialog doesn't come back for that build unless I put it off later;
  - a dialog that closed unanswered comes back, within 10 seconds of the opening at once and otherwise at the next one; with several windows only one shows it, and a dialog left open in another window moves to the one in front

- **Scenario:** The banner
- **Then:** it shows the same sentence and the same two choices, next to What's new and the close button
- **And:** the app moves down below it, so its title and first rows aren't covered
- **And:** a page the app opens at launch still shows

- **Scenario:** Put off
- **Given:** I tapped the later choice, in the dialog or on the banner
- **Then:** no banner, no dialog and no notification, also for a newer build and after a relaunch
- **And when:** the app says that what I waited for is over, or the next calendar day begins
- **Then:** the banner is back, and the next opening asks again, even about a build it asked about before

- **Scenario:** Updates
- **Then:** the sentence stands above the Install buttons, which also work while the update is put off

- **Scenario:** Busy
- **Given:** the app is busy (story 103)
- **Then:** nothing is offered; a dialog that is open closes, but never together with a bug report written on top of it

### User Story 105:

- **Summary:** A Mac app says that a newer build is ready, and restarts into it on a press
- **From:** apps that install their own updates; Context Grabber's stories 6005 to 6017; bead bug-skb8
- **Status:**
  - `BugKitMacUpdate`, `BugKitMacUpdater`, `.bugKitMacUpdates(_:)` and `BugKitMacUpdateMenuItem`, for native and Catalyst apps. The rules and the restart's steps are verified on the host by `MacUpdateTests`; CI compiles both kinds of app. On a Mac (macOS 27.3, 2026-12-29), with the helper of story 107 and a native and a Catalyst sample app: each showed the banner for a released build and for a hotfix, and a press restarted each into the new build. Still to do: the question about an open screen, with the first app that adopts it.
  - One Build entry: `BugKitBuildMenuItem`, `BugKitBuildWindow` (Catalyst) and `BugKitMacUpdater.buildMenuItem()` (AppKit). Verified on the host by `MacUpdateTests` (Command-U before the menu was ever opened, and the open window that doesn't stop a restart). On a Mac (macOS 27.3, 2027-01-01) with a native and a Catalyst sample app: Command-U opened the window before the menu was opened, a second press brought it forward, and each app restarted by itself into the newer build with the window open, and with it in the Dock. Still to do: an app built on AppKit's own menu, the largest text sizes and VoiceOver, with the first app that adopts it.

#### Use Case:
- **As someone** with an app open on my Mac all day
- **I want** the app to say when a newer build is ready, and one press to be enough
- **so that** I run the newest build without quitting, downloading or dragging anything

#### Acceptance Criteria:
- **Scenario:** A newer build is in place
- **Given:** the helper (story 107) put build N in the app's place in Applications while the app runs
- **When:** the app comes to the front, or a minute has passed
- **Then:** a banner says "Build N is ready" with *What's new* (of build N), *Restart to update* and a close button, and the app's Build item says it too (an app with the older menu item has *Restart to Update…*)
- **And when:** I close the banner
- **Then:** it stays away for that build, also after a relaunch; the menu item stays, and a later build shows again

- **Scenario:** One Build entry
- **Given:** an app with BugKit's Build item in place of macOS's own About
- **Then:** the item is always there and says "Build 412", or "Build 412 · 415 is ready", also after the banner was closed
- **When:** I choose it, or press Command-U, even before I ever opened the menu
- **Then:** the Build window opens, or comes to the front, with story 035's page: this build's version, number and built date; "Build 415 is ready" with *Restart to update* and what a restart waits for, or "You have the newest"; then what's new; then the details, closed
- **And:** the banner's *What's new* opens the same window
- **And:** the open window never stops the app from restarting, by itself or on a press

- **Scenario:** A hotfix
- **Given:** build N went out before its test round
- **Then:** the banner says "Build N, not fully tested, is ready", until its round has passed

- **Scenario:** An older build is in place
- **Given:** the last version was put back
- **Then:** the banner and Build window say "Build N, an older one, is in place" with *Go back to N*
- **And:** the Build item shows just the running build, "Build 412"

- **Scenario:** A press
- **When:** I press *Restart to update*
- **Then:** the app saves, opens the new build, and quits once that one is open
- **And if:** another build took the place of the one shown before I pressed
- **Then:** it doesn't restart; it shows that build and waits for another press
- **And if:** the build in place changes while the app saves
- **Then:** it cancels that attempt without opening a copy or counting a try, and refreshes the banner
- **And given:** a screen with something half-written is open
- **Then:** it asks before it loses that
- **And given:** the app is busy (story 103)
- **Then:** it doesn't restart, and the banner says what it waits for: "The app can restart once the call ends."

- **Scenario:** The new build doesn't open
- **Then:** the old app keeps running, usable, with a copyable error under the banner

### User Story 106:

- **Summary:** A Mac app restarts into a newer build by itself, only when nobody uses it
- **From:** apps that install their own updates; Context Grabber's stories 6005 to 6017; bead bug-skb8
- **Status:**
  - `BugKitMacUpdate.hold` and `BugKitMacUpdate.restart`. Verified on the host by `MacUpdateTests`, the restart on a clock of the test's own. On a Mac (macOS 27.3, 2026-12-29) a native and a Catalyst sample app that were on a call got no new build; once the call was over, each got it and restarted by itself, behind the other windows as before. The wait was set to one second there. Still to do: the full 10 minutes, with the first app that adopts it.

#### Use Case:
- **As someone** who leaves apps open for days
- **I want** them to move to the newest build while I am away
- **so that** I come back to it, and never lose a call, a recording or a sentence to it

#### Acceptance Criteria:
- **Scenario:** Nobody uses the Mac
- **Given:** a newer build is in place, and nobody has touched the keyboard, mouse or trackpad for 10 minutes
- **When:** the app is not busy and nothing is open over its first screen
- **Then:** it restarts into the newer build, hidden, behind other windows or in front, as it was

- **Scenario:** Never when busy
- **Given:** a call, a recording, a timer, or something unsent or unsaved
- **Then:** it doesn't restart, however long the Mac is untouched

- **Scenario:** In doubt it stays
- **Given:** a screen or dialog is open, the app has no window, several, or one in the Dock, full screen or on another desktop (the Build window doesn't count), or the build in place is not a newer one
- **Then:** it doesn't restart by itself; the banner stays
- **And given:** the app restores its own windows and sets `options.keepsWindows`
- **Then:** the window arrangement alone can allow a restart, subject to the same checks for open screens and busy work

- **Scenario:** Something starts during the restart
- **Given:** the app has begun to restart
- **When:** a call starts or words come in from outside its window
- **Then:** before the new build was opened, the restart is called off; after, the old app quits only once that has ended and is saved

- **Scenario:** A build that doesn't open
- **Then:** it is tried three times by itself, then only on a press

### User Story 107:

- **Summary:** Each Mac fetches the newest tested build of its apps, checks it, puts it in place and keeps the last one
- **From:** apps that install their own updates; Context Grabber's stories 8008 to 8015; bead bug-skb8
- **Status:**
  - `scripts/mac-update.sh` and `Tools/mac-update`. Verified on the host by `scripts/tests/test_mac_update.py`: the real program with small signed apps in a scratch folder, against a stand-in that serves the Cockpit's list. Still to do: with the first app that uses it, see a team-signed run replace the app in Applications and confirm that macOS registers the new copy for relaunch.

#### Use Case:
- **As someone** with the same apps on more than one Mac
- **I want** each Mac to get every build that passed its tests, by itself
- **so that** a build that is ready is in use, and a bad one is one command away from being gone

#### Acceptance Criteria:
- **Scenario:** A released build
- **Given:** the Cockpit offers a build that passed its test round, with a higher number than the installed one
- **When:** the helper's next pass comes
- **Then:** it downloads the package, checks it, swaps it in whole and keeps the version that was there

- **Scenario:** What it refuses
- **Given:** a build signed by another team, of another app, with other entitlements, with a broken signature or another checksum, from another address, with a lower number, or that didn't pass its round and is no hotfix
- **Then:** nothing changes, the log says why, and a refused package isn't fetched again on every pass

- **Scenario:** The app is busy
- **Given:** any running copy of the app is busy (story 103)
- **Then:** nothing is put in its place until a later pass finds every copy idle
- **And if:** a copy starts a timer, a recording or other such work while the helper gets the swap ready
- **Then:** the swap doesn't happen, and the build waits for a later pass
- **And when:** the installed hotfix passes its round
- **Then:** the helper clears the mark even while the app is busy and a newer build waits

- **Scenario:** Going back
- **When:** I run `mac-update.sh back <app>`
- **Then:** the version before is in place again, and the build I left isn't installed again by itself; a newer one is
- **And if:** the last swap stopped with the older version still in `next`
- **Then:** the helper verifies and recovers that version before going back or installing another build

- **Scenario:** Not there yet, or not a real copy
- **Given:** the app isn't in Applications, or is a link to a build folder
- **Then:** the helper leaves it alone: the first install is by hand

### User Story 108:

- **Summary:** A new build is offered only after it passed its app's full test round, and then at once
- **From:** apps that install their own updates; bead bug-6gis
- **Status:**
  - `scripts/test-rounds.py`, run by `scripts/ota-watch.sh`, and `OTA_HOLD` in `scripts/ota-build.sh`. Verified on the host by `scripts/tests/test_test_rounds.py` with a stand-in app and a stand-in Cockpit, and once by hand against the Cockpit's own code in a scratch folder (2026-12-30). No app has a `test-release` recipe yet. Still to do: a real round and a real release, with the first app that gets one.
  - After a cable install, `scripts/ota-upload.sh` publishes no main build of an app with the recipe (bug-0k4o). Verified on the host by `scripts/tests/test_ota_upload.py`, and by a dry run with the real `just` on a scratch clone of Exercise Analyzer (2026-12-30).

#### Use Case:
- **As someone** who uses my own apps every day
- **I want** every build that is ready to come to me by itself, and none that is broken
- **so that** I never wait for someone to place a build, and never install one that wasn't tested

#### Acceptance Criteria:
- **Scenario:** A build that passes
- **Given:** an app with a `test-release` recipe, whose main moved
- **When:** the watcher builds it
- **Then:** the Cockpit gets the build held, and the round runs beside the build on the same commit; when it passes, the build is released, even if main has moved since

- **Scenario:** A build that fails
- **Then:** it is never offered, and one notice names what failed and where the log is
- **And given:** it was already out as a hotfix
- **Then:** one notice for each package that was out says at once that it was taken off the builds page and how to go back

- **Scenario:** Merges during a round
- **Given:** a round runs
- **When:** main moves three times
- **Then:** the round goes on, and one round follows, on the newest build

- **Scenario:** Main moves before a build is made
- **Given:** a build whose round began was put back: its lane was busy, the watcher stopped, or its package went missing
- **When:** main moves
- **Then:** that build is made first, for at most 12 hours, and its round counts; a failed round is told without the build

- **Scenario:** Several apps
- **Then:** one round runs at a time, the shortest first; an app with nothing tested for 12 hours goes before it, and a hotfix that is out before both

- **Scenario:** The watcher or the Mac restarts
- **Then:** a round that went on without the watcher counts; one that was cut off starts again, and the package isn't built again

- **Scenario:** A busy Mac
- **Given:** processor use reaches the [limit for a round](../ops/deploying.md#tested-before-it-is-offered-test-release), or the recipe finds no room (75)
- **Then:** the build stays held and the round is tried again; after 3 hours one notice says why it waits

- **Scenario:** A shaky test
- **Given:** a test passed only when tried again, or could not run
- **Then:** the build is released if nothing else failed, and one notice names the test

- **Scenario:** Nothing can slip out untested
- **Given:** an app pins an older `ota-build.sh`, also with a thread in its own recipe, or its `test-release` is private, or the machine has no Cockpit token
- **Then:** the older one publishes nothing by itself, a private recipe counts like any other, and without a token nothing is built
- **And given:** a clean build of main was installed over a cable
- **Then:** it isn't copied to the builds page; a build of a branch or of uncommitted changes still is, marked as such

### User Story 109:

- **Summary:** A tested build installs itself on my iPhone and iPad at home, with no tap, while I don't use the app
- **From:** apps that install their own updates; bead bug-wt86
- **Status:**
  - `BugKitRunningState`, kept by `BugReporter`, and `scripts/bugkit-device-update.py`. Verified on the host by `RunningStateTests` and, with a stand-in for `devicectl` whose answers are shaped like a real iPhone's, by `scripts/tests/test_device_update.py`. In a simulator a sample app's file was right on screen, off screen and with a recording marked off screen.
  - **No real install with no tap has happened yet.** A trial with a tested build of Larry (`com.idvorkin.grabbernative`) ran for hours against a real iPad. The script found the iPad, read its installed build and its running programs, and left the app alone each time: Larry was running, and that build doesn't write its busy state. When the iPad dropped its connection, the script logged it and asked again at the next pass. The iPad then got the build another way, which ended the trial.
  - Larry seems to run nearly all the time: every pass that got an answer before that found it running. So waiting for it to be closed may never end; it needs a build with a BugKit that writes the busy state, and that first one arrives by hand or while Larry is closed.
  - Still to do: reading that file from a real device, and a real install on an iPhone and an iPad.

#### Use Case:
- **As someone** with the same apps on an iPhone and an iPad
- **I want** the Mac at home to put each build that passed its tests on both
- **so that** I use the newest one without a tap, and never lose a call, a recording or a sentence to it

#### Acceptance Criteria:
- **Scenario:** A released build
- **Given:** the Cockpit offers a build that passed its test round, or a hotfix, with a higher number than the installed one
- **When:** the Mac's next pass comes, the device is paired and in reach, and the app is closed
- **Then:** the build is installed; the app isn't opened

- **Scenario:** The app runs
- **Given:** the app is on screen, or it is off screen and busy (story 103), or it doesn't say
- **Then:** nothing is installed; each later pass tries again
- **And given:** it is off screen and says that it isn't busy
- **Then:** the build is installed

- **Scenario:** Opened while the build is copied
- **Then:** the copy is stopped, the app goes on, and a later pass tries again; opened in the copy's last seconds, the app can still be closed once
- **And given:** the device stops answering during the copy, so nobody knows whether the app was opened
- **Then:** the copy is stopped too, and a later pass tries again

- **Scenario:** A keyboard or a share sheet of the app is in use
- **Then:** the build waits; a widget on the Home Screen doesn't hold it

- **Scenario:** Out of reach
- **Given:** a device is away, or hasn't been unlocked for a while
- **Then:** the other devices get the build, and this one at a later pass

- **Scenario:** An older build put back
- **Given:** I installed an older build over the one that was there
- **Then:** the one I left isn't installed again; a newer one is

- **Scenario:** What it refuses
- **Given:** a build that didn't pass its round and is no hotfix, with a lower number, of another app, with another checksum or from another address, or not made for this device
- **Then:** nothing changes, and the log says why

### User Story 038:

- **Summary:** Every app's main is published to the Cockpit after its merges, so an installed build can offer it
- **From:** every app publishes each merge, never slowing a merge; bead bug-kkt
- **Status:**
  - `scripts/ota-watch.sh`: polls each app's origin/main, waits for main to be quiet (at most 30 minutes, since 2026-12-30), builds it with the app's `just ota` in a worktree of its own, one app at a time and only under a limit for processor use. Verified on the host by `scripts/tests/test_ota_watch.py` (quiet wait, the worktree, no rebuild, a failure kept until main moves, a busy lane retried, one watcher). Still to do: running it on the Mac for every app.
  - [Upload retries and Cockpit delivery](../ops/deploying.md#every-merge-on-builds-ota-watchsh) were verified on the host by `scripts/tests/test_ota_watch.py` with stand-ins for `just`, `ssh`, `scp` and `larry`, one of them running the real `ota-build.sh` under the watcher. Not yet run against a real Cockpit.

#### Use Case:
- **As someone** who installs my apps over the air
- **I want** each app's main on /builds soon after a merge, without anyone remembering to run `just ota`
- **so that** the update banner (story 036) has a newer build to offer, and a merge is never slowed by it

#### Acceptance Criteria:
- **Scenario:** A merge batch is published once
- **Given:** the watcher runs for an app whose main moved, and main has been unchanged for the quiet time (10 minutes)
- **When:** its next pass comes
- **Then:** it runs the app's `just ota` on exactly main's commit, in a checkout of its own (the person's checkout is never touched), and records it; the same commit is not built again

- **Scenario:** Merges that never pause
- **Given:** main keeps moving before the quiet time is over
- **Then:** after 30 minutes the watcher builds the newest commit anyway

- **Scenario:** Not during a merge, not on a busy Mac
- **Given:** main moved less than the quiet time ago, or processor use reaches the [build limit](../ops/deploying.md#every-merge-on-builds-ota-watchsh)
- **Then:** it waits for a later pass; merges themselves never run it

- **Scenario:** Main moves while another app is built
- **Given:** an app later in the list, with or without something to build when the pass began
- **When:** its turn comes
- **Then:** main as it is by then is built, if it is quiet, and doesn't wait for the next pass

- **Scenario:** A failure waits for the next merge
- **Given:** `just ota` fails (78: a signing credential needs a person; or any other failure)
- **Then:** it says why, posts the failure notice if given `--thread`, and doesn't retry that commit until main moves

- **Scenario:** A busy lane is tried again next pass
- **Given:** `just ota` exits 75 before it built anything (a lock stayed busy)
- **Then:** the next pass runs it again

- **Scenario:** An upload that couldn't be confirmed is retried without a build
- **Given:** `just ota` built the package but its upload couldn't be confirmed (75)
- **When:** main hasn't moved
- **Then:** the watcher sends only that package, after checking its checksum: 10 minutes after the first attempt ended, then an hour after each attempt that fails. A pending SSH check is never answered or worked around. A confirmed upload is recorded as any other publish, in the watcher's record and the uploads log with its checksum
- **And:** the other apps are fetched, built and published meanwhile

- **Scenario:** Packages go to a Cockpit thread
- **Given:** the watcher was started with `--send-thread` naming a thread
- **When:** an app's package is finished
- **Then:** the watcher follows the [delivery and retry rules](../ops/deploying.md#every-merge-on-builds-ota-watchsh). A failed post keeps its thread for the next pass even if the operator omits the flag.

- **Scenario:** Main moves while a package waits
- **Given:** a finished package waiting to be sent
- **When:** the app's main is another commit
- **Then:** the waiting package is never sent, and the new commit is built by the [usual rules](../ops/deploying.md#every-merge-on-builds-ota-watchsh)

- **Scenario:** The waiting package is gone or damaged
- **Given:** a waiting package that is missing or fails its checksum when it is due
- **Then:** it isn't sent, and the same commit is built again

- **Scenario:** The log is readable after a day of waiting
- **Then:** the watcher writes one line when an app's state changes, and nothing on a pass that changes nothing

### Reset dismissal for a test launch

**Issues:** #16

Given a dismissed newest change, when the app constructs its retained `WhatsNewSeen` with a launch prefix and `<PREFIX>_WHATS_NEW_RESET=1`, its first read has no dismissed change. Other defaults remain intact, and `bug_hook.whats_new_reset` is true. Missing, wrong-prefix and non-`1` values preserve the dismissal. Host coverage: `whatsNewResetHookIsExplicitAndPrefixScoped`, `whatsNewResetRunsBeforeFirstReadAndPreservesOtherDefaults`.

---

### One Build entry in every app

- **Summary:** One command names each app that still shows its build in more than one place (technical)
- **From:** a check of every app on 2026-12-31, where About, Updates and What's new were separate items in each of ten apps
- **Issues:** bug-jld8
- **Status:** `scripts/check-build-entry`, verified on the host by `scripts/tests/test_check_build_entry.py` (throwaway app
  checkouts). Run on ten apps' main on 2027-01-01: it named all ten, and listed Hand Control as the known exception. The
  old names (`BugKitAboutLink`, `BugKitAboutView`, `BugKitUpdatesLink`, `BugKitUpdatesView`, `.bugKitUpdates(…)` without a
  Build entry, `BugKitMacUpdateMenuItem`, `updater.menuTitle`, `updater.pressMenu()`) are deprecated and still work.

#### Acceptance Criteria:
- **Scenario:** An app with one entry per platform
- **Then:** the command says so and exits 0. The update banner and the home screen's What's new row are not named.

- **Scenario:** An app with something left over
- **Given:** an old BugKit name, macOS's own About, a version, build or commit row, an About, Updates, What's new or GitHub
  item of its own, a second Build entry, or none
- **Then:** each is named with its file and line, and the command exits 1. A comment that mentions one is not
  named; tests and previews are read for old BugKit names only. A watch app keeps `BugKitAboutLink` and `BugKitAboutView`.

- **Scenario:** An app in which no Swift file or no app entry point is found
- **Then:** the command says so and exits 1.

- **Scenario:** Every app
- **When:** `scripts/check-build-entry --all` runs
- **Then:** each app is fetched and read on its main, not as its checkout stands. An app that can't be read counts as not
  done. A repository that uses BugKit but isn't listed gets a note, which doesn't make the command fail.
- **And:** an app that shows no build at all can be a known exception, with its reason; an old or second entry there is
  still named.
