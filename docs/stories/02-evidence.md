# The evidence: report, log and crashes

Part of the [BugKit stories](README.md).

---

### User Story 010:

- **Summary:** One report format in every app (technical)
- **From:** the bug-kit proposal; EA and CG `bugs.jsonl`; MM `report.json`
- **Issues:** #6, bug-r53
- **Status:** `BugReport` and `BugStore`, verified on the host by:
  - `reportRoundTripsThroughItsLine`;
  - `lineUsesTheFixedSnakeCaseKeys`, which also checks that a note with a newline stays one line;
  - `reportedAtKeepsMillisecondsAndReadsTheOlderWholeSecondForm`;
  - `readAllCountsLinesItCannotRead`;
  - bug-r53: `readAllSkipsALineThatIsNotUTF8AndLogsTheCount` and `appendAfterATornLastLineStartsANewLine`: one
    line with bytes that are not UTF-8 costs only that line, and a report saved after a torn last line starts a line
    of its own;
  - the `device` model by `DeviceModelTests` (bug-kit#6, from MM): a Mac reads `hw.model`, not "arm64". A device
    still has not checked it;
  - `commit` from a build with uncommitted changes ends in `-dirty`: the `BUGKIT_COMMIT` recipe in the README and
    `deploy-all.sh`'s `{describe}`, verified on the host by `scripts/tests/test_deploy_all.py` (dry run). An app
    build reading it back is a device check, still to do.

#### Use Case:
- **As the** listener, or an agent filing reports from any app
- **I want to** read one format: fixed fields, an `id`, and the app's own `context`
- **so that** one filer serves every app, and no report is keyed on a timestamp two reports can share

#### Acceptance Criteria:
- **Scenario:** A report on disk
- **Given:** a report is saved
- **Then:**
  - its line has `id`, `reported_at` (ms, UTC), `app`, `bundle`, `build`, `commit`, `device`, `screen`, `note`, `log`, `session_t_ms`, `screenshot`, `folder`, `files` and `context`;
  - a raw newline in the note is escaped, so the line is one valid JSON line.

- **Scenario:** The device names its model
- **Given:** a report is saved on a phone, a Mac or a simulator
- **Then:** `device` starts with the model: "iPhone18,1" on a phone, "Mac16,12" on a Mac (not the CPU's "arm64"),
  and the simulated model on a simulator. It never holds the device's own name.

- **Scenario:** A build from uncommitted changes
- **Given:** the app was built with `BUGKIT_COMMIT` from `git describe --always --dirty` while the tree had changes
- **Then:** `commit` reads `abc1234-dirty`, never the clean commit's `abc1234`.

- **Scenario:** An older line
- **Given:** `bugs.jsonl` also holds an older app's line, or a torn one
- **Then:** reading skips it and counts it, and the listener logs it as `line_unreadable`. It is never fatal.

- **Scenario:** A write cut short
- **Given:** a save was cut off (a full disk) inside a character, so the last line is torn, has bytes that are not
  UTF-8 and no newline
- **When:** the app saves its next report, and later reads the index
- **Then:**
  - the next report starts on a line of its own, so it is read;
  - only the torn line is skipped; every other report is still read, so adoption, cloud delivery and log pruning
    go on;
  - the read logs `bug_index_lines_skipped` with the `count` of lines it skipped.

---

### User Story 011:

- **Summary:** Every launch keeps a log (technical)
- **From:** CG story 141; EA DEBUGGING.md
- **Status:** `SessionLog`, verified on the host by `sessionLogWritesOneLinePerEventWithTypeAndT` and `twoLogsInOneSecondGetTheirOwnFiles`.
  - It is optional: an app with its own log passes its logger.
  - Wall and host-clock stamps (MM's special sauce): `SessionLog(clocks: [.wall, .mono])` and
    `SessionLog.wall(ofMono:)`, verified on the host by `linesCarryWallAndMonoWhenAsked`, `noClocksByDefault`,
    `wallStampsKeepTheLocalOffsetAndMilliseconds` and `aFramesHostTimeConvertsToWallTime`.

#### Use Case:
- **As a** developer asked "why did it do that"
- **I want to** read what the app did in that launch, with numbers
- **so that** a symptom is explained from evidence instead of a theory

#### Acceptance Criteria:
- **Scenario:** A launch
- **Given:** the app creates `SessionLog(prefix: "app", fields: [device, system, build])`
- **Then:**
  - a new `Documents/logs/app-<stamp>.jsonl` exists;
  - its first line is `session_start` with those fields;
  - every later line has `type` and `t` (ms since launch), which a field cannot overwrite;
  - a NaN becomes null instead of losing the line.

- **Scenario:** "It just happened at 15:10"
- **Given:** the app opened its log with `clocks: [.wall, .mono]`
- **When:** someone says when a problem happened, or a camera frame's host time is known
- **Then:**
  - every line also has `wall` (local time with milliseconds and the zone offset) and `mono` (host-clock seconds),
    neither of which a field can overwrite;
  - `SessionLog.wall(ofMono:)` turns a frame's or a segment's host time into the wall time a person would name;
  - `scripts/log-tool.sh around 15:10:00 10` slices the log to that moment.

---

### User Story 012:

- **Summary:** A status line every few seconds (technical)
- **From:** device-debug-loop; EA `clock` (#23), `sync_status` (#231); CG `call_out_level` (#186)
- **Status:** `SessionLog.status(every:)`, verified on the host by `theStatusLineRepeats`.
  - It keeps writing while the app keeps every core busy (bug-tw61): its timer has a queue of its own, verified on the
    host by `theStatusLineDoesNotWaitForTheSharedPool`.
  - `memory: true` adds `rss_mb` (MM's special sauce), verified on the host by `residentMemoryIsReadable` and
    `theStatusLineCarriesRSSWhenAsked`.

#### Use Case:
- **As a** developer reading a report about something that went quiet
- **I want to** see the state every few seconds before the report
- **so that** I know when the problem started, not only when it was noticed

#### Acceptance Criteria:
- **Scenario:** A stuck pass
- **Given:** `log.status(every: 5) { [...] }`
- **Then:** the log has a `status` line every 5 s with those fields, also while the app keeps every core busy, until the
  app ends

- **Scenario:** A leak, or the memory limit
- **Given:** `log.status(every: 5, memory: true) { [...] }`
- **Then:** each status line also has `rss_mb`, so a climb before a kill with no crash file is in the log

---

### User Story 013:

- **Summary:** Old logs do not pile up, reported ones stay (technical)
- **From:** EA #72 (story 036); CG story 145
- **Status:** `LogRetention` and `BugStore.pruneLogs`, verified on the host by:
  - `oldLogsGoExceptOnesAReportNames`;
  - `pruningLogsALineEvenWhenNothingGoes`;
  - `anUnreadableIndexPrunesNothing`;
  - `aLineThatIsNotUTF8StillKeepsItsLogAndPruningGoesOn` (bug-r53);
  - `retentionKeepsTheBoundary`.

#### Use Case:
- **As someone** whose storage is not for log files
- **I want to** have logs older than thirty days deleted
- **so that** the footprint stays small while the evidence for an open report survives

#### Acceptance Criteria:
- **Scenario:** A launch with old logs
- **Given:** a 40-day-old log no report names, and two 40-day-old logs that reports name (one by `logs/` path, one by bare name)
- **When:** the app calls `pruneLogs` at launch
- **Then:**
  - the first log is deleted and the other two are kept;
  - the log has one `logs_pruned` line with count 1, the bytes, and `kept_for_reports` 2.

- **Scenario:** An index it cannot read
- **Given:** `bugs.jsonl` exists but cannot be read
- **Then:** nothing is deleted, and the log has an `error` saying so

- **Scenario:** One line that is not UTF-8
- **Given:** one report's line holds bytes that are not UTF-8, and names a log
- **Then:** that log is still kept, and old logs no report names are still pruned

---

### User Story 014:

- **Summary:** The report carries what the app adds: a clip, recent video, the log itself
- **From:** EA story 026 (the frame at the playhead); MM story 040 (the last 90 s of segments, `session.jsonl`, `report.json`)
- **Status:**
  - The `extraFiles` hook is verified on the host by `writerSavesTheScreenshotTheExtraFilesTheLineAndTellsTheLogger` and `aFailingExtraFilesHookIsLoggedAndTheReportStillSaves`.
  - `RecentSegments.covering` is verified on the host by `recentSegmentsCoverTheLastNinetySeconds`.
  - `copySessionLog` and `writeReportJSON` are verified on the host by `writerCopiesTheSessionLogAndWritesReportJSONWhenAsked` and `aMissingSessionLogIsAnErrorAndTheReportStillSaves`.

#### Use Case:
- **As a** developer fixing a replay or a camera bug
- **I want to** have the video and the log of the moment inside the report's folder
- **so that** nothing rolls off or is pruned before I look

#### Acceptance Criteria:
- **Scenario:** Recent segments
- **Given:** the app records in 5 s segments and reports at 148 s
- **When:** its `extraFiles` hook copies `RecentSegments.covering(…, seconds: 90)`
- **Then:**
  - the folder holds the segments from 55 s to 150 s;
  - `files` names them.

- **Scenario:** A hook that fails
- **Given:** the hook throws
- **Then:** the report is still saved without those files, and the log has `error` where `bug_extra_files`

---

### User Story 015:

- **Summary:** A crash comes back with the logs (technical)
- **From:** EA story 036, #87; CG story 144, 509da33
- **Issues:** #131, bug-kn75
- **Status:**
  - `CrashReports`. The announce-once is verified on the host by `crashFilesAreAnnouncedOnceThenRenamed`.
  - The MetricKit subscriber and the signal and exception handlers are verified by typecheck and build.
  - `scripts/symbolicate.sh` (EA's, generalized). It is verified on the host by `scripts/tests/test_symbolicate.py`
    against a real arm64 binary and its dSYM. That test found that the older `atos -l 0x0` recipe never resolved.
  - bug-kn75: an app whose binary name has a space gets its symbols too, verified on the host by
    `test_an_app_name_with_a_space_still_gets_symbols`.
  - A real crash in a BugKit app is still to come.
  - On the simulator a crash ends at its file, with no system report and so no Mac "quit unexpectedly" dialog (#131).
    The host keeps the system report, verified by `aHostCrashStillReachesTheSystemReport`; the simulator side is
    verified by typecheck, and the first simulator crash after an app's bump will verify it live.

#### Use Case:
- **As a** developer reading a session log that stops mid-work
- **I want to** get the crash's reason and stack with the same pull as the logs
- **so that** a crash is diagnosed from evidence like any other report

#### Acceptance Criteria:
- **Scenario:** The launch after a crash
- **Given:** the app crashed
- **When:** it is opened again
- **Then:**
  - the log has one `crash_report` naming a file under `crashes/`: kind signal or exception, with its first lines as `top`, or kind crash or hang from MetricKit;
  - the file is pulled with the logs;
  - a later launch does not announce it again.

- **Scenario:** An exception, then the abort
- **Given:** an Objective-C exception aborts the app
- **Then:**
  - `crashes/` holds one `exception-<epoch>.txt` and no second `signal-` file;
  - on a device or a Mac, the crash still reaches the system's own report.

- **Scenario:** A crash on the simulator
- **Given:** the app runs on the iOS simulator on a Mac, for example under an agent's UI test
- **When:** it crashes
- **Then:**
  - `crashes/` holds its `signal-` or `exception-` file as on a device, and the next launch announces it;
  - the process ends there, with no system crash report, so the Mac puts up no "quit unexpectedly" dialog;
  - a debugger attached from Xcode still stops at the crash.

---

### User Story 016:

- **Summary:** A hang names itself (technical)
- **From:** EA #231 (0x8BADF00D on the iPad from synchronous FileProvider calls in the iCloud sync), EA #86
- **Status:** `CrashReports` logs MetricKit hangs as `crash_report` kind hang, with `seconds`. Verified by typecheck. A real hang is still to come.

#### Use Case:
- **As a** developer whose app the watchdog killed
- **I want to** see a hang in the log with its length and its payload's stacks
- **so that** I find the main-thread call that blocked, instead of guessing

#### Acceptance Criteria:
- **Scenario:** A hang
- **Given:** MetricKit delivers a hang diagnostic
- **Then:** `crashes/<stamp>.json` holds it, and the log has `crash_report` kind hang with the seconds

---

### User Story 017:

- **Summary:** A report carries recent interactions and the app's accessibility metadata
- **From:** BugKit agent debugging workflow, 2026-10-10
- **Status:** Host tests verify bounded JSON Lines, frozen evidence and independent attachment failures. Diagnostic tests passed on the iOS 27 simulator, including what the list holds and leaves out, traversal limits, cyclic accessibility containers, control-action capture and detachment. Physical touch/gesture behavior still needs verification in a consuming app.
  - Several windows (bead bug-xuxv): the last window to report its phase decided for the whole app, so one going to the
    background stopped the touch lines and the gentle shake in the one in use. Which windows are active is decided by
    `WindowActivity`, verified on the host by `WindowActivityRuleTests`; the touch observer staying in the window in use
    by `anotherWindowInTheBackgroundLeavesTouchesWatchedInTheOneInUse` (simulator). In an app with two windows on an
    iPad simulator, switching between them kept the one in front watched, where before neither was. Real touches with
    two windows, two side by side, an old window the system reconnects, and the gentle shake are device checks, still to do.
  - Secret names and long texts (bead bug-7zx6): a field named `PINField`, `AWSKey` or `Tokens` counts as a secret one,
    and a text is cut before its keys are looked for, so a very long one no longer holds the main thread. Verified on
    the host by `ReportSecretsTests`.
- **Issues:** bead bug-xuxv, bead bug-7zx6

#### Acceptance Criteria:
- Opt-in interaction capture logs touch sequences, UIKit actions, scene activity and explicit semantic actions.
- Before the report UI opens, recent breadcrumbs and public view/accessibility metadata are frozen with the screenshot.
- The files are named in the index and preserved alongside the app's own attachments.
- Capturing does not cancel/delay touches or replace app control handlers.
- Structured capture holds typed text and values, leaves out password fields, keys and pairing codes, bounds the tree/buffer and describes incomplete SwiftUI AX coverage.
- Agent-specific semantic actions can be logged directly by identifier.

- **Scenario:** Several windows (bead bug-xuxv)
- **Given:** the app has two windows, and I am using one of them
- **When:** the other goes to the background, or is closed
- **Then:**
  - my touches in the window I use are still logged, and a report has the ones before it;
  - the log says the app is active until none of its windows is;
  - the gentle shake, when the app has it on, still opens the report;
  - with two windows side by side, touches in both are logged;
  - an app with one window logs what it did before.

---

### User Story 018:

- **Summary:** The app reports by itself when its own check says something went wrong (technical)
- **From:** CG's diagnostics gist (`docs/DEBUGGING.md:12,21-22`: a call that went wrong uploads its log as a secret
  gist). An automatic report that the listener picks up replaces gist delivery.
- **Status:**
  - `BugAutoReporter`, with `BugReporter.autoReport` on iOS. On the host, `AutoReportTests` verify:
    - the report's line, folder, files and event;
    - one report per reason per window, held across a relaunch;
    - a person's report gaining no new keys;
    - the tail kept under the size cap.
  - `autoReport` and its picture are verified on the simulator by `bothKindsOfAutomaticReportShowTheScreen`; the
    picture taken only for a saved report, and the reason when there is none, by `AutoReportTests` on the host.
  - The listener's title, body, `auto` label and id dedupe are verified by `listener/test_bug_listener.py`.
  - CG calling it from its went-wrong path is still to do, and so is a real failed call on the phone.

#### Use Case:
- **As the** developer of an app with a failure the person may never notice (a call that dropped its transcript)
- **I want to** have the app save a report with its big log by itself, filed like any other
- **so that** the evidence reaches the Mac with no token on the device, nothing public, and nothing to clean up

#### Acceptance Criteria:
- **Scenario:** A call goes wrong
- **Given:** the app's check decides the call failed
- **When:** it calls `autoReport(reason: "call_failed", files: [callLog])`
- **Then:**
  - `bugs.jsonl` gets a line with `source: "auto"`, `reason: "call_failed"`, a picture of the screen, and the call log in `files`;
  - the log has `bug_report_auto`;
  - the listener files "Automatic report: call_failed" with the labels `bug` and `auto`.

- **Scenario:** A flapping trigger
- **Given:** a report for `call_failed` was saved 2 minutes ago, and the window is 10 minutes
- **When:** the check fires again, even after a relaunch
- **Then:** nothing is saved, and the log has `bug_report_auto_skipped` with the reason. Another reason still reports.

- **Scenario:** A huge log
- **Given:** the call log is larger than `maxBytes`
- **Then:** the report keeps the log's tail, starting at a whole line, and the log has `bug_report_auto_cut` with the
  bytes kept and dropped.

---

### User Story 019:

- **Summary:** An error shown to the person files a report by itself
- **From:** CG #876: a share sheet's dictation error had to be copied and filed by hand. Since #119, every error shown on screen files a report by
  itself, at most once per context every 10 minutes, and an app can opt a context out.
- **Issues:** #119; bug-e83 (the take moved the extension's index aside without the index lock, so a report the
  extension was appending at that moment could be lost)
- **Status:**
  - Host tests in `ProblemAutoFileTests` verify the report a shown problem files, the 10-minute window per context,
    the opt-out, and an extension's report moved into the app's store and handed to delivery. The take moves the
    extension's index aside under the index lock (bug-e83), verified on the Mac host by `BugStoreLockTests`'s
    `anExtensionsAppendOpenAcrossTheTakeIsNotLost` against a second process, which fails every run without the lock. The view hook is
    verified by the iOS typecheck; an error on a real phone filing its report, and an extension's report reaching the
    Mac over CloudKit, are device checks still to do.

#### Use Case:
- **As the** person using the app, who sees an error and moves on
- **I want to** have the error reach the agents without copying it and filing it myself
- **so that** every failure I see is fixed, not only the ones I had the time to report

#### Acceptance Criteria:
- **Scenario:** An error appears
- **Given:** the app shows an error with its message, where it happened (its context) and the state then
- **When:** it first appears on screen
- **Then:**
  - a report is saved with no dialog, with a picture of the screen, `source: "auto"` and `reason` set to the context;
  - its note is what Copy error would have copied (the message, the context, the build and the state), and its
    context holds the same fields;
  - it carries the screen's name, its session log and, when rich diagnostics are on, the screen's accessibility tree;
  - what the person sees does not change, and the listener files it like any automatic report.

- **Scenario:** The same error again
- **Given:** an error with that context filed a report less than 10 minutes ago, even before a relaunch
- **When:** it appears again, or another error with the same context does
- **Then:** nothing is saved, and the log has `bug_report_auto_skipped` with the context. An error with another
  context still files.

- **Scenario:** An error the app expects
- **Given:** the app marks a context as expected (being offline, say) so it does not file
- **When:** that error appears
- **Then:** nothing is saved, and the log has `bug_report_auto_skipped` with the context and `auto_file: false`.

- **Scenario:** An error in an extension
- **Given:** a share or keyboard extension, which has no reporter of its own and no network, shows an error
- **When:** it appears
- **Then:**
  - the extension saves the report in a store in the app group it shares with its app;
  - the next time the app runs, it takes that report into its own store, under its own app name and bundle (the
    extension's bundle is kept in the report's context), uploads it like its own, and logs `bug_report_adopted`;
  - the report is taken once: it is gone from the extension's store, and a report already taken is never added twice;
  - a report the extension is saving at the moment the app takes is never lost: it is taken then or the next time.

### Multiline watchdog termination reasons

**Issues:** #18

Given a MetricKit hang whose termination reason contains LF or CRLF, symbolication prints the full reason on one `cause:` line and emits frame lines only for the attributed call stack. Host regression: `test_multiline_watchdog_reason_does_not_become_frames`, with a generated real arm64 dSYM.

---

### Reports iCloud confirmed do not pile up on the device

- **Summary:** A report goes from the device 30 days after iCloud confirmed it; the Mac lists only new uploads (technical)
- **From:** the bug-kit review of 2026-12-14, finding 9 (nothing but unreferenced logs was ever pruned, and the Mac's
  reader listed every record ever uploaded every five minutes). Spec:
  [2026-12-14-report-retention-design.md](../superpowers/specs/2026-12-14-report-retention-design.md).
- **Issues:** bug-4w0; bug-3zg (the prune's rewrite of the index locked against its own process only, so an
  extension's report appended meanwhile could be lost)
- **Status:** `CloudKitReportDelivery.pruneDelivered`, `BugStore.removeReports` and the reader's dated listing,
  verified on the host by `ReportRetentionTests` (fake transport and source). The rewrite and every append hold one
  file lock across processes (bug-3zg), verified on the Mac host by `BugStoreLockTests` against a second process:
  `anotherProcessesAppendDuringARewriteIsKept` and `anAppendWaitsForAnotherProcessesRewrite`, each failing every run
  without the lock. The real query by creation time needs the
  index in the CloudKit Console; until it exists the reader lists everything, as before. A device and the real
  container have not run it yet.

#### Use Case:
- **As the** person whose phone files a report by itself for every error on screen
- **I want** reports that already reached the Mac to leave the phone after a month
- **so that** screenshots and clips do not fill the phone, while nothing that has not reached the Mac is lost

#### Acceptance Criteria:
- **Scenario:** A month-old confirmed report
- **Given:** a report iCloud confirmed 31 days after it was saved, and one confirmed and saved 29 days ago
- **When:** the app launches and prunes
- **Then:** the first one's folder and index line are gone, the second's stay, and the log has one
  `bug_reports_pruned` line with the count and bytes

- **Scenario:** A report that never left
- **Given:** a report saved 90 days ago whose upload never succeeded, or an index line the app cannot read
- **Then:** it is kept

- **Scenario:** A report saved by another process during the prune
- **Given:** the app's prune has read the index and not yet replaced it
- **When:** an extension saves a report
- **Then:** the extension's save waits for the prune, and its line is in the index afterwards

- **Scenario:** The Mac's reader
- **Given:** the reader finished a good poll at 10:00
- **When:** it polls at 10:05
- **Then:** it asks only for records uploaded since 09:00; a poll that fails on one report leaves that point where it
  was; a container that cannot answer by upload time is listed whole, logged once per poll
