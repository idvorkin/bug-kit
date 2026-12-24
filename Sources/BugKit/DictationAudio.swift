import Foundation

/// One dictation's turn at the microphone, from its start to its end (bug-11qz). The main thread ends it at once, while
/// the audio queue may still be inside a slow call; the queue looks here before each next one.
final class DictationTurn: @unchecked Sendable {
  private let lock = NSLock()
  private var ended = false
  private var abandoned = false
  private var heard = false
  private var audio: AsyncStream<Data>.Continuation?

  /// Not ended: opening may go on, and what the microphone reports is this dictation's.
  var live: Bool { lock.withLock { !ended } }

  /// The microphone gave audio before the turn ended, whether or not the main actor has handled it yet.
  var heardAudio: Bool { lock.withLock { heard } }

  func hearAudio() { lock.withLock { if !ended { heard = true } } }

  /// The stream the tap fills, so ending the turn also ends the audio, whatever the engine is still doing.
  func hold(_ audio: AsyncStream<Data>.Continuation) {
    let late = lock.withLock {
      if !ended { self.audio = audio }
      return ended
    }
    if late { audio.finish() }
  }

  func end() {
    let audio = lock.withLock {
      ended = true
      defer { self.audio = nil }
      return self.audio
    }
    audio?.finish()
  }

  /// `stop` waited as long as it may, or the app doesn't wait at all: the session is the app's from here, so nothing is
  /// put back any more.
  func abandon() { end(); lock.withLock { abandoned = true } }

  /// The app took the microphone while it was opening.
  struct HostBusy: Error {}

  /// One call of opening the microphone; it does not run once the turn is over, or the app holds the microphone. The
  /// turn can end while the app is being asked.
  func opening<Value>(hostBusy: (@Sendable () -> Bool)?, _ call: () throws -> Value) throws -> Value {
    guard live else { throw CancellationError() }
    let busy = hostBusy?() == true
    guard live else { throw CancellationError() }
    guard !busy else { throw HostBusy() }
    return try call()
  }

  /// The engine's calls that open the microphone, in order. Each can block, so none begins once the turn is over; what
  /// was set up by then is for the turn's closing to clean up.
  func startingEngine(installTap: () throws -> Void, prepare: () throws -> Void, start: () throws -> Void) throws {
    try opening(hostBusy: nil, installTap)
    try opening(hostBusy: nil, prepare)
    try opening(hostBusy: nil, start)
  }

  /// One call of putting the app's session back; it does not run once the session is the app's.
  func puttingBack<Value>(_ call: () throws -> Value) throws -> Value {
    guard !lock.withLock({ abandoned }) else { throw CancellationError() }
    return try call()
  }
}

