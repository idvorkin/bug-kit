import Foundation
import Testing

@testable import BugKit

// bug-pqh5: the words stay in the dialog until bugs.jsonl holds the report.
@Suite struct ReportSavingFlowTests {
  private func open(_ note: String) -> BugReportFlow {
    var flow = BugReportFlow()
    flow.open(from: .shake)
    flow.note = note
    return flow
  }

  @Test func theNoteStaysWhileTheReportIsSavedAndASecondTapDoesNothing() {
    var flow = open("  the timer skipped a rest ")
    #expect(flow.startSaving() == "the timer skipped a rest")
    #expect(flow.isSaving && flow.isPresented && !flow.canLog)
    #expect(flow.note == "  the timer skipped a rest ")
    #expect(flow.startSaving() == nil)
  }

  @Test func aReportThatWasNotSavedKeepsItsDialogAndWords() {
    var flow = open("the timer skipped a rest")
    let draft = flow.draft
    _ = flow.startSaving()
    #expect(flow.endSaving(draft: draft, saved: false, another: true, style: .recapture, dictating: true) == false)
    #expect(flow.isPresented && flow.canLog && !flow.reopenPending && !flow.dictateNext)
    #expect(flow.note == "the timer skipped a rest" && flow.savedThisTime == 0)
    #expect(flow.startSaving() == "the timer skipped a rest")
    #expect(flow.endSaving(draft: draft, saved: true, another: false) == true)
    #expect(!flow.isPresented && flow.note.isEmpty && flow.savedThisTime == 1)
  }

  @Test func anotherEmptiesOrClosesTheDialogOnlyOnceSaved() {
    var kept = open("first")
    let draft = kept.draft
    _ = kept.startSaving()
    #expect(kept.endSaving(draft: draft, saved: true, another: true, dictating: true) == true)
    #expect(kept.isPresented && kept.note.isEmpty && kept.draft != draft && kept.dictateNext)
    var recaptured = open("first")
    _ = recaptured.startSaving()
    #expect(recaptured.endSaving(draft: recaptured.draft, saved: true, another: true, style: .recapture) == true)
    #expect(!recaptured.isPresented && recaptured.reopenPending)
  }

  @Test func thePictureCannotBeRemovedWhileItsReportIsSaved() {
    var flow = open("the timer skipped a rest")
    let draft = flow.draft
    _ = flow.startSaving()
    flow.dropScreenshot()
    #expect(!flow.screenshotDropped)
    #expect(flow.endSaving(draft: draft, saved: false, another: false) == false)
    flow.dropScreenshot()
    #expect(flow.screenshotDropped)
  }

  @Test func aSaveThatEndsAfterItsDialogClosedLeavesTheNextOneAlone() {
    var flow = open("first")
    let draft = flow.draft
    _ = flow.startSaving()
    flow.cancel()
    #expect(!flow.isSaving)
    flow.open(from: .button)
    flow.note = "second"
    #expect(flow.endSaving(draft: draft, saved: true, another: false) == false)
    #expect(flow.isPresented && flow.note == "second" && flow.canLog)
  }
}
