import XCTest

@testable import BugKitTracing

final class FakeTransport: TraceTransport, @unchecked Sendable {
  private let lock = NSLock()
  private var sent: [URLRequest] = []
  private var held: [@Sendable (Int?) -> Void] = []
  var hold = false
  let arrived = XCTestExpectation(description: "a batch")
  func send(_ request: URLRequest, done: @escaping @Sendable (Int?) -> Void) {
    lock.lock()
    sent.append(request)
    if hold { held.append(done) }
    lock.unlock()
    arrived.fulfill()
    if !hold { done(0) }
  }
  /// Answers the oldest held batch; nil is a failure.
  func answer(_ rejected: Int?) {
    lock.lock()
    let done = held.removeFirst()
    lock.unlock()
    done(rejected)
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
      let sampler = FrameSampler(exporter: tracing.active, every: 5)
      sampler.end(sampler.begin())
      sampler.drain()
      tracing.flush()
      var request = URLRequest(url: Self.cockpit)
      tracing.propagate(tracing.span("x"), in: &request)
      XCTAssertNil(request.value(forHTTPHeaderField: "traceparent"))
      try? await Task.sleep(nanoseconds: 20_000_000)
      XCTAssertTrue(transport.requests.isEmpty)
    }
    for address in [
      "http://127.0.0.1:4318/v1/traces", "http://localhost:4318/v1/traces", "http://[::1]:4318/v1/traces",
    ] {
      let started = Tracing().start(
        TracingConfig(endpoint: URL(string: address), cockpit: nil, service: "probe"), transport: FakeTransport())
      #if canImport(FoundationNetworking)
        XCTAssertFalse(started, address)
      #else
        XCTAssertTrue(started, address)
      #endif
    }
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

