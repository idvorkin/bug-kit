//  bugkit-mac-update: keeps this Mac's listed apps on the newest build that passed its test round (story 107). Built,
//  signed and scheduled by scripts/mac-update.sh, whose header has the commands and the exit codes. It never quits or
//  opens an app: the running one notices and restarts itself (stories 105, 106).

import Foundation

struct Listed {
  let home: Home
  let name: String
}

struct Config {
  let cockpit: String?
  let apps: [Listed]

  /// `~/.config/bug-kit/apps.json`: an app with `"mac": {"app": "/Applications/Example.app"}` is listed.
  init() throws {
    let path = environment["BUG_KIT_CONFIG"] ?? NSHomeDirectory() + "/.config/bug-kit/apps.json"
    guard let data = files.contents(atPath: path),
      let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    else { throw Stop(why: "\(path) can't be read", code: 64) }
    cockpit = root["cockpit"] as? String
    let shelves =
      testing
      ? URL(fileURLWithPath: environment["UPDATE_SHELVES"] ?? "/nonexistent")
      : files.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/BugKit Mac updates")
    apps = try (root["apps"] as? [[String: Any]] ?? []).compactMap { entry in
      guard let mac = entry["mac"] as? [String: Any] else { return nil }
      let name = entry["name"] as? String ?? "an app"
      guard let path = mac["app"] as? String, let bundleID = (mac["bundle"] ?? entry["bundle"]) as? String,
        bundleID.range(of: "^[A-Za-z0-9][A-Za-z0-9.-]*$", options: .regularExpression) != nil
      else { throw Stop(why: "\(name) needs \"mac\": {\"app\": …} and a bundle id in \(path)", code: 64) }
      let app = URL(fileURLWithPath: path).standardizedFileURL
      guard app.pathExtension == "app", testing || app.deletingLastPathComponent().path == "/Applications" else {
        throw Stop(why: "\(name): \(path) is not an app in Applications", code: 64)
      }
      return Listed(home: Home(bundleID: bundleID, app: app, shelves: shelves), name: name)
    }
  }

  func app(_ name: String) throws -> Listed {
    guard let app = apps.first(where: { $0.name == name || $0.home.bundleID == name }) else {
      throw Stop(why: "\(name) has no \"mac\" entry in apps.json", code: 64)
    }
    return app
  }
}

/// What one app's pass came to: a word that stays the same while nothing changes, and a line for the log.
struct Outcome {
  let key: String
  let line: String
}

/// Whether any copy is busy. Asking every process takes about 0.1 s, in which a copy already asked can start a
/// recording, so the app's own copies are asked again at the end.
func isBusy(_ home: Home) -> Bool {
  func busy(_ pid: pid_t) -> Bool { MacBusyState(bundleID: home.bundleID, pid: pid)?.isBusy ?? true }
  guard let all = try? runningPIDs(), !all.contains(where: busy), let copies = try? home.copies() else { return true }
  return copies.contains(where: busy)
}

