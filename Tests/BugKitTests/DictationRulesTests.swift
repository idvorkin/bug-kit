import Foundation
import Testing
@testable import BugKit

// The audio session's category and options, as AVDictationCapture.keepsDiscoveryActivation reads them.
@Test func discoveryKeepsActivationOnlyForPlainMixingHosts() {
  // .playback with .mixWithOthers; .ambient with no options
  #expect(
    DictationRules.keepsDiscoveryActivation(
      ambient: false, mixesWithOthers: true, ducksOthers: false, interruptsSpokenAudio: false))
  #expect(
    DictationRules.keepsDiscoveryActivation(
      ambient: true, mixesWithOthers: false, ducksOthers: false, interruptsSpokenAudio: false))
  // .playback with [.mixWithOthers, .duckOthers]
  #expect(
    !DictationRules.keepsDiscoveryActivation(
      ambient: false, mixesWithOthers: true, ducksOthers: true, interruptsSpokenAudio: false))
  // .playback with .interruptSpokenAudioAndMixWithOthers, which also holds .mixWithOthers' bit
  #expect(
    !DictationRules.keepsDiscoveryActivation(
      ambient: false, mixesWithOthers: true, ducksOthers: false, interruptsSpokenAudio: true))
  // .ambient with .duckOthers
  #expect(
    !DictationRules.keepsDiscoveryActivation(
      ambient: true, mixesWithOthers: false, ducksOthers: true, interruptsSpokenAudio: false))
  // .soloAmbient or .playback with no options
  #expect(
    !DictationRules.keepsDiscoveryActivation(
      ambient: false, mixesWithOthers: false, ducksOthers: false, interruptsSpokenAudio: false))
}

@Test func theWordsToListenForKeepTheirOrderUpToApplesLimit() {
  #expect(DictationRules.contextualStrings([]).isEmpty)
  #expect(
    DictationRules.contextualStrings(["Zorvane", "Quillimar Bay", "Abbelix"]) == [
      "Zorvane", "Quillimar Bay", "Abbelix",
    ])
  let many = (1...130).map { "Plindor \($0)" }
  #expect(DictationRules.contextualStrings(many) == Array(many.prefix(100)))
  // Blank ones take no place in the hundred.
  #expect(DictationRules.contextualStrings(["", " \n"] + many) == Array(many.prefix(100)))
}

@Test func appleNoSpeechEndsQuietlyOnlyAfterFinish() {
  let noSpeech = NSError(domain: "kAFAssistantErrorDomain", code: 1110)
  let ended = NSError(domain: "kAFAssistantErrorDomain", code: 301)
  let network = NSError(domain: "kAFAssistantErrorDomain", code: 1101)
  #expect(DictationRules.endsQuietly(noSpeech, finishing: true))
  #expect(DictationRules.endsQuietly(ended, finishing: true))
  #expect(!DictationRules.endsQuietly(noSpeech, finishing: false))
  #expect(!DictationRules.endsQuietly(network, finishing: true))
  #expect(!DictationRules.endsQuietly(NSError(domain: NSURLErrorDomain, code: 1110), finishing: true))
  #expect(!DictationRules.endsQuietly(nil, finishing: true))
}

// #128, #142: the engine stops when the input changes; it is rebuilt on the new input whenever that comes, so a
// headset settling at start and a mid-dictation move (CG #1398: AirPods HFP 24 kHz mono to USB 48 kHz stereo, 1065 ms
// in) both keep listening. Only a run of rebuilds (a route flapping) stops it.
@Test func aStoppedEngineIsRebuiltOnTheNewInputWheneverItChanges() {
  // Still running: only logged.
  #expect(DictationRules.engineChange(running: true, recentRebuilds: 0) == .ignore)
  #expect(DictationRules.engineChange(running: true, recentRebuilds: 9) == .ignore)
  // Stopped: rebuilt, early or late, up to the limit in the window.
  #expect(DictationRules.engineChange(running: false, recentRebuilds: 0) == .rebuild)
  #expect(DictationRules.engineChange(running: false, recentRebuilds: 2) == .rebuild)
  #expect(DictationRules.engineChange(running: false, recentRebuilds: 3) == .fail)
}

