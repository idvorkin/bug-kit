// Stories 036, 037, 103, 104 and 110: the automatic update check. Expectations come from the stories' scenarios: the
// 30-minute throttle, which build is offered, dismissal per build, the log, the once-only announcement, nothing while
// the app is busy, iOS's install question once per build, and the wait that a caution's later choice starts.

import Foundation
import Testing
@testable import BugKit

private let bundleID = "com.example.app"
private let cockpit = URL(string: "https://cockpit.example")!

private func listed(
  _ name: String, sha: String?, number: String?, at: String, bundle: String = bundleID, install: Bool = true
) -> CockpitBuild {
  CockpitBuild(
    name: name, bundleID: bundle, version: "1.0", build: number, sha: sha, builtAt: at,
    install: install ? "itms-services://?action=download-manifest&url=https://cockpit.example/\(name).plist" : nil)
}

private func running(_ sha: String?, number: String) -> BugKitRunningBuild {
  BugKitRunningBuild(bundleID: bundleID, version: "1.0", build: number, commit: sha)
}

private func json(_ builds: [CockpitBuild]) -> Data {
  try! JSONEncoder().encode(CockpitBuildIndex(builds: builds))
}

/// Counts the reads and serves whatever `body` holds now.
private final class Server: @unchecked Sendable {
  private let lock = NSLock()
  private var _body: Result<Data, Error>
  private var _reads = 0
  init(_ builds: [CockpitBuild]) { _body = .success(json(builds)) }
  var reads: Int { lock.withLock { _reads } }
  func serve(_ builds: [CockpitBuild]) { lock.withLock { _body = .success(json(builds)) } }
  func fail() { lock.withLock { _body = .failure(URLError(.notConnectedToInternet)) } }
  func load(_ url: URL) throws -> Data {
    try lock.withLock {
      _reads += 1
      return try _body.get()
    }
  }
}

private final class Log: @unchecked Sendable {
  private let lock = NSLock()
  private var _events: [[String: JSONValue]] = []
  var events: [[String: JSONValue]] { lock.withLock { _events } }
  func record(_ event: String, _ fields: [String: JSONValue]) {
    lock.withLock { _events.append(fields.merging(["event": .string(event)]) { $1 }) }
  }
}

private final class Clock: @unchecked Sendable {
  var now = Date(timeIntervalSince1970: 1_800_000_000)
}

private func defaults() -> UserDefaults {
  let name = "UpdateMonitorTests-\(UUID().uuidString)"
  let defaults = UserDefaults(suiteName: name)!
  defaults.removePersistentDomain(forName: name)
  return defaults
}

@MainActor
private func monitor(
  _ server: Server, running build: BugKitRunningBuild, defaults: UserDefaults, clock: Clock, log: Log? = nil,
  cockpit url: URL? = cockpit, busy: BugKitBusy = BugKitBusy()
) -> BugKitUpdateMonitor {
  BugKitUpdateMonitor(
    cockpit: url, running: build, logger: log.map { log in { @Sendable event, fields in log.record(event, fields) } },
    load: { [server] in try server.load($0) }, defaults: defaults, now: { clock.now },
    busy: busy)
}

private let old = listed("app-aaaa1111", sha: "aaaa1111", number: "100", at: "2026-12-01T00:00:00Z")
private let mid = listed("app-bbbb2222", sha: "bbbb2222", number: "110", at: "2026-12-02T00:00:00Z")
private let new = listed("app-cccc3333", sha: "cccc3333", number: "120", at: "2026-12-03T00:00:00Z")

// MARK: The offer rule

@Test func offersTheHighestNumberedNewerBuild() {
  let index = CockpitBuildIndex(builds: [old, new, mid])
  #expect(BugKitUpdates.offer(running: running("aaaa1111", number: "100"), index: index)?.name == new.name)
}

@Test func aRepublishedOlderBuildSortingFirstIsNotOffered() {
  // The older build was touched later, so it sorts first on the Cockpit.
  let touched = listed("app-aaaa1111", sha: "aaaa1111", number: "100", at: "2026-12-09T00:00:00Z")
  let index = CockpitBuildIndex(builds: [touched, mid])
  #expect(BugKitUpdates.offer(running: running("bbbb2222", number: "110"), index: index) == nil)
}

@Test func aCableBuildAheadOfTheCockpitGetsNoOffer() {
  let index = CockpitBuildIndex(builds: [old, mid, new])
  #expect(BugKitUpdates.offer(running: running("dddd4444", number: "130"), index: index) == nil)
}

@Test func aBuildThatAgedOffTheCockpitIsOfferedTheNewest() {
  let index = CockpitBuildIndex(builds: [mid, new])
  #expect(BugKitUpdates.offer(running: running("99990000", number: "90"), index: index)?.name == new.name)
}

@Test func anEqualNumberIsNeverOffered() {
  let same = listed("app-eeee5555", sha: "eeee5555", number: "120", at: "2026-12-04T00:00:00Z")
  let index = CockpitBuildIndex(builds: [same, new])
  #expect(BugKitUpdates.offer(running: running("cccc3333", number: "120"), index: index) == nil)
}

