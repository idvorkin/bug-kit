#if canImport(UIKit) && os(iOS)
  import Speech
  import Testing
  @testable import BugKit

  // Only the request is made: no recognizer, no permission and no microphone.
  @MainActor
  @Suite struct AppleDictationWordsTests {
    private func provider(_ words: [String]) -> AppleDictationProvider {
      AppleDictationProvider(words: words, logger: { _, _ in })
    }

    @Test func withoutWordsTheRequestIsAsBefore() {
      let request = AppleDictationProvider(logger: { _, _ in }).makeRequest(onDevice: true)
      #expect(request.contextualStrings.isEmpty)
      #expect(request.shouldReportPartialResults)
      #expect(request.requiresOnDeviceRecognition)
      #expect(!provider([]).makeRequest(onDevice: false).requiresOnDeviceRecognition)
    }

    @Test func theRequestGetsTheWordsInOrder() {
      let words = ["Zorvane", "Quillimar Bay", "Abbelix"]
      #expect(provider(words).makeRequest(onDevice: true).contextualStrings == words)
    }

    @Test func theRequestGetsAtMostAHundredWords() {
      let words = (1...130).map { "Plindor \($0)" }
      #expect(provider(words).makeRequest(onDevice: true).contextualStrings == Array(words.prefix(100)))
    }
  }
#endif
