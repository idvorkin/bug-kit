import Foundation
import Testing

@testable import BugKit

/// #221: a commit's story found from what the stories record (their Status commits, their beads), whose words show,
/// what stays out, and the check that a change to the app gives a line.
@Suite struct WhatsNewStoryTests {
  private let day = ISO8601DateFormatter().date(from: "2026-10-06T12:00:00Z")!

  private let markdown = """
    ### User Story 012:

    - **Summary:** Find a recipe by its *ingredients*
    - **Status:** implemented in [aaaaaaa1](https://example.com/commit/aaaaaaa1), then [bbbbbbb2](https://example.com/commit/bbbbbbb2)
    - **Issues:** bead my-app-k3f9

    ### User Story 013:

    - **Summary:** A recipe keeps its place
    - **Status:**
      - first in 0c0c0c0 on the host
      - and aaaaaaa1f00d
    - **Issues:** my-app-k3f9.2
    #### Use Case:
    - See ddddddd4, which is not a Status line.
    """

  private func sources(tooling: Set<Int> = []) -> WhatsNew.Sources {
    .init(
      stories: WhatsNew.stories(fromMarkdown: markdown), issueStories: [7: 12],
      evidence: WhatsNew.evidence(fromMarkdown: markdown, beadPrefix: "my-app"), tooling: tooling, beadPrefix: "my-app")
  }

  private func commit(_ sha: String, _ subject: String, body: String = "", minutes: Double = 0) -> WhatsNew.Commit {
    .init(sha: sha, date: day.addingTimeInterval(minutes * 60), subject: subject, body: body)
  }

  private func lines(_ commits: [WhatsNew.Commit], _ from: WhatsNew.Sources? = nil) -> [String] {
    WhatsNew.build(commits: commits, from: from ?? sources(), now: day.addingTimeInterval(86_000))
      .flatMap(\.items).map { "\($0.story) \($0.text)" }
  }

  @Test func aStoryRecordsItsCommitsInOrderAndItsBeads() {
    let evidence = WhatsNew.evidence(fromMarkdown: markdown, beadPrefix: "my-app")
    #expect(evidence[12] == .init(commits: ["aaaaaaa1", "bbbbbbb2"], beads: ["my-app-k3f9"]))
    #expect(evidence[13] == .init(commits: ["0c0c0c0", "aaaaaaa1f00d"], beads: ["my-app-k3f9.2"]))
    #expect(WhatsNew.evidence(fromMarkdown: markdown, beadPrefix: nil)[12]?.beads == [])
  }

  /// Ids such as 8217550 are in BugKit's own history; a date, a run's number or a word looks the same.
  @Test func aNumberOnAStatusLineMustPrefixAFullCommitID() {
    let status = """
      ### User Story 012:

      - **Summary:** Find a recipe
      - **Status:** the defaced list is back (20261006, [run](https://example.com/actions/runs/52997433305)), built in 82175501, then 82175502, then aaaaaaa1
      """
    let fullIDs = ["82175502b785265e72c7d6dde7e205b4a333dccd"]
    let evidence = WhatsNew.evidence(fromMarkdown: status, beadPrefix: nil, fullIDs: fullIDs)
    #expect(evidence[12]?.commits == ["82175502", "aaaaaaa1"])

    let mixed = commit("aaaaaaa1", "Two words match both")
    let from = WhatsNew.Sources(
      stories: WhatsNew.stories(fromMarkdown: status),
      evidence: WhatsNew.evidence(fromMarkdown: status, beadPrefix: nil))
    #expect(from.evidence[12]?.commits == ["aaaaaaa1"])
    #expect(lines([mixed], from) == ["12 Find a recipe"], "a number before it does not make it a later commit")
  }

  @Test func aLinkCountsWhereItAppearsEvenWhenItsNumberAppearsEarlier() {
    let status = """
      ### User Story 012:
      - **Status:** run 20261006, built in aaaaaaa1, then https://example.com/commit/20261006
      """
    let evidence = WhatsNew.evidence(fromMarkdown: status, beadPrefix: nil)
    #expect(evidence[12]?.commits == ["aaaaaaa1", "20261006"])
  }

  @Test func theCommitThatBuiltAStoryShowsItsSummaryInPlainWords() {
    #expect(lines([commit("aaaaaaa1f", "Recipes: an index (my-app-zzzz)")]) == ["12 Find a recipe by its ingredients"])
  }

