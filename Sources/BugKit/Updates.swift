//  Updates (story 035, #151): this build against the Cockpit's over-the-air builds. The Cockpit lists each build it
//  serves at `/builds/index.json`, with the commit from the ipa's Info.plist and the What's new feed the ipa bundled;
//  the app compares its own commit with that list, offers the newest build's install link, and shows what each newer
//  build added. Foundation only: the comparison is tested on the host, and `BugKitUpdatesView` shows it.

import Foundation

/// One build the Cockpit serves: `/builds/index.json`'s `builds[]`.
public struct CockpitBuild: Codable, Equatable, Sendable, Identifiable {
  /// The file stem, "grabber-26c1de6c".
  public var name: String
  public var bundleID: String?
  public var title: String?
  public var version: String?
  public var build: String?
  /// The commit the build was made from (hex, possibly short), from its Info.plist.
  public var sha: String?
  public var dirty: Bool?
  /// ISO 8601.
  public var builtAt: String?
  /// The `itms-services://` link that installs it.
  public var install: String?
  public var manifest: String?
  /// The What's new feed the build bundled, verbatim.
  public var changes: WhatsNewFeed?
  /// "main" for a build of the repository's main; anything else is a branch's (bug-e2b). The Cockpit's index sends it
  /// since cockpit 399d18f (Larry's cockpit-l7dp: keep and prune per channel); nil from an older Cockpit, and then the
  /// file name says (`isMain`).
  public var channel: String?

  public var id: String { name }

  enum CodingKeys: String, CodingKey {
    case name, title, version, build, sha, dirty, install, manifest, changes, channel
    case bundleID = "bundle_id"
    case builtAt = "built_at"
  }

  public init(
    name: String, bundleID: String? = nil, title: String? = nil, version: String? = nil, build: String? = nil,
    sha: String? = nil, dirty: Bool? = nil, builtAt: String? = nil, install: String? = nil, manifest: String? = nil,
    changes: WhatsNewFeed? = nil, channel: String? = nil
  ) {
    self.name = name; self.bundleID = bundleID; self.title = title; self.version = version; self.build = build
    self.sha = sha; self.dirty = dirty; self.builtAt = builtAt; self.install = install; self.manifest = manifest
    self.changes = changes; self.channel = channel
  }

  /// A build of the repository's main (bug-e2b): the Cockpit's channel when it names one, else a name that ends in
  /// neither "-branch" (an uploader's mark for a commit not on main) nor "-dirty", and not marked dirty. Only main's
  /// builds are listed and offered, since a branch's commit count can be higher than main's.
  public var isMain: Bool {
    if let channel { return channel == "main" }
    return !name.hasSuffix("-branch") && !name.hasSuffix("-dirty") && dirty != true
  }

  /// "1.0 (4197)", or whichever of the two is known.
  public var versionAndBuild: String {
    switch (version, build) {
    case let (v?, b?): return "\(v) (\(b))"
    case let (v?, nil): return v
    case let (nil, b?): return "(\(b))"
    default: return name
    }
  }

  public var shortSHA: String? { sha.map { String($0.prefix(8)) } }

  public var installURL: URL? {
    guard let install, let url = URL(string: install), url.scheme == "itms-services" else { return nil }
    return url
  }

  public var builtDate: Date? {
    guard let builtAt else { return nil }
    let plain = ISO8601DateFormatter()
    if let date = plain.date(from: builtAt) { return date }
    let fractional = ISO8601DateFormatter()
    fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return fractional.date(from: builtAt)
  }
}

/// `/builds/index.json`.
public struct CockpitBuildIndex: Codable, Equatable, Sendable {
  public var builds: [CockpitBuild]
  public init(builds: [CockpitBuild]) { self.builds = builds }
}

