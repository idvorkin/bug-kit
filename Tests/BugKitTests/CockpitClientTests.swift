// Stories 060–065 (S6): the shared Cockpit sender. The Cockpit is a scripted fake: each test says what it answers,
// and checks what was sent, in what order, with which headers, and that nothing logged holds the key or a body.

import XCTest

@testable import BugKit

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// A scripted Cockpit: answers in turn (a status with an optional Retry-After, or "replay" for
/// `Idempotent-Replay: true`; `nil` for no answer) and records requests.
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
      if answer.1 == "replay" {
        headers["Idempotent-Replay"] = "true"
      } else if let retry = answer.1 {
        headers["Retry-After"] = retry
      }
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

private actor Gate {
  private var isOpen = false
  private var waiters: [CheckedContinuation<Void, Never>] = []
  func wait() async {
    if isOpen { return }
    await withCheckedContinuation { waiters.append($0) }
  }
  func open() {
    isOpen = true
    waiters.forEach { $0.resume() }
    waiters = []
  }
}

private final class FlakyStore: CockpitOutboxStore, @unchecked Sendable {
  var failLoads = false
  var failSaves = false
  private(set) var kept: [CockpitSend]
  init(_ kept: [CockpitSend]) { self.kept = kept }
  func load() throws -> [CockpitSend] {
    if failLoads { throw CocoaError(.fileReadNoPermission) }
    return kept
  }
  func save(_ sends: [CockpitSend]) throws {
    if failSaves { throw CocoaError(.fileWriteOutOfSpace) }
    kept = sends
  }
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
    let waiting = try await sender.waiting
    XCTAssertEqual(waiting, 0)
    // A was tried twice (offline, then delivered), B once: never more.
    let keys = cockpit.sent().map { $0.value(forHTTPHeaderField: "Idempotency-Key") }
    XCTAssertEqual(keys, [a.id, a.id, b.id])
  }

  // 060: the answer was lost; the repeat carries the same key and the Cockpit replays the first answer.
  func testALostAnswerIsRepeatedWithTheSameKeyAndAReplayIsDelivered() async throws {
    let lines = Lines()
    let cockpit = FakeCockpit([nil, (201, "replay")])
    let sender = client(cockpit, key: Key(nil), lines: lines)
    let a = try await sender.enqueue(path: "events", json: body("A"))
    _ = await sender.flush()
    let report = await sender.flush()
    XCTAssertEqual(report.delivered, [a.id])
    XCTAssertEqual(report.waiting, 0)
    XCTAssertEqual(cockpit.sent().map { $0.value(forHTTPHeaderField: "Idempotency-Key") }, [a.id, a.id])
    XCTAssertTrue(lines.all.contains { $0.contains("201 replay") && $0.contains("id=\(a.id)") }, "\(lines.all)")
  }

  // 060: 409 is the same key still running on the Cockpit: the send stays queued and the client backs off.
  func testA409KeepsTheSendAndBacksOff() async throws {
    let clock = Clock()
    let cockpit = FakeCockpit([(409, nil), (200, "replay")])
    let sender = client(cockpit, key: Key(nil), clock: clock)
    let a = try await sender.enqueue(path: "workout", json: body("A"))

    let held = await sender.flush()
    XCTAssertEqual(held.delivered, [])
    XCTAssertEqual(held.waiting, 1)
    XCTAssertEqual(held.stopped, .busy(until: clock.now.addingTimeInterval(30)))
    let early = await sender.flush()
    XCTAssertEqual(early.waiting, 1)
    XCTAssertEqual(cockpit.sent().count, 1)

    clock.now = clock.now.addingTimeInterval(31)
    let done = await sender.flush()
    XCTAssertEqual(done.delivered, [a.id])
    XCTAssertEqual(cockpit.sent().map { $0.value(forHTTPHeaderField: "Idempotency-Key") }, [a.id, a.id])
  }

  // 060: a key never covers two bodies. A replaced body, or a different send under a waiting key, gets a new key.
  func testAChangedBodyGetsANewKey() async throws {
    let cockpit = FakeCockpit([])
    let sender = client(cockpit, key: Key(nil))
    let a = try await sender.enqueue(path: "workout", json: body("A"))
    let b = try await sender.enqueue(path: "workout", json: body("B"))

    let edited = try await sender.replace(a.id, json: body("A edited"))
    XCTAssertNotNil(edited)
    XCTAssertNotEqual(edited?.id, a.id)

    // Re-queuing the identical send keeps one; a different body under b's key is given its own key.
    let sameB = try await sender.enqueue(b)
    XCTAssertEqual(sameB.id, b.id)
    let clash = try await sender.enqueue(CockpitSend(id: b.id, path: "workout", body: body("C")))
    XCTAssertNotEqual(clash.id, b.id)

    let report = await sender.flush()
    XCTAssertEqual(report.delivered, [edited!.id, b.id, clash.id])
    let sent = cockpit.sent()
    XCTAssertEqual(sent.map { $0.httpBody }, [body("A edited"), body("B"), body("C")])
    XCTAssertEqual(Set(sent.compactMap { $0.value(forHTTPHeaderField: "Idempotency-Key") }).count, 3)
    XCTAssertFalse(sent.contains { $0.value(forHTTPHeaderField: "Idempotency-Key") == a.id })
    XCTAssertTrue(sent.allSatisfy { UUID(uuidString: $0.value(forHTTPHeaderField: "Idempotency-Key") ?? "") != nil })

    let gone = try await sender.replace(a.id, json: body("late"))
    XCTAssertNil(gone)
  }

  // 060: an edit that keeps the body (an autosave) keeps the key, so a lost answer is still replayed.
  func testReplacingWithTheSameBodyKeepsTheKey() async throws {
    let cockpit = FakeCockpit([nil, (200, "replay")])
    let sender = client(cockpit, key: Key(nil))
    let a = try await sender.enqueue(path: "workout", json: body("A"))
    _ = await sender.flush()
    let same = try await sender.replace(a.id, json: body("A"))
    XCTAssertEqual(same, a)
    _ = await sender.flush()
    XCTAssertEqual(cockpit.sent().map { $0.value(forHTTPHeaderField: "Idempotency-Key") }, [a.id, a.id])
  }

  // 060: a send on the wire is not swapped: the Cockpit takes the old body, and the edit is told so.
  func testReplacingASendOnTheWireDoesNotSendBothBodies() async throws {
    let cockpit = FakeCockpit([])
    let started = Gate()
    let gate = Gate()
    let transport = cockpit.transport
    let sender = CockpitClient(
      base: base, key: { nil }, store: MemoryCockpitOutboxStore(),
      transport: { request in
        await started.open()
        await gate.wait()
        return try await transport(request)
      })
    let a = try await sender.enqueue(path: "workout", json: body("A"))
    async let flushed = sender.flush()
    await started.wait()
    async let edited = sender.replace(a.id, json: body("A edited"))
    try await Task.sleep(nanoseconds: 100_000_000)
    await gate.open()
    let report = await flushed
    let replaced = try await edited
    XCTAssertEqual(report.delivered, [a.id])
    XCTAssertNil(replaced)
    XCTAssertEqual(cockpit.sent().map(\.httpBody), [body("A")])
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
    let waiting = try await second.waiting
    XCTAssertEqual(waiting, 1)
    let report = await second.flush()
    XCTAssertEqual(report.delivered, [a.id])
    XCTAssertEqual(try FileCockpitOutboxStore(url: url).load(), [])
  }

  // 060: launch and foregrounding flush at once; the Cockpit is still answering the first.
  func testOverlappingFlushesSendEachItemOnce() async throws {
    let cockpit = FakeCockpit([])
    let gate = Gate()
    let transport = cockpit.transport
    let sender = CockpitClient(
      base: base, key: { nil }, store: MemoryCockpitOutboxStore(),
      transport: { request in
        await gate.wait()
        return try await transport(request)
      })
    let a = try await sender.enqueue(path: "workout", json: body("A"))
    async let first = sender.flush()
    async let second = sender.flush()
    try await Task.sleep(nanoseconds: 100_000_000)
    await gate.open()
    let reports = await [first, second]
    XCTAssertEqual(reports.map(\.delivered), [[a.id], [a.id]])
    XCTAssertEqual(cockpit.sent().count, 1)

    let b = try await sender.enqueue(path: "workout", json: body("B"))
    let later = await sender.flush()
    XCTAssertEqual(later.delivered, [b.id])
  }

  // 060: the outbox can't be read yet (as before the first unlock).
  func testAnOutboxThatCannotBeReadIsNotWrittenOver() async throws {
    let a = CockpitSend(id: "a", path: "workout", body: body("A"))
    let store = FlakyStore([a])
    store.failLoads = true
    let cockpit = FakeCockpit([])
    let sender = client(cockpit, key: Key(nil), store: store)
    do {
      _ = try await sender.enqueue(path: "workout", json: body("B"))
      XCTFail("enqueued over an unread outbox")
    } catch {}
    let stopped = await sender.flush()
    XCTAssertEqual(stopped.stopped, .outboxUnavailable)
    XCTAssertEqual(store.kept, [a])
    XCTAssertEqual(cockpit.sent().count, 0)

    store.failLoads = false
    let c = try await sender.enqueue(path: "workout", json: body("C"))
    let report = await sender.flush()
    XCTAssertEqual(report.delivered, ["a", c.id])
  }

  // 060
  func testACorruptOutboxFileIsMovedAsideAndReported() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("cockpit-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let url = folder.appendingPathComponent("outbox.json")
    let corrupt = Data("[{\"id\":1}]".utf8)
    try corrupt.write(to: url)

    let sender = client(FakeCockpit([]), key: Key(nil), store: FileCockpitOutboxStore(url: url))
    let reported = await sender.flush()
    XCTAssertEqual(reported.stopped, .outboxUnavailable)
    let kept = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
    XCTAssertEqual(try kept.map { try Data(contentsOf: $0) }, [corrupt])

    let a = try await sender.enqueue(path: "workout", json: body("A"))
    let report = await sender.flush()
    XCTAssertEqual(report.delivered, [a.id])
  }

  // 060: a file that is there but unreadable is an error, not an empty outbox.
  func testAnUnreadableOutboxFileThrows() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("cockpit-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    XCTAssertThrowsError(try FileCockpitOutboxStore(url: folder).load())
    XCTAssertEqual(try FileCockpitOutboxStore(url: folder.appendingPathComponent("none.json")).load(), [])
  }

  // 060: the app makes the send again after a failed enqueue; only that one goes.
  func testASendThatCouldNotBeKeptIsNotQueued() async throws {
    let store = FlakyStore([])
    store.failSaves = true
    let cockpit = FakeCockpit([])
    let sender = client(cockpit, key: Key(nil), store: store)
    do {
      _ = try await sender.enqueue(path: "workout", json: body("A"))
      XCTFail("enqueue hid a failed save")
    } catch {}
    store.failSaves = false
    let again = try await sender.enqueue(path: "workout", json: body("A"))
    let report = await sender.flush()
    XCTAssertEqual(report.delivered, [again.id])
    XCTAssertEqual(cockpit.sent().count, 1)
  }

  // 060: a delivery that can't be taken off the saved outbox stops the flush, and the next flush saves first.
  func testADeliveryThatCannotBeSavedIsReportedAndNotRepeated() async throws {
    let store = FlakyStore([])
    let cockpit = FakeCockpit([])
    let transport = cockpit.transport
    let sender = CockpitClient(
      base: base, key: { nil }, store: store,
      transport: { request in
        store.failSaves = true
        return try await transport(request)
      })
    let a = try await sender.enqueue(path: "workout", json: body("A"))
    let b = try await sender.enqueue(path: "workout", json: body("B"))
    let first = await sender.flush()
    XCTAssertEqual(first.delivered, [a.id])
    XCTAssertEqual(first.stopped, .outboxUnavailable)
    XCTAssertEqual(first.waiting, 1)
    let held = await sender.flush()
    XCTAssertEqual(held.stopped, .outboxUnavailable)
    XCTAssertEqual(cockpit.sent().count, 1)

    store.failSaves = false
    let second = await sender.flush()
    XCTAssertEqual(second.delivered, [b.id])
  }

  // 060: an update of the app keeps what waited. The JSON is what v0.4.29 writes.
  func testAnOutboxKeptByAnEarlierVersionStillGoes() async throws {
    let folder = try temporaryFolder()
    let url = folder.appendingPathComponent("outbox.json")
    let kept = #"""
      [{"path":"workout","id":"A-1","createdAt":820454400,"method":"POST",
      "body":"eyJub3RlIjoiQSJ9","contentType":"application\/json"}]
      """#
    try Data(kept.utf8).write(to: url)
    let cockpit = FakeCockpit([])
    let report = await client(cockpit, key: Key(nil), store: FileCockpitOutboxStore(url: url)).flush()
    XCTAssertEqual(report.delivered, ["A-1"])
    XCTAssertEqual(cockpit.sent().map(\.httpBody), [body("A")])
  }

  private func temporaryFolder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("cockpit-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
    return folder
  }

  // 065: the outbox names the file only, a quit keeps the send, and a file send keeps its key and its place.
  func testAFileGoesInOrderUnderOneKeyAndItsContentStaysOutOfTheOutbox() async throws {
    let folder = try temporaryFolder()
    let sound = Data("fLaC the last minute".utf8)
    let file = folder.appendingPathComponent("heard.flac")
    try sound.write(to: file)
    let outbox = folder.appendingPathComponent("outbox.json")
    let first = client(FakeCockpit([(503, nil)]), key: Key(nil), store: FileCockpitOutboxStore(url: outbox))
    let heard = try await first.enqueue(path: "mic/moments/sound", file: file, contentType: "audio/flac")
    let note = try await first.enqueue(path: "workout", json: body("A"))
    let busy = await first.flush()
    XCTAssertEqual(busy.waiting, 2)

    let kept = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: outbox)) as? [[String: Any]])
    XCTAssertTrue((kept[0]["file"] as? String)?.hasSuffix("/heard.flac") == true, "\(kept[0])")
    XCTAssertNil(kept[0]["body"])

    let cockpit = FakeCockpit([])
    let report = await client(cockpit, key: Key(nil), store: FileCockpitOutboxStore(url: outbox)).flush()
    XCTAssertEqual(report.delivered, [heard.id, note.id])
    let sent = cockpit.sent()
    XCTAssertEqual(sent.map(\.httpBody), [sound, body("A")])
    XCTAssertEqual(sent.map { $0.value(forHTTPHeaderField: "Idempotency-Key") }, [heard.id, note.id])
    XCTAssertEqual(sent[0].value(forHTTPHeaderField: "Content-Type"), "audio/flac")
    XCTAssertEqual(try Data(contentsOf: file), sound, "the file is the app's: the client leaves it")
  }

  // 065
  func testASendWhoseFileIsGoneIsDroppedAndReportedAndTheNextGoes() async throws {
    let file = try temporaryFolder().appendingPathComponent("heard.flac")
    try Data("fLaC".utf8).write(to: file)
    let cockpit = FakeCockpit([])
    let sender = client(cockpit, key: Key(nil))
    let heard = try await sender.enqueue(path: "mic/moments/sound", file: file, contentType: "audio/flac")
    let note = try await sender.enqueue(path: "workout", json: body("A"))
    try FileManager.default.removeItem(at: file)
    let report = await sender.flush()
    XCTAssertEqual(
      report.dropped, [CockpitDropped(id: heard.id, path: "mic/moments/sound", status: 0, fileMissing: true)])
    XCTAssertEqual(report.delivered, [note.id])
    XCTAssertEqual(report.waiting, 0)
    XCTAssertEqual(cockpit.sent().map(\.httpBody), [body("A")])
  }

  // 065: a file that can't be opened now, as on a locked phone, is not a missing file.
  func testASendWhoseFileCannotBeOpenedYetWaits() async throws {
    let file = try temporaryFolder().appendingPathComponent("heard.flac")
    try Data("fLaC".utf8).write(to: file)
    try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
    let sender = client(FakeCockpit([]), key: Key(nil))
    let heard = try await sender.enqueue(path: "mic/moments/sound", file: file, contentType: "audio/flac")
    let locked = await sender.flush()
    XCTAssertEqual(locked.stopped, .outboxUnavailable)
    XCTAssertEqual(locked.waiting, 1)

    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    let report = await sender.flush()
    XCTAssertEqual(report.delivered, [heard.id])
  }

  // 065: iOS gives an updated app a new container folder; the file moved with it.
  func testAFileInTheAppsFolderIsFoundAfterTheFolderMoved() {
    let old = "/var/mobile/Containers/Data/Application/11111111-AAAA"
    let new = "/var/mobile/Containers/Data/Application/22222222-BBBB"
    let kept = CockpitSend.storedPath(of: URL(fileURLWithPath: old + "/Library/moments/heard.flac"), home: old)
    XCTAssertEqual(CockpitSend.fileURL(stored: kept, home: new).path, new + "/Library/moments/heard.flac")

    let outside = CockpitSend.storedPath(of: URL(fileURLWithPath: "/Volumes/Sound/heard.flac"), home: old)
    XCTAssertEqual(CockpitSend.fileURL(stored: outside, home: new).path, "/Volumes/Sound/heard.flac")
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

  // 062: RFC 9110: 413 content too large, 415 unsupported media type; the same send can never be taken.
  func testATooLargeOrUnsupportedSendIsDroppedAndTheNextGoes() async throws {
    let sender = client(FakeCockpit([(413, nil), (415, nil), (200, nil)]), key: Key(nil))
    _ = try await sender.enqueue(path: "workout", json: body("A"))
    _ = try await sender.enqueue(path: "workout", json: body("B"))
    let c = try await sender.enqueue(path: "workout", json: body("C"))
    let report = await sender.flush()
    XCTAssertEqual(report.dropped.map(\.status), [413, 415])
    XCTAssertEqual(report.delivered, [c.id])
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
    let file = CockpitSend(
      path: "mic/moments/sound", contentType: "audio/flac", file: URL(fileURLWithPath: "/none/private words.flac"))
    let fileSender = client(cockpit, key: Key(nil), lines: lines)
    try await fileSender.enqueue(file)
    let reports = [await sender.flush(), await sender.flush(), await fileSender.flush()]
    let described = [a, file].map { "\($0) \(String(reflecting: $0)) \(Mirror(reflecting: $0).children.map { $0 })" }
    let everything =
      lines.all + reports.map { String(describing: $0) } + reports.compactMap { $0.stopped?.message } + described
    for text in everything {
      XCTAssertFalse(text.contains(secretKey), text)
      XCTAssertFalse(text.contains("private words"), text)
      XCTAssertFalse(text.contains("secret_reply"), text)
    }
    XCTAssertTrue(lines.all.contains { $0.contains("POST /workout") && $0.contains("id=\(a.id)") })
  }

  // 063
  func testNothingIsSentInTheClear() async throws {
    let cockpit = FakeCockpit([])
    let sender = CockpitClient(
      base: URL(string: "http://cockpit.example")!, key: { "k" }, store: MemoryCockpitOutboxStore(),
      transport: cockpit.transport)
    _ = try await sender.enqueue(path: "workout", json: body("A"))
    let report = await sender.flush()
    XCTAssertEqual(report.stopped, .notHTTPS)
    XCTAssertEqual(report.waiting, 1)
    XCTAssertEqual(cockpit.sent().count, 0)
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
    nonisolated(unsafe) static var streamed: [Data] = []
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
      Self.seen.append(request)
      if let stream = request.httpBodyStream {
        var content = Data()
        var buffer = [UInt8](repeating: 0, count: 65_536)
        stream.open()
        while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 {
          content.append(contentsOf: buffer[..<count])
        }
        stream.close()
        Self.streamed.append(content)
      }
      let response = HTTPURLResponse(url: request.url!, statusCode: 201, httpVersion: nil, headerFields: nil)!
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      client?.urlProtocol(self, didLoad: Data())
      client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
  }

  /// A login gate: 302 for the send, 200 for the page it points to.
  private final class RedirectProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
      let gated = request.url!.path == "/workout"
      let response = HTTPURLResponse(
        url: request.url!, statusCode: gated ? 302 : 200, httpVersion: "HTTP/1.1",
        headerFields: gated ? ["Location": "/login"] : [:])!
      if gated {
        let login = URLRequest(url: URL(string: "https://cockpit.example/login")!)
        client?.urlProtocol(self, wasRedirectedTo: login, redirectResponse: response)
      }
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      client?.urlProtocol(self, didLoad: Data())
      client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
  }

  final class CockpitClientURLSessionTests: XCTestCase {
    func testARedirectIsNotADelivery() async throws {
      let config = URLSessionConfiguration.ephemeral
      config.protocolClasses = [RedirectProtocol.self]
      let sender = CockpitClient(
        base: URL(string: "https://cockpit.example")!, key: { "k" }, store: MemoryCockpitOutboxStore(),
        transport: CockpitClient.urlSessionTransport(URLSession(configuration: config)))
      _ = try await sender.enqueue(path: "workout", json: Data("{}".utf8))
      let report = await sender.flush()
      guard case .notTaken(status: 302, _) = report.stopped else { return XCTFail("\(report)") }
      XCTAssertEqual(report.waiting, 1)
    }

    func testASendGoesThroughURLSession() async throws {
      let config = URLSessionConfiguration.ephemeral
      config.protocolClasses = [CockpitProtocol.self]
      let session = URLSession(configuration: config)
      CockpitProtocol.seen = []
      let sender = CockpitClient(
        base: URL(string: "https://cockpit.example")!, key: { "k" }, store: MemoryCockpitOutboxStore(),
        transport: CockpitClient.urlSessionTransport(session))
      _ = try await sender.enqueue(path: "workout", json: Data("{}".utf8))
      let report = await sender.flush()
      XCTAssertEqual(report.delivered.count, 1)
      XCTAssertEqual(CockpitProtocol.seen.first?.value(forHTTPHeaderField: "Authorization"), "Bearer k")
    }

    // 065: URLSession reads the file itself: the request holds no content.
    func testAFileIsUploadedFromDiskThroughURLSession() async throws {
      let config = URLSessionConfiguration.ephemeral
      config.protocolClasses = [CockpitProtocol.self]
      CockpitProtocol.seen = []
      CockpitProtocol.streamed = []
      let file = FileManager.default.temporaryDirectory.appendingPathComponent("cockpit-\(UUID().uuidString).flac")
      let sound = Data((0..<5_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
      try sound.write(to: file)
      defer { try? FileManager.default.removeItem(at: file) }
      let sender = CockpitClient(
        base: URL(string: "https://cockpit.example")!, key: { "k" }, store: MemoryCockpitOutboxStore(),
        fileTransport: CockpitClient.urlSessionFileTransport(URLSession(configuration: config)))
      let send = try await sender.enqueue(path: "mic/moments/sound", file: file, contentType: "audio/flac")
      let report = await sender.flush()
      XCTAssertEqual(report.delivered, [send.id])
      let request = try XCTUnwrap(CockpitProtocol.seen.first)
      XCTAssertNil(request.httpBody)
      XCTAssertEqual(request.httpMethod, "POST")
      XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "audio/flac")
      XCTAssertEqual(request.value(forHTTPHeaderField: "Idempotency-Key"), send.id)
      XCTAssertTrue(CockpitProtocol.streamed == [sound], "\(CockpitProtocol.streamed.map(\.count))")
    }
  }
#endif
