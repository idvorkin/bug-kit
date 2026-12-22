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

---

### User Story 054:

- **Summary:** Pick a microphone once and have it remembered
- **From:** S5 of the shared-code list; #139, #163 and Voice KB #33. Design: [the microphones spec](../superpowers/specs/2026-12-03-voicekit-microphones-design.md)
- **Status:** VoiceKit's `MicrophonePicker`, in this story's commit. Verified on the host by `MicrophonePickerTests`
  with a fake session. Compiled for an app extension in CI. Not yet run on a phone: no app uses it yet.

#### Use Case:
- **As someone** who records with a phone mic, AirPods and a USB receiver
- **I want to** pick a mic from the ones on offer, or Automatic
- **so that** I choose once

#### Acceptance Criteria:

```gherkin
Scenario: A pick is remembered
  Given two microphones on offer
  When I pick one and the app starts again
  Then that one is still picked, until I pick Automatic
```

---

### User Story 055:

- **Summary:** A missing microphone never stops a recording
- **From:** S5 of the shared-code list; #139, #163 and Voice KB #33. Design: [the microphones spec](../superpowers/specs/2026-12-03-voicekit-microphones-design.md)
- **Status:** VoiceKit's `MicrophonePicker`, in this story's commit. Verified on the host by `MicrophonePickerTests`
  with a fake session. Compiled for an app extension in CI. Not yet run on a phone: no app uses it yet.

#### Use Case:
- **As someone** who records with a phone mic, AirPods and a USB receiver
- **I want to** record even when my picked mic is gone
- **so that** a forgotten receiver does not cost me the note

#### Acceptance Criteria:

```gherkin
Scenario: The saved mic is gone at the start
  Given a saved pick that is not on offer
  When recording starts
  Then it goes ahead on Automatic and the pick is forgotten

Scenario: The list can't be read
  Given a list of microphones that is missing or empty
  When recording starts
  Then the pick is kept
  And recording starts at once, on whatever mic the system is using
  And my mic is asked for when the list can be read: checked for about 3 seconds, then on a later route change
    (Larry's engineering decision, 2026-12-03)

Scenario: Unplugged and plugged back in while recording
  Given I am recording with my picked mic
  When it is unplugged, and later plugged in again
  Then recording asks for Automatic, and then for my mic again
```

---

### User Story 056:

- **Summary:** The picked microphone stays picked when the route moves
- **From:** S5 of the shared-code list; #139, #163 and Voice KB #33. Design: [the microphones spec](../superpowers/specs/2026-12-03-voicekit-microphones-design.md)
- **Status:** VoiceKit's `MicrophonePicker`, in this story's commit. Verified on the host by `MicrophonePickerTests`
  with a fake session. Compiled for an app extension in CI. Not yet run on a phone: no app uses it yet.

#### Use Case:
- **As someone** who records with a phone mic, AirPods and a USB receiver
- **I want to** keep my mic when something else moves the sound
- **so that** the wrong mic does not take over halfway through

#### Acceptance Criteria:

```gherkin
Scenario: The route is put back
  Given I am recording with my picked mic
  When the route moves to another mic while mine is still on offer
  Then my mic is asked for again, within the limit of two requests

Scenario: It does not loop
  Given a route that will not stay on my pick, or on Automatic
  When route changes keep coming, even if the route follows for a moment each time
  Then requests stop at a strict two, reset only by a change in the mics on offer, a new pick or a new recording
    (Larry's engineering decision, 2026-12-03)
  And giving up is logged once, with the kind of mic only

Scenario: The list can't be read for a moment
  Given I am recording, and my picked mic is not the one in use
  When the list of microphones is missing or empty
  Then nothing is asked and no try is used, and recording uses whatever mic the system is using
  And my mic is asked for as soon as the list can be read, within about 3 seconds
  But if it still can't be read, one line is logged and a later route change asks, within the limit of two
    (Larry's engineering decision, 2026-12-03)

Scenario: A refused return to Automatic is not hidden
  Given I am recording with my picked mic
  When I pick Automatic and the system refuses
  Then the refusal is reported and logged

Scenario: A call keeps its echo cancellation
  Given an app in a call
  When it uses the picker
  Then the picker changes only which input is asked for
```

---

### User Story 057:

- **Summary:** Turn speech into words with ElevenLabs' Scribe v3 Live
- **From:** bead bug-8zu9. Design: [the Scribe spec](../superpowers/specs/2026-12-22-voicekit-scribe-design.md)
- **Status:** VoiceKit's `ScribeSpeechEngine`, in this story's commit. Verified on the host by `ScribeSpeechEngineTests`
  against a fake socket replaying the documented messages. Not yet run: the real service, which alone can show how a
  stop is timed.

