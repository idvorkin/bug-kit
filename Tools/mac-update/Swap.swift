//  Checking a build and putting it in its place in Applications (story 107; from Context Grabber's MacSwap, its stories
//  8008 to 8015). macOS lets a program change an installed app when both are the same team's (NSUpdateSecurityPolicy), so
//  this program is signed by the team and needs no right to change every app on the Mac.

import CoreServices
import Darwin
import Foundation
import Security

/// Why nothing was changed.
struct Stop: Error {
  let why: String
  var code: Int32 = 65
}

let files = FileManager.default
let environment = ProcessInfo.processInfo.environment

#if UPDATE_TEST
  let testing = true
#else
  let testing = false
#endif

struct Signed {
  let team: String?
  let entitlements: NSDictionary
}

private func information(_ code: SecStaticCode, _ name: String) throws -> Signed {
  var info: CFDictionary?
  let flags = SecCSFlags(rawValue: kSecCSSigningInformation | kSecCSRequirementInformation)
  guard SecCodeCopySigningInformation(code, flags, &info) == errSecSuccess, let info = info as? [String: Any] else {
    throw Stop(why: "the signature of \(name) can't be read")
  }
  return Signed(
    team: info[kSecCodeInfoTeamIdentifier as String] as? String,
    entitlements: info[kSecCodeInfoEntitlementsDict as String] as? NSDictionary ?? [:])
}

/// This program's own team: the only one whose apps it moves. A test build has none, and takes the one it is told.
func myTeam() throws -> String? {
  if testing { return environment["UPDATE_TEAM"] }
  var me: SecCode?
  var code: SecStaticCode?
  guard SecCodeCopySelf([], &me) == errSecSuccess, let me, SecCodeCopyStaticCode(me, [], &code) == errSecSuccess,
    let code
  else { throw Stop(why: "this program's own signature can't be read", code: 74) }
  guard let team = try information(code, "this program").team else {
    throw Stop(why: "this program isn't signed by a team", code: 74)
  }
  return team
}

/// The bundle's identity once its signature is checked in full: every file, nested code and architecture.
func signed(_ url: URL, _ name: String, bundleID: String, team: String?) throws -> Signed {
  var code: SecStaticCode?
  guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code else {
    throw Stop(why: "\(name) is no signed app")
  }
  func check(_ rule: String?, _ otherwise: String) throws {
    var requirement: SecRequirement?
    if let rule, SecRequirementCreateWithString(rule as CFString, [], &requirement) != errSecSuccess {
      throw Stop(why: "the signature rule can't be read")
    }
    let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
    var error: Unmanaged<CFError>?
    let status = SecStaticCodeCheckValidityWithErrors(code, flags, requirement, &error)
    let why = error?.takeRetainedValue().localizedDescription ?? ""
    guard status == errSecSuccess else { throw Stop(why: "\(name) \(otherwise) (\(status) \(why))") }
  }
  try check(nil, "has no valid signature")
  try check("identifier \"\(bundleID)\"", "is not \(bundleID)")
  if let team {
    try check(
      "anchor apple generic and certificate leaf[subject.OU] = \"\(team)\"", "is not signed by this program's team")
  }
  return try information(code, name)
}

