import Foundation
import Testing

@testable import BugKit

// bug-b1lc: a report over the iCloud limits goes without its biggest files and says which; the device keeps them all.
private actor Uploads: CloudReportTransport {
  private(set) var payloads: [UUID: CloudReportPayload] = [:]
  private(set) var asked = 0
  func accountID() -> String { asked += 1; return "owner" }
  func upload(_ report: BugReport, payload: URL) throws { payloads[report.id] = try CloudReportPayload.read(payload) }
}

private final class TrimEvents: @unchecked Sendable {
  private let lock = NSLock()
  private var seen: [(String, [String: JSONValue])] = []
  var all: [(String, [String: JSONValue])] { lock.withLock { seen } }
  var logger: BugLogger { { event, fields in self.lock.withLock { self.seen.append((event, fields)) } } }
}

private struct TrimFixture {
  let documents = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  let events = TrimEvents()
  let uploads = Uploads()
  var store: BugStore { BugStore(documents: documents) }
  var root: URL { documents.appendingPathComponent("delivery") }
  var outbox: CloudReportOutbox {
    CloudReportOutbox(store: store, root: root, transport: uploads, logger: events.logger)
  }
  func clean() { try? FileManager.default.removeItem(at: documents) }

  /// A sparse file of `size` bytes, so a big one costs no disk.
  func file(_ path: String, _ size: Int) throws {
    let url = documents.appendingPathComponent(path)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data().write(to: url)
    let handle = try FileHandle(forWritingTo: url)
    try handle.truncate(atOffset: UInt64(size))
    try handle.close()
  }

  /// Saves a report with files of these sizes, sends it, and returns what arrived.
  func send(
    _ files: [String: Int], log: String? = nil, folder: String = "bugs/sample", reportedAt: Date = Date()
  ) async throws -> (
    BugReport, CloudReportPayload?
  ) {
    let queue = outbox
    _ = try await queue.flush()  // opted in before the report
    for (path, size) in files { try file(path, size) }
    let shot = files.keys.first { $0.hasSuffix("screen.png") }
    let report = BugReport(
      reportedAt: reportedAt, app: "fixture", bundle: "local.fixture", build: "1", commit: "fixture",
      device: "synthetic", screen: "home", note: "a made-up note", log: log, screenshot: shot, folder: folder,
      files: files.keys.filter { $0 != shot && $0 != log }.sorted(), context: ["mode": "demo"])
    try store.append(report)
    _ = try await queue.flush()
    return (report, await uploads.payloads[report.id])
  }
}

private let mb = 1_000_000

@Test func aReportOverTheLimitGoesWithoutItsBiggestFileAndNamesIt() async throws {
  let f = TrimFixture(); defer { f.clean() }
  let (report, sent) = try await f.send([
    "bugs/sample/screen.png": 2 * mb, "bugs/sample/clip.mov": 30 * mb, "bugs/sample/small.mov": 5 * mb,
    "bugs/sample/interactions.jsonl": 1000,
  ])
  let payload = try #require(sent)
  #expect(
    Set(payload.files.keys) == [
      "bugs/sample/screen.png", "bugs/sample/small.mov", "bugs/sample/interactions.jsonl",
    ])
  #expect(payload.report.files == ["bugs/sample/interactions.jsonl", "bugs/sample/small.mov"])
  #expect(payload.report.note == report.note && payload.report.context["mode"] == "demo")
  #expect(payload.report.context["not_uploaded"] == .object(["bugs/sample/clip.mov": ["bytes": .int(30 * mb)]]))
  // The device still has the whole report, unchanged.
  #expect(try f.store.readAll().reports == [report])
  #expect(FileManager.default.fileExists(atPath: f.documents.appendingPathComponent("bugs/sample/clip.mov").path))
  #expect(f.events.all.filter { $0.0 == "bug_delivery_trimmed" }.count == 1)
  #expect(!f.events.all.contains { $0.0 == "bug_delivery_skipped" })
}

