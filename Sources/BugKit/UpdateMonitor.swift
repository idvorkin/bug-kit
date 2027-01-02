//  The automatic update check (stories 036, 037; spec docs/superpowers/specs/2026-12-14-automatic-update-check-design.md):
//  on launch and each return to the foreground, at most every 30 minutes, the app reads the Cockpit's build list
//  (story 035's `BugKitUpdates.check`) and remembers the newest build it may offer. The banner (`.bugKitUpdates(…)`,
//  UpdatesBanner.swift) shows it until the person installs it or closes it. Foundation only, so the throttle, the
//  offer rule and dismissal are tested on the host. Nothing is offered or asked while the app is busy (`BugKitBusy`, story
//  103), and iOS's install question may open by itself once per build (story 104). An app's caution comes first, and its
//  later choice holds everything back for a while (story 110).

import Foundation

/// What started a check, for the log.
public enum BugKitUpdateTrigger: String, Sendable {
  case launch, foreground, background
  /// The app's Build row came on screen.
  case entry
}

extension BugKitUpdates {
  /// The least time between two automatic checks, whatever the last one's outcome.
  public static let checkInterval: TimeInterval = 30 * 60

  /// How soon after the app is opened iOS's install question may open by itself (story 104). An answer that takes
  /// longer waits for the next time the app is opened, so the question never lands on someone already at work.
  public static let questionWindow: TimeInterval = 10

  /// The builds newer than `running`, newest first: the one rule for the banner, Updates and the app's Build entry
  /// (stories 035, 036). A listed build of this app with an install link and a commit that isn't this build's:
  /// - when its build number and this build's are both whole numbers, only one whose number is higher;
  /// - otherwise, only one listed before this build's own commit.
  /// A build with the same or a lower number never counts, so a re-published older build (which sorts first) or a
  /// build installed by cable ahead of the Cockpit has nothing newer.
  public static func newer(than running: BugKitRunningBuild, in index: CockpitBuildIndex) -> [CockpitBuild] {
    let listed = builds(for: running, in: index)
    let position = listed.firstIndex { sameCommit(commit(of: $0), running.commit) }
    return listed.enumerated().filter { offset, build in
      guard isOfferable(build, running: running) else { return false }
      if buildNumber(running.build) != nil, buildNumber(build.build) != nil { return true }
      return position.map { offset < $0 } ?? false
    }.map(\.element)
  }

  /// The build the banner may offer (story 036): the newest of `newer(than:in:)`, or nil.
  public static func offer(running: BugKitRunningBuild, index: CockpitBuildIndex) -> CockpitBuild? {
    newer(than: running, in: index).first
  }

  /// A build may be offered to `running` at all: it installs over the air, names a commit that isn't this build's,
  /// and, when both build numbers are whole numbers, has the higher one.
  static func isOfferable(_ build: CockpitBuild, running: BugKitRunningBuild) -> Bool {
    // bug-0fb: main's only, also for an offer remembered by an older build (before bug-e2b's filter).
    guard build.isMain, build.installURL != nil, let sha = commit(of: build), !sameCommit(sha, running.commit) else {
      return false
    }
    if let mine = buildNumber(running.build), let theirs = buildNumber(build.build) { return theirs > mine }
    return true
  }

  /// The Cockpit lists builds of this app, but none of main's (bug-0fb): Updates says so rather than "no builds".
  public static func onlyBranchBuilds(running: BugKitRunningBuild, index: CockpitBuildIndex) -> Bool {
    let mine = index.builds.filter { $0.bundleID == running.bundleID }
    return !mine.isEmpty && !mine.contains(where: \.isMain)
  }

  /// This build is one the Cockpit lists as a branch's (bug-0fb), so Updates names it a branch build rather than
  /// "not on the Cockpit".
  public static func isBranchBuild(running: BugKitRunningBuild, index: CockpitBuildIndex) -> Bool {
    index.builds.contains { build in
      build.bundleID == running.bundleID && !build.isMain && sameCommit(commit(of: build), running.commit)
    }
  }