@Test func withoutWholeNumbersOnlyABuildListedAsNewerIsOffered() {
  let a = listed("app-aaaa1111", sha: "aaaa1111", number: nil, at: "2026-12-01T00:00:00Z")
  let b = listed("app-bbbb2222", sha: "bbbb2222", number: nil, at: "2026-12-02T00:00:00Z")
  let index = CockpitBuildIndex(builds: [a, b])
  #expect(BugKitUpdates.offer(running: running("aaaa1111", number: "?"), index: index)?.name == b.name)
  // Not listed and no numbers: nothing can be called newer.
  #expect(BugKitUpdates.offer(running: running("ffff0000", number: "?"), index: index) == nil)
}

@Test func anUnstampedBuildNumberOfOneDoesNotCompare() {
  // A cable build that kept the template's "1", of a commit the Cockpit doesn't list: nothing can be called newer.
  #expect(
    BugKitUpdates.offer(running: running("ffff0000", number: "1"), index: CockpitBuildIndex(builds: [old, new])) == nil)
  // Listed by commit, it goes by the commit order.
  #expect(
    BugKitUpdates.offer(running: running("aaaa1111", number: "1"), index: CockpitBuildIndex(builds: [old, new]))?.name
      == new.name)
}

@Test func anotherAppsBuildOrOneWithoutAnInstallLinkOrCommitIsNotOffered() {
  let other = listed("other-ffff", sha: "ffff9999", number: "999", at: "2026-12-05T00:00:00Z", bundle: "com.other")
  let noLink = listed("app-noLink", sha: "abab1212", number: "500", at: "2026-12-05T00:00:00Z", install: false)
  let noSha = listed("app-nosha", sha: nil, number: "600", at: "2026-12-05T00:00:00Z")
  let index = CockpitBuildIndex(builds: [other, noLink, noSha, old])
  #expect(BugKitUpdates.offer(running: running("aaaa1111", number: "100"), index: index) == nil)
}

@Test func theLabelNamesTheBuildNumber() {
  #expect(BugKitUpdates.label(new) == "Build 120")
}

// MARK: The throttle

@MainActor @Test func checksAtMostEveryThirtyMinutes() async {
  let server = Server([old, new])
  let clock = Clock()
  let check = monitor(server, running: running("aaaa1111", number: "100"), defaults: defaults(), clock: clock)
  #expect(await check.checkIfDue(.launch)?.name == new.name)
  clock.now += 29 * 60
  #expect(await check.checkIfDue(.foreground)?.name == new.name)
  #expect(server.reads == 1)
  clock.now += 60
  await check.checkIfDue(.foreground)
  #expect(server.reads == 2)
}

@MainActor @Test func theThrottleAndTheOfferAreSharedAcrossWindowsAndRelaunches() async {
  let server = Server([old, new])
  let clock = Clock()
  let store = defaults()
  let build = running("aaaa1111", number: "100")
  await monitor(server, running: build, defaults: store, clock: clock).checkIfDue(.launch)
  clock.now += 10 * 60
  let relaunched = monitor(server, running: build, defaults: store, clock: clock)
  #expect(!relaunched.isDue)
  #expect(relaunched.offer?.name == new.name)
  #expect(await relaunched.checkIfDue(.launch)?.name == new.name)
  #expect(server.reads == 1)
}

@MainActor @Test func aFailedCheckCountsAndKeepsTheRememberedOffer() async {
  let server = Server([old, new])
  let clock = Clock()
  let log = Log()
  let check = monitor(server, running: running("aaaa1111", number: "100"), defaults: defaults(), clock: clock, log: log)
  await check.checkIfDue(.launch)
  server.fail()
  clock.now += 31 * 60
  #expect(await check.checkIfDue(.foreground)?.name == new.name)
  clock.now += 5 * 60
  await check.checkIfDue(.foreground)
  #expect(server.reads == 2)
  let failure = log.events.last
  #expect(failure?["status"] == .string("unreachable"))
  #expect(failure?["error"] == .string("Can't reach the Cockpit"))
  #expect(failure?["trigger"] == .string("foreground"))
  #expect(failure?["url"] == .string("https://cockpit.example/builds/index.json?bundle=com.example.app"))
  #expect(failure?["reason"] != nil)
}

@MainActor @Test func withoutACockpitNothingIsCheckedOrLogged() async {
  let server = Server([old, new])
  let log = Log()
  let check = monitor(
    server, running: running("aaaa1111", number: "100"), defaults: defaults(), clock: Clock(), log: log, cockpit: nil)
  #expect(await check.checkIfDue(.launch) == nil)
  #expect(server.reads == 0)
  #expect(log.events.isEmpty)
}

@MainActor @Test func eachCheckLogsItsTriggerOutcomeAndOffer() async {
  let server = Server([old, mid, new])
  let log = Log()
  let check = monitor(
    server, running: running("aaaa1111", number: "100"), defaults: defaults(), clock: Clock(), log: log)
  await check.checkIfDue(.launch)
  let event = log.events.last
  #expect(event?["event"] == .string("updates"))
  #expect(event?["action"] == .string("auto_check"))
  #expect(event?["trigger"] == .string("launch"))
  #expect(event?["status"] == .string("behind"))
  #expect(event?["behind"] == .int(2))
  #expect(event?["offer"] == .string(new.name))
}

@MainActor @Test func installingTheOfferedBuildRetiresIt() async {
  let server = Server([old, new])
  let clock = Clock()
  let store = defaults()
  await monitor(server, running: running("aaaa1111", number: "100"), defaults: store, clock: clock).checkIfDue(.launch)
  // The new build is now running, inside the 30 minutes: the remembered offer is no longer newer.
  let updated = monitor(server, running: running("cccc3333", number: "120"), defaults: store, clock: clock)
  #expect(updated.offer == nil)
}

