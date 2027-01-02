// Story 035 (#151): Updates compares this build with the Cockpit's /builds/index.json. The index below is written by
// hand in the shape the contract names (docs/integration.md): the expectations come from the
// story's scenarios, not from the code.

import Foundation
import Testing
@testable import BugKit

private let bundle = "com.example.app"

private func item(_ story: Int, _ sha: String) -> WhatsNewItem {
  WhatsNewItem(story: story, text: "story \(story)", sha: sha)
}

private func feed(_ items: [WhatsNewItem]) -> WhatsNewFeed {
  WhatsNewFeed(generated: "2026-11-30", days: [WhatsNewDay(day: "2026-11-30", items: items)])
}

private func build(
  _ name: String, sha: String?, at: String, changes: WhatsNewFeed? = nil, bundleID: String = bundle
)
  -> CockpitBuild
{
  CockpitBuild(
    name: name, bundleID: bundleID, version: "1.0", build: name, sha: sha, builtAt: at,
    install: "itms-services://?action=download-manifest&url=https://cockpit.example/builds/\(name).plist",
    changes: changes)
}

private let ownFeed = feed([item(1, "aaaa1111")])

// Three builds of this app (newest last-built first in time, listed out of order), one of another app.
private let index = CockpitBuildIndex(builds: [
  build(
    "app-cccc3333", sha: "cccc3333", at: "2026-11-30T12:00:00Z",
    changes: feed([item(3, "cccc3333"), item(2, "bbbb2222"), item(1, "aaaa1111")])),
  build("other-dddd4444", sha: "dddd4444", at: "2026-11-30T13:00:00Z", bundleID: "com.example.other"),
  build("app-aaaa1111", sha: "aaaa1111", at: "2026-11-28T12:00:00Z", changes: ownFeed),
  build(
    "app-bbbb2222", sha: "bbbb2222", at: "2026-11-29T12:00:00Z",
    changes: feed([item(2, "bbbb2222"), item(1, "aaaa1111")])),
])

@Test func behindListsNewerBuildsNewestFirstWithWhatEachAdded() {
  let running = BugKitRunningBuild(bundleID: bundle, commit: "aaaa1111aaaa1111", feed: ownFeed)
  guard case .behind(let newer) = BugKitUpdates.status(running: running, index: index) else {
    Issue.record("expected behind"); return
  }
  #expect(newer.map(\.build.name) == ["app-cccc3333", "app-bbbb2222"])
  // Each build shows only what it added over the next older listed build (and over this build).
  #expect(newer[0].added.map(\.story) == [3])
  #expect(newer[1].added.map(\.story) == [2])
  #expect(newer[0].build.installURL?.scheme == "itms-services")
}

@Test func aCommitThatBuiltTwoStoriesAddsALineForEach() {
  let both = feed([item(12, "cccc3333"), item(13, "cccc3333"), item(12, "CCCC3333"), item(1, "aaaa1111")])
  let index = CockpitBuildIndex(builds: [
    build("app-cccc3333", sha: "cccc3333", at: "2026-11-30T12:00:00Z", changes: both),
    build("app-aaaa1111", sha: "aaaa1111", at: "2026-11-28T12:00:00Z", changes: ownFeed),
  ])
  let running = BugKitRunningBuild(bundleID: bundle, commit: "aaaa1111", feed: ownFeed)
  guard case .behind(let newer) = BugKitUpdates.status(running: running, index: index) else {
    Issue.record("expected behind"); return
  }
  #expect(newer.map { $0.added.map(\.story) } == [[12, 13]])
}

@Test func upToDateWhenTheNewestListedBuildIsThisCommit() {
  let running = BugKitRunningBuild(bundleID: bundle, commit: "cccc3333", feed: nil)
  #expect(BugKitUpdates.status(running: running, index: index) == .upToDate(index.builds[0]))
}

