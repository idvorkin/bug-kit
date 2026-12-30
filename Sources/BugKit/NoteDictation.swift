import Foundation

/// How dictated words join what was typed (CG #239): after it, with one space; nothing typed, just the words.
public enum DictationText {
  public static func merge(before: String, spoken: String) -> String {
    let typed = before.trimmingCharacters(in: .whitespacesAndNewlines)
    return typed.isEmpty ? spoken : "\(typed) \(spoken)"
  }
}

/// Speaking after a pause adds to the note, never replaces it (CG #249: "when I stop talking the input gets
/// replaced"). The recogniser can start a fresh transcription after a pause (on-device recognition does), each
/// result then holding only the new stretch of speech. The note is what was typed, then every finished stretch, then
/// the one being heard. Whether a restart after a pause is the cause is what `dictation_pause` is there to show.
public struct DictationJoin: Equatable, Sendable {
  /// What was typed when listening began, then every finished stretch of speech.
  public var kept: String { completed.reduce(typed) { Self.join($0, $1.text) } }
  /// The stretch being heard now, as the recogniser last gave it.
  public private(set) var current = ""
  private var currentStart: Double?
  private var currentObservedAudioEnd: Double?
  private let typed: String
  /// Finished stretches with their clock range; an untimed stretch ends at the audio submitted before it.
  private var completed: [Stretch] = []
  /// When the stretch being heard last ended, in seconds from the start of listening.
  public private(set) var currentEnd: Double = 0

  public init(typed: String) {
    self.typed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// The whole note so far.
  public var note: String { Self.join(kept, current) }

  /// One result from the recogniser: its text and when its first and last words were spoken, in seconds from the
  /// start of listening. Pass isFinal for the recognizer's final result so text corrections do not look
  /// like a restarted partial. observedAudioEnd is the duration of audio already submitted when this
  /// result is observed; it bounds an untimed transcript. Without either word timing or this bound,
  /// results are treated as revisions. Returns true when a new stretch begins.
  @discardableResult
  public mutating func update(
    text: String, firstStart: Double, lastEnd: Double, isFinal: Bool = false, observedAudioEnd: Double? = nil
  ) -> Bool {
    let text = Self.once(text.trimmingCharacters(in: .whitespacesAndNewlines))
    // Empty terminal results carry no replacement words.
    guard !text.isEmpty else { return false }
    var fresh = false
    var after = false
    if let start = currentStart, !current.isEmpty, !text.isEmpty {
      // A result outside the prior timed interval is new speech. A shorter non-final result on a
      // reset clock preserves the existing on-device pause/restart behavior.
      // On-device partials can report zero-duration segments until their timing is revised. A later
      // timestamp alone cannot prove new speech if the earlier stretch never had a valid duration.
      let timed = currentEnd > start
      if timed {
        after = firstStart >= currentEnd - 0.05 && firstStart > start
      } else if let bound = currentObservedAudioEnd, bound > start {
        // All previously recognized words must lie within the submitted audio. A revised start
        // inside that audio is not evidence of a new stretch, even if the first word changes.
        after = firstStart >= bound && firstStart > start
      }
      let restarted =
        !isFinal && timed
        && text.count < current.count && Self.firstWord(text) != Self.firstWord(current)
      fresh = after || restarted
    }
    // A final transcript may revise the completed stretches as well as the current one. When it reaches
    // the current end from before the current start, and every stretch so far lies in order on one clock,
    // it replaces the stretches it overlaps; earlier untouched ones stay. After a clock reset or without
    // ranges the overlap is ambiguous, so completed speech is kept and the final revises the current stretch.
    if isFinal, !after, let start = currentStart, firstStart < start, lastEnd >= currentEnd - 0.05,
      Self.ordered(completed + [Stretch(text: current, start: start, end: max(currentEnd, start))]),
      let covered = completed.firstIndex(where: { $0.end > firstStart })
    {
      completed.removeSubrange(covered...)
    }
    if fresh, let start = currentStart {
      completed.append(
        Stretch(
          text: current, start: start,
          end: currentEnd > start ? currentEnd : currentObservedAudioEnd ?? start))
    }
    current = text
    currentStart = firstStart
    currentEnd = lastEnd
    currentObservedAudioEnd = observedAudioEnd
    return fresh
  }

  private struct Stretch: Equatable, Sendable {
    let text: String
    let start: Double
    let end: Double
  }

  private static func ordered(_ stretches: [Stretch]) -> Bool {
    zip(stretches, stretches.dropFirst()).allSatisfy { $0.end > $0.start && $1.start >= $0.end - 0.05 }
  }

  private static func join(_ a: String, _ b: String) -> String {
    a.isEmpty ? b : b.isEmpty ? a : "\(a) \(b)"
  }

  /// #113 (CG #822): on-device recognition can hand over one transcript that is the phrase twice with nothing between
  /// ("…to archiveI should…"). No one says that, so it is kept once; a phrase of one word, or one repeated with a
  /// space or a comma, is speech and stays as spoken.
  private static func once(_ text: String) -> String {
    guard text.count.isMultiple(of: 2) else { return text }
    let half = text.prefix(text.count / 2)
    guard half.contains(" "), let last = half.last, !last.isWhitespace, !last.isPunctuation,
      text.hasSuffix(half)
    else { return text }
    return String(half)
  }

  private static func firstWord(_ s: String) -> Substring {
    s.split(separator: " ").first.map { $0.lowercased()[...] } ?? ""
  }
}

// The dictation's state machine builds on macOS too, so the host tests drive it with a fake capture, provider and
// permissions; only the system microphone, Apple Speech and their permission prompts (below) are iOS only.
#if os(iOS) || os(macOS)
  import Combine

