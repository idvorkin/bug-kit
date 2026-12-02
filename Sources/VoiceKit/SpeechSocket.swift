import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

public enum SpeechSocketMessage: Sendable, Equatable {
  case string(String)
  case data(Data)
}

/// The transport boundary, so streaming behavior is tested against recorded replies without a key or a network.
public protocol SpeechSocket: Sendable {
  /// Starts the handshake. Audio sent before it completes is queued by the socket, so the first words are not
  /// held back by connection setup; a failed handshake surfaces on the first `receive`.
  func open() async throws
  func send(_ message: SpeechSocketMessage) async throws
  func receive() async throws -> SpeechSocketMessage
  func close() async
}

/// URLSession's WebSocket. The credential goes in the subprotocol (`token` for a key, `bearer` for a short-lived
/// token): iOS may drop a hand-set Authorization header from a WebSocket handshake, and a subprotocol keeps it out
/// of the URL. Ephemeral session: nothing is cached or written.
final class URLSessionSpeechSocket: SpeechSocket, @unchecked Sendable {
  private let session: URLSession
  private let task: URLSessionWebSocketTask

  init(url: URL, credential: DeepgramSpeechEngine.Credential) {
    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForRequest = 15
    session = URLSession(configuration: config)
    switch credential {
    case .apiKey(let key): task = session.webSocketTask(with: url, protocols: ["token", key])
    case .accessToken(let token): task = session.webSocketTask(with: url, protocols: ["bearer", token])
    }
    task.maximumMessageSize = 1_048_576
  }

  func open() async throws { task.resume() }

  func send(_ message: SpeechSocketMessage) async throws {
    switch message {
    case .string(let text): try await task.send(.string(text))
    case .data(let data): try await task.send(.data(data))
    }
  }

  func receive() async throws -> SpeechSocketMessage {
    switch try await task.receive() {
    case .string(let text): return .string(text)
    case .data(let data): return .data(data)
    @unknown default: return .data(Data())
    }
  }

  func close() async {
    task.cancel(with: .normalClosure, reason: nil)
    session.invalidateAndCancel()
  }
}
