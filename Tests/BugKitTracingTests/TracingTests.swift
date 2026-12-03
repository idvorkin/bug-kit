import XCTest

@testable import BugKitTracing

final class FakeTransport: TraceTransport, @unchecked Sendable {
  private let lock = NSLock()
  private var sent: [URLRequest] = []
  var answer = true
  var hold = false
  let arrived = XCTestExpectation(description: "a batch")
  func send(_ request: URLRequest, done: @escaping @Sendable (Bool) -> Void) {
    lock.lock()
    sent.append(request)
    lock.unlock()
    arrived.fulfill()
    if !hold { done(answer) }
  }
  var requests: [URLRequest] {
    lock.lock()
    defer { lock.unlock() }
    return sent
  }
  var bodies: [String] { requests.map { String(decoding: $0.httpBody ?? Data(), as: UTF8.self) } }
}

final class TracingTests: XCTestCase {
  static let collector = URL(string: "https://collector.example:8318/v1/traces")!
  static let cockpit = URL(string: "https://cockpit.example")!

  func on(_ transport: FakeTransport, delay: TimeInterval = 0.01) -> Tracing {
    let tracing = Tracing()
    XCTAssertTrue(
      tracing.start(
        TracingConfig(endpoint: Self.collector, cockpit: Self.cockpit, service: "probe", version: "1.2 (34)"),
        transport: transport, delay: delay))
    return tracing
  }

