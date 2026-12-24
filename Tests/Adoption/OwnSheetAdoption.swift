// The snippet in docs/integration.md#a-sheet-of-your-own, compiled as an app would against BugKit.
import BugKit

/// Nil once the report is saved; else why it was not, and the sheet keeps the note.
func saveFromOwnSheet(writer: BugReportWriter, log: SessionLog, note: String) async -> String? {
  let saved = await writer.saveChecked(
    note: note, screen: "main", context: [:], screenshotPNG: nil, log: log.position, extraFiles: nil)
  guard saved.isSaved else { return saved.failures.last?.message }  // keep the note and say why
  return nil
}
