// The adoption snippet in docs/integration.md#updates, compiled as an app would against BugKit (story 035).
import BugKit
import Foundation

#if os(iOS)
  import SwiftUI

  struct SettingsWithUpdates: View {
    let cockpit: URL?  // the app's own Cockpit address setting
    let log: SessionLog

    var body: some View {
      NavigationStack {
        List {
          BugKitAboutLink()
          BugKitUpdatesLink(cockpit: cockpit, logger: log.logger)
        }
      }
    }
  }

  /// Settings-only: the Cockpit comes from the app's Info.plist key BugKitCockpitURL; without it, no row.
  struct SettingsWithUpdatesFromInfoPlist: View {
    let log: SessionLog

    var body: some View {
      NavigationStack {
        List {
          BugKitAboutLink()
          BugKitUpdatesLink(logger: log.logger)
        }
      }
    }
  }

  /// One page for both: the Settings row and the banner's *What's new* open the update first, then About's rows.
  struct SettingsWithAboutAndUpdates: View {
    let cockpit: URL?
    let log: SessionLog
    private let rows = [BugKitAboutRow(title: "Model", value: "small")]

    var body: some View {
      NavigationStack {
        List {
          BugKitUpdatesLink(cockpit: cockpit, logger: log.logger, about: BugKitAboutInfo(), extraRows: rows)
        }
      }
      .bugKitUpdates(cockpit: cockpit, logger: log.logger, about: BugKitAboutInfo(), extraRows: rows)
    }
  }

  /// The same, settings-only: the Cockpit comes from the app's Info.plist.
  struct SettingsOnlyWithAboutAndUpdates: View {
    let log: SessionLog

    var body: some View {
      NavigationStack {
        List { BugKitUpdatesLink(logger: log.logger, about: BugKitAboutInfo()) }
      }
      .bugKitUpdates(logger: log.logger, about: BugKitAboutInfo())
    }
  }
#endif

func checkForUpdates(cockpit: URL?) async -> String {
  switch await BugKitUpdates.check(cockpit: cockpit, running: BugKitRunningBuild()) {
  case .success(.upToDate): return "up to date"
  case .success(.behind(let newer)): return "\(newer.count) behind"
  case .success(.notListed), .success(.noBuilds): return "not listed"
  case .success(.cantCompare): return "can't compare"
  case .failure(let failure): return failure.reason
  }
}
