// Process runs a second process on the Mac and Linux hosts only.
#if os(macOS) || os(Linux)
  import Foundation
  import Testing

  @testable import BugKit

  // bug-3zg: the index is shared by every process on the device that saves reports (an app and its extensions). A
  // rewrite (the prune's removeReports), the app's take of an extension's index (bug-e83) and an append from another
  // process take one lock, a file lock on bugs.jsonl.lock beside the index, so none loses another's line. The other process here is a small Python
  // program that takes that lock the way BugKit does; each test orders the two processes by the lines they print,
  // never by waiting, and fails every run without the lock.

  /// Runs `script` as a second process and reads its stdout a line at a time.
  private final class OtherProcess {
    let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private var buffer = Data()
    private let exited = DispatchSemaphore(value: 0)

    init(_ script: String, _ arguments: [String]) throws {
      process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
      process.arguments = ["python3", "-c", script] + arguments
      process.standardInput = input
      process.standardOutput = output
      process.terminationHandler = { [exited] _ in exited.signal() }
      try process.run()
    }

    /// The next line it prints; blocks until it does. Empty when it exits first.
    func line() -> String {
      while true {
        if let end = buffer.firstIndex(of: 0x0A) {
          let text = String(decoding: buffer[..<end], as: UTF8.self)
          buffer.removeSubrange(...end)
          return text
        }
        let more = output.fileHandleForReading.availableData
        if more.isEmpty { return "" }
        buffer.append(more)
      }
    }

    func send(_ text: String) { input.fileHandleForWriting.write(Data((text + "\n").utf8)) }

    /// Waits for it to exit. Not `waitUntilExit`, which spins the calling thread's run loop: on the main thread inside
    /// a test it can miss the exit and wait for ever.
    func finish() -> Int32 {
      exited.wait()
      return process.terminationStatus
    }
  }

  /// Appends one line the way another BugKit process does: under the lock. Says `waiting` when it found the lock
  /// held and is waiting for it, or `appended` when it got it at once, appended and let go.
  private let appendUnderTheLock = """
    import fcntl, os, sys
    lock, index, line = sys.argv[1:4]
    fd = os.open(lock, os.O_RDWR | os.O_CREAT, 0o644)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        said = None
    except BlockingIOError:
        print("waiting", flush=True)
        fcntl.flock(fd, fcntl.LOCK_EX)
        said = "waiting"
    out = os.open(index, os.O_WRONLY | os.O_APPEND | os.O_CREAT, 0o644)
    os.write(out, (line + "\\n").encode())
    os.close(out)
    fcntl.flock(fd, fcntl.LOCK_UN)
    if said is None:
        print("appended", flush=True)
    """

  /// Rewrites the index the way another BugKit process's prune does: under the lock, it reads, says `read`, waits
  /// for `go`, then replaces the file whole with what it read.
  private let rewriteUnderTheLock = """
    import fcntl, os, sys
    lock, index = sys.argv[1:3]
    fd = os.open(lock, os.O_RDWR | os.O_CREAT, 0o644)
    fcntl.flock(fd, fcntl.LOCK_EX)
    with open(index, "rb") as f:
        kept = f.read()
    print("read", flush=True)
    sys.stdin.readline()
    with open(index + ".tmp", "wb") as f:
        f.write(kept)
    os.replace(index + ".tmp", index)
    fcntl.flock(fd, fcntl.LOCK_UN)
    """

  /// An append another BugKit process has begun: under the lock it opens the index, says `opened`, waits for `go`,
  /// then writes its line through what it opened and lets go.
  private let appendHeldOpen = """
    import fcntl, os, sys
    lock, index, line = sys.argv[1:4]
    fd = os.open(lock, os.O_RDWR | os.O_CREAT, 0o644)
    fcntl.flock(fd, fcntl.LOCK_EX)
    out = os.open(index, os.O_WRONLY | os.O_APPEND | os.O_CREAT, 0o644)
    print("opened", flush=True)
    sys.stdin.readline()
    os.write(out, (line + "\\n").encode())
    os.close(out)
    fcntl.flock(fd, fcntl.LOCK_UN)
    """

  private func storeRoot() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bugkit-lock-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
  }

  private func report(_ note: String) -> BugReport {
    BugReport(
      app: "fixture", bundle: "local.fixture", build: "1", commit: "fixture", device: "synthetic", screen: "home",
      note: note, folder: "bugs/fixture")
  }

  @Test func anotherProcessesAppendDuringARewriteIsKept() throws {
    let root = try storeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = BugStore(documents: root)
    let gone = report("pruned"), stays = report("kept")
    try store.append(gone)
    try store.append(stays)
    let theirs = report("appended by another process")
    var other: OtherProcess?
    var said = ""
    // The rewrite has read the index and not yet replaced it: the moment another process's append would be lost.
    store.onRewriteRead = {
      other = try? OtherProcess(
        appendUnderTheLock,
        [store.lockFile.path, store.index.path, String(decoding: try! theirs.jsonLine(), as: UTF8.self)])
      said = other?.line() ?? ""
    }
    #expect(try store.removeReports([gone.id]) == 1)
    #expect(other?.finish() == 0)
    #expect(said == "waiting")
    let ids = try store.readAll().reports.map(\.id)
    #expect(ids == [stays.id, theirs.id])
  }

  @Test func anAppendWaitsForAnotherProcessesRewrite() throws {
    let root = try storeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = BugStore(documents: root)
    let first = report("first")
    try store.append(first)
    let other = try OtherProcess(rewriteUnderTheLock, [store.lockFile.path, store.index.path])
    #expect(other.line() == "read")
    // It holds the lock and has read the index; the append must wait for its rewrite, not land before it.
    var waited = false
    store.onLockWait = {
      waited = true
      other.send("go")
    }
    let second = report("second")
    try store.append(second)
    if !waited { other.send("go") }
    #expect(other.finish() == 0)
    #expect(waited)
    #expect(try store.readAll().reports.map(\.id) == [first.id, second.id])
  }

  /// What the adoption test's lock-wait seam saw, read back after the take.
  private final class Waited: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() { lock.withLock { value = true } }
    var get: Bool { lock.withLock { value } }
  }

  // bug-e83: the app's take moves an extension's index aside. An append the extension opened before the move would
  // write into the aside index after the take read it, and the aside is then deleted; the move takes the same lock.
  @Test func anExtensionsAppendOpenAcrossTheTakeIsNotLost() async throws {
    let root = try storeRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let shared = BugStore(documents: root.appendingPathComponent("bugkit-share"))
    let first = report("saved before the take")
    try shared.append(first)
    let theirs = report("saved by the extension during the take")
    let other = try OtherProcess(
      appendHeldOpen, [shared.lockFile.path, shared.index.path, String(decoding: try theirs.jsonLine(), as: UTF8.self)])
    #expect(other.line() == "opened")
    // It holds the lock with the index open: the take must wait for its line, not move the file from under it.
    let waited = Waited()
    shared.onLockWait = {
      waited.set()
      other.send("go")
    }
    let info = BugAppInfo(app: "Demo", bundle: "com.example.demo", build: "1", commit: "fixture", device: "synthetic")
    let writer = BugReportWriter(
      store: BugStore(documents: root.appendingPathComponent("app")), info: info, logger: { _, _ in })
    let taken = await writer.adopt(from: shared)
    if !waited.get { other.send("go") }
    #expect(other.finish() == 0)
    #expect(waited.get)
    let kept = Set(taken.map(\.id)).union(try shared.readAll().reports.map(\.id))
    #expect(kept == [first.id, theirs.id])
  }
#endif
