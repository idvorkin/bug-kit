//  Something an app wants said before an install is offered (story 110), such as what is gone while iOS replaces the
//  app, and the wait that its later choice starts. The rules are in `BugKitUpdateMonitor`; here is what an app uses, and
//  the dialog that comes before iOS's own question.

import Foundation

/// What to say before an install is offered, and the choice to put it off. Pass the same one to `.bugKitUpdates(…)`
/// and to `BugKitUpdatesLink`.
public struct BugKitInstallCaution: Equatable, Sendable {
  /// One sentence: "The watch app is gone for some minutes while iOS replaces it."
  public let sentence: String
  /// The main choice's name, which says when the person is asked again: "After my workout".
  public let later: String

  public init(_ sentence: String, later: String) {
    self.sentence = sentence; self.later = later
  }
}

extension BugKitUpdates {
  /// A good moment for an install has come, such as the end of a workout. Call it each time, also when nobody waits:
  /// - the wait that `BugKitInstallCaution.later` began is over, unless `moment` lies on an earlier calendar day than
  ///   that choice: the banner may come back, and the next opening asks;
  /// - on an iPhone or iPad, a Mac that installs builds by itself may replace an app that asks it to wait for a good
  ///   moment (`BugKitInstallAtGoodMoment` in its Info.plist), until the calendar day of `moment` ends.
  ///
  /// Pass `moment` when the app learns of it late: yesterday's workout is no good moment today. Call it from the app, not
  /// from an extension. Any thread, also in the background.
  public static func endInstallWait(at moment: Date = Date(), logger: BugLogger? = nil) {
    endInstallWait(at: moment, logger: logger, defaults: .standard, file: BugKitInstallMoment.file)
  }

  static func endInstallWait(at moment: Date, logger: BugLogger?, defaults: UserDefaults, file: URL?) {
    if let file {
      do {
        try BugKitInstallMoment.save(moment, to: file)
      } catch {
        logger?("updates", ["action": .string("install_moment_unsaved"), "error": .string("\(error)")])
      }
    }
    guard let since = defaults.object(forKey: BugKitUpdateMonitor.waitKey) as? Date,
      moment >= Calendar.current.startOfDay(for: since)
    else { return }
    defaults.removeObject(forKey: BugKitUpdateMonitor.waitKey)
    logger?("updates", ["action": .string("install_wait_over")])
    DispatchQueue.main.async { NotificationCenter.default.post(name: BugKitUpdateMonitor.changed, object: nil) }
  }
}

#if canImport(UIKit) && os(iOS) && !targetEnvironment(macCatalyst)
  import SwiftUI
  import UIKit

  /// "Build N is ready", the app's sentence, the later choice as the main button and *Install now*. UIKit's alert on
  /// top of whatever is up: a SwiftUI `.alert` on the root view closes the sheet the app has open.
  @MainActor
  final class BugKitCautionDialog: ObservableObject {
    /// In the window that asks; set by `Anchor`.
    fileprivate weak var anchor: UIView?
    private weak var alert: UIAlertController?
    private var build: CockpitBuild?

    /// False until SwiftUI has put the anchor into a window, which is later than the first `.task` of a view that
    /// appears in an app already in front. `Anchor.onWindow` tells when.
    var hasWindow: Bool { anchor?.window?.rootViewController != nil }

    /// False when it is open already or there is no window to open it in.
    func show(
      _ caution: BugKitInstallCaution, for build: CockpitBuild, later: @escaping () -> Void,
      install: @escaping () -> Void
    ) -> Bool {
      guard alert == nil, let root = anchor?.window?.rootViewController else { return false }
      let alert = UIAlertController(
        title: BugKitUpdates.readyLine(build), message: caution.sentence, preferredStyle: .alert)
      // The answer lets go of the alert first, since what it changes ends in `close`.
      let main = UIAlertAction(title: caution.later, style: .default) { [weak self] _ in
        self?.alert = nil
        later()
      }
      alert.addAction(main)
      alert.addAction(
        UIAlertAction(title: "Install now", style: .default) { [weak self] _ in
          self?.alert = nil
          install()
        })
      alert.preferredAction = main
      self.alert = alert
      self.build = build
      var top = root
      while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
      top.present(alert, animated: true)
      return true
    }

    /// Closes it unanswered when `offer` is no longer the build it asks about: the app is busy, or the build was
    /// taken back or followed by a newer one. Returns whether it closed.
    func close(unlessFor offer: CockpitBuild?) -> Bool {
      guard alert != nil, build?.name != offer?.name else { return false }
      return close()
    }

    /// Closes it unanswered. Not animated, so that a dialog about a newer build can follow at once. It stays under a
    /// screen that opened on top of it: a bug report being written there makes the app busy, and closing the dialog
    /// would take the report with it. Returns whether no dialog is left open.
    func close() -> Bool {
      guard let alert else { return true }
      guard alert.presentedViewController == nil else { return false }
      alert.dismiss(animated: false)
      self.alert = nil
      return true
    }

    /// Tells the dialog which window it belongs to, without `UIApplication.shared`, which an app extension can't use.
    struct Anchor: UIViewRepresentable {
      let dialog: BugKitCautionDialog
      /// The dialog can open now.
      var onWindow: @MainActor () -> Void = {}

      final class Mark: UIView {
        var onWindow: @MainActor () -> Void = {}

        override func didMoveToWindow() {
          super.didMoveToWindow()
          // Not at once: SwiftUI is still putting its views into the window, and may not change state meanwhile.
          if window != nil { Task { onWindow() } }
        }
      }

      func makeUIView(context: Context) -> Mark {
        let view = Mark()
        view.isUserInteractionEnabled = false
        updateUIView(view, context: context)
        return view
      }

      func updateUIView(_ view: Mark, context: Context) {
        dialog.anchor = view
        view.onWindow = onWindow
      }
    }
  }
#endif