@Test func onlyAsManyFilesAreLeftOutAsTheLimitNeeds() async throws {
  let f = TrimFixture(); defer { f.clean() }
  let (_, sent) = try await f.send([
    "bugs/sample/screen.png": 3 * mb, "bugs/sample/a.mov": 12 * mb, "bugs/sample/b.mov": 11 * mb,
    "bugs/sample/c.mov": 5 * mb,
  ])
  #expect(
    Set(try #require(sent).files.keys) == ["bugs/sample/screen.png", "bugs/sample/b.mov", "bugs/sample/c.mov"])
}

@Test func aReportUnderTheLimitIsSentWhole() async throws {
  let f = TrimFixture(); defer { f.clean() }
  let (report, sent) = try await f.send(["bugs/sample/screen.png": mb, "bugs/sample/a.mov": 18 * mb])
  #expect(try #require(sent).report == report)
  #expect(!f.events.all.contains { $0.0 == "bug_delivery_trimmed" })
}

@Test func aScreenshotLeftOutIsNamedToo() async throws {
  let f = TrimFixture(); defer { f.clean() }
  let (_, sent) = try await f.send(["bugs/sample/screen.png": 21 * mb, "bugs/sample/a.txt": 10])
  let payload = try #require(sent)
  #expect(payload.report.screenshot == nil && payload.report.files == ["bugs/sample/a.txt"])
  #expect(payload.report.context["not_uploaded"] == .object(["bugs/sample/screen.png": ["bytes": .int(21 * mb)]]))
}

@Test func tooManyFilesLeaveOutOnlyTheExtraOnes() async throws {
  let f = TrimFixture(); defer { f.clean() }
  var files = Dictionary(uniqueKeysWithValues: (0..<101).map { ("bugs/sample/part-\($0).bin", 10) })
  files["bugs/sample/report.json"] = 5000
  files["bugs/sample/part-7.bin"] = 200
  files["bugs/sample/part-8.bin"] = 100
  let payload = try #require(try await f.send(files).1)
  #expect(payload.files.count == 100 && payload.files["bugs/sample/report.json"] != nil)
  #expect(
    payload.report.context["not_uploaded"]
      == .object(["bugs/sample/part-7.bin": ["bytes": 200], "bugs/sample/part-8.bin": ["bytes": 100]]))
}

@Test func theSessionLogOutlastsEverySmallerFile() async throws {
  let f = TrimFixture(); defer { f.clean() }
  let (_, sent) = try await f.send(
    ["logs/run.jsonl": 18 * mb, "bugs/sample/screen.png": 3 * mb, "bugs/sample/a.txt": 10], log: "logs/run.jsonl")
  let payload = try #require(sent)
  #expect(Set(payload.files.keys) == ["logs/run.jsonl", "bugs/sample/a.txt"])
  #expect(payload.files["logs/run.jsonl"]?.count == 18 * mb)
}

