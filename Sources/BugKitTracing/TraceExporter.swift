//  The background sender: a bounded queue, batches, and no retries (story 071).

import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

protocol TraceTransport: Sendable {
  /// `done` gets how many spans the collector refused, or nil when the batch failed.
  func send(_ request: URLRequest, done: @escaping @Sendable (Int?) -> Void)
}

/// No cookies, no cache, no stored credentials, and no redirects: a batch goes to the collector or nowhere.
final class URLSessionTransport: NSObject, TraceTransport, URLSessionDataDelegate, @unchecked Sendable {
  static let answerLimit = 65_536
  private struct Answer {
    let done: @Sendable (Int?) -> Void
    var body = Data()
    var tooLong = false
  }
  private let direct: Bool
  private let lock = NSLock()
  private var answers: [Int: Answer] = [:]
  private lazy var session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)

  init(endpoint: URL) { direct = endpoint.scheme?.lowercased() == "http" }

  var configuration: URLSessionConfiguration {
    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForRequest = 5
    config.timeoutIntervalForResource = 10
    config.httpCookieStorage = nil
    config.httpShouldSetCookies = false
    config.urlCache = nil
    config.urlCredentialStorage = nil
    if direct { config.connectionProxyDictionary = [:] }
    return config
  }

  func send(_ request: URLRequest, done: @escaping @Sendable (Int?) -> Void) {
    let task = session.dataTask(with: request)
    lock.lock()
    answers[task.taskIdentifier] = Answer(done: done)
    lock.unlock()
    task.resume()
  }

  func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
    lock.lock()
    defer { lock.unlock() }
    guard var answer = answers.removeValue(forKey: dataTask.taskIdentifier) else { return }
    if !answer.tooLong {
      answer.tooLong = answer.body.count + data.count > Self.answerLimit
      if answer.tooLong { dataTask.cancel() } else { answer.body.append(data) }
    }
    answers[dataTask.taskIdentifier] = answer
  }

  func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
    lock.lock()
    let answer = answers.removeValue(forKey: task.taskIdentifier)
    lock.unlock()
    guard let answer else { return }
    let ok = error == nil && !answer.tooLong && (task.response as? HTTPURLResponse)?.statusCode == 200
    answer.done(ok ? OTLP.rejected(answer.body) : nil)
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
  private var waiting: [(span: FinishedSpan, due: DispatchTime)] = []
  private var urgent = 0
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
    waiting.append((span, .now() + delay))
    schedule()
  }

  func flush() {
    lock.lock()
    urgent = waiting.count
    lock.unlock()
    queue.async { [weak self] in self?.send() }
  }

  var counts: (waiting: Int, dropped: Int) {
    lock.lock()
    defer { lock.unlock() }
    return (waiting.count, dropped)
  }

  /// Under the lock. Nothing runs while nothing waits.
  private func schedule() {
    guard !scheduled, !sending, let first = waiting.first else { return }
    scheduled = true
    queue.asyncAfter(deadline: first.due) { [weak self] in self?.timerFired() }
  }

  private func timerFired() {
    lock.lock()
    scheduled = false
    lock.unlock()
    send()
  }

  private func send() {
    lock.lock()
    guard !sending, let first = waiting.first, urgent > 0 || first.due <= .now() else {
      schedule()
      lock.unlock()
      return
    }
    let spans = waiting.prefix(Self.batch).map(\.span)
    waiting.removeFirst(spans.count)
    urgent = max(0, urgent - spans.count)
    let lost = dropped
    sending = true
    lock.unlock()

    var request = URLRequest(url: endpoint)
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = OTLP.body(spans, service: service, version: version, dropped: lost)
    guard request.httpBody != nil else { return finished(nil, spans.count, lost) }
    transport.send(request) { [weak self] rejected in self?.finished(rejected, spans.count, lost) }
  }

  private func finished(_ rejected: Int?, _ count: Int, _ reported: Int) {
    lock.lock()
    defer { lock.unlock() }
    sending = false
    if let rejected {
      dropped += min(max(0, rejected), count) - reported
      queue.async { [weak self] in self?.send() }
    } else {
      dropped += count + waiting.count
      waiting.removeAll()
      urgent = 0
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

  /// What an OTLP answer says was refused; a 64-bit number comes as text or as a number.
  static func rejected(_ body: Data) -> Int {
    let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
    let value = (json?["partialSuccess"] as? [String: Any])?["rejectedSpans"]
    return (value as? String).flatMap(Int.init) ?? value as? Int ?? 0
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
