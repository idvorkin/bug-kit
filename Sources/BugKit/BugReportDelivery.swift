import Foundation

/// An optional delivery queue. Called after the local report has been saved; enqueue must not await a network.
public protocol BugReportDelivery: Sendable {
  /// Establish durable activation before a writer can append a report. Never waits for a network.
  func prepare(documents: URL) async throws
  func enqueue(_ report: BugReport, documents: URL) async throws
}

extension BugReportDelivery {
  /// Existing delivery adapters without an opt-in boundary need no preparation.
  public func prepare(documents: URL) async throws {}
}

/// The immutable wire payload carried by a CloudKit asset. Paths remain relative to the storage root.
struct CloudReportPayload: Codable, Sendable {
  var version = 1
  let report: BugReport
  let files: [String: Data]
  static let maxFiles = 100
  static let maxFileBytes = 20_000_000
  static let maxEncodedBytes = 30_000_000

  static func fileURL(_ path: String, under root: URL) throws -> URL {
    let parts = path.split(separator: "/", omittingEmptySubsequences: false)
    guard !parts.isEmpty, !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }),
      !path.contains("\\"), !path.contains("\0")
    else { throw CloudDeliveryError.invalidPath }
    let base = root.resolvingSymlinksInPath().standardizedFileURL
    let url = base.appendingPathComponent(path).resolvingSymlinksInPath().standardizedFileURL
    guard url.path.hasPrefix(base.path + "/") else { throw CloudDeliveryError.invalidPath }
    return url
  }

  /// The uploaded report's `context` key for what the upload left out: path -> `bytes`, and `kept_end_bytes` for a
  /// session log cut to its end (bug-b1lc). In `context`, so a Mac reader from before this keeps it.
  static let leftOutKey = "not_uploaded"
  /// The files that say what state the app was in; with the note and `context` they always go.
  private static let stateFiles: Set<String> = [
    "report.json", "state.json", "interactions.jsonl", "accessibility.json",
  ]

  /// What goes of each file: all of it, or for a session log its last `limit` bytes.
  private struct Part { let size: Int, limit: Int }

  /// The report with its files. Over the limits it goes without its biggest files, as few as that takes, and names
  /// them (`leftOutKey`); the device keeps everything (bug-b1lc). The session log gives up its beginning last.
  static func capture(_ report: BugReport, documents: URL) throws -> Self {
    var sizes: [String: Int] = [:]
    for path in Set(report.files + [report.screenshot, report.log].compactMap { $0 }) {
      let values = try fileURL(path, under: documents).resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
      guard values.isRegularFile == true, let size = values.fileSize else { throw CloudDeliveryError.invalidPath }
      sizes[path] = size
    }
    let parts = try fitting(sizes, log: report.log ?? report.files.first { $0.hasSuffix("/session.jsonl") })
    var files: [String: Data] = [:]
    for (path, part) in parts {
      let handle = try FileHandle(forReadingFrom: fileURL(path, under: documents))
      defer { try? handle.close() }
      if part.limit < part.size { try handle.seek(toOffset: UInt64(part.size - part.limit)) }
      // Bound the read even if an app log grows while it is being copied.
      var data = try handle.read(upToCount: part.limit) ?? Data()
      if part.limit < part.size {  // from a line's start, or with no line break from a character's
        let newline = data.firstIndex(of: 0x0A).map { data.index(after: $0) }
        data = Data(newline.map { data[$0...] } ?? data.drop { $0 & 0xC0 == 0x80 })
      }
      files[path] = data
    }
    var leftOut: [String: JSONValue] = [:]
    for (path, size) in sizes {
      if let part = parts[path] {
        guard part.limit < size else { continue }
        leftOut[path] = ["bytes": .int(size), "kept_end_bytes": .int(files[path]?.count ?? 0)]
      } else {
        leftOut[path] = ["bytes": .int(size)]
      }
    }
    guard !leftOut.isEmpty else { return Self(report: report, files: files) }
    var sent = report
    sent.files = report.files.filter { parts[$0] != nil }
    sent.screenshot = report.screenshot.flatMap { parts[$0] == nil ? nil : $0 }
    sent.context[leftOutKey] = .object(leftOut)
    return Self(report: sent, files: files)
  }

  private static func fitting(_ sizes: [String: Int], log: String?) throws -> [String: Part] {
    var kept = sizes
    let others = sizes.filter { $0.key != log }
    let optional = others.filter { !stateFiles.contains(($0.key as NSString).lastPathComponent) }
    let state = others.values.reduce(0, +) - optional.values.reduce(0, +)
    // A log over the limit with only the state files is cut whatever else goes: then it needs only half, and small
    // files stay too.
    if let log, let size = kept[log], size + state > maxFileBytes { kept[log] = min(size, maxFileBytes / 2) }
    var total = kept.values.reduce(0, +)
    let biggestFirst = optional.sorted { ($0.value, $1.key) > ($1.value, $0.key) }
    for (path, size) in biggestFirst where total > maxFileBytes || kept.count > maxFiles {
      kept[path] = nil
      total -= size
    }
    guard kept.count <= maxFiles else { throw CloudDeliveryError.tooLarge }
    if let log, let size = sizes[log], let now = kept[log], total > maxFileBytes || now < size {
      let room = maxFileBytes - (total - now)
      guard room > 0 else { throw CloudDeliveryError.tooLarge }
      kept[log] = min(size, room)
      total = total - now + min(size, room)
    }
    guard total <= maxFileBytes else { throw CloudDeliveryError.tooLarge }
    return kept.reduce(into: [:]) { $0[$1.key] = Part(size: sizes[$1.key] ?? $1.value, limit: $1.value) }
  }

  /// Whether this uploaded report came without something the device still has.
  var isIncomplete: Bool { report.context[Self.leftOutKey] != nil }

  func encoded() throws -> Data {
    let data = try JSONEncoder().encode(self)
    guard data.count <= Self.maxEncodedBytes else { throw CloudDeliveryError.tooLarge }
    return data
  }

  static func read(_ url: URL) throws -> Self {
    let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
    guard size <= maxEncodedBytes else { throw CloudDeliveryError.tooLarge }
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    let data = try handle.read(upToCount: maxEncodedBytes + 1) ?? Data()
    guard data.count <= maxEncodedBytes else { throw CloudDeliveryError.tooLarge }
    let value = try JSONDecoder().decode(Self.self, from: data)
    guard value.version == 1, value.files.count <= maxFiles,
      value.files.values.reduce(0, { $0 + $1.count }) <= maxFileBytes
    else {
      throw CloudDeliveryError.invalidPayload
    }
    let expected = Set(value.report.files + [value.report.screenshot, value.report.log].compactMap { $0 })
    guard expected == Set(value.files.keys) else { throw CloudDeliveryError.invalidPayload }
    return value
  }

  /// Publish the complete folder with one rename, so the listener never sees partially downloaded evidence.
  func install(in root: URL) throws -> URL {
    let destination = root.appendingPathComponent(report.id.uuidString)
    if Self.isComplete(destination) { return destination }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let stage = root.appendingPathComponent(".\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: stage) }
    let documents = stage.appendingPathComponent("Documents")
    try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
    for (path, data) in files {
      let url = try Self.fileURL(path, under: documents)
      try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try data.write(to: url, options: .atomic)
    }
    try report.jsonLine().write(to: stage.appendingPathComponent("report.json"), options: .atomic)
    let lengths = files.mapValues { $0.count }
    try JSONEncoder().encode(lengths).write(to: stage.appendingPathComponent("files.json"), options: .atomic)
    let backup = root.appendingPathComponent(".old-\(UUID().uuidString)")
    let existed = FileManager.default.fileExists(atPath: destination.path)
    if existed { try FileManager.default.moveItem(at: destination, to: backup) }
    do { try FileManager.default.moveItem(at: stage, to: destination) } catch {
      if existed { try? FileManager.default.moveItem(at: backup, to: destination) }
      throw error
    }
    if existed { try? FileManager.default.removeItem(at: backup) }
    return destination
  }

  static func isComplete(_ destination: URL) -> Bool {
    do {
      guard try destination.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true,
        try destination.appendingPathComponent("Documents").resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink
          != true
      else { return false }
      let report = try JSONDecoder().decode(
        BugReport.self, from: Data(contentsOf: destination.appendingPathComponent("report.json")))
      guard destination.lastPathComponent == report.id.uuidString else { return false }
      let sizes = try JSONDecoder().decode(
        [String: Int].self, from: Data(contentsOf: destination.appendingPathComponent("files.json")))
      let expected = Set(report.files + [report.screenshot, report.log].compactMap { $0 })
      guard expected == Set(sizes.keys) else { return false }
      for (path, size) in sizes {
        let url = try fileURL(path, under: destination.appendingPathComponent("Documents"))
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, values.fileSize == size else { return false }
      }
      return true
    } catch { return false }
  }
}