// #142: rebuilds count only inside the window, so a route that changes now and then keeps following it.
@Test func onlyRecentRebuildsCountTowardTheLimit() {
  #expect(DictationRules.recentRebuilds([], now: 100) == 0)
  #expect(DictationRules.recentRebuilds([95, 99], now: 100) == 2)
  #expect(DictationRules.recentRebuilds([90, 99], now: 100) == 2)
  #expect(DictationRules.recentRebuilds([89.9, 99], now: 100) == 1)
  #expect(DictationRules.recentRebuilds([1, 2, 3], now: 100) == 0)
}

// #142: a route change never stops dictation; it is logged as following the new input, or back on the pick (#139).
@Test func aRouteChangeFollowsTheNewInput() {
  #expect(DictationRules.routeChange(inputChanged: true, backOnPick: false) == .follow)
  #expect(DictationRules.routeChange(inputChanged: true, backOnPick: true) == .backOnPick)
  #expect(DictationRules.routeChange(inputChanged: false, backOnPick: false) == .keep)
}

@Test func anEngineChangeCarriesWhatChanged() {
  let before = DictationAudioShape(
    sampleRate: 48_000, channels: 1, inputPorts: ["MicrophoneBuiltIn"], outputPorts: ["Speaker"], ioBufferDuration: 0.02
  )
  let after = DictationAudioShape(
    sampleRate: 24_000, channels: 1, inputPorts: ["BluetoothHFP"], outputPorts: ["BluetoothHFP"],
    ioBufferDuration: 0.016)
  let fields = DictationRules.engineChangeFields(
    sinceStart: 0.1444, thisEngine: true, running: false, before: before, after: after, action: .rebuild)
  #expect(fields["where"] == .string("engine_config"))
  #expect(fields["ms_since_start"] == .int(144))
  #expect(fields["this_engine"] == .bool(true))
  #expect(fields["engine_running"] == .bool(false))
  #expect(fields["sample_rate_before"] == .double(48_000))
  #expect(fields["sample_rate_after"] == .double(24_000))
  #expect(fields["channels_before"] == .int(1))
  #expect(fields["channels_after"] == .int(1))
  #expect(fields["input_before"] == .string("MicrophoneBuiltIn"))
  #expect(fields["input_after"] == .string("BluetoothHFP"))
  #expect(fields["output_after"] == .string("BluetoothHFP"))
  #expect(fields["io_buffer_ms_before"] == .double(20))
  #expect(fields["io_buffer_ms_after"] == .double(16))
  #expect(fields["action"] == .string("rebuild"))
  // No shape at start (the change came before one was read): the after fields alone.
  let early = DictationRules.engineChangeFields(
    sinceStart: 0, thisEngine: false, running: false, before: nil, after: after, action: .fail)
  #expect(early["sample_rate_before"] == nil)
  #expect(early["sample_rate_after"] == .double(24_000))
}

// #139: back on the pick needs a pick, the input now on it, and the tap installed on another input.
@Test func backOnThePickNeedsAPickTheTapLeft() {
  let pick = "Built-In Microphone"
  let airPods = "02:00:00:AA:BB:CC-tsco"
  #expect(DictationRules.backOnPick(picked: pick, current: pick, tapInput: airPods))
  #expect(!DictationRules.backOnPick(picked: pick, current: pick, tapInput: pick))
  #expect(!DictationRules.backOnPick(picked: pick, current: airPods, tapInput: airPods))
  #expect(!DictationRules.backOnPick(picked: nil, current: pick, tapInput: airPods))
}

