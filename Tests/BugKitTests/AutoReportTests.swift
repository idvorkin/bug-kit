import Foundation
import Testing

@testable import BugKit

private final class Log: @unchecked Sendable {
  private let lock = NSLock()
  private var items: [(String, [String: JSONValue])] = []
  var logger: BugLogger {
    { [self] e, f in
      lock.lock(); items.append((e, f)); lock.unlock()
    }
  }
  var all: [(String, [String: JSONValue])] { lock.lock(); defer { lock.unlock() }; return items }
  func fields(_ name: String) -> [[String: JSONValue]] { all.filter { $0.0 == name }.map(\.1) }
}

private final class Clock: @unchecked Sendable {
  private let lock = NSLock()
  private var value = Date(timeIntervalSince1970: 1_791_000_000)
  var now: Date { lock.lock(); defer { lock.unlock() }; return value }
  func advance(_ s: TimeInterval) { lock.lock(); value += s; lock.unlock() }
}

private struct Setup {
  let docs: URL
  let log = Log()
  let clock = Clock()
  var copySessionLog = false
  var writer: BugReportWriter {
    BugReportWriter(
      store: BugStore(documents: docs),
      info: BugAppInfo(
        app: "Demo", bundle: "com.example.demo", build: "1.0 (1)", commit: "abc1234", device: "Mac16,12"),
      logger: log.logger, copySessionLog: copySessionLog)
  }
  func reporter(_ options: BugAutoReportOptions = BugAutoReportOptions()) -> BugAutoReporter {
    let clock = clock
    return BugAutoReporter(writer: writer, options: options, now: { clock.now })
  }
  init() throws {
    docs = FileManager.default.temporaryDirectory.appendingPathComponent("bugkit-auto-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
  }
  func file(_ name: String, _ text: String) throws -> URL {
    let url = docs.appendingPathComponent("src-\(name)")
    try text.write(to: url, atomically: true, encoding: .utf8)
    return url
  }
}

@Suite struct AutoReportTests {
  @Test func anAutoReportIsANormalReportMarkedAuto() async throws {
    let s = try Setup()
    let big = try s.file("call.jsonl", "{\"type\":\"call_start\"}\n{\"type\":\"error\"}\n")
    let report = try #require(
      await s.reporter().report(
        reason: "call_failed", screen: "call", context: ["calls": 3], files: [big], log: ("logs/a.jsonl", 1200)))
    #expect(report.source == "auto")
    #expect(report.reason == "call_failed")
    #expect(report.note == "Automatic report: call_failed")
    #expect(report.screenshot == nil)
    #expect(report.files == ["\(report.folder)/src-call.jsonl"])
    #expect(report.sessionTMs == 1200)
    let copied = s.docs.appendingPathComponent(report.files[0])
    #expect(try String(contentsOf: copied, encoding: .utf8).hasSuffix("{\"type\":\"error\"}\n"))

    let lines = try BugStore(documents: s.docs).readAll()
    #expect(lines.reports == [report])
    let line = try String(decoding: report.jsonLine(), as: UTF8.self)
    #expect(line.contains("\"reason\":\"call_failed\"") && line.contains("\"source\":\"auto\""))

    let event = try #require(s.log.fields("bug_report_auto").first)
    #expect(event["reason"] == "call_failed")
    #expect(event["source"] == "auto")
    #expect(s.log.fields("bug_report").isEmpty)
  }