public enum CloudDeliveryError: Error, Equatable, Sendable {
  case invalidPath, invalidPayload, tooLarge, wrongStore, accountUnavailable, accountChanged, invalidAcknowledgement
  /// This build is not signed for CloudKit in the iCloud container (an unsigned simulator or UI-test build); reports
  /// stay local.
  case notEntitled
}

protocol CloudReportTransport: Sendable {
  func accountID() async throws -> String
  func upload(_ report: BugReport, payload: URL) async throws
  func retryDelay(for error: any Error, attempt: Int) -> TimeInterval?
  /// bug-5mr: the service refused this one report for good (its record or evidence), not the account, quota,
  /// entitlement or configuration. The outbox then marks the report skipped and goes on with the next; any other
  /// error that is not retried stops the queue.
  func rejectsOnlyThisReport(_ error: any Error) -> Bool
}

func cloudRetryBackoff(attempt: Int) -> TimeInterval { min(300, 5 * pow(2, Double(min(attempt, 6)))) }

extension CloudReportTransport {
  func retryDelay(for error: any Error, attempt: Int) -> TimeInterval? {
    guard error as? CloudDeliveryError == .accountUnavailable else { return nil }
    return cloudRetryBackoff(attempt: attempt)
  }
  func rejectsOnlyThisReport(_ error: any Error) -> Bool { false }
}

