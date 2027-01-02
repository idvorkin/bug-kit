//  Updates with About merged in (story 035): what the page is called, the order of its parts and what its Settings row
//  opens, apart from the SwiftUI so the host tests them. Without About, all of it is as it was.

#if canImport(SwiftUI)
  import SwiftUI
#endif

enum BugKitUpdatesPage {
  enum Part: Equatable { case thisBuild, installProblem, status, about }
  enum Row: Equatable { case none, aboutOnly(BugKitAboutInfo), updates }

  static func title(withAbout: Bool) -> String { withAbout ? "About and updates" : "Updates" }

  #if canImport(SwiftUI)
    /// The title as SwiftUI looks it up, so an app that translates it keeps its translation.
    static func titleKey(withAbout: Bool) -> LocalizedStringKey { LocalizedStringKey(title(withAbout: withAbout)) }

    static func upToDateLine(
      _ listing: CockpitBuild?, running: BugKitRunningBuild, index: CockpitBuildIndex
    ) -> LocalizedStringResource {
      let thisBuild = "\(running.version) (\(running.build))"
      // The same commit can be listed again under another number, which isn't the build that is running.
      if let listing, listing.versionAndBuild == thisBuild,
        BugKitUpdates.builds(for: running, in: index).first == listing
      {
        return "The newest build on the Cockpit, \(listing.versionAndBuild), is this one."
      }
      return "The Cockpit has nothing newer to install than \(thisBuild)."
    }
  #endif

  /// With About, the update waiting comes first and About's rows, which say what "This build" does and more, last.
  static func parts(withAbout: Bool) -> [Part] {
    withAbout ? [.installProblem, .status, .about] : [.thisBuild, .installProblem, .status]
  }

  static let newestTitle = "You have the newest"

  static func upToDateTitle(
    running: BugKitRunningBuild, index: CockpitBuildIndex, ordinary: String = newestTitle
  ) -> String {
    if let mine = BugKitUpdates.buildNumber(running.build),
      BugKitUpdates.builds(for: running, in: index).contains(where: { build in
        guard let number = BugKitUpdates.buildNumber(build.build), number > mine else { return false }
        return build.installURL == nil || BugKitUpdates.commit(of: build) == nil
      })
    {
      return "There is nothing newer to install"
    }
    return ordinary
  }

  static func comparisonLine(running: BugKitRunningBuild, index: CockpitBuildIndex) -> String {
    if BugKitUpdates.comparesByNumber(running, in: index) || newestToInstall(running: running, index: index) != nil {
      return "This build names no commit. Updates compares build numbers."
    }
    return "This build names no commit, so Updates can't tell which builds are newer."
  }

  /// Nil when none is newer: an older build is never called the newest.
  static func newestToInstall(running: BugKitRunningBuild, index: CockpitBuildIndex) -> CockpitBuild? {
    BugKitUpdates.newer(than: running, in: index).first
  }

  /// What an app wants said above the Install buttons (story 110): nothing when none of these builds has one.
  static func cautionLine(_ caution: BugKitInstallCaution?, above builds: [BugKitNewerBuild]) -> String? {
    builds.contains { $0.build.installURL != nil } ? caution?.sentence : nil
  }

  /// A row that hides without a Cockpit still opens About when it carries it: it is the app's only way there.
  static func row(hidesWithoutCockpit: Bool, hasCockpit: Bool, about: BugKitAboutInfo?) -> Row {
    if hasCockpit || !hidesWithoutCockpit { return .updates }
    if let about { return .aboutOnly(about) }
    return .none
  }
}