// MARK: Dismissal

@MainActor @Test func dismissingHidesThatBuildOnlyUntilANewerOneIsListed() async {
  let server = Server([old, mid])
  let clock = Clock()
  let store = defaults()
  let build = running("aaaa1111", number: "100")
  let check = monitor(server, running: build, defaults: store, clock: clock)
  #expect(await check.checkIfDue(.launch)?.name == mid.name)
  check.dismiss()
  #expect(check.offer == nil)
  clock.now += 31 * 60
  #expect(await check.checkIfDue(.foreground) == nil)
  // Across a relaunch too.
  #expect(monitor(server, running: build, defaults: store, clock: clock).offer == nil)
  server.serve([old, mid, new])
  clock.now += 31 * 60
  #expect(await check.checkIfDue(.foreground)?.name == new.name)
}

// MARK: The Build entry (stories 035, 036): the newest build is remembered, and named alike everywhere

/// The page's own answer for the same list: the build its *Install the newest* installs, nil when it says up to date.
private func pageNewest(_ running: BugKitRunningBuild, _ builds: [CockpitBuild]) -> String? {
  let index = CockpitBuildIndex(builds: builds)
  switch BugKitUpdates.status(running: running, index: index) {
  case .behind, .notListed, .cantCompare:
    return BugKitUpdatesPage.newestToInstall(running: running, index: index)?.name
  case .upToDate: return nil
  case let other:
    Issue.record("expected builds of this app, got \(other)")
    return nil
  }
}

@MainActor @Test func closingTheBannerKeepsTheRowSaying415IsReady() async {
  let mine = listed("app-aaaa1111", sha: "aaaa1111", number: "412", at: "2026-12-30T00:00:00Z")
  let ready = listed("app-bbbb2222", sha: "bbbb2222", number: "415", at: "2026-12-31T00:00:00Z")
  let server = Server([mine, ready])
  let clock = Clock()
  let store = defaults()
  let build = running("aaaa1111", number: "412")
  func line(_ check: BugKitUpdateMonitor) -> String {
    BugKitUpdates.entryLine(running: check.running, newest: check.newest)
  }
  let check = monitor(server, running: build, defaults: store, clock: clock)
  #expect(line(check) == "Build 412")
  await check.checkIfDue(.launch)
  check.dismiss()
  #expect(check.banner == nil)
  #expect(line(check) == "Build 412 · 415 is ready")
  // After a relaunch, and a check that finds the same build again.
  let relaunched = monitor(server, running: build, defaults: store, clock: clock)
  #expect(line(relaunched) == "Build 412 · 415 is ready")
  clock.now += 31 * 60
  await relaunched.checkIfDue(.foreground)
  #expect(relaunched.banner == nil)
  #expect(line(relaunched) == "Build 412 · 415 is ready")
  // Once it is installed, nothing waits.
  let updated = monitor(server, running: running("bbbb2222", number: "415"), defaults: store, clock: clock)
  #expect(line(updated) == "Build 415")
}

@MainActor @Test func rowBannerAndPageNameTheSameBuild() async {
  let sameNumber = listed("app-eeee5555", sha: "eeee5555", number: "100", at: "2026-12-09T00:00:00Z")
  let noLink = listed("app-ffff6666", sha: "ffff6666", number: "130", at: "2026-12-09T00:00:00Z", install: false)
  let noCommit = listed("app-nocommit", sha: nil, number: "130", at: "2026-12-09T00:00:00Z")
  let cases: [(String, String?, [CockpitBuild], String?)] = [
    ("behind", "aaaa1111", [old, mid, new], new.name),
    ("up to date", "aaaa1111", [old], nil),
    ("another build with this one's number, written later", "aaaa1111", [sameNumber, old], nil),
    ("the highest has no install link", "aaaa1111", [old, mid, noLink], mid.name),
    ("this build no longer listed, the highest has no install link", "aaaa1111", [mid, noLink], mid.name),
    ("this build no longer listed, the highest names no commit", "aaaa1111", [mid, noCommit], mid.name),
    ("this build names no commit", nil, [old, mid, noLink], mid.name),
  ]
  for (what, commit, builds, expected) in cases {
    let build = running(commit, number: "100")
    let check = monitor(Server(builds), running: build, defaults: defaults(), clock: Clock())
    await check.checkIfDue(.launch)
    #expect(check.newest?.name == expected, "row: \(what)")
    #expect(check.banner?.name == expected, "banner: \(what)")
    #expect(pageNewest(build, builds) == expected, "page: \(what)")
  }
}

@MainActor @Test func whatTheBuildPageReadsIsWhatTheRowAndTheBannerName() async {
  let server = Server([old, mid])
  let check = monitor(server, running: running("aaaa1111", number: "100"), defaults: defaults(), clock: Clock())
  await check.checkIfDue(.launch)
  #expect(check.newest?.name == mid.name)
  // Within the 30 minutes, so only the page reads the list again.
  server.serve([old, mid, new])
  _ = await check.check()
  #expect(check.newest?.name == new.name)
  #expect(check.banner?.name == new.name)
  server.serve([old])
  _ = await check.check()
  #expect(check.newest == nil)
}

