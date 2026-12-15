//  Install, judged (story 036, bug-cz4): Igor tapped Install five times and nothing happened, and the app had never
//  looked at what iOS did with the link. Apple supports opening the over-the-air link from inside the app ("You can
//  also use openURL from within the app to install the update", Apple's "Distribute proprietary in-house apps to
//  Apple devices"), so the app still opens it itself; each tap is then judged by whether iOS took the link and whether
//  the app left the foreground (the install prompt), logged as `install_open` (when iOS answers) and
//  `install_prompt` (after the wait), and a refusal or a missing prompt becomes a copyable error pointing at the Cockpit's builds page, where Safari's Install works. Foundation only, so
//  the host tests cover it; `BugKitInstallTracker` (iOS) does the opening.

import Foundation

/// What happened to one tap of Install.
public enum BugKitInstallOutcome: String, Equatable, Sendable {
  /// iOS wouldn't open the link.
  case refused
  /// iOS took the link, but the app stayed in front: no install prompt.
  case noPrompt = "no_prompt"
  /// iOS took the link and the app left the foreground: the install prompt showed.
  case prompted

  public init(accepted: Bool, leftApp: Bool) {
    self = !accepted ? .refused : leftApp ? .prompted : .noPrompt
  }

  /// The `install_prompt` log event's fields, logged once the wait for the prompt is over: whether the app left the
  /// foreground, and the outcome. `superseded`: another tap came before the wait was over, so this one is logged as
  /// it stood then.
  public func promptFields(build: CockpitBuild, leftApp: Bool, superseded: Bool = false) -> [String: JSONValue] {
    var fields: [String: JSONValue] = [
      "action": .string("install_prompt"), "build": .string(build.name), "left_app": .bool(leftApp),
      "outcome": .string(rawValue),
    ]
    if superseded { fields["superseded"] = .bool(true) }
    return fields
  }

  /// The copyable error a refusal or a missing prompt shows; nil once the prompt showed. Never filed automatically:
  /// it is on screen for the person to copy, and the log has it.
  public func problem(build: CockpitBuild, running: BugKitRunningBuild, buildsPage: URL?) -> BugProblem? {
    let message: String
    switch self {
    case .prompted: return nil
    case .refused: message = "iOS wouldn't open the install link"
    case .noPrompt: message = "No install prompt appeared"
    }
    var extra: [String: JSONValue] = ["offer": .string(build.name), "outcome": .string(rawValue)]
    if let install = build.install { extra["url"] = .string(install) }
    if let buildsPage { extra["builds_page"] = .string(buildsPage.absoluteString) }
    return BugProblem(
      message: message, context: "BugKitUpdates.install", build: running.buildLine, extra: extra, autoFile: false)
  }
}

extension BugKitUpdates {
  /// The `install_open` log event's fields, logged as soon as iOS answers: the link and whether iOS took it. After a
  /// refusal, `buildsPage` and `openedBuildsPage` say whether the builds page opened by itself.
  public static func installOpenFields(
    build: CockpitBuild, accepted: Bool, buildsPage: URL? = nil, openedBuildsPage: Bool? = nil
  ) -> [String: JSONValue] {
    var fields: [String: JSONValue] = [
      "action": .string("install_open"), "build": .string(build.name), "accepted": .bool(accepted),
    ]
    if let install = build.install { fields["url"] = .string(install) }
    if !accepted { fields["outcome"] = .string(BugKitInstallOutcome.refused.rawValue) }
    if let buildsPage { fields["builds_page"] = .string(buildsPage.absoluteString) }
    if let openedBuildsPage { fields["builds_page_opened"] = .bool(openedBuildsPage) }
    return fields
  }

  /// How long after opening the link the app must have left the foreground for the install prompt to count as shown.
  public static let installPromptWait: TimeInterval = 6

  /// The Cockpit's builds page (`<cockpit>/builds/`), where Safari's Install works. Without a Cockpit, the folder of
  /// the build's manifest (its own, or the one inside its install link); nil when neither is known.
  public static func buildsPage(cockpit: URL?, build: CockpitBuild) -> URL? {
    if let cockpit {
      return cockpit.appendingPathComponent("builds", isDirectory: true)
    }
    let manifest =
      build.manifest.flatMap { URL(string: $0) }
      ?? build.installURL.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?
      .queryItems?.first { $0.name == "url" }?.value.flatMap { URL(string: $0) }
    guard let manifest, let scheme = manifest.scheme?.lowercased(), scheme == "https" || scheme == "http" else {
      return nil
    }
    return manifest.deletingLastPathComponent()
  }
}
