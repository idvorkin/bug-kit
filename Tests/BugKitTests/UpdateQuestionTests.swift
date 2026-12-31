// Stories 104 and 110: the question of an opening, with the real `.bugKitUpdates` in a window. The rules it follows are
// in UpdateMonitorTests; these are about when it is tried. Expectations come from the stories' "busy" scenarios.

#if canImport(UIKit) && os(iOS)
  import SwiftUI
  import Testing
  import UIKit
  @testable import BugKit

  private final class Log: @unchecked Sendable {
    private let lock = NSLock()
    private var actions: [String] = []
    func record(_ fields: [String: JSONValue]) {
      if case .string(let action)? = fields["action"] { lock.withLock { actions.append(action) } }
    }
    func has(_ action: String) -> Bool { lock.withLock { actions.contains(action) } }
  }

  private let link = "itms-services://?action=download-manifest&url=https://cockpit.example/a.plist"

  /// An app that was just opened, with a newer build the Cockpit named a moment ago: no check is due, so nothing is read.
  @MainActor private final class OpenedApp {
    private let window: UIWindow
    private(set) var links: [URL] = []
    let log = Log()

    init(caution: BugKitInstallCaution? = nil) throws {
      let store = UserDefaults.standard
      Self.forget()
      let offer = CockpitBuild(
        name: "app-cccc3333", bundleID: "com.example.app", version: "1.0", build: "120", sha: "cccc3333",
        builtAt: "2026-12-03T00:00:00Z", install: link)
      store.set(try JSONEncoder().encode(offer), forKey: BugKitUpdateMonitor.offerKey)
      store.set(Date(), forKey: BugKitUpdateMonitor.lastCheckKey)
      store.set(Date(), forKey: BugKitUpdateMonitor.confirmedKey)
      BugKitOpening.shared.leave()
      window = UIWindow(
        windowScene: try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first))
      window.rootViewController = UIHostingController(
        rootView: Text("App")
          .bugKitUpdates(
            cockpit: URL(string: "https://cockpit.example"),
            running: BugKitRunningBuild(bundleID: "com.example.app", version: "1.0", build: "100", commit: "aaaa1111"),
            logger: { [log] in log.record($1) }, asksOnOpen: true, caution: caution
          )
          .environment(\.scenePhase, .active)
          .environment(
            \.openURL,
            OpenURLAction { [weak self] url in
              self?.links.append(url)
              return .handled
            }))
      window.isHidden = false
    }

    var dialog: UIAlertController? {
      let shown = window.rootViewController?.presentedViewController as? UIAlertController
      return shown?.isBeingDismissed == true ? nil : shown
    }

    func close() {
      window.isHidden = true
      window.rootViewController = nil
      Self.forget()
    }

    private static func forget() {
      for key in UserDefaults.standard.dictionaryRepresentation().keys where key.hasPrefix("bugkit.updates.") {
        UserDefaults.standard.removeObject(forKey: key)
      }
    }

    func settles(_ done: () -> Bool) async throws -> Bool {
      for _ in 0..<500 where !done() { try await Task.sleep(for: .milliseconds(10)) }
      return done()
    }
  }

  // One at a time: they share the app's defaults, its busy marks and its opening, as the app itself does.
  @MainActor @Suite(.serialized) struct UpdateQuestionTests {
    @Test func aQuestionHeldBackForAMomentOpensInTheSameOpening() async throws {
      let watchLink = BugKitBusyMark()
      watchLink.set(.timer)
      let app = try OpenedApp()
      defer { app.close() }
      #expect(try await app.settles { app.log.has("ask_install_waits") })
      #expect(app.links.isEmpty)
      watchLink.set(nil)
      #expect(try await app.settles { !app.links.isEmpty })
      #expect(app.links.map(\.absoluteString) == [link])
    }

    @Test func aCautionThatClosedForAMomentComesBackInTheSameOpening() async throws {
      let watchLink = BugKitBusyMark()
      let app = try OpenedApp(caution: BugKitInstallCaution("The watch app is gone for some minutes.", later: "Later"))
      defer { app.close() }
      #expect(try await app.settles { app.dialog != nil })
      watchLink.set(.timer)
      #expect(try await app.settles { app.dialog == nil })
      watchLink.set(nil)
      #expect(try await app.settles { app.dialog != nil })
      #expect(app.links.isEmpty)
    }
  }
#endif