@MainActor @Test func anUnstampedOfferNeedsTheSameRunningBuildOrAHigherNumber() async {
  let server = Server([old, mid])
  let store = defaults()
  let clock = Clock()
  let original = running("aaaa1111", number: "1")
  let first = monitor(server, running: original, defaults: store, clock: clock)
  await first.checkIfDue(.launch)
  #expect(first.newest == mid)
  let cable = running("cccc3333", number: "1")
  let next = monitor(server, running: cable, defaults: store, clock: clock)
  #expect(next.banner == nil)
  #expect(next.takeQuestion(openedAt: clock.now) == nil)
  let entry = BugKitBuildEntry(cockpit: cockpit, running: cable)
  #expect(BugKitBuildPage(entry, remembered: next.newest).status == .checking)
  let numbered = monitor(server, running: running("cccc3333", number: "105"), defaults: store, clock: clock)
  #expect(numbered.newest == mid)
}

@MainActor @Test func aDifferentCockpitOrAppStartsWithoutAnOfferOrThrottle() async {
  let server = Server([old, new])
  let store = defaults()
  let clock = Clock()
  let build = running("aaaa1111", number: "100")
  let first = monitor(server, running: build, defaults: store, clock: clock)
  await first.checkIfDue(.launch)
  let other = monitor(
    server, running: build, defaults: store, clock: clock, cockpit: URL(string: "https://other.example"))
  var secondApp = build
  secondApp.bundleID = "com.example.other"
  for check in [other, monitor(server, running: secondApp, defaults: store, clock: clock)] {
    #expect(check.isDue)
    #expect(check.newest == nil)
    #expect(check.takeQuestion(openedAt: clock.now) == nil)
  }
  server.serve([old])
  #expect(await other.checkIfDue(.launch) == nil)
  #expect(server.reads == 2)
  for data in [try! JSONEncoder().encode(new), Data("broken".utf8)] {
    store.set(data, forKey: BugKitUpdateMonitor.cacheKey)
    #expect(first.isDue)
    #expect(first.newest == nil)
  }
}

@MainActor @Test func anEarlierAnswerCannotReplaceALaterPagesAnswer() async throws {
  let store = defaults()
  let build = running("aaaa1111", number: "100")
  let later = monitor(Server([old, new]), running: build, defaults: store, clock: Clock())
  let earlier = BugKitUpdateMonitor(
    cockpit: cockpit, running: build,
    load: { _ in
      _ = await later.check()
      return json([old, mid])
    }, defaults: store)
  await earlier.checkIfDue(.launch)
  #expect(earlier.newest == new)
  #expect(try await earlier.check()?.get().builds == [old, new])
  #expect(later.banner == new)
}

@MainActor @Test func anOvertakenPageShowsTheWithdrawalEvenIfItsReadFails() async throws {
  let store = defaults()
  let build = running("aaaa1111", number: "100")
  let server = Server([old, new])
  let automatic = monitor(server, running: build, defaults: store, clock: Clock())
  let page = BugKitUpdateMonitor(
    cockpit: cockpit, running: build,
    load: { _ in
      server.serve([old])
      await automatic.checkIfDue(.foreground)
      throw URLError(.notConnectedToInternet)
    }, defaults: store)
  let entry = BugKitBuildEntry(cockpit: cockpit, running: build)
  let initial = await automatic.check()
  #expect(BugKitBuildPage(entry, fetched: initial).status == .ready(new))
  let answer = await page.check()
  #expect(BugKitBuildPage(entry, fetched: answer).status == .upToDate(old))
  let change = Notification(name: BugKitUpdateMonitor.changed, object: automatic)
  let index = try #require(page.index(from: change))
  #expect(BugKitBuildPage(entry, fetched: .success(index)).status == .upToDate(old))
  #expect(BugKitUpdates.status(running: build, index: index) == .upToDate(old))
}

@MainActor @Test func cancellingAnAutomaticReadReleasesOnlyItsOwnThrottle() async {
  let store = defaults()
  let build = running("aaaa1111", number: "100")
  let clock = Clock()
  let server = Server([old, new])
  let later = monitor(server, running: build, defaults: store, clock: clock)
  for superseded in [false, true] {
    let first = BugKitUpdateMonitor(
      cockpit: cockpit, running: build,
      load: { _ in
        if superseded {
          clock.now += BugKitUpdates.checkInterval
          await later.checkIfDue(.foreground)
        }
        withUnsafeCurrentTask { $0?.cancel() }
        return json([old, mid])
      }, defaults: store, now: { clock.now })
    await Task { await first.checkIfDue(.entry) }.value
    #expect(later.isDue == !superseded)
    #expect(later.newest == (superseded ? new : nil))
  }
}

@MainActor @Test func requestOrderIsLocalToTheStoreAndSource() async throws {
  let store = defaults()
  let build = running("aaaa1111", number: "100")
  let other = monitor(Server([old, new]), running: build, defaults: defaults(), clock: Clock())
  let clock = Clock()
  let address = monitor(
    Server([old, new]), running: build, defaults: store, clock: clock, cockpit: URL(string: "https://other.example"))
  let page = BugKitUpdateMonitor(
    cockpit: cockpit, running: build,
    load: { _ in
      _ = await other.check()
      await address.checkIfDue(.foreground)
      return json([old, mid])
    }, defaults: store)
  let fetched = await page.check()
  #expect(try fetched?.get().builds == [old, mid])
  #expect(page.index(from: Notification(name: BugKitUpdateMonitor.changed, object: page))?.builds == [old, mid])
  #expect(address.banner == new)
  #expect(address.nextQuestion(openedAt: clock.now) == new)
  #expect(!address.isDue)
  #expect(page.index(from: Notification(name: BugKitUpdateMonitor.changed, object: other)) == nil)
  #expect(page.index(from: Notification(name: BugKitUpdateMonitor.changed, object: address)) == nil)
  let data = try #require(store.data(forKey: BugKitUpdateMonitor.cacheKey))
  let record = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
  #expect(record["order"] == nil)
  #expect(record["answer"] != nil)
}

