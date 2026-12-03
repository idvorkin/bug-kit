//  Spans for steps worth timing (stories 070–073), off until the app names a collector. Foundation only, for apps and
//  app extensions. Frames use `FrameSampler` instead, never a span each.

import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

public struct TracingConfig: Sendable {
  /// The full OTLP/HTTP traces address: https, or on Apple platforms http to this device. Anything else, or nil:
  /// tracing stays off.
  public var endpoint: URL?
  /// The Cockpit whose requests carry `traceparent`.
  public var cockpit: URL?
  public var service: StaticString
  /// The app's version. Left out if it doesn't look like one.
  public var version: String?

  public init(endpoint: URL?, cockpit: URL?, service: StaticString, version: String? = nil) {
    self.endpoint = endpoint
    self.cockpit = cockpit
    self.service = service
    self.version = version
  }

  var usableEndpoint: URL? {
    guard let endpoint, let host = endpoint.host, !host.isEmpty, endpoint.user == nil, endpoint.password == nil else {
      return nil
    }
    switch endpoint.scheme?.lowercased() {
    case "https": return endpoint
    #if !canImport(FoundationNetworking)
      case "http": return ["127.0.0.1", "localhost", "::1"].contains(host) ? endpoint : nil
    #endif
    default: return nil
    }
  }

  var safeVersion: String? {
    guard let version,
      version.range(of: #"\A[0-9]+(\.[0-9]+){0,3}( \([0-9]+\))?\z"#, options: .regularExpression) != nil
    else { return nil }
    return version
  }
}

public enum TraceKind: Int, Sendable {
  case step = 1
  case client = 3
}

struct SpanEvent: Sendable {
  let name: StaticString
  let nanos: UInt64
  let attributes: [(TraceKey, TraceValue)]
}

struct FinishedSpan: Sendable {
  let traceID: String
  let spanID: String
  let parentID: String?
  let name: StaticString
  let kind: TraceKind
  let start: UInt64
  let end: UInt64
  let attributes: [(TraceKey, TraceValue)]
  let events: [SpanEvent]
  let failed: Bool
}

/// The wall clock, moved along by a monotonic one that counts sleep, so a clock change never bends a duration.
struct TraceClock: Sendable {
  let wall: UInt64
  let mono: UInt64
  init() {
    wall = UInt64(Date().timeIntervalSince1970 * 1_000_000_000)
    mono = Self.elapsed
  }
  static var elapsed: UInt64 {
    #if canImport(Darwin)
      return clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)
    #else
      var time = timespec()
      clock_gettime(CLOCK_BOOTTIME, &time)
      return UInt64(time.tv_sec) * 1_000_000_000 + UInt64(time.tv_nsec)
    #endif
  }
  func unix(_ now: UInt64) -> UInt64 { now >= mono ? wall + (now - mono) : wall - min(wall, mono - now) }
  var now: UInt64 { unix(Self.elapsed) }
}

/// One step. With tracing off it does nothing. Ending it twice counts once.
public final class TraceSpan: @unchecked Sendable {
  let traceID: String
  let spanID: String
  private let parentID: String?
  private let name: StaticString
  private let kind: TraceKind
  private let start: UInt64
  private let clock: TraceClock?
  fileprivate let exporter: TraceExporter?
  private let lock = NSLock()
  private var attributes: [TraceKey: TraceValue] = [:]
  private var ended = false

  static let off = TraceSpan(name: "", kind: .step, parent: nil, exporter: nil)

  init(name: StaticString, kind: TraceKind, parent: TraceSpan?, exporter: TraceExporter?) {
    let parent = parent.flatMap { $0.exporter === exporter ? $0 : nil }
    self.name = name
    self.kind = kind
    self.exporter = exporter
    traceID = exporter == nil ? "" : parent?.traceID ?? TraceID.hex(bytes: 16)
    spanID = exporter == nil ? "" : TraceID.hex(bytes: 8)
    parentID = parent?.spanID
    clock = exporter.map { _ in TraceClock() }
    start = clock?.wall ?? 0
  }

  var isOn: Bool { exporter != nil }

  public func set(_ key: TraceKey, _ value: TraceValue) {
    guard isOn else { return }
    lock.lock()
    defer { lock.unlock() }
    if !ended { attributes[key] = value }
  }

  /// `failure` is a code written in the app's source, never an error's own text.
  public func end(failure: StaticString? = nil) {
    guard let exporter, let clock else { return }
    lock.lock()
    if ended {
      lock.unlock()
      return
    }
    ended = true
    if let failure { attributes[.errorType] = .word(failure) }
    let attributes = attributes.sorted { $0.key.rawValue < $1.key.rawValue }.map { ($0.key, $0.value) }
    lock.unlock()
    exporter.add(
      FinishedSpan(
        traceID: traceID, spanID: spanID, parentID: parentID, name: name, kind: kind, start: start,
        end: max(start, clock.now), attributes: attributes, events: [], failed: failure != nil))
  }

