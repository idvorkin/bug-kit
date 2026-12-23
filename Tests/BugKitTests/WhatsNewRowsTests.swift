import Foundation
import Testing

@testable import BugKit

/// Stories 100–102: the lines written for the reader, then one row per change (a merged pull request, or a commit made without one), opening to its parts.
@Suite struct WhatsNewRowsTests {
  private let monday = ISO8601DateFormatter().date(from: "2026-10-05T12:00:00Z")!
  private let markdown = """
    ### User Story 012:

    - **Summary:** Find a recipe by its ingredients
    - **Status:** aaaaaaa1

    ### User Story 013:

    - **Summary:** A recipe keeps its place
    - **Status:** aaaaaaa1

    ### User Story 014:

    - **Summary:** Share several photos at once
    - **Status:** ccccccc3
    """

  private func commit(
    _ sha: String, _ subject: String, body: String = "", parents: [String] = [], hours: Double = 0
  ) -> WhatsNew.Commit {
    .init(
      sha: sha, date: monday.addingTimeInterval(hours * 3600), subject: subject, body: body,
      isMerge: parents.count > 1, parents: parents)
  }

  private func days(_ history: [WhatsNew.Commit], touching: Set<String>? = nil) -> [WhatsNewDay] {
    WhatsNew.build(
      commits: history.filter { touching?.contains($0.sha) ?? true },
      from: .init(
        stories: WhatsNew.stories(fromMarkdown: markdown),
        evidence: WhatsNew.evidence(fromMarkdown: markdown, beadPrefix: "my-app"), beadPrefix: "my-app"),
      history: history, now: monday.addingTimeInterval(72 * 3600), timeZone: .gmt)
  }

  private func say(_ days: [WhatsNewDay]) -> [String] {
    days.flatMap { day in day.rows.map { "\(day.day) \($0.text) [\($0.parts.map(\.text).joined(separator: " | "))]" } }
  }

  /// Two branches merged on Tuesday, with a commit made straight on main between them.
  private var twoMerges: [WhatsNew.Commit] {
    [
      commit("eeeeeee5", "Merge pull request #41 from me/photos", parents: ["ddddddd4", "ccccccc3"], hours: 30),
      commit("ddddddd4", "Faster search (story 012)", parents: ["bbbbbbb2"], hours: 26),
      commit("bbbbbbb2", "Merge pull request #40 from me/index", parents: ["0000000", "abababa2"], hours: 25),
      commit("ccccccc3", "Photos", parents: ["0000000"], hours: 3),
      commit("abababa2", "The list keeps up (story 014)", parents: ["aaaaaaa1"], hours: 2),
      commit("aaaaaaa1", "An index", parents: ["0000000"], hours: 1),
      commit("0000000", "Start", hours: -900),
    ]
  }