@MainActor @Test func aFailedAutomaticCheckProtectsItsThrottleAndAllowsItsOwnPagesAnswer() async {
  let build = running("aaaa1111", number: "100")
  let server = Server([])
  server.fail()
  for url in [cockpit, URL(string: "https://other.example")!] {
    let store = defaults()
    let automatic = monitor(server, running: build, defaults: store, clock: Clock(), cockpit: url)
    let page = BugKitUpdateMonitor(
      cockpit: cockpit, running: build,
      load: { _ in
        await automatic.checkIfDue(.foreground)
        return json([old, mid])
      }, defaults: store)
    _ = await page.check()
    #expect(!automatic.isDue)
    #expect(automatic.newest == (url == cockpit ? mid : nil))
  }
}

@Test func listedUpdatesQualifiesOnlyAnUnavailableHigherBuild() {
  let build = running("aaaa1111", number: "100")
  let unavailable = listed("app-cccc3333", sha: nil, number: "120", at: "2026-12-03T00:00:00Z")
  let noLink = listed("app-bbbb2222", sha: "bbbb2222", number: "110", at: "2026-12-02T00:00:00Z", install: false)
  for builds in [[old, unavailable], [old, noLink], [old]] {
    let index = CockpitBuildIndex(builds: builds)
    #expect(BugKitUpdates.status(running: build, index: index) == .upToDate(old))
    let title = BugKitUpdatesPage.upToDateTitle(running: build, index: index, ordinary: "Up to date")
    #expect(title == (builds.count == 1 ? "Up to date" : "There is nothing newer to install"))
  }
}

@Test func aBuildAheadOfTheCockpitIsOfferedNoOlderBuildAsTheNewest() {
  #expect(pageNewest(running("dddd4444", number: "200"), [old, mid, new]) == nil)
}

#if canImport(SwiftUI)
  @Test func upToDateNamesTheNewestBuildOnlyWhenItIsThisOne() {
    func line(_ builds: [CockpitBuild], number: String = "100") -> String? {
      let build = running("aaaa1111", number: number)
      let index = CockpitBuildIndex(builds: builds)
      guard case .upToDate(let listing) = BugKitUpdates.status(running: build, index: index) else { return nil }
      return String(localized: BugKitUpdatesPage.upToDateLine(listing, running: build, index: index))
    }
    let noLink = listed("app-ffff6666", sha: "ffff6666", number: "130", at: "2026-12-09T00:00:00Z", install: false)
    let noCommit = listed("app-nocommit", sha: nil, number: "130", at: "2026-12-09T00:00:00Z")
    let relisted = listed("app-aaaa1111-again", sha: "aaaa1111", number: "120", at: "2026-12-09T00:00:00Z")
    #expect(line([old]) == "The newest build on the Cockpit, 1.0 (100), is this one.")
    #expect(line([old, noLink]) == "The Cockpit has nothing newer to install than 1.0 (100).")
    #expect(line([old, noCommit]) == "The Cockpit has nothing newer to install than 1.0 (100).")
    #expect(line([relisted]) == "The Cockpit has nothing newer to install than 1.0 (100).")
    #expect(line([old, relisted]) == "The Cockpit has nothing newer to install than 1.0 (100).")
    #expect(line([old, mid], number: "115") == "The Cockpit has nothing newer to install than 1.0 (115).")
  }
#endif

// MARK: Story 037: announced once

@MainActor @Test func aBackgroundCheckAnnouncesEachBuildOnceAndNeverADismissedOne() async {
  let server = Server([old, mid])
  let clock = Clock()
  let check = monitor(server, running: running("aaaa1111", number: "100"), defaults: defaults(), clock: clock)
  #expect(await check.backgroundCheck()?.name == mid.name)
  clock.now += 31 * 60
  #expect(await check.backgroundCheck() == nil)
  server.serve([old, mid, new])
  clock.now += 31 * 60
  #expect(await check.checkIfDue(.foreground)?.name == new.name)
  check.dismiss()
  clock.now += 31 * 60
  #expect(await check.backgroundCheck() == nil)
}

// MARK: Only main's builds, one order (bug-e2b)

@Test func aBranchBuildWithAHigherNumberIsNeitherOfferedNorListed() {
  let branch = listed("app-dddd4444-branch", sha: "dddd4444", number: "999", at: "2026-12-04T00:00:00Z")
  let dirty = listed("app-eeee5555-dirty", sha: "eeee5555", number: "998", at: "2026-12-04T01:00:00Z")
  let index = CockpitBuildIndex(builds: [branch, dirty, old, new])
  let build = running("aaaa1111", number: "100")
  #expect(BugKitUpdates.offer(running: build, index: index)?.name == new.name)
  #expect(BugKitUpdates.builds(for: build, in: index).map(\.name) == [new.name, old.name])
  guard case .behind(let newer) = BugKitUpdates.status(running: build, index: index) else {
    Issue.record("expected behind")
    return
  }
  #expect(newer.map(\.build.name) == [new.name])
}

