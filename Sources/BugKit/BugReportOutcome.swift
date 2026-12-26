import Foundation

/// What became of a report the person opened (#120), so an app can confirm exactly that ("Sent ✓") instead of
/// assuming a closed dialog means a saved report. `BugReporter` publishes each one as `lastOutcome` and passes it
/// to `onOutcome`. Outcomes arrive in the order they finish, not the order the person acted: a save finishes
/// asynchronously, so a report's `saved` or `failed` can arrive after a later `cancelled` (say, "Log it and another"
/// then Cancel). Show "Sent ✓" on any `saved` rather than resolving on the first outcome after opening the dialog.
public enum BugReportOutcome: Equatable, Sendable {
  /// bugs.jsonl holds the report, so the listener files it. `queued`: the writer's delivery (CloudKit) took it to
  /// upload; false when the app has no delivery or the hand-off failed (the report stays local and is pulled from
  /// the device). The upload itself happens later and is not reported here.
  case saved(id: UUID, queued: Bool)
  /// bugs.jsonl did not take the report from the dialog, or from `saveChecked`: nothing will file it, and it is not
  /// uploaded, because the dialog stays open with its note and the person can log it again as a new report. (A report
  /// with no dialog, such as an automatic one, has no outcome here and is still handed to the delivery.)
  case failed(id: UUID)
  /// The dialog closed (Cancel, a swipe down, or a dialog the system removed) without saving its current note, or an
  /// open could not show it (no window, or the presentation was dropped).
  /// It says nothing about reports already logged from the dialog: each gets its own `saved` or `failed`, which can
  /// arrive after this `cancelled` because saves finish asynchronously.
  case cancelled

  /// True for `saved`.
  public var isSaved: Bool {
    if case .saved = self { return true }
    return false
  }
}

/// What `BugReportWriter.saveChecked` did, for an app with a report sheet of its own (bug-ewd0).
public struct BugReportSaveResult: Equatable, Sendable {
  /// A step of the save that failed, as the log's `error` event names it.
  public struct Failure: Equatable, Sendable {
    /// `bug_index` (bugs.jsonl: the report is lost), or what the report lacks: `bug_folder` (all its files),
    /// `bug_screenshot`, `bug_extra_files`, `bug_diagnostics`, `bug_session_log`, `bug_report_json`.
    public var step: String
    public var message: String

    public init(step: String, message: String) { self.step = step; self.message = message }
  }

  public var report: BugReport
  /// `.saved` or `.failed`. Keep the note until it is `.saved`.
  public var outcome: BugReportOutcome
  /// Empty when everything was saved. A saved report can lack part of its evidence.
  public var failures: [Failure]

  public init(report: BugReport, outcome: BugReportOutcome, failures: [Failure] = []) {
    self.report = report; self.outcome = outcome; self.failures = failures
  }

  /// bugs.jsonl holds the report, so it will be filed.
  public var isSaved: Bool { outcome.isSaved }
}