// #133, #139: a route change while dictating says why, from what to what, and what was done.
@Test func aRouteChangeCarriesWhatChanged() {
  let fields = DictationRules.routeChangeFields(
    sinceStart: 4.1024, reason: "new_device_available", inputBefore: ["BluetoothHFP"],
    inputAfter: ["MicrophoneBuiltIn"],
    inputAtStart: "02:00:00:AA:BB:CC-tsco", inputNow: "Built-In Microphone", picked: "Built-In Microphone",
    action: .backOnPick)
  #expect(fields["where"] == .string("route_change"))
  #expect(fields["ms_since_start"] == .int(4102))
  #expect(fields["reason"] == .string("new_device_available"))
  #expect(fields["input_before"] == .string("BluetoothHFP"))
  #expect(fields["input_after"] == .string("MicrophoneBuiltIn"))
  #expect(fields["input_id_start"] == .string("02:00:00:AA:BB:CC-tsco"))
  #expect(fields["input_id_now"] == .string("Built-In Microphone"))
  #expect(fields["picked"] == .string("Built-In Microphone"))
  #expect(fields["action"] == .string("back_on_pick"))
  let automatic = DictationRules.routeChangeFields(
    sinceStart: 3, reason: "old_device_unavailable", inputBefore: ["BluetoothHFP"], inputAfter: [], inputAtStart: nil,
    inputNow: nil, picked: nil, action: .follow)
  #expect(automatic["picked"] == JSONValue.null)
  #expect(automatic["input_id_now"] == JSONValue.null)
  #expect(automatic["input_after"] == .string(""))
  #expect(automatic["action"] == .string("follow"))
}

// CG #1592: every interruption while dictating is logged with what the system said. The raw values are
// Apple's: began = 1, ended = 0, routeDisconnected reason = 4, legacy appWasSuspended reason = 1, shouldResume = 1.
@Test func anInterruptionCarriesWhatTheSystemSaid() throws {
  let decoder = JSONDecoder()
  let beganPayloads: [(reason: UInt, wasSuspended: Bool?, expectedSuspension: JSONValue)] = [
    (4, nil, .null),
    (1, true, .bool(true)),
  ]
  for (reason, wasSuspended, expectedSuspension) in beganPayloads {
    let began = try decoder.decode(
      [String: JSONValue].self,
      from: SessionLog.line(
        type: "dictation_interruption", t: 0,
        fields: DictationRules.interruptionFields(
          sinceStart: 50.6129, type: 1, reason: reason, options: nil, wasSuspended: wasSuspended, action: .fail)))
    #expect(began["type"] == .string("dictation_interruption"))
    #expect(began["interruption_type"] == .string("began"))
    #expect(began["ms_since_start"] == .int(50612))
    #expect(began["reason"] == .int(Int(reason)))
    #expect(began["options"] == JSONValue.null)
    #expect(began["was_suspended"] == expectedSuspension)
    #expect(began["capturing"] == .bool(true))
    #expect(began["action"] == .string("fail"))
  }
  let ended = try decoder.decode(
    [String: JSONValue].self,
    from: SessionLog.line(
      type: "dictation_interruption", t: 0,
      fields: DictationRules.interruptionFields(
        sinceStart: 2, type: 0, reason: nil, options: 1, wasSuspended: nil, action: .ignore)))
  #expect(ended["type"] == .string("dictation_interruption"))
  #expect(ended["interruption_type"] == .string("ended"))
  #expect(ended["reason"] == JSONValue.null)
  #expect(ended["options"] == .int(1))
  #expect(ended["was_suspended"] == JSONValue.null)
  #expect(ended["capturing"] == .bool(true))
  #expect(ended["action"] == .string("ignore"))
  for type in [nil, 2] as [UInt?] {
    let unusable = try decoder.decode(
      [String: JSONValue].self,
      from: SessionLog.line(
        type: "dictation_interruption", t: 0,
        fields: DictationRules.interruptionFields(
          sinceStart: 0, type: type, reason: nil, options: nil, wasSuspended: nil, action: .ignore)))
    #expect(unusable["type"] == .string("dictation_interruption"))
    #expect(unusable["interruption_type"] == JSONValue.null)
  }
}