@Test func theCockpitsChannelDecidesOverTheName() {
  var marked = listed("app-ffff6666", sha: "ffff6666", number: "999", at: "2026-12-04T00:00:00Z")
  marked.channel = "lane-3"
  var named = listed("app-abab7777-branch", sha: "abab7777", number: "130", at: "2026-12-04T00:00:00Z")
  named.channel = "main"
  let index = CockpitBuildIndex(builds: [marked, named, new])
  #expect(BugKitUpdates.offer(running: running("aaaa1111", number: "100"), index: index)?.name == named.name)
}

@Test func updatesAndTheBannerOrderByBuildNumberNotByWhenTheFileWasWritten() {
  // The old build was re-published (touched) last, so it has the newest date.
  let touched = listed("app-aaaa1111", sha: "aaaa1111", number: "100", at: "2026-12-09T00:00:00Z")
  let index = CockpitBuildIndex(builds: [touched, mid, new])
  let build = running("99990000", number: "90")
  #expect(BugKitUpdates.builds(for: build, in: index).map(\.name) == [new.name, mid.name, touched.name])
  #expect(BugKitUpdates.offer(running: build, index: index)?.name == new.name)
}

// MARK: bug-0fb

@MainActor @Test func aRememberedBranchOfferIsNotShown() async {
  // A 0.4.13 build remembered a branch build (higher number) as its offer, without the Cockpit's channel, so its name
  // looks like main's; this build must not show it.
  let unmarked = listed("app-dddd4444", sha: "dddd4444", number: "999", at: "2026-12-04T00:00:00Z")
  let branch = listed("app-dddd4444-branch", sha: "dddd4444", number: "999", at: "2026-12-04T00:00:00Z")
  let store = defaults()
  store.set(try! JSONEncoder().encode(unmarked), forKey: "bugkit.updates.offer")
  let check = monitor(Server([old]), running: running("aaaa1111", number: "100"), defaults: store, clock: Clock())
  #expect(check.offer == nil)
  store.set(try! JSONEncoder().encode(branch), forKey: BugKitUpdateMonitor.cacheKey)
  #expect(check.offer == nil)
  #expect(!BugKitUpdates.isOfferable(branch, running: running("aaaa1111", number: "100")))
}

@Test func onlyBranchBuildsIsToldApartFromNoBuilds() {
  let branch = listed("app-dddd4444-branch", sha: "dddd4444", number: "999", at: "2026-12-04T00:00:00Z")
  let build = running("aaaa1111", number: "100")
  #expect(BugKitUpdates.onlyBranchBuilds(running: build, index: CockpitBuildIndex(builds: [branch])))
  #expect(!BugKitUpdates.onlyBranchBuilds(running: build, index: CockpitBuildIndex(builds: [])))
  #expect(!BugKitUpdates.onlyBranchBuilds(running: build, index: CockpitBuildIndex(builds: [branch, old])))
}

@Test func aRunningBranchBuildIsRecognised() {
  let branch = listed("app-dddd4444-branch", sha: "dddd4444", number: "999", at: "2026-12-04T00:00:00Z")
  let index = CockpitBuildIndex(builds: [branch, old])
  #expect(BugKitUpdates.isBranchBuild(running: running("dddd4444", number: "999"), index: index))
  #expect(!BugKitUpdates.isBranchBuild(running: running("aaaa1111", number: "100"), index: index))
}

// MARK: Story 103: nothing while the app is busy

@MainActor @Test func theBannerGoesWhileBusyAndComesBack() async {
  let signal = BugKitBusy()
  let mark = BugKitBusyMark(in: signal)
  let check = monitor(
    Server([old, new]), running: running("aaaa1111", number: "100"), defaults: defaults(), clock: Clock(), busy: signal)
  await check.checkIfDue(.launch)
  #expect(check.banner?.name == new.name)
  mark.set(.recording)
  #expect(check.banner == nil)
  mark.set(nil)
  #expect(check.banner?.name == new.name)
}

@MainActor @Test func aBuildFoundWhileBusyIsAnnouncedByALaterCheck() async {
  let signal = BugKitBusy()
  let mark = BugKitBusyMark(in: signal)
  let clock = Clock()
  let check = monitor(
    Server([old, new]), running: running("aaaa1111", number: "100"), defaults: defaults(), clock: clock, busy: signal)
  mark.set(.call)
  #expect(await check.backgroundCheck() == nil)
  mark.set(nil)
  clock.now += 31 * 60
  #expect(await check.backgroundCheck()?.name == new.name)
}

// MARK: Story 104: iOS's question, once per build

