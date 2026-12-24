import Foundation

/// Whether a window shows, or has just shown, a screen that keeps itself out of reports (bug-d7ej). Apart from the
/// views so the host tests see it.
struct ReportKeepOutRule {
  static let note = "no screenshot: this screen keeps itself out"
  /// How long after the screen closed its window stays out: a picture is the last frame drawn, which can still show it.
  static let settle: TimeInterval = 1
  private var showing = 0
  private var closed: TimeInterval?

  mutating func showing(_ shows: Bool, at now: TimeInterval) {
    showing = max(0, showing + (shows ? 1 : -1))
    if !shows { closed = now }
  }

  func keepsOut(at now: TimeInterval) -> Bool {
    showing > 0 || closed.map { now - $0 < Self.settle } ?? false
  }
}

#if canImport(UIKit) && os(iOS)
  import SwiftUI
  import UIKit

  extension View {
    /// Keeps this screen out of BugKit's reports while it is in its window: no picture in a report the person opens or a
    /// launch hook saves, and an empty accessibility tree in every report, automatic ones too. The report's context
    /// says "no screenshot: this screen keeps itself out". The whole window is left out, and for a second after the
    /// screen closed, since the picture is the last frame drawn. Pass false while there is nothing to keep out.
    ///
    /// The note, the app's context and files, the session log and the interaction breadcrumbs are still attached.
    public func keptOutOfBugReports(_ keptOut: Bool = true) -> some View {
      background {
        if keptOut { KeepOutMarker().allowsHitTesting(false).accessibilityHidden(true) }
      }
    }
  }

  /// Which windows hold a marker. Asked of UIKit's own hierarchy, because `onDisappear` comes as a closing animation
  /// starts, while the screen is still in view.
  @MainActor
  enum ReportKeepOut {
    private final class Entry { var rule = ReportKeepOutRule() }
    private static let windows = NSMapTable<UIWindow, Entry>.weakToStrongObjects()

    static func marker(shows: Bool, in window: UIWindow) {
      let entry = windows.object(forKey: window) ?? Entry()
      entry.rule.showing(shows, at: ProcessInfo.processInfo.systemUptime)
      windows.setObject(entry, forKey: window)
    }

    static func keepsOut(_ window: UIWindow?) -> Bool {
      guard let window, let entry = windows.object(forKey: window) else { return false }
      return entry.rule.keepsOut(at: ProcessInfo.processInfo.systemUptime)
    }
  }

  private struct KeepOutMarker: UIViewRepresentable {
    func makeUIView(context: Context) -> MarkerView { MarkerView() }
    func updateUIView(_ view: MarkerView, context: Context) {}

    final class MarkerView: UIView {
      override func willMove(toWindow new: UIWindow?) {
        super.willMove(toWindow: new)
        guard new !== window else { return }
        if let window { ReportKeepOut.marker(shows: false, in: window) }
        if let new { ReportKeepOut.marker(shows: true, in: new) }
      }
    }
  }
#endif