  /// The microphone's live input level: 0 (silence) to 1 (full scale), smoothed and updated about 20 times a second
  /// while listening, and 0 whenever not listening.
  @MainActor
  public final class DictationInputLevel: ObservableObject {
    @Published public private(set) var value: Double
    init(_ value: Double = 0) { self.value = value }
    func set(_ value: Double) { if self.value != value { self.value = value } }
  }

  /// Dictates through Apple Speech by default, or an app-supplied streaming provider.
  /// Microphone picks apply to the next dictation. Stop/Log it drains final words; cancel discards late callbacks.
  @MainActor
  public final class NoteDictation: ObservableObject {
    @Published public private(set) var listening = false {
      didSet {
        if !listening { meter.reset(); level.set(0) }
        markBusy()
      }
    }
    /// How loud the microphone is while listening, in its own object so only the meter redraws 20 times a second,
    /// not every view that observes the dictation. `BugInputLevelMeter(level:)` draws it.
    public let level = DictationInputLevel()
    /// From the tap until the microphone's first audio: only then is it `listening`, so words are never said to nothing.
    @Published public private(set) var starting = false { didSet { markBusy() } }
    /// The microphone has been opening for 5 s and no audio has come (bug-11qz): show `noSoundNotice`. It goes on trying
    /// and ends as a failed start at 15 s; `finish` and `stop` end it at any time.
    @Published public private(set) var noSoundYet = false
    public static let noSoundNotice = "No sound from the microphone yet"
    @Published public private(set) var refreshingMicrophones = false
    @Published public private(set) var processing = false { didSet { markBusy() } }
    @Published public private(set) var problem: String?
    @Published public private(set) var problemState: [String: JSONValue] = [:]
    /// A dictation stopped for something that is not a bug (bk-983: another app, such as a dictation keyboard, took
    /// the microphone): one line to show, which the person taps to dictate again. It is never a `problem`, so it
    /// files no automatic report. Cleared when dictation starts again, when `stop` (cancel or close) or `abandon` is
    /// called and when a fresh report begins; a restart from it that fails shows it again.
    @Published public private(set) var notice: String?
    /// The notice when another app takes the microphone.
    public static let micTakenNotice = "Mic taken by another app, tap to resume"
    @Published public private(set) var microphones: [BugMicrophone] = []
    @Published public private(set) var selectedMicrophoneID: String?