  /// Whether `build` is known to be older than `running`, so that installing it goes back: by build number, or else
  /// listed after this build's own commit.
  static func isOlder(_ build: CockpitBuild, than running: BugKitRunningBuild, in index: CockpitBuildIndex) -> Bool {
    if let mine = buildNumber(running.build), let theirs = buildNumber(build.build) { return theirs < mine }
    let listed = builds(for: running, in: index)
    guard let own = listed.firstIndex(where: { sameCommit(commit(of: $0), running.commit) }),
      let other = listed.firstIndex(of: build)
    else { return false }
    return other > own
  }

  /// Whether build numbers alone say that nothing listed is newer, also for a build the Cockpit doesn't list.
  static func comparesByNumber(_ running: BugKitRunningBuild, in index: CockpitBuildIndex) -> Bool {
    buildNumber(running.build) != nil
      && builds(for: running, in: index).allSatisfy { $0.installURL == nil || buildNumber($0.build) != nil }
  }

  /// What a build's button says: "Go back to 5204" for an older one.
  static func installTitle(_ build: CockpitBuild, older: Bool, otherwise title: String) -> String {
    older ? "Go back to \(shortName(build))" : title
  }

  /// A build number that can be compared: a whole number other than 1, the Xcode template's placeholder that an
  /// unstamped build keeps (`scripts/stamp-build-number.sh`), which says nothing about its age.
  static func buildNumber(_ text: String?) -> Int? {
    guard let text, let number = Int(text.trimmingCharacters(in: .whitespaces)), number > 1 else { return nil }
    return number
  }

  /// "Build 5204" — the banner's and the notification's name for a build.
  public static func label(_ build: CockpitBuild) -> String { "Build \(shortName(build))" }

  private static func shortName(_ build: CockpitBuild) -> String {
    if let number = build.build, !number.isEmpty { return number }
    if let version = build.version, !version.isEmpty { return version }
    return build.name
  }

  /// The words of an app's Build entry (story 035): "Build 412", or "Build 412 · 415 is ready" while `newest` waits
  /// (`BugKitUpdateMonitor.newest`). A build that names no number goes by its commit.
  public static func entryLine(running: BugKitRunningBuild, newest: CockpitBuild?) -> String {
    let number = running.build == "?" || running.build.isEmpty ? running.shortCommit ?? "unknown" : running.build
    return "Build \(number)" + (newest.map { " · \(shortName($0)) is ready" } ?? "")
  }

  /// "Build 5204 is ready": the banner's first line and the title of a caution's dialog.
  static func readyLine(_ build: CockpitBuild) -> String { "\(label(build)) is ready" }
}

/// When the app was last opened, for the install question (story 104): launched, or brought back from the background.
/// One for the whole app (`shared`, UpdatesBanner.swift): a window that opens, closes or goes to the background while
/// another is in use doesn't open the app, nor does coming back from Control Center, a system alert or iOS's own question.
@MainActor
final class BugKitOpening {
  private var opened: Date?

  /// A window came to the front or left it. Returns when the app was opened, or nil for a window that isn't in front,
  /// where iOS would show no question. The first window in front after `leave` is the app being opened.
  func window(inFront: Bool, now: Date = Date()) -> Date? {
    guard inFront else { return nil }
    let at = opened ?? now
    opened = at
    return at
  }

  /// The whole app went to the background.
  func leave() { opened = nil }

  /// The opening a caution's dialog was shown for (story 110).
  private var cautioned: Date?
  /// The window that showed a caution's dialog last, and how to close it there.
  private var dialog: (window: AnyObject, close: @MainActor () -> Bool)?

  /// Whether `window` may show a caution's dialog: once per opening, so two windows that come back together don't both
  /// ask. A dialog that another window still has open from an earlier opening is closed first, and when it can't close,
  /// this opening shows none. `close` closes the dialog of `window` unanswered and returns whether none is left open.
  func takeCaution(for window: AnyObject, close: @escaping @MainActor () -> Bool) -> Bool {
    guard let opened, cautioned != opened else { return false }
    cautioned = opened
    if let dialog, dialog.window !== window, !dialog.close() { return false }
    dialog = (window, close)
    return true
  }

  /// The dialog closed without an answer, so it may open again in this opening.
  func returnCaution() { cautioned = nil }
}

