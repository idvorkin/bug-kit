//  What's new, by day (CG story 148, #165, #232, #246, #221): an app's story commits over the last month, made at build
//  time from `git log` and the stories' own summaries, each change linking to its story. Foundation only and
//  self-contained: scripts/whats-new.sh compiles this file with plain swiftc for the app's build phase, and the app
//  decodes what it wrote (`WhatsNewFeed.decode`). WhatsNewView (iOS) shows it.

import Foundation

public struct WhatsNewItem: Codable, Equatable, Sendable {
  public var story: Int
  public var text: String
  public var issue: Int?
  public var sha: String
  /// The story on GitHub, at its own heading (#232). Nil when the build found no such story, or in a feed from an
  /// older build.
  public var link: String?
  /// The bug reports this change fixed: the `<!-- bug-id:… -->` markers of the issues its commits close
  /// ("Fixes #N"), uppercase UUIDs. The device shows its own reports among them as "Fixed in this build". Nil when
  /// it fixed none, or the build did not look (`whats-new.sh` without `--fixed-reports`, or no `gh`).
  public var fixedReports: [String]?
  /// The change this is a part of (story 100): the sha of the merge that brought its commit, or of the commit itself.
  /// Nil in a feed from an older build, or when the history could not be read.
  public var change: String?
  /// That change's own words, for its row.
  public var changeText: String?
  /// True when that change is a small fix (story 102): it built no story and has no "Whats-New:" words. A day's small
  /// fixes share one row.
  public var fix: Bool?

  public init(
    story: Int, text: String, issue: Int? = nil, sha: String, link: String? = nil, fixedReports: [String]? = nil,
    change: String? = nil, changeText: String? = nil, fix: Bool? = nil
  ) {
    self.story = story
    self.text = text
    self.issue = issue
    self.sha = sha
    self.link = link
    self.fixedReports = fixedReports
    self.change = change
    self.changeText = changeText
    self.fix = fix
  }

  /// One commit can give a line to several stories, so its sha alone does not name a line.
  public var id: String { "\(sha.lowercased())/\(story)" }

  /// "Story 133 · #142", the small line under a change.
  public var caption: String {
    let story = String(format: "Story %03d", self.story)
    return issue.map { "\(story) · #\($0)" } ?? story
  }
}

/// The lines whoever rolled out a build wrote for its readers (story 101), from one file in the app's repo.
public struct WhatsNewNote: Codable, Equatable, Sendable, Identifiable {
  /// The file's name without its extension: "2026-10-06", or "2026-10-06-2" for that day's second.
  public var id: String
  public var lines: [String]

  public init(id: String, lines: [String]) { self.id = id; self.lines = lines }

  /// Nil when the name starts with no date, or the file has no line to show. Headings and empty lines are left out,
  /// and the "- " in front of a line.
  public init?(name: String, text: String) {
    let digits = name.prefix(10).split(separator: "-", omittingEmptySubsequences: false)
    guard digits.map(\.count) == [4, 2, 2], digits.allSatisfy({ $0.allSatisfy(\.isNumber) }),
      name.count == 10 || name.dropFirst(10).hasPrefix("-")
    else { return nil }
    let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty && !$0.hasPrefix("#") }
      .map { WhatsNew.sentence(["- ", "* ", "• "].contains(String($0.prefix(2))) ? String($0.dropFirst(2)) : $0) }
    if lines.isEmpty { return nil }
    self.init(id: name, lines: lines)
  }

  public var day: String { String(id.prefix(10)) }

  /// The latest first: a day's second note ("…-2", "…-10") after its first.
  static func latest(_ a: WhatsNewNote, _ b: WhatsNewNote) -> Bool {
    a.id.compare(b.id, options: .numeric) == .orderedDescending
  }
}

/// One row of What's new (story 100): a change and its parts, one per story, or the day's small fixes (story 102).
public struct WhatsNewChange: Equatable, Sendable, Identifiable {
  public var id: String
  /// What the reader can now do.
  public var text: String
  public var parts: [WhatsNewItem]
  public var isFixes = false

  /// "8 parts", "3 fixes"; nil for a change with one part, whose row is that part and does not open.
  public var count: String? {
    if isFixes { return parts.count == 1 ? "1 fix" : "\(parts.count) fixes" }
    return parts.count > 1 ? "\(parts.count) parts" : nil
  }

  /// Lines in their order → rows, the lines of one change together and the small fixes in one row at the end. A line
  /// that names no change is its own row.
  public static func rows(_ items: [WhatsNewItem]) -> [WhatsNewChange] {
    var rows: [WhatsNewChange] = []
    for item in items where item.fix != true {
      if let change = item.change, let i = rows.firstIndex(where: { $0.id == change }) {
        rows[i].parts.append(item)
      } else {
        rows.append(.init(id: item.change ?? item.id, text: item.changeText ?? item.text, parts: [item]))
      }
    }
    let fixes = items.filter { $0.fix == true }
    if !fixes.isEmpty { rows.append(.init(id: "fixes", text: "Fixes", parts: fixes, isFixes: true)) }
    return rows
  }
}

public struct WhatsNewDay: Codable, Equatable, Sendable {
  /// The local day, yyyy-MM-dd.
  public var day: String
  public var items: [WhatsNewItem]
  /// What the reader can now do, the latest roll-out's first. Nil when nobody wrote any.
  public var notes: [WhatsNewNote]?

  public init(day: String, items: [WhatsNewItem], notes: [WhatsNewNote]? = nil) {
    self.day = day
    self.items = items
    self.notes = notes
  }

  public var rows: [WhatsNewChange] { WhatsNewChange.rows(items) }
}

public struct WhatsNewFeed: Codable, Equatable, Sendable {
  public var generated: String
  public var days: [WhatsNewDay]

  public init(generated: String, days: [WhatsNewDay]) {
    self.generated = generated
    self.days = days
  }