  @Test func eachMergeIsOneRowOnTheDayItArrivedWithItsPartsInTheOrderTheyWereMade() {
    #expect(
      say(days(twoMerges)) == [
        "2026-10-06 Share several photos at once [Share several photos at once]",
        "2026-10-06 Find a recipe by its ingredients "
          + "[Find a recipe by its ingredients | A recipe keeps its place | The list keeps up]",
        "2026-10-06 Fixes [Faster search]",
      ])
  }

  @Test func theMergeItselfNeedNotTouchTheApp() {
    let touching: Set = ["ccccccc3", "ddddddd4", "abababa2", "aaaaaaa1"]
    #expect(say(days(twoMerges, touching: touching)) == say(days(twoMerges)))
  }

  private func row(merge body: String = "", second: String = "") -> String? {
    days([
      commit(
        "bbbbbbb2", "Merge pull request #40 from me/story-013-index", body: body, parents: ["0000000", "abababa2"],
        hours: 3),
      commit("abababa2", "The list keeps up (story 014)", body: second, parents: ["aaaaaaa1"], hours: 2),
      commit("aaaaaaa1", "An index", parents: ["0000000"], hours: 1),
      commit("0000000", "Start", hours: -900),
    ]).first?.rows.first?.text
  }

  @Test func theRowsWordsComeFromTheFirstPlaceThatHasThem() {
    #expect(row() == "Find a recipe by its ingredients", "the first part; never the branch's name")
    #expect(row(merge: "Index: rework the store") == "Find a recipe by its ingredients", "never the title")
    #expect(row(merge: "Index work (story 013)") == "A recipe keeps its place", "the story the title names")
    #expect(row(merge: "Index work\n\nStory 013.") == "A recipe keeps its place", "or the message")
    #expect(row(merge: "Index work (story 099)") == "Find a recipe by its ingredients", "a story with no part here")
    #expect(row(merge: "Story 013", second: "Whats-New: Search as you type") == "Search as you type")
    #expect(
      row(merge: "Whats-New: Cook from what you have", second: "Whats-New: Search as you type")
        == "Cook from what you have")
  }

  @Test func aStoryBuiltAndFixedInOneChangeIsOnePartWhereItWasBuilt() {
    let history = [
      commit("bbbbbbb2", "Merge pull request #40 from me/index", parents: ["0000000", "7777777"], hours: 4),
      commit("7777777", "Quicker (story 012)", parents: ["abababa2"], hours: 3),
      commit("abababa2", "The list keeps up (story 014)", parents: ["aaaaaaa1"], hours: 2),
      commit("aaaaaaa1", "An index", parents: ["0000000"], hours: 1),
      commit("0000000", "Start", hours: -900),
    ]
    #expect(
      days(history).first?.rows.first?.parts.map(\.text)
        == ["Find a recipe by its ingredients", "A recipe keeps its place", "The list keeps up"])
  }

  @Test func twoChangesToOneStoryOnADayAreTwoRowsUnlessTheySayTheSame() {
    let history = [
      commit("ccccccc4", "Bigger type (story 012)", parents: ["ccccccc5"], hours: 3),
      commit("ccccccc5", "Story 012: again", parents: ["ccccccc6"], hours: 2),
      commit("ccccccc6", "Story 012: first", parents: [], hours: 1),
    ]
    #expect(
      say(days(history)) == [
        "2026-10-05 Find a recipe by its ingredients [Find a recipe by its ingredients]",
        "2026-10-05 Fixes [Bigger type]",
      ])
  }

  @Test func mainMergedIntoABranchDoesNotBringMainsChangesAlong() {
    let history = [
      commit("eeeeeee5", "Merge pull request #41 from me/photos", parents: ["ddddddd4", "f0f0f0f"], hours: 5),
      commit("f0f0f0f", "Merge branch 'main' into photos", parents: ["ccccccc3", "ddddddd4"], hours: 4),
      commit("ddddddd4", "Faster search (story 012)", parents: ["0000000"], hours: 3),
      commit("ccccccc3", "Photos", parents: ["0000000"], hours: 2),
      commit("0000000", "Start", hours: -900),
    ]
    #expect(
      say(days(history)) == [
        "2026-10-05 Share several photos at once [Share several photos at once]",
        "2026-10-05 Fixes [Faster search]",
      ])
  }

  @Test func aFixedReportStaysWithTheRowThatSaysTheSame() {
    let history = [
      commit("ccccccc5", "Story 012: again", parents: ["ccccccc6"], hours: 2),
      commit("ccccccc6", "Story 012: first", body: "Fixes #7", hours: 1),
    ]
    let days = WhatsNew.build(
      commits: history, from: .init(stories: WhatsNew.stories(fromMarkdown: markdown)), history: history,
      reportsByIssue: [7: ["A"]], now: monday.addingTimeInterval(86_400), timeZone: .gmt)
    #expect(days.flatMap(\.items).map(\.fixedReports) == [["A"]])
  }

  @Test func aFeedFromAnOlderBuildHasARowForEachLine() throws {
    let json = """
      {"generated":"","days":[{"day":"2026-10-06","items":[
        {"story":12,"text":"One","sha":"aaaaaaa1"},{"story":13,"text":"Two","sha":"aaaaaaa1"}]}]}
      """
    let feed = try #require(WhatsNewFeed.decode(Data(json.utf8)))
    #expect(feed.days[0].rows.map(\.text) == ["One", "Two"])
    #expect(Set(feed.days[0].rows.map(\.id)).count == 2)
    #expect(feed.newest == "aaaaaaa1")
    #expect(WhatsNew.homeLine(feed) == "Oct 6 — One")
  }

  @Test func theHomeLineSaysTheRowsWordsAndANewChangeBringsItBack() {
    let feed = WhatsNewFeed(generated: "", days: days(twoMerges))
    #expect(WhatsNew.homeLine(feed) == "Oct 6 — Share several photos at once")
    #expect(feed.newest == "eeeeeee5")
  }

  @Test func theLogGivesParents() {
    let log = "aaaaaaa1\u{1f}2026-10-05T12:00:00Z\u{1f}Merge x\u{1f}\u{1f}bbbbbbb2 ccccccc3\u{1e}"
    #expect(WhatsNew.commits(fromLog: log).first?.parents == ["bbbbbbb2", "ccccccc3"])
  }

  // MARK: Small fixes (story 102)

  private func fixes(_ body: String = "") -> [WhatsNewDay] {
    days([
      commit("ccccccc4", "Bigger type (story 012)", body: body, parents: ["ccccccc5"], hours: 4),
      commit("ccccccc5", "Merge pull request #40 from me/stars", parents: ["ccccccc6", "ddddddd5"], hours: 3),
      commit("ddddddd5", "Stars line up (story 013)", parents: ["ddddddd6"], hours: 2),
      commit("ddddddd6", "Photos turn the right way (story 014)", parents: ["ccccccc6"], hours: 1),
      commit("ccccccc6", "Start", hours: -900),
    ])
  }

  @Test func aDaysSmallFixesShareOneRowWithTheirNumber() {
    let row = fixes()[0].rows
    #expect(row.map(\.text) == ["Fixes"])
    #expect(row[0].count == "3 fixes")
    #expect(row[0].parts.map(\.text) == ["Bigger type", "Photos turn the right way", "Stars line up"])
    #expect(WhatsNew.homeLine(.init(generated: "", days: fixes())) == "Oct 5 — 3 fixes")
  }

  @Test func aFixWithItsOwnWordsHasItsOwnRow() {
    #expect(
      fixes("Whats-New: Read recipes from across the kitchen")[0].rows.map(\.text)
        == ["Read recipes from across the kitchen", "Fixes"])
  }

  @Test func theCheckSaysHowAChangeWithoutItsOwnWordsWillStand() {
    let from = WhatsNew.Sources(
      stories: WhatsNew.stories(fromMarkdown: markdown),
      evidence: WhatsNew.evidence(fromMarkdown: markdown, beadPrefix: nil))
    let built = commit("aaaaaaa1", "An index")
    let fix = commit("ddddddd4", "Faster search (story 012)")
    let said = commit("ddddddd4", "Merge x", body: "Whats-New: Search", parents: ["1111111", "2222222"])
    #expect(
      WhatsNew.unsaid(touching: [built], all: [built], from: from)
        == .firstOf(parts: 2, words: "Find a recipe by its ingredients"))
    #expect(WhatsNew.unsaid(touching: [built], all: [said, built], from: from) == nil)
    #expect(WhatsNew.unsaid(touching: [fix], all: [fix], from: from) == .smallFix)
    let photos = commit("ccccccc3", "Photos")
    #expect(WhatsNew.unsaid(touching: [photos], all: [photos], from: from) == nil)
  }

  // MARK: The lines at the top (story 101)

  @Test func aNoteIsItsLinesWithoutBulletsHeadingsOrMarks() {
    let text = "# Oct 6\n\n- Share *several* photos at once.\n* Search by ingredient\n\nThe timer rings\n"
    #expect(
      WhatsNewNote(name: "2026-10-06-2", text: text)
        == .init(
          id: "2026-10-06-2", lines: ["Share several photos at once", "Search by ingredient", "The timer rings"]))
    #expect(WhatsNewNote(name: "2026-10-06", text: "# Oct 6\n") == nil)
    #expect(WhatsNewNote(name: "October", text: "- A line") == nil)
    #expect(WhatsNewNote(name: "2026-10-061", text: "- A line") == nil)
  }

  private func written(_ names: [String]) -> [WhatsNewDay] {
    WhatsNew.build(
      commits: twoMerges, from: .init(stories: WhatsNew.stories(fromMarkdown: markdown)), history: twoMerges,
      notes: names.map { .init(id: $0, lines: ["Lines of \($0)", "More"]) },
      now: monday.addingTimeInterval(72 * 3600), timeZone: .gmt)
  }

  @Test func aDaysNotesAreItsOwnTheLatestFirst() {
    let days = written(["2026-10-06", "2026-10-06-10", "2026-10-06-2", "2026-10-07", "2026-08-01", "2026-12-01"])
    #expect(days.map(\.day) == ["2026-10-07", "2026-10-06"], "a day with lines and no change is there; others are not")
    #expect(days[1].notes?.map(\.id) == ["2026-10-06-10", "2026-10-06-2", "2026-10-06"])
    #expect(written([])[0].notes == nil)
  }

  @Test func theHomeLineSaysTheNewestNoteAndANewOneBringsTheRowBack() {
    let before = WhatsNewFeed(generated: "", days: written([]))
    let feed = WhatsNewFeed(generated: "", days: written(["2026-10-06"]))
    #expect(WhatsNew.homeLine(feed) == "Oct 6 — Lines of 2026-10-06")
    #expect(WhatsNewFeed.showsOnHome(feed, seen: before.newest))
    #expect(!WhatsNewFeed.showsOnHome(feed, seen: feed.newest))
  }

  @Test func updatesShowsOnlyTheLinesThisBuildDoesNotHave() {
    func build(_ sha: String, _ notes: [String]) -> CockpitBuild {
      .init(name: sha, title: "App", sha: sha, changes: .init(generated: "", days: written(notes)))
    }
    let mine = build("aaaa111", ["2026-10-05"]), older = build("bbbb222", ["2026-10-05", "2026-10-06"])
    let newest = build("cccc333", ["2026-10-05", "2026-10-06", "2026-10-06-2"])
    let running = BugKitRunningBuild(
      infoDictionary: ["CFBundleIdentifier": "app", "BugKitCommit": "aaaa111"], feed: mine.changes)
    let added = BugKitUpdates.annotate([newest, older], running: running)
    #expect(added.map { $0.notes.map(\.id) } == [["2026-10-06-2"], ["2026-10-06"]])
  }
}
