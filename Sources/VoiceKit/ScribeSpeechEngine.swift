import Foundation

/// ElevenLabs' Scribe v3 Live over its realtime WebSocket (16 kHz PCM as base64 JSON). The caller supplies a single-use
/// token (`.accessToken`, type `realtime_scribe`) for each session. The service takes it in the connection's address,
/// so that address never leaves the engine: no error or log line holds any of it. An API key is refused.
///
/// `start` returns once the service says it is ready, so a caller that opens its microphone after `start` loses nothing.
/// One engine per dictation; a session is never reconnected.
public actor ScribeSpeechEngine: SpeechEngine {
  public struct Options: Sendable {
    public var model = "scribe_v3_live"
    /// ISO 639-1 or 639-3; nil lets the service work it out.
    public var language: String? = "en"
    public init() {}
  }

  public nonisolated let name = "scribe"
  private let engine: SocketSpeechEngine<ScribeService>

  public init(options: Options = Options(), log: SpeechLog? = nil) {
    self.init(options: options, log: log, socketFactory: { URLSessionSpeechSocket(url: $0) })
  }

  init(
    options: Options = Options(), readyCap: Duration = .seconds(10), finishCap: Duration = .seconds(5),
    settle: Duration = .seconds(1), log: SpeechLog?, socketFactory: @escaping @Sendable (URL) -> any SpeechSocket
  ) {
    engine = SocketSpeechEngine(
      service: ScribeService(options: options, settle: settle), readyCap: readyCap, finishCap: finishCap, log: log,
      socketFactory: { url, _ in socketFactory(url) })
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

/// How Scribe's realtime API says things (ElevenLabs' documentation, read 2026-12-22).
struct ScribeService: SpeechService {
  /// The documented advice is pieces of 0.1 to 1 s; a microphone gives far smaller ones.
  static let pieceBytes = Int(SpeechAudio.sampleRate) / 10 * SpeechAudio.bytesPerSample
  /// The service settles a stretch by itself after about 36 s. A stop with this much unsettled may cross one.
  static let mayHaveSettledItself = 30.0
  /// The documented error types. The service's own text is never read.
  static let errorTypes: Set<String> = [
    "error", "auth_error", "quota_exceeded", "transcriber_error", "input_error", "invalid_request", "commit_throttled",
    "unaccepted_terms", "rate_limited", "queue_overflow", "resource_exhausted", "session_time_limit_exceeded",
    "chunk_size_exceeded", "insufficient_audio_activity",
  ]

  let options: ScribeSpeechEngine.Options
  let settle: Duration
  private var ready = false
  private var unsent = Data()
  private var seconds = 0.0
  /// Where the stretch being heard began. Scribe gives no times, so it is the sound sent when the last one settled.
  private var stretch = 0.0
  private var stopping = false
  private var answersOwed = 0

  init(options: ScribeSpeechEngine.Options, settle: Duration) { self.options = options; self.settle = settle }

  let logName = "scribe"
  let startFields: [String: SpeechLogValue] = [:]
  let announcesReady = true
  let periodic: (every: Duration, message: SpeechSocketMessage)? = nil

  func url(for credential: SpeechCredential) throws -> URL {
    // A key must never be in an address.
    guard case .accessToken(let token) = credential else { throw SpeechEngineError.missingCredential }
    var components = URLComponents()
    components.scheme = "wss"
    components.host = "api.elevenlabs.io"
    components.path = "/v1/speech-to-text/realtime"
    components.queryItems =
      [
        URLQueryItem(name: "model_id", value: options.model), URLQueryItem(name: "audio_format", value: "pcm_16000"),
        URLQueryItem(name: "commit_strategy", value: "manual"),
        // Zero retention, where the account has it.
        URLQueryItem(name: "enable_logging", value: "false"),
        // A long silence sends nothing back, and the socket gives up after 15 s without a message.
        URLQueryItem(name: "keepalive_interval_ms", value: "5000"),
      ] + (options.language.map { [URLQueryItem(name: "language_code", value: $0)] } ?? [])
      + [URLQueryItem(name: "token", value: token)]
    // URLComponents leaves "+", which a server may read as a space.
    components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
    guard let url = components.url else { throw SpeechEngineError.missingCredential }
    return url
  }

  mutating func audio(_ pcm16: Data) -> SpeechSocketMessage? {
    seconds += Double(pcm16.count / SpeechAudio.bytesPerSample) / SpeechAudio.sampleRate
    unsent.append(pcm16)
    guard unsent.count >= Self.pieceBytes else { return nil }
    return piece(commit: false)
  }

  mutating func stop() -> SpeechSocketMessage? {
    stopping = true
    guard seconds > 0 else { return nil }
    answersOwed = seconds - stretch >= Self.mayHaveSettledItself ? 2 : 1
    return piece(commit: true)
  }

  private mutating func piece(commit: Bool) -> SpeechSocketMessage {
    defer { unsent = Data() }
    // Base64 has nothing JSON needs escaped.
    return .string(
      #"{"message_type":"input_audio_chunk","audio_base_64":"\#(unsent.base64EncodedString())","commit":\#(commit),"sample_rate":16000}"#
    )
  }

  mutating func read(_ reply: Data) throws -> [SpeechServiceEvent] {
    let reply = try JSONDecoder().decode(ScribeReply.self, from: reply)
    switch reply.message_type {
    case "session_started":
      ready = true
      return [.ready]
    case "partial_transcript":
      return [.result([SpeechSegment(start: stretch, text: try reply.words(), isFinal: false)])]
    case "committed_transcript":
      let settled = SpeechSegment(start: stretch, text: try reply.words(), isFinal: true)
      // Always later, so two stretches settled with no sound between them stay two.
      stretch = max(seconds, stretch + 0.001)
      guard stopping else { return [.result([settled])] }
      answersOwed -= 1
      return [.result([settled]), answersOwed > 0 ? .finishedUnlessMore(within: settle) : .finished]
    case "warning":
      // Documented for one thing: zero retention was asked for and not given.
      return [.note("speech.retention", ["zero": .bool(false)])]
    case let type where Self.errorTypes.contains(type):
      return [.failed(type == "auth_error" && !ready ? .credentialRejected : .serviceError, reply: type)]
    default:
      return reply.hasError ? [.failed(.serviceError, reply: "undocumented")] : []
    }
  }
}

/// The parts of a Scribe message VoiceKit reads. Anything else is ignored.
struct ScribeReply: Decodable {
  let message_type: String
  let text: String?
  let hasError: Bool

  enum CodingKeys: String, CodingKey { case message_type, text, error }

  init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    message_type = try values.decode(String.self, forKey: .message_type)
    text = try values.decodeIfPresent(String.self, forKey: .text)
    hasError = values.contains(.error)
  }

  func words() throws -> String {
    guard let text else { throw SpeechEngineError.unreadableReply }
    return text
  }
}
