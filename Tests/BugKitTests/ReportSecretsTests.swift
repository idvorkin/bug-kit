import Foundation
import Testing

@testable import BugKit

/// The owner's choice of 2026-12-31: the list of what was on screen holds typed text and values, but no keys and no
/// pairing codes (story 017). Every key here is made up.
@Suite struct ReportSecretsTests {
  @Test(arguments: [
    ("sk-or-v1-0a1b2c3d4e5f60718293a4b5c6d7e8f9", "[left out]"),
    ("My key is 0123456789abcdef0123456789abcdef01234567.", "My key is [left out]."),
    ("ghp_abcdefghijklmnopqrstuvwxyzABCDEFGHIJ", "[left out]"),
    ("Authorization: Bearer abc.def/ghi+jkl=", "Authorization: [left out]"),
    ("eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiJmYWtlIn0.c2lnbmF0dXJl ok", "[left out] ok"),
    ("-----BEGIN PRIVATE KEY-----\nMIIfake\n-----END PRIVATE KEY-----\nafter", "[left out]\nafter"),
    ("app://pair?code=ABC234&host=box", "app://pair?code=[left out]&host=box"),
    ("Secret wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY ok", "Secret [left out] ok"),
    ("AWS_SECRET_ACCESS_KEY=wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY", "AWS_SECRET_ACCESS_KEY=[left out]"),
    ("My key is wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY.", "My key is [left out]."),
    ("https://example.com/a?access_token=abcd1234", "https://example.com/a?access_token=[left out]"),
    ("Secret q7Zt/4Lm+Xc2Vb8Nk/0PwRs5Yd+Ue1Gh3JfA6iO9aQ== ok", "Secret [left out] ok"),
  ])
  func aKeyIsLeftOut(typed: String, kept: String) {
    #expect(ReportSecrets.scrub(typed, cutTo: 4_096) == kept)
  }

  @Test(arguments: [
    "Did 24 swings at 16 kg, then rested for 90 seconds",
    "Report 6F1C2B7A-1111-4222-8333-944455556666 at 14:30",
    "https://example.com/a-page-about-pair-programming-and-other-things",
    "/Users/Shared/Reports2026/BugKit/Evidence/Screen12/Notes.txt",
    "42 %",
  ])
  func ordinaryWordsAndValuesStay(typed: String) {
    #expect(ReportSecrets.scrub(typed, cutTo: 4_096) == typed)
  }

  @Test func aCockpitPairingCodeIsLeftOutOnceThePairingStarted() async throws {
    let answer = #"{"code": "QX7Z", "handle": "ph_x", "expires_at": "2026-12-31T18:05:00+00:00"}"#
    let client = CockpitPairingClient { request in
      (
        Data(answer.utf8),
        HTTPURLResponse(url: request.url!, statusCode: 201, httpVersion: nil, headerFields: nil)!
      )
    }
    #expect(ReportSecrets.scrub("Waiting for you… code QX7Z", cutTo: 4_096) == "Waiting for you… code QX7Z")
    _ = try await client.start(
      CockpitPairingRequest(
        app: "example-app", appLabel: "Example", scopes: ["ledger:write"], appVersion: "1.0 (1)", platform: .iOS),
      device: CockpitDevice(deviceID: "d", label: "Example iPhone", cockpit: nil),
      at: URL(string: "https://box.example.com")!)
    #expect(ReportSecrets.scrub("Waiting for you… code QX7Z", cutTo: 4_096) == "Waiting for you… code [left out]")
    #expect(ReportSecrets.scrub("QX7ZA", cutTo: 4_096) == "QX7ZA")
    #expect(ReportSecrets.scrub("app://pair?code=QX7Z&host=box", cutTo: 4_096) == "app://pair?code=[left out]&host=box")
  }

  private static let prose = "Did 24 swings at 16 kg, then rested for 90 seconds. "
  /// The start of this key is not recognised, nor is it one unbroken run: only the margin past the cut keeps it out.
  private static let joinedKey = "sk-proj-Ab3_dE6-gH9_kL2mN5pQ8rS1tU4vW7xY0z"

