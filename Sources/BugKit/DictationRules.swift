import Foundation

/// The rules dictation's iOS-only parts follow, kept out of AVFoundation and Speech so the host tests see them.
enum DictationRules {
  /// After Stop/Log it, "no speech detected" or a request ended with the audio is a normal end; the note is kept.
  static func endsQuietly(_ error: Error?, finishing: Bool) -> Bool {
    guard finishing, let error = error as NSError?, error.domain == "kAFAssistantErrorDomain" else { return false }
    return [1110, 301].contains(error.code)
  }

  /// The words to listen for, as Apple Speech takes them: the caller's order, no blank ones, at most 100 (the limit in
  /// Apple's documentation of `contextualStrings`).
  static func contextualStrings(_ words: [String]) -> [String] {
    Array(words.lazy.filter { !$0.allSatisfy(\.isWhitespace) }.prefix(100))
  }

  /// Listing the microphones keeps its activation only for a host that mixes (or is ambient) without ducking or
  /// interrupting other audio. `AVDictationCapture.keepsDiscoveryActivation` reads these from the audio session.
  static func keepsDiscoveryActivation(
    ambient: Bool, mixesWithOthers: Bool, ducksOthers: Bool, interruptsSpokenAudio: Bool
  ) -> Bool {
    let changesOtherAudio = ducksOthers || interruptsSpokenAudio
    return !changesOtherAudio && (ambient || mixesWithOthers)
  }

  /// What to do when the audio engine is reconfigured while dictating (#128, #142). A running engine needs nothing. A
  /// stopped one is rebuilt on the input as it is now, whenever the change comes (a headset settling at start, a USB
  /// microphone or a headset taking the input later, the input going back to the pick), so dictation follows the
  /// route; only a run of `rebuildLimit` rebuilds inside `rebuildWindow` seconds (a route flapping) stops it.
  static func engineChange(running: Bool, recentRebuilds: Int) -> DictationEngineChange {
    if running { return .ignore }
    return recentRebuilds < rebuildLimit ? .rebuild : .fail
  }

  static let rebuildLimit = 3
  static let rebuildWindow = 10.0

  /// How many of this recording's rebuilds (their uptimes) fall inside the window before `now`.
  static func recentRebuilds(_ times: [Double], now: Double) -> Int {
    times.filter { now - $0 <= rebuildWindow }.count
  }

  /// bug-vxw (CG #1698's rule): a rebuilt microphone that reads no format yet (0 Hz, the phone still
  /// switching it over) is waited for, up to `limit` seconds, looked at every `micPoll`.
  static func micReady(
    sampleRate: Double, channels: Int, waited: Double, limit: Double = DictationSettling.micWait
  ) -> DictationMicReady {
    if waited >= limit { return .giveUp }
    if sampleRate > 0, channels > 0 { return .arm }
    return .wait(min(DictationSettling.micPoll, limit - waited))
  }

  /// bug-11qz: how long a rebuild waits for its microphone. A dictation that has heard nothing yet is still starting, and
  /// the start's own limit ends it.
  static func micWait(heardAudio: Bool) -> Double {
    heardAudio ? DictationSettling.micWait : DictationSettling.firstAudioLimit
  }

  /// bug-gpw: a rebuild about to reopen the microphone gives way when the app holds it (`microphoneBusy`: a call
  /// started while dictation waited); any other decision stands.
  static func recovery(_ action: DictationEngineChange, hostBusy: Bool) -> DictationEngineChange {
    action == .rebuild && hostBusy ? .hostBusy : action
  }

