// The camera's resolution and frame rate, a setting both Mac apps carry (story 080; Magic Monitor's story 045,
// hand-control's 031): sharp zoom (4K) against smooth motion (60 fps), or the least cost (720p). Platform-free, so it
// builds and tests on Linux too; `CameraSource` applies it to an AVFoundation device.

/// What to ask the camera for. The apps step through them in this order; the camera gets the nearest it has.
public enum CaptureQuality: String, CaseIterable, Sendable {
  case uhd30 = "4k30"
  case hd60 = "1080p60"
  case hd30 = "1080p30"
  case hd720p60 = "720p60"

  /// The first launch's choice: what the app asked for before the setting existed.
  public static let standard = CaptureQuality.hd30

  public var width: Int {
    switch self {
    case .uhd30: 3840
    case .hd60, .hd30: 1920
    case .hd720p60: 1280
    }
  }

  public var height: Int { width * 9 / 16 }

  public var fps: Double {
    switch self {
    case .uhd30, .hd30: 30
    case .hd60, .hd720p60: 60
    }
  }

  /// For menus and the banner: "4K · 30 fps".
  public var label: String {
    let size = self == .uhd30 ? "4K" : "\(height)p"
    return "\(size) · \(Int(fps)) fps"
  }

  /// The next one, wrapping (a key in each app).
  public var next: CaptureQuality {
    let all = Self.allCases
    return all[((all.firstIndex(of: self) ?? 0) + 1) % all.count]  // self is always in allCases
  }
}

/// One format a camera offers, reduced to what the choice needs.
public struct FormatOffer: Equatable, Sendable {
  public var width: Int
  public var height: Int
  public var maxFPS: Double
  /// The capture pipeline's own pixel format (4:2:0 video range), which converts to BGRA cheapest.
  public var preferred: Bool

  public init(width: Int, height: Int, maxFPS: Double, preferred: Bool = true) {
    self.width = width; self.height = height; self.maxFPS = maxFPS; self.preferred = preferred
  }

  var pixels: Int { width * height }
}

/// The index of the offer nearest `want`: none bigger than asked (when any fits), then one that reaches the frame
/// rate, then the most pixels, then the least frame rate short, then the preferred pixel format. So 4K30 on a camera
/// without 4K gets its biggest format that does 30, and 1080p60 on a camera that stops at 30 gets 1080p30.
/// Nil only when there are no offers.
public func chooseFormat(_ want: CaptureQuality, offers: [FormatOffer]) -> Int? {
  let fits = offers.indices.filter { offers[$0].pixels <= want.width * want.height }
  let pool = fits.isEmpty ? Array(offers.indices) : fits
  let reaches = { (i: Int) in offers[i].maxFPS >= want.fps - 0.5 }
  return pool.max { a, b in
    let x = offers[a], y = offers[b]
    if reaches(a) != reaches(b) { return !reaches(a) }
    if fits.isEmpty, x.pixels != y.pixels { return x.pixels > y.pixels }  // too big: the smallest is nearest
    if x.pixels != y.pixels { return x.pixels < y.pixels }
    let short = { (o: FormatOffer) in max(0, want.fps - o.maxFPS) }
    if short(x) != short(y) { return short(x) > short(y) }
    return !x.preferred && y.preferred
  }
}

/// One frame rate range of a format, in frames per second.
public struct FrameRateRange: Equatable, Sendable {
  public var minFPS: Double
  public var maxFPS: Double

  public init(minFPS: Double, maxFPS: Double) {
    self.minFPS = minFPS; self.maxFPS = maxFPS
  }
}

/// How to run a format at a wanted rate: at the top of one of its ranges, or at exactly the rate inside one.
public enum FrameRatePick: Equatable, Sendable {
  case fastest(of: Int)
  case exactly(Double)
}

/// The frame rate to run a format at for `fps`. A range whose top is within half a frame of it runs at its own top,
/// the fastest such (the Tiny 2 lists 60.0002 and 59.94 as separate ranges); a range that spans it (an iPhone's
/// 1 to 60) runs at exactly `fps`; otherwise the fastest range not over it, else the slowest. Nil only when there
/// are no ranges.
public func chooseFrameRate(_ fps: Double, ranges: [FrameRateRange]) -> FrameRatePick? {
  let fastest = { (candidates: [Int]) in candidates.max { ranges[$0].maxFPS < ranges[$1].maxFPS } }
  if let near = fastest(ranges.indices.filter { abs(ranges[$0].maxFPS - fps) <= 0.5 }) { return .fastest(of: near) }
  if ranges.contains(where: { $0.minFPS <= fps && fps <= $0.maxFPS }) { return .exactly(fps) }
  let slower = fastest(ranges.indices.filter { ranges[$0].maxFPS <= fps + 0.5 })
  return (slower ?? ranges.indices.min { ranges[$0].maxFPS < ranges[$1].maxFPS }).map { .fastest(of: $0) }
}