#if os(iOS) || os(macOS)
  /// Where every audio call of dictation runs, one after another and off the main thread: with a Bluetooth output,
  /// starting can block for over a second (bug-11qz). The app's dictations share one, as they share the audio session,
  /// so one's closing is over before the next one opens.
  final class DictationAudioQueue: @unchecked Sendable {
    static let shared = DictationAudioQueue()
    private let queue = DispatchQueue(label: "bugkit.dictation.audio", qos: .userInitiated)
    private let waitLimit: Double
    private let condition = NSCondition()
    private var mainWaits = false

    /// The longest `runNow` holds the main thread. An app's own audio observer on the main queue can keep the system's
    /// call from returning while the main thread waits for it; the limit ends that.
    init(waitLimit: Double = 3) { self.waitLimit = waitLimit }

    /// Queues the work before returning; the task gives its result.
    func run<Value: Sendable>(_ work: @escaping @Sendable () -> Value) -> Task<Value, Never> {
      let (stream, result) = AsyncStream<Value>.makeStream()
      queue.async {
        result.yield(work()); result.finish()
      }
      return Task {
        var value: Value?
        for await result in stream { value = result }
        return value!  // yielded before the stream ends, and this task is never cancelled
      }
    }

    /// Runs it that many seconds from now, not counting time the device sleeps.
    func run(after seconds: Double, _ work: @escaping @Sendable () -> Void) {
      queue.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    /// Holds the main thread until the work, and everything queued before it, is done, for `waitLimit` seconds at most.
    @MainActor
    func runNow(_ work: @escaping @Sendable () -> Void) -> (done: Bool, waited: Double) {
      let began = ProcessInfo.processInfo.systemUptime
      let item = DispatchWorkItem(block: work)
      setMainWaits(true)
      queue.async(execute: item)
      let done = item.wait(timeout: .now() + waitLimit) == .success
      setMainWaits(false)
      return (done, ProcessInfo.processInfo.systemUptime - began)
    }

    private func setMainWaits(_ waits: Bool) {
      condition.lock(); mainWaits = waits; condition.broadcast(); condition.unlock()
    }

    /// Asked from the queue: the main thread's answer, or nil when it is waiting for the queue and so can't give one.
    func askMain(_ question: @escaping @MainActor @Sendable () -> Bool) -> Bool? {
      if Thread.isMainThread { return MainActor.assumeIsolated { question() } }
      let answer = Answer()
      DispatchQueue.main.async { [condition] in
        let value = MainActor.assumeIsolated { question() }
        condition.lock(); answer.value = value; condition.broadcast(); condition.unlock()
      }
      condition.lock()
      defer { condition.unlock() }
      while answer.value == nil, !mainWaits { condition.wait() }
      return answer.value
    }

    private final class Answer: @unchecked Sendable { var value: Bool? }
  }

  /// One dictation's microphone: its capture, only ever touched on the audio queue.
  final class DictationAudio: @unchecked Sendable {
    struct Opened: Sendable {
      var audio: AsyncStream<Data>
      var input: String?
      var laps: [String: JSONValue]
    }
    struct OpenFailure: Error { var error: any Error; var state: [String: JSONValue] }

    private let capture: any DictationCapture
    private let queue: DictationAudioQueue
    private let hostBusy: @MainActor @Sendable () -> Bool
    private let lock = NSLock()
    /// The app's answer when `runNow` began, for the audio queue to use while the main thread can't be asked.
    private var hostWasBusy = false
    /// The turn the capture last opened for, so another turn never logs its times. Audio queue only.
    private var startedTurn: DictationTurn?

    init(capture: any DictationCapture, queue: DictationAudioQueue, hostBusy: @escaping @MainActor @Sendable () -> Bool)
    {
      self.capture = capture; self.queue = queue; self.hostBusy = hostBusy
      capture.hostMicrophoneBusy = { [weak self, queue] in
        queue.askMain(hostBusy) ?? self?.lock.withLock { self?.hostWasBusy } ?? false
      }
    }

    func microphones(turn: DictationTurn) async throws -> [BugMicrophone] {
      let capture = self.capture
      return try await queue.run { Result { try capture.availableMicrophones(turn: turn) } }.value.get()
    }

    func open(preferredInputID: String?, turn: DictationTurn) async throws -> Opened {
      let capture = self.capture
      return try await queue.run { () -> Result<Opened, any Error> in
        do {
          let audio = try turn.opening(hostBusy: capture.hostMicrophoneBusy) {
            self.startedTurn = turn
            return try capture.start(preferredInputID: preferredInputID, turn: turn)
          }
          return .success(
            Opened(
              audio: audio, input: capture.currentInputID, laps: capture.laps.start))
        } catch {
          return .failure(OpenFailure(error: error, state: capture.startFailureState))
        }
      }.value.get()
    }

    /// The session, route and input format, read once the queue gets to it.
    func state() -> Task<[String: JSONValue], Never> { queue.run { [capture] in capture.audioState } }

    /// Ends the turn at once and queues the microphone's closing and the session's restore as one piece of work, so no
    /// other dictation opens between them. The task gives what `dictation_stop` logs.
    func close(_ turn: DictationTurn) -> Task<[String: JSONValue], Never> {
      turn.end()
      return queue.run { self.closeCapture(turn) }
    }

    private func closeCapture(_ turn: DictationTurn) -> [String: JSONValue] {
      capture.stop(); capture.restore()
      return startedTurn === turn ? capture.laps.stop : [:]
    }

    /// The same, done when it returns: what comes next on the main thread (the app's call) has the session to itself.
    /// Past the queue's limit it returns anyway, and the rest of this turn then leaves the session alone.
    @MainActor
    func closeNow(_ turn: DictationTurn) -> [String: JSONValue] {
      let busy = hostBusy()
      lock.withLock { hostWasBusy = busy }
      turn.end()
      let stopped = Laps()
      let wait = queue.runNow { stopped.fields = self.closeCapture(turn) }
      let waited: [String: JSONValue] = ["ms_stop_wait": .int(Int((wait.waited * 1000).rounded()))]
      guard wait.done else {
        turn.abandon()
        return waited.merging(["stop_wait_gave_up": .bool(true)]) { first, _ in first }
      }
      return stopped.fields.merging(waited) { first, _ in first }
    }

    /// The turn's rest leaves the session alone, starting now; only its own engine is still stopped, once the queue gets
    /// to it.
    func abandon(_ turn: DictationTurn) { turn.abandon(); _ = close(turn) }

    private final class Laps: @unchecked Sendable { var fields: [String: JSONValue] = [:] }
  }
#endif