    public var busy: Bool { starting || listening || processing || refreshingMicrophones }
    public var selectedMicrophoneName: String {
      microphones.first { $0.id == selectedMicrophoneID }?.name
        ?? (selectedMicrophoneID == nil ? "Automatic" : "Saved microphone")
    }
    /// Story 103: no install and no question from the tap until the last words are in.
    private let busyMark: BugKitBusyMark
    private func markBusy() { busyMark.set(starting || listening || processing ? .recording : nil) }
    private static let microphoneKey = "bugkit.dictation_microphone"
    private let logger: BugLogger
    private let factory: @MainActor @Sendable () -> any BugDictationProvider
    private let capture: any DictationCapture
    /// The capture's audio calls, on their own queue (bug-11qz).
    private let audio: DictationAudio
    private let permissions: DictationPermissions
    private let defaults: UserDefaults
    let hostMicrophoneBusy: @MainActor () -> Bool
    /// bug-0pg: the app taking the microphone for this dictation, asked once just before it opens; nil takes nothing.
    let hostAcquireMicrophone: (@MainActor () -> Bool)?
    /// bug-9s9: the app taking its floor back, called once when a dictation that took it ends; nil hands nothing back.
    let hostReleaseMicrophone: (@MainActor () -> Void)?
    /// True from a take the app granted until the dictation ends and `hostReleaseMicrophone` is called.
    private var holdsHostMicrophone = false
    /// The longest a stop waits for the provider before it fails.
    private let finishCap: Duration
    /// How long the microphone may give no audio before the screen says so, and before the start has failed.
    private let firstAudioWait: (notice: Duration, limit: Duration)
    /// Waits out `firstAudioWait`'s times. Replaced in tests.
    private let sleep: @MainActor @Sendable (Duration) async throws -> Void
    /// Returns once the screen shows what was last published.
    private let drawn: @MainActor () async -> Void
    private var meter = DictationLevel()
    private var provider: (any BugDictationProvider)?
    private var startTask: Task<Void, Never>?
    private var audioTask: Task<Void, Never>?
    private var resultTask: Task<Void, Never>?
    private var finishTask: Task<Void, Never>?
    private var waitTask: Task<Void, Never>?
    private var finishWaiters: [CheckedContinuation<Bool, Never>] = []
    private var ending = false
    /// The final words are in and only the microphone's closing is left, so the finish can't time out any more.
    private var drained = false
    /// The dictation is over but for its microphone, which the audio queue is closing.
    private var closing = false
    /// This dictation's turn at the microphone, from just before it opens until it is closed; nil when it never got there.
    private var turn: DictationTurn?
    /// The microphone is open, with or without its first audio.
    private var opened = false
    private var owner = UUID()
    /// This dictation lost the microphone to another app, or is restarting after that and is not listening yet: its
    /// failures are logged and keep the notice, and never become a `problem`.
    private var micTaken = false
    /// The audio session and route while no sound came, for the copied error; empty while the audio queue is held up.
    private(set) var silentState: [String: JSONValue] = [:]
    private var typed = ""
    private var onText: (@MainActor @Sendable (String) -> Void)?

    init(
      logger: @escaping BugLogger, providerFactory: @escaping @MainActor @Sendable () -> any BugDictationProvider,
      capture: any DictationCapture, permissions: DictationPermissions, defaults: UserDefaults,
      hostMicrophoneBusy: @escaping @MainActor () -> Bool = { false },
      hostAcquireMicrophone: (@MainActor () -> Bool)? = nil,
      hostReleaseMicrophone: (@MainActor () -> Void)? = nil, finishCap: Duration = .seconds(10),
      firstAudioWait: (notice: Duration, limit: Duration) = (
        .seconds(DictationSettling.firstAudioNotice), .seconds(DictationSettling.firstAudioLimit)
      ),
      sleep: @escaping @MainActor @Sendable (Duration) async throws -> Void = {
        try await Task.sleep(for: $0, clock: .suspending)
      },
      audioQueue: DictationAudioQueue = .shared, drawn: @escaping @MainActor () async -> Void = {},
      busySignal: BugKitBusy = .shared
    ) {
      busyMark = BugKitBusyMark(in: busySignal)
      self.finishCap = finishCap; self.firstAudioWait = firstAudioWait; self.sleep = sleep; self.drawn = drawn
      self.hostAcquireMicrophone = hostAcquireMicrophone; self.hostReleaseMicrophone = hostReleaseMicrophone
      self.logger = logger; self.factory = providerFactory; self.capture = capture
      self.permissions = permissions; self.defaults = defaults
      self.hostMicrophoneBusy = hostMicrophoneBusy
      audio = DictationAudio(capture: capture, queue: audioQueue, hostBusy: hostMicrophoneBusy)
      selectedMicrophoneID = defaults.string(forKey: Self.microphoneKey)
      capture.onFailure = { [weak self] message, state in
        self?.inputLost(message, state)
      }
      capture.onInterruption = { [weak self] event in
        guard let self, self.turn?.live == true else { return }
        switch event.action {
        case .ignore: return
        case .fail:
          self.inputLost("The microphone was interrupted. Your note is still here.", ["where": "interruption"])
        case .micTaken:
          self.micTaken = true
          self.notice = Self.micTakenNotice
          self.logger("dictation_mic_taken", event.fields.merging(["where": "interruption"]) { _, fixed in fixed })
          self.endCapture(why: "mic_taken")
        }
      }
    }

