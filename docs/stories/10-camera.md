# Camera

Stories 080–089: the camera feed the Mac apps share. Magic Monitor wrote it; hand-control copied it, and the copies
had started to drift (295 identical lines, review of 2026-12-14). Igor, 2026-12-14 (Inbox 2222.4): the Mac apps share
one camera package. It is `BugKitCamera`, a library of its own in this package, linking nothing else of BugKit.

## 080: One camera feed, set the way each app needs

**Summary**: each app opens a camera at a chosen resolution and frame rate through the same code, with its own
names, callbacks and session log.

**From**: Magic Monitor stories 001, 002, 044, 045, 054 and hand-control stories 001, 031 (both apps' copies of
`CameraSource`, `CaptureQuality` and `RateMeter`); bead bug-kfl.

**Status**:
- `CameraSource`, `CaptureQuality` (`chooseFormat`, `chooseFrameRate`), `RateMeter`. Host (Mac): `CaptureQualityTests`
  and `RateMeterTests` (both apps' cases), `CameraSourceTests`. Typecheck: the camera target built for the iOS
  simulator. The camera itself is each app's rung (Magic Monitor's `just run`, Igor's eye); the apps' self-tests run
  on a clip (story 081).

**Use Case**: as Igor, I want a camera fix made once to reach every Mac app that films my hands, so that Magic
Monitor and Hand Control never behave differently with the same camera.

**Acceptance Criteria**:
```gherkin
Scenario: The nearest format to the quality asked for
  Given a camera that offers 4K at 30 fps, 1080p at 60 and 720p at 60
  When an app asks for 1080p at 60 fps
  Then the camera runs its 1080p format at 60 fps, never a bigger one
  And a camera without the asked size gets its biggest format that keeps the frame rate

Scenario: The quality setting keeps reading back
  Given an app saved a quality before the package existed ("4k30", "1080p60", "1080p30" or "720p60")
  Then it reads back as the same quality, and stepping through them wraps in the same order

Scenario: The app's own session log says what the camera did
  When a camera opens, changes quality, refuses its lock or stops delivering
  Then the app's session log has camera.use, camera.chose, camera.format, camera.lockFailed or camera.session
  And each line goes through the app's own log, under the app's own os_log category

Scenario: A virtual copy of a camera stays out of the list
  Given an app hides OBSBOT's virtual camera
  Then the camera list leaves it out, and an app that hides nothing lists every camera

Scenario: An iPad turns
  Given Magic Monitor on an iPad
  When the iPad turns
  Then the frames turn upright with it, and the app hears that they turned
```

## 081: A clip plays in place of the camera

**Summary**: a video file loops in place of the camera, so each app's self-test runs the whole app without a camera.

**From**: Magic Monitor's `just run-video` and `just selftest`; hand-control's `just selftest`; bead bug-kfl.

**Status**:
- `VideoFileSource`. Host (Mac): `VideoFileSourceTests` (a generated clip loops as BGRA on the host clock; stop ends
  the frames; a file with no video says so).

**Use Case**: as an agent working on a camera app, I want the app to run on a recorded clip, so that I can check it
without opening Igor's camera.

**Acceptance Criteria**:
```gherkin
Scenario: The clip loops
  Given a clip of six frames at 30 fps
  When it plays in place of the camera
  Then frames keep arriving after the sixth, from the start again
  And each is BGRA, from the camera "file", stamped when it was handed on, on the host clock

Scenario: A file with no video
  When the file has no video track
  Then the app's session log has camera.error naming the file, and no frame arrives

Scenario: Stopped
  When the app stops the clip
  Then no further frame arrives
```
