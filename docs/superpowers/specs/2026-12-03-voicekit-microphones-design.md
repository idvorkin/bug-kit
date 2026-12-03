# VoiceKit: one way to list, pick and keep a microphone

Igor, 2026-12-02, on Larry's shared-code page (S5, thread igor2-88g.1989): *"Do them all."* Voice KB, Grabber, Audio
Debugger and BugKit's dictation each list microphones and hold on to a pick their own way, and each has had bugs
with a mic that was unplugged or a route that moved.

## Goals

- The same list of microphones, and the same remembered pick, in every app.
- Automatic is the default and the fallback. A saved pick that is missing when recording starts is forgotten, and
  recording goes ahead on Automatic (the same rule as #164).
- While recording, unplugging the picked mic moves to Automatic and plugging it back in returns to it.
- When something else moves the route while the picked mic is still there, the pick is put back, up to the limit
  below. After that it stops trying and recording carries on.
- It works inside an app extension.

## Non-goals

- The audio session's category, mode, options and activation stay the app's. A call keeps its echo cancellation.
- Outputs, capturing audio, and any screen.
- Voice KB's "Automatic prefers a wired mic" rule stays in Voice KB until it adopts this.
- Moving the apps over. Each does that in its own change.

## Acceptance criteria

- Picking a mic is remembered across launches; picking Automatic forgets it.
- A list that can't be read yet, or is empty, is never taken as "the picked mic is gone".
- A mic already in use is not asked for again (asking moves playback on an iPhone, Voice KB #33).
- Putting a pick back never loops on the route change it causes. Requests are limited to a strict two, reset only by
  a change in the mics on offer, a new pick or a new recording (Larry's engineering decision, 2026-12-03). Requests
  for the pick and for Automatic share the limit, and a route that follows does not reset it. Giving up is logged once,
  with the kind of mic only.
- A list that can't be read, or is empty, does not count as a change in the mics on offer.
- While the list can't be read and the pick isn't in use, nothing is asked and no try is used: only a request for a
  pick in a readable list, or for Automatic, counts. Recording is not delayed; it uses whatever mic the system is using,
  and the outcome is `unreadable`. The list is read again every 250 ms for about 3 seconds, and the pick is asked for
  as soon as it can be. Stop, a new pick, a new recording or the list returning ends that wait (a new pick or recording
  gets its own). At about 3 seconds it stops and logs one line, with the count of checks only. A later route change
  that finds the list readable still asks, within the strict two (Larry's engineering decision, 2026-12-03).
- A refused request, for the pick or for Automatic, is reported or logged, never hidden.
- Log lines carry what happened, the kind of mic and counts; never a mic's name or identifier.
