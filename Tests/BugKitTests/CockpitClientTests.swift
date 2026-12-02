// Stories 060–064 (S6): the shared Cockpit sender. The Cockpit is a scripted fake: each test says what it answers,
// and checks what was sent, in what order, with which headers, and that nothing logged holds the key or a body.

import XCTest

@testable import BugKit

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// A scripted Cockpit: answers in turn (a status, optional Retry-After, or `nil` for no answer) and records requests.
private final class FakeCockpit: @unchecked Sendable {
  private let lock = NSLock()
  private var answers: [(Int, String?)?]
  private(set) var requests: [URLRequest] = []

  init(_ answers: [(Int, String?)?]) { self.answers = answers }

  var transport: CockpitClient.Transport {
    { [self] request in
      let answer: (Int, String?)?? = {
        lock.lock()
        defer { lock.unlock() }
        requests.append(request)
        return answers.isEmpty ? .some((200, nil)) : answers.removeFirst()
      }()
      guard let answer = answer ?? nil else { throw URLError(.notConnectedToInternet) }
      var headers: [String: String] = [:]
      if let retry = answer.1 { headers["Retry-After"] = retry }
      let response = HTTPURLResponse(
        url: request.url!, statusCode: answer.0, httpVersion: "HTTP/1.1", headerFields: headers)!
      return (Data("{\"secret_reply\":true}".utf8), response)
    }
  }

  func sent() -> [URLRequest] {
    lock.lock()
    defer { lock.unlock() }
    return requests
  }
}

private final class Lines: @unchecked Sendable {
  private let lock = NSLock()
  private var lines: [String] = []
  func add(_ line: String) {
    lock.lock()
    lines.append(line)
    lock.unlock()
  }
  var all: [String] {
    lock.lock()
    defer { lock.unlock() }
    return lines
  }
}

private final class Clock: @unchecked Sendable {
  var now = Date(timeIntervalSince1970: 1_800_000_000)
}

private final class Key: @unchecked Sendable {
  var value: String?
  init(_ value: String?) { self.value = value }
}

final class CockpitClientTests: XCTestCase {
  private let base = URL(string: "https://cockpit.example.ts.net:8443")!
  private let secretKey = "sk-very-secret-key-123"

  private func body(_ text: String) -> Data { Data("{\"note\":\"\(text)\"}".utf8) }

  private func client(
    _ cockpit: FakeCockpit, key: Key, store: CockpitOutboxStore = MemoryCockpitOutboxStore(),
    clock: Clock = Clock(), lines: Lines = Lines()
  ) -> CockpitClient {
    CockpitClient(
      base: base, key: { key.value }, store: store, transport: cockpit.transport, now: { clock.now },
      log: { lines.add($0) }, defaultHold: 30)
  }

  // 060
  func testOfflineThenBackSendsInOrderOnce() async throws {
    let cockpit = FakeCockpit([nil, (200, nil), (200, nil)])
    let sender = client(cockpit, key: Key(secretKey))
    let a = try await sender.enqueue(path: "workout", json: body("A"))
    let b = try await sender.enqueue(path: "workout", json: body("B"))

    let first = await sender.flush()
    XCTAssertEqual(first.stopped, .offline)
    XCTAssertEqual(first.waiting, 2)

    let second = await sender.flush()
    XCTAssertNil(second.stopped)
    XCTAssertEqual(second.delivered, [a.id, b.id])
    let waiting = await sender.waiting
    XCTAssertEqual(waiting, 0)
    // A was tried twice (offline, then delivered), B once: never more.
    let keys = cockpit.sent().map { $0.value(forHTTPHeaderField: "Idempotency-Key") }
    XCTAssertEqual(keys, [a.id, a.id, b.id])
  }

  // 060: the answer was lost; the repeat carries the same idempotency key, and 409 counts as done.
  func testALostAnswerIsRepeatedWithTheSameKeyAndADuplicateIsDone() async throws {
    let cockpit = FakeCockpit([nil, (409, nil)])
    let sender = client(cockpit, key: Key(nil))
    let a = try await sender.enqueue(path: "events", json: body("A"))
    _ = await sender.flush()
    let report = await sender.flush()
    XCTAssertEqual(report.delivered, [a.id])
    XCTAssertEqual(Set(cockpit.sent().map { $0.value(forHTTPHeaderField: "Idempotency-Key") }), [a.id])
  }