func isRealFolder(_ url: URL) -> Bool {
  var info = stat()
  return lstat(url.path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFDIR
}

private func rename(_ from: URL, _ to: URL, _ flags: Int32) throws {
  guard renamex_np(from.path, to.path, UInt32(flags)) == 0 else {
    let code = errno
    throw Stop(
      why: "macOS refused to move \(from.lastPathComponent) (\(String(cString: strerror(code))))"
        + (code == EPERM ? "; App Management" : ""),
      code: code == EPERM ? 77 : 74)
  }
}

func runningPIDs() throws -> ArraySlice<pid_t> {
  let estimate = proc_listallpids(nil, 0)
  guard estimate > 0 else { throw CocoaError(.featureUnsupported) }
  var pids = [pid_t](repeating: 0, count: Int(estimate) + 256)
  let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
  guard count > 0, count < pids.count else { throw CocoaError(.featureUnsupported) }
  return pids.prefix(Int(count))
}

/// The program a process runs, where that file is now; nil for a process that is gone.
private func program(_ pid: pid_t) -> String? {
  var path = [CChar](repeating: 0, count: 4096)
  return proc_pidpath(pid, &path, UInt32(path.count)) > 0 ? String(cString: path) : nil
}

/// Where each running copy's bundle is now: the kernel follows the files through a swap.
private func runningApps() throws -> Set<String> {
  if testing { return Set((environment["UPDATE_RUNNING"] ?? "").split(separator: ":").map(String.init)) }
  var apps: Set<String> = []
  for pid in try runningPIDs() {
    guard let file = program(pid) else { continue }
    if let inside = file.range(of: "/Contents/MacOS/") { apps.insert(String(file[..<inside.lowerBound])) }
  }
  return apps
}

/// A build number that says something about age: not Xcode's placeholder 1.
func buildNumber(_ text: String?) -> Int? { text.flatMap(Int.init).flatMap { $0 > 1 ? $0 : nil } }

/// One app's place in Applications, and the shelf with its last version.
struct Home {
  let bundleID: String
  let app: URL
  let shelf: URL
  // No .app ending, so macOS doesn't offer them as apps.
  private var staged: URL { shelf.appendingPathComponent("staged") }
  var next: URL { shelf.appendingPathComponent("next") }
  var previous: URL { shelf.appendingPathComponent("previous") }
  private let aside = "running-"

  init(bundleID: String, app: URL, shelves: URL) {
    self.bundleID = bundleID
    self.app = app
    shelf = shelves.appendingPathComponent(bundleID)
  }

  var isInstalled: Bool { isRealFolder(app) }

  /// The processes that run from the app's place, or from the shelf, where an older copy stays until it restarts.
  func copies() throws -> [pid_t] {
    // The kernel says /private/var where a URL may say /var, so both sides are made standard.
    let places = [app, shelf].map { $0.standardizedFileURL.path + "/" }
    return try runningPIDs().filter { pid in
      guard let file = program(pid) else { return false }
      return places.contains(where: URL(fileURLWithPath: file).standardizedFileURL.path.hasPrefix)
    }
  }

  static func info(_ app: URL) -> [String: Any] {
    NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")) as? [String: Any] ?? [:]
  }

  static func number(_ app: URL) -> Int? { buildNumber(info(app)["CFBundleVersion"] as? String) }

  static func label(_ app: URL) -> String { "build \(info(app)["CFBundleVersion"] as? String ?? "unknown")" }

  private static func identity(_ app: URL) -> [String] {
    let info = info(app)
    return ["BugKitCommit", "GitSha", "BUGKIT_COMMIT", "CFBundleVersion"].map { info[$0] as? String ?? "" }
  }

  /// One at a time per app; the lock goes with the process.
  func lock() throws {
    try files.createDirectory(at: shelf, withIntermediateDirectories: true)
    let lock = open(shelf.appendingPathComponent("lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
    guard lock >= 0, flock(lock, LOCK_EX | LOCK_NB) == 0 else {
      throw Stop(why: "another update of it is running", code: 75)
    }
    // Something that is no folder (a link to a build folder, a file) is not ours to move.
    if !isInstalled, (try? files.attributesOfItem(atPath: app.path)) != nil {
      throw Stop(why: "\(app.path) is no app folder")
    }
  }

  /// One small fact kept beside the versions.
  func note(_ name: String) -> String? {
    (try? String(contentsOf: shelf.appendingPathComponent(name), encoding: .utf8))
      .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
  }

  func setNote(_ name: String, _ text: String?) throws {
    let url = shelf.appendingPathComponent(name)
    if let text { return try text.write(to: url, atomically: true, encoding: .utf8) }
    if files.fileExists(atPath: url.path) { try files.removeItem(at: url) }
  }

  /// A valid build of this team and this app, with the installed one's entitlements.
  private func check(_ candidate: URL, _ name: String) throws {
    let team = try myTeam()
    let new = try signed(candidate, name, bundleID: bundleID, team: team)
    guard isInstalled else { return }
    let old: Signed
    do { old = try signed(app, "the installed app", bundleID: bundleID, team: team) } catch let stop as Stop {
      throw Stop(why: stop.why, code: 74)  // not the package's fault, so not remembered against it
    }
    guard new.team == old.team else { throw Stop(why: "\(name) is another team's") }
    guard new.entitlements == old.entitlements else {
      throw Stop(why: "\(name) has other entitlements than the installed app")
    }
  }

  /// Deletes a version nobody needs; one an old process still runs from is set aside until a later install.
  private func discard(_ url: URL) throws {
    guard isRealFolder(url) else { return }
    if try runningApps().contains(url.path) {
      try files.moveItem(at: url, to: shelf.appendingPathComponent(aside + UUID().uuidString))
    } else {
      try files.removeItem(at: url)
    }
  }

  private func recover() throws {
    try discard(staged)
    guard isRealFolder(next) else { return }
    guard let old = Self.number(next), let installed = Self.number(app), old < installed,
      (try? check(next, "the kept version")) != nil
    else { return try discard(next) }
    try discard(previous)
    try files.moveItem(at: next, to: previous)
  }

  /// Puts a copy of `built` in place whole and keeps the version that was there. `verify` sees the copy, so what is
  /// checked is what is installed. `lastLook` can still stop it: nothing comes between it and the swap.
  func install(
    _ built: URL, untested: Bool, verify: (URL) throws -> Void = { _ in }, lastLook: () throws -> Void = {}
  ) throws {
    guard isRealFolder(built) else { throw Stop(why: "there is no app at \(built.path)", code: 66) }
    do {
      try recover()
      try files.copyItem(at: built, to: staged)
    } catch {
      throw Stop(why: "the build can't be copied to \(shelf.path): \(error.localizedDescription)", code: 74)
    }
    do {
      try check(staged, "the build")
      guard MacUntestedMark.set(untested, on: staged) else {
        throw Stop(why: "the build can't be marked as not fully tested", code: 74)
      }
      try verify(staged)
      try rename(staged, next, RENAME_EXCL)
      try swap(lastLook)
    } catch {
      try? discard(staged)
      try? discard(next)
      throw error
    }
    register()
  }

  private func swap(_ lastLook: () throws -> Void) throws {
    guard isInstalled else { return try rename(next, app, RENAME_EXCL) }
    let again = Self.identity(next) == Self.identity(app)
    try lastLook()
    try rename(next, app, RENAME_SWAP)
    // `next` is now the version that was installed: it becomes the kept one, unless it is this same build and one is
    // kept already.
    do {
      let running = try runningApps()
      for old in try files.contentsOfDirectory(atPath: shelf.path) where old.hasPrefix(aside) {
        let url = shelf.appendingPathComponent(old)
        if !running.contains(url.path) { try files.removeItem(at: url) }
      }
      if again, isRealFolder(previous) {
        try discard(next)
      } else {
        try discard(previous)
        try files.moveItem(at: next, to: previous)
      }
    } catch {
      print("mac-update: installed, but the kept versions couldn't be put in order: \(error.localizedDescription)")
    }
  }

  /// The kept version in place, and the one that was there kept; again returns to it.
  func back() throws {
    try recover()
    guard isRealFolder(previous), isInstalled else {
      throw Stop(why: "there is no kept version to go back to", code: 66)
    }
    try check(previous, "the kept version")
    try rename(previous, app, RENAME_SWAP)
    register()
  }

  /// A Catalyst app relaunched before macOS has read the new bundle is killed at its launch.
  private func register() {
    if testing { return }
    let status = LSRegisterURL(app as CFURL, true)
    if status != noErr { print("mac-update: in place, but macOS didn't register \(app.path) (\(status))") }
  }
}
