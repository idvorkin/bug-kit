/// Which window a report opens over when no window was named (story 002, "Several windows"). Every scene has a
/// key window of its own, so with several windows open "the key window" names several, some in the background. Apart
/// from the views so the host tests see it.
struct ReportWindowRule {
  struct Candidate: Equatable {
    var isKey = false
    /// Its scene is in the foreground and active.
    var isActive = false
    /// Its scene is in the foreground, active or not.
    var isOnScreen = false
    /// Its scene is the one the button or key belongs to.
    var isAsking = false
  }

  /// The asking scene's window, else the active scene's, else one on screen, else any; within a scene the key window.
  static func pick(_ windows: [Candidate]) -> Int? {
    func rank(_ window: Candidate) -> Int {
      (window.isAsking ? 8 : 0) + (window.isOnScreen ? 4 : 0) + (window.isActive ? 2 : 0) + (window.isKey ? 1 : 0)
    }
    let best = windows.map(rank).max()
    return windows.firstIndex { rank($0) == best }
  }
}
