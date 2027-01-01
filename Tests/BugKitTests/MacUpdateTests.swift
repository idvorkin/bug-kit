// Stories 105 and 106: when a Mac app says another build is in place, and when it restarts. Expectations come from the
// stories' scenarios; most came with the rules from Context Grabber's MacUpdateTests.

import Foundation
import Testing

@testable import BugKit

private typealias Rules = BugKitMacUpdate

private let old = Rules.Build(number: 5805, commit: "455a66220")
private let new = Rules.Build(number: 5823, commit: "f98de6bde")

/// Nothing open, untouched for ten minutes: the one state the app restarts from by itself.
private func quiet(_ change: (inout Rules.Now) -> Void = { _ in }) -> Rules.Now {
  var now = Rules.Now(idle: 600, place: .behind)
  change(&now)
  return now
}

@Suite struct MacUpdateRules {
  @Test func theBuildInPlaceIsReadFromItsInfoPlist() throws {
    let info = ["CFBundleVersion": "5823", "GitSha": "f98de6bde"]
    let plist = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
    #expect(Rules.Build(plist: plist) == new)
    #expect(Rules.Build(plist: Data("half a file".utf8)) == nil)
    #expect(Rules.Build(info: ["CFBundleVersion": "1"]) == nil, "Xcode's placeholder says nothing")
  }

  @Test func whichBuildIsNewer() {
    #expect(Rules.compare(running: old, inPlace: new) == .newer)
    #expect(Rules.compare(running: new, inPlace: old) == .older)
    #expect(Rules.compare(running: old, inPlace: old) == .same)
    #expect(Rules.compare(running: old, inPlace: .init(number: 5805, commit: "0000000")) == .other)
    #expect(Rules.compare(running: old, inPlace: .init(number: nil, commit: "455a66220")) == .same)
    #expect(Rules.compare(running: old, inPlace: .init(number: nil, commit: "0000000")) == .other)
  }

  @Test func aHotfixWhoseRoundPassedIsNotAnotherBuild() {
    var hotfix = new
    hotfix.untested = true
    #expect(Rules.compare(running: new, inPlace: hotfix) == .same)
    #expect(Rules.words(running: old, inPlace: hotfix)?.title == "Build 5823, not fully tested, is ready")
  }

  @Test func theBannerNamesTheBuildAndStaysClosedForItAlone() {
    let shown = Rules.banner(running: old, inPlace: new, closed: nil)
    #expect(shown?.title == "Build 5823 is ready")
    #expect(shown?.button == "Restart to update")
    #expect(Rules.banner(running: old, inPlace: new, closed: new.key) == nil)
    #expect(Rules.banner(running: old, inPlace: .init(number: 5830, commit: "abcdef0"), closed: new.key) != nil)
    #expect(Rules.banner(running: old, inPlace: old, closed: nil) == nil)
    #expect(Rules.banner(running: old, inPlace: nil, closed: nil) == nil, "unreadable: nothing is offered")
  }

