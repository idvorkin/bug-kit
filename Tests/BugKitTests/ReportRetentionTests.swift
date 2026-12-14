import Foundation
import Testing

@testable import BugKit

// bug-4w0: reports confirmed in iCloud go after 30 days on the device; the Mac's reader lists only new uploads.

private final class RetentionEvents: @unchecked Sendable {
  private let lock = NSLock()
  private var items: [(String, [String: JSONValue])] = []
  var logger: BugLogger {
    { [self] e, f in
      lock.lock(); items.append((e, f)); lock.unlock()
    }
  }
  var all: [(String, [String: JSONValue])] { lock.lock(); defer { lock.unlock() }; return items }
}

private actor SendingTransport: CloudReportTransport {
  var failing: Set<UUID> = []
  func accountID() -> String { "owner" }
  func upload(_ report: BugReport, payload: URL) throws {
    if failing.contains(report.id) { throw CloudDeliveryError.accountUnavailable }
  }
  func fail(_ id: UUID) { failing.insert(id) }
  nonisolated func retryDelay(for error: any Error, attempt: Int) -> TimeInterval? { nil }
}

private func temporaryRoot() throws -> URL {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bugkit-retain-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  return dir
}

private func saved(_ store: BugStore, daysAgo: Double, now: Date) throws -> BugReport {
  let made = try store.makeFolder(for: now.addingTimeInterval(-daysAgo * 86_400 + Double.random(in: 0..<1)))
  try Data(repeating: 7, count: 1_000).write(to: made.url.appendingPathComponent("screen.png"))
  let report = BugReport(
    reportedAt: now.addingTimeInterval(-daysAgo * 86_400), app: "fixture", bundle: "local.fixture", build: "1",
    commit: "fixture", device: "synthetic", screen: "home", note: "\(daysAgo) days",
    screenshot: made.relative + "/screen.png",
    folder: made.relative)
  try store.append(report)
  return report
}

