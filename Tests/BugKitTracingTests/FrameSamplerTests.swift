import Foundation
import XCTest

@testable import BugKitTracing

#if canImport(Darwin)
  import Darwin

  // Counts this thread's allocations through the system's own hook.
  nonisolated(unsafe) private var allocations = 0
  nonisolated(unsafe) private var watched: pthread_t?
  private typealias Hook = @convention(c) (UInt32, UInt, UInt, UInt, UInt, UInt32) -> Void
  private func countAllocations(_ body: () -> Void) -> Int {
    let slot = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "malloc_logger")!
      .assumingMemoryBound(to: Hook?.self)
    let before = slot.pointee
    allocations = 0
    watched = pthread_self()
    slot.pointee = { _, _, _, _, _, _ in if pthread_self() == watched { allocations += 1 } }
    body()
    slot.pointee = before
    return allocations
  }
#endif

final class FrameSamplerTests: XCTestCase {
  func exporter(_ transport: FakeTransport) -> TraceExporter {
    TraceExporter(
      endpoint: TracingTests.collector, service: "probe", version: nil, transport: transport, delay: 600, pause: 60)
  }

  func frames(_ ms: [Double]) -> [FrameSampler.Frame] {
    ms.enumerated().map {
      .init(start: UInt64($0.offset) * 20_000_000, nanos: UInt64($0.element * 1_000_000), stage: "draw")
    }
  }

  func testPercentilesAgainstTheTextbookExample() {
    // Nearest rank, worked example: 15 20 35 40 50 gives P5 15, P30 20, P40 20, P50 35, P100 50.
    let values: [UInt64] = [15, 20, 35, 40, 50]
    XCTAssertEqual([5, 30, 40, 50, 100].map { FrameWindow.percentile(values, $0) }, [15, 20, 20, 35, 50])
    let hundred = (1...100).map(UInt64.init)
    XCTAssertEqual([10, 50, 90, 99].map { FrameWindow.percentile(hundred, $0) }, [10, 50, 90, 99])
  }

  func testKeepsSlowFramesAndAFewUsualOnes() {
    let list = frames((1...10).map(Double.init))  // P90 is 9, so only 10 is slower
    let result = FrameWindow.kept(list, p90: 9_000_000)
    XCTAssertEqual(result.kept.filter { $0.why.text == "slow" }.map { list[$0.index].ms }, [10])
    XCTAssertEqual(result.kept.filter { $0.why.text == "p10" }.count, 2)
    let usual = result.kept.filter { $0.why.text == "p50" }.map { list[$0.index].ms }
    XCTAssertEqual(usual.count, 2)
    XCTAssertTrue(usual.contains(5))
    XCTAssertEqual(result.capped, 0)
  }

  func testABadStretchStillHasUsualFramesAndCapsTheSlowOnes() {
    var rolling = FrameWindow.Rolling()
    let span = FrameWindow.span(
      frames((0..<50).map { 17 + Double($0) }), missed: 4, rolling: &rolling, clock: TraceClock())
    let values = Dictionary(uniqueKeysWithValues: span.attributes.map { ($0.0, $0.1.json!) })
    XCTAssertEqual(values[.framesCount]?["intValue"] as? String, "50")
    XCTAssertEqual(values[.framesDropped]?["intValue"] as? String, "50")
    XCTAssertEqual(values[.framesCapped]?["intValue"] as? String, "30")
    XCTAssertEqual(values[.framesMissed]?["intValue"] as? String, "4")
    XCTAssertEqual(values[.framesP50]?["doubleValue"] as? Double, 41)
    func ms(_ why: String) -> [Double] {
      span.events.filter { $0.attributes.first { $0.0 == .frameWhy }?.1.json?["stringValue"] as? String == why }
        .compactMap { $0.attributes.first { $0.0 == .frameMs }?.1.json?["doubleValue"] as? Double }
    }
    XCTAssertEqual(ms("slow"), (47...66).map(Double.init))  // the slowest 20 of 17…66
    XCTAssertEqual(ms("p50").count, 2)
    XCTAssertTrue(ms("p50").contains(41))
    XCTAssertEqual(ms("p10").count, 2)
    XCTAssertTrue(ms("p10").contains(21))
  }

  func testTheP90IsTheLastMinutes() {
    var rolling = FrameWindow.Rolling()
    rolling.add([.init(start: 0, nanos: 99, stage: "")])
    rolling.add([.init(start: 60_000_000_001, nanos: 1, stage: "")])
    XCTAssertEqual(rolling.p90, 1)
    XCTAssertTrue(FrameWindow.kept(frames(Array(repeating: 8, count: 300)), p90: 8_000_000).capped == 0)
  }

  func testTheP90UsesTheWholeMinuteAt360FramesASecond() {
    // 3,600 of 21,600 frames (the oldest ten seconds) took 2 ms: 17%, so P90 is 2 ms.
    var rolling = FrameWindow.Rolling()
    rolling.add(
      (0..<21_600).map {
        .init(start: UInt64($0) * 2_777_777, nanos: $0 < 3_600 ? 2_000_000 : 1_000_000, stage: "")
      })
    XCTAssertEqual(rolling.p90, 2_000_000)
  }

  func testAWindowOfOnlyMissedFramesClaimsNoPercentiles() {
    var rolling = FrameWindow.Rolling()
    let span = FrameWindow.span([], missed: 1, rolling: &rolling, clock: TraceClock())
    let keys = span.attributes.map(\.0)
    XCTAssertTrue(keys.contains(.framesMissed))
    for key in [TraceKey.framesP50, .framesP90, .framesP99] { XCTAssertFalse(keys.contains(key)) }
    XCTAssertEqual(Double(span.start) / 1e9, Date().timeIntervalSince1970, accuracy: 30)
  }