  func testOnlyAnHTTPCockpitGetsTraceparent() {
    let tracing = Tracing()
    let cockpit = URL(string: "custom://cockpit.example")!
    tracing.start(
      TracingConfig(endpoint: Self.collector, cockpit: cockpit, service: "probe"), transport: FakeTransport())
    var request = URLRequest(url: cockpit)
    tracing.propagate(tracing.span("send"), in: &request)
    XCTAssertNil(request.value(forHTTPHeaderField: "traceparent"))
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

  func testACancelledStepIsCalledCancelled() async throws {
    let cases: [(any Error, String)] = [
      (CancellationError(), "cancelled"), (URLError(.cancelled), "cancelled"), (URLError(.timedOut), "thrown"),
    ]
    for (error, expected) in cases {
      let transport = FakeTransport()
      let tracing = on(transport)
      do {
        try await tracing.trace("call") { _ in throw error }
        XCTFail("threw")
      } catch {}
      await fulfillment(of: [transport.arrived], timeout: 2)
      XCTAssertTrue(transport.bodies[0].contains(#""stringValue":"\#(expected)""#), "\(error)")
    }
  }

  func testOnlyListedNamesAndAVersionThatLooksLikeOneGoOut() throws {
    for text in ["my private note", "1.2\nhello", "1.2\n", "1.2 (34)\r\n", "1.2 (34) extra", "file.pdf"] {
      XCTAssertNil(TracingConfig(endpoint: nil, cockpit: nil, service: "x", version: text).safeVersion, text)
    }
    XCTAssertNil(OTLP.attributes([(.byteCount, .double(.nan))]).first)
  }

  /// Story 073's names, written out by hand. A key added without this test's knowledge does not compile here.
  func wireName(_ key: TraceKey) -> String {
    switch key {
    case .component: "app.component"
    case .operation: "app.operation"
    case .outcome: "app.outcome"
    case .provider: "app.provider"
    case .model: "app.model"
    case .httpMethod: "http.request.method"
    case .httpRoute: "http.route"
    case .httpStatus: "http.response.status_code"
    case .errorType: "error.type"
    case .byteCount: "app.bytes"
    case .itemCount: "app.items"
    case .attempt: "app.attempt"
    case .cached: "app.cached"
    case .spansDropped: "app.spans_dropped"
    case .framesCount: "frames.count"
    case .framesDropped: "frames.dropped"
    case .framesP50: "frames.p50_ms"
    case .framesP90: "frames.p90_ms"
    case .framesP99: "frames.p99_ms"
    case .framesCapped: "frames.capped"
    case .framesMissed: "frames.missed"
    case .frameMs: "frame.ms"
    case .frameStage: "frame.stage"
    case .frameWhy: "frame.why"
    }
  }

  func testOnlyTheNamesOfStory073GoOut() throws {
    let transport = FakeTransport()
    transport.hold = true
    let tracing = on(transport, delay: 600)
    let exporter = try XCTUnwrap(tracing.active)
    for _ in 0..<513 { tracing.span("s").end() }
    for _ in 0..<4 {
      exporter.flush()
      exporter.queue.sync {}
      transport.answer(128)
      exporter.queue.sync {}
    }
    let mine: [TraceKey] = [
      .component, .operation, .outcome, .provider, .model, .httpMethod, .httpRoute, .httpStatus, .byteCount,
      .itemCount, .attempt, .cached,
    ]
    let span = tracing.span("all")
    for key in mine { span.set(key, .int(1)) }
    span.end(failure: "code")
    let sampler = FrameSampler(exporter: exporter, every: nil)
    sampler.record(start: TraceClock.elapsed, nanos: 20_000_000, stage: "draw")
    sampler.drain()
    exporter.flush()
    exporter.queue.sync {}
    func names(_ value: Any) -> Set<String> {
      if let list = value as? [Any] { return list.reduce(into: []) { $0.formUnion(names($1)) } }
      guard let object = value as? [String: Any] else { return [] }
      return object.values.reduce(into: Set([object["key"] as? String].compactMap { $0 })) { $0.formUnion(names($1)) }
    }
    let body = try XCTUnwrap(transport.requests.last?.httpBody)
    XCTAssertEqual(
      names(try JSONSerialization.jsonObject(with: body)),
      [
        "service.name", "service.version", "app.component", "app.operation", "app.outcome", "app.provider",
        "app.model", "http.request.method", "http.route", "http.response.status_code", "error.type", "app.bytes",
        "app.items", "app.attempt", "app.cached", "app.spans_dropped", "frames.count", "frames.dropped",
        "frames.p50_ms", "frames.p90_ms", "frames.p99_ms", "frames.capped", "frames.missed", "frame.ms",
        "frame.stage", "frame.why",
      ])
    for key in mine { XCTAssertEqual(key.rawValue, wireName(key)) }
  }

  func testAFailureDropsAndPauses() async throws {
    let transport = FakeTransport()
    transport.hold = true
    let tracing = on(transport)
    await tracing.trace("one") { _ in }
    await fulfillment(of: [transport.arrived], timeout: 2)
    transport.answer(nil)
    for _ in 0..<5 { await tracing.trace("later") { _ in } }
    try await Task.sleep(nanoseconds: 60_000_000)
    XCTAssertEqual(transport.requests.count, 1)
    XCTAssertEqual(try XCTUnwrap(tracing.active).counts.waiting, 0)
    XCTAssertEqual(try XCTUnwrap(tracing.active).counts.dropped, 6)
  }

  func testOldSpansGoBackToBackOneBatchAtATime() async throws {
    let transport = FakeTransport()
    transport.hold = true
    let tracing = on(transport, delay: 0.3)
    let exporter = try XCTUnwrap(tracing.active)
    for _ in 0..<512 { tracing.span("s").end() }
    await fulfillment(of: [transport.arrived], timeout: 2)
    try await Task.sleep(nanoseconds: 400_000_000)
    XCTAssertEqual(transport.requests.count, 1)
    for sent in 2...4 {
      transport.answer(0)
      exporter.queue.sync {}
      XCTAssertEqual(transport.requests.count, sent)
    }
    XCTAssertEqual(exporter.counts.waiting, 0)
  }

  func testAFlushDuringASendDrainsWhatWaitedThen() throws {
    let transport = FakeTransport()
    transport.hold = true
    let tracing = on(transport, delay: 600)
    let exporter = try XCTUnwrap(tracing.active)
    tracing.span("first").end()
    exporter.flush()
    exporter.queue.sync {}
    for _ in 0..<200 { tracing.span("s").end() }
    exporter.flush()
    exporter.queue.sync {}
    XCTAssertEqual(transport.requests.count, 1)
    for sent in 2...3 {
      transport.answer(0)
      exporter.queue.sync {}
      XCTAssertEqual(transport.requests.count, sent)
    }
    tracing.span("after").end()
    transport.answer(0)
    exporter.queue.sync {}
    XCTAssertEqual(transport.requests.count, 3)
    XCTAssertEqual(exporter.counts.waiting, 1)
  }

  func testRefusedSpansCountAsDropped() throws {
    let transport = FakeTransport()
    transport.hold = true
    let tracing = on(transport, delay: 600)
    let exporter = try XCTUnwrap(tracing.active)
    for _ in 0..<3 { tracing.span("s").end() }
    exporter.flush()
    exporter.queue.sync {}
    transport.answer(2)
    XCTAssertEqual(exporter.counts.dropped, 2)
    tracing.span("t").end()
    XCTAssertEqual(exporter.counts.waiting, 1)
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
