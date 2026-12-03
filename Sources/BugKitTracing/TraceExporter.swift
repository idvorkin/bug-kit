//  The background sender: a bounded queue, batches, and no retries (story 071).

import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

protocol TraceTransport: Sendable {
  func send(_ request: URLRequest, done: @escaping @Sendable (Bool) -> Void)
}

/// No cookies, no cache, no stored credentials, and no redirects: a batch goes to the collector or nowhere.
final class URLSessionTransport: NSObject, TraceTransport, URLSessionTaskDelegate, @unchecked Sendable {
  private lazy var session: URLSession = {
    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForRequest = 5
    config.timeoutIntervalForResource = 10
    config.httpCookieStorage = nil
    config.httpShouldSetCookies = false
    config.urlCache = nil
    config.urlCredentialStorage = nil
    return URLSession(configuration: config, delegate: self, delegateQueue: nil)
  }()

  func send(_ request: URLRequest, done: @escaping @Sendable (Bool) -> Void) {
    session.dataTask(with: request) { _, response, _ in
      done((200..<300).contains((response as? HTTPURLResponse)?.statusCode ?? 0))
    }.resume()
  }

  func urlSession(
    _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
  ) { completionHandler(nil) }
}

final class TraceExporter: @unchecked Sendable {
  static let capacity = 512
  static let batch = 128

  let queue = DispatchQueue(label: "bugkit.tracing", qos: .utility)
  private let endpoint: URL
  private let service: String
  private let version: String?
  private let transport: TraceTransport
  private let delay: TimeInterval
  private let pause: TimeInterval
  private let lock = NSLock()
  private var waiting: [FinishedSpan] = []
  private var dropped = 0
  private var scheduled = false
  private var sending = false
  private var pausedUntil: UInt64 = 0

  init(
    endpoint: URL, service: String, version: String?, transport: TraceTransport, delay: TimeInterval,
    pause: TimeInterval
  ) {
    self.endpoint = endpoint
    self.service = service
    self.version = version
    self.transport = transport
    self.delay = delay
    self.pause = pause
  }

  func add(_ span: FinishedSpan) {
    lock.lock()
    defer { lock.unlock() }
    guard DispatchTime.now().uptimeNanoseconds >= pausedUntil, waiting.count < Self.capacity else {
      dropped += 1
      return
    }
    waiting.append(span)
    schedule()
  }

  func flush() { queue.async { [weak self] in self?.send() } }

  var counts: (waiting: Int, dropped: Int) {
    lock.lock()
    defer { lock.unlock() }
    return (waiting.count, dropped)
  }

  /// Under the lock. Nothing runs while nothing waits.
  private func schedule() {
    guard !scheduled, !sending, !waiting.isEmpty else { return }
    scheduled = true
    queue.asyncAfter(deadline: .now() + delay) { [weak self] in self?.send() }
  }

  private func send() {
    lock.lock()
    scheduled = false
    guard !sending, !waiting.isEmpty else {
      lock.unlock()
      return
    }
    let spans = Array(waiting.prefix(Self.batch))
    waiting.removeFirst(spans.count)
    let lost = dropped
    sending = true
    lock.unlock()

    var request = URLRequest(url: endpoint)
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = OTLP.body(spans, service: service, version: version, dropped: lost)
    guard request.httpBody != nil else { return finished(false, spans.count, lost) }
    transport.send(request) { [weak self] ok in self?.finished(ok, spans.count, lost) }
  }

  private func finished(_ ok: Bool, _ count: Int, _ reported: Int) {
    lock.lock()
    defer { lock.unlock() }
    sending = false
    if ok {
      dropped -= reported
      schedule()
    } else {
      dropped += count + waiting.count
      waiting.removeAll()
      pausedUntil = DispatchTime.now().uptimeNanoseconds + UInt64(pause * 1_000_000_000)
    }
  }
}

enum OTLP {
  static func body(_ spans: [FinishedSpan], service: String, version: String?, dropped: Int) -> Data? {
    var resource: [[String: Any]] = [["key": "service.name", "value": ["stringValue": service]]]
    if let version { resource.append(["key": "service.version", "value": ["stringValue": version]]) }
    if dropped > 0 { resource += attributes([(.spansDropped, .int(dropped))]) }
    let scope: [String: Any] = ["scope": ["name": "bugkit"], "spans": spans.map { span($0) }]
    let one: [String: Any] = ["resource": ["attributes": resource], "scopeSpans": [scope]]
    let json: [String: Any] = ["resourceSpans": [one]]
    return try? JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])
  }

  static func attributes(_ list: [(TraceKey, TraceValue)]) -> [[String: Any]] {
    list.compactMap { key, value in value.json.map { ["key": key.rawValue, "value": $0] } }
  }

  private static func span(_ s: FinishedSpan) -> [String: Any] {
    var out: [String: Any] = [
      "traceId": s.traceID, "spanId": s.spanID, "name": s.name.text, "kind": s.kind.rawValue,
      "startTimeUnixNano": String(s.start), "endTimeUnixNano": String(s.end),
      "attributes": attributes(s.attributes),
    ]
    if s.failed { out["status"] = ["code": 2] }
    if let parent = s.parentID { out["parentSpanId"] = parent }
    if !s.events.isEmpty {
      out["events"] = s.events.map { event -> [String: Any] in
        [
          "name": event.name.text, "timeUnixNano": String(event.nanos),
          "attributes": attributes(event.attributes),
        ]
      }
    }
    return out
  }
}