@Test func confirmedReportsOlderThanThirtyDaysGoAndEverythingElseStays() async throws {
  let root = try temporaryRoot()
  defer { try? FileManager.default.removeItem(at: root) }
  let store = BugStore(documents: root)
  let now = Date()
  let transport = SendingTransport()
  let events = RetentionEvents()
  let outbox = CloudReportOutbox(
    store: store, root: root.appendingPathComponent("delivery"), transport: transport, logger: events.logger)
  #expect(try await outbox.flush() == 0)  // opted in before the reports
  let oldSent = try saved(store, daysAgo: 31, now: now)
  let youngSent = try saved(store, daysAgo: 29, now: now)
  #expect(try await outbox.flush() == 2)
  let oldUnsent = try saved(store, daysAgo: 90, now: now)
  await transport.fail(oldUnsent.id)
  _ = try? await outbox.flush()
  // An older app's line the store cannot read stays as it is.
  let handle = try FileHandle(forWritingTo: store.index)
  try handle.seekToEnd(); try handle.write(contentsOf: Data(#"{"note":"older format"}"#.utf8 + [0x0A]));
  try handle.close()

  #expect(await outbox.pruneDelivered(olderThan: 30 * 86_400, now: now) == 1)
  let (left, skipped) = try store.readAll()
  #expect(Set(left.map(\.id)) == [youngSent.id, oldUnsent.id])
  #expect(skipped == 1)
  #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent(oldSent.folder).path))
  #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent(youngSent.folder).path))
  #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent(oldUnsent.folder).path))
  let line = try #require(events.all.last { $0.0 == "bug_reports_pruned" }?.1)
  #expect(line["count"] == .int(1))
  #expect((line["bytes"].flatMap { if case .int(let b) = $0 { b } else { nil } } ?? 0) >= 1_000)
  // Nothing left to prune: still one line saying so.
  #expect(await outbox.pruneDelivered(olderThan: 30 * 86_400, now: now) == 0)
  #expect(events.all.last { $0.0 == "bug_reports_pruned" }?.1["count"] == .int(0))
}

@Test func removingReportsKeepsALineAppendedMeanwhileAndLinesItCannotRead() throws {
  let root = try temporaryRoot()
  defer { try? FileManager.default.removeItem(at: root) }
  let store = BugStore(documents: root)
  let now = Date()
  let gone = try saved(store, daysAgo: 40, now: now)
  let kept = try saved(store, daysAgo: 1, now: now)
  DispatchQueue.concurrentPerform(iterations: 20) { i in
    if i == 0 { _ = try! store.removeReports([gone.id]) } else { _ = try! saved(store, daysAgo: 0, now: now) }
  }
  let ids = try store.readAll().reports.map(\.id)
  #expect(!ids.contains(gone.id) && ids.contains(kept.id) && ids.count == 20)
}

private actor DatedSource: CloudReportSource {
  var asked: [Date?] = []
  var datedFails = false
  var records: [CloudReportRecord] = []
  func accountID() -> String { "owner" }
  func reports() -> [CloudReportRecord] { asked.append(nil); return records }
  func reports(uploadedSince since: Date) throws -> [CloudReportRecord] {
    if datedFails { throw CloudDeliveryError.invalidPayload }
    asked.append(since); return records
  }
  func asset(for id: UUID) throws -> CloudReportAsset { throw CloudDeliveryError.invalidPayload }
  func failDated() { datedFails = true }
  func list(_ next: [CloudReportRecord]) { records = next }
  func questions() -> [Date?] { asked }
}

@Test func theReaderAsksOnlyForUploadsSinceTheLastGoodPollLessAnHour() async throws {
  let inbox = try temporaryRoot()
  defer { try? FileManager.default.removeItem(at: inbox) }
  let source = DatedSource()
  let events = RetentionEvents()
  let first = Date(timeIntervalSince1970: 1_800_000_000)
  var clock = first
  let reader = CloudReportInbox(source: source, logger: events.logger, now: { clock })
  _ = try await reader.download(to: inbox)
  #expect(await source.questions() == [nil])  // the first poll asks for everything
  clock = first.addingTimeInterval(300)
  _ = try await reader.download(to: inbox)
  #expect(await source.questions().last == first.addingTimeInterval(-3_600))
  // A poll that fails on one report does not move the point.
  await source.list([CloudReportRecord(name: "not-a-uuid", bundle: nil)])
  clock = first.addingTimeInterval(600)
  await #expect(throws: (any Error).self) { try await reader.download(to: inbox) }
  await source.list([])
  clock = first.addingTimeInterval(900)
  _ = try await reader.download(to: inbox)
  #expect(await source.questions().last == first.addingTimeInterval(300 - 3_600))
}

@Test func aContainerThatCannotAnswerByUploadTimeIsListedWhole() async throws {
  let inbox = try temporaryRoot()
  defer { try? FileManager.default.removeItem(at: inbox) }
  let source = DatedSource()
  let events = RetentionEvents()
  var clock = Date(timeIntervalSince1970: 1_800_000_000)
  let reader = CloudReportInbox(source: source, logger: events.logger, now: { clock })
  _ = try await reader.download(to: inbox)
  await source.failDated()
  clock = clock.addingTimeInterval(300)
  _ = try await reader.download(to: inbox)
  #expect(await source.questions() == [nil, nil])
  #expect(events.all.filter { $0.0 == "cloudkit_query_by_date_unavailable" }.count == 1)
}

@Test func aConfirmedReportWhoseFolderIsOutsideBugsLosesItsLineButNoDirectory() async throws {
  let root = try temporaryRoot()
  defer { try? FileManager.default.removeItem(at: root) }
  let documents = root.appendingPathComponent("documents")
  let store = BugStore(documents: documents)
  let now = Date()
  let delivery = documents.appendingPathComponent("delivery")
  let outbox = CloudReportOutbox(
    store: store, root: delivery, transport: SendingTransport(), logger: RetentionEvents().logger)
  let sent = delivery.appendingPathComponent("sent")
  try FileManager.default.createDirectory(at: sent, withIntermediateDirectories: true)
  var ids: [UUID] = []
  for folder in ["logs", "../outside", "bugs/../logs"] {
    try FileManager.default.createDirectory(
      at: documents.appendingPathComponent(folder), withIntermediateDirectories: true)
    let report = BugReport(
      reportedAt: now.addingTimeInterval(-31 * 86_400), app: "fixture", bundle: "local.fixture", build: "1",
      commit: "fixture", device: "synthetic", screen: "home", note: folder, screenshot: "", folder: folder)
    try store.append(report)
    try Data().write(to: sent.appendingPathComponent(report.id.uuidString + ".json"))
    ids.append(report.id)
  }

  #expect(await outbox.pruneDelivered(olderThan: 30 * 86_400, now: now) == 3)
  #expect(try store.readAll().reports.isEmpty)
  for id in ids {
    #expect(!FileManager.default.fileExists(atPath: sent.appendingPathComponent(id.uuidString + ".json").path))
  }
  #expect(FileManager.default.fileExists(atPath: documents.appendingPathComponent("logs").path))
  #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("outside").path))
}

@Test func aFailedIndexRewriteKeepsTheSentMarkerSoTheNextPruneFinishes() async throws {
  let root = try temporaryRoot()
  defer {
    try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path)
    try? FileManager.default.removeItem(at: root)
  }
  let store = BugStore(documents: root)
  let now = Date()
  let delivery = try temporaryRoot()
  defer { try? FileManager.default.removeItem(at: delivery) }
  let events = RetentionEvents()
  let outbox = CloudReportOutbox(store: store, root: delivery, transport: SendingTransport(), logger: events.logger)
  #expect(try await outbox.flush() == 0)
  let old = try saved(store, daysAgo: 31, now: now)
  #expect(try await outbox.flush() == 1)
  let marker = delivery.appendingPathComponent("sent/\(old.id.uuidString).json")
  #expect(FileManager.default.fileExists(atPath: marker.path))

  try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: root.path)
  #expect(await outbox.pruneDelivered(olderThan: 30 * 86_400, now: now) == 0)
  #expect(try store.readAll().reports.map(\.id) == [old.id])
  #expect(FileManager.default.fileExists(atPath: marker.path))
  #expect(try await outbox.flush() == 0)

  try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path)
  #expect(await outbox.pruneDelivered(olderThan: 30 * 86_400, now: now) == 1)
  #expect(try store.readAll().reports.isEmpty)
  #expect(!FileManager.default.fileExists(atPath: marker.path))
}
