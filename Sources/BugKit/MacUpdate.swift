//  A Mac app that updates itself (stories 105 to 107; from Context Grabber's stories 6005 to 6017). The helper
//  (scripts/mac-update.sh) puts a newer build in the app's place in Applications while the old one runs. These are the
//  rules, pure: whether the build in place is another one, what the banner says, when the app may restart by itself,
//  what *Restart to update* does, and the restart's steps on a clock of the caller's.

import Foundation

public enum BugKitMacUpdate {
  /// A build as its Info.plist names it.
  public struct Build: Equatable, Sendable {
    /// Nil for Xcode's placeholder 1, which says nothing about age.
    public var number: Int?
    /// With "-dirty" when the plist says so.
    public var commit: String
    /// A hotfix, sent out before its full test round.
    public var untested: Bool

    public init(number: Int?, commit: String, untested: Bool = false) {
      self.number = number
      self.commit = commit
      self.untested = untested
    }

    /// Nil when it names neither a number nor a commit: nothing is known, so nothing is offered.
    public init?(info: [String: Any], untested: Bool = false) {
      self.init(BugKitRunningBuild(infoDictionary: info), untested: untested)
    }

    init?(_ read: BugKitRunningBuild, untested: Bool = false) {
      let number = BugKitUpdates.buildNumber(read.build)
      if number == nil, read.commit == nil { return nil }
      self.init(
        number: number, commit: read.commit.map { $0 + (read.dirty ? "-dirty" : "") } ?? "", untested: untested)
    }

    public init?(plist: Data, untested: Bool = false) {
      guard let info = try? PropertyListSerialization.propertyList(from: plist, format: nil) as? [String: Any]
      else { return nil }
      self.init(info: info, untested: untested)
    }

    public var label: String { number.map { "Build \($0)" } ?? "Build \(commit.prefix(8))" }

    /// What a closed banner and an attempt are remembered by.
    public var key: String { "\(number ?? 0) \(commit)" }
  }

  /// The build in place, against the one that runs.
  public enum InPlace: String, Equatable, Sendable {
    case same, newer, older
    /// Another commit whose number doesn't say which is newer.
    case other
  }

  public static func compare(running: Build, inPlace: Build) -> InPlace {
    if running.key == inPlace.key { return .same }
    guard let mine = running.number, let theirs = inPlace.number, mine != theirs else {
      return running.commit == inPlace.commit ? .same : .other
    }
    return theirs > mine ? .newer : .older
  }

  public struct Words: Equatable, Sendable {
    public var title: String
    public var button: String
    public var menu: String
  }

  /// The banner's and the menu's words; nil when the build in place is the one that runs.
  public static func words(running: Build, inPlace: Build) -> Words? {
    let label = inPlace.label + (inPlace.untested ? ", not fully tested," : "")
    let after = inPlace.untested ? "" : ","
    switch compare(running: running, inPlace: inPlace) {
    case .same: return nil
    case .newer: return Words(title: "\(label) is ready", button: "Restart to update", menu: "Restart to Update…")
    case .older:
      return Words(
        title: "\(label)\(after) an older one, is in place",
        button: "Go back to \(inPlace.label.dropFirst("Build ".count))",
        menu: "Restart into \(inPlace.label)…")
    case .other:
      return Words(
        title: "\(label)\(after) another one, is in place", button: "Restart", menu: "Restart into \(inPlace.label)…")
    }
  }

  /// `closed`: the key of the build whose banner was closed. The menu's item stays.
  public static func banner(running: Build, inPlace: Build?, closed: String?) -> Words? {
    guard let inPlace, inPlace.key != closed else { return nil }
    return words(running: running, inPlace: inPlace)
  }

  static func newer(running: Build?, inPlace: Build?) -> Build? {
    guard let running, let inPlace, compare(running: running, inPlace: inPlace) == .newer else { return nil }
    return inPlace
  }

  /// The words of the app's Build entry: "Build 412", or "Build 412 · 415 is ready" while a newer build is in place.
  static func entry(running: BugKitRunningBuild, inPlace: Build?) -> String {
    let own = BugKitUpdates.entryLine(running: running, newest: nil)
    guard let current = Build(running), let ready = newer(running: current, inPlace: inPlace),
      let words = words(running: current, inPlace: ready)
    else { return own }
    return "\(own) · \(words.title.dropFirst("Build ".count))"
  }

