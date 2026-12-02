// A keyboard extension's use of VoiceKit, typechecked by CI with `-application-extension` against VoiceKit built the
// same way (bug-kit#26: the keyboard can't link BugKit). If anything in VoiceKit needs the containing app, this
// stops compiling.
import Foundation
import VoiceKit

@MainActor
final class KeyboardDictation {
  private var engine: (any SpeechEngine)?
  private var listening: Task<Void, Never>?
  private(set) var typed = ""

  func start(key: String, live: Bool) async throws {
    var options = DeepgramSpeechEngine.Options()
    options.finalization = live ? .live : .service
    let engine = DeepgramSpeechEngine(credential: { .apiKey(key) }, options: options) { event, fields in
      _ = (event, fields)  // the keyboard's own log; never words or the key
    }
    self.engine = engine
    let segments = try await engine.start()
    listening = Task { @MainActor in
      do {
        for try await segment in segments where segment.isFinal { self.typed += segment.text + " " }
      } catch {}
    }
  }

  func feed(_ pcm16: Data) async { try? await engine?.appendAudio(pcm16) }

  func stop() async {
    try? await engine?.finish()
    listening = nil
  }

  #if canImport(Speech) && os(iOS)
    func onDevice() -> any SpeechEngine { AppleSpeechEngine() }
  #endif
}
