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
  /// found by theirs. Its digit and its letter must be within 64 characters: a look to the end of the run from every
  /// hyphen cost the square of its length.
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
      #"\b(?![0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-)(?=[\w-]{0,63}[0-9])(?=[\w-]{0,63}[A-Za-z])[\w-]{32,}"#,
    ].joined(separator: "|"))

  /// How far past the cut a key is looked for, so that one lying across the cut is recognised whole.
  private static let margin = 1_024

  /// The first `limit` characters of `text`, without its keys and codes. The cut comes first because reports are
  /// written on the main thread, and 930,000 characters held it for about a second.
  static func scrub(_ text: String, cutTo limit: Int) -> String {
    let start = text.prefix(limit + margin)
    var result = leaveOutSecrets(of: String(start))
    // A key halved at the end of `start` is not recognised. It can reach inside `limit`: when keys left out before it
    // move it there, or when it is itself longer than the margin.
    if start.endIndex < text.endIndex {
      let halved = result.reversed().prefix { $0.isASCII && ($0.isLetter || $0.isNumber) || $0 == "+" || $0 == "/" }
      result.removeLast(min(max(margin, halved.count), result.count))
    }
    return String(result.prefix(limit))
  }

  private static func leaveOutSecrets(of text: String) -> String {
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
    "password", "passcode", "passphrase", "pin", "otp", "secret", "token", "credential", "key", "apikey", "code",
    "pairing",
  ]

  /// Whether a field's own names ("pairingCode", "API key", "PINField", "Tokens") say that what is typed in it is a
  /// secret, whatever its shape. A label can be a whole text, so only its start is read.
  static func isNamed(by fieldNames: [String?]) -> Bool {
    fieldNames.compactMap { $0?.prefix(512) }.contains { name in
      // A word starts at a capital after a small letter, and at the last capital of a run ("PIN|Field"), unless that
      // capital only carries a plural's s ("PINs").
      let words = name.replacingOccurrences(
        of: "(?<=[a-z0-9])(?=[A-Z])|(?<=[A-Z])(?=[A-Z](?!s(?![a-z]))[a-z])", with: " ", options: .regularExpression
      ).lowercased().split { !$0.isLetter }
      return words.contains { word in
        names.contains(String(word)) || word.last == "s" && names.contains(String(word.dropLast()))
      }
    }
  }
}