  /// bug-gpw: the stop when a rebuild gave way to the app: its message and the copied state, the engine change's own
  /// fields kept, `where: mic_busy`, `action: host_busy`, how long it waited for the microphone, and `restore_skipped`:
  /// the session is the app's now, so dictation does not put its own settings back or deactivate it.
  static func hostBusyStop(
    _ fields: [String: JSONValue], waited: Double
  ) -> (message: String, state: [String: JSONValue]) {
    let stop: [String: JSONValue] = ["where": "mic_busy", "action": "host_busy", "restore_skipped": true]
    var state = fields.merging(stop) { _, fixed in fixed }
    state["mic_wait_ms"] = .int(Int((waited * 1000).rounded()))
    return ("The microphone is in use by this app. Your note is still here.", state)
  }

  /// bug-tk1: whatever ends dictation, its saved audio session goes back only when the app does not hold the
  /// microphone (`microphoneBusy`). While the app's call has it, putting dictation's category back or deactivating
  /// the session would cut or reroute the call, so the session is left as the app has it.
  static func restoresSession(hostBusy: Bool) -> Bool { !hostBusy }

  /// The `dictation_restore_skipped` log line.
  static let restoreSkipped: [String: JSONValue] = ["why": "host_busy"]

  /// What a route change while dictating does (#142): never stop. The input moving is followed (the engine change that
  /// comes with it rebuilds onto the new input); moving back onto the pick is named as such (#139).
  static func routeChange(inputChanged: Bool, backOnPick: Bool) -> DictationRouteChange {
    backOnPick ? .backOnPick : inputChanged ? .follow : .keep
  }

  /// #139: the input is back on the microphone that was picked, and the tap was installed on another one (the headset
  /// that took the input as dictation started).
  static func backOnPick(picked: String?, current: String?, tapInput: String?) -> Bool {
    guard let picked else { return false }
    return current == picked && tapInput != picked
  }

  /// The `dictation_route_change` log line (#133, #139), and the state a stop for "the microphone changed" copies: why
  /// the system says the route changed, the input port types before and after, the input the tap was installed on,
  /// the one now, the pick (null for Automatic), and what was done.
  static func routeChangeFields(
    sinceStart: Double, reason: String, inputBefore: [String], inputAfter: [String], inputAtStart: String?,
    inputNow: String?, picked: String?, action: DictationRouteChange
  ) -> [String: JSONValue] {
    [
      "where": "route_change", "ms_since_start": .int(Int((sinceStart * 1000).rounded(.down))),
      "reason": .string(reason), "input_before": .string(inputBefore.joined(separator: ",")),
      "input_after": .string(inputAfter.joined(separator: ",")),
      "input_id_start": inputAtStart.map(JSONValue.string) ?? .null,
      "input_id_now": inputNow.map(JSONValue.string) ?? .null, "picked": picked.map(JSONValue.string) ?? .null,
      "action": .string(action.rawValue),
    ]
  }

  /// The `dictation_interruption` log line (CG #1592): every audio-session interruption notification
  /// delivered while capturing, with the raw reason and options and the legacy suspension flag when supplied.
  /// On iOS, reason 0 is default, 2 is built-in mic muted, and 4 is route disconnected. The legacy suspension
  /// reason (1) stopped appearing in iOS 16.
  static func interruptionFields(
    sinceStart: Double, type: UInt?, reason: UInt?, options: UInt?, wasSuspended: Bool?,
    action: DictationInterruption
  ) -> [String: JSONValue] {
    func raw(_ value: UInt?) -> JSONValue { value.map { .int(Int($0)) } ?? .null }
    let phase: JSONValue
    switch type {
    case 1: phase = "began"
    case 0: phase = "ended"
    default: phase = .null
    }
    return [
      "ms_since_start": .int(Int((sinceStart * 1000).rounded(.down))),
      "interruption_type": phase, "reason": raw(reason), "options": raw(options),
      "was_suspended": wasSuspended.map(JSONValue.bool) ?? .null, "capturing": true,
      "action": .string(action.rawValue),
    ]
  }

