# Voice

Part of the [BugKit stories](README.md). Igor, 2026-12-02, on Larry's shared-code page (S1, thread
igor2-88g.1989): *"Do them all."* VoiceKit is the package's second library: speech to words, the same in an app
and a keyboard extension. BugKit's own dictation moves to it later, in its own change. It has no UI and links nothing from BugKit, so a keyboard can use
it (bug-kit#26). Design: [../superpowers/specs/2026-12-02-voicekit-design.md](../superpowers/specs/2026-12-02-voicekit-design.md).

---

### User Story 050:

- **Summary:** Stream speech to words through one engine API, in an app or a keyboard
- **From:** Voice KB's `DeepgramEngine` (host) and `KeyboardDeepgram` (keyboard, its story 035), and BugKit's
  `DeepgramDictationProvider` (story 004)
- **Status:** VoiceKit's `SpeechEngine`, `DeepgramSpeechEngine` and `AppleSpeechEngine`, in 8441b53 and 815a1e0.
  - Verified on the host by `DeepgramSpeechEngineTests` against a fake socket replaying Deepgram frames: the
    socket factory receives the key separately from the Listen URL. The tests also cover interim and final
    results with word timing, CloseStream followed by Metadata, and the deadline for the stop request and drain.
  - Typecheck: VoiceKit compiles for iOS with the app-extension restriction on, and an extension consumer
    (`Tests/Adoption/VoiceKitExtensionAdoption.swift`) typechecks against it in CI.
  - Not yet run: a real Deepgram session from an app or keyboard (the first adopter, Voice KB, verifies it on the
    phone); `AppleSpeechEngine` is verified by typecheck only.

#### Use Case:
- **As someone** who dictates into several of my own apps and my own keyboard
- **I want to** have words appear the same way everywhere
- **so that** a fix to dictation in one place fixes it in all of them, and the keyboard can transcribe on its own

#### Acceptance Criteria:

```gherkin
Scenario: The same calls drive any engine
  Given an app or keyboard that holds a Deepgram key or uses Apple's recognizer
  When it starts a session, feeds it 16 kHz mono speech and stops it
  Then words arrive as segments, each interim or final, with the words' times when the service gives them

Scenario: A keyboard can use it
  Given a keyboard extension that cannot link BugKit
  When it imports VoiceKit
  Then it builds, and nothing in VoiceKit needs the containing app or shows UI
```

---

### User Story 051:

- **Summary:** Choose how fast words become final: the service's final, live, or forced every second
- **From:** Voice KB's three Deepgram modes (research.md, the Mac race on Igor's voice clone; its issue #14)
- **Status:** `DeepgramSpeechEngine.Finalization` (`.service`, `.live`, `.forced(every:)`), in 8441b53 and 815a1e0.
  - Verified on the host by `LiveCommitterTests` (holdback of one word; a committed word re-timed by the service
    is not written again; nothing committed is taken back; everything commits at the final) and by
    `DeepgramSpeechEngineTests` (forced mode interleaves Finalize with PCM and stops at CloseStream).
  - Not yet run: the latency numbers on Igor's phone (Voice KB's phase 0).

#### Use Case:
- **As someone** who watches words land while I talk
- **I want to** pick between exact-but-slower and fast-with-a-few-more-mistakes
- **so that** typing as I talk feels immediate where speed matters, and exact where it doesn't

#### Acceptance Criteria:

```gherkin
Scenario: Live mode holds back the last word
  Given a session in live mode
  When the service revises its current guess
  Then every word but the newest is committed as final at once, and the newest waits for the next guess

Scenario: A re-timed word is not written twice
  Given "a" committed from 6.12 s to 6.28 s
  When the service re-times it to 6.20 s to 6.36 s in a later guess
  Then "a" is not committed again

Scenario: Forced mode finalizes every second
  Given a session in forced mode with a one-second interval
  When audio flows for a few seconds
  Then the service is asked to finalize about once a second, and not after stop
```

---

### User Story 052:

- **Summary:** Stop keeps every word, and failures never leak words, replies or keys
- **From:** BugKit story 004 (dictation), Voice KB issues #11 (stop drain) and #12 (lost connection)
- **Status:** in 8441b53 and 815a1e0.
  - Verified on the host by `DeepgramSpeechEngineTests`:
    - stop waits for Metadata, or ends after its cap and says so;
    - a service `Error` message, an unreadable reply and a dropped socket each end the session once with
      `SpeechEngineError`, whose description names no words, no reply body and no key;
    - every log line carries only counts, durations and modes.
    - a refused key and no network have errors of their own (bead bug-uhm, Igor's answer on igor2-88g.2017), in the
      "refused key and no network" commit: `SpeechSocketFailureTests` refuse a real URLSession WebSocket with HTTP 401
      and 403 from a local server. Once connected, every later drop is a lost connection, whatever the cause (Larry,
      2026-12-02, igor2-88g.2014; Igor decided only that the two errors are separate): the same tests drop a real
      WebSocket that a local server accepted, before and after a message. Not yet run: Deepgram itself refusing a key, and a phone with no network.

#### Use Case:
- **As someone** who stops talking and expects my last sentence to land
- **I want to** have stop wait for the last words, briefly, and a failure to say so once
- **so that** I don't lose words, and nothing I said or my key ends up in a log or a report

#### Acceptance Criteria:

```gherkin
Scenario: Stop waits for the last words
  Given a session with words still in flight
  When I stop
  Then the service is asked to close, the last finals arrive, and the session ends when the service says it is done

Scenario: A service that never answers
  Given a session whose service never confirms the end
  When I stop
  Then the session ends after a few seconds and reports that it timed out

Scenario: Failures carry nothing private
  Given a service error, an unreadable reply or a dropped connection
  When the session ends
  Then its error and its log lines name no words, no reply body and no key

Scenario: A refused key and no network are told apart
  Given the service refuses the key, or the device has no network, before the session has connected
  When the session ends
  Then a refused key and no network each have an error of their own, apart from a connection that was lost
  And the error and the log lines name only which one it was: no key, address, reply body or words

Scenario: A connection that was made and then lost is a lost connection
  Given a session that has connected
  When the connection is lost, whatever the cause, even the device losing its network
  Then the session ends with the lost-connection error, not the refused-key or no-network one
```
