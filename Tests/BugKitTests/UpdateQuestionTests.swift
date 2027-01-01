// Stories 104 and 110: the question of an opening and a caution's banner, with the real `.bugKitUpdates` in a window. The
// rules they follow are in UpdateMonitorTests; these are about when the question is tried and where the banner goes.
// Expectations come from the stories' scenarios.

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

  /// An app in front whose first view appears now, with a newer build the Cockpit named a moment ago: no check is due, so
  /// nothing is read.
  @MainActor private final class OpenedApp {
    private let window: UIWindow
    private let offer: CockpitBuild
    private(set) var links: [URL] = []
    let log = Log()

    /// With a `page`, that page is open over the first view, and no build is offered until `offerBuild()`.
    init(asksOnOpen: Bool = true, caution: BugKitInstallCaution? = nil, page: String? = nil) throws {
      Self.forget()
      offer = CockpitBuild(
        name: "app-cccc3333", bundleID: "com.example.app", version: "1.0", build: "120", sha: "cccc3333",
        builtAt: "2026-12-03T00:00:00Z", install: link)
      Self.seed(page == nil ? offer : nil)
      BugKitOpening.shared.leave()
      window = UIWindow(
        windowScene: try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first))
      window.rootViewController = UIHostingController(
        rootView: NavigationStack(path: .constant(page.map { [$0] } ?? [])) {
          Text("App").navigationTitle("Training").navigationDestination(for: String.self) { name in
            ScrollView { Color.clear.frame(height: 2_000) }.navigationTitle(name).navigationBarTitleDisplayMode(.inline)
          }
        }
        .bugKitUpdates(
          cockpit: URL(string: "https://cockpit.example"),
          running: BugKitRunningBuild(bundleID: "com.example.app", version: "1.0", build: "100", commit: "aaaa1111"),
          logger: { [log] in log.record($1) }, asksOnOpen: asksOnOpen, caution: caution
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

    private static func seed(_ offer: CockpitBuild?) {
      let source = BugKitUpdateMonitor.Source(
        cockpit: URL(string: "https://cockpit.example"), bundleID: "com.example.app")
      let answer = BugKitUpdateMonitor.Cache.Answer(confirmed: Date(), commit: "aaaa1111", number: "100", offer: offer)
      let cache = BugKitUpdateMonitor.Cache(source: source, lastCheck: Date(), answer: answer)
      UserDefaults.standard.set(try! JSONEncoder().encode(cache), forKey: BugKitUpdateMonitor.cacheKey)
    }

    func offerBuild() {
      Self.seed(offer)
      NotificationCenter.default.post(name: BugKitUpdateMonitor.changed, object: nil)
    }

    private func first<V: UIView>(_ type: V.Type, in view: UIView) -> V? {
      view as? V ?? view.subviews.lazy.compactMap { self.first(type, in: $0) }.first
    }

    private var bar: CGRect? { first(UINavigationBar.self, in: window).map { $0.convert($0.bounds, to: window) } }

    /// How far the app's navigation bar is below the status bar.
    var barOffset: CGFloat? { bar.map { $0.minY - window.safeAreaInsets.top } }

    /// How far the open page's first line is below the navigation bar.
    var gapBelowBar: CGFloat? {
      guard let bar, let page = first(UIScrollView.self, in: window) else { return nil }
      return page.convert(CGPoint.zero, to: window).y - bar.maxY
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

  @MainActor private final class ScreenFrame: NSObject {
    private var waiting: CheckedContinuation<Void, Never>?

    func drawn() async {
      let link = CADisplayLink(target: self, selector: #selector(tick))
      link.add(to: .main, forMode: .common)
      await withCheckedContinuation { waiting = $0 }
      link.invalidate()
    }

    @objc private func tick() {
      waiting?.resume()
      waiting = nil
    }
  }

  // One at a time: they share the app's defaults, its busy marks and its opening, as the app itself does.
  @MainActor @Suite(.serialized) struct UpdateQuestionTests {
    // Found on a simulator: only a change of phase set the opening, and none comes for an app already in front.
    @Test func aFirstViewThatAppearsInAnAppAlreadyInFrontAsks() async throws {
      let app = try OpenedApp()
      defer { app.close() }
      #expect(try await app.settles { !app.links.isEmpty })
      #expect(app.links.map(\.absoluteString) == [link])
    }

    // Found on a simulator: the banner covered the title and the first rows of a page in a `NavigationStack`.
    @Test func theAppMovesDownBelowACautionsBanner() async throws {
      let app = try OpenedApp(
        asksOnOpen: false, caution: BugKitInstallCaution("The watch app is gone for some minutes.", later: "Later"))
      defer { app.close() }
      // The banner's first row, the sentence and the choices take more than two rows of 44 points.
      #expect(try await app.settles { (app.barOffset ?? 0) > 88 })
    }

    // Found on a simulator: the page moved down without an animation and kept its old top inset, 52 points too much.
    @Test func aPageAlreadyOpenStaysRightBelowItsBarWhenACautionsBannerComes() async throws {
      let app = try OpenedApp(
        asksOnOpen: false, caution: BugKitInstallCaution("The watch app is gone for some minutes.", later: "Later"),
        page: "Workout")
      defer { app.close() }
      // A banner that comes before the page's first frame leaves no gap with any layout, so it would prove nothing.
      await ScreenFrame().drawn()
      #expect(try await app.settles { app.gapBelowBar.map { abs($0) < 1 } ?? false })
      app.offerBuild()
      #expect(try await app.settles { (app.barOffset ?? 0) > 88 })
      #expect(try await app.settles { app.gapBelowBar.map { abs($0) < 1 } ?? false })
    }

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
