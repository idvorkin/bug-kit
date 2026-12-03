//  What a trace may say (story 073). Names come from this list. Values are numbers, yes/no, or words written in the
//  app's source: `StaticString` is the guard, since text made while the app runs can't become one.

import Foundation

public enum TraceKey: String, CaseIterable, Sendable {
  case component = "app.component"
  case operation = "app.operation"
  case outcome = "app.outcome"
  case provider = "app.provider"
  case model = "app.model"
  case httpMethod = "http.request.method"
  case httpRoute = "http.route"
  case httpStatus = "http.response.status_code"
  case errorType = "error.type"
  case byteCount = "app.bytes"
  case itemCount = "app.items"
  case attempt = "app.attempt"
  case cached = "app.cached"
  case spansDropped = "app.spans_dropped"
  case framesCount = "frames.count"
  case framesDropped = "frames.dropped"
  case framesP50 = "frames.p50_ms"
  case framesP90 = "frames.p90_ms"
  case framesP99 = "frames.p99_ms"
  case framesCapped = "frames.capped"
  case framesMissed = "frames.missed"
  case frameMs = "frame.ms"
  case frameStage = "frame.stage"
  case frameWhy = "frame.why"
}

public enum TraceValue: Sendable {
  case int(Int)
  case double(Double)
  case bool(Bool)
  case word(StaticString)

  /// The OTLP JSON value; nil for a number JSON can't hold.
  var json: [String: Any]? {
    switch self {
    case .int(let v): return ["intValue": String(v)]
    case .double(let v): return v.isFinite ? ["doubleValue": v] : nil
    case .bool(let v): return ["boolValue": v]
    case .word(let v): return ["stringValue": v.text]
    }
  }
}

extension StaticString {
  var text: String { withUTF8Buffer { String(decoding: $0, as: UTF8.self) } }
}