/// The automatic check's state and steps, shared by every window of the app through `defaults` (stories 036, 037).
/// The SwiftUI banner drives it; tests drive it with a stub `load`, a clock and a private `UserDefaults`.
@MainActor
public final class BugKitUpdateMonitor {
  public let cockpit: URL?
  public let running: BugKitRunningBuild
  private let logger: BugLogger?
  private let load: @Sendable (URL) async throws -> Data
  private let defaults: UserDefaults
  private let now: () -> Date
  private let interval: TimeInterval
  private let busy: BugKitBusy

  /// Posted (on the main actor) when the Cockpit answers, a banner is closed or a caution's wait changes, so every
  /// window's banner, Build row and open page follow.
  public static let changed = Notification.Name("BugKitUpdateMonitorChanged")

  struct Source: Codable, Hashable {
    let cockpit: URL?
    let bundleID: String
  }

  struct Cache: Codable {
    struct Answer: Codable {
      let confirmed: Date
      let commit: String?
      let number: String
      let offer: CockpitBuild?
    }

    let source: Source
    var lastCheck: Date?
    var answer: Answer?
  }

  static let cacheKey = "bugkit.updates.cache"
  private final class Reads {
    var next = 0
    var lastWriter = 0
    var latest: [Source: (order: Int, index: CockpitBuildIndex)] = [:]
    var automatic: [Source: Int] = [:]
  }

  private static let stores = NSMapTable<UserDefaults, Reads>.weakToStrongObjects()

  private var reads: Reads {
    if let shared = Self.stores.object(forKey: defaults) { return shared }
    let shared = Reads()
    Self.stores.setObject(shared, forKey: defaults)
    return shared
  }

  var source: Source { Source(cockpit: cockpit, bundleID: running.bundleID) }

  private var stored: Cache? {
    guard let data = defaults.data(forKey: Self.cacheKey) else { return nil }
    return try? JSONDecoder().decode(Cache.self, from: data)
  }

  private var cache: Cache {
    guard let stored, stored.source == source else { return Cache(source: source) }
    return stored
  }

  private func save(_ cache: Cache) {
    defaults.set(try? JSONEncoder().encode(cache), forKey: Self.cacheKey)
  }

  static let dismissedKey = "bugkit.updates.dismissedCommit"
  static let announcedKey = "bugkit.updates.announcedCommit"
  /// The commits iOS's question was opened for, newest last.
  static let askedKey = "bugkit.updates.askedCommits"
  /// When the person chose a caution's later choice (story 110); removed when the app says the wait is over.
  nonisolated static let waitKey = "bugkit.updates.waitsSince"

  public init(
    cockpit: URL?, running: BugKitRunningBuild = BugKitRunningBuild(), logger: BugLogger? = nil,
    load: @escaping @Sendable (URL) async throws -> Data = BugKitUpdates.urlSessionLoad,
    defaults: UserDefaults = .standard, now: @escaping () -> Date = Date.init,
    interval: TimeInterval = BugKitUpdates.checkInterval, busy: BugKitBusy = .shared
  ) {
    self.cockpit = cockpit; self.running = running; self.logger = logger; self.load = load
    self.defaults = defaults; self.now = now; self.interval = interval; self.busy = busy
  }

  /// The build the banner shows now: `offer`, but nothing while the app is busy or the person put installing off.
  public var banner: CockpitBuild? { busy.isBusy || isWaiting ? nil : offer }

  /// Story 110: the person chose a caution's later choice today, and the app hasn't said since that the wait is over.
  var isWaiting: Bool {
    guard let since = defaults.object(forKey: Self.waitKey) as? Date else { return false }
    return Calendar.current.isDate(since, inSameDayAs: now())
  }

  /// The newest build the last answered check found, while it is still newer than this build. Closing the banner, a
  /// busy app and a caution's later choice leave it: they hold back the offer, not the fact.
  public var newest: CockpitBuild? {
    guard cockpit != nil, let answer = cache.answer, let build = answer.offer,
      build.bundleID == running.bundleID, BugKitUpdates.isOfferable(build, running: running)
    else { return nil }
    if answer.commit == running.commit, answer.number == running.build { return build }
    guard let mine = BugKitUpdates.buildNumber(running.build), let theirs = BugKitUpdates.buildNumber(build.build),
      theirs > mine
    else { return nil }
    return build
  }

