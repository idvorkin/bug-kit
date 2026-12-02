import Foundation

/// Where an engine's audio comes from. Step 1 (S1) leaves this to the app: each one already captures the
/// microphone its own way (an AVAudioEngine tap in an app, a hidden web view in Voice KB's keyboard) and feeds the
/// engine 16 kHz mono PCM16 through `SpeechEngine.appendAudio`.
///
/// Step 2 (S5) fills this in: a shared microphone input that lists the microphones, keeps the one the person picked,
/// and follows route changes (a headset plugged in, AirPods connecting, a call), re-arming its tap when the input
/// format changes. Apps then hand an engine a `SpeechInput` instead of feeding it themselves.
public protocol SpeechInput: Sendable {
  /// Starts delivering audio in `SpeechAudio`'s format until `stop`.
  func start(onAudio: @escaping @Sendable (Data) -> Void) async throws
  func stop() async
}