  @Test func theBuildEntrySaysWhichBuildRunsAndWhatIsInPlace() {
    let running = BugKitRunningBuild(bundleID: "app", build: "5805", commit: "455a66220")
    var hotfix = new
    hotfix.untested = true
    #expect(Rules.entry(running: running, inPlace: nil) == "Build 5805")
    #expect(Rules.entry(running: running, inPlace: old) == "Build 5805")
    #expect(Rules.entry(running: running, inPlace: new) == "Build 5805 · 5823 is ready")
    #expect(Rules.entry(running: running, inPlace: hotfix) == "Build 5805 · 5823, not fully tested, is ready")
    #expect(
      Rules.entry(running: running, inPlace: .init(number: 5800, commit: "0000000"))
        == "Build 5805")
    #expect(Rules.entry(running: running, inPlace: .init(number: 5805, commit: "0000000")) == "Build 5805")
  }

  @Test func goingBackIsSaidPlainly() {
    #expect(Rules.words(running: new, inPlace: old)?.title == "Build 5805, an older one, is in place")
    #expect(Rules.words(running: new, inPlace: old)?.button == "Go back to 5805")
  }

  @Test(arguments: [Rules.Place.hidden, .behind, .front])
  func itRestartsByItselfWhenNobodyUsesIt(place: BugKitMacUpdate.Place) {
    #expect(Rules.hold(.newer, quiet { $0.place = place }) == nil)
  }

  @Test(arguments: [Rules.InPlace.older, .other, .same])
  func itNeverGoesBackByItself(inPlace: BugKitMacUpdate.InPlace) {
    #expect(Rules.hold(inPlace, quiet()) != nil)
  }

  @Test func theBuildWindowDoesNotStopARestart() {
    let main = Rules.Window()
    let build = Rules.Window(isBuild: true)
    for seen in [Rules.Place.hidden, .behind, .front] {
      #expect(Rules.place(seen, windows: [main, build]) == seen)
      #expect(Rules.place(seen, windows: [main, build], scenes: 1) == seen, "Catalyst")
      #expect(Rules.place(seen, windows: [main, .init(inDock: true, isAway: true, isBuild: true)]) == seen)
      #expect(Rules.place(seen, windows: [build], menuBarApp: true) == seen)
      #expect(Rules.place(seen, windows: [main, main, build]) == .unreturnable, "two of the app's own still do")
    }
    #expect(Rules.place(.front, windows: [build]) == .unreturnable, "the app's own window is closed")
    #expect(Rules.place(.front, windows: [.init(isAway: true)]) == .unreturnable)
    #expect(Rules.place(.behind, windows: [.init(inDock: true)]) == .unreturnable)
  }

  @Test func aMacInUseHoldsIt() {
    #expect(Rules.hold(.newer, quiet { $0.idle = 599 }) == "in_use")
    #expect(Rules.hold(.newer, quiet { $0.idle = nil }) == "idle_unknown")
  }

  @Test(arguments: BugKitBusyReason.allCases)
  func anythingBusyHoldsItHoweverLongTheMacIsIdle(reason: BugKitBusyReason) {
    let now = quiet {
      $0.idle = 86_400
      $0.busy = [reason]
    }
    #expect(Rules.hold(.newer, now) == reason.rawValue)
    #expect(Rules.hold(.newer, now, idleSeconds: 0) == reason.rawValue)
    guard case .refuse = Rules.press(now) else {
      Issue.record("a press doesn't restart a busy app either")
      return
    }
  }

  @Test func inDoubtItStays() {
    #expect(Rules.hold(.newer, quiet { $0.open = ["Chat"] }) == "open")
    #expect(Rules.hold(.newer, quiet { $0.holds = "sending" }) == "sending")
    #expect(Rules.hold(.newer, quiet { $0.place = .unreturnable }) == "window")
    #expect(Rules.hold(.newer, quiet { $0.testLaunch = true }) == "test_launch")
    #expect(Rules.hold(.newer, quiet { $0.tried = 2 }) == nil)
    #expect(Rules.hold(.newer, quiet { $0.tried = 3 }) == "tried")
  }

  @Test func aPressRestartsAsksOrRefuses() {
    #expect(Rules.press(quiet { $0.idle = 0 }) == .restart)
    #expect(Rules.press(quiet { $0.open = ["Today"] }, keeping: ["Today"]) == .restart)
    #expect(Rules.press(quiet { $0.open = ["Today", "Chat"] }, keeping: ["Today"]) == .ask(losing: ["Chat"]))
    #expect(Rules.press(quiet { $0.busy = [.call] }) == .refuse("The app can restart once the call ends."))
    guard case .refuse = Rules.press(quiet { $0.testLaunch = true }) else {
      Issue.record("a test launch never restarts")
      return
    }
  }

  @Test func theHookNamesWhatATestLaunchMayDo() {
    #expect(Rules.Hook("look") == .look)
    #expect(Rules.Hook("press") == .press)
    #expect(Rules.Hook("restart:20") == .restart(idle: 20))
    let unknown = [
      "", "show", "restart", "restart:", "restart:soon", "restart:-1", "restart:nan", "restart:inf", "press:1",
    ]
    for text in unknown {
      #expect(Rules.Hook(text) == nil, "\(text)")
    }
  }

  @Test func onlyADebugCopyUnderItsOwnIdMayTryTheRestart() {
    let real = "com.example.app"
    func allowed(_ text: String?, _ id: String?, debug: Bool = true) -> Rules.Hook? {
      Rules.Hook.allowed(text, bundleID: id, realBundleID: real, debug: debug)
    }
    for text in ["press", "restart:20"] {
      #expect(allowed(text, "com.example.copy") != nil)
      #expect(allowed(text, real) == nil)
      #expect(allowed(text, "com.example.copy", debug: false) == nil)
      #expect(allowed(text, nil) == nil)
    }
    #expect(allowed("look", real, debug: false) == .look)
  }
}

