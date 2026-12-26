import Foundation
import Testing

@testable import BugKit

#if canImport(UIKit) && os(iOS)
  import SwiftUI
  import UIKit
#endif

/// Story 001, "Keep one screen out of a report" (bug-d7ej).
@Test func aScreenKeepsOutWhileItShowsAndForAMomentAfter() {
  var rule = ReportKeepOutRule()
  #expect(!rule.keepsOut(at: 100))
  rule.showing(true, at: 100)
  #expect(rule.keepsOut(at: 100) && rule.keepsOut(at: 5_000))
  rule.showing(false, at: 5_000)
  #expect(rule.keepsOut(at: 5_000.5), "the last frame drawn can still show it")
  #expect(!rule.keepsOut(at: 5_002))
}

#if canImport(UIKit) && os(iOS)
  /// One window of the real scene over a store of its own.
  @MainActor private final class Fixture {
    let window: UIWindow, original: UIWindow?, root: URL, store: BugStore, reporter: BugReporter
    var events: [(String, [String: JSONValue])] { log.events }
    private final class Log: @unchecked Sendable { var events: [(String, [String: JSONValue])] = [] }
    private let log = Log()

    init(_ screen: some View) throws {
      let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
      original = scene.windows.first { $0.isKeyWindow }
      window = UIWindow(windowScene: scene)
      window.rootViewController = UIHostingController(rootView: AnyView(screen))
      window.makeKeyAndVisible()
      window.layoutIfNeeded()
      root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      store = BugStore(documents: root)
      var options = BugReporterOptions()
      options.gentleShake = false
      options.launchHookPrefix = "KEEPOUT"
      let log = log
      reporter = BugReporter(
        hooks: BugReporterHooks(
          context: { ["mode": "fixture"] }, logger: { name, fields in log.events.append((name, fields)) }),
        options: options, store: store)
    }

    func show(_ screen: some View) {
      (window.rootViewController as? UIHostingController<AnyView>)?.rootView = AnyView(screen)
      window.layoutIfNeeded()
    }

    func reports(_ count: Int) async throws -> [BugReport] {
      for _ in 0..<150 where try store.readAll().reports.count < count { try await Task.sleep(for: .milliseconds(20)) }
      return try store.readAll().reports
    }

    func tree(_ report: BugReport) throws -> String {
      let path = try #require(report.files.first { $0.hasSuffix("accessibility.json") })
      return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    func close() async throws {
      if reporter.flow.isPresented { reporter.cancel() }
      try await Task.sleep(for: .milliseconds(1_500))  // the dialog's dismissal, and the moment after a kept-out screen
      window.isHidden = true
      original?.makeKeyAndVisible()
      try? FileManager.default.removeItem(at: root)
    }
  }

  private let words: JSONValue = "no screenshot: this screen keeps itself out"

  @MainActor @Suite(.serialized) struct ReportKeepOutUITests {
    private var secret: some View { Color.red.overlay(Button("Secret words") {}).ignoresSafeArea() }

    @Test(arguments: [BugReportFlow.Source.shake, .button])
    func aReportOverAKeptOutScreenHasNoPictureOrTreeAndSaysWhy(source: BugReportFlow.Source) async throws {
      let app = try Fixture(secret.keptOutOfBugReports())
      try await Task.sleep(for: .milliseconds(200))
      app.reporter.open(from: source, in: app.window)
      #expect(app.reporter.screenshot == nil)
      #expect(app.reporter.context == ["mode": "fixture", "screenshot": words])
      app.reporter.flow.note = "a note"
      await app.reporter.save(another: false)
      let report = try #require(try await app.reports(1).first)
      #expect(report.screenshot == nil)
      #expect(report.context["screenshot"] == words)
      let tree = try app.tree(report)
      #expect(!tree.contains("Secret words") && tree.contains("this screen keeps itself out"))
      try await app.close()
    }

    @Test func reportsWithNoDialogLeaveItOutToo() async throws {
      let app = try Fixture(secret.keptOutOfBugReports())
      try await Task.sleep(for: .milliseconds(200))
      app.window.makeKey()
      app.reporter.runLaunchHooks(["KEEPOUT_BUG": "a note", "KEEPOUT_BUG_AFTER": "0"])
      let launch = try #require(try await app.reports(1).first)
      #expect(launch.screenshot == nil && launch.context["screenshot"] == words)
      app.window.makeKey()
      await app.reporter.autoReport(problem: BugProblem(message: "It failed", context: "Fixture.load"))
      let auto = try #require(try await app.reports(2).first { $0.source == "auto" })
      #expect(auto.screenshot == nil)
      for report in [launch, auto] {
        let tree = try app.tree(report)
        #expect(!tree.contains("Secret words") && tree.contains("this screen keeps itself out"))
      }
      try await app.close()
    }

    @Test func aPictureTakenAsTheScreenClosesDoesNotShowIt() async throws {
      let app = try Fixture(secret.keptOutOfBugReports())
      try await Task.sleep(for: .milliseconds(200))
      app.show(Color.green.ignoresSafeArea())
      // UIKit draws the last frame it showed, so this picture would still be the closed screen.
      app.reporter.open(from: .button, in: app.window)
      #expect(app.reporter.screenshot == nil)
      try await app.close()
    }

    @Test func otherScreensAndAReleasedOneAreInTheReport() async throws {
      let app = try Fixture(secret.keptOutOfBugReports())
      try await Task.sleep(for: .milliseconds(200))
      app.show(secret.keptOutOfBugReports(false))
      try await Task.sleep(for: .milliseconds(1_300))
      app.reporter.open(from: .button, in: app.window)
      #expect(app.reporter.screenshot != nil)
      #expect(app.reporter.context == ["mode": "fixture"])
      try await app.close()
    }
  }
#endif
