import Foundation

/// Reports share one relative layout under the storage root on every platform:
///
///     bugs.jsonl          one line per report, newest last
///     bugs.jsonl.lock     empty; every process that writes the index holds a file lock on it while it does (bug-3zg)
///     bugs/<stamp>/       the report's screenshot and any extra files
///
/// The default root is app-container Documents on iOS/watchOS, and app-specific Application Support on macOS.
///
/// `<stamp>` is `yyyyMMdd-HHmmss` in UTC, with `-2`, `-3`… when that second already has a folder ("Log it and
/// another" saves two in one second; MM story 061).
public final class BugStore: @unchecked Sendable {
  public let documents: URL
  public var index: URL { documents.appendingPathComponent("bugs.jsonl") }
  public var bugsFolder: URL { documents.appendingPathComponent("bugs", isDirectory: true) }

  public init(documents: URL) { self.documents = documents }

  /// The lock file beside the index (bug-3zg).
  var lockFile: URL { documents.appendingPathComponent("bugs.jsonl.lock") }
  /// Test seams (bug-3zg): called when the lock is held by someone else and this store is about to wait for it, and
  /// when a rewrite has read the index and not yet replaced it. Nil in apps.
  var onLockWait: (() -> Void)?
  var onRewriteRead: (() -> Void)?

  /// Application Support/<app identity> on macOS; the app's Documents folder on iOS/watchOS.
  public convenience init() {
    self.init(documents: BugStorage.defaultDirectory)
  }

  /// One lock for every store in the process: two stores on one index must not interleave either (mmn-cfr: two
  /// reports saved together each sought to the same end and wrote, so the later overwrote the earlier).
  private static let indexLock = NSLock()

  /// Runs `body` holding the index lock: this process's, then the file lock other processes take (bug-3zg: an app
  /// extension appending while the app's prune rewrote the index lost its report). The lock is on a file of its own
  /// that is never replaced; a rewrite replaces the index, and a lock on the old index would guard a file no longer
  /// there.
  private func withIndexLock<T>(_ body: () throws -> T) throws -> T {
    Self.indexLock.lock()
    defer { Self.indexLock.unlock() }
    try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
    let fd = open(lockFile.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o644)
    guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    defer { close(fd) }
    if flock(fd, LOCK_EX | LOCK_NB) != 0 {
      guard errno == EWOULDBLOCK else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
      onLockWait?()
      while flock(fd, LOCK_EX) != 0 {
        guard errno == EINTR else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
      }
    }
    defer { flock(fd, LOCK_UN) }
    return try body()
  }

  /// Appends the report's line to bugs.jsonl, creating it if needed. Under the index lock, so a rewrite in this or
  /// another process never replaces the file between this append's open and its write; written with O_APPEND.
  public func append(_ report: BugReport) throws {
    var line = try report.jsonLine()
    line.append(0x0A)
    try withIndexLock { try appendLocked(line) }
  }