@Test func aSessionLogOverTheLimitByItselfKeepsItsEndAndTheOtherSmallFiles() async throws {
  let f = TrimFixture(); defer { f.clean() }
  let line = Data((String(repeating: "x", count: 98) + "\n").utf8)  // 99 bytes, so a cut falls inside a line
  var log = Data(capacity: 26 * mb)
  while log.count < 25 * mb { log.append(line) }
  log.append(Data("the last line\n".utf8))
  try FileManager.default.createDirectory(
    at: f.documents.appendingPathComponent("logs"), withIntermediateDirectories: true)
  let queue = f.outbox
  _ = try await queue.flush()
  try log.write(to: f.documents.appendingPathComponent("logs/run.jsonl"))
  for (path, size) in ["screen.png": 2 * mb, "clip.mov": 15 * mb, "session.jsonl": 25 * mb] {
    try f.file("bugs/sample/\(path)", size)
  }
  let report = BugReport(
    app: "fixture", bundle: "local.fixture", build: "1", commit: "fixture", device: "synthetic", screen: "home",
    note: "a made-up note", log: "logs/run.jsonl", screenshot: "bugs/sample/screen.png", folder: "bugs/sample",
    files: ["bugs/sample/clip.mov", "bugs/sample/session.jsonl"])
  try f.store.append(report)
  _ = try await queue.flush()
  let payload = try #require(await f.uploads.payloads[report.id])
  #expect(Set(payload.files.keys) == ["logs/run.jsonl", "bugs/sample/screen.png"])
  let end = try #require(payload.files["logs/run.jsonl"])
  #expect(log.suffix(end.count) == end && end.starts(with: line))
  #expect(end.count > 17 * mb && payload.files.values.reduce(0) { $0 + $1.count } <= 20 * mb)
  #expect(
    payload.report.context["not_uploaded"]
      == .object([
        "bugs/sample/clip.mov": ["bytes": .int(15 * mb)], "bugs/sample/session.jsonl": ["bytes": .int(25 * mb)],
        "logs/run.jsonl": ["bytes": .int(log.count), "kept_end_bytes": .int(end.count)],
      ]))
  #expect(try Data(contentsOf: f.documents.appendingPathComponent("logs/run.jsonl")) == log)
}

@Test func aSessionLogOverTheLimitWithTheStateFilesKeepsTheScreenshot() async throws {
  let f = TrimFixture(); defer { f.clean() }
  let (_, sent) = try await f.send(
    ["logs/run.jsonl": 19_800_000, "bugs/sample/accessibility.json": 500_000, "bugs/sample/screen.png": mb],
    log: "logs/run.jsonl")
  let payload = try #require(sent)
  #expect(
    Set(payload.files.keys) == ["logs/run.jsonl", "bugs/sample/accessibility.json", "bugs/sample/screen.png"])
  #expect(
    payload.report.context["not_uploaded"]
      == .object(["logs/run.jsonl": ["bytes": 19_800_000, "kept_end_bytes": 18_500_000]]))
}

@Test func bigStateFilesLeaveTheSessionLogLessThanHalf() async throws {
  let f = TrimFixture(); defer { f.clean() }
  let (_, sent) = try await f.send(
    ["logs/run.jsonl": 19 * mb, "bugs/sample/state.json": 15 * mb], log: "logs/run.jsonl")
  let payload = try #require(sent)
  #expect(payload.files["bugs/sample/state.json"]?.count == 15 * mb)
  #expect(payload.files["logs/run.jsonl"]?.count == 5 * mb)
}