/// Durable outbox shared by the native adapter and fake-backed host tests.
actor CloudReportOutbox: BugReportDelivery {
  let store: BugStore
  let root: URL
  let transport: any CloudReportTransport
  let logger: BugLogger
  private var flushing: Task<Int, Error>?
  private var retrying: Task<Void, Never>?
  /// start() was called while a pass was running: run another pass before going idle.
  private var again = false
  private let sleep: @Sendable (TimeInterval) async throws -> Void

  init(
    store: BugStore, root: URL, transport: any CloudReportTransport, logger: @escaping BugLogger,
    sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { seconds in
      try await Task.sleep(for: .seconds(seconds))
    }
  ) {
    self.store = store; self.root = root; self.transport = transport; self.logger = logger
    self.sleep = sleep
  }

  func prepare(documents: URL) async throws {
    guard documents.standardizedFileURL == store.documents.standardizedFileURL else {
      throw CloudDeliveryError.wrongStore
    }
    _ = try preexistingReports()
  }

  func enqueue(_ report: BugReport, documents: URL) async throws {
    guard documents.standardizedFileURL == store.documents.standardizedFileURL else {
      throw CloudDeliveryError.wrongStore
    }
    _ = try preexistingReports(eligible: report.id)
    try stage(report)
    logger("bug_delivery_queued", ["id": .string(report.id.uuidString), "transport": "cloudkit"])
    start()
  }

  /// Retain one outbox per store. Start at launch/foreground to recover after suspension or termination.
  func start() {
    do { _ = try preexistingReports() } catch {
      logger("bug_delivery_pending", ["transport": "cloudkit", "reason": "opt-in boundary could not be recorded"])
    }
    // bug-fcm: a pass already running may have tried this evidence before it landed; ask it for one more pass
    // rather than dropping the call.
    guard retrying == nil else { again = true; return }
    retrying = Task { await self.retryUntilIdle() }
  }

  func stop() { retrying?.cancel() }

  /// Returns once the retry loop has ended: nothing left to send, or delivery stopped. Lets tests wait on the
  /// outbox's own state rather than on a clock.
  func untilIdle() async { await retrying?.value }

  private func retryUntilIdle() async {
    defer { retrying = nil; again = false }
    var attempt = 0
    while !Task.isCancelled {
      again = flushing != nil
      do {
        _ = try await flush()
        // Unstageable evidence stays local and logged; enqueue or the next start() stages it again.
        let queued =
          (try? FileManager.default.contentsOfDirectory(at: pending, includingPropertiesForKeys: nil))?
          .contains { $0.pathExtension == "json" } ?? false
        if !queued && !again { return }
        attempt = 0
      } catch {
        if Task.isCancelled { return }
        guard let delay = transport.retryDelay(for: error, attempt: attempt) else {
          if again { continue }  // start() asked again during this pass: give it its own try before stopping
          logger(
            "bug_delivery_stopped",
            ["transport": "cloudkit", "reason": "configuration, account or evidence requires attention"])
          return
        }
        logger(
          "bug_delivery_retry",
          ["transport": "cloudkit", "after_seconds": .double(delay), "attempt": .int(attempt + 1)])
        attempt += 1
        do { try await sleep(delay) } catch { return }
      }
    }
  }

  /// Reports saved before opt-in stay local. Recorded by ID once, so later saves stay eligible after a crash
  /// before enqueue, and an enqueued report is never excluded by a boundary recorded concurrently.
  private func preexistingReports(eligible id: UUID? = nil) throws -> Set<String> {
    let file = root.appendingPathComponent("preexisting.json")
    var ids: Set<String>
    if FileManager.default.fileExists(atPath: file.path) {
      ids = try JSONDecoder().decode(Set<String>.self, from: Data(contentsOf: file))
      guard let id, ids.contains(id.uuidString) else { return ids }
    } else {
      ids = Set(try store.readAll().reports.map(\.id.uuidString))
    }
    if let id { ids.remove(id.uuidString) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try JSONEncoder().encode(ids).write(to: file, options: .atomic)
    return ids
  }

  /// bug-4w0: reports whose upload the server confirmed (`sent/<id>.json`) and that were saved more than `age` ago
  /// lose their folder, their index line and their marker. Nothing unconfirmed goes, at any age, nor a report whose
  /// upload left files out: the device has the only full copy (bug-b1lc). Logs one
  /// `bug_reports_pruned` line (count, bytes), also when nothing went. Returns the count.
  @discardableResult
  func pruneDelivered(olderThan age: TimeInterval, now: Date = Date()) -> Int {
    let fm = FileManager.default
    let reports: [BugReport]
    do { reports = try store.readAll().reports } catch {
      logger("error", ["where": "bug_reports_prune", "message": .string("\(error)")])
      return 0
    }
    var old: [BugReport] = []
    for report in reports where now.timeIntervalSince(report.reportedAt) > age {
      let marker = sent.appendingPathComponent(report.id.uuidString + ".json")
      // An empty marker: the whole report arrived.
      if let data = try? Data(contentsOf: marker), data.isEmpty { old.append(report) }
    }
    var bytes = 0
    var gone = Set<UUID>()
    for report in old {
      if !report.folder.isEmpty, !report.folder.contains(".."), report.folder.hasPrefix("bugs/") {
        let folder = store.documents.appendingPathComponent(report.folder, isDirectory: true)
        if fm.fileExists(atPath: folder.path) {
          let size = Self.size(of: folder)
          do { try fm.removeItem(at: folder) } catch {
            logger("error", ["where": "bug_reports_prune", "message": .string("\(error)")])
            continue
          }
          bytes += size
        }
      }
      gone.insert(report.id)
    }
    var count = 0
    do {
      count = try store.removeReports(gone)
      for id in gone { try? fm.removeItem(at: sent.appendingPathComponent(id.uuidString + ".json")) }
    } catch {
      logger("error", ["where": "bug_reports_prune", "message": .string("\(error)")])
    }
    logger("bug_reports_pruned", ["count": .int(count), "bytes": .int(bytes), "transport": "cloudkit"])
    return count
  }

  private static func size(of folder: URL) -> Int {
    let keys: [URLResourceKey] = [.fileSizeKey]
    guard let walk = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys) else { return 0 }
    var total = 0
    for case let url as URL in walk { total += (try? url.resourceValues(forKeys: Set(keys)).fileSize) ?? 0 }
    return total
  }

  private var pending: URL { root.appendingPathComponent("pending") }
  private var sent: URL { root.appendingPathComponent("sent") }
  /// Give-up markers: `skipped/<id>.json` for a report whose evidence can never be staged (over the limits even without its biggest files, or a
  /// path outside the store), or that the service refused for good (`reason: rejected` with the error's code). The report stays local; without the marker every launch and foreground would ask
  /// CloudKit for the account again just to fail staging it.
  private var skipped: URL { root.appendingPathComponent("skipped") }
  private func isSkipped(_ id: UUID) -> Bool {
    FileManager.default.fileExists(atPath: skipMarker(id).path) && !isOwedTrimmedTry(id)
  }
  private func skipMarker(_ id: UUID) -> URL { skipped.appendingPathComponent(id.uuidString + ".json") }
  private func markSkipped(_ id: UUID, _ fields: [String: String]) throws {
    try FileManager.default.createDirectory(at: skipped, withIntermediateDirectories: true)
    try JSONEncoder().encode(fields.merging(["at": BugReport.formatDate(Date())]) { a, _ in a })
      .write(to: skipMarker(id), options: .atomic)
  }
  /// Given up on as too large before uploads left out their biggest files (bug-3b23): worth one more try. A marker
  /// written since then says `trimmed`.
  private func isOwedTrimmedTry(_ id: UUID) -> Bool {
    guard let data = try? Data(contentsOf: skipMarker(id)),
      let marker = try? JSONDecoder().decode([String: String].self, from: data)
    else { return false }
    return marker["reason"] == "too_large" && marker["trimmed"] == nil
  }

  /// Staging errors no retry can fix. A missing file is not one: it may still be written (a report can name
  /// evidence that lands after it).
  static func skipReason(_ error: any Error) -> String? {
    switch error as? CloudDeliveryError {
    case .tooLarge: return "too_large"
    case .invalidPath: return "invalid_path"
    default: return nil
    }
  }

  private func stage(_ report: BugReport) throws {
    let name = report.id.uuidString + ".json"
    guard !FileManager.default.fileExists(atPath: sent.appendingPathComponent(name).path),
      !FileManager.default.fileExists(atPath: pending.appendingPathComponent(name).path),
      !isSkipped(report.id)
    else { return }
    // Marked before the try, so it is the last one however it ends: a file gone by now is no reason to give up, and
    // would be tried again at every launch.
    let owed = isOwedTrimmedTry(report.id)
    if owed { try markSkipped(report.id, ["reason": "too_large", "trimmed": "true"]) }
    let data: Data
    let payload: CloudReportPayload
    do {
      payload = try CloudReportPayload.capture(report, documents: store.documents)
      data = try payload.encoded()
    } catch {
      if let reason = Self.skipReason(error) {
        try? markSkipped(report.id, ["reason": reason, "trimmed": "true"])
        logger(
          "bug_delivery_skipped",
          [
            "id": .string(report.id.uuidString), "transport": "cloudkit",
            "reason": .string(reason),
          ])
      }
      throw error
    }
    try FileManager.default.createDirectory(at: pending, withIntermediateDirectories: true)
    try data.write(to: pending.appendingPathComponent(name), options: .atomic)
    if owed { try? FileManager.default.removeItem(at: skipMarker(report.id)) }
    if let leftOut = payload.report.context[CloudReportPayload.leftOutKey] {
      logger(
        "bug_delivery_trimmed",
        ["id": .string(report.id.uuidString), "transport": "cloudkit", "not_uploaded": leftOut])
    }
  }

  /// Resume persisted work and stage reports saved after opt-in that could not be staged earlier.
  /// Call at app launch/foreground or when connectivity returns. One upload pass is shared by concurrent calls.
  func flush() async throws -> Int {
    if let flushing { return try await flushing.value }
    let task = Task {
      defer { flushing = nil }
      return try await drain()
    }
    flushing = task
    return try await task.value
  }

  /// Something is queued, or a report saved since opt-in has not been sent or given up on yet.
  private func hasWork() throws -> Bool {
    let queued = (try? FileManager.default.contentsOfDirectory(atPath: pending.path)) ?? []
    if queued.contains(where: { $0.hasSuffix(".json") }) { return true }
    let preexisting = try preexistingReports()
    return try store.readAll().reports.contains { report in
      !preexisting.contains(report.id.uuidString)
        && !FileManager.default.fileExists(atPath: sent.appendingPathComponent(report.id.uuidString + ".json").path)
        && !isSkipped(report.id)
    }
  }

  private func drain() async throws -> Int {
    // A launch with nothing to send never touches CloudKit, which traps in a build without the entitlement (#87).
    guard try hasWork() else { return 0 }
    // Account switches must not silently deliver an old account's reports to the new account.
    let account = try await transport.accountID()
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let binding = root.appendingPathComponent("account.txt")
    if FileManager.default.fileExists(atPath: binding.path) {
      guard try String(contentsOf: binding, encoding: .utf8) == account else {
        throw CloudDeliveryError.accountChanged
      }
    } else {
      try Data(account.utf8).write(to: binding, options: .atomic)
    }
    let preexisting = try preexistingReports()
    for report in try store.readAll().reports where !preexisting.contains(report.id.uuidString) {
      do { try stage(report) } catch let error where Self.skipReason(error) == nil {
        logger(
          "bug_delivery_pending",
          [
            "id": .string(report.id.uuidString), "transport": "cloudkit",
            "reason": "evidence could not be staged",
          ])
      } catch {}  // given up on: `stage` wrote the marker and logged `bug_delivery_skipped`
    }
    var count = 0
    var evidenceError: (any Error)?
    let urls = (try? FileManager.default.contentsOfDirectory(at: pending, includingPropertiesForKeys: nil)) ?? []
    for url in urls.filter({ $0.pathExtension == "json" }).sorted(by: { $0.path < $1.path }).prefix(100) {
      if FileManager.default.fileExists(atPath: sent.appendingPathComponent(url.lastPathComponent).path) {
        try FileManager.default.removeItem(at: url)
        continue
      }
      let payload: CloudReportPayload
      do { payload = try CloudReportPayload.read(url) } catch {
        evidenceError = error
        logger(
          "bug_delivery_pending",
          [
            "id": .string(url.deletingPathExtension().lastPathComponent),
            "transport": "cloudkit", "reason": "invalid queued evidence",
          ])
        continue
      }
      guard url.lastPathComponent == payload.report.id.uuidString + ".json" else {
        evidenceError = CloudDeliveryError.invalidPayload
        continue
      }
      guard try await transport.accountID() == account else { throw CloudDeliveryError.accountChanged }
      logger("bug_delivery_uploading", ["id": .string(payload.report.id.uuidString), "transport": "cloudkit"])
      do { try await transport.upload(payload.report, payload: url) } catch
        where transport.retryDelay(for: error, attempt: 0) == nil && transport.rejectsOnlyThisReport(error)
      {
        // bug-5mr: refused for good, by record: mark it skipped and go on, so one report never holds the rest back.
        let ns = error as NSError
        let code = "\(ns.domain) \(ns.code)"
        try? markSkipped(payload.report.id, ["reason": "rejected", "code": code])
        try? FileManager.default.removeItem(at: url)
        logger(
          "bug_delivery_skipped",
          [
            "id": .string(payload.report.id.uuidString), "transport": "cloudkit", "reason": "rejected",
            "code": .string(code),
          ])
        continue
      } catch {
        var fields: [String: JSONValue] = ["id": .string(payload.report.id.uuidString), "transport": "cloudkit"]
        if error as? CloudDeliveryError == .invalidAcknowledgement {
          fields["reason"] = "server acknowledgment missing or invalid"
        }
        logger("bug_delivery_pending", fields)
        throw error
      }
      try FileManager.default.createDirectory(at: sent, withIntermediateDirectories: true)
      try Data((payload.isIncomplete ? "incomplete" : "").utf8)
        .write(to: sent.appendingPathComponent(url.lastPathComponent), options: .atomic)
      try FileManager.default.removeItem(at: url)
      logger("bug_delivery_uploaded", ["id": .string(payload.report.id.uuidString), "transport": "cloudkit"])
      count += 1
    }
    if let evidenceError { throw evidenceError }
    return count
  }
}

