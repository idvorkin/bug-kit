# BugKit user stories

These stories are BugKit's spec. Each one merges the stories that Exercise Analyzer (EA), Context Grabber's native app (CG) and Magic Monitor (MM) wrote for reporting problems, logs and What's new. "From" names the app story or issue it came from.

Each story uses the apps' format:
- **Summary**: one line.
- **From**: the source story or issue.
- **Status**: what in BugKit implements the story, and which test verifies it, by rung.
- **Issues** (when there are any): the issues filed against the story, e.g. `#6, #7`. A bug gets its entry before
  the fix. What's new maps an issue or a bead to its story through this line.
- **Use Case**: who wants it, what they want, and why.
- **Acceptance Criteria**: Given / When / Then scenarios.

There is no story without a test or a named rung. Where the only check is a device, the Status line says so.

The Status line is a running log, not a checkbox (CG `docs/stories/README.md`):
- Each change adds a bullet with what changed, its commit or PR, and the rung it was verified on.
- What's new reads the commits and beads it names. The first commit named is taken as the one that built the story, so
  keep that one first ([how it is used](../integration.md)).
- It names what is not checked yet, such as "a device check, still to do" or "verified by build only: the first real crash will verify it".
- A later session then reads what is left to verify, without checking everything again.

The rungs are described in [../ops/test-ladder.md](../ops/test-ladder.md):
- **host** means `swift test` or the listener's pytest;
- **typecheck** means the iOS UI compiled against the iOS SDK;
- **device** is an app on a real phone or iPad.

| File | Stories |
|---|---|
| [01-reporting.md](01-reporting.md) | 001–009: the shake, the dialog, "Log it and another", dictation, the keyboard |
| [02-evidence.md](02-evidence.md) | 010–019: the report on disk, session logs, retention, extra files, crashes, UI diagnostics, automatic reports and errors that file themselves |
| [03-off-the-device.md](03-off-the-device.md) | 020–029, 048–049: pulling, filing once, the listener, waking an agent for each report, shared pull and monitor scripts, pictures only in private issues, signing on a locked Mac with a key, every signing build using the key, the shared release scripts |
| [04-whats-new.md](04-whats-new.md) | 030–039, 100–110: What's new, built from git and the stories, one row per change, the check that a change is in it, "Fixed in this build", Updates against the Cockpit's builds, the automatic check that offers a newer one, an app that says when it is busy, iOS's install question once per build, an app's caution before an install, Mac apps that update themselves and the helper that fetches their builds, a Mac that installs tested builds on the iPhone and iPad, publishing each app's main for it, and the full test round each build passes before it is offered |
| [05-pairing.md](05-pairing.md) | 040–046: pairing a device from Larry's link; pairing each app with the Cockpit by approving a card, one shared device identity, re-asking when a key lapses; one Keychain item type for every app |
| [06-voice.md](06-voice.md) | 050–052, 054–056: VoiceKit, speech to words for apps and keyboard extensions; live, service and forced finals; stop and failures that keep words and leak nothing; picking a microphone and keeping it |
| [07-keys.md](07-keys.md) | 053: one table of keys drives the "?" sheet and the iPad's keyboard commands |
| [08-cockpit.md](08-cockpit.md) | 060–065: one client for sending to the Cockpit: its address, its key, an outbox that loses nothing and repeats a send under the same key, a file sent from disk |
| [09-tracing.md](09-tracing.md) | 070–076: tracing that never slows the app or carries what the person wrote; slow screen and camera frames; collector defaults |
| [10-camera.md](10-camera.md) | 080–081: one camera feed for the Mac apps, set the way each needs; a clip in place of the camera |
| [11-private-browsing.md](11-private-browsing.md) | 090: one answer to "is this browser window private?" for the Mac apps |

The Engine was called the Cockpit until January 2027. What people read on screen says Engine; addresses, code, log lines
and most of these docs still say Cockpit.

The persona is the same in all three apps: one person who uses the app every day on a phone, an iPad or a Mac, and the agents that fix what that person reports.