  /// The newest change, with the newest lines written for it: what dismissing the home row marks as seen.
  public var newest: String? {
    let all = [days.first?.notes?.first?.id, days.first?.items.first.map { $0.change ?? $0.sha }].compactMap { $0 }
    return all.isEmpty ? nil : all.joined(separator: "/")
  }

  /// The home screen's row shows until its newest change has been seen; with nothing to show there is no row.
  public static func showsOnHome(_ feed: WhatsNewFeed?, seen: String?) -> Bool {
    guard let newest = feed?.newest else { return false }
    return newest != seen
  }

  /// Nil for a missing or unreadable resource: the row then says nothing new.
  public static func decode(_ data: Data?) -> WhatsNewFeed? {
    data.flatMap { try? JSONDecoder().decode(WhatsNewFeed.self, from: $0) }
  }
}

public enum WhatsNew {
  public struct Commit: Equatable, Sendable {
    public var sha: String
    public var date: Date
    public var subject: String
    /// The message under the subject, where a commit may name its story instead (#246).
    public var body: String
    /// It has more than one parent.
    public var isMerge: Bool
    public var parents: [String]

    public init(
      sha: String, date: Date, subject: String, body: String = "", isMerge: Bool = false, parents: [String] = []
    ) {
      self.sha = sha
      self.date = date
      self.subject = subject
      self.body = body
      self.isMerge = isMerge
      self.parents = parents
    }
  }

  /// A story's own words, from its markdown.
  public struct Story: Equatable, Sendable {
    public var summary: String
    public var issue: Int?
    /// Where the story lives on GitHub, when the markdown was read with its file name.
    public var link: String?

    public init(summary: String, issue: Int? = nil, link: String? = nil) {
      self.summary = summary
      self.issue = issue
      self.link = link
    }
  }

  /// A heading "### User Story 096:" is the anchor `user-story-096` on GitHub; links are `<baseURL><file>#user-story-NNN`,
  /// with `baseURL` such as `https://github.com/<owner>/<repo>/blob/main/docs/stories/`.

  /// The `git log --format='%h%x1f%cI%x1f%s%x1f%b%x1f%p%x1e'` text → commits. Unit separators between the fields and a
  /// record separator after each commit, since a subject or a message can hold any other character (#246). The parents
  /// (%p) can be left out: a merge is then known only by git's own title for it.
  public static func commits(fromLog log: String) -> [Commit] {
    let iso = ISO8601DateFormatter()
    return log.split(separator: "\u{1e}").compactMap { record -> Commit? in
      let f = record.trimmingCharacters(in: .whitespacesAndNewlines)
        .split(separator: "\u{1f}", maxSplits: 4, omittingEmptySubsequences: false).map(String.init)
      guard f.count >= 3, let date = iso.date(from: f[1]) else { return nil }
      let parents = f.count > 4 ? f[4].split(separator: " ").map(String.init) : []
      return Commit(
        sha: f[0], date: date, subject: f[2],
        body: f.count > 3 ? f[3].trimmingCharacters(in: .whitespacesAndNewlines) : "",
        isMerge: parents.count > 1, parents: parents)
    }
  }

  /// What a subject says: which story, the words to show unless the story has its own, the issue it names.
  public struct Parsed: Equatable, Sendable {
    public var story: Int
    public var text: String
    public var issue: Int?
    /// True for "Story NNN…" subjects, whose story summary is preferred over `text`.
    public var leading: Bool
  }

  /// What a story records about its own work (#221): the commits its Status line names, in the order it names them,
  /// and the beads its Issues and Status lines name.
  public struct Evidence: Equatable, Sendable {
    public var commits: [String]
    public var beads: Set<String>

    public init(commits: [String] = [], beads: Set<String> = []) {
      self.commits = commits
      self.beads = beads
    }
  }

  /// Everything the stories say, read once and used for every commit.
  public struct Sources: Sendable {
    public var stories: [Int: Story]
    public var issueStories: [Int: Int]
    public var evidence: [Int: Evidence]
    /// Stories about building and testing the app, never news.
    public var tooling: Set<Int>
    /// The repo's own bead prefix ("my-app"), so an id that ends a subject without the word "bead" is known as one.
    public var beadPrefix: String?

    public init(
      stories: [Int: Story] = [:], issueStories: [Int: Int] = [:], evidence: [Int: Evidence] = [:],
      tooling: Set<Int> = [], beadPrefix: String? = nil
    ) {
      self.stories = stories
      self.issueStories = issueStories
      self.evidence = evidence
      self.tooling = tooling
      self.beadPrefix = beadPrefix
    }
  }

  // MARK: Subjects

