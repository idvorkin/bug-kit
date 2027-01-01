import Foundation

/// What a report's list of the screen leaves out of the words it holds: keys, sign-in tokens and pairing codes.
/// Password fields never get here (`AccessibilitySnapshot` drops them whole).
enum ReportSecrets {
  static let leftOut = "[left out]"
  private static let lock = NSLock()
  nonisolated(unsafe) private static var codes: [String] = []  // guarded by `lock`

  /// A pairing code has no shape of its own ("4F2K" could be any word), so the pairing clients name theirs here.
  static func keepOut(code: String) {
    guard !code.isEmpty else { return }
    lock.lock()
    defer { lock.unlock() }
    if !codes.contains(code) { codes.append(code) }
  }

  /// A run of 32 or more letters and digits counts as a key whoever issued it. A UUID does not: reports and logs are
  /// found by theirs.
  private static let keys = try! NSRegularExpression(
    pattern: [
      #"-----BEGIN [A-Z ]*PRIVATE KEY-----[\s\S]*?(?:-----END [A-Z ]*PRIVATE KEY-----|\z)"#,
      #"\beyJ[\w-]+\.[\w-]+\.[\w-]+"#,
      #"\b(?:sk|pk|rk|xox[a-z]|gh[a-z]|github_pat)[-_][\w-]{16,}"#,
      #"\bAKIA[0-9A-Z]{16}\b"#,
      #"(?i:\bbearer\s+)\S{8,}"#,
      #"(?i:(?<=[?&_-](?:code|key|token)=))[^&\s]+"#,
      #"(?<![A-Za-z0-9/+._-])(?=[A-Za-z0-9/+]*[a-z])(?=[A-Za-z0-9/+]*[A-Z])(?=[A-Za-z0-9/+]*[0-9])[A-Za-z0-9/+]{40}(?![A-Za-z0-9/+=_-]|\.[A-Za-z0-9/+=_-])"#,
      #"(?<![A-Za-z0-9+/])[A-Za-z0-9+/]{32,}={1,2}(?![A-Za-z0-9+/=])"#,
      #"\b(?![0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-)(?=[\w-]*[0-9])(?=[\w-]*[A-Za-z])[\w-]{32,}"#,
    ].joined(separator: "|"))

  static func scrub(_ text: String) -> String {
    lock.lock()
    let known = codes
    lock.unlock()
    // Keys go first: one of their patterns would match the start of a `leftOut` put into a link.
    var result = keys.stringByReplacingMatches(
      in: text, range: NSRange(text.startIndex..., in: text), withTemplate: leftOut)
    for code in known where result.contains(code) {
      result = result.replacingOccurrences(
        of: "(?<![A-Za-z0-9])\(NSRegularExpression.escapedPattern(for: code))(?![A-Za-z0-9])", with: leftOut,
        options: .regularExpression)
    }
    return result
  }

  private static let names: Set<String> = [
    "password", "passcode", "passphrase", "pin", "otp", "secret", "token", "credential", "credentials", "key", "keys",
    "apikey", "code", "codes", "pairing",
  ]

  /// Whether a field's own names ("pairingCode", "API key") say that what is typed in it is a secret, whatever its
  /// shape.
  static func isNamed(by fieldNames: [String?]) -> Bool {
    fieldNames.compactMap { $0 }.contains { name in
      let words = name.replacingOccurrences(of: "([a-z0-9])([A-Z])", with: "$1 $2", options: .regularExpression)
        .lowercased().split { !$0.isLetter }
      return words.contains { names.contains(String($0)) }
    }
  }
}
