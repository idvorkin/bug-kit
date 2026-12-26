#if canImport(Darwin)
  import Darwin
  import MachO
#endif
import Foundation

#if canImport(MetricKit) && os(iOS)
  import MetricKit
#endif

/// Crashes and hangs without a crash service (EA story 036, CG story 144):
///
/// - MetricKit hands the app its own crash and hang diagnostics on a later launch. Each payload is written to
///   `crashes/<stamp>.json` under the storage root and announced as `crash_report` (kind crash or hang).
/// - MetricKit can take days on a development build, so a signal handler writes `signal-<epoch>.txt` (where the fault
///   was, the crashing thread's raw backtrace, and the return addresses on its stack) and an uncaught Objective-C exception writes `exception-<epoch>.txt` (name, reason,
///   symbolized stack). One file per crash: the abort after an exception writes no second file.
/// - At the next launch each of those files is announced once as `crash_report` (kind signal or exception, the
///   first lines as `top`) and renamed `.reported.txt`, so it is never announced again (EA #87).
///
/// The listener and `pull-reports` copy the folder. Install once, early, with the session log's logger:
///
///     CrashReports.shared.install(logger: log.logger)
public final class CrashReports: NSObject, @unchecked Sendable {
  public static let shared = CrashReports()
  public private(set) var folder: URL =
    BugStorage.defaultDirectory.appendingPathComponent("crashes")
  private var logger: BugLogger = { _, _ in }

  /// Whether a crash, once its file is written, goes on to the system's own crash report. On a device or a Mac it
  /// does. On the simulator it does not: the app is a Mac process there, so the system's report is the Mac's, which
  /// puts up a "quit unexpectedly" dialog for every simulator crash, and MetricKit never delivers there anyway (#131).
  static var systemReportsCrashes: Bool {
    #if targetEnvironment(simulator)
      false
    #else
      true
    #endif
  }

  /// Installs the handlers and the MetricKit subscriber, then announces the files earlier runs left.
  public func install(folder: URL? = nil, logger: @escaping BugLogger) {
    if let folder { self.folder = folder }
    self.logger = logger
    do {
      try FileManager.default.createDirectory(at: self.folder, withIntermediateDirectories: true)
    } catch {
      logger("error", ["where": "crash_folder", "message": .string("\(error)")])
    }
    #if canImport(Darwin)  // the handlers are Darwin calls; the announcing below is plain files
      installSignalHandlers(folder: self.folder, systemReport: Self.systemReportsCrashes)
    #endif
    #if canImport(MetricKit) && os(iOS)
      MXMetricManager.shared.add(self)
    #endif
    announcePending()
  }

  /// Announces each `signal-*.txt` / `exception-*.txt` not yet announced, then renames it `.reported.txt`. A renamed
  /// file keeps its `.txt` suffix, so the `.reported.` marker is what excludes it: matching on the suffix alone
  /// re-announced the same file at every launch (EA #87). Returns the names announced.
  @discardableResult
  public func announcePending() -> [String] {
    Self.announcePending(in: folder, logger: logger)
  }

  @discardableResult
  public static func announcePending(in folder: URL, logger: BugLogger) -> [String] {
    let files = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
    var announced: [String] = []
    for name in files.sorted()
    where (name.hasPrefix("signal-") || name.hasPrefix("exception-")) && name.hasSuffix(".txt")
      && !name.contains(".reported.")
    {
      let url = folder.appendingPathComponent(name)
      let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
      let top = text.split(separator: "\n").prefix(12).joined(separator: " | ")
      logger(
        "crash_report",
        [
          "kind": .string(name.hasPrefix("signal-") ? "signal" : "exception"),
          "file": .string("crashes/\(name)"), "top": .string(top),
        ])
      announced.append(name)
      do {
        try FileManager.default.moveItem(
          at: url, to: folder.appendingPathComponent(name.replacingOccurrences(of: ".txt", with: ".reported.txt")))
      } catch {
        // Not renamed means announced again next launch; say so rather than repeat silently.
        logger("error", ["where": "crash_rename", "file": .string(name), "message": .string("\(error)")])
      }
    }
    return announced
  }
}