/// The build that is running: its bundle id, version, build number, commit, and the What's new feed it bundled.
public struct BugKitRunningBuild: Equatable, Sendable {
  public var bundleID: String
  public var version: String
  public var build: String
  /// Hex commit, without "-dirty"; nil when the Info.plist names none.
  public var commit: String?
  public var dirty: Bool
  public var feed: WhatsNewFeed?

  public init(
    bundleID: String, version: String = "?", build: String = "?", commit: String?, dirty: Bool = false,
    feed: WhatsNewFeed? = nil
  ) {
    self.bundleID = bundleID; self.version = version; self.build = build; self.commit = commit; self.dirty = dirty
    self.feed = feed
  }

  /// From the app's Info.plist: the commit is the first of `BugKitCommit`, `GitSha` and `BUGKIT_COMMIT` that is 4–40
  /// hex digits with an optional "-dirty" (the rule `scripts/ota-upload.sh` names builds by).
  public init(infoDictionary: [String: Any], feed: WhatsNewFeed? = nil) {
    func value(_ key: String) -> String? {
      (infoDictionary[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    bundleID = value("CFBundleIdentifier") ?? ""
    version = value("CFBundleShortVersionString") ?? "?"
    build = value("CFBundleVersion") ?? "?"
    var found: (String, Bool)?
    for key in ["BugKitCommit", "GitSha", "BUGKIT_COMMIT"] {
      if let parsed = value(key).flatMap(BugKitUpdates.parseCommit) {
        found = parsed
        break
      }
    }
    commit = found?.0
    dirty = found?.1 ?? false
    self.feed = feed
  }

  public init(bundle: Bundle = .main) {
    self.init(infoDictionary: bundle.infoDictionary ?? [:], feed: WhatsNewSeen.bundledFeed(bundle))
  }

  public var shortCommit: String? { commit.map { String($0.prefix(8)) + (dirty ? "-dirty" : "") } }

  /// "1.0 (4197) 26c1de6c", for a `BugProblem`.
  public var buildLine: String { "\(version) (\(build)) \(shortCommit ?? "unknown")" }
}

/// What Updates shows.
public enum BugKitUpdateStatus: Equatable, Sendable {
  /// The newest listed build is this one.
  case upToDate(CockpitBuild)
  /// `newer` are the listed builds after this one that carry a commit, newest first. The Cockpit keeps one build per
  /// app per day (plus the newest), so this counts kept builds, not commits.
  case behind(newer: [BugKitNewerBuild])
  /// No listed build has this build's commit: every listed build, newest first.
  case notListed(builds: [BugKitNewerBuild])
  /// This build names no commit, so nothing can be called newer: every listed build, newest first.
  case cantCompare(builds: [BugKitNewerBuild])
  /// The Cockpit lists no build of this app.
  case noBuilds
}

/// A listed build with the changes it added.
public struct BugKitNewerBuild: Equatable, Sendable, Identifiable {
  public var build: CockpitBuild
  /// The stories in its feed that are in neither this build's feed nor the next older listed build's.
  public var added: [WhatsNewItem]
  /// The lines written for its readers that are in neither feed (story 101), the latest first.
  public var notes: [WhatsNewNote]
  public var id: String { build.id }

  public init(build: CockpitBuild, added: [WhatsNewItem], notes: [WhatsNewNote] = []) {
    self.build = build; self.added = added; self.notes = notes
  }
}

public enum BugKitUpdates {
  /// "abc1234" / "abc1234-dirty" → (hex, dirty); nil when it isn't 4–40 hex digits.
  public static func parseCommit(_ text: String) -> (String, Bool)? {
    let dirty = text.hasSuffix("-dirty")
    let sha = (dirty ? String(text.dropLast(6)) : text).lowercased()
    guard (4...40).contains(sha.count), sha.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return nil }
    return (sha, dirty)
  }

  /// Two commits are the same when one is a prefix of the other (a build may carry a short sha).
  public static func sameCommit(_ a: String?, _ b: String?) -> Bool {
    guard let a = a?.lowercased(), let b = b?.lowercased(), min(a.count, b.count) >= 4 else { return false }
    return a.hasPrefix(b) || b.hasPrefix(a)
  }

  /// The listed builds of `running`'s app that are main's (`CockpitBuild.isMain`), newest first by one rule for the
  /// banner and Updates alike (bug-e2b): by build number (the commit count, which only grows on main), never by when
  /// the file was last written (re-publishing touches it); builds with no usable number after, by date, then as listed.
  public static func builds(for running: BugKitRunningBuild, in index: CockpitBuildIndex) -> [CockpitBuild] {
    let mine = index.builds.enumerated()
      .filter { $0.element.bundleID == running.bundleID && $0.element.isMain }
      .map { (offset: $0.offset, number: buildNumber($0.element.build), date: $0.element.builtDate, build: $0.element) }
    return mine.sorted { lhs, rhs in
      switch (lhs.number, rhs.number) {
      case let (l?, r?) where l != r: return l > r
      case (_?, nil): return true
      case (nil, _?): return false
      default: break
      }
      switch (lhs.date, rhs.date) {
      case let (l?, r?) where l != r: return l > r
      case (_?, nil): return true
      case (nil, _?): return false
      default: return lhs.offset < rhs.offset
      }
    }.map(\.build)
  }

  /// Compare the running build with the Cockpit's list.
  public static func status(running: BugKitRunningBuild, index: CockpitBuildIndex) -> BugKitUpdateStatus {
    let listed = builds(for: running, in: index)
    guard !listed.isEmpty else { return .noBuilds }
    guard running.commit != nil else { return .cantCompare(builds: annotate(listed, running: running)) }
    let position = listed.firstIndex { build in
      guard let sha = commit(of: build) else { return false }
      return sameCommit(sha, running.commit)
    }
    guard let position else { return .notListed(builds: annotate(listed, running: running)) }
    // A build with no commit can't be compared, so it is never counted as newer, wherever it sorts.
    let newer = listed[..<position].filter { commit(of: $0) != nil }
    if newer.isEmpty { return .upToDate(listed[position]) }
    return .behind(newer: annotate(Array(newer), running: running))
  }

  /// A listed build's commit: its `sha` when that is 4–40 hex digits (the Cockpit strips "-dirty" into `dirty`, and
  /// leaves `sha` out when the ipa names no commit); nil otherwise.
  public static func commit(of build: CockpitBuild) -> String? {
    build.sha.flatMap(parseCommit)?.0
  }

  /// Each build's added changes: its feed's items whose commit is neither in the running build's feed nor in the next
  /// older build's (`builds` newest first).
  static func annotate(_ builds: [CockpitBuild], running: BugKitRunningBuild) -> [BugKitNewerBuild] {
    let own = shas(running.feed)
    return builds.enumerated().map { offset, build in
      var known = own
      if offset + 1 < builds.count { known.formUnion(shas(builds[offset + 1].changes)) }
      let items = build.changes?.days.flatMap(\.items) ?? []
      var seen = Set<String>()
      let added = items.filter { item in
        let sha = item.sha.lowercased()
        guard !known.contains(where: { sameCommit($0, sha) }), seen.insert(item.id).inserted else { return false }
        return true
      }
      let older = offset + 1 < builds.count ? notes(builds[offset + 1].changes) : []
      let read = Set((notes(running.feed) + older).map(\.id))
      return BugKitNewerBuild(build: build, added: added, notes: notes(build.changes).filter { !read.contains($0.id) })
    }
  }

  private static func notes(_ feed: WhatsNewFeed?) -> [WhatsNewNote] { (feed?.days ?? []).flatMap { $0.notes ?? [] } }

  private static func shas(_ feed: WhatsNewFeed?) -> Set<String> {
    Set((feed?.days ?? []).flatMap(\.items).map { $0.sha.lowercased() })
  }

  /// The Info.plist key an app sets to name its Cockpit, so Updates needs no code beyond the one link (story 035).
  public static let cockpitInfoKey = "BugKitCockpitURL"

  /// The app's Cockpit from its Info.plist (`BugKitCockpitURL`): an http or https URL with a host, surrounding
  /// whitespace ignored. Nil when the key is absent, empty, an unexpanded build setting (`$(…)`) or not such a URL,
  /// and then the settings-only link shows nothing.
  public static func cockpitURL(infoDictionary: [String: Any]) -> URL? {
    guard let raw = infoDictionary[cockpitInfoKey] as? String else { return nil }
    let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty, !text.contains("$("), let url = URL(string: text),
      let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
      let host = url.host, !host.isEmpty
    else { return nil }
    return url
  }

  /// `<cockpit>/builds/index.json?bundle=<id>`.
  public static func indexURL(cockpit: URL, bundleID: String) -> URL? {
    var components = URLComponents(
      url: cockpit.appendingPathComponent("builds").appendingPathComponent("index.json"),
      resolvingAgainstBaseURL: false)
    components?.queryItems = [URLQueryItem(name: "bundle", value: bundleID)]
    return components?.url
  }

  public static func decodeIndex(_ data: Data) throws -> CockpitBuildIndex {
    try JSONDecoder().decode(CockpitBuildIndex.self, from: data)
  }

  /// Read the Cockpit's list and compare. `load` fetches a URL's body (URLSession by default, a stub in tests).
  public static func check(
    cockpit: URL?, running: BugKitRunningBuild,
    load: @Sendable (URL) async throws -> Data = BugKitUpdates.urlSessionLoad
  ) async -> Result<BugKitUpdateStatus, BugKitUpdatesFailure> {
    await fetchIndex(cockpit: cockpit, running: running, load: load).map { status(running: running, index: $0) }
  }

  /// Read the Cockpit's list of this app's builds, undecided: `check` compares it, the automatic check (story 036)
  /// also picks the build to offer from it.
  public static func fetchIndex(
    cockpit: URL?, running: BugKitRunningBuild,
    load: @Sendable (URL) async throws -> Data = BugKitUpdates.urlSessionLoad
  ) async -> Result<CockpitBuildIndex, BugKitUpdatesFailure> {
    guard let cockpit else {
      return .failure(BugKitUpdatesFailure(reason: "This app has no Cockpit address.", url: nil))
    }
    guard let url = indexURL(cockpit: cockpit, bundleID: running.bundleID) else {
      return .failure(BugKitUpdatesFailure(reason: "Not a usable Cockpit address.", url: cockpit.absoluteString))
    }
    let data: Data
    do { data = try await load(url) } catch {
      return .failure(BugKitUpdatesFailure(reason: error.localizedDescription, url: url.absoluteString))
    }
    do {
      return .success(try decodeIndex(data))
    } catch {
      return .failure(
        BugKitUpdatesFailure(reason: "The Cockpit's build list is unreadable: \(error)", url: url.absoluteString))
    }
  }

  public static let urlSessionLoad: @Sendable (URL) async throws -> Data = { url in
    var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    let (data, response) = try await URLSession.shared.data(for: request)
    if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
      throw URLError(.badServerResponse, userInfo: [NSLocalizedDescriptionKey: "HTTP \(http.statusCode)"])
    }
    return data
  }
}

/// Why Updates couldn't read the Cockpit: shown as "Can't reach the Cockpit" with a copyable `BugProblem`.
public struct BugKitUpdatesFailure: Error, Equatable, Sendable {
  public var reason: String
  public var url: String?

  public init(reason: String, url: String?) { self.reason = reason; self.url = url }

  public func problem(build: String) -> BugProblem {
    var extra: [String: JSONValue] = ["reason": .string(reason)]
    if let url { extra["url"] = .string(url) }
    return BugProblem(
      message: "Can't reach the Cockpit", context: "BugKitUpdates.check", build: build, extra: extra, autoFile: false)
  }
}
