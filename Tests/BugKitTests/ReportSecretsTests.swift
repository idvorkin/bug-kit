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
    #expect(ReportSecrets.scrub(typed) == kept)
  }

  @Test(arguments: [
    "Did 24 swings at 16 kg, then rested for 90 seconds",
    "Report 6F1C2B7A-1111-4222-8333-944455556666 at 14:30",
    "https://example.com/a-page-about-pair-programming-and-other-things",
    "/Users/Shared/Reports2026/BugKit/Evidence/Screen12/Notes.txt",
    "42 %",
  ])
  func ordinaryWordsAndValuesStay(typed: String) {
    #expect(ReportSecrets.scrub(typed) == typed)
  }

  @Test func aCockpitPairingCodeIsLeftOutOnceThePairingStarted() async throws {
    let answer = #"{"code": "QX7Z", "handle": "ph_x", "expires_at": "2026-12-31T18:05:00+00:00"}"#
    let client = CockpitPairingClient { request in
      (
        Data(answer.utf8),
        HTTPURLResponse(url: request.url!, statusCode: 201, httpVersion: nil, headerFields: nil)!
      )
    }
    #expect(ReportSecrets.scrub("Waiting for you… code QX7Z") == "Waiting for you… code QX7Z")
    _ = try await client.start(
      CockpitPairingRequest(
        app: "example-app", appLabel: "Example", scopes: ["ledger:write"], appVersion: "1.0 (1)", platform: .iOS),
      device: CockpitDevice(deviceID: "d", label: "Example iPhone", cockpit: nil),
      at: URL(string: "https://box.example.com")!)
    #expect(ReportSecrets.scrub("Waiting for you… code QX7Z") == "Waiting for you… code [left out]")
    #expect(ReportSecrets.scrub("QX7ZA") == "QX7ZA")
    #expect(ReportSecrets.scrub("app://pair?code=QX7Z&host=box") == "app://pair?code=[left out]&host=box")
  }

  @Test(arguments: ["pairingCode", "API key", "login-password", "PIN"])
  func aFieldNamedForASecretIsOne(name: String) {
    #expect(ReportSecrets.isNamed(by: [nil, name]))
  }

  @Test func otherFieldsAreNotSecrets() {
    #expect(!ReportSecrets.isNamed(by: ["report-note", "Shopping list", "keyboard", "Barcode", nil]))
  }
}
