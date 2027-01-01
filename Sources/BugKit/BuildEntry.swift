//  An app's one Build entry (story 035): what the app says about itself, once for the row, the page and the banner, and
//  what the page shows in which order. Apart from the SwiftUI, so the host tests it.

import Foundation

/// A licence the app must show, under Details.
public struct BugKitLicence: Equatable, Sendable {
  public let name: String
  public let text: String
  public init(name: String, text: String) { self.name = name; self.text = text }
}

/// One value for `BugKitBuildLink`, `BugKitBuildView` and `.bugKitUpdates(_:)`, so that all three name the same builds
/// and open the same page.
public struct BugKitBuildEntry: Sendable {
  public let cockpit: URL?
  public let running: BugKitRunningBuild
  public let about: BugKitAboutInfo
  public let rows: [BugKitAboutRow]
  public let licences: [BugKitLicence]
  public let whatsNew: WhatsNewFeed?
  public let reports: [BugReport]
  public let caution: BugKitInstallCaution?
  public let logger: BugLogger?
  /// False for an app that names no Cockpit in its Info.plist: its page says nothing about newer builds.
  let offersUpdates: Bool

  /// For an app whose Cockpit address is its own setting: nil shows "Can't reach the Cockpit" on the page.
  /// `rows`: the app's own, such as its model, under Details. `whatsNew`: this build's own list, the one it bundled
  /// unless given. `reports`: the device's own, so a change that fixed one says so.
  /// `caution` (story 110): said above Install.
  public init(
    cockpit: URL?, running: BugKitRunningBuild = BugKitRunningBuild(), about: BugKitAboutInfo = BugKitAboutInfo(),
    rows: [BugKitAboutRow] = [], licences: [BugKitLicence] = [], whatsNew: WhatsNewFeed? = nil,
    reports: [BugReport] = [], caution: BugKitInstallCaution? = nil, logger: BugLogger? = nil
  ) {
    self.init(
      cockpit: cockpit, offersUpdates: true, running: running, about: about, rows: rows, licences: licences,
      whatsNew: whatsNew, reports: reports, caution: caution, logger: logger)
  }

  /// Settings-only: the Cockpit comes from the app's Info.plist key `BugKitCockpitURL`. Without a usable one the entry
  /// still shows the build, its What's new and its details.
  public init(
    bundle: Bundle = .main, rows: [BugKitAboutRow] = [], licences: [BugKitLicence] = [],
    whatsNew: WhatsNewFeed? = nil, reports: [BugReport] = [], caution: BugKitInstallCaution? = nil,
    logger: BugLogger? = nil
  ) {
    let cockpit = BugKitUpdates.cockpitURL(infoDictionary: bundle.infoDictionary ?? [:])
    self.init(
      cockpit: cockpit, offersUpdates: cockpit != nil, running: BugKitRunningBuild(bundle: bundle),
      about: BugKitAboutInfo(bundle: bundle), rows: rows, licences: licences, whatsNew: whatsNew, reports: reports,
      caution: caution, logger: logger)
  }

  init(
    cockpit: URL?, offersUpdates: Bool, running: BugKitRunningBuild, about: BugKitAboutInfo, rows: [BugKitAboutRow],
    licences: [BugKitLicence], whatsNew: WhatsNewFeed?, reports: [BugReport], caution: BugKitInstallCaution?,
    logger: BugLogger?
  ) {
    self.cockpit = cockpit; self.offersUpdates = offersUpdates; self.running = running; self.about = about
    self.rows = rows; self.licences = licences; self.whatsNew = whatsNew ?? running.feed; self.reports = reports
    self.caution = caution; self.logger = logger
  }
}

/// What the Build page shows for one answer of the Cockpit.
struct BugKitBuildPage: Equatable {
  enum Part: Equatable { case status, whatsNew, details }

  enum Status: Equatable {
    case checking
    case ready(CockpitBuild)
    /// This build's own listing, nil when the Cockpit doesn't list it.
    case upToDate(CockpitBuild?)
    case branchBuild
    /// Neither a build number nor a listed commit says what is newer.
    case cantTell
    case noBuilds(onlyBranches: Bool)
    case unreachable(BugKitUpdatesFailure)
  }