/// `dry`: only says what it would do.
func update(_ app: Listed, from cockpit: Cockpit, dry: Bool) async throws -> Outcome {
  let home = app.home
  if !dry { try home.lock() }
  guard home.isInstalled else {
    return Outcome(key: "absent", line: "not in Applications yet; its first install is by hand")
  }
  let installed = Home.label(home.app)
  guard let mine = Home.number(home.app) else {
    throw Stop(why: "\(installed) in Applications has no number to compare; install a numbered build by hand first")
  }
  let (offer, untested, released) = try await cockpit.newest(home.bundleID, installed: mine)
  if !dry, released, MacUntestedMark.isSet(on: home.app) {
    MacUntestedMark.set(false, on: home.app)
  }
  let passed = untested.map { "; build \($0.build ?? "") had no test round, so it isn't taken" } ?? ""
  guard let offer, let number = offer.number, number > mine else {
    return Outcome(key: "current \(mine)\(passed)", line: "\(installed) is the newest\(passed)")
  }
  let words = "build \(number)" + (offer.isHotfix ? " (a hotfix, not fully tested)" : "")
  if let left = home.note("left").flatMap(Int.init), number <= left {
    return Outcome(key: "left \(number)", line: "\(words) isn't installed: you went back from build \(left)")
  }
  // A package that was refused once is not fetched every few minutes; another installed build may change the answer.
  let attempt = "\(number) \(mine) \(String(reflecting: offer.sha256 ?? "")) \(String(reflecting: offer.url))"
  if let refused = home.note("refused") {
    let lines = refused.split(separator: "\n", maxSplits: 1)
    if lines.count == 2, lines[0] == attempt {
      return Outcome(key: refused, line: "\(words) was refused: \(lines[1])")
    }
  }
  let waits = Outcome(key: "busy \(number)", line: "\(words) waits: the app is busy")
  if isBusy(home) { return waits }
  if dry { return Outcome(key: "would \(number)", line: "would install \(words) over \(installed)") }

  struct Busy: Error {}
  let package: URL
  do {
    package = try await cockpit.package(offer, in: home.shelf)
    let unpacked = home.shelf.appendingPathComponent("unpacked")
    defer { try? files.removeItem(at: unpacked) }
    let built = try unpack(package, into: unpacked)
    try home.install(built, untested: offer.isHotfix) { copy in
      guard Home.number(copy) == number else {
        throw Stop(why: "the package holds \(Home.label(copy)), not build \(number)")
      }
    } lastLook: {
      if isBusy(home) { throw Busy() }
    }
  } catch is Busy {
    return waits
  } catch let stop as Stop where stop.code == 65 {
    try? files.removeItem(at: home.shelf.appendingPathComponent("package.zip"))
    try home.setNote("refused", "\(attempt)\n\(stop.why)")
    throw stop
  }
  try files.removeItem(at: package)
  try home.setNote("refused", nil)
  try home.setNote("left", nil)
  return Outcome(key: "installed \(number)", line: "installed \(words) over \(installed), which is kept")
}

func run(dry: Bool) async throws -> Int32 {
  let config = try Config()
  guard let address = config.cockpit else { throw Stop(why: "apps.json names no \"cockpit\" address", code: 64) }
  let cockpit = try Cockpit(address)
  if config.apps.isEmpty { throw Stop(why: "no app in apps.json has a \"mac\" entry", code: 64) }
  var worst: Int32 = 0
  for app in config.apps {
    let outcome: Outcome
    do { outcome = try await update(app, from: cockpit, dry: dry) } catch {
      let stop = error as? Stop ?? Stop(why: error.localizedDescription, code: 74)
      worst = max(worst, stop.code)
      outcome = Outcome(key: stop.why, line: "\(stop.why); nothing changed")
    }
    // The schedule runs it every few minutes, so its log gets a line only when an app's outcome changes.
    let said = app.home.note("said")
    if !dry { try? app.home.setNote("said", outcome.key) }
    if dry || said != outcome.key { print("\(Date().ISO8601Format()) \(app.name): \(outcome.line)") }
  }
  return worst
}

func main() async -> Int32 {
  setvbuf(stdout, nil, _IOLBF, 0)
  let arguments = Array(CommandLine.arguments.dropFirst())
  do {
    switch (arguments.first, arguments.count) {
    case ("run", 1): return try await run(dry: false)
    case ("check", 1): return try await run(dry: true)
    case ("install", 3):
      let app = try Config().app(arguments[1])
      try app.home.lock()
      try app.home.install(URL(fileURLWithPath: arguments[2]), untested: false)
      try app.home.setNote("left", nil)
      try app.home.setNote("refused", nil)
      print("\(app.name): \(Home.label(app.home.app)) is in place")
    case ("back", 2):
      let app = try Config().app(arguments[1])
      let home = app.home
      try home.lock()
      let before = Home.number(home.app)
      try home.back()
      // Left for an older one: neither it nor anything before it is installed again by itself.
      let left = before.flatMap { was in Home.number(home.app).map { $0 < was } ?? true ? was : nil }
      try home.setNote("left", left.map(String.init))
      print("\(app.name): \(Home.label(home.app)) is in place; a running app offers a restart into it")
    default:
      throw Stop(why: "usage: run | check | install <app> <built .app> | back <app>", code: 64)
    }
    return 0
  } catch {
    let stop = error as? Stop ?? Stop(why: error.localizedDescription, code: 74)
    FileHandle.standardError.write(Data("mac-update: \(stop.why); nothing changed\n".utf8))
    return stop.code
  }
}

exit(await main())
