//  The Mac app notices that the helper put another build in its place in Applications, says so, and restarts into it
//  (stories 105, 106). When it may is `BugKitMacUpdate`; this reads the state and acts.

#if os(macOS) || targetEnvironment(macCatalyst)
  import Combine
  import SwiftUI

  /// What only the app knows about a restart of itself. Everything has a default; work that must not be interrupted is
  /// marked with `BugKitBusy`.
  @MainActor
  public struct BugKitMacUpdateOptions {
    /// Called when a restart is decided, and again before the app quits: write what isn't on disk yet. It may take its
    /// time. What can't be written must be marked busy instead.
    public var save: () async -> Void = {}
    /// The titles of the screens and dialogs open over the app's first one. Any of them holds a restart by itself, and a
    /// pressed one asks before it loses them.
    public var open: () -> [String] = { [] }
    /// The titles in `open` that a pressed restart needs no question for.
    public var nothingToLose: Set<String> = []
    /// What a pressed restart loses or keeps of the other open screens, after "Open now: Chat."
    public var losingWords = "Anything half-written there may be lost."
    /// Something else that holds a restart by itself, as one word for the log; nil for nothing.
    public var holds: () -> String? = { nil }
    /// The app opens its windows as they were by itself. Without it, an app with several windows, one in the Dock, one
    /// in full screen or none restarts only when pressed. (An app that lives in the menu bar needs no window,
    /// and the Build window doesn't count.)
    public var keepsWindows = false
    /// Brings up a window, for a menu press with none (a Catalyst app can show a question only in one).
    public var showWindow: () -> Void = {}
    /// Writes the session log out, before the app quits.
    public var flushLog: () -> Void = {}
    /// This launch has settings the restarted app may not have, so it never restarts.
    public var testLaunch = false
    /// For a test launch that tries this: see `BugKitMacUpdate.Hook.allowed`.
    public var hook: BugKitMacUpdate.Hook?

    public init() {}
  }

  @MainActor
  public final class BugKitMacUpdater: ObservableObject {
    /// The build in the app's place in Applications; nil when it can't be read.
    @Published public private(set) var inPlace: BugKitMacUpdate.Build?
    @Published private(set) var refusal: String?
    @Published private(set) var problem: BugProblem?
    @Published private(set) var restarting = false
    /// What a restart waits for while the app is busy, for the Build window.
    @Published private(set) var waitLine: String?
    @Published private var closed: String?

    private static let closedKey = "bugkit.mac_update.closed"
    private static let triedKey = "bugkit.mac_update.tried"
    private static let triesKey = "bugkit.mac_update.tries"
    private static let home = "/Applications"

    let logger: BugLogger?
    /// For the tests, which open no window.
    var showBuild: (BugKitMacUpdater) -> Void = { MacBuildWindow.show($0) }
    let options: BugKitMacUpdateOptions
    /// What the Build window says of the build that runs.
    let build: BugKitBuildEntry
    private let running: BugKitMacUpdate.Build?
    /// Whether this copy is the one the helper replaces.
    let isWatching: Bool
    private let readInPlace: () -> BugKitMacUpdate.Build?
    #if targetEnvironment(macCatalyst)
      /// How SwiftUI opens the Build window, from a view of the app's.
      var openWindow: OpenWindowAction?
      /// The app has a `BugKitBuildWindow`.
      var hasBuildWindow = false
    #endif
    private let defaults = UserDefaults.standard
    private let covers = MacRestartCovers()
    private var watch: Task<Void, Never>?
    private var watching: Set<AnyCancellable> = []
    private var busyState: MacBusyState?
    /// Why this copy goes on though the new one was asked for.
    private var quitWaits: String?
    private var hookPressed = false
    private var lastHold: String?

    /// One per app, kept as long as it runs. `build`: the app's own rows and licences for the Build window, the same
    /// value an iPhone app gives its Build row. Make both at launch: the helper may replace the app's files later, and
    /// this build's What's new with them.
    public convenience init(
      logger: BugLogger? = nil, options: BugKitMacUpdateOptions? = nil, build: BugKitBuildEntry? = nil
    ) {
      let watches = Bundle.main.bundleURL.deletingLastPathComponent().path == Self.home || options?.hook != nil
      self.init(
        logger: logger, options: options, build: build, running: BugKitRunningBuild(),
        isWatching: watches, readInPlace: Self.readBundle)
      closed = defaults.string(forKey: Self.closedKey)
      if isWatching { start() }
    }

    init(
      logger: BugLogger? = nil, options: BugKitMacUpdateOptions? = nil, build: BugKitBuildEntry? = nil,
      running: BugKitRunningBuild, isWatching: Bool, readInPlace: @escaping () -> BugKitMacUpdate.Build?
    ) {
      self.logger = logger
      self.options = options ?? BugKitMacUpdateOptions()
      self.build = (build ?? BugKitBuildEntry()).withRunningBuild(running)
      self.running = BugKitMacUpdate.Build(running)
      self.isWatching = isWatching && self.running != nil
      self.readInPlace = readInPlace
    }

    private var idleSeconds: Double { options.hook?.idleSeconds ?? BugKitMacUpdate.idleSeconds }

    /// Looks once a minute, and when the app comes to the front. Only the app in Applications has a home the helper
    /// replaces; a hook has a test launch look at its own bundle, wherever it is, every 5 s when it may restart.
    private func start() {
      busyState = Bundle.main.bundleIdentifier.flatMap { MacBusyState(bundleID: $0) }
      tellHelper()
      NotificationCenter.default.publisher(for: BugKitBusy.changed)
        .sink { [weak self] _ in MainActor.assumeIsolated { self?.tellHelper() } }.store(in: &watching)
      NotificationCenter.default.publisher(for: MacAppKit.becameActive)
        .sink { [weak self] _ in MainActor.assumeIsolated { self?.look() } }.store(in: &watching)
      let every: Duration = options.hook?.restarts == true ? .seconds(5) : .seconds(60)
      watch = Task { [weak self] in
        while !Task.isCancelled {
          self?.look()
          try? await Task.sleep(for: every)
        }
      }
    }

    /// The helper puts nothing in this app's place while it is busy.
    private func tellHelper() {
      busyState?.isBusy = BugKitBusy.shared.isBusy
      waitLine = BugKitBusy.shared.reasons.first.map { BugKitMacUpdate.Blocker.busy($0).refusal }
    }

    private func log(_ fields: [String: JSONValue]) { logger?("mac_update", fields) }

    private static func readBundle() -> BugKitMacUpdate.Build? {
      let app = Bundle.main.bundleURL
      // Read from the disk each time: `Bundle` keeps what it read at launch.
      return (try? Data(contentsOf: app.appendingPathComponent("Contents/Info.plist")))
        .flatMap { BugKitMacUpdate.Build(plist: $0, untested: MacUntestedMark.isSet(on: app)) }
    }

    private func refresh(_ running: BugKitMacUpdate.Build) -> BugKitMacUpdate.Build? {
      guard isWatching else { return nil }
      let found = readInPlace()
      if found != inPlace {
        inPlace = found
        refusal = nil
        problem = nil
        log([
          "action": "in_place", "build": .string(found?.label ?? "unreadable"), "sha": .string(found?.commit ?? ""),
          "is": .string(found.map { BugKitMacUpdate.compare(running: running, inPlace: $0).rawValue } ?? ""),
          "untested": .bool(found?.untested ?? false),
        ])
      }
      return found
    }

    func look() {
      guard let running, !restarting, let found = refresh(running) else { return }
      let compared = BugKitMacUpdate.compare(running: running, inPlace: found)
      guard compared != .same else { return }
      if options.hook == .press, !hookPressed {
        hookPressed = true
        return press(from: .banner, offeredKey: found.key)
      }
      let now = now(found)
      let hold = BugKitMacUpdate.hold(compared, now, idleSeconds: idleSeconds)
      if hold != lastHold {
        lastHold = hold
        log(["action": "hold", "why": .string(hold ?? ""), "place": .string(now.place.rawValue)])
      }
      if hold == nil { restart(into: found, as: now.place, from: .idle) }
    }

    /// A problem shows it again after it was closed.
    var banner: BugKitMacUpdate.Words? {
      running.flatMap { BugKitMacUpdate.banner(running: $0, inPlace: inPlace, closed: problem == nil ? closed : nil) }
    }

    /// "Restart to Update…", for a menu; it stays after the banner is closed. Nil when there is nothing to restart into.
    @available(*, deprecated, message: "Each app has one Build entry: BugKitBuildMenuItem or buildMenuItem()")
    public var menuTitle: String? {
      guard let running, let inPlace else { return nil }
      return BugKitMacUpdate.words(running: running, inPlace: inPlace)?.menu
    }

    /// "Build 412", or "Build 412 · 415 is ready": the words of the app's Build entry.
    var entryLine: String { BugKitMacUpdate.entry(running: build.running, inPlace: inPlace) }

    var newerBuild: BugKitMacUpdate.Build? { BugKitMacUpdate.newer(running: running, inPlace: inPlace) }

    /// Opens the Build window, or brings it to the front.
    func openBuild() { showBuild(self) }

    /// The Build window's words, by the iPhone page's rules: what the build in place adds while it is newer.
    var page: BugKitBuildPage {
      var waiting: CockpitBuild?
      if let inPlace = newerBuild {
        waiting = CockpitBuild(
          name: inPlace.label, build: inPlace.number.map(String.init), sha: inPlace.commit, changes: feedInPlace())
      }
      return BugKitBuildPage(build, remembered: waiting)
    }

    /// What the Build window says first.
    enum Status: Equatable {
      case ready(BugKitMacUpdate.Words)
      case upToDate, unreadable
      /// The reason this copy doesn't update itself.
      case fixed(String)
    }

    var status: Status {
      guard let running else { return .fixed("This build names no number or commit, so it can't tell what is newer.") }
      guard isWatching else { return .fixed("Only the copy in Applications updates itself.") }
      guard let inPlace else { return .unreadable }
      return BugKitMacUpdate.words(running: running, inPlace: inPlace).map(Status.ready) ?? .upToDate
    }

    func close() {
      guard let inPlace else { return }
      problem = nil
      closed = inPlace.key
      defaults.set(closed, forKey: Self.closedKey)
      log(["action": "close", "build": .string(inPlace.label)])
    }

    /// What's new in the build in place, not the one that runs.
    func feedInPlace() -> WhatsNewFeed? {
      guard let key = inPlace?.key, readInPlace()?.key == key else { return nil }
      let feed = WhatsNewFeed.decode(
        try? Data(contentsOf: Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/whats-new.json")))
      return readInPlace()?.key == key ? feed : nil
    }

    enum Source: String { case banner, menu, build, idle }

    /// The menu's *Restart to Update…*.
    @available(*, deprecated, message: "Each app has one Build entry: BugKitBuildMenuItem or buildMenuItem()")
    public func pressMenu() {
      guard let key = inPlace?.key else { return }
      press(from: .menu, offeredKey: key)
    }

    func press(from source: Source, offeredKey: String) {
      if restarting {
        if let quitWaits { refuse(quitWaits, from: source) }
        return
      }
      guard let running, let inPlace = refresh(running), inPlace.key == offeredKey,
        BugKitMacUpdate.compare(running: running, inPlace: inPlace) != .same
      else { return }
      refusal = nil
      switch BugKitMacUpdate.press(now(inPlace), keeping: options.nothingToLose) {
      case .restart: restart(into: inPlace, as: placeNow, from: source, keeping: options.nothingToLose)
      case .ask(let losing):
        MacUpdateDialogs.ask(
          "Restart the app?", "Open now: \(losing.joined(separator: ", ")). \(options.losingWords)",
          showWindow: options.showWindow
        ) { [weak self] in
          guard let self else { return }
          restart(into: inPlace, as: placeNow, from: source, keeping: options.nothingToLose.union(losing))
        }
      case .refuse(let why): refuse(why, from: source)
      }
    }

    private func refuse(_ why: String, from source: Source) {
      refusal = why
      log(["action": "refused", "why": .string(why), "from": .string(source.rawValue)])
      // The menu's press may come with no banner in sight.
      if source == .menu { MacUpdateDialogs.ask("Not now", why, showWindow: options.showWindow, restart: nil) }
    }

    /// Where a pressed restart comes back: as the app sits, in front when that can't be told or kept.
    private var placeNow: BugKitMacUpdate.Place {
      let place = MacAppKit.place(keepsWindows: options.keepsWindows)
      return place == .unreturnable ? .front : place
    }

    private func now(_ build: BugKitMacUpdate.Build, tried: Int? = nil) -> BugKitMacUpdate.Now {
      var open = options.open()
      if open.isEmpty, MacUpdateDialogs.isOpen { open.append("a dialog") }
      return BugKitMacUpdate.Now(
        idle: MacAppKit.idleSeconds, place: MacAppKit.place(keepsWindows: options.keepsWindows),
        busy: BugKitBusy.shared.reasons, open: open, holds: options.holds(),
        testLaunch: options.testLaunch && options.hook?.restarts != true || options.hook == .look,
        tried: tried ?? tries(of: build))
    }

    private func tries(of build: BugKitMacUpdate.Build) -> Int {
      defaults.string(forKey: Self.triedKey) == build.key ? defaults.integer(forKey: Self.triesKey) : 0
    }

    private func cover(_ on: Bool) {
      var fields: [String: JSONValue] = ["action": "cover", "on": .bool(on)]
      if on {
        fields["input_off"] = .bool(covers.show())
        fields["windows"] = .int(covers.count)
      } else {
        covers.hide()
      }
      log(fields)
    }

    private func wait(_ why: BugKitMacUpdate.Wait, for build: BugKitMacUpdate.Build) {
      let words: String
      let reason: String
      switch why {
      case .opening:
        words = "\(build.label) hasn't opened yet. This one stays until it has."
        reason = "opening"
      case .blocked(let blocker):
        words = "\(build.label) is open. This one quits once \(blocker.ending)."
        switch blocker {
        case .busy(let busy): reason = busy.rawValue
        case .open: reason = "open"
        }
      }
      quitWaits = words
      refusal = words
      log(["action": "quit_waits", "why": .string(reason)])
    }

    /// `keeping`: the open screens with nothing to lose, and those the person agreed to lose.
    private func restart(
      into build: BugKitMacUpdate.Build, as place: BugKitMacUpdate.Place, from source: Source,
      keeping: Set<String> = []
    ) {
      guard !restarting else { return }
      restarting = true
      problem = nil
      refusal = nil
      let tries = tries(of: build)
      log([
        "action": "restart", "into": .string(build.label), "place": .string(place.rawValue),
        "from": .string(source.rawValue), "tries": .int(tries + 1),
      ])
      Task {
        var opened: BugKitMacUpdate.Opened<NSError>?
        let end = await BugKitMacUpdate.restart(
          idleSeconds: source == .idle ? idleSeconds : nil, keeping: keeping,
          pause: { try? await Task.sleep(for: $0) },
          now: { self.now(build, tried: tries) },
          cover: { self.cover($0) },
          save: { await self.options.save() },
          open: {
            self.defaults.set(build.key, forKey: Self.triedKey)
            self.defaults.set(tries + 1, forKey: Self.triesKey)
            self.options.flushLog()
            MacAppKit.open(Bundle.main.bundleURL, as: place) { error in
              if let error { opened = .failed(error) } else { opened = .open }
            }
          },
          opened: { opened },
          stillInPlace: { self.readInPlace()?.key == build.key },
          waits: { self.wait($0, for: build) },
          quit: {
            self.log(["action": "quit", "into": .string(build.label)])
            self.options.flushLog()
            MacAppKit.quit()
          })
        switch end {
        case .quit: return
        case .held(let why):
          restarting = false
          if let why { refuse(why, from: source) }
          if self.readInPlace()?.key != build.key { look() }
        case .failed(let error):
          restarting = false
          quitWaits = nil
          refusal = nil
          failed(error, build: build, source: source, tries: tries + 1)
        }
      }
    }

    private func failed(_ error: NSError, build: BugKitMacUpdate.Build, source: Source, tries: Int) {
      let problem = BugProblem(
        message: "\(build.label) would not open, so this one stays open.", context: "BugKitMacUpdater.restart",
        build: self.build.running.buildLine,
        extra: [
          "into": .string(build.label), "sha": .string(build.commit), "from": .string(source.rawValue),
          "error": .string("\(error)"), "tries": .int(tries),
        ])
      logger?("error", problem.fields)
      self.problem = problem
      if source == .menu { MacUpdateDialogs.show(problem, logger: logger, showWindow: options.showWindow) }
    }
  }
#endif