@Test func aBuildNotOnTheCockpitSeesEveryListedBuild() {
  let running = BugKitRunningBuild(bundleID: bundle, commit: "eeee5555", feed: ownFeed)
  guard case .notListed(let builds) = BugKitUpdates.status(running: running, index: index) else {
    Issue.record("expected notListed"); return
  }
  #expect(builds.map(\.build.name) == ["app-cccc3333", "app-bbbb2222", "app-aaaa1111"])
  // The oldest listed build adds nothing this build's own feed already has.
  #expect(builds[2].added.isEmpty)
}

@Test func noCommitInTheInfoPlistMeansCantCompare() {
  let running = BugKitRunningBuild(infoDictionary: ["CFBundleIdentifier": bundle, "BUGKIT_COMMIT": "unknown"])
  #expect(running.commit == nil)
  if case .cantCompare = BugKitUpdates.status(running: running, index: index) {
  } else {
    Issue.record("a build with no commit can't be compared")
  }
}

// A build whose built_at doesn't parse sorts after every dated build, so the order stays total: listed as C(11-29),
// A(no date), B(11-30), the newest is B, then C, then A.
@Test func aBuildWithoutADateSortsAfterTheDatedOnes() {
  let undated = CockpitBuildIndex(builds: [
    build("app-cccc3333", sha: "cccc3333", at: "2026-11-29T12:00:00Z"),
    build("app-aaaa1111", sha: "aaaa1111", at: "2026-11-30T12:00:00"),
    build("app-bbbb2222", sha: "bbbb2222", at: "2026-11-30T12:00:00Z"),
  ])
  let running = BugKitRunningBuild(bundleID: bundle, commit: "aaaa1111")
  #expect(
    BugKitUpdates.builds(for: running, in: undated).map(\.name) == [
      "app-bbbb2222", "app-cccc3333", "app-aaaa1111",
    ])
  guard case .behind(let newer) = BugKitUpdates.status(running: running, index: undated) else {
    Issue.record("expected behind"); return
  }
  #expect(newer.map(\.build.name) == ["app-bbbb2222", "app-cccc3333"])
}

@Test func anAppWithNoListedBuildsSaysSo() {
  let running = BugKitRunningBuild(bundleID: "com.example.none", commit: "aaaa1111")
  #expect(BugKitUpdates.status(running: running, index: index) == .noBuilds)
}

@Test func aDirtyBuildMatchesTheCleanBuildOfItsCommit() {
  let running = BugKitRunningBuild(
    infoDictionary: ["CFBundleIdentifier": bundle, "BugKitCommit": "CCCC3333CCCC-dirty"])
  #expect(running.commit == "cccc3333cccc")
  #expect(running.dirty)
  #expect(BugKitUpdates.status(running: running, index: index) == .upToDate(index.builds[0]))
}

@Test func theCommitComesFromTheFirstKeyThatHoldsOne() {
  let running = BugKitRunningBuild(infoDictionary: [
    "CFBundleIdentifier": bundle, "CFBundleShortVersionString": "2.0", "CFBundleVersion": "77",
    "BugKitCommit": "not a sha", "GitSha": "abcdef0123", "BUGKIT_COMMIT": "1234567",
  ])
  #expect(running.commit == "abcdef0123")
  #expect(running.buildLine == "2.0 (77) abcdef01")
}

@Test func theIndexDecodesTheContractsFieldNames() throws {
  let json = """
    {"builds": [{"name": "app-cccc3333", "bundle_id": "com.example.app", "title": "Example",
      "version": "1.0", "build": "42", "sha": "cccc3333", "dirty": false, "built_at": "2026-11-29T20:07:40Z",
      "install": "itms-services://?action=download-manifest&url=https://c/builds/app-cccc3333.plist",
      "manifest": "https://c/builds/app-cccc3333.plist",
      "changes": {"generated": "2026-11-29", "days": [{"day": "2026-11-29",
        "items": [{"story": 7, "text": "A new card", "sha": "cccc3333"}]}]}},
      {"name": "other-1234567", "bundle_id": "com.example.other", "changes": null}]}
    """
  let decoded = try BugKitUpdates.decodeIndex(Data(json.utf8))
  #expect(decoded.builds.count == 2)
  #expect(decoded.builds[0].bundleID == "com.example.app")
  #expect(decoded.builds[0].builtDate != nil)
  #expect(decoded.builds[0].changes?.days.first?.items.first?.story == 7)
  #expect(decoded.builds[1].changes == nil)
  #expect(decoded.builds[1].installURL == nil)
}

