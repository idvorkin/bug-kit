//  Updates with About merged in (story 035): what the page is called, the order of its parts and what its Settings row
//  opens, apart from the SwiftUI so the host tests them. Without About, all of it is as it was.

enum BugKitUpdatesPage {
  enum Part: Equatable { case thisBuild, installProblem, status, about }
  enum Row: Equatable { case none, aboutOnly, updates }

  static func title(withAbout: Bool) -> String { withAbout ? "About and updates" : "Updates" }

  /// With About, the update waiting comes first and About's rows, which say what "This build" does and more, last.
  static func parts(withAbout: Bool) -> [Part] {
    withAbout ? [.installProblem, .status, .about] : [.thisBuild, .installProblem, .status]
  }

  /// A row that hides without a Cockpit still opens About when it carries it: it is the app's only way there.
  static func row(hidesWithoutCockpit: Bool, hasCockpit: Bool, withAbout: Bool) -> Row {
    if hasCockpit || !hidesWithoutCockpit { return .updates }
    return withAbout ? .aboutOnly : .none
  }
}
