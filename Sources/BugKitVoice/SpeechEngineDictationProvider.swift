import BugKit
import Foundation
import VoiceKit

/// Any VoiceKit engine as BugKit's dictation (`NoteDictation`, the report dialog). A fresh one, with a fresh engine,
/// for each dictation. The dictation opens the microphone only after the engine's `start` returns.
///
/// An error thrown by `credential` reaches the dictation's log and copyable problem as it is, so the person can read
/// why there is no key or token; it must hold neither.
public actor SpeechEngineDictationProvider: BugDictationProvider {
  public nonisolated let name: String
  public nonisolated let requiresSpeechAuthorization: Bool
  private let engine: any SpeechEngine
  private let credential: (@Sendable () async throws -> SpeechCredential)?
  private var reader: Task<Void, Never>?
  private var cancelled = false
  private var finishing = false

  /// `requiresSpeechAuthorization`: true for an engine that uses Apple's recognizer.
  public init(
    name: String, engine: any SpeechEngine, requiresSpeechAuthorization: Bool = false,
    credential: (@Sendable () async throws -> SpeechCredential)? = nil
  ) {
    self.name = name; self.engine = engine; self.requiresSpeechAuthorization = requiresSpeechAuthorization
    self.credential = credential
  }

  public func start() async throws -> AsyncThrowingStream<String, Error> {
    // Fetched here, not by the engine, which would put its own error in place of the app's.
    let value = try await credential?()
    guard !cancelled else { throw CancellationError() }
    let segments: AsyncThrowingStream<SpeechSegment, Error>
    if let value { segments = try await engine.start { value } } else { segments = try await engine.start() }
    guard !cancelled else {
      await engine.cancel()
      throw CancellationError()
    }
    let (stream, continuation) = AsyncThrowingStream<String, Error>.makeStream(bufferingPolicy: .bufferingNewest(32))
    reader = Task {
      var transcript = SpeechTranscript()
      do {
        for try await segment in segments { continuation.yield(transcript.update(segment)) }
        continuation.finish()
      } catch is CancellationError {
        continuation.finish()
      } catch {
        // While stopping, `finish` reports it, so the dictation says it once.
        if finishing { continuation.finish() } else { continuation.finish(throwing: error) }
      }
    }
    return stream
  }

  public func appendAudio(_ pcm16: Data) async throws { try await engine.appendAudio(pcm16) }

  /// Returns once every word the engine gave has been passed on.
  public func finish() async throws {
    finishing = true
    try await engine.finish()
    await reader?.value
  }

  public func cancel() async {
    cancelled = true
    await engine.cancel()
  }
}
