# Getting reports off the device

Part of the [BugKit stories](README.md).

---

### User Story 020:

- **Summary:** Pull every app's reports and logs off every device at once (technical)
- **From:** EA `just pull-logs`; CG `pull-logs` for the phone and the iPad (PR #241, story 143)
- **Status:**
  - `scripts/pull-reports.sh` was verified on 2026-10-10 against an iPhone and an iPad: `--check` listed 6 unfiled reports, and folders were per app and device.
  - Its line handling was verified by hand on a broken fixture.
  - `pull_extra` (EA #197's WatchConnectivity inbox) is verified on the host by `scripts/tests/test_pull_reports.py`,
    with a stub `devicectl`. A real watch inbox is a device check, still to do.

#### Use Case:
- **As an** agent starting a bug pass
- **I want to** pull the logs, reports and crash files of every app from every reachable device in one command
- **so that** no device's reports sit unread because it was not the default one

#### Acceptance Criteria:
- **Scenario:** Two devices, two apps
- **Given:** a phone and an iPad are paired, and one of them is locked
- **When:** I run `scripts/pull-reports.sh`
- **Then:**
  - each app and device gets `~/tmp/agent/bugs/<app>/<device>/` with `logs/`, `bugs.jsonl`, `bugs/` and `crashes/`;
  - a device that cannot be reached is named and skipped;
  - a locked device that has been unlocked once since boot still copies.

- **Scenario:** Files the app has not taken yet
- **Given:** EA's config lists `Documents/Inbox/com.apple.watchconnectivity` in `pull_extra`
- **When:** I run `scripts/pull-reports.sh`
- **Then:**
  - the device's folder also has `com.apple.watchconnectivity/` with whatever the watch sent and the app has not taken;
  - a listed folder that is missing is named, and the rest still copies.

- **Scenario:** A quick look
- **When:** I run `scripts/pull-reports.sh --check`
- **Then:**
  - only `bugs.jsonl` is copied;
  - each unfiled report prints as `new <app> <device> <reported_at> <note>`, and the exit code is 1;
  - a failed issue lookup exits 2 instead of calling everything new.

---

### User Story 021:

- **Summary:** A report becomes an issue once (technical)
- **From:** EA `file-bugs` (#24); CG story 143 (509da33, 6fed157, 002e088); MM story 041 (beads)
- **Status:**
  - `listener/bug-listener` `Filer` checks the GitHub markers and the note text before copying and before filing.
  - Verified on the host by the pytest tests for issue bodies, titles, distinct UUIDs at one timestamp, legacy markers, and cached UUIDs after creation.
  - Dry runs on 2026-10-10 skipped 160 reports that were already filed. A real `gh issue create` has not run yet.
  - bug-s5l: for a beads tracker, the `bug-id:` marker is looked up (`bd list --all --desc-contains`) before
    `bd create`, and a bead filed this poll is remembered. Verified on the host by the `test_beads_*` pytest tests
    (fake `bd`); a real beads repo has not run it yet.
  - bug-xkni: a report whose create went through without answering still reaches the inbox, once. Verified on the host
    by `test_a_create_that_times_out_after_making_the_issue_still_reaches_the_inbox_once` and the tests after it (fake
    `gh` and `bd`); not yet seen with a real tracker.
  - bug-b1lc: the device pull after an incomplete iCloud copy completes the same issue; see "a report too big for
    iCloud goes without its biggest files" below, with its tests.
- **Issues:** bug-b1lc

#### Use Case:
- **As a** developer with devices near the Mac
- **I want to** have every new report filed with its note and context, and told where its screenshot is on the Mac
- **so that** nothing is lost, nothing is filed twice, and no picture lands in a public issue

#### Acceptance Criteria:
- **Scenario:** Filing after a session
- **Given:** two reports are on the device, and one is already an issue (its body has `<!-- bug:<reported_at> -->`)
- **When:** the listener polls
- **Then:**
  - exactly one issue is created, with the note, the screen, the build, the log's path and moment, the screenshot's path on the Mac, and both markers;
  - the picture is uploaded only to a private project's issue (story 024);
  - the next poll files nothing.

- **Scenario:** A report filed by hand, without the marker
- **Given:** a marker-free issue body already holds the note's first 60 characters
- **Then:**
  - the listener logs `possible_duplicate` and files no new issue;
  - it still pulls the report's folder and session log, and comments "Seen again" on the matched issue with the device, build, local paths and the report's markers, reopening the issue if it was closed as completed;
  - the inbox line carries `seen_again: true` and the comment's URL as `ref`; the next poll comments nothing.

- **Scenario:** The issue lookup fails
- **Given:** `gh issue list` fails
- **Then:** nothing is filed, the log has `tracker_error`, and the report stays unseen for the next poll

- **Scenario:** Two UUID reports share a timestamp or note
- **Given:** an issue already carries one report's UUID marker
- **Then:** a different UUID is still filed, even if its timestamp or note matches

- **Scenario:** A repeated index line
- **Given:** the same report appears twice in bugs.jsonl
- **Then:** it creates one issue or inbox entry per poll

- **Scenario:** A beads tracker, and a create that outlived its timeout
- **Given:** an app files to beads, and a bead already holds the report's `<!-- bug-id:… -->` marker (an earlier
  `bd create` finished after the listener stopped waiting, or the seen store's write was lost)
- **When:** the listener polls
- **Then:** no second bead is created, the report is marked filed with that bead's id, and a failed lookup files
  nothing (`tracker_error`) and leaves the report for the next poll

- **Scenario:** The create went through, but the listener never heard (an error, a timeout, or it was stopped while filing)
- **Given:** the issue or bead exists with the report's `bug-id:` marker, and no inbox line was written for it
- **When:** the listener polls again
- **Then:** nothing is created again, and the report gets its one inbox line and notification, naming that issue
  and saying "filed, possibly by someone else"; an issue somebody else filed wakes nobody, except after our own failed
  create of the same report

---

### User Story 022:

- **Summary:** An always-on listener (technical)
- **From:** the bug-kit proposal ("an always-on listener that checks for new bug reports on the iPad or the iPhone"); EA and CG `bugs-monitor.sh`
- **Status:**
  - `listener/bug-listener`. `--once --dry-run` was verified against both devices on 2026-10-10. Running it forever in a Herdr pane or under launchd has not been run for long yet.
  - bug-s5l: one poll at a time per state folder, through a lock beside `seen.json`. `--once` waits for a poll in
    flight (up to 10 minutes) and then polls; the always-on loop skips its tick while another poll holds it. Verified
    on the host by `test_once_waits_for_a_poll_in_flight_and_gives_up_without_polling`,
    `test_once_polls_after_the_other_poll_lets_go` and `test_the_always_on_loop_skips_a_tick_while_another_poll_runs`.
  - `scripts/bugs-monitor.sh`, for an agent driving a test session (EA's, generalized). It is verified on the host by `scripts/tests/test_bugs_monitor.py`. As a live Monitor against a device it is still to run.

#### Use Case:
- **As the** person reporting from whichever device is at hand
- **I want to** have each report filed and the driver told within minutes, with nobody remembering to pull
- **so that** a report from the iPad is as good as one from the phone

#### Acceptance Criteria:
- **Scenario:** A new report on the iPad
- **Given:** the listener runs with the default 300 s interval
- **When:** I shake the iPad and log a report
- **Then:**
  - within one poll the report's folder, its session log and the crash folder are on the Mac;
  - an issue exists, a line is in `inbox.jsonl`, and a Herdr notification is shown.

- **Scenario:** A report folder or session log fails to copy for the first time
- **Then:** the report stays unseen, `evidence_pending` is logged, and the next poll retries before filing
- **And:** an absent crash directory does not block filing when an app has never crashed
- **Verification:** host pytest `test_poll_retries_required_evidence_and_files_duplicate_lines_once`

- **Scenario:** First contact
- **Given:** the listener has never seen this app on this device
- **Then:** the listener applies the [first-contact rules](../ops/listener.md#automatic-crash-discovery) for the tracker and event cutoff
- **And:** `--backfill` includes older unfiled reports

- **Scenario:** An agent runs `--once` while the always-on listener is polling
- **Given:** the always-on listener is mid-poll, and an agent runs `bug-listener --once` (as `pull-reports.sh
  --check` tells it to)
- **Then:**
  - the `--once` run waits for that poll to end and then polls, so it reads what the other one recorded and files
    nothing twice;
  - if the other poll is still running after 10 minutes, `--once` logs `listener_busy` and exits 1 without polling;
  - when a `--once` run holds the lock at the always-on listener's tick, that tick logs `poll_skipped` and the
    listener polls at its next one.

- **Scenario:** An agent is testing with the person
- **Given:** the agent armed `scripts/bugs-monitor.sh <app>` as a persistent Monitor
- **When:** the person logs a report on either device
- **Then:**
  - the agent is woken with one `new …` line, and never again for that report;
  - if the check cannot run, the agent gets one `check_failed` line rather than silence, and `check_ok` once it recovers.

---

### User Story 023:

- **Summary:** The listener's own log answers "did it run, and what did it see" (technical)
- **From:** the log-before-theorizing feedback
- **Status:** `listener.log` JSON Lines. Verified on the host by `test_index_tolerates_broken_lines_and_keeps_u2028`, and in the dry runs.

#### Use Case:
- **As a** developer asking why a report was not filed
- **I want to** read every poll, device, copy, report and outcome
- **so that** a missing issue is explained from the log

#### Acceptance Criteria:
- **Scenario:** A broken line
- **Given:** an older app wrote a note with a raw newline, so one report spans two lines
- **Then:** both fragments are logged as `line_unreadable` with their line numbers, and the other reports are read

- **Scenario:** A report that uses U+2028
- **Given:** a note holds U+2028, which JSON allows raw inside a string
- **Then:** the line is read whole, not split

---

### User Story 024:

- **Summary:** An issue shows the screenshot only where GitHub asks for a sign-in (technical)
- **From:** CG story 143 (509da33)
- **Status:** `issue_body` names the path, and `show_picture` uploads the picture once the report is filed. Verified on the host by `test_issue_body_names_the_screenshot_and_carries_both_markers` and the tests under "the picture in the issue" in `listener/test_bug_listener.py`. A made-up picture uploaded to a private project on GitHub showed in its issue and answered 404 without a sign-in. A real report from a device is still to do.

#### Use Case:
- **As someone** whose screen may show health data, places or a journal
- **I want to** see the picture in a private project's issue, and only its place on the Mac in any other
- **so that** I can see it from my phone, and a public repo never carries my screen

#### Acceptance Criteria:
- **Scenario:** A report with a screenshot
- **When:** it is filed to a GitHub repo
- **Then:** the body has "`~/tmp/agent/bugs/…/screen.png` on the Mac"
- **And:** if GitHub says at that moment that the repo is private, the issue shows the picture; if it says anything else or nothing, it does not
- **And:** a failed upload leaves the report filed, once

- **Scenario:** An app that shows dictated text
- **Given:** the app's entry has `"screen_in_issues": false`, and its GitHub project is private
- **When:** a report is filed
- **Then:** the issue shows no picture, and names the places of the picture and of the list of what was on screen on the Mac

- **Scenario:** The list of what was on screen
- **When:** a report with `accessibility.json` is filed, to any project
- **Then:** the issue names the file's place and holds none of its text

---

### User Story 025:

- **Summary:** Before fixing, read the log at the report's moment (technical)
- **From:** EA DEBUGGING.md (steps 4 and 5); CG DEBUGGING.md; MM AGENTS.md
- **Status:**
  - A practice, described in [the principles](../principles.md) and [../ops/pulling-and-filing.md](../ops/pulling-and-filing.md). There is no code to test.
  - Saving the evidence before a relaunch (MM's `grab.sh`, mmn-1ui) is a rule in [../ops/deploying.md](../ops/deploying.md). MM's recipes follow it; EA's and CG's do not yet.

#### Use Case:
- **As an** agent picking up a filed report
- **I want to** open the named log at `session_t_ms`, and the story the report belongs to
- **so that** the fix starts from evidence, and the spec gains the story if it had none

#### Acceptance Criteria:
- **Scenario:** A new issue
- **Given:** an issue from the listener
- **When:** I start on it
- **Then:**
  - I comment with what the log shows at the moment;
  - I fix it in one commit that names the issue, on the cheapest rung that can see it;
  - I close it when its fix is on main, with the rung named and anything still to try on the device.

- **Scenario:** "That just happened"
- **Given:** the person says something went wrong a moment ago, and I am about to rebuild
- **When:** I relaunch or reinstall the app
- **Then:**
  - the newest session log and the app's rolling buffer were copied to a timestamped folder first;
  - the copy names the wall-clock span it covers, so the log can be sliced at the person's time.

---

### User Story 026:

- **Summary:** Discover crash and hang evidence without waiting for a manual report
- **From:** BugKit agent workflow, 2026-10-10
- **Status:** Listener host tests cover missing/unreadable manual indexes, independent baselines, backfill, log-copy retries, renamed-file deduplication, MetricKit hangs, and Mac crashes with and without macOS's file. Real-device crash discovery remains unverified.

#### Acceptance Criteria:
- A signal, exception or MetricKit diagnostic is discovered independently of `bugs.jsonl`.
- Each diagnostic file is delivered once through the configured tracker/inbox; `.reported.txt` renames keep its identity.
- Initial snapshots are baselined unless `--backfill` is passed, except for what was reported after the cutoff of `event_command`; absent folders establish an empty baseline, failed copies do not.
- Preceding session selection is explicitly marked as inferred; an unknown session is never presented as certain.
- Failed evidence or tracker operations remain pending for later polls.
- **Scenario:** A Mac app crashed (bug-0ldj)
- **Given:** a MetricKit payload in the Mac app's store, and macOS's own crash file with the same process number and time
- **Then:** the macOS file and its call stack as text are kept beside the payload, and the issue and the event name them
- **And:** without that file the crash is filed all the same, and says that none was found
- **Scenario:** The crash was in a simulator (bug-0ldj)
- **Given:** MetricKit handed the Mac app the crash of a simulator's copy, as it did on 2026-12-28
- **Then:** nothing is filed or sent, and the log has one `simulator_crash` line

---

### User Story 027:

- **Summary:** Agents can check listener setup and health as structured data
- **From:** BugKit agent workflow, 2026-10-10
- **Status:** Host CLI tests cover old polling flags, doctor JSON, authentication checks, invalid configuration, stale/healthy/never-run status, offline paired devices with and without a reachable device, pending evidence and corrupt state.

#### Acceptance Criteria:
- `doctor --json` checks setup and read access without filing or notifying.
- `status --json` reports last completion/success, staleness, reachability, pending reasons and the count of waiting events without external calls.
- Exit codes allow agents to distinguish healthy, unhealthy and unreadable state.
- A dry run does not update seen-state, inbox or health timestamps.

### User Story 028:

- **Summary:** A build that signs with an App Store Connect key goes ahead on a locked Mac
- **From:** builds for the Cockpit's /builds page waited on a locked Mac; bug-kit #53 for why locked builds were stopped
- **Status:** Host tests (`scripts/tests/test_signing_guard.py`, fake ioreg and build) cover a keyed build on a locked Mac, an incomplete or unreadable key, and a keyed build that still loses the account. Proved on the real Mac 2026-12-01: a keyed development export succeeded with the screen locked, and Xcode's account was still there after the unlock.

**As** the person who leaves the Mac locked while agents keep building, **I want** a build that signs with an App Store Connect key to go ahead while the screen is locked, **so that** new builds reach my devices without me unlocking the Mac.

#### Acceptance Criteria:

- **Given:** the Mac is locked, and the build command carries all three of an App Store Connect key's path (a readable file), key id and issuer id
- **When:** the signing guard runs it
- **Then:** it starts at once and says it is building with the key, not Xcode's Apple ID

- **Given:** the Mac is locked, and the build carries only some of the three, or the key file can't be read
- **When:** the signing guard runs it
- **Then:** it says the key is incomplete and waits for an unlock exactly as an unkeyed build does (up to 2 minutes, then exit 80)

- **Given:** any build, keyed or not
- **When:** its output says "No Accounts", or an unkeyed build, or a keyed build that failed on signing (a profile, a signing certificate, a development team, an account), says "Failed to load credentials"
- **Then:** the guard exits 78 and nothing is installed or retried; a keyed build that succeeded despite "Failed to load credentials" (xcodebuild logs it on a locked Mac) goes on

- **Given:** the Mac is locked and a keyed build fails to compile (xcodebuild also logs "Failed to load credentials")
- **When:** the signing guard runs it
- **Then:** it exits with the build's own status, not 78, and says nothing about the account, so the compile error can be fixed and the build run again

### User Story 029:

- **Summary:** Every signing build uses the App Store Connect key when the Mac has one, so no device build depends on Xcode's Apple ID
- **From:** on one Mac, Xcode's account kept being wiped, by
  locked-screen provisioning builds (#50, #53) and because the Mac stopped saving app preferences. Only
  `ota` and `testflight` carried the key, so cable and network installs still needed the account. Bead bug-cna.
- **Status:** Host tests (`scripts/tests/test_signing_guard.py`, `scripts/tests/test_deploy_all.py`, fake ioreg,
  caffeinate, build and guard). Probed on the real Mac before the change, 2026-12-14: an incremental app
  build for the iPad, carrying the key and run through the guard, succeeded with Xcode's account list empty. Its
  cached profiles already covered the iPad, so it signed without contacting the portal, and the unified log showed
  no read of Xcode's account or the data-protection keychain.
  - Signing side by side: two apps signed with the key at the same moment on the real Mac, four times out of four
    (2026-12-30). The locks are verified on the host with fakes (`test_signing_guard.py`, `test_release_scripts.py`,
    `test_mac_update.py` and both `test_deploy_all.py`). Two real deploys at once have not been run yet.

**As** the person whose Mac keeps losing Xcode's Apple ID, **I want** every build that may contact the developer
portal to sign with the App Store Connect key whenever the Mac has one, **so that** installing on my phone and iPad
never stops on a missing account.

#### Acceptance Criteria:

- **Given:** the key's three values are in the environment or in the Mac's BugKit key file, and a build command asks
  for provisioning updates without naming a key
- **When:** the signing guard runs it
- **Then:** the build runs with the key added, the guard says it is using the key, and the key's values are never
  printed

- **Given:** a build that already names a key, a build that doesn't ask for provisioning updates, no key on the Mac,
  or a key file that can't be read or sits inside a Git checkout
- **When:** the signing guard runs it
- **Then:** it runs the command exactly as given, as before

- **Given:** the person turns the key off for one build (to sign in with the account, say)
- **When:** the signing guard runs it
- **Then:** it runs without the key, waiting for an unlock as an unkeyed build does

- **Given:** a build without the key fails with "No Accounts" or "Failed to load credentials"
- **When:** the guard stops it (exit 78)
- **Then:** besides "stop, don't retry", it says to set up the App Store Connect key, and where

- **Given:** the network install of every device runs a keyed build that succeeds although xcodebuild logged
  "Failed to load credentials"
- **When:** the build finishes
- **Then:** it goes on to install, and stops with 78 only when the guard did

- **Given:** another app's signing build runs, or holds the signing lock
- **When:** a build that carries the key starts (an install, or an over-the-air build)
- **Then:** it builds, signs and installs without waiting for it

- **Given:** a build that would use Xcode's Apple ID, because the key is missing, unreadable or turned off
- **When:** the signing guard runs it
- **Then:** it holds the Mac-wide signing lock while it waits for an unlock and builds, so two such builds never run at once;
  a recipe that holds that lock already isn't made to wait for itself

- **Given:** a build that adds a device or a capability (`deploy-all.sh --register`, or `BUGKIT_SIGN_ALONE=1`)
- **When:** the signing guard runs it
- **Then:** it waits for the signing builds that run, and later ones wait for it

- **Given:** two builds in one build folder, two deploys of one app, or two installs on one device
- **When:** the second starts before the first ended
- **Then:** it waits for the first, up to an hour, so an older build never lands last

### User Story 048:

- **Summary:** One copy of the release scripts publishes any app over the air, with a build number every build carries
- **From:** recommendation S3 of the shared-code list (the apps each had their own
  asc-key, stamp-build-number, check-build-numbers and ota scripts; Magic Monitor and Audio Debugger were stuck at
  build 1); the gotchas that hit on 2026-12-01: a stale SwiftPM checkout's signing guard (EA bead ea-d72), a copy hung
  on a Tailscale SSH check, macOS's bash 3.2 silently loading no key
- **Status:** Host tests (`scripts/tests/test_release_scripts.py`, under `/bin/bash` 3.2 with fake xcodebuild, lockf,
  ssh and scp; `test_ota_upload.py` for the bounded copy). Not yet run against a real app: each app's switch-over PR
  is the device check.
  - bug-44r: `ota-build.sh`'s `--before` and package resolution, and `deploy-all.sh`'s devicectl list, installs and
    launches, each have a time limit (`scripts/bounded.sh`), because they run while the app's lock
    is held. Verified on the host by `test_ota_build_a_hanging_*` and `Tests/scripts/test_deploy_all.py`'s
    `test_*_that_hangs_*` (fakes that sleep). Not yet seen on a real stalled device.
  - bug-px4n: `deploy-all.sh` installs nothing when the checkout changed after it read the commit. Verified on the
    host by `Tests/scripts/test_deploy_all.py`'s `test_a_checkout_that_changes_*` (a real git checkout, fake build tools).
    Not yet run against a real app.

**As** the person who installs every app from the builds page, **I want** each app's `just ota` to be the same
shared script and every build to carry the commit count as its build number, **so that** any app publishes the same
way, on a locked Mac, and a newer build always shows a bigger number.

#### Acceptance Criteria:

- **Given:** an app's checkout at a committed HEAD and an App Store Connect key configured
- **When:** its `just ota` runs `ota-build.sh`
- **Then:** the packages are resolved first, the archive and a development-only export are signed with the key through
  the signing guard, every bundle carries the commit count, the package names this commit, and
  `<name>-<sha8>.ipa` is on the builds page

- **Given:** uncommitted build inputs, a missing key, bundles that disagree, or a package that names
  another commit
- **When:** `ota-build.sh` runs
- **Then:** it stops before copying anything and says why (65, 78 or 1)

- **Given:** `deploy-all.sh` holds the app's lock and has read the commit, and before its build ends the
  app's checkout is pulled, switched to another branch, or a tracked file in it is edited
- **When:** it is about to build, or the build has ended
- **Then:** it installs nothing, says the checkout changed and to deploy again, and exits 65, so the app on a device is
  always the commit it names. Edits made before that are built as before and marked `-dirty`; a new untracked file
  and a project file `xcodegen` rewrites do not count as a change

- **Given:** the copy to the builds host hangs (a pending Tailscale SSH check)
- **When:** the time limit passes
- **Then:** it reports that publication is unconfirmed, prints the path to the retained export, and exits 75.
  `ota-upload.sh` also reports the timeout and exits 75, then removes its temporary package.

- **Given:** `ota-build.sh --send-thread` names a Cockpit thread
- **When:** the package is finished and checked
- **Then:** it is posted there with `larry post` and ssh is never used; if that can't be confirmed, it prints the path to
  the retained export and exits 75, as for ssh

- **Given:** a step that runs while the app's or the build folder's lock is held stalls: `ota-build.sh`'s `--before` (limit
  1800 s, `BUG_KIT_BEFORE_TIMEOUT`) or package resolution (900 s, `BUG_KIT_RESOLVE_TIMEOUT`); `deploy-all.sh`'s
  device list or a launch (120 s, `BUG_KIT_DEVICECTL_TIMEOUT`) or a phone or watch install (900 s, `BUG_KIT_INSTALL_TIMEOUT`)
- **When:** its limit passes
- **Then:** the step and everything it started are stopped, the output says which step did not finish within how long,
  and the lock is let go: `ota-build.sh` stops (1) before archiving; `deploy-all.sh` stops (1) at a stalled device
  list, counts a stalled install as that device's failure and goes on to the next, and reports a stalled launch as
  installed but not opened (one exception: `--before` run by a person at a terminal stays in the
  terminal's process group so it can prompt, and only the step itself is stopped)

- **Given:** a build where the commits can't be counted (a shallow clone, no git)
- **When:** the stamp build phase runs
- **Then:** the build fails and says why, unless `STAMP_BUILD_NUMBER_OPTIONAL=1`, which warns and keeps the built version.

- **Given:** a key file with shell syntax in a value, or a key file inside the checkout
- **When:** `asc-key.sh` loads it
- **Then:** the value is taken literally and never run, and a key inside the checkout is not used


### User Story 049:

- **Summary:** Each app's pull-logs and bugs monitor are one line calling BugKit's shared scripts
- **From:** recommendation S7 of the shared-code list: Context Grabber, Exercise
  Analyzer, the voice keyboard and Think a Card each pulled logs with their own script, and only Exercise Analyzer
  had the listener-era monitor
- **Status:** Host tests (`scripts/tests/test_pull_reports.py` for `--roles` and `--dest`,
  `scripts/tests/test_inbox_monitor.py` for the monitor, under `/bin/bash` 3.2 with a fake devicectl and a fake
  listener state). Each app's switch-over PR is the device check. Ctrl-C while watching (bug-1tr): the module's Ctrl-C
  test failed 10 of 2,400 repeats on GitHub's macOS 15 runner before the fix and 0 of 800 after, and the whole module
  passed 30 of 30 repeats there. On the same runner, a statistical Bash 3.2 reproducer lost 6 of 1,000 Ctrl-C signals
  while waiting on a foreground sleep and 0 of 1,000 while waiting on a background sleep.
  Known limit, not fixed (bug-o52): Apple's Bash 3.2 `wait` raises its "interrupt at once" flag a few instructions
  before it records where to jump back to, so a TERM or Ctrl-C landing in exactly that window can end Bash without its
  exit cleanup, leaving the helpers running in their own groups. It applies to the main loop's `wait` on the
  background sleep and the last `wait` on the reader. It has never been seen (no failure in 3,800 runner tries of the
  background-sleep version), no test can land a signal in a window that small, and `read -t` uses the same flag. If it
  is ever seen, the evidence is helpers still running after their monitor is gone.

**As** the agent working on any one app, **I want** its `just pull-logs` and its bugs monitor to be BugKit's shared
scripts, **so that** a fix to pulling or watching reaches every app at once and the paths I read don't change.

#### Acceptance Criteria:

- **Given:** an iPhone and an iPad plugged in or on the network
- **When:** an app's pull-logs runs `pull-reports.sh --roles --dest <its folder> <app>`
- **Then:** its logs, reports and crash files land in `<its folder>/phone/` and `<its folder>/ipad/`, as before

- **Given:** a device in reach whose app has logs or a crash file but no bug report yet
- **When:** pull-reports pulls it
- **Then:** its logs and crash files land, and the line says there is no report yet; only a device that can't be read
  is called not reachable. Reports saved on the Mac by an earlier pull stay there, but are not counted, shown or
  listed as new

- **Given:** `--dest` without an app, `--dest` with `--check`, or an unknown option
- **When:** pull-reports runs
- **Then:** it says what is wrong and exits 64, pulling nothing

- **Given:** the listener files an issue for this app, or files one while no monitor was running
- **When:** `inbox-monitor.sh <app>` is watching, or is armed again
- **Then:** it prints one `filed …` line for it, and none for other apps

- **Given:** the inbox file is shortened, replaced or rewritten, while the monitor runs or between two runs (bug-5mh)
- **When:** the monitor next looks at it
- **Then:** every report whose id it does not remember is shown once, wherever its line is in the file, and remembered
  ids are not shown again. The id is the bundle (or the app, when there is no bundle) and the key,
  as in the listener's delivery index; a line with no key is known by its content. Two reports with the same text
  and different ids are both shown. It remembers the last 500 lines read, of any app, so a report older than that can
  be shown again after the file is rewritten; missing one is worse than repeating one

- **Given:** an inbox of any length that was not changed, or only appended to
- **When:** the monitor is armed again
- **Then:** only the appended lines are shown, checked by a hash of everything read so far. If an appended line carries
  an id that is still remembered, it is not shown a second time, while watching or on arming again. A checkpoint from
  before this change is only a count: past the file's end it starts at the top, which can repeat lines

- **Given:** a running `inbox-monitor.sh`
- **When:** it is told to stop (TERM or INT), even just after it started
- **Then:** it and everything it started are gone within a few seconds, and a helper that ignores TERM is killed (#165)

- **Given:** `inbox-monitor.sh` watching in a terminal
- **When:** Ctrl-C is pressed at any moment while it waits for new lines
- **Then:** it stops, with everything it started, within a few seconds; the key press is never lost and the monitor never
  runs on (#165, bug-1tr)

- **Given:** the listener stops polling, fails its last poll or has no status
- **When:** the monitor checks it
- **Then:** it prints `listener_stale`, `listener_error` or `listener_missing` once, and `listener_ok` when it is back

---

### Cloud delivery: one refused report never holds up the rest

- **Summary:** The iCloud outbox skips a report the service refuses for good and sends the ones after it (technical)
- **From:** the bug-kit review of 2026-12-14, finding 8 (the outbox stopped at its first permanent upload error and
  met the same report first at every later start)
- **Issues:** bug-5mr
- **Status:** `CloudReportOutbox` and `NativeCloudReportTransport.rejectsOnlyThisReport`, verified on the host by
  `aReportTheServiceRejectsForGoodIsSkippedAndTheNextOnesStillGo`, `anAccountQuotaOrEntitlementErrorStillStopsTheQueue`,
  `aSchemaMismatchStopsTheQueueInsteadOfSkippingEveryReport`,
  `nativeTransportStopsTheQueueOnlyForAccountQuotaEntitlementOrConfiguration` and
  `nativeTransportSkipsAPartialFailureOnlyWhenEveryItemIsAboutItsRecord`. A real CloudKit rejection on a
  device has not been seen yet.

#### Use Case:
- **As the** agent who fixes what the person reports
- **I want** every report the person saves to reach the Mac over iCloud, even when one of them cannot
- **so that** one bad report does not silently stop delivery for the app until someone notices

#### Acceptance Criteria:
- **Scenario:** CloudKit refuses one report for good
- **Given:** two reports wait in the outbox, and the service refuses the first with an error about that record:
  `assetFileNotFound`, `assetFileModified`, `limitExceeded`, `constraintViolation` or `serverRecordChanged` (or a
  `partialFailure` whose item errors are all in that list)
- **When:** the outbox sends
- **Then:**
  - the first is marked skipped (`skipped/<id>.json` with `reason: rejected` and the error's code), logged as
    `bug_delivery_skipped` with that reason and code, and not sent again at later launches;
  - the second is sent in the same pass;
  - both reports stay on the device for the cable pull.

- **Scenario:** The account, its quota, the entitlement, the schema or anything else is the problem
- **Given:** the upload fails because iCloud is signed out or restricted, its storage is full, the build is not
  entitled for the container, the container or its schema is misconfigured (`invalidArguments`), or CloudKit returns
  any other error not in the per-record list
- **Then:** the queue stops as before (`bug_delivery_stopped`, or a retry for the errors CloudKit says to retry),
  nothing is marked skipped, and every report is sent once the problem is fixed.

---

### Cloud delivery: a report too big for iCloud goes without its biggest files

- **Summary:** A report over the upload limit still reaches the Mac by itself, says what is missing, and the next
  device pull completes the same issue
- **From:** the bug-kit review of 2026-12-23 (a report over 20 MB waited for a cable, and nothing said so); decided the
  same day
- **Issues:** bug-b1lc, bug-3b23
- **Status:** `CloudReportPayload.capture` and the listener's `complete`, verified on the host by
  `CloudDeliveryTrimTests` and by the listener tests from
  `test_an_incomplete_cloud_report_names_what_is_missing` on. A real upload and a real device pull have not been seen
  yet.

#### Use Case:
- **As the** person who reports a problem away from the Mac
- **I want** a report with a long video or log to arrive anyway, without the biggest files
- **so that** the fix can start, and nothing is lost when the device is next in reach

#### Acceptance Criteria:
- **Scenario:** Too big
- **Given:** a saved report with more than 20 MB of evidence, or more than 100 files
- **When:** it is uploaded
- **Then:**
  - it goes without its biggest files, as few as bring it under the limit;
  - it names each file left out and how big it is, and so do the issue and the inbox line;
  - the issue says these files are still on the device and may come with a later pull, so a fixer can wait or pull;
  - the note, the context and the state files (`report.json`, `state.json`, `interactions.jsonl`,
    `accessibility.json`) always go;
  - the report on the device is unchanged and complete, and is not pruned after 30 days as a whole uploaded one is.

- **Scenario:** The session log is the problem
- **Given:** leaving out every other file is not enough, or the log is over the limit with only the state files
- **When:** the report is uploaded
- **Then:** the end of the log goes, from the start of a line, as much as fits beside the small files; the report says
  how big the whole log is and how much of its end came.

- **Scenario:** The device is in reach again
- **Given:** the listener filed the incomplete copy from iCloud
- **When:** it next pulls that device, over the cable or the network, even if it never met the device before, or met it
  before the iCloud copy came
- **Then:**
  - the listener tries to copy the whole report to the Mac;
  - the same issue gets one comment naming the files that came, and the inbox one line with `completes: true`;
  - when the report's ordinary inbox line was never written (the create timed out, or the inbox or the iCloud copy
    failed), that line and its notification come instead;
  - no second issue is filed, and later polls do nothing more;
  - the [report evidence retry rules](../ops/listener.md#what-one-poll-does) apply to the device pull. If the listener
    gives up on a path, the comment names the files that never came and the inbox line records `not_copied`;
  - when the comment fails or the inbox can't be written, the next poll tries again. A comment is tried at most
    10 times, and one that was posted is not posted again because the inbox failed.

- **Scenario:** What can't be left out is too big
- **Given:** a report whose state files alone are over the limit
- **Then:** it is skipped as `too_large` and waits on the device for a pull.

- **Scenario:** Given up on before uploads left files out (bug-3b23)
- **Given:** a report an older build skipped as `too_large`, still on the device
- **When:** the app next sends its reports
- **Then:** it is tried once more, without its biggest files, and filed like any other; a report the Mac already has is
  not filed twice
- **And:** when that try fails, for whatever reason, it is the last one: later launches don't ask iCloud for it

---

### The listener: each new report wakes an agent

- **Summary:** An agent hears of each new report by itself, in the reporter's own words, without anyone watching a file
- **From:** a request of 2026-12-31: reports were filed, but the agent that hands out the work only heard of them while
  another agent's session happened to watch the inbox
- **Issues:** bug-gk7k
- **Status:** `event_command`, `queue_event` and `send_events` in `listener/bug-listener`, verified on the host by the
  listener tests from `test_a_new_report_is_sent_once_in_the_reporters_own_words` on, with a real program as the taker.
  One made-up report went through the listener to a real agent's inbox on 2026-12-31 and arrived whole, once.

#### Use Case:
- **As the** person who shakes the phone to report a problem
- **I want** the agent that hands out the work to get my report at once, in my own words
- **so that** I never have to say it a second time

#### Acceptance Criteria:
- **Scenario:** A new report
- **Given:** `event_command` is set and the listener has polled once since
- **When:** a report made after that is filed
- **Then:** the program gets one event with the app, its version, the whole words, the issue's address and the picture's
  path on the Mac. If the app left the picture out of a CloudKit upload, the event says the listener will copy it
  when it next reaches the device. If the device completes the report while the event waits, the picture line
  describes the device copy. Later polls send nothing more.

- **Scenario:** Nobody takes the event
- **When:** the program fails or does not answer
- **Then:** the report is filed all the same, `status` shows one unsent event, and a later poll sends it, also after a
  restart; an event that is always refused does not hold up the others. The listener logs the event ID, exit code
  and attempt count. The program's answer stays out of the log and the pane.

- **Scenario:** The app reports by itself
- **Given:** a crash, a hang or a report the app saved without a person
- **Then:** its event says it is automatic. Each report is filed. While an event waits, the same fault queues no
  second event. Once the program takes it, the listener waits 24 hours before sending the same fault again.
  The listener remembers a crash for 30 days so a late MetricKit payload still counts as the same crash.
  A new hang in that payload still triggers an event and starts a day for the hang alone. The event names each distinct version and build in the
  diagnostics.

- **Scenario:** Old reports
- **Given:** a report made before the first poll with `event_command`
- **Then:** it is filed as usual and not sent.

- **Scenario:** A phone that was away
- **Given:** the listener reaches a phone or an app for the first time after the first poll with `event_command`
- **Then:** the reports and crashes made since that poll are filed and sent; older ones are treated as at any first contact.
  The listener uses the full timestamp when it includes fractions of a second. For whole-second timestamps, the
  cutoff second counts. A new repeat of an older GitHub issue gets a comment on that issue and an event.

- **Scenario:** Sending is turned off and back on
- **Given:** an event is waiting for the program to take it
- **When:** the listener polls without `event_command` and later polls with it again
- **Then:** the waiting event is sent. Reports made while sending was off are filed without events. New reports
  made after the first poll with the command again are sent as usual.

- **Scenario:** A Mac app's folder goes silent (bug-0ldj)
- **Given:** the listener has read a Mac app's folder before, and now can't for 24 hours, as from 2026-12-21 to 31, when
  ten days of reports waited and nobody knew
- **Then:** the program gets one event with the app, the folder, the reason and since when. Another comes only after the
  folder was readable in between. Verified on the host by `test_a_mac_folder_unreadable_for_a_day_is_told_once` and
  `test_short_gaps_and_a_folder_never_read_are_not_told`.

---

### The listener: a report whose evidence never copies is filed anyway

- **Summary:** One folder that can't be copied no longer keeps a report from being filed
- **From:** two automatic reports of 2026-12-31 that failed at each of 23 polls: their folders were on the iPhone with
  nothing in them, and `devicectl` fails to copy an empty folder
- **Issues:** bug-gk7k
- **Status:** `empty_on_device` and `EVIDENCE_TRIES` in `listener/bug-listener`, verified on the host by
  `test_a_report_folder_that_is_empty_on_the_device_is_not_a_failed_copy` (with what `devicectl` answered for the two
  reports), `test_failed_copies_count_separately_for_the_folder_and_log` and the sixth-attempt tests for filing
  and completion.

#### Acceptance Criteria:
- A report that names no screenshot or file, and whose folder the device says is empty, is filed at the first poll.
- The listener counts failed copies separately for the folder and the log, even when they fail in turn.
  Once each path missing at this poll has failed six times, the report is filed with its words. The issue
  and the inbox line name what was not copied. If filing or completion needs another poll, the listener keeps
  the same list of missing paths and skips further copies for that report.
- No issue says a file is on the Mac when it is not.

---

### Fewer releases, and one move for every app

- **Summary:** Scripts run from one place, tags come at most daily and only for library changes, and one command moves
  every app onto a release (technical)
- **From:** the bug-kit review of 2026-12-14, finding 7 (fifteen tags in nine days, four with no library change;
  seven apps on five pins). Spec:
  [2026-12-14-release-churn-design.md](../superpowers/specs/2026-12-14-release-churn-design.md); the policy is in
  [docs/ops/releasing.md](../ops/releasing.md).
- **Issues:** bug-unc
- **Status:** `scripts/bump-apps.py`, verified on the host by `scripts/tests/test_bump_apps.py` (throwaway app repos
  and tag), and `scripts/bugkit-scripts.sh` with `scripts/VERSION`, by `scripts/tests/test_bugkit_scripts.py`. No app
  has switched its build phases or pins yet: that is each app's follow-up.

#### Use Case:
- **As the** agent who keeps seven apps on BugKit
- **I want** a script fix to reach every app without a release, and a release to reach every app with one command
- **so that** BugKit is not tagged for nothing and the apps stop drifting onto different pins

#### Acceptance Criteria:
- **Scenario:** A script change
- **Given:** a fix to a shared script merges, and an app's build phase finds its scripts through `bugkit-scripts.sh`
- **Then:** the app's next build on the Mac runs the fixed script, with no tag and no pin bump; a clone older than the
  script version the app asks for fails the build saying to pull.

- **Scenario:** A release
- **Given:** a tag `v0.4.14`
- **When:** `scripts/bump-apps.py 0.4.14` runs
- **Then:** it lists the pin and lockfile files it would change on each app's default branch and writes nothing; with
  `--apply` each app gets a fresh worktree from its default branch with a `bugkit-0.4.14` branch whose pin and lockfile
  name that tag, other packages untouched, nothing pushed, and the app's own checkout untouched even when dirty or on a
  feature branch; an app whose branch already exists or whose commit fails is named, the rest still run, and the run
  exits 1. An unknown or empty `--only` name exits 2.

- **Scenario:** Pins and lockfiles it must not get wrong (bug-n78, 0fs, ubi, rvk, 0ok, 9s1, iv5)
- **Given:** a project.yml whose BugKit entry puts its version before `url:` (also inline and quoted), a following
  package in the same order, a sibling plain Xcode project with its own lockfile, and a `Package.swift` whose resolve
  could land on a newer patch
- **When:** the bump runs
- **Then:** only BugKit's entry moves; only the generated project's lockfile is edited; a resolve that does not land on
  the release commits nothing for that app; the plan and the worktree come from one commit, named in the output; a
  preview does not fetch.