/// One listed CloudKit record before validation; a per-record query error or bad metadata stays per-record.
struct CloudReportRecord: Sendable {
  let name: String
  let bundle: String?
  var error: (any Error)? = nil
}

struct CloudReportAsset: Sendable {
  let bundle: String
  let file: URL
}

protocol CloudReportSource: Sendable {
  func accountID() async throws -> String
  func reports() async throws -> [CloudReportRecord]
  /// bug-4w0: only the records uploaded after `since`. Throws when the container cannot answer by upload time.
  func reports(uploadedSince since: Date) async throws -> [CloudReportRecord]
  func asset(for id: UUID) async throws -> CloudReportAsset
}

extension CloudReportSource {
  func reports(uploadedSince since: Date) async throws -> [CloudReportRecord] { try await reports() }
}

/// Shared receiver engine; a successful query alone is not delivery. Complete evidence must reach disk.
actor CloudReportInbox {
  let source: any CloudReportSource
  let logger: BugLogger
  let now: @Sendable () -> Date
  /// How far before the last good poll a poll asks from (bug-4w0): clocks and CloudKit's indexing are not exact.
  static let margin: TimeInterval = 3_600
  init(source: any CloudReportSource, logger: @escaping BugLogger, now: @escaping @Sendable () -> Date = Date.init) {
    self.source = source; self.logger = logger; self.now = now
  }

  /// bug-4w0: the records uploaded since the last poll that finished without a failure, less the margin; all of them
  /// on the first poll, or when the container cannot answer by upload time (logged once per poll).
  private func listed(inbox: URL) async throws -> [CloudReportRecord] {
    let mark = inbox.appendingPathComponent("listed-through.txt")
    guard let text = try? String(contentsOf: mark, encoding: .utf8),
      let last = BugReport.parseDate(text.trimmingCharacters(in: .whitespacesAndNewlines))
    else { return try await source.reports() }
    do { return try await source.reports(uploadedSince: last.addingTimeInterval(-Self.margin)) } catch {
      logger("cloudkit_query_by_date_unavailable", ["message": .string("\(error)")])
      return try await source.reports()
    }
  }

  func download(to inbox: URL) async throws -> Int {
    let account = try await source.accountID()
    try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
    let binding = inbox.appendingPathComponent("account.txt")
    if FileManager.default.fileExists(atPath: binding.path) {
      guard try String(contentsOf: binding, encoding: .utf8) == account else { throw CloudDeliveryError.accountChanged }
    } else {
      try Data(account.utf8).write(to: binding, options: .atomic)
    }
    let started = now()
    var count = 0
    var failure: (any Error)?
    for record in try await listed(inbox: inbox) {
      guard record.error == nil, let id = UUID(uuidString: record.name), let bundle = record.bundle else {
        failure = record.error ?? CloudDeliveryError.invalidPayload
        var fields: [String: JSONValue] = ["reason": "listing failed or record metadata is invalid"]
        if let id = UUID(uuidString: record.name) { fields["id"] = .string(id.uuidString) }
        logger("cloudkit_report_pending", fields)
        continue
      }
      if CloudReportPayload.isComplete(inbox.appendingPathComponent(id.uuidString)) { continue }
      guard try await source.accountID() == account else { throw CloudDeliveryError.accountChanged }
      do {
        let asset = try await source.asset(for: id)
        let payload = try CloudReportPayload.read(asset.file)
        guard payload.report.id == id, payload.report.bundle == bundle,
          asset.bundle == bundle
        else { throw CloudDeliveryError.invalidPayload }
        // Recheck after the asset request too; account may change during a network wait.
        guard try await source.accountID() == account else { throw CloudDeliveryError.accountChanged }
        _ = try payload.install(in: inbox)
        logger("cloudkit_downloaded", ["id": .string(id.uuidString), "bundle": .string(bundle)])
        count += 1
      } catch {
        if error as? CloudDeliveryError == .accountChanged { throw error }
        failure = error
        logger(
          "cloudkit_report_pending", ["id": .string(id.uuidString), "reason": "download or evidence validation failed"])
      }
    }
    // Valid reports still arrive in the same poll even when another report is malformed/unavailable.
    if let failure { throw failure }
    // Only a poll with no failure moves the point the next one asks from.
    try? Data(BugReport.formatDate(started).utf8)
      .write(to: inbox.appendingPathComponent("listed-through.txt"), options: .atomic)
    return count
  }
}
