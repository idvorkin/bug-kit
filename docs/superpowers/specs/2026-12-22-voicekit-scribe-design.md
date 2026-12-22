# VoiceKit: ElevenLabs Scribe v3 Live as another speech engine

An app that lets a person choose who turns their speech into words wants a third choice beside Apple and Deepgram:
ElevenLabs' Scribe v3 Live. It joins [VoiceKit](2026-12-02-voicekit-design.md) behind the same calls. API facts below are
from ElevenLabs' public documentation, read 2026-12-22; no live call has been made from this repository.

## Goals

- The same start, feed, stop and cancel as Deepgram, with words appearing as they are spoken.
- No vendor key in the app. The app gives a single-use token for each session, made by its own server.
- An app whose microphone button is BugKit's dictation can use any VoiceKit engine, Scribe included.
- The first try against the real service can be judged from the app's own log.

## Non-goals

- Fetching or making tokens: the app's own.
- Word times, speaker names, entity detection, transcript editing, and term lists (a paid extra).
- Reconnecting. A dropped session ends; a token works once, so it is never used again.
- Moving the report dialog's default away from Apple.

## What a user of an app sees

- Words appear while they speak and can be revised until the service settles them; settled words never change.
- The microphone opens only once the service has said it is ready. While the token or the connection is slow the
  dictation is starting, not listening, so nobody talks into a session that is not there yet.
- Stop waits for the last words, for a few seconds at most. If they never come, the words already shown stay and one
  failure line appears. The copyable state says that the service did not finish in time.
- A failure is one plain line. The words already shown stay.

## Privacy

- The service takes a session's token in the connection's address. So nothing that leaves the engine holds that
  address or any part of it: not an error, a log line, or what a problem report copies. Redirects are refused, so the
  address is never sent to another host.
- An ElevenLabs API key is refused outright, before anything is sent: it must never be in an address.
- Every session asks for zero retention. ElevenLabs grants that to enterprise accounts only; for others its
  documentation says the session goes on and is still logged, after a warning. The engine's log says when that
  happened. The documentation read gives no per-request way out of training, so an app must not claim one.

## Stop

The engine settles words by asking (the service's *manual* commit), because that is the only stop the documentation
describes. It commits every 25 seconds of submitted sound, within the documented recommendation of 20–30 seconds,
ahead of the service's own documented automatic commit at about 36 seconds. Each committed stretch has its own
identity, independent of when audio was submitted. An unasked commit is kept as another stretch and logged when there
is no request outstanding.

Stop commits any sound submitted since the previous request, then waits for every outstanding commit reply, including
empty transcripts, and for the stop send to complete. With no new sound, stop waits only for earlier requests, or ends
at once if all have been answered. If the service refuses the stop commit with `commit_throttled`, the engine waits
a second and tries that commit once with empty audio, within the original finish cap. Another refusal, or a refusal
during recording, is a service error. Outstanding requests or sends at the cap produce `finishTimedOut`.

The accounting relies on committing before the documented automatic commit at about 36 seconds. If the service
commits earlier on its own just as a stop is sent, its reply could be mistaken for the stop's answer. The
`speech.commit_unasked` event identifies spontaneous commits received without an outstanding request, and the
finish counts help judge this assumption during a real session.

## What the log carries

Counts, durations and modes, as for the other engines, plus what settles a first try:
- the session became ready, and how long that took;
- zero retention was asked for and refused;
- on finish: commits sent (including retries) and committed transcripts received, including unasked commits;
- an unasked commit: a fixed event with no transcript;
- on a failure: which kind; whether the connection had opened; the HTTP status of a refused handshake; the close code;
  the network error's number; and the service's error type, only when it is one of the documented names.

Never the service's own text, a close reason, an address, a token or words.

## Acceptance criteria

- Existing apps build unchanged, and Deepgram sessions behave as before.
- Audio is sent in pieces of a tenth to one second, with shorter pieces at a commit boundary or stop.
- Words shown grow and settle in order across several settled stretches; none is repeated or dropped, including when
  the same words are said twice and when the service settles by itself during a long recording.
- The model is always `scribe_v3_live` and the language is English. A refused token at the handshake or an `auth_error` before
  `session_started` is the refused-credential error. An `auth_error` after readiness is a service error, with
  `auth_error` as the reply type in the log. Other service errors, an unreadable reply and a lost connection keep
  the errors they have for Deepgram.
- A service that connects and never says it is ready ends the start after a cap and waits a bounded time for its
  socket to close. Cancelling while waiting for readiness also awaits that cleanup.
- With a real local connection that refuses or drops, neither the error, the log nor the dictation's copyable state
  holds the token, the address or the server's text.
- An app's own reason for having no token reaches the person unchanged.
