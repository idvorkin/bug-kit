//  Keys (story 053): the sheet's own layout, drawn off screen on the Mac.

#if canImport(AppKit)
  import AppKit
  import SwiftUI
  import Testing

  @testable import BugKit

  @MainActor
  private enum Drawn {
    /// Audio Debugger's rows as it ships them (its stories' "Keys at a glance"), ending in `last`.
    static func table(_ last: String) -> KeyHelpTable {
      let rows: [(String, String)] = [
        ("1–9", "Switch to that mic; in a capture set, play that row raw"),
        ("Space", "Play / pause the replay; with none open, replay the last 20 s"),
        ("R / T / Y", "Replay the last 5 / 10 / 20 s"),
        ("A", "Replay from the start"),
        ("← / → (⇧ for 5 s)", "Jump back / forward 1 s"),
        ("N / B", "Noise reduction / voice boost on and off"),
        ("C", "Reset held peaks, clip count and the noise readout"),
        ("S", "Save the last 20 s as a WAV with its measurements"),
        (
          "M / ⇧M",
          "Mac: pick mics to capture into one set, at once / in turn; in the pick"
            + "er 1–9 switch a mic, T at once or in turn, ← / → seconds, Return starts (Esc stops)"
        ),
        ("O", "Mac: replay on the next output (system default, then each speaker or headphone)"),
        ("⇥", "Capture set: back to the row played before, at the same place (A/B)"),
        ("⌘O / ⌘R", "Mac: open a capture set / reveal the open set, else the last sample, in Finder"),
        ("⇧⌘S", "Share the open capture set, else the last sample (AirDrop, Messages, Mail, Files…)"),
        ("H", "Open the noise explainer (what floor, speech and separation mean)"),
        ("?", "Show every key"),
        ("Esc or ⌘.", "Close the key sheet, else the replay, else the capture set"),
        ("⌘I", "Report a bug"),
      ]
      return KeyHelpTable(entries: rows.map { KeyHelpEntry($0.0, $0.1) } + [KeyHelpEntry("⇧⌘N", last)])
    }

    static func host(_ table: KeyHelpTable, _ size: CGSize) -> (window: NSWindow, host: NSView) {
      let host = NSHostingView(
        rootView: KeyHelpSheet(table: table) {}
          .frame(width: size.width, height: size.height).environment(\.colorScheme, .light).background(Color.white))
      host.frame = CGRect(origin: .zero, size: size)
      let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      window.contentView = host
      host.layoutSubtreeIfNeeded()
      return (window, host)
    }

    static func scroll(in view: NSView) -> NSScrollView? {
      if let scroll = view as? NSScrollView { return scroll }
      return view.subviews.lazy.compactMap { scroll(in: $0) }.first
    }

    /// The sheet's pixels after scrolling as far down as it goes.
    static func bottom(_ table: KeyHelpTable, _ size: CGSize) throws -> Data {
      let (window, host) = host(table, size)
      defer { withExtendedLifetime(window) {} }
      // Let the list take its final height before its end is worked out.
      RunLoop.main.run(until: Date().addingTimeInterval(0.2))
      // No scroll view when every row fits. The list can still grow after the first scroll: with always-shown
      // scrollers it rewraps to the clip's narrower width late (380 → 363 wide, 676 → 724 tall), which left 420×400
      // 32 points short on GitHub's macOS 15 runner (bug-100) and made two drawings of one table differ. So scroll
      // again, as a reader would, until the list fits the clip's width and the end holds still.
      for _ in 0..<10 {
        guard let scroll = scroll(in: host), let document = scroll.documentView else { break }
        let clip = scroll.contentView.bounds
        let top = max(0, document.frame.height - clip.height)
        let target = document.isFlipped ? top : 0
        if abs(clip.minY - target) < 1 && abs(document.frame.width - clip.width) < 1 { break }
        scroll.contentView.scroll(to: CGPoint(x: 0, y: target))
        scroll.reflectScrolledClipView(scroll.contentView)
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
      }
      host.layoutSubtreeIfNeeded()
      let list = scroll(in: host)
      try #require(list != nil || size.height > 400, "no scroll view at \(size), where the rows can't fit")
      if let list {
        let document = try #require(list.documentView)
        let clip = list.contentView.bounds
        let end = document.isFlipped ? max(0, document.frame.height - clip.height) : 0
        try #require(abs(clip.minY - end) < 1, "not at the end: document \(document.frame), clip \(clip), end \(end)")
        try #require(
          abs(document.frame.width - clip.width) < 1,
          "list not as wide as its clip: document \(document.frame), clip \(clip)")
      }
      let image = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
      host.cacheDisplay(in: host.bounds, to: image)
      return try #require(image.tiffRepresentation)
    }
  }

  // Scrolled to the end, the sheet must show its last row: two tables that differ only there must look different.
  @MainActor
  @Test(arguments: [CGFloat(420), 560], [CGFloat(400), 550, 600, 650, 800])
  func lastKeyIsReachable(width: CGFloat, height: CGFloat) throws {
    let size = CGSize(width: width, height: height)
    let one = try Drawn.bottom(Drawn.table("AAAA"), size)
    #expect(try one == Drawn.bottom(Drawn.table("AAAA"), size), "drawing is repeatable")
    #expect(try one != Drawn.bottom(Drawn.table("WWWW"), size), "the last row is not shown")
  }

  /// The sheet's own size when offered `offer`.
  @MainActor
  private func sheetSize(_ offer: CGSize) -> CGSize {
    final class Box { var size = CGSize.zero }
    let box = Box()
    let sheet = KeyHelpSheet(table: Drawn.table("What's new")) {}
      .background(GeometryReader { geo in Color.clear.onAppear { box.size = geo.size } })
    let host = NSHostingView(rootView: sheet.frame(width: offer.width, height: offer.height))
    host.frame = CGRect(origin: .zero, size: offer)
    let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { withExtendedLifetime(window) {} }
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.2))
    return box.size
  }

  // bug-dzk: offered more than it needs, the sheet stays as tall as its rows; offered less, it takes what it gets.
  @MainActor
  @Test func sheetIsAsTallAsItsRows() {
    let roomy = sheetSize(CGSize(width: 560, height: 1400))
    #expect(roomy.height > 400 && roomy.height < 1000)
    #expect(sheetSize(CGSize(width: 560, height: 2000)).height == roomy.height)
    #expect(sheetSize(CGSize(width: 560, height: 400)).height == 400)
  }
#endif
