# VoiceKit: one speech engine API every app and keyboard can use

Igor, 2026-12-02, on Larry's shared-code page (S1, thread igor2-88g.1989): *"Do them all."* Speech-to-text exists
three times today: Voice KB's host engine, Voice KB's keyboard (since it records inside the keyboard, Voice KB
PR #88), and BugKit's dictation for the report dialog. Each speaks Deepgram's streaming API its own way, and only
one of them can run inside a keyboard, because a keyboard extension cannot link BugKit (bug-kit#26). VoiceKit is
the one copy. For the later Scribe engine and opt-in dictation adapter, see [the Scribe design](2026-12-22-voicekit-scribe-design.md).

## Goals

- One way to turn 16 kHz mono speech into words, the same in an app, a keyboard and the report dialog.
- It runs inside an app extension: nothing in it needs the containing app, and nothing in it shows UI.
- Deepgram's three ways of making words final that Voice KB measured (research.md, the Mac race on Igor's voice
  clone) are all available: wait for the service's final (exact, slowest), commit each word once the next has
  started ("live", about 1.1 s at p90 with no extra errors), and force a final every second ("fast", about 0.9 s,
  a few more errors).
- Apple's on-device recognizer uses the same calls, for when there is no network or no key.
- A dropped connection, a service error and a stop are each reported once, plainly, and never carry the words
  spoken, the service's reply body or the key.

## Non-goals

- Choosing or switching the microphone, and following route changes. That is step 2 (S5), in its own spec
  (2026-12-03-voicekit-microphones-design.md); apps keep feeding audio as they do today.
- Storing keys. An app or keyboard hands VoiceKit a key or a short-lived token for each session; VoiceKit never
  keeps it, writes it or logs it.
- Any screen. The report dialog, Voice KB's host and its keyboard keep their own.
- Moving the apps over. Voice KB and BugKit's dictation adopt VoiceKit in their own changes after this lands.

## What a user of an app sees

Nothing new by itself. Once an app adopts it:
- words appear as they are spoken, and the ones already shown as final never change;
- stopping keeps every word said before the stop, and waits at most a few seconds for the last of them;
- losing the network mid-sentence ends the dictation with one message, and the words already final stay;
- a keyboard can transcribe without opening its app, when the person has allowed Full Access and the microphone.

## Acceptance criteria

- The same calls start, feed, finish and cancel a Deepgram session and an Apple Speech session.
- In "live" mode a word revised or re-timed by the service after it was committed is not written twice, and a
  committed word is never taken back.
- In "fast" mode the service is asked to finalize about once a second while audio flows, and not after stop.
- Stop asks the service to close the stream and ends when the service says everything is in, or after a short
  cap, reporting which.
- A service error, an unreadable reply and a dropped socket each end the session with an error that names no
  words, no reply body and no key.
- A key the service refuses, and a device with no network, each end the session with an error of their own, apart
  from a lost connection (Igor, 2026-12-02, Cockpit ask igor2-88g.2017). See [safe socket diagnostics](../../integration.md#voicekit-speech-to-words-in-an-app-or-a-keyboard).
- For transport failures, those two errors are only for a session that never connected. Once it has connected, every lost connection is
  reported as a lost connection, whatever the cause (Larry, 2026-12-02, igor2-88g.2014).
- The session's log lines carry only [safe diagnostic fields](../../integration.md#voicekit-speech-to-words-in-an-app-or-a-keyboard).
- The library builds for an iOS app extension, with the app-extension restriction on, and for macOS host tests.
