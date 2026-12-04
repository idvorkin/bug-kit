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
  private let ring: UnsafeMutablePointer<Frame>?
  // Counters on the heap, so each keeps one address for both threads.
  private let counters: UnsafeMutablePointer<bk_atomic_u64>?
  private var written: UnsafeMutablePointer<bk_atomic_u64>? { counters }
  private var read: UnsafeMutablePointer<bk_atomic_u64>? { counters.map { $0 + 1 } }
  private var missed: UnsafeMutablePointer<bk_atomic_u64>? { counters.map { $0 + 2 } }

  private let exporter: TraceExporter?
  private let timer: DispatchSourceTimer?
  private var rolling = FrameWindow.Rolling()
  private let window: StaticString
  private let budgetMs: Double?

  /// Make it after `Tracing.start`: it stays off if tracing was off. `window` names its spans; a frame over `budgetMs`
  /// counts as slow even under P90. Camera frames (story 075): their own window and no budget, one sampler per stage.
  public convenience init(window: StaticString = "frames.window", budgetMs: Double? = FrameWindow.budgetMs) {
    self.init(exporter: Tracing.shared.active, every: 5, window: window, budgetMs: budgetMs)
  }

  init(
    exporter: TraceExporter?, every seconds: Double?, window: StaticString = "frames.window",
    budgetMs: Double? = FrameWindow.budgetMs
  ) {
    self.exporter = exporter
    self.window = window
    self.budgetMs = budgetMs
    guard let exporter else {
      ring = nil
      counters = nil
      timer = nil
      return
    }
    let ring = UnsafeMutablePointer<Frame>.allocate(capacity: Self.capacity)
    ring.initialize(repeating: Frame(start: 0, nanos: 0, stage: ""), count: Self.capacity)
    let counters = UnsafeMutablePointer<bk_atomic_u64>.allocate(capacity: 3)
    for i in 0..<3 { bk_atomic_init(counters + i) }
    self.ring = ring
    self.counters = counters
    if let seconds {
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
    ring?.deinitialize(count: Self.capacity)
    ring?.deallocate()
    counters?.deallocate()
  }

  /// The frame's start, to hand to `end`.
  @inline(__always) public func begin() -> UInt64 { exporter == nil ? 0 : DispatchTime.now().uptimeNanoseconds }

  /// `stage` is what the frame was doing, written in the app's source.
  public func end(_ start: UInt64, stage: StaticString = "frame") {
    guard exporter != nil else { return }
    let now = DispatchTime.now().uptimeNanoseconds
    let nanos = now >= start ? now - start : 0
    record(start: TraceClock.elapsed - nanos, nanos: nanos, stage: stage)
  }

  func record(start: UInt64, nanos: UInt64, stage: StaticString) {
    guard let ring, let written, let read, let missed else { return }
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
    guard let exporter, let ring, let written, let read, let missed else { return (0, 0) }
    let end = bk_atomic_load(written)
    let begin = bk_atomic_load(read)
    let lost = Int(bk_atomic_take(missed))
    guard end > begin || lost > 0 else { return (0, 0) }
    let frames = (begin..<end).map { ring[Int($0 % UInt64(Self.capacity))] }
    bk_atomic_store(read, end)
    exporter.add(
      FrameWindow.span(
        frames, missed: lost, rolling: &rolling, clock: TraceClock(), name: window, budgetMs: budgetMs))
    return (frames.count, lost)
  }
}

/// What a window of frames says: pure, so the tests can check it against numbers worked out by hand.
public enum FrameWindow {
  /// A screen frame's budget at 60 Hz.
  public static let budgetMs = 16.7
  static let slowCap = 20

  /// The last minute's frames, for the P90 a slow frame is judged by.
  struct Rolling {
    var frames: [(start: UInt64, nanos: UInt64)] = []
    mutating func add(_ new: [FrameSampler.Frame]) {
      guard let newest = new.map(\.start).max() else { return }
      frames += new.map { ($0.start, $0.nanos) }
      frames.removeAll { $0.start + 60_000_000_000 < newest }
    }
    var p90: UInt64 { FrameWindow.percentile(frames.map(\.nanos).sorted(), 90) }
  }

  /// Nearest rank: the smallest value that at least `p` percent of values do not exceed.
  static func percentile(_ sorted: [UInt64], _ p: Int) -> UInt64 {
    guard !sorted.isEmpty else { return 0 }
    return sorted[max(0, (sorted.count * p + 99) / 100 - 1)]
  }

  static func kept(
    _ frames: [FrameSampler.Frame], p90: UInt64, budgetMs: Double? = budgetMs
  )
    -> (kept: [(index: Int, why: StaticString)], capped: Int)
  {
    let slow = frames.indices.filter { i in frames[i].nanos > p90 || budgetMs.map { frames[i].ms > $0 } == true }
      .sorted { frames[$0].nanos > frames[$1].nanos }
    var kept: [(index: Int, why: StaticString)] = slow.prefix(slowCap).map { ($0, "slow") }
    var used = Set(kept.map(\.index))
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
    _ frames: [FrameSampler.Frame], missed: Int, rolling: inout Rolling, clock: TraceClock,
    name: StaticString = "frames.window", budgetMs: Double? = budgetMs
  )
    -> FinishedSpan
  {
    rolling.add(frames)
    let sorted = frames.map(\.nanos).sorted()
    let ms = { (p: Int) in TraceValue.double(Double(percentile(sorted, p)) / 1_000_000) }
    let (kept, capped) = kept(frames, p90: rolling.p90, budgetMs: budgetMs)
    return FinishedSpan(
      traceID: TraceID.hex(bytes: 16), spanID: TraceID.hex(bytes: 8), parentID: nil, name: name,
      kind: .step, start: clock.unix(frames.map(\.start).min() ?? clock.mono),
      end: clock.unix(frames.map { $0.start + $0.nanos }.max() ?? clock.mono),
      attributes: [(.framesCount, .int(frames.count))]
        + (budgetMs.map { budget in [(.framesDropped, .int(frames.filter { $0.ms > budget }.count))] } ?? [])
        + [(.framesCapped, .int(capped)), (.framesMissed, .int(missed))]
        + (frames.isEmpty ? [] : [(.framesP50, ms(50)), (.framesP90, ms(90)), (.framesP99, ms(99))]),
      events: kept.map { index, why in
        SpanEvent(
          name: "frame", nanos: clock.unix(frames[index].start),
          attributes: [
            (.frameMs, .double(frames[index].ms)), (.frameStage, .word(frames[index].stage)), (.frameWhy, .word(why)),
          ])
      }, failed: false)
  }
}