/// The restart's steps, on a clock of the test's own.
@MainActor
@Suite struct MacUpdateRestart {
  @Test(arguments: [nil, 600.0])
  func aBuildThatOpensAtOnceIsQuitIntoOnceEverythingIsSaved(idle: Double?) async {
    let app = PretendApp(quiet())
    #expect(await app.restart(idle: idle) == "quit")
    app.check(opened: true)
    #expect(app.quitAt == 2, "1.5 s to save, half a second to open")
  }

  @Test(arguments: PretendApp.Thing.allCases)
  func nothingComesThroughACoveredWindow(thing: PretendApp.Thing) async {
    for time in [0.5, 3] {
      let app = PretendApp(quiet(), opensAfter: 4)
      app.schedule(thing, at: time, throughTheWindow: true)
      #expect(await app.restart() == "quit")
      app.check(opened: true)
      #expect(app.stopped == [thing], "the cover is up at \(time) s")
    }
  }

  @Test func whatStartsFromOutsideWhileItSavesCallsTheRestartOff() async {
    let said: [PretendApp.Thing: String] = [
      .call: "The app can restart once the call ends.",
      .words: "The app can restart once Chat is closed.",
    ]
    for (thing, words) in said {
      for idle in [nil, 600.0] {
        let app = PretendApp(quiet())
        app.schedule(thing, at: 0.5, until: 30)
        #expect(await app.restart(idle: idle) == words)
        app.check(opened: false)
      }
    }
  }

  @Test(arguments: PretendApp.Thing.allCases)
  func whatStartsFromOutsideWhileTheNewBuildOpensIsKept(thing: PretendApp.Thing) async throws {
    for idle in [nil, 600.0] {
      let app = PretendApp(quiet(), opensAfter: 3)
      app.schedule(thing, at: 3, until: 30)
      #expect(await app.restart(idle: idle) == "quit")
      app.check(opened: true)
      #expect(try #require(app.quitAt) >= 31.5, "it ended at 30 s, and then came the time to save")
    }
  }

  @Test func wordsThatCameAndWentWhileTheNewBuildOpensAreSaved() async {
    let app = PretendApp(quiet(), opensAfter: 3)
    app.schedule(.words, at: 2, until: 3)
    #expect(await app.restart() == "quit")
    app.check(opened: true)
  }

  @Test(arguments: [nil, 600.0])
  func wordsInTheLastQuarterSecondBeforeOpeningAreSaved(idle: Double?) async {
    let app = PretendApp(quiet(), opensAfter: 3)
    app.schedule(.words, at: 4.3, until: 4.4)
    #expect(await app.restart(idle: idle) == "quit")
    app.check(opened: true)
  }