@MainActor @Test func theQuestionOpensOncePerBuildAndTheBannerStays() async {
  let server = Server([old, mid])
  let clock = Clock()
  let log = Log()
  let store = defaults()
  let build = running("aaaa1111", number: "100")
  let check = monitor(server, running: build, defaults: store, clock: clock, log: log)
  await check.checkIfDue(.launch)
  #expect(check.takeQuestion(openedAt: clock.now)?.name == mid.name)
  #expect(log.events.last?["action"] == .string("ask_install"))
  // Cancelled: opened again, and after a relaunch, only the banner offers it.
  #expect(check.takeQuestion(openedAt: clock.now) == nil)
  let relaunched = monitor(server, running: build, defaults: store, clock: clock)
  #expect(relaunched.takeQuestion(openedAt: clock.now) == nil)
  #expect(relaunched.banner?.name == mid.name)
  // A newer build asks once more; when it is taken back, the earlier one doesn't ask again.
  server.serve([old, mid, new])
  clock.now += 31 * 60
  await check.checkIfDue(.foreground)
  #expect(check.takeQuestion(openedAt: clock.now)?.name == new.name)
  server.serve([old, mid])
  clock.now += 31 * 60
  await check.checkIfDue(.foreground)
  #expect(check.banner?.name == mid.name)
  #expect(check.takeQuestion(openedAt: clock.now) == nil)
}

@MainActor @Test func aBusyAppIsAskedTheNextTimeItIsOpenedIdle() async {
  let signal = BugKitBusy()
  let mark = BugKitBusyMark(in: signal)
  let clock = Clock()
  let log = Log()
  let check = monitor(
    Server([old, new]), running: running("aaaa1111", number: "100"), defaults: defaults(), clock: clock, log: log,
    busy: signal)
  await check.checkIfDue(.launch)
  let opened = clock.now
  mark.set(.unsent)
  #expect(check.takeQuestion(openedAt: opened) == nil)
  #expect(log.events.last?["action"] == .string("ask_install_waits"))
  #expect(log.events.last?["busy"] == .array([.string("unsent")]))
  // Sent a minute later, mid-use: still not until the app is opened again.
  mark.set(nil)
  clock.now += 60
  #expect(check.takeQuestion(openedAt: opened) == nil)
  #expect(check.takeQuestion(openedAt: nil) == nil)
  #expect(check.takeQuestion(openedAt: clock.now)?.name == new.name)
}

@MainActor @Test func theQuestionOnlyOpensForAnOfferTheCockpitJustConfirmed() async {
  let server = Server([old, new])
  let clock = Clock()
  let check = monitor(server, running: running("aaaa1111", number: "100"), defaults: defaults(), clock: clock)
  await check.checkIfDue(.launch)
  // A day later the Cockpit can't be reached: the remembered build may have been taken back.
  clock.now += 24 * 3600
  server.fail()
  await check.checkIfDue(.launch)
  #expect(check.banner?.name == new.name)
  #expect(check.takeQuestion(openedAt: clock.now) == nil)
}

@MainActor @Test func aClosedBannerOrATapOnInstallSettlesTheQuestion() async {
  let clock = Clock()
  let build = running("aaaa1111", number: "100")
  let closed = monitor(Server([old, new]), running: build, defaults: defaults(), clock: clock)
  await closed.checkIfDue(.launch)
  closed.dismiss()
  #expect(closed.takeQuestion(openedAt: clock.now) == nil)
  let tapped = monitor(Server([old, new]), running: build, defaults: defaults(), clock: clock)
  await tapped.checkIfDue(.launch)
  tapped.markAsked(new)
  #expect(tapped.takeQuestion(openedAt: clock.now) == nil)
}

@MainActor @Test func openingIsLaunchingOrComingBackFromTheBackground() {
  let start = Date(timeIntervalSince1970: 1_800_000_000)
  let opening = BugKitOpening()
  #expect(opening.window(inFront: false, now: start) == nil)
  #expect(opening.window(inFront: true, now: start + 1) == start + 1)
  // Control Center or iOS's own alert: not in front meanwhile, and not opened again after.
  #expect(opening.window(inFront: false, now: start + 60) == nil)
  #expect(opening.window(inFront: true, now: start + 70) == start + 1)
  // The whole app went to the background and came back.
  #expect(opening.window(inFront: false, now: start + 80) == nil)
  opening.leave()
  #expect(opening.window(inFront: false, now: start + 90) == nil)
  #expect(opening.window(inFront: true, now: start + 91) == start + 91)
}

@MainActor @Test func aSecondWindowDoesNotOpenAnAppInUse() async {
  let clock = Clock()
  let check = monitor(
    Server([old, new]), running: running("aaaa1111", number: "100"), defaults: defaults(), clock: clock)
  let opening = BugKitOpening()
  let launched = clock.now
  #expect(opening.window(inFront: true, now: clock.now) == launched)
  // The Cockpit answers too late for this opening; the first window stays in use.
  clock.now += 60
  await check.checkIfDue(.launch)
  // A second window opens beside it, goes to the background and comes back: no question.
  #expect(check.takeQuestion(openedAt: opening.window(inFront: true, now: clock.now)) == nil)
  clock.now += 60
  #expect(opening.window(inFront: false, now: clock.now) == nil)
  clock.now += 60
  #expect(check.takeQuestion(openedAt: opening.window(inFront: true, now: clock.now)) == nil)
  // The whole app goes to the background: the next window in front opens it.
  opening.leave()
  clock.now += 60
  #expect(check.takeQuestion(openedAt: opening.window(inFront: true, now: clock.now))?.name == new.name)
}

// MARK: Story 110: a caution and its later choice

