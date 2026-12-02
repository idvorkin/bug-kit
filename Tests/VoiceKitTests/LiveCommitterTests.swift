import XCTest

@testable import VoiceKit

/// The oracle is Voice KB's live-mode rule as its research.md and issue #14 state it, with #14's recorded re-timing
/// ("a: 6.12–6.28 → 6.20–6.36"), not the implementation.
final class LiveCommitterTests: XCTestCase {
  private func w(_ text: String, _ start: Double, _ end: Double, shown: String? = nil) -> DeepgramReply.Word {
    DeepgramReply.Word(word: text, start: start, end: end, punctuated_word: shown)
  }

  func testAnInterimCommitsEveryWordButTheNewest() {
    var committer = LiveCommitter()
    let (committed, pending) = committer.take(
      [w("I", 0.1, 0.2), w("am", 0.3, 0.5), w("here", 0.6, 0.8)], isFinal: false)
    XCTAssertEqual(committed.map(\.text), ["I", "am"])
    XCTAssertEqual(pending.map(\.text), ["here"])
  }

  func testTheFinalCommitsEverythingLeft() {
    var committer = LiveCommitter()
    _ = committer.take([w("I", 0.1, 0.2), w("am", 0.3, 0.5)], isFinal: false)
    let (committed, pending) = committer.take(
      [w("I", 0.1, 0.2), w("am", 0.3, 0.5), w("here", 0.6, 0.8)], isFinal: true)
    XCTAssertEqual(committed.map(\.text), ["am", "here"])
    XCTAssertTrue(pending.isEmpty)
  }

  func testACommittedWordRetimedLaterIsNotWrittenAgain() {
    // Issue #14's recording: "a" committed at 6.12–6.28, then re-timed to 6.20–6.36 (midpoint on the committed end).
    var committer = LiveCommitter()
    let first = committer.take([w("give", 5.8, 6.05), w("a", 6.12, 6.28), w("wait", 6.4, 6.6)], isFinal: false)
    XCTAssertEqual(first.committed.map(\.text), ["give", "a"])
    let second = committer.take(
      [w("give", 5.8, 6.05), w("a", 6.20, 6.36), w("wait", 6.4, 6.6), w("here", 6.7, 6.9)], isFinal: false)
    XCTAssertEqual(second.committed.map(\.text), ["wait"])
  }

  func testARetimedWordWhoseMidpointPassesTheCommittedEndIsStillTheSameWord() {
    // Re-timed further (6.20–6.40, midpoint 6.30 past the committed end 6.28): it starts before that end and reads
    // the same, so it is the committed word, not a new one.
    var committer = LiveCommitter()
    _ = committer.take([w("give", 5.8, 6.05), w("a", 6.12, 6.28), w("wait", 6.4, 6.6)], isFinal: false)
    let second = committer.take(
      [w("give", 5.8, 6.05), w("a", 6.20, 6.40), w("wait", 6.45, 6.6), w("here", 6.7, 6.9)], isFinal: false)
    XCTAssertEqual(second.committed.map(\.text), ["wait"])
  }

  func testARetimedWordShownWithNewPunctuationOrCapitalsIsStillTheSameWord() {
    for (isFinal, shown) in [(true, "a,"), (false, "A")] {
      var committer = LiveCommitter()
      _ = committer.take([w("give", 5.8, 6.05), w("a", 6.12, 6.28), w("wait", 6.4, 6.6)], isFinal: false)
      let second = committer.take(
        [w("give", 5.8, 6.05), w("a", 6.20, 6.40, shown: shown), w("wait", 6.45, 6.6), w("here", 6.7, 6.9)],
        isFinal: isFinal)
      XCTAssertEqual(second.committed.map(\.text), isFinal ? ["wait", "here"] : ["wait"])
    }
  }

  func testACommittedWordIsNeverTakenBack() {
    var committer = LiveCommitter()
    _ = committer.take([w("I", 0.1, 0.2), w("am", 0.3, 0.5), w("x", 0.6, 0.7)], isFinal: false)
    // The service revises "am" to "m"; the committed "am" stays and no new commit of the revision happens.
    let (committed, _) = committer.take(
      [w("I", 0.1, 0.2), w("m", 0.3, 0.5), w("x", 0.6, 0.7), w("y", 0.8, 0.9)], isFinal: false)
    XCTAssertFalse(committed.map(\.text).contains("m"))
  }

  func testTheTranscriptNeverDuplicatesAReplayedFinal() {
    var transcript = SpeechTranscript()
    _ = transcript.update(SpeechSegment(start: 0, text: "hello", isFinal: false))
    _ = transcript.update(SpeechSegment(start: 0, text: "Hello there.", isFinal: true))
    _ = transcript.update(SpeechSegment(start: 0, text: "Hello there.", isFinal: true))
    let text = transcript.update(SpeechSegment(start: 2, text: "Next", isFinal: false))
    XCTAssertEqual(text, "Hello there. Next")
    XCTAssertEqual(
      transcript.update(SpeechSegment(start: 0, text: "late interim", isFinal: false)), "Hello there. Next")
  }
}