  @Test(arguments: [nil, 600.0])
  func aBuildReplacedDuringTheSaveIsNeverOpened(idle: Double?) async {
    let app = PretendApp(quiet())
    app.replaceBuild(at: 1)
    #expect(await app.restart(idle: idle) == "held")
    app.check(opened: false)
  }

  @Test(arguments: PretendApp.Thing.allCases)
  func whatStartsInTheOldAppWhileItWaitsIsKept(thing: PretendApp.Thing) async throws {
    let app = PretendApp(quiet(), opensAfter: 3)
    app.schedule(.call, at: 3, until: 20)
    app.schedule(thing, at: 10, until: 40, throughTheWindow: true)
    #expect(await app.restart() == "quit")
    app.check(opened: true)
    #expect(app.stopped == [], "the old app is usable while it waits")
    #expect(try #require(app.quitAt) >= 41.5)
    #expect(app.waits.first == .blocked(.busy(.call)))
  }

  @Test func someoneComingBackStopsOnlyARestartByItself() async {
    for (idle, opened) in [(600.0, false), (nil, true)] as [(Double?, Bool)] {
      let app = PretendApp(quiet())
      app.touch(at: 0.5)
      #expect(await app.restart(idle: idle) == (opened ? "quit" : "held"))
      app.check(opened: opened)
    }
  }

  @Test func aScreenAgreedToLoseDoesNotHoldTheQuit() async throws {
    let app = PretendApp(quiet { $0.open = ["Chat"] }, opensAfter: 3)
    #expect(await app.restart(keeping: ["Chat"]) == "quit")
    app.check(opened: true)
    #expect(try #require(app.quitAt) < 6)
  }

  @Test func aBuildThatOpensLateIsQuitIntoAfterAnotherSave() async throws {
    let app = PretendApp(quiet(), opensAfter: 30)
    app.schedule(.words, at: 20, until: 25, throughTheWindow: true)
    #expect(await app.restart() == "quit")
    app.check(opened: true)
    #expect(app.stopped == [], "after 10 s the old app can be used again")
    #expect(app.waits == [.opening])
    #expect(app.firstUncovered == 11.5)
    #expect(try #require(app.quitAt) >= 33)
  }

  @Test(arguments: [0.5, 3600]) func aBuildThatWontOpenLeavesTheOldAppRunning(after: Double) async {
    let app = PretendApp(quiet(), opensAfter: after, fails: true)
    #expect(await app.restart() == "no such app")
    app.check(opened: true)
  }
}

/// The app a restart runs in. What comes through a window is stopped while the cover is up, as it would be; words are
/// kept only by a save after them.
@MainActor
final class PretendApp {
  enum Thing: CaseIterable, Sendable { case call, words }

  private(set) var stopped: [Thing] = []
  private(set) var waits: [BugKitMacUpdate.Wait] = []
  private(set) var quitAt: Double?
  private(set) var firstUncovered: Double?
  private var now: BugKitMacUpdate.Now
  private let opensAfter: Double
  private let fails: Bool
  private var time = 0.0
  private var covered = false
  private var openedAt: Double?
  private var build = new
  private var savedAt = -1.0
  private var wordsAt: Double?
  private var events: [(at: Double, run: () -> Void)] = []

  init(_ now: BugKitMacUpdate.Now, opensAfter: Double = 0.5, fails: Bool = false) {
    self.now = now
    self.opensAfter = opensAfter
    self.fails = fails
  }

  func schedule(_ thing: Thing, at start: Double, until end: Double? = nil, throughTheWindow: Bool = false) {
    var came = false
    events.append(
      (
        start,
        { [unowned self] in
          if throughTheWindow, covered { return stopped.append(thing) }
          came = true
          switch thing {
          case .call: now.busy.append(.call)
          case .words:
            now.open.append("Chat")
            wordsAt = time
          }
        }
      ))
    guard let end else { return }
    events.append(
      (
        end,
        { [unowned self] in
          guard came else { return }
          switch thing {
          case .call: now.busy.removeLast()
          case .words:
            now.open.removeAll { $0 == "Chat" }
            wordsAt = time
          }
        }
      ))
  }