  /// What an interruption while capturing does (bk-983). An ended one, or one with no phase, leaves dictation running.
  /// A began one with the default reason (0: the system activated another app's audio session, as Wispr Flow taking
  /// the mic does) and not the stale one an app gets on coming back from suspension is another app taking the mic:
  /// dictation stops and offers to resume, and files no report. Every other began one (the mic muted, the route
  /// disconnected, a suspension, no reason given) stops dictation as a failure, which files one.
  static func interruption(type: UInt?, reason: UInt?, wasSuspended: Bool?) -> DictationInterruption {
    guard type == 1 else { return .ignore }
    return reason == 0 && wasSuspended != true ? .micTaken : .fail
  }

  /// The `dictation_engine_config` log line, and the state a failure copies: what the microphone was when the tap was
  /// installed, what it is now, and what was done.
  static func engineChangeFields(
    sinceStart: Double, thisEngine: Bool, running: Bool, before: DictationAudioShape?, after: DictationAudioShape,
    action: DictationEngineChange
  ) -> [String: JSONValue] {
    var fields: [String: JSONValue] = [
      "where": "engine_config", "ms_since_start": .int(Int((sinceStart * 1000).rounded(.down))),
      "this_engine": .bool(thisEngine), "engine_running": .bool(running), "action": .string(action.rawValue),
    ]
    fields.merge(after.fields("after")) { first, _ in first }
    if let before { fields.merge(before.fields("before")) { first, _ in first } }
    return fields
  }
}

/// One audio-session interruption notification delivered while capturing, as the system sent it.
struct DictationInterruptionEvent: Sendable {
  var sinceStart: Double
  var type: UInt?
  var reason: UInt?
  var options: UInt?
  var wasSuspended: Bool?

  var action: DictationInterruption {
    DictationRules.interruption(type: type, reason: reason, wasSuspended: wasSuspended)
  }
  var fields: [String: JSONValue] {
    DictationRules.interruptionFields(
      sinceStart: sinceStart, type: type, reason: reason, options: options, wasSuspended: wasSuspended,
      action: action)
  }
}

enum DictationInterruption: String, Sendable {
  case ignore, fail
  case micTaken = "mic_taken"
}

/// What an engine change while dictating did, as `dictation_engine_config` logs it: nothing (the engine runs), a
/// rebuild, a look again once a rebuild's own window is up (`recheck`), nothing because a rebuild or recheck already
/// holds it (`settling`), or a stop.
enum DictationEngineChange: String, Sendable {
  case ignore, rebuild, recheck, settling, fail
  /// bug-gpw: a rebuild gave way because the app holds the microphone.
  case hostBusy = "host_busy"
}

enum DictationMicReady: Equatable, Sendable {
  case arm
  /// Look again in this many seconds.
  case wait(Double)
  case giveUp
}

/// bug-vxw (#142, CG #1698's rule): one device change, one rebuild. A rebuild's own engine start moves
/// the audio a little itself, so a change in the `ownChange` seconds after it is looked at again once when the window
/// is up; changes while a rebuild waits for its microphone or a recheck is due start nothing. The first change after
/// a start is not inside any window, so it is rebuilt at once (#128, CG #1398).
/// A run of `DictationRules.rebuildLimit` real rebuilds inside `rebuildWindow` seconds still stops dictation.
struct DictationSettling: Sendable {
  static let ownChange = 1.5
  static let micWait = 2.0
  static let micPoll = 0.25
  /// bug-11qz: with no audio since the microphone began to open, the screen says so, then the start has failed.
  static let firstAudioNotice = 5.0
  static let firstAudioLimit = 15.0

  /// The uptimes of this recording's rebuilds.
  private(set) var rebuilds: [Double] = []
  private(set) var recheckDeadline: Double?
  private(set) var recheckPending = false
  private(set) var waitingForMic = false
  private var usedSameInputRecovery = false

  /// An engine configuration change at `now`.
  mutating func engineChanged(running: Bool, now: Double) -> DictationEngineChange {
    if waitingForMic || recheckPending { return .settling }
    if running { return .ignore }
    if let recheckDeadline, now < recheckDeadline {
      recheckPending = true
      return .recheck
    }
    return countedRebuild(now: now)
  }

