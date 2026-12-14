import Foundation
import Testing

@testable import BugKit

// bug-buu: BugKit.start's platform-neutral half, with a fake delivery, a fake crash installer and a test notification.
@Suite(.serialized)
struct BugKitStartTests {
  private actor FakeDelivery: BugKitStartableDelivery {
    var prepared: [URL] = []
    var starts = 0
    func prepare(documents: URL) async throws { prepared.append(documents) }
    func enqueue(_ report: BugReport, documents: URL) async throws {}
    func start() async { starts += 1 }
    var pruneAges: [Double] = []
    func pruneDelivered(olderThanDays days: Double) async -> Int { pruneAges.append(days); return 0 }
    func counts() -> (prepared: Int, starts: Int) { (prepared.count, starts) }
  }

  private final class Crashes: @unchecked Sendable { var folders: [URL] = [] }

  private func temporaryStore() throws -> BugStore {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bugkit-start-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return BugStore(documents: dir)
  }

  private func events(_ log: SessionLog) throws -> [[String: Any]] {
    log.flush()
    return try String(contentsOf: log.url, encoding: .utf8).split(separator: "\n")
      .compactMap { try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
  }

  private func until(_ predicate: () async -> Bool) async throws {
    for _ in 0..<400 {
      if await predicate() { return }
      try await Task.sleep(for: .milliseconds(5))
    }
    Issue.record("never reached")
  }

  @Test func oneCallOpensTheLogInstallsCrashesPrunesAndStartsDeliveryAgainOnForeground() async throws {
    BugKitLaunch.resetForTests()
    defer { BugKitLaunch.resetForTests() }
    let store = try temporaryStore()
    defer { try? FileManager.default.removeItem(at: store.documents) }
    let logs = store.documents.appendingPathComponent("logs")
    try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
    let old = logs.appendingPathComponent("app-old.jsonl")
    try Data("{}\n".utf8).write(to: old)
    try FileManager.default.setAttributes(
      [.modificationDate: Date(timeIntervalSinceNow: -40 * 86_400)], ofItemAtPath: old.path)
    let delivery = FakeDelivery()
    let crashes = Crashes()
    let center = NotificationCenter()
    let foreground = Notification.Name("test.foreground")
    let launch = BugKitLaunch.launch(
      prefix: "app", log: nil, logFields: ["build": "1"], store: store,
      installCrashes: { folder, _ in crashes.folders.append(folder) }, makeDelivery: { _, _ in delivery },
      foreground: foreground, center: center)
    #expect(launch.log.url.deletingLastPathComponent().path == logs.path)
    #expect(launch.log.url.lastPathComponent.hasPrefix("app-"))
    #expect(crashes.folders.map(\.path) == [store.documents.appendingPathComponent("crashes").path])
    #expect(!FileManager.default.fileExists(atPath: old.path), "a 40-day-old log nobody reported is pruned")
    try await until { await delivery.counts() == (1, 1) }
    try await until { await delivery.pruneAges == [30] }  // bug-4w0: confirmed reports go after 30 days
    #expect(await delivery.prepared == [store.documents])
    center.post(name: foreground, object: nil)
    try await until { await delivery.starts == 2 }
    let start = try #require(try events(launch.log).first { $0["type"] as? String == "bugkit_start" })
    #expect(start["delivery"] as? Bool == true && start["logs_pruned"] as? Int == 1)
  }

  @Test func aSecondCallReturnsTheFirstLaunchWithOneLogAndOneCrashHandler() throws {
    BugKitLaunch.resetForTests()
    defer { BugKitLaunch.resetForTests() }
    let store = try temporaryStore()
    defer { try? FileManager.default.removeItem(at: store.documents) }
    let crashes = Crashes()
    let first = BugKitLaunch.launch(
      prefix: "app", log: nil, logFields: [:], store: store,
      installCrashes: { folder, _ in crashes.folders.append(folder) },
      makeDelivery: nil, foreground: Notification.Name("test.foreground"), center: NotificationCenter())
    let second = BugKitLaunch.launch(
      prefix: "app", log: nil, logFields: [:], store: store,
      installCrashes: { folder, _ in crashes.folders.append(folder) },
      makeDelivery: nil, foreground: Notification.Name("test.foreground"), center: NotificationCenter())
    #expect(first === second && crashes.folders.count == 1)
    let logs = try FileManager.default.contentsOfDirectory(atPath: store.documents.appendingPathComponent("logs").path)
    #expect(logs.count == 1)
    #expect(try events(first.log).filter { $0["type"] as? String == "bugkit_start" }.last?["again"] as? Bool == true)
  }

  @Test func withoutAContainerNothingIsDeliveredAndTheAppsOwnLogIsUsed() throws {
    BugKitLaunch.resetForTests()
    defer { BugKitLaunch.resetForTests() }
    let store = try temporaryStore()
    defer { try? FileManager.default.removeItem(at: store.documents) }
    let own = SessionLog(prefix: "mine", documents: store.documents)
    let launch = BugKitLaunch.launch(
      prefix: "app", log: own, logFields: [:], store: store, installCrashes: { _, _ in }, makeDelivery: nil,
      foreground: Notification.Name("test.foreground"), center: NotificationCenter())
    #expect(launch.log === own && launch.delivery == nil)
    let start = try #require(try events(own).first { $0["type"] as? String == "bugkit_start" })
    #expect(start["delivery"] as? Bool == false && start["opened_log"] as? Bool == false)
  }

  @Test func aLogFromAnotherFolderIsRefusedAndOneIsOpenedInTheStore() throws {
    BugKitLaunch.resetForTests()
    defer { BugKitLaunch.resetForTests() }
    let store = try temporaryStore()
    let elsewhere = try temporaryStore()
    defer {
      try? FileManager.default.removeItem(at: store.documents)
      try? FileManager.default.removeItem(at: elsewhere.documents)
    }
    let foreign = SessionLog(prefix: "mine", documents: elsewhere.documents)
    let launch = BugKitLaunch.launch(
      prefix: "app", log: foreign, logFields: [:], store: store, installCrashes: { _, _ in }, makeDelivery: nil,
      foreground: Notification.Name("test.foreground"), center: NotificationCenter())
    #expect(launch.log !== foreign)
    #expect(
      launch.log.url.deletingLastPathComponent().resolvingSymlinksInPath().path
        == store.documents.appendingPathComponent("logs").resolvingSymlinksInPath().path)
    #expect(
      try events(foreign).contains { $0["type"] as? String == "error" && $0["where"] as? String == "bugkit_start_log" })
    let start = try #require(try events(launch.log).first { $0["type"] as? String == "bugkit_start" })
    #expect(start["opened_log"] as? Bool == true)
  }
}