  func touch(at start: Double) { events.append((start, { [unowned self] in now.idle = 0 })) }

  func replaceBuild(at start: Double) { events.append((start, { [unowned self] in build = old })) }

  func restart(idle: Double? = nil, keeping: Set<String> = []) async -> String {
    events.sort { $0.at < $1.at }
    let end: BugKitMacUpdate.RestartEnd<String> = await BugKitMacUpdate.restart(
      idleSeconds: idle, keeping: keeping,
      pause: { [self] length in
        let until = time + Double(length.components.seconds) + Double(length.components.attoseconds) / 1e18
        while let next = events.first, next.at <= until {
          time = next.at
          events.removeFirst()
          next.run()
        }
        time = until
        if time > 7200 {
          Issue.record("it still waits after two hours")
          now.busy = []
          now.open = []
        }
      },
      now: { [self] in now },
      cover: { [self] on in
        covered = on
        if !on, firstUncovered == nil { firstUncovered = time }
      },
      save: { [self] in savedAt = time },
      open: { [self] in openedAt = time },
      opened: { [self] in
        guard let openedAt, time >= openedAt + opensAfter else { return nil }
        return fails ? .failed("no such app") : .open
      },
      stillInPlace: { [self] in build.key == new.key },
      waits: { [self] in waits.append($0) },
      quit: { [self] in quitAt = time })
    switch end {
    case .quit: return "quit"
    case .held(let why): return why ?? "held"
    case .failed(let why): return why
    }
  }

  /// What must hold however a restart went.
  func check(opened: Bool, _ location: SourceLocation = #_sourceLocation) {
    #expect((openedAt != nil) == opened, sourceLocation: location)
    guard quitAt != nil else {
      #expect(!covered, "the cover is never left up", sourceLocation: location)
      return
    }
    #expect(covered, "nothing comes in between the last look and the quit", sourceLocation: location)
    #expect(now.busy == [], sourceLocation: location)
    if let wordsAt { #expect(savedAt > wordsAt, "words are saved", sourceLocation: location) }
  }
}

#if os(macOS)
  import AppKit
  import SwiftUI

  @MainActor @Suite struct MacUpdateEligibility {
    private let running = BugKitRunningBuild(bundleID: "app", build: "412", commit: nil)

    @Test func openingBuildOutsideApplicationsNeverChecksOrRestarts() {
      var reads = 0
      let updater = BugKitMacUpdater(running: running, isWatching: false) {
        reads += 1
        return Rules.Build(number: 415, commit: "")
      }
      updater.look()
      updater.press(from: .build, offeredKey: Rules.Build(number: 415, commit: "").key)
      #expect(reads == 0)
      #expect(updater.inPlace == nil)
      #expect(updater.banner == nil)
      #expect(updater.menuTitle == nil)
      #expect(updater.entryLine == "Build 412")
      #expect(!updater.restarting)
      #expect(updater.status == .fixed("Only the copy in Applications updates itself."))
    }

    @Test func suppliedDisplayBuildCannotOfferTheRunningExecutable() {
      let executable = BugKitRunningBuild(bundleID: "app", version: "1.0", build: "415", commit: nil)
      let report = BugReport(
        app: "App", bundle: "app", build: "1.0 (412)", commit: "abcdef0", device: "Mac",
        screen: "Home", note: "Missing title", folder: "bugs/1")
      let display = BugKitBuildEntry(cockpit: nil, running: running, reports: [report], logger: { _, _ in })
      let updater = BugKitMacUpdater(build: display, running: executable, isWatching: true) {
        Rules.Build(number: 415, commit: "")
      }
      updater.look()
      #expect(updater.status == .upToDate)
      #expect(updater.banner == nil)
      #expect(updater.menuTitle == nil)
      #expect(!updater.restarting)
      #expect(updater.entryLine == "Build 415")
      #expect(updater.page.title == "Build 415")
      #expect(updater.page.version == "1.0 (415)")
      #expect(updater.build.reports == [report])
      #expect(updater.build.logger != nil)
    }

