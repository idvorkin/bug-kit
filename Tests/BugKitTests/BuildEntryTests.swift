// Story 035: an app's one Build entry. What its page shows, in which order, and what stays behind Details.
// Expectations come from the story's scenarios.

import Foundation
import Testing
@testable import BugKit

private func item(_ story: Int, _ sha: String) -> WhatsNewItem {
  WhatsNewItem(story: story, text: "Change \(story)", sha: sha)
}

private func feed(_ days: [(String, [WhatsNewItem])]) -> WhatsNewFeed {
  WhatsNewFeed(generated: "2026-12-31", days: days.map { WhatsNewDay(day: $0.0, items: $0.1) })
}

private let older = feed([
  ("2026-12-29", [item(1, "a100001"), item(2, "a100002")]), ("2026-12-28", [item(3, "a100003")]),
])

private func listed(
  _ number: String?, _ sha: String, changes: WhatsNewFeed? = nil, install: Bool = true, channel: String = "main"
) -> CockpitBuild {
  CockpitBuild(
    name: "app-\(sha)", bundleID: "com.example.app", version: "1.0", build: number, sha: sha,
    install: install ? "itms-services://?action=download-manifest&url=https://cockpit.example/\(sha).plist" : nil,
    changes: changes, channel: channel)
}

private let mine = listed("412", "aaaa1111", changes: older)
private let middle = listed(
  "413", "bbbb2222", changes: feed([("2026-12-30", [item(4, "a100004")]), ("2026-12-29", older.days[0].items)]))
private let newest = listed(
  "415", "cccc3333",
  changes: feed(
    [("2026-12-31", [item(5, "a100005")]), ("2026-12-30", [item(4, "a100004")])] + [("2026-12-29", older.days[0].items)]
  ))

private let info: [String: Any] = [
  "CFBundleName": "Sample", "CFBundleShortVersionString": "1.0", "CFBundleVersion": "412", "BugKitCommit": "aaaa1111",
  "BugKitRepositoryURL": "https://github.com/owner/repo", "BugKitBuilt": "2026-12-29T18:20:05Z",
]

private func entry(
  number: String = "412", commit: String? = "aaaa1111", offersUpdates: Bool = true, rows: [BugKitAboutRow] = [],
  licences: [BugKitLicence] = []
) -> BugKitBuildEntry {
  BugKitBuildEntry(
    cockpit: offersUpdates ? URL(string: "https://cockpit.example") : nil, offersUpdates: offersUpdates,
    running: BugKitRunningBuild(
      bundleID: "com.example.app", version: "1.0", build: number, commit: commit, feed: older),
    about: BugKitAboutInfo(infoDictionary: info), rows: rows, licences: licences, whatsNew: nil, reports: [],
    caution: nil, logger: nil)
}

private func page(_ entry: BugKitBuildEntry, _ builds: [CockpitBuild]) -> BugKitBuildPage {
  BugKitBuildPage(entry, fetched: .success(CockpitBuildIndex(builds: builds)))
}

@Test func thePageShowsTheNewerBuildThenWhatsNewAndKeepsTheRestBehindDetails() {
  let model = BugKitAboutRow(title: "Model", value: "small")
  let licence = BugKitLicence(name: "Some library", text: "MIT")
  let shown = page(entry(rows: [model], licences: [licence]), [mine, newest, middle])
  #expect(shown.title == "Build 412")
  #expect(shown.parts == [.thisBuild, .status, .whatsNew, .details])
  #expect(shown.version == "1.0 (412)")
  #expect(shown.built == Date(timeIntervalSince1970: 1_798_568_405))
  #expect(shown.status == .ready(newest))
  #expect(
    shown.details == [
      .commit("aaaa111", URL(string: "https://github.com/owner/repo/commit/aaaa1111")),
      .repository(URL(string: "https://github.com/owner/repo")!), .app(model), .build(middle, older: false),
      .licence(licence),
    ])
}

@Test func whatsNewIsAllThatWasAddedSinceThisBuild() {
  let news = page(entry(), [mine, middle, newest]).news
  #expect(news.newer == newest)
  #expect(news.items.map(\.story) == [5, 4])
  #expect(news.month == newest.changes)
}

@Test func withNothingNewerWhatsNewIsThisBuildsLatestDay() {
  let shown = page(entry(), [mine])
  #expect(shown.status == .upToDate(mine))
  #expect(shown.news == .init(newer: nil, items: older.days[0].items, month: older))
}

@Test func offlineShowsTheErrorAndTheRestOfThePage() {
  let failure = BugKitUpdatesFailure(reason: "offline", url: nil)
  let shown = BugKitBuildPage(entry(), fetched: .failure(failure))
  #expect(shown.parts == [.thisBuild, .status, .whatsNew, .details])
  #expect(shown.status == .unreachable(failure))
  #expect(shown.news.items == older.days[0].items)
  #expect(shown.details.count == 2)
  // The row says 415 is ready, so what's new is that build's, also offline.
  #expect(BugKitBuildPage(entry(), remembered: newest, fetched: .failure(failure)).news.newer == newest)
}

