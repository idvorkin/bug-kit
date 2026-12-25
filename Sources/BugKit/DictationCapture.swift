import Foundation

/// The microphone as `NoteDictation` sees it: the system's (`AVDictationCapture`, iOS) or a test's. `DictationAudio`
/// calls it on the audio queue alone, where its calls may block; what it reports arrives on the main actor.
protocol DictationCapture: AnyObject, Sendable {
  /// The microphone stopped while capturing: the message to show, and the state to copy with it, `where` included.
  var onFailure: (@MainActor (String, [String: JSONValue]) -> Void)? { get set }
  /// Every audio-session interruption while capturing, as the system sent it; `NoteDictation` decides what it does.
  var onInterruption: (@MainActor (DictationInterruptionEvent) -> Void)? { get set }
  /// The app's live "I hold the microphone" check (`microphoneBusy`), asked before each step of opening it, before a
  /// rebuild reopens it (bug-gpw) and before the session is put back. It answers on the audio queue.
  var hostMicrophoneBusy: (@Sendable () -> Bool)? { get set }
  var currentInputID: String? { get }
  /// Lists the inputs, which opens the session for a moment and puts it back: under the same rules as `start`.
  func availableMicrophones(turn: DictationTurn) throws -> [BugMicrophone]
  /// Opens the microphone for this turn. Each call that can block goes through `turn.opening`, and `restore`'s through
  /// its `puttingBack`, so neither goes on for a dictation that is over.
  func start(preferredInputID: String?, turn: DictationTurn) throws -> AsyncStream<Data>
  /// The audio as it was when `start` last threw (#163): the session's category and route, the inputs on offer, the
  /// input's format. Empty until a start fails, and cleared by the next start.
  var startFailureState: [String: JSONValue] { get }
  /// How long this dictation's audio calls took so far (#137): `dictation_start` and `dictation_stop` log them.
  var laps: DictationLaps { get }
  /// The session, route and input format as they are now.
  var audioState: [String: JSONValue] { get }
  func stop()
  func restore()
}

/// Why the microphone could not start (#163). A bare `CaptureError error 0` said nothing; each case now has a name,
/// words and a stable domain and code, and the capture's `startFailureState` carries the audio state around it.
enum DictationCaptureError: Error, LocalizedError, CustomNSError, Equatable {
  /// The saved microphone isn't among the session's inputs (unplugged, out of range, switched off).
  case microphoneUnavailable
  /// The input reported a zero sample rate or no channels.
  case noAudioFormat

  static var errorDomain: String { "BugKit.DictationCapture" }
  var errorCode: Int {
    switch self {
    case .microphoneUnavailable: 1
    case .noAudioFormat: 2
    }
  }
  var name: String {
    switch self {
    case .microphoneUnavailable: "microphone_unavailable"
    case .noAudioFormat: "no_audio_format"
    }
  }
  var errorDescription: String? {
    switch self {
    case .microphoneUnavailable: "The chosen microphone isn't connected"
    case .noAudioFormat: "The microphone reported no audio format"
    }
  }
}