    @Test(arguments: [BugKitMacUpdater.Source.build, .banner])
    func replacingAnOfferBeforePressRequiresAnotherPress(source: BugKitMacUpdater.Source) throws {
      var options = BugKitMacUpdateOptions()
      options.testLaunch = true
      var disk = Rules.Build(number: 415, commit: "")
      let updater = BugKitMacUpdater(options: options, running: running, isWatching: true) { disk }
      updater.look()
      #expect(updater.banner?.title == "Build 415 is ready")
      let offeredKey = try #require(updater.inPlace?.key)
      disk = Rules.Build(number: 408, commit: "")
      updater.press(from: source, offeredKey: offeredKey)
      #expect(!updater.restarting)
      #expect(updater.refusal == nil)
      #expect(updater.banner?.button == "Go back to 408")
      let rollback = Rules.Words(
        title: "Build 408, an older one, is in place", button: "Go back to 408", menu: "Restart into Build 408…")
      #expect(updater.status == .ready(rollback))
    }

    @Test func rollbackIsOfferedOnThePageAndBannerButNotInTheBuildTitle() {
      let updater = BugKitMacUpdater(running: running, isWatching: true) {
        Rules.Build(number: 408, commit: "")
      }
      updater.look()
      let words = Rules.Words(
        title: "Build 408, an older one, is in place", button: "Go back to 408", menu: "Restart into Build 408…")
      #expect(updater.status == .ready(words))
      #expect(updater.banner == words)
      #expect(updater.menuTitle == "Restart into Build 408…")
      #expect(updater.entryLine == "Build 412")
      #expect(updater.newerBuild == nil)
    }
  }

  /// The menus as they are before anyone opened them: SwiftUI adds an item that comes and goes only then.
  @MainActor @Suite struct MacBuildMenu {
    private func commandU() throws -> NSEvent {
      try #require(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: 0, context: nil,
          characters: "u", charactersIgnoringModifiers: "u", isARepeat: false, keyCode: 32))
    }

    @Test(arguments: [true, false]) func commandUWorksBeforeTheMenuWasEverOpened(swiftUI: Bool) throws {
      _ = NSApplication.shared  // It sends the item's action; without it nothing does.
      var opened = 0
      let running = BugKitRunningBuild(bundleID: "app", build: "412", commit: nil)
      let updater = BugKitMacUpdater(running: running, isWatching: false) { nil }
      updater.showBuild = { _ in opened += 1 }
      let menu: NSMenu
      if swiftUI {
        guard #available(macOS 14.4, *) else { return }
        menu = NSHostingMenu(rootView: BugKitBuildMenuItem(updater))
      } else {
        menu = NSMenu()
        menu.addItem(updater.buildMenuItem())
      }
      #expect(menu.items.map(\.title) == ["Build 412"], "there with no build waiting")
      #expect(menu.performKeyEquivalent(with: try commandU()))
      #expect(opened == 1)
    }
  }
#endif

#if os(macOS)
  /// What the helper reads from outside the app; its own test plays the app with the same notification.
  @Test func anotherProcessSeesWhetherTheAppIsBusy() throws {
    let id = "com.example.app\(ProcessInfo.processInfo.processIdentifier)"
    let helper = try #require(MacBusyState(bundleID: id))
    #expect(!helper.isBusy)
    var app = MacBusyState(bundleID: id)
    app?.isBusy = true
    #expect(helper.isBusy)
    app?.isBusy = false
    #expect(!helper.isBusy)
    app = nil
  }
#endif
