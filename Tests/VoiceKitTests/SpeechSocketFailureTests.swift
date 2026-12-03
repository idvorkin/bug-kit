// Story 052: a refused key and no network each end a session with an error of their own. Only the kind travels: no
// key, URL, reply or body. The refusals come from a real local server through the real URLSession socket, so they
// check what URLSession reports, not what a fake says it does. Expected statuses: Deepgram answers a bad key with
// HTTP 401 and a key without access with 403 (its API's documented errors).
#if canImport(Network)
  import Network
  import XCTest

  @testable import VoiceKit

  private let socketKey = "dg-secret-key-456"

  final class SpeechSocketFailureTests: XCTestCase {
    func testARefusedHandshakeIsARejectedCredential() async throws {
      for status in ["401 Unauthorized", "403 Forbidden"] {
        let error = try await handshakeError(answering: status)
        XCTAssertEqual(error as? SpeechEngineError, .credentialRejected, status)
        assertNothingPrivate(error)
      }
    }

    func testAnotherHandshakeAnswerIsALostConnection() async throws {
      for status in ["500 Internal Server Error", "404 Not Found"] {
        let error = try await handshakeError(answering: status)
        XCTAssertEqual(error as? SpeechEngineError, .connectionLost, status)
      }
    }

    func testNoServerIsALostConnectionNotARejectedKey() async throws {
      let server = try await RefusingServer.start(answering: "401 Unauthorized")
      let url = server.url
      server.stop()
      let error = try await receiveError(from: url)
      XCTAssertEqual(error as? SpeechEngineError, .connectionLost)
    }

    func testNoNetworkIsItsOwnError() {
      for code in [URLError.notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff, .callIsActive] {
        XCTAssertEqual(SpeechEngineError(socketFailure: URLError(code), httpStatus: nil), .noNetwork)
      }
    }

    func testADropOrATimeoutIsStillALostConnection() {
      for code in [URLError.networkConnectionLost, .timedOut, .cannotConnectToHost, .badServerResponse] {
        XCTAssertEqual(SpeechEngineError(socketFailure: URLError(code), httpStatus: nil), .connectionLost)
      }
      // A session that was accepted (101) and dropped later was not refused.
      XCTAssertEqual(
        SpeechEngineError(socketFailure: URLError(.networkConnectionLost), httpStatus: 101), .connectionLost)
    }

    func testAnErrorThatQuotesTheKeyLosesIt() {
      let leaky = NSError(
        domain: "x", code: 1,
        userInfo: [NSLocalizedDescriptionKey: "token \(socketKey) at wss://api.deepgram.com/v1/listen"])
      for status in [nil, 401, 500] as [Int?] {
        assertNothingPrivate(SpeechEngineError(socketFailure: leaky, httpStatus: status))
      }
    }

    private func assertNothingPrivate(_ error: Error, file: StaticString = #filePath, line: UInt = #line) {
      let text = "\(error) \(error.localizedDescription)"
      for secret in [socketKey, "wss:", "ws:", "deepgram.com", "127.0.0.1", "private body"] {
        XCTAssertFalse(text.contains(secret), secret, file: file, line: line)
      }
    }

    private func handshakeError(answering status: String) async throws -> Error {
      let server = try await RefusingServer.start(answering: status)
      defer { server.stop() }
      return try await receiveError(from: server.url)
    }

    private func receiveError(from url: URL) async throws -> Error {
      struct NoError: Error {}
      let socket = URLSessionSpeechSocket(url: url, credential: .apiKey(socketKey))
      socket.open()
      do {
        _ = try await socket.receive()
      } catch {
        await socket.close()
        return error
      }
      await socket.close()
      throw NoError()
    }
  }

  /// Answers every connection with one HTTP status and a body, then closes it.
  private final class RefusingServer: @unchecked Sendable {
    private let listener: NWListener
    let url: URL

    private init(listener: NWListener, url: URL) { self.listener = listener; self.url = url }

    static func start(answering status: String) async throws -> RefusingServer {
      let parameters = NWParameters.tcp
      parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
      let listener = try NWListener(using: parameters)
      let reply = Data(
        "HTTP/1.1 \(status)\r\nContent-Length: 12\r\nConnection: close\r\n\r\nprivate body".utf8)
      let queue = DispatchQueue(label: "refusing-server")
      listener.newConnectionHandler = { connection in
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { _, _, _, _ in
          connection.send(content: reply, completion: .contentProcessed { _ in connection.cancel() })
        }
      }
      let port: UInt16 = try await withCheckedThrowingContinuation { continuation in
        listener.stateUpdateHandler = { state in
          switch state {
          case .ready:
            listener.stateUpdateHandler = nil
            continuation.resume(returning: listener.port?.rawValue ?? 0)
          case .failed(let error):
            listener.stateUpdateHandler = nil
            continuation.resume(throwing: error)
          default: break
          }
        }
        listener.start(queue: queue)
      }
      return RefusingServer(listener: listener, url: URL(string: "ws://127.0.0.1:\(port)/v1/listen")!)
    }

    func stop() { listener.cancel() }
  }
#endif