  struct News: Equatable {
    /// The build these changes come with; nil for this build's own.
    var newer: CockpitBuild?
    var notes: [WhatsNewNote] = []
    var items: [WhatsNewItem] = []
    /// "Everything new this month".
    var month: WhatsNewFeed?
  }

  enum Detail: Equatable {
    case version(String)
    case built(Date)
    case commit(String?, URL?)
    case localChanges
    case repository(URL)
    case app(BugKitAboutRow)
    case build(CockpitBuild)
    case licence(BugKitLicence)
  }

  let title: String
  let parts: [Part]
  let status: Status
  let news: News
  /// Behind one row that is closed until it is tapped.
  let details: [Detail]

  /// `remembered`: `BugKitUpdateMonitor.newest`, for the time until the Cockpit answers. `fetched`: nil until then.
  init(
    _ entry: BugKitBuildEntry, remembered: CockpitBuild? = nil,
    fetched: Result<CockpitBuildIndex, BugKitUpdatesFailure>? = nil
  ) {
    var running = entry.running
    if running.feed == nil { running.feed = entry.whatsNew }
    title = BugKitUpdates.entryLine(running: running, newest: nil)
    parts = entry.offersUpdates ? [.status, .whatsNew, .details] : [.whatsNew, .details]

    var newer = remembered.map { [$0] } ?? []
    var others: [CockpitBuild] = []
    switch fetched {
    case nil: status = remembered.map(Status.ready) ?? .checking
    case .failure(let failure)?: status = .unreachable(failure)
    case .success(let index)?:
      newer = BugKitUpdates.newer(than: running, in: index)
      status = newer.first.map(Status.ready) ?? Self.nothingNewer(running, index)
      others = BugKitUpdates.builds(for: running, in: index).filter { [newest = newer.first] in
        $0 != newest && !BugKitUpdates.sameCommit(BugKitUpdates.commit(of: $0), running.commit)
      }
    }
    news = Self.news(newer, running: running, own: entry.whatsNew)
    details = Self.details(entry, others: others)
  }

  private static func nothingNewer(_ running: BugKitRunningBuild, _ index: CockpitBuildIndex) -> Status {
    let listed = BugKitUpdates.builds(for: running, in: index)
    switch BugKitUpdates.status(running: running, index: index) {
    case .noBuilds: return .noBuilds(onlyBranches: BugKitUpdates.onlyBranchBuilds(running: running, index: index))
    case .upToDate(let listing): return .upToDate(listing)
    case .behind, .notListed, .cantCompare:
      if BugKitUpdates.isBranchBuild(running: running, index: index) { return .branchBuild }
      let comparable =
        BugKitUpdates.buildNumber(running.build) != nil
        && listed.allSatisfy { $0.installURL == nil || BugKitUpdates.buildNumber($0.build) != nil }
      return comparable ? .upToDate(nil) : .cantTell
    }
  }

  /// All that was added since this build, over every newer one; with nothing newer, this build's latest day.
  private static func news(_ newer: [CockpitBuild], running: BugKitRunningBuild, own: WhatsNewFeed?) -> News {
    guard let newest = newer.first else {
      let day = own?.days.first { !$0.items.isEmpty || !($0.notes ?? []).isEmpty }
      return News(notes: day?.notes ?? [], items: day?.items ?? [], month: day == nil ? nil : own)
    }
    let added = BugKitUpdates.annotate(newer, running: running)
    var notes = Set<String>()
    var items = Set<String>()
    return News(
      newer: newest, notes: added.flatMap(\.notes).filter { notes.insert($0.id).inserted },
      items: added.flatMap(\.added).filter { items.insert($0.id).inserted },
      month: newest.changes.flatMap { $0.days.isEmpty ? nil : $0 })
  }

  private static func details(_ entry: BugKitBuildEntry, others: [CockpitBuild]) -> [Detail] {
    let about = entry.about
    var all: [Detail] = [.version(about.versionAndBuild)]
    if let built = about.built { all.append(.built(built)) }
    all.append(.commit(about.shortCommit ?? entry.running.shortCommit, about.commitURL))
    if entry.running.dirty || about.commit?.hasSuffix("-dirty") == true { all.append(.localChanges) }
    if let url = about.repositoryURL { all.append(.repository(url)) }
    return all + entry.rows.map(Detail.app) + others.map(Detail.build) + entry.licences.map(Detail.licence)
  }
}
