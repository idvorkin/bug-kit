//  CockpitClient (S6, stories 060–064): the one place an app sends to the Cockpit. It owns the Cockpit's address, the
//  app's key (when it has one) and an outbox: a send that cannot go now waits on disk and goes out later, in order.
//  A repeat carries the same idempotency key, which a Cockpit POST honours for 24 hours. It is also the one place that decides what the Cockpit's answer means for a send. Foundation only, so
//  it builds in an app extension and on Linux; the key and the bodies never reach a log, an error or a description.

import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// One send to the Cockpit: what to send and its own idempotency key, kept until the Cockpit has answered for it.
public struct CockpitSend: Codable, Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible,
  CustomReflectable
{
  /// The idempotency key: a random UUID made once, sent with every attempt, so a Cockpit POST
  /// replays its first answer to a repeat within 24 hours. It belongs to this body: a changed send gets a new key (`CockpitClient.replace`), because the Cockpit
  /// answers a reused key with the first body's answer. Random, never derived: behind the Tailscale front door every
  /// device can look like one address.
  public let id: String
  public let method: String
  /// The path under the Cockpit's address, as "workout" or "events".
  public let path: String
  public let contentType: String
  public let body: Data
  public let createdAt: Date

  public init(
    method: String = "POST", path: String, contentType: String = "application/json", body: Data,
    createdAt: Date = Date()
  ) {
    self.init(
      id: UUID().uuidString, method: method, path: path, contentType: contentType, body: body, createdAt: createdAt)
  }

  init(
    id: String, method: String = "POST", path: String, contentType: String = "application/json", body: Data,
    createdAt: Date = Date()
  ) {
    self.id = id
    self.method = method
    self.path = path
    self.contentType = contentType
    self.body = body
    self.createdAt = createdAt
  }

  /// Never the body: it is the person's data.
  public var description: String { "CockpitSend(\(id), \(method) /\(path), \(body.count) bytes)" }
  public var debugDescription: String { description }
  public var customMirror: Mirror {
    Mirror(self, children: ["id": id, "method": method, "path": path, "bytes": body.count], displayStyle: .struct)
  }

  func sameContent(as other: CockpitSend) -> Bool {
    method == other.method && path == other.path && contentType == other.contentType && body == other.body
  }

  func withNewKey() -> CockpitSend {
    CockpitSend(method: method, path: path, contentType: contentType, body: body, createdAt: createdAt)
  }
}

/// Where the outbox lives between launches.
public protocol CockpitOutboxStore: Sendable {
  /// Empty only when nothing was ever kept; throws when what is kept can't be read.
  func load() throws -> [CockpitSend]
  func save(_ sends: [CockpitSend]) throws
}

/// The outbox in memory: for tests and for sends that need not survive a quit.
public final class MemoryCockpitOutboxStore: CockpitOutboxStore, @unchecked Sendable {
  private let lock = NSLock()
  private var sends: [CockpitSend]

  public init(_ sends: [CockpitSend] = []) { self.sends = sends }
  public func load() -> [CockpitSend] {
    lock.lock()
    defer { lock.unlock() }
    return sends
  }

  public func save(_ sends: [CockpitSend]) throws {
    lock.lock()
    defer { lock.unlock() }
    self.sends = sends
  }
}

public enum CockpitOutboxError: Error, Equatable, Sendable {
  /// The file was not an outbox: it is kept under this name beside the outbox, which starts empty.
  case corrupt(movedTo: String)
}

/// The outbox as one JSON file, written atomically, so a quit or a crash keeps every send. One client in one process
/// per file.
public final class FileCockpitOutboxStore: CockpitOutboxStore, @unchecked Sendable {
  private let url: URL
  private let lock = NSLock()

  public init(url: URL) { self.url = url }