  mutating func recheckDue(running: Bool) -> DictationEngineChange {
    recheckPending = false
    if running { return .ignore }
    waitingForMic = true
    return .rebuild
  }

  mutating func canArmRecheck(inputAtStart: String?, input: String?, now: Double) -> Bool {
    if let inputAtStart, let input, input != inputAtStart {
      return countedRebuild(now: now) == .rebuild
    }
    guard !usedSameInputRecovery else { return false }
    usedSameInputRecovery = true
    return true
  }

  /// The rebuild started its engine at `startedAt`, or failed (nil).
  mutating func rebuildEnded(startedAt: Double?) {
    waitingForMic = false
    if let startedAt { recheckDeadline = startedAt + Self.ownChange }
  }

  private mutating func countedRebuild(now: Double) -> DictationEngineChange {
    let action = DictationRules.engineChange(
      running: false, recentRebuilds: DictationRules.recentRebuilds(rebuilds, now: now))
    if action == .rebuild {
      rebuilds.append(now)
      usedSameInputRecovery = false
      waitingForMic = true
    }
    return action
  }
}

/// What a route change while dictating did (#139, #142): nothing, followed the input to another microphone, or the
/// input came back to the pick. It never stops dictation.
enum DictationRouteChange: String, Sendable {
  case keep, follow
  case backOnPick = "back_on_pick"
}

/// The microphone as the audio session reports it at one moment (`AVAudioSession`'s sample rate, input channels,
/// route port types and I/O buffer duration), so an engine change can say what changed.
struct DictationAudioShape: Equatable, Sendable {
  var sampleRate: Double
  var channels: Int
  var inputPorts: [String]
  var outputPorts: [String]
  var ioBufferDuration: Double

  func fields(_ suffix: String) -> [String: JSONValue] {
    [
      "sample_rate_\(suffix)": .double(sampleRate), "channels_\(suffix)": .int(channels),
      "input_\(suffix)": .string(inputPorts.joined(separator: ",")),
      "output_\(suffix)": .string(outputPorts.joined(separator: ",")),
      "io_buffer_ms_\(suffix)": .double((ioBufferDuration * 1000).rounded()),
    ]
  }
}

/// How long each audio call took, for `dictation_start` and `dictation_stop` (#137): with a Bluetooth output, starting
/// can block the main thread for over a second, and the log has to say which call does.
struct DictationLaps: Equatable, Sendable {
  enum Start: String, Sendable {
    /// The saved session read and the category set; the session activated; the microphone picked; its format read; the
    /// tap installed and the engine started.
    case category, activate, input, format, engine
  }
  enum Stop: String, Sendable {
    /// The engine stopped and its tap removed; the app's session put back.
    case engineStop = "engine_stop"
    case restore
  }

  private(set) var start: [String: JSONValue] = [:]
  private(set) var stop: [String: JSONValue] = [:]
  private(set) var heardAudio = false
  private var openedAt: Double?

  mutating func add(_ call: Start, seconds: Double) { Self.add(&start, call.rawValue, seconds) }
  mutating func add(_ call: Stop, seconds: Double) { Self.add(&stop, call.rawValue, seconds) }

  /// The engine runs, at this uptime. Until audio comes `ms_first_audio` is null, so a dictation that never heard any
  /// says so.
  mutating func opened(at uptime: Double) { openedAt = uptime; stop["ms_first_audio"] = .null }

  /// The first audio's arrival, counted from the running engine.
  mutating func firstAudio(at uptime: Double) {
    guard let openedAt, !heardAudio else { return }
    heardAudio = true
    Self.add(&stop, "first_audio", max(0, uptime - openedAt))
  }

  private static func add(_ fields: inout [String: JSONValue], _ call: String, _ seconds: Double) {
    fields["ms_" + call] = .int(Int((seconds * 1000).rounded()))
  }
}