  private func appendLocked(_ line: Data) throws {
    var line = line
    let fd = open(index.path, O_WRONLY | O_APPEND | O_CREAT, 0o644)
    guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    defer { close(fd) }
    // A write cut short (disk full) leaves a last line with no newline; this report starts a line of its own rather
    // than being glued onto the torn one and skipped with it (bug-r53).
    if !Self.endsInNewline(index) { line.insert(0x0A, at: 0) }
    try line.withUnsafeBytes { raw in
      var offset = 0
      while offset < raw.count {
        let n = write(fd, raw.baseAddress! + offset, raw.count - offset)
        if n < 0 {
          if errno == EINTR { continue }
          throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        offset += n
      }
    }
  }

  /// Every report in bugs.jsonl that decodes as a BugKit report. Lines that do not (older formats, a torn line, bytes
  /// that are not UTF-8) are counted in `skipped`, and logged as `bug_index_lines_skipped` with that `count`, not
  /// dropped silently. Each line is decoded on its own, so one bad line never costs the others (bug-r53).
  public func readAll(logger: BugLogger? = nil) throws -> (reports: [BugReport], skipped: Int) {
    guard FileManager.default.fileExists(atPath: index.path) else { return ([], 0) }
    let data = try Data(contentsOf: index)
    var reports: [BugReport] = []
    var skipped = 0
    let dec = JSONDecoder()
    for line in data.split(separator: 0x0A, omittingEmptySubsequences: true) {
      if let r = try? dec.decode(BugReport.self, from: Data(line)) { reports.append(r) } else { skipped += 1 }
    }
    if skipped > 0 { logger?("bug_index_lines_skipped", ["count": .int(skipped)]) }
    return (reports, skipped)
  }

  /// True when the file is empty, missing or ends in a newline.
  private static func endsInNewline(_ url: URL) -> Bool {
    guard let handle = try? FileHandle(forReadingFrom: url) else { return true }
    defer { try? handle.close() }
    guard let end = try? handle.seekToEnd(), end > 0 else { return true }
    guard (try? handle.seek(toOffset: end - 1)) != nil, let last = try? handle.read(upToCount: 1) else { return true }
    return last.first == 0x0A
  }

  /// Moves the index to `destination` (the take's aside folder) under the index lock, so an append another process
  /// opened on it writes its line before the move, never into the moved file after the take read it (bug-e83).
  func moveIndex(to destination: URL) throws {
    try withIndexLock { try FileManager.default.moveItem(at: index, to: destination) }
  }

  /// Removes the index lines of these reports (bug-4w0), keeping every other line as it is, lines it cannot read
  /// included. Under the index lock, so a report appended meanwhile, in this process or another (bug-3zg), is never
  /// lost; the file is replaced whole. Returns how many lines went. The reports' folders are the caller's to delete.
  @discardableResult
  public func removeReports(_ ids: Set<UUID>) throws -> Int {
    guard !ids.isEmpty, FileManager.default.fileExists(atPath: index.path) else { return 0 }
    return try withIndexLock { try removeLocked(ids) }
  }

  private func removeLocked(_ ids: Set<UUID>) throws -> Int {
    guard FileManager.default.fileExists(atPath: index.path) else { return 0 }
    let data = try Data(contentsOf: index)
    onRewriteRead?()
    let dec = JSONDecoder()
    var kept = Data()
    var removed = 0
    for line in data.split(separator: 0x0A, omittingEmptySubsequences: true) {
      if let r = try? dec.decode(BugReport.self, from: Data(line)), ids.contains(r.id) {
        removed += 1
        continue
      }
      kept.append(contentsOf: line)
      kept.append(0x0A)
    }
    guard removed > 0 else { return 0 }
    try kept.write(to: index, options: .atomic)
    return removed
  }

  /// Creates the report's folder and returns its root-relative path (`bugs/20261010-153000`) and its URL.
  /// The create itself is the test for "taken" (no `withIntermediateDirectories` on the last step), so two
  /// reports in one second, from two threads or two processes, never share a folder.
  public func makeFolder(for date: Date) throws -> (relative: String, url: URL) {
    try FileManager.default.createDirectory(at: bugsFolder, withIntermediateDirectories: true)
    let base = Self.stamp(for: date)
    var n = 1
    while true {
      let name = n == 1 ? base : "\(base)-\(n)"
      let url = bugsFolder.appendingPathComponent(name, isDirectory: true)
      do {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        return ("bugs/\(name)", url)
      } catch CocoaError.fileWriteFileExists {
        n += 1
      } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(EEXIST) {
        n += 1
      }
    }
  }

  /// `yyyyMMdd-HHmmss` in UTC: sortable, and the same stamp EA and CG used.
  public static func stamp(for date: Date) -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = TimeZone(identifier: "UTC")
    f.dateFormat = "yyyyMMdd-HHmmss"
    return f.string(from: date)
  }
}
