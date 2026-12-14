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

    /// The scroll view's state after a layout pass; equal readings mean nothing moved between two passes.
    struct Reading: Equatable {
      var document: CGRect
      var clip: CGRect
      var flipped: Bool
      var style: NSScroller.Style

      /// Where the clip starts when it shows the list's end.
      var end: CGFloat { flipped ? max(0, document.height - clip.height) : 0 }

      /// Scrolled to the end, with the list as wide as its clip.
      var atEnd: Bool { abs(clip.minY - end) < 1 && abs(document.width - clip.width) < 1 }
    }

    /// The Mac's scroller style changed while a drawing was made (bug-ia4): a mouse or trackpad came or went, AppKit
    /// restyled the scroll view, and the list SwiftUI had laid out for the old style no longer fit its clip (380 wide
    /// in a 363 clip at 420×400). The test draws again rather than judge a drawing made across two styles.
    struct Restyled: Error {}

    /// Set when AppKit says the Mac's scroller style changed.
    final class Flag: @unchecked Sendable {
      private let lock = NSLock()
      private var raised = false
      func raise() { lock.withLock { raised = true } }
      var isRaised: Bool { lock.withLock { raised } }
    }

    /// One drawing of the sheet scrolled to its end, and the scroller style it was drawn with (nil: no scroll view).
    struct Drawing {
      var image: Data
      var style: NSScroller.Style?
    }

    /// The sheet's pixels after scrolling as far down as it goes.
    ///
    /// No scroll view when every row fits. With always-shown scrollers the list can rewrap to the clip's narrower
    /// width after the first scroll (380 → 363 wide, 676 → 724 tall on GitHub's macOS 15 runner, bug-100). So this
    /// scrolls as a reader would until the layout reads the same for 0.2 s, at the end and as wide as the clip, and
    /// asserts on that reading: by state, not by a fixed number of waits, so a loaded Mac only takes longer
    /// (bug-ia4).
    static func bottom(_ table: KeyHelpTable, _ size: CGSize) throws -> Drawing {
      let (window, host) = host(table, size)
      defer { withExtendedLifetime(window) {} }
      let restyled = Flag()
      let watch = NotificationCenter.default.addObserver(
        forName: NSScroller.preferredScrollerStyleDidChangeNotification, object: nil, queue: nil
      ) { _ in restyled.raise() }
      defer { NotificationCenter.default.removeObserver(watch) }
      // Timed on a clock that stops while the Mac sleeps: a laptop in clamshell sleep dark-wakes every minute or so,
      // and a wall-clock deadline expired across one such sleep with the test only 17 s in (bug-ia4).
      let clock = SuspendingClock()
      let deadline = clock.now.advanced(by: .seconds(20))
      // One pass's reading; nil inside when there is no scroll view.
      struct Pass: Equatable { var reading: Reading? }
      var last: Pass?
      var since = clock.now
      var settled: Pass?
      while clock.now < deadline {
        host.layoutSubtreeIfNeeded()
        let scroll = scroll(in: host)
        let now: Reading? = scroll.flatMap { scroll in
          scroll.documentView.map {
            Reading(
              document: $0.frame, clip: scroll.contentView.bounds, flipped: $0.isFlipped, style: scroll.scrollerStyle)
          }
        }
        if restyled.isRaised { throw Restyled() }
        // Held for 0.2 s, the wait bug-100's fix gave a late rewrap, before it counts as settled.
        if last != Pass(reading: now) {
          last = Pass(reading: now)
          since = clock.now
        } else if now?.atEnd ?? true, since.duration(to: clock.now) >= .milliseconds(200) {
          settled = last
          break
        }
        if let scroll, let now, !now.atEnd {
          scroll.contentView.scroll(to: CGPoint(x: 0, y: now.end))
          scroll.reflectScrolledClipView(scroll.contentView)
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
      }
      guard let settled else {
        if restyled.isRaised { throw Restyled() }
        throw Unsettled(size: size, last: last?.reading)
      }
      let reading = settled.reading
      try #require(reading != nil || size.height > 400, "no scroll view at \(size), where the rows can't fit")
      let image = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
      host.cacheDisplay(in: host.bounds, to: image)
      if restyled.isRaised { throw Restyled() }
      return Drawing(image: try #require(image.tiffRepresentation), style: reading?.style)
    }

    /// The list never held still at its end, as wide as its clip, within the deadline.
    struct Unsettled: Error, CustomStringConvertible {
      var size: CGSize
      var last: Reading?
      var description: String {
        guard let last else { return "no scroll view settled at \(size)" }
        return "not at the end, or not as wide as its clip, at \(size): document \(last.document), clip \(last.clip), "
          + "scroller style \(last.style.rawValue)"
      }
    }

    /// The tables drawn at one size with one scroller style: drawn again, up to three times, when the Mac's style
    /// changed while they were drawn (bug-ia4), so the comparisons are never between two styles.
    static func bottoms(_ tables: [KeyHelpTable], _ size: CGSize) throws -> [Data] {
      for _ in 0..<3 {
        let drawings: [Drawing]
        // Said out loud, so a real restyle leaves a trace in the test log.
        do { drawings = try tables.map { try bottom($0, size) } } catch is Restyled {
          print("KeyHelpSheetLayoutTests: scroller style changed while drawing at \(size); drawing again (bug-ia4)")
          continue
        }
        let styles = drawings.map { $0.style.map { "\($0.rawValue)" } ?? "none" }
        if Set(styles).count == 1 { return drawings.map(\.image) }
        print("KeyHelpSheetLayoutTests: drawings at \(size) used scroller styles \(styles); drawing again (bug-ia4)")
      }
      throw Restyled()
    }
  }

  // Scrolled to the end, the sheet must show its last row: two tables that differ only there must look different.
  @MainActor
  @Test(arguments: [CGFloat(420), 560], [CGFloat(400), 550, 600, 650, 800])
  func lastKeyIsReachable(width: CGFloat, height: CGFloat) throws {
    let size = CGSize(width: width, height: height)
    let drawn = try Drawn.bottoms([Drawn.table("AAAA"), Drawn.table("AAAA"), Drawn.table("WWWW")], size)
    #expect(drawn[0] == drawn[1], "drawing is repeatable")
    #expect(drawn[0] != drawn[2], "the last row is not shown")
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
