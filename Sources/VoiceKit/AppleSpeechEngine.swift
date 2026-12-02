#if canImport(Speech) && os(iOS)
  import AVFoundation
  import Foundation
  import Speech

  /// Apple's recognizer, on the device when it supports that, behind the same calls as Deepgram. Asking for speech
  /// permission is the app's job (a keyboard can't show that prompt); `start` throws `unavailable` without it.
  @MainActor
  public final class AppleSpeechEngine: SpeechEngine {
    public nonisolated let name = "apple-speech"
    private let locale: Locale
    private let log: SpeechLog?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var continuation: AsyncThrowingStream<SpeechSegment, Error>.Continuation?
    private var owner = UUID()
    private var finishing = false
    private let finishCap: Duration

    public init(locale: Locale = .current, finishCap: Duration = .seconds(5), log: SpeechLog? = nil) {
      self.locale = locale; self.finishCap = finishCap; self.log = log
    }

    public func start() async throws -> AsyncThrowingStream<SpeechSegment, Error> {
      await cancel()
      guard SFSpeechRecognizer.authorizationStatus() == .authorized,
        let recognizer = SFSpeechRecognizer(locale: locale), recognizer.isAvailable
      else { throw SpeechEngineError.unavailable }
      let generation = UUID()
      owner = generation
      let request = SFSpeechAudioBufferRecognitionRequest()
      request.shouldReportPartialResults = true
      request.requiresOnDeviceRecognition = recognizer.supportsOnDeviceRecognition
      self.request = request
      finishing = false
      let (stream, continuation) = AsyncThrowingStream<SpeechSegment, Error>.makeStream(
        bufferingPolicy: .bufferingNewest(64))
      self.continuation = continuation
      log?(
        "speech.start",
        ["engine": .mode("apple"), "on_device": .bool(request.requiresOnDeviceRecognition)])
      task = recognizer.recognitionTask(with: request) { [weak self] result, error in
        let text = result?.bestTranscription.formattedString
        let words = (result?.bestTranscription.segments ?? []).map {
          SpeechWord(text: $0.substring, start: $0.timestamp, end: $0.timestamp + $0.duration)
        }
        let isFinal = result?.isFinal ?? false
        let failed = error != nil
        Task { @MainActor in
          guard let self, self.owner == generation else { return }
          if let text { self.continuation?.yield(SpeechSegment(text: text, isFinal: isFinal, words: words)) }
          if isFinal || (failed && self.finishing) {
            self.continuation?.finish(); self.continuation = nil
          } else if failed {
            self.continuation?.finish(throwing: SpeechEngineError.serviceError); self.continuation = nil
          }
        }
      }
      return stream
    }

    public func appendAudio(_ pcm16: Data) async throws {
      guard let request,
        let format = AVAudioFormat(
          commonFormat: .pcmFormatInt16, sampleRate: SpeechAudio.sampleRate, channels: 1, interleaved: true),
        let buffer = AVAudioPCMBuffer(
          pcmFormat: format, frameCapacity: AVAudioFrameCount(pcm16.count / SpeechAudio.bytesPerSample)),
        let samples = buffer.int16ChannelData
      else { throw SpeechEngineError.notStarted }
      buffer.frameLength = buffer.frameCapacity
      pcm16.copyBytes(to: UnsafeMutableRawBufferPointer(start: samples[0], count: pcm16.count))
      request.append(buffer)
    }

    public func finish() async throws {
      let generation = owner
      finishing = true
      request?.endAudio()
      task?.finish()
      let clock = ContinuousClock()
      let deadline = clock.now.advanced(by: finishCap)
      while owner == generation, continuation != nil, clock.now < deadline {
        try await Task.sleep(for: .milliseconds(20))
      }
      guard owner == generation else { throw CancellationError() }
      let timedOut = continuation != nil
      await cancel()
      if timedOut { throw SpeechEngineError.finishTimedOut }
    }

    public func cancel() async {
      owner = UUID()
      task?.cancel(); task = nil; request = nil
      continuation?.finish(); continuation = nil
    }
  }
#endif
