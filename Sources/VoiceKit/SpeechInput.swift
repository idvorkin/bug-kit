import Foundation

/// Where an engine's audio comes from. Step 1 (S1) leaves this to the app: each one already captures the
/// microphone its own way (an AVAudioEngine tap in an app, a hidden web view in Voice KB's keyboard) and feeds the
/// engine 16 kHz mono PCM16 through `SpeechEngine.appendAudio`.
///
/// Choosing the microphone and keeping it is `MicrophonePicker`. This protocol is the seam for sharing the capture
/// itself, so an app can hand an engine a `SpeechInput` instead of feeding it.
public protocol SpeechInput: Sendable {
  /// Starts delivering audio in `SpeechAudio`'s format until `stop`.
  func start(onAudio: @escaping @Sendable (Data) -> Void) async throws
  func stop() async
}
