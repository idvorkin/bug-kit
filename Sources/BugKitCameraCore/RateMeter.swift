/// Events per second over a sliding window, and the mean of a value carried with each event (story 080; the apps'
/// debug panels: camera frames/s, frames shown/s, hand detections/s and their latency).
///
/// Fed times in seconds on any increasing clock. `rate(at:)` counts the events in the last `window` seconds and
/// divides by the window, so it reads low for the first window after events start and falls to 0 one window after
/// they stop. Keeps only the last window's events, so its memory is bounded by the event rate.
public struct RateMeter: Sendable {
  public let window: Double
  private var times: [Double] = []
  private var values: [Double] = []

  public init(window: Double = 1) {
    precondition(window > 0, "a rate needs a window")
    self.window = window
  }

  /// One event at `t`, with an optional value to average (a latency, say).
  public mutating func record(at t: Double, value: Double = 0) {
    times.append(t)
    values.append(value)
    let cutoff = t - window
    if let keep = times.firstIndex(where: { $0 > cutoff }), keep > 0 {
      times.removeFirst(keep)
      values.removeFirst(keep)
    }
  }

  /// Events in the window ending at `now`.
  public func count(at now: Double) -> Int {
    let cutoff = now - window
    return times.reduce(0) { $1 > cutoff && $1 <= now ? $0 + 1 : $0 }
  }

  /// Events per second over the window ending at `now`.
  public func rate(at now: Double) -> Double { Double(count(at: now)) / window }

  /// The mean value of the events in the window ending at `now`, nil when there were none.
  public func mean(at now: Double) -> Double? {
    let cutoff = now - window
    var sum = 0.0, n = 0
    for (t, v) in zip(times, values) where t > cutoff && t <= now {
      sum += v
      n += 1
    }
    return n > 0 ? sum / Double(n) : nil
  }
}
