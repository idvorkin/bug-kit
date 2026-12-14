// Compiled against the iOS SDK in CI (bug-buu): the README's and the guide's `BugKit.start` sample, kept identical.
#if canImport(UIKit) && os(iOS)
  import BugKit
  import SwiftUI

  @MainActor
  final class StartAdoptionModel {
    var screenName = "home"
    var inCall = false
  }

  @MainActor
  func startAdoption(model: StartAdoptionModel) -> some View {
    var options = BugReporterOptions()
    options.dictation = true
    options.launchHookPrefix = "APP"
    let bugs = BugKit.start(prefix: "app", options: options, cloudKitContainer: "iCloud.com.example.BugKitReports") {
      hooks, log in
      hooks.screen = { model.screenName }
      hooks.context = { ["screen": .string(model.screenName)] }
      hooks.microphoneBusy = { model.inCall }
    }
    bugs.log.event("app_ready")
    return Text("Hello").bugReporting(bugs.reporter)
  }
#endif
