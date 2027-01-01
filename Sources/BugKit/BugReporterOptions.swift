import Foundation

/// What a `BugReporter` does beyond the core (a shake, the dialog, the report on disk). Each option comes from one
/// of the apps; the defaults are what every app wants, the rest is opt-in.
public struct BugReporterOptions: Equatable, Sendable {
  /// iOS's own shake gesture (a hard shake). EA, CG.
  public var systemShake = true
  /// A gentle shake read from Core Motion, three quick flicks (CG story 146, #164). Runs while any of the app's
  /// windows is active and logs `shake` with the peak force.
  public var gentleShake = true
  /// ⌘I on a hardware keyboard (MM story 040, the iPad).
  public var commandI = true
  /// Keys in the dialog: ⌘Return logs, ⇧⌘Return logs and opens another, Escape cancels (MM stories 040, 061).
  public var dialogKeys = true
  /// What "Log it and another" does next; see `BugReportFlow.AnotherStyle`.
  public var another: BugReportFlow.AnotherStyle = .keepMoment
  /// A microphone button that speaks the note (CG #239). Needs `NSSpeechRecognitionUsageDescription` and
  /// `NSMicrophoneUsageDescription` in Info.plist, so it is off by default.
  public var dictation = false
  /// A line under the note saying where the report goes, e.g. "Nothing leaves this iPad." (MM story 062).
  public var privacyNote: String?
  /// The note field's placeholder.
  public var placeholder = "What went wrong? One line is enough"
  /// Copy the session log into the report's folder as `session.jsonl` (MM story 040).
  public var copySessionLog = false
  /// Write `report.json` in the report's folder too (MM story 040).
  public var writeReportJSON = false
  /// Capture the screen before opening the report dialog and for automatic and launch-hook reports. To leave out one
  /// screen, such as one that shows a key, mark it with `.keptOutOfBugReports()` instead. This does not filter files
  /// supplied by the app's extraFiles hook.
  public var captureScreenshots = true
  /// Rich diagnostics, on in every app by default (VISION): log touch/gesture, UIKit control and scene breadcrumbs and
  /// attach the most recent ones to reports (`interactions.jsonl`), and attach the app's public UIKit
  /// view/accessibility metadata captured before the report dialog opens (`accessibility.json`), with typed text and
  /// values but no password field, key or pairing code; SwiftUI's virtual AX tree may be incomplete. Off turns both off.
  public var richDiagnostics = true
  /// Maximum recent interaction events per report (clamped to 1...1,000).
  public var interactionLimit = 200
  /// Errors in the dialog (dictation's, a failed save's) get a Copy error button that copies the message, where, the
  /// build and the state (CG's ProblemView, bug-kit#7). Off shows the message as plain red text; a failed save keeps
  /// its Copy note button either way.
  public var copyableErrors = true
  /// Environment variable prefix for the simulator hooks (`<PREFIX>_BUG`, `<PREFIX>_SHAKE_AFTER`); nil for none.
  public var launchHookPrefix: String?
  /// Limits for `BugReporter.autoReport`: one report per reason per window, and a cap on the copied files.
  public var auto = BugAutoReportOptions()

  public init() {}

  /// Lazy gate shared by every capture path, so disabled capture never renders.
  func screenshot<T>(_ capture: () -> T?) -> T? { captureScreenshots ? capture() : nil }
}