  /// The build to offer: `newest`, unless its banner was closed.
  public var offer: CockpitBuild? { newest.flatMap { isDismissed($0) ? nil : $0 } }

  /// Whether a check is due: the app names a Cockpit and none ran in the last `interval` (or the clock went back).
  public var isDue: Bool {
    guard cockpit != nil else { return false }
    guard let last = cache.lastCheck else { return true }
    let since = now().timeIntervalSince(last)
    return since >= interval || since < 0
  }

  /// Check the Cockpit if due; otherwise do nothing. Returns the offer to show afterwards. A failed check counts
  /// toward the interval and leaves the remembered offer alone; a cancelled one doesn't count.
  @discardableResult
  public func checkIfDue(_ trigger: BugKitUpdateTrigger) async -> CockpitBuild? {
    guard isDue else { return offer }
    guard let outcome = await check(automatic: true) else { return offer }
    var fields: [String: JSONValue] = [
      "action": .string("auto_check"), "trigger": .string(trigger.rawValue), "build": .string(running.buildLine),
    ]
    switch outcome {
    case .success(let index):
      fields.merge(Self.fields(BugKitUpdates.status(running: running, index: index)), uniquingKeysWith: { $1 })
      if let found = newest {
        fields["offer"] = .string(found.name)
        fields["dismissed"] = .bool(isDismissed(found))
      }
    case .failure(let failure):
      // The error Updates shows, in the session log: a background check never shows one on screen. The log keeps the
      // name Cockpit.
      let problem = failure.problem(build: running.buildLine)
      fields["status"] = .string("unreachable")
      fields["error"] = .string("Can't reach the Cockpit")
      fields["context"] = .string(problem.context)
      fields["reason"] = .string(failure.reason)
      if let url = failure.url { fields["url"] = .string(url) }
    }
    logger?("updates", fields)
    return offer
  }

  /// The page and automatic checks share the order in which reads started, even across windows.
  func check(automatic: Bool = false) async -> Result<CockpitBuildIndex, BugKitUpdatesFailure>? {
    let reads = reads
    reads.next += 1
    let order = reads.next
    if automatic {
      reads.automatic[source] = order
      reads.lastWriter = order
      var current = cache
      current.lastCheck = now()
      save(current)
    }
    let outcome = await BugKitUpdates.fetchIndex(cockpit: cockpit, running: running, load: load)
    if Task.isCancelled {
      if automatic, reads.automatic[source] == order, var current = stored, current.source == source {
        current.lastCheck = nil
        save(current)
      }
      return nil
    }
    if let latest = reads.latest[source], latest.order > order {
      return automatic ? nil : .success(latest.index)
    }
    if case .success(let index) = outcome {
      reads.latest[source] = (order, index)
      if order >= reads.lastWriter || stored?.source == source {
        reads.lastWriter = max(reads.lastWriter, order)
        var current = cache
        current.answer = Cache.Answer(
          confirmed: now(), commit: running.commit, number: running.build,
          offer: BugKitUpdates.offer(running: running, index: index))
        save(current)
      }
      NotificationCenter.default.post(name: Self.changed, object: self)
    }
    return outcome
  }

  func index(from notification: Notification) -> CockpitBuildIndex? {
    guard let sender = notification.object as? BugKitUpdateMonitor, sender.defaults === defaults,
      sender.source == source
    else { return nil }
    return reads.latest[source]?.index
  }

  /// Close the banner for this build only; a later build shows again.
  public func dismiss() {
    guard let build = offer, let sha = BugKitUpdates.commit(of: build) else { return }
    defaults.set(sha, forKey: Self.dismissedKey)
    logger?("updates", ["action": .string("dismiss_update"), "offer": .string(build.name)])
    NotificationCenter.default.post(name: Self.changed, object: nil)
  }

  /// Story 104: the build to open iOS's install question for now, or nil. At most once per build, only within
  /// `questionWindow` of `openedAt`, never while the app is busy, and only for an offer a check confirmed in the last
  /// `interval`: a remembered one may have been taken back since. Marks it asked. A busy app is refused for
  /// now: call it again when `BugKitBusy.changed` comes and nothing is busy.
  public func takeQuestion(openedAt: Date?) -> CockpitBuild? {
    guard let build = nextQuestion(openedAt: openedAt) else { return nil }
    markAsked(build)
    log("ask_install", build)
    return build
  }