  // 060: a quit keeps the outbox.
  func testAFileOutboxSurvivesANewClient() async throws {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("cockpit-outbox-\(UUID().uuidString)/outbox.json")
    defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
    let offline = FakeCockpit([nil])
    let first = client(offline, key: Key(nil), store: FileCockpitOutboxStore(url: url))
    let a = try await first.enqueue(path: "workout", json: body("A"))
    _ = await first.flush()

    let online = FakeCockpit([])
    let second = client(online, key: Key(nil), store: FileCockpitOutboxStore(url: url))
    let waiting = await second.waiting
    XCTAssertEqual(waiting, 1)
    let report = await second.flush()
    XCTAssertEqual(report.delivered, [a.id])
    XCTAssertEqual(FileCockpitOutboxStore(url: url).load(), [])
  }

  // 061
  func testARefusedKeyStopsTheSendsUntilANewKey() async throws {
    let cockpit = FakeCockpit([(401, nil), (200, nil), (200, nil)])
    let key = Key(secretKey)
    let sender = client(cockpit, key: key)
    _ = try await sender.enqueue(path: "events", json: body("A"))
    _ = try await sender.enqueue(path: "events", json: body("B"))

    let refused = await sender.flush()
    XCTAssertEqual(refused.stopped, .needsPairing(status: 401))
    XCTAssertEqual(refused.waiting, 2)

    // Same key: nothing is sent.
    let again = await sender.flush()
    XCTAssertEqual(again.stopped, .needsPairing(status: 401))
    XCTAssertEqual(cockpit.sent().count, 1)

    // A new key: the queue drains.
    key.value = "sk-new"
    let drained = await sender.flush()
    XCTAssertNil(drained.stopped)
    XCTAssertEqual(drained.delivered.count, 2)
    XCTAssertEqual(cockpit.sent().last?.value(forHTTPHeaderField: "Authorization"), "Bearer sk-new")
  }

  // 062
  func testABusyCockpitIsWaitedOnUntilRetryAfter() async throws {
    let clock = Clock()
    let cockpit = FakeCockpit([(503, "30"), (200, nil)])
    let sender = client(cockpit, key: Key(nil), clock: clock)
    _ = try await sender.enqueue(path: "workout", json: body("A"))

    let busy = await sender.flush()
    XCTAssertEqual(busy.stopped, .busy(until: clock.now.addingTimeInterval(30)))
    clock.now = clock.now.addingTimeInterval(10)
    let stillBusy = await sender.flush()
    XCTAssertEqual(stillBusy.waiting, 1)
    XCTAssertEqual(cockpit.sent().count, 1)

    clock.now = clock.now.addingTimeInterval(25)
    let done = await sender.flush()
    XCTAssertEqual(done.delivered.count, 1)
  }

  // 062
  func testASendTheCockpitCanNeverTakeIsDroppedAndTheNextGoes() async throws {
    let cockpit = FakeCockpit([(400, nil), (200, nil)])
    let sender = client(cockpit, key: Key(nil))
    let a = try await sender.enqueue(path: "workout", json: body("A"))
    let b = try await sender.enqueue(path: "workout", json: body("B"))
    let report = await sender.flush()
    XCTAssertEqual(report.dropped, [CockpitDropped(id: a.id, path: "workout", status: 400)])
    XCTAssertEqual(report.delivered, [b.id])
    XCTAssertEqual(report.waiting, 0)
  }

  // 062: 404 (the Cockpit doesn't take this yet) keeps the send and holds.
  func testANotYetTakenSendIsKeptAndHeld() async throws {
    let clock = Clock()
    let cockpit = FakeCockpit([(404, nil)])
    let sender = client(cockpit, key: Key(nil), clock: clock)
    _ = try await sender.enqueue(path: "workout", json: body("A"))
    let report = await sender.flush()
    XCTAssertEqual(report.stopped, .notTaken(status: 404, until: clock.now.addingTimeInterval(30)))
    XCTAssertEqual(report.waiting, 1)
  }