  /// The owner's choice of 2026-12-31: an automatic report carries a picture of the screen.
  @Test func anAutoReportKeepsThePictureAndTakesItOnlyWhenItIsSaved() async throws {
    let s = try Setup()
    let auto = s.reporter()
    let taken = Log()
    let picture: BugScreenCapture = {
      taken.logger("picture", [:])
      return BugScreenPicture(png: Data("made-up screen".utf8))
    }
    let report = try #require(await auto.report(reason: "call_failed", context: ["calls": 3], picture: picture))
    #expect(report.screenshot == "\(report.folder)/screen.png")
    #expect(
      try Data(contentsOf: s.docs.appendingPathComponent("\(report.folder)/screen.png"))
        == Data("made-up screen".utf8))
    #expect(report.context == ["calls": 3])
    #expect(await auto.report(reason: "call_failed", picture: picture) == nil)
    #expect(taken.fields("picture").count == 1)
  }

  @Test func anAutoReportWithoutAPictureSaysWhy() async throws {
    let s = try Setup()
    let report = try #require(
      await s.reporter().report(
        reason: "call_failed", context: ["calls": 3],
        picture: { BugScreenPicture(png: nil, missing: "no screenshot: the app was not in front") }))
    #expect(report.screenshot == nil)
    #expect(report.context == ["calls": 3, "screenshot": "no screenshot: the app was not in front"])
  }

  @Test func aPersonsReportHasNoSourceOrReasonKeys() throws {
    let report = BugReport(
      app: "A", bundle: "b", build: "1", commit: "c", device: "d", screen: "s", note: "n", folder: "f")
    let line = try String(decoding: report.jsonLine(), as: UTF8.self)
    #expect(!line.contains("source") && !line.contains("reason"))
  }

  @Test func oneReportPerReasonPerWindow() async throws {
    let s = try Setup()
    let auto = s.reporter(BugAutoReportOptions(window: 600))
    #expect(await auto.report(reason: "call_failed") != nil)
    s.clock.advance(60)
    #expect(await auto.report(reason: "call_failed") == nil)
    #expect(await auto.report(reason: "sync_stalled") != nil)  // another reason has its own window
    s.clock.advance(600)
    #expect(await auto.report(reason: "call_failed") != nil)

    let skipped = s.log.fields("bug_report_auto_skipped")
    #expect(skipped.count == 1)
    #expect(skipped.first?["reason"] == "call_failed")
    #expect(skipped.first?["window_s"] == 600)
    #expect(try BugStore(documents: s.docs).readAll().reports.count == 3)
  }

  @Test func theWindowHoldsAcrossARelaunch() async throws {
    let s = try Setup()
    #expect(await s.reporter().report(reason: "call_failed") != nil)
    s.clock.advance(30)
    #expect(await s.reporter().report(reason: "call_failed") == nil)  // a new reporter, as after a relaunch
  }

  @Test func overTheCapALogKeepsItsTailFromALineStart() async throws {
    let s = try Setup()
    let lines = (1...100).map { "{\"n\":\($0)}" }.joined(separator: "\n") + "\n"  // 10 bytes or so a line
    let small = try s.file("a.txt", "12345")
    let big = try s.file("call.jsonl", lines)
    let after = try s.file("z.txt", "never")
    let report = try #require(
      await s.reporter(BugAutoReportOptions(maxBytes: 105)).report(reason: "r", files: [small, big, after]))

    #expect(report.files.map { ($0 as NSString).lastPathComponent } == ["src-a.txt", "src-call.jsonl"])
    let kept = try String(contentsOf: s.docs.appendingPathComponent(report.files[1]), encoding: .utf8)
    #expect(kept.utf8.count <= 100)
    #expect(kept.hasSuffix("{\"n\":100}\n"))
    for line in kept.split(separator: "\n") { #expect(line.hasPrefix("{\"n\":") && line.hasSuffix("}")) }

    let cuts = s.log.fields("bug_report_auto_cut")
    #expect(cuts.count == 2)
    #expect(cuts[0]["file"] == "src-call.jsonl")
    #expect(cuts[0]["kept_bytes"] == .int(kept.utf8.count))
    #expect(cuts[0]["dropped_bytes"] == .int(lines.utf8.count - kept.utf8.count))
    #expect(cuts[1]["file"] == "src-z.txt")
    #expect(cuts[1]["kept_bytes"] == 0)
  }

  @Test func filesWithTheSameNameAreAllKept() async throws {
    let s = try Setup()
    let a = s.docs.appendingPathComponent("a"), b = s.docs.appendingPathComponent("b")
    for dir in [a, b] { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
    try "first\n".write(to: a.appendingPathComponent("call.jsonl"), atomically: true, encoding: .utf8)
    try "second\n".write(to: b.appendingPathComponent("call.jsonl"), atomically: true, encoding: .utf8)
    let report = try #require(
      await s.reporter().report(
        reason: "r", files: [a.appendingPathComponent("call.jsonl"), b.appendingPathComponent("call.jsonl")]))

    #expect(report.files.map { ($0 as NSString).lastPathComponent } == ["call.jsonl", "call-2.jsonl"])
    let texts = try report.files.map { try String(contentsOf: s.docs.appendingPathComponent($0), encoding: .utf8) }
    #expect(texts == ["first\n", "second\n"])
    #expect(s.log.fields("error").isEmpty)
  }

  @Test func aFileThatFailsLeavesTheOthersInTheReport() async throws {
    let s = try Setup()
    let first = try s.file("a.txt", "one")
    let broken = s.docs.appendingPathComponent("src-dir.jsonl")
    try FileManager.default.createDirectory(at: broken, withIntermediateDirectories: true)
    let last = try s.file("z.txt", "two")
    let report = try #require(await s.reporter().report(reason: "r", files: [first, broken, last]))

    #expect(report.files.map { ($0 as NSString).lastPathComponent } == ["src-a.txt", "src-z.txt"])
    #expect(try BugStore(documents: s.docs).readAll().reports.first?.files == report.files)
    let errors = s.log.fields("error")
    #expect(errors.count == 1)
    #expect(errors.first?["where"] == "bug_auto_file")
    #expect(errors.first?["file"] == "src-dir.jsonl")
  }

  @Test func theCopiedSessionLogIsInsideTheCapAndCopiedOnce() async throws {
    var s = try Setup()
    s.copySessionLog = true
    try FileManager.default.createDirectory(
      at: s.docs.appendingPathComponent("logs"), withIntermediateDirectories: true)
    let lines = (1...100).map { "{\"n\":\($0)}" }.joined(separator: "\n") + "\n"
    let session = s.docs.appendingPathComponent("logs/app.jsonl")
    try lines.write(to: session, atomically: true, encoding: .utf8)
    let small = try s.file("a.txt", "12345")
    let auto = s.reporter(BugAutoReportOptions(window: 0, maxBytes: 105))

    let report = try #require(await auto.report(reason: "r", files: [small], log: ("logs/app.jsonl", 10)))
    #expect(report.files.map { ($0 as NSString).lastPathComponent } == ["src-a.txt", "session.jsonl"])
    let kept = try String(contentsOf: s.docs.appendingPathComponent(report.files[1]), encoding: .utf8)
    #expect(kept.utf8.count <= 100)
    #expect(kept.hasSuffix("{\"n\":100}\n"))
    #expect(s.log.fields("bug_report_auto_cut").map { $0["file"] } == ["session.jsonl"])

    s.clock.advance(1)
    let again = try #require(await auto.report(reason: "r", files: [session], log: ("logs/app.jsonl", 20)))
    #expect(again.files.map { ($0 as NSString).lastPathComponent } == ["app.jsonl"])
  }

  @Test func aPersonsReportStillCopiesTheWholeSessionLog() async throws {
    var s = try Setup()
    s.copySessionLog = true
    try FileManager.default.createDirectory(
      at: s.docs.appendingPathComponent("logs"), withIntermediateDirectories: true)
    let lines = (1...100).map { "{\"n\":\($0)}" }.joined(separator: "\n") + "\n"
    try lines.write(to: s.docs.appendingPathComponent("logs/app.jsonl"), atomically: true, encoding: .utf8)

    let report = await s.writer.save(
      note: "n", screen: "s", context: [:], screenshotPNG: nil, log: ("logs/app.jsonl", 10), extraFiles: nil)
    #expect(report.files == ["\(report.folder)/session.jsonl"])
    #expect(try String(contentsOf: s.docs.appendingPathComponent(report.files[0]), encoding: .utf8) == lines)
  }
}