    /// bug-28f: a dictation dropped while busy (the view or model that owned it went away mid-dictation, and nobody
    /// called `stop`) still ends "once, by any path": capture stops, the audio session is put back, the provider is
    /// cancelled, `dictation_stop` is logged with `why: deinit`, and a floor the app granted is handed back once.
    /// Its tasks hold it weakly, so nothing else would. On the main thread (where the last reference to a main-actor
    /// object almost always goes) it happens before `deinit` returns; elsewhere, on the main actor right after.
    deinit {
      startTask?.cancel(); audioTask?.cancel(); resultTask?.cancel(); finishTask?.cancel(); waitTask?.cancel()
      // A provider is held from start until the dictation ends (`halt` or `complete` clear it), so it says "busy"
      // without reading the published flags, which a nonisolated deinit cannot.
      let release = holdsHostMicrophone ? hostReleaseMicrophone : nil
      guard provider != nil || release != nil else { return }
      let audio = self.audio, turn = self.turn, backend = ending ? nil : provider, logger = self.logger
      let heard = turn?.heardAudio == true
      let end: @MainActor () -> Void = {
        let closed = turn.map(audio.closeNow) ?? [:]
        logger("dictation_stop", NoteDictation.stopFields(closed, why: "deinit", heardAudio: heard))
        release?()
        Task { await backend?.cancel() }
      }
      if Thread.isMainThread {
        MainActor.assumeIsolated { end() }
      } else {
        Task { @MainActor in end() }
      }
    }

    private func inputLost(_ message: String, _ state: [String: JSONValue]) {
      guard turn?.live == true else { return }
      // #128: the capture says where it failed (an engine reconfiguration, an interruption, an audio overflow;
      // a route change no longer fails, #142).
      fail(message, state.merging(["where": "audio_route"]) { first, _ in first })
      endCapture(why: "input_lost")
    }

    /// Ends capture before returning, so no later capture event is heard, then drains the final words.
    private func endCapture(why: String) {
      let generation = owner
      endListening()
      Task {
        guard owner == generation else { return }
        _ = await finish(why: why)
      }
    }

    /// Refreshes iOS inputs without recording. Category/mode/options/preferred input are restored afterward.
    /// Skipped while the host records, because listing inputs reconfigures the shared audio session.
    /// `hostMicrophoneBusy` is checked live: again after the permission prompt, right before listing.
    public func refreshMicrophones() async {
      guard !busy, !hostMicrophoneBusy() else { return }
      let generation = owner
      refreshingMicrophones = true
      defer { if owner == generation { refreshingMicrophones = false } }
      let granted = await permissions.microphone()
      guard owner == generation, !Task.isCancelled else { return }
      refreshingMicrophones = false
      guard granted else { fail("The microphone is off for this app (Settings)", ["mic": "denied"]); return }
      guard !hostMicrophoneBusy() else { return }
      do {
        // A `stop` meanwhile waits for the listing, which puts the app's session back itself.
        let turn = DictationTurn()
        refreshingMicrophones = true; self.turn = turn
        let listed: Result<[BugMicrophone], any Error>
        do { listed = .success(try await audio.microphones(turn: turn)) } catch { listed = .failure(error) }
        guard owner == generation else { return }
        self.turn = nil; refreshingMicrophones = false
        microphones = try listed.get()
        if let selectedMicrophoneID, !microphones.contains(where: { $0.id == selectedMicrophoneID }) {
          selectMicrophone(nil)
          logger("dictation_input_unavailable", [:])
        }
      } catch is DictationTurn.HostBusy {
        return
      } catch { fail("Microphones could not be listed", ["where": "inputs"]) }
    }

    /// Back to Automatic, also mid-start (when `selectMicrophone` declines because dictation is busy).
    private func forgetMicrophone() {
      selectedMicrophoneID = nil
      defaults.removeObject(forKey: Self.microphoneKey)
    }

    public func selectMicrophone(_ id: String?) {
      guard !busy, id == nil || microphones.contains(where: { $0.id == id }) else { return }
      selectedMicrophoneID = id
      defaults.set(id, forKey: Self.microphoneKey)
      logger("dictation_input_selected", ["input": id.map(JSONValue.string) ?? .null])
    }

    public func toggle(note: String, onText: @escaping @MainActor @Sendable (String) -> Void) {
      if listening || starting {
        Task { _ = await finish(why: "tap") }
      } else if !busy, !hostMicrophoneBusy() {
        start(note: note, onText: onText)
      }
    }

    /// Restarts a carried dictation; a busy host surfaces `start`'s usual problem instead of doing nothing.
    func startCarried(note: String, onText: @escaping @MainActor @Sendable (String) -> Void) -> Bool {
      guard !busy else { return false }
      start(note: note, onText: onText)
      return true
    }

