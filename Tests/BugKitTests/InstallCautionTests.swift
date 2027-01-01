// Story 110: what a caution says and where. The wait its later choice starts is in UpdateMonitorTests. Expectations
// come from the story's scenarios.

import Foundation
import Testing
@testable import BugKit

private let caution = BugKitInstallCaution(
  "The watch app is gone for some minutes while iOS replaces it.", later: "After my workout")

private func build(_ number: String, install: Bool = true) -> CockpitBuild {
  CockpitBuild(
    name: "app-\(number)", bundleID: "com.example.app", version: "1.0", build: number, sha: "cccc3333",
    builtAt: "2026-12-03T00:00:00Z",
    install: install ? "itms-services://?action=download-manifest&url=https://cockpit.example/a.plist" : nil)
}

@Test func updatesSaysTheCautionOnlyAboveBuildsItCanInstall() {
  let installable = BugKitNewerBuild(build: build("110"), added: [])
  let listedOnly = BugKitNewerBuild(build: build("120", install: false), added: [])
  #expect(
    BugKitUpdatesPage.cautionLine(caution, above: [listedOnly, installable])
      == "The watch app is gone for some minutes while iOS replaces it.")
  #expect(BugKitUpdatesPage.cautionLine(caution, above: [listedOnly]) == nil)
  #expect(BugKitUpdatesPage.cautionLine(nil, above: [installable]) == nil)
}

#if canImport(UIKit) && os(iOS)
  import SwiftUI
  import UIKit

  /// A window with a sheet open, and the dialog anchored in the window as `.bugKitUpdates` does it.
  @MainActor private final class Stage {
    let window: UIWindow
    let dialog = BugKitCautionDialog()
    let sheet = UIViewController()

    init() async throws {
      let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
      window = UIWindow(windowScene: scene)
      let root = UIHostingController(
        rootView: Text("App").background { BugKitCautionDialog.Anchor(dialog: dialog) })
      window.rootViewController = root
      window.isHidden = false
      window.layoutIfNeeded()
      await withCheckedContinuation { shown in root.present(sheet, animated: false) { shown.resume() } }
    }

    func show() -> Bool { dialog.show(caution, for: build("120"), later: {}, install: {}) }

    var alert: UIAlertController? { sheet.presentedViewController as? UIAlertController }

    func settles(_ done: () -> Bool) async throws -> Bool {
      for _ in 0..<300 where !done() { try await Task.sleep(for: .milliseconds(10)) }
      return done()
    }
  }

  @MainActor @Test func theDialogOpensOverASheetWithTheLaterChoiceAsItsMainButton() async throws {
    let stage = try await Stage()
    defer { stage.window.isHidden = true }
    #expect(stage.show())
    let alert = try #require(stage.alert)
    #expect(alert.title == "Build 120 is ready")
    #expect(alert.message == "The watch app is gone for some minutes while iOS replaces it.")
    #expect(alert.actions.map(\.title) == ["After my workout", "Install now"])
    #expect(alert.preferredAction?.title == "After my workout")
  }

  @MainActor @Test func theDialogClosesWhenTheOfferGoesButNotUnderAReportBeingWritten() async throws {
    let stage = try await Stage()
    defer { stage.window.isHidden = true }
    #expect(stage.show())
    let alert = try #require(stage.alert)
    #expect(try await stage.settles { !alert.isBeingPresented })
    // The same build is still offered.
    #expect(!stage.dialog.close(unlessFor: build("120")))
    let report = UIViewController()
    await withCheckedContinuation { shown in alert.present(report, animated: false) { shown.resume() } }
    #expect(!stage.dialog.close(unlessFor: nil))
    #expect(alert.presentedViewController === report)
    await withCheckedContinuation { gone in report.dismiss(animated: false) { gone.resume() } }
    #expect(stage.dialog.close(unlessFor: nil))
    // A dialog about a newer build may follow at once.
    #expect(stage.show())
    #expect(try await stage.settles { stage.alert.map { $0 !== alert && $0.viewIfLoaded?.window != nil } ?? false })
    #expect(stage.dialog.close(unlessFor: nil))
    #expect(try await stage.settles { stage.sheet.presentedViewController == nil })
    #expect(stage.window.rootViewController?.presentedViewController === stage.sheet)
  }
#endif
