//  Install, judged (story 036, bug-cz4), the SwiftUI side shared by the banner and Updates: open the build's link
//  through SwiftUI's `openURL` with its result, watch for the app leaving the foreground (the install prompt), log
//  `install_open`, and on a refusal or a missing prompt show a copyable error with *Install from Safari*. A refusal
//  also opens the Cockpit's builds page by itself. The judging is `BugKitInstallOutcome` (Foundation, host-tested).

#if canImport(UIKit) && os(iOS)
  import SwiftUI

  @MainActor final class BugKitInstallTracker: ObservableObject {
    @Published private(set) var problem: BugProblem?
    @Published private(set) var buildsPage: URL?
    private var leftApp = false
    private var waiting: Task<Void, Never>?

    /// Any phase but active, while a tap is waiting, means the install prompt took the foreground.
    func sceneChanged(_ phase: ScenePhase) {
      if phase != .active { leftApp = true }
    }

    func install(
      _ build: CockpitBuild, cockpit: URL?, running: BugKitRunningBuild, openURL: OpenURLAction,
      log: @escaping ([String: JSONValue]) -> Void
    ) {
      guard let url = build.installURL else { return }
      let page = BugKitUpdates.buildsPage(cockpit: cockpit, build: build)
      waiting?.cancel()
      problem = nil
      buildsPage = nil
      leftApp = false
      openURL(url) { [weak self] accepted in
        guard let self else { return }
        guard accepted else {
          let outcome = BugKitInstallOutcome.refused
          self.problem = outcome.problem(build: build, running: running, buildsPage: page)
          self.buildsPage = page
          guard let page else {
            log(outcome.fields(build: build, accepted: false, leftApp: false, buildsPage: nil, openedBuildsPage: nil))
            return
          }
          openURL(page) { opened in
            log(
              outcome.fields(build: build, accepted: false, leftApp: false, buildsPage: page, openedBuildsPage: opened))
          }
          return
        }
        self.waiting = Task { [weak self] in
          try? await Task.sleep(nanoseconds: UInt64(BugKitUpdates.installPromptWait * 1_000_000_000))
          guard let self, !Task.isCancelled else { return }
          let left = self.leftApp
          let outcome = BugKitInstallOutcome(accepted: true, leftApp: left)
          log(outcome.fields(build: build, accepted: true, leftApp: left, buildsPage: page, openedBuildsPage: nil))
          self.problem = outcome.problem(build: build, running: running, buildsPage: page)
          self.buildsPage = self.problem == nil ? nil : page
        }
      }
    }

    func openBuildsPage(openURL: OpenURLAction, log: @escaping ([String: JSONValue]) -> Void) {
      guard let page = buildsPage else { return }
      openURL(page) { opened in
        log(["action": .string("open_builds_page"), "url": .string(page.absoluteString), "accepted": .bool(opened)])
      }
    }
  }

  /// The copyable error and *Install from Safari*, under the banner or at the top of Updates.
  struct BugKitInstallProblemView: View {
    @ObservedObject var tracker: BugKitInstallTracker
    let logger: BugLogger?
    let log: ([String: JSONValue]) -> Void
    @Environment(\.openURL) private var openURL

    var body: some View {
      if let problem = tracker.problem {
        VStack(alignment: .leading, spacing: 4) {
          BugProblemView(problem: problem, logger: logger)
          if tracker.buildsPage != nil {
            Button("Install from Safari") { tracker.openBuildsPage(openURL: openURL, log: log) }
              .font(.footnote.weight(.semibold))
              .buttonStyle(.borderless)
              .accessibilityIdentifier("bugkit-install-from-safari")
          }
        }
        .accessibilityIdentifier("bugkit-install-problem")
      }
    }
  }
#endif
