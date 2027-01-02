# Operating iOS apps from a Mac, with agents

This folder describes how Exercise Analyzer (EA), Context Grabber's native app (CG) and Magic Monitor (MM) are built, deployed, tested and debugged on real devices by coding agents that cannot see the screen. It is written generally: each page names where a rule came from, and every device id, team id and account is a placeholder.

| Page | What it covers |
|---|---|
| [logging.md](logging.md) | Event catalogue, input sources, logic versions, memory and companion-device events |
| [listener.md](listener.md) | Configure bug-listener, independent crash discovery, doctor/status JSON, retries, dry runs and launchd |
| [pulling-and-filing.md](pulling-and-filing.md) | Getting logs, reports and crashes off the phone and iPad; filing each report once; devicectl quirks |
| [runners.md](runners.md) | The listener, Monitor versus `/loop`, background builds, the no-mistakes pipeline, one agent at a time |
| [deploying.md](deploying.md) | Build once, install on the phone, the iPad and the watch; which lock a build takes; the BUILD SUCCEEDED rule; error 10002 |
| [signing.md](signing.md) | Keeping automatic signing working: which builds need the Xcode account, how to check, new devices, new capabilities |
| [simulators.md](simulators.md) | Sharing simulators across repos by lock, launch hooks, privacy grants, editing preferences behind cfprefsd, erase needs shutdown |
| [test-ladder.md](test-ladder.md) | Host, simulator and device rungs, and naming the rung |
| [releasing.md](releasing.md) | When BugKit is tagged (library changes only, at most daily), pins up to the next minor with the lockfile, moving every app with one command, scripts from one place |
| [crashes-and-tools.md](crashes-and-tools.md) | Symbolicating MetricKit payloads, `.ips` reports, Instruments from the command line |

## Scripts

Pulling and deployment use `~/.config/bug-kit/apps.json`, the listener's file. What's new takes its repository and story settings through command-line options.

- `scripts/pull-reports.sh [--check] [app]`, or `[--roles] --dest <folder> <app>`: pulls logs, reports and crash files from every device ([pulling-and-filing.md](pulling-and-filing.md)).
- `scripts/inbox-monitor.sh [app]`: prints what the listener files as it lands, for an agent's Monitor ([pulling-and-filing.md](pulling-and-filing.md#watching-what-the-listener-filed)).
- `scripts/deploy-all.sh <app> [--only …] [--register dev] [--watch] [--dry-run]`: builds once and installs on every device, beside other apps' builds.
- `scripts/ota-upload.sh <App.app> --name <prefix> [--repo dir]`: [over-the-air publication after a cable install](deploying.md#over-the-air-after-a-cable-install).
- `scripts/ota-build.sh`: builds an app's committed HEAD and publishes it over the air; it and the other shared release scripts (signing key, build numbers) are in [deploying.md](deploying.md#over-the-air-without-an-install-ota-buildsh-and-the-shared-release-scripts).
- `scripts/ota-watch.sh [--once] [--thread ID] [--send-thread ID] <app checkout>…`: publishes each app's main with its `just ota` after its merges, and sends an unconfirmed package again without building it again ([deploying.md](deploying.md#every-merge-on-builds-ota-watchsh)).
- [Mac updates and rollback](deploying.md#mac-apps-mac-updatesh) with `scripts/mac-update.sh`.
- [Tested builds on the iPhone and iPad with no tap](deploying.md#iphone-and-ipad-with-no-tap-bugkit-device-updatepy)
  with `scripts/bugkit-device-update.py`.
- `scripts/test-rounds.py`: `ota-watch.sh`'s other half, for an app with a `test-release` recipe: runs that full test round for each new build and releases the build in the Cockpit when it passes ([deploying.md](deploying.md#tested-before-it-is-offered-test-release)).
- `scripts/whats-new.sh <out.json> --repo … --base-url …`: the What's new build phase; `--check <base>..<head>` instead says whether a change would go unmentioned ([integration.md](../integration.md)).
- `scripts/bump-apps.py <version> [--apply] [--only …] [--pin minor]`: moves every app's pin and lockfile onto a release ([releasing.md](releasing.md)).
- `scripts/check-build-entry [folder]`, or `--all [--repo NAME=FOLDER]`: names, with file and line, where an app shows its build more than once ([the checklist](../app-checklist.md#one-build-entry)).
- `scripts/bugkit-scripts.sh [--min n]`: which BugKit's scripts an app runs: `$BUG_KIT`, `~/gits/bug-kit`, then the package checkout ([releasing.md](releasing.md#scripts-from-one-place)).

## Background jobs

Four jobs can run in the background on a Mac, each under a small signed app whose name macOS shows in Login Items and in
its "can run in the background" notice:

| Shown as | Install | Remove |
| --- | --- | --- |
| App Build Watcher | `scripts/ota-watch.sh install …` | `scripts/ota-watch.sh uninstall` |
| BugKit Bug Listener | `listener/bug-listener install` | `listener/bug-listener uninstall` |
| BugKit App Updater | `scripts/mac-update.sh schedule` | `scripts/mac-update.sh unschedule` |
| BugKit Device Updater | `scripts/bugkit-device-update.py schedule` | `scripts/bugkit-device-update.py unschedule` |

Each needs chop-conventions' `background-item` skill, in `~/.claude/skills` or `~/gits/chop-conventions`, uv, and the
Mac's Apple Development identity. If `scripts/background-item.sh` can't find the executable, the installer stops before
preparing or replacing the job. Installing replaces a job with the same label, starts it at once and may bring one
macOS notice. To see what is installed:
`~/.claude/skills/background-item/background_item.py status`, or the same file under
`~/gits/chop-conventions/skills`.

## Sources

The rules come from these places:
- the apps' justfiles, `scripts/`, DEBUGGING.md, TESTING.md and AGENTS.md;
- chop-conventions `deployment/ios-device-signing.md` (PR #238) and `dev-inner-loop/` (PR #239);
- the agents' session notes from 2026-09 and 2026-10.
