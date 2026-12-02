# What's new

Part of the [BugKit stories](README.md). What's new was built in Context Grabber's native app first, as CG story 148. The reporting dialog and What's new are two halves of one loop: problems go to the developer, and what changed comes back to the person who reported them.

---

### User Story 030:

- **Summary:** What's new, by day, written by the build itself
- **From:** CG story 148 (#165), f3d2758
- **Status:**
  - `WhatsNew.build`, `WhatsNew.stories` and `WhatsNew.commits(fromLog:)` are verified on the host by `WhatsNewTests`:
    - by local day, newest first, one line per story per day;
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
  - each change appears once per story per day, with its story and issue under it;
  - there are no status or merge lines;
  - the log has `ui` open_whats_new with the days and changes.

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
- **When:** I tap a change
- **Then:** its story opens at its own heading (`#user-story-NNN`), and the log has `ui` open_story with the story and the address

---

### User Story 032:

- **Summary:** A commit that names its story only in its message, or through its issue, still shows
- **From:** CG #246 (6b1d0aa)
- **Status:** `WhatsNew.parse(subject:body:issueStories:)` with `issueStories(fromMarkdown:)`. Verified on the host by `aSubjectWithoutAStoryFindsItInTheMessageOrThroughItsIssue`.

#### Use Case:
- **As a** developer who wrote a plain subject and named the story in the body
- **I want to** have the change listed anyway
- **so that** What's new does not depend on one commit-subject style

#### Acceptance Criteria:
- **Scenario:** The story in the message
- **Given:** a commit "Cockpit: Back in the footer" whose message says "Story 200."
- **Then:** it is listed under story 200 in its own words

- **Scenario:** Through its issue
- **Given:** a commit "a stale retry no longer ends a call (#198)", where a story's Issues line lists #198
- **Then:** it is listed under that story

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
- **From:** Igor, Cockpit chat 2026-11-30 07:59 ([#151](https://github.com/idvorkin/bug-kit/issues/151))
- **Status:**
  - `BugKitUpdates` (Foundation: the Cockpit's build list, this build's commit, the comparison and each newer build's own changes) and `BugKitUpdatesView` / `BugKitUpdatesLink` (SwiftUI). Verified on the host by `UpdatesTests`; the view by typecheck.
  - Checked against the live Cockpit's `/builds/index.json` (cockpit 8e0eaf1, 2026-11-30): its 3 Grabber builds decode; 26c1de6c reads up to date; 874e192b reads one newer build adding 16 stories; a commit not on the Cockpit reads not listed; no commit reads can't compare.
  - Still to do: a device check (one app behind, one up to date) once an app adopts it.

#### Use Case:
- **As someone** who installs my own apps' builds over the air from the Cockpit
- **I want to** see from inside the app whether it is the newest build, install the newest with one tap, and read what each newer build changed
- **so that** I know what I'm missing and can pick a build up without going to the /builds page

#### Acceptance Criteria:
- **Scenario:** Up to date
- **Given:** the Cockpit lists builds of this app, and the newest one's commit is this build's commit
- **When:** I open Updates (from the app's settings, next to About)
- **Then:** it says "Up to date", with this build's version, build number and commit

- **Scenario:** Behind
- **Given:** the Cockpit lists N builds of this app newer than this one
- **Then:**
  - it says "N newer builds are on the Cockpit" (or "A newer build…"), noting that the Cockpit keeps one build a day for a week, so the count is of kept builds, not commits; and an Install button for the newest build;
  - each newer build is listed, newest first, with its version, build, commit and date, and the changes it added: the stories in its bundled What's new that are neither in this build's own What's new nor in the next older build on the list;
  - each newer build can be installed from its row.

- **Scenario:** This build isn't on the Cockpit
- **Given:** no listed build has this build's commit (a local build, or one older than the page keeps)
- **Then:** it says so, and lists every build the Cockpit has, newest first, with Install

- **Scenario:** No commit to compare
- **Given:** this build's Info.plist names no commit, or a listed build has no `sha` (its ipa named none)
- **Then:**
  - a build with no commit is never counted as newer: it is left out of the newer builds (and of "up to date"'s comparison), and where every build is listed (this build not on the Cockpit, or no commit to compare) it shows "Commit unknown";
  - when this build names no commit, Updates says it can't tell which builds are newer, and lists them all with Install

- **Scenario:** The app names its Cockpit by a setting
- **Given:** an app that sets only `BugKitCockpitURL` in its Info.plist (its Cockpit's http or https address) and shows the settings-only Updates row
- **When:** I open its settings
- **Then:**
  - the Updates row is there and checks that Cockpit, for this app's own bundle id, with no other code in the app;
  - an app without the setting (absent, blank, an unexpanded build setting, or not an http/https address) shows no Updates row at all, rather than a row that can only say "Can't reach the Cockpit"

- **Scenario:** No Cockpit, or it can't be read
- **Given:** the app passes its Cockpit address to the Updates row itself and has none, or (with either form of the row) the read fails or returns something unreadable
- **Then:** it says "Can't reach the Cockpit" with a copyable error (the address, the reason), never a wall of errors, and Retry tries again; nothing is filed automatically, since being offline is expected

- **Scenario:** A build with local changes
- **Given:** this build's commit ends in -dirty, or the Cockpit lists a build as `dirty: true` (it strips the "-dirty" from `sha`)
- **Then:** a listed build of the same commit, clean or dirty, counts as this build; Updates notes that this build includes local changes, and a dirty listed build shows its commit with "-dirty"

### Reset dismissal for a test launch

**Issues:** #16

Given a dismissed newest change, when the app constructs its retained `WhatsNewSeen` with a launch prefix and `<PREFIX>_WHATS_NEW_RESET=1`, its first read has no dismissed change. Other defaults remain intact, and `bug_hook.whats_new_reset` is true. Missing, wrong-prefix and non-`1` values preserve the dismissal. Host coverage: `whatsNewResetHookIsExplicitAndPrefixScoped`, `whatsNewResetRunsBeforeFirstReadAndPreservesOtherDefaults`.