@Test func untilTheCockpitAnswersThePageOffersTheBuildTheRowNames() {
  #expect(BugKitBuildPage(entry()).status == .checking)
  #expect(BugKitBuildPage(entry(), remembered: newest).status == .ready(newest))
  // Taken back from the Cockpit since.
  #expect(
    BugKitBuildPage(entry(), remembered: newest, fetched: .success(.init(builds: [mine]))).status == .upToDate(mine))
}

/// Larry 8614: its old page named no number or date and offered 8587, two days older, as the newest.
@Test func aBuildNewerThanAllListedShowsItselfAndNamesTheOthersAsGoingBack() {
  let ahead = page(entry(number: "500", commit: "dddd4444"), [mine, newest])
  #expect(ahead.version == "1.0 (500)")
  #expect(ahead.built != nil)
  #expect(ahead.status == .upToDate(nil))
  #expect(ahead.news.newer == nil)
  #expect(ahead.details.suffix(2) == [.build(newest, older: true), .build(mine, older: true)])
  #expect(BugKitUpdates.installTitle(newest, older: true, otherwise: "Install") == "Go back to 415")
  #expect(BugKitUpdates.installTitle(newest, older: false, otherwise: "Install") == "Install")
}

@Test func withoutNumbersABuildListedAfterThisOneIsOlder() {
  let (first, own, last) = (listed(nil, "eeee5555"), listed(nil, "aaaa1111"), listed(nil, "ffff6666"))
  let index = CockpitBuildIndex(builds: [first, own, last])
  let running = entry(number: "1").running
  #expect(BugKitUpdates.isOlder(last, than: running, in: index))
  #expect(!BugKitUpdates.isOlder(first, than: running, in: index))
}

@Test func aBuildTheCockpitDoesNotListSaysOnlyWhatIsKnown() {
  let unknown = page(entry(number: "1", commit: nil), [newest])
  #expect(unknown.status == .cantTell)
  #expect(unknown.details.last == .build(newest, older: false))
  #expect(page(entry(number: "412", commit: nil), [newest]).status == .ready(newest))
  let branch = listed("500", "dddd4444", channel: "branch")
  #expect(page(entry(number: "500", commit: "dddd4444"), [mine, branch]).status == .branchBuild)
  #expect(page(entry(), [branch]).status == .noBuilds(onlyBranches: true))
  #expect(page(entry(), []).status == .noBuilds(onlyBranches: false))
}

@Test func anAppThatNamesNoCockpitStillShowsItsBuild() {
  let shown = BugKitBuildPage(entry(offersUpdates: false))
  #expect(shown.title == "Build 412")
  #expect(shown.parts == [.thisBuild, .whatsNew, .details])
}

@Test func localChangesNeedTheirOwnBuildDate() {
  var listing = mine
  listing.builtAt = "2026-12-29T18:20:05Z"
  let clean = BugKitBuildEntry(cockpit: nil, running: entry().running, about: BugKitAboutInfo(infoDictionary: [:]))
  #expect(page(clean, [listing]).built == Date(timeIntervalSince1970: 1_798_568_405))
  var dirty = clean.running
  dirty.dirty = true
  let local = BugKitBuildEntry(cockpit: nil, running: dirty, about: clean.about)
  #expect(page(local, [listing]).built == nil)
  let stamped = BugKitBuildEntry(cockpit: nil, running: dirty, about: entry().about)
  #expect(page(stamped, [listing]).built == Date(timeIntervalSince1970: 1_798_568_405))
}

@Test func aHigherMainBuildWithoutACommitOrLinkQualifiesTheNewestClaim() {
  let noLink = listed("415", "cccc3333", install: false)
  let noCommit = listed("415", "")
  let branch = listed("416", "dddd4444", install: false, channel: "branch")
  for running in [entry().running, entry(commit: nil).running, entry(commit: "eeee5555").running] {
    for unavailable in [noLink, noCommit] {
      let index = CockpitBuildIndex(builds: [mine, unavailable])
      #expect(BugKitUpdatesPage.upToDateTitle(running: running, index: index) == "There is nothing newer to install")
    }
    let index = CockpitBuildIndex(builds: [mine, branch, listed("408", "", install: false)])
    #expect(BugKitUpdatesPage.upToDateTitle(running: running, index: index) == "You have the newest")
  }
}

@Test func updatesExplainsNumberComparisonsWithoutACommit() {
  let running = entry(commit: nil).running
  for build in [newest, listed("408", "dddd4444")] {
    let index = CockpitBuildIndex(builds: [build])
    #expect(
      BugKitUpdatesPage.comparisonLine(running: running, index: index)
        == "This build names no commit. Updates compares build numbers.")
  }
  let index = CockpitBuildIndex(builds: [listed(nil, "dddd4444")])
  #expect(
    BugKitUpdatesPage.comparisonLine(running: running, index: index)
      == "This build names no commit, so Updates can't tell which builds are newer.")
}