#if canImport(MetricKit) && os(iOS)
  extension CrashReports: MXMetricManagerSubscriber {
    public func didReceive(_ payloads: [MXDiagnosticPayload]) {
      for payload in payloads {
        let crashes = payload.crashDiagnostics ?? []
        let hangs = payload.hangDiagnostics ?? []
        guard !crashes.isEmpty || !hangs.isEmpty else { continue }
        let name = "\(BugStore.stamp(for: payload.timeStampEnd)).json"
        do {
          try payload.jsonRepresentation().write(to: folder.appendingPathComponent(name))
        } catch {
          logger("error", ["where": "crash_payload", "file": .string(name), "message": .string("\(error)")])
        }
        for crash in crashes {
          logger(
            "crash_report",
            [
              "file": .string("crashes/\(name)"), "kind": "crash",
              "exception": .int(crash.exceptionType?.intValue ?? 0), "code": .int(crash.exceptionCode?.intValue ?? 0),
              "signal": .int(crash.signal?.intValue ?? 0), "reason": .string(crash.terminationReason ?? ""),
              "app": .string(crash.applicationVersion), "ended": .string(BugReport.formatDate(payload.timeStampEnd)),
            ])
        }
        // A hang is the main thread stuck; the watchdog kills at about 10 s (0x8BADF00D). Read its main-thread stack.
        for hang in hangs {
          logger(
            "crash_report",
            ["file": .string("crashes/\(name)"), "kind": "hang", "seconds": .double(hang.hangDuration.value)])
        }
      }
    }

    public func didReceive(_ payloads: [MXMetricPayload]) {}
  }
#endif