  /// What a test launch may do with its own bundle, wherever that is.
  public enum Hook: Equatable, Sendable {
    /// `look`: it looks, and never restarts.
    case look
    /// `restart:<seconds>`: it restarts by itself once the Mac is idle that long.
    case restart(idle: Double)
    /// `press`: it presses *Restart to update* once, when another build is first seen.
    case press

    public init?(_ text: String) {
      let parts = text.split(separator: ":", omittingEmptySubsequences: false)
      switch (parts.first, parts.count) {
      case ("look", 1): self = .look
      case ("press", 1): self = .press
      case ("restart", 2):
        guard let idle = Double(parts[1]), idle.isFinite, idle >= 0 else { return nil }
        self = .restart(idle: idle)
      default: return nil
      }
    }

    /// The hook this launch may use. The copy a restart opens may lack the launch's settings, so only a debug copy
    /// under another bundle id than the real app's (`realBundleID`) may restart.
    public static func allowed(_ text: String?, bundleID: String?, realBundleID: String, debug: Bool) -> Hook? {
      guard let hook = text.flatMap(Hook.init) else { return nil }
      if hook == .look { return hook }
      return debug && bundleID != nil && bundleID != realBundleID ? hook : nil
    }

    public var restarts: Bool { self != .look }

    public var idleSeconds: Double {
      if case .restart(let idle) = self { return idle }
      return BugKitMacUpdate.idleSeconds
    }
  }

  /// How long nobody has touched the Mac before the app restarts by itself.
  public static let idleSeconds: Double = 10 * 60
  /// A build that didn't open is tried again by itself this many times at most, then only by hand.
  public static let tries = 3

  /// How the app sits on the Mac.
  public enum Place: String, Equatable, Sendable {
    case hidden, behind, front
    /// No window, in the Dock, full screen, on another desktop, more than one window, or not known: a restart can't
    /// bring it back as it was.
    case unreturnable
  }

  /// One of the app's windows, as far as a restart goes.
  struct Window {
    var isShown = true
    var hasTitle = true
    var inDock = false
    /// Full screen or on another desktop.
    var isAway = false
    /// The Build window (story 105) has nothing to lose, so a restart goes on as if it weren't there.
    var isBuild = false
  }

  /// Whether an app that is `seen` hidden, behind or in front comes back that way. `scenes`: how many windows a Catalyst
  /// app has, its Build window aside.
  static func place(_ seen: Place, windows: [Window], scenes: Int? = nil, menuBarApp: Bool = false) -> Place {
    let windows = windows.filter { !$0.isBuild }
    guard !windows.contains(where: \.inDock) else { return .unreturnable }
    guard (scenes ?? windows.count { seen == .hidden ? $0.hasTitle : $0.isShown }) <= 1 else { return .unreturnable }
    if seen == .hidden { return seen }
    let shown = windows.filter(\.isShown)
    // A menu bar app has no window most of the time.
    guard !shown.isEmpty else { return menuBarApp ? seen : .unreturnable }
    return shown.contains(where: \.isAway) ? .unreturnable : seen
  }

  /// What the app knows of itself at one moment.
  public struct Now: Equatable, Sendable {
    /// Since anyone touched this Mac's keyboard, mouse or trackpad; nil when macOS doesn't say.
    public var idle: Double?
    public var place: Place
    /// `BugKitBusy`'s reasons.
    public var busy: [BugKitBusyReason]
    /// Every screen or dialog that is open over the app's first one, by its title.
    public var open: [String]
    /// Something else of the app's that holds a restart by itself, but not a pressed one.
    public var holds: String?
    /// The restarted app may not have this launch's settings: macOS passes on no arguments.
    public var testLaunch: Bool
    /// How often this build was tried without opening.
    public var tried: Int

    public init(
      idle: Double?, place: Place, busy: [BugKitBusyReason] = [], open: [String] = [], holds: String? = nil,
      testLaunch: Bool = false, tried: Int = 0
    ) {
      self.idle = idle; self.place = place; self.busy = busy; self.open = open; self.holds = holds
      self.testLaunch = testLaunch; self.tried = tried
    }
  }

  /// Why the app doesn't restart by itself now; nil when it does. In doubt it stays, and only the banner shows.
  public static func hold(_ inPlace: InPlace, _ now: Now, idleSeconds: Double = idleSeconds) -> String? {
    if inPlace != .newer { return "not_newer" }
    if now.testLaunch { return "test_launch" }
    if now.tried >= tries { return "tried" }
    if let busy = now.busy.first { return busy.rawValue }
    if !now.open.isEmpty { return "open" }
    if let holds = now.holds { return holds }
    if now.place == .unreturnable { return "window" }
    guard let idle = now.idle else { return "idle_unknown" }
    return idle >= idleSeconds ? nil : "in_use"
  }

