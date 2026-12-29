//  The build the Cockpit offers for one app (story 107; the Cockpit's builds contract, its story 701): which one, and
//  its package. Only a build that passed its full test round, or a hotfix, is ever taken.

import CryptoKit
import Foundation

/// One row of `/builds/index.json?platform=mac`.
struct Offer: Decodable {
  let name: String
  let bundleID: String
  let build: String?
  let url: String
  let size: Int?
  let sha256: String?
  let state: String?
  let channel: String?
  let dirty: Bool?

  enum CodingKeys: String, CodingKey {
    case name, build, url, size, sha256, state, channel, dirty
    case bundleID = "bundle_id"
  }

  var number: Int? { buildNumber(build) }
  var isHotfix: Bool { state == "hotfix" }
  var isTested: Bool { state == "released" }
}

struct Cockpit {
  let base: URL

  init(_ text: String) throws {
    guard let url = URL(string: text), let host = url.host, !host.isEmpty else {
      throw Stop(why: "\"cockpit\" is no address", code: 64)
    }
    let loopback = testing && url.scheme == "http" && host == "127.0.0.1"
    guard url.scheme == "https" || loopback else { throw Stop(why: "\"cockpit\" must start with https://", code: 64) }
    base = url
  }

  /// The newest build on offer that may be installed by itself. `untested`: a newer one that may not, for the log.
  func newest(_ bundleID: String, installed: Int) async throws -> (offer: Offer?, untested: Offer?, released: Bool) {
    struct Index: Decodable { let builds: [Offer] }
    var parts = URLComponents(url: base.appendingPathComponent("builds/index.json"), resolvingAgainstBaseURL: false)
    parts?.queryItems = [URLQueryItem(name: "bundle", value: bundleID), URLQueryItem(name: "platform", value: "mac")]
    guard let url = parts?.url else { throw Stop(why: "\"cockpit\" is no address", code: 64) }
    let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
    let (data, response) = try await answered { try await URLSession.shared.data(for: request, delegate: noRedirects) }
    try accept(response)
    guard let index = try? JSONDecoder().decode(Index.self, from: data) else {
      throw Stop(why: "the Cockpit's list of builds can't be read", code: 76)
    }
    let mine = index.builds
      .filter { $0.bundleID == bundleID && $0.channel == "main" && $0.dirty != true && $0.number != nil }
      .sorted { ($0.number ?? 0) > ($1.number ?? 0) }
    let offer = mine.first { $0.isTested || $0.isHotfix }
    let untested = mine.first { !$0.isTested && !$0.isHotfix }
    let released = mine.contains { $0.number == installed && $0.isTested }
    return (offer, (untested?.number ?? 0) > (offer?.number ?? 0) ? untested : nil, released)
  }

  /// The package in `folder`, checked against its checksum. One that is there already is not fetched again.
  func package(_ offer: Offer, in folder: URL) async throws -> URL {
    guard let sum = offer.sha256?.lowercased(), !sum.isEmpty else {
      throw Stop(why: "the Cockpit names no checksum for \(offer.name)")
    }
    guard let url = URL(string: offer.url, relativeTo: base)?.absoluteURL,
      url.scheme == base.scheme, url.host == base.host, url.port == base.port
    else { throw Stop(why: "\(offer.name) is not at the Cockpit's own address") }
    let kept = folder.appendingPathComponent("package.zip")
    if files.fileExists(atPath: kept.path) {
      if try Self.sha256(kept) == sum { return kept }
      try files.removeItem(at: kept)
    }
    let (file, response) = try await answered {
      try await URLSession.shared.download(for: URLRequest(url: url, timeoutInterval: 60), delegate: noRedirects)
    }
    defer { try? files.removeItem(at: file) }
    try accept(response)
    // Not a refusal of the build: what came may have been cut short, so the next pass fetches it again.
    guard try Self.sha256(file) == sum else {
      throw Stop(why: "\(offer.name) has another checksum than it should", code: 74)
    }
    try files.moveItem(at: file, to: kept)
    return kept
  }

  private func answered<T>(_ ask: () async throws -> T) async throws -> T {
    do { return try await ask() } catch {
      throw Stop(why: "the Cockpit can't be reached (\(error.localizedDescription))", code: 69)
    }
  }

  private func accept(_ response: URLResponse) throws {
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    guard status == 200 else { throw Stop(why: "the Cockpit answered \(status)", code: 69) }
  }

  private static func sha256(_ file: URL) throws -> String {
    let handle = try FileHandle(forReadingFrom: file)
    defer { try? handle.close() }
    var hash = SHA256()
    while let part = try handle.read(upToCount: 1 << 20), !part.isEmpty { hash.update(data: part) }
    return hash.finalize().map { String(format: "%02x", $0) }.joined()
  }
}

/// A package comes from the Cockpit's own address or not at all.
private final class NoRedirects: NSObject, URLSessionTaskDelegate {
  func urlSession(
    _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest
  ) async -> URLRequest? { nil }
}

private let noRedirects = NoRedirects()

/// The one app in a package, unpacked into `folder`. Its checksum matched, so a failure to unpack is taken for this
/// Mac's (a full disk): 74, because a 65 is remembered and the build would not be tried again.
func unpack(_ package: URL, into folder: URL) throws -> URL {
  try? files.removeItem(at: folder)
  try files.createDirectory(at: folder, withIntermediateDirectories: true)
  let ditto = Process()
  ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
  ditto.arguments = ["-x", "-k", package.path, folder.path]
  try ditto.run()
  ditto.waitUntilExit()
  guard ditto.terminationStatus == 0 else { throw Stop(why: "the package can't be unpacked", code: 74) }
  let apps = try files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
    .filter { $0.pathExtension == "app" && isRealFolder($0) }
  guard apps.count == 1, let app = apps.first else { throw Stop(why: "the package doesn't hold exactly one app") }
  return app
}
