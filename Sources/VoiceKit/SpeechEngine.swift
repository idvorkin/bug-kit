import Foundation

/// The audio every engine takes: mono, signed little-endian 16-bit PCM at 16 kHz. Apps and keyboards convert
/// what their microphone gives them to this before feeding it (step 2, S5, brings a shared microphone input).
public enum SpeechAudio {
  public static let sampleRate = 16_000.0
  public static let bytesPerSample = 2
  /// Seconds of audio in a buffer of this format.
  public static func seconds(of pcm16: Data) -> Double { Double(pcm16.count / bytesPerSample) / sampleRate }
}

/// One word with its time in the audio, when the engine knows it.
public struct SpeechWord: Equatable, Sendable {
  public let text: String
  public let start: Double
  public let end: Double
  public init(text: String, start: Double, end: Double) { self.text = text; self.start = start; self.end = end }
}

/// What an engine reports: either an interim guess, which a later segment replaces, or final words, which never
/// change. `words` is empty when the engine has no word times.
public struct SpeechSegment: Equatable, Sendable {
  public let text: String
  public let isFinal: Bool
  public let words: [SpeechWord]
  public init(text: String, isFinal: Bool, words: [SpeechWord] = []) {
    self.text = text; self.isFinal = isFinal; self.words = words
  }
}

/// One speech-to-text session. A fresh engine per dictation; `start` before `appendAudio`.
/// `finish` asks for the last words and returns once they are in (or after a short cap, throwing
/// `SpeechEngineError.finishTimedOut`); `cancel` drops everything at once. Both end the segment stream.
public protocol SpeechEngine: Sendable {
  var name: String { get }
  func start() async throws -> AsyncThrowingStream<SpeechSegment, Error>
  func appendAudio(_ pcm16: Data) async throws
  func finish() async throws
  func cancel() async
}

/// Errors carry no words, no service reply and no key, so they are safe to log, show and file.
public enum SpeechEngineError: Error, Equatable, LocalizedError, Sendable {
  case notStarted, invalidEndpoint, missingCredential, serviceError, unreadableReply, connectionLost, finishTimedOut
  case unavailable

  public var errorDescription: String? {
    switch self {
    case .notStarted: "Speech recognition has not started"
    case .invalidEndpoint: "The speech service needs a secure WebSocket endpoint"
    case .missingCredential: "The speech service has no key"
    case .serviceError: "The speech service reported an error"
    case .unreadableReply: "The speech service returned an unreadable reply"
    case .connectionLost: "The connection to the speech service was lost"
    case .finishTimedOut: "The speech service did not finish in time"
    case .unavailable: "Speech recognition is not available on this device"
    }
  }
}

/// A log value. VoiceKit logs only counts, durations, flags and modes, never words or keys.
public enum SpeechLogValue: Equatable, Sendable {
  case int(Int), double(Double), bool(Bool), mode(String)
}

/// The app's own logger (BugKit's SessionLog, Voice KB's Diag). VoiceKit never writes anywhere itself.
public typealias SpeechLog = @Sendable (_ event: String, _ fields: [String: SpeechLogValue]) -> Void