  /// What a quit would cut off or lose.
  public enum Blocker: Equatable, Sendable {
    case busy(BugKitBusyReason)
    case open(String)

    /// After "once ".
    public var ending: String {
      switch self {
      case .busy(let reason): return reason.ending
      case .open(let screen): return "\(screen) is closed"
      }
    }

    public var refusal: String { "The app can restart once \(ending)." }
  }

  /// `keeping`: the open screens with nothing to lose, or that the person agreed to lose.
  public static func blocker(_ now: Now, keeping: Set<String>) -> Blocker? {
    if let busy = now.busy.first { return .busy(busy) }
    return now.open.first { !keeping.contains($0) }.map(Blocker.open)
  }

  /// What a press on *Restart to update* does.
  public enum Press: Equatable, Sendable {
    case restart
    /// It asks first; `losing` names the open screens the person then agrees to lose.
    case ask(losing: [String])
    /// It doesn't restart, and says why.
    case refuse(String)
  }

  /// `keeping`: open screens with nothing to lose on them but the place.
  public static func press(_ now: Now, keeping: Set<String> = []) -> Press {
    if now.testLaunch {
      return .refuse("This is a test launch: the restarted app may not have its settings. Quit it instead.")
    }
    if let busy = now.busy.first { return .refuse(Blocker.busy(busy).refusal) }
    let losing = now.open.filter { !keeping.contains($0) }
    return losing.isEmpty ? .restart : .ask(losing: losing)
  }

  /// How the new copy's opening went.
  public enum Opened<Failure> {
    case open
    case failed(Failure)
  }

  /// Why the old copy goes on after the new one was asked for.
  public enum Wait: Equatable, Sendable {
    case opening
    case blocked(Blocker)
  }

  /// How a restart that was begun ended.
  public enum RestartEnd<Failure> {
    /// The new copy runs and this one was told to quit.
    case quit
    /// Nothing was opened, and why, in words; nil when the person only came back, or something else holds one by itself.
    case held(String?)
    case failed(Failure)
  }

  /// How long the windows stay covered for a new copy that doesn't open.
  public static let openingSeconds: Double = 10

  /// The restart's steps in order, on the caller's clock. The windows are covered from here until the app quits or goes
  /// on, so what still comes in is from outside them: a shortcut, a call. Once the new copy was asked for, the old one
  /// quits only after a save, the time that takes, and a look that finds nothing. `idleSeconds`: nil when pressed.
  @MainActor
  public static func restart<Failure>(
    idleSeconds: Double?, keeping: Set<String>, pause: (Duration) async -> Void, now: () -> Now,
    cover: (Bool) -> Void, save: () async -> Void, open: () -> Void, opened: () -> Opened<Failure>?,
    stillInPlace: () -> Bool = { true }, waits: (Wait) -> Void, quit: () -> Void
  ) async -> RestartEnd<Failure> {
    var covered = false
    func setCover(_ on: Bool) {
      guard covered != on else { return }
      covered = on
      cover(on)
    }
    // Twice: what an app writes a moment after the last change is on its way during the pause.
    func settle() async {
      setCover(true)
      await save()
      await pause(.seconds(1.5))
      await save()
    }

    await settle()
    let state = now()
    let found = blocker(state, keeping: keeping)
    let held = idleSeconds.map { hold(.newer, state, idleSeconds: $0) != nil } ?? false
    if found != nil || held || !stillInPlace() {
      setCover(false)
      return .held(found?.refusal)
    }

    open()
    var waited = 0.0
    var cameIn = false
    opening: while true {
      switch opened() {
      case .open: break opening
      case .failed(let failure):
        setCover(false)
        return .failed(failure)
      case nil: break
      }
      if blocker(now(), keeping: keeping) != nil { cameIn = true }
      await pause(.seconds(0.25))
      waited += 0.25
      if covered, waited >= openingSeconds {
        setCover(false)
        waits(.opening)
      }
    }

    var said: Blocker?
    var saved = covered && !cameIn
    while true {
      if let found = blocker(now(), keeping: keeping) {
        setCover(false)
        saved = false
        if found != said { waits(.blocked(found)) }
        said = found
        await pause(.seconds(1))
      } else if saved {
        await save()
        if blocker(now(), keeping: keeping) != nil { continue }
        quit()
        return .quit
      } else {
        await settle()
        saved = true
      }
    }
  }
}