  func spans(_ transport: FakeTransport) throws -> [[String: Any]] {
    try transport.requests.flatMap { request -> [[String: Any]] in
      let json = try XCTUnwrap(JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any])
      let resource = try XCTUnwrap((json["resourceSpans"] as? [[String: Any]])?.first)
      return try XCTUnwrap((resource["scopeSpans"] as? [[String: Any]])?.first?["spans"] as? [[String: Any]])
    }
  }

  func testOffWithoutACollectorOrWithAnUnsafeOne() async {
    for address in [
      nil, "http://collector.example/v1/traces", "ftp://x/y", "https://user:pw@collector.example/v1/traces", "nonsense",
    ] as [String?] {
      let transport = FakeTransport()
      let tracing = Tracing()
      XCTAssertFalse(
        tracing.start(
          TracingConfig(endpoint: address.flatMap(URL.init(string:)), cockpit: Self.cockpit, service: "probe"),
          transport: transport, delay: 0), address ?? "nil")
      await tracing.trace("step") { _ in }
      let sampler = FrameSampler(tracing: tracing)
      sampler.end(sampler.begin())
      sampler.drain()
      tracing.flush()
      var request = URLRequest(url: Self.cockpit)
      tracing.propagate(tracing.span("x"), in: &request)
      XCTAssertNil(request.value(forHTTPHeaderField: "traceparent"))
      try? await Task.sleep(nanoseconds: 20_000_000)
      XCTAssertTrue(transport.requests.isEmpty)
    }
    let local = Tracing()
    XCTAssertTrue(
      local.start(
        TracingConfig(endpoint: URL(string: "http://127.0.0.1:4318/v1/traces"), cockpit: nil, service: "probe"),
        transport: FakeTransport()))
  }

  func testNestedStepsShareATraceInOTLPShape() async throws {
    let transport = FakeTransport()
    let tracing = on(transport)
    await tracing.trace("outer") { outer in
      outer.set(.itemCount, .int(3))
      await tracing.trace("inner", kind: .client) { $0.set(.httpStatus, .int(200)) }
    }
    await fulfillment(of: [transport.arrived], timeout: 2)
    let request = try XCTUnwrap(transport.requests.first)
    XCTAssertEqual(request.url, Self.collector)
    XCTAssertEqual(request.httpMethod, "POST")
    XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
    XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
    let spans = try spans(transport)
    let outer = try XCTUnwrap(spans.first { $0["name"] as? String == "outer" })
    let inner = try XCTUnwrap(spans.first { $0["name"] as? String == "inner" })
    // Ids and times as the OTLP JSON encoding has them: lowercase hex, 64-bit numbers as strings, enums as numbers.
    XCTAssertNotNil((outer["traceId"] as? String)?.range(of: "^[0-9a-f]{32}$", options: .regularExpression))
    XCTAssertNotNil((outer["spanId"] as? String)?.range(of: "^[0-9a-f]{16}$", options: .regularExpression))
    XCTAssertEqual(inner["traceId"] as? String, outer["traceId"] as? String)
    XCTAssertEqual(inner["parentSpanId"] as? String, outer["spanId"] as? String)
    XCTAssertNil(outer["parentSpanId"])
    XCTAssertEqual(inner["kind"] as? Int, 3)
    let start = try XCTUnwrap(UInt64(outer["startTimeUnixNano"] as? String ?? ""))
    let end = try XCTUnwrap(UInt64(outer["endTimeUnixNano"] as? String ?? ""))
    XCTAssertLessThanOrEqual(start, end)
    XCTAssertEqual(Double(start) / 1e9, Date().timeIntervalSince1970, accuracy: 30)
    let attribute = try XCTUnwrap((outer["attributes"] as? [[String: Any]])?.first)
    XCTAssertEqual(attribute["key"] as? String, "app.items")
    XCTAssertEqual((attribute["value"] as? [String: Any])?["intValue"] as? String, "3")
    XCTAssertTrue(transport.bodies[0].contains(#""stringValue":"1.2 (34)""#))
  }

  func testOnlyTheCockpitGetsTraceparent() {
    let tracing = on(FakeTransport())
    let span = tracing.span("send", kind: .client)
    func header(_ address: String, preset: String? = nil) -> String? {
      var request = URLRequest(url: URL(string: address)!)
      request.setValue(preset, forHTTPHeaderField: "traceparent")
      tracing.propagate(span, in: &request)
      return request.value(forHTTPHeaderField: "traceparent")
    }
    XCTAssertEqual(header("https://cockpit.example/chat"), "00-\(span.traceID)-\(span.spanID)-01")
    XCTAssertNotNil(header("https://COCKPIT.example:443/chat"))
    for other in [
      "http://cockpit.example/chat", "https://cockpit.example:8443/", "https://cockpit.example.evil.test/",
      "https://api.deepgram.com/v1/listen", "https://sub.cockpit.example/",
    ] {
      XCTAssertNil(header(other, preset: "00-left-over"), other)
    }
  }

  func testAFailedStepSendsOnlyTheAppsCode() async throws {
    struct Leaky: Error, CustomStringConvertible { let description = "key sk-SECRET at https://host/private?q=words" }
    let transport = FakeTransport()
    let tracing = on(transport)
    do {
      try await tracing.trace("call") { _ in throw Leaky() }
      XCTFail("threw")
    } catch {}
    await fulfillment(of: [transport.arrived], timeout: 2)
    let body = transport.bodies.joined()
    XCTAssertTrue(body.contains(#""stringValue":"thrown""#))
    XCTAssertTrue(body.contains(#""code":2"#))
    for secret in ["SECRET", "host", "private", "words", "Leaky"] { XCTAssertFalse(body.contains(secret), secret) }
  }

  func testOnlyListedNamesAndAVersionThatLooksLikeOneGoOut() throws {
    for text in ["my private note", "1.2\nhello", "1.2 (34) extra", "file.pdf"] {
      XCTAssertNil(TracingConfig(endpoint: nil, cockpit: nil, service: "x", version: text).safeVersion, text)
    }
    XCTAssertNil(OTLP.attributes([(.byteCount, .double(.nan))]).first)
    let allowed = Set(TraceKey.allCases.map(\.rawValue))
    XCTAssertTrue(allowed.allSatisfy { $0.range(of: "^[a-z0-9_.]+$", options: .regularExpression) != nil })
    for word in ["text", "message", "transcript", "audio", "token", "key", "auth", "url", "query", "file", "name"] {
      XCTAssertFalse(allowed.contains { $0.components(separatedBy: [".", "_"]).contains(word) }, word)
    }
  }

  func testAFailureDropsAndPauses() async throws {
    let transport = FakeTransport()
    transport.answer = false
    let tracing = on(transport)
    await tracing.trace("one") { _ in }
    await fulfillment(of: [transport.arrived], timeout: 2)
    for _ in 0..<5 { await tracing.trace("later") { _ in } }
    try await Task.sleep(nanoseconds: 60_000_000)
    XCTAssertEqual(transport.requests.count, 1)
    XCTAssertEqual(try XCTUnwrap(tracing.active).counts.waiting, 0)
    XCTAssertEqual(try XCTUnwrap(tracing.active).counts.dropped, 6)
  }

  func testTheQueueIsBoundedAndDropsAreCounted() throws {
    let tracing = on(FakeTransport(), delay: 600)
    for _ in 0..<600 { tracing.span("s").end() }
    let counts = try XCTUnwrap(tracing.active).counts
    XCTAssertEqual(counts.waiting, 512)
    XCTAssertEqual(counts.dropped, 88)
  }

  func testEndingTwiceCountsOnceAndASlowCollectorGetsOneBatchAtATime() throws {
    let transport = FakeTransport()
    transport.hold = true
    let tracing = on(transport, delay: 600)
    let span = tracing.span("s")
    span.end()
    span.end(failure: "late")
    let exporter = try XCTUnwrap(tracing.active)
    XCTAssertEqual(exporter.counts.waiting, 1)
    exporter.flush()
    exporter.queue.sync {}
    tracing.span("t").end()
    exporter.flush()
    exporter.queue.sync {}
    XCTAssertEqual(transport.requests.count, 1)
  }
}