// bk-983: another app taking the mic (Wispr Flow: began, the default reason 0, not a stale one from a suspension)
// stops dictation without filing; every other began interruption still fails and files. Raw values are Apple's:
// began = 1, ended = 0; reasons default = 0, appWasSuspended = 1, builtInMicMuted = 2, routeDisconnected = 4.
@Test func onlyAnotherAppTakingTheMicIsNotAFailure() {
  let cases: [(type: UInt?, reason: UInt?, wasSuspended: Bool?, expected: DictationInterruption)] = [
    (1, 0, nil, .micTaken),
    (1, 0, false, .micTaken),
    (1, 0, true, .fail),
    (1, 1, true, .fail),
    (1, 2, nil, .fail),
    (1, 4, nil, .fail),
    (1, nil, nil, .fail),
    (1, 99, nil, .fail),
    (0, 0, nil, .ignore),
    (0, nil, nil, .ignore),
    (nil, 0, nil, .ignore),
    (2, 0, nil, .ignore),
  ]
  for row in cases {
    #expect(
      DictationRules.interruption(type: row.type, reason: row.reason, wasSuspended: row.wasSuspended) == row.expected,
      "type \(String(describing: row.type)) reason \(String(describing: row.reason))")
  }
}

// bug-vxw (#142, CG #1698's rule): the first change after a start is a real device change and is rebuilt
// at once: the headset settling at start (#128, 144 ms in) and CG #1398's USB microphone 1065 ms in.
@Test func theFirstChangeAfterAStartIsRebuiltAtOnce() {
  var early = DictationSettling()
  #expect(early.engineChanged(running: false, now: 0.144) == .rebuild)
  var later = DictationSettling()
  #expect(later.engineChanged(running: false, now: 1.065) == .rebuild)
  #expect(later.rebuilds == [1.065])
  #expect(later.waitingForMic)
}

// bug-vxw: a change in the 1.5 s after a rebuild's own engine start is that rebuild's doing. It is looked at again
// once, when the window is up; more changes meanwhile start nothing; a recheck that finds the engine running adds
// nothing to the flapping limit.
@Test func aRebuildsOwnChangeIsRecheckedOnceAndNotCounted() {
  var settling = DictationSettling()
  #expect(settling.engineChanged(running: false, now: 10) == .rebuild)
  settling.rebuildEnded(startedAt: 10.25)
  #expect(!settling.waitingForMic)
  #expect(settling.engineChanged(running: false, now: 11.5) == .recheck)
  #expect(settling.recheckDeadline == 11.75)
  #expect(settling.engineChanged(running: false, now: 11.625) == .settling)
  #expect(settling.engineChanged(running: true, now: 11.7) == .settling)
  #expect(settling.recheckDue(running: true) == .ignore)
  #expect(!settling.recheckPending)
  #expect(settling.rebuilds == [10])
}

@Test func aStoppedEngineGetsOneRecoveryOnTheSameInput() {
  var settling = DictationSettling()
  _ = settling.engineChanged(running: false, now: 10)
  settling.rebuildEnded(startedAt: 10)
  #expect(settling.engineChanged(running: false, now: 11) == .recheck)
  #expect(settling.recheckDue(running: false) == .rebuild)
  let firstRecovery = settling.canArmRecheck(inputAtStart: "airpods", input: "airpods", now: 11.5)
  #expect(firstRecovery)
  #expect(settling.rebuilds == [10])
  #expect(settling.waitingForMic)
  settling.rebuildEnded(startedAt: 11.5)
  #expect(settling.engineChanged(running: false, now: 12) == .recheck)
  #expect(settling.recheckDue(running: false) == .rebuild)
  let secondRecovery = settling.canArmRecheck(inputAtStart: "airpods", input: "airpods", now: 13)
  #expect(!secondRecovery)
  #expect(settling.rebuilds == [10])
}

@Test func aNewInputAtTheReadyPollCountsAndRenewsSameInputRecovery() {
  var settling = DictationSettling()
  #expect(settling.engineChanged(running: false, now: 10) == .rebuild)
  settling.rebuildEnded(startedAt: 10)
  #expect(settling.engineChanged(running: false, now: 11) == .recheck)
  #expect(settling.recheckDue(running: false) == .rebuild)
  let airPodsRecovery = settling.canArmRecheck(inputAtStart: "airpods", input: "airpods", now: 11.5)
  #expect(airPodsRecovery)
  settling.rebuildEnded(startedAt: 11.5)

  #expect(settling.engineChanged(running: false, now: 12.5) == .recheck)
  #expect(settling.recheckDue(running: false) == .rebuild)
  #expect(settling.rebuilds == [10])
  #expect(settling.engineChanged(running: false, now: 13.125) == .settling)
  let switchedToUSB = settling.canArmRecheck(inputAtStart: "airpods", input: "usb", now: 13.25)
  #expect(switchedToUSB)
  settling.rebuildEnded(startedAt: 13.25)
  #expect(settling.engineChanged(running: false, now: 14.5) == .recheck)
  #expect(settling.recheckDue(running: false) == .rebuild)
  let usbRecovery = settling.canArmRecheck(inputAtStart: "usb", input: "usb", now: 14.75)
  #expect(usbRecovery)
  #expect(settling.rebuilds == [10, 13.25])
}