@Test func theStateAndReportFilesAreNeverLeftOut() async throws {
  let f = TrimFixture(); defer { f.clean() }
  let (_, sent) = try await f.send([
    "bugs/sample/report.json": 9 * mb, "bugs/sample/accessibility.json": 8 * mb, "bugs/sample/a.mov": 4 * mb,
  ])
  #expect(
    Set(try #require(sent).files.keys) == ["bugs/sample/report.json", "bugs/sample/accessibility.json"])
}

@Test func aReportSentIncompleteIsNeverPrunedFromTheDevice() async throws {
  let f = TrimFixture(); defer { f.clean() }
  let old = Date(timeIntervalSinceNow: -40 * 86_400)
  let (whole, _) = try await f.send(["bugs/whole/a.txt": 10], folder: "bugs/whole", reportedAt: old)
  let (cut, sent) = try await f.send(["bugs/sample/clip.mov": 21 * mb], reportedAt: old)
  #expect(sent != nil)
  #expect(await f.outbox.pruneDelivered(olderThan: 30 * 86_400) == 1)
  #expect(try f.store.readAll().reports.map(\.id) == [cut.id] && whole.id != cut.id)
  #expect(FileManager.default.fileExists(atPath: f.documents.appendingPathComponent("bugs/sample/clip.mov").path))
}

// bug-3b23: what was given up on as too large before uploads were trimmed gets one more try.
private func givenUp(
  _ f: TrimFixture, _ files: [String: Int], names: [String]? = nil, marker: [String: String]
) async throws -> (report: BugReport, marker: URL) {
  _ = try await f.outbox.flush()  // opted in before the report
  for (path, size) in files { try f.file(path, size) }
  let report = BugReport(
    app: "fixture", bundle: "local.fixture", build: "1", commit: "fixture", device: "synthetic", screen: "home",
    note: "a made-up note", folder: "bugs/sample", files: names ?? files.keys.sorted())
  try f.store.append(report)
  let skipped = f.root.appendingPathComponent("skipped")
  try FileManager.default.createDirectory(at: skipped, withIntermediateDirectories: true)
  let url = skipped.appendingPathComponent(report.id.uuidString + ".json")
  try JSONEncoder().encode(marker.merging(["at": "2026-01-01T00:00:00Z"]) { a, _ in a }).write(to: url)
  return (report, url)
}

@Test func aReportGivenUpOnBeforeUploadsWereTrimmedIsSent() async throws {
  let f = TrimFixture(); defer { f.clean() }
  let (report, marker) = try await givenUp(
    f, ["bugs/sample/clip.mov": 21 * mb, "bugs/sample/a.txt": 10], marker: ["reason": "too_large"])
  #expect(try await f.outbox.flush() == 1)
  #expect(await f.uploads.payloads[report.id]?.report.files == ["bugs/sample/a.txt"])
  #expect(!FileManager.default.fileExists(atPath: marker.path))
  #expect(try await f.outbox.flush() == 0)
}

@Test(arguments: ["bugs/sample/state.json", "bugs/sample/gone.mov"])
func aSecondTryThatFailsIsTheLast(path: String) async throws {
  let f = TrimFixture(); defer { f.clean() }
  // Too large even trimmed, or a file is gone by now, which alone is no reason to give up.
  let files = path.hasSuffix("state.json") ? [path: 21 * mb] : [:]
  let (report, _) = try await givenUp(f, files, names: [path], marker: ["reason": "too_large"])
  #expect(try await f.outbox.flush() == 0)
  #expect(await f.uploads.asked == 1)
  for _ in 0..<2 { #expect(try await f.outbox.flush() == 0) }  // the next launches
  #expect(await f.uploads.asked == 1)
  #expect(await f.uploads.payloads[report.id] == nil)
}

@Test(arguments: ["rejected", "invalid_path"])
func aReportGivenUpOnForAnotherReasonStaysSo(reason: String) async throws {
  let f = TrimFixture(); defer { f.clean() }
  _ = try await givenUp(f, ["bugs/sample/a.txt": 10], marker: ["reason": reason])
  #expect(try await f.outbox.flush() == 0)
  #expect(await f.uploads.asked == 0)
}

@Test(arguments: ["é", "é\n", "日本語 🙂 words\n"])
func aCutLogStartsWithAWholeCharacter(unit: String) async throws {
  let f = TrimFixture(); defer { f.clean() }
  _ = try await f.outbox.flush()
  let log = Data(("x" + String(repeating: unit, count: 21 * mb / unit.utf8.count)).utf8)
  try FileManager.default.createDirectory(
    at: f.documents.appendingPathComponent("logs"), withIntermediateDirectories: true)
  try log.write(to: f.documents.appendingPathComponent("logs/run.jsonl"))
  try f.file("bugs/sample/accessibility.json", 1)  // an odd room for the log, so its cut falls inside a character
  let report = BugReport(
    app: "fixture", bundle: "local.fixture", build: "1", commit: "fixture", device: "synthetic", screen: "home",
    note: "a made-up note", log: "logs/run.jsonl", folder: "bugs/sample", files: ["bugs/sample/accessibility.json"])
  try f.store.append(report)
  #expect(try await f.outbox.flush() == 1)
  let end = try #require(await f.uploads.payloads[report.id]?.files["logs/run.jsonl"])
  #expect(end.count > 19 * mb && log.suffix(end.count) == end)
  #expect(String(data: end, encoding: .utf8)?.hasPrefix(String(unit.prefix(1))) == true)
}
