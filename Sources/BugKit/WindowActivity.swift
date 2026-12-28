/// Whether the app is in front, from what each of its windows says about itself (story 017). Every window reports its
/// own phase, so the last one to speak must not decide for the others. Apart from the views so the host tests see it.
/// A window is named by its scene session's identifier.
struct WindowActivity {
  private(set) var active: Set<String> = []
  var inFront: Bool { !active.isEmpty }

  /// `window` became active or stopped being so; nil when it is not known which one speaks, which changes nothing.
  /// `onScreen` are the windows in the foreground now: another one that is not among them (hidden, or closed without
  /// saying so) is no longer active.
  mutating func report(_ window: String?, active isActive: Bool, onScreen: Set<String>) {
    active.formIntersection(onScreen)
    guard let window else { return }
    if isActive { active.insert(window) } else { active.remove(window) }
  }
}
