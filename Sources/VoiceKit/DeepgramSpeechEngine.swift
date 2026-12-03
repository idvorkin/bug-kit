import Foundation

/// Deepgram's streaming Listen API (nova-3, linear16 at 16 kHz). The caller supplies the key or a short-lived token
/// for each session; it goes only into the WebSocket handshake as a subprotocol, never into the URL, a log line or
/// an error. One engine per dictation.
public actor DeepgramSpeechEngine: SpeechEngine {
  /// How words become final (Voice KB research.md, the Mac race on Igor's voice clone):
  /// - `service`: Deepgram's `is_final`. Exact; p90 about 4 s.
  /// - `live`: each guess commits every word but its newest at once ("holdback-1"); p90 about 1.1 s, no extra errors.
  /// - `forced`: ask Deepgram to finalize at a fixed interval; p90 about 0.9 s at one second, 5–6% more errors.
  public enum Finalization: Sendable, Equatable {
    case service, live
    case forced(every: Duration)
    var logName: String {
      switch self {
      case .service: "service"
      case .live: "live"
      case .forced: "forced"
      }
    }
  }

  public struct Options: Sendable {
    public var model = "nova-3"
    public var language = "en"
    public var finalization = Finalization.service
    public init() {}
  }

  private final class Session {
    var socket: (any SpeechSocket)?
    var continuation: AsyncThrowingStream<SpeechSegment, Error>.Continuation?
    var receiver: Task<Void, Never>?
    var finalizer: Task<Void, Never>?
    var closeStream: Task<Void, Never>?
    var closing: Task<Void, Never>?
    var outcome: Result<Void, Error>?
    var finishStartedAt: ContinuousClock.Instant?
    var committer = LiveCommitter()
    var bytesSent = 0
    var results = 0
    var finals = 0

    init(socket: any SpeechSocket, continuation: AsyncThrowingStream<SpeechSegment, Error>.Continuation) {
      self.socket = socket
      self.continuation = continuation
    }
  }

  public nonisolated let name: String
  private let options: Options
  private let finishCap: Duration
  private let log: SpeechLog?
  private let socketFactory: @Sendable (URL, SpeechCredential) -> any SpeechSocket
  private var session: Session?
  private var generation = UUID()

  public init(options: Options = Options(), log: SpeechLog? = nil) {
    self.init(
      options: options, finishCap: .seconds(5), log: log,
      socketFactory: { URLSessionSpeechSocket(url: $0, credential: $1) })
  }

  init(
    options: Options, finishCap: Duration, log: SpeechLog?,
    socketFactory: @escaping @Sendable (URL, SpeechCredential) -> any SpeechSocket
  ) {
    self.options = options; self.finishCap = finishCap; self.log = log; self.socketFactory = socketFactory
    name = options.finalization == .service ? "deepgram" : "deepgram-\(options.finalization.logName)"
  }

  private func listenURL() -> URL {
    var components = URLComponents()
    components.scheme = "wss"
    components.host = "api.deepgram.com"
    components.path = "/v1/listen"
    components.queryItems = [
      URLQueryItem(name: "model", value: options.model), URLQueryItem(name: "language", value: options.language),
      URLQueryItem(name: "encoding", value: "linear16"), URLQueryItem(name: "sample_rate", value: "16000"),
      URLQueryItem(name: "channels", value: "1"), URLQueryItem(name: "interim_results", value: "true"),
      URLQueryItem(name: "smart_format", value: "true"), URLQueryItem(name: "endpointing", value: "300"),
    ]
    return components.url!
  }

  public func start(
    credential provider: (@Sendable () async throws -> SpeechCredential)?
  ) async throws
    -> AsyncThrowingStream<SpeechSegment, Error>
  {
    let owner = UUID()
    generation = owner
    if let session {
      end(.failure(CancellationError()), session: session)
      await session.closing?.value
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
    let socket = socketFactory(listenURL(), credential)
    let (stream, continuation) = AsyncThrowingStream<SpeechSegment, Error>.makeStream(
      bufferingPolicy: .bufferingOldest(64))
    let session = Session(socket: socket, continuation: continuation)
    self.session = session
    socket.open()
    log?("speech.start", ["engine": .mode("deepgram"), "finalization": .mode(options.finalization.logName)])
    // Holds the engine until the session ends (a stop, a cancel, a failure or the socket closing), so a caller that
    // keeps only the stream still sees it end. `cancel` breaks the link.
    session.receiver = Task { await self.receive(from: socket, session: session) }
    if case .forced(let interval) = options.finalization {
      session.finalizer = Task { await self.forceFinals(every: interval, session: session) }
    }
    return stream
  }

  public func appendAudio(_ pcm16: Data) async throws {
    guard try SpeechAudio.frameCount(for: pcm16) > 0 else { return }
    guard let session, let socket = session.socket, session.finishStartedAt == nil else {
      throw SpeechEngineError.notStarted
    }
    try await send(.data(pcm16), to: socket, session: session)
    if session.outcome == nil { session.bytesSent += pcm16.count }
  }

  public func finish() async throws {
    guard let session else { return }
    let clock = ContinuousClock()
    do {
      try Task.checkCancellation()
      if session.finishStartedAt == nil, let socket = session.socket {
        session.finishStartedAt = clock.now
        session.closeStream = Task {
          try? await self.send(.string(#"{"type":"CloseStream"}"#), to: socket, session: session)
        }
      }
      if let began = session.finishStartedAt {
        let deadline = began.advanced(by: finishCap)
        while session.outcome == nil, clock.now < deadline {
          try await clock.sleep(until: min(deadline, clock.now.advanced(by: .milliseconds(20))))
        }
      }
      try Task.checkCancellation()
      end(.failure(SpeechEngineError.finishTimedOut), session: session)
    } catch {
      end(.failure(CancellationError()), session: session)
    }
    await session.closing?.value
    try session.outcome?.get()
  }

  public func cancel() async {
    generation = UUID()
    if let session {
      end(.failure(CancellationError()), session: session)
      await session.closing?.value
    }
  }

  private func end(_ outcome: Result<Void, Error>, session: Session) {
    guard session.outcome == nil else { return }
    session.outcome = outcome
    session.receiver?.cancel(); session.receiver = nil
    session.finalizer?.cancel(); session.finalizer = nil
    session.closeStream?.cancel(); session.closeStream = nil
    if let socket = session.socket {
      session.socket = nil
      session.closing = Task { await socket.close() }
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
        ])
    }
    switch outcome {
    case .success:
      session.continuation?.finish()
    case .failure(let error):
      if let error = error as? SpeechEngineError {
        log?("speech.error", ["kind": .mode("\(error)"), "results": .int(session.results)])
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
  }

  private func forceFinals(every interval: Duration, session: Session) async {
    do {
      while !Task.isCancelled {
        try await Task.sleep(for: interval)
        guard session.finishStartedAt == nil, let socket = session.socket else { return }
        try await send(.string(#"{"type":"Finalize"}"#), to: socket, session: session)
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
      guard let reply = try? JSONDecoder().decode(DeepgramReply.self, from: data) else {
        end(.failure(SpeechEngineError.unreadableReply), session: session)
        return
      }
      switch reply.type {
      case "Results":
        guard let alternative = reply.channel?.alternatives.first else { continue }
        guard let start = reply.start else {
          end(.failure(SpeechEngineError.unreadableReply), session: session)
          return
        }
        session.results += 1
        emit(alternative, start: start, isFinal: reply.is_final ?? false, session: session)
      case "Metadata" where session.finishStartedAt != nil:
        end(.success(()), session: session)
      case "Error":
        end(.failure(SpeechEngineError.serviceError), session: session)
      default:
        continue
      }
    }
  }

  private func emit(_ alternative: DeepgramReply.Alternative, start: Double, isFinal: Bool, session: Session) {
    let words = alternative.words ?? []
    let sliceStart = options.finalization == .live ? max(start, session.committer.committedEnd) : start
    guard options.finalization == .live, !words.isEmpty else {
      yield(
        SpeechSegment(
          start: start, sliceStart: sliceStart, text: alternative.transcript, isFinal: isFinal,
          words: words.map(\.speechWord)), session: session)
      return
    }
    let (committed, pending) = session.committer.take(words, isFinal: isFinal)
    if !committed.isEmpty {
      yield(
        SpeechSegment(
          start: start, sliceStart: sliceStart, text: committed.map(\.text).joined(separator: " "),
          isFinal: true, words: committed), session: session)
    }
    yield(
      SpeechSegment(
        start: start, sliceStart: max(start, session.committer.committedEnd),
        text: pending.map(\.text).joined(separator: " "), isFinal: false, words: pending), session: session)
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

/// The parts of a Deepgram Listen reply VoiceKit reads. Anything else is ignored.
struct DeepgramReply: Decodable {
  let type: String
  let start: Double?
  let is_final: Bool?
  let channel: Channel?
  struct Channel: Decodable { let alternatives: [Alternative] }
  struct Alternative: Decodable {
    let transcript: String
    let words: [Word]?
  }
  struct Word: Decodable {
    let word: String
    let start: Double
    let end: Double
    let punctuated_word: String?

    var speechWord: SpeechWord { SpeechWord(text: punctuated_word ?? word, start: start, end: end) }
  }
}
