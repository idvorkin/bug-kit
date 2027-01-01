# Running the listener

[Back to BugKit](../../README.md) · [Operations](README.md).

`listener/bug-listener` is a [uv](https://docs.astral.sh/uv/) script that uses Typer. uv installs its dependencies
on first run. It needs Xcode's `devicectl` with each device paired, `gh` logged in for GitHub trackers, and `bd`
for beads.

### Configure

Copy the example to `~/.config/bug-kit/apps.json` and edit it. Only `apps.example.json` is in the repo.

```sh
mkdir -p ~/.config/bug-kit ~/tmp/agent/bugs
cp listener/apps.example.json ~/.config/bug-kit/apps.json
```

Each app needs:

- `name`, the folder name under `~/tmp/agent/bugs/`;
- `bundle`, the bundle id;
- `repo`, the local checkout;
- `tracker`, one of `{"kind": "github", "repo": "owner/name"}`, `{"kind": "beads"}` (filed with `bd create` in
  `repo`), or `{"kind": "none"}` (inbox and notification only).

Optional: `log_dir` (default `Documents/logs`, for older reports whose `log` is a bare file name) and `crash_dir`
(default `Documents/crashes`); `"screen_in_issues": false` [keeps an app's screen out of its issues](#keep-an-apps-screen-out-of-its-issues). The top-level `poll_seconds` defaults to 300. Commands below run from the repository root. A dry run still copies files and writes `listener.log`; it leaves tracker, seen-store, inbox and notifications unchanged.

### Local Mac apps

For automatic updates, see [the Mac update helper](deploying.md#mac-apps-mac-updatesh). The listener uses
`mac_dir` for reports.

Set `mac_dir` on a Mac app entry to the **storage root containing `bugs.jsonl`**, not its `bugs` subdirectory:

```json
{
  "name": "example-mac",
  "bundle": "com.example.MacApp",
  "mac_dir": "~/Library/Application Support/com.example.MacApp",
  "tracker": { "kind": "github", "repo": "owner/mac-app" }
}
```

The listener reads this local Mac store on every poll in addition to pulling the same bundle from paired
iPhones and iPads, so an app with both a Mac and an iPad build (Magic Monitor) needs one entry. On devices
without a Mac-only app, its copies log `absent: app_not_installed` like any app not installed there. Local Mac
filing continues when device discovery fails. CloudKit intake remains available for the same app and shares
its bundle+report-ID delivery receipts. Local reports reach the inbox with `"device": "mac"`.

BugKit's updated Mac defaults use Application Support/<bundle ID>, or the executable name for an unbundled
app such as `lcd-timer` ([Mac adoption](../integration.md#macos-storage-and-command-line-tools)). For an
existing custom store, use its actual root instead: Magic Monitor can keep
`~/Library/Application Support/MagicMonitor`. Like the device lane, each report's folder, its session log
and crashes are copied to `~/tmp/agent/bugs/<name>/mac/` before filing/inbox handoff. The app's source files
are never moved or marked.
`log_dir` and `crash_dir` retain their device defaults; the local lane strips the leading `Documents/`, so
they resolve to `logs` and `crashes` beneath `mac_dir`. Report evidence paths stay relative to that root.
The [report evidence retry rules](#what-one-poll-does) apply here too. Paths escaping the root and nested evidence symlinks are rejected.
Listener state and `mac_dir` must not overlap.

Mac stores follow the same [first-contact rules](#automatic-crash-discovery) as devices. A report whose
`<folder>/report.json` carries a non-empty `beads` field was filed by the app's own filer (Magic Monitor's
`just file-bugs` wrote the Beads id there before mmn-6w8 retired it); the listener records that id as the
delivery receipt, logs `outcome: filed_by_app` and never refiles it, even under `--backfill`. GitHub UUID
markers and shared listener receipts also prevent refiling. Magic Monitor's handover followed this order: its
filing script was stopped before the listener took over filing, `--once --dry-run --backfill` previewed the
unfiled old reports, `--once --backfill` filed only the history that still needed it, and then mmn-6w8 removed
the Mac-only `scripts/file-bugs.sh` and its recipe. Any other app retiring its own Mac filer should follow the
same order, then check that a newly saved local report reaches the tracker and the inbox exactly once.

`mac_store` log events and `status.json.mac_stores` expose root reachability; `doctor` checks local roots
without filing. A readable Mac store counts as reachable even when no device is paired.

When a store the listener has read before can't be read for 24 hours, it says so once: an event through
[`event_command`](#tell-an-agent-about-each-new-report), a Herdr notification and a `mac_store_unreadable` log line. The
24 hours start at the first poll that could not read it, and a poll that can read it ends the spell, so a later spell is
told again. Without `event_command` only the notification and the log line say it. A store never read is not told; `doctor` names it. `doctor` runs with the rights of the terminal it is started
from, so it can read a folder that macOS keeps from the installed listener. Compare with the listener's own `mac_store`
lines.

Set `app_group` to an App Group identifier such as `group.com.example.myapp` when that app stores its evidence in the group's `Documents` directory. Every index, report-folder, log and crash copy then uses `devicectl`'s `appGroupDataContainer` domain with the group identifier. Without it, copies use `appDataContainer` with the bundle ID as before. `bundle` still identifies the app for reports and tracker configuration. The selected group must belong to the installed app and be accessible on the paired device; a wrong group can prevent the listener from reading the index. The listener does not fall back to the app's private Documents. `scripts/pull-reports.sh` reads the same entry: its `--check`, `bugs.jsonl`, report-folder, log, crash and `pull_extra` copies use the group too.

```json
{
  "name": "myapp",
  "bundle": "com.example.myapp",
  "app_group": "group.com.example.myapp",
  "tracker": { "kind": "github", "repo": "owner/myapp" }
}
```

Keep the `Documents/bugs.jsonl`, `Documents/bugs/`, `Documents/logs/` and `Documents/crashes/` layout inside the group. `log_dir` and `crash_dir` remain relative to the selected container. Use `--once --dry-run --backfill` to inspect an existing store, then `--once --backfill` to include historical reports. See [app setup](../integration.md#app-group-storage).

### The picture in the issue

Every issue names the screenshot's place on the Mac. For a GitHub tracker the listener also asks GitHub, each time it
files a report, whether the project is private (`gh repo view --json visibility`). It asks about the project that holds
the issue, also when the app's tracker has since been pointed at another one:

- `PRIVATE`: it uploads the picture as an attachment of the issue. GitHub shows a private project's attachments only to
  someone who is signed in and can see the project. The upload needs a `gh` whose `gh issue edit` has `--attach`.
- Any other answer, or none: the picture stays on the Mac.

The upload comes after the report is filed and handed over, so a failed one changes nothing else: the issue still names
the place, and the listener does not try again. A report commented as "Seen again", and a picture that came late to an
incomplete CloudKit copy, get the picture in a comment. Making a private project public also makes its issues public, so
look through their pictures first. Beads name the place only.

The list of what was on screen (`accessibility.json`) holds typed text and is never uploaded: every issue names its
place.

#### Keep an app's screen out of its issues

Dictated text stays out of every issue, also a private project's. So an app whose screens show dictated text, such as a
dictation keyboard, gets one more line in its entry:

```json
"screen_in_issues": false
```

The listener then never uploads that app's picture, whatever GitHub says. The picture and the list of what was on screen
are still copied to the Mac, and the issue names both places. The default is `true`. The setting is about the screen
only: the app keeps dictated text out of its note, context and problem fields itself, because those are written into the
issue.

### Tell an agent about each new report

`inbox.jsonl` waits until someone reads it. To wake an agent, set the top-level `event_command` to a program that takes
one event:

```json
"event_command": "agent-inbox add --source bug-listener --request-id {id} -"
```

For each eligible report the listener queues one event. On each attempt it runs the command without a shell, replaces
`{id}` with the event ID and writes the event to its standard input as plain text:

- the app, its version and commit when available, the device and the time the report was made;
- the reporter's own words, whole;
- the issue's address, the bead and its repo, or a note that the app has no tracker;
- where the screenshot is, with the Mac's name, or whether the picture is absent or unavailable on the Mac. If the app left the picture out of a CloudKit upload, the event says the listener will copy it when it next reaches the device. If the device completes the report while the event waits, the listener updates the picture line to describe the device copy. A crash names its diagnostic file instead, and a [Mac crash's call stack](#mac-crashes) when there is one.

Exit code 0 means the program took the event. If the program fails to start, exits with any other code or times out
after 60 seconds, the listener keeps the event in [the queue in `seen.json`](../report-format.md#listener-evidence-and-delivery-state)
and retries on later polls, even after a restart. Each poll stops sending at the first failure. The next poll starts
with the events tried least, oldest first among ties, so one refused event does not hold up the others.
Filing continues and the poll records no error for a failed send. See [status](#doctor-and-status-for-agents) for the waiting count.
The listener saves the queue before appending the inbox line because that line counts as delivery after a restart.
The ID comes from the app bundle and report key. A [Mac folder that can't be read](#local-mac-apps) also queues an event,
with its own text and an ID from the app bundle and the time the spell began. Record each ID once and return 0 on repeats to avoid duplicate work
if the listener retries after a timeout.

Reports made before the first poll with `event_command` are filed as usual and not sent. The same cutoff applies each
time the listener starts sending again. The listener compares fractional timestamps with the exact cutoff. For timestamps
in whole seconds, such as those in crash filenames, the entire second of the cutoff counts. A phone or app reached for
the first time later follows the [first-contact rules](#automatic-crash-discovery). A report somebody else filed is
not sent either, just as it gets no inbox line. Weekly usage and the line that [completes](#what-one-poll-does) a report are
not reports.

A report that no person wrote (a crash, a hang, or a report the app saved itself) starts with "Automatic", and the same fault
is sent at most once in 24 hours. The clock starts when the program takes the event; a report that was not sent does not start it. While it waits, further reports
of the same fault are filed without queuing another event. A fault is the app plus the report's `reason`, or for a crash
its signal or exception and the first three frames that are not system plumbing. iOS hands one crash over twice, as BugKit's
own file and as a MetricKit payload with the same second in its name. The listener remembers that second for each app and device for 30 days
after the first report, so only the first is sent even if the other arrives days later. The match applies only to a
single crash fault. A payload with multiple distinct crash faults is checked for fresh faults as usual.
A new hang alongside a paired crash still triggers an event. Only the hang counts toward the 24-hour limit in that
case. A payload with only hangs never marks a crash. MetricKit events use the [diagnostic builds](../report-format.md#listener-evidence-and-delivery-state).
Two different faults that fail in the same three places count as one.

Keep keys out of the command: every program on the Mac can read another's arguments. A poll without `event_command`
files reports without queuing events. Events already kept wait for the next poll with a command.
So give every config that is used with the same state folder the same setting, also the one you pass to a manual `--once`.

### What one poll does

1. It lists devices with `xcrun devicectl list devices --json-output`: physical iPhones and iPads only, named by
   model (`iphone-17-pro`, `ipad-air-11-inch-m3`).
2. It probes each device with `devicectl device info lockState`. That proves the device is reachable and records
   whether it is locked.
3. For each app, it copies `Documents/bugs.jsonl`. Each line's key is its `id`, or `reported_at` for older lines.
4. For each key not in `~/tmp/agent/bugs/seen.json`:
   1. it checks the tracker for the issue marker, because the app's own `just file-bugs` may already have filed
      it;
   2. it copies the report's folder, the session log it names to
      `~/tmp/agent/bugs/<app>/<device>/`;
   3. it files the report, naming the screenshot's place on the Mac;
   4. it saves any eligible event, appends a line to `~/tmp/agent/bugs/inbox.jsonl` and sends
      `herdr notification show` if `herdr` is on PATH;
   5. it adds the picture to a private GitHub project's issue ([the picture in the issue](#the-picture-in-the-issue)).
5. Independently of the manual index, it copies the crash folder and files newly discovered diagnostic files with their session evidence.
6. After processing reports and crashes, the listener tries the queued events through
   [`event_command`](#tell-an-agent-about-each-new-report) if configured.
7. If filing fails, the next poll retries. For a report folder or session log that fails to copy, the listener
   counts failures separately for each path, even if a copy succeeds in between. The report stays pending while
   any path that failed this poll has fewer than six failures. Once all paths that failed this poll reach six,
   the listener files the report with the evidence it has. The issue lists each missing path under "Not copied"
   and the [inbox line](../report-format.md#listener-evidence-and-delivery-state) records `not_copied`.
   If filing or completion needs another poll, the listener keeps that decision and skips further copies for the report.
   [Crash session logs](#automatic-crash-discovery) keep their own retry rule. Repeated index lines are handled once per poll.

   BugKit creates a report folder before writing any files. If the report names no screenshot or file and a
   device copy fails, the listener can check the folder with `devicectl device info files`. An empty folder
   can trigger NSCocoaErrorDomain 260 naming the Mac's destination. A successful listing with no files confirms
   the empty folder and counts as a copy (`empty: true`). A missing folder returns error 7001.

   Expected misses on the index and crash folder are not errors: a file the app never made (devicectl's "Failed to retrieve the file node", CoreDeviceError 7000) logs `copy` with `absent: path`, and an app not installed on that device (`ContainerLookupErrorDomain`, confirmed by `devicectl device info apps` not listing the app's bundle) logs `absent: app_not_installed` and sets no first-contact baseline, so the [first-contact rules](#automatic-crash-discovery) apply when the app is installed later. If the app list shows the app, or the listing itself fails, the container or App Group lookup really failed: the `copy` logs `error: container_lookup_failed` and counts as an error. Real failures, such as a device that drops the connection (CoreDeviceError 4000), still count.

GitHub deduplication prefers UUID markers. Timestamp markers match legacy reports or issues that have no UUID; two UUID reports at the same timestamp remain distinct. The note-prefix fallback applies only to marker-free issues, and it does not drop the report: the evidence is pulled and the report is commented on the matched issue as "Seen again" (reopening one closed as completed), with `seen_again: true` on its inbox line. A report older than the matched issue is the report that issue was filed from by hand, and counts as already filed. The lookup reads at most 10,000 issues per repository; a list that reaches that limit counts as a failed read, since a marker could sit on an issue it did not read, so nothing is filed (or baselined) for that repo until the list fits.

Beads deduplication looks up the `<!-- bug-id:ID -->` marker with `bd list --all --desc-contains` in the app's `repo` before `bd create`. Any bead holding it, open or closed, makes the report `already_filed` with that bead's id. A failed or unreadable lookup files nothing (`tracker_error`) and the next poll tries again. Reports without an id are not looked up.

A create that fails or times out, or a listener stopped while it files, may still have made the issue. The listener notes each create in `seen.json` (`_creating`) before it starts, so when the report's own `bug-id:` marker turns up on a later look it writes the report's inbox line and notification then, once. The rule: an issue somebody else filed wakes nobody, except after our own failed create of the same report. The listener cannot tell who made that issue, so the inbox line carries `"filing": "filed, possibly by someone else"` and the notification says the same; other inbox lines have no `filing` field. The note is dropped when the attempt cannot have made an issue (`gh` or `bd` is missing, the tracker config is wrong, or the report only went to "Seen again"), unless an earlier attempt may have. A timestamp marker or a pasted note never counts as our create.

A CloudKit copy can come without its biggest files (bug-b1lc). The issue then has a "Not uploaded" row for each, and the inbox line and the receipt carry `not_uploaded` (path → an object with `bytes` and, for a partial upload, `kept_end_bytes`). The next pull of the device that has the report tries to copy the full report, comments on the same issue which files came, and appends one inbox line with the same key and ref and `completes: true`; it files nothing and sends no notification. If the report's ordinary inbox line was never written (the create timed out, the append failed, or the CloudKit evidence does not validate), the device pull writes that line instead, with its notification and `filing` if any, and without `not_uploaded`. The `_creating` note keeps the missing files too (`t` and `not_uploaded`; an older note is a plain time), so a late create is completed as well. The report evidence rule above applies to completion too. If the listener gives up on a path, the comment identifies the files that never came and the inbox line includes `not_copied`. A failed comment is retried too, at most 10 tries in all; then the inbox line is written without it (`tracker_error`). The receipt's `comment` counts the tries, saved before each one, and is `done` once the comment is posted or timed out (it may be posted), so an inbox that can't be written does not repeat it: the report stays pending and only the inbox line is tried again (`complete_error`). This works on the Mac that filed the CloudKit copy: another Mac finds the marker and marks the report seen without pulling it.

See [first contact](#automatic-crash-discovery) for what the listener files on the initial snapshot.

Every step is a JSON line in `~/tmp/agent/bugs/listener.log`:

- `poll_start`
- `mac_store` (app, reachable; [local Mac apps](#local-mac-apps)), `mac_store_unreadable` (since, why, and the event ID if one was queued)
- `devices`
- `device` (reachable, locked, ms)
- `copy` (source, ok, ms, locked, stderr on failure; `empty` for a report folder with nothing in it; `missing` and `absent: path|app_not_installed` for expected misses; `error: container_lookup_failed` when the app is installed)
- `apps` (ok: false, rc, stderr when devicectl's app list fails)
- `index`
- `baseline` (marked_seen, unfiled), `baseline_deferred` (the GitHub issue list could not be read; no baseline yet)
- `report`
- `crash`, `crash_baseline`, `crash_unreadable`
- `simulator_crash` (key, file, mac_files), `mac_crashes_unreadable`, `mac_crash_unreadable` ([Mac crashes](#mac-crashes))
- `evidence_pending` (named evidence failed to copy; retries next poll), `evidence_given_up` (`not_copied`). For report evidence, `tries` gives the number of failures per path
- `file` (outcome: `filed`, `seen_again`, `already_filed`, `would_file`, `filed_by_app`, `none` or `error`)
- `picture` (ref, shown; `reason` when it stays on the Mac by rule, rc and stderr when asking GitHub or the upload failed)
- `completed` (key, ref, files: number of paths the CloudKit copy left out)
- `complete_error` (the inbox or `seen.json` could not be written; retries next poll)
- `tracker_error`
- `notify`
- `event_queued`, `event_skipped` (reason), `event_sent` and `event_kept` (event ID, exit code and attempt count). The listener discards the program's output.
- `fault_unreadable` (a crash file whose fault has no name counts as new)
- `poll_end`, with counts
- `listener_busy` (`--once` waited for another poll and gave up), `poll_skipped` (the always-on loop's tick met another poll)

A poll that throws is logged with its traceback as `poll_error`, and the loop goes on. `--once` exits 1 when the poll reports failures or reaches no device; an offline paired device is not a failure while another device is reachable. `status.json` records the start, completion, last successful poll, device reachability and summary; pending delivery reasons are persisted in `seen.json`. Dry runs leave both files unchanged.

```sh
jq -c 'select(.event=="copy" and .ok==false)' ~/tmp/agent/bugs/listener.log   # every failed copy
jq -c 'select(.event=="poll_end")' ~/tmp/agent/bugs/listener.log               # one line per poll
```

### Run it

```sh
listener/bug-listener --once --dry-run   # copy and print what it would file; files nothing; leaves seen-store and inbox unchanged
listener/bug-listener --once             # one real poll
listener/bug-listener                    # forever, every poll_seconds
listener/bug-listener --interval 60      # while someone is actively testing
listener/bug-listener --once --dry-run --backfill   # what first contact would file without the baseline
```

**In a Herdr pane.** Open a pane in the driver's workspace and run `~/gits/bug-kit/listener/bug-listener`. The pane
shows one short line per step. Notifications come from `herdr notification show`.

**Always on.** Install it from the main checkout, once per Mac:

```sh
listener/bug-listener install                                   # add --config <file> or --interval <seconds> as needed
listener/bug-listener uninstall
```

The [background job](README.md#background-jobs) starts now, at each login and again when the listener exits.
Run `install` again to restart it with a different config file or interval. Use `--once`, `--dry-run` and `--backfill`
only when polling. Both `install` and `uninstall` reject these flags.
What it prints goes to `~/tmp/agent/bugs/launchd.out` and `launchd.err`. It looks for `uv`, `gh`, `bd` and `herdr` in
`/opt/homebrew/bin`, `/usr/local/bin` and `~/.local/bin`. It is a login item because `gh` reads its token from the login
keychain.

## Automatic crash discovery

Crash polling runs independently for every reachable app/device pair, even if `bugs.jsonl` is absent, malformed or cannot be copied. It recognizes BugKit's `signal-<epoch>.txt`, `exception-<epoch>.txt`, their `.reported.txt` variants, and MetricKit `<yyyyMMdd-HHmmss>.json` payloads containing crashes or hangs.

Each diagnostic file gets a stable `crash:<sha256>` identity from its app bundle, device ID and canonical filename. The on-device `.reported.txt` rename does not create a second issue. A MetricKit payload containing several diagnostics becomes one issue; it is not automatically merged with an earlier signal report. Crash deduplication uses its ID, never a manual report's timestamp or note.

Manual reports use `keys` in `seen.json`; crashes use `crash_keys`. Each stream establishes its own baseline on its first successful snapshot. For an app with a GitHub tracker, the manual-report baseline holds only reports that already have an issue (the `<!-- bug-id: -->` / `<!-- bug: -->` marker lookup `pull-reports.sh --check` uses); reports with no issue are filed on that first poll, so the listener and `--check` agree (#65). If the issue list cannot be read, no baseline is set (`baseline_deferred`, counted as an error) and the next poll tries again. Other trackers normally baseline the whole snapshot. With `event_command` set, the listener files eligible reports and crashes from [the cutoff](#tell-an-agent-about-each-new-report) onward on first contact. This includes a new repeat of a marker-free GitHub issue, which gets a "Seen again" comment and an event. Pass `--backfill` to file that initial snapshot. With any tracker, a report still owed files from an incomplete CloudKit copy is left out of the baseline and completed on that poll ([what one poll does](#what-one-poll-does)). A confirmed missing crash directory counts as an empty baseline, so the first crash appearing later is filed. An unreachable device or failed copy does not establish a baseline. On upgrade, pass `--backfill` before the first crash snapshot if historical crash files should be filed.

For a new crash, the listener also pulls the configured log directory. Signal and exception timestamps select the latest `session_start.started` at or before the crash and include `session_t_ms`, with `session_match` explicitly marked as inferred. Logs without that metadata and MetricKit payloads have `session_match: unknown`; their available logs remain on the Mac. A failed log copy leaves the crash pending; a confirmed absent log directory allows filing with evidence marked unavailable.

Each filed crash also has a local `<diagnostic-name>.report.json` sidecar containing its ID, evidence paths, inferred session and diagnostic metadata for agents.

### Mac crashes

A MetricKit payload from a Mac app can have no frames for the crashed thread, but macOS writes its own file about the
same crash. For each new payload in a `mac_dir` store, the listener looks in `~/Library/Logs/DiagnosticReports` and its
`Retired` folder for the crash file with the same process number, the app's bundle ID and a time within the payload's, give
or take a minute. A file without a bundle ID also matches, as a process that dies early has none.

- **Found:** it keeps two files beside the payload, named `<payload>.mac-<process number>`: `.ips` is macOS's file and
  `.txt` has the cause and the crashed thread's call stack. The issue names both paths and the event names the `.txt`.
- **The program ran in a simulator:** it files nothing, sends nothing and writes one `simulator_crash` log line. A
  simulator's app is a Mac process, and MetricKit can hand its crash to the Mac app with the same bundle ID. A payload that
  also holds a hang or another crash is filed, with `simulator_crashes` in its context, and the simulator crash's `.txt`
  says that it ran in a simulator.
- **Not found:** the crash is filed as before, and `mac_crash_files` in its context says how many were found. If macOS does
  not let the listener read the folder, the log has `mac_crashes_unreadable`.

Diagnostic contents and logs stay local. Issues contain their paths, diagnostic kind/counts and available build metadata. A failed fresh copy never scans stale local files.

## Usage summary

VISION's shared usage log: which screens and features each app used, as a summary on the Mac. Nothing new runs on the device. With rich diagnostics on, every session log already carries `ui_tap`, `ui_drag`, `ui_long_press` and `ui_control` lines with `screen` and `identifier`, plus the app's own `ui` events (`action`, `from`).

- Every `usage_days` (top-level config, default 7; `0` turns it off), the poll copies each reachable app's whole `log_dir` into `~/tmp/agent/bugs/<app>/<device>/logs/`. It then appends one `kind: "usage"` line per app to `inbox.jsonl` with `sessions`, `minutes`, `days_active`, `per_day`, `devices`, `actions`, and the top ten `screens` and `controls` as `[name, count]` pairs. The first poll only starts the clock (`usage_last` in `status.json`). A device whose log folder could not be read that week (a failed pull, a paired device that was offline, or an unreachable Mac store, listed as `mac`) is listed in the line's `unread_devices`, and its numbers come only from logs pulled earlier; the clock still moves on, so a failed pull is retried the next week, not every poll.
- `"usage": false` on an app skips it, for an app whose logs are too big to pull weekly.
- After each whole-folder pull (weekly usage or a new crash), session logs in `~/tmp/agent/bugs/<app>/<device>/logs/` last changed more than 30 days ago are deleted, as the device does, except a log a report names in the copied `bugs.jsonl` or a crash's `.report.json`. It logs one `logs_pruned` line (`count`, `bytes`, `kept_for_reports`). A report file that cannot be read prunes nothing; `--dry-run` prunes nothing.
- A reachable device whose pull fails is skipped (`usage_pull` with `ok: false`); it is not a poll error.
- `listener/bug-listener usage [--days N] [--json]` prints the same summary from the logs already on the Mac, without contacting a device.
- Counting rules: a session is a log whose `session_start` began in the window, and its length is its last `t`. `ui_touch_begin`, `ui_touch_cancel` and `ui_scene` are not counted as actions.

## Doctor and status for agents

```sh
listener/bug-listener doctor --json
listener/bug-listener status --json
listener/bug-listener --config /path/to/apps.json doctor --json
```

Both commands return one JSON object with `schema_version: 1` and `ok`. Omit `--json` for readable terminal output. `--config` also works after the command name.

`doctor` checks configuration, a writable state directory, readable state files, availability of `devicectl`, device reachability/pairing, GitHub authentication and issue-read access, or the local beads repository. Missing devices and optional Herdr notifications produce warnings. It probes devices and reads trackers, but does not file issues, copy report evidence or send notifications. GitHub read access does not prove issue-create permission. Exit codes: 0 for no errors (warnings may remain), 1 for a failed check.

`status` reads local state without contacting devices or trackers. Its output includes `last_poll_started`, `last_poll_completed`, `last_successful_poll`, `in_progress`, device results, the poll summary, `unsent` (waiting events, counted even when sending is off) and `pending`. Pending items name the app, device, report key, first/last attempt and reason (`evidence`, `crash_logs`, `tracker_lookup`, `tracker`, `inbox` for a filed report whose inbox line is not yet written, or `cloudkit_evidence` for a CloudKit download whose files do not match its manifest). A report clears from pending after successful delivery or a matching existing issue.

A status becomes stale after two polling intervals without a completed poll. The last actual interval is persisted, including `--interval` overrides. Exit codes: 0 for a recent healthy poll with a reachable device, no pending delivery and, while `event_command` is set, no unsent event, 1 for a stale, missing or failed poll, no reachable device, pending delivery or unsent events while sending is enabled, 2 for unreadable or invalid configuration/state. `in_progress` records an unfinished poll, including if a process dies mid-poll; it does not prove a process is still alive.

## CloudKit intake without reachable devices

For end-to-end CloudKit delivery, set `cloudkit_config: "~/.config/bug-kit/cloudkit.json"` in apps.json and build
its provisioned headless Mac reader. See [the per-app and Mac setup](../integration.md#private-cloudkit-delivery).
A poll runs the helper first, bounds it to 180 seconds, consumes complete downloads from the config's `inbox`
and then tries devices. No paired device and failed device discovery cannot prevent cloud intake; a discovery
failure is counted as an error. Failed cloud sync cannot prevent device fallback or consuming earlier complete
downloads, but remains an error in health/status. Configure one always-on listener per state/inbox and run it in the
Mac's login session. A second one on the same state cannot double-file: polls take a lock beside `seen.json`, so a
`--once` run waits for a poll in flight (up to 10 minutes, then `listener_busy` and exit 1), and the always-on loop
skips a tick (`poll_skipped`) while another poll holds it. Dry runs take no lock.

Cloud events: `cloudkit_poll`, `cloudkit_downloaded` (key/bundle), `cloudkit_report_pending` (key = the failed
report UUID, or null when the record name is not a UUID; reason = `download or evidence validation failed`,
`listing failed or record metadata is invalid` or `unknown`), `cloudkit_sync` (ok/rc/ms, plus the reader's validated `downloaded` count, including 0, on success or safe
code/reason/action on failure; a missing or invalid count fails with `invalid_download_count`), `cloudkit_report_error`
and `devices_error`, then the existing `file` and new `inbox` event for each successful handoff. Sync output/error codes are sanitized; account/record contents are not logged. Downloads
have no first-contact baseline: apps upload only reports saved after opt-in, so the configured apps' first
reports are filed immediately. Unknown app bundles
are retained locally until configured. Delivery receipts are shared with device pulls by bundle + UUID; local
inbox history recovers receipts after a lost seen-store write. New inbox lines retain the stable `bundle`
identifier, so changing an app's configured display name does not refile its reports after recovery. Older
lines without `bundle` retain name-based recovery and require the original configured name. A failed inbox append leaves an `inbox` pending
reason and retries without filing another issue. Do not delete receipts, download folders or cloud records as
routine cleanup.

`doctor` runs `--check-signing` on the helper without contacting CloudKit. It cannot prove iCloud login,
network, schema/index or cellular delivery. `status.json.cloudkit` contains the last actual sync result with the same `downloaded` or failure fields;
`--once` returns non-zero on failed sync even if earlier downloaded reports are filed. Dry runs do not launch
the CloudKit helper. For a live check, require a phone report's UUID in both the tracker and Mac inbox within
one poll after a cellular upload; a local report that never reaches the Mac is failure.


### CloudKit query-index failures

After the first Development upload creates `BugKitReport`, a missing Queryable index on `recordName` causes
CloudKit error 12. `cloudkit_sync` logs and health retain the safe error code, `missing_query_index` reason
and fixed operator action. Polling stays unhealthy until the schema is corrected; already downloaded reports
still reach filing and the inbox. Add the index as described in
[CloudKit integration](../integration.md#private-cloudkit-delivery), then let the next poll retry. No reader
deployment is needed just to add an index.

Run the signed reader manually with its usual arguments plus `--diagnostics` to see the full server error
on stderr. This flag is for local investigation, and can expose private server/account identifiers. The
listener does not request it or copy arbitrary helper messages/hints into logs. See
[CloudKit integration](../integration.md#private-cloudkit-delivery) for signing and acceptance steps.
