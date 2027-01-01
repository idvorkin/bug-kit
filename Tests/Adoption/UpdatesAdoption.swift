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

  /// Story 104, for an app whose builds are tested before they are served; story 103's marks keep it quiet meanwhile.
  struct RootThatAsksOnOpen: View {
    let log: SessionLog
    @State private var draft = ""

    var body: some View {
      TextField("Message", text: $draft)
        .bugKitBusy(draft.isEmpty ? nil : .unsent)
        .bugKitUpdates(logger: log.logger, asksOnOpen: true)
    }
  }

  /// Story 110: one caution for the root view and for the Settings row.
  let watchCaution = BugKitInstallCaution(
    "The watch app is gone for some minutes while iOS replaces it.", later: "After my workout")

  struct RootWithACaution: View {
    let log: SessionLog

    var body: some View {
      NavigationStack {
        List { BugKitUpdatesLink(logger: log.logger, caution: watchCaution) }
      }
      .bugKitUpdates(logger: log.logger, asksOnOpen: true, caution: watchCaution)
    }
  }
#endif

#if os(iOS) && !targetEnvironment(macCatalyst)
  /// One Build entry: the row, the banner and the page from one value.
  struct RootWithOneBuildEntry: View {
    let build: BugKitBuildEntry

    init(log: SessionLog) {
      build = BugKitBuildEntry(
        rows: [BugKitAboutRow(title: "Model", value: "small")],
        licences: [BugKitLicence(name: "Some library", text: "MIT License …")], logger: log.logger)
    }

    var body: some View {
      NavigationStack {
        List { BugKitBuildLink(build) }
      }
      .bugKitUpdates(build)
    }
  }

  /// The same with a Cockpit address of the app's own, this build's list as the app shows it, and a page opened by hand.
  struct SheetWithTheBuildPage: View {
    let cockpit: URL?
    let feed: WhatsNewFeed?
    let log: SessionLog

    var body: some View {
      NavigationStack {
        BugKitBuildView(
          BugKitBuildEntry(cockpit: cockpit, whatsNew: feed, caution: watchCaution, logger: log.logger))
      }
    }
  }
#endif

/// What the person waited for is over; any thread, also in the background.
func workoutFinished(log: SessionLog) { BugKitUpdates.endInstallWait(logger: log.logger) }

/// Work that outlives its view keeps its own mark.
final class CallModel {
  private let busy = BugKitBusyMark()
  func started() { busy.set(.call) }
  func ended() { busy.set(nil) }
}

func checkForUpdates(cockpit: URL?) async -> String {
  switch await BugKitUpdates.check(cockpit: cockpit, running: BugKitRunningBuild()) {
  case .success(.upToDate): return "up to date"
  case .success(.behind(let newer)): return "\(newer.count) behind"
  case .success(.notListed), .success(.noBuilds): return "not listed"
  case .success(.cantCompare): return "can't compare"
  case .failure(let failure): return failure.reason
  }
}
