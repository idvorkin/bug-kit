import Foundation

/// The audio every engine takes: mono, signed little-endian 16-bit PCM at 16 kHz. Apps and keyboards convert
/// what their microphone gives them to this before feeding it (`SpeechInput` is the seam for sharing capture).
public enum SpeechAudio {
  public static let sampleRate = 16_000.0
  public static let bytesPerSample = 2

  static func frameCount(for pcm16: Data) throws -> Int {
    guard pcm16.count.isMultiple(of: bytesPerSample) else { throw SpeechEngineError.invalidAudio }
    return pcm16.count / bytesPerSample
  }
}

/// One word with its time in the audio, when the engine knows it.
public struct SpeechWord: Equatable, Sendable {
  public let text: String
  public let start: Double
  public let end: Double
  public init(text: String, start: Double, end: Double) { self.text = text; self.start = start; self.end = end }
}

/// What an engine reports: either an interim guess, which a later segment replaces, or final words, which never
/// change. `words` is empty when the engine has no word times. `start` identifies a result and stays the same while
/// it is revised. It is an audio time when available, and a successive stretch identifier for Scribe.
/// Live mode can split one result into several segments with the same `start`, so use `SpeechTranscript` rather
/// than `start` alone to build the whole text.
public struct SpeechSegment: Equatable, Sendable {
  public let start: Double
  public let text: String
  public let isFinal: Bool
  public let words: [SpeechWord]
  let sliceStart: Double

  public init(start: Double, text: String, isFinal: Bool, words: [SpeechWord] = []) {
    self.init(start: start, sliceStart: start, text: text, isFinal: isFinal, words: words)
  }

  init(start: Double, sliceStart: Double, text: String, isFinal: Bool, words: [SpeechWord]) {
    self.start = start; self.sliceStart = sliceStart; self.text = text; self.isFinal = isFinal; self.words = words
  }
}

public enum SpeechCredential: Sendable {
  case apiKey(String)
  case accessToken(String)

  var value: String {
    switch self {
    case .apiKey(let value), .accessToken(let value): value
    }
  }
}

/// One speech-to-text session. A fresh engine per dictation; `start` before `appendAudio`.
/// `finish` asks for the last words and returns once they are in (or after a short cap, throwing
/// `SpeechEngineError.finishTimedOut`); `cancel` ends the session without waiting for final words.
/// Both end the segment stream and allow bounded socket cleanup when applicable.
public protocol SpeechEngine: Sendable {
  var name: String { get }
  func start(
    credential: (@Sendable () async throws -> SpeechCredential)?
  ) async throws
    -> AsyncThrowingStream<SpeechSegment, Error>
  func appendAudio(_ pcm16: Data) async throws
  func finish() async throws
  func cancel() async
}

extension SpeechEngine {
  public func start() async throws -> AsyncThrowingStream<SpeechSegment, Error> {
    try await start(credential: nil)
  }
}

/// Errors carry no words, no service reply and no key, so they are safe to log, show and file.
public enum SpeechEngineError: Error, Equatable, LocalizedError, Sendable {
  case notStarted, invalidAudio, missingCredential, serviceError, unreadableReply, connectionLost, finishTimedOut
  case segmentOverflow
  case unavailable
  /// The service refused the key or token (HTTP 401 or 403 before connection, or Scribe's `auth_error` before readiness).
  /// Once connected, a lost connection is `connectionLost`, whatever the cause (Larry, 2026-12-02, igor2-88g.2014).
  case credentialRejected
  /// The device has no network it may use, and the session never connected. A network lost after that is
  /// `connectionLost`.
  case noNetwork

  public var errorDescription: String? {
    switch self {
    case .notStarted: "Speech recognition has not started"
    case .invalidAudio: "Speech audio must contain complete PCM16 samples"
    case .missingCredential: "The speech service could not obtain a credential"
    case .serviceError: "The speech service reported an error"
    case .unreadableReply: "The speech service returned an unreadable reply"
    case .connectionLost: "The connection to the speech service was lost"
    case .finishTimedOut: "The speech service did not finish in time"
    case .segmentOverflow: "The speech transcript consumer could not keep up"
    case .unavailable: "Speech recognition is not available on this device"
    case .credentialRejected: "The speech service refused the key"
    case .noNetwork: "There is no network connection"
    }
  }
}

/// A log value. VoiceKit logs only safe diagnostic fields, never words, credentials, addresses or service reply text.
public enum SpeechLogValue: Equatable, Sendable {
  case int(Int), double(Double), bool(Bool), mode(String)
}

/// The app's own logger (BugKit's SessionLog, Voice KB's Diag). VoiceKit never writes anywhere itself.
public typealias SpeechLog = @Sendable (_ event: String, _ fields: [String: SpeechLogValue]) -> Void