  @Test func aCommitThatBuildsOneStoryAndNamesAnotherGivesALineForEach() {
    #expect(
      lines([commit("aaaaaaa1", "Recipes: a retry waits its turn", body: "Story 020 too.")])
        == ["12 Find a recipe by its ingredients", "20 Recipes: a retry waits its turn"])
  }

  @Test func theLinesOfOneCommitAreToldApart() throws {
    let days = WhatsNew.build(
      commits: [commit("aaaaaaa1", "Recipes: a retry waits its turn", body: "Story 020 too.")], from: sources(),
      now: day.addingTimeInterval(86_000))
    let feed = try #require(WhatsNewFeed.decode(JSONEncoder().encode(WhatsNewFeed(generated: "", days: days))))
    #expect(feed.days.flatMap(\.items).map(\.sha) == ["aaaaaaa1", "aaaaaaa1"])
    #expect(Set(feed.days.flatMap(\.items).map(\.id)).count == 2)
  }

  @Test func aLaterCommitOfAStoryShowsItsOwnWords() {
    #expect(
      lines([commit("bbbbbbb2c", "fix(find): two words match both (my-app-zzzz)")]) == ["12 Two words match both"])
  }

  @Test func aBeadAloneLeadsToItsStory() {
    #expect(
      lines([commit("eeeeeee5", "Recipes: the list scrolls (my-app-k3f9.2)")]) == ["13 Recipes: the list scrolls"])
    #expect(
      lines([commit("eeeeeee5", "Recipes: the list scrolls", body: "For my-app-k3f9.")]) == [
        "12 Recipes: the list scrolls"
      ])
    #expect(lines([commit("eeeeeee5", "Recipes: the list scrolls (my-app-k3f)")]) == [], "another bead's id, cut short")
  }

  /// A sha from before a rebase or a squash is not in the log: the story's bead still finds the change.
  @Test func aStatusCommitThatIsNotInHistoryFallsBackToTheBead() {
    #expect(lines([commit("f00df00d1", "Recipes: an index (my-app-k3f9)")]) == ["12 Recipes: an index"])
    // The number GitHub adds to a squash merge.
    #expect(lines([commit("f00df00d1", "Recipes: an index (my-app-k3f9) (#40)")]) == ["12 Recipes: an index"])
  }

  @Test func theDayAStoryIsBuiltItsSummaryOutlastsALaterFix() {
    let days = WhatsNew.build(
      commits: [commit("bbbbbbb2", "Two words match both", minutes: 30), commit("aaaaaaa1", "Recipes: an index")],
      from: sources(), now: day.addingTimeInterval(86_000))
    #expect(days.flatMap(\.items).map(\.text) == ["Find a recipe by its ingredients"])
    #expect(days.first?.items.first?.sha == "bbbbbbb2", "the newest commit, so a dismissed row comes back")
  }

  @Test func aStoryTitleKeepsTheSummaryAndItsOwnStory() {
    let fix = commit("eeeeeee5", "Two words match both (story 012)", minutes: 30)
    #expect(lines([fix, commit("aaaaaaa1", "Story 012: an index")]) == ["12 Find a recipe by its ingredients"])
    #expect(
      lines([fix, commit("f00df00d1", "Story 012: an index (my-app-k3f9.2)")])
        == ["12 Find a recipe by its ingredients"])
  }

  @Test func twoChangesWithWordsOfTheirOwnTakeALineEach() {
    let from = WhatsNew.Sources(evidence: [
      1: .init(commits: ["9999999", "ccccccc3", "ddddddd4"]), 2: .init(commits: ["9999999", "ccccccc3", "ddddddd4"]),
    ])
    #expect(
      lines(
        [
          commit("ddddddd4", "A bell", body: "Whats-New: The bell rings once", minutes: 9),
          commit("ccccccc3", "A bell", body: "Whats-New: The bell is louder"),
        ], from) == ["1 The bell rings once", "2 The bell is louder"])
  }

  @Test func aFixWithWordsOfItsOwnLeavesTheSummaryOfTheStoryBuiltThatDay() {
    let fix = commit("e1", "A fix (story 012)", body: "Whats-New: Two words match", minutes: 9)
    let built = commit("aaaaaaa1", "Recipes: an index")
    #expect(lines([fix, built]) == ["12 Find a recipe by its ingredients"])
    #expect(
      lines([commit("bbbbbbb2", "Tweak", minutes: 12), fix, built]) == ["12 Find a recipe by its ingredients"])
  }

  @Test func wordsOfItsOwnGoUnderAFreeStoryBeforeTheyReplaceANewerFix() {
    let from = WhatsNew.Sources(evidence: [
      1: .init(commits: ["9999999", "ccccccc3"]), 2: .init(commits: ["9999999", "ccccccc3"]),
    ])
    let older = commit("ccccccc3", "A bell", body: "Whats-New: The bell is louder")
    let newer = commit("e1", "The bell rings once (story 001)", minutes: 9)
    #expect(lines([newer, older], from) == ["1 The bell rings once", "2 The bell is louder"])
    let both = [commit("e2", "The bell stops (story 002)", minutes: 10), newer, older]
    #expect(lines(both, from) == ["2 The bell stops", "1 The bell is louder"], "with no story free it replaces a fix")
  }

  @Test func outrankedWordsMoveToAnotherStoryTheirCommitReaches() {
    let from = WhatsNew.Sources(
      stories: WhatsNew.stories(fromMarkdown: markdown),
      evidence: [12: .init(commits: ["aaaaaaa1", "e1111111"]), 13: .init(commits: ["9999999", "e1111111"])])
    let words = commit("e1111111", "A fix", body: "Whats-New: Two words match", minutes: 9)
    let built = commit("aaaaaaa1", "Recipes: an index")
    #expect(lines([words, built], from) == ["13 Two words match", "12 Find a recipe by its ingredients"])
    let older = commit("e2222222", "Tweak (story 013)", body: "Whats-New: It stays put", minutes: 5)
    #expect(
      lines([words, older, built], from) == ["13 Two words match", "12 Find a recipe by its ingredients"],
      "of two with words of their own the newer stays")
  }

  @Test func anOutrankedFixMovesToAnotherStoryItsCommitReaches() {
    let from = WhatsNew.Sources(evidence: [
      1: .init(commits: ["9999999", "ddddddd4"]), 2: .init(commits: ["9999999", "ddddddd4"]),
    ])
    let fix = commit("ddddddd4", "The bell rings once", minutes: 9)
    let words = commit("e1", "A bell (story 001)", body: "Whats-New: The bell is louder")
    #expect(lines([fix, words], from) == ["2 The bell rings once", "1 The bell is louder"])
  }

  private struct Seeded: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
      state &+= 0x9E37_79B9_7F4A_7C15
      var z = state
      z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
      z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
      return z ^ (z >> 31)
    }
  }

  @Test func noChangeIsFoldedAwayWhileOneOfItsStoriesHasNoLineInAnyInputOrder() {
    for seed in 0..<50 {
      var random = Seeded(state: UInt64(seed))
      var evidence = Dictionary(uniqueKeysWithValues: (1...5).map { ($0, WhatsNew.Evidence(commits: ["9999999"])) })
      var commits: [WhatsNew.Commit] = []
      var reach: [String: [Int]] = [:]
      for n in 0..<5 {
        let sha = "c000000\(n)"
        let stories = Array((1...5).shuffled(using: &random).prefix(Int.random(in: 1...3, using: &random)))
        let said = Bool.random(using: &random)
        for story in stories { evidence[story]?.commits.append(sha) }
        reach["Words \(n)"] = stories
        commits.append(
          commit(
            sha, said ? "A title" : "Words \(n)", body: said ? "Whats-New: Words \(n)" : "", minutes: Double(n * 2)))
      }
      let builtStory = Int.random(in: 1...5, using: &random)
      evidence[builtStory]?.commits[0] = "b0000000"
      commits.append(commit("b0000000", "An index", minutes: Double(Int.random(in: 0...5, using: &random) * 2 - 1)))
      let from = WhatsNew.Sources(
        stories: [builtStory: .init(summary: "Built")], evidence: evidence)

      let shown = lines(commits, from)
      let taken = Set(shown.compactMap { $0.split(separator: " ").first.flatMap { Int($0) } })
      #expect(shown.contains("\(builtStory) Built"), "seed \(seed)")
      for (words, stories) in reach where !shown.contains(where: { $0.hasSuffix(words) }) {
        #expect(taken.isSuperset(of: stories), "seed \(seed): \(words) is lost: \(shown)")
      }
      for _ in 0..<3 { #expect(lines(commits.shuffled(using: &random), from) == shown, "seed \(seed)") }
    }
  }

  @Test func aRepositoryNameInALinkIsNotABead() {
    let linked = """
      ### User Story 014:
      - **Summary:** Recipes on the phone
      - **Issues:** [#3](https://example.com/me/my-app-ios/issues/3), me/my-app-ios#4, my-app-p7q2
      """
    let evidence = WhatsNew.evidence(fromMarkdown: linked, beadPrefix: "my-app")
    #expect(evidence[14]?.beads == ["my-app-p7q2"])
    let from = WhatsNew.Sources(evidence: [14: .init(beads: ["my-app-ios"])], beadPrefix: "my-app")
    #expect(lines([commit("e1", "A fix", body: "Fixes https://example.com/me/my-app-ios/issues/9")], from) == [])
  }

  @Test func twoFixesInADayTakeALineEachWhenAnotherStoryNamesTheOlder() {
    let from = WhatsNew.Sources(evidence: [
      1: .init(commits: ["9999999", "ccccccc3"]), 2: .init(commits: ["9999999", "ccccccc3", "ddddddd4"]),
    ])
    #expect(
      lines([commit("ddddddd4", "The bell rings once", minutes: 9), commit("ccccccc3", "The bell is louder")], from)
        == ["2 The bell rings once", "1 The bell is louder"])
  }

  @Test(arguments: [
    "test(find): the index (story 12)", "docs: the index (story 012)", "refactor(find): the index (my-app-k3f9)",
    "chore: the index (story 012)", "revert(find): the index (story 012)", "Revert \"the index\" (my-app-k3f9)",
    "Find tests start from a clean index (my-app-k3f9)", "Merge branch 'find' (story 012)",
    "Stories 012 and 013: status for aaaaaaa1 (my-app-k3f9)",
  ]) func testsDocsAndToolingAreLeftOut(subject: String) {
    #expect(lines([commit("eeeeeee5", subject)]) == [])
  }

  @Test func aTestNeverTakesTheFeaturesLine() {
    #expect(
      lines([commit("b", "test(find): the index (story 012)", minutes: 9), commit("a", "feat: an index (story 012)")])
        == ["12 An index"])
  }

  @Test func aToolingStoryIsNeverNews() {
    #expect(lines([commit("eeeeeee5", "Story 012: the index")], sources(tooling: [12])) == [])
    #expect(lines([commit("aaaaaaa1", "The index (story 012)")], sources(tooling: [12])) == ["13 The index"])
  }

  @Test func aCommitCanSayItsOwnWordsOrThatThereIsNothingToSee() {
    let words = "Why and how.\n\nWhats-New: Recipes open twice as fast.\nCo-Authored-By: A <a@example.com>"
    #expect(
      lines([commit("eeeeeee5", "refactor: a cache (story 012)", body: words)]) == ["12 Recipes open twice as fast"])
    #expect(lines([commit("aaaaaaa1", "An index (story 012)", body: "Whats-New: none")]) == [])
    #expect(
      lines([commit("eeeeeee5", "A cache (story 012)", body: "Squashed.\nWhats-New: none\nWhats-New: Faster")]) == [
        "12 Faster"
      ])
  }

  @Test(arguments: ["none", "None.", "none (internal)", "none, only a cache", "none - internal", "`none`"])
  func noneCanCarryAReason(said: String) {
    let quiet = commit("aaaaaaa1", "A cache (story 012)", body: "Whats-New: \(said)")
    #expect(lines([quiet]) == [])
    #expect(verdict([quiet]) == .saysNone(sha: "aaaaaaa1"))
  }

  @Test func wordsCanStartWithNone() {
    #expect(
      lines([commit("e1", "A fix (story 012)", body: "Whats-New: None of the recipes are lost")])
        == ["12 None of the recipes are lost"])
  }

  @Test func severalBeadsInABracketAreLeftOutOfTheWords() {
    #expect(lines([commit("eeeeeee5", "The list scrolls (my-app-k3f9.2, k3f9.4, k3f9.5)")]) == ["13 The list scrolls"])
  }

  // MARK: The check

  private func verdict(
    _ commits: [WhatsNew.Commit], all: [WhatsNew.Commit]? = nil, tooling: Set<Int> = []
  )
    -> WhatsNew.Verdict
  {
    WhatsNew.verdict(touching: commits, all: all ?? commits, from: sources(tooling: tooling))
  }

  @Test func aChangeThatReachesNoStoryIsMissing() {
    let lost = commit("eeeeeee5", "Recipes: a bigger picture (my-app-zzzz)")
    #expect(verdict([lost]) == .missing([lost]))
    #expect(verdict([commit("e1", "no-mistakes(review): fix the picture"), lost]) == .missing([lost]))
    let revert = commit("eeeeeee5", "Revert \"an index\"")
    #expect(verdict([revert]) == .missing([revert]), "taking something away can be seen too")
  }

  @Test(arguments: [
    "Merge duplicate recipes into one", "Stories 160-165: status bar shows the ring", "Status bar shows the timer",
  ]) func aTitleThatOnlyLooksLikeBookkeepingIsMissing(subject: String) {
    let lost = commit("eeeeeee5", subject)
    #expect(verdict([lost]) == .missing([lost]))
  }

  @Test func aTitleThatOnlyLooksLikeBookkeepingIsListed() {
    #expect(
      lines([commit("e1", "Merge duplicate recipes into one (my-app-k3f9)")]) == ["12 Merge duplicate recipes into one"]
    )
    #expect(
      lines([commit("e1", "Story 012: Status bar shows the timer")]) == ["12 Find a recipe by its ingredients"])
  }

  @Test func aMergeIsKnownByItsParentsWhateverItsTitleSays() {
    let log = { (parents: String) in
      "eeeeeee5\u{1f}2026-10-06T12:00:00Z\u{1f}Merge the find work (story 012)\u{1f}Why.\n\u{1f}\(parents)\u{1e}\n"
    }
    let merge = WhatsNew.commits(fromLog: log("aaaaaaa1 bbbbbbb2"))
    #expect(merge.map(\.body) == ["Why."])
    #expect(lines(merge) == [])
    #expect(verdict(merge) == .nothingToShow)
    #expect(lines(WhatsNew.commits(fromLog: log("aaaaaaa1"))) == ["12 Merge the find work"])
  }

  @Test func oneLineSpeaksForTheWholeChange() {
    let commits = [commit("e1", "The picture keeps its shape"), commit("aaaaaaa1", "Recipes: an index")]
    #expect(verdict(commits) == .shows(["Find a recipe by its ingredients"]))
  }

  @Test func testsDocsToolingAndFollowUpsAskForNothing() {
    #expect(verdict([]) == .nothingToShow)
    #expect(
      verdict([
        commit("e1", "test: the index"), commit("e2", "docs(find): how"), commit("e3", "no-mistakes(review): tidy"),
        commit("e4", "Story 012 Status names aaaaaaa1"),
      ]) == .nothingToShow)
    #expect(verdict([commit("aaaaaaa1", "Build cache")], tooling: [12, 13]) == .nothingToShow)
  }

  @Test(arguments: ["refactor: a cache", "A cache (story 012)", "Merge pull request #9 from me/cache"])
  func wordsThatWouldNeverBeShownAreMissing(subject: String) {
    let lost = commit("eeeeeee5", subject, body: "Whats-New: Recipes open faster")
    #expect(verdict([lost], tooling: [12]) == .missing([lost]))
    let quiet = commit("e1", "test: the cache")
    #expect(verdict([quiet], all: [lost, quiet], tooling: [12]) == .missing([lost]), "on a commit beside the app's")
    #expect(verdict([], all: [lost]) == .nothingToShow, "a change that leaves the app alone")
  }

  @Test func theGatesFixesNeedNoLineEvenWithWords() {
    let fix = commit("e1", "no-mistakes(review): a cache", body: "Whats-New: Recipes open faster")
    #expect(verdict([fix]) == .nothingToShow)
  }

  @Test func aMergeThatNamesNoStoryLeavesTheAnswerToItsCommits() {
    var merge = commit("eeeeeee5", "Quieter checks (#9)")
    merge.isMerge = true
    let quiet = commit("e1", "test: the index"), lost = commit("e2", "Recipes: a bigger picture")
    #expect(verdict([merge, quiet]) == .nothingToShow)
    #expect(verdict([merge, lost]) == .missing([lost]))
  }

  @Test(arguments: ["Steadier tests for story 012", "Part of my-app-k3f9"])
  func aMergeIsNotAskedForAStoryOnlyItsMessageReaches(body: String) {
    var merge = commit("eeeeeee5", "Quieter checks (#9)", body: body)
    merge.isMerge = true
    #expect(verdict([merge, commit("e1", "test: the index")]) == .nothingToShow)
  }

  @Test func whatsNewNoneAnswersForTheChangeEvenOnAnEmptyCommit() {
    let lost = commit("eeeeeee5", "Recipes: the store on its own thread")
    let says = commit("e2", "Nothing to see", body: "Whats-New: none")
    #expect(verdict([lost], all: [says, lost]) == .saysNone(sha: "e2"))
  }
}
