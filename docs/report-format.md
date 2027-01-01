# Report format

[Back to BugKit](../README.md).

`bugs.jsonl` under the storage root has one line per report, newest last. Keys are sorted, and paths are relative
to that root. The default root is app-container `Documents` on iOS/watchOS and app-specific Application Support on
macOS; see [macOS storage](integration.md#macos-storage-and-command-line-tools).

Every process that writes `bugs.jsonl` (an app and its extensions share one root) holds an exclusive `flock(2)` on
`bugs.jsonl.lock` beside it while it appends a line, rewrites the file or moves it aside (an app taking its extension's
reports), so neither a rewrite nor a take loses another process's line (bug-3zg, bug-e83). The lock file is empty and never replaced; the index may be replaced whole by a rewrite. Readers take
no lock: an append is one `O_APPEND` write and a rewrite is an atomic rename.

```json
{"app":"Exercise Analyzer","build":"1.0 (42)","bundle":"com.example.app","commit":"ab4f1a5",
 "context":{"exercise":"kettlebell-swing","playhead":12.5},"device":"iPhone18,1 iOS 27.0",
 "files":["bugs/20261010-143000/clip.mov"],"folder":"bugs/20261010-143000",
 "id":"6F1C…","log":"logs/swing-20261010-150000.jsonl","note":"counted 1 rep, there were 13",
 "reported_at":"2026-10-10T14:30:00.250Z","screen":"playback","screenshot":"bugs/20261010-143000/screen.png",
 "session_t_ms":84442}
```

(The example is wrapped here. On disk each report is one line.)

| Field | Meaning |
|---|---|
| `source`, `reason` | Optional automatic-report fields: `source: "auto"` and a stable app-defined reason. Omitted from manual reports. Automatic reports [have a screenshot too](integration.md#automatic-reports), with the exceptions named there. For an error shown on screen (`BugProblemView`), `reason` is the problem's context and `context` holds `message`, `where`, `build` and its extra fields. A report an app took from its extension (`adopt(from:)`) has the app's `app` and `bundle` and the extension's bundle in `context.extension`. |
| `id` | UUID; the key for the seen-store, the issue marker and the inbox |
| `reported_at` | ISO 8601 UTC with milliseconds |
| `app`, `bundle`, `build`, `commit` | which build; `commit` is from `BugKitCommit`, else "unknown" |
| `device` | hardware model and OS, never the device's user-given name |
| `screen`, `note` | where it happened, and what the user typed |
| `log`, `session_t_ms` | the session log's path and the moment in it |
| `screenshot`, `folder`, `files` | the screenshot, the report's folder `bugs/<yyyyMMdd-HHmmss>[-n]`, and the app's extra files |
| `context` | whatever the app attaches, as JSON values. When a screen [keeps itself out](integration.md#keep-one-screen-out), BugKit sets `screenshot` in it to `"no screenshot: this screen keeps itself out"`; an automatic report made while the app was not in front has `"no screenshot: the app was not in front"` |

Automatic listener crash records use a stable `crash:<sha256>` ID, `kind: crash`, and a local diagnostic-file path; they do not modify the device’s `bugs.jsonl`. See [listener operations](ops/listener.md#automatic-crash-discovery).

## Listener evidence and delivery state

A MetricKit record's `build` lists distinct `appVersion (appBuildVersion)` pairs from crash and hang diagnostics
in order, separated by commas. The field is omitted when no diagnostic supplies both values. For a crash from a Mac app,
`files` also lists [macOS's crash file and its call stack](ops/listener.md#mac-crashes) when found, and `context` has
`mac_crash_files` (how many of the crashes have one) and, if any, `simulator_crashes`.

An ordinary or completion line in the Mac's `inbox.jsonl` includes `not_copied` when the listener gives up on
report evidence. This array lists the report folder and/or session log paths that failed on the final attempt,
relative to the storage root. A missing folder covers its screenshot and extra files. The device's `bugs.jsonl`
stays intact. For a CloudKit copy, `not_uploaded` carries the upload omissions from `context.not_uploaded`.

In `seen.json`, a pending report's `tries` maps each evidence path to its failed copy count. Once the listener
gives up on copying, the pending entry keeps the missing paths in `not_copied` for every retry through delivery. While a Mac store
can't be read, its entry has `unreadable`: `since` is the first poll that failed and `told` is true once that was
[said](ops/listener.md#local-mac-apps). The optional `_events` object holds the agent delivery state.

- `since` is the active cutoff timestamp. A poll with sending disabled removes it.
- `queue` maps each event ID to its plain-text `text`, the `queued` timestamp, the number of send attempts
  (`tries`) and the list of automatic `faults` reserved by that event.
- `faults` maps app-scoped fault names to the time the event was queued, then to the time the program accepted it.
- `crashes` maps the bundle, device ID and reported crash time to the timestamp when the listener first recorded that crash.

See [listener operations](ops/listener.md#tell-an-agent-about-each-new-report) for delivery and retry rules.

## UI diagnostics

UI diagnostics, on by default (`richDiagnostics = false` turns them off), add `interactions.jsonl` and `accessibility.json` to the report folder and `files` array. When a screen keeps itself out, `accessibility.json` has an empty `nodes` array and `kept_out: "this screen keeps itself out"`, in automatic reports too.

`accessibility.json` has `schema_version` 2. A node can have `text` (what a text field or text view holds) and `value`
(its accessibility value), each cut at 4,096 characters. Labels and hints are limited to 512 characters each.
A redacted field keeps its node metadata and `redacted: true` but omits its text, label, hint, value and descendants.
Other elements [named for a secret](integration.md#interaction-and-accessibility-diagnostics) have `[left out]` in
place of their value. The same marker replaces recognised keys and pairing codes in text, values, labels and hints.
The top-level `left_out` describes the omissions.

For each of these strings BugKit reads up to 1,024 characters past the limit before redaction. If the string continues
beyond that point, BugKit discards a possible partial key or sign-in token at the boundary from its start, including
any trailing run of ASCII letters, digits, `+` and `/`. The saved string can be shorter than its limit without a
truncation marker.

Version 1 had neither `text` nor `value` and said `values_redacted: true`.

Each `ui_scene` event in `interactions.jsonl` records whether the app is in front. Its Boolean `active` is true while any window is active. A window going to the background can therefore produce another `active: true` event when a second window stays active.

## Mac update records

With a logger, `BugKitMacUpdater` emits session log events with `type: "mac_update"`. The `action` determines the fields.

| `action` | Fields |
| --- | --- |
| `in_place` | `build` (label or `unreadable`), `sha`, `is` (`same`, `newer`, `older`, `other` or empty), `untested` (Boolean) |
| `hold` | `why` (reason or empty when the hold clears), `place` |
| `restart` | `into` (build label), `place`, `from` (`banner`, `menu`, `build` for the Build window, or `idle`), `tries` (attempt number) |
| `cover` | `on` (Boolean), plus `input_off` (Boolean) and `windows` (count) when on |
| `quit_waits` | `why` (`opening`, `open` or a busy reason) |
| `quit` | `into` (build label) |
| `refused` | `why` (message), `from` |
| `close` | `build` (label of the dismissed banner) |
| `open_build` | `entry` (the words of the Build entry) |

## Running state

`Library/Application Support/BugKit/running.json`, in the app's own folder on an iPhone or iPad (story 109). Rewritten
whole whenever one of these changes, and removed when it can't be written:

```json
{"pid": 4331, "build": "1364", "onScreen": false, "busy": ["call"]}
```

| Field | Meaning |
|---|---|
| `pid`, `build` | The process that wrote it and its `CFBundleVersion`. For any other process or build the file says nothing |
| `onScreen` | False only once the whole app is in the background |
| `busy` | `call`, `recording`, `timer`, `unsent`, `unsaved`: what is marked now |

`scripts/bugkit-device-update.py` reads it. It is no report and is never uploaded.

## Dictation interruption records

On iOS, each audio-session interruption notification delivered to an active dictation capture produces one
JSONL session log event with `type: "dictation_interruption"`. Idle captures emit no event. The record reflects the
notification and capture state at delivery.

| Field | Meaning |
|---|---|
| `interruption_type` | `"began"`, `"ended"`, or `null` when the phase is missing or unrecognized |
| `reason` | Raw iOS interruption reason as an integer, or `null` when unavailable |
| `options` | Raw iOS interruption option bits as an integer, or `null` when unavailable |
| `was_suspended` | Legacy suspension flag as a boolean, or `null` when unavailable |
| `capturing` | Always `true` for this event |
| `ms_since_start` | Milliseconds since dictation capture started, rounded down |
| `action` | `"ignore"` (ended or no phase: dictation keeps running), `"mic_taken"` (began, reason 0, not suspended: another app took the mic, no report filed) or `"fail"` (any other began: dictation stops with an error, which files a report) |

A `mic_taken` stop also logs `dictation_mic_taken` with the same fields and `where: "interruption"`, then
`dictation_stop` with `why: "mic_taken"`. A clean stop logs no `dictation_error`. If draining the final words fails, it logs `dictation_error`
and `dictation_stop` has `why: "error"` or `"timeout"`; still no report is filed. A resume that cannot start also
logs `dictation_error` and files nothing.

## How long dictation's audio calls took

With a Bluetooth output, starting can block for over a second (#137). These fields, in whole milliseconds, say how long
each call took. A call that did not run has no field; a dictation that ended before it tried to open the microphone has
none but a null `ms_first_audio`. When a saved microphone is gone and the start is tried again on Automatic, the fields
are the second try's. A start that fails while opening logs no `dictation_start`; its `dictation_stop` has only the
closing calls that ran, and a null `ms_first_audio`.

| Event | Field | What it times |
|---|---|---|
| `dictation_start` | `ms_category` | Reading the app's audio session and setting dictation's category |
| `dictation_start` | `ms_activate` | Activating the audio session |
| `dictation_start` | `ms_input` | Finding and setting the picked microphone |
| `dictation_start` | `ms_format` | Making the engine and reading its input format |
| `dictation_start` | `ms_engine` | Installing the tap and starting the engine |
| `dictation_stop` | `ms_first_audio` | From the running engine to the first audio: a number, null or left out, as below |
| `dictation_stop` | `ms_engine_stop` | Stopping the engine and removing the tap |
| `dictation_stop` | `ms_restore` | Putting the app's audio session back |
| `dictation_stop` | `ms_stop_wait` | How long `stop(why:)` held the main thread for the audio work; missing for an end that waits for nothing (`finish(why:)`, a failure) |

These calls run off the main thread (bead bug-11qz). A `stop(why:)` that waited its 3 seconds in vain logs
`stop_wait_gave_up: true` and no other times; if the session would have been put back after that,
`dictation_restore_skipped` says `why: "abandoned"`. An `abandon(why:)`, which never waits, logs `abandoned: true` and
no times.

`ms_first_audio` has three cases in every `dictation_stop`:

- `null`: no audio came, also when the microphone never opened.
- a number: when the first audio came.
- left out: audio came, but the time couldn't be read without waiting (a `stop(why:)` that gave up, an
  `abandon(why:)`). It is never null when audio was heard.

`dictation_start` is logged when the microphone is open, before its first audio. `dictation_no_sound_yet` says that none
came in the first 5 seconds, `opened` telling whether the microphone had opened. After 15 seconds the start has failed:
`dictation_error` with `where: "start"`, `stage` `"capture"` (still opening) or `"first_audio"` (open, but silent) and
`waited_ms`, then `dictation_stop` with `why: "no_audio"`.

## Optional CloudKit envelope

The private `BugKitReport` record ID is the report UUID. Fields: `bundle` (String), `reportedAt` (Date), and
`payload` (CKAsset). Asset JSON has `version: 1`, the existing Codable `report`, and `files`, a mapping of
storage-root-relative paths to base64 file data. Declared files, screenshot and log must match the envelope's
paths; absolute/traversing/symlink-escaping paths are rejected. Limits are 100 files, 20 MB raw evidence and
30 MB encoded asset. Local reports and evidence remain unchanged. A report over the limits is uploaded without its
biggest files (bug-b1lc): `files`, `screenshot` and `log` then name only what came, and `context.not_uploaded` maps
each path left out to its `bytes`; a session log cut to its end also has `kept_end_bytes`. Mac imports publish `<UUID>/report.json`,
`<UUID>/files.json` (path → byte length) and `<UUID>/Documents/<path>` atomically; incomplete or mismatched
imports stay pending. Container/account bindings and upload receipts are local state, never report fields.
