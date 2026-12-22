import Foundation

/// What one message from a speech service means to the session.
enum SpeechServiceEvent: Sendable {
  /// The service is ready for sound (services that say so: `SpeechService.announcesReady`).
  case ready
  case result([SpeechSegment])
  /// A line for the log with safe diagnostic fields, never service-supplied text.
  case note(String, [String: SpeechLogValue])
  /// Everything asked for at the stop is in.
  case finished
  /// The service gave up. `reply` is its error type when that is one of its documented names, else a fixed word.
  case failed(SpeechEngineError, reply: String?)
}

/// What differs between streaming speech services: the address, how sound and the stop are said, and what a reply
/// means. A value, copied fresh for each session, so its state never outlives one.
protocol SpeechService: Sendable {
  /// Names the service in the log.
  var logName: String { get }
  /// More for the `speech.start` line.
  var startFields: [String: SpeechLogValue] { get }
  /// True when the service says when it is ready; `start` then waits for `SpeechServiceEvent.ready`.
  var announcesReady: Bool { get }
  /// A message sent over and over until the stop.
  var periodic: (every: Duration, message: SpeechSocketMessage)? { get }
  /// The connection's address. Throws when the credential is of a kind the service must not be given.
  func url(for credential: SpeechCredential) throws -> URL
  /// Takes sound in and returns what to send now, if anything.
  mutating func audio(_ pcm16: Data) -> SpeechSocketMessage?
  mutating func nextAudio() -> SpeechSocketMessage?
  /// What asks for the last words; nil when there is nothing to ask for.
  mutating func stop() -> SpeechSocketMessage?
  mutating func retryStop() -> SpeechSocketMessage?
  var stopAnswered: Bool { get }
  var finishFields: [String: SpeechLogValue] { get }
  /// Throws only for a message that can't be read.
  mutating func read(_ reply: Data) throws -> [SpeechServiceEvent]
}

extension SpeechService {
  mutating func nextAudio() -> SpeechSocketMessage? { nil }
  mutating func retryStop() -> SpeechSocketMessage? { nil }
  var stopAnswered: Bool { false }
  var finishFields: [String: SpeechLogValue] { [:] }
}