  /// The titles git and GitHub give a merge: "Merge branch 'find'", "Merge pull request #9 from …".
  private static let mergeTitle = #"Merge (?:(?:(?:remote-tracking )?branch(?:es)?|tags?|commits?) '|pull request #)"#
  /// "Story 012 Status names aaaaaaa1", "Stories 012 and 013: status for aaaaaaa1"; not "Story 012: Status bar …".
  private static let statusNote =
    #"(?:Story\s+\d+\s*:?|Stories\s+\d[^:]*:)\s*[Ss]tatus(?:\s+names\b|:?\s+(?:for\s+)?(?=[a-f]*[0-9])[0-9a-f]{7,40}\b)"#
  /// Merges carry other commits' work; a no-mistakes fix or a Status note belongs to the change it follows.
  private static let followUpTitle = #"\#(mergeTitle)|no-mistakes\(|\#(statusNote)"#
  private static let followUp = try! NSRegularExpression(pattern: "^(?:\(followUpTitle))")
  private static let bookkeeping = try! NSRegularExpression(
    pattern: #"^(?:\#(followUpTitle)|WIP\b|wip\b|fixup!|squash!|amend!|Revert\b)"#)
  private static let gitMerge = try! NSRegularExpression(pattern: "^\(mergeTitle)")
  /// Git's own titles for bringing main into a branch, or into itself with a pull.
  private static let syncTitle = try! NSRegularExpression(
    pattern: #"^Merge (?:branch '(?:main|master)'|remote-tracking branch '[^'/]+/(?:main|master)')"#
      + #"(?: of .+| into \S+)?$"#)
  private static let leadingStory = try! NSRegularExpression(
    pattern: #"^Story\s+(\d+)\s*(?:\(#(\d+)\))?\s*[:—–-]?\s*(.*)$"#, options: [.caseInsensitive])
  private static let bracketStories = try! NSRegularExpression(
    pattern: #"\s*\((?:#\d+\s*[,;]\s*)*(?:story|stories)\s+(\d+)([^)]*)\)"#, options: [.caseInsensitive])
  private static let bracketIssue = try! NSRegularExpression(pattern: #"\s*\(#(\d+)\)"#)
  private static let hashNumber = try! NSRegularExpression(pattern: #"#(\d+)"#)
  private static let storyInBody = try! NSRegularExpression(
    pattern: #"\bstor(?:y|ies)\s+(\d{3})\b"#, options: [.caseInsensitive])

  /// "feat(widgets): ", "fix!: ": a conventional commit's type, lowercase as it is typed, so an area label ("Chat: ")
  /// stays. Any word with a scope counts ("native(chat): "), except a revert, which would then claim its opposite.
  private static let commitPrefix = try! NSRegularExpression(
    pattern: #"^(?:(?:feat|fix|docs|test|refactor|chore|build|ci|style|perf)|(?!revert\b)[a-z]+(?=\())"#
      + #"(?:\([^()]*\))?!?:\s+(?=\S)"#)

  /// "test(chat): ", "docs: ": a commit whose own type says there is nothing in it for the person using the app.
  private static let unseenType = try! NSRegularExpression(
    pattern: #"^(?:docs|test|refactor|chore|build|ci|style)(?:\([^()]*\))?!?:\s"#)
  /// "revert(chat): …" says the opposite of what it did; like "Revert …" it shows only in words of its own (a trailer).
  private static let revertType = try! NSRegularExpression(pattern: #"^revert(?:\([^()]*\))?!?:"#)
  /// "Chat parser tests judge how the work grows": a title about tests, as far as its first colon or semicolon.
  private static let aboutTests = try! NSRegularExpression(
    pattern: #"^[^:;]*\btests?\b"#, options: [.caseInsensitive])
  private static let trailer = try! NSRegularExpression(
    pattern: #"^Whats-New:[ \t]*(\S.*?)[ \t]*$"#, options: [.caseInsensitive, .anchorsMatchLines])
  private static let sha = try! NSRegularExpression(
    pattern: #"(?<=/commit/)[0-9a-f]{7,40}(?![\w-])"#
      + #"|(?<![\w-])(?=[0-9]*[a-f])(?=[a-f]*[0-9])[0-9a-f]{7,40}(?![\w-])"#)
  /// `sha`, and also what may as well be a number or a word: "8217550", "20261006", "defaced".
  private static let shaOrPlain = try! NSRegularExpression(pattern: #"(?<![\w-])[0-9a-f]{7,40}(?![\w-])"#)

  /// "none", also with a reason after it ("none (internal)"); not "None of the recipes are lost".
  private static let saidNone = try! NSRegularExpression(
    pattern: #"^none(?:$|\s*[.,;:!(]|\s+[-–—])"#, options: [.caseInsensitive])

  /// The commit's own answer, a "Whats-New: …" line in its message (#221): the words to show, or "none" when nothing
  /// in it can be seen. Words win over a "none" from another commit squashed into the same message.
  enum Trailer: Equatable { case none, words(String) }

  static func trailer(in body: String) -> Trailer? {
    let said = trailer.matches(in: body, range: NSRange(body.startIndex..., in: body)).compactMap { group($0, 1, body) }
      .map(sentence)
    if let words = said.first(where: { matches(saidNone, $0) == nil }) { return .words(words) }
    return said.isEmpty ? nil : Trailer.none
  }

  /// #246: a subject naming no story still reaches one through the message ("Story 200.") or through the issue
  /// it names, which a story's Issues line lists. Shown under its own words, since it is the change itself.
  public static func parse(subject raw: String, body: String, issueStories: [Int: Int]) -> Parsed? {
    if let parsed = parse(subject: raw) { return parsed }
    let subject = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if subject.isEmpty || matches(bookkeeping, subject) != nil { return nil }
    var text = subject
    var issue: Int?
    if let i = matches(bracketIssue, text) {
      issue = group(i, 1, text).flatMap(Int.init)
      text = remove(i, from: text)
    }
    let named = matches(storyInBody, body).flatMap { group($0, 1, body) }.flatMap(Int.init)
    guard let story = named ?? issue.flatMap({ issueStories[$0] }) else { return nil }
    return Parsed(story: story, text: sentence(withoutCommitPrefix(text)), issue: issue, leading: false)
  }

  /// Each issue a story's Issues line lists → that story; an issue two stories list goes to the first.
  public static func issueStories(fromMarkdown markdown: String) -> [Int: Int] {
    var out: [Int: Int] = [:]
    var current: Int?
    for line in markdown.split(separator: "\n", omittingEmptySubsequences: false) {
      let text = line.trimmingCharacters(in: .whitespaces)
      if text.hasPrefix("### User Story ") {
        current = Int(text.dropFirst("### User Story ".count).prefix { $0.isNumber })
      } else if let id = current, let issues = field("Issues", in: text) {
        for m in hashNumber.matches(in: issues, range: NSRange(issues.startIndex..., in: issues)) {
          if let n = group(m, 1, issues).flatMap(Int.init), out[n] == nil { out[n] = id }
        }
      }
    }
    return out
  }

  /// Each story's commits and beads (#221), from its Status and Issues lines and the indented lines under them.
  /// `log`: the commits there are. An id made only of digits, or only of letters, counts when it names one of them;
  /// else it is a date, a run's number or a word, which must not take the place of the commit that built the story.
  public static func evidence(
    fromMarkdown markdown: String, beadPrefix: String?, log: [Commit] = []
  ) -> [Int: Evidence] {
    let bead = beadPrefix.map(beadID)
    var out: [Int: Evidence] = [:]
    var current: Int?
    var inField = ""
    for line in markdown.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
      if line.hasPrefix("#") {
        let heading = "### User Story "
        current = line.hasPrefix(heading) ? Int(line.dropFirst(heading.count).prefix { $0.isNumber }) : nil
        inField = ""
      } else if line.hasPrefix("- **Status:**") {
        inField = "Status"
      } else if line.hasPrefix("- **Issues:**") {
        inField = "Issues"
      } else if line.hasPrefix("- ") || line.trimmingCharacters(in: .whitespaces).isEmpty {
        inField = ""
      }
      guard let id = current, !inField.isEmpty else { continue }
      if inField == "Status" {
        let certain = all(sha, in: line)
        for commit in all(shaOrPlain, in: line)
        where out[id]?.commits.contains(commit) != true
          && (certain.contains(commit) || log.contains { names(commit, $0.sha) })
        {
          out[id, default: Evidence()].commits.append(commit)
        }
      }
      if let bead { out[id, default: Evidence()].beads.formUnion(all(bead, in: line)) }
    }
    return out.filter { $0.value != Evidence() }
  }

  /// Nil for a subject that is no story's change: bookkeeping, or no story named.
  public static func parse(subject raw: String) -> Parsed? {
    let subject = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if subject.isEmpty || matches(bookkeeping, subject) != nil { return nil }
    if let m = matches(leadingStory, subject), let story = Int(group(m, 1, subject) ?? "") {
      var text = group(m, 3, subject) ?? ""
      var issue = group(m, 2, subject).flatMap(Int.init)
      if let i = matches(bracketIssue, text) {
        issue = issue ?? group(i, 1, text).flatMap(Int.init)
        text = remove(i, from: text)
      }
      return Parsed(story: story, text: sentence(withoutCommitPrefix(text)), issue: issue, leading: true)
    }
    if let m = matches(bracketStories, subject), let story = Int(group(m, 1, subject) ?? "") {
      var text = remove(m, from: subject)
      var issue = group(m, 0, subject).flatMap { bracket in
        matches(hashNumber, bracket).flatMap { group($0, 1, bracket) }
      }
      .flatMap(Int.init)
      if let i = matches(bracketIssue, text) {
        issue = issue ?? group(i, 1, text).flatMap(Int.init)
        text = remove(i, from: text)
      }
      return Parsed(story: story, text: sentence(withoutCommitPrefix(text)), issue: issue, leading: false)
    }
    return nil
  }

  // MARK: Stories

  /// Every "### User Story NNN:" in the markdown with its "**Summary:**" and the first issue its "**Issues:**" names.
  /// `file` and `baseURL`: the markdown's name under the stories folder and where that folder is on the web, so each
  /// story gets its link; no link without both.
  public static func stories(fromMarkdown markdown: String, file: String? = nil, baseURL: String? = nil) -> [Int: Story]
  {
    var out: [Int: Story] = [:]
    var current: Int?
    var link: String?
    for line in markdown.split(separator: "\n", omittingEmptySubsequences: false) {
      let text = line.trimmingCharacters(in: .whitespaces)
      if text.hasPrefix("### User Story ") {
        let digits = text.dropFirst("### User Story ".count).prefix { $0.isNumber }
        current = Int(digits)
        link = file.flatMap { f in baseURL.map { "\($0)\(f)#user-story-\(digits)" } }
        continue
      }
      guard let id = current else { continue }
      if let summary = field("Summary", in: text) {
        var words = summary
        if words.hasSuffix("(technical)") { words = String(words.dropLast("(technical)".count)) }
        out[id] = Story(summary: sentence(words), issue: out[id]?.issue, link: link)
      } else if let issues = field("Issues", in: text) {
        let issue = matches(hashNumber, issues).flatMap { group($0, 1, issues) }.flatMap(Int.init)
        out[id] = Story(summary: out[id]?.summary ?? "", issue: issue, link: link)
      }
    }
    return out.filter { !$0.value.summary.isEmpty }
  }

  // MARK: Fixed reports

  private static let closingIssue = try! NSRegularExpression(
    pattern: #"\b(?:fix(?:e[sd])?|close[sd]?|resolve[sd]?)\s*:?\s+#(\d+)"#, options: [.caseInsensitive])
  private static let bugIDMarker = try! NSRegularExpression(
    pattern: #"<!-- bug-id:([0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}) -->"#)

  /// The issues a commit closes in GitHub's own words: "Fixes #12", "closes #3", "Resolved: #7".
  public static func closedIssues(subject: String, body: String) -> [Int] {
    let text = subject + "\n" + body
    var out: [Int] = []
    for m in closingIssue.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
      if let n = group(m, 1, text).flatMap(Int.init), !out.contains(n) { out.append(n) }
    }
    return out
  }

  /// `gh issue list --json number,body` → each issue's bug-report ids, from the markers bug-listener writes.
  /// Empty for anything unreadable: the feed then just has no fixed reports.
  public static func reportsByIssue(fromIssueList data: Data) -> [Int: [String]] {
    struct Issue: Decodable { let number: Int; let body: String? }
    guard let issues = try? JSONDecoder().decode([Issue].self, from: data) else { return [:] }
    var out: [Int: [String]] = [:]
    for issue in issues {
      let body = issue.body ?? ""
      let ids = bugIDMarker.matches(in: body, range: NSRange(body.startIndex..., in: body))
        .compactMap { group($0, 1, body)?.uppercased() }
      if !ids.isEmpty { out[issue.number] = ids }
    }
    return out
  }

  // MARK: One commit's changes

  /// A commit's own title; a "Whats-New:" line, written for the reader; a story's Summary, which says what was built
  /// that day whatever followed.
  enum Rank: Comparable { case plain, said, summary }

  /// One line a commit gives. `others`: its other stories, for a day whose line for `story` is already taken.
  struct Change: Equatable {
    var story: Int
    var others: [Int] = []
    var text: String
    var issue: Int?
    /// Whose words stay when two changes share a story's one line (bug-qnld).
    var rank = Rank.plain
    /// Its commit built a story: it is the first a story's Status names, or its title starts with "Story NNN".
    var built = false
  }

  /// Which stories a commit changed, and in whose words (#221). In order: the commit's own "Whats-New:" line; the
  /// story its title names; the stories whose Status names this commit first, so it built them, each in its Summary;
  /// then, in the commit's own words, the story its message or issue names, one whose Status names the commit later,
  /// or one that lists its bead. Empty when it reaches no story, or is tests, docs or tooling. `mergeTitles`: read a
  /// merge under a title of its own like any other commit, for a log without its history; else a merge gives only its
  /// "Whats-New:" line, or the Summary of a story whose Status says it built it.
  static func changes(_ commit: Commit, _ from: Sources, mergeTitles: Bool) -> [Change] {
    let subject = commit.subject.trimmingCharacters(in: .whitespacesAndNewlines)
    let said = trailer(in: commit.body)
    if subject.isEmpty || isMerge(commit, subject) || said == Trailer.none { return [] }

    let news = { (ids: [Int]) in ids.filter { !from.tooling.contains($0) }.sorted() }
    let listed = news(from.evidence.filter { $0.value.commits.contains { names($0, commit.sha) } }.map(\.key))
    let built = storiesBuilt(by: commit, from)
    let title = parse(subject: subject)
    let parsed = title ?? parse(subject: subject, body: commit.body, issueStories: from.issueStories)
    let named = news([parsed?.story].compactMap { $0 })
    let ids = unique(named + listed + news(storiesOfBeads(in: commit, from)))
    let builds = !built.isEmpty || title?.leading == true && !named.isEmpty
    let (own, issue) = ownWords(parsed?.text ?? subject, beadPrefix: from.beadPrefix)

    if case .words(let words) = said {
      return ids.first.map {
        [
          Change(
            story: $0, others: Array(ids.dropFirst()), text: words, issue: parsed?.issue ?? issue, rank: .said,
            built: builds)
        ]
      } ?? []
    }
    if matches(unseenType, subject) != nil || matches(revertType, subject) != nil { return [] }
    if commit.isMerge && !mergeTitles {
      return built.map { Change(story: $0, text: from.stories[$0]?.summary ?? "", rank: .summary, built: true) }
    }
    if title == nil || named.isEmpty {
      if !built.isEmpty {
        var lines = built.map { Change(story: $0, text: from.stories[$0]?.summary ?? "", rank: .summary, built: true) }
        // It also says it changes an older story: that part is only in its own words.
        if let story = named.first, !built.contains(story), !own.isEmpty {
          lines.append(Change(story: story, text: own, issue: parsed?.issue ?? issue))
        }
        return lines
      }
      if matches(bookkeeping, subject) != nil { return [] }
    }
    guard let story = ids.first else { return [] }
    // Only its bead leads here: nobody named this commit, so a title about tests is taken at its word.
    if named.isEmpty, listed.isEmpty, matches(aboutTests, subject) != nil { return [] }
    let summary = title?.leading == true && !named.isEmpty ? from.stories[story]?.summary : nil
    let text = summary ?? own
    guard !text.isEmpty else { return [] }
    return [
      Change(
        story: story, others: summary == nil ? Array(ids.dropFirst()) : [], text: text, issue: parsed?.issue ?? issue,
        rank: summary == nil ? .plain : .summary, built: builds)
    ]
  }

  /// The stories whose Status names this commit first.
  private static func storiesBuilt(by commit: Commit, _ from: Sources) -> [Int] {
    from.evidence.filter { id, evidence in
      !from.tooling.contains(id) && names(evidence.commits.first ?? "", commit.sha)
        && from.stories[id]?.summary.isEmpty == false
    }.map(\.key).sorted()
  }

  /// Not a merge under a title of its own ("Search as I type (story 012)").
  private static func isMerge(_ commit: Commit, _ subject: String) -> Bool {
    matches(gitMerge, subject) != nil || commit.isMerge && subject.hasPrefix("Merge ")
  }

  /// The stories that list a bead the commit names: in its title, else in its message.
  private static func storiesOfBeads(in commit: Commit, _ from: Sources) -> [Int] {
    guard let bead = from.beadPrefix.map(beadID) else { return [] }
    let title = all(bead, in: commit.subject)
    let beads = title.isEmpty ? all(bead, in: commit.body) : title
    return from.evidence.filter { !$0.value.beads.isDisjoint(with: beads) }.map(\.key)
  }

  /// A subject as a sentence, without its commit prefix, its issue bracket or its trailing bead bracket.
  private static func ownWords(_ subject: String, beadPrefix: String?) -> (text: String, issue: Int?) {
    var text = subject
    var issue: Int?
    if let m = matches(bracketIssue, text) {
      issue = group(m, 1, text).flatMap(Int.init)
      text = remove(m, from: text)
    }
    if let m = matches(trailingBeads(prefix: beadPrefix), text) {
      let bracket = group(m, 0, text) ?? ""
      issue = matches(hashNumber, bracket).flatMap { group($0, 1, bracket) }.flatMap(Int.init) ?? issue
      text = remove(m, from: text)
    }
    return (sentence(withoutCommitPrefix(text)), issue)
  }

  /// A Status line's sha and a log's can be cut to different lengths.
  private static func names(_ a: String, _ b: String) -> Bool {
    min(a.count, b.count) >= 7 ? a.hasPrefix(b) || b.hasPrefix(a) : a == b
  }

  // MARK: The feed

  /// Commits newest first (as `git log` gives them) → days newest first, one line per story per day, within
  /// `days` days of `now`. `beadPrefix`: the repo's own bead prefix ("example-app"), so an id that ends a
  /// subject without the word "bead" is left out too.
  public static func build(
    commits: [Commit], stories: [Int: Story], issueStories: [Int: Int] = [:], reportsByIssue: [Int: [String]] = [:],
    beadPrefix: String? = nil, now: Date, days: Int = 30, timeZone: TimeZone = .current
  ) -> [WhatsNewDay] {
    build(
      commits: commits, from: Sources(stories: stories, issueStories: issueStories, beadPrefix: beadPrefix),
      reportsByIssue: reportsByIssue, now: now, days: days, timeZone: timeZone)
  }

  /// `history`: every commit, newest first with its parents, not only those that touch the app. With it, each line
  /// carries the change that brought it and stands on the day that change arrived (story 100); without it, lines are
  /// one per story per day, and rows of their own. `notes`: the lines written for the reader, each on its own day.
  public static func build(
    commits: [Commit], from: Sources, history: [Commit] = [], notes: [WhatsNewNote] = [],
    reportsByIssue: [Int: [String]] = [:], now: Date, days: Int = 30, timeZone: TimeZone = .current
  ) -> [WhatsNewDay] {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    let since = calendar.date(byAdding: .day, value: -days, to: calendar.startOfDay(for: now)) ?? now
    let dayFormat = DateFormatter()
    dayFormat.calendar = calendar
    dayFormat.timeZone = timeZone
    dayFormat.locale = Locale(identifier: "en_US_POSIX")
    dayFormat.dateFormat = "yyyy-MM-dd"

    let shown = { (date: Date) in date >= since && date <= now }
    let (changes, arrival) = arrivals(history)
    var order: [String] = []
    var byDay: [String: [WhatsNewItem]] = [:]
    func add(_ items: [WhatsNewItem], on day: String) {
      if items.isEmpty { return }
      if byDay[day] == nil { order.append(day) }
      byDay[day, default: []] += items
    }

    let newestFirst = commits.sorted { $0.date > $1.date }
    let grouped = Dictionary(grouping: newestFirst) { arrival[$0.sha] }
    for change in changes where shown(change.date) {
      let day = dayFormat.string(from: change.date)
      let brought = grouped[change.sha] ?? []
      var parts = lines(brought, from, reportsByIssue, asMade: true)
      let said = saidWords(change, brought)
      let text = said ?? words(for: change, parts: parts, from)
      let small = said == nil && buildsNoStory(parts, of: [change] + brought, from)
      // The same words about the same story twice in a day are one row, the newer. A row that stays keeps the part
      // whose words it says. A newer row that says other words and does not open hides its part's: no repeat (bug-v9g3).
      let newer = { (part: WhatsNewItem) in
        let items = byDay[day] ?? []
        return items.firstIndex { item in
          item.story == part.story && item.text == part.text
            && (item.fix == true || item.changeText == item.text || items.filter { $0.change == item.change }.count > 1)
        }
      }
      if said == nil {
        let stays = !parts.allSatisfy { newer($0) != nil }
        parts.removeAll { part in
          guard let i = newer(part), !(stays && !small && part.text == text) else { return false }
          if let fixed = part.fixedReports {
            byDay[day]![i].fixedReports = unique((byDay[day]![i].fixedReports ?? []) + fixed)
          }
          return true
        }
      }
      for i in parts.indices {
        parts[i].change = change.sha
        parts[i].changeText = text
        parts[i].fix = small ? true : nil
      }
      add(parts, on: day)
    }

    // Without the history: one line per story per day.
    let alone = newestFirst.filter { arrival[$0.sha] == nil && shown($0.date) }
    let byDate = Dictionary(grouping: alone) { dayFormat.string(from: $0.date) }
    for day in byDate.keys {
      let ungrouped = lines(byDate[day] ?? [], from, reportsByIssue).map { line -> WhatsNewItem in
        var line = line
        line.fix = nil
        return line
      }
      add(ungrouped, on: day)
    }
    let window = dayFormat.string(from: since)...dayFormat.string(from: now)
    let written = Dictionary(
      grouping: notes.filter { window.contains($0.day) }.sorted(by: WhatsNewNote.latest), by: \.day)
    return Set(order).union(written.keys).sorted(by: >).map {
      WhatsNewDay(day: $0, items: byDay[$0] ?? [], notes: written[$0])
    }
  }

  /// The changes of `history`, newest first, and which of them brought each commit: the merge of its branch, or itself.
  /// They are the commits of the main line; where main was merged in, of main's own line and of the branch's, and that
  /// merge is no change.
  static func arrivals(_ history: [Commit]) -> (changes: [Commit], arrival: [String: String]) {
    let known = Dictionary(history.map { ($0.sha, $0) }) { first, _ in first }
    var arrival: [String: String] = [:]
    func follow(_ tip: String) {
      var line: [Commit] = []
      var next = known[tip]
      while let commit = next, arrival[commit.sha] == nil {
        // Main's line first: what it already has is not the branch's.
        if isSync(commit) { follow(commit.parents[1]) } else { line.append(commit) }
        next = commit.parents.first.flatMap { known[$0] }
      }
      for change in line { arrival[change.sha] = change.sha }
      // Oldest first: a commit two merges can reach arrived with the first.
      for change in line.reversed() {
        var reach = Array(change.parents.dropFirst())
        while let sha = reach.popLast() {
          guard arrival[sha] == nil, let commit = known[sha] else { continue }
          arrival[sha] = change.sha
          reach += commit.parents
        }
      }
    }
    if let tip = history.first { follow(tip.sha) }
    return (history.filter { arrival[$0.sha] == $0.sha }, arrival)
  }

  private static func isSync(_ commit: Commit) -> Bool {
    commit.parents.count > 1 && matches(syncTitle, commit.subject) != nil
  }

  /// One line per story from commits that are newest first. `asMade`, for the commits of one change: in the order they
  /// were made, a story where it was built, and never in a merge's title, instead of newest first. `fix` says that a line only changes a story that was there.
  private static func lines(
    _ commits: [Commit], _ from: Sources, _ reportsByIssue: [Int: [String]], asMade: Bool = false
  ) -> [WhatsNewItem] {
    let all = commits.enumerated().flatMap { at, commit in
      changes(commit, from, mergeTitles: !asMade).map { (at: at, change: $0) }
    }
    // Two changes on one story: the one of higher rank has the line, else the newer. The other goes under another
    // story that names it and has no line, else in place of a line it outranks, else into the line that is there.
    var storyOf = all.map(\.change.story)
    var holder: [Int: Int] = [:]
    let outranks = { (a: Int, b: Int) in
      let (rank, other) = (all[a].change.rank, all[b].change.rank)
      return rank == other ? a < b : rank > other
    }
    for i in all.indices {
      var placing: Int? = i
      while let next = placing {
        let ids = [all[next].change.story] + all[next].change.others
        guard let story = ids.first(where: { holder[$0] == nil }) ?? ids.first(where: { outranks(next, holder[$0]!) })
        else { break }
        storyOf[next] = story
        placing = holder.updateValue(next, forKey: story)
      }
    }

    // Each commit's fixed reports, even one folded into its story's line.
    let fixed = commits.map { commit in
      closedIssues(subject: commit.subject, body: commit.body).flatMap { reportsByIssue[$0] ?? [] }
    }
    let sharing = Dictionary(grouping: all.indices) { storyOf[$0] }
    let lines = holder.map { story, words in (words: words, story: story, newest: sharing[story]![0]) }
    let ordered = lines.sorted { a, b in
      asMade ? (-all[a.words].at, a.words) < (-all[b.words].at, b.words) : a.newest < b.newest
    }
    return ordered.map { line in
      let newest = all[line.newest]
      let shared = sharing[line.story]!.map { all[$0] }
      let reports = unique(shared.flatMap { fixed[$0.at] })
      return WhatsNewItem(
        story: line.story, text: all[line.words].change.text,
        issue: newest.change.issue ?? from.stories[line.story]?.issue, sha: commits[newest.at].sha,
        link: from.stories[line.story]?.link, fixedReports: reports.isEmpty ? nil : reports,
        fix: !shared.contains { $0.change.built })
    }
  }

  /// Whether a change only changed stories that were there. A merge under git's own title gives no part, so what its
  /// story's Status says of it is read here.
  private static func buildsNoStory(_ parts: [WhatsNewItem], of commits: [Commit], _ from: Sources) -> Bool {
    parts.allSatisfy { $0.fix == true }
      && !commits.contains { $0.isMerge && !storiesBuilt(by: $0, from).isEmpty }
  }

  /// A change's own words for its reader: a "Whats-New:" line of its merge, else of the newest commit that has one.
  private static func saidWords(_ change: Commit?, _ brought: [Commit]) -> String? {
    for commit in [change].compactMap({ $0 }) + brought {
      if case .words(let words) = trailer(in: commit.body) { return words }
    }
    return nil
  }

  /// The words of a change that says none itself: the part for the story its merge names, else its first part. Never a
  /// merge's title or a branch's name.
  private static func words(for change: Commit, parts: [WhatsNewItem], _ from: Sources) -> String? {
    // GitHub's merge has the pull request's title as the first line of its message.
    let title = isMerge(change, change.subject) ? "" : change.subject
    let firstLine = change.body.split(separator: "\n").first.map(String.init) ?? ""
    let named =
      (parse(subject: title) ?? parse(subject: firstLine)
      ?? parse(subject: title.isEmpty ? "change" : title, body: change.body, issueStories: from.issueStories))?.story
    return (parts.first { $0.story == named } ?? parts.first)?.text
  }

  // MARK: The check

  /// Whether one change to the app (a branch, or a merge) says something in What's new (#221).
  public enum Verdict: Equatable, Sendable {
    /// The lines it gives.
    case shows([String])
    /// Nothing in it needs a line: tests, docs, tooling, or only follow-ups.
    case nothingToShow
    /// A "Whats-New: none" in one of its commits.
    case saysNone(sha: String)
    /// The commits that should have given a line, or have "Whats-New:" words the list would not show.
    case missing([Commit])
  }

  /// `touching`: the change's commits that touch the app; `all`: every commit of it, where a "Whats-New:" line, words
  /// or "none", counts even on an empty commit added afterwards.
  public static func verdict(touching: [Commit], all: [Commit], from: Sources) -> Verdict {
    let lines = unique(touching.flatMap { changes($0, from, mergeTitles: false).map(\.text) })
    if !lines.isEmpty { return .shows(lines) }
    if let none = all.first(where: { trailer(in: $0.body) == Trailer.none }) { return .saysNone(sha: none.sha) }
    // Words somebody wrote for the reader are never dropped in silence, whatever else their commit is (bug-f3uz).
    let speaks = { (commit: Commit) in
      guard case .words = trailer(in: commit.body) else { return false }
      return !commit.subject.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("no-mistakes(")
    }
    let besides = touching.isEmpty ? [] : all.filter { speaks($0) && !touching.contains($0) }
    let silent =
      besides
      + touching.filter { commit in
        if speaks(commit) { return true }
        // A merge answers only for a story number in its own title: what it brought is judged by itself (bug-h77c).
        if commit.isMerge {
          guard let named = parse(subject: commit.subject), !from.tooling.contains(named.story) else { return false }
        }
        let subject = commit.subject.trimmingCharacters(in: .whitespacesAndNewlines)
        return !isMerge(commit, subject) && matches(followUp, subject) == nil && matches(unseenType, subject) == nil
          && !namesOnlyTooling(commit, from)
      }
    return silent.isEmpty ? .nothingToShow : .missing(silent)
  }

  /// How a change will stand in the list when it has no "Whats-New:" line (stories 100, 102).
  public enum Unsaid: Equatable, Sendable {
    /// It builds no story: under the day's Fixes.
    case smallFix
    /// Its closed row says the words of one part: the one for the story its merge names, else the first. Worth a
    /// warning, not a failure: it is in the feed either way.
    case firstOf(parts: Int, words: String)
  }

  /// Nil when it says its own words, has nothing to show, or is one part.
  public static func unsaid(touching: [Commit], all: [Commit], from: Sources) -> Unsaid? {
    let parts = lines(touching, from, [:], asMade: true)
    let merge = all.first.flatMap { $0.isMerge && !isSync($0) ? $0 : nil }
    guard let first = parts.first, saidWords(merge, touching) == nil else { return nil }
    if buildsNoStory(parts, of: [merge].compactMap { $0 } + touching, from) { return .smallFix }
    let text = merge.flatMap { words(for: $0, parts: parts, from) } ?? first.text
    return parts.count > 1 ? .firstOf(parts: parts.count, words: text) : nil
  }

  private static func namesOnlyTooling(_ commit: Commit, _ from: Sources) -> Bool {
    let parsed = parse(subject: commit.subject, body: commit.body, issueStories: from.issueStories)
    let listed = from.evidence.filter { $0.value.commits.contains { names($0, commit.sha) } }.map(\.key)
    let ids = [parsed?.story].compactMap { $0 } + listed + storiesOfBeads(in: commit, from)
    return !ids.isEmpty && ids.allSatisfy(from.tooling.contains)
  }

  // MARK: What the screens say

  /// The home row's words after "What's new · ".
  public static func homeLine(_ feed: WhatsNewFeed?) -> String {
    guard let day = feed?.days.first else { return "nothing new" }
    let row = day.rows.first.map { $0.isFixes ? $0.count ?? $0.text : $0.text }
    return (day.notes?.first?.lines.first ?? row).map { "\(label(day: day.day, style: .short)) — \($0)" }
      ?? "nothing new"
  }

  public enum LabelStyle { case short, long }

  /// "Oct 5" or "Monday, Oct 5" for a yyyy-MM-dd day.
  public static func label(day: String, style: LabelStyle) -> String {
    let parts = day.split(separator: "-").compactMap { Int($0) }
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    guard parts.count == 3,
      let date = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    else { return day }
    let format = DateFormatter()
    format.calendar = calendar
    format.timeZone = calendar.timeZone
    format.locale = Locale(identifier: "en_US_POSIX")
    format.dateFormat = style == .short ? "MMM d" : "EEEE, MMM d"
    return format.string(from: date)
  }

  // MARK: Helpers

  private static func unique<T: Hashable>(_ ids: [T]) -> [T] {
    var seen = Set<T>()
    return ids.filter { seen.insert($0).inserted }
  }

  private static func field(_ name: String, in line: String) -> String? {
    let prefix = "- **\(name):**"
    guard line.hasPrefix(prefix) else { return nil }
    return line.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
  }

  private static func withoutCommitPrefix(_ text: String) -> String {
    matches(commitPrefix, text).map { remove($0, from: text) } ?? text
  }

  /// "(bead my-app-slpk)" or, with the repo's prefix, "(my-app-slpk, my-app-uwn1)" at the end of a change's words,
  /// alone or with issues and stories: "(#12, my-app-slpk, story 086)".
  /// Without the word or the prefix a bracket is left alone: "(hands-free)" looks like an id too.
  private static func trailingBeads(prefix: String?) -> NSRegularExpression {
    let id = #"[a-z0-9]+(?:-[a-z0-9]+)+(?:\.\d+)*"#
    let own = prefix.map { "|" + NSRegularExpression.escapedPattern(for: $0) + #"-[a-z0-9]+(?:\.\d+)*"# } ?? ""
    let bead = #"(?:beads?\s+\#(id)\#(own))"#
    // A second bead of the same epic is often written short: "(my-app-k3f9.2, k3f9.4)".
    let entry = #"(?:\#(bead)|\#(id)|[a-z0-9]+(?:\.\d+)+|#\d+|(?i:story|stories)\s+\d+)"#
    let separator = #"\s*[,;]\s*"#
    return try! NSRegularExpression(
      pattern: #"\s*\((?=(?:\#(entry)\#(separator))*\#(bead)\s*[,;)])\#(entry)(?:\#(separator)\#(entry))*\)$"#)
  }

  /// "my-app-k3f9", "my-app-k3f9.2": one of the repo's own beads. Not a part of a path or a URL, which can hold the
  /// repo's name ("…/my-app-ios/issues/9").
  private static func beadID(prefix: String) -> NSRegularExpression {
    try! NSRegularExpression(
      pattern: #"(?<![\w/-])"# + NSRegularExpression.escapedPattern(for: prefix) + #"-[a-z0-9]+(?:\.\d+)*(?![\w/-])"#)
  }

  private static func all(_ regex: NSRegularExpression, in s: String) -> [String] {
    regex.matches(in: s, range: NSRange(s.startIndex..., in: s)).compactMap { group($0, 0, s) }
  }

  /// `*words*`, `**words**` and "`code`": the feed is shown as plain text, so its marks would be read as they are.
  private static let marks = try! NSRegularExpression(
    pattern: #"(?<![\w*])(\*{1,2})(?=\S)([^*]*[^*\s])\1(?![\w*])|`([^`]+)`"#)

  /// Trimmed, first letter capitalised unless the word has its own capitals ("iPad"), no trailing full stop, and
  /// without Markdown's marks.
  static func sentence(_ text: String) -> String {
    var s = marks.stringByReplacingMatches(
      in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "$2$3"
    ).trimmingCharacters(in: .whitespacesAndNewlines)
    while s.hasSuffix(".") { s.removeLast() }
    guard let first = s.first, !s.prefix(while: { $0.isLetter }).dropFirst().contains(where: \.isUppercase) else {
      return s
    }
    return first.uppercased() + s.dropFirst()
  }

  private static func matches(_ regex: NSRegularExpression, _ s: String) -> NSTextCheckingResult? {
    regex.firstMatch(in: s, range: NSRange(s.startIndex..., in: s))
  }

  private static func group(_ m: NSTextCheckingResult, _ i: Int, _ s: String) -> String? {
    guard i < m.numberOfRanges, let r = Range(m.range(at: i), in: s) else { return nil }
    return String(s[r])
  }

  private static func remove(_ m: NSTextCheckingResult, from s: String) -> String {
    guard let r = Range(m.range, in: s) else { return s }
    var out = s
    out.removeSubrange(r)
    return out.trimmingCharacters(in: .whitespaces)
  }
}
