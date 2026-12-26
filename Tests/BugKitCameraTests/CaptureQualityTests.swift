import Testing

@testable import BugKitCameraCore

// Story 080, from Magic Monitor's story 045 (Hand Control's 031 copied it). The OBSBOT Tiny 2's formats as
// AVFoundation lists them (2026-09-27), in its order. `preferred` is the 420v copy; yuvs and 2vuy are the same sizes in
// other pixel formats.
private let tiny2: [FormatOffer] = [
  .init(width: 640, height: 360, maxFPS: 60, preferred: false),
  .init(width: 1280, height: 720, maxFPS: 60, preferred: false),
  .init(width: 1280, height: 720, maxFPS: 60),
  .init(width: 1920, height: 1080, maxFPS: 30, preferred: false),
  .init(width: 1920, height: 1080, maxFPS: 60),
  .init(width: 1920, height: 1080, maxFPS: 60, preferred: false),
  .init(width: 1920, height: 1440, maxFPS: 60),
  .init(width: 3840, height: 2160, maxFPS: 30),
  .init(width: 3840, height: 2160, maxFPS: 15, preferred: false),
  .init(width: 4000, height: 3000, maxFPS: 30),
]

@Test func eachQualityGetsItsOwnFormatOnTheTiny2() {
  #expect(chooseFormat(.uhd30, offers: tiny2) == 7)
  #expect(chooseFormat(.hd60, offers: tiny2) == 4)
  #expect(chooseFormat(.hd30, offers: tiny2) == 4)  // the 60 fps format, run at 30, in the preferred pixel format
  #expect(chooseFormat(.hd720p60, offers: tiny2) == 2)
}

// 1920×1440 has more pixels than 1080p but is 4:3; it is still more than asked for, so 1080p never gets it.
@Test func neverBiggerThanAskedWhenSomethingFits() {
  #expect(chooseFormat(.hd60, offers: tiny2).map { tiny2[$0].height } == 1080)
}

// A camera without 4K, and one that stops at 30 fps: the biggest that keeps the frame rate, then the fastest.
@Test func aSmallerCameraGetsItsNearest() {
  let facetime: [FormatOffer] = [
    .init(width: 640, height: 480, maxFPS: 30),
    .init(width: 1280, height: 720, maxFPS: 30),
    .init(width: 1920, height: 1080, maxFPS: 30),
  ]
  #expect(chooseFormat(.uhd30, offers: facetime) == 2)
  #expect(chooseFormat(.hd60, offers: facetime) == 2)  // nothing reaches 60: the most pixels
  let mixed: [FormatOffer] = [
    .init(width: 1920, height: 1080, maxFPS: 30), .init(width: 1280, height: 720, maxFPS: 60),
  ]
  #expect(chooseFormat(.hd60, offers: mixed) == 1)  // 60 fps wins over pixels when some format reaches it
}

// Only formats bigger than asked: the smallest of them.
@Test func onlyBiggerFormatsGetsTheSmallest() {
  let big: [FormatOffer] = [
    .init(width: 3840, height: 2160, maxFPS: 30), .init(width: 1920, height: 1080, maxFPS: 30),
  ]
  #expect(chooseFormat(.hd720p60, offers: big) == 1)
  #expect(chooseFormat(.hd30, offers: []) == nil)
}

// The Tiny 2 lists its rates as separate ranges: the one at the wanted rate runs at its own top, 60.0002 over 59.94.
@Test func separateRangesRunAtTheNearestTop() {
  let tiny2: [FrameRateRange] = [
    .init(minFPS: 59.94, maxFPS: 59.94), .init(minFPS: 60.0002, maxFPS: 60.0002),
    .init(minFPS: 30, maxFPS: 30), .init(minFPS: 15, maxFPS: 15),
  ]
  #expect(chooseFrameRate(60, ranges: tiny2) == .fastest(of: 1))
  #expect(chooseFrameRate(30, ranges: tiny2) == .fastest(of: 2))
  #expect(chooseFrameRate(25, ranges: tiny2) == .fastest(of: 3))  // none spans it: the fastest below
  #expect(chooseFrameRate(10, ranges: tiny2) == .fastest(of: 3))  // none below: the slowest
  #expect(chooseFrameRate(30, ranges: []) == nil)
}

// An iPhone's 1080p format spans 1 to 60: 1080p30 runs at 30, not the range's 60.
@Test func aSpanningRangeRunsAtExactlyTheWantedRate() {
  let iphone: [FrameRateRange] = [.init(minFPS: 1, maxFPS: 60)]
  #expect(chooseFrameRate(30, ranges: iphone) == .exactly(30))
  #expect(chooseFrameRate(60, ranges: iphone) == .fastest(of: 0))
  #expect(chooseFrameRate(120, ranges: iphone) == .fastest(of: 0))
}

// Both apps step through the same four, wrapping, and save the raw value as their setting.
@Test func nextStepsThroughEveryQualityAndWraps() {
  var q = CaptureQuality.uhd30
  var seen: [CaptureQuality] = []
  for _ in CaptureQuality.allCases {
    seen.append(q)
    q = q.next
  }
  #expect(seen == CaptureQuality.allCases)
  #expect(q == .uhd30)
  #expect(CaptureQuality.uhd30.label == "4K · 30 fps")
  #expect(CaptureQuality.hd720p60.label == "720p · 60 fps")
  #expect(CaptureQuality.standard == .hd30)
  // The settings both apps already saved keep reading back.
  #expect(CaptureQuality.allCases.map(\.rawValue) == ["4k30", "1080p60", "1080p30", "720p60"])
}
