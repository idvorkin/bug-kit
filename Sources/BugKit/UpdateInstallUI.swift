//  Install, judged (story 036, bug-cz4), the SwiftUI side shared by the banner and Updates: open the build's link
//  through SwiftUI's `openURL` with its result, watch for the app resigning active (the install prompt), log
//  `install_open` and `install_prompt`, and on a refusal or a missing prompt show a copyable error with *Install
//  from Safari*. A refusal also opens the Cockpit's builds page by itself. The judging is `BugKitInstallOutcome` (Foundation, host-tested).

#if canImport(UIKit) && os(iOS)
  import SwiftUI

  @MainActor final class BugKitInstallTracker: ObservableObject {
    @Published private(set) var problem: BugProblem?
    @Published private(set) var buildsPage: URL?
    /// The tap whose prompt is being waited for, and whether the app has resigned active since.
    private var pending: (build: CockpitBuild, log: ([String: JSONValue]) -> Void)?
    private var leftApp = false
    private var waiting: Task<Void, Never>?
    private var tap = 0
    // Set once in init and read only by deinit, to remove it.
    nonisolated(unsafe) private var observer: NSObjectProtocol?

    init() {
      // The install prompt is a system alert, so the app resigns active under it. Observed directly, not through
      // scenePhase, which a sheet (Updates opened from the banner) may not pass on.
      observer = NotificationCenter.default.addObserver(
        forName: UIApplication.willResignActiveNotification, object: nil, queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated { self?.leftApp = true }
      }
    }

    deinit {
      if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    /// `automatic`: iOS's question opened by itself (story 104), so a refusal shows its error but doesn't take the
    /// person to Safari, which they didn't ask for.
    func install(
      _ build: CockpitBuild, cockpit: URL?, running: BugKitRunningBuild, openURL: OpenURLAction,
      automatic: Bool = false, log: @escaping ([String: JSONValue]) -> Void
    ) {
      guard let url = build.installURL else { return }
      let page = BugKitUpdates.buildsPage(cockpit: cockpit)
      // A tap before the last one's wait is over: log that one as it stood, so every tap has its event.
      if let earlier = pending {
        earlier.log(
          BugKitInstallOutcome(accepted: true, leftApp: leftApp)
            .promptFields(build: earlier.build, leftApp: leftApp, superseded: true))
      }
      waiting?.cancel()
      pending = nil
      problem = nil
      buildsPage = nil
      leftApp = false
      tap += 1
      let current = tap
      openURL(url) { [weak self] accepted in
        guard let self else { return }
        guard self.tap == current else {
          log(BugKitUpdates.installOpenFields(build: build, accepted: accepted))
          if accepted {
            log(BugKitInstallOutcome.noPrompt.promptFields(build: build, leftApp: false, superseded: true))
          }
          return
        }
        guard accepted else {
          let outcome = BugKitInstallOutcome.refused
          self.problem = outcome.problem(build: build, running: running, buildsPage: page)
          self.buildsPage = page
          guard let page, !automatic else {
            log(BugKitUpdates.installOpenFields(build: build, accepted: false))
            return
          }
          openURL(page) { opened in
            log(
              BugKitUpdates.installOpenFields(build: build, accepted: false, buildsPage: page, openedBuildsPage: opened)
            )
          }
          return
        }
        log(BugKitUpdates.installOpenFields(build: build, accepted: true))
        self.pending = (build, log)
        self.waiting = Task { [weak self] in
          try? await Task.sleep(nanoseconds: UInt64(BugKitUpdates.installPromptWait * 1_000_000_000))
          guard let self, !Task.isCancelled else { return }
          let left = self.leftApp
          let outcome = BugKitInstallOutcome(accepted: true, leftApp: left)
          self.pending = nil
          log(outcome.promptFields(build: build, leftApp: left))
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
    /// The app is busy (story 103): the error stays copyable, but nothing installs.
    var waits = false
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
              .disabled(waits)
              .accessibilityIdentifier("bugkit-install-from-safari")
          }
        }
        // A container of its own, or its identifier takes the place of the buttons' inside it.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("bugkit-install-problem")
      }
    }
  }
#endif