#if canImport(UIKit) && os(iOS)
  import AVFoundation

  /// Its state is touched on `DictationAudio`'s queue alone: `queue` is that queue, for what the system reports and for
  /// the waits.
  final class AVDictationCapture: DictationCapture, @unchecked Sendable {
    var onFailure: (@MainActor (String, [String: JSONValue]) -> Void)?
    var onInterruption: (@MainActor (DictationInterruptionEvent) -> Void)?
    var hostMicrophoneBusy: (@Sendable () -> Bool)?
    var currentInputID: String? { AVAudioSession.sharedInstance().currentRoute.inputs.first?.uid }
    private(set) var startFailureState: [String: JSONValue] = [:]
    private(set) var laps = DictationLaps()
    private let logger: BugLogger
    private let queue: DictationAudioQueue
    private var turn: DictationTurn?
    private var engine = AVAudioEngine()
    private var tapInstalled = false
    private var generation = UUID()
    private var audio: AsyncStream<Data>.Continuation?
    private var saved: SessionState?
    private var inputAtStart: String?
    /// The microphone picked for this recording (nil for Automatic), and how this recording's engine changes settle:
    /// one rebuild per device change, a route flapping stopping it (#139, #142, bug-vxw).
    private var pickedInputID: String?
    private var settling = DictationSettling()
    /// This recording, so a microphone wait or recheck that wakes after a stop or a new start does nothing.
    private var recording = UUID()
    /// A recording is live, its tap installed or a rebuild waiting for its microphone.
    private var capturing: Bool { audio != nil && turn?.live == true }
    private var startedAt = 0.0
    /// The microphone as it was when the tap was installed, and the format the tap reads (#128).
    private var shapeAtStart: DictationAudioShape?
    private let observations = DictationObservations()

    private struct SessionState {
      let category: AVAudioSession.Category
      let mode: AVAudioSession.Mode
      let options: AVAudioSession.CategoryOptions
      let preferred: AVAudioSessionPortDescription?
      init(_ session: AVAudioSession) {
        category = session.category; mode = session.mode; options = session.categoryOptions
        preferred = session.preferredInput
      }
      func restore(_ session: AVAudioSession, deactivate: Bool, turn: DictationTurn) throws {
        let inputCategories: [AVAudioSession.Category] = [.playAndRecord, .record, .multiRoute]
        if inputCategories.contains(session.category), !inputCategories.contains(category) {
          try turn.puttingBack { try session.setPreferredInput(nil) }
        }
        try turn.puttingBack { try session.setCategory(category, mode: mode, options: options) }
        if category == .playAndRecord || category == .record || category == .multiRoute {
          let input = preferred.flatMap { preferred in session.availableInputs?.first { $0.uid == preferred.uid } }
          try turn.puttingBack { try session.setPreferredInput(input) }
        }
        if deactivate, category == .ambient || category == .soloAmbient {
          try turn.puttingBack { try session.setActive(false, options: .notifyOthersOnDeactivation) }
        }
      }

      func restoreAfterDiscovery(_ session: AVAudioSession, activated: Bool, turn: DictationTurn) throws {
        if activated, !AVDictationCapture.keepsDiscoveryActivation(category: category, options: options) {
          // Release our temporary mixing session before restoring a non-mixing or ducking/
          // interrupting category, so an inactive host cannot acquire exclusive audio just by listing inputs.
          // Explicit Refresh may stop a non-mixing host's I/O; do not discard the inputs
          // when AVAudioSession reports that its I/O was busy during deactivation.
          try? turn.puttingBack { try session.setActive(false, options: .notifyOthersOnDeactivation) }
        }
        try restore(session, deactivate: false, turn: turn)
      }
    }

    /// Only hosts that mix without ducking or interrupting others may keep discovery's activation.
    /// `contains`, not `intersection`: interruptSpokenAudioAndMixWithOthers shares mixWithOthers' bit.
    static func keepsDiscoveryActivation(
      category: AVAudioSession.Category, options: AVAudioSession.CategoryOptions
    ) -> Bool {
      DictationRules.keepsDiscoveryActivation(
        ambient: category == .ambient, mixesWithOthers: options.contains(.mixWithOthers),
        ducksOthers: options.contains(.duckOthers),
        interruptsSpokenAudio: options.contains(.interruptSpokenAudioAndMixWithOthers))
    }

    /// The observers run where the system posts and only hand over what they read. On the main queue they would hold
    /// the poster until the main thread is free, and a `stop` waiting there for the audio queue would hold them both.
    init(logger: @escaping BugLogger, queue: DictationAudioQueue = .shared) {
      self.queue = queue
      // An app's logger has only ever heard from its dictation on the main thread.
      self.logger = { event, fields in DispatchQueue.main.async { logger(event, fields) } }
      observe(AVAudioSession.routeChangeNotification) { notification in
        // Read here, as the notification posts, not when the hop below runs (#139: main-thread stalls sit between).
        let reason = Self.reasonName(notification)
        let before =
          (notification.userInfo?[AVAudioSessionRouteChangePreviousRouteKey] as? AVAudioSessionRouteDescription)
          .map { $0.inputs.map(\.portType.rawValue) } ?? []
        let route = AVAudioSession.sharedInstance().currentRoute
        let after = route.inputs.map(\.portType.rawValue)
        let now = route.inputs.first?.uid
        let posted = ProcessInfo.processInfo.systemUptime
        return { $0.routeChanged(reason: reason, before: before, after: after, now: now, posted: posted) }
      }
      observe(.AVAudioEngineConfigurationChange) { notification in
        let source = (notification.object as AnyObject?).map(ObjectIdentifier.init)
        return { $0.engineChanged(source: source) }
      }
      observe(AVAudioSession.interruptionNotification) { notification in
        let info = notification.userInfo
        let type = info?[AVAudioSessionInterruptionTypeKey] as? UInt
        let reason = info?[AVAudioSessionInterruptionReasonKey] as? UInt
        let options = info?[AVAudioSessionInterruptionOptionKey] as? UInt
        let wasSuspended = info?[AVAudioSessionInterruptionWasSuspendedKey] as? Bool
        let posted = ProcessInfo.processInfo.systemUptime
        return { capture in
          let event = DictationInterruptionEvent(
            sinceStart: posted - capture.startedAt, type: type, reason: reason, options: options,
            wasSuspended: wasSuspended)
          capture.logger("dictation_interruption", event.fields)
          capture.report { $0.onInterruption?(event) }
        }
      }
    }

    /// Reads the notification where it is posted and handles it on the audio queue, while capturing.
    private func observe(
      _ name: Notification.Name, _ read: @escaping @Sendable (Notification) -> @Sendable (AVDictationCapture) -> Void
    ) {
      observations.add(
        NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) {
          [weak self, queue] notification in
          let handle = read(notification)
          _ = queue.run { [weak self] in
            guard let self, self.capturing else { return }
            handle(self)
          }
        })
    }

    /// Tells `NoteDictation` on the main actor, unless the dictation it is about is over by then.
    private func report(_ tell: @escaping @MainActor @Sendable (AVDictationCapture) -> Void) {
      guard let turn else { return }
      DispatchQueue.main.async { [weak self] in
        MainActor.assumeIsolated {
          guard let self, turn.live else { return }
          tell(self)
        }
      }
    }

    private func failed(_ message: String, _ fields: [String: JSONValue]) {
      report { $0.onFailure?(message, fields) }
    }

    /// #133, #139, #142: every route change while capturing is logged with why and what moved. It never stops
    /// dictation: the engine change that comes with the input moving rebuilds onto the new input.
    private func routeChanged(reason: String, before: [String], after: [String], now: String?, posted: Double) {
      let since = posted - startedAt
      let back = DictationRules.backOnPick(picked: pickedInputID, current: now, tapInput: inputAtStart)
      let action = DictationRules.routeChange(inputChanged: now != inputAtStart, backOnPick: back)
      let fields = DictationRules.routeChangeFields(
        sinceStart: since, reason: reason, inputBefore: before, inputAfter: after, inputAtStart: inputAtStart,
        inputNow: now, picked: pickedInputID, action: action)
      logger("dictation_route_change", fields)
    }

    private static func reasonName(_ notification: Notification) -> String {
      guard let raw = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
        let reason = AVAudioSession.RouteChangeReason(rawValue: raw)
      else { return "unknown" }
      switch reason {
      case .newDeviceAvailable: return "new_device_available"
      case .oldDeviceUnavailable: return "old_device_unavailable"
      case .categoryChange: return "category_change"
      case .override: return "override"
      case .wakeFromSleep: return "wake_from_sleep"
      case .noSuitableRouteForCategory: return "no_suitable_route"
      case .routeConfigurationChange: return "route_configuration_change"
      case .unknown: return "unknown"
      @unknown default: return "other_\(raw)"
      }
    }

    private func configure(_ session: AVAudioSession) throws {
      try session.setCategory(
        .playAndRecord, mode: .default,
        options: [.mixWithOthers, .defaultToSpeaker, .allowBluetoothHFP])
    }

    func availableMicrophones(turn: DictationTurn) throws -> [BugMicrophone] {
      let session = AVAudioSession.sharedInstance()
      let before = SessionState(session)
      var configured = false, activated = false
      func putBack() throws {
        guard configured else { return }
        try puttingBack { try before.restoreAfterDiscovery(session, activated: activated, turn: turn) }
      }
      do {
        try turn.opening(hostBusy: hostMicrophoneBusy) {
          configured = true
          try configure(session)
        }
        try turn.opening(hostBusy: hostMicrophoneBusy) { try session.setActive(true) }
        activated = true
        let inputs = (session.availableInputs ?? []).map {
          BugMicrophone(id: $0.uid, name: $0.portName, kind: $0.portType.rawValue)
        }
        try putBack()
        return inputs
      } catch {
        try? putBack()
        throw error
      }
    }

    func start(preferredInputID: String?, turn: DictationTurn) throws -> AsyncStream<Data> {
      stop(); restore()
      self.turn = turn
      laps = DictationLaps()
      engine = AVAudioEngine()
      startFailureState = [:]
      let session = AVAudioSession.sharedInstance()
      do {
        try turn.opening(hostBusy: hostMicrophoneBusy) {
          try timed(.category) {
            saved = SessionState(session)
            try configure(session)
          }
        }
        try turn.opening(hostBusy: hostMicrophoneBusy) { try timed(.activate) { try session.setActive(true) } }
        try turn.opening(hostBusy: hostMicrophoneBusy) {
          try timed(.input) {
            let preferred = session.availableInputs?.first { $0.uid == preferredInputID }
            if preferredInputID != nil, preferred == nil { throw DictationCaptureError.microphoneUnavailable }
            try session.setPreferredInput(preferred)
          }
        }
        let (stream, continuation) = AsyncStream<Data>.makeStream(bufferingPolicy: .bufferingOldest(32))
        audio = continuation
        turn.hold(continuation)
        settling = DictationSettling()
        recording = UUID()
        pickedInputID = preferredInputID
        startedAt = ProcessInfo.processInfo.systemUptime
        let format = try turn.opening(hostBusy: hostMicrophoneBusy) {
          timed(.format) {
            engine = AVAudioEngine()
            return engine.inputNode.outputFormat(forBus: 0)
          }
        }
        guard
          DictationRules.micReady(sampleRate: format.sampleRate, channels: Int(format.channelCount), waited: 0) == .arm
        else { throw DictationCaptureError.noAudioFormat }
        try turn.opening(hostBusy: hostMicrophoneBusy) {
          try timed(.engine) { try startEngine(continuation, format: format, inputID: currentInputID, turn: turn) }
        }
        laps.opened(at: ProcessInfo.processInfo.systemUptime)
        return stream
      } catch {
        if !(error is CancellationError) {
          startFailureState = audioState.merging([
            "capture_error": .string((error as? DictationCaptureError)?.name ?? "system")
          ]) { first, _ in first }
        }
        stop(); restore(); throw error
      }
    }

    private func timed<Value>(_ call: DictationLaps.Start, _ work: () throws -> Value) rethrows -> Value {
      let began = ProcessInfo.processInfo.systemUptime
      defer { laps.add(call, seconds: ProcessInfo.processInfo.systemUptime - began) }
      return try work()
    }

    private func timed<Value>(_ call: DictationLaps.Stop, _ work: () throws -> Value) rethrows -> Value {
      let began = ProcessInfo.processInfo.systemUptime
      defer { laps.add(call, seconds: ProcessInfo.processInfo.systemUptime - began) }
      return try work()
    }

    /// #163: what a failed start copies with its error, read before the session is restored.
    var audioState: [String: JSONValue] {
      let session = AVAudioSession.sharedInstance()
      let route = session.currentRoute
      let format = engine.inputNode.outputFormat(forBus: 0)
      return [
        "category": .string(session.category.rawValue),
        "mode": .string(session.mode.rawValue),
        "route_in": .string(route.inputs.map(\.portType.rawValue).joined(separator: ",")),
        "route_out": .string(route.outputs.map(\.portType.rawValue).joined(separator: ",")),
        "inputs": .string((session.availableInputs ?? []).map(\.portType.rawValue).joined(separator: ",")),
        "format_sample_rate": .double(format.sampleRate),
        "format_channels": .int(Int(format.channelCount)),
      ]
    }

    /// A fresh engine whose tap reads the input's current format into the dictation's one audio stream. Starting
    /// dictation runs it once; an early engine change runs it again, and the provider hears no gap but the change.
    private func startEngine(
      _ continuation: AsyncStream<Data>.Continuation, format: AVAudioFormat, inputID: String?, turn: DictationTurn
    ) throws {
      let input = engine.inputNode
      let encoder = try DictationPCMEncoder(input: format)
      shapeAtStart = Self.shape(AVAudioSession.sharedInstance())
      let owner = UUID(); generation = owner
      let first = DictationFirstBuffer()
      try turn.startingEngine(
        installTap: {
          input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self, queue] buffer, _ in
            if first.take() {
              turn.hearAudio()
              let arrived = ProcessInfo.processInfo.systemUptime
              _ = queue.run { [weak self] in
                guard let self, self.generation == owner else { return }
                self.laps.firstAudio(at: arrived)
              }
            }
            guard let data = encoder.encode(buffer) else { return }
            if case .dropped = continuation.yield(data) {
              continuation.finish()
              _ = queue.run { [weak self] in
                guard let self, self.generation == owner else { return }
                self.failed(DictationProviderError.audioOverflow.localizedDescription, ["where": "audio_overflow"])
              }
            }
          }
          tapInstalled = true
        },
        prepare: { engine.prepare() },
        start: { try engine.start() })
      inputAtStart = inputID
    }

    /// #128, #142, bug-vxw: every engine reconfiguration while capturing is logged with what changed and what
    /// `DictationSettling` made of it. A stopped engine is rebuilt on the input as it is now, at its format, so dictation
    /// follows the route and the words so far stay; a rebuild's own change is looked at again once its window is up;
    /// a run of rebuilds, or a rebuild that fails, stops it, the copied error carrying the same fields.
    private func engineChanged(source: ObjectIdentifier?) {
      let uptime = ProcessInfo.processInfo.systemUptime
      let token = recording
      let running = engine.isRunning
      let action = settling.engineChanged(running: running, now: uptime)
      var fields = engineFields(source: source, running: running, now: uptime, action: action)
      if action == .recheck, let recheckDeadline = settling.recheckDeadline {
        let delay = recheckDeadline - uptime
        fields["recheck_ms"] = .int(Int((delay * 1000).rounded()))
        queue.run(after: delay) { [weak self] in
          guard let self, self.recording == token, self.capturing else { return }
          self.recheckDue(source: source)
        }
      }
      logger("dictation_engine_config", fields)
      guard action == .rebuild || action == .fail else { return }
      settle(action, fields, fromRecheck: false)
    }

    private func recheckDue(source: ObjectIdentifier?) {
      let uptime = ProcessInfo.processInfo.systemUptime
      let running = engine.isRunning
      let action = settling.recheckDue(running: running)
      var fields = engineFields(source: source, running: running, now: uptime, action: action)
      fields["recheck"] = .bool(true)
      logger("dictation_engine_config", fields)
      settle(action, fields, fromRecheck: true)
    }

    private func engineFields(
      source: ObjectIdentifier?, running: Bool, now: Double, action: DictationEngineChange
    )
      -> [String: JSONValue]
    {
      DictationRules.engineChangeFields(
        sinceStart: now - startedAt, thisEngine: source == ObjectIdentifier(engine), running: running,
        before: shapeAtStart, after: Self.shape(AVAudioSession.sharedInstance()), action: action)
    }

    private static let stoppedMessage = "The microphone stopped. Your note is still here."

    private func settle(_ action: DictationEngineChange, _ fields: [String: JSONValue], fromRecheck: Bool) {
      switch action {
      case .ignore, .recheck, .settling, .hostBusy: return
      case .fail: failed(Self.stoppedMessage, fields)
      case .rebuild:
        if engine.isRunning { engine.stop() }
        if tapInstalled { engine.inputNode.removeTap(onBus: 0); tapInstalled = false }
        rebuild(fields, began: ProcessInfo.processInfo.systemUptime, token: recording, fromRecheck: fromRecheck)
      }
    }

    /// bug-vxw: start the engine again on the input as it is now. A microphone that reads no format yet (0 Hz) is
    /// waited for, up to two seconds, or before the first audio as long as a start may take (bug-11qz); any other error,
    /// or no format by then, stops dictation. The session's category and input are never set again here, so the rebuild
    /// stays on the microphone the route is on.
    private func rebuild(_ fields: [String: JSONValue], began: Double, token: UUID, fromRecheck: Bool) {
      guard recording == token, capturing, let audio, let turn else { return }
      engine = AVAudioEngine()
      let format = engine.inputNode.outputFormat(forBus: 0)
      let uptime = ProcessInfo.processInfo.systemUptime
      let waited = uptime - began
      let limit = DictationRules.micWait(heardAudio: laps.heardAudio)
      switch DictationRules.micReady(
        sampleRate: format.sampleRate, channels: Int(format.channelCount), waited: waited, limit: limit)
      {
      case .arm:
        // bug-gpw: the last moment before the microphone is reopened, at once, after a wait or after a recheck.
        if DictationRules.recovery(.rebuild, hostBusy: hostMicrophoneBusy?() ?? false) == .hostBusy {
          settling.rebuildEnded(startedAt: nil)
          let stop = DictationRules.hostBusyStop(fields, waited: waited)
          logger("dictation_engine_config", stop.state)
          failed(stop.message, stop.state)
          return
        }
        let input = currentInputID
        if fromRecheck, !settling.canArmRecheck(inputAtStart: inputAtStart, input: input, now: uptime) {
          settling.rebuildEnded(startedAt: nil)
          failed(Self.stoppedMessage, fields.merging(["action": "fail"]) { _, action in action })
          return
        }
        do {
          try startEngine(audio, format: format, inputID: input, turn: turn)
          settling.rebuildEnded(startedAt: ProcessInfo.processInfo.systemUptime)
          logger(
            "dictation_engine_rebuilt",
            [
              "sample_rate": .double(format.sampleRate),
              "input": shapeAtStart.map { .string($0.inputPorts.joined(separator: ",")) } ?? .null,
              "mic_wait_ms": .int(Int((waited * 1000).rounded())),
            ])
        } catch is CancellationError {
          return
        } catch {
          rebuildFailed(fields, error: error, waited: waited)
        }
      case .wait(let delay):
        queue.run(after: delay) { [weak self] in
          self?.rebuild(fields, began: began, token: token, fromRecheck: fromRecheck)
        }
      case .giveUp:
        rebuildFailed(fields, error: DictationCaptureError.noAudioFormat, waited: waited)
      }
    }

    private func rebuildFailed(_ fields: [String: JSONValue], error: Error, waited: Double) {
      settling.rebuildEnded(startedAt: nil)
      let ns = error as NSError
      failed(
        Self.stoppedMessage,
        fields.merging(
          [
            "rebuild_error": .string(error.localizedDescription), "domain": .string(ns.domain),
            "code": .int(ns.code),
            "mic_wait_ms": .int(Int((waited * 1000).rounded())),
          ]) { first, _ in first })
    }

    private static func shape(_ session: AVAudioSession) -> DictationAudioShape {
      let route = session.currentRoute
      return DictationAudioShape(
        sampleRate: session.sampleRate, channels: session.inputNumberOfChannels,
        inputPorts: route.inputs.map(\.portType.rawValue), outputPorts: route.outputs.map(\.portType.rawValue),
        ioBufferDuration: session.ioBufferDuration)
    }

    func stop() {
      generation = UUID()
      recording = UUID()
      audio?.finish(); audio = nil
      guard engine.isRunning || tapInstalled else { return }
      timed(.engineStop) {
        if engine.isRunning { engine.stop() }
        if tapInstalled { engine.inputNode.removeTap(onBus: 0) }
        tapInstalled = false
      }
    }

    func restore() {
      guard let saved, let turn else { return }
      self.saved = nil
      do {
        try puttingBack {
          try timed(.restore) { try saved.restore(AVAudioSession.sharedInstance(), deactivate: true, turn: turn) }
        }
      } catch {
        logger("error", ["where": "dictation_restore", "message": "Audio session settings could not be restored"])
      }
    }

    /// bug-tk1: every stop and listing comes through here, so this is where the app holding the microphone keeps its
    /// session.
    private func puttingBack(_ restore: () throws -> Void) throws {
      guard DictationRules.restoresSession(hostBusy: hostMicrophoneBusy?() ?? false) else {
        logger("dictation_restore_skipped", DictationRules.restoreSkipped)
        return
      }
      do { try restore() } catch is CancellationError {
        logger("dictation_restore_skipped", ["why": "abandoned"])
      }
    }
  }

  /// Accessed only by the serial audio tap: true for its first buffer alone.
  private final class DictationFirstBuffer: @unchecked Sendable {
    private var taken = false
    func take() -> Bool {
      defer { taken = true }
      return !taken
    }
  }

  /// Accessed only by the serial audio tap, which converts before transferring owned Data across actors.
  private final class DictationPCMEncoder: @unchecked Sendable {
    private let format: AVAudioFormat
    private let converter: AVAudioConverter
    init(input: AVAudioFormat) throws {
      guard
        let format = AVAudioFormat(
          commonFormat: .pcmFormatInt16, sampleRate: 16_000,
          channels: 1, interleaved: true),
        let converter = AVAudioConverter(from: input, to: format)
      else { throw DictationProviderError.invalidResponse }
      self.format = format; self.converter = converter
    }
    func encode(_ input: AVAudioPCMBuffer) -> Data? {
      let count = AVAudioFrameCount(Double(input.frameLength) * format.sampleRate / input.format.sampleRate) + 64
      guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count) else { return nil }
      var fed = false
      var error: NSError?
      converter.convert(to: output, error: &error) { _, status in
        if fed { status.pointee = .noDataNow; return nil }
        fed = true; status.pointee = .haveData; return input
      }
      guard error == nil, output.frameLength > 0, let samples = output.int16ChannelData else { return nil }
      return Data(bytes: samples[0], count: Int(output.frameLength) * 2)
    }
  }

  private final class DictationObservations: @unchecked Sendable {
    private var tokens: [NSObjectProtocol] = []
    func add(_ token: NSObjectProtocol) { tokens.append(token) }
    deinit { for token in tokens { NotificationCenter.default.removeObserver(token) } }
  }
#endif
