#if canImport(Speech) && os(iOS)
  import AVFoundation
  import Foundation
  import Speech

  /// Apple's on-device recognizer. Asking for speech permission is the app's job (a keyboard can't show that
  /// prompt); `start` throws `unavailable` without it, or when this device and locale can't recognize on-device:
  /// audio never goes to Apple's servers.
  @MainActor
  public final class AppleSpeechEngine: SpeechEngine {
    @MainActor
    private final class Session {
      var request: SFSpeechAudioBufferRecognitionRequest?
      var task: SFSpeechRecognitionTask?
      var continuation: AsyncThrowingStream<SpeechSegment, Error>.Continuation?
      var finishDeadline: ContinuousClock.Instant?
      var outcome: Result<Void, Error>?

      init(
        request: SFSpeechAudioBufferRecognitionRequest,
        continuation: AsyncThrowingStream<SpeechSegment, Error>.Continuation
      ) {
        self.request = request
        self.continuation = continuation
      }
    }

    public nonisolated let name = "apple-speech"
    private let locale: Locale
    private let log: SpeechLog?
    private var session: Session?

    public init(locale: Locale = .current, log: SpeechLog? = nil) {
      self.locale = locale; self.log = log
    }

    public func start(
      credential _: (@Sendable () async throws -> SpeechCredential)?
    ) async throws
      -> AsyncThrowingStream<SpeechSegment, Error>
    {
      if let session { end(.failure(CancellationError()), session: session) }
      session = nil
      try Task.checkCancellation()
      guard SFSpeechRecognizer.authorizationStatus() == .authorized,
        let recognizer = SFSpeechRecognizer(locale: locale), recognizer.isAvailable,
        recognizer.supportsOnDeviceRecognition
      else { throw SpeechEngineError.unavailable }
      let request = SFSpeechAudioBufferRecognitionRequest()
      request.shouldReportPartialResults = true
      request.requiresOnDeviceRecognition = true
      let (stream, continuation) = AsyncThrowingStream<SpeechSegment, Error>.makeStream(
        bufferingPolicy: .bufferingOldest(64))
      let session = Session(request: request, continuation: continuation)
      self.session = session
      log?("speech.start", ["engine": .mode("apple"), "on_device": .bool(true)])
      session.task = recognizer.recognitionTask(with: request) { [weak self, weak session] result, error in
        let segment = result.map {
          SpeechSegment(
            start: 0, text: $0.bestTranscription.formattedString, isFinal: $0.isFinal,
            words: $0.bestTranscription.segments.compactMap {
              guard $0.duration > 0 else { return nil }
              return SpeechWord(text: $0.substring, start: $0.timestamp, end: $0.timestamp + $0.duration)
            })
        }
        let failed = error != nil
        let heardNothing =
          (error as NSError?).map {
            $0.domain == "kAFAssistantErrorDomain" && [1110, 301].contains($0.code)
          } ?? false
        Task { @MainActor in
          guard let self, let session, let continuation = session.continuation else { return }
          if let segment, case .dropped = continuation.yield(segment) {
            self.end(.failure(SpeechEngineError.segmentOverflow), session: session)
          } else if failed {
            let endsQuietly = heardNothing && session.finishDeadline != nil
            self.end(endsQuietly ? .success(()) : .failure(SpeechEngineError.serviceError), session: session)
          } else if segment?.isFinal == true {
            self.end(.success(()), session: session)
          }
        }
      }
      return stream
    }

    public func appendAudio(_ pcm16: Data) async throws {
      let frames = try SpeechAudio.frameCount(for: pcm16)
      guard frames > 0 else { return }
      guard let session, let request = session.request, session.finishDeadline == nil else {
        throw SpeechEngineError.notStarted
      }
      guard let capacity = AVAudioFrameCount(exactly: frames),
        let format = AVAudioFormat(
          commonFormat: .pcmFormatInt16, sampleRate: SpeechAudio.sampleRate, channels: 1, interleaved: true),
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity),
        let samples = buffer.int16ChannelData
      else { throw SpeechEngineError.invalidAudio }
      buffer.frameLength = capacity
      pcm16.copyBytes(to: UnsafeMutableRawBufferPointer(start: samples[0], count: pcm16.count))
      request.append(buffer)
    }

    public func finish() async throws {
      guard let session else { return }
      let clock = ContinuousClock()
      do {
        try Task.checkCancellation()
        if session.finishDeadline == nil, let request = session.request {
          session.finishDeadline = clock.now.advanced(by: .seconds(5))
          request.endAudio()
          session.task?.finish()
        }
        if let deadline = session.finishDeadline {
          while session.outcome == nil, clock.now < deadline {
            try await clock.sleep(until: min(deadline, clock.now.advanced(by: .milliseconds(20))))
          }
        }
        try Task.checkCancellation()
        end(.failure(SpeechEngineError.finishTimedOut), session: session)
      } catch {
        end(.failure(CancellationError()), session: session)
      }
      try session.outcome?.get()
    }

    public func cancel() async {
      if let session { end(.failure(CancellationError()), session: session) }
    }

    private func end(_ outcome: Result<Void, Error>, session: Session) {
      guard let continuation = session.continuation else { return }
      session.outcome = outcome
      session.continuation = nil
      session.task?.cancel(); session.task = nil; session.request = nil
      switch outcome {
      case .success: continuation.finish()
      case .failure(let error): continuation.finish(throwing: error)
      }
    }
  }
#endif
