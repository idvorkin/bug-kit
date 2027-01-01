# BugKit

Bug reports, session logs and crash evidence for iOS apps, plus opt-in private CloudKit delivery and a Mac listener that pulls reports from CloudKit or paired iPhones and iPads and files them in GitHub, beads or a local inbox.

BugKit requires **iOS 17+**. Its report model, storage and flow also support **macOS 14+**, and the model, store, writer, CloudKit sender and a watch report form (`WatchBugReportView`) build for **watchOS 10+**; the shake and sheet reporting UI is iOS only. Building the package’s tests requires **Swift 6+** because they use Swift Testing.

- Shake, tap a button or press ⌘I to report a problem. The dialog captures a screenshot before opening and supports “Log it and another.”
- Each report carries a UUID, build, typed context, session log path and timestamp. Default files stay in app-container Documents on iOS/watchOS and app-specific Application Support on macOS; explicit directories remain supported. Optional CloudKit delivery uploads an immutable evidence copy.
- The listener polls paired iPhones/iPads and configured local Mac stores, files reports once, and shows the screenshot in the issue only when the GitHub project is private. Set an app's `mac_dir` to its storage root; see [local Mac configuration](docs/ops/listener.md#local-mac-apps).
- An optional What's new feed connects git commits to user stories and shows recent changes on iOS and macOS.

Extracted from Exercise Analyzer, Context Grabber and Magic Monitor so shared fixes reach every app.

## Shared practices for every app

BugKit is the one repository every app shares, so it also holds practices each app should follow even when they are not
BugKit code. They live here because this is the global repo, not because they depend on the library:

