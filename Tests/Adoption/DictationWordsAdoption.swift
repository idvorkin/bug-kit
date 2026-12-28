// Compiled against the iOS SDK in CI: the guide's sample of naming the words Apple Speech should expect.
#if canImport(UIKit) && os(iOS)
  import BugKit

  @MainActor
  final class DictationWordsModel {
    var projectNames = ["Zorvane", "Quillimar Bay"]
  }

  @MainActor
  func dictationWordsAdoption(model: DictationWordsModel, log: SessionLog) -> (BugReporterHooks, NoteDictation) {
    let hooks = BugReporterHooks(
      logger: log.logger,
      dictationProvider: { AppleDictationProvider(words: model.projectNames, logger: log.logger) })
    // The app's own mic button takes the same factory.
    let dictation = NoteDictation(
      logger: log.logger,
      providerFactory: { AppleDictationProvider(words: model.projectNames, logger: log.logger) })
    return (hooks, dictation)
  }
#endif
