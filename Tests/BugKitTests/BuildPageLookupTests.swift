#if canImport(UIKit) && os(iOS) && !targetEnvironment(macCatalyst)
  import SwiftUI
  import Testing
  import UIKit
  @testable import BugKit

  /// Every accessibility identifier and label under `object`, as a UI test or VoiceOver finds them.
  @MainActor private func accessibleNames(_ object: NSObject, depth: Int = 0) -> Set<String> {
    guard depth < 60 else { return [] }
    var names = Set(
      [(object as? any UIAccessibilityIdentification)?.accessibilityIdentifier, object.accessibilityLabel]
        .compactMap { $0 })
    var children = (object as? UIView)?.subviews ?? [NSObject]()
    children += (object.accessibilityElements ?? []).compactMap { $0 as? NSObject }
    for child in children { names.formUnion(accessibleNames(child, depth: depth + 1)) }
    return names
  }

  /// Story 035: an identifier on the page's Section took the place of the one on Install inside it.
  @MainActor @Test func theBuildPagesInstallIsFoundByItsIdentifierAndTheDetailsStartClosed() async throws {
    // The page remembers what it read for the app's row and banner.
    defer { UserDefaults.standard.removeObject(forKey: BugKitUpdateMonitor.offerKey) }
    let newer = CockpitBuild(
      name: "app-415", bundleID: "com.example.app", version: "1.0", build: "415", sha: "cccc3333",
      install: "itms-services://?action=download-manifest&url=https://cockpit.example/a.plist")
    let answer = try JSONEncoder().encode(CockpitBuildIndex(builds: [newer]))
    let entry = BugKitBuildEntry(
      cockpit: URL(string: "https://cockpit.example"),
      running: BugKitRunningBuild(bundleID: "com.example.app", version: "1.0", build: "412", commit: "aaaa1111"))
    let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    window.rootViewController = UIHostingController(
      rootView: NavigationStack { BugKitBuildView(entry, load: { _ in answer }) })
    window.isHidden = false
    defer { window.isHidden = true }
    var names = Set<String>()
    for _ in 0..<300 where !names.contains("bugkit-build-ready") {
      try await Task.sleep(for: .milliseconds(10))
      names = accessibleNames(window)
    }
    #expect(names.contains("bugkit-updates-install-newest"))
    #expect(names.contains("bugkit-build-details"))
    #expect(!names.contains("Commit"))
  }
#endif
