import Foundation

/// ElevenLabs' Scribe v3 Live over its realtime WebSocket (16 kHz PCM as base64 JSON). The caller supplies a single-use
/// token (`.accessToken`, type `realtime_scribe`) for each session. The service takes it in the connection's address,
/// so that address never leaves the engine: no error or log line holds any of it. An API key is refused.
///
/// `start` returns once the service says it is ready, so a caller that opens its microphone after `start` loses nothing.
/// One engine per dictation; a session is never reconnected.
public actor ScribeSpeechEngine: SpeechEngine {
  public nonisolated let name = "scribe"
  private let engine: SocketSpeechEngine<ScribeService>

  public init(log: SpeechLog? = nil) {
    self.init(log: log, socketFactory: { URLSessionSpeechSocket(url: $0) })
  }

  init(
    readyCap: Duration = .seconds(10), finishCap: Duration = .seconds(5),
    log: SpeechLog?, socketFactory: @escaping @Sendable (URL) -> any SpeechSocket
  ) {
    engine = SocketSpeechEngine(
      service: ScribeService(), readyCap: readyCap, finishCap: finishCap, log: log,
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
  static let secondBytes = Int(SpeechAudio.sampleRate) * SpeechAudio.bytesPerSample
  static let commitBytes = 25 * secondBytes
  /// The documented error types. The service's own text is never read.
  static let errorTypes: Set<String> = [
    "error", "auth_error", "quota_exceeded", "transcriber_error", "input_error", "invalid_request", "commit_throttled",
    "unaccepted_terms", "rate_limited", "queue_overflow", "resource_exhausted", "session_time_limit_exceeded",
    "chunk_size_exceeded", "insufficient_audio_activity",
  ]

  private var ready = false
  private var unsent = Data()
  private var bytesSinceCommit = 0
  private var outstanding = 0
  private var commitsSent = 0
  private var answersReceived = 0
  private var stretch = 0.0
  private var mayRetryStop = false
  private var retryAt: ContinuousClock.Instant?

  init() {}

  let logName = "scribe"
  let startFields: [String: SpeechLogValue] = [:]
  let announcesReady = true
  let periodic: (every: Duration, message: SpeechSocketMessage)? = nil
  var stopAnswered: Bool { outstanding == 0 && retryAt == nil }
  var finishFields: [String: SpeechLogValue] {
    ["commits_sent": .int(commitsSent), "commit_answers": .int(answersReceived)]
  }

  func url(for credential: SpeechCredential) throws -> URL {
    // A key must never be in an address.
    guard case .accessToken(let token) = credential else { throw SpeechEngineError.missingCredential }
    var components = URLComponents()
    components.scheme = "wss"
    components.host = "api.elevenlabs.io"
    components.path = "/v1/speech-to-text/realtime"
    components.queryItems = [
      URLQueryItem(name: "model_id", value: "scribe_v3_live"), URLQueryItem(name: "audio_format", value: "pcm_16000"),
      URLQueryItem(name: "commit_strategy", value: "manual"),
      // Zero retention, where the account has it.
      URLQueryItem(name: "enable_logging", value: "false"),
      // A long silence sends nothing back, and the socket gives up after 15 s without a message.
      URLQueryItem(name: "keepalive_interval_ms", value: "5000"),
      URLQueryItem(name: "language_code", value: "en"), URLQueryItem(name: "token", value: token),
    ]
    // URLComponents leaves "+", which a server may read as a space.
    components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
    guard let url = components.url else { throw SpeechEngineError.missingCredential }
    return url
  }

  mutating func audio(_ pcm16: Data) -> SpeechSocketMessage? {
    unsent.append(pcm16)
    return nextAudio()
  }

  mutating func nextAudio() -> SpeechSocketMessage? {
    let remaining = Self.commitBytes - bytesSinceCommit
    guard unsent.count >= min(Self.pieceBytes, remaining) else { return nil }
    let count = min(unsent.count, remaining, Self.secondBytes)
    let audio = unsent.prefix(count)
    unsent.removeFirst(count)
    bytesSinceCommit += count
    return piece(audio, commit: bytesSinceCommit == Self.commitBytes)
  }

  mutating func stop() -> SpeechSocketMessage? {
    guard bytesSinceCommit > 0 || !unsent.isEmpty else { return nil }
    let audio = unsent
    unsent = Data()
    mayRetryStop = true
    return piece(audio, commit: true)
  }

  mutating func retryStop() -> SpeechSocketMessage? {
    guard let retryAt, ContinuousClock.now >= retryAt else { return nil }
    self.retryAt = nil
    return piece(Data(), commit: true)
  }

  private mutating func piece(_ audio: Data, commit: Bool) -> SpeechSocketMessage {
    if commit {
      bytesSinceCommit = 0
      outstanding += 1
      commitsSent += 1
    }
    // Base64 has nothing JSON needs escaped.
    return .string(
      #"{"message_type":"input_audio_chunk","audio_base_64":"\#(audio.base64EncodedString())","commit":\#(commit),"sample_rate":16000}"#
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
      stretch += 1
      answersReceived += 1
      guard outstanding > 0 else { return [.result([settled]), .note("speech.commit_unasked", [:])] }
      outstanding -= 1
      return [.result([settled])]
    case "commit_throttled" where mayRetryStop && outstanding > 0:
      mayRetryStop = false
      outstanding -= 1
      retryAt = ContinuousClock.now.advanced(by: .seconds(1))
      return []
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
