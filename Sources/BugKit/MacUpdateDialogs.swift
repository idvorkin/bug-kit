//  The question before a restart, and the reason there is none, for a press from the menu, where no banner may show
//  (story 105).

#if os(macOS)
  import AppKit

  @MainActor
  enum MacUpdateDialogs {
    static var isOpen: Bool { MacAppKit.hasDialog }

    /// `restart` nil: it only says something. An AppKit dialog needs no window, so `showWindow` isn't called.
    static func ask(_ title: String, _ words: String, showWindow: () -> Void, restart: (() -> Void)?) {
      let alert = NSAlert()
      alert.messageText = title
      alert.informativeText = words
      if restart != nil { alert.addButton(withTitle: "Restart") }
      alert.addButton(withTitle: restart == nil ? "OK" : "Cancel")
      NSApplication.shared.activate(ignoringOtherApps: true)
      if alert.runModal() == .alertFirstButtonReturn { restart?() }
    }

    static func show(_ problem: BugProblem, logger: BugLogger?, showWindow: () -> Void) {
      let alert = NSAlert()
      alert.alertStyle = .warning
      alert.messageText = "Restart to update"
      alert.informativeText = problem.message
      alert.addButton(withTitle: "OK")
      alert.addButton(withTitle: "Copy error")
      NSApplication.shared.activate(ignoringOtherApps: true)
      Task { await BugProblemFiler.current?.file(problem) }
      guard alert.runModal() == .alertSecondButtonReturn else { return }
      putOnPasteboard(problem.copyText)
      logger?("ui", ["action": "copy_error", "from": "tap", "where": .string(problem.context)])
    }
  }
#elseif targetEnvironment(macCatalyst)
  import SwiftUI
  import UIKit

  @MainActor
  enum MacUpdateDialogs {
    private static var scenes: [UIWindowScene] {
      UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    }

    static var isOpen: Bool {
      scenes.flatMap(\.windows).contains { $0.rootViewController?.presentedViewController != nil }
    }

    /// `restart` nil: it only says something.
    static func ask(_ title: String, _ words: String, showWindow: () -> Void, restart: (() -> Void)?) {
      let alert = UIAlertController(title: title, message: words, preferredStyle: .alert)
      alert.addAction(UIAlertAction(title: restart == nil ? "OK" : "Cancel", style: .cancel))
      if let restart { alert.addAction(UIAlertAction(title: "Restart", style: .destructive) { _ in restart() }) }
      present(alert, showWindow: showWindow)
    }

    static func show(_ problem: BugProblem, logger: BugLogger?, showWindow: () -> Void) {
      let shown = UIHostingController(rootView: MacUpdateProblem(problem: problem, logger: logger))
      shown.modalPresentationStyle = .formSheet
      present(shown, showWindow: showWindow)
    }

    /// What is on top in the window in use: of several in front, the one macOS draws as active.
    private static var topController: UIViewController? {
      let front = scenes.filter { $0.activationState == .foregroundActive }.compactMap(\.keyWindow)
      var top = (front.first { $0.traitCollection.activeAppearance == .active } ?? front.first)?.rootViewController
      while let next = top?.presentedViewController { top = next }
      return top
    }

    private static func present(_ shown: UIViewController, showWindow: () -> Void) {
      if let top = topController { return top.present(shown, animated: true) }
      showWindow()
      Task {
        for _ in 0..<20 {
          try? await Task.sleep(for: .milliseconds(250))
          if let top = topController { return top.present(shown, animated: true) }
        }
      }
    }
  }

  private struct MacUpdateProblem: View {
    let problem: BugProblem
    let logger: BugLogger?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
      NavigationStack {
        ScrollView { BugProblemView(problem: problem, logger: logger).padding() }
          .navigationTitle("Restart to update")
          .navigationBarTitleDisplayMode(.inline)
          .toolbar {
            ToolbarItem(placement: .confirmationAction) {
              Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
          }
      }
    }
  }
#endif
