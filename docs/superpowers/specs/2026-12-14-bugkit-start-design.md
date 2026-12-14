# One call at launch: `BugKit.start`

Bead bug-buu. From the bug-kit review of 2026-12-14, finding 10, approved by Igor the same day.

## Summary

Every app wires BugKit by hand in eight steps at launch, and the apps have drifted apart: two never prune old logs, none
prepares cloud delivery before showing the report dialog as the guide asks, and each restarts delivery on foreground
its own way. One call at launch does all of it the same way in every app.

## Goals

- An iOS app sets BugKit up with one call and one view modifier.
- What that call does is the same in every app: the log, crash capture, log pruning, cloud delivery and its restarts,
  the reporter, and the simulator launch hooks.
- Apps that wire BugKit by hand keep working unchanged.

## Non-goals

- Moving the apps onto the new call (a follow-up per app).
- Watch apps, share and keyboard extensions, and the Mac reader: they keep using the pieces.
- The Cockpit's address, pairing, What's new and Updates: unchanged.

## What the app developer sees

- At launch the app calls `BugKit.start` with its log prefix, its reporter options and hooks (screen, context, extra
  files, microphone checks), and, when it delivers reports over iCloud, its container. It may pass its own session
  log instead of having one opened.
- The call returns the session log, the reporter and the cloud delivery (when there is one). The app attaches the
  reporter to its root view with `.bugReporting(reporter)` as today.
- Everything lives under one root, the store's documents folder (an App Group's when the app passes that store):
  the session log in its `logs`, crash files in its `crashes`, the prune and delivery there too. An app's own log
  must be in that `logs` folder; a log anywhere else gets an `error` line (`where: "bugkit_start_log"`) and a log is
  opened in the store instead, so a report never names a log the reader cannot find.
- In that one call, in this order:
  1. a session log is opened (or the app's is used);
  2. crash capture is installed in the store's `crashes`, so a crash anywhere later in the launch comes back;
  3. logs older than 30 days are pruned, except logs a report names;
  4. when a container is given, cloud delivery is made, and its opt-in boundary is recorded before the report dialog
     can save anything;
  5. the reporter is made, with the hooks and options given and with that delivery;
  6. cloud delivery starts, and starts again each time the app comes back to the foreground, without the app doing
     anything.
- Attaching the reporter runs the simulator launch hooks (`<PREFIX>_BUG`, `<PREFIX>_SHAKE_AFTER`) once per launch.
  An app that also calls `runLaunchHooks()` itself, as the guide said until now, gets them once, not twice.
- Calling `BugKit.start` a second time in the same process returns the first session and logs that it did, rather
  than opening a second log or a second crash handler.
- The launch log has one `bugkit_start` line naming what was set up: the log, crash capture, the prune's count,
  delivery on or off.

## The old way

- Every piece stays public and works as before: `SessionLog`, `CrashReports.install`, `BugStore.pruneLogs`,
  `CloudKitReportDelivery`, `BugReporter`'s initializer, `runLaunchHooks`.
- The README and the integration guide mark the hand-wired eight-step recipe deprecated for iOS apps and point to
  `BugKit.start`; they say the pieces stay supported for the watch, extensions and special cases. No compiler
  deprecation warnings (lead's decision, 2026-12-14): an app that must use a piece is not warned for it.

## Acceptance criteria

- **Given** a new iOS app **When** it calls `BugKit.start` with a prefix and attaches the reporter **Then** a shake
  opens the report dialog, the report names the session log, and a crash in the launch comes back.
- **Given** a 40-day-old log no report names **When** the app starts **Then** it is deleted and the log says so.
- **Given** a container **When** the app starts **Then** reports saved before this first opt-in stay local, every
  later report is queued for iCloud, and delivery starts at launch and again at each foreground.
- **Given** a container **When** recording the opt-in boundary keeps failing **Then** `bugkit_start` logs an
  `error` (`where: "bugkit_start_delivery"`), and reports are saved locally only and reach the Mac by the cable pull.
- **Given** no container **When** the app starts **Then** nothing touches CloudKit.
- **Given** the app's own log outside the store's `logs` **When** the app starts **Then** that log gets an `error`
  line and a log is opened in the store.
- **Given** the app calls `BugKit.start` twice **Then** it gets the same session, with one log and one crash handler.
- **Given** a simulator launch with `<PREFIX>_BUG="a|b"` **When** the reporter is attached, and the app also calls
  `runLaunchHooks()` **Then** exactly two reports are saved.
- **Given** an app wired by hand **When** it takes this BugKit **Then** it builds without new warnings and behaves as
  before.
