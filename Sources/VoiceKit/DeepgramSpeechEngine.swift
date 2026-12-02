import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// Deepgram's streaming Listen API (nova-3, linear16 at 16 kHz). The caller supplies the key or a short-lived token
/// for each session; it goes only into the WebSocket handshake as a subprotocol, never into the URL, a log line or
/// an error. One engine per dictation.
public actor DeepgramSpeechEngine: SpeechEngine {
  public enum Credential: Sendable {
    case apiKey(String)
    case accessToken(String)
    var value: String {
      switch self {
      case .apiKey(let value), .accessToken(let value): value
      }
    }
  }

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
    /// Silence, in milliseconds, after which Deepgram ends an utterance. Live and forced modes want it short.
    public var endpointingMs: Int? = 300
    public var smartFormat = true
    /// How long `finish` waits for Deepgram to confirm everything is in.
    public var finishCap = Duration.seconds(5)
    public var endpoint = URL(string: "wss://api.deepgram.com/v1/listen")!
    public init() {}
  }

  public nonisolated let name: String
  private let credential: @Sendable () async throws -> Credential
  private let options: Options
  private let log: SpeechLog?
  private let socketFactory: @Sendable (URL, Credential) -> any SpeechSocket

  private var socket: (any SpeechSocket)?
  private var continuation: AsyncThrowingStream<SpeechSegment, Error>.Continuation?
  private var receiver: Task<Void, Never>?
  private var finalizer: Task<Void, Never>?
  private var committer = LiveCommitter()
  private var finishing = false
  private var generation = UUID()
  private var bytesSent = 0
  private var results = 0
  private var finals = 0

  public init(
    credential: @escaping @Sendable () async throws -> Credential, options: Options = Options(),
    log: SpeechLog? = nil
  ) {
    self.init(
      credential: credential, options: options, log: log,
      socketFactory: { URLSessionSpeechSocket(url: $0, credential: $1) })
  }

  init(
    credential: @escaping @Sendable () async throws -> Credential, options: Options, log: SpeechLog?,
    socketFactory: @escaping @Sendable (URL, Credential) -> any SpeechSocket
  ) {
    self.credential = credential; self.options = options; self.log = log; self.socketFactory = socketFactory
    name = options.finalization == .service ? "deepgram" : "deepgram-\(options.finalization.logName)"
  }

  /// The Listen URL for these options. Carries no credential.
  nonisolated func listenURL() throws -> URL {
    guard var components = URLComponents(url: options.endpoint, resolvingAgainstBaseURL: false),
      components.scheme == "wss", components.host != nil, components.user == nil, components.password == nil
    else { throw SpeechEngineError.invalidEndpoint }
    var items = components.queryItems ?? []
    items += [
      URLQueryItem(name: "model", value: options.model), URLQueryItem(name: "language", value: options.language),
      URLQueryItem(name: "encoding", value: "linear16"), URLQueryItem(name: "sample_rate", value: "16000"),
      URLQueryItem(name: "channels", value: "1"), URLQueryItem(name: "interim_results", value: "true"),
      URLQueryItem(name: "smart_format", value: options.smartFormat ? "true" : "false"),
    ]
    if let endpointing = options.endpointingMs {
      items.append(URLQueryItem(name: "endpointing", value: String(endpointing)))
    }
    components.queryItems = items
    guard let url = components.url else { throw SpeechEngineError.invalidEndpoint }
    return url
  }

  public func start() async throws -> AsyncThrowingStream<SpeechSegment, Error> {
    await cancel()
    let owner = UUID()
    generation = owner
    let url = try listenURL()
    let credential = try await credential()
    try Task.checkCancellation()
    guard generation == owner else { throw CancellationError() }
    guard !credential.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      throw SpeechEngineError.missingCredential
    }
    let socket = socketFactory(url, credential)
    self.socket = socket
    do { try await socket.open() } catch {
      await socket.close()
      if generation == owner { self.socket = nil }
      throw SpeechEngineError.connectionLost
    }
    guard generation == owner, !Task.isCancelled else { await socket.close(); throw CancellationError() }
    committer = LiveCommitter()
    finishing = false
    bytesSent = 0; results = 0; finals = 0
    let (stream, continuation) = AsyncThrowingStream<SpeechSegment, Error>.makeStream(
      bufferingPolicy: .bufferingNewest(64))
    self.continuation = continuation
    log?("speech.start", ["engine": .mode("deepgram"), "finalization": .mode(options.finalization.logName)])
    // Holds the engine until the session ends (a stop, a cancel, a failure or the socket closing), so a caller that
    // keeps only the stream still sees it end. `cancel` breaks the link.
    receiver = Task { await self.receive(from: socket, owner: owner) }
    if case .forced(let interval) = options.finalization {
      finalizer = Task { [weak self] in await self?.forceFinals(every: interval, owner: owner) }
    }
    return stream
  }

  public func appendAudio(_ pcm16: Data) async throws {
    guard let socket, !finishing else { throw SpeechEngineError.notStarted }
    let owner = generation
    do { try await socket.send(.data(pcm16)) } catch {
      if generation == owner { fail(.connectionLost) }
      throw SpeechEngineError.connectionLost
    }
    bytesSent += pcm16.count
  }

  public func finish() async throws {
    guard let socket else { return }
    let owner = generation
    finishing = true
    finalizer?.cancel(); finalizer = nil
    let clock = ContinuousClock()
    let began = clock.now
    do { try await socket.send(.string(#"{"type":"CloseStream"}"#)) } catch {
      if generation == owner { await cancel() }
      throw SpeechEngineError.connectionLost
    }
    // CloseStream produces the last Results, then Metadata. Bound a service that never confirms.
    let deadline = began.advanced(by: options.finishCap)
    while generation == owner, continuation != nil, clock.now < deadline {
      try await Task.sleep(for: .milliseconds(20))
    }
    guard generation == owner else { throw CancellationError() }
    let timedOut = continuation != nil
    log?(
      "speech.finish",
      [
        "ms": .int(Int((clock.now - began) / .milliseconds(1))), "capped": .bool(timedOut),
        "audio_s": .double(Double(bytesSent / SpeechAudio.bytesPerSample) / SpeechAudio.sampleRate),
        "results": .int(results),
        "finals": .int(finals),
      ])
    await cancel()
    if timedOut { throw SpeechEngineError.finishTimedOut }
  }

  public func cancel() async {
    generation = UUID()
    receiver?.cancel(); receiver = nil
    finalizer?.cancel(); finalizer = nil
    continuation?.finish(); continuation = nil
    let old = socket
    socket = nil
    await old?.close()
  }

  private func fail(_ error: SpeechEngineError) {
    log?("speech.error", ["kind": .mode("\(error)"), "results": .int(results)])
    continuation?.finish(throwing: error)
    continuation = nil
    finalizer?.cancel(); finalizer = nil
  }

  private func forceFinals(every interval: Duration, owner: UUID) async {
    while !Task.isCancelled {
      try? await Task.sleep(for: interval)
      guard !Task.isCancelled, generation == owner, !finishing, let socket else { return }
      try? await socket.send(.string(#"{"type":"Finalize"}"#))
    }
  }

  private func receive(from socket: any SpeechSocket, owner: UUID) async {
    while !Task.isCancelled, generation == owner {
      let message: SpeechSocketMessage
      do { message = try await socket.receive() } catch {
        guard generation == owner else { return }
        // After CloseStream the service closes the socket: that read failing is the normal end.
        if finishing {
          continuation?.finish(); continuation = nil
        } else {
          fail(.connectionLost)
        }
        return
      }
      guard generation == owner else { return }
      let data: Data
      switch message {
      case .string(let text): data = Data(text.utf8)
      case .data(let bytes): data = bytes
      }
      guard let reply = try? JSONDecoder().decode(DeepgramReply.self, from: data) else {
        fail(.unreadableReply)
        return
      }
      switch reply.type {
      case "Results":
        guard let alternative = reply.channel?.alternatives.first else { continue }
        results += 1
        emit(alternative, isFinal: reply.is_final ?? false)
      case "Metadata" where finishing:
        continuation?.finish(); continuation = nil
        return
      case "Error":
        // The body may echo the request or speech: report only that there was one.
        fail(.serviceError)
        return
      default:
        continue
      }
    }
  }

  private func emit(_ alternative: DeepgramReply.Alternative, isFinal: Bool) {
    let words = (alternative.words ?? []).map {
      SpeechWord(text: $0.punctuated_word ?? $0.word, start: $0.start, end: $0.end)
    }
    guard options.finalization == .live, !words.isEmpty else {
      if isFinal { finals += 1 }
      continuation?.yield(SpeechSegment(text: alternative.transcript, isFinal: isFinal, words: words))
      return
    }
    let (committed, pending) = committer.take(words, isFinal: isFinal)
    if !committed.isEmpty {
      finals += 1
      continuation?.yield(
        SpeechSegment(text: committed.map(\.text).joined(separator: " "), isFinal: true, words: committed))
    }
    continuation?.yield(SpeechSegment(text: pending.map(\.text).joined(separator: " "), isFinal: false))
  }
}

/// The parts of a Deepgram Listen reply VoiceKit reads. Anything else is ignored.
struct DeepgramReply: Decodable {
  let type: String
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
  }
}
