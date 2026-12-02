import Foundation

/// "Live" finalization (Voice KB research.md; its issue #14): each interim guess commits every new word but the
/// newest at once, and all of them at the service's final. A committed word is never revised: a later change to it
/// is dropped. A word is new when its midpoint is past the committed end; a committed word the service re-times so
/// its midpoint lands past that end is recognized by reading the same and starting before it.
struct LiveCommitter: Sendable {
  private(set) var committedEnd = 0.0
  private var lastCommitted = ""

  /// What to report for one service result: the words to commit now (may be empty) and the pending tail.
  mutating func take(
    _ words: [DeepgramReply.Word], isFinal: Bool
  ) -> (
    committed: [SpeechWord], pending: [SpeechWord]
  ) {
    let mids = words.map { ($0.start + $0.end) / 2 }
    var fresh = words.indices.filter { mids[$0] > committedEnd }
    if let first = fresh.first, words[first].start < committedEnd,
      words[first].word.lowercased() == lastCommitted
    {
      fresh.removeFirst()
    }
    let ready = isFinal ? fresh : Array(fresh.dropLast())
    if let last = ready.last {
      committedEnd = words[last].end
      lastCommitted = words[last].word.lowercased()
    }
    let pending = fresh.filter { mids[$0] > committedEnd }
    return (ready.map { words[$0].speechWord }, pending.map { words[$0].speechWord })
  }
}

/// Whole-text view of a stream: interims replace the segment they revise, finals are kept, and a replayed final or
/// a late interim never duplicates or overwrites committed words. For callers that show one running text (BugKit's
/// report dialog) rather than appending segments.
public struct SpeechTranscript: Sendable {
  private struct Part: Sendable {
    let start: Double
    let sliceStart: Double
    var text: String
    var final: Bool
  }
  private var parts: [Part] = []

  public init() {}

  /// Folds in one segment and returns the whole text.
  public mutating func update(_ segment: SpeechSegment) -> String {
    let text = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
    if let index = parts.firstIndex(where: { $0.start == segment.start && $0.sliceStart == segment.sliceStart }) {
      if !parts[index].final {
        parts[index].text = text
        parts[index].final = segment.isFinal
      }
    } else if !text.isEmpty {
      parts.append(Part(start: segment.start, sliceStart: segment.sliceStart, text: text, final: segment.isFinal))
      parts.sort { ($0.start, $0.sliceStart) < ($1.start, $1.sliceStart) }
    }
    return parts.map(\.text).filter { !$0.isEmpty }.joined(separator: " ")
  }
}
