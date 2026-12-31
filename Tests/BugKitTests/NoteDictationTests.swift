#if os(iOS) || os(macOS)
  import Combine
  import Foundation
  import Testing
  @testable import BugKit

  @MainActor
  @Test func dictationCustomProviderSkipsSpeechPermissionAndUsesSelectedMicrophone() async throws {
    let fixture = try DictationFixture()
    defer { fixture.cleanup() }
    await fixture.dictation.refreshMicrophones()
    fixture.dictation.selectMicrophone("usb")
    fixture.dictation.toggle(note: "typed") { fixture.note.value = $0 }
    try await fixture.until { fixture.dictation.listening }
    #expect(fixture.permissions.speech == 0)
    #expect(fixture.capture.preferred == "usb")
    await fixture.provider.emit("spoken")
    try await fixture.until { fixture.note.value == "typed spoken" }
    let saved = await fixture.dictation.finish(why: "log_it")
    #expect(saved)
    #expect(fixture.note.value == "typed spoken final")
    #expect(!fixture.dictation.busy)
    #expect(fixture.capture.restores > 0)
  }

  // Story 103: a dictation is a recording that nothing may install over, until its last words are in.
  @MainActor
  @Test func dictationMarksTheAppBusyUntilItEnds() async throws {
    let fixture = try DictationFixture()
    defer { fixture.cleanup() }
    #expect(!fixture.busySignal.isBusy)
    fixture.dictation.toggle(note: "") { fixture.note.value = $0 }
    #expect(fixture.busySignal.reasons == [.recording])
    try await fixture.until { fixture.dictation.listening }
    #expect(fixture.busySignal.reasons == [.recording])
    #expect(await fixture.dictation.finish(why: "log_it"))
    #expect(!fixture.busySignal.isBusy)
  }

  @MainActor
  @Test func dictationCancelWhilePermissionPendingCannotStartLater() async throws {
    let gate = MicrophonePermissionGate()
    let fixture = try DictationFixture(microphone: { await gate.wait() })
    defer { fixture.cleanup() }
    fixture.dictation.toggle(note: "typed") { fixture.note.value = $0 }
    try await fixture.until { gate.waiting }
    fixture.dictation.stop(why: "closed")
    gate.release()
    try await Task.sleep(for: .milliseconds(30))
    #expect(await fixture.provider.starts == 0)
    #expect(fixture.capture.starts == 0)
    #expect(!fixture.dictation.busy)
    #expect(fixture.note.value == "")
  }

  @MainActor
  @Test func dictationFailureRestoresCaptureAndKeepsNote() async throws {
    let fixture = try DictationFixture()
    defer { fixture.cleanup() }
    fixture.dictation.toggle(note: "typed") { fixture.note.value = $0 }
    try await fixture.until { fixture.dictation.listening }
    await fixture.provider.emit("spoken")
    try await fixture.until { fixture.note.value == "typed spoken" }
    await fixture.provider.fail()
    try await fixture.until { !fixture.dictation.busy }
    #expect(fixture.note.value == "typed spoken")
    #expect(fixture.dictation.problem != nil)
    #expect(fixture.capture.restores > 0)
  }

  @MainActor
  @Test func dictationStartFailureKeepsTheErrorThatCausedIt() async throws {
    // #117: "Voice input could not start" alone can't say what refused the mic (CG #876).
    let fixture = try DictationFixture()
    defer { fixture.cleanup() }
    fixture.capture.startError = NSError(
      domain: "com.apple.coreaudio.avfaudio", code: 561_015_905,
      userInfo: [NSLocalizedDescriptionKey: "The session could not be activated"])
    fixture.dictation.toggle(note: "typed") { fixture.note.value = $0 }
    try await fixture.until { fixture.dictation.problem != nil && !fixture.dictation.busy }
    #expect(fixture.dictation.problem == "Voice input could not start")
    let state = fixture.dictation.problemState
    #expect(state["where"] == .string("start"))
    #expect(state["domain"] == .string("com.apple.coreaudio.avfaudio"))
    #expect(state["code"] == .int(561_015_905))
    #expect(state["error"] == .string("The session could not be activated"))
  }

  @MainActor
  @Test func dictationUnpluggedSavedMicrophoneFallsBackToAutomaticAtStart() async throws {
    // #163 (EA #429): the saved USB receiver was unplugged; tapping the mic without opening the
    // menu failed with a bare "CaptureError error 0" instead of listening on whatever iOS routes to.
    let fixture = try DictationFixture()
    defer { fixture.cleanup() }
    await fixture.dictation.refreshMicrophones()
    fixture.dictation.selectMicrophone("usb")
    fixture.capture.inputs.removeAll { $0.id == "usb" }
    fixture.dictation.toggle(note: "typed") { fixture.note.value = $0 }
    try await fixture.until { fixture.dictation.listening }
    #expect(fixture.dictation.problem == nil)
    #expect(fixture.capture.starts == 2)
    #expect(fixture.capture.preferred == nil)
    #expect(fixture.dictation.selectedMicrophoneID == nil)
    #expect(fixture.dictation.selectedMicrophoneName == "Automatic")
    #expect(fixture.defaults.string(forKey: "bugkit.dictation_microphone") == nil)
    let unavailable = try #require(fixture.events.last("dictation_input_unavailable"))
    #expect(unavailable["input"] == .string("usb"))
    #expect(unavailable["when"] == .string("start"))
    await fixture.provider.emit("spoken")
    try await fixture.until { fixture.note.value == "typed spoken" }
  }

  @MainActor
  @Test func dictationCaptureStartFailureCarriesItsAudioState() async throws {
    // #163: a start the microphone refuses names its case and copies the session around it, not "error 0".
    let fixture = try DictationFixture()
    defer { fixture.cleanup() }
    fixture.capture.startError = DictationCaptureError.noAudioFormat
    fixture.capture.failureStateOnStartError = [
      "capture_error": "no_audio_format", "category": "AVAudioSessionCategoryPlayAndRecord",
      "route_in": "MicrophoneBuiltIn", "format_sample_rate": .double(0), "format_channels": .int(0),
    ]
    fixture.dictation.toggle(note: "typed") { fixture.note.value = $0 }
    try await fixture.until { fixture.dictation.problem != nil && !fixture.dictation.busy }
    #expect(fixture.dictation.problem == "Voice input could not start")
    let state = fixture.dictation.problemState
    #expect(state["where"] == .string("start"))
    #expect(state["stage"] == .string("capture"))
    #expect(state["capture_error"] == .string("no_audio_format"))
    #expect(state["category"] == .string("AVAudioSessionCategoryPlayAndRecord"))
    #expect(state["route_in"] == .string("MicrophoneBuiltIn"))
    #expect(state["format_sample_rate"] == .double(0))
    #expect(state["speech_auth"] == .string("authorized"))
    #expect(state["domain"] == .string("BugKit.DictationCapture"))
    #expect(state["code"] == .int(2))
    #expect(state["error"] == .string("The microphone reported no audio format"))
    #expect(fixture.note.value == "")
  }

  @MainActor
  @Test func dictationProviderStartFailureCopiesNoStaleCaptureState() async throws {
    // #163: the capture's state belongs only to a failure at the capture stage.
    let fixture = try DictationFixture()
    defer { fixture.cleanup() }
    fixture.capture.startError = DictationCaptureError.noAudioFormat
    fixture.capture.failureStateOnStartError = ["capture_error": "no_audio_format"]
    fixture.dictation.toggle(note: "") { fixture.note.value = $0 }
    try await fixture.until { fixture.dictation.problem != nil && !fixture.dictation.busy }
    fixture.capture.startError = nil
    await fixture.nextProvider.failNextStart()
    fixture.dictation.toggle(note: "") { fixture.note.value = $0 }
    try await fixture.until { fixture.dictation.problemState["stage"] == .string("provider") }
    #expect(fixture.dictation.problemState["capture_error"] == nil)
  }

  @MainActor
  @Test func dictationEngineChangeFailureCarriesWhatChanged() async throws {
    // #128 (CG #1090): "The microphone stopped" on AirPods said where: audio_route and nothing about what changed.
    let fixture = try DictationFixture()
    defer { fixture.cleanup() }
    fixture.dictation.toggle(note: "typed") { fixture.note.value = $0 }
    try await fixture.until { fixture.dictation.listening }
    await fixture.provider.emit("spoken")
    try await fixture.until { fixture.note.value == "typed spoken" }
    fixture.capture.onFailure?(
      "The microphone stopped. Your note is still here.",
      ["where": .string("engine_config"), "ms_since_start": .int(144), "sample_rate_after": .double(24_000)])
    try await fixture.until { !fixture.dictation.busy }
    #expect(fixture.dictation.problem == "The microphone stopped. Your note is still here.")
    let state = fixture.dictation.problemState
    #expect(state["where"] == .string("engine_config"))
    #expect(state["ms_since_start"] == .int(144))
    #expect(state["sample_rate_after"] == .double(24_000))
    #expect(fixture.events.last("dictation_error")?["where"] == .string("engine_config"))
    #expect(fixture.events.last("dictation_stop")?["why"] == .string("input_lost"))
    // input_lost still drains the final words; what was typed and heard stays.
    #expect(fixture.note.value.hasPrefix("typed spoken"))
  }

  @MainActor
  @Test func dictationRecoveryAsksTheHostAndStopsWhenItHoldsTheMicrophone() async throws {
    // bug-gpw: a rebuild after a route change must not take the microphone from a call the app started meanwhile.
    // NoteDictation hands the capture the same live check a start asks, and the "in use" stop is a copyable problem.
    let host = HostRecording()
    let fixture = try DictationFixture(hostMicrophoneBusy: { host.busy })
    defer { fixture.cleanup() }
    fixture.dictation.toggle(note: "typed") { fixture.note.value = $0 }
    try await fixture.until { fixture.dictation.listening }
    await fixture.provider.emit("spoken")
    try await fixture.until { fixture.note.value == "typed spoken" }
    #expect(fixture.capture.hostMicrophoneBusy?() == false)
    host.busy = true
    #expect(fixture.capture.hostMicrophoneBusy?() == true)
    let stop = DictationRules.hostBusyStop(["where": "engine_config", "ms_since_start": .int(4_200)], waited: 0)
    fixture.capture.onFailure?(stop.message, stop.state)
    try await fixture.until { !fixture.dictation.busy }
    #expect(fixture.dictation.problem == "The microphone is in use by this app. Your note is still here.")
    #expect(fixture.dictation.problemState["where"] == .string("mic_busy"))
    #expect(fixture.dictation.problemState["action"] == .string("host_busy"))
    #expect(fixture.events.last("dictation_stop")?["why"] == .string("input_lost"))
    #expect(fixture.note.value.hasPrefix("typed spoken"))
  }

  @MainActor
  @Test func dictationTakesTheMicrophoneOnceJustBeforeOpeningItAndLooksOtherwise() async throws {
    // bug-0pg: the busy checks only look; the app's acquisition is asked once per dictation, after the last look and
    // before the microphone opens, never by a refresh or a stop.
    let host = HostRecording()
    var looks = 0, takes = 0, startsAtTake = -1
    var fixture: DictationFixture!
    fixture = try DictationFixture(
      hostMicrophoneBusy: {
        looks += 1; return host.busy
      },
      hostAcquireMicrophone: {
        takes += 1; startsAtTake = fixture.capture.starts; return true
      })
    defer { fixture.cleanup() }
    await fixture.dictation.refreshMicrophones()
    #expect(takes == 0)
    fixture.dictation.toggle(note: "") { fixture.note.value = $0 }
    try await fixture.until { fixture.dictation.listening }
    #expect(takes == 1)
    #expect(startsAtTake == 0, "taken before the microphone opened")
    #expect(looks >= 2)
    #expect(await fixture.dictation.finish(why: "log_it"))
    #expect(takes == 1, "the stop only looks")
  }

  @MainActor
  @Test func dictationRefusedAtTheTakeDoesNotOpenTheMicrophone() async throws {
    // bug-0pg: the app says no at the take (another recorder got the floor between the look and the start).
    let fixture = try DictationFixture(hostAcquireMicrophone: { false })
    defer { fixture.cleanup() }
    fixture.dictation.toggle(note: "typed") { fixture.note.value = $0 }
    try await fixture.until { !fixture.dictation.busy }
    #expect(fixture.capture.starts == 0)
    #expect(fixture.dictation.problem == "The microphone is in use by this app")
    #expect(fixture.dictation.problemState["stage"] == .string("acquire"))
  }

  @MainActor
  @Test func dictationRefusedAtTheTakeCopiesNoStaleCaptureState() async throws {
    // bug-0pg: a refusal at the take never opened the microphone, so an earlier capture failure's state is not its own.
    var refuse = false
    let fixture = try DictationFixture(hostAcquireMicrophone: { !refuse })
    defer { fixture.cleanup() }
    fixture.capture.startError = DictationCaptureError.noAudioFormat
    fixture.capture.failureStateOnStartError = ["capture_error": "no_audio_format", "route_in": "MicrophoneBuiltIn"]
    fixture.dictation.toggle(note: "") { fixture.note.value = $0 }
    try await fixture.until { fixture.dictation.problem != nil && !fixture.dictation.busy }
    #expect(fixture.dictation.problemState["capture_error"] == .string("no_audio_format"))
    fixture.capture.startError = nil
    refuse = true
    fixture.dictation.toggle(note: "") { fixture.note.value = $0 }
    try await fixture.until {
      fixture.dictation.problem == "The microphone is in use by this app" && !fixture.dictation.busy
    }
    #expect(fixture.capture.starts == 1)
    #expect(fixture.dictation.problemState["stage"] == .string("acquire"))
    #expect(fixture.dictation.problemState["capture_error"] == nil)
    #expect(fixture.dictation.problemState["route_in"] == nil)
  }

  @MainActor
  @Test func aTakenFloorIsHandedBackOnceWhenTheDictationFinishes() async throws {
    // bug-9s9: the release pairs the take, once, after BugKit put the session back and is no longer busy.
    let floor = HostFloor()
    var fixture: DictationFixture!
    fixture = try DictationFixture(
      hostAcquireMicrophone: floor.take,
      hostReleaseMicrophone: {
        floor.release(); floor.busyAtRelease = fixture.dictation.busy
        floor.restoresAtRelease = fixture.capture.restores
      })
    defer { fixture.cleanup() }
    fixture.dictation.toggle(note: "") { fixture.note.value = $0 }
    try await fixture.until { fixture.dictation.listening }
    #expect(floor.releases == 0, "held while listening")
    #expect(await fixture.dictation.finish(why: "log_it"))
    #expect(floor.takes == 1)
    #expect(floor.releases == 1)
    #expect(floor.busyAtRelease == false)
    #expect((floor.restoresAtRelease ?? 0) >= 1, "handed back after the session was put back")
    fixture.dictation.stop(why: "close")
    #expect(floor.releases == 1, "a stop after the end hands nothing back again")
  }

  @MainActor
  @Test func aDictationDroppedWhileListeningPutsTheSessionBackAndHandsTheFloorBackOnce() async throws {
    // bug-28f: a view or model that owns a dictation goes away mid-dictation, with nobody calling stop.
    let floor = HostFloor()
    let capture = TestDictationCapture()
    let provider = TestNoteProvider()
    let events = LoggedEvents()
    let suite = "BugKit-dictation-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    var dictation: NoteDictation? = NoteDictation(
      logger: { name, fields in MainActor.assumeIsolated { events.all.append((name, fields)) } },
      providerFactory: { [provider] in provider }, capture: capture,
      permissions: DictationPermissions(speech: { true }, microphone: { true }, speechStatus: { "authorized" }),
      defaults: defaults, hostAcquireMicrophone: floor.take, hostReleaseMicrophone: floor.release)
    weak var dropped = dictation
    dictation?.toggle(note: "") { _ in }
    for _ in 0..<2_000 where dictation?.listening != true { try await Task.sleep(for: .milliseconds(5)) }
    #expect(dictation?.listening == true)
    let restoresBefore = capture.restores
    dictation = nil
    #expect(dropped == nil, "nothing else keeps the dictation alive")
    for _ in 0..<2_000 {
      if floor.releases > 0, await provider.cancellations > 0 { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    #expect(capture.stops >= 1)
    #expect(capture.restores > restoresBefore, "the audio session is put back")
    #expect(await provider.cancellations == 1)
    #expect(floor.releases == 1, "the app's microphone floor is handed back once")
    #expect(events.last("dictation_stop")?["why"] == .string("deinit"))
  }

  @MainActor
  @Test func aTakenFloorIsHandedBackOnceOnStopAndOnInputLost() async throws {
    // bug-9s9: closing the report, and the microphone failing mid-dictation, each end a taken dictation once.
    let floor = HostFloor()
    let fixture = try DictationFixture(hostAcquireMicrophone: floor.take, hostReleaseMicrophone: floor.release)
    defer { fixture.cleanup() }
    fixture.dictation.toggle(note: "") { fixture.note.value = $0 }
    try await fixture.until { fixture.dictation.listening }
    fixture.dictation.stop(why: "close")
    #expect(floor.releases == 1)
    fixture.dictation.stop(why: "close")
    #expect(floor.releases == 1)
    fixture.dictation.toggle(note: "") { fixture.note.value = $0 }
    try await fixture.until { fixture.dictation.listening }
    fixture.capture.onFailure?("The microphone stopped. Your note is still here.", ["where": "engine_config"])
    try await fixture.until { !fixture.dictation.busy }
    #expect(floor.takes == 2)
    #expect(floor.releases == 2)
  }

  @MainActor
  @Test func aTakenFloorIsHandedBackWhenTheMicrophoneFailsToOpen() async throws {
    // bug-9s9: the take succeeded but the microphone did not open, also after the saved one fell back to Automatic.
    let floor = HostFloor()
    let fixture = try DictationFixture(hostAcquireMicrophone: floor.take, hostReleaseMicrophone: floor.release)
    defer { fixture.cleanup() }
    fixture.capture.startError = DictationCaptureError.noAudioFormat
    fixture.dictation.toggle(note: "") { fixture.note.value = $0 }
    try await fixture.until { fixture.dictation.problem != nil && !fixture.dictation.busy }
    #expect(floor.takes == 1)
    #expect(floor.releases == 1)
    await fixture.dictation.refreshMicrophones()
    fixture.dictation.selectMicrophone("usb")
    fixture.capture.inputs.removeAll { $0.id == "usb" }
    fixture.dictation.toggle(note: "") { fixture.note.value = $0 }
    try await fixture.until { fixture.capture.starts == 3 && !fixture.dictation.busy }
    #expect(floor.takes == 2)
    #expect(floor.releases == 2, "one release for one take, though the microphone was tried twice")
  }

  @MainActor
  @Test func aFloorNeverTakenIsNeverHandedBack() async throws {
    // bug-9s9: a refused take, or a failure before the take, has nothing to hand back.
    var refuse = true
    let floor = HostFloor()
    let fixture = try DictationFixture(
      hostAcquireMicrophone: { refuse ? false : floor.take() }, hostReleaseMicrophone: floor.release)
    defer { fixture.cleanup() }
    fixture.dictation.toggle(note: "") { fixture.note.value = $0 }
    try await fixture.until { fixture.dictation.problem != nil && !fixture.dictation.busy }
    #expect(floor.releases == 0)
    refuse = false
    await fixture.nextProvider.failNextStart()
    fixture.dictation.toggle(note: "") { fixture.note.value = $0 }
    try await fixture.until {
      fixture.dictation.problemState["stage"] == .string("provider") && !fixture.dictation.busy
    }
    #expect(floor.takes == 0)
    #expect(floor.releases == 0)
  }

  @MainActor
  @Test func aFloorTakenByAnotherAppIsHandedBackAndTakenAgainOnResume() async throws {
    // bug-9s9: another app taking the microphone ends the dictation (a release); tapping to resume takes it again.
    let floor = HostFloor()
    let fixture = try DictationFixture(hostAcquireMicrophone: floor.take, hostReleaseMicrophone: floor.release)
    defer { fixture.cleanup() }
    fixture.dictation.toggle(note: "") { fixture.note.value = $0 }
    try await fixture.until { fixture.dictation.listening }
    fixture.capture.interrupt(type: 1, reason: 0, wasSuspended: false)
    try await fixture.until { fixture.dictation.notice != nil && !fixture.dictation.busy }
    #expect(floor.releases == 1)
    fixture.dictation.toggle(note: "") { fixture.note.value = $0 }
    try await fixture.until { fixture.dictation.listening }
    #expect(await fixture.dictation.finish(why: "log_it"))
    #expect(floor.takes == 2)
    #expect(floor.releases == 2)
  }

  @MainActor
  @Test func aDictationStartedAsTheLastOneEndsFinishesItsOwnWords() async throws {
    // bug-7pv: the CI flake of the test above, forced. A dictation that ends by itself (here another app taking the
    // microphone) is over before its finish returns; resuming in that gap, as the test's tap could under load, must
    // not leave the old finish behind for the new dictation's Log it to return without stopping anything. The release
    // hook runs as the old dictation ends and before its finish returns, so starting from it is that gap, every run.
    let floor = HostFloor()
    var fixture: DictationFixture!
    var resumed = false
    fixture = try DictationFixture(
      hostAcquireMicrophone: floor.take,
      hostReleaseMicrophone: {
        floor.release()
        guard !resumed else { return }
        resumed = true
        fixture.dictation.toggle(note: "") { fixture.note.value = $0 }
      })
    defer { fixture.cleanup() }
    fixture.dictation.toggle(note: "") { fixture.note.value = $0 }
    try await fixture.until { fixture.dictation.listening }
    fixture.capture.interrupt(type: 1, reason: 0, wasSuspended: false)
    try await fixture.until { resumed && fixture.dictation.listening }
    #expect(floor.takes == 2)
    #expect(await fixture.dictation.finish(why: "log_it"))
    #expect(!fixture.dictation.busy)
    #expect(floor.releases == 2)
    #expect(fixture.events.all.filter { $0.0 == "dictation_stop" }.count == 2)
  }

  @MainActor
  @Test func aTakenFloorIsHandedBackOnceWhenTheFinishFails() async throws {
    // bug-9s9 (adversarial): a finish error ends the dictation through a failure; the floor goes back once.
    let floor = HostFloor()
    let fixture = try DictationFixture(hostAcquireMicrophone: floor.take, hostReleaseMicrophone: floor.release)
    defer { fixture.cleanup() }
    fixture.dictation.toggle(note: "") { fixture.note.value = $0 }
    try await fixture.until { fixture.dictation.listening }
    await fixture.provider.failFinish()
    #expect(await fixture.dictation.finish(why: "log_it") == false)
    #expect(!fixture.dictation.busy)
    #expect(floor.takes == 1)
    #expect(floor.releases == 1)
    fixture.dictation.stop(why: "close")
    #expect(floor.releases == 1)
  }

  @MainActor
  @Test func aReleaseHookThatStopsAgainDoesNotHandBackTwice() async throws {
    // bug-9s9 (adversarial): the app's hook re-entrantly stops dictation; the holds flag is cleared first.
    let floor = HostFloor()
    var fixture: DictationFixture!
    fixture = try DictationFixture(
      hostAcquireMicrophone: floor.take,
      hostReleaseMicrophone: {
        floor.release(); fixture.dictation.stop(why: "reentrant")
      })
    defer { fixture.cleanup() }
    fixture.dictation.toggle(note: "") { fixture.note.value = $0 }
    try await fixture.until { fixture.dictation.listening }
    fixture.dictation.stop(why: "close")
    #expect(floor.releases == 1)
    #expect(!fixture.dictation.busy)
  }

  @MainActor
  @Test func anAppThatTakesButPassesNoReleaseStillDictates() async throws {
    // bug-9s9 (backward compat): an acquire hook with no release behaves as before; take then finish works.
    let floor = HostFloor()
    let fixture = try DictationFixture(hostAcquireMicrophone: floor.take)
    defer { fixture.cleanup() }
    fixture.dictation.toggle(note: "") { fixture.note.value = $0 }
    try await fixture.until { fixture.dictation.listening }
    #expect(await fixture.dictation.finish(why: "log_it"))
    #expect(!fixture.dictation.busy)
    #expect(floor.takes == 1)
    #expect(floor.releases == 0)
  }

  @MainActor
  @Test func dictationMicTakenByAnotherAppShowsResumeAndFilesNothing() async throws {
    // bk-983 (CG #1592, #1593): Wispr Flow taking the mic auto-filed "The microphone was interrupted". Another app
    // taking the mic is no bug: no problem (the only thing an app turns into a filed BugProblem), a notice to resume.
    let fixture = try DictationFixture()
    defer { fixture.cleanup() }
    fixture.dictation.toggle(note: "typed") { fixture.note.value = $0 }
    try await fixture.until { fixture.dictation.listening }
    await fixture.provider.emit("spoken")
    try await fixture.until { fixture.note.value == "typed spoken" }
    fixture.capture.interrupt(type: 1, reason: 0, wasSuspended: false)
    #expect(!fixture.dictation.listening)
    try await fixture.until { fixture.capture.stops >= 1 && !fixture.dictation.busy }
    #expect(fixture.dictation.problem == nil)
    #expect(fixture.dictation.notice == NoteDictation.micTakenNotice)
    #expect(fixture.events.last("dictation_error") == nil)
    #expect(fixture.events.last("dictation_mic_taken")?["reason"] == .int(0))
    #expect(fixture.events.last("dictation_stop")?["why"] == .string("mic_taken"))
    #expect(fixture.note.value.hasPrefix("typed spoken"))
    #expect(fixture.capture.restores > 0)
    // Tapping resumes: a fresh dictation clears the notice.
    fixture.dictation.toggle(note: fixture.note.value) { fixture.note.value = $0 }
    try await fixture.until { fixture.dictation.listening }
    #expect(fixture.dictation.notice == nil)
    #expect(fixture.capture.starts == 2)
  }

  @MainActor
  @Test func dictationOtherInterruptionStillFails() async throws {
    // bk-983: every interruption that is not another app taking the mic still stops as a problem, which files.
    let causes: [(reason: UInt?, wasSuspended: Bool?)] = [(4, nil), (2, nil), (nil, nil), (0, true)]
    for cause in causes {
      let fixture = try DictationFixture()
      defer { fixture.cleanup() }
      fixture.dictation.toggle(note: "typed") { fixture.note.value = $0 }
      try await fixture.until { fixture.dictation.listening }
      fixture.capture.interrupt(type: 1, reason: cause.reason, wasSuspended: cause.wasSuspended)
      try await fixture.until { !fixture.dictation.busy }
      #expect(fixture.dictation.problem == "The microphone was interrupted. Your note is still here.")
      #expect(fixture.dictation.notice == nil)
      #expect(fixture.events.last("dictation_error")?["where"] == .string("interruption"))
    }
  }

  @MainActor
  @Test func dictationEndedInterruptionKeepsListening() async throws {
    let fixture = try DictationFixture()
    defer { fixture.cleanup() }
    fixture.dictation.toggle(note: "typed") { fixture.note.value = $0 }
    try await fixture.until { fixture.dictation.listening }
    fixture.capture.interrupt(type: 0, reason: 0, wasSuspended: nil)
    #expect(fixture.dictation.listening)
    #expect(fixture.dictation.problem == nil && fixture.dictation.notice == nil)
  }

  @MainActor
  @Test func dictationMicTakenIgnoresLaterCaptureFailure() async throws {
    let fixture = try DictationFixture()
    defer { fixture.cleanup() }
    fixture.dictation.toggle(note: "typed") { fixture.note.value = $0 }
    try await fixture.until { fixture.dictation.listening }
    fixture.capture.interrupt(type: 1, reason: 0, wasSuspended: nil)
    fixture.capture.onFailure?("The microphone stopped. Your note is still here.", ["where": "engine_config"])
    try await fixture.until { !fixture.dictation.busy }
    #expect(fixture.dictation.problem == nil)
    #expect(fixture.dictation.notice == NoteDictation.micTakenNotice)
    #expect(fixture.note.value == "typed spoken final")
  }

  @MainActor
  @Test func dictationMicTakenThenFailedDrainFilesNothing() async throws {
    for recognizerFails in [false, true] {
      let fixture = try DictationFixture()
      defer { fixture.cleanup() }
      fixture.dictation.toggle(note: "typed") { fixture.note.value = $0 }
      try await fixture.until { fixture.dictation.listening }
      await fixture.provider.emit("spoken")
      try await fixture.until { fixture.note.value == "typed spoken" }
      if recognizerFails { await fixture.provider.failOnFinish() } else { await fixture.provider.failFinish() }
      fixture.capture.interrupt(type: 1, reason: 0, wasSuspended: nil)
      try await fixture.until { !fixture.dictation.busy }
      #expect(fixture.dictation.problem == nil)
      #expect(fixture.dictation.notice == NoteDictation.micTakenNotice)
      #expect(fixture.events.last("dictation_error")?["where"] == .string(recognizerFails ? "recognizer" : "finish"))
      #expect(fixture.note.value == "typed spoken")
    }
  }

  @MainActor
  @Test func dictationFailedResumeKeepsNoticeAndLaterFailureStillFiles() async throws {
    let fixture = try DictationFixture()
    defer { fixture.cleanup() }
    fixture.dictation.toggle(note: "typed") { fixture.note.value = $0 }
    try await fixture.until { fixture.dictation.listening }
    fixture.capture.interrupt(type: 1, reason: 0, wasSuspended: nil)
    try await fixture.until { !fixture.dictation.busy }
    fixture.capture.startError = TestNoteError.failed
    for attempt in 2...3 {
      fixture.dictation.toggle(note: fixture.note.value) { fixture.note.value = $0 }
      try await fixture.until { !fixture.dictation.busy }
      #expect(fixture.capture.starts == attempt)
      #expect(fixture.dictation.problem == nil)
      #expect(fixture.dictation.notice == NoteDictation.micTakenNotice)
      #expect(fixture.events.last("dictation_error")?["where"] == .string("start"))
    }
    fixture.capture.startError = nil
    fixture.dictation.toggle(note: fixture.note.value) { fixture.note.value = $0 }
    try await fixture.until { fixture.dictation.listening }
    fixture.capture.interrupt(type: 1, reason: 4, wasSuspended: nil)
    try await fixture.until { !fixture.dictation.busy }
    #expect(fixture.dictation.problem != nil)
    #expect(fixture.dictation.notice == nil)
  }

  @MainActor
  @Test func dictationStopOrFreshReportClearsNotice() async throws {
    for stopsWhileDraining in [false, true] {
      let fixture = try DictationFixture()
      defer { fixture.cleanup() }
      fixture.dictation.toggle(note: "typed") { fixture.note.value = $0 }
      try await fixture.until { fixture.dictation.listening }
      fixture.capture.interrupt(type: 1, reason: 0, wasSuspended: nil)
      if !stopsWhileDraining { try await fixture.until { !fixture.dictation.busy } }
      #expect(fixture.dictation.notice != nil)
      if stopsWhileDraining { fixture.dictation.stop(why: "closed") } else { fixture.dictation.clearNotice() }
      #expect(fixture.dictation.notice == nil)
      // The next start is an ordinary one: its failure is a problem again.
      fixture.capture.startError = TestNoteError.failed
      fixture.dictation.toggle(note: "") { fixture.note.value = $0 }
      try await fixture.until { !fixture.dictation.busy }
      #expect(fixture.dictation.problem == "Voice input could not start")
      #expect(fixture.dictation.notice == nil)
    }
  }

  @MainActor
  @Test func dictationRemovedMicrophoneReturnsPickerToAutomatic() async throws {
    let fixture = try DictationFixture()
    defer { fixture.cleanup() }
    await fixture.dictation.refreshMicrophones()
    fixture.dictation.selectMicrophone("usb")
    fixture.capture.inputs.removeAll { $0.id == "usb" }
    await fixture.dictation.refreshMicrophones()
    #expect(fixture.dictation.selectedMicrophoneID == nil)
    #expect(fixture.dictation.selectedMicrophoneName == "Automatic")
    #expect(fixture.defaults.string(forKey: "bugkit.dictation_microphone") == nil)
  }

  @MainActor
  @Test func dictationHostRecordingSkipsMicrophoneDiscovery() async throws {
    let host = HostRecording()
    host.busy = true
    let fixture = try DictationFixture(hostMicrophoneBusy: { host.busy })
    defer { fixture.cleanup() }
    await fixture.dictation.refreshMicrophones()
    #expect(fixture.capture.lists == 0)
    #expect(fixture.permissions.microphone == 0)
    #expect(fixture.dictation.microphones.isEmpty)
    host.busy = false
    await fixture.dictation.refreshMicrophones()
    #expect(fixture.permissions.microphone == 1)
    #expect(fixture.capture.lists == 1)
  }

  @MainActor
  @Test func dictationHostRecordingStartedDuringPermissionPromptSkipsDiscovery() async throws {
    let gate = MicrophonePermissionGate()
    let host = HostRecording()
    let fixture = try DictationFixture(microphone: { await gate.wait() }, hostMicrophoneBusy: { host.busy })
    defer { fixture.cleanup() }
    let refresh = Task { await fixture.dictation.refreshMicrophones() }
    try await fixture.until { gate.waiting }
    host.busy = true
    gate.release()
    await refresh.value
    #expect(fixture.permissions.microphone == 1)
    #expect(fixture.capture.lists == 0)
    #expect(fixture.dictation.microphones.isEmpty)
    #expect(!fixture.dictation.refreshingMicrophones)
  }

  @MainActor
  @Test func dictationSavedMicrophoneIsShownBeforeExplicitRefresh() async throws {
    let fixture = try DictationFixture()
    defer { fixture.cleanup() }
    await fixture.dictation.refreshMicrophones()
    fixture.dictation.selectMicrophone("usb")
    let reopened = NoteDictation(
      logger: { _, _ in }, providerFactory: { [provider = fixture.provider] in provider },
      capture: fixture.capture,
      permissions: DictationPermissions(speech: { true }, microphone: { true }),
      defaults: fixture.defaults)
    defer { reopened.stop(why: "test_closed") }
    #expect(reopened.selectedMicrophoneID == "usb")
    #expect(reopened.selectedMicrophoneName == "Saved microphone")
    #expect(reopened.microphones.isEmpty)
    #expect(fixture.capture.lists == 1)
    await reopened.refreshMicrophones()
    #expect(reopened.selectedMicrophoneName == "USB Microphone")
  }

  @MainActor
  @Test func dictationBusyHostSkipsPermissionsAndProviderStart() async throws {
    let fixture = try DictationFixture(hostMicrophoneBusy: { true })
    defer { fixture.cleanup() }
    fixture.dictation.toggle(note: "typed") { fixture.note.value = $0 }
    await fixture.dictation.refreshMicrophones()
    #expect(fixture.permissions.microphone == 0)
    #expect(await fixture.provider.starts == 0)
    #expect(fixture.capture.starts == 0)
    #expect(fixture.capture.lists == 0)
    #expect(!fixture.dictation.busy)
  }

  @MainActor
  @Test func dictationCarriedStartWhileHostRecordsShowsTheProblem() async throws {
    let fixture = try DictationFixture(hostMicrophoneBusy: { true })
    defer { fixture.cleanup() }
    #expect(fixture.dictation.startCarried(note: "") { fixture.note.value = $0 })
    try await fixture.until { !fixture.dictation.busy }
    #expect(fixture.dictation.problem == "The microphone is in use by this app")
    #expect(fixture.capture.starts == 0)
    #expect(await fixture.provider.starts == 0)
  }

  @MainActor
  @Test func dictationHostRecordingStartedDuringStartupNeverCaptures() async throws {
    for waitForProvider in [false, true] {
      let gate = MicrophonePermissionGate()
      let host = HostRecording()
      let fixture = try DictationFixture(
        microphone: {
          if waitForProvider { return true }
          return await gate.wait()
        },
        hostMicrophoneBusy: { host.busy })
      defer { gate.release(); fixture.cleanup() }
      if waitForProvider { await fixture.provider.holdStart { _ = await gate.wait() } }
      fixture.dictation.toggle(note: "typed") { fixture.note.value = $0 }
      try await fixture.until { gate.waiting }
      host.busy = true
      gate.release()
      try await fixture.until { !fixture.dictation.busy }
      #expect(fixture.capture.starts == 0)
      #expect(await fixture.provider.starts == (waitForProvider ? 1 : 0))
      #expect(fixture.dictation.problem == "The microphone is in use by this app")
      for _ in 0..<100 {
        if await fixture.provider.cancellations > 0 { break }
        try await Task.sleep(for: .milliseconds(5))
      }
      #expect(await fixture.provider.cancellations > 0)
    }
  }

  @MainActor
  @Test func dictationFinalRevisionReplacesPartialBeforeFinishReturns() async throws {
    let fixture = try DictationFixture()
    defer { fixture.cleanup() }
    fixture.dictation.toggle(note: "Typed:") { fixture.note.value = $0 }
    try await fixture.until { fixture.dictation.listening }
    let words = "I guess settings can be a button now"
    await fixture.provider.emitRecognition(words, firstStart: 0, lastEnd: 0)
    try await fixture.until { fixture.note.value == "Typed: " + words }
    await fixture.provider.setFinalRecognition(words, firstStart: 0.96, lastEnd: 4.1)
    let saved = await fixture.dictation.finish(why: "log_it")
    #expect(saved)
    #expect(fixture.note.value == "Typed: " + words)
    #expect(!fixture.dictation.busy)
  }

  // #48: Log it is enabled only by `flow.canLog`, and a Log it during dictation saves through `flow.log` after
  // `finish`, so a recording that heard nothing or failed cannot save an empty report.
  @MainActor
  @Test func dictationThatFailsOnAnEmptyNoteCannotSaveAReport() async throws {
    let fixture = try DictationFixture()
    defer { fixture.cleanup() }
    var flow = BugReportFlow()
    flow.open(from: .shake)
    fixture.dictation.toggle(note: flow.note) { fixture.note.value = $0 }
    try await fixture.until { fixture.dictation.listening }
    flow.note = fixture.note.value
    #expect(!flow.canLog)
    await fixture.provider.fail()
    try await fixture.until { !fixture.dictation.busy }
    flow.note = fixture.note.value
    #expect(fixture.dictation.problem != nil)
    #expect(flow.log(another: false) == nil)
    #expect(flow.isPresented && flow.savedThisTime == 0)
  }

  @MainActor
  @Test func dictationThatFinishesSilentCannotSaveAReport() async throws {
    let fixture = try DictationFixture()
    defer { fixture.cleanup() }
    var flow = BugReportFlow()
    flow.open(from: .shake)
    fixture.dictation.toggle(note: flow.note) { fixture.note.value = $0 }
    try await fixture.until { fixture.dictation.listening }
    await fixture.provider.setFinalRecognition("", firstStart: 0, lastEnd: 0)
    #expect(await fixture.dictation.finish(why: "log_it"))
    flow.note = fixture.note.value
    #expect(flow.log(another: false) == nil)
    #expect(flow.isPresented && flow.savedThisTime == 0)
  }

  @MainActor
  @Test func dictationInputLevelRisesWithSoundAndEmptiesWhenListeningEnds() async throws {
    let fixture = try DictationFixture()
    defer { fixture.cleanup() }
    #expect(fixture.dictation.level.value == 0)
    fixture.dictation.toggle(note: "") { fixture.note.value = $0 }
    try await fixture.until { fixture.dictation.listening }
    let fullScale = Data((0..<320).flatMap { _ in [UInt8(0xFF), UInt8(0x7F)] })  // Int16.max, little-endian
    // The meter publishes about 20 times a second, so keep sending until a loud buffer is due.
    for _ in 0..<40 where fixture.dictation.level.value < 0.9 {
      fixture.capture.send(fullScale)
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(fixture.dictation.level.value > 0.9)
    #expect(await fixture.dictation.finish(why: "log_it"))
    #expect(fixture.dictation.level.value == 0)
  }

  @MainActor
  @Test func dictationInputLevelEmptiesOnCancel() async throws {
    let fixture = try DictationFixture()
    defer { fixture.cleanup() }
    fixture.dictation.toggle(note: "") { fixture.note.value = $0 }
    try await fixture.until { fixture.dictation.listening }
    let fullScale = Data((0..<320).flatMap { _ in [UInt8(0xFF), UInt8(0x7F)] })
    for _ in 0..<40 where fixture.dictation.level.value < 0.9 {
      fixture.capture.send(fullScale)
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(fixture.dictation.level.value > 0.9)
    fixture.dictation.stop(why: "cancel")
    #expect(fixture.dictation.level.value == 0)
  }

  @MainActor
  @Test func dictationAudioDrainedAfterFinishBeginsLeavesTheLevelEmpty() async throws {
    let fixture = try DictationFixture()
    defer { fixture.cleanup() }
    fixture.dictation.toggle(note: "") { fixture.note.value = $0 }
    try await fixture.until { fixture.dictation.listening }
    // Past the throttle interval, so the next loud buffer would be published if it were heard.
    try await Task.sleep(for: .milliseconds(80))
    let fullScale = Data((0..<320).flatMap { _ in [UInt8(0xFF), UInt8(0x7F)] })
    // Queued with no suspension before finish: the audio loop drains them after listening has ended.
    for _ in 0..<5 { fixture.capture.send(fullScale) }
    #expect(await fixture.dictation.finish(why: "log_it"))
    #expect(fixture.dictation.level.value == 0)
  }

  @MainActor
  @Test func dictationLogsHowLongEachAudioCallTook() async throws {
    // #137: opening or closing the microphone can hold things up; the log names the call.
    let fixture = try DictationFixture()
    defer { fixture.cleanup() }
    fixture.dictation.toggle(note: "") { fixture.note.value = $0 }
    try await fixture.until { fixture.dictation.listening }
    let start = try #require(fixture.events.last("dictation_start"))
    #expect(start["ms_activate"] == .int(1250))
    #expect(start["ms_engine"] == .int(40))
    #expect(start["ms_engine_stop"] == nil)
    #expect(await fixture.dictation.finish(why: "tap"))
    let stop = try #require(fixture.events.last("dictation_stop"))
    #expect(stop["why"] == .string("tap"))
    #expect(stop["ms_engine_stop"] == .int(200))
    #expect(stop["ms_activate"] == nil)
    fixture.dictation.toggle(note: "") { fixture.note.value = $0 }
    try await fixture.until { fixture.dictation.listening }
    fixture.dictation.stop(why: "closed")
    #expect(fixture.events.last("dictation_stop")?["ms_engine_stop"] == .int(200), "each dictation counts its own")
  }

  @MainActor
  @Test func aDictationThatNeverOpenedTheMicrophoneLogsNoAudioTimes() async throws {
    // #137: the last dictation's numbers are not this one's.
    let fixture = try DictationFixture()
    defer { fixture.cleanup() }
    fixture.dictation.toggle(note: "") { fixture.note.value = $0 }
    try await fixture.until { fixture.dictation.listening }
    fixture.dictation.stop(why: "closed")
    #expect(fixture.events.last("dictation_stop")?["ms_first_audio"] == .int(250))
    await fixture.nextProvider.failNextStart()
    fixture.dictation.toggle(note: "") { fixture.note.value = $0 }
    try await fixture.until { fixture.dictation.problem != nil && !fixture.dictation.busy }
    #expect(fixture.events.last("dictation_stop") == ["why": .string("error"), "ms_first_audio": .null])
  }

  @MainActor
  @Test func audioNotYetHandledIsNotLoggedAsNone() async throws {
    let fixture = try DictationFixture()
    defer { fixture.cleanup() }
    fixture.capture.silent = true
    fixture.dictation.toggle(note: "") { fixture.note.value = $0 }
    try await fixture.until { fixture.events.last("dictation_start") != nil }
    fixture.capture.send(Data([0, 0]))
    #expect(fixture.dictation.starting)
    fixture.dictation.abandon(why: "call_started")
    let stop = try #require(fixture.events.last("dictation_stop"))
    #expect(stop["ms_first_audio"] == nil)
  }

  // MARK: - bug-11qz: opening and closing the microphone never hold the main thread

  @MainActor
  @Test func openingAndClosingTheMicrophoneLeaveTheMainThreadFree() async throws {
    // Only this test, on the main thread, lets the capture's calls return: were the main thread in them, they would
    // return by their own limit alone.
    let (fixture, opening) = try await heldOpening()
    defer { fixture.cleanup() }
    #expect(!fixture.dictation.listening)
    opening.signal()
    try await fixture.until { fixture.dictation.listening }
    let closing = DispatchSemaphore(value: 0)
    fixture.capture.stopGate = closing
    var finished: Bool?
    Task { finished = await fixture.dictation.finish(why: "tap") }
    try await fixture.until { fixture.capture.stops == 1 }
    #expect(fixture.dictation.processing)
    #expect(finished == nil, "busy until the microphone is closed")
    closing.signal()
    try await fixture.until { finished != nil }
    #expect(finished == true)
    #expect(fixture.note.value == "typed spoken final")
    #expect(!fixture.capture.heldTooLong)
  }

  @MainActor
  @Test func listeningIsSaidOnlyOnceAudioArrives() async throws {
    let fixture = try DictationFixture()
    defer { fixture.cleanup() }
    fixture.capture.silent = true
    fixture.dictation.toggle(note: "") { fixture.note.value = $0 }
    try await fixture.until { fixture.events.last("dictation_start") != nil }
    #expect(fixture.dictation.starting)
    #expect(!fixture.dictation.listening)
    fixture.capture.send(Data([0, 0]))
    try await fixture.until { fixture.dictation.listening }
    #expect(!fixture.dictation.starting)
  }

  /// Signals a gate the main thread waits for with a limit. Not the shared pool: it runs nothing while other tests keep
  /// every core busy, and the limit then passes first (bug-tw61).
  private let gateQueue = DispatchQueue(label: "bugkit.tests.gate")

  /// A dictation whose microphone is held inside its opening until the gate is signalled.
  @MainActor
  private func heldOpening(
    stopWait: Double = 3, hostMicrophoneBusy: @escaping @MainActor () -> Bool = { false }
  ) async throws -> (DictationFixture, DispatchSemaphore) {
    let fixture = try DictationFixture(hostMicrophoneBusy: hostMicrophoneBusy, stopWait: stopWait)
    let gate = DispatchSemaphore(value: 0)
    fixture.capture.startGate = gate
    fixture.dictation.toggle(note: "typed") { fixture.note.value = $0 }
    try await fixture.until { fixture.capture.session == "dictation" }
    #expect(fixture.dictation.starting)
    return (fixture, gate)
  }

  @MainActor
  @Test func aStopWhileTheMicrophoneOpensLeavesNoneOpen() async throws {
    let (fixture, gate) = try await heldOpening()
    defer { fixture.cleanup() }
    gateQueue.asyncAfter(deadline: .now() + 0.2) { gate.signal() }
    fixture.dictation.stop(why: "call_started")
    // The next line of the app starts its call: nothing of dictation may be left.
    #expect(!fixture.dictation.busy)
    #expect(fixture.capture.session == "app")
    #expect(fixture.capture.mostOpen == 0)
    let stop = try #require(fixture.events.last("dictation_stop"))
    #expect(stop["why"] == .string("call_started"))
    guard case .int(let waited) = stop["ms_stop_wait"] else { Issue.record("the wait is not logged"); return }
    #expect(waited >= 150)
    #expect(stop["stop_wait_gave_up"] == nil)
    try await Task.sleep(for: .milliseconds(50))
    #expect(fixture.events.last("dictation_start") == nil)
    #expect(fixture.dictation.problem == nil)
  }

  @MainActor
  @Test func aFinishWhileTheMicrophoneOpensNeverHoldsTheMainThread() async throws {
    let (fixture, gate) = try await heldOpening()
    defer { fixture.cleanup() }
    var finished: Bool?
    Task { finished = await fixture.dictation.finish(why: "tap") }
    try await fixture.until { fixture.dictation.processing }
    #expect(!fixture.dictation.starting)
    #expect(finished == nil)
    gate.signal()
    try await fixture.until { finished != nil }
    #expect(!fixture.capture.heldTooLong)
    #expect(finished == false, "there was nothing to finish")
    #expect(!fixture.dictation.busy)
    #expect(fixture.capture.session == "app")
    #expect(fixture.capture.mostOpen == 0)
    #expect(fixture.dictation.problem == nil)
    #expect(fixture.events.all.filter { $0.0 == "dictation_stop" }.count == 1)
  }

  @MainActor
  @Test func anAppThatTakesTheMicrophoneWhileItOpensKeepsItsSession() async throws {
    // Without calling `stop`: the app's `microphoneBusy` alone says it.
    let host = HostRecording()
    let (fixture, gate) = try await heldOpening(hostMicrophoneBusy: { host.busy })
    defer { fixture.cleanup() }
    host.busy = true
    fixture.capture.session = "call"
    gate.signal()
    try await fixture.until { !fixture.dictation.busy }
    #expect(fixture.capture.session == "call")
    #expect(fixture.capture.openMicrophones == 0)
    #expect(!fixture.dictation.listening)
    #expect(fixture.dictation.problem == "The microphone is in use by this app")
    #expect(fixture.capture.mostOpen == 0, "the opening goes no further")
    #expect(fixture.events.last("dictation_stop")?["ms_first_audio"] == .null)
  }

  @MainActor
  @Test func aStopWaitsForARestoreStillUnderWay() async throws {
    // The dictation is finishing when the call starts: the late restore is over before the call sets its session.
    let fixture = try DictationFixture()
    defer { fixture.cleanup() }
    fixture.dictation.toggle(note: "") { fixture.note.value = $0 }
    try await fixture.until { fixture.dictation.listening }
    fixture.capture.stopTakes = 0.4
    Task { await fixture.dictation.finish(why: "tap") }
    try await fixture.until { fixture.dictation.processing }
    fixture.dictation.stop(why: "call_started")
    #expect(fixture.capture.session == "app")
    fixture.capture.session = "call"
    try await Task.sleep(for: .milliseconds(100))
    #expect(fixture.capture.session == "call")
    #expect(!fixture.dictation.busy)
  }

  @MainActor
  @Test func aStopGivesUpOnAnAudioCallThatNeverReturns() async throws {
    let (fixture, gate) = try await heldOpening(stopWait: 0.3)
    defer { fixture.cleanup() }
    let began = ProcessInfo.processInfo.systemUptime
    fixture.dictation.stop(why: "call_started")
    #expect(ProcessInfo.processInfo.systemUptime - began < 1.5)
    #expect(!fixture.dictation.busy)
    #expect(fixture.events.last("dictation_stop")?["stop_wait_gave_up"] == .bool(true))
    #expect(fixture.events.last("dictation_stop")?["ms_first_audio"] == .null)
    fixture.capture.session = "call"
    gate.signal()
    try await fixture.until { fixture.capture.restores > 0 }
    try await Task.sleep(for: .milliseconds(100))
    #expect(fixture.capture.session == "call", "the late restore leaves the call's session alone")
    #expect(fixture.capture.mostOpen == 0, "the late opening goes no further")
  }

  @MainActor
  @Test func aRestoreThatFinishesAfterTheStopGaveUpTouchesNothing() async throws {
    let fixture = try DictationFixture(stopWait: 0.3)
    defer { fixture.cleanup() }
    fixture.dictation.toggle(note: "") { fixture.note.value = $0 }
    try await fixture.until { fixture.dictation.listening }
    let gate = DispatchSemaphore(value: 0)
    fixture.capture.duringRestore = { gate.wait() }
    fixture.dictation.stop(why: "call_started")
    let stop = try #require(fixture.events.last("dictation_stop"))
    #expect(stop["stop_wait_gave_up"] == .bool(true))
    #expect(stop["ms_first_audio"] == nil, "audio came, so the log does not say that none did")
    fixture.capture.session = "call"
    gate.signal()
    try await Task.sleep(for: .milliseconds(200))
    #expect(fixture.capture.session == "call")
    #expect(fixture.capture.openMicrophones == 0)
  }

  @MainActor
  @Test func abandoningAnOpeningThatHangsWaitsForNothing() async throws {
    let (fixture, gate) = try await heldOpening()
    defer { fixture.cleanup() }
    let began = ProcessInfo.processInfo.systemUptime
    fixture.dictation.abandon(why: "call_started")
    #expect(ProcessInfo.processInfo.systemUptime - began < 1, "the main thread is not held")
    #expect(!fixture.dictation.busy)
    let stop = try #require(fixture.events.last("dictation_stop"))
    #expect(stop["why"] == .string("call_started"))
    #expect(stop["abandoned"] == .bool(true))
    #expect(stop["ms_first_audio"] == .null)
    fixture.capture.session = "call"
    gate.signal()
    try await fixture.until { fixture.capture.restores > 0 }
    try await Task.sleep(for: .milliseconds(100))
    #expect(fixture.capture.session == "call", "the late opening leaves the call's session alone")
    #expect(fixture.capture.mostOpen == 0, "the late opening goes no further")
    #expect(fixture.dictation.problem == nil)
  }

  @MainActor
  @Test func abandoningAClosingThatHangsKeepsTheWordsAndTheCallsSession() async throws {
    // The app asked it to finish, waited as long as it would, and starts its call.
    let fixture = try DictationFixture()
    defer { fixture.cleanup() }
    fixture.dictation.toggle(note: "typed") { fixture.note.value = $0 }
    try await fixture.until { fixture.dictation.listening }
    await fixture.provider.emit("spoken")
    try await fixture.until { fixture.note.value == "typed spoken" }
    let gate = DispatchSemaphore(value: 0)
    fixture.capture.stopGate = gate
    Task { await fixture.dictation.finish(why: "call_started") }
    try await fixture.until { fixture.capture.stops > 0 }
    let began = ProcessInfo.processInfo.systemUptime
    fixture.dictation.abandon(why: "call_started")
    #expect(ProcessInfo.processInfo.systemUptime - began < 1, "the main thread is not held")
    #expect(!fixture.dictation.busy)
    let stop = try #require(fixture.events.last("dictation_stop"))
    #expect(stop["ms_first_audio"] == nil, "audio came, so the log does not say that none did")
    fixture.capture.session = "call"
    gate.signal()
    try await fixture.until { fixture.capture.openMicrophones == 0 }
    try await Task.sleep(for: .milliseconds(100))
    #expect(fixture.capture.session == "call")
    #expect(fixture.note.value.hasPrefix("typed spoken"), "the words so far stay")
  }

  /// Lets the held call return and waits, on the main thread, until the audio queue asks whether the app holds the
  /// microphone: the answer can then only come after what the test does next.
  @MainActor
  private func holdUntilAsked(_ fixture: DictationFixture, _ gate: DispatchSemaphore) -> Bool {
    let asked = DispatchSemaphore(value: 0)
    let ask = fixture.capture.hostMicrophoneBusy
    fixture.capture.hostMicrophoneBusy = {
      asked.signal()
      return ask?() ?? false
    }
    gate.signal()
    return asked.wait(timeout: .now() + 10) == .success
  }

  @MainActor
  @Test(arguments: [false, true])
  func anAnswerThatComesAfterTheEndOpensNothing(abandons: Bool) async throws {
    let (fixture, gate) = try await heldOpening()
    defer { fixture.cleanup() }
    #expect(holdUntilAsked(fixture, gate))
    if abandons {
      fixture.dictation.abandon(why: "call_started")
    } else {
      fixture.dictation.stop(why: "call_started")
      #expect(fixture.capture.session == "app")
    }
    fixture.capture.session = "call"
    try await fixture.until { fixture.capture.restores > 0 }
    try await Task.sleep(for: .milliseconds(100))
    #expect(fixture.capture.session == "call")
    #expect(fixture.capture.mostOpen == 0)
  }

  @MainActor
  @Test(arguments: [false, true])
  func anEngineStillPreparingAtTheEndIsNeverStarted(abandons: Bool) async throws {
    let fixture = try DictationFixture(stopWait: 0.3)
    defer { fixture.cleanup() }
    let gate = DispatchSemaphore(value: 0)
    fixture.capture.prepareGate = gate
    fixture.dictation.toggle(note: "") { fixture.note.value = $0 }
    try await fixture.until { fixture.capture.preparing }
    #expect(fixture.capture.tapInstalled)
    if abandons {
      fixture.dictation.abandon(why: "call_started")
    } else {
      fixture.dictation.stop(why: "call_started")
      #expect(fixture.events.last("dictation_stop")?["stop_wait_gave_up"] == .bool(true))
    }
    fixture.capture.session = "call"
    gate.signal()
    try await fixture.until { fixture.capture.restores > 0 }
    try await Task.sleep(for: .milliseconds(100))
    #expect(fixture.capture.mostOpen == 0, "the engine is not started")
    #expect(!fixture.capture.tapInstalled, "the closing cleans up what was set up")
    #expect(fixture.capture.session == "call")
    #expect(!fixture.capture.heldTooLong)
  }

  @MainActor
  @Test func aRefreshPutsTheSessionBack() async throws {
    let fixture = try DictationFixture()
    defer { fixture.cleanup() }
    await fixture.dictation.refreshMicrophones()
    #expect(fixture.capture.activations == 1)
    #expect(fixture.capture.session == "app")
    #expect(fixture.dictation.microphones.count == 2)
    let gate = DispatchSemaphore(value: 0)
    fixture.capture.listGate = gate
    let refresh = Task { await fixture.dictation.refreshMicrophones() }
    try await fixture.until { fixture.capture.session == "listing" }
    gateQueue.asyncAfter(deadline: .now() + 0.2) { gate.signal() }
    fixture.dictation.stop(why: "call_started")
    #expect(fixture.capture.session == "app", "a stop waits for the listing to put it back")
    #expect(fixture.capture.activations == 1)
    await refresh.value
  }

  @MainActor
  @Test func aListingThatComesBackAfterAnAbandonTouchesNothing() async throws {
    let fixture = try DictationFixture()
    defer { fixture.cleanup() }
    let gate = DispatchSemaphore(value: 0)
    fixture.capture.listGate = gate
    let refresh = Task { await fixture.dictation.refreshMicrophones() }
    try await fixture.until { fixture.capture.session == "listing" }
    fixture.dictation.abandon(why: "call_started")
    #expect(!fixture.dictation.busy)
    fixture.capture.session = "call"
    gate.signal()
    await refresh.value
    #expect(fixture.capture.session == "call")
    #expect(fixture.capture.activations == 0)
    #expect(fixture.capture.mostOpen == 0)
    #expect(fixture.dictation.problem == nil)
  }

  @MainActor
  @Test func aListingThatGetsItsTurnAfterAnAbandonTouchesNothing() async throws {
    // The refresh looks at the app twice on the main actor, and after the second look hands its listing over at once.
    var looks = 0
    let fixture = try DictationFixture(hostMicrophoneBusy: {
      looks += 1; return false
    })
    defer { fixture.cleanup() }
    let gate = DispatchSemaphore(value: 0)
    defer { gate.signal() }
    _ = fixture.queue.run { gate.wait() }
    let refresh = Task { await fixture.dictation.refreshMicrophones() }
    try await fixture.until { looks == 2 }
    #expect(fixture.capture.lists == 0)
    fixture.dictation.abandon(why: "call_started")
    fixture.capture.session = "call"
    gate.signal()
    await refresh.value
    #expect(fixture.capture.lists == 1, "it did get its turn")
    #expect(fixture.capture.session == "call")
    #expect(fixture.capture.activations == 0)
    #expect(fixture.capture.mostOpen == 0)
  }

  @MainActor
  @Test func aListingLeavesTheSessionToAnAppThatTookTheMicrophone() async throws {
    let host = HostRecording()
    let fixture = try DictationFixture(hostMicrophoneBusy: { host.busy })
    defer { fixture.cleanup() }
    let gate = DispatchSemaphore(value: 0)
    fixture.capture.listGate = gate
    let refresh = Task { await fixture.dictation.refreshMicrophones() }
    try await fixture.until { fixture.capture.session == "listing" }
    host.busy = true
    fixture.capture.session = "call"
    gate.signal()
    await refresh.value
    #expect(fixture.capture.session == "call")
    #expect(fixture.capture.activations == 0)
    #expect(fixture.dictation.problem == nil)
    #expect(!fixture.dictation.busy)
  }

  @MainActor
  @Test(arguments: [false, true])
  func aFinishDuringTheClosingSaysWhetherTheWordsAreIn(recognizerFails: Bool) async throws {
    let fixture = try DictationFixture()
    defer { fixture.cleanup() }
    fixture.dictation.toggle(note: "typed") { fixture.note.value = $0 }
    try await fixture.until { fixture.dictation.listening }
    await fixture.provider.emit("spoken")
    try await fixture.until { fixture.note.value == "typed spoken" }
    let gate = DispatchSemaphore(value: 0)
    fixture.capture.stopGate = gate
    if recognizerFails { await fixture.provider.fail() } else { await fixture.provider.endByItself() }
    try await fixture.until { fixture.capture.stops > 0 }
    var asked = false
    var finished: Bool?
    Task {
      asked = true
      finished = await fixture.dictation.finish(why: "log_it")
    }
    try await fixture.until { asked }
    #expect(finished == nil, "the microphone is still closing")
    gate.signal()
    try await fixture.until { finished != nil }
    #expect(finished == !recognizerFails)
    #expect(fixture.events.last("dictation_stop")?["why"] == .string(recognizerFails ? "error" : "final"))
    #expect(fixture.note.value == "typed spoken")
  }

  @MainActor
  @Test func aDictationDroppedAfterTheNoSoundNoticeEndsAtOnce() async throws {
    let capture = TestDictationCapture()
    capture.silent = true
    let provider = TestNoteProvider()
    let events = LoggedEvents()
    let suite = "BugKit-dictation-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    var dictation: NoteDictation? = NoteDictation(
      logger: { name, fields in MainActor.assumeIsolated { events.all.append((name, fields)) } },
      providerFactory: { [provider] in provider }, capture: capture,
      permissions: DictationPermissions(speech: { true }, microphone: { true }),
      defaults: defaults, firstAudioWait: (.milliseconds(100), .seconds(60)), audioQueue: DictationAudioQueue())
    weak var dropped = dictation
    dictation?.toggle(note: "") { _ in }
    for _ in 0..<2_000 where dictation?.noSoundYet != true || events.last("dictation_start") == nil {
      try await Task.sleep(for: .milliseconds(5))
    }
    #expect(dictation?.noSoundYet == true)
    #expect(capture.openMicrophones == 1)
    dictation = nil
    #expect(dropped == nil, "waiting for the first audio does not keep it alive")
    #expect(capture.openMicrophones == 0)
    let stop = try #require(events.last("dictation_stop"))
    #expect(stop["why"] == .string("deinit"))
    #expect(stop["ms_first_audio"] == .null)
  }

  @MainActor
  @Test func anAppsObserverOnTheMainQueueCannotHangAStop() async throws {
    // `queue: .main` keeps the poster waiting for the main thread, which here waits for the poster.
    let name = Notification.Name("BugKit-test-route-\(UUID())")
    let observer = NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in }
    defer { NotificationCenter.default.removeObserver(observer) }
    let fixture = try DictationFixture(stopWait: 0.3)
    defer { fixture.cleanup() }
    fixture.dictation.toggle(note: "") { fixture.note.value = $0 }
    try await fixture.until { fixture.dictation.listening }
    fixture.capture.duringRestore = { NotificationCenter.default.post(name: name, object: nil) }
    let began = ProcessInfo.processInfo.systemUptime
    fixture.dictation.stop(why: "call_started")
    #expect(ProcessInfo.processInfo.systemUptime - began < 1.5)
    #expect(fixture.events.last("dictation_stop")?["stop_wait_gave_up"] == .bool(true))
    fixture.capture.session = "call"
    try await Task.sleep(for: .milliseconds(200))
    #expect(fixture.capture.session == "call")
  }

  @MainActor
  @Test func stoppingAndStartingQuicklyEndsInOneOpenMicrophone() async throws {
    let fixture = try DictationFixture()
    defer { fixture.cleanup() }
    fixture.capture.startTakes = 0.1; fixture.capture.stopTakes = 0.1
    fixture.dictation.toggle(note: "") { fixture.note.value = $0 }
    try await fixture.until { fixture.capture.session == "dictation" }
    fixture.dictation.stop(why: "tap")
    fixture.dictation.toggle(note: "") { fixture.note.value = $0 }
    try await fixture.until { fixture.dictation.listening }
    #expect(await fixture.dictation.finish(why: "tap"))
    fixture.dictation.toggle(note: "") { fixture.note.value = $0 }
    try await fixture.until { fixture.dictation.listening }
    #expect(fixture.capture.openMicrophones == 1)
    #expect(fixture.capture.mostOpen == 1)
    #expect(fixture.capture.session == "dictation")
  }

  @MainActor
  @Test func theProviderIsMadeAtEachStartSoAChangedWordListReachesTheNextDictation() async throws {
    let list = NoteValue()
    list.value = "Zorvane"
    var made: [String] = []
    let fixture = try DictationFixture(providerFactory: {
      MainActor.assumeIsolated { made.append(list.value) }
      return TestNoteProvider()
    })
    defer { fixture.cleanup() }
    #expect(made.isEmpty, "nothing is read before a dictation starts")
    fixture.dictation.toggle(note: "") { fixture.note.value = $0 }
    #expect(made == ["Zorvane"], "read as the dictation starts")
    try await fixture.until { fixture.dictation.listening }
    list.value = "Quillimar"
    #expect(made == ["Zorvane"], "a change waits for the next dictation")
    fixture.dictation.stop(why: "test")
    try await fixture.until { !fixture.dictation.busy }
    fixture.dictation.toggle(note: "") { fixture.note.value = $0 }
    #expect(made == ["Zorvane", "Quillimar"])
  }

  @MainActor
  @Test func everythingHeardWhileTheScreenStillSaidStartingIsSent() async throws {
    let provider = BufferedAudioProvider()
    let fixture = try DictationFixture(providerFactory: { provider })
    defer { fixture.cleanup(); Task { await provider.release() } }
    fixture.capture.silent = true
    fixture.dictation.toggle(note: "") { fixture.note.value = $0 }
    try await fixture.until { fixture.events.last("dictation_start") != nil }
    await provider.releaseAudio()
    for piece in 1...5 { fixture.capture.send(Data([UInt8(piece), 0])) }
    for _ in 0..<2_000 where await provider.sent.count < 5 { try await Task.sleep(for: .milliseconds(5)) }
    #expect(await provider.sent == (1...5).map { Data([UInt8($0), 0]) })
    #expect(fixture.dictation.listening)
  }

  @MainActor
  @Test func aSilentMicrophoneIsSaidThenEndsAsAFailedStart() async throws {
    let fixture = try DictationFixture(firstAudioWait: (.milliseconds(150), .seconds(4)))
    defer { fixture.cleanup() }
    fixture.capture.silent = true
    fixture.dictation.toggle(note: "typed") { fixture.note.value = $0 }
    try await fixture.until { fixture.events.last("dictation_start") != nil }
    try await fixture.waits.pass(.milliseconds(150))
    try await fixture.until { fixture.dictation.noSoundYet }
    #expect(fixture.dictation.starting, "it goes on trying")
    #expect(fixture.dictation.problem == nil)
    try await fixture.until { !fixture.dictation.silentState.isEmpty }
    try await fixture.waits.pass(.milliseconds(3850))
    try await fixture.until { !fixture.dictation.busy }
    #expect(!fixture.dictation.noSoundYet)
    #expect(fixture.dictation.problem == "No sound came from the microphone. Your note is still here.")
    let state = fixture.dictation.problemState
    #expect(state["where"] == .string("start"))
    #expect(state["stage"] == .string("first_audio"))
    #expect(state["waited_ms"] == .int(4000))
    #expect(state["route_in"] == .string("MicrophoneBuiltIn"))
    #expect(fixture.events.last("dictation_stop")?["why"] == .string("no_audio"))
    #expect(fixture.events.last("dictation_stop")?["ms_first_audio"] == .null)
    #expect(fixture.capture.session == "app")
    #expect(fixture.capture.openMicrophones == 0)
  }

  @MainActor
  @Test func soundAfterTheNoticeIsSimplyListening() async throws {
    let fixture = try DictationFixture(firstAudioWait: (.milliseconds(100), .seconds(4)))
    defer { fixture.cleanup() }
    fixture.capture.silent = true
    fixture.dictation.toggle(note: "") { fixture.note.value = $0 }
    try await fixture.until { fixture.events.last("dictation_start") != nil }
    try await fixture.waits.pass(.milliseconds(100))
    try await fixture.until { fixture.dictation.noSoundYet }
    fixture.capture.send(Data([0, 0]))
    try await fixture.until { fixture.dictation.listening }
    #expect(!fixture.dictation.noSoundYet)
    try await fixture.waits.pass(.milliseconds(3900))
    #expect(fixture.dictation.listening, "the start's limit no longer counts")
    #expect(fixture.dictation.problem == nil)
  }

  @MainActor
  @Test func anOpeningThatNeverReturnsAlsoEndsAsAFailedStart() async throws {
    let (fixture, gate) = try await heldOpening()
    defer { fixture.cleanup() }
    try await fixture.waits.pass(.seconds(5))
    try await fixture.waits.pass(.seconds(10))
    try await fixture.until { fixture.dictation.problem != nil }
    #expect(fixture.dictation.problemState["stage"] == .string("capture"))
    #expect(!fixture.dictation.starting)
    #expect(fixture.dictation.busy, "its microphone is not closed yet")
    gate.signal()
    try await fixture.until { !fixture.dictation.busy }
    #expect(fixture.capture.session == "app")
    #expect(fixture.capture.mostOpen == 0)
  }

  @MainActor
  @Test func aTapWhileStartingStopsIt() async throws {
    let fixture = try DictationFixture()
    defer { fixture.cleanup() }
    fixture.capture.silent = true
    fixture.dictation.toggle(note: "typed") { fixture.note.value = $0 }
    try await fixture.until { fixture.events.last("dictation_start") != nil }
    fixture.dictation.toggle(note: "typed") { fixture.note.value = $0 }
    try await fixture.until { !fixture.dictation.busy }
    #expect(fixture.capture.openMicrophones == 0)
    #expect(fixture.dictation.problem == nil)
    #expect(fixture.events.last("dictation_stop")?["why"] == .string("tap"))
  }

  @MainActor
  @Test func anInterruptionBeforeTheFirstAudioIsNotLost() async throws {
    let fixture = try DictationFixture()
    defer { fixture.cleanup() }
    fixture.capture.silent = true
    fixture.dictation.toggle(note: "typed") { fixture.note.value = $0 }
    try await fixture.until { fixture.events.last("dictation_start") != nil }
    fixture.capture.interrupt(type: 1, reason: 0, wasSuspended: false)
    try await fixture.until { !fixture.dictation.busy }
    #expect(fixture.dictation.notice == NoteDictation.micTakenNotice)
    #expect(fixture.dictation.problem == nil)
  }

  @MainActor
  @Test func theScreenShowsStartingBeforeTheMicrophoneOpens() async throws {
    var showing = false
    let screen = AsyncStream<Void>.makeStream()
    let fixture = try DictationFixture(drawn: {
      showing = true; for await _ in screen.stream {}
    })
    defer { fixture.cleanup() }
    fixture.dictation.toggle(note: "") { fixture.note.value = $0 }
    try await fixture.until { showing }
    for _ in 0..<2_000 where await fixture.provider.starts == 0 { try await Task.sleep(for: .milliseconds(5)) }
    try await Task.sleep(for: .milliseconds(100))
    #expect(fixture.dictation.starting)
    #expect(fixture.capture.starts == 0)
    screen.continuation.finish()
    try await fixture.until { fixture.dictation.listening }
  }

  @MainActor
  private final class DictationFixture {
    let capture = TestDictationCapture()
    private let providers = FreshProviders()
    var provider: TestNoteProvider { providers.latest }
    var nextProvider: TestNoteProvider { providers.next }
    let note = NoteValue()
    let permissions = PermissionCounts()
    let events = LoggedEvents()
    let defaults: UserDefaults
    let suite: String
    let queue: DictationAudioQueue
    let dictation: NoteDictation
    let busySignal = BugKitBusy()
    let waits = HeldWaits()
    init(
      microphone: (@MainActor () async -> Bool)? = nil,
      hostMicrophoneBusy: @escaping @MainActor () -> Bool = { false },
      hostAcquireMicrophone: (@MainActor () -> Bool)? = nil,
      hostReleaseMicrophone: (@MainActor () -> Void)? = nil,
      finishCap: Duration = .seconds(10),
      firstAudioWait: (notice: Duration, limit: Duration) = (.seconds(5), .seconds(15)),
      stopWait: Double = 3,
      drawn: @escaping @MainActor () async -> Void = {},
      providerFactory: (@MainActor @Sendable () -> any BugDictationProvider)? = nil
    ) throws {
      suite = "BugKit-dictation-\(UUID())"
      defaults = try #require(UserDefaults(suiteName: suite))
      let counts = permissions
      let events = events
      queue = DictationAudioQueue(waitLimit: stopWait)
      dictation = NoteDictation(
        logger: { name, fields in MainActor.assumeIsolated { events.all.append((name, fields)) } },
        providerFactory: providerFactory ?? { [providers] in providers.take() }, capture: capture,
        permissions: DictationPermissions(
          speech: {
            counts.speech += 1; return true
          },
          microphone: {
            counts.microphone += 1; return await microphone?() ?? true
          },
          speechStatus: { "authorized" }),
        defaults: defaults, hostMicrophoneBusy: hostMicrophoneBusy, hostAcquireMicrophone: hostAcquireMicrophone,
        hostReleaseMicrophone: hostReleaseMicrophone, finishCap: finishCap, firstAudioWait: firstAudioWait,
        sleep: waits.sleep, audioQueue: queue, drawn: drawn, busySignal: busySignal)
    }
    func until(_ predicate: @MainActor () -> Bool) async throws {
      for _ in 0..<2_000 {
        if predicate() { return }
        try await Task.sleep(for: .milliseconds(5))
      }
      Issue.record("dictation did not reach expected state")
      throw TestNoteError.failed
    }
    func cleanup() {
      dictation.stop(why: "test_closed"); waits.passAll(); defaults.removePersistentDomain(forName: suite)
    }
  }

  /// Holds each wait for the first audio until the test lets it pass (bug-tw61): on GitHub's runner other tests hold the
  /// main thread for seconds, longer than any real limit a test could race. A cancelled wait stays held too, so a limit
  /// that should no longer count gets its chance to end the dictation.
  @MainActor private final class HeldWaits {
    private var held: [(duration: Duration, wait: CheckedContinuation<Void, Never>)] = []
    func sleep(_ duration: Duration) async {
      await withCheckedContinuation { held.append((duration, $0)) }
    }
    /// Returns once what waited has gone on: it is queued on the main actor before this is.
    func pass(_ duration: Duration) async throws {
      for _ in 0..<2_000 where !held.contains(where: { $0.duration == duration }) {
        try await Task.sleep(for: .milliseconds(5))
      }
      let index = try #require(held.firstIndex { $0.duration == duration }, "nothing waits \(duration)")
      held.remove(at: index).wait.resume()
      await Task.yield()
    }
    func passAll() { while let next = held.popLast() { next.wait.resume() } }
  }

  @MainActor private final class NoteValue { var value = "" }
  @MainActor private final class LoggedEvents {
    var all: [(String, [String: JSONValue])] = []
    func last(_ name: String) -> [String: JSONValue]? { all.last { $0.0 == name }?.1 }
  }
  @MainActor private final class HostRecording { var busy = false }
  /// bug-9s9: an app's microphone floor, counting what the dictation takes and hands back.
  @MainActor private final class HostFloor {
    var takes = 0, releases = 0
    var busyAtRelease: Bool?
    var restoresAtRelease: Int?
    func take() -> Bool { takes += 1; return true }
    func release() { releases += 1 }
  }
  @MainActor private final class PermissionCounts { var speech = 0; var microphone = 0 }
  @MainActor private final class MicrophonePermissionGate {
    var waiting = false
    private var continuation: CheckedContinuation<Bool, Never>?
    func wait() async -> Bool { waiting = true; return await withCheckedContinuation { continuation = $0 } }
    func release() { continuation?.resume(returning: true); continuation = nil }
  }

  /// Called on the audio queue, and read by a test once what it started has settled. Its session is the phone's: `app`
  /// until dictation opens it, and put back as the system's is, step by step.
  private final class TestDictationCapture: DictationCapture, @unchecked Sendable {
    var onFailure: (@MainActor (String, [String: JSONValue]) -> Void)?
    var hostMicrophoneBusy: (@Sendable () -> Bool)?
    var onInterruption: (@MainActor (DictationInterruptionEvent) -> Void)?
    var currentInputID: String? { preferred ?? "built-in" }
    var inputs = [
      BugMicrophone(id: "built-in", name: "iPhone Microphone", kind: "builtInMic"),
      BugMicrophone(id: "usb", name: "USB Microphone", kind: "usbAudio"),
    ]
    var preferred: String?
    var starts = 0, restores = 0, lists = 0
    /// How long opening and closing block their thread, as a Bluetooth route does.
    var startTakes = 0.0, stopTakes = 0.0
    /// Opens without a first piece of audio.
    var silent = false
    /// While set, opening or closing does not return until the test signals it, or for 20 s.
    var startGate: DispatchSemaphore?, stopGate: DispatchSemaphore?, listGate: DispatchSemaphore?
    var prepareGate: DispatchSemaphore?
    private(set) var preparing = false, tapInstalled = false
    private(set) var heldTooLong = false
    private func hold(_ gate: DispatchSemaphore?) {
      if let gate, gate.wait(timeout: .now() + 20) == .timedOut { heldTooLong = true }
    }
    /// Runs inside the restore's audio call, as the system posting a notification from it would.
    var duringRestore: (@Sendable () -> Void)?
    var session = "app"
    var openMicrophones = 0, mostOpen = 0
    var startError: Error?
    var failureStateOnStartError: [String: JSONValue] = [:]
    private(set) var startFailureState: [String: JSONValue] = [:]
    private(set) var laps = DictationLaps()
    private var audio: AsyncStream<Data>.Continuation?
    /// Times a listing activated the session.
    private(set) var activations = 0
    func availableMicrophones(turn: DictationTurn) throws -> [BugMicrophone] {
      lists += 1
      var configured = false
      defer { if configured, hostMicrophoneBusy?() != true { try? turn.puttingBack { session = "app" } } }
      try turn.opening(hostBusy: hostMicrophoneBusy) {
        session = "listing"; configured = true
        hold(listGate)
      }
      try turn.opening(hostBusy: hostMicrophoneBusy) { activations += 1 }
      return inputs
    }
    var audioState: [String: JSONValue] { ["route_in": "MicrophoneBuiltIn"] }
    private var turn: DictationTurn?
    private var saved = false
    func start(preferredInputID: String?, turn: DictationTurn) throws -> AsyncStream<Data> {
      self.turn = turn
      starts += 1; preferred = preferredInputID; startFailureState = [:]
      // As the system's: a preferred input the session no longer offers can't be started on.
      if let preferredInputID, !inputs.contains(where: { $0.id == preferredInputID }) {
        startFailureState = ["capture_error": "microphone_unavailable"]
        throw DictationCaptureError.microphoneUnavailable
      }
      if let startError { startFailureState = failureStateOnStartError; throw startError }
      let (stream, continuation) = AsyncStream<Data>.makeStream()
      try turn.opening(hostBusy: hostMicrophoneBusy) {
        session = "dictation"; saved = true
        if startTakes > 0 { Thread.sleep(forTimeInterval: startTakes) }
        hold(startGate)
      }
      try turn.opening(hostBusy: hostMicrophoneBusy) {
        try turn.startingEngine(
          installTap: { tapInstalled = true },
          prepare: {
            preparing = true
            hold(prepareGate)
          },
          start: {
            openMicrophones += 1; mostOpen = max(mostOpen, openMicrophones)
          })
      }
      turn.hold(continuation)
      audio = continuation
      laps = DictationLaps()
      laps.add(.activate, seconds: 1.25); laps.add(.engine, seconds: 0.04)
      laps.opened(at: 10)
      if !silent { send(Data([0, 0])) }
      return stream
    }
    var stops = 0
    func stop() {
      stops += 1; tapInstalled = false
      if audio != nil {
        laps.add(.engineStop, seconds: 0.2)
        hold(stopGate)
        if stopTakes > 0 { Thread.sleep(forTimeInterval: stopTakes) }
        openMicrophones -= 1
      }
      audio?.finish(); audio = nil
    }
    @MainActor func interrupt(type: UInt?, reason: UInt?, wasSuspended: Bool?) {
      onInterruption?(
        DictationInterruptionEvent(
          sinceStart: 1, type: type, reason: reason, options: nil, wasSuspended: wasSuspended))
    }
    func restore() {
      restores += 1
      // As the system's: it doesn't see that the session has become the app's; only the turn can say so.
      guard saved, let turn else { return }
      saved = false
      guard hostMicrophoneBusy?() != true else { return }
      duringRestore?()
      try? turn.puttingBack { session = "app" }
    }
    func send(_ data: Data) {
      turn?.hearAudio(); laps.firstAudio(at: 10.25)
      audio?.yield(data)
    }
  }

  private enum TestNoteError: Error { case failed }

  /// One provider per dictation, as `BugDictationProvider` asks of an app (bug-jici): an ended dictation cancels its
  /// provider in a task of its own, which on a busy Mac can run after the next dictation has started.
  @MainActor private final class FreshProviders {
    private(set) var next = TestNoteProvider()
    private var taken: TestNoteProvider?
    /// The one the latest dictation got; before the first dictation, the one it will get.
    var latest: TestNoteProvider { taken ?? next }
    func take() -> TestNoteProvider {
      let provider = next
      taken = provider; next = TestNoteProvider()
      return provider
    }
  }

  private actor TestNoteProvider: BugDictationProvider {
    nonisolated let name = "Test server"
    nonisolated let requiresSpeechAuthorization = false
    private var results: AsyncThrowingStream<String, Error>.Continuation?
    private(set) var starts = 0
    private(set) var cancellations = 0
    private var startGate: (@Sendable () async -> Void)?
    private var join = DictationJoin(typed: "")
    private var finalRecognition: (String, Double, Double)?
    func holdStart(_ gate: @escaping @Sendable () async -> Void) { startGate = gate }
    private var failStart = false
    func failNextStart() { failStart = true }
    func start() async throws -> AsyncThrowingStream<String, Error> {
      starts += 1
      if failStart { failStart = false; throw TestNoteError.failed }
      await startGate?()
      let (stream, continuation) = AsyncThrowingStream<String, Error>.makeStream()
      results = continuation; return stream
    }
    func appendAudio(_ pcm16: Data) async throws {}
    func emit(_ text: String) { results?.yield(text) }
    func endByItself() { results?.finish(); results = nil }
    func emitRecognition(_ text: String, firstStart: Double, lastEnd: Double) {
      join.update(text: text, firstStart: firstStart, lastEnd: lastEnd)
      results?.yield(join.note)
    }
    func setFinalRecognition(_ text: String, firstStart: Double, lastEnd: Double) {
      finalRecognition = (text, firstStart, lastEnd)
    }
    func fail() { results?.finish(throwing: TestNoteError.failed); results = nil }
    var finishError: Error?
    private var failsRecognitionOnFinish = false
    func failOnFinish() { failsRecognitionOnFinish = true }
    func failFinish() { finishError = TestNoteError.failed }
    func finish() async throws {
      if let finishError { throw finishError }
      if failsRecognitionOnFinish { fail(); return }
      if let (text, start, end) = finalRecognition {
        join.update(text: text, firstStart: start, lastEnd: end, isFinal: true)
        results?.yield(join.note)
      } else {
        results?.yield("spoken final")
      }
      results?.finish(); results = nil
    }
    func cancel() async { cancellations += 1; results?.finish(); results = nil }
  }

  // MARK: - bug-gabe: words already received reach the note before a failed dictation ends

  /// Runs `body` while the main thread is held, and lets it go shortly after: what `body` hands over is waiting, and
  /// whatever its caller does next (a throw) has happened, before anything runs on the main actor.
  private func withMainBusy(_ body: () async -> Void) async {
    let held = AsyncStream<Void>.makeStream()
    let release = DispatchSemaphore(value: 0)
    DispatchQueue.main.async {
      held.continuation.finish()
      if release.wait(timeout: .now() + .seconds(4)) == .timedOut {
        Issue.record("main thread was not released")
      }
    }
    defer { gateQueue.asyncAfter(deadline: .now() + .milliseconds(30)) { release.signal() } }
    for await _ in held.stream {}
    await body()
  }

  /// Deepgram's socket, failing right after two finals the provider has already handed on.
  private actor FailingSocket: DictationSocket {
    enum Failure: CaseIterable { case closeStreamSend, audioSend, errorReply, dropAtStop }
    let failure: Failure
    private var queue: [Result<URLSessionWebSocketTask.Message, Error>] = []
    private var waiter: CheckedContinuation<URLSessionWebSocketTask.Message, Error>?
    private var receives = 0
    private var chunks = 0
    init(_ failure: Failure) { self.failure = failure }
    func open() async throws {}
    func say(_ words: String, at start: Double) {
      push(
        .success(
          .string(
            #"{"type":"Results","start":\#(start),"is_final":true,"channel":{"alternatives":[{"transcript":"\#(words)"}]}}"#
          )))
    }
    private func push(_ value: Result<URLSessionWebSocketTask.Message, Error>) {
      if let waiter { self.waiter = nil; waiter.resume(with: value) } else { queue.append(value) }
    }
    private func handOverTheLastWords() async {
      await withMainBusy {
        for (start, words) in [(1.0, "more"), (2.0, "last")] {
          let before = receives
          say(words, at: start)
          // The provider asks for the next message once it has passed this one on.
          let deadline = ContinuousClock.now + .seconds(1)
          while receives == before, ContinuousClock.now < deadline { await Task.yield() }
          guard receives > before else {
            Issue.record("provider did not receive the next message")
            return
          }
        }
      }
    }
    func send(_ message: URLSessionWebSocketTask.Message) async throws {
      if case .data = message {
        chunks += 1
        guard failure == .audioSend, chunks == 2 else { return }
        await handOverTheLastWords()
        throw URLError(.networkConnectionLost)
      }
      await handOverTheLastWords()
      switch failure {
      case .errorReply: push(.success(.string(#"{"type":"Error"}"#)))
      case .dropAtStop: push(.failure(URLError(.networkConnectionLost)))
      case .closeStreamSend, .audioSend: throw URLError(.networkConnectionLost)
      }
    }
    func receive() async throws -> URLSessionWebSocketTask.Message {
      receives += 1
      if !queue.isEmpty { return try queue.removeFirst().get() }
      return try await withCheckedThrowingContinuation { waiter = $0 }
    }
    func close() async { waiter?.resume(throwing: CancellationError()); waiter = nil }
  }

  /// A service at its worst: each step does what the test says, and `late` speaks whenever the test likes.
  private actor AwkwardProvider: BugDictationProvider {
    enum Stop { case timesOut, neverReturns, returnsWhenCancelled }
    nonisolated let name = "Awkward"
    nonisolated let requiresSpeechAuthorization = false
    private let stop: Stop
    private let cancelHangs: Bool
    private let cancelError: Error?
    private var results: AsyncThrowingStream<String, Error>.Continuation?
    private var hung: [CheckedContinuation<Void, Never>] = []
    private var chunks = 0
    private(set) var cancellations = 0
    private(set) var waitingToFinish = false
    private(set) var finished = false
    init(stop: Stop = .timesOut, cancelHangs: Bool = false, cancelError: Error? = nil) {
      self.stop = stop; self.cancelHangs = cancelHangs; self.cancelError = cancelError
    }
    func start() async throws -> AsyncThrowingStream<String, Error> {
      let (stream, continuation) = AsyncThrowingStream<String, Error>.makeStream()
      results = continuation; return stream
    }
    func say(_ text: String) { results?.yield(text) }
    func fail() { results?.finish(throwing: TestNoteError.failed) }
    func appendAudio(_ pcm16: Data) async throws {
      chunks += 1
      if chunks == 2 { throw TestNoteError.failed }
    }
    func finish() async throws {
      await withMainBusy {
        say("more"); say("more last")
        // Longer than the test's cap on a stop, so that has passed too when the main thread is free again.
        if stop != .timesOut { try? await Task.sleep(for: .milliseconds(120)) }
      }
      if stop != .timesOut {
        waitingToFinish = true
        await withCheckedContinuation { hung.append($0) }
      }
      finished = true
      if stop == .returnsWhenCancelled { return }
      // Deepgram's and Apple's own time limit: the stream is closed, then the stop fails.
      results?.finish(); results = nil
      throw DictationProviderError.finishTimedOut
    }
    func cancel() async {
      cancellations += 1
      if cancelHangs { return await withCheckedContinuation { hung.append($0) } }
      results?.finish(throwing: cancelError); results = nil
      if stop == .returnsWhenCancelled { letGo() }
    }
    func letGo() { hung.forEach { $0.resume() }; hung = [] }
  }

  private actor BufferedAudioProvider: BugDictationProvider {
    nonisolated let name = "Buffered audio"
    nonisolated let requiresSpeechAuthorization = false
    private let audioGate = AsyncStream<Void>.makeStream()
    private let finishGate = AsyncStream<Void>.makeStream()
    private let cancelGate = AsyncStream<Void>.makeStream()
    private let failsSend: Bool
    private var results: AsyncThrowingStream<String, Error>.Continuation?
    private(set) var sent: [Data] = []
    private(set) var finishing = false

    init(failsSend: Bool = false) { self.failsSend = failsSend }
    func start() async throws -> AsyncThrowingStream<String, Error> {
      let (stream, continuation) = AsyncThrowingStream<String, Error>.makeStream()
      results = continuation
      return stream
    }
    func appendAudio(_ pcm16: Data) async throws {
      sent.append(pcm16)
      if sent.count == 1 {
        for await _ in audioGate.stream {}
        if failsSend { throw TestNoteError.failed }
      }
    }
    func failRecognition() { results?.finish(throwing: TestNoteError.failed) }
    func finish() async throws {
      finishing = true
      for await _ in finishGate.stream {}
      results?.yield("final words")
      results?.finish()
    }
    func cancel() async {
      for await _ in cancelGate.stream {}
      results?.finish()
    }
    func releaseAudio() { audioGate.continuation.finish() }
    func releaseEnd() {
      finishGate.continuation.finish()
      cancelGate.continuation.finish()
    }
    func release() { releaseAudio(); releaseEnd() }
  }

  @Suite(.serialized)
  struct DictationDrainTests {
    @MainActor
    @Test(arguments: FailingSocket.Failure.allCases)
    fileprivate func wordsAlreadyReceivedReachTheNoteWhenDeepgramFails(_ failure: FailingSocket.Failure) async throws {
      let socket = FailingSocket(failure)
      let fixture = try DictationFixture(providerFactory: {
        DeepgramDictationProvider(credential: { .apiKey("test-only") }, socketFactory: { _, _ in socket })
      })
      defer { fixture.cleanup() }
      fixture.dictation.toggle(note: "typed") { fixture.note.value = $0 }
      try await fixture.until { fixture.dictation.listening }
      await socket.say("first", at: 0)
      try await fixture.until { fixture.note.value == "typed first" }
      if failure == .audioSend {
        fixture.capture.send(Data([0, 0]))
        try await fixture.until { !fixture.dictation.busy }
      } else {
        #expect(await fixture.dictation.finish(why: "log_it") == false)
      }
      #expect(fixture.note.value == "typed first more last")
      #expect(!fixture.dictation.busy)
      let wants: (String, String) =
        switch failure {
        case .closeStreamSend: ("Speech recognition could not finish. Your note is still here.", "finish")
        case .audioSend: ("Speech recognition stopped receiving audio", "audio_send")
        case .errorReply, .dropAtStop: ("The speech service stopped unexpectedly", "recognizer")
        }
      #expect(fixture.dictation.problem == wants.0)
      #expect(fixture.dictation.problemState["where"] == .string(wants.1))
      #expect(fixture.events.all.first { $0.0 == "dictation_error" }?.1["where"] == .string(wants.1))
      #expect(fixture.events.all.filter { $0.0 == "dictation_stop" }.count == 1)
    }

    @MainActor
    @Test func wordsAlreadyReceivedReachTheNoteWhenTheStopTimesOut() async throws {
      let provider = AwkwardProvider()
      let fixture = try DictationFixture(providerFactory: { provider })
      defer { fixture.cleanup() }
      fixture.dictation.toggle(note: "typed") { fixture.note.value = $0 }
      try await fixture.until { fixture.dictation.listening }
      #expect(await fixture.dictation.finish(why: "log_it") == false)
      #expect(fixture.note.value == "typed more last")
      #expect(fixture.dictation.problem == "Speech recognition could not finish. Your note is still here.")
      #expect(!fixture.dictation.busy)
    }

    @MainActor
    @Test func aStuckProviderCannotHoldTheNoteOpen() async throws {
      let old = AwkwardProvider(stop: .neverReturns, cancelHangs: true), new = TestNoteProvider()
      var providers: [any BugDictationProvider] = [old, new]
      let floor = HostFloor()
      let fixture = try DictationFixture(
        hostAcquireMicrophone: floor.take, hostReleaseMicrophone: floor.release,
        finishCap: .milliseconds(250), providerFactory: { providers.removeFirst() })
      defer { fixture.cleanup(); Task { await old.letGo() } }
      fixture.dictation.toggle(note: "typed") { fixture.note.value = $0 }
      try await fixture.until { fixture.dictation.listening }
      let clock = ContinuousClock(), began = clock.now
      var first: Bool?, joined: Bool?
      Task { first = await fixture.dictation.finish(why: "log_it") }
      try await fixture.until { fixture.dictation.processing }
      Task { joined = await fixture.dictation.finish(why: "tap") }
      try await fixture.until { first != nil && joined != nil }
      #expect(first == false && joined == false)
      #expect(clock.now - began < .seconds(3))
      #expect(!fixture.dictation.busy)
      #expect(await old.waitingToFinish)
      #expect(await old.finished == false)
      #expect(await old.cancellations == 1)
      #expect(fixture.note.value == "typed more last")
      #expect(fixture.dictation.problem == "Speech recognition took too long. Your note is still here.")
      #expect(fixture.dictation.problemState["where"] == .string("finish_timeout"))
      #expect(fixture.dictation.notice == nil)
      #expect(fixture.events.all.filter { $0.0 == "dictation_stop" }.count == 1)
      #expect(floor.releases == 1)

      fixture.dictation.toggle(note: fixture.note.value) { fixture.note.value = $0 }
      try await fixture.until { fixture.dictation.listening }
      await old.say("late")
      await old.letGo()
      for _ in 0..<200 {
        if await old.finished { break }
        try await Task.sleep(for: .milliseconds(5))
      }
      #expect(await old.finished)
      #expect(fixture.note.value == "typed more last")
      await new.emit("mine")
      try await fixture.until { fixture.note.value == "typed more last mine" }
      #expect(fixture.dictation.listening)
      #expect(
        fixture.dictation.problem == nil && fixture.dictation.problemState.isEmpty && fixture.dictation.notice == nil)
      #expect(fixture.events.all.filter { $0.0 == "dictation_stop" }.count == 1)
      #expect(fixture.events.all.filter { $0.0 == "dictation_error" }.count == 1)
      #expect(await fixture.dictation.finish(why: "log_it"))
      #expect(fixture.note.value == "typed more last spoken final")
      #expect(fixture.events.all.filter { $0.0 == "dictation_stop" }.count == 2)
      #expect(floor.releases == 2)
    }

    @MainActor
    @Test func aStopThatReturnsAfterItTookTooLongIsStillAFailure() async throws {
      let provider = AwkwardProvider(stop: .returnsWhenCancelled)
      let fixture = try DictationFixture(finishCap: .milliseconds(80), providerFactory: { provider })
      defer { fixture.cleanup() }
      fixture.dictation.toggle(note: "typed") { fixture.note.value = $0 }
      try await fixture.until { fixture.dictation.listening }
      #expect(await fixture.dictation.finish(why: "log_it") == false)
      #expect(!fixture.dictation.busy)
      #expect(fixture.note.value == "typed more last")
      #expect(fixture.dictation.problemState["where"] == .string("finish_timeout"))
      #expect(fixture.events.last("dictation_stop")?["why"] == .string("timeout"))
    }

    @MainActor
    @Test func theFirstFailureIsTheOneShown() async throws {
      // Ending the service after a failed send makes its stream fail too: that is a consequence, not the news.
      let provider = AwkwardProvider(cancelError: URLError(.cancelled))
      let fixture = try DictationFixture(providerFactory: { provider })
      defer { fixture.cleanup() }
      fixture.dictation.toggle(note: "typed") { fixture.note.value = $0 }
      try await fixture.until { fixture.dictation.listening }
      fixture.capture.send(Data([0, 0]))
      try await fixture.until { !fixture.dictation.busy }
      #expect(fixture.dictation.problem == "Speech recognition stopped receiving audio")
      #expect(fixture.dictation.problemState["where"] == .string("audio_send"))
      let errors = fixture.events.all.filter { $0.0 == "dictation_error" }.map { $0.1 }
      #expect(errors.map { $0["where"] } == [.string("audio_send"), .string("recognizer")])
      #expect(errors.last?["message"] == .string("The speech service stopped unexpectedly"))
      #expect(await provider.cancellations == 1)
    }

    @MainActor
    @Test func captureLossKeepsItsProblemWhenFinishFails() async throws {
      var allowMicrophone = true
      let fixture = try DictationFixture(microphone: { allowMicrophone })
      defer { fixture.cleanup() }
      fixture.dictation.toggle(note: "typed") { fixture.note.value = $0 }
      try await fixture.until { fixture.dictation.listening }
      await fixture.provider.failFinish()
      fixture.capture.interrupt(type: 1, reason: 4, wasSuspended: false)
      let original = fixture.dictation.problemState
      #expect(await fixture.dictation.finish(why: "log_it") == false)
      #expect(fixture.dictation.problem == "The microphone was interrupted. Your note is still here.")
      #expect(fixture.dictation.problemState == original)
      let errors = fixture.events.all.filter { $0.0 == "dictation_error" }.map { $0.1 }
      #expect(errors.map { $0["where"] } == [.string("interruption"), .string("finish")])
      #expect(
        errors.map { $0["message"] } == [
          .string("The microphone was interrupted. Your note is still here."),
          .string("Speech recognition could not finish. Your note is still here."),
        ])
      fixture.dictation.toggle(note: "typed") { fixture.note.value = $0 }
      try await fixture.until { fixture.dictation.listening }
      await fixture.provider.fail()
      try await fixture.until { !fixture.dictation.busy }
      #expect(fixture.dictation.problem == "The speech service stopped unexpectedly")
      #expect(fixture.dictation.problemState["where"] == .string("recognizer"))
      allowMicrophone = false
      await fixture.dictation.refreshMicrophones()
      #expect(fixture.dictation.problem == "The microphone is off for this app (Settings)")
      #expect(fixture.dictation.problemState == ["mic": .string("denied")])
    }

    @MainActor
    @Test func recognizerFailureBeforeFinishTimeoutKeepsItsProblem() async throws {
      let provider = AwkwardProvider(stop: .neverReturns, cancelHangs: true)
      let fixture = try DictationFixture(finishCap: .milliseconds(500), providerFactory: { provider })
      defer { fixture.cleanup(); Task { await provider.letGo() } }
      fixture.dictation.toggle(note: "typed") { fixture.note.value = $0 }
      try await fixture.until { fixture.dictation.listening }
      var success: Bool?
      Task { success = await fixture.dictation.finish(why: "log_it") }
      for _ in 0..<200 {
        if await provider.waitingToFinish { break }
        try await Task.sleep(for: .milliseconds(5))
      }
      #expect(await provider.waitingToFinish)
      await provider.fail()
      try await fixture.until { fixture.dictation.problem != nil }
      let original = fixture.dictation.problemState
      try await fixture.until { success != nil }
      #expect(success == false)
      #expect(fixture.dictation.problem == "The speech service stopped unexpectedly")
      #expect(fixture.dictation.problemState == original)
      let errors = fixture.events.all.filter { $0.0 == "dictation_error" }.map { $0.1 }
      #expect(errors.map { $0["where"] } == [.string("recognizer"), .string("finish_timeout")])
      #expect(errors.last?["message"] == .string("Speech recognition took too long. Your note is still here."))
      #expect(await provider.cancellations == 1)
    }

    enum Observed: CaseIterable { case problem, listening, processing }

    /// An app that cancels from inside its own observer of the failure ends the dictation there and then.
    @MainActor
    @Test(arguments: Observed.allCases)
    func stoppingFromAnObserverOfTheFailureLeavesNothingBusy(_ observed: Observed) async throws {
      let fixture = try DictationFixture()
      defer { fixture.cleanup() }
      let dictation = fixture.dictation
      dictation.toggle(note: "typed") { fixture.note.value = $0 }
      try await fixture.until { dictation.listening }
      var stops = 0
      let cancel = { @MainActor in
        guard stops == 0 else { return }
        stops += 1
        dictation.stop(why: "cancel")
      }
      let observer =
        switch observed {
        case .problem: dictation.$problem.filter { $0 != nil }.sink { _ in cancel() }
        case .listening: dictation.$listening.filter { !$0 }.sink { _ in cancel() }
        case .processing: dictation.$processing.filter { $0 }.sink { _ in cancel() }
        }
      defer { observer.cancel() }
      await fixture.provider.fail()
      try await fixture.until { stops == 1 }
      #expect(!dictation.busy)
      #expect(dictation.problem == "The speech service stopped unexpectedly")
      #expect(fixture.events.all.filter { $0.0 == "dictation_stop" }.map { $0.1["why"] } == [.string("cancel")])

      dictation.toggle(note: "typed") { fixture.note.value = $0 }
      try await fixture.until { dictation.listening }
      #expect(await dictation.finish(why: "log_it"))
      #expect(fixture.note.value == "typed spoken final")
    }

    enum AudioEnd: CaseIterable { case recognizer, timeout, audioSend, cancel, normal }

    @MainActor
    @Test(arguments: AudioEnd.allCases)
    func bufferedAudioIsSentOnlyDuringACleanStop(_ path: AudioEnd) async throws {
      let provider = BufferedAudioProvider(failsSend: path == .audioSend)
      let fixture = try DictationFixture(
        finishCap: path == .timeout ? .milliseconds(150) : .seconds(10), providerFactory: { provider })
      defer { fixture.cleanup(); Task { await provider.release() } }
      fixture.dictation.toggle(note: "typed") { fixture.note.value = $0 }
      try await fixture.until { fixture.dictation.listening }
      for _ in 0..<200 {
        if await provider.sent.count == 1 { break }
        try await Task.sleep(for: .milliseconds(5))
      }
      let first = Data([0, 0])
      try #require(await provider.sent == [first])
      let buffered = (1...5).map { Data([UInt8($0), 0]) }
      for chunk in buffered { fixture.capture.send(chunk) }
      var stopped: Bool?
      switch path {
      case .recognizer:
        await provider.failRecognition()
      case .timeout, .normal:
        Task { stopped = await fixture.dictation.finish(why: "log_it") }
      case .audioSend:
        await provider.releaseAudio()
      case .cancel:
        fixture.dictation.stop(why: "cancel")
      }

      if path == .normal {
        try await fixture.until { fixture.dictation.processing }
        fixture.capture.send(Data([99, 0]))
        await provider.releaseAudio()
        for _ in 0..<200 {
          if await provider.finishing { break }
          try await Task.sleep(for: .milliseconds(5))
        }
        try #require(await provider.finishing)
        #expect(await provider.sent == [first] + buffered)
        await provider.releaseEnd()
        try await fixture.until { stopped != nil }
        #expect(stopped == true)
        #expect(await provider.sent == [first] + buffered)
      } else {
        if path != .cancel {
          try await fixture.until { fixture.dictation.problem != nil }
          #expect(fixture.dictation.processing)
          let problemWhere: String =
            switch path {
            case .recognizer: "recognizer"
            case .timeout: "finish_timeout"
            default: "audio_send"
            }
          #expect(fixture.dictation.problemState["where"] == .string(problemWhere))
        }
        let sentAtEnd = await provider.sent
        #expect(sentAtEnd == [first])
        fixture.capture.send(Data([99, 0]))
        await provider.releaseAudio()
        try await Task.sleep(for: .milliseconds(60))
        #expect(await provider.sent == sentAtEnd)
        await provider.releaseEnd()
        try await fixture.until { !fixture.dictation.busy && (path != .timeout || stopped != nil) }
        #expect(await provider.sent == sentAtEnd)
        if path == .timeout { #expect(stopped == false) }
      }
      #expect(fixture.events.all.filter { $0.0 == "dictation_stop" }.count == 1)
    }

    enum SaveTiming: CaseIterable { case beforeLoss, queuedBeforeLoss, duringDrain }

    @MainActor
    @Test(arguments: SaveTiming.allCases)
    func aCleanDrainLetsLogItProceedWhenCaptureIsLost(_ timing: SaveTiming) async throws {
      let provider = BufferedAudioProvider()
      let fixture = try DictationFixture(providerFactory: { provider })
      defer { fixture.cleanup(); Task { await provider.release() } }
      fixture.dictation.toggle(note: "typed") { fixture.note.value = $0 }
      try await fixture.until { fixture.dictation.listening }
      await provider.releaseAudio()
      var saved: Bool?, saveStarted = false
      if timing != .duringDrain {
        Task {
          saveStarted = true
          saved = await fixture.dictation.finish(why: "log_it")
        }
      }
      if timing != .beforeLoss {
        fixture.capture.interrupt(type: 1, reason: 4, wasSuspended: false)
      }
      for _ in 0..<200 {
        if await provider.finishing { break }
        try await Task.sleep(for: .milliseconds(5))
      }
      try #require(await provider.finishing)
      if timing == .beforeLoss {
        fixture.capture.interrupt(type: 1, reason: 4, wasSuspended: false)
      } else if timing == .duringDrain {
        Task {
          saveStarted = true
          saved = await fixture.dictation.finish(why: "log_it")
        }
      }
      try await fixture.until { saveStarted }
      #expect(saved == nil)
      #expect(fixture.dictation.processing)
      await provider.releaseEnd()
      try await fixture.until { saved != nil }
      #expect(saved == true)
      #expect(fixture.note.value == "typed final words")
      #expect(!fixture.dictation.busy)
      let errors = fixture.events.all.filter { $0.0 == "dictation_error" }.map { $0.1 }
      if timing == .beforeLoss {
        #expect(fixture.dictation.problem == nil)
        #expect(errors.isEmpty)
      } else {
        #expect(fixture.dictation.problem == "The microphone was interrupted. Your note is still here.")
        #expect(fixture.dictation.problemState == ["where": .string("interruption")])
        #expect(errors.map { $0["where"] } == [.string("interruption")])
        #expect(errors.first?["message"] == .string("The microphone was interrupted. Your note is still here."))
      }
      #expect(fixture.events.all.filter { $0.0 == "dictation_stop" }.count == 1)
    }

    @MainActor
    @Test func aPlainStopCancelsTheProviderOnce() async throws {
      let fixture = try DictationFixture()
      defer { fixture.cleanup() }
      fixture.dictation.toggle(note: "typed") { fixture.note.value = $0 }
      try await fixture.until { fixture.dictation.listening }
      fixture.dictation.stop(why: "cancel")
      for _ in 0..<200 {
        if await fixture.provider.cancellations > 0 { break }
        try await Task.sleep(for: .milliseconds(5))
      }
      #expect(await fixture.provider.cancellations == 1)
      #expect(fixture.events.all.filter { $0.0 == "dictation_stop" }.count == 1)
    }

    @MainActor
    @Test func aCancelWhileTheLastWordsArriveAddsNothingToTheNextDictation() async throws {
      let old = AwkwardProvider(cancelHangs: true), new = AwkwardProvider()
      var providers = [old, new]
      let fixture = try DictationFixture(providerFactory: { providers.removeFirst() })
      defer { fixture.cleanup(); Task { await old.letGo() } }
      fixture.dictation.toggle(note: "") { fixture.note.value = $0 }
      try await fixture.until { fixture.dictation.listening }
      await old.say("kept")
      try await fixture.until { fixture.note.value == "kept" }
      fixture.capture.send(Data([0, 0]))
      try await fixture.until { fixture.dictation.problem != nil }
      #expect(fixture.dictation.busy)
      fixture.dictation.stop(why: "cancel")
      #expect(!fixture.dictation.busy)
      await old.say("late")
      fixture.dictation.toggle(note: fixture.note.value) { fixture.note.value = $0 }
      try await fixture.until { fixture.dictation.listening }
      await old.say("later")
      // Past the time the old one would have ended by.
      try await Task.sleep(for: .milliseconds(1_300))
      #expect(fixture.note.value == "kept")
      #expect(fixture.dictation.listening)
      #expect(fixture.dictation.problem == nil)
      #expect(await old.cancellations == 1)
      await new.say("mine")
      try await fixture.until { fixture.note.value == "kept mine" }
      await old.letGo()
    }
  }
#endif