    private func start(note: String, onText: @escaping @MainActor @Sendable (String) -> Void) {
      problem = nil; problemState = [:]
      micTaken = notice != nil; notice = nil
      turn = nil; opened = false; drained = false; noSoundYet = false; silentState = [:]
      owner = UUID()
      let generation = owner
      typed = note; self.onText = onText
      let backend = factory()
      provider = backend
      starting = true
      let shown = Task { [drawn] in await drawn() }
      startTask = Task { [weak self] in
        guard let self else { return }
        var stage = "permissions"
        var audioState: [String: JSONValue] = [:]
        do {
          if backend.requiresSpeechAuthorization, !(await self.permissions.speech()) {
            throw DictationPermissionError.speech
          }
          try Task.checkCancellation()
          guard await self.permissions.microphone() else { throw DictationPermissionError.microphone }
          try Task.checkCancellation()
          guard self.owner == generation else { return }
          guard !self.hostMicrophoneBusy() else { throw DictationPermissionError.microphoneBusy }
          stage = "provider"
          let results = try await backend.start()
          try Task.checkCancellation()
          guard self.owner == generation else { await backend.cancel(); return }
          let onDevice = await backend.onDeviceRecognition
          try Task.checkCancellation()
          guard self.owner == generation else { await backend.cancel(); return }
          // The tap is answered on screen before the audio session can hold anything up; mostly it long has been.
          await shown.value
          try Task.checkCancellation()
          guard self.owner == generation else { await backend.cancel(); return }
          guard !self.hostMicrophoneBusy() else { throw DictationPermissionError.microphoneBusy }
          stage = "acquire"
          // bug-0pg: the only place the app's microphone is taken: after a look, before it opens.
          if let acquire = self.hostAcquireMicrophone {
            guard acquire() else { throw DictationPermissionError.microphoneBusy }
            // bug-9s9: from here every end of this dictation (halt or complete) hands the floor back once.
            self.holdsHostMicrophone = true
          }
          stage = "capture"
          let turn = DictationTurn()
          self.turn = turn
          self.waitForAudio(generation, provider: backend.name)
          let microphone: DictationAudio.Opened
          do {
            do {
              microphone = try await self.audio.open(preferredInputID: self.selectedMicrophoneID, turn: turn)
            } catch let failure as DictationAudio.OpenFailure
              where failure.error as? DictationCaptureError == .microphoneUnavailable
              && self.selectedMicrophoneID != nil && self.owner == generation
            {
              // #163: a saved microphone that is no longer connected falls back to Automatic, as a refresh would,
              // instead of failing every dictation until the menu is opened.
              let missing = self.selectedMicrophoneID
              self.forgetMicrophone()
              self.logger(
                "dictation_input_unavailable", ["input": missing.map(JSONValue.string) ?? .null, "when": "start"])
              microphone = try await self.audio.open(preferredInputID: nil, turn: turn)
            }
          } catch let failure as DictationAudio.OpenFailure {
            audioState = failure.state
            throw failure.error is DictationTurn.HostBusy ? DictationPermissionError.microphoneBusy : failure.error
          }
          // Whoever ended this dictation while the microphone opened has closed it too.
          guard self.owner == generation, turn.live else { return }
          // The app may have taken the microphone meanwhile (its call), and then keeps it.
          guard !self.hostMicrophoneBusy() else { throw DictationPermissionError.microphoneBusy }
          self.opened = true
          self.logger(
            "dictation_start",
            [
              "provider": .string(backend.name),
              "input": microphone.input.map(JSONValue.string) ?? .null,
              "on_device": onDevice.map(JSONValue.bool) ?? .null,
            ].merging(microphone.laps) { first, _ in first })
          self.audioTask = Task { [weak self] in
            do {
              for await chunk in microphone.audio {
                try Task.checkCancellation()
                self?.hear(chunk, generation)
                try await backend.appendAudio(chunk)
              }
            } catch {
              guard !Task.isCancelled else { return }
              self?.end(
                failing: "Speech recognition stopped receiving audio",
                Self.fields(of: error, ["where": "audio_send"]), why: "error", generation)
            }
          }
          self.resultTask = Task { [weak self] in
            do {
              for try await spoken in results {
                guard let self, self.owner == generation, !Task.isCancelled else { return }
                self.onText?(DictationText.merge(before: self.typed, spoken: spoken))
              }
              if let self, self.owner == generation, self.opened {
                self.closeAndEnd(why: "final", finished: true)
              }
            } catch {
              guard !Task.isCancelled else { return }
              self?.end(
                failing: "The speech service stopped unexpectedly", Self.fields(of: error, ["where": "recognizer"]),
                why: "error", generation)
            }
          }
        } catch {
          guard self.owner == generation, !Task.isCancelled else { await backend.cancel(); return }
          let message = (error as? DictationPermissionError)?.localizedDescription ?? "Voice input could not start"
          // #163: what the audio and the permissions were, so the copied error explains itself.
          var fields: [String: JSONValue] = [
            "where": "start", "provider": .string(backend.name), "stage": .string(stage),
            "speech_auth": .string(self.permissions.speechStatus()),
          ]
          fields.merge(audioState) { first, _ in first }
          self.fail(message, Self.fields(of: error, fields))
          self.closeAndEnd(why: "error")
        }
      }
    }

