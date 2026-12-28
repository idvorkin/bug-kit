import Foundation
import Testing
@testable import BugKit

// Story 017, "Several windows": the app is in front while any of its windows is active.
@Suite struct WindowActivityRuleTests {
  @Test func oneWindowIsInFrontExactlyWhileItIsActive() {
    var windows = WindowActivity()
    #expect(!windows.inFront)
    for active in [false, true, false, false, true, true, false] {
      windows.report("a", active: active, onScreen: ["a"])
      #expect(windows.inFront == active)
    }
  }

  @Test func aWindowConnectedInTheBackgroundLeavesTheOneInUseInFront() {
    var windows = WindowActivity()
    windows.report("used", active: true, onScreen: ["used"])
    windows.report("old", active: false, onScreen: ["used"])
    windows.report("old", active: false, onScreen: ["used"])
    #expect(windows.active == ["used"])
    windows.report("used", active: false, onScreen: ["used"])
    #expect(!windows.inFront, "the last active one going away puts the app away")
  }

  @Test func twoActiveWindowsAreInFrontUntilBothStop() {
    var windows = WindowActivity()
    windows.report("a", active: true, onScreen: ["a", "b"])
    windows.report("b", active: true, onScreen: ["a", "b"])
    #expect(windows.active == ["a", "b"])
    windows.report("a", active: false, onScreen: ["b"])
    #expect(windows.active == ["b"])
    windows.report("b", active: false, onScreen: [])
    #expect(!windows.inFront)
  }

  @Test func aWindowThatIsGoneWithoutSayingSoIsNotStillActive() {
    var windows = WindowActivity()
    windows.report("closed", active: true, onScreen: ["closed", "kept"])
    windows.report("kept", active: false, onScreen: ["kept"])
    #expect(!windows.inFront)
    // One that is becoming active counts, even before the system lists it on screen.
    windows.report("kept", active: true, onScreen: [])
    #expect(windows.active == ["kept"])
  }

  @Test func aWindowNobodyCanNameTakesNothingAway() {
    var windows = WindowActivity()
    windows.report("used", active: true, onScreen: ["used"])
    windows.report(nil, active: false, onScreen: ["used"])
    #expect(windows.active == ["used"])
  }
}

#if canImport(UIKit) && os(iOS)
  import SwiftUI
  import UIKit

  private final class Lines: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [(String, [String: JSONValue])] = []
    func append(_ event: String, _ fields: [String: JSONValue]) { lock.withLock { lines.append((event, fields)) } }
    var scenes: [JSONValue?] { lock.withLock { lines.filter { $0.0 == "ui_scene" }.map { $0.1["active"] } } }
  }

  @MainActor @Suite(.serialized) struct WindowActivityCaptureTests {
    private func watched(_ window: UIWindow) -> Bool {
      (window.gestureRecognizers ?? []).contains { $0.name == "BugKitInteractionObserver" }
    }

    private func reporter(_ lines: Lines) -> BugReporter {
      var options = BugReporterOptions()
      options.gentleShake = false
      return BugReporter(
        hooks: BugReporterHooks(logger: { lines.append($0, $1) }), options: options,
        store: BugStore(documents: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)))
    }

    @Test func anotherWindowInTheBackgroundLeavesTouchesWatchedInTheOneInUse() throws {
      let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
      let used = try #require(BugReporter.keyWindow(of: scene))
      let lines = Lines()
      let reporter = reporter(lines)
      let id = scene.session.persistentIdentifier
      reporter.windowActive(true, id: id)
      #expect(watched(used))
      reporter.windowActive(false, id: "an-old-window")
      #expect(watched(used))
      #expect(lines.scenes == [true, true])
      reporter.windowActive(false, id: id)
      #expect(!watched(used))
      #expect(lines.scenes == [true, true, false])
    }
  }
#endif
