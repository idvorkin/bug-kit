#if canImport(UIKit) && os(iOS)
  import Testing
  import UIKit

  @testable import BugKit

  // bug-pqh5: the dialog said "Problem logged. Thanks." and dropped the note when bugs.jsonl had not taken the report.
  @MainActor @Suite(.serialized) struct ReportSaveDialogTests {
    @Test func aReportThatWasNotSavedKeepsItsWordsInTheDialogUntilItIs() async throws {
      let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
      let original = scene.windows.first { $0.isKeyWindow }
      let window = UIWindow(windowScene: scene)
      window.rootViewController = UIViewController()
      window.makeKeyAndVisible()
      defer { window.isHidden = true; original?.makeKeyAndVisible() }
      let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(at: root) }
      let store = BugStore(documents: root)
      // The index cannot be written: it links into a folder that is not there.
      try FileManager.default.createSymbolicLink(
        at: store.index, withDestinationURL: root.appendingPathComponent("missing/bugs.jsonl"))
      var options = BugReporterOptions()
      options.gentleShake = false
      let reporter = BugReporter(hooks: BugReporterHooks(logger: { _, _ in }), options: options, store: store)
      reporter.open(from: .button)
      reporter.flow.note = "the timer skipped a rest"
      reporter.log(another: false)
      for _ in 0..<150 where reporter.lastOutcome == nil { try await Task.sleep(for: .milliseconds(20)) }
      #expect(reporter.lastOutcome?.isSaved == false)
      #expect(reporter.lastStatus?.hasPrefix("Problem logged") == false)
      #expect(reporter.flow.isPresented)
      #expect(reporter.flow.note == "the timer skipped a rest")

      try FileManager.default.removeItem(at: store.index)
      reporter.log(another: false)
      for _ in 0..<150 where reporter.flow.isPresented || reporter.lastOutcome?.isSaved != true {
        try await Task.sleep(for: .milliseconds(20))
      }
      #expect(try store.readAll().reports.map(\.note) == ["the timer skipped a rest"])
      #expect(!reporter.flow.isPresented)
      #expect(reporter.lastStatus == "Problem logged. Thanks.")
      try await Task.sleep(for: .milliseconds(500))  // the report sheet's dismissal animation
    }
  }
#endif