    /// bug-11qz: from the microphone's opening to its first audio, which is when it is listening. A microphone that
    /// gives none is said on screen, then ends as a failed start, also when a call to the system never returns.
    private func waitForAudio(_ generation: UUID, provider name: String) {
      let wait = firstAudioWait
      waitTask = Task { [weak self, sleep] in
        try? await sleep(wait.notice)
        guard !Task.isCancelled else { return }
        self?.saySilent(generation)
        try? await sleep(wait.limit - wait.notice)
        guard !Task.isCancelled else { return }
        self?.failSilent(generation, provider: name)
      }
    }

    private func saySilent(_ generation: UUID) {
      guard owner == generation, starting else { return }
      noSoundYet = true
      let state = audio.state()
      Task { [weak self] in
        let state = await state.value
        if let self, self.owner == generation { self.silentState = state }
      }
      logger("dictation_no_sound_yet", ["opened": .bool(opened)])
    }

    private func failSilent(_ generation: UUID, provider name: String) {
      guard owner == generation, starting else { return }
      let fields: [String: JSONValue] = [
        "where": "start", "stage": opened ? "first_audio" : "capture", "provider": .string(name),
        "speech_auth": .string(permissions.speechStatus()),
        "waited_ms": .int(Int((firstAudioWait.limit / .milliseconds(1)).rounded())),
      ]
      fail(
        "No sound came from the microphone. Your note is still here.",
        fields.merging(silentState) { first, _ in first })
      closeAndEnd(why: "no_audio")
    }

    /// Listening stops at once: no later audio or capture event is this dictation's. The microphone itself closes on the
    /// audio queue, and the app's session is put back there.
    private func endListening() {
      let generation = owner
      opened = false; waitTask?.cancel(); waitTask = nil
      turn?.end()
      processing = true
      // The app hears of each change as it happens and may call `stop` from there, and a published value is stored only
      // after its observers return.
      guard owner == generation else { processing = false; return }
      starting = false; listening = false; noSoundYet = false
    }

    /// Stop capturing and wait for the provider's final words. Concurrent callers share one finish operation.
    /// Returns false if it was cancelled or could not drain them; a save should then leave the dialog open for retry.
    /// A lost microphone whose words then drained returns true, with `problem` still set.
    @discardableResult
    public func finish(why: String) async -> Bool {
      if finishTask != nil || ending || closing {
        return await withCheckedContinuation { finishWaiters.append($0) }
      }
      if starting {
        // Nothing was heard yet, so there is nothing to drain; the microphone may still be opening.
        clearNotice()
        closeAndEnd(why: why)
        return closing ? await withCheckedContinuation { finishWaiters.append($0) } : false
      }
      guard let backend = provider else { return !processing }
      let generation = owner
      endListening()
      guard owner == generation else { return false }
      let closed = turn.map(audio.close)
      let sender = audioTask, results = resultTask
      finishTask = Task { [weak self] in
        do {
          await sender?.value
          try Task.checkCancellation()
          guard self?.owner == generation, self?.ending == false else { return }
          try await backend.finish()
          await results?.value
          guard let self, self.owner == generation, !Task.isCancelled, !self.ending else { return }
          self.drained = true
          let fields = await closed?.value ?? [:]
          guard self.owner == generation else { return }
          self.complete(why: why, fields)
        } catch {
          guard !Task.isCancelled else { return }
          self?.end(
            failing: "Speech recognition could not finish. Your note is still here.", ["where": "finish"], why: "error",
            generation)
        }
      }
      let timeout = Task { [weak self, cap = finishCap] in
        try? await Task.sleep(for: cap)
        guard let self, !Task.isCancelled, self.owner == generation, self.processing, !self.drained else { return }
        self.end(
          failing: "Speech recognition took too long. Your note is still here.", ["where": "finish_timeout"],
          why: "timeout", generation)
      }
      defer { timeout.cancel() }
      return await withCheckedContinuation { finishWaiters.append($0) }
    }

