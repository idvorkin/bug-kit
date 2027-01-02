# The app checklist

Every app that adopts BugKit follows this list. Each item links to the doc or API that implements it, so the list
stays short and the detail lives in one place. Link this page from each app's AGENTS.md.

## In the app

| Item | Done when | How |
|---|---|---|
| Report a problem | iOS: a shake (also over sheets and alerts), ⌘I on a hardware keyboard and a 🐞 button each open the report dialog. macOS: the app's own report action saves through `BugReportWriter.saveChecked` | iOS: [Quick start](../README.md#quick-start), `.bugReporting(reporter)` on the root view and `BugReportButton` in a toolbar. macOS: [a sheet of your own](integration.md#a-sheet-of-your-own), [macOS storage](integration.md#macos-storage-and-command-line-tools) |
| Rich diagnostics | iOS: reports carry interaction breadcrumbs and the accessibility snapshot, and the main controls have stable `.accessibilityIdentifier`s. macOS and watchOS have no reporter UI to capture from | [UI diagnostics](integration.md#interaction-and-accessibility-diagnostics) |
| Pictures and typed text | Left on, also in an app that shows private text: a report goes only to the owner's Mac, and the listener decides what an issue shows. A screen that shows a key or a pairing code has `.keptOutOfBugReports()` | [What a report shows](integration.md#what-a-report-shows) |
| Dictated text | An app whose screens show dictated text has `"screen_in_issues": false` in the listener's config, so its pictures stay out of its issues | [Keep an app's screen out of its issues](ops/listener.md#keep-an-apps-screen-out-of-its-issues) |
| Session log | One `SessionLog` per launch; the report names its position; old logs pruned at launch | [Integration](integration.md), [logging conventions](ops/logging.md) |
| Crash capture | `CrashReports.shared.install` at launch, after the session log | [Crash capture and automatic filing](../README.md#crash-capture-and-automatic-filing) |
| What's new | The `whats-new.sh` build phase, with each entry linked to its user story; the home screen shows `WhatsNewRow` | [Integration](integration.md), step 4; [user stories](stories/README.md) |
| About and version | A Settings row shows the version, build and commit linked to GitHub | [About / version in Settings](integration.md#about--version-in-settings) or [About and updates](integration.md#updates), or one Build entry: [iPhone and iPad](integration.md#one-build-entry-on-iphone-and-ipad), or [a Mac app's menu](integration.md#mac-apps-that-update-themselves) |
| Mac updates | A Mac app shows *Restart to update*, marks what must not be interrupted, and has a `mac` entry in `apps.json` | [Mac apps that update themselves](integration.md#mac-apps-that-update-themselves), [the helper](ops/deploying.md#mac-apps-mac-updatesh) |
| CloudKit delivery | Opt-in, the shared container entitled, `prepare(documents:)` before showing the reporter, `start()` at launch and foreground | [Private CloudKit delivery](integration.md#private-cloudkit-delivery) |
| Watch | A watch app saves reports with `WatchBugReportView` and has its own `apps.json` entry | [watchOS reporting](integration.md#watchos-reporting) |
| Data survives a reinstall | On by default: deleting the app, installing it again and opening it brings back everything that existed only on the device, without a tap | [Keeping people's data](principles.md#keeping-peoples-data) |
| BugKit pin | An exact BugKit tag, never `main`, bumped once per train | [Each app's agent](integration.md#each-apps-agent) |

## Around the app

| Item | Done when | How |
|---|---|---|
| Listener entry | The app's bundle (and watch bundle) is in `~/.config/bug-kit/apps.json`, and `bug-listener doctor --json` is clean | [Setup checks](../README.md#setup-checks-and-agent-readable-status), [listener](ops/listener.md) |
| Signing | Automatic signing works for each device build | [Signing](ops/signing.md) |
| Tested builds | A `test-release` recipe runs the app's full test round, so only a build that passed it is offered | [Deploying](ops/deploying.md#tested-before-it-is-offered-test-release) |
| No-tap installs | An iPhone or iPad app whose builds are tested marks its calls, recordings and unsaved work, runs a BugKit from story 109 on, and has `"auto_install": true` in `apps.json` | [Deploying](ops/deploying.md#iphone-and-ipad-with-no-tap-bugkit-device-updatepy) |
| Deploying | One build per train, installed with `scripts/deploy-all.sh`, or a recipe with the same [locks](ops/deploying.md#which-lock-a-build-takes) | [Deploying](ops/deploying.md) |
| Simulators | The repo's own named simulator, claimed with `scripts/with-simulator.sh` (a lock per simulator, a RAM cap on the booted count) | [Simulators](ops/simulators.md) |
| Test ladder | Each fix names the cheapest rung that proves it: host, simulator or device | [Test ladder](ops/test-ladder.md) |
| Shared bugs | A bug or practice that applies to every app is filed and fixed here, and the app's issue links to it | [Where a bug gets fixed](../README.md#where-a-bug-gets-fixed) |
