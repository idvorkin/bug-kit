import Testing

@testable import BugKitCameraCore

// Story 080, from Magic Monitor's story 044: the debug panel's frames/s. A steady 30 Hz stream reads 30 once a whole
// window has passed.
@Test func aSteadyStreamReadsItsRate() {
  var m = RateMeter(window: 1)
  for k in 0..<90 { m.record(at: 10 + Double(k) / 30) }
  let now = 10 + 89.0 / 30 + 0.001
  #expect(m.count(at: now) == 30)
  #expect(m.rate(at: now) == 30)
}

// A camera at 20 frames/s over a half-second window: 10 frames in it, 20 a second.
@Test func theWindowSetsTheDivisor() {
  var m = RateMeter(window: 0.5)
  for k in 0..<50 { m.record(at: Double(k) / 20) }
  let now = 49.0 / 20 + 0.001
  #expect(m.count(at: now) == 10)
  #expect(m.rate(at: now) == 20)
}

// Nothing arrived yet, or the camera stopped: the rate falls to 0 one window after the last frame, not before.
@Test func theRateFallsToZeroWhenEventsStop() {
  var m = RateMeter(window: 1)
  #expect(m.rate(at: 5) == 0)
  #expect(m.mean(at: 5) == nil)
  for k in 0..<30 { m.record(at: Double(k) / 30) }
  let last = 29.0 / 30
  #expect(m.rate(at: last + 0.5) > 0)
  #expect(m.rate(at: last + 1.001) == 0)
  #expect(m.mean(at: last + 1.001) == nil)
}

// Detection latency: the mean of the values carried by the events still in the window.
@Test func theMeanCoversOnlyTheWindow() {
  var m = RateMeter(window: 1)
  m.record(at: 0, value: 100)
  m.record(at: 0.5, value: 20)
  #expect(m.mean(at: 0.5) == 60)
  m.record(at: 1.2, value: 40)  // the one at 0 is now more than a window old
  #expect(m.mean(at: 1.2) == 30)
  #expect(m.rate(at: 1.2) == 2)
}

// Hours of frames keep only the last window: memory stays flat.
@Test func oldEventsAreDropped() {
  var m = RateMeter(window: 1)
  for k in 0..<(30 * 3600) { m.record(at: Double(k) / 30) }
  let now = Double(30 * 3600 - 1) / 30 + 0.001
  #expect(m.count(at: now) == 30)
  #expect(m.count(at: now - 10) == 0)  // gone, not merely outside the window
}