@MainActor @Test func theLaterChoiceHoldsBackEveryOfferAlsoOfANewerBuildUntilTheNextDay() async {
  let server = Server([old, mid])
  let clock = Clock()
  clock.now = Calendar.current.startOfDay(for: clock.now) + 10 * 3600
  let store = defaults()
  let build = running("aaaa1111", number: "100")
  let check = monitor(server, running: build, defaults: store, clock: clock)
  await check.checkIfDue(.launch)
  check.installLater(mid)
  #expect(check.banner == nil)
  #expect(check.nextQuestion(openedAt: clock.now) == nil)
  // 11:30 PM, with a newer build, after a relaunch.
  server.serve([old, mid, new])
  clock.now += 13 * 3600 + 30 * 60
  let relaunched = monitor(server, running: build, defaults: store, clock: clock)
  #expect(await relaunched.backgroundCheck() == nil)
  #expect(relaunched.banner == nil)
  #expect(relaunched.nextQuestion(openedAt: clock.now) == nil)
  // 12:10 AM.
  clock.now += 40 * 60
  #expect(await relaunched.backgroundCheck()?.name == new.name)
  #expect(relaunched.banner?.name == new.name)
  #expect(relaunched.nextQuestion(openedAt: clock.now)?.name == new.name)
}

@MainActor @Test func onceTheWaitIsOverTheNextOpeningAsksAgainAboutABuildAskedAboutBefore() async {
  let clock = Clock()
  clock.now = Calendar.current.startOfDay(for: clock.now) + 10 * 3600
  let log = Log()
  let store = defaults()
  let check = monitor(
    Server([old, new]), running: running("aaaa1111", number: "100"), defaults: store, clock: clock, log: log)
  await check.checkIfDue(.launch)
  // Install now, then Cancel in iOS's question: the banner stays, and its later choice is tapped.
  check.markAsked(new)
  #expect(check.nextQuestion(openedAt: clock.now) == nil)
  check.installLater(new)
  #expect(log.events.last?["action"] == .string("install_later"))
  // Updates installs during the wait too; cancelled again, that doesn't use up the question after it.
  check.markAsked(new)
  clock.now += 20 * 60
  BugKitUpdates.endInstallWait(logger: { log.record($0, $1) }, defaults: store)
  #expect(log.events.last?["action"] == .string("install_wait_over"))
  #expect(check.banner?.name == new.name)
  #expect(check.nextQuestion(openedAt: clock.now)?.name == new.name)
}

/// A window's dialog, open or not, as `BugKitCautionDialog` keeps it.
@MainActor private final class CautionWindow {
  var isOpen = false
  var isUnderAReport = false
  var closed = 0

  func asks(_ opening: BugKitOpening) -> Bool {
    let may = opening.takeCaution(for: self) { [self] in
      guard isOpen else { return true }
      guard !isUnderAReport else { return false }
      isOpen = false
      closed += 1
      return true
    }
    if may { isOpen = true }
    return may
  }
}

@MainActor @Test func aCautionIsShownOncePerOpeningAndAgainAtTheNextWhenNobodyAnswered() async {
  let clock = Clock()
  let check = monitor(
    Server([old, new]), running: running("aaaa1111", number: "100"), defaults: defaults(), clock: clock)
  let opening = BugKitOpening()
  let first = CautionWindow()
  let second = CautionWindow()
  #expect(!first.asks(opening))
  await check.checkIfDue(.launch)
  #expect(check.nextQuestion(openedAt: opening.window(inFront: true, now: clock.now))?.name == new.name)
  #expect(first.asks(opening))
  // A second window that came back with the first.
  #expect(!second.asks(opening))
  // The app left the screen before anyone answered, and is opened again.
  opening.leave()
  clock.now += 60
  #expect(check.nextQuestion(openedAt: opening.window(inFront: true, now: clock.now))?.name == new.name)
  #expect(first.asks(opening))
}

@MainActor @Test func theWindowInFrontTakesOverADialogLeftOpenInAnotherWindow() {
  let start = Date(timeIntervalSince1970: 1_800_000_000)
  let opening = BugKitOpening()
  let first = CautionWindow()
  let second = CautionWindow()
  _ = opening.window(inFront: true, now: start)
  #expect(first.asks(opening))
  // Left unanswered; the same window comes back and keeps its dialog.
  opening.leave()
  _ = opening.window(inFront: true, now: start + 60)
  _ = first.asks(opening)
  #expect(first.isOpen)
  #expect(first.closed == 0)
  // Left again; now the other window comes to the front.
  opening.leave()
  _ = opening.window(inFront: true, now: start + 120)
  #expect(second.asks(opening))
  #expect(!first.isOpen)
  #expect(second.isOpen)
  // The first window comes to the front too, in the same opening.
  #expect(!first.asks(opening))
  #expect(!first.isOpen)
  #expect(second.isOpen)
}

@MainActor @Test func aDialogUnderAReportStaysAndNoOtherWindowShowsOneInThatOpening() {
  let start = Date(timeIntervalSince1970: 1_800_000_000)
  let opening = BugKitOpening()
  let first = CautionWindow()
  let second = CautionWindow()
  _ = opening.window(inFront: true, now: start)
  #expect(first.asks(opening))
  first.isUnderAReport = true
  opening.leave()
  _ = opening.window(inFront: true, now: start + 60)
  #expect(!second.asks(opening))
  #expect(first.isOpen)
  #expect(!second.isOpen)
  // The report is sent within the same opening.
  first.isUnderAReport = false
  #expect(!second.asks(opening))
  #expect(first.isOpen)
  // The next opening moves the dialog to the window in front.
  opening.leave()
  _ = opening.window(inFront: true, now: start + 120)
  #expect(second.asks(opening))
  #expect(!first.isOpen)
  #expect(second.isOpen)
}
