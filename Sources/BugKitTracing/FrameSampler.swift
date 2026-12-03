//  Per-frame timing (story 074): one write into a ring the app made beforehand. Everything else happens on the
//  tracing queue every few seconds.

import CBugKitTracing
import Foundation

/// Times frames from ONE thread. `begin`/`end` allocate nothing and take no lock; with tracing off they do nothing.
public final class FrameSampler: @unchecked Sendable {
  struct Frame {
    var start: UInt64
    var nanos: UInt64
    var stage: StaticString
    var ms: Double { Double(nanos) / 1_000_000 }
  }

  static let capacity = 2_048
  private let ring: UnsafeMutablePointer<Frame>
  // Counters on the heap, so each keeps one address for both threads.
  private let counters: UnsafeMutablePointer<bk_atomic_u64>
  private var written: UnsafeMutablePointer<bk_atomic_u64> { counters }
  private var read: UnsafeMutablePointer<bk_atomic_u64> { counters + 1 }
  private var missed: UnsafeMutablePointer<bk_atomic_u64> { counters + 2 }

  private let exporter: TraceExporter?
  private let clock = TraceClock()
  private let timer: DispatchSourceTimer?
  private var rolling = FrameWindow.Rolling()

  /// Make it after `Tracing.start`: it stays off if tracing was off.
  public convenience init(tracing: Tracing = .shared) { self.init(exporter: tracing.active, every: 5) }

  init(exporter: TraceExporter?, every seconds: Double?) {
    self.exporter = exporter
    let size = exporter == nil ? 0 : Self.capacity
    ring = .allocate(capacity: max(size, 1))
    ring.initialize(repeating: Frame(start: 0, nanos: 0, stage: ""), count: max(size, 1))
    counters = .allocate(capacity: 3)
    for i in 0..<3 { bk_atomic_init(counters + i) }
    if let exporter, let seconds {
      let timer = DispatchSource.makeTimerSource(queue: exporter.queue)
      timer.schedule(deadline: .now() + seconds, repeating: seconds, leeway: .milliseconds(500))
      self.timer = timer
      timer.setEventHandler { [weak self] in self?.drain() }
      timer.resume()
    } else {
      timer = nil
    }
  }

  deinit {
    timer?.cancel()
    ring.deinitialize(count: exporter == nil ? 1 : Self.capacity)
    ring.deallocate()
    counters.deallocate()
  }

  /// The frame's start, to hand to `end`.
  @inline(__always) public func begin() -> UInt64 { exporter == nil ? 0 : DispatchTime.now().uptimeNanoseconds }

  /// `stage` is what the frame was doing, written in the app's source.
  public func end(_ start: UInt64, stage: StaticString = "frame") {
    guard exporter != nil else { return }
    let now = DispatchTime.now().uptimeNanoseconds
    record(start: start, nanos: now >= start ? now - start : 0, stage: stage)
  }

  func record(start: UInt64, nanos: UInt64, stage: StaticString) {
    let at = bk_atomic_load(written)
    if at - bk_atomic_load(read) >= UInt64(Self.capacity) {
      bk_atomic_add(missed, 1)
      return
    }
    ring[Int(at % UInt64(Self.capacity))] = Frame(start: start, nanos: nanos, stage: stage)
    bk_atomic_store(written, at + 1)
  }

  /// On the tracing queue.
  @discardableResult
  func drain() -> (frames: Int, missed: Int) {
    guard let exporter else { return (0, 0) }
    let end = bk_atomic_load(written)
    let begin = bk_atomic_load(read)
    guard end > begin else { return (0, 0) }
    let lost = Int(bk_atomic_take(missed))
    let frames = (begin..<end).map { ring[Int($0 % UInt64(Self.capacity))] }
    bk_atomic_store(read, end)
    exporter.add(FrameWindow.span(frames, missed: lost, rolling: &rolling, clock: clock))
    return (frames.count, lost)
  }
}

/// What a window of frames says: pure, so the tests can check it against numbers worked out by hand.
enum FrameWindow {
  static let budgetMs = 16.7
  static let slowCap = 20

  /// The last minute's frames, for the P90 a slow frame is judged by.
  struct Rolling {
    var frames: [(start: UInt64, nanos: UInt64)] = []
    static let cap = 16_384
    mutating func add(_ new: [FrameSampler.Frame]) {
      frames += new.map { ($0.start, $0.nanos) }
      let newest = new.map(\.start).max() ?? 0
      frames.removeAll { $0.start + 60_000_000_000 < newest }
      if frames.count > Self.cap { frames.removeFirst(frames.count - Self.cap) }
    }
    var p90: UInt64 { FrameWindow.percentile(frames.map(\.nanos).sorted(), 90) }
  }

  /// Nearest rank: the smallest value that at least `p` percent of values do not exceed.
  static func percentile(_ sorted: [UInt64], _ p: Int) -> UInt64 {
    guard !sorted.isEmpty else { return 0 }
    return sorted[max(0, (sorted.count * p + 99) / 100 - 1)]
  }

  static func kept(
    _ frames: [FrameSampler.Frame], p90: UInt64
  )
    -> (kept: [(index: Int, why: StaticString)], capped: Int)
  {
    let slow = frames.indices.filter { frames[$0].nanos > p90 || frames[$0].ms > budgetMs }
      .sorted { frames[$0].nanos > frames[$1].nanos }
    var kept: [(index: Int, why: StaticString)] = slow.prefix(slowCap).map { ($0, "slow") }
    var used = Set(slow)
    let sorted = frames.map(\.nanos).sorted()
    for (p, why) in [(50, "p50"), (10, "p10")] as [(Int, StaticString)] {
      let target = percentile(sorted, p)
      func distance(_ i: Int) -> UInt64 {
        frames[i].nanos > target ? frames[i].nanos - target : target - frames[i].nanos
      }
      for i in frames.indices.filter({ !used.contains($0) }).sorted(by: { distance($0) < distance($1) }).prefix(2) {
        used.insert(i)
        kept.append((i, why))
      }
    }
    return (kept.sorted { $0.index < $1.index }, slow.count - min(slow.count, slowCap))
  }

  static func span(
    _ frames: [FrameSampler.Frame], missed: Int, rolling: inout Rolling, clock: TraceClock
  )
    -> FinishedSpan
  {
    rolling.add(frames)
    let sorted = frames.map(\.nanos).sorted()
    let ms = { (p: Int) in TraceValue.double(Double(percentile(sorted, p)) / 1_000_000) }
    let (kept, capped) = kept(frames, p90: rolling.p90)
    return FinishedSpan(
      traceID: TraceID.hex(bytes: 16), spanID: TraceID.hex(bytes: 8), parentID: nil, name: "frames.window",
      kind: .step, start: clock.unix(frames.map(\.start).min() ?? 0),
      end: clock.unix(frames.map { $0.start + $0.nanos }.max() ?? 0),
      attributes: [
        (.framesCount, .int(frames.count)),
        (.framesDropped, .int(frames.filter { $0.ms > budgetMs }.count)),
        (.framesP50, ms(50)), (.framesP90, ms(90)), (.framesP99, ms(99)),
        (.framesCapped, .int(capped)), (.framesMissed, .int(missed)),
      ],
      events: kept.map { index, why in
        SpanEvent(
          name: "frame", nanos: clock.unix(frames[index].start),
          attributes: [
            (.frameMs, .double(frames[index].ms)), (.frameStage, .word(frames[index].stage)), (.frameWhy, .word(why)),
          ])
      }, failed: false)
  }
}