| Practice | Where |
|---|---|
| Building, signing, deploying and testing on real devices with agents | [docs/ops](docs/ops/README.md) |
| Evidence, deduplication, crashes and debugging | [docs/principles.md](docs/principles.md) |
| Fixing a shared bug once, here, not in each app | [Where a bug gets fixed](#where-a-bug-gets-fixed) |
| The app checklist: report a problem, What's new, version and commit, session logs, crash capture, CloudKit opt-in | [docs/app-checklist.md](docs/app-checklist.md) |

Link to this section from each app's AGENTS.md. When work in one app turns up a bug or a practice that applies to every app,
file it here and link the app's issue to it.

## Quick start

Add `https://github.com/idvorkin/bug-kit` through Xcode’s **File › Add Package Dependencies**, and link the `BugKit` product. With XcodeGen:

```yaml
packages:
  BugKit:
    url: https://github.com/idvorkin/bug-kit
    minorVersion: 0.4.13  # up to the next minor; commit Package.resolved (docs/ops/releasing.md)
targets:
  MyApp:
    dependencies:
      - package: BugKit
```

Start BugKit with one call at launch and attach its reporter to your root view (bead bug-buu). `BugKit.start` is
available from 0.4.17; on earlier releases, use the hand-wired setup in
[the integration guide](docs/integration.md) (its example under step 3) until then:

```swift
import BugKit
import SwiftUI

@main
struct MyApp: App {
  private let bugs: BugKitSession

  init() {
    var options = BugReporterOptions()  // rich diagnostics are on; `options.richDiagnostics = false` turns them off
    options.launchHookPrefix = "APP"    // SIMCTL_CHILD_APP_BUG="a|b" in simulator checks
    // Opens the session log, installs crash capture, prunes old logs, prepares iCloud delivery (when given a
    // container) and restarts it on every foreground, and makes the reporter.
    bugs = BugKit.start(prefix: "app", options: options) { hooks, log in
      hooks.screen = { "home" }
    }
  }

  var body: some Scene {
    WindowGroup {
      NavigationStack {
        Text("My app")
          .toolbar { BugReportButton(reporter: bugs.reporter) }
      }
      .bugReporting(bugs.reporter)  // also runs the simulator launch hooks, once
    }
  }
}
```

`BugKit.start` returns `log` (the session log), `reporter`, and `delivery` (when `cloudKitContainer:` is given). Its
hooks already carry the log (`logger`, `sessionLog`, `flushLog`); add the app's own in the closure.

**The hand-wired setup is deprecated for iOS apps.** Opening `SessionLog`, `CrashReports.shared.install`,
`BugStore().pruneLogs`, `CloudKitReportDelivery` with its `prepare` and foreground `start`, and `BugReporter(hooks:…)`
one by one still works and stays supported for the watch, extensions and special cases, but an iOS app should use
`BugKit.start`, so every app does the same steps the same way. See [the integration guide](docs/integration.md).

Rich diagnostics are on by default: each report gets recent interaction breadcrumbs and a public view/accessibility snapshot, and `options.richDiagnostics = false` turns both off. See [UI diagnostics](docs/integration.md#interaction-and-accessibility-diagnostics) for coverage and semantic action hooks.

See [integration](docs/integration.md) for context, extra files, dictation, simulator hooks and What's new. Dictation is off by default; Apple Speech requires speech and microphone usage descriptions in Info.plist; a cloud provider needs the microphone description. Set `BugKitCommit` in Info.plist to include the app’s commit in reports.

BugKitTracing, another library in the package, times steps and slow frames and sends them to a trace viewer. It is off until an app gives it an address ([docs/integration.md](docs/integration.md#bugkittracing-where-the-time-went)).

BugKitCamera, another library, is the camera feed the Mac apps share: capture at a chosen quality, a clip in place of
the camera, and the frame-rate meter, with each app's names and session log passed in ([docs/integration.md](docs/integration.md#bugkitcamera-the-camera-feed)).

BugKitPrivateBrowsing, another library, tells a private browser window from a normal one by its bundle id, title and
Safari profile, so the Mac apps that note or share what is in front hold back the same windows
([docs/integration.md](docs/integration.md#bugkitprivatebrowsing-is-this-browser-window-private)).

VoiceKit, the package's second library, turns speech into words and keeps a picked microphone for apps and keyboard extensions (no UI, nothing
from BugKit): see [docs/integration.md](docs/integration.md#voicekit-speech-to-words-in-an-app-or-a-keyboard).

## Enable each feature

Set options **before** constructing `BugReporter(hooks: ..., options: options)`, and keep `.bugReporting(reporter)` on your root view as in the quick start. Rich diagnostics (interaction breadcrumbs and the accessibility snapshot) are on by default; set `options.richDiagnostics = false` to turn both off.

### Clicks, touches and semantic actions

```swift
options.interactionLimit = 200  // recent events per report; clamped to 1...1,000
```

This records touches, approximate taps/drags/long presses, UIKit control actions and scene activity. Each report gets `interactions.jsonl`; events also go to your `logger` hook. For exact SwiftUI, keyboard or VoiceOver actions, add this to the relevant action handler:

```swift
reporter.recordInteraction("open_settings", fields: ["source": "keyboard"])
```

Give views stable identifiers, such as `.accessibilityIdentifier("settings-button")`, to make events easier to locate. See [automatic capture across windows](docs/integration.md#interaction-and-accessibility-diagnostics) for coverage and limitations.

### Accessibility tree dump

Each report gets `accessibility.json`, captured before the report dialog opens. It contains the public UIKit view/accessibility hierarchy, identifiers, labels, hints, frames and traits, bounded to 500 nodes and depth 30. It holds typed text and values with automatic redaction. Some virtual SwiftUI elements may be absent. It comes with interaction recording; `richDiagnostics = false` turns off both. See [coverage and limitations](docs/integration.md#interaction-and-accessibility-diagnostics).

### Crash capture and automatic filing

Install crash capture once at app launch, after creating the session logger:

```swift
CrashReports.shared.install(logger: log.logger)
```

Then configure the Mac listener using [Pull and file reports](#pull-and-file-reports) below and run:

```sh
listener/bug-listener --once --backfill  # first poll: include existing reports and crashes
listener/bug-listener                   # keep polling for new evidence
```

On the iOS simulator a crash ends once its file is written, without the system's crash report: there the system is the Mac, whose report puts up a "quit unexpectedly" dialog and blames whichever thread it likes (#131). Read the simulator app's `Documents/crashes` instead.

No separate listener flag is needed for crash discovery. It polls `Documents/crashes` even when no manual bug report exists; set `crash_dir` in the app's `apps.json` entry if your app uses another directory. Use `--backfill` before the first successful crash poll to include historical crashes, including after upgrading the listener.

### Setup checks and agent-readable status

After configuring `apps.json`, run these from the repository root:

```sh
listener/bug-listener doctor --json  # check config, tools, devices and tracker access
listener/bug-listener status --json  # read last poll, health and pending evidence
```

These commands need no feature flag. Run the listener at least once to populate status; keep it running for current results. `status` only reads local state. Omit `--json` for human-readable output. See [health checks and exit codes](docs/ops/listener.md).

### Other reporting features

| Feature | How to enable or configure it |
|---|---|
| Automatic app-triggered reports | Call `reporter.autoReport(reason: "call_failed", files: [callLog])`. Configure `options.auto.window` (600 seconds per reason) and `options.auto.maxBytes` (5 MB) before creating the reporter. No dialog; the report has a picture of the screen. See [automatic reports](docs/integration.md#automatic-reports). |
| Copyable error context | `options.copyableErrors` defaults to `true` for the dialog's errors (dictation, a report that was not saved). App error screens can use `BugProblem` and `BugProblemView`. |
| Errors on screen file themselves | On by default: every `BugProblemView` saves an automatic report (`reason` = its context), at most one per context per `options.auto.window`. Opt a context the app expects out with `BugProblem(..., autoFile: false)`. An extension sets `BugProblemFiler.current = .auto(...)` on a store in its app group, and the app calls `reporter.writer.adopt(from:)` at launch to take and upload those reports. See [errors on screen](docs/integration.md#errors-on-screen-file-themselves). |
| Wall and host-clock timestamps | Create `SessionLog(prefix: "app", clocks: [.wall, .mono])`. Both are off by default. |
| Memory on status lines | Use `log.status(every: 5, memory: true) { ... }` to include `rss_mb`. Default: off. |
| Bridge an existing logger | Convert fields with `fields.mapValues(\.foundation)` when the app's logger accepts `[String: Any]`. |
| Foundation context | Convert an existing `[String: Any]` context with `try context.mapValues { try JSONValue(foundation: $0) }`. Unsupported values throw `JSONValue.FoundationConversionError`; `BugReporterHooks.context` does not throw, so convert and handle the error before supplying it. |
| Apps with a keyboard extension | Link BugKit to the host target only. The model, store, writer and session log compile extension-safe; the reporter UI is unavailable in extensions. See [extensions](docs/integration.md#app-group-storage). |
| Private CloudKit delivery | Add the shared container entitlement, retain `CloudKitReportDelivery`, await `prepare(documents:)` before exposing the reporter/writer, pass `delivery:`, and call `start()` at launch/foreground. Only reports saved after opt-in upload. New adopters, `prepare(documents:)` and Mac apps pin `.upToNextMinor(from: "0.4.13")` and commit `Package.resolved`; existing 0.3.0–0.3.2 senders without `prepare` remain compatible with the reader. Configure the listener with `cloudkit_config`. Default: off. **TestFlight limit:** a TestFlight or App Store build uploads to CloudKit's Production database, and the supplied Mac reader reads only Development, so its reports do not reach the Mac over iCloud. iCloud's confirmation is enough for `BugKit.start`'s 30-day prune, so such a report can leave the device before anyone has filed it. When reports must arrive, install a development-signed build. See [CloudKit adoption](docs/integration.md#private-cloudkit-delivery). |
| Weekly usage summary | The listener appends one `kind: "usage"` line per app to `inbox.jsonl` every `usage_days` (default 7; `0` turns it off), from the `ui_*` breadcrumbs in pulled session logs. Set `"usage": false` on an app to skip it. `listener/bug-listener usage [--days N] [--json]` reads the logs already on the Mac. See [usage summary](docs/ops/listener.md#usage-summary). |
| Wake an agent for new reports | Set the top-level `event_command` in the listener's config to a command containing `{id}`. The program reads each event on standard input. Default: off. See [event delivery and retries](docs/ops/listener.md#tell-an-agent-about-each-new-report). |
| Shake and keyboard reporting | Enabled by `.bugReporting(reporter)`. `systemShake`, `gentleShake`, `commandI` and `dialogKeys` default to `true`. |
| Report button | Add `BugReportButton(reporter: reporter)` to your view or toolbar. |
| Session log association | Create `SessionLog`, then supply `sessionLog: { log.position }`, `logger: log.logger` and `flushLog: { log.flush() }` hooks as in the quick start. |
| Copy the log into each report | Set `options.copySessionLog = true` with the session-log hooks above; adds `session.jsonl`. Default: `false`. |
| Standalone report metadata | Set `options.writeReportJSON = true` to add `report.json` beside attachments. Default: `false`; the main `bugs.jsonl` index is always written. |
| Dictate a note | Set `options.dictation = true` (default `false`). Apple Speech is the default and needs `NSSpeechRecognitionUsageDescription` and `NSMicrophoneUsageDescription` in Info.plist. |
| Select a microphone | With dictation enabled, open the report's “Microphone” menu, choose “Refresh microphones” to load the inputs (and grant initial mic permission), then select Automatic, built-in, USB/wired, or a headset iOS offers. The preference is kept for later reports until that mic is found missing, on refresh or when dictation starts; picks apply before dictation starts. Opening a report does not query inputs or retune audio. |
| Disable automatic screenshots | Set `options.captureScreenshots = false` (default `true`). Applies to the report sheet, recapture, automatic reports and launch-hook reports. Private text is no reason to turn it off: see [what a report shows](docs/integration.md#what-a-report-shows). |
| Keep one screen out of reports | iOS: put `.keptOutOfBugReports()` on that screen's view. [What is left out and what stays](docs/integration.md#keep-one-screen-out). |
| Input level and mic picker on any voice input | With dictation enabled the report dialog shows a live input level meter beside the microphone menu. Apps with their own mic button on `NoteDictation` add `BugVoiceInputControls(dictation:)` beside it; `NoteDictation.level` (a `DictationInputLevel`, `value` 0...1, about 20 Hz, 0 when not listening) and `BugInputLevelMeter(level:)` / `(value:)` are public. See [the controls](docs/integration.md#the-microphone-picker-and-input-level-on-every-voice-input). |
| Words dictation should expect | Return `AppleDictationProvider(words: names, logger: log.logger)` from `hooks.dictationProvider`. See [voice input providers](docs/integration.md#voice-input-providers). |
| Deepgram or another speech server | Set `hooks.dictationProvider` to a factory returning `DeepgramDictationProvider` or your own `BugDictationProvider`. Cloud providers need only the microphone usage description; the app owns credentials. See [voice input providers](docs/integration.md#voice-input-providers). |
| Remove a report screenshot | Tap the ✕ on the screenshot in “Attached automatically.” Enabled by default. The choice persists for `.keepMoment`; `.recapture` takes a fresh image. Context stays attached. |
| Fresh evidence for “Log it and another” | Set `options.another = .recapture`. The default `.keepMoment` reuses the captured screenshot and diagnostics. |
| App context and extra attachments | Supply the `context` and `extraFiles` hooks; see the [integration example](docs/integration.md). |
| Commit in reports | Set `BugKitCommit` in the app's Info.plist to its build's git commit. |
| Simulator launch hooks | Set `options.launchHookPrefix = "APP"`; from 0.4.17, `.bugReporting(reporter)` runs them once per launch (an app wired by hand may still call `reporter.runLaunchHooks()` on appearance; they still run once). On earlier releases, call `reporter.runLaunchHooks()` on appearance. Launch with `SIMCTL_CHILD_APP_BUG="test note" xcrun simctl launch booted <bundle-id>` to save a report. Add `SIMCTL_CHILD_APP_BUG_AFTER=10` for slower cold launches (default 2 seconds), or use `SIMCTL_CHILD_APP_SHAKE_AFTER=2` to open the dialog. |
| Reset What's new for UI tests | Construct `WhatsNewSeen(launchHookPrefix: "APP", logger: logger)` once in app initialization and pass it to the row. Launch with `SIMCTL_CHILD_APP_WHATS_NEW_RESET=1`. This clears dismissal before the first home render. |
| About / version | Pin `.upToNextMinor(from: "0.4.13")` and commit `Package.resolved`. Add `BugKitAboutLink()` inside Settings navigation; set build Info.plist keys `BugKitCommit` and `BugKitRepositoryURL`. Pass `extraRows` for model name/version; see [adoption](docs/integration.md#about--version-in-settings). |
| What's new | Add the `scripts/whats-new.sh` build phase, load `WhatsNewSeen.bundledFeed()`, then display `WhatsNewRow` / `WhatsNewView`; see the [complete setup](docs/integration.md). |
| One Build entry (iOS) | Make one `BugKitBuildEntry(logger:)`, show `BugKitBuildLink(build)` in Settings and put `.bugKitUpdates(build)` on the root view. The row says "Build 412 · 415 is ready"; its page has Install, What's new and the folded details. It takes the place of the About, Updates and What's new rows. See [one Build entry](docs/integration.md#one-build-entry-on-iphone-and-ipad). |
| Updates (iOS) | Set `BugKitCockpitURL` in the Info.plist and add `BugKitUpdatesLink(logger:)` in Settings (or `BugKitUpdatesLink(cockpit:logger:)` for a runtime address). Updates needs the About commit key, the What's new feed and a Cockpit serving `/builds/index.json`. From 0.4.26, pass `about: BugKitAboutInfo()` and omit `BugKitAboutLink()` for one *About and updates* row. See [Updates](docs/integration.md#updates). |
| Automatic update banner (iOS) | Add `.bugKitUpdates(logger:)` to the app's root view (or `.bugKitUpdates(cockpit:logger:)` when the address is a runtime setting). It checks the Cockpit on launch and on return to the foreground, at most every 30 minutes, and shows "Build N is ready" with What's new and Install. The background notification is optional and off by default. See [the automatic check](docs/integration.md#the-automatic-check-a-banner-when-a-newer-build-is-served). |
| Say when the app is busy | Mark a call, recording, timer or unsent or unsaved work with `.bugKitBusy(draft.isEmpty ? nil : .unsent)` on a view or a `BugKitBusyMark` in a model. On iOS the banner, Install and a Mac that [installs tested builds](docs/ops/deploying.md#iphone-and-ipad-with-no-tap-bugkit-device-updatepy) wait. On Mac the helper and restart wait. See [busy](docs/integration.md#say-when-the-app-is-busy). |
| iOS's install question by itself (iOS) | Pass `asksOnOpen: true` to `.bugKitUpdates(…)`, only once the app's builds are tested before they are served. Off by default. Once per build, when the app is opened and not busy. See [the question](docs/integration.md#ioss-install-question-by-itself-once-per-build). |
| Say something before an install (iOS) | Pass `caution: BugKitInstallCaution("…", later: "After my workout")` to `.bugKitUpdates(…)` and `BugKitUpdatesLink`, and call `BugKitUpdates.endInstallWait()` when what the person waits for is over. Off by default. See [a caution](docs/integration.md#say-something-before-an-install). |
| A Mac app that updates itself (macOS, Mac Catalyst) | Keep one `BugKitMacUpdater`, add `.bugKitMacUpdates(updater)` to the root view, put `BugKitBuildMenuItem(updater)` in place of macOS's own About, mark busy work, and list the app for `scripts/mac-update.sh`. See [Mac apps](docs/integration.md#mac-apps-that-update-themselves). |
| Pair with the Cockpit | Create `CockpitPairing(request: .current(app:appLabel:scopes:), devices: KeychainCockpitDeviceStore(accessGroup:), keys: KeychainCockpitKeyStore())` and call `pair(cockpit:onWaiting:)`. Igor approves a card in his Inbox, and the app keeps its own key. The device identity and the Cockpit's address are shared through the `com.idvorkin.paired-device` Keychain group, which needs an entitlement. See [Cockpit pairing](docs/integration.md#pair-with-the-cockpit). |
| Your own Keychain item, readable from an extension | Link the `BugKitKeychain` product (no BugKit needed) and use `KeychainItem`. See [a Keychain item of your own](docs/integration.md#a-keychain-item-of-your-own-bugkitkeychain). |
| Send to the Cockpit | Create one `CockpitClient(base:key:store:)` per app with a `FileCockpitOutboxStore(url:)`, call `enqueue(path:json:)` then `flush()`, and flush again at launch and on foregrounding. The address must be https. For a large file, call `enqueue(path:file:contentType:)`: the outbox keeps only its path. See [Send to the Cockpit](docs/integration.md#send-to-the-cockpit). |
| Log retention | `BugKit.start` (from 0.4.17) prunes at launch; a hand-wired app calls `BugStore().pruneLogs(logger: log.logger)`. Add `keepNewest: 20` for a count cap; logs named by reports remain protected. |

For CloudKit troubleshooting, add `--diagnostics` to the signed Mac reader for local full-error inspection.
To check one report the listing omits, run the reader with `--fetch-report UUID`; see [the direct lookup](docs/integration.md#diagnose-a-report-missing-from-the-query).
The Development schema needs a `BugKitReport.recordName` Queryable index; see [setup](docs/integration.md#private-cloudkit-delivery).
Apps using dictation should adopt v0.3.2 to receive the fix for doubled partial/final transcripts.


For package updates, workarounds to remove, per-app options and downstream verification, see [adopting the merged features](docs/migration.md#adopting-the-merged-features). It covers Exercise Analyzer, Context Grabber and Magic Monitor separately.

For Debug symbolication, set Xcode’s `DEBUG_INFORMATION_FORMAT = dwarf-with-dsym` and keep the dSYM from the exact build that crashed. Xcode can place both the app stub and `<App>.debug.dylib` DWARF files in one `<App>.app.dSYM`; the script scans both. A Debug build without this setting may have no dSYM, in which case the script exits 2. Multiline watchdog reasons are printed as a single cause line.

For agent tools, use `scripts/log-tool.sh` to slice logs, `scripts/symbolicate.sh` with a matching dSYM, and `scripts/inbox-monitor.sh [app]` to [watch what the listener filed](docs/ops/pulling-and-filing.md#watching-what-the-listener-filed). `scripts/bugs-monitor.sh [app]` is the older mode that polls devices itself. Configure `pull_extra` in an app's config entry for extra paths copied by `pull-reports.sh`. Source `scripts/smoke-lib.sh` from app-specific simulator checks, and claim the repo's own simulator with `scripts/with-simulator.sh <name> -- <command>`, which shares the Mac's simulators with other repos by lock; see [simulator setup](docs/ops/simulators.md).

## Pull and file reports

The listener needs [uv](https://docs.astral.sh/uv/), Xcode’s `devicectl`, and paired devices. GitHub trackers also need authenticated `gh`; beads trackers need `bd`.

From the repository root:

```sh
mkdir -p ~/.config/bug-kit ~/tmp/agent/bugs
cp listener/apps.example.json ~/.config/bug-kit/apps.json
# Edit apps.json: app name, bundle ID, local repo and tracker.
listener/bug-listener doctor --json
listener/bug-listener --once --dry-run --backfill
listener/bug-listener --once --backfill
listener/bug-listener
# From another terminal:
listener/bug-listener status --json
```

**First contact matters:** reports and crashes have separate [first-contact baselines](docs/ops/listener.md#automatic-crash-discovery). Check what the listener will file for your tracker and `event_command` setting. Use `--backfill` on the first real poll to file existing evidence, including when upgrading from a listener that did not discover crashes. A dry run copies files and writes logs, but leaves issues, seen-store, inbox and notifications unchanged.

Crash files are discovered on every poll, even without a manual report. Signal/exception crashes include the latest preceding session log when its start time is available; that association is explicitly marked as inferred. MetricKit payloads keep their crash/hang evidence without claiming an exact session.

Reports land under `~/tmp/agent/bugs/<app>/<device>/`. See [evidence retries](docs/ops/listener.md#what-one-poll-does) for when the listener files a report with missing evidence. Issues name the local copies by path, and a private GitHub project's issue also [shows the screenshot](docs/ops/listener.md#the-picture-in-the-issue).

Apps storing evidence in an App Group can pass the group's `Documents` directory to the store, log and crash capture, and set `app_group` in their entry in the apps config; the listener and `scripts/pull-reports.sh` (including `--check`) then copy from the group's container. See [App Group storage](docs/integration.md#app-group-storage).

See [listener setup](docs/ops/listener.md) for configuration, logging and launchd. For manual pulls and deployment:

```sh
scripts/pull-reports.sh                       # all configured apps and devices
scripts/pull-reports.sh --roles --dest ~/tmp/agent/my-app-logs my-app  # one app, into <dest>/phone and <dest>/ipad
scripts/pull-reports.sh --check               # devices and CloudKit; 1 unfiled, 2 lookup error, 3 listener stale
scripts/deploy-all.sh my-app --dry-run        # inspect the configured deployment commands
```

## Documentation

| Guide | Contents |
|---|---|
| [Integration](docs/integration.md) | Hooks, options, session logs, dictation and What's new |
| [Report format](docs/report-format.md) | JSON Lines keys and storage layout |
| [Principles](docs/principles.md) | Evidence, reporting, deduplication, crashes and debugging practices |
| [App migrations](docs/migration.md) | Historical feature matrix and EA, CG and MM migration checklists |
| [User stories](docs/stories/README.md) | Acceptance criteria and verification rungs |
| [Operations](docs/ops/README.md) | Pulling, filing, signing, deployment, runners and simulators |
| [App checklist](docs/app-checklist.md) | What every app that adopts BugKit sets up, each item linked to its doc |

## Where a bug gets fixed

**A bug in BugKit's code is fixed in BugKit, not in the app.** That covers the dialog, shake, dictation, the store
and its format, crash capture, pruning, What's new, the listener and the scripts. Every app shares one copy, so a
patch inside one app leaves the others broken and the copies drift apart, which is how three apps ended up with
three bug-report implementations.

1. File the issue here (idvorkin/bug-kit), quoting the app's report and log line. The app's issue links to it.
2. Fix it on a branch here, with a host test that fails before the fix. This is a public repo, so leave out
   personal data.
3. PR and merge, then bump the BugKit version in each app (its SPM reference) and redeploy.
4. Until the fix lands, an app may work around it through BugKit's hooks or options, never by copying BugKit's
   code in. Mark the workaround with a `ponytail:` comment naming the BugKit issue.

Example: Context Grabber's dictation reset (CG #249) was fixed here as PR #3, then picked up by each app.

A bug in the app's own hooks (its context, screen names, extra files, logger bridge) stays in the app.

## Developing BugKit

### Swift style

Swift sources follow `.swift-format` (two-space indent, 120 columns; one-line `a = x; b = y` assignments stay allowed).
`just fmt` rewrites them in place and `just lint` checks them; CI and the no-mistakes lint step run the same check.
It uses the `swift format` built into the Xcode toolchain, so there is nothing to install and no package dependency.

### Beads work tracking

Use Beads (`bd`) for agent task tracking. GitHub remains the intake for reports and the review surface for PRs; link related issues with `--external-ref <issue-url>`.

GitHub holds no copy of the list, because this repository is public. A fresh clone starts without it, so work from a checkout that has it:

```sh
bd prime
bd ready
bd create "Describe the work" --type task --description "Why and acceptance criteria"
bd update <id> --status in_progress
# After implementing and validating the work:
bd close <id> --reason "What shipped and how it was verified"
```

Create a bead before starting work and close it after completion. Worktrees share the main checkout's embedded Dolt database. Task data stays out of code commits and PRs, and it never goes to GitHub: `bd dolt push` and `bd dolt pull` do nothing here unless a computer has its own private remote. Before setting one up, follow [.beads/README.md](.beads/README.md). [AGENTS.md](AGENTS.md) defines the workflow and shared-simulator rules.

### no-mistakes validation

Every code or config change (including `.no-mistakes.yaml`, CI, entitlements and project settings) must pass no-mistakes before merge. The pipeline supplies the review as well as validation. Docs-only changes, such as README or docs text, a story Status line or a ledger row, skip it and are pushed straight to the branch on `origin`; see [AGENTS.md](AGENTS.md).

This repo uses [.no-mistakes.yaml](.no-mistakes.yaml) for targeted local validation and [.github/workflows/ci.yml](.github/workflows/ci.yml) for the full Swift/Python regression suite and compilation for iOS, macOS and Mac Catalyst. The local Test agent runs only host tests relevant to the change; simulator and device checks run once in the driving session and are recorded in the PR body.

On a new checkout, with `no-mistakes` installed and a supported agent configured:

```sh
no-mistakes init
no-mistakes doctor
# Commit the intended changes on a feature branch, then:
no-mistakes axi
no-mistakes axi run --intent "Describe the user's goal and constraints"
```

The run performs review, validation, documentation, push, PR creation and CI monitoring. Resolve any decision gates through `no-mistakes axi respond`; `no-mistakes axi status` shows progress. The repository's custom gate commands and instructions take effect after `.no-mistakes.yaml` is merged into the default branch. Initializing the local gate alone does not publish changes or configure GitHub branch protection.

### Manual checks

On a Mac with Swift 6+, uv and `jq` (used by the shell scripts):

```sh
swift test
uv run --python 3.12 --with typer --with pytest --with pytest-xdist pytest --import-mode=importlib listener/ Tests/ scripts/tests/ -n auto --dist worksteal
for script in scripts/*.sh; do bash -n "$script"; done
```

On Linux, `just test-linux` (`scripts/test-linux.sh` says what it needs) runs the host tests that need no Apple framework, then cross-builds the package and its tests for macOS, iOS and the simulator with a Darwin Swift SDK. It does not replace `swift test` on the Mac.

Swift tests cover storage, concurrent writes, report flow, dictation merging and the dictation controller, logs, crashes, What's new, VoiceKit's speech engine and microphone picker, tracing, BugKitCamera's quality choice, rate meter and clip playback, and BugKitPrivateBrowsing's rules. Python tests cover listener parsing, deduplication, independent crash discovery, evidence retries, doctor/status JSON and deployment commands with fake tools.

With XcodeGen and a selected iOS simulator, run `scripts/test-ios-diagnostics.sh <simulator-udid>` to check what the accessibility list holds and leaves out, traversal limits and control capture. With `xcbeautify` installed (`brew install xcbeautify`) the console shows its summary; without it, the raw output. The whole xcodebuild output is kept in `DerivedData/BugKitDiagnostics/test.log` (or `$BUG_KIT_TEST_LOG`), and the exit status is xcodebuild's.

Host tests do not exercise the iOS UI. Typecheck it with an installed iOS SDK:

```sh
modules="$(mktemp -d)"
xcrun --sdk iphoneos swiftc -emit-module -module-name BugKitKeychain -swift-version 6 -target arm64-apple-ios17.0 \
  -sdk "$(xcrun --sdk iphoneos --show-sdk-path)" -emit-module-path "$modules/BugKitKeychain.swiftmodule" Sources/BugKitKeychain/*.swift
xcrun --sdk iphoneos swiftc -typecheck -swift-version 6 -target arm64-apple-ios17.0 \
  -sdk "$(xcrun --sdk iphoneos --show-sdk-path)" -I "$modules" Sources/BugKit/*.swift
xcrun --sdk iphoneos swiftc -typecheck -swift-version 6 -application-extension -target arm64-apple-ios17.0 \
  -sdk "$(xcrun --sdk iphoneos --show-sdk-path)" Sources/VoiceKit/*.swift
bash scripts/check-tracing.sh  # BugKitTracing: builds for an extension, and refuses text made at run time
```

For device verification, shake, save with “Log it and another,” then save a second note. Confirm the listener receives two reports with their evidence. Record whether a fix was verified on the host, in a simulator or on a device; see the [test ladder](docs/ops/test-ladder.md).