@Test func onlyAnItmsServicesLinkIsOfferedAsAnInstall() {
  var b = build("x", sha: "aaaa1111", at: "2026-11-30T00:00:00Z")
  b.install = "https://evil.example/app.ipa"
  #expect(b.installURL == nil)
}

@Test func theIndexURLNamesThisApp() {
  let url = BugKitUpdates.indexURL(cockpit: URL(string: "https://cockpit.example:8778")!, bundleID: bundle)
  #expect(url?.absoluteString == "https://cockpit.example:8778/builds/index.json?bundle=com.example.app")
}

@Test func noCockpitOrAFailedReadIsCantReachNeverACrash() async {
  let running = BugKitRunningBuild(bundleID: bundle, commit: "aaaa1111")
  let none = await BugKitUpdates.check(cockpit: nil, running: running) { _ in Data() }
  guard case .failure(let noAddress) = none else { Issue.record("expected failure"); return }
  #expect(noAddress.problem(build: "b").message == "Can't reach the Engine")
  #expect(noAddress.reason == "This app has no Cockpit address.", "the log's own words")
  #expect(noAddress.problem(build: "b").extra["reason"] == .string("This app has no Engine address."))
  #expect(noAddress.problem(build: "b").autoFile == false)

  let cockpit = URL(string: "https://cockpit.example")!
  let offline = await BugKitUpdates.check(cockpit: cockpit, running: running) { _ in
    throw URLError(.notConnectedToInternet)
  }
  guard case .failure(let failure) = offline else { Issue.record("expected failure"); return }
  #expect(failure.url == "https://cockpit.example/builds/index.json?bundle=com.example.app")
  #expect(failure.problem(build: "b").copyText.contains("url: https://cockpit.example/builds/index.json"))

  let garbage = await BugKitUpdates.check(cockpit: cockpit, running: running) { _ in Data("<html>".utf8) }
  if case .failure = garbage {} else { Issue.record("unreadable JSON must be a failure") }

  let good = try! JSONEncoder().encode(index)
  let ok = await BugKitUpdates.check(cockpit: cockpit, running: running) { _ in good }
  if case .success(.behind) = ok {} else { Issue.record("expected behind from a good read") }
}

// The Cockpit's side: a trailing -dirty is stripped from `sha` into
// `dirty: true`, and `sha` is absent when the ipa names no commit.

@Test func theCockpitsDirtyFlagDecodesBesideACleanSha() throws {
  let json = """
    {"builds": [{"name": "app-cccc3333-dirty", "bundle_id": "com.example.app", "sha": "cccc3333", "dirty": true,
      "built_at": "2026-11-30T12:00:00Z"}]}
    """
  let decoded = try BugKitUpdates.decodeIndex(Data(json.utf8))
  #expect(decoded.builds[0].dirty == true)
  #expect(BugKitUpdates.commit(of: decoded.builds[0]) == "cccc3333")
  // bug-e2b: a dirty build is no build of main's, so Updates neither lists nor offers it.
  #expect(!decoded.builds[0].isMain)
  let running = BugKitRunningBuild(bundleID: bundle, commit: "cccc3333", dirty: true)
  #expect(BugKitUpdates.status(running: running, index: decoded) == .noBuilds)
}