  /// Story 075: five seconds of 30 fps camera frames with their pose step: most 18–26 ms, one in ten 35–63 ms.
  func cameraWindow() -> [FrameSampler.Frame] {
    (0..<150).map { i in
      let ms = i % 10 == 9 ? 35 + Double(i / 10) * 2 : 18 + Double((i * 7) % 9)
      return .init(start: UInt64(i) * 33_333_333, nanos: UInt64(ms * 1_000_000), stage: "pose")
    }
  }

  func testACameraWindowKeepsOnlyTheFramesAboveP90AndAFewUsualOnes() {
    var rolling = FrameWindow.Rolling()
    let span = FrameWindow.span(
      cameraWindow(), missed: 0, rolling: &rolling, clock: TraceClock(), name: "camera.window", budgetMs: nil)
    XCTAssertEqual(span.name.description, "camera.window")
    func ms(_ why: String) -> [Double] {
      span.events.filter { $0.attributes.first { $0.0 == .frameWhy }?.1.json?["stringValue"] as? String == why }
        .compactMap { $0.attributes.first { $0.0 == .frameMs }?.1.json?["doubleValue"] as? Double }
    }
    XCTAssertEqual(ms("slow"), (0..<15).map { 35 + Double($0) * 2 }, "only the 15 frames above P90 (26 ms)")
    XCTAssertEqual(ms("p50").count, 2)
    XCTAssertEqual(ms("p10").count, 2)
    let keys = Set(span.attributes.map(\.0))
    XCTAssertFalse(keys.contains(.framesDropped), "no budget, no count over one")
    XCTAssertTrue(keys.contains(.framesP90))
  }

  func testTheScreenBudgetWouldKeepNearlyEveryCameraFrame() {
    let window = cameraWindow()
    let p90 = FrameWindow.percentile(window.map(\.nanos).sorted(), 90)
    let screen = FrameWindow.kept(window, p90: p90, budgetMs: FrameWindow.budgetMs)
    XCTAssertEqual(screen.capped, 130, "every camera frame is over 16.7 ms")
    let camera = FrameWindow.kept(window, p90: p90, budgetMs: nil)
    XCTAssertEqual(camera.capped, 0)
    XCTAssertEqual(camera.kept.filter { $0.why.text == "slow" }.count, 15)
  }

  func testAFullRingCountsWhatItMissedAndDrainingMakesRoom() throws {
    let transport = FakeTransport()
    let exporter = exporter(transport)
    let sampler = FrameSampler(exporter: exporter, every: nil)
    for i in 0..<2_100 { sampler.record(start: UInt64(i), nanos: 1, stage: "draw") }
    sampler.drain()
    sampler.record(start: 1, nanos: 1, stage: "draw")
    sampler.drain()
    sampler.drain()
    XCTAssertEqual(exporter.counts.waiting, 2)
    exporter.flush()
    exporter.queue.sync {}
    XCTAssertTrue(transport.bodies[0].contains(#"{"key":"frames.missed","value":{"intValue":"52"}}"#))
    XCTAssertTrue(transport.bodies[0].contains(#"{"key":"frames.count","value":{"intValue":"2048"}}"#))
  }

  func testOneWriterAndOneReaderAccountForEveryFrame() {
    let sampler = FrameSampler(exporter: exporter(FakeTransport()), every: nil)
    let total = 200_000
    let done = expectation(description: "written")
    DispatchQueue.global().async {
      for i in 0..<total { sampler.record(start: UInt64(i), nanos: 1, stage: "draw") }
      done.fulfill()
    }
    var seen = 0
    func take() {
      let (frames, missed) = sampler.drain()
      seen += frames + missed
    }
    for _ in 0..<200 { take() }
    wait(for: [done], timeout: 20)
    take()
    take()
    XCTAssertEqual(seen, total)
  }

  #if canImport(Darwin)
    func testWallTimeMovesWithAClockThatCountsSleep() {
      var base = mach_timebase_info_data_t()
      mach_timebase_info(&base)
      let expected = Double(mach_continuous_time()) * Double(base.numer) / Double(base.denom) / 1e9
      XCTAssertEqual(Double(TraceClock().mono) / 1e9, expected, accuracy: 60)
    }

    func testASamplerThatIsOffAllocatesOnlyItself() {
      var sampler: FrameSampler?
      let count = countAllocations { sampler = FrameSampler(exporter: nil, every: 5) }
      XCTAssertEqual(count, 1)
      sampler?.end(sampler?.begin() ?? 0)
      let drained = sampler?.drain()
      XCTAssertEqual(drained?.frames, 0)
    }

    func testTimingAFrameAllocatesNothing() {
      let sampler = FrameSampler(exporter: exporter(FakeTransport()), every: nil)
      sampler.end(sampler.begin(), stage: "warm")
      // Kept past the count, or a release build removes the allocation this check needs.
      var copy: UnsafeMutablePointer<CChar>?
      let counted = countAllocations { copy = strdup(ProcessInfo.processInfo.processName) }
      XCTAssertGreaterThan(counted, 0)
      XCTAssertNotNil(copy)
      free(copy)
      // A debug build allocates for a for-in loop itself, so this counts with while.
      var left = 5_000  // past a full ring too
      let count = countAllocations {
        while left > 0 {
          sampler.end(sampler.begin(), stage: "draw")
          left -= 1
        }
      }
      XCTAssertEqual(count, 0)
    }
  #endif
}
