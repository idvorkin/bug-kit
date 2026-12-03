import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

enum SpeechSocketMessage: Sendable, Equatable {
  case string(String)
  case data(Data)
}

/// The transport boundary, so streaming behavior is tested against recorded replies without a key or a network.
protocol SpeechSocket: Sendable {
  /// Starts the handshake. Audio sent before it completes is queued by the socket, so the first words are not
  /// held back by connection setup; a failed handshake surfaces on the first `receive`.
  func open()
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
  private let delegate = ListenSessionDelegate()

  var hasConnected: Bool { delegate.hasConnected }

  init(url: URL, credential: SpeechCredential) {
    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForRequest = 15
    session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
    switch credential {
    case .apiKey(let key): task = session.webSocketTask(with: url, protocols: ["token", key])
    case .accessToken(let token): task = session.webSocketTask(with: url, protocols: ["bearer", token])
    }
    task.maximumMessageSize = 1_048_576
  }

  func open() { task.resume() }

  func send(_ message: SpeechSocketMessage) async throws {
    do {
      switch message {
      case .string(let text): try await task.send(.string(text))
      case .data(let data): try await task.send(.data(data))
      }
    } catch { throw failure(error) }
  }

  func receive() async throws -> SpeechSocketMessage {
    let message: URLSessionWebSocketTask.Message
    do { message = try await task.receive() } catch { throw failure(error) }
    delegate.markConnected()
    switch message {
    case .string(let text): return .string(text)
    case .data(let data): return .data(data)
    @unknown default: return .data(Data())
    }
  }

  /// URLSession's error can quote the address, so only its kind leaves the socket.
  private func failure(_ error: Error) -> SpeechEngineError {
    SpeechEngineError(
      socketFailure: error, connected: hasConnected, httpStatus: (task.response as? HTTPURLResponse)?.statusCode)
  }

  func close() async {
    task.cancel(with: .normalClosure, reason: nil)
    session.invalidateAndCancel()
  }
}

private final class ListenSessionDelegate: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {
  private let lock = NSLock()
  private var connected = false

  var hasConnected: Bool { lock.withLock { connected } }

  func markConnected() { lock.withLock { connected = true } }

  func urlSession(
    _ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?
  ) {
    markConnected()
  }

  func urlSession(
    _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
  ) {
    completionHandler(nil)
  }
}

extension SpeechEngineError {
  /// Why a socket failed. Once it has connected, always `connectionLost` (Larry, 2026-12-02, igor2-88g.2014); before
  /// that, the handshake's HTTP answer, else URLSession's code. Nothing else of the error is kept.
  init(socketFailure error: Error, connected: Bool, httpStatus: Int?) {
    guard !connected else {
      self = .connectionLost
      return
    }
    switch httpStatus {
    case 401, 403: self = .credentialRejected
    default:
      switch (error as? URLError)?.code {
      case .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff, .callIsActive: self = .noNetwork
      default: self = .connectionLost
      }
    }
  }
}
