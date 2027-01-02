import Foundation

/// The Engine was called the Cockpit, and code, addresses and log lines still say so. A reason written for the log or
/// sent by the server is shown with the name people know.
enum BugKitEngineName {
  static func shown(_ reason: String) -> String {
    reason.replacingOccurrences(of: #"\bCockpit\b"#, with: "Engine", options: .regularExpression)
  }
}
