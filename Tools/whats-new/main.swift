//  The I/O half of What's new: reads the `git log` text and the stories, hands them to BugKit's WhatsNew.swift
//  (compiled in beside this file by scripts/whats-new.sh, not part of the package) and writes the app's JSON, or
//  judges whether each change gives a line (`--check`).
//  Usage: whats-new --stories <dir> [--base-url <url>] [--bead-prefix <prefix>] [--tooling <story file>]…
//           --log <log file> --out <out.json> [--days 30] [--issues <issues.json: `gh issue list --json number,body`>]
//         whats-new --stories <dir> … --check <changes file>
//  The changes file: each change is \u{1d}<its name>\u{1c}<log of its commits touching the app>\u{1c}<log of all of them>.

import Foundation

func complain(_ text: String) { FileHandle.standardError.write(Data((text + "\n").utf8)) }

var options: [String: [String]] = [:]
var rest = CommandLine.arguments.dropFirst()
let known = [
  "--stories", "--base-url", "--bead-prefix", "--tooling", "--log", "--out", "--days", "--issues", "--check",
]
while let name = rest.popFirst() {
  guard known.contains(name), let value = rest.popFirst() else {
    complain("whats-new: bad option \(name)")
    exit(2)
  }
  if !value.isEmpty { options[name, default: []].append(value) }
}
func option(_ name: String) -> String? { options[name]?.last }
/// The check must not pass what it could not read; a feed carries on without it.
func unreadable(_ what: String) {
  complain("whats-new: can't read \(what)")
  if option("--check") != nil { exit(3) }
}
func text(_ path: String?) -> String {
  guard let path else { return "" }
  guard let data = FileManager.default.contents(atPath: path) else {
    unreadable(path)
    return ""
  }
  return String(decoding: data, as: UTF8.self)
}

guard let storiesDir = option("--stories") else {
  complain("whats-new: --stories is needed")
  exit(2)
}
var from = WhatsNew.Sources(beadPrefix: option("--bead-prefix"))
let dir = URL(fileURLWithPath: storiesDir)
let listing = try? FileManager.default.contentsOfDirectory(atPath: dir.path)
if listing == nil { unreadable(storiesDir) }
let files = (listing ?? []).filter { $0.hasSuffix(".md") }
let tooling = options["--tooling"] ?? []
for missing in tooling where !files.contains(missing) {
  complain("whats-new: no story file \(missing) in \(storiesDir)")
}
for file in files.sorted() {
  let markdown = text(dir.appendingPathComponent(file).path)
  let stories = WhatsNew.stories(fromMarkdown: markdown, file: file, baseURL: option("--base-url"))
  let evidence = WhatsNew.evidence(fromMarkdown: markdown, beadPrefix: from.beadPrefix)
  from.stories.merge(stories) { first, _ in first }
  from.issueStories.merge(WhatsNew.issueStories(fromMarkdown: markdown)) { first, _ in first }
  from.evidence.merge(evidence) { first, _ in first }
  if tooling.contains(file) { from.tooling.formUnion(Set(stories.keys).union(evidence.keys)) }
}

if let changes = option("--check") {
  func commits(_ log: String) -> [WhatsNew.Commit] {
    let records = log.split(separator: "\u{1e}").filter { !$0.allSatisfy(\.isWhitespace) }
    let commits = WhatsNew.commits(fromLog: log)
    if commits.count != records.count { unreadable("a commit in \(changes)") }
    return commits
  }
  var failed = false
  for change in text(changes).split(separator: "\u{1d}") {
    let parts = change.split(separator: "\u{1c}", omittingEmptySubsequences: false).map(String.init)
    guard parts.count == 3 else {
      unreadable("a change in \(changes)")
      continue
    }
    let name = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
    let verdict = WhatsNew.verdict(touching: commits(parts[1]), all: commits(parts[2]), from: from)
    switch verdict {
    case .shows(let lines):
      print("ok   \(name): What's new says")
      for line in lines { print("       \(line)") }
    case .nothingToShow: print("ok   \(name): nothing in it for What's new")
    case .saysNone(let sha): print("ok   \(name): \(sha) says Whats-New: none")
    case .missing(let commits):
      failed = true
      print("FAIL \(name): it changes the app, and What's new would not mention it:")
      for commit in commits { print("       \(commit.sha) \(commit.subject)") }
    }
  }
  if failed {
    print(
      """
      To fix it, any one of these is enough:
        - name the commit on its story's Status line, or its bead on the story's Issues line;
        - name the story in the commit's title: "… (story 012)";
        - when there is nothing to see in the app, say so in any commit of the change, an empty one too:
          a line "Whats-New: none" at the end of its message.
      To choose the words, put a line "Whats-New: <words>" in the message of a commit that changes the app and reaches
      its story in one of the ways above. Words alone, or on an empty commit, are not enough.
      """)
  }
  exit(failed ? 1 : 0)
}

guard let out = option("--out") else {
  complain("whats-new: --out or --check is needed")
  exit(2)
}
let commits = WhatsNew.commits(fromLog: text(option("--log")))
let reportsByIssue =
  option("--issues").map {
    WhatsNew.reportsByIssue(fromIssueList: (try? Data(contentsOf: URL(fileURLWithPath: $0))) ?? Data())
  } ?? [:]
let now = Date()
let feed = WhatsNewFeed(
  generated: ISO8601DateFormatter().string(from: now),
  days: WhatsNew.build(
    commits: commits, from: from, reportsByIssue: reportsByIssue, now: now,
    days: option("--days").flatMap(Int.init) ?? 30))
let encoder = JSONEncoder()
encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
do {
  try encoder.encode(feed).write(to: URL(fileURLWithPath: out))
} catch {
  complain("whats-new: cannot write \(out): \(error)")
  exit(1)
}
let fixed = feed.days.flatMap(\.items).reduce(0) { $0 + ($1.fixedReports?.count ?? 0) }
print(
  "whats-new: \(commits.count) commits, \(from.stories.count) stories -> \(feed.days.count) days, \(feed.days.reduce(0) { $0 + $1.items.count }) changes, \(fixed) fixed reports"
)