#if canImport(Darwin)
  // MARK: - The last-resort handlers. Only async-signal-safe calls inside the signal handler: no allocation, no locks.

  /// The folder's path, copied once at install into a fixed buffer the handler can read.
  private nonisolated(unsafe) var crashFolderPath = [CChar](repeating: 0, count: 1024)
  /// Set once the exception file is on disk: the abort that follows is the same crash and writes no second file.
  private nonisolated(unsafe) var exceptionFileWritten: sig_atomic_t = 0
  /// 0 on the simulator: the crash ends once its file is written, with no system report (#131).
  private nonisolated(unsafe) var crashSystemReport: sig_atomic_t = 1
  /// The same path as a String, for the exception handler (which, unlike the signal handler, may allocate).
  private nonisolated(unsafe) var crashFolderString = ""
  /// The app's own code: what tells an address in it, and by it which thread's stack another address lies in.
  private nonisolated(unsafe) var crashImageStart: UInt = 0

  private func installSignalHandlers(folder: URL, systemReport: Bool) {
    crashSystemReport = systemReport ? 1 : 0
    crashFolderString = folder.path
    folder.path.utf8CString.withUnsafeBufferPointer { src in
      for i in 0..<min(src.count, crashFolderPath.count - 64) { crashFolderPath[i] = src[i] }
    }
    crashImageStart = UInt(bitPattern: _dyld_get_image_header(0))
    for sig in [SIGSEGV, SIGBUS, SIGABRT, SIGILL, SIGTRAP, SIGFPE] {
      var action = sigaction()
      action.__sigaction_u.__sa_sigaction = crashSignalHandler
      action.sa_flags = SA_SIGINFO | SA_RESTART  // SA_RESTART as `signal` sets it
      sigaction(sig, &action, nil)
    }
    // An Objective-C exception aborts through SIGABRT and the signal backtrace never says which one; this runs first,
    // on the throwing thread.
    NSSetUncaughtExceptionHandler { exception in
      let text =
        "exception \(exception.name.rawValue)\n\(exception.reason ?? "")\n"
        + exception.callStackSymbols.joined(separator: "\n") + "\n"
      let file = URL(fileURLWithPath: crashFolderString).appendingPathComponent(
        "exception-\(Int(Date().timeIntervalSince1970)).txt")
      if (try? text.write(to: file, atomically: true, encoding: .utf8)) != nil { exceptionFileWritten = 1 }
    }
  }

  private func crashSignalHandler(
    _ sig: Int32, _ info: UnsafeMutablePointer<__siginfo>?, _ context: UnsafeMutableRawPointer?
  ) {
    if exceptionFileWritten == 0 { writeSignalFile(sig, CrashFault(info, context)) }
    // On the simulator the file is the report: end here, with the shell's status for a signal, so the Mac never
    // writes its own report or puts up its dialog (#131). That report blamed the wrong thread anyway: the process
    // kills itself, so it names whichever thread it likes, and only the file above has the one that crashed.
    if crashSystemReport == 0 { _exit(128 + sig) }
    // Back to the default action, so the crash still reaches the system's own report (CG 509da33).
    signal(sig, SIG_DFL)
    raise(sig)
  }

  /// What the system says of the fault (bug-cvm). `backtrace` alone never has the instruction that failed: the frame it
  /// prints after `_sigtramp` is the return-address register, and with that register's frame overwritten nothing follows.
  private struct CrashFault {
    var address: UInt = 0
    var code: Int32 = 0
    var pc: UInt = 0
    var lr: UInt = 0
    var fp: UInt = 0
    var sp: UInt = 0

    init(_ info: UnsafeMutablePointer<__siginfo>?, _ context: UnsafeMutableRawPointer?) {
      if let info {
        address = UInt(bitPattern: info.pointee.si_addr)
        code = info.pointee.si_code
      }
      #if arch(arm64)
        guard let machine = context?.assumingMemoryBound(to: ucontext_t.self).pointee.uc_mcontext else { return }
        pc = UInt(machine.pointee.__ss.__pc)
        lr = UInt(machine.pointee.__ss.__lr)
        fp = UInt(machine.pointee.__ss.__fp)
        sp = UInt(machine.pointee.__ss.__sp)
      #endif
    }
  }

  /// `fault address 0x8 code 2 thread other pc 0x… lr 0x… fp 0x… sp 0x… stack 0x…-0x… app 0x…`, one line, so the log's
  /// `top` has it. `stack` is the crashed thread's own, `app` where the app's binary is loaded.
  private func writeFaultLine(_ fault: CrashFault, stack: ClosedRange<UInt>, to fd: Int32) {
    withUnsafeTemporaryAllocation(of: CChar.self, capacity: 400) { line in
      var n = appendASCII("fault address ", to: line, at: 0)
      n = appendHex(fault.address, to: line, at: n)
      n = appendASCII(" code ", to: line, at: n)
      n = appendDecimal(Int(max(fault.code, 0)), to: line, at: n)
      n = appendASCII(pthread_main_np() != 0 ? " thread main" : " thread other", to: line, at: n)
      func named(_ name: StaticString, _ value: UInt) {
        n = appendASCII(name, to: line, at: n)
        n = appendHex(value, to: line, at: n)
      }
      named(" pc ", fault.pc)
      named(" lr ", fault.lr)
      named(" fp ", fault.fp)
      named(" sp ", fault.sp)
      named(" stack ", stack.lowerBound)
      named("-", stack.upperBound)
      named(" app ", crashImageStart)
      line[n] = 0x0A
      _ = write(fd, line.baseAddress!, n + 1)
    }
  }

  #if arch(arm64)  // not the Watch's arm64_32, nor an Intel Mac: they get the fault line's address and thread
    /// A pointer signed by the system's arm64e code keeps its address in the low 39 bits.
    private let codeAddressBits: UInt = 0x7F_FFFF_FFFF

    /// The return addresses in the 8 KB of stack above the fault. When a frame was overwritten the backtrace ends at once,
    /// and these are the callers still to be read. Some are leftovers, so they are clues, not a backtrace.
    private func writeStackCode(_ fault: CrashFault, stack: ClosedRange<UInt>, to fd: Int32) {
      guard fault.sp & 7 == 0, stack.contains(fault.sp) else { return }
      writeASCII("return addresses on the stack, nearest first:\n", to: fd)
      withUnsafeTemporaryAllocation(of: UnsafeMutableRawPointer?.self, capacity: 40) { found in
        var count = 0
        var at = fault.sp
        let end = min(stack.upperBound, fault.sp + 8192)
        while at + 8 <= end, count < found.count {
          let word = UnsafePointer<UInt>(bitPattern: at)!.pointee & codeAddressBits
          at += 8
          var image = Dl_info()
          guard word > 0x1_0000_0000, !stack.contains(word),
            dladdr(UnsafeRawPointer(bitPattern: word), &image) != 0, followsCall(word, in: image)
          else { continue }
          found[count] = UnsafeMutableRawPointer(bitPattern: word)
          count += 1
        }
        backtrace_symbols_fd(found.baseAddress!, Int32(count), fd)
      }
    }

    /// Whether the instruction before `address` is a call (BL, or BLR in any of its forms): only then did a call leave it
    /// on the stack, and a pointer to a type or a function's start did not.
    private func followsCall(_ address: UInt, in image: Dl_info) -> Bool {
      guard address & 3 == 0, address > UInt(bitPattern: image.dli_fbase) else { return false }
      let before = UnsafePointer<UInt32>(bitPattern: address - 4)!.pointee
      return before & 0xFC00_0000 == 0x9400_0000 || before & 0xFEFF_F000 == 0xD63F_0000
    }
  #endif

  private func writeASCII(_ text: StaticString, to fd: Int32) {
    _ = write(fd, text.utf8Start, text.utf8CodeUnitCount)
  }

  /// Writes `<folder>/signal-<epoch>.txt` with stack buffers (`withUnsafeTemporaryAllocation`) and raw syscalls.
  private func writeSignalFile(_ sig: Int32, _ fault: CrashFault) {
    withUnsafeTemporaryAllocation(of: CChar.self, capacity: 1100) { path in
      var n = 0
      crashFolderPath.withUnsafeBufferPointer { folder in
        while n < folder.count, folder[n] != 0 { path[n] = folder[n]; n += 1 }
      }
      n = appendASCII("/signal-", to: path, at: n)
      n = appendDecimal(Int(time(nil)), to: path, at: n)
      n = appendASCII(".txt", to: path, at: n)
      path[n] = 0
      let fd = open(path.baseAddress!, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
      guard fd >= 0 else { return }
      withUnsafeTemporaryAllocation(of: CChar.self, capacity: 32) { head in
        var h = appendASCII("signal ", to: head, at: 0)
        h = appendDecimal(Int(sig), to: head, at: h)
        head[h] = 0x0A
        _ = write(fd, head.baseAddress!, h + 1)
      }
      let top = UInt(bitPattern: pthread_get_stackaddr_np(pthread_self()))
      let stack = (top - UInt(pthread_get_stacksize_np(pthread_self())))...top
      writeFaultLine(fault, stack: stack, to: fd)
      withUnsafeTemporaryAllocation(of: UnsafeMutableRawPointer?.self, capacity: 128) { frames in
        let count = backtrace(frames.baseAddress!, 128)
        backtrace_symbols_fd(frames.baseAddress!, count, fd)
        #if arch(arm64)
          writeASCII("pc and lr:\n", to: fd)
          frames[0] = UnsafeMutableRawPointer(bitPattern: fault.pc)
          frames[1] = UnsafeMutableRawPointer(bitPattern: fault.lr & codeAddressBits)
          backtrace_symbols_fd(frames.baseAddress!, 2, fd)
        #endif
      }
      #if arch(arm64)
        writeStackCode(fault, stack: stack, to: fd)
      #endif
      close(fd)
    }
  }

  /// ASCII from a static string, without allocating.
  private func appendASCII(_ text: StaticString, to buffer: UnsafeMutableBufferPointer<CChar>, at start: Int) -> Int {
    var i = start
    text.withUTF8Buffer { bytes in
      for b in bytes { buffer[i] = CChar(bitPattern: b); i += 1 }
    }
    return i
  }

  private func appendHex(_ value: UInt, to buffer: UnsafeMutableBufferPointer<CChar>, at start: Int) -> Int {
    var i = appendASCII("0x", to: buffer, at: start)
    var shift = UInt.bitWidth - 4
    while shift > 0, value >> shift == 0 { shift -= 4 }
    while shift >= 0 {
      let digit = CChar(truncatingIfNeeded: (value >> shift) & 15)
      buffer[i] = digit < 10 ? 48 + digit : 87 + digit
      i += 1
      shift -= 4
    }
    return i
  }

  private func appendDecimal(_ value: Int, to buffer: UnsafeMutableBufferPointer<CChar>, at start: Int) -> Int {
    var divisor = 1
    while value / divisor >= 10 { divisor *= 10 }
    var i = start
    repeat { buffer[i] = CChar(48 + (value / divisor) % 10); i += 1; divisor /= 10 } while divisor > 0
    return i
  }
#endif