@Test func aMissingInputDoesNotSpendAFlappingSlot() {
  var settling = DictationSettling()
  for now in [0.0, 2, 4] {
    #expect(settling.engineChanged(running: false, now: now) == .rebuild)
    settling.rebuildEnded(startedAt: now)
  }
  #expect(settling.engineChanged(running: false, now: 5) == .recheck)
  #expect(settling.recheckDue(running: false) == .rebuild)
  let unconfirmedRecovery = settling.canArmRecheck(inputAtStart: "usb", input: nil, now: 5.5)
  #expect(unconfirmedRecovery)
  #expect(settling.rebuilds == [0, 2, 4])
}

@Test func aDifferentInputAtTheReadyPollRespectsTheFlappingLimit() {
  var settling = DictationSettling()
  for now in [0.0, 2, 4] {
    #expect(settling.engineChanged(running: false, now: now) == .rebuild)
    settling.rebuildEnded(startedAt: now)
  }
  #expect(settling.engineChanged(running: false, now: 5) == .recheck)
  #expect(settling.recheckDue(running: false) == .rebuild)
  let switchedToAirPods = settling.canArmRecheck(inputAtStart: "usb", input: "airpods", now: 5.75)
  #expect(!switchedToAirPods)
  #expect(settling.rebuilds == [0, 2, 4])
}

// bug-vxw: while a rebuild waits for its microphone, another change starts nothing.
@Test func aChangeWhileARebuildWaitsForItsMicrophoneIsSettling() {
  var settling = DictationSettling()
  #expect(settling.engineChanged(running: false, now: 5) == .rebuild)
  #expect(settling.engineChanged(running: false, now: 5.5) == .settling)
  #expect(settling.engineChanged(running: true, now: 5.6) == .settling)
  #expect(settling.rebuilds == [5])
  // A rebuild that failed ends the wait and starts no own-change window.
  settling.rebuildEnded(startedAt: nil)
  #expect(!settling.waitingForMic)
  #expect(settling.engineChanged(running: false, now: 6) == .rebuild)
}

// bug-vxw: past the 1.5 s window a change is a real one, and a route flapping still stops dictation (#142).
@Test func realChangesPastTheWindowStillHitTheFlappingLimit() {
  var settling = DictationSettling()
  for now in [0.0, 2, 4] {
    #expect(settling.engineChanged(running: false, now: now) == .rebuild)
    settling.rebuildEnded(startedAt: now)
  }
  #expect(settling.engineChanged(running: false, now: 6) == .fail)
  // Well after the window a later move is followed again.
  var calm = DictationSettling()
  _ = calm.engineChanged(running: false, now: 0)
  calm.rebuildEnded(startedAt: 0)
  #expect(calm.engineChanged(running: false, now: 1.5) == .rebuild)
}

// bug-vxw: a rebuilt microphone that reads 0 Hz or no channels is waited for, up to 2 s, looked at every 250 ms.
@Test func aMicrophoneWithNoFormatYetIsWaitedForUpToTwoSeconds() {
  #expect(DictationRules.micReady(sampleRate: 48_000, channels: 1, waited: 0) == .arm)
  #expect(DictationRules.micReady(sampleRate: 24_000, channels: 1, waited: 1.9) == .arm)
  #expect(DictationRules.micReady(sampleRate: 0, channels: 0, waited: 0) == .wait(0.25))
  #expect(DictationRules.micReady(sampleRate: 48_000, channels: 0, waited: 0.5) == .wait(0.25))
  #expect(DictationRules.micReady(sampleRate: 0, channels: 1, waited: 1.875) == .wait(0.125))
  #expect(DictationRules.micReady(sampleRate: 0, channels: 0, waited: 2) == .giveUp)
  #expect(DictationRules.micReady(sampleRate: 48_000, channels: 1, waited: 2) == .giveUp)
  #expect(DictationRules.micReady(sampleRate: 48_000, channels: 1, waited: 2.05) == .giveUp)
}