  var traceparent: String { "00-\(traceID)-\(spanID)-01" }
}

enum TraceID {
  static func hex(bytes: Int) -> String {
    var generator = SystemRandomNumberGenerator()
    var out = ""
    repeat {
      out = (0..<bytes).map { _ in
        let byte = UInt8.random(in: 0...255, using: &generator)
        return (byte < 16 ? "0" : "") + String(byte, radix: 16)
      }.joined()
    } while out.allSatisfy { $0 == "0" }  // all zeros is not a valid id
    return out
  }
}

/// Takes `traceparent` off a request that a redirect sends to another origin. Use it as the task's or the session's
/// delegate, on a foreground session, for every request prepared with `Tracing.propagate`.
public final class TraceRedirectDelegate: NSObject, URLSessionTaskDelegate {
  public override init() { super.init() }

  public func urlSession(
    _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
  ) {
    var request = request
    if !Tracing.sameOrigin(request.url, task.originalRequest?.url) {
      request.setValue(nil, forHTTPHeaderField: Tracing.header)
    }
    completionHandler(request)
  }
}

public final class Tracing: @unchecked Sendable {
  public static let shared = Tracing()
  @TaskLocal static var current: TraceSpan?

  static let header = "traceparent"
  private let lock = NSLock()
  private var exporter: TraceExporter?
  private var cockpit: URL?

  init() {}

  /// Call once at launch. Returns whether tracing is on.
  @discardableResult
  public func start(_ config: TracingConfig) -> Bool { start(config, transport: nil) }

  @discardableResult
  func start(
    _ config: TracingConfig, transport: TraceTransport?, delay: TimeInterval = 5, pause: TimeInterval = 60
  )
    -> Bool
  {
    let exporter = config.usableEndpoint.map {
      TraceExporter(
        endpoint: $0, service: config.service.text, version: config.safeVersion,
        transport: transport ?? URLSessionTransport(endpoint: $0), delay: delay, pause: pause)
    }
    lock.lock()
    self.exporter = exporter
    cockpit = config.cockpit
    lock.unlock()
    return exporter != nil
  }

  public var isOn: Bool { active != nil }

  var active: TraceExporter? {
    lock.lock()
    defer { lock.unlock() }
    return exporter
  }

  /// A step that the caller ends. Its parent is the enclosing `trace`, if any.
  public func span(_ name: StaticString, kind: TraceKind = .step) -> TraceSpan {
    guard let exporter = active else { return .off }
    return TraceSpan(name: name, kind: kind, parent: Self.current, exporter: exporter)
  }

  /// Times `body`. A thrown error marks the step failed, as "thrown" or, for a cancelled task or network call,
  /// "cancelled". The error's text never goes out.
  public func trace<T>(
    _ name: StaticString, kind: TraceKind = .step, isolation: isolated (any Actor)? = #isolation,
    _ body: (TraceSpan) async throws -> T
  ) async rethrows -> T {
    let span = span(name, kind: kind)
    do {
      let value = try await Self.$current.withValue(span) { try await body(span) }
      span.end()
      return value
    } catch {
      let cancelled = error is CancellationError || (error as? URLError)?.code == .cancelled
      span.end(failure: cancelled ? "cancelled" : "thrown")
      throw error
    }
  }

  /// Puts the step's `traceparent` on a request to the app's own Cockpit, and takes any off every other request.
  /// Send with `TraceRedirectDelegate` on a foreground session. Background sessions must not propagate.
  public func propagate(_ span: TraceSpan, in request: inout URLRequest) {
    lock.lock()
    let ours = span.isOn && span.exporter === exporter && Self.sameOrigin(request.url, cockpit)
    lock.unlock()
    request.setValue(ours ? span.traceparent : nil, forHTTPHeaderField: Self.header)
  }

  static func sameOrigin(_ a: URL?, _ b: URL?) -> Bool {
    func origin(_ url: URL?) -> (String, String, Int)? {
      guard let url, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
        let host = url.host?.lowercased(), !host.isEmpty
      else { return nil }
      return (scheme, host, url.port ?? (scheme == "https" ? 443 : 80))
    }
    guard let a = origin(a), let b = origin(b) else { return false }
    return a == b
  }

  /// Sends what waits now, as when the app goes to the background.
  public func flush() { active?.flush() }
}
