#if os(iOS) || os(macOS)
  import SwiftUI

  #if os(iOS)
    import UIKit
  #else
    import AppKit
  #endif

  @MainActor func putOnPasteboard(_ text: String) {
    #if os(iOS)
      UIPasteboard.general.string = text
    #else
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(text, forType: .string)
    #endif
  }

  /// An error on screen with a Copy error button (CG's ProblemView, bug-kit#7). Copy puts `problem.copyText` on the
  /// pasteboard and logs `ui` with action `copy_error`, so the log shows the person took it.
  ///
  /// It also files itself (story 019, #119): when it first appears, and when its context or message changes, it
  /// hands the problem to `BugProblemFiler.current` (the app's `BugReporter`), which saves an automatic report
  /// unless the problem has `autoFile: false` or its context filed one within the window. What the person sees does
  /// not change.
  ///
  /// `note`: the person's own words, when the error left them unsaved. A Copy note button beside Copy error then copies
  /// them; Copy error never includes them.
  public struct BugProblemView: View {
    let problem: BugProblem
    let logger: BugLogger?
    let note: String?
    @State private var copied = false

    public init(problem: BugProblem, logger: BugLogger? = nil, note: String? = nil) {
      self.problem = problem
      self.logger = logger
      self.note = note
    }

    public var body: some View {
      VStack(alignment: .leading, spacing: 6) {
        Label(problem.message, systemImage: "exclamationmark.triangle")
          .font(.footnote).foregroundStyle(.red).textSelection(.enabled)
        HStack(spacing: 16) {
          Button(copied ? "Copied" : "Copy error") {
            putOnPasteboard(problem.copyText)
            copied = true
            logger?("ui", ["action": "copy_error", "from": "tap", "where": .string(problem.context)])
          }
          .font(.footnote)
          .buttonStyle(.borderless)
          .accessibilityIdentifier("copy-error")
          if let note { CopyNoteButton(note: note, context: problem.context, logger: logger) }
        }
      }
      .onChange(of: problem) { copied = false }
      // Keyed on what the problem is, not its state: a count in `extra` ticking does not file it again.
      .task(id: Filing(context: problem.context, message: problem.message)) {
        await BugProblemFiler.current?.file(problem)
      }
    }

    private struct Filing: Equatable { let context: String, message: String }
  }

  /// Copies the person's note. The log says only that it was copied, never its words.
  struct CopyNoteButton: View {
    let note: String
    let context: String
    let logger: BugLogger?
    @State private var copied = false

    var body: some View {
      Button(copied ? "Copied" : "Copy note") {
        putOnPasteboard(note)
        copied = true
        logger?("ui", ["action": "copy_note", "from": "tap", "where": .string(context)])
      }
      .font(.footnote)
      .buttonStyle(.borderless)
      .accessibilityIdentifier("copy-note")
      .onChange(of: note) { copied = false }
    }
  }
#endif
