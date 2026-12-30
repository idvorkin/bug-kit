//  The shared busy signal (story 103): the app marks what must not be interrupted, and whatever would install a build,
//  ask about one or restart the app looks here first. Foundation only, so the host tests cover it; the SwiftUI
//  modifier at the end is one line for a view that knows.

import Foundation

/// Why the app must not be interrupted now.
public enum BugKitBusyReason: String, CaseIterable, Sendable {
  /// A call is on.
  case call
  /// Sound, video or a dictation is being recorded.
  case recording
  /// A timer the person started is running.
  case timer
  /// Something written is not sent yet.
  case unsent
  /// Something made or changed is not saved yet.
  case unsaved

  /// What an install waits for, after "Installing waits until ".
  var ending: String {
    switch self {
    case .call: return "the call ends"
    case .recording: return "the recording ends"
    case .timer: return "the timer ends"
    case .unsent: return "what you wrote is sent"
    case .unsaved: return "your work is saved"
    }
  }
}

/// Everything in this process that is busy now. The app sets it through `BugKitBusyMark` or `.bugKitBusy(_:)`.
public final class BugKitBusy: @unchecked Sendable {
  public static let shared = BugKitBusy()

  /// Posted on the main thread, always after the call that caused it has returned, when the reasons change: a mark can
  /// go away while SwiftUI is tearing down its view, where another view's state must not be set.
  public static let changed = Notification.Name("BugKitBusyChanged")

  private let lock = NSLock()
  private var marks: [UUID: BugKitBusyReason] = [:]
  private var observers: [@Sendable () -> Void] = []

  public init() {}

  /// Each reason once, in the order `BugKitBusyReason` lists them.
  public var reasons: [BugKitBusyReason] {
    let held = lock.withLock { Set(marks.values) }
    return BugKitBusyReason.allCases.filter(held.contains)
  }

  public var isBusy: Bool { lock.withLock { !marks.isEmpty } }

  /// "Installing waits until the call ends.", for a screen that offers an install; nil when nothing is busy.
  public var waitLine: String? { reasons.first.map { "Installing waits until \($0.ending)." } }

  /// `told` runs on the thread that changed a mark, before that call returns: a recording in the background must be
  /// known outside the app before it begins.
  func observe(_ told: @escaping @Sendable () -> Void) { lock.withLock { observers.append(told) } }

  fileprivate func set(_ reason: BugKitBusyReason?, for mark: UUID) {
    let changed = lock.withLock {
      let before = Set(marks.values)
      marks[mark] = reason
      return before != Set(marks.values)
    }
    guard changed else { return }
    for told in lock.withLock({ observers }) { told() }
    DispatchQueue.main.async { NotificationCenter.default.post(name: Self.changed, object: self) }
  }
}

/// One thing that can be busy: a call, a recorder, a draft. Whatever owns the work keeps the mark, sets a reason while
/// it must not be interrupted and nil after. Several marks count until the last one is cleared, and a mark that goes
/// away with its owner is cleared. Usable from any thread.
public final class BugKitBusyMark: Sendable {
  private let signal: BugKitBusy
  private let id = UUID()

  public init(in signal: BugKitBusy = .shared) { self.signal = signal }

  public func set(_ reason: BugKitBusyReason?) { signal.set(reason, for: id) }

  deinit { signal.set(nil, for: id) }
}

#if canImport(SwiftUI)
  import SwiftUI

  extension View {
    /// Marks the app busy with `reason` while this view exists, nil for not busy:
    /// `.bugKitBusy(draft.isEmpty ? nil : .unsent)`. It still counts while another screen covers this one. Work that
    /// outlives its view (a call, a recording) keeps a `BugKitBusyMark` in its own model instead.
    public func bugKitBusy(_ reason: BugKitBusyReason?) -> some View { modifier(BugKitBusyModifier(reason: reason)) }
  }

  struct BugKitBusyModifier: ViewModifier {
    let reason: BugKitBusyReason?
    let signal: BugKitBusy
    // Explicit wrapper storage: the @State macro needs a plugin the Command Line Tools don't ship (docs/integration.md).
    private var mark = SwiftUI.State<BugKitBusyMark?>(initialValue: nil)

    init(reason: BugKitBusyReason?, signal: BugKitBusy = .shared) {
      self.reason = reason; self.signal = signal
    }

    func body(content: Content) -> some View {
      content.onChange(of: reason, initial: true) { _, now in
        let mark = self.mark.wrappedValue ?? BugKitBusyMark(in: signal)
        mark.set(now)
        self.mark.wrappedValue = mark
      }
    }
  }
#endif
