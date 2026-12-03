#if canImport(Network)
  import Network
  import XCTest

  @testable import BugKitTracing

  /// Answers each request on this device with bytes written by the test, then closes.
  final class LoopbackServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "loopback")
    private let answer: @Sendable (String) -> String
    private let lock = NSLock()
    private var seen: [String] = []

    init(_ answer: @escaping @Sendable (String) -> String) throws {
      self.answer = answer
      let parameters = NWParameters.tcp
      parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
      listener = try NWListener(using: parameters)
      let ready = DispatchSemaphore(value: 0)
      listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
      listener.newConnectionHandler = { [weak self] connection in
        guard let self else { return }
        connection.start(queue: self.queue)
        self.read(connection, Data())
      }
      listener.start(queue: queue)
      guard ready.wait(timeout: .now() + 5) == .success else { throw URLError(.cannotConnectToHost) }
    }

    var address: String { "http://127.0.0.1:\(listener.port!.rawValue)" }
    var requests: [String] {
      lock.lock()
      defer { lock.unlock() }
      return seen
    }
    func stop() { listener.cancel() }

    private func read(_ connection: NWConnection, _ before: Data) {
      connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, done, error in
        guard let self else { return }
        let all = before + (data ?? Data())
        let text = String(decoding: all, as: UTF8.self)
        guard let head = text.range(of: "\r\n\r\n") else {
          if !done && error == nil { self.read(connection, all) }
          return
        }
        let length =
          text[..<head.lowerBound].components(separatedBy: "\r\n")
          .first { $0.lowercased().hasPrefix("content-length:") }
          .flatMap { Int($0.dropFirst(15).trimmingCharacters(in: .whitespaces)) } ?? 0
        if text[head.upperBound...].utf8.count < length && !done && error == nil {
          self.read(connection, all)
          return
        }
        self.lock.lock()
        self.seen.append(text)
        self.lock.unlock()
        connection.send(
          content: Data(self.answer(text).utf8), contentContext: .finalMessage, isComplete: true,
          completion: .contentProcessed { _ in })
      }
    }
  }

  final class LoopbackTests: XCTestCase {
    static func ok(_ body: String, length: Int? = nil, status: String = "200 OK") -> String {
      "HTTP/1.1 \(status)\r\nContent-Type: application/json\r\nContent-Length: \(length ?? body.utf8.count)\r\n"
        + "Connection: close\r\n\r\n\(body)"
    }
    static func redirect(to address: String) -> String {
      "HTTP/1.1 302 Found\r\nLocation: \(address)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
    }

    func testARedirectKeepsTraceparentOnlyOnTheCockpit() async throws {
      let other = try LoopbackServer { _ in Self.ok("{}") }
      let elsewhere = other.address + "/other"
      let cockpit = try LoopbackServer { request in
        if request.hasPrefix("GET /away ") { return Self.redirect(to: elsewhere) }
        if request.hasPrefix("GET /stay ") { return Self.redirect(to: "/end") }
        return Self.ok("{}")
      }
      defer {
        other.stop()
        cockpit.stop()
      }
      let tracing = Tracing()
      tracing.start(
        TracingConfig(
          endpoint: TracingTests.collector, cockpit: URL(string: cockpit.address), service: "probe"),
        transport: FakeTransport(), delay: 600)
      let span = tracing.span("send", kind: .client)
      let direct = URLSessionConfiguration.ephemeral
      direct.connectionProxyDictionary = [:]
      let session = URLSession(configuration: direct)
      let delegated = URLSession(configuration: direct, delegate: TraceRedirectDelegate(), delegateQueue: nil)
      for path in ["/away", "/stay"] {
        var request = URLRequest(url: URL(string: cockpit.address + path)!)
        tracing.propagate(span, in: &request)
        _ = try await session.data(for: request, delegate: TraceRedirectDelegate())
        _ = try await delegated.data(for: request)
      }
      let sent = cockpit.requests
      XCTAssertEqual(sent.count, 6)
      for request in sent { XCTAssertTrue(request.contains(span.traceparent), request) }
      XCTAssertEqual(other.requests.count, 2)
      for request in other.requests { XCTAssertFalse(request.lowercased().contains("traceparent"), request) }
      session.invalidateAndCancel()
      delegated.invalidateAndCancel()
    }

    func testOnlyAWhole200IsASuccessAndRefusedSpansAreRead() async throws {
      let long = String(repeating: " ", count: 65_537)
      let cases: [(String, Int?)] = [
        (Self.ok("{}"), 0),
        (Self.ok(""), 0),
        (Self.ok(#"{"partialSuccess":{"rejectedSpans":"3"}}"#), 3),
        (Self.ok(#"{"partialSuccess":{"rejectedSpans":4}}"#), 4),
        (Self.ok("{}", length: 50), nil),
        (Self.ok("", status: "202 Accepted"), nil),
        ("HTTP/1.1 204 No Content\r\nConnection: close\r\n\r\n", nil),
        (Self.ok("", status: "503 Service Unavailable"), nil),
        (Self.ok(long), nil),
      ]
      for (answer, expected) in cases {
        let server = try LoopbackServer { _ in answer }
        let url = URL(string: server.address + "/v1/traces")!
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = Data("{}".utf8)
        let sending = request
        let transport = URLSessionTransport(endpoint: url)
        let result = await withCheckedContinuation { (done: CheckedContinuation<Int?, Never>) in
          transport.send(sending) { done.resume(returning: $0) }
        }
        XCTAssertEqual(result, expected, String(answer.prefix(120)))
        server.stop()
      }
    }

    func testACollectorOnThisDeviceIsReachedWithoutAProxy() {
      let local = URLSessionTransport(endpoint: URL(string: "http://127.0.0.1:4318/v1/traces")!)
      XCTAssertEqual(local.configuration.connectionProxyDictionary?.isEmpty, true)
      let far = URLSessionTransport(endpoint: TracingTests.collector)
      XCTAssertNil(far.configuration.connectionProxyDictionary)
    }
  }
#endif