// bug-gpw: a rebuild about to reopen the microphone gives way when the app holds it (a call started while dictation
// waited); every other decision is left as it was.
@Test func aRebuildGivesWayWhenTheAppHoldsTheMicrophone() {
  #expect(DictationRules.recovery(.rebuild, hostBusy: true) == .hostBusy)
  #expect(DictationRules.recovery(.rebuild, hostBusy: false) == .rebuild)
  for action in [DictationEngineChange.ignore, .recheck, .settling, .fail] {
    #expect(DictationRules.recovery(action, hostBusy: true) == action)
  }
  #expect(DictationEngineChange.hostBusy.rawValue == "host_busy")
}

// bug-gpw, story 007: the stop says "The microphone is in use by this app. Your note is still here.", its copied error
// `where: mic_busy` with the engine change's fields, the action `host_busy`, how long it waited for the microphone,
// and that the app's audio session is left as the app has it (`restore_skipped`).
@Test func aRebuildThatGaveWayStopsWithTheInUseMessageAndTheEngineChangeFields() {
  let fields: [String: JSONValue] = [
    "where": "engine_config", "action": "rebuild", "ms_since_start": .int(4_200), "input_id_now": "usb",
  ]
  let stop = DictationRules.hostBusyStop(fields, waited: 0.35)
  #expect(stop.message == "The microphone is in use by this app. Your note is still here.")
  #expect(stop.state["where"] == .string("mic_busy"))
  #expect(stop.state["action"] == .string("host_busy"))
  #expect(stop.state["mic_wait_ms"] == .int(350))
  #expect(stop.state["ms_since_start"] == .int(4_200))
  #expect(stop.state["input_id_now"] == .string("usb"))
  #expect(stop.state["restore_skipped"] == .bool(true))
  #expect(stop.state.count == 6)
}

// bug-tk1: whatever ends dictation, its saved session goes back only when the app does not hold the microphone; while
// the app's call has it, the session is left as the app has it and the skip is logged with why.
@Test func aStopRestoresTheSessionOnlyWhenTheAppDoesNotHoldTheMicrophone() {
  #expect(DictationRules.restoresSession(hostBusy: false))
  #expect(!DictationRules.restoresSession(hostBusy: true))
  #expect(DictationRules.restoreSkipped == ["why": "host_busy"])
}

@Test func eachAudioCallIsLoggedInMillisecondsUnderItsOwnName() {
  var laps = DictationLaps()
  laps.add(.category, seconds: 0.0104)
  laps.add(.restore, seconds: 1.5)
  #expect(laps.start == ["ms_category": .int(10)])
  #expect(laps.stop == ["ms_restore": .int(1500)])
}

@Test func theFirstAudioIsCountedOnceFromTheRunningEngine() {
  var laps = DictationLaps()
  laps.firstAudio(at: 9)
  #expect(laps.stop.isEmpty, "no engine has run yet")
  laps.opened(at: 10)
  #expect(laps.stop == ["ms_first_audio": .null], "a dictation that never heard any says so")
  laps.firstAudio(at: 10.25)
  laps.firstAudio(at: 12)
  #expect(laps.stop == ["ms_first_audio": .int(250)])
}

@Test func aMicrophoneWithNoFormatIsWaitedForAsLongAsTheStartMayTakeUntilItIsHeard() {
  // bug-11qz: the start's own limit ends it; the two seconds are for a dictation that was already listening.
  #expect(DictationRules.micWait(heardAudio: true) == 2)
  #expect(DictationRules.micWait(heardAudio: false) == 15)
  #expect(DictationRules.micReady(sampleRate: 0, channels: 0, waited: 2, limit: 15) == .wait(0.25))
  #expect(DictationRules.micReady(sampleRate: 0, channels: 0, waited: 15, limit: 15) == .giveUp)
  #expect(DictationSettling.firstAudioNotice == 5)
}
