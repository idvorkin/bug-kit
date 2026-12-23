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

  public nonisolated let name: String
  private let engine: SocketSpeechEngine<DeepgramService>

  public init(options: Options = Options(), log: SpeechLog? = nil) {
    self.init(
      options: options, finishCap: .seconds(5), log: log,
      socketFactory: { URLSessionSpeechSocket(url: $0, credential: $1) })
  }

  init(
    options: Options, finishCap: Duration, log: SpeechLog?,
    socketFactory: @escaping @Sendable (URL, SpeechCredential) -> any SpeechSocket
  ) {
    engine = SocketSpeechEngine(
      service: DeepgramService(options: options), finishCap: finishCap, log: log, socketFactory: socketFactory)
    name = options.finalization == .service ? "deepgram" : "deepgram-\(options.finalization.logName)"
  }

  public func start(
    credential provider: (@Sendable () async throws -> SpeechCredential)?
  ) async throws
    -> AsyncThrowingStream<SpeechSegment, Error>
  {
    try await engine.start(credential: provider)
  }

  public func appendAudio(_ pcm16: Data) async throws { try await engine.appendAudio(pcm16) }
  public func finish() async throws { try await engine.finish() }
  public func cancel() async { await engine.cancel() }
}

/// How Deepgram's Listen API says things.
struct DeepgramService: SpeechService {
  let options: DeepgramSpeechEngine.Options
  private var committer = LiveCommitter()
  private var stopping = false

  init(options: DeepgramSpeechEngine.Options) { self.options = options }

  let logName = "deepgram"
  var startFields: [String: SpeechLogValue] { ["finalization": .mode(options.finalization.logName)] }
  let announcesReady = false
  var periodic: (every: Duration, message: SpeechSocketMessage)? {
    guard case .forced(let interval) = options.finalization else { return nil }
    return (interval, .string(#"{"type":"Finalize"}"#))
  }

  func url(for credential: SpeechCredential) throws -> URL {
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

  mutating func audio(_ pcm16: Data) -> SpeechSocketMessage? { .data(pcm16) }

  mutating func stop() -> SpeechSocketMessage? {
    stopping = true
    return .string(#"{"type":"CloseStream"}"#)
  }

  mutating func read(_ reply: Data) throws -> [SpeechServiceEvent] {
    let reply = try JSONDecoder().decode(DeepgramReply.self, from: reply)
    switch reply.type {
    case "Results":
      guard let alternative = reply.channel?.alternatives.first else { return [] }
      guard let start = reply.start else { throw SpeechEngineError.unreadableReply }
      return [.result(segments(alternative, start: start, isFinal: reply.is_final ?? false))]
    case "Metadata" where stopping: return [.finished]
    case "Error": return [.failed(.serviceError, reply: nil)]
    default: return []
    }
  }

  private mutating func segments(
    _ alternative: DeepgramReply.Alternative, start: Double, isFinal: Bool
  ) -> [SpeechSegment] {
    let words = alternative.words ?? []
    let sliceStart = options.finalization == .live ? max(start, committer.committedEnd) : start
    guard options.finalization == .live, !words.isEmpty else {
      return [
        SpeechSegment(
          start: start, sliceStart: sliceStart, text: alternative.transcript, isFinal: isFinal,
          words: words.map(\.speechWord))
      ]
    }
    let (committed, pending) = committer.take(words, isFinal: isFinal)
    let tail = SpeechSegment(
      start: start, sliceStart: max(start, committer.committedEnd),
      text: pending.map(\.text).joined(separator: " "), isFinal: false, words: pending)
    guard !committed.isEmpty else { return [tail] }
    return [
      SpeechSegment(
        start: start, sliceStart: sliceStart, text: committed.map(\.text).joined(separator: " "),
        isFinal: true, words: committed), tail,
    ]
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