@Test func aBuildWithNoShaIsNeverCountedAsNewer() throws {
  // The newest listed build names no commit; the next one is this build.
  let json = """
    {"builds": [{"name": "app-unknown", "bundle_id": "com.example.app", "built_at": "2026-11-30T12:00:00Z"},
      {"name": "app-aaaa1111", "bundle_id": "com.example.app", "sha": "aaaa1111",
       "built_at": "2026-11-29T12:00:00Z"}]}
    """
  let decoded = try BugKitUpdates.decodeIndex(Data(json.utf8))
  #expect(decoded.builds[0].sha == nil)
  #expect(BugKitUpdates.commit(of: decoded.builds[0]) == nil)
  let running = BugKitRunningBuild(bundleID: bundle, commit: "aaaa1111")
  #expect(BugKitUpdates.status(running: running, index: decoded) == .upToDate(decoded.builds[1]))

  // With a newer build that does name a commit above it, only that one counts.
  var withNewer = decoded
  withNewer.builds.append(build("app-bbbb2222", sha: "bbbb2222", at: "2026-11-30T13:00:00Z"))
  guard case .behind(let newer) = BugKitUpdates.status(running: running, index: withNewer) else {
    Issue.record("expected behind"); return
  }
  #expect(newer.map(\.build.name) == ["app-bbbb2222"])
}

@Test func thisBuildWithNoCommitCantCompareButStillListsTheBuilds() {
  let running = BugKitRunningBuild(bundleID: bundle, commit: nil)
  guard case .cantCompare(let builds) = BugKitUpdates.status(running: running, index: index) else {
    Issue.record("expected cantCompare"); return
  }
  #expect(builds.map(\.build.name) == ["app-cccc3333", "app-bbbb2222", "app-aaaa1111"])
}

// Story 035, "The app names its Cockpit by a setting": the Info.plist key BugKitCockpitURL is the whole adoption. The
// expected values come from the scenario's rules (http or https with a host; absent, blank, an unexpanded build
// setting or anything else means no Cockpit), not from the code.
@Test func theCockpitComesFromTheInfoPlistKey() {
  let url = BugKitUpdates.cockpitURL(infoDictionary: ["BugKitCockpitURL": "https://cockpit.example"])
  #expect(url?.absoluteString == "https://cockpit.example")
  #expect(
    BugKitUpdates.cockpitURL(infoDictionary: ["BugKitCockpitURL": "  http://box.local:8778 \n"])?.absoluteString
      == "http://box.local:8778")
}

@Test func noUsableKeyMeansNoCockpit() {
  for value: Any in ["", "   ", "$(BUGKIT_COCKPIT_URL)", "cockpit.example", "ftp://cockpit.example", "https://", 42] {
    #expect(BugKitUpdates.cockpitURL(infoDictionary: ["BugKitCockpitURL": value]) == nil, "\(value)")
  }
  #expect(BugKitUpdates.cockpitURL(infoDictionary: [:]) == nil)
}

@Test func theSettingsCockpitBuildsTheSameIndexURL() {
  let cockpit = BugKitUpdates.cockpitURL(infoDictionary: ["BugKitCockpitURL": "https://cockpit.example"])!
  #expect(
    BugKitUpdates.indexURL(cockpit: cockpit, bundleID: bundle)?.absoluteString
      == "https://cockpit.example/builds/index.json?bundle=com.example.app")
}

@Test func theCockpitsChannelDecodes() throws {
  // A row as the Cockpit writes it (bug-e2b): index.json stays newest-file-first, so the client filters and orders.
  let json = """
    {"builds": [{"name": "app-dddd4444", "bundle_id": "com.example.app", "build": "999", "sha": "dddd4444",
      "channel": "branch", "built_at": "2026-12-14T12:00:00Z"},
      {"name": "app-cccc3333", "bundle_id": "com.example.app", "build": "120", "sha": "cccc3333",
      "channel": "main", "built_at": "2026-12-13T12:00:00Z"}]}
    """
  let decoded = try BugKitUpdates.decodeIndex(Data(json.utf8))
  #expect(decoded.builds.map(\.channel) == ["branch", "main"])
  #expect(decoded.builds.map(\.isMain) == [false, true])
  let running = BugKitRunningBuild(bundleID: bundle, build: "100", commit: "aaaa1111")
  #expect(BugKitUpdates.builds(for: running, in: decoded).map(\.name) == ["app-cccc3333"])
}
