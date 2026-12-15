// Story 036, bug-cz4: Install did nothing on the phone. Each tap is judged (refused, no prompt, prompted), logged as
// `install_open`, and a refusal or a missing prompt becomes a copyable error that points at the Cockpit's builds page.
// The expectations come from the story's "Install does nothing" scenario.

import Foundation
import Testing
@testable import BugKit

private let offer = CockpitBuild(
  name: "grabber-33f057ead", bundleID: "com.idvorkin.grabbernative", version: "2.0.0", build: "5359",
  sha: "33f057ead",
  install: "itms-services://?action=download-manifest&url=https://c.example.ts.net/builds/grabber-33f057ead.plist",
  manifest: "https://c.example.ts.net/builds/grabber-33f057ead.plist")
private let running = BugKitRunningBuild(
  bundleID: "com.idvorkin.grabbernative", version: "2.0.0", build: "5349", commit: "54d9d24e4")

@Test func installOutcomeFollowsWhatIOSDid() {
  #expect(BugKitInstallOutcome(accepted: false, leftApp: false) == .refused)
  #expect(BugKitInstallOutcome(accepted: false, leftApp: true) == .refused)
  #expect(BugKitInstallOutcome(accepted: true, leftApp: false) == .noPrompt)
  #expect(BugKitInstallOutcome(accepted: true, leftApp: true) == .prompted)
}

@Test func buildsPageIsTheCockpitsBuildsFolder() {
  let cockpit = URL(string: "https://c.example.ts.net")!
  #expect(
    BugKitUpdates.buildsPage(cockpit: cockpit, build: offer)?.absoluteString == "https://c.example.ts.net/builds/")
  let trailing = URL(string: "https://c.example.ts.net/")!
  #expect(
    BugKitUpdates.buildsPage(cockpit: trailing, build: offer)?.absoluteString == "https://c.example.ts.net/builds/")
}

@Test func buildsPageWithoutACockpitComesFromTheManifest() {
  #expect(BugKitUpdates.buildsPage(cockpit: nil, build: offer)?.absoluteString == "https://c.example.ts.net/builds/")
  var noManifest = offer
  noManifest.manifest = nil
  // The manifest inside the install link, when the build lists none of its own.
  #expect(
    BugKitUpdates.buildsPage(cockpit: nil, build: noManifest)?.absoluteString == "https://c.example.ts.net/builds/")
  var nothing = noManifest
  nothing.install = nil
  #expect(BugKitUpdates.buildsPage(cockpit: nil, build: nothing) == nil)
}

@Test func installOpenIsLoggedAsSoonAsIOSAnswers() {
  let fields = BugKitUpdates.installOpenFields(build: offer, accepted: true)
  #expect(fields["action"] == .string("install_open"))
  #expect(fields["build"] == .string("grabber-33f057ead"))
  #expect(fields["url"] == .string(offer.install!))
  #expect(fields["accepted"] == .bool(true))
  #expect(fields["outcome"] == nil)
  #expect(fields["builds_page"] == nil)

  let refused = BugKitUpdates.installOpenFields(
    build: offer, accepted: false, buildsPage: URL(string: "https://c.example.ts.net/builds/"),
    openedBuildsPage: false)
  #expect(refused["accepted"] == .bool(false))
  #expect(refused["outcome"] == .string("refused"))
  #expect(refused["builds_page"] == .string("https://c.example.ts.net/builds/"))
  #expect(refused["builds_page_opened"] == .bool(false))
}

@Test func installPromptIsLoggedAfterTheWaitEvenWhenATapSupersedesIt() {
  let fields = BugKitInstallOutcome.noPrompt.promptFields(build: offer, leftApp: false)
  #expect(fields["action"] == .string("install_prompt"))
  #expect(fields["build"] == .string("grabber-33f057ead"))
  #expect(fields["left_app"] == .bool(false))
  #expect(fields["outcome"] == .string("no_prompt"))
  #expect(fields["superseded"] == nil)

  let superseded = BugKitInstallOutcome.prompted.promptFields(build: offer, leftApp: true, superseded: true)
  #expect(superseded["outcome"] == .string("prompted"))
  #expect(superseded["superseded"] == .bool(true))
}

@Test func aRefusedInstallIsACopyableProblemNeverFiled() throws {
  let page = URL(string: "https://c.example.ts.net/builds/")
  let problem = try #require(
    BugKitInstallOutcome.refused.problem(build: offer, running: running, buildsPage: page))
  #expect(problem.message == "iOS wouldn't open the install link")
  #expect(problem.context == "BugKitUpdates.install")
  #expect(problem.autoFile == false)
  #expect(problem.build == "2.0.0 (5349) 54d9d24e")
  #expect(problem.extra["url"] == .string(offer.install!))
  #expect(problem.extra["offer"] == .string("grabber-33f057ead"))
  #expect(problem.extra["outcome"] == .string("refused"))
  #expect(problem.extra["builds_page"] == .string("https://c.example.ts.net/builds/"))
  #expect(problem.copyText.contains("itms-services://"))
}

@Test func noPromptIsACopyableProblemAndAPromptIsNone() throws {
  let problem = try #require(BugKitInstallOutcome.noPrompt.problem(build: offer, running: running, buildsPage: nil))
  #expect(problem.message == "No install prompt appeared")
  #expect(problem.autoFile == false)
  #expect(problem.extra["builds_page"] == nil)
  #expect(BugKitInstallOutcome.prompted.problem(build: offer, running: running, buildsPage: nil) == nil)
}