  public func load() throws -> [CockpitSend] {
    lock.lock()
    defer { lock.unlock() }
    let data: Data
    do {
      data = try Data(contentsOf: url)
    } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
      return []
    }
    do {
      return try JSONDecoder().decode([CockpitSend].self, from: data)
    } catch {
      let aside = url.appendingPathExtension("corrupt-\(UUID().uuidString)")
      try FileManager.default.moveItem(at: url, to: aside)
      throw CockpitOutboxError.corrupt(movedTo: aside.lastPathComponent)
    }
  }

  public func save(_ sends: [CockpitSend]) throws {
    lock.lock()
    defer { lock.unlock() }
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try JSONEncoder().encode(sends).write(to: url, options: .atomic)
  }
}

/// Why a flush stopped with sends still waiting.
public enum CockpitStop: Equatable, Sendable {
  /// No answer: no network, the Cockpit is down, or the request timed out. A fixed reason, never a body.
  case offline
  /// 401 or 403: the key was refused. Nothing is sent until the app has another key.
  case needsPairing(status: Int)
  /// 409, 429 or 503, or a hold not over yet: nothing is sent before `until`.
  case busy(until: Date)
  /// Any other answer, as a 404 (the Cockpit does not take this yet), a redirect or a 500: held for the default time.
  case notTaken(status: Int, until: Date)
  /// The Cockpit's address is not https: the key and the bodies would cross the network in the clear.
  case notHTTPS
  /// The outbox could not be read or saved on this device.
  case outboxUnavailable

  /// The words an app shows.
  public var message: String {
    switch self {
    case .offline: return "Can't reach the Cockpit. It will be sent when the Cockpit is back."
    case .needsPairing: return "The Cockpit no longer accepts this app's key. Pair it again; waiting sends are kept."
    case .busy: return "The Cockpit is busy. Waiting sends go out shortly."
    case .notTaken(let status, _): return "The Cockpit didn't take this (HTTP \(status)). It will try again later."
    case .notHTTPS: return "The Cockpit's address must start with https://. Check it; waiting sends are kept."
    case .outboxUnavailable: return "This device couldn't read or save the waiting sends. It will try again later."
    }
  }
}

/// What one flush did.
public struct CockpitFlushReport: Equatable, Sendable {
  public var delivered: [String] = []
  /// Sends the Cockpit can never take (400/413/415/422): removed, by id and status.
  public var dropped: [CockpitDropped] = []
  public var waiting: Int = 0
  public var stopped: CockpitStop?

  public init() {}
}

public struct CockpitDropped: Equatable, Sendable {
  public var id: String
  public var path: String
  public var status: Int
}