    /// Cancel/close stops immediately, invalidates permission/network callbacks, and preserves the current note.
    /// When it returns the microphone is closed and the app's audio session is its own again, so a call can start on the
    /// next line: it waits for an audio call still under way, for 3 s at most (`dictation_stop` logs the wait).
    /// `finish` never holds the main thread.
    public func stop(why: String) {
      clearNotice()
      halt(why: why)
    }

    /// Ends it like `stop`, with the words so far, but waits for nothing: for an app that has already waited for its
    /// dictation to finish and now starts its own audio. From here the audio session is the app's. An audio call still
    /// under way is this dictation's last on the session, and whatever it opened is closed when it returns.
    public func abandon(why: String) {
      clearNotice()
      let wasBusy = busy
      dropTasks()
      turn.map(audio.abandon)
      settle(why: why, ["abandoned": .bool(true)], wasBusy: wasBusy, finished: false)
    }

    /// A fresh report starts without the last one's notice.
    func clearNotice() { notice = nil }

    /// Ends a dictation that failed. The failure shows at once; then the words the provider had already handed over
    /// reach the note, for at most a second, before everything stops (bug-gabe). `stop` in the meantime ends it
    /// there and then, and its words go nowhere.
    private func end(
      failing message: String, _ fields: [String: JSONValue], why: String, _ generation: UUID
    ) {
      guard owner == generation else { return }
      // The app hears of each change below as it happens and may call `stop` from there: then this is over.
      fail(message, fields)
      guard owner == generation, !ending else { return }
      ending = true
      audioTask?.cancel()
      endListening()
      guard owner == generation else { return }
      _ = turn.map(audio.close)
      let backend = provider, results = resultTask
      Task { [weak self] in
        // Cancelling closes the stream behind what is waiting in it. Either step can hang in a provider that does.
        let (over, signal) = AsyncStream<Void>.makeStream()
        Task {
          await backend?.cancel(); await results?.value; signal.finish()
        }
        let cap = Task {
          try? await Task.sleep(for: .seconds(1)); signal.finish()
        }
        for await _ in over {}
        cap.cancel()
        guard let self, self.owner == generation else { return }
        self.closeAndEnd(why: why)
      }
    }

    /// Over at once, with the microphone closed and the session put back when it returns.
    private func halt(why: String) {
      let wasBusy = busy
      dropTasks()
      let fields = turn.map(audio.closeNow) ?? [:]
      settle(why: why, fields, wasBusy: wasBusy, finished: false)
    }

    /// Over, but busy until the audio queue has closed the microphone and put the session back: every end the app is not
    /// waiting for on the main thread. `finished` is what a `finish` called meanwhile returns.
    private func closeAndEnd(why: String, finished: Bool = false) {
      dropTasks()
      guard let turn else { settle(why: why, [:], wasBusy: true, finished: finished); return }
      let generation = owner
      closing = true
      endListening()
      guard owner == generation else { return }
      let closed = audio.close(turn)
      Task {
        let fields = await closed.value
        guard owner == generation else { return }
        settle(why: why, fields, wasBusy: true, finished: finished)
      }
    }

    private func dropTasks() {
      owner = UUID()
      startTask?.cancel(); startTask = nil
      audioTask?.cancel(); audioTask = nil
      resultTask?.cancel(); resultTask = nil
      finishTask?.cancel(); finishTask = nil
      waitTask?.cancel(); waitTask = nil
      let backend = ending ? nil : provider; provider = nil
      ending = false; opened = false; onText = nil
      Task { await backend?.cancel() }
    }

    private func settle(why: String, _ fields: [String: JSONValue], wasBusy: Bool, finished: Bool) {
      let heardAudio = turn?.heardAudio == true
      turn = nil; closing = false; micTaken = false
      listening = false; starting = false; noSoundYet = false; processing = false; refreshingMicrophones = false
      if wasBusy { logger("dictation_stop", Self.stopFields(fields, why: why, heardAudio: heardAudio)) }
      resolveFinish(finished)
      releaseHostMicrophone()
    }

    /// `ms_first_audio` is null when no audio came, and left out when it came but its time isn't known.
    private static func stopFields(
      _ fields: [String: JSONValue], why: String, heardAudio: Bool
    ) -> [String: JSONValue] {
      var fields = fields
      fields["why"] = .string(why)
      if fields["ms_first_audio"] ?? .null == .null {
        if heardAudio { fields.removeValue(forKey: "ms_first_audio") } else { fields["ms_first_audio"] = .null }
      }
      return fields
    }

