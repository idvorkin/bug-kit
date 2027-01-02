# Integrating BugKit

[Back to BugKit](../README.md).

1. Add the package. In Xcode, use **File › Add Package Dependencies** with `https://github.com/idvorkin/bug-kit`.
   With XcodeGen, add this to `project.yml`:

   ```yaml
   packages:
     BugKit: { url: https://github.com/idvorkin/bug-kit, minorVersion: 0.4.13 }
   targets:
     MyApp:
       dependencies: [{ package: BugKit }]
   ```

2. Set Info.plist `BugKitCommit: $(BUGKIT_COMMIT)` and pass the app's commit on the build command:
   `xcodebuild ... BUGKIT_COMMIT="$(git describe --always --dirty --exclude='*')" build`.
   This marks uncommitted builds `-dirty`. `deploy-all.sh` supports `"BUGKIT_COMMIT={describe}"` in
   `build.settings`. Without a supplied value, reports say "unknown".

3. At launch, call `BugKit.start` once and attach its reporter to the root view (bead bug-buu). `BugKit.start` is
   available from 0.4.17; on earlier releases, use the hand-wired example below until then. In that one
   call it opens the session log (or takes the app's own, `log:`), installs crash capture, prunes logs older than
   30 days except reported ones, makes iCloud delivery for `cloudKitContainer:` and records its opt-in boundary
   before any report can be saved, makes the reporter, and starts delivery at launch and again at every foreground.
   After delivery's first start it prunes reports iCloud confirmed more than 30 days ago (see
   [private CloudKit delivery](#private-cloudkit-delivery)). Everything lives under `store.documents` (pass `store:` for an App Group): the log in its `logs`, crash files in
   its `crashes`. An app's own `log:` must be in that `logs` folder; a log anywhere else gets an `error` line
   (`where: "bugkit_start_log"`) and a new log is opened in the store instead. If recording the opt-in boundary
   fails, `bugkit_start` logs an `error` (`where: "bugkit_start_delivery"`) and, while it keeps failing, reports
   are saved locally only and reach the Mac by the cable pull. Its hooks arrive already wired to the log; the
   closure adds the app's own. `.bugReporting` runs the simulator launch hooks once. A second call returns the first
   session. The launch log gets one `bugkit_start` line.

```swift
@main
struct MyApp: App {
  @StateObject private var model: AppModel
  private let bugs: BugKitSession

  init() {
    let model = AppModel()
    var options = BugReporterOptions()
    options.dictation = true
    options.launchHookPrefix = "APP"
    let bugs = BugKit.start(prefix: "app", options: options, cloudKitContainer: "iCloud.com.example.BugKitReports") {
      hooks, log in
      hooks.screen = { model.screenName }
      hooks.context = { ["screen": .string(model.screenName)] }
      hooks.microphoneBusy = { model.inCall }
    }
    model.log = bugs.log
    self.bugs = bugs
    _model = StateObject(wrappedValue: model)
  }

  var body: some Scene {
    WindowGroup { ContentView().environmentObject(model).bugReporting(bugs.reporter) }
  }
}
```

`Tests/Adoption/StartAdoption.swift` compiles this shape against the iOS SDK.

**Deprecated for iOS apps: wiring the steps by hand.** The example below opens the log, installs crash capture,
prunes, and makes the reporter one by one. It still works, and the pieces stay supported for the watch, extensions
and special cases, but an iOS app should call `BugKit.start` so every app does the same steps the same way (two apps
never pruned, none prepared delivery before the dialog, each restarted delivery its own way). There is no compiler
deprecation, so an app that must use a piece is not warned for it.

The example below uses your app’s `AppModel` and `ContentView`; adapt the hooks to your model.

```swift
import BugKit
import SwiftUI

@main
struct MyApp: App {
  @StateObject private var model: AppModel
  @StateObject private var reporter: BugReporter
  let log: SessionLog
  let whatsNew = WhatsNewSeen.bundledFeed()                            // whats-new.json from scripts/whats-new.sh

  init() {
    let log = SessionLog(prefix: "app", fields: ["build": "1.0 (42)"])
    self.log = log
    CrashReports.shared.install(logger: log.logger)        // MetricKit, signal and exception files, announced once
    BugStore().pruneLogs(logger: log.logger)               // logs older than 30 days, except reported ones
    let model = AppModel(log: log)
    _model = StateObject(wrappedValue: model)
    var options = BugReporterOptions()
    options.another = .keepMoment                          // or .recapture: a fresh picture for each report
    options.dictation = true                               // needs the speech and microphone usage strings
    options.privacyNote = "Nothing leaves this device until the developer pulls it."
    options.launchHookPrefix = "APP"                       // SIMCTL_CHILD_APP_BUG="a|b" in simulator checks
    _reporter = StateObject(wrappedValue: BugReporter(hooks: BugReporterHooks(
      screen: { model.screenName },                              // "home", "playback"
      context: { ["exercise": .string(model.exercise), "playhead": .double(model.playhead)] },
      sessionLog: { [log] in log.position },                     // ("logs/app-20261010-150000.jsonl", 84442)
      logger: log.logger,                                        // bug_report lands in the session log
      extraFiles: { folder in                                    // optional: e.g. the clip at the playhead
        try await model.exportClip(to: folder.appendingPathComponent("clip.mov"))
        // Window snapshots can omit video layers; render the playhead frame from the clip.
        try await model.writeFrame(to: folder.appendingPathComponent("frame.jpg"))
        return ["clip.mov", "frame.jpg"]
      },
      microphoneBusy: { model.inCall },
      flushLog: { log.flush() }), options: options))
  }

  var body: some Scene {
    WindowGroup {
      ContentView()
        .environmentObject(model)
        .bugReporting(reporter)  // shake (hard or gentle), or ⌘I on a hardware keyboard
        .onAppear { reporter.runLaunchHooks() }
    }
  }
}

// Anywhere a button is easier than a shake (an iPad on a stand):
BugReportButton(reporter: reporter)
// The home screen's What's new line, with its ✕, and the list it opens:
WhatsNewRow(feed: whatsNew, logger: log.logger) { showWhatsNew = true }
NavigationStack { WhatsNewView(feed: whatsNew, logger: log.logger) }
```

- Apply `.bugReporting(reporter)` to each window's root view with the same reporter. `BugReportButton` and ⌘I
  open the report in their own scene's window. For a custom button, pass its window to
  `reporter.open(from: .button, in: window)`. With `open(from:)` or a nil window, BugKit prefers an active
  scene over an inactive one on screen, even if only the inactive scene has a key window. With two active
  scenes side by side, either can win. BugKit prefers the key window within the chosen scene.
- `reporter.shakeEnabled = false` ignores shakes, for example during a run where the phone is in a pocket (EA
  story 037).
- BugKit hears iOS's shake at `UIWindow`, so a shake over a sheet, an alert or a focused text field still opens
  the report. Only the shaken window's scene opens it, so each scene can have its own `.bugReporting`. Remove any
  app-owned `ShakeDetector` or `UIWindow.motionEnded` override: two overrides collide.
- `reporter.lastStatus` says "Problem logged. Thanks." after a save, for a status line, "Problem logged, without its
  picture or files" when only its folder could not be made, and "The report was not saved" when bugs.jsonl did not
  take it. The dialog closes or empties only once the report is saved: until then it says
  "Saving…", and when the save fails it stays open with the note and the reason, so the person can try again, or take
  the words with *Copy note* (bug-pqh5). The note and the picture can't be changed while it saves. A custom
  sheet calls `await reporter.save(another:)`, which returns the outcome, or `reporter.log(another:)`, which does not
  wait for it; it shows `reporter.flow.isSaving` and `reporter.saveProblem` itself.
- `reporter.onOutcome = { outcome in ... }` (and the published `reporter.lastOutcome`) says what became of the report
  (#120): `.saved(id:queued:)` once bugs.jsonl holds it (`queued` when the CloudKit delivery took it to upload; the
  upload itself is later and not reported), `.failed(id:)` when bugs.jsonl did not take it (it is not uploaded then, so
  logging the kept note again files it once; reports nobody can log again, such as automatic ones and those from
  `writer.save`, are still handed to the delivery; for a sheet of your own that calls the writer, see
  [a sheet of your own](#a-sheet-of-your-own)), `.cancelled` when the
  dialog closed without saving or could not be shown. Show "Sent ✓" on `.saved`, not when the dialog closes. "Log it
  and another" gives one `.saved` per report. Outcomes arrive as they finish: a save is asynchronous, so a report's
  `.saved` or `.failed` can arrive after a later `.cancelled` (for example "Log it and another" then Cancel), and
  `lastOutcome` is the most recent outcome, not the state of the open dialog. Show "Sent ✓" on any `.saved` rather
  than resolving on the first outcome after `open`.
- `log.status(every: 5) { [...] }` writes a periodic status line.
- Add `memory: true` to include resident memory (`rss_mb`); create the logger with `clocks: [.wall, .mono]`
  to include wall-clock and host-uptime timestamps. See [logging conventions](ops/logging.md).
- For an app-owned `[String: Any]` logger, use `{ type, fields in log.event(type, fields.mapValues(\.foundation)) }`.
- `WhatsNewRow` and `WhatsNewView` also build on macOS. The UIKit reporter remains iOS-only.
- `RecentSegments.covering(segments, now:, seconds: 90, start:, end:)` picks the recorded segments for `extraFiles`.

For Apple dictation, add `NSSpeechRecognitionUsageDescription` and `NSMicrophoneUsageDescription` to Info.plist before setting `dictation = true`. A cloud provider that does not require Apple Speech needs only the microphone usage description.

4. **What's new** is a build phase. With XcodeGen:

   ```yaml
   preBuildScripts:
     - name: What's new
       script: '"$BUILD_DIR/../../SourcePackages/checkouts/bug-kit/scripts/whats-new.sh" "$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/whats-new.json" --repo "$SRCROOT" --base-url "https://github.com/<owner>/<repo>/blob/main/docs/stories/"'
       basedOnDependencyAnalysis: false
   ```

   Script fixes are merged without a tag, so the package checkout can hold old scripts; to run the current ones,
   find them with `scripts/bugkit-scripts.sh` ([scripts from one place](ops/releasing.md#scripts-from-one-place)).

   - It reads the last 30 days of `git log` and the stories in `docs/stories/`, in the "### User Story NNN:" and
     "- **Summary:**" form.
   - A commit counts when its subject starts with "Story NNN:", ends with "(story NNN)", names the story in its
     message, or names an issue that a story's Issues line lists.
     Issue-first brackets also work: `Add the panel (#12; story 007)` and
     `Fix two things (#12, #13; stories 007, 004)`. The first named story and first issue are used;
     each story still appears at most once per change. A merge's own title is not read for this.
   - Lines for the reader go in `docs/whats-new/2026-10-06.md`, one file per roll-out, named by its
     day, a second that day `2026-10-06-2.md`: two to five plain lines on what they can now do, merged before the build.
     They stand at the top of their day, on the home row, and in Updates (story 101). With no file, a day has its rows.
   - Under them is one row per change (story 100): a merged pull request, or a commit made straight on the branch, on the
     day it was merged. A row with several stories says how many parts it has and opens to them. Its words are a
     `Whats-New: <words>` line, the merge's own or one of its commits', else the line for the story the merge names, else
     its first line. Put a `Whats-New:` line in a change that holds several stories: `--check` warns when it is missing.
   - A change that built no story and has no `Whats-New:` line is a small fix. A day's small fixes share one row, Fixes
     (story 102).
   - Tests can find a row that opens as `whats-new-change-<sha>` (`whats-new-change-fixes`), and a part or a plain row as
     `whats-new-story-<n>`.
   - A commit also counts when a story's Status line names it, or a story's Issues or Status line lists the bead in
     the commit's title or message (#221); beads are known only when `.beads/metadata.json` names the prefix. The first
     commit a Status names built the story, so it shows the story's Summary, unless its title names a story; a later one
     shows its own words. A Status commit that is no longer in history is passed over.
   - In Status, use 7–40 lowercase hex characters. An id with both letters and digits or one in a `/commit/` link
     counts as written. For a bare id made only of digits or only of letters, the feed and both forms of `--check`
     look for a full commit id starting with those characters across the repository's refs and HEAD.
     This includes commits older than the feed or the change being checked.
   - Left out: commits typed `test`, `docs`, `refactor`, `chore`, `build`, `ci` or `style`, and reverts, unless they
     carry a `Whats-New: <words>` line (below). Give `--path` more than once to say what the app is
     (`--path app --path ':(exclude)app/Tests'`), and `--tooling 09-tooling.md` for a story file about building and testing.
   - A line `Whats-New: <words>` in the message of a commit that reaches a story gives the words to show;
     `Whats-New: none` leaves the commit out.
   - A subject that starts with "Story NNN:" shows its story's Summary. Other words taken from a subject become
     a sentence: a conventional-commit prefix (`feat(widgets):`, `fix:`) and a bead id at the end (`(bead my-app-slpk)`, or
     `(my-app-slpk)` when `.beads/metadata.json` names the prefix) are left out. An area label (`Chat: …`) stays.
     A bracket at the end that holds a bead id among issues and stories (`(#12, my-app-slpk, story 007)`) is left out
     whole; its first issue becomes the change's issue when the subject gives no other. `(#12, #13)` alone stays.
   - If all stories live in `docs/stories.md`, pass `--stories "$SRCROOT/docs" --base-url
     "https://github.com/<owner>/<repo>/blob/main/docs/"`. The folder reader finds every
     `### User Story NNN:` heading in that file and links to `stories.md#user-story-NNN`.
     Other Markdown files with no story headings are ignored. `--stories` takes a directory.
   - Without git history it writes an empty feed and never fails the build.
   - `whats-new.sh --check origin/main..HEAD`, with the same `--path` and `--tooling`, fails when a branch changes the
     app and What's new would not mention it (story 039). Run it in the app's tests, and over
     `<last installed commit>..HEAD` with `--each-merge` before an install; never in the build phase. Exit 0 is fine,
     1 names the commits, 3 means it could not tell. It needs scripts version 2 (`bugkit-scripts.sh --min 2`).
   - `--fixed-reports` adds "Fixed in this build". The script reads the repo's issues with one `gh issue list`
     (20 s cap). A change whose commit closes an issue (`Fixes #12`) then carries that issue's bug-report ids
     (`<!-- bug-id:… -->`, which bug-listener writes). On the device, pass the reports to the views and each one
     shows its own fixed reports: `WhatsNewRow(feed: whatsNew, reports: reports, …)` and
     `WhatsNewView(feed: whatsNew, reports: reports, …)` with
     `let reports = (try? BugStore().readAll().reports) ?? []`. Without `gh`, auth or network, the feed simply has none.
   - The phase reads `.git` and writes into the bundle; the existing recipe sets
     `ENABLE_USER_SCRIPT_SANDBOXING: NO` on the app target.

## Automatic reports

Keep one reporter and invoke the failure hook only when the app's own check identifies a problem:

```swift
var options = BugReporterOptions()
options.auto.window = 600
options.auto.maxBytes = 5_000_000
// Pass options and flushLog to BugReporter at construction, then at a failure:
reporter.autoReport(reason: "call_failed", context: ["stage": .string("transcribe")], files: [callLog])
```

`autoReport` flushes the app's log hook, captures screen/log position, and schedules a save without a dialog,
with a picture of the screen. It does not await delivery. The saved report carries `source: "auto"` and `reason`; manual reports
omit both keys. A persistent per-reason window limits repeat triggers across relaunches. Use stable reason codes
so unique call IDs do not defeat the limit. Attachments share the configured byte budget, including
`session.jsonl` when `copySessionLog` is on (copied once, even if also passed in `files`); the picture, `report.json`
and the bugs.jsonl line are outside it. Oversized text logs keep their tail from a line start (`bug_report_auto_cut`); a
file that fails is logged as an `error` (`bug_auto_file`) and the rest are still attached; files with the same name
are kept as `call.jsonl`, `call-2.jsonl`. Manual reports still copy the whole session log. A Mac or Foundation-only caller can retain `BugAutoReporter(writer:options:)` and await
`report(reason:context:files:picture:)`; provide its own logger flush before calling, and a `picture` closure that
returns a `BugScreenPicture` if it can draw its window. The closure runs only for a report that is saved.

The picture is the window in front, taken once the report is sure to be saved. There is none when
`captureScreenshots` is off. When the app is not in front, or the screen [keeps itself out](#keep-one-screen-out),
`context.screenshot` says so.

The updated Mac listener files an automatic report with a reason-based title and `bug,auto` labels (beads:
`from-app,auto`), deduplicated by report ID. If GitHub labels do not exist, filing retries without labels.
Delivery waits for a reachable device. `autoReport(reason:)` does not capture the manual report's
interaction/accessibility snapshot; the manual diagnostic options below remain independent. An error shown on screen
(below) does attach it when `richDiagnostics` is on.

### Errors on screen file themselves

Every `BugProblemView` files an automatic report when it first appears, and again when its context or message
changes (story 019, #119). Nothing at the call site changes: a `BugReporter` sets itself as
`BugProblemFiler.current` when it is created, and the view hands its problem to it. The report has `reason` set to
the problem's `context`, the note is the problem's `copyText`, and its context holds the message, `where`, `build` and
each extra field. The screen and session log come from the reporter's hooks, and with `richDiagnostics` the recent
interactions and the accessibility tree are attached. It has a picture of the screen like any automatic report. What
the person sees does not change.

The per-reason window limits it: a context files at most once per `options.auto.window` (10 minutes), whatever its
message, and a skip is logged as `bug_report_auto_skipped`. Use a stable context ("Screen.operation"), never one with
an id in it. A context the app expects to fail (being offline, say) opts out:

```swift
BugProblem(message: "The Mac is not reachable", context: "Chat.offline", build: info.buildLine, autoFile: false)
```

An opted-out problem saves nothing and logs `bug_report_auto_skipped` with `auto_file: false`. A Foundation-only
caller can await `BugAutoReporter.report(problem:screen:log:diagnostics:picture:)` itself.

**Extensions.** A share or keyboard extension has no `BugReporter`, so it sets the filer itself, on a reporter whose
store is in the app group (see [App Group storage](#app-group-storage)). The app takes those reports at launch and
on each foreground, and its own delivery (CloudKit) uploads them:

```swift
// In the extension, once, before its UI appears:
let shared = BugStore(documents: group.appendingPathComponent("bugkit-share", isDirectory: true))
let log = SessionLog(prefix: "share", documents: shared.documents)
BugProblemFiler.current = .auto(
  BugAutoReporter(writer: BugReportWriter(store: shared, info: info, logger: log.logger)),
  screen: { "share" }, sessionLog: { log.position }, flushLog: { log.flush() })

// In the app, at launch and when it comes to the foreground:
await reporter.writer.adopt(from: BugStore(documents: group.appendingPathComponent("bugkit-share", isDirectory: true)))
```

`adopt(from:)` moves the extension's `bugs.jsonl` aside with one rename under the index lock (an extension saving
meanwhile finishes its line first or starts a fresh index), copies each report's files and session log into a new folder in the app's store, gives it the app's `app` and
`bundle` (the listener files by bundle) with the extension's bundle kept as `context.extension`, appends its line,
hands it to `delivery`, logs `bug_report_adopted`, and deletes the report's folder in the extension's store and the
index it moved aside. A report the app's store already
holds is never added twice, and a take that was killed is finished on the next call. An index moved aside is kept for
the next call when it cannot be read, the app's own index cannot be read, or a report in it was not written to the
app's store. Calls in one process run one at a time, so overlapping calls never take a report twice. Use a folder of
the group for the extension alone. The extension's `logs/` and rate-limit state (`bugs-auto.json`) stay where they are, so a
running extension keeps its session log and the window holds.

See [per-app adoption](migration.md#adopting-the-merged-features) before replacing a diagnostics gist or removing
an app's existing delivery path.

## Interaction and accessibility diagnostics

Rich diagnostics are on by default in every app that adopts BugKit (VISION), and one option turns them off:

```swift
var options = BugReporterOptions()
options.interactionLimit = 200  // 1...1,000 events retained per report
// options.richDiagnostics = false  // no breadcrumbs and no accessibility snapshot
```

Pass `options` to `BugReporter(hooks:options:)` and attach `.bugReporting(reporter)` to the app's root view. Interaction events go to the existing logger and a bounded in-memory buffer. At report opening, BugKit freezes the buffer and the accessibility snapshot alongside the screenshot. `.keepMoment` reports reuse this evidence; `.recapture` takes a fresh snapshot. The report's log position now names the captured moment rather than the later save time.

The report folder gains `interactions.jsonl` and `accessibility.json`, also listed in the report's `files`. These files are independent of the app's `extraFiles` hook. Their contents stay on the Mac when the listener files an issue, in a private project too; the issue lists their paths. Don't paste typed text from them into a public project's issue, or dictated text into any issue.

| Event | Evidence |
|---|---|
| `ui_touch_begin` | Original hit view's class, nearest accessibility identifier, coordinates and touch type |
| `ui_tap`, `ui_drag`, `ui_long_press` | Approximate touch classification, displacement, duration and tap count |
| `ui_touch_cancel` | A touch sequence was cancelled |
| `ui_control` | UIKit primary actions and value changes; switch/slider/segment state where available |
| `ui_scene` | [App activity across windows](report-format.md#ui-diagnostics) |

The observer uses a [public UIKit gesture recognizer](https://developer.apple.com/documentation/uikit/uigesturerecognizer) that never recognizes a gesture and cannot prevent the app's recognizers. It does not cancel or delay touches. It watches every active window of the app (two side by side are both watched); it cannot observe other apps or system keyboard contents. UIKit controls are registered at startup and as their view ancestors receive touches. SwiftUI gestures are visible as physical input, but virtual SwiftUI, keyboard and VoiceOver actions are not all exposed as UIKit controls.

For exact semantic actions, add a breadcrumb in the action handler:

```swift
reporter.recordInteraction("open_settings", fields: ["source": "keyboard"])
```

Add stable `.accessibilityIdentifier("settings-button")` values to views wherever possible. Automatic interaction events record identifiers and view classes, not entered text or accessibility labels. App-supplied semantic fields go through the app's logger as provided.

`accessibility.json` is a bounded traversal of UIKit subviews and [public accessibility containers](https://developer.apple.com/documentation/uikit/uiaccessibilitycontainer), with parent IDs, classes, frames, identifiers, labels, hints, values and traits, and the `text` of text fields and text views. It marks truncation after 500 nodes or depth 30. This is not the private VoiceOver/XCTest AX tree; some virtual SwiftUI elements may be absent. The file describes its scope and what is left out. A window with a screen that [keeps itself out](#keep-one-screen-out) gives no nodes.

BugKit omits the contents of secure, password and one-time-code fields. For text fields and text views it also checks
the full identifier, label and any placeholder for secret names. It recognises password, passcode, passphrase, PIN,
OTP, secret, token, credential, key, API key, code and pairing, including plurals and words joined to acronyms
such as `PINField`, `openAIKey` and `APIkeyField`. For other accessibility elements, a matching label or identifier
hides the value.

BugKit also looks for key and sign-in token patterns and its own pairing codes in the captured text. The general
pattern for runs of 32 or more word characters or hyphens requires both a digit and a letter in the first 64 characters
of a candidate. If the app displays a secret that these checks can miss, [keep that screen out](#keep-one-screen-out).
See the [report format](report-format.md) for the saved fields and limits.

For a custom UIKit flow, `AccessibilitySnapshot.capture(view)` exposes the same JSON snapshot. The lower-level writer accepts `BugDiagnosticsSnapshot` to attach pre-captured data.

### Reset What's new before UI tests

Create and retain `WhatsNewSeen(launchHookPrefix: "GRABBER", logger: logger)` in app initialization, before the home view first calls `showsRow`. Pass that same store to `WhatsNewRow`. CG tests can then launch with `GRABBER_WHATS_NEW_RESET=1` in `XCUIApplication.launchEnvironment` (or `SIMCTL_CHILD_GRABBER_WHATS_NEW_RESET=1` with simctl). Other apps substitute their prefix. Only the exact value `1` enables the hook.

The initializer synchronously clears `bugkit.whats_new_seen` and logs `bug_hook` with `whats_new_reset: true`. Custom defaults suites and keys are respected. Construct the store once per launch; recreating it during view rendering would reset a dismissal made during that launch. `reporter.runLaunchHooks()` handles report/shake hooks; it does not reset this store. Remove CG's manual plist deletion workaround after adopting this initializer.

### Let people remove screenshot attachments

Apps using `BugReportSheet` get the screenshot ✕ automatically after updating BugKit; no option is required. EA can remove its screenshot-drop workaround if present. CG must first adopt the shared sheet to receive this UI. Custom sheets call `reporter.dropScreenshot()`. Context and diagnostics remain attached. `.keepMoment` keeps the removal for subsequent notes; `.recapture` takes a new screenshot. The writer logs `screenshot_dropped: true` when explicitly removed; an ordinary capture failure does not set it.

### Delay automatic launch reports until the target screen is ready

`<PREFIX>_BUG_AFTER=<seconds>` controls when `<PREFIX>_BUG` captures and saves its reports. The default remains 2 seconds. Values must be between 0 and 86400 seconds (one day); invalid, negative, non-finite and larger values fall back to 2. Zero is allowed. Setting the delay alone does not create a report, and it does not change `_SHAKE_AFTER`, which accepts the same range and is ignored outside it. The `bug_hook` event includes `bug_after`.

For EA's cold-launch `bug_again` smoke check, set `SIMCTL_CHILD_SWING_BUG_AFTER=10` alongside `SIMCTL_CHILD_SWING_BUG="first of two|second of two"` when calling `simctl launch`. Tune the delay to that app's cold startup and assert that the clip/load event precedes each report. For XCUITest, set `SWING_BUG_AFTER` in `launchEnvironment`. This is a fixed delay, not a readiness signal, so a slow launch can still exceed it. Other apps substitute their own prefix.

## Voice input providers

Enable `options.dictation = true` for the microphone button and microphone menu. Apple Speech remains the default. Choose “Refresh microphones” to load the available ports and request mic permission if needed, then choose a mic before starting. The choice is retained in `bugkit.dictation_microphone`; before a fresh list is loaded, it is shown as “Saved microphone”. If the saved microphone is gone when dictation starts, dictation listens on Automatic and the choice is cleared (`dictation_input_unavailable`); a start the microphone refuses copies its case and the audio session around it. “Automatic” clears the preference and lets iOS route input. Opening a report never prompts for mic permission, queries inputs, or reconfigures audio.

Explicit Refresh temporarily activates a mixing audio session to discover inputs, then restores the app's category, mode, category options and preferred input. Before restoring a non-mixing category or options that duck or interrupt other audio, it releases the temporary session with `.notifyOthersOnDeactivation`; a busy deactivation error does not discard the listed inputs. Plain ambient or `.mixWithOthers` hosts keep their session active. Refresh can change audio routes or stop host playback, so apps should also return `true` from `microphoneBusy` during playback that must not be interrupted. After actual dictation capture, ambient sessions are deactivated as before.

Hosts with active recording should return `true` from `microphoneBusy`. BugKit checks it again after permission and provider startup, before each step of opening the microphone or listing the inputs, and once more when the microphone is open, and gives way if the host has become busy (bead bug-11qz). A dictation that rebuilds its microphone after a route change asks it again just before reopening the microphone, and stops with "The microphone is in use by this app" (`where: mic_busy`) rather than take it from the host (bead bug-gpw); that stop leaves the app's audio session as the app has it, without restoring or deactivating it (`restore_skipped: true`). The same holds for every stop (a failure, Stop, closing the report): while `microphoneBusy` returns `true` dictation leaves the session as the host has it rather than restoring its saved category, mode, options and preferred input or deactivating it, and logs `dictation_restore_skipped` (bead bug-tk1). So a host's `microphoneBusy` should describe its own audio, never this dictation's own listening or the floor it was granted. `microphoneBusy` is only a look: BugKit asks it when the dialog draws its mic button, while dictation starts and its microphone opens, before a rebuild reopens the microphone and before a stop hands the audio back, so it must never take anything. An app that keeps its own microphone floor also passes `acquireMicrophone`: BugKit calls it once per dictation, just before opening the microphone, when `microphoneBusy` has just answered `false`; return `true` once the app has given the floor to the dictation, `false` to refuse (dictation then stops with "The microphone is in use by this app", `stage: acquire`). Leaving it `nil` keeps the old behaviour (bead bug-0pg). To hear when the dictation gives the floor back, also pass `releaseMicrophone`: BugKit calls it once for each dictation whose `acquireMicrophone` returned `true`, when that dictation ends by any path (finish, a failure, Stop, closing the report, another app taking the microphone, a microphone that fails to open right after the take, or the `NoteDictation` being dropped mid-dictation), after it has put the audio session back and `NoteDictation.busy` is `false` (after an `abandon(why:)`, or a `stop(why:)` that gave up waiting, an audio call may still be under way); never for a refused take or a dictation that failed before taking (bead bug-9s9). Without `releaseMicrophone`, the dictation holds the floor only while `NoteDictation.busy` is `true`, so an app's floor should drop a holder that is no longer busy at its next request. Direct `NoteDictation` users can supply the same live check through its `hostMicrophoneBusy` initializer argument. `NoteDictation` takes the acquisition as `hostAcquireMicrophone` and the release as `hostReleaseMicrophone`.

The input is a preference: iOS decides the actual route, and headset selection may also change playback routing. A selected mic that disappears is cleared from the picker on refresh or at the next dictation start. A route change does not stop dictation (#142): when the audio engine is reconfigured, early or late (a headset settling at start, a USB microphone or headset taking the input mid-dictation, the input going back to the pick), BugKit rebuilds the input at its new format and keeps listening, the words so far kept; dictation allows up to three counted rebuilds in ten seconds before a flapping route stops it with `engine_config`. A change in the 1.5 s after a rebuild starts is logged as `recheck` and checked once at the end of that window (bead bug-vxw, CG #1698). If the engine is still stopped, the replacement checks the input when its format is ready. A confirmed input change counts toward the flapping limit and renews the recovery allowance. The same input or an unavailable input identity gets one uncounted recovery rebuild per counted change. Changes while a rebuild or recheck is pending are logged as `settling`. Each rebuild waits up to 2 s for a microphone with no audio format yet (0 Hz), or up to the start's 15 s while no audio has come yet. The first change after a start is rebuilt at once, as before. Every engine reconfiguration is logged as `dictation_engine_config`, and every route change while capturing as `dictation_route_change` (reason, input port types before and after, the start input, the current input, the pick, and the action: `keep`, `follow` or `back_on_pick`); the copied error's `where` says what stopped the microphone (`engine_config`, `mic_busy`, `interruption` or `audio_overflow`). Switching inputs from the picker during a dictation is still disabled; the route itself is followed. Actual USB/Bluetooth hardware routing needs verification on a device.

When an audio-session interruption begins during capture, dictation stops and shows “The microphone was interrupted. Your note is still here.” Typed and spoken text stay in the note. When the interruption is another app taking the microphone (the default reason, not after a suspension: a dictation keyboard such as Wispr Flow, a call), it is not an error: `problem` stays nil, so nothing is auto-filed, and `NoteDictation.notice` is set to “Mic taken by another app, tap to resume” (`NoteDictation.micTakenNotice`) until the next dictation starts, `stop(why:)` or `abandon(why:)` is called, or the sheet begins a fresh report. Later failures in that dictation, and a resume that cannot start, are logged as `dictation_error` and keep the notice without setting `problem`. The report sheet shows it as a button that dictates again; an app with its own dictation UI should show `notice` the same way, since it never reaches its `BugProblem`. An ended notification or one with a missing or unrecognized phase leaves dictation running. See [dictation interruption records](report-format.md#dictation-interruption-records) for the session log fields.

When a dictation fails (bead bug-gabe), the first failure sets `problem` and `problemState` at once. Later failures in the same dictation are logged as `dictation_error`. The dictation stops sending microphone audio and stays busy (`processing`) for up to a second while words the provider had already handed over reach the note. A clean stop still sends the audio already captured and returns true from `finish(why:)`, including when capture was interrupted and the problem is shown. Even if a custom provider's finish, cancel or stream hangs, every waiting `finish(why:)` returns false when the failed dictation ends, and the old provider cannot affect a new dictation.

### What the microphone's states mean

With a Bluetooth output, starting can block for over a second, so BugKit opens and closes the microphone off the main thread (bead bug-11qz). `NoteDictation.starting` is true from the tap until the first audio arrives, and only then is `listening`. With no audio after 5 seconds `noSoundYet` becomes true: show `NoteDictation.noSoundNotice`, as the report sheet does, in place of your "starting" words. After 15 seconds the start ends with a `problem`. `processing` stays true until the microphone is closed and your audio session is back.

`toggle` stops a dictation that is starting as well as one that is listening, so leave your mic button enabled while `starting`. `finish(why:)` never holds the main thread. `stop(why:)` returns with the microphone closed and your audio session put back, so call it, and not `finish`, on the line before your own call or recording starts. For that it waits for audio work still under way, for 3 seconds at most; past that it returns anyway, and that dictation then leaves your audio session as it is. When your call shouldn't hold the main thread at all, `finish` the dictation, wait asynchronously until it is no longer `busy`, for as long as you like, and then call `abandon(why:)` if it still is: it returns at once, keeps the words so far, and nothing that dictation still does touches your audio session, except an audio call the system hasn't returned from yet. Observe `AVAudioSession` and `AVAudioEngine` notifications with `queue: nil` and hop to the main actor yourself: an observer with `queue: .main` holds the poster until the main thread is free, which can cost such a `stop` its full 3 seconds.

### The microphone picker and input level on every voice input

The report dialog shows the microphone menu and a live input level meter under the note. An app with its own voice input built on `NoteDictation` gets the same controls by placing `BugVoiceInputControls(dictation:)` beside its mic button. Create the `NoteDictation` in an initializer, as the reporter is created above, because a property initializer cannot use the app's log or model:

```swift
struct MessageField: View {
  @StateObject private var dictation: NoteDictation
  @State private var text = ""

  init(log: SessionLog, model: AppModel) {
    _dictation = StateObject(wrappedValue: NoteDictation(
      logger: log.logger, hostMicrophoneBusy: { model.inCall }))
  }

  var body: some View {
    HStack {
      TextField("Message", text: $text)
      Button { dictation.toggle(note: text) { text = $0 } } label: {
        Image(systemName: dictation.listening || dictation.starting ? "stop.circle.fill" : "mic.circle.fill")
      }
      BugVoiceInputControls(dictation: dictation)
    }
    // Leaving the screen mid-dictation ends it here, keeping the words so far in `text`.
    .onDisappear { dictation.stop(why: "closed") }
  }
}
```

Stop the dictation yourself when its view goes away, as above: the sheet does the same. A `NoteDictation` that is dropped while it is still busy (its view or model goes away, and nothing called `stop(why:)`) ends anyway: it stops capture, puts the audio session back, cancels the provider, logs `dictation_stop` with `why: deinit` and calls `releaseMicrophone` once if it had taken the floor (bead bug-28f). That is the safety net, not the way to end one.

Two `NoteDictation`s in one app (the app's and the reporter's) must not record at once. Either fold the app's into the reporter's check, `microphoneBusy: { model.inCall || appDictation.busy }`, keeping the app's `NoteDictation` somewhere both can reach, such as the model; or have the app's mic button use the reporter's own, `BugVoiceInputControls(dictation: reporter.dictation)`, so there is only one. Either way the saved microphone (`bugkit.dictation_microphone`) is shared.

The pieces are public too: `BugMicrophonePicker(dictation:)` is the menu, and `BugInputLevelMeter(level:)` draws `NoteDictation.level`, a `DictationInputLevel` whose `value` is the RMS of each captured buffer in dBFS mapped linearly from -60 dB (0) to full scale (1), rising at once and falling smoothly, published about 20 times a second on the main actor, and 0 whenever dictation is not listening. The level is its own observable object so only the meter redraws that often, not every view observing the dictation. An app with its own capture (not `NoteDictation`) can draw its level with `BugInputLevelMeter(value:)`. Each view takes an accessibility identifier (`accessibilityIdentifier:`, or `identifierPrefix:` on the combined view; defaults `voice-input-microphone-picker` and `voice-input-level`). These views are iOS only, like the report sheet.

Apple Speech, the default, can be told which words to expect: names, places and terms it would otherwise mishear. Make the provider yourself in the same hook:

```swift
let hooks = BugReporterHooks(
  logger: log.logger,
  dictationProvider: { AppleDictationProvider(words: model.projectNames, logger: log.logger) })
```

An app's own `NoteDictation` takes the same closure as `providerFactory:`. The closure runs on the main actor as each dictation starts, so a changed list reaches the next dictation. Keep the list in memory to avoid delaying startup. Pass the logger so the provider can record `dictation_pause`.

By default Apple Speech gets no hints. Put the most important names or terms first, one or two words each. BugKit skips blank entries and passes the first 100 remaining entries in order, including duplicates. These hints can improve recognition. BugKit never logs the list or includes it in a report or an error.

For Deepgram, keep the vendor key in the app's key store, or have your server issue a short-lived access token:

```swift
var options = BugReporterOptions()
options.dictation = true
let hooks = BugReporterHooks(
  logger: log.logger,
  dictationProvider: {
    DeepgramDictationProvider(credential: {
      .accessToken(try await speechServer.fetchDeepgramToken())
      // Or: .apiKey(try await keyStore.deepgramKey())
    })
  })
let reporter = BugReporter(hooks: hooks, options: options)
```

`fetchDeepgramToken` and `keyStore` are your app's code; BugKit does not provide a token server or store keys. Deepgram receives audio when this provider is selected, so the app's voice-input/privacy text should describe that. No vendor credentials or spoken text are written into dictation event logs. The adapter uses [Deepgram's streaming Listen API](https://developers.deepgram.com/reference/speech-to-text/listen-streaming), with Nova-3 by default, configurable model/language, and [API-key or temporary-token authentication](https://developers.deepgram.com/guides/fundamentals/token-based-authentication). It sends `CloseStream` and drains final results before saving.

To use your own server/library, conform an actor or a Sendable type to `BugDictationProvider`, then return a fresh instance from the same hook. `start()` returns an `AsyncThrowingStream<String, Error>`. Each value is the complete spoken text so far, replacing the previous spoken value. BugKit prefixes the text typed before dictation. Audio chunks passed to `appendAudio` are mono signed little-endian PCM16 at 16 kHz. `finish()` must drain final text and close the stream; `cancel()` must promptly unblock network work and close the stream behind the values already in it: after a failure BugKit calls it, then reads those last words, waiting at most a second for both. The capture queue is bounded; a service that falls behind reports an error rather than dropping words silently.

“Log it” and “Log it and another” wait for the provider's final words. When “Log it and another” is used while dictating, the fresh report starts listening again by itself, in either `options.another` style; a restart that cannot happen (host holds the mic, permission withdrawn) shows the usual dictation problem and each attempted restart is logged as `dictation_carried`. A finish failure keeps the sheet and current note open. Cancel/dismiss invalidates permission, audio and provider callbacks so they cannot write into a later report. The UI shows startup/finish progress and disables duplicate operations.

Apple dictation treats zero-duration partial timing as unavailable, so a later timing revision does not append that partial again. It uses the duration of submitted PCM audio to recognize a genuinely later stretch, and final corrections replace the current stretch. A cumulative final that starts before the current stretch replaces only the earlier stretches its clock overlaps, even when it revises their words; untouched earlier stretches stay. After a clock reset, or without ranges for earlier stretches, which stretches a final covers is ambiguous, so completed speech is kept and the final revises only the current stretch. `DictationJoin` callers can pass `observedAudioEnd:` (the submitted audio duration when observing a result); without timing evidence it favors a revision over guessing that speech restarted. This avoids text-based deduplication and retains deliberate repeated timed utterances. The one text check: a single transcript that is exactly one phrase of two or more words twice with nothing between ("…to archiveI should…", which on-device recognition can hand over) is kept once; a one-word double, or a phrase repeated with a space or comma, stays as spoken.

A private app's audio capture and Deepgram engine were the design reference for input selection and streaming segment finalization. Its `Engine` interface is different; an existing app-owned engine needs a `BugDictationProvider` adapter. Apps already using the shared BugKit report sheet get the mic menu when they enable dictation. CG/EA can opt into Deepgram by adding the factory hook; Mac apps can use the provider API with their own PCM capture, since the shared report sheet and mic picker are iOS views.

## BugKitTracing: where the time went

BugKitTracing (`.product(name: "BugKitTracing", package: "bug-kit")`) sends traces to an OTLP/HTTP collector as JSON.
It links nothing else from BugKit. Store the user's collector setting in the app, leaving the key unset until they
save a value. Use `TraceCollector` to resolve the address at launch.

```swift
import BugKitTracing

let saved = UserDefaults.standard.string(forKey: "trace_collector")  // nil: never changed; "": turned off
let collector = TraceCollector.address(saved: saved, cockpit: cockpitURL)  // "" with no https Cockpit: off
Tracing.shared.start(
  TracingConfig(endpoint: URL(string: collector), cockpit: cockpitURL, service: "my-app", version: "1.2 (34)"))
```

The `cockpit` argument to `TraceCollector.address` accepts a `URL?` or a `String`. The string overload trims
whitespace and newlines before parsing. For a Settings placeholder, pass `saved: nil` to show the derived address.
When supplying an endpoint directly to `TracingConfig`, pass the full traces URL. An unusable endpoint leaves
tracing off and `start` returns `false`.
See the [collector defaults and endpoint requirements](superpowers/specs/2026-12-03-tracing-design.md#behaviour).

```swift
try await Tracing.shared.trace("chat.send", kind: .client) { span in
  var request = request
  Tracing.shared.propagate(span, in: &request)  // adds traceparent for the Cockpit only
  span.set(.httpRoute, .word("/chat"))
  let (data, _) = try await URLSession.shared.data(for: request, delegate: TraceRedirectDelegate())
  …
}
```

- Time steps, never frames: launch, network calls, saves, model or speech calls, shares and sends.
- Names and words must be written in the source (`StaticString`). Text made while the app runs doesn't compile.
- Send every propagated request with `TraceRedirectDelegate`, as the task's or the session's delegate. It takes
  `traceparent` off when a redirect leaves the Cockpit.
- A background session must not propagate: it follows redirects without asking a delegate.
- Call `flush()` when the app goes to the background. What can't be sent is dropped.
- For frames, make one `FrameSampler` per timing thread after `start`, and call `begin()` and `end(_:stage:)`.
- For camera frames, make one `FrameSampler(window: "camera.window", budgetMs: nil)` per stage (any window name), so
  camera windows stay apart from the screen's and keep no frame only for being over 16.7 ms (story 075).

## BugKitCamera: the camera feed

BugKitCamera (`.product(name: "BugKitCamera", package: "bug-kit")`) is the camera feed Magic Monitor and Hand Control
share (stories 080–081). It links nothing else of BugKit. `CaptureQuality`, `chooseFormat`, `chooseFrameRate` and
`RateMeter` are platform-free; `CameraSource` and `VideoFileSource` are macOS and iOS.

```swift
import BugKitCamera

let camera = CameraSource(
  queue: pipelineQueue,
  options: .init(
    label: "com.example.app.session", event: { SessionLog.shared.event($0, $1) }, logger: Log.camera,
    dropped: { /* on pipelineQueue */ }, interrupted: { why in /* on main */ })
) { pixelBuffer, hostTime, cameraID in /* on pipelineQueue */ }
camera.use(CameraSource.devices(hiding: ["OBSBOT Camera Extension"])[0], quality: .standard)

let clip = VideoFileSource(url: clipURL, queue: pipelineQueue, event: { SessionLog.shared.event($0, $1) }) {
  pixelBuffer, hostTime, cameraID in /* cameraID == VideoFileSource.cameraID */
}
clip.start()
```

- Frames are BGRA and IOSurface-backed, timed on the host clock, on the queue you pass.
- `event` receives the `camera.*` session-log lines; pass the app's own log so they land beside its other events.
- An app's own camera rules (which camera opens first, a USB check, a bit rate for its recorder) stay in the app.

## BugKitPrivateBrowsing: is this browser window private?

BugKitPrivateBrowsing (`.product(name: "BugKitPrivateBrowsing", package: "bug-kit")`) holds the rules that tell a
private browser window from a normal one (story 090). It is Foundation only and links nothing else of BugKit. The app
reads the window through Accessibility and passes the strings in.

```swift
import BugKitPrivateBrowsing

// Safari names the window's profile in its tab-group button's AXIdentifier; other browsers mark the title.
let profile = PrivateBrowsing.isSafari(bundle: bundle)
  ? PrivateBrowsing.safariProfile(toolbarIdentifier: tabGroupButtonIdentifier) : nil

// Before storing a window: title and URL are nil when it is private.
let kept = PrivateBrowsing.redact(bundle: bundle, title: title, url: url, profile: profile)

// Before sharing what a window shows: also true for a browser window with no title.
guard !PrivateBrowsing.withholds(bundle: bundle, title: title, profile: profile) else { return }
```

- `isPrivate` and `redact` answer for a window recognised as private. A browser window whose title could not be read is
  not recognised, so `redact` keeps its URL; use `withholds` where that would be a leak.
- Only the listed `browsers` and their beta, dev and canary builds are checked. A browser not in the list is never
  private: add it here, with the marker read from a real window.
- Listed does not mean verified. The markers were read from real Edge, Chrome, Safari and DuckDuckGo windows, in
  English. Brave, Firefox and Safari Technology Preview use assumed markers, and no private window of Arc or Vivaldi has
  been seen. A private window with another marker, or in another language, is taken for a normal one.

## VoiceKit: speech to words in an app or a keyboard

VoiceKit is the package's second library (`.product(name: "VoiceKit", package: "bug-kit")`), with no UI and nothing
from BugKit, so a keyboard extension can link it (bug-kit#26). It is not in 0.3.18 or earlier. Stories 050–052 and 054–056; designs in
`docs/superpowers/specs/2026-12-02-voicekit-design.md` and
`docs/superpowers/specs/2026-12-03-voicekit-microphones-design.md`.

```swift
import VoiceKit

var options = DeepgramSpeechEngine.Options()
options.finalization = .live            // or .service (exact, slower) or .forced(every: .seconds(1))
let engine = DeepgramSpeechEngine(options: options) { event, fields in
  log(event, fields)                      // counts, durations and modes only
}
let segments = try await engine.start { .apiKey(key) }
let reader = Task { @MainActor in
  for try await segment in segments { segment.isFinal ? commit(segment.text) : showPending(segment.text) }
}
do {
  try await capturePCMUntilStopped { pcm16 in
    try await engine.appendAudio(pcm16)
  }
  try await engine.finish()
} catch {
  await engine.cancel()
  _ = await reader.result
  throw error
}
try await reader.value
```

- Your capture loop feeds 16 kHz mono PCM16 and returns after it has sent the last chunk. Empty chunks are ignored;
  a chunk that ends mid-sample throws `invalidAudio`. The five-second
  `finish()` deadline covers the stop request and final results.
- Pass a key or token to each Deepgram `start` call. VoiceKit sends it in the WebSocket handshake to
  `api.deepgram.com` using the `token` or `bearer` subprotocol.
- `AppleSpeechEngine` (iOS) uses `start()` and requires on-device recognition. The app requests speech permission.
- Keep reading segments while audio flows. If 64 are waiting unread, the next one ends the session with
  `segmentOverflow`; the ones already waiting can still be read.
- Call `SpeechTranscript.update(segment)` for each segment to get the whole note.
- Session failures use `SpeechEngineError` and carry no words, reply body, address or key. A refused key is
  `credentialRejected` and a device with no network is `noNetwork`, each only when the session never connected. Any
  other failure to connect is `connectionLost`, and so is every connection lost after it was made, whatever the cause. Cancellation uses `CancellationError`.
- `MicrophonePicker` (stories 054–056) lists microphones, remembers a pick and keeps it while recording. Make one
  with `SystemMicrophoneSession()` and `MicrophoneStore.defaults()` (pass your own `UserDefaults` in an extension).
  Set your category and activate first, then call `start()`; call `routeChanged()` on
  `AVAudioSession.routeChangeNotification`, and `stop()` when recording ends. It never changes the category, mode
  or activation, so a call keeps `.voiceChat`. It makes at most two requests (for the pick or Automatic) until the mics
  on offer change, you pick again or a new recording starts; a failed request, or one past the limit, returns `.refused`.
  The exception is a `start()` that forgets a missing pick: it returns `.forgotten` and only logs the failure.
  If the list of mics can't be read or is empty and the pick isn't in use, it returns `.unreadable` at once: recording
  uses whatever mic the system is using, and no try is used. It reads the list again for about 3 seconds and asks for
  the pick when it can; after that it logs `microphone_unreadable` once, and a later `routeChanged()` asks.
  Re-arm your own tap when the input's format changes. Each app still
  feeds the engine audio itself; `SpeechInput` is the seam for sharing that.

## macOS storage and Command Line Tools

`BugStore()`, `SessionLog(prefix:)` and `CrashReports.shared` share `BugStorage.defaultDirectory`.
On macOS this is `~/Library/Application Support/<bundle ID>/`; an unbundled SwiftPM/command-line app uses
its executable name, such as `lcd-timer`. iOS and watchOS continue using their app-container Documents folder.
Report and log paths remain relative to the root, so the same report format works on every platform.

Existing explicit directories remain authoritative. An app such as Magic Monitor using
`~/Library/Application Support/MagicMonitor` can retain that store; pass the same root to `SessionLog` and
its `crashes` child to `CrashReports.install(folder:logger:)`. Updating does not move or delete existing
reports from `~/Documents`. If an app previously used the old defaults, retain an explicit old root while
draining it, or move its owned evidence deliberately before switching all three writers together.

The What's new views, the Mac update banner and the busy mark are available to Mac apps. What compiles for native
macOS keeps its state in explicit SwiftUI wrapper storage and has no `#Preview`: Command Line Tools-only SDKs do not
ship the plugins that `@State` and `#Preview` need. Code native macOS never compiles may use both.
`WhatsNewSeen` remains a Foundation API. CI builds and runs the CLT-only consumer in `Tools/CLTConsumer`.
A desktop-only GUI test presses the Mac row's ✕ and checks the row disappears and stays hidden; headless CI
skips it, so run it on a logged-in Mac with `BUGKIT_GUI_TESTS=1 swift test --filter WhatsNewMacDismissTests`.

## App Group storage

For a host app that shares evidence with an extension, point the store and log at an explicit directory inside the App Group. Enable the same App Group entitlement on the host and whichever extension writes its own evidence. Resolve it through `FileManager`; do not hard-code the container's UUID or silently fall back to the app's private Documents.

```swift
guard let group = FileManager.default.containerURL(
  forSecurityApplicationGroupIdentifier: "group.com.example.myapp"
) else { fatalError("Missing App Group entitlement") }
let documents = group.appendingPathComponent("Documents", isDirectory: true)
try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
let store = BugStore(documents: documents)
let log = SessionLog(prefix: "host", documents: documents)
CrashReports.shared.install(folder: documents.appendingPathComponent("crashes"), logger: log.logger)
let reporter = BugReporter(
  hooks: BugReporterHooks(sessionLog: { log.position }, logger: log.logger, flushLog: { log.flush() }),
  store: store)
```

Keep report paths relative to this `documents` root. Add `"app_group": "group.com.example.myapp"` to this app's listener entry; it then pulls the group's `Documents` through `appGroupDataContainer`, including logs and crash evidence. Existing entries without `app_group` still pull the app container. [Listener configuration](ops/listener.md#configure) includes the full entry and backfill commands.

For memory-constrained keyboard extensions, link BugKit into the **host target only**: leave the `BugKit` product out of the extension's package dependencies and Link Binary With Libraries phase (with XcodeGen, list the `BugKit` product under the host's `dependencies` only; the extension can still link the separate [`BugKitKeychain`](#a-keychain-item-of-your-own-bugkitkeychain) product and [VoiceKit](#voicekit-speech-to-words-in-an-app-or-a-keyboard)), and keep the extension's existing minimal evidence writer. The host can read or attach that evidence through its hooks. Use distinct filenames or process prefixes for host and extension logs; this directory example does not establish cross-process safety for shared log/crash writers.

An extension that does have room can link BugKit: `BugReport`, `BugStore`, `BugReportWriter` and `SessionLog` compile with `APPLICATION_EXTENSION_API_ONLY = YES`. `BugReporter`, `BugReportSheet`, `BugReportButton` and `.bugReporting` use `UIApplication` and are unavailable in iOS application extensions, so using them there is a compile error. CI compiles an extension consumer of the model and store, and checks that one constructing `BugReporter` is rejected. Extension-safe does not mean small: host-only linking is still the setup for a 20 MB keyboard budget.

## What a report shows

Leave pictures and rich diagnostics on, also in an app that shows private text. A report goes from the owner's device to
the owner's Mac, and what was on screen is what settles most bugs. Where the picture goes from there is the listener's
decision, not the app's:

- A private GitHub project's issue shows the picture. Any other issue names its place on the Mac
  ([listener](ops/listener.md#the-picture-in-the-issue)).
- An app whose screens show dictated text keeps its pictures on the Mac with one
  [listener setting](ops/listener.md#keep-an-apps-screen-out-of-its-issues).
- A screen that shows a key or a pairing code [keeps itself out](#keep-one-screen-out) of every report.

The note, the app's context and the problem's fields are written into the issue as they are. Keep keys out of them,
and dictated text too; in a public project, also typed text.

`captureScreenshots` (default `true`) is the switch for an app that can't have pictures at all: off, the renderer is
skipped for the sheet, “Log it and another” recapture, automatic reports and launch-hook reports. Apps calling
`BugReportWriter` directly (`save` or `saveChecked`) own their `screenshotPNG` argument.

## A sheet of your own

An app that takes the note in its own sheet, a Mac app say, saves it with `saveChecked` (bug-ewd0). It says whether the
report was saved and what it lacks, and does not upload a report that was not saved, so the note can be logged again
and is filed once:

```swift
let saved = await writer.saveChecked(
  note: note, screen: "main", context: [:], screenshotPNG: nil, log: log.position, extraFiles: nil)
guard saved.isSaved else { return saved.failures.last?.message }  // keep the note and say why
```

- Clear the note only when `isSaved`.
- `failures` names each step that failed as the log does: `bug_index` when the report is lost, else what a saved report
  lacks (`bug_folder`, `bug_screenshot`, `bug_extra_files`, `bug_diagnostics`, `bug_session_log`, `bug_report_json`).
  There is no need to listen to the writer's logger for them.
- `writer.save` returns the report whether or not it was saved, and hands it to the delivery either way. Use it only
  for a report nobody can log again.

CI compiles this from `Tests/Adoption/OwnSheetAdoption.swift`.

### Keep one screen out

To keep a single screen out, and only while it shows, mark it:

```swift
PrivateScreen().keptOutOfBugReports()  // or .keptOutOfBugReports(isPrivate)
```

While it is in its window, and for a second after it closed, reports from that window have no picture and an empty accessibility tree. A report opened by a person or saved by a launch hook says why in its context, and so does an automatic report ([report fields](report-format.md)). The whole window is left out, so a sheet over the marked screen is too. The interaction breadcrumbs stay (touch positions, view classes and accessibility identifiers), as do the session log and whatever the app's own hooks attach: keep private words out of those.

## Private CloudKit delivery

This path is opt-in and intended for your devices on the same iCloud account. A phone on cellular can upload a
report while away from the Mac; the Mac's login-session listener downloads it on its next poll, files it in the
configured tracker and appends the agent's inbox line. Keep the Mac awake/online and the listener running.
Neither Bluetooth pairing nor `devicectl` reachability is required for CloudKit. `bugs.jsonl` and local evidence
remain available for the existing device pull. No runtime package dependencies are added.

The actual container, team and environment for Igor's devices live only in the Mac's
**`~/.config/bug-kit/cloudkit.json`**. Every agent reads its `container` and `environment` there. This document
and committed project files use the placeholder `iCloud.com.example.BugKitReports` and never real team IDs,
UDIDs, emails or account identifiers.

### Each app's agent

1. **Pin BugKit up to the next minor from 0.4.13, and commit `Package.resolved`**
   ([releasing](ops/releasing.md#pins-and-lockfiles)): `prepare(documents:)` below (uploading only reports saved
   after opt-in) and `BugKitAboutLink` are new in 0.3.3; 0.3.5 makes shake-to-report work over sheets and alerts.
   `BugKit.start(cloudKitContainer:)` below needs 0.4.17 or later; on earlier releases use the hand-wired form.
   - Xcode: **File › Add Package Dependencies** → `https://github.com/idvorkin/bug-kit` → **Dependency Rule:
     Up to Next Minor Version** → `0.4.13`. For an existing dependency, use the project's **Package Dependencies** tab.
   - XcodeGen: `packages: { BugKit: { url: https://github.com/idvorkin/bug-kit, minorVersion: 0.4.13 } }`.
   - SwiftPM: `.package(url: "https://github.com/idvorkin/bug-kit", .upToNextMinor(from: "0.4.13"))`.

   Existing senders on 0.3.0–0.3.2 stay compatible: their CloudKit report format works with the updated reader,
   and they do not call `prepare`. lcd-timer and Magic Monitor's Mac side need 0.3.1 or later for the Mac
   storage, CLT and listener fixes; 0.3.2 or later also stops dictated notes from repeating their words and adds
   the CloudKit reader's missing query index diagnostics.
2. Add **Signing & Capabilities → + Capability → iCloud**, check **CloudKit**, and select the shared container
   from the local config alongside any existing iCloud Documents containers. All sending apps and the Mac reader
   must have this same container authorized in their provisioning profiles. Do not reuse a Documents container
   without enabling CloudKit for it. Keep team/account/device identifiers in local configuration, not committed
   project files or docs.
3. Sign in to the same **iCloud user account** on the phone/watch and Mac. The developer signing account is a
   different requirement. Sender and reader must use the same **Development or Production** database
   environment: Xcode-installed debug builds use Development; TestFlight and App Store builds use Production,
   so deploy the schema before using them.
4. Retain **one delivery actor per store** for the app's lifetime and pass it to the reporter (or directly to
   `BugReportWriter`). Use the exact same store, including its App Group Documents path when applicable. `BugKit.start(cloudKitContainer:)` does all of this for an iOS app; the first snippet is the hand-wired form:

```swift
let delivery = CloudKitReportDelivery(
  containerIdentifier: "iCloud.com.example.BugKitReports", store: store, logger: log.logger)
try await delivery.prepare(documents: store.documents) // before exposing any report UI
let reporter = BugReporter(
  hooks: BugReporterHooks(sessionLog: { log.position }, logger: log.logger, flushLog: { log.flush() }),
  options: options, store: store, info: info, delivery: delivery)
Task { await delivery.start() } // launch; repeat on foreground
```

For a watch or Foundation-only caller:

```swift
try await delivery.prepare(documents: store.documents) // before exposing a writer
let writer = BugReportWriter(store: store, info: info, logger: log.logger, delivery: delivery)
let saved = await writer.saveChecked(
  note: note, screen: "watch", context: [:], screenshotPNG: nil, log: log.position, extraFiles: nil)
guard saved.isSaved else { return saved.failures.last?.message }  // keep the note and say why
```

[A sheet of your own](#a-sheet-of-your-own) says when to clear the note and what a saved report can lack.

CI compiles both snippets against the iOS and watchOS SDKs from `Tests/Adoption/CloudKitAdoption.swift`; keep
them identical when editing either.

The relevant entitlements are `com.apple.developer.icloud-services = ["CloudKit"]` and
`com.apple.developer.icloud-container-identifiers = ["iCloud.com.example.BugKitReports"]`; Xcode/provisioning
also supplies the container environment for iOS/watchOS apps. Enable the iCloud capability and select the
authorized container; do not manually add the Mac distribution reader's environment entitlement to their
entitlements files. Do not copy a signature's generated team-prefixed entitlements into source control.
A build whose executable is not signed with both entitlements for the container (an unsigned simulator or
UI-test build, or an app with iCloud Documents but not CloudKit) never creates a `CKContainer`: delivery
fails with `CloudDeliveryError.notEntitled`, is not retried, and reports stay local. A launch with nothing
to send makes no CloudKit call.
The app owns the opt-in preference: construct/pass delivery only when enabled. `stop()` stops
app-level retry timers; an already submitted CloudKit daemon operation may still finish.

**Only reports saved after opt-in are delivered.** Await `prepare(documents:)` before exposing the reporter or
writer: it durably records activation without contacting iCloud. The writer also prepares before any local
report work, protecting the first save even if the launch `Task` has not run. The first preparation records
the IDs already in `bugs.jsonl` as pre-opt-in history; those stay local for the device pull and are never uploaded. Every later
report is eligible by ID, not by its timestamp: if the app dies between saving and enqueueing, or evidence
cannot be staged yet, the next `start()` or save stages it again. Call `start()` at launch/foreground for
automatic retries; scheduling a launch `Task` alone does not establish the opt-in boundary. The boundary is
recorded once per store and container: if the app later turns delivery off and back on, reports saved while it was off are uploaded too.

Saving completes locally before a network request. The immutable outbox lives below
the store root at `bug-delivery/cloudkit-<container-hash>/`. Uploads explicitly allow cellular, use user-initiated QoS,
and are long-lived CloudKit operations so the system can continue an already submitted operation after the app
exits. Only an idle request times out after 60 seconds; a large upload over a slow cellular link is not cut off
by a total deadline. Its operation ID is persisted and callbacks reattach after restart. Stable report UUID
record IDs make uncertain acknowledgements safe to retry. Transient network and account errors, including a
signed-out iCloud account, retry automatically with exponential backoff (5 seconds up to five minutes),
respecting CloudKit's retry-after delay. Call `start()` at launch/foreground to resume work after termination;
`flush()` runs one pass and returns the uploaded count. Timers cannot run while iOS suspends an app, and new
retries still need a later app execution opportunity. A failed save that never submitted an operation is not
guaranteed to reach the Mac while the app remains suspended. Test that case on the device; do not infer it from
a local success message.

Reports iCloud confirmed are pruned on the device after 30 days: `BugKit.start` does it at launch, after delivery
starts; a hand-wired app calls `await delivery.pruneDelivered()` at launch (`olderThanDays:` changes the age). Each one's folder, index line and `sent/` marker go, and the launch logs one
`bug_reports_pruned` line (count, bytes), also when nothing went. A report not confirmed (pending, failed, skipped,
saved before opt-in, or uploaded without some files) is kept at any age; the log retention then frees the session logs no remaining report names
(bead bug-4w0).

Missing evidence stays local and logs `bug_delivery_pending`, without keeping retries alive; the next `start()`
or save tries again. Evidence that can never be staged (still over the limits below without its biggest files, or a path outside the store) is
given up on once: the outbox writes `skipped/<id>.json` with the reason, logs `bug_delivery_skipped`, and no
later launch contacts CloudKit for it. The report stays local for the device pull. One exception: a `too_large`
marker with no `trimmed` field is from a build that did not yet leave files out, so that report gets exactly one more
try. The marker is renewed with `trimmed` before the try and removed once the report is queued (bug-3b23). A report CloudKit refuses for
good at upload with an error CloudKit names as about that record (`assetFileNotFound`, `assetFileModified`,
`limitExceeded`, `constraintViolation`, `serverRecordChanged`, or a `partialFailure` whose item errors are all in
that list) is skipped the same way with `reason: rejected` and the error's `code`, and the outbox goes on with the
next report, so one refused report never holds the queue (bead bug-5mr). Every other refusal stops the queue: the
account, its quota, the entitlement, the container's configuration, a schema mismatch (`invalidArguments`) and any
error not in that list. A corrupt queued payload or one of those permanent errors logs `bug_delivery_stopped` and
needs attention; once it is fixed, every queued report is sent. Limits: 100 attachments, 20 MB total unencoded evidence, 30 MB
encoded asset. A report over them is uploaded without its biggest files, as few as that takes (`bug_delivery_trimmed`
with `not_uploaded`); a session log gives up its beginning last, and `report.json`, `state.json`, `interactions.jsonl`
and `accessibility.json` always go. The device keeps the whole report until the app is removed, and the listener's next
pull completes the same issue (bug-b1lc). Account bindings prevent silently delivering an old outbox into a different iCloud account.
Do not erase them casually; finish the original account's queue or explicitly archive its store first.

### Mac reader and listener

A bare command-line tool cannot carry the profile required for CloudKit's restricted entitlement. The only
reader is a tiny headless `BugKitCloudReader.app`, built from `Tools/CloudKitReader` by XcodeGen/Xcode, with
`Contents/embedded.provisionprofile`. Its executable can be invoked directly by the listener; it checks its
bundle, signature, embedded profile, container entitlement and configured environment before touching CloudKit.
The supplied build recipe signs with **Apple Development** and omits
`com.apple.developer.icloud-container-environment`: Mac Team Development profiles do not grant that key.
Preflight accepts its absence only when the configured environment is Development; explicit environment
mismatches are rejected. Production requires a separately provisioned distribution reader with an explicit
Production entitlement (for example, Developer ID signing). The Development build script rejects a
Production configuration instead of installing a reader that cannot pass this check.
Apple documents this
[app wrapper requirement](https://developer.apple.com/documentation/technotes/tn3125-inside-code-signing-provisioning-profiles).

The signed reader builder runs the [signing guard](ops/signing.md#no-provisioning-builds-while-the-mac-is-locked). Without the App Store Connect key, the guard takes the signing lock and waits for Mac unlock before provisioning. It prevents display sleep during the build, and stops on account-loss messages without installing or retrying.

Keep signing/runtime values in **`~/.config/bug-kit/cloudkit.json`** (mode 600), never in this repo:

```json
{
  "team": "YOURTEAMID",
  "bundle": "com.example.BugKitCloudReader",
  "container": "iCloud.com.example.BugKitReports",
  "environment": "Development",
  "app": "~/Applications/BugKitCloudReader.app",
  "inbox": "~/tmp/agent/bugs/cloudkit"
}
```

**The generated Xcode project shows `com.example` placeholders unless locally overridden.** The build script
passes the real values from this JSON through ignored `DerivedData/CloudKitReader/signing.xcconfig` to its
command-line build; opening the generated project in Xcode does not apply that override. Before using
**Signing & Capabilities** in the GUI, set the generated project's bundle ID and container to the actual
`bundle` and `container` from the local config. Do not register the example app IDs or containers, or use
**Fix Issue** while placeholders are selected. Keep these GUI overrides local; regeneration replaces them.

A build runs beside other heavy jobs, as many as the Mac's CPU and memory hold; it needs no turn and no build lock.
A second reader build in one checkout waits for the first, because its builds share generated files:

```sh
chmod 600 ~/.config/bug-kit/cloudkit.json
python3 scripts/build-cloudkit-reader.py
# Compile without provisioning when setting up CI/development (cannot access CloudKit):
python3 scripts/build-cloudkit-reader.py --unsigned
```

The signed build runs
`scripts/signing-guard.sh xcodebuild ... -allowProvisioningUpdates`, uses two compiler
workers, verifies the signature/profile and installs to the local config's `app` path. Generated signing
settings and raw logs are ignored under `DerivedData/`; they can contain private identifiers. Do not commit
or publish those logs.

Run signing builds outside the agent sandbox so Xcode can provision (the guard signs with the Mac's App Store
Connect key when it has one, else Xcode's account session; see `docs/ops/signing.md`); the build
uses both `-allowProvisioningUpdates` and `-allowProvisioningDeviceRegistration`.
`No Accounts` from a sandboxed process does not establish that Igor must add an Xcode account.

Add to **`~/.config/bug-kit/apps.json`**, retaining its existing app/tracker entries:

```json
{
  "poll_seconds": 60,
  "cloudkit_config": "~/.config/bug-kit/cloudkit.json",
  "apps": [
    { "name": "example", "bundle": "com.example.app", "tracker": { "kind": "github", "repo": "owner/app" } }
  ]
}
```

The listener invokes the helper **first on every poll**, even with no paired devices or if device discovery
fails, then pulls reachable devices as before. It still consumes complete previously downloaded folders after
a failed sync, but the failure makes status unhealthy. Dry runs skip CloudKit downloads and consume only
existing local folders.

Reports use private `BugKitReport` records keyed by UUID, with `bundle` (String), `reportedAt` (Date), `payload`
(Asset). The reader paginates, skips complete local folders, and atomically installs report/evidence/length
manifests. Each poll asks only for records created since the last poll that finished without a failure, less an
hour (`listed-through.txt` in the inbox; bead bug-4w0); the first poll asks for all. That needs a **queryable index
on the record type's creation time** (`___createTime`, set in the CloudKit Console for each environment); without
it CloudKit refuses the query, and the reader lists every record as before and logs
`cloudkit_query_by_date_unavailable` once per poll. Cloud records are retained. Download folders and local receipt files are retained too; do not delete
them as routine cleanup or old reports will download again. The same seen-store delivery ledger deduplicates
CloudKit and device pulls by app bundle + report UUID; existing inbox history also recovers receipts after a
lost seen-store write. An inbox-write failure retries that handoff without creating another tracker issue.
CloudKit downloads file immediately, because the sender uploads only post-opt-in reports; the device lane
keeps its existing first-contact baseline.

Before the first Development upload creates `BugKitReport`, CloudKit can answer the initial record-type
query with `unknownItem` (code 11). The reader treats that initial query as an empty successful sync:
`cloudkit_sync` has `ok: true` and `downloaded: 0`, and later polls still query for newly uploaded reports.
Missing assets, pagination failures, authorization/network failures and missing query indexes still fail
the sync. An empty success is bootstrap health, not evidence that a saved report reached the Mac.

After the first upload, code 12 (`invalidArguments`) with **“Field 'recordName' is not marked queryable”**
means the Development schema is missing the index required to list records. This is a failed sync, not an
empty inbox. Add **Development → Schema → Indexes → BugKitReport → Add Basic Index → recordName → Queryable
→ Save** in the [CloudKit Console](https://icloud.developer.apple.com/), wait for the index to be ready, and
retry. No Sortable index is needed: the reader does not sort the query. The reader cannot create this index.
The listener's `cloudkit_sync` log and health expose `code: 12`, `reason: missing_query_index`, and a fixed
index action without copying raw server/account details.

For a local investigation, add **`--diagnostics`** after the reader arguments to print the full CKError,
server message and user info to stderr. Normal operation keeps raw errors out of logs. Diagnostic output can
contain private identifiers; keep it local when reporting a problem:

```sh
~/Applications/BugKitCloudReader.app/Contents/MacOS/BugKitCloudReader \
  --container iCloud.com.example.BugKitReports --inbox ~/tmp/agent/bugs/cloudkit \
  --environment Development --diagnostics
```

Substitute the container from your local config. Run the signed app outside an agent filesystem sandbox;
sandboxed execution can hide Xcode accounts or iCloud access. Retrying after an index fix should return
`ok: true` and download eligible records; confirm each report reaches filing and the agent inbox separately.


### Sender save acknowledgment

The sender marks a report sent only after both operation completion and a matching per-record server save
succeed. The returned record must match the report UUID, default zone, BugKitReport type and app bundle;
this also guards restored long-lived operations. Missing, mismatched or duplicate acknowledgments fail
closed and leave the queued report eligible for recovery instead of emitting `bug_delivery_uploaded`.
Native CloudKit errors retain their existing retry policy. An invalid acknowledgment logs
`bug_delivery_pending` with a `reason` field, then `bug_delivery_stopped`; it requires attention and is
retried at a later start/foreground, rather than reported as delivered. Local report files remain.

This verifies the save acknowledgment, not Mac receipt. It does not add a post-save readback, prove
cross-client visibility, or resend reports already in `sent/`. Correlate the upload UUID with the Mac's
`cloudkit_downloaded` event and filing/inbox receipt; use the direct diagnostic below when a report is absent.

### Diagnose a report missing from the query

Use the sending report's full UUID (not its tracker issue ID) with the signed reader:

```sh
~/Applications/BugKitCloudReader.app/Contents/MacOS/BugKitCloudReader \
  --container iCloud.com.example.BugKitReports \
  --fetch-report 00000000-0000-4000-8000-000000000001 --environment Development
```

Substitute your local container and report UUID; run outside the agent sandbox. This performs
`CKDatabase.record(for:)` against the same private database/default zone as normal downloads, bypassing
the listing query. It does not write an inbox folder, file an issue, or alter USB/cloud delivery receipts.
The `cloudkit_fetch_report` event reports:

- `ok:true, found:true`: the record is directly accessible. If a contemporaneous listing in the same
  scope omits it, investigate query discovery/indexing. `report_type_matches`, `has_bundle` and
  `has_payload` describe basic shape only; finding a record is not proof of valid downloaded evidence.
- `ok:true, found:false, code:11, reason:record_absent`: CloudKit returned `unknownItem` for that exact ID
  in this database/zone. Check sender UUID, account, container and signed environment; this does not
  prove the record was never uploaded or is absent from a different scope.
- `ok:false, reason:fetch_failed` (exit 1): authentication/network/other errors are inconclusive, not
  evidence that the record is absent. Argument errors exit 2. Successful found/absent probes exit 0.

Append `--diagnostics` for raw error details on stderr, keeping that output private. `--environment`
validates the executable's signed environment; it cannot switch Development/Production at runtime.
Only the driving session builds and live-runs this diagnostic.

### Igor's setup and real acceptance check

Before the live check, confirm these setup steps with Igor:

1. **Xcode → Settings… → Accounts**, confirm the existing developer account and team are available. Add or
   refresh the account only if needed; run the signing build outside the sandbox first. Then, in each
   adopting app's target and in the generated `BugKitCloudReader` project, open
   **Signing & Capabilities**, select that team, and under **iCloud** check **CloudKit** and the container named
   in `~/.config/bug-kit/cloudkit.json` (use **+** under Containers to create it once if it does not exist).
2. In the [developer portal](https://developer.apple.com/account/resources/identifiers/list): **Certificates,
   Identifiers & Profiles → Identifiers →** each app ID and the reader's bundle ID **→ iCloud → Edit**, assign
   the same container, **Save**. Regenerate or let Xcode refresh the profiles.
3. Install a build of each app that saves one report in Development, so the `BugKitReport` record type exists.
   In [CloudKit Console](https://icloud.developer.apple.com/) select the container → **Schema → Indexes →
   BugKitReport → Add Basic Index → `recordName`, Queryable → Save**. Before using TestFlight/App Store builds,
   **Deploy Schema Changes…** to Production and use a distribution-signed Mac reader with an explicit
   Production environment entitlement before setting `"environment": "Production"` in the local config.
   The supplied Apple Development build recipe handles Development only.
4. Sign the phone/watch and Mac into the same iCloud user account, and allow
   cellular data for each app under **Settings → Cellular**.
5. Run the signed reader build above, then `listener/bug-listener doctor --json`; `cloudkit_signing` must be ok.

Then the physical acceptance check. Use a synthetic report UUID to follow each hop: app `bug_report` →
`bug_delivery_queued` → `bug_delivery_uploading` / `bug_delivery_retry` → `bug_delivery_uploaded` → Mac
`cloudkit_downloaded` → `file` → `inbox`. Query the Mac's `listener.log` and `inbox.jsonl` for that UUID and
require exactly one issue and one inbox line. A phone-local report or CloudKit upload acknowledgement alone is
**not** the delivery test. Disable Wi-Fi, make the phone unreachable to `devicectl`, save over cellular and
require the Mac inbox line within one poll after upload. Repeat after offline save/reconnection and app restart;
verify pending retries rather than silent loss, then return home and pull the device to prove deduplication.
Confirm a report saved before opt-in never uploads. `doctor --json` checks signing without querying iCloud;
`status --json` reports the last sync result. Missing entitlements, wrong environment/index, expired profiles,
disabled cellular/iCloud or a sleeping/offline Mac must be treated as failed delivery, not hidden by an old
download folder. This live device/cellular test has not been run; it requires Igor.

### watchOS reporting

The package declares watchOS 10. The model, store, writer, session log and CloudKit sender build there, and
`WatchBugReportView` is the watch's report form; there is no shake, screenshot or phone sheet on the watch. Retain
one store, log and writer for the watch app's lifetime, and await `prepare(documents:)` before showing the form:

```swift
let delivery = CloudKitReportDelivery(
  containerIdentifier: "iCloud.com.example.BugKitReports", store: store, logger: log.logger)
try await delivery.prepare(documents: store.documents) // before exposing the form
Task { await delivery.start() } // launch; repeat when the watch app becomes active
let writer = BugReportWriter(store: store, info: info, logger: log.logger, copySessionLog: true, delivery: delivery)
```

Present the form from the watch app's own sheet or navigation:

```swift
WatchBugReportView(session: WatchBugReportSession(writer: writer, screen: "card", context: ["card": .int(7)], log: log))
```

- **The note** comes from the watch's system text input (`TextFieldLink`). The form refuses a blank note, closes
  only once the report is in `bugs.jsonl`, and keeps the note when the save fails so the person can retry;
  the failed report is not uploaded, so the retry files it once.
- **An app with its own input** calls `try await session.save(note:)` directly. It throws `emptyNote` or
  `indexNotWritten`, never reporting success for a report the listener cannot read. Keep the note on
  `indexNotWritten`: that report is not uploaded.
- **The report** has the phone's format: UUID, context, the copied session log, and no screenshot.
- **Delivery without the phone:** authorize the watch app's own App ID for the same private container as the Mac
  reader, and add the iCloud/CloudKit capability to the watch target. Keep the watch and Mac on one iCloud account.
  No WatchConnectivity relay is needed.
- **The listener** files a CloudKit report only when its bundle ID is in `apps.json`, so give the watch bundle ID its
  own entry (its own `name`, the same `repo` as the phone app). Reports from an unlisted bundle are skipped.
- **Not uploaded:** crash files and reports saved before opt-in stay local, as on the phone. Keep the app's existing
  watch pull path for those.

CI compiles this snippet against the watchOS SDK from `Tests/Adoption/WatchReportingAdoption.swift`; host tests
cover the save. A real watch entry reaching an issue on the Mac still needs Igor's check (bug-6lt): don't retire an
app's old watch reporter until it passes.


## One Build entry on iPhone and iPad

Story 035. One row, one page and the banner from one value, in place of `BugKitAboutLink`, `BugKitUpdatesLink` and a
What's new row. The row says "Build 412", or "Build 412 · 415 is ready" in the app's tint, also after the banner was
closed.

```swift
let build = BugKitBuildEntry(
  rows: [BugKitAboutRow(title: "Model", value: modelName)],
  licences: [BugKitLicence(name: "Some library", text: licenceText)], logger: log.logger)

List { BugKitBuildLink(build) }        // in Settings, or wherever the app has its one entry, in a NavigationStack
ContentView().bugKitUpdates(build)     // the banner; its What's new opens the same page
```

The page is titled "Build 412" and has, in order:
1. This build's version and built date, whatever the Cockpit lists.
2. "Build 415 is ready" with *Install*, the app's caution, what an install waits for and any install problem. With nothing
   newer it says "You have the newest", or "There is nothing newer to install" if a higher main build lacks a link
   or commit. If it can't compare the builds it says so. When the Cockpit can't be read, the copyable error has Retry
   and the rest of the page still shows.
3. What's new: all that was added since this build, or with nothing newer this build's latest day. *Everything new this
   month* opens the full list.
4. *Details*, closed: commit, repository, `rows`, the other builds the Cockpit keeps, and `licences`. The button of an
   older build says "Go back to 408".

The row and the page follow the **Newer** rule of [the automatic check](#the-automatic-check-a-banner-when-a-newer-build-is-served).
The row checks the Cockpit when it appears, within the same 30 minutes, and what the page reads is what the row and the
banner name from then on. An earlier request that finishes after a later answer can't replace it. Changing the
Cockpit address clears the page's result.

- **The Cockpit** comes from the Info.plist key `BugKitCockpitURL` ([Updates](#updates) has the setup). Without it the page
  leaves out its second part. An app whose address is a runtime setting passes `cockpit:`; nil then shows the error.
- **`whatsNew:`** is this build's own list, `whats-new.json` unless given. **`reports:`** are the device's own, so a change
  that fixed one says so. **`caution:`** is [the app's caution](#say-something-before-an-install); the banner says it too.
- **Commit, repository and built date** come from the Info.plist keys under [About](#about--version-in-settings).
  Without a date stamp, a clean build uses the Cockpit date for the same commit and number if listed. A build with
  local changes and no stamp shows "Unknown".
- `BugKitBuildView(build)` is the page alone, for an app that opens it from a button. Give it a `NavigationStack`.
- `BugKitBuildLink` and `BugKitBuildView` are for iOS only, not Mac Catalyst. `BugKitBuildEntry` and `.bugKitUpdates(_:)`
  compile everywhere. A Mac app gives the entry to [its updater](#mac-apps-that-update-themselves).

For UI tests: the row is `bugkit-build-link`, the newest build's Install `bugkit-updates-install-newest`, another kept
build's `bugkit-updates-install-<name>`, and the folded row `bugkit-build-details`.

Host tests: `BuildEntryTests`.

## About / version in Settings

**Deprecated on iOS, Mac Catalyst and macOS:** `BugKitAboutLink` and `BugKitAboutView` go there once every app has
[one Build entry](app-checklist.md#one-build-entry). watchOS has no Build entry, so it keeps both.
The Info.plist keys below stay: the Build page reads them.

Requires BugKit 0.3.3 or later (pin up to the next minor from 0.4.13, as in [CloudKit adoption](#each-apps-agent)). Place `BugKitAboutLink()`
in a Settings `List` or `Form` inside the app's `NavigationStack`. It opens the
shared `BugKitAboutView`: app name, version (build), short commit linked to GitHub, and repository link.
The same view supports iOS, macOS and watchOS. For a custom navigation label or a sheet, present
`BugKitAboutView()` directly; give a Mac sheet/window its usual size. On iOS and the Mac,
use one Build entry instead: [iPhone and iPad](#one-build-entry-on-iphone-and-ipad), [Mac](#mac-apps-that-update-themselves).

The metadata comes from the **built app's Info.plist**, not the BugKit package or runtime git. Reuse
`BugKitCommit` from report setup above, and add `BugKitRepositoryURL` containing the app's HTTPS GitHub
repository URL. The name uses `CFBundleDisplayName`, falling back to `CFBundleName`; version and build
use `CFBundleShortVersionString` and `CFBundleVersion`. Missing values display “Unknown”; missing or
invalid links stay unavailable. `scripts/stamp-build-number.sh` also writes `BugKitBuilt`, the time of the build, which
`BugKitAboutInfo.built` reads; an app that doesn't run that script sets the key itself (ISO 8601, such as
`2026-12-31T18:20:05Z`). The Build page shows it. A short existing commit is supported; a full SHA makes the commit link
unambiguous. Dirty builds show `-dirty` and explicitly link only the base commit.

For a generated Info.plist, add these settings to the app target's xcconfig (the empty `$()` keeps the
URL's double slash from starting an xcconfig comment):

```xcconfig
INFOPLIST_KEY_BugKitCommit = $(BUGKIT_COMMIT)
INFOPLIST_KEY_BugKitRepositoryURL = https:/$()/github.com/OWNER/REPO
```

If the app maintains an explicit Info.plist instead, add `BugKitCommit = $(BUGKIT_COMMIT)` and
`BugKitRepositoryURL = https://github.com/OWNER/REPO` there. Substitute the **app's** repository, and pass
`BUGKIT_COMMIT="$(git rev-parse HEAD)"` on its existing build command, evaluated in the app checkout.
Keep this on every build path (local and CI); a hardcoded SHA or a stale generated xcconfig is not build
provenance. Apps using the existing `git describe --always --dirty --exclude='*'` value may retain it.

After that metadata setup, a watch app's Settings adoption is one line, as it is in an app that hasn't moved to the Build entry:

| App | Settings row | `BugKitRepositoryURL` |
| --- | --- | --- |
| An app with model rows | `BugKitAboutLink(extraRows: [.init(title: "Model", value: modelName), .init(title: "Model version", value: modelVersion)])` | `https://github.com/OWNER/REPO` |
| Any other app | `BugKitAboutLink()` | `https://github.com/OWNER/REPO` |

`modelName` and `modelVersion` are the app's own strings; BugKit does not infer or load a model. Extra rows
remain in the supplied order, and duplicate titles are allowed. `BugKitAboutInfo(bundle:)` defaults to the
main bundle; pass a different bundle explicitly when the Settings screen represents a different app target.
Host tests cover metadata fallback, short/dirty commits and repository/commit URL construction. After those
pass, verify the actual built Info.plist and open both links in each adopting app's Settings.

## Updates

**Deprecated:** `BugKitUpdatesLink`, `BugKitUpdatesView` and `.bugKitUpdates(…)` without a `BugKitBuildEntry` go once every
app has [one Build entry](app-checklist.md#one-build-entry). What the app needs, below, stays.

Story 035 (#151). By default, `BugKitUpdatesLink` opens `BugKitUpdatesView` (iOS) from a separate Settings row
alongside `BugKitAboutLink()`. Updates compares this build against the Cockpit's over-the-air
builds. It says "Up to date" when this build is listed and none is newer, or "There is nothing newer to install"
when a higher main build lacks a link or commit (the **Newer** rule under
[the automatic check](#the-automatic-check-a-banner-when-a-newer-build-is-served)), or "N newer builds are on the Engine" (kept builds: the Cockpit keeps one a day for a
week, so not a count of commits) with an Install button for the newest build (its `itms-services://` link) and, for
each newer build, the stories it added. A build the Cockpit doesn't list (a local build, or one older than the page keeps) sees every listed build;
*Install the newest* then takes the newest build by that rule; with none newer there is no such button.
When build numbers decide, Updates uses the same wording as the Build page, even without a running commit.
The button of an older build says "Go back to N".
A listed build with no `sha` or no install link is never counted as newer. When this build names no commit,
Updates lists every build, with Install where available, and says it can't compare only when build numbers can't decide. A failed read or an unreadable answer shows "Can't reach the Engine" as a copyable
`BugProblem` (not filed automatically: offline is expected) with Retry. With no Cockpit address, the `cockpit:` form
shows that same error. The settings-only form hides Updates.

Settings-only, the usual way: set the Cockpit in the app's Info.plist. `BugKitBuildEntry(logger:)` reads it, and so does
the deprecated row.

```xml
<key>BugKitCockpitURL</key><string>https://your-cockpit.example</string>   <!-- or $(BUGKIT_COCKPIT_URL) from an xcconfig -->
```

```swift
BugKitUpdatesLink(logger: log.logger)  // reads BugKitCockpitURL
```

In an xcconfig, `//` starts a comment, so a plain `https://…` reaches the Info.plist as `https:` and Updates is hidden.
Split the slashes with an empty `$()`:

```
BUGKIT_COCKPIT_URL = https:/$()/your-cockpit.example
```

An app whose Cockpit address is a runtime setting passes it instead:

```swift
BugKitUpdatesLink(cockpit: cockpitURL, logger: log.logger)  // cockpitURL: the app's own Cockpit address, or nil
```

From 0.4.26, pass `about:` to `BugKitUpdatesLink` and omit `BugKitAboutLink()` for one *About and updates* row.
Pass the same `about:` and optional `extraRows:` to the banner so *What's new* opens the same page.
If you present `BugKitUpdatesView` directly, it takes both arguments too.

The page shows any install problem first, then the update status, *Install the newest* when available and the
newer builds. About replaces *This build* and appears last, even when the Cockpit is unreachable. Its Commit row
reads only `BugKitCommit`. The app's extra rows follow in the supplied order. Without `about:`, Updates ignores
`extraRows:`.

With no usable `BugKitCockpitURL`, the settings-only link opens *About / version* with the supplied details.
For a runtime address, pass the same `cockpit:` to both calls. A nil address keeps *About and updates* available
with the connection error above About. On macOS and Mac Catalyst use
[one Build entry](#mac-apps-that-update-themselves); watchOS keeps `BugKitAboutLink()`.

```swift
BugKitUpdatesLink(logger: log.logger, about: BugKitAboutInfo(), extraRows: rows)
ContentView().bugKitUpdates(logger: log.logger, about: BugKitAboutInfo(), extraRows: rows)
```

What it needs, all of which an app that already has About and What's new has:
- **This build's commit** in its Info.plist: the first of `BugKitCommit`, `GitSha` and `BUGKIT_COMMIT` that is 4–40
  hex digits with an optional `-dirty` (the same rule `scripts/ota-upload.sh` names builds by).
- **Its What's new feed** (`whats-new.json`, scripts/whats-new.sh): each newer build's changes are the stories in its
  own bundled feed that are in neither this build's feed nor the next older listed build's, one row per change, under
  the lines written for its readers that neither has.
- **The Cockpit's build list**, `GET <cockpit>/builds/index.json?bundle=<bundle id>`:
  `{"builds": [{name, bundle_id, title, version, build, sha, dirty, built_at, install, manifest, changes}]}`, where
  `sha` is the commit from the ipa's Info.plist (same rule) with any `-dirty` moved to `dirty: true`, absent when
  the ipa names none, `built_at` is ISO 8601, `install` the `itms-services://` link and `changes` the ipa's own
  bundled `whats-new.json`, verbatim (null when it has none). Only an `itms-services` link is offered as an install.

`BugKitUpdates.check(cockpit:running:load:)` is the same comparison without the view, for a test or a status line.
Host tests: `UpdatesTests`.

### The automatic check: a banner when a newer build is served

Stories 036–037 (spec `docs/superpowers/specs/2026-12-14-automatic-update-check-design.md`). One line on the app's
root view, beside `.bugReporting(…)`, with the value of the app's [one Build entry](#one-build-entry-on-iphone-and-ipad):

```swift
let build = BugKitBuildEntry(logger: log.logger)  // reads BugKitCockpitURL; no usable key, no check
// or, when the Cockpit address is the app's own setting:
let build = BugKitBuildEntry(cockpit: cockpitURL, logger: log.logger)  // nil: no check

ContentView().bugKitUpdates(build)
```

On launch and each return to the foreground, at most every 30 minutes (shared by every window, kept across launches
in UserDefaults; a check cancelled before its answer doesn't count), it reads the same `/builds/index.json` as Updates. When a newer build of this bundle id is served,
a small banner at the top says "Build N is ready" with *What's new* (opens the
[Build page](#one-build-entry-on-iphone-and-ipad) in a sheet, or the old Updates page with the deprecated forms),
*Install* (the build's `itms-services://` link: iOS asks, then installs over the web) and a close button. Closing it
hides that build (by commit) for good; a later build shows again.

- **Main's builds only** (bug-e2b): a build the Cockpit marks with a `channel` other than `main`, or (from a
  Cockpit that names none) one named `…-branch` or `…-dirty`, is neither listed by Updates nor offered by the banner;
  both order main's builds by build number, never by file date. The uploaders name a build not on main `-branch`.
  A remembered offer must be main's too (bug-0fb): one an older BugKit saved isn't read, and the next check finds the
  offer again. When the Cockpit has only branch builds of this app, or this build is one, Updates says so.
- **Newer** is one rule, `BugKitUpdates.newer(than:in:)`, for the banner and Updates: an installable build with a
  higher build number when both are whole numbers (the highest is offered), so a re-published older build that sorts
  first, or a cable build ahead of the Cockpit, gets no banner, and a build too old to be listed is offered the newest.
  Without whole numbers, only a build listed before this one's commit. This is why every target should stamp its build
  number (`scripts/stamp-build-number.sh`).
- **Remembered** after the banner is closed: `BugKitUpdateMonitor.newest` still names the build until it is installed,
  and `BugKitUpdates.entryLine(running:newest:)` puts it in words, "Build 412 · 415 is ready", as
  `BugKitBuildLink` does. The offer, its confirmation and the 30-minute interval belong to the Cockpit address
  and bundle ID. An old or unreadable record counts as absent. The offer still needs the same running commit and
  number, or a higher comparable build number.
- **Logged** as `updates` events: `auto_check` with `trigger` (launch, foreground, background, entry for the Build row), `status`
  (`up_to_date`, `behind` and `behind: N`, `not_listed`, `cant_compare`, `no_builds`, `unreachable`) and `offer`;
  a failure carries `error: "Can't reach the Cockpit"`, `context`, `reason` and `url` (the copyable error Updates
  shows when opened, there with the name Engine), and puts nothing on screen. `show_update`, `open_whats_new`, `install_update` and
  `dismiss_update` follow the banner.
- **Install, judged** (bug-cz4): each tap of Install (on the banner or in Updates) opens the link through SwiftUI's
  `openURL` with its result and logs `install_open` (`url`, `accepted`) as soon as iOS answers, then
  `install_prompt` (`left_app`: the app resigned active within 6 seconds, the install prompt; `outcome`: `prompted`
  or `no_prompt`; `superseded` when another tap came first). A refusal (`outcome: refused`) opens the Cockpit's
  `/builds/` page in Safari by itself (`builds_page_opened`); a refusal or a missing prompt shows a copyable error
  (never filed automatically) with *Install from Safari* (`open_builds_page`). An app that sets its own `openURL`
  action above the root view must pass `itms-services` links to the system.
- It compiles on every platform and does nothing off the iPhone and iPad (Mac Catalyst included), so the line needs no
  `#if`. A Mac app has [an update of its own](#mac-apps-that-update-themselves).

#### Say when the app is busy

Story 103. Mark a call, a recording, a timer, something unsent or something unsaved. On iOS, BugKit neither offers an
install nor asks about one until it is over. The banner goes away and comes back, *Install* in Updates is off (as is
*Install from Safari* under an install error, which stays copyable) and says what it waits for, and no notification is
posted. An app that marks nothing is never busy, except for what BugKit marks itself: a dictation (`NoteDictation`) and
a written note in the report dialog.

```swift
// In a view that knows: the mark lasts as long as the view exists, also while another screen covers it.
TextField("Message", text: $draft).bugKitBusy(draft.isEmpty ? nil : .unsent)

// In a model whose work outlives its view. Any thread; a mark that is released is cleared.
private let busy = BugKitBusyMark()
func callStarted() { busy.set(.call) }
func callEnded() { busy.set(nil) }
```

`BugKitBusy.shared` answers for anything else that would interrupt: `isBusy`, `reasons` (`call`, `recording`, `timer`,
`unsent`, `unsaved`) and the `BugKitBusy.changed` notification, posted on the main thread. It knows this process only.

On an iPhone or iPad, creating a `BugReporter` (`BugKit.start` does) also keeps a small file in the app's own folder up to
date: the process, the build, whether the app is on screen, and the reasons above, no words of the person's. A Mac reads it
before it [installs a tested build](ops/deploying.md#iphone-and-ipad-with-no-tap-bugkit-device-updatepy) (story 109). An app
on that list must mark everything that goes on while it is off screen, such as a call or a recording.

On a Mac, each running copy with a [Mac updater](#mac-apps-that-update-themselves)
reports its own busy state to the helper by user, bundle ID and process ID. The signal carries no reason.

Host tests: `BusyTests` and `RunningStateTests`; the modifier in a real window: the simulator run of
`scripts/test-ios-diagnostics.sh`.

#### iOS's install question by itself, once per build

Story 104, off by default. **Turn it on only once the app's builds are tested before they are served, and its busy work
is marked.**

```swift
ContentView().bugKitUpdates(build, asksOnOpen: true)
```

When the app is launched or brought back from the background and a newer build is served, BugKit opens the build's
install link, so iOS asks "… would like to install …" without a tap on *Install*. iOS still needs the person's yes.

- **Once per build.** After Cancel the banner stays and the question doesn't come back for that build. A tap on
  *Install* counts as asked, and a closed banner is never asked about.
- **Only when idle.** A busy app isn't asked. When its last mark clears within 10 seconds of opening, the question opens
  then, so an app may mark itself busy for a moment at each opening, until it knows whether something is going on. A
  mark that lasts longer puts the question off to the next opening.
- **Opened means the whole app.** On an iPad, a second window that opens or comes back while another is in use doesn't
  ask; the first window in front after the whole app was in the background does. A root view that appears later, as
  behind a loading screen, asks when it appears.
- **Only right after opening, about a build just confirmed.** The Cockpit has to have named the build in the last 30
  minutes and answered within 10 seconds of opening; otherwise it waits for the next opening.
- **If iOS refuses**, the copyable error shows under the banner with *Install from Safari*; Safari doesn't open by itself.
- **Logged** as `updates` events: `ask_install`, or `ask_install_waits` with `busy`, then `install_open` and
  `install_prompt` as for a tap.

#### Say something before an install

Story 110, off by default. For an app that costs the person something while iOS replaces it, such as a watch app that is
gone for some minutes. Give the caution to the app's `BugKitBuildEntry`, which the banner and the Build page share; nil
is the same as none, so an app can pass one only when it applies.

```swift
let caution = BugKitInstallCaution(
  "The watch app is gone for some minutes while iOS replaces it.", later: "After my workout")

let build = BugKitBuildEntry(caution: caution, logger: log.logger)

ContentView().bugKitUpdates(build, asksOnOpen: true)
BugKitBuildLink(build)  // in Settings

// Wherever the app learns that the workout is over. Any thread, also in the background.
BugKitUpdates.endInstallWait(logger: log.logger)
```

- **When the app is opened** (with `asksOnOpen`), BugKit's own dialog comes before iOS's question: "Build N is ready",
  the sentence, the later choice as the main button and *Install now*, which opens iOS's question. The rules are those of
  [the question](#ioss-install-question-by-itself-once-per-build), except that a dialog that closes without an answer
  isn't settled: it comes back when the app is idle again within those 10 seconds, or at the next opening.
- **The banner** shows the same sentence and the same two choices in place of *Install*. *What's new* and the close
  button stay. The app moves down below it, navigation bar included.
- **The later choice** hides the banner, the dialog and the notification, for newer builds too, until the app calls
  `endInstallWait` or the next calendar day begins, whichever comes first. The next opening then asks again, also about a
  build that was asked about before. The wait is kept across launches.
- **Updates** shows the sentence above its Install buttons. They work during the wait too, and a tap there then doesn't
  count as asked: the opening after the wait still asks.
- **While the app is busy** nothing is offered, as without a caution; a dialog that is open closes.
- **Logged** as `updates` events: `ask_caution` when the dialog opens, `install_later`, `install_update` for *Install
  now* and `install_wait_over`.

A Mac that [installs tested builds](ops/deploying.md#iphone-and-ipad-with-no-tap-bugkit-device-updatepy) by itself doesn't
know about the caution or the wait: it asks nobody, and goes by the busy state alone.

**Optional: a notification when a build lands while the app is in the background** (story 037, off by default). It
needs background refresh, so three pieces rather than one line:

```swift
WindowGroup {
  ContentView().bugKitUpdates(build, backgroundRefresh: "com.example.app.bugkit-updates")
}
.bugKitUpdateNotifications("com.example.app.bugkit-updates", logger: log.logger)  // `cockpit:` when it's a setting
```

```xml
<key>BGTaskSchedulerPermittedIdentifiers</key><array><string>com.example.app.bugkit-updates</string></array>
<key>UIBackgroundModes</key><array><string>fetch</string></array>
```

The first time the app goes to the background it asks to notify and asks iOS for refresh time; each refresh checks
(same 30 minutes) and posts "Build N of <app> is ready" once per build, never for a dismissed one or during a
[caution's wait](#say-something-before-an-install).

`BugKitUpdateMonitor` and `BugKitUpdates.offer(running:index:)` are the same logic without the view. Host tests:
`UpdateMonitorTests`, and `InstallCautionTests` for a caution; its dialog in a real window: the simulator run of
`scripts/test-ios-diagnostics.sh`.

### Mac apps that update themselves

Stories 105 to 107, for native and Mac Catalyst apps. Two halves:

- **A helper on each Mac** (`scripts/mac-update.sh`) checks the newest eligible build and puts it in the app's
  place in Applications while the old one runs. It works for sandboxed apps too, which can't replace themselves. Setting
  it up, going back and what it refuses: [Mac apps](ops/deploying.md#mac-apps-mac-updatesh).
- **The app** checks the bundle on disk every minute and when it comes to the front. For a newer build it shows
  *Build N is ready* with *What's new* and *Restart to update*. A hotfix adds *not fully tested*. Closing the banner
  hides it for that build, while the Build entry still says it. The app can restart itself after 10 minutes of Mac inactivity
  if it is idle and can restore its windows. A rollback offers a manual restart.

```swift
@main struct ExampleApp: App {
  @StateObject private var updater = BugKitMacUpdater(
    logger: log.logger, options: updateOptions, build: BugKitBuildEntry(rows: rows, licences: licences))

  var body: some Scene {
    WindowGroup {
      ContentView().bugKitMacUpdates(updater)
    }
    .commands {
      CommandGroup(replacing: .appInfo) { BugKitBuildMenuItem(updater) }  // in place of macOS's own About
    }
    #if targetEnvironment(macCatalyst)
      BugKitBuildWindow(updater)
    #endif
  }
}
```

**One Build entry.** `BugKitBuildMenuItem` says "Build 412", or "Build 412 · 415 is ready", and opens the Build window,
also with Command-U before the menu was ever opened. Put it in every menu the app has, such as a menu bar extra's.

- **The window** has [the iPhone's page](#one-build-entry-on-iphone-and-ipad): this build's version and built date;
  the build in Applications with *Restart to update* for a newer build, *Go back to N* for an older one, or
  "You have the newest"; then what's new; then *Details*, closed, with the `rows` and `licences` of `build:`.
  It doesn't ask the Cockpit, since the helper does. The banner's *What's new* opens it too. It never holds a restart,
  and a restart doesn't bring it back.
- **Plain AppKit menus** add `updater.buildMenuItem()`, an `NSMenuItem` that keeps its own words up to date.
- **Mac Catalyst** needs the `BugKitBuildWindow(updater)` scene and `UIApplicationSupportsMultipleScenes`. Without the
  scene the menu item opens nothing, and the banner's *What's new* stays a sheet.
- `BugKitMacUpdateMenuItem`, `updater.menuTitle` and `updater.pressMenu()` are deprecated. They still work, but SwiftUI
  adds an item that comes and goes only when its menu opens, so a shortcut on `BugKitMacUpdateMenuItem` is dead until
  then.

Before an app turns it on:

- **Mark what must not be interrupted** with `.bugKitBusy(_:)` or a `BugKitBusyMark`. While [busy](#say-when-the-app-is-busy),
  the app keeps the banner and blocks both automatic and manual restarts. A press shows what it waits for.
- **Write what isn't on disk yet in `options.save`.** It is called before the new copy opens and again before this one
  quits. What can't be written is marked busy instead.
- **Name the open screens in `options.open`** ("Chat", "Settings"). Any of them holds a restart by itself; a pressed one
  asks before it loses them, except those in `options.nothingToLose`.
- **Stamp the build number and the commit** ([the rule](#updates)). Without a number nothing is ever "newer".

Create the updater at launch. It reports busy work and starts watching even without a window. The modifier and the types exist in Mac builds
only, so a root view shared with iOS wraps the line in `#if targetEnvironment(macCatalyst)`. Outside Applications the
updater never looks or restarts, so in a copy run from Xcode or a test the Build window shows that build and says that
only the copy in Applications updates itself; `options.hook`
(`BugKitMacUpdate.Hook.allowed`) lets a debug copy with another bundle id try it on its own bundle.

See the [Mac update records](report-format.md#mac-update-records) for the session log fields.
CI compiles this snippet from `Tests/Adoption/MacUpdateAdoption.swift`; host tests:
`MacUpdateTests`.

### A Keychain item of your own (`BugKitKeychain`)

For any other key (a cloud key, a ledger key), use `KeychainItem` from the `BugKitKeychain` product rather than raw
`SecItem` calls. It is Foundation and Security only, so an app extension that must not link BugKit (a keyboard) can
link it. With XcodeGen, add `{ package: BugKit, product: BugKitKeychain }` to that target's `dependencies`:

```swift
import BugKitKeychain

let deepgram = KeychainItem(
  service: "com.example.app.shared", account: "deepgram", accessGroup: appGroupID, accessibility: .afterFirstUnlock)
try deepgram.write(string: newKey)  // updates in place; a refused write keeps the old value; "" removes it
let key = deepgram.readString()  // nil when absent or unreadable (no Full Access, locked)
```

Omitting `accessGroup` selects the app's default group for every operation. Pass the exact group when you know it
to skip discovery. Errors are `KeychainError(call:status:)` and never carry the value. Host tests can pass
`backend: MemoryKeychain()`. Platforms without Security require an explicit backend.

## Pair with the Cockpit

Stories 042–045 (bug-kit #144). An app asks the Cockpit for its own key: Igor approves a card in his Inbox and the
app keeps the key. Every app of Igor's on a device shares one identity (a random id, a label and the Cockpit's
address), so the second app needs nothing typed, and the Cockpit can group one device's requests on one card. Each
app's key stays in that app's own Keychain group, with only the scopes it asked for, so each can be revoked alone.
The design is [the shared pairing spec](superpowers/specs/2026-11-24-shared-cockpit-pairing-design.md). The older
link flow (`PairingLink`, `PairingClient`, stories 040–041) stays as the fallback.

**Entitlements.** The identity lives in the shared access group the link flow already uses. Each app lists its own
group **first**, then the shared one, in `keychain-access-groups` (XcodeGen `entitlements.properties`):

```yaml
keychain-access-groups:
  - $(AppIdentifierPrefix)<the app's bundle id>     # first: the app's key and anything saved without a group
  - $(AppIdentifierPrefix)com.idvorkin.paired-device  # shared: the device identity
```

Context Grabber and Think a Card already name both. Exercise Analyzer and Magic Monitor add the two lines. All
the apps must be signed by the same team. Pass the shared group with its team prefix at runtime: an Info.plist key
set to `$(AppIdentifierPrefix)com.idvorkin.paired-device` works, as Think a Card's `PairedDeviceAccessGroup` does.
The build fills it in; an unsigned build leaves the bare name, which means nil (no sharing).

```swift
let group = (Bundle.main.object(forInfoDictionaryKey: "PairedDeviceAccessGroup") as? String)
  .flatMap { $0 == "com.idvorkin.paired-device" ? nil : $0 }
let pairing = CockpitPairing(
  request: .current(app: "example-app", appLabel: "Example App", scopes: ["ledger:write"]),
  devices: KeychainCockpitDeviceStore(accessGroup: group),
  keys: KeychainCockpitKeyStore())  // nil group: the app's own, the first in its entitlement

// "Pair with the Engine". `cockpit` is nil when another app already shared the address.
do {
  let key = try await pairing.pair(cockpit: cockpitURL) { code in
    status = .waiting(code: code)  // "Waiting for you to approve on the Engine… code 4F2K"
  }
  // Send `key.key` to the services in `key.services`.
} catch let error as CockpitPairingError {
  problem = error.problem(context: "settings.pair-cockpit")  // show it with BugProblemView
}

// A service answered 401 for the key: ask again on its own, once per lapse.
if pairing.keyRefused() { startPairing() }
```

`pairing.status()` says what to show: not paired, paired, or *Your Engine pairing expired, approve again?* once a
service refused the key or its 90 days have passed. `forget()` drops this app's key only. Rename the device for every
app with `KeychainCockpitDeviceStore(accessGroup:).rename(to:)`. The first app to pair names the device after its
hardware model and the first four characters of its id (`iPhone18,1 7F3A`). The request sends `app`, `app_label`,
`device_id`, `device`, `platform`, `scopes` and `app_version` to `POST /pair/start`, then polls `POST /pair/poll`
every 2 seconds (or the interval the start returns) until Igor answers or the Cockpit says the request has run out. He
has 5 minutes to approve; after that the key waits another 10 for the app to fetch it. So `pair` goes by the
Cockpit's answer, not by the device's clock: an app that was in the background past the 5 minutes asks before it gives
up, and an iOS app asks at once when it comes back to the front. `pairing.checkNow()` does the same whenever the app
has a reason to ask early. Losing the network while it polls doesn't end the wait. After 20 minutes `pair` ends in any
case, with `.expired`, or with `.unreachable` when the last poll didn't get through. `.unknown` (a 404) ends it at once:
the request is gone, because it ran out or its key was already handed over. Show the words next to your *Pair* button,
since the only way on is to start again. The Cockpit's address must be https: any other
scheme fails with `CockpitPairingError.notHTTPS` before anything is sent, and is never shared with the other apps.
The key comes back once, and it is saved before `pair` returns. Neither the handle nor the key is printed or logged.

BugKit has no pairing screen yet: each app shows the status words and the error with its own button.

## Send to the Cockpit

`CockpitClient` (stories 060–065) is the one sender: it adds the Origin, the key as `Authorization: Bearer` when the
app has one, and an `Idempotency-Key` per send, and keeps what can't go yet in an outbox. Make one per app, with a file
outbox in the app's Application Support, and flush it at launch, on foregrounding and after each send. One client in
one process per outbox file: an extension that sends has its own file. The address must be https, or a flush stops with
`.notHTTPS` and keeps what waits:

```swift
let cockpit = CockpitClient(
  base: cockpitURL,
  key: { KeychainCockpitKeyStore().load(app: "example-app")?.key },  // nil: Origin only, as before pairing
  store: FileCockpitOutboxStore(url: supportDir.appendingPathComponent("cockpit-outbox.json")),
  log: { sessionLog.event("cockpit_send", ["line": .string($0)]) })
try await cockpit.enqueue(path: "workout", json: body)
let report = await cockpit.flush()
if case .needsPairing = report.stopped { /* show CockpitPairing's re-pair prompt */ }
```

`enqueue` throws when the send could not be kept, and then it is not queued; a flush that can't read or save the outbox
stops with `.outboxUnavailable`. An outbox file that is not valid is moved aside as `<name>.corrupt-<id>` and reported
once this way; the next call starts a new one. A `transport` or `fileTransport` of your own must not follow
redirects.

From 0.4.30, send something large, such as a recording, as a file. The outbox then keeps only the file's path, and
URLSession uploads from disk:

```swift
try await cockpit.enqueue(path: "mic/moments/sound", file: soundURL, contentType: "audio/flac")
```

Keep the file in the app's own folder, unchanged, until a report names the send as delivered or dropped: its key covers
one content. The client never deletes it. A send whose file is gone is dropped, with `fileMissing` true and status 0. A
file that can't be opened yet, as on a locked phone, stops the flush with `.outboxUnavailable` and waits. A path inside the
app's home folder is still found after an iOS update moves that folder; an app group's folder is not covered. If you pass
a `transport` and no `fileTransport`, the file's content goes through your `transport` as the request's body.

A report's `dropped` sends (400/413/415/422, or a missing file) are worth a session-log event or a `BugProblem`;
`stopped.message` is the line to show. The log closure gets method, path, status (with "replay" when the Cockpit
replayed an earlier answer), milliseconds and the send's id, never the key or a body. To change a waiting send, use
`replace(id, json:)`: it keeps the send's place and gives it a new key, since the Cockpit answers a reused key with
the first body's answer (the same body keeps its key). A file's send replaced this way becomes a JSON send. `replace`
waits for a running flush. It returns nil when the send is no longer waiting, because it was delivered or dropped; queuing
the new body then makes a second send. If an earlier attempt's answer was lost, the Cockpit may already have the old
body, and the new one lands beside it.
