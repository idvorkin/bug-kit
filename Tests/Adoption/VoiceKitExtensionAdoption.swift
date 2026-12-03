// A keyboard extension's use of VoiceKit, typechecked by CI with `-application-extension` against VoiceKit built the
// same way (bug-kit#26: the keyboard can't link BugKit). If anything in VoiceKit needs the containing app, this
// stops compiling.
import Foundation
import VoiceKit

@MainActor
final class KeyboardDictation {
  private var engine: (any SpeechEngine)?
  private var listening: Task<Void, Error>?
  private(set) var typed = ""

  func start(key: String, live: Bool) async throws {
    var options = DeepgramSpeechEngine.Options()
    options.finalization = live ? .live : .service
    let engine = DeepgramSpeechEngine(options: options) { event, fields in
      _ = (event, fields)  // the keyboard's own log; never words or the key
    }
    let segments = try await engine.start { .apiKey(key) }
    self.engine = engine
    listening = Task { [weak self] in
      for try await segment in segments where segment.isFinal { self?.typed += segment.text + " " }
    }
  }

  func feed(_ pcm16: Data) async throws { try await engine?.appendAudio(pcm16) }

  func stop() async throws {
    guard let engine, let listening else { return }
    self.engine = nil
    self.listening = nil
    do {
      try await engine.finish()
    } catch {
      _ = await listening.result
      throw error
    }
    try await listening.value
  }

  #if canImport(Speech) && os(iOS)
    let microphones = MicrophonePicker(session: SystemMicrophoneSession(), store: .defaults())
    func onDevice() -> any SpeechEngine { AppleSpeechEngine() }
  #endif
}