  /// The build to ask about now, by `takeQuestion`'s rules and never during a wait. Not marked asked: a caution's
  /// dialog (story 110) can be closed without an answer, and the next opening then asks again.
  func nextQuestion(openedAt: Date?) -> CockpitBuild? {
    guard !isWaiting, let openedAt, let build = offer, let sha = BugKitUpdates.commit(of: build), !wasAsked(sha)
    else { return nil }
    guard let confirmed = cache.answer?.confirmed,
      (0..<interval).contains(now().timeIntervalSince(confirmed)),
      (0...BugKitUpdates.questionWindow).contains(now().timeIntervalSince(openedAt))
    else { return nil }
    let reasons = busy.reasons
    guard reasons.isEmpty else {
      logger?(
        "updates",
        [
          "action": .string("ask_install_waits"), "offer": .string(build.name),
          "busy": .array(reasons.map { .string($0.rawValue) }),
        ])
      return nil
    }
    return build
  }

  /// Story 110: the person chose a caution's later choice. Nothing is offered, asked or announced, newer builds
  /// included, until the app says the wait is over (`BugKitUpdates.endInstallWait`) or the next calendar day begins.
  func installLater(_ build: CockpitBuild) {
    defaults.set(now(), forKey: Self.waitKey)
    // After the wait the next opening asks, whatever was asked about before it.
    defaults.removeObject(forKey: Self.askedKey)
    log("install_later", build)
    NotificationCenter.default.post(name: Self.changed, object: nil)
  }

  /// iOS's question is open for `build`, or was: it doesn't open by itself for that build again. Also for a tap on
  /// Install, except during a wait (story 110): Updates still installs then, and the opening after the wait still asks.
  public func markAsked(_ build: CockpitBuild) {
    guard !isWaiting, let sha = BugKitUpdates.commit(of: build), !wasAsked(sha) else { return }
    // Several, since an offer can go back to an earlier build when a newer one is taken back.
    defaults.set(Array(((defaults.stringArray(forKey: Self.askedKey) ?? []) + [sha]).suffix(20)), forKey: Self.askedKey)
  }

  private func wasAsked(_ sha: String) -> Bool {
    (defaults.stringArray(forKey: Self.askedKey) ?? []).contains { BugKitUpdates.sameCommit($0, sha) }
  }

  /// Story 037: check if due, then return the offer to announce in a notification, once per build (never a dismissed
  /// one, and none while the app is busy or a caution's wait lasts: a later check announces it). Marks it announced.
  public func backgroundCheck() async -> CockpitBuild? {
    await checkIfDue(.background)
    guard let build = banner, let sha = BugKitUpdates.commit(of: build) else { return nil }
    if let announced = defaults.string(forKey: Self.announcedKey), BugKitUpdates.sameCommit(announced, sha) {
      return nil
    }
    defaults.set(sha, forKey: Self.announcedKey)
    logger?("updates", ["action": .string("announce_update"), "offer": .string(build.name)])
    return build
  }

  /// Log a banner action ("show_update", "open_whats_new", "install_update").
  public func log(_ action: String, _ build: CockpitBuild) {
    logger?("updates", ["action": .string(action), "offer": .string(build.name)])
  }

  private func isDismissed(_ build: CockpitBuild) -> Bool {
    guard let dismissed = defaults.string(forKey: Self.dismissedKey) else { return false }
    return BugKitUpdates.sameCommit(dismissed, BugKitUpdates.commit(of: build))
  }

  static func fields(_ status: BugKitUpdateStatus) -> [String: JSONValue] {
    switch status {
    case .upToDate: return ["status": .string("up_to_date")]
    case .behind(let newer): return ["status": .string("behind"), "behind": .int(newer.count)]
    case .notListed: return ["status": .string("not_listed")]
    case .cantCompare: return ["status": .string("cant_compare")]
    case .noBuilds: return ["status": .string("no_builds")]
    }
  }
}