  // 063
  func testNothingLoggedOrDescribedHoldsTheKeyOrABody() async throws {
    let lines = Lines()
    let cockpit = FakeCockpit([nil, (401, nil)])
    let sender = client(cockpit, key: Key(secretKey), lines: lines)
    let a = try await sender.enqueue(path: "workout", json: body("my private words"))
    let reports = [await sender.flush(), await sender.flush()]
    let everything =
      lines.all + reports.map { String(describing: $0) } + reports.compactMap { $0.stopped?.message }
      + [String(describing: a), String(reflecting: a), String(describing: Mirror(reflecting: a).children.map { $0 })]
    for text in everything {
      XCTAssertFalse(text.contains(secretKey), text)
      XCTAssertFalse(text.contains("private words"), text)
      XCTAssertFalse(text.contains("secret_reply"), text)
    }
    XCTAssertTrue(lines.all.contains { $0.contains("POST /workout") && $0.contains("id=\(a.id)") })
  }

  // 064
  func testRequestsNameTheirCockpitAndTheirKey() {
    let send = CockpitSend(id: "id-1", path: "workout", body: body("A"))
    let keyed = CockpitClient.request(for: send, base: base, key: secretKey)
    XCTAssertEqual(keyed.url?.absoluteString, "https://cockpit.example.ts.net:8443/workout")
    XCTAssertEqual(keyed.httpMethod, "POST")
    XCTAssertEqual(keyed.value(forHTTPHeaderField: "Origin"), "https://cockpit.example.ts.net:8443")
    XCTAssertEqual(keyed.value(forHTTPHeaderField: "Authorization"), "Bearer \(secretKey)")
    XCTAssertEqual(keyed.value(forHTTPHeaderField: "Idempotency-Key"), "id-1")
    XCTAssertEqual(keyed.value(forHTTPHeaderField: "Content-Type"), "application/json")

    let bare = CockpitClient.request(for: send, base: base, key: nil)
    XCTAssertNil(bare.value(forHTTPHeaderField: "Authorization"))
    XCTAssertEqual(bare.value(forHTTPHeaderField: "Origin"), "https://cockpit.example.ts.net:8443")
  }

  func testRetryAfterReadsSecondsAndHTTPDates() {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    XCTAssertEqual(CockpitClient.retryDate("120", now: now), now.addingTimeInterval(120))
    // RFC 9110's example date.
    XCTAssertEqual(
      CockpitClient.retryDate("Sun, 06 Nov 1994 08:49:37 GMT", now: now),
      Date(timeIntervalSince1970: 784_111_777))
    XCTAssertNil(CockpitClient.retryDate("soon", now: now))
    XCTAssertNil(CockpitClient.retryDate(nil, now: now))
  }
}

#if !os(Linux)
  /// The real URLSession path, against a URLProtocol stand-in for the Cockpit.
  private final class CockpitProtocol: URLProtocol {
    nonisolated(unsafe) static var seen: [URLRequest] = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
      Self.seen.append(request)
      let response = HTTPURLResponse(url: request.url!, statusCode: 201, httpVersion: nil, headerFields: nil)!
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      client?.urlProtocol(self, didLoad: Data())
      client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
  }

  final class CockpitClientURLSessionTests: XCTestCase {
    func testASendGoesThroughURLSession() async throws {
      let config = URLSessionConfiguration.ephemeral
      config.protocolClasses = [CockpitProtocol.self]
      let session = URLSession(configuration: config)
      CockpitProtocol.seen = []
      let sender = CockpitClient(
        base: URL(string: "https://cockpit.example")!, key: { "k" }, store: MemoryCockpitOutboxStore(),
        transport: { try await session.data(for: $0) })
      _ = try await sender.enqueue(path: "workout", json: Data("{}".utf8))
      let report = await sender.flush()
      XCTAssertEqual(report.delivered.count, 1)
      XCTAssertEqual(CockpitProtocol.seen.first?.value(forHTTPHeaderField: "Authorization"), "Bearer k")
    }
  }
#endif
