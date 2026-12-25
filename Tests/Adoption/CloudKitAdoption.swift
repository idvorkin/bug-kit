// The adoption snippets in docs/integration.md#private-cloudkit-delivery, compiled as an app would against BugKit.
import BugKit
import Foundation

#if os(iOS)
  @MainActor func adoptCloudKitDelivery(
    store: BugStore, info: BugAppInfo, log: SessionLog, options: BugReporterOptions
  ) async throws -> BugReporter {
    let delivery = CloudKitReportDelivery(
      containerIdentifier: "iCloud.com.example.BugKitReports", store: store, logger: log.logger)
    try await delivery.prepare(documents: store.documents)  // before exposing any report UI
    let reporter = BugReporter(
      hooks: BugReporterHooks(sessionLog: { log.position }, logger: log.logger, flushLog: { log.flush() }),
      options: options, store: store, info: info, delivery: delivery)
    Task { await delivery.start() }  // launch; repeat on foreground
    return reporter
  }
#endif

/// Nil once the report is saved; else why it was not, and the caller keeps the note.
func saveWithoutReporterUI(store: BugStore, info: BugAppInfo, log: SessionLog, note: String) async throws -> String? {
  let delivery = CloudKitReportDelivery(
    containerIdentifier: "iCloud.com.example.BugKitReports", store: store, logger: log.logger)
  try await delivery.prepare(documents: store.documents)  // before exposing a writer
  let writer = BugReportWriter(store: store, info: info, logger: log.logger, delivery: delivery)
  let saved = await writer.saveChecked(
    note: note, screen: "watch", context: [:], screenshotPNG: nil, log: log.position, extraFiles: nil)
  guard saved.isSaved else { return saved.failures.last?.message }  // keep the note and say why
  return nil
}