/// One streaming session at a time over a socket: start, sound, the bounded wait for the last words, cancel, and one
/// ending with one error. Every service shares it, so each only says how it differs (`SpeechService`).
actor SocketSpeechEngine<Service: SpeechService> {
  private final class Session {
    var service: Service
    var socket: (any SpeechSocket)?
    var continuation: AsyncThrowingStream<SpeechSegment, Error>.Continuation?
    var receiver: Task<Void, Never>?
    var periodic: Task<Void, Never>?
    var stopping: Task<Void, Never>?
    var closing: Task<Void, Never>?
    var outcome: Result<Void, Error>?
    var ready = false
    var finishStartedAt: ContinuousClock.Instant?
    var bytesSent = 0
    var results = 0
    var finals = 0

    init(
      service: Service, socket: any SpeechSocket, continuation: AsyncThrowingStream<SpeechSegment, Error>.Continuation
    ) {
      self.service = service; self.socket = socket; self.continuation = continuation
    }
  }

  private let service: Service
  private let readyCap: Duration
  private let finishCap: Duration
  private let log: SpeechLog?
  private let socketFactory: @Sendable (URL, SpeechCredential) -> any SpeechSocket
  private var session: Session?
  private var generation = UUID()

  init(
    service: Service, readyCap: Duration = .seconds(10), finishCap: Duration, log: SpeechLog?,
    socketFactory: @escaping @Sendable (URL, SpeechCredential) -> any SpeechSocket
  ) {
    self.service = service; self.readyCap = readyCap; self.finishCap = finishCap; self.log = log
    self.socketFactory = socketFactory
  }

  func start(
    credential provider: (@Sendable () async throws -> SpeechCredential)?
  ) async throws
    -> AsyncThrowingStream<SpeechSegment, Error>
  {
    let owner = UUID()
    generation = owner
    if let session {
      end(.failure(CancellationError()), session: session)
      await waitForClose(session)
    }
    try Task.checkCancellation()
    guard generation == owner else { throw CancellationError() }
    session = nil
    guard let provider else { throw SpeechEngineError.missingCredential }
    let credential: SpeechCredential
    do {
      credential = try await provider()
    } catch {
      try Task.checkCancellation()
      guard generation == owner else { throw CancellationError() }
      throw SpeechEngineError.missingCredential
    }
    try Task.checkCancellation()
    guard generation == owner else { throw CancellationError() }
    guard !credential.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      throw SpeechEngineError.missingCredential
    }
    let socket = socketFactory(try service.url(for: credential), credential)
    let (stream, continuation) = AsyncThrowingStream<SpeechSegment, Error>.makeStream(
      bufferingPolicy: .bufferingOldest(64))
    let session = Session(service: service, socket: socket, continuation: continuation)
    self.session = session
    socket.open()
    log?("speech.start", service.startFields.merging(["engine": .mode(service.logName)]) { $1 })
    // Holds the engine until the session ends (a stop, a cancel, a failure or the socket closing), so a caller that
    // keeps only the stream still sees it end. `cancel` breaks the link.
    session.receiver = Task { await self.receive(from: socket, session: session) }
    if service.announcesReady { try await waitUntilReady(session) }
    if let periodic = service.periodic {
      session.periodic = Task { await self.repeatedly(periodic.message, every: periodic.every, session: session) }
    }
    return stream
  }

  private func waitUntilReady(_ session: Session) async throws {
    let clock = ContinuousClock()
    let began = clock.now
    let deadline = began.advanced(by: readyCap)
    do {
      while !session.ready, session.outcome == nil {
        guard clock.now < deadline else {
          end(.failure(SpeechEngineError.connectionLost), session: session, reply: "never_ready")
          break
        }
        try await clock.sleep(for: .milliseconds(20))
      }
      try Task.checkCancellation()
    } catch {
      end(.failure(CancellationError()), session: session)
    }
    if session.outcome != nil { await waitForClose(session) }
    try session.outcome?.get()
    // Stopped before it was ready: over, with nothing heard.
    guard session.outcome == nil else { throw CancellationError() }
    log?("speech.ready", ["ms": .int(Int((clock.now - began) / .milliseconds(1)))])
  }

  func appendAudio(_ pcm16: Data) async throws {
    guard try SpeechAudio.frameCount(for: pcm16) > 0 else { return }
    guard let session else { throw SpeechEngineError.notStarted }
    try session.outcome?.get()
    guard let socket = session.socket, session.finishStartedAt == nil else {
      throw SpeechEngineError.notStarted
    }
    var message = session.service.audio(pcm16)
    while let next = message {
      try await send(next, to: socket, session: session)
      message = session.service.nextAudio()
    }
    if session.outcome == nil { session.bytesSent += pcm16.count }
  }

  func finish() async throws {
    guard let session else { return }
    let clock = ContinuousClock()
    do {
      try Task.checkCancellation()
      if session.finishStartedAt == nil, let socket = session.socket {
        session.finishStartedAt = clock.now
        session.stopping = Task {
          guard session.outcome == nil else { return }
          await self.sendStop(session.service.stop(), to: socket, session: session)
        }
      }
      if let began = session.finishStartedAt {
        let deadline = began.advanced(by: finishCap)
        while session.outcome == nil, clock.now < deadline {
          if session.stopping == nil, let socket = session.socket, let retry = session.service.retryStop() {
            session.stopping = Task { await self.sendStop(retry, to: socket, session: session) }
          }
          try await clock.sleep(until: min(deadline, clock.now.advanced(by: .milliseconds(20))))
        }
      }
      try Task.checkCancellation()
      end(.failure(SpeechEngineError.finishTimedOut), session: session)
    } catch {
      end(.failure(CancellationError()), session: session)
    }
    await waitForClose(session)
    try session.outcome?.get()
  }

  func cancel() async {
    generation = UUID()
    if let session {
      end(.failure(CancellationError()), session: session)
      await waitForClose(session)
    }
  }

  private func waitForClose(_ session: Session) async {
    guard session.closing != nil else { return }
    await Task { await self.waitForCloseUntilDeadline(session) }.value
  }

  private func waitForCloseUntilDeadline(_ session: Session) async {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: .seconds(1))
    while session.closing != nil, clock.now < deadline {
      try? await clock.sleep(for: .milliseconds(20))
    }
    session.closing?.cancel()
    session.closing = nil
  }

  private func close(_ socket: any SpeechSocket, session: Session) async {
    await socket.close()
    session.closing = nil
  }

  private func end(_ outcome: Result<Void, Error>, session: Session, reply: String? = nil) {
    guard session.outcome == nil else { return }
    session.outcome = outcome
    session.receiver?.cancel(); session.receiver = nil
    session.periodic?.cancel(); session.periodic = nil
    session.stopping?.cancel(); session.stopping = nil
    // Read before the close below, which puts its own code in place of the service's.
    let state = session.socket?.state
    if let socket = session.socket {
      session.socket = nil
      session.closing = Task { await self.close(socket, session: session) }
    }
    if let began = session.finishStartedAt {
      let capped: Bool
      if case .failure(let error) = outcome {
        capped = error as? SpeechEngineError == .finishTimedOut
      } else {
        capped = false
      }
      log?(
        "speech.finish",
        [
          "ms": .int(Int((ContinuousClock().now - began) / .milliseconds(1))), "capped": .bool(capped),
          "audio_s": .double(Double(session.bytesSent / SpeechAudio.bytesPerSample) / SpeechAudio.sampleRate),
          "results": .int(session.results), "finals": .int(session.finals),
        ].merging(session.service.finishFields) { first, _ in first })
    }
    switch outcome {
    case .success:
      session.continuation?.finish()
    case .failure(let error):
      if let error = error as? SpeechEngineError {
        var fields: [String: SpeechLogValue] = ["kind": .mode("\(error)"), "results": .int(session.results)]
        if let reply { fields["reply"] = .mode(reply) }
        log?("speech.error", fields.merging(state?.logFields ?? [:]) { first, _ in first })
      }
      session.continuation?.finish(throwing: error)
    }
    session.continuation = nil
  }

  private func send(_ message: SpeechSocketMessage, to socket: any SpeechSocket, session: Session) async throws {
    try Task.checkCancellation()
    guard session.outcome == nil else {
      try session.outcome?.get()
      throw SpeechEngineError.notStarted
    }
    do {
      try await socket.send(message)
    } catch {
      let failure = error as? SpeechEngineError ?? .connectionLost
      end(.failure(failure), session: session)
      try session.outcome?.get()
      throw failure
    }
    try session.outcome?.get()
  }

  private func sendStop(_ message: SpeechSocketMessage?, to socket: any SpeechSocket, session: Session) async {
    guard session.outcome == nil, let began = session.finishStartedAt,
      ContinuousClock.now < began.advanced(by: finishCap)
    else { return }
    do {
      if let message { try await send(message, to: socket, session: session) }
      session.stopping = nil
      completeStopIfPossible(session)
    } catch {}
  }

  private func repeatedly(_ message: SpeechSocketMessage, every interval: Duration, session: Session) async {
    do {
      while !Task.isCancelled {
        try await Task.sleep(for: interval)
        guard session.finishStartedAt == nil, let socket = session.socket else { return }
        try await send(message, to: socket, session: session)
      }
    } catch {}
  }

  private func receive(from socket: any SpeechSocket, session: Session) async {
    while session.outcome == nil {
      let message: SpeechSocketMessage
      do { message = try await socket.receive() } catch {
        end(.failure(error as? SpeechEngineError ?? .connectionLost), session: session)
        return
      }
      guard session.outcome == nil else { return }
      let data: Data
      switch message {
      case .string(let text): data = Data(text.utf8)
      case .data(let bytes): data = bytes
      }
      guard let events = try? session.service.read(data) else {
        end(.failure(SpeechEngineError.unreadableReply), session: session)
        return
      }
      for event in events { take(event, session: session) }
      completeStopIfPossible(session)
    }
  }

  private func take(_ event: SpeechServiceEvent, session: Session) {
    switch event {
    case .ready: session.ready = true
    case .result(let segments):
      session.results += 1
      for segment in segments { yield(segment, session: session) }
    case .note(let event, let fields): log?(event, fields)
    case .finished: end(.success(()), session: session)
    case .failed(let error, let reply): end(.failure(error), session: session, reply: reply)
    }
  }

  private func completeStopIfPossible(_ session: Session) {
    guard session.outcome == nil, session.stopping == nil, session.service.stopAnswered,
      let began = session.finishStartedAt, ContinuousClock.now < began.advanced(by: finishCap)
    else { return }
    end(.success(()), session: session)
  }

  private func yield(_ segment: SpeechSegment, session: Session) {
    guard let continuation = session.continuation else { return }
    if case .dropped = continuation.yield(segment) {
      end(.failure(SpeechEngineError.segmentOverflow), session: session)
    } else if segment.isFinal {
      session.finals += 1
    }
  }
}