  private static func repeated(_ words: String, to count: Int) -> String {
    String(String(repeating: words, count: count / words.count + 1).prefix(count))
  }

  /// Bead bug-7zx6: a report is written on the main thread, where 930,000 characters took about a second. The thread's
  /// own processor time is measured, which a busy Mac does not stretch.
  @Test(arguments: [(prose, 930_000), ("a-", 40_000)])
  func aVeryLongTextCostsLittleAndKeepsItsStart(words: String, count: Int) {
    let text = Self.repeated(words, to: count)
    func threadSeconds() -> Double {
      var time = timespec()
      clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
      return Double(time.tv_sec) + Double(time.tv_nsec) / 1e9
    }
    let before = threadSeconds()
    let kept = ReportSecrets.scrub(text, cutTo: 4_096)
    let seconds = threadSeconds() - before
    #expect(seconds < 0.3)
    #expect(kept == text.prefix(4_096))
  }

  /// Bead bug-7zx6: one key lies across the cut; and one lies where the reading stops, 5,120 characters in, after many
  /// keys that move its start to inside the limit when they are left out.
  @Test(arguments: [
    repeated(prose, to: 4_083) + " \(joinedKey) " + repeated(prose, to: 5_000),
    repeated(repeated("Key \(joinedKey) then ", to: 4_500) + " " + prose, to: 5_105) + " \(joinedKey) "
      + repeated(prose, to: 5_000),
  ])
  func noPieceOfAKeyIsLeftWhereALongTextIsCut(text: String) {
    let kept = ReportSecrets.scrub(text, cutTo: 4_096)
    #expect(!kept.contains("Ab3"))
    #expect(kept.count <= 4_096 && kept.hasPrefix(text.prefix(4)))
  }

  /// Bead bug-7zx6: a key so long that its end is never read. Between its + and / are stretches shorter than 32
  /// characters, which are no key by themselves, and longer ones, which are.
  @Test func noPieceOfAKeyLongerThanWhatIsReadIsLeft() {
    let words = Self.repeated(Self.prose, to: 3_000) + " "
    let stretches = "q7Zt/4Lm+Xc2Vb8Nk/0PwRs5YdUe1Gh3JfA6iO9aQ7bT4mK2xL8vN5cR1+"
    let text = words + String(repeating: stretches, count: 60) + "Zg== " + Self.repeated(Self.prose, to: 5_000)
    #expect(ReportSecrets.scrub(text, cutTo: 4_096) == words)
  }

  /// Bead bug-7zx6: keys whose long last stretch runs past what is read, after a short start that is no key by itself.
  /// The first two are sign-in tokens with the shortest usual header, whose third part is never read.
  @Test(arguments: [
    "eyJhbGciOiJIUzI1NiJ9.", "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiJpZ29y_", "sk-proj-Ab3_", "Bearer Ab3.", "Ab3_dE6-",
  ])
  func noShortStartOfAKeyLongerThanWhatIsReadIsLeft(start: String) {
    let words = Self.repeated(Self.prose, to: 3_500) + " "
    let key = start + Self.repeated("q7Zt4LmXc2Vb8Nk0PwRs5Yd", to: 2_400)
    let text = words + key + ".c2lnbmF0dXJl " + Self.repeated(Self.prose, to: 5_000)
    #expect(ReportSecrets.scrub(text, cutTo: 4_096) == words)
  }

  @Test(arguments: [
    "pairingCode", "API key", "login-password", "PIN", "PINField", "AWSKey", "openAIKey", "APIKeysView", "Tokens",
    "Passwords", "userPINs", "PINsField", "APIkey", "APIkeyField", "My APIkeys", "AWSkey",
    repeated(prose, to: 600) + "Then enter your passcode",
  ])
  func aFieldNamedForASecretIsOne(name: String) {
    #expect(ReportSecrets.isNamed(by: [nil, name]))
  }

  @Test func otherFieldsAreNotSecrets() {
    #expect(
      !ReportSecrets.isNamed(by: ["report-note", "Shopping list", "keyboard", "Barcode", "URLField", "PDFNotes", nil]))
  }
}
