import Foundation

/// Delivery that `BugKit.start` prepares at launch and starts again on every foreground (CloudKit's).
protocol BugKitStartableDelivery: BugReportDelivery {
  func start() async
  /// bug-4w0: delete what the service confirmed whole and was saved more than `days` ago; returns the count.
  func pruneDelivered(olderThanDays days: Double) async -> Int
}

extension BugKitStartableDelivery {
  func pruneDelivered(olderThanDays days: Double) async -> Int { 0 }
}

#if canImport(CloudKit)
  extension CloudKitReportDelivery: BugKitStartableDelivery {}
#endif

/// The platform-neutral half of `BugKit.start` (bug-buu): the log, crash capture, the prune and cloud delivery with
/// its restarts, in that order, once per process. The iOS half adds the reporter. Internal so host tests drive it with
/// a fake delivery, a fake crash installer and a notification of their own.
final class BugKitLaunch: @unchecked Sendable {
  let log: SessionLog
  let store: BugStore
  let delivery: (any BugKitStartableDelivery)?
  private var observer: NSObjectProtocol?
  private let center: NotificationCenter

  private static let lock = NSLock()
  nonisolated(unsafe) private static var current: BugKitLaunch?  // guarded by `lock`

  private init(
    log: SessionLog, store: BugStore, delivery: (any BugKitStartableDelivery)?, center: NotificationCenter
  ) {
    self.log = log; self.store = store; self.delivery = delivery; self.center = center
  }

  deinit { if let observer { center.removeObserver(observer) } }

  /// The process's launch: the first call sets everything up; a later one returns the first and logs that it did.
  static func launch(
    prefix: String, log given: SessionLog?, logFields: [String: JSONValue], store: BugStore,
    installCrashes: (URL, @escaping BugLogger) -> Void = { CrashReports.shared.install(folder: $0, logger: $1) },
    makeDelivery: ((BugStore, @escaping BugLogger) -> any BugKitStartableDelivery)?,
    foreground: Notification.Name, center: NotificationCenter = .default
  ) -> BugKitLaunch {
    lock.lock()
    defer { lock.unlock() }
    if let current {
      current.log.event("bugkit_start", ["again": true])
      return current
    }
    let logs = store.documents.appendingPathComponent("logs", isDirectory: true)
    var usable = given
    if let given,
      given.url.deletingLastPathComponent().resolvingSymlinksInPath().path
        != logs.resolvingSymlinksInPath().path
    {
      given.event(
        "error",
        [
          "where": "bugkit_start_log", "message": "the log is not in the store's logs folder; opening one there",
          "store": .string(store.documents.path),
        ])
      usable = nil
    }
    let log = usable ?? SessionLog(prefix: prefix, documents: store.documents, fields: logFields)
    let logger = log.logger
    installCrashes(store.documents.appendingPathComponent("crashes", isDirectory: true), logger)
    let pruned = store.pruneLogs(logger: logger)
    let delivery = makeDelivery?(store, logger)
    let launch = BugKitLaunch(log: log, store: store, delivery: delivery, center: center)
    if let delivery {
      let documents = store.documents
      // The opt-in boundary first, then the first pass; the writer also prepares before any save, so a report made
      // before this task runs is still on the right side of the boundary.
      Task {
        do { try await delivery.prepare(documents: documents) } catch {
          logger("error", ["where": "bugkit_start_delivery", "message": .string("\(error)")])
        }
        await delivery.start()
        // Reports iCloud confirmed more than 30 days ago leave the device (bug-4w0); unconfirmed ones stay.
        _ = await delivery.pruneDelivered(olderThanDays: 30)
      }
      launch.observer = center.addObserver(forName: foreground, object: nil, queue: nil) { _ in
        logger("bugkit_delivery_restart", ["reason": "foreground"])
        Task { await delivery.start() }
      }
    }
    log.event(
      "bugkit_start",
      [
        "prefix": .string(prefix), "opened_log": .bool(usable == nil), "crashes": true,
        "logs_pruned": .int(pruned.count),
        "delivery": .bool(delivery != nil),
      ])
    current = launch
    return launch
  }

  /// Host tests only: forget the process's launch.
  static func resetForTests() {
    lock.lock(); current = nil; lock.unlock()
  }
}

#if canImport(UIKit) && os(iOS)
  import UIKit

  /// What `BugKit.start` set up: the launch's log, the reporter to attach with `.bugReporting`, and cloud delivery
  /// when a container was given.
  @MainActor
  @available(iOSApplicationExtension, unavailable)
  public final class BugKitSession {
    public let log: SessionLog
    public let reporter: BugReporter
    public let delivery: CloudKitReportDelivery?
    init(log: SessionLog, reporter: BugReporter, delivery: CloudKitReportDelivery?) {
      self.log = log; self.reporter = reporter; self.delivery = delivery
    }
  }

  @available(iOSApplicationExtension, unavailable)
  public enum BugKit {
    @MainActor private static var session: BugKitSession?

    /// Sets BugKit up at launch in one call (bug-buu): everything lives under `store.documents`. Opens a session log
    /// there (or takes `log`, which must be in `store.documents/logs`; another log gets an `error` line and one is
    /// opened there instead), installs crash capture in `store.documents/crashes`, prunes logs older than 30 days
    /// except reported ones, makes cloud delivery for `cloudKitContainer` and records
    /// its opt-in boundary, makes the reporter, and starts delivery now and again at every foreground. Attach
    /// `session.reporter` with `.bugReporting(_:)`, which also runs the simulator launch hooks once. A second call in
    /// the same process returns the first session.
    ///
    ///     let bugs = BugKit.start(prefix: "app", options: options, cloudKitContainer: "iCloud.com.example.Reports") {
    ///       hooks, log in
    ///       hooks.screen = { model.screenName }
    ///       hooks.microphoneBusy = { model.inCall }
    ///     }
    ///
    /// `configure` gets hooks already wired to the log (`logger`, `sessionLog`, `flushLog`) to add the app's own.
    @MainActor
    public static func start(
      prefix: String, options: BugReporterOptions = BugReporterOptions(), cloudKitContainer: String? = nil,
      log: SessionLog? = nil, logFields: [String: JSONValue] = [:], store: BugStore = BugStore(),
      info: BugAppInfo? = nil,
      configure: (_ hooks: inout BugReporterHooks, _ log: SessionLog) -> Void = { _, _ in }
    ) -> BugKitSession {
      if let session {
        session.log.event("bugkit_start", ["again": true])
        return session
      }
      let launch = BugKitLaunch.launch(
        prefix: prefix, log: log, logFields: logFields, store: store,
        makeDelivery: cloudKitContainer.map { container in
          { store, logger in CloudKitReportDelivery(containerIdentifier: container, store: store, logger: logger) }
        },
        foreground: UIApplication.willEnterForegroundNotification)
      let sessionLog = launch.log
      let delivery = launch.delivery as? CloudKitReportDelivery
      var hooks = BugReporterHooks(
        sessionLog: { sessionLog.position }, logger: sessionLog.logger, flushLog: { sessionLog.flush() })
      configure(&hooks, sessionLog)
      let reporter = BugReporter(hooks: hooks, options: options, store: launch.store, info: info, delivery: delivery)
      let session = BugKitSession(log: sessionLog, reporter: reporter, delivery: delivery)
      self.session = session
      return session
    }
  }
#endif