#### Use Case:
- **As someone** who dictates and is not always heard right by one service
- **I want to** have another service behind the same button
- **so that** I can use the one that hears me best

#### Acceptance Criteria:

```gherkin
Scenario: Words grow, then settle
  Given a Scribe session that is ready
  When I speak, and the service revises and then settles what it heard, by itself or when asked
  Then each guess replaces the last one, and settled words stay as they are when the next stretch begins

Scenario: Stop waits for the last words
  Given a session with sound the service has not settled
  When I stop
  Then any sound since the last commit is committed
  And the session ends once the send and every outstanding reply complete, even when a transcript is empty

Scenario: The last words never settle
  Given a stop the service never answers
  When a few seconds have passed
  Then the session ends with a finish failure, the copyable state says it took too long, and the words already shown stay

Scenario: A stop near a recording commit
  Given the engine commits every 25 seconds of submitted sound to precede the service's own automatic commits
  When I stop before, during or after a recording commit reply
  Then the session waits for all requested commit replies, even when the final answer is delayed
  And it sends no additional commit if there is no new sound since the last request
  And a stalled stop send or outstanding reply at the deadline causes a timeout

Scenario: A throttled stop commit
  Given the service refuses the stop commit with commit_throttled
  When the engine waits a second within the finish cap
  Then it retries the commit once with no repeated audio
  And another refusal is a service error

Scenario: A slow start
  Given a token or a connection that takes a while
  When I tap to dictate
  Then it is starting, not listening, until the service is ready
  And if the service never gets ready or the start is cancelled, it waits a bounded time for the connection to close
```

---

### User Story 058:

- **Summary:** A session's token never leaves the connection it opened
- **From:** bead bug-8zu9. Design: [the Scribe spec](../superpowers/specs/2026-12-22-voicekit-scribe-design.md)
- **Status:** in story 057's commit. Verified on the host by `SpeechEngineDictationTests`, with a real URLSession WebSocket
  refused and dropped by a local server, through to the dictation's log and copyable state. Not yet read in a phone's log.

#### Use Case:
- **As someone** who copies an error or files a report
- **I want to** have it say what failed and nothing that opens my account
- **so that** I can share it

#### Acceptance Criteria:

```gherkin
Scenario: A refused or dropped connection
  Given a token in the connection's address
  When the connection is refused or dropped
  Then the error, the log and the copyable state name the kind of failure, and the log its status or close code
  And none of them holds the token, the address or the server's words

Scenario: A key is not a token
  Given an app that hands Scribe a vendor key by mistake
  When a session starts
  Then it fails before any connection is made

Scenario: The service refuses authentication
  Given Scribe sends auth_error
  When the session has not yet become ready
  Then the error is credentialRejected
  And after readiness an auth_error is a serviceError with the same documented reply type in the log

Scenario: Commit accounting
  Given a stop ends a Scribe session
  When I read its finish log
  Then it includes the counts of commits sent and replies received
  And an unasked commit has a fixed log event with no spoken words

Scenario: The app has no token to give
  Given an app that could not get a token and says why
  When I start dictating
  Then the app's own reason is what the copyable state carries
```

---

### User Story 059:

- **Summary:** Any VoiceKit engine can be BugKit's dictation
- **From:** bead bug-8zu9. Design: [the Scribe spec](../superpowers/specs/2026-12-22-voicekit-scribe-design.md)
- **Status:** the `BugKitVoice` product, in story 057's commit. Verified on the host by `SpeechEngineDictationTests`
  with a fake engine and the real `NoteDictation`. Not yet run in an app.

#### Use Case:
- **As someone** who builds an app with BugKit's dictation button
- **I want to** give it a VoiceKit engine
- **so that** a new service needs no second copy of its protocol

#### Acceptance Criteria:

```gherkin
Scenario: Spoken words join the note
  Given an app that gives BugKit's dictation a VoiceKit engine
  When I speak and stop
  Then the note shows the whole of what was heard after what was typed, each guess replacing the last
  And dictation waits for the engine to finish all requested commits before saving

Scenario: A finish failure
  Given the engine fails to finish
  When dictation ends
  Then the note stays and the copyable state includes the error's description, domain and code

Scenario: Apps that don't use it
  Given an app that links only BugKit or only VoiceKit
  When it updates
  Then it builds unchanged and links nothing more
```