    /// bug-9s9: once per granted take, after the session is put back and `busy` is false, so the app's own audio
    /// started from the hook is not restored over.
    private func releaseHostMicrophone() {
      guard holdsHostMicrophone else { return }
      holdsHostMicrophone = false
      hostReleaseMicrophone?()
    }

    private func hear(_ chunk: Data, _ generation: UUID) {
      guard owner == generation, opened else { return }
      if starting {
        waitTask?.cancel(); waitTask = nil
        starting = false; noSoundYet = false; listening = true; micTaken = false
      }
      guard listening,
        let value = meter.hear(pcm16: chunk, at: ProcessInfo.processInfo.systemUptime)
      else { return }
      level.set(value)
    }

    private func complete(why: String, _ fields: [String: JSONValue]) {
      // bug-7pv: a finished dictation leaves no finish behind. It ends here, before its `finish` returns, and a
      // dictation started in between must not get this one's result back from its own Stop or Log it.
      provider = nil; audioTask = nil; resultTask = nil; finishTask = nil; onText = nil
      settle(why: why, fields, wasBusy: true, finished: true)
    }

    private func resolveFinish(_ success: Bool) {
      let waiters = finishWaiters; finishWaiters.removeAll()
      for waiter in waiters { waiter.resume(returning: success) }
    }

    /// #117: what failed, carried into the copyable problem and the log: the error's own words, and its domain and code,
    /// which say what refused (an audio session, a recognizer, the engine).
    private static func fields(of error: Error, _ fields: [String: JSONValue]) -> [String: JSONValue] {
      let ns = error as NSError
      return fields.merging(
        ["error": .string(error.localizedDescription), "domain": .string(ns.domain), "code": .int(ns.code)]
      ) { first, _ in first }
    }

    private func fail(_ message: String, _ fields: [String: JSONValue]) {
      if micTaken {
        notice = Self.micTakenNotice
      } else if provider == nil || problem == nil {
        problem = message; problemState = fields
      }
      logger("dictation_error", fields.merging(["message": .string(message)]) { first, _ in first })
    }
  }

  struct DictationPermissions {
    var speech: @MainActor () async -> Bool
    var microphone: @MainActor () async -> Bool
    /// Speech recognition's authorisation as it is now, without asking (#163: copied with a start failure).
    var speechStatus: @MainActor () -> String = { "unknown" }
  }

  private enum DictationPermissionError: Error, LocalizedError {
    case speech, microphone, microphoneBusy
    var errorDescription: String? {
      switch self {
      case .speech: "Speech recognition is off for this app (Settings)"
      case .microphone: "The microphone is off for this app (Settings)"
      case .microphoneBusy: "The microphone is in use by this app"
      }
    }
  }
#endif

#if canImport(UIKit) && os(iOS)
  import AVFoundation
  import Speech

  extension NoteDictation {
    public convenience init(
      logger: @escaping BugLogger,
      providerFactory: (@MainActor @Sendable () -> any BugDictationProvider)? = nil,
      defaults: UserDefaults = .standard,
      hostMicrophoneBusy: @escaping @MainActor () -> Bool = { false },
      hostAcquireMicrophone: (@MainActor () -> Bool)? = nil,
      hostReleaseMicrophone: (@MainActor () -> Void)? = nil
    ) {
      self.init(
        logger: logger, providerFactory: providerFactory ?? { AppleDictationProvider(logger: logger) },
        capture: AVDictationCapture(logger: logger), permissions: .system, defaults: defaults,
        hostMicrophoneBusy: hostMicrophoneBusy, hostAcquireMicrophone: hostAcquireMicrophone,
        hostReleaseMicrophone: hostReleaseMicrophone, drawn: Self.nextFrame)
    }

    /// Core Animation sends the screen its changes as the main run loop goes to sleep (order 2,000,000); this returns
    /// right after that.
    private static func nextFrame() async {
      await withCheckedContinuation { continuation in
        let observer = CFRunLoopObserverCreateWithHandler(
          nil, CFRunLoopActivity.beforeWaiting.rawValue, false, 2_000_001
        ) { _, _ in continuation.resume() }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
      }
    }
  }

  extension DictationPermissions {
    static let system = Self(
      speech: {
        await withCheckedContinuation { continuation in
          SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0 == .authorized) }
        }
      },
      microphone: {
        await withCheckedContinuation { continuation in
          AVAudioApplication.requestRecordPermission { continuation.resume(returning: $0) }
        }
      },
      speechStatus: {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: "authorized"
        case .denied: "denied"
        case .restricted: "restricted"
        case .notDetermined: "not_determined"
        @unknown default: "other"
        }
      })
  }
#endif
