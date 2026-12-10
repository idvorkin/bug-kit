//  Story 076 (bug-7ah): where an app's traces go by default, the Cockpit's own host on port 8318, so no app writes a
//  collector's address in its source. Grabber, Exercise Analyzer and Magic Monitor each kept a copy of this rule
//  until it moved here (context-grabber bead context-grabber-jh9z).

import Foundation

public enum TraceCollector {
  /// Where the Cockpit's machine serves the collector's OTLP/HTTP intake.
  public static let port = 8318

  /// The collector the app sends to: what the person saved, else the Cockpit's host on `port`. An address they
  /// cleared stays cleared, so nothing saved (nil) and an empty address differ. Empty means tracing stays off.
  public static func address(saved: String?, cockpit: URL?) -> String {
    (saved ?? defaultAddress(cockpit: cockpit)).trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// `address(saved:cockpit:)` for an app that keeps its Cockpit address as text.
  public static func address(saved: String?, cockpit: String) -> String {
    (saved ?? defaultAddress(cockpit: cockpit)).trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// The Cockpit's host with its port swapped: empty when there is no https Cockpit to derive it from, or only a
  /// placeholder `.invalid` one (a simulator's).
  public static func defaultAddress(cockpit: URL?) -> String {
    guard let cockpit, cockpit.scheme?.lowercased() == "https", let host = cockpit.host?.lowercased(), !host.isEmpty,
      !host.hasSuffix(".invalid")
    else { return "" }
    var parts = URLComponents()
    parts.scheme = "https"
    parts.host = host
    parts.port = port
    parts.path = "/v1/traces"
    return parts.string ?? ""
  }

  /// `defaultAddress(cockpit:)` for a Cockpit address kept as text; spaces around it are ignored.
  public static func defaultAddress(cockpit: String) -> String {
    defaultAddress(cockpit: URL(string: cockpit.trimmingCharacters(in: .whitespacesAndNewlines)))
  }
}