/// The shared Cockpit sender. One per app (or per Cockpit address); safe from any task.
public actor CockpitClient {
  public typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)
  /// The app's key, read at each flush so a new pairing takes effect at the next one; nil for a tailnet app with none.
  public typealias KeyProvider = @Sendable () async -> String?
  /// One line per send: method, path, status, milliseconds, id. Never the key or a body.
  public typealias Log = @Sendable (String) -> Void

  public nonisolated let base: URL
  private let key: KeyProvider
  private let store: CockpitOutboxStore
  private let transport: Transport
  private let now: @Sendable () -> Date
  private let log: Log
  private let defaultHold: TimeInterval
  /// nil until the store has been read: nothing is saved over an outbox that was never read.
  private var loaded: [CockpitSend]?
  private var flushing: Task<CockpitFlushReport, Never>?
  private var heldUntil: Date?
  /// The key the Cockpit refused, compared with the provider's next one; never logged or described.
  private var refusedKey: String??
  private var refusedStatus = 401

  public init(
    base: URL, key: @escaping KeyProvider, store: CockpitOutboxStore,
    transport: @escaping Transport = CockpitClient.urlSessionTransport,
    now: @escaping @Sendable () -> Date = Date.init, log: @escaping Log = { _ in }, defaultHold: TimeInterval = 30
  ) {
    self.base = base
    self.key = key
    self.store = store
    self.transport = transport
    self.now = now
    self.log = log
    self.defaultHold = defaultHold
  }

  /// How many sends wait.
  public var waiting: Int { get throws { try sends().count } }

  private func sends() throws -> [CockpitSend] {
    if let loaded { return loaded }
    let sends = try store.load()
    loaded = sends
    return sends
  }

  private func save(_ sends: [CockpitSend]) throws {
    try store.save(sends)
    loaded = sends
  }

  /// Queues a send and keeps it on disk before anything goes out; `flush()` sends it. The same send queued twice is
  /// kept once; a different send under a key already waiting gets a key of its own, so no key covers two bodies.
  @discardableResult
  public func enqueue(_ send: CockpitSend) throws -> CockpitSend {
    let waiting = try sends()
    if let same = waiting.first(where: { $0.id == send.id }) {
      if same.sameContent(as: send) { return same }
      let renewed = send.withNewKey()
      try save(waiting + [renewed])
      return renewed
    }
    try save(waiting + [send])
    return send
  }

  /// Replaces a waiting send's body in its place in the queue, under a new key (the old key named the old body).
  /// A flush that is running ends first; the same body keeps its key. Returns nil when the send is no longer waiting:
  /// it was delivered or dropped, and queuing the new body then makes a second send. If an earlier attempt's answer was
  /// lost, the Cockpit may already have the old body, and the new one lands beside it.
  @discardableResult
  public func replace(_ id: String, json: Data) async throws -> CockpitSend? {
    while let flushing { _ = await flushing.value }
    var waiting = try sends()
    guard let index = waiting.firstIndex(where: { $0.id == id }) else { return nil }
    let old = waiting[index]
    if old.body == json { return old }
    let renewed = CockpitSend(
      method: old.method, path: old.path, contentType: old.contentType, body: json, createdAt: old.createdAt)
    waiting[index] = renewed
    try save(waiting)
    return renewed
  }

  /// Queues a JSON body for `path` and returns the send (its id is the idempotency key).
  @discardableResult
  public func enqueue(path: String, json: Data, method: String = "POST") throws -> CockpitSend {
    try enqueue(CockpitSend(method: method, path: path, body: json, createdAt: now()))
  }

  /// Sends what waits, oldest first, stopping at the first send that can't go now; that one and the rest stay queued.
  /// One flush runs at a time: a call made while one runs waits for it and gets its report.
  public func flush() async -> CockpitFlushReport {
    if let flushing { return await flushing.value }
    let task = Task {
      defer { flushing = nil }
      var report = await drain()
      report.waiting = loaded?.count ?? 0
      return report
    }
    flushing = task
    return await task.value
  }

  private func drain() async -> CockpitFlushReport {
    var report = CockpitFlushReport()
    do {
      try save(sends())
    } catch {
      log("cockpit outbox unavailable")
      report.stopped = .outboxUnavailable
      return report
    }
    guard base.scheme?.lowercased() == "https" else {
      report.stopped = .notHTTPS
      return report
    }
    if let until = heldUntil, now() < until {
      report.stopped = .busy(until: until)
      return report
    }
    heldUntil = nil
    let current = await key()
    if let refused = refusedKey {
      if refused == current {
        report.stopped = .needsPairing(status: refusedStatus)
        return report
      }
      refusedKey = nil
    }
    while let send = loaded?.first {
      let started = now()
      let status: Int?
      let retryAfter: String?
      let replay: Bool
      do {
        let (_, response) = try await transport(Self.request(for: send, base: base, key: current))
        let http = response as? HTTPURLResponse
        status = http?.statusCode
        retryAfter = http?.value(forHTTPHeaderField: "Retry-After")
        replay = http?.value(forHTTPHeaderField: "Idempotent-Replay")?.lowercased() == "true"
      } catch {
        status = nil
        retryAfter = nil
        replay = false
      }
      let ms = Int((now().timeIntervalSince(started) * 1000).rounded())
      let answer = status.map(String.init) ?? "no-answer"
      let isReplay = replay && Self.outcome(status: status) == .delivered
      log("cockpit send \(send.method) /\(send.path) \(answer)\(isReplay ? " replay" : "") \(ms)ms id=\(send.id)")
      switch Self.outcome(status: status) {
      case .delivered:
        report.stopped = remove(send)
        report.delivered.append(send.id)
      case .drop:
        report.stopped = remove(send)
        report.dropped.append(CockpitDropped(id: send.id, path: send.path, status: status ?? 0))
      case .offline:
        report.stopped = .offline
      case .needsPairing:
        refusedKey = .some(current)
        refusedStatus = status ?? 401
        report.stopped = .needsPairing(status: status ?? 401)
      case .busy:
        let until = Self.retryDate(retryAfter, now: now()) ?? now().addingTimeInterval(defaultHold)
        heldUntil = until
        report.stopped = .busy(until: until)
      case .notTaken:
        let until = now().addingTimeInterval(defaultHold)
        heldUntil = until
        report.stopped = .notTaken(status: status ?? 0, until: until)
      }
      if report.stopped != nil { break }
    }
    return report
  }

  /// The send is done with even when the save fails; the next flush saves again before it sends anything.
  private func remove(_ send: CockpitSend) -> CockpitStop? {
    loaded?.removeAll { $0.id == send.id }
    do {
      try store.save(loaded ?? [])
      return nil
    } catch {
      log("cockpit outbox unavailable")
      return .outboxUnavailable
    }
  }

  // MARK: - The rules, testable on their own

  enum Outcome: Equatable { case delivered, drop, offline, needsPairing, busy, notTaken }

  /// What an answer means for a send. A 2xx replay (`Idempotent-Replay: true`) is the first answer to this key, so it
  /// is delivered too. 409 is the same key still running on the Cockpit: keep the send and back off, the answer
  /// will be replayed or the key released.
  static func outcome(status: Int?) -> Outcome {
    guard let status else { return .offline }
    switch status {
    case 200..<300: return .delivered
    case 409: return .busy
    case 400, 413, 415, 422: return .drop
    case 401, 403: return .needsPairing
    case 429, 503: return .busy
    default: return .notTaken
    }
  }

  /// Retry-After as seconds or an HTTP date.
  static func retryDate(_ value: String?, now: Date) -> Date? {
    guard let value = value?.trimmingCharacters(in: .whitespaces), !value.isEmpty else { return nil }
    if let seconds = TimeInterval(value) { return now.addingTimeInterval(max(0, seconds)) }
    let format = DateFormatter()
    format.locale = Locale(identifier: "en_US_POSIX")
    format.timeZone = TimeZone(identifier: "GMT")
    format.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
    return format.date(from: value)
  }

  /// The request for a send: Origin always, the key as Bearer when there is one, the idempotency key always.
  static func request(for send: CockpitSend, base: URL, key: String?) -> URLRequest {
    var request = URLRequest(url: base.appendingPathComponent(send.path), timeoutInterval: 15)
    request.httpMethod = send.method
    request.httpBody = send.body
    request.setValue(send.contentType, forHTTPHeaderField: "Content-Type")
    request.setValue(origin(of: base), forHTTPHeaderField: "Origin")
    request.setValue(send.id, forHTTPHeaderField: "Idempotency-Key")
    if let key, !key.isEmpty { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
    return request
  }

  /// "https://host[:port]" of the Cockpit's address, as the Cockpit checks it.
  public static func origin(of url: URL) -> String {
    var parts = URLComponents()
    parts.scheme = url.scheme
    parts.host = url.host
    parts.port = url.port
    return parts.string ?? ""
  }

  /// Follows no redirect: a 3xx is the Cockpit's answer, and the key and body go to its address only.
  public static let urlSessionTransport: Transport = urlSessionTransport(.shared)

  static func urlSessionTransport(_ session: URLSession) -> Transport {
    { try await session.data(for: $0, delegate: NoRedirects()) }
  }
}

private final class NoRedirects: NSObject, URLSessionTaskDelegate, Sendable {
  func urlSession(
    _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
  ) {
    completionHandler(nil)
  }
}
