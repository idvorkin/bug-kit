//  What a Mac may know of the app that runs on an iPhone or iPad (story 109): which process it is, whether it is on
//  screen and why it is busy, in one small file of the app's own folder. scripts/bugkit-device-update.py reads it over
//  devicectl before it installs a build, and never installs over a running app whose file it can't read. The file holds
//  no words of the person's. Foundation only, so the host tests cover it; the iOS half at the end feeds it.

import Foundation

final class BugKitRunningState: @unchecked Sendable {
  /// Under the app's home folder. The script has the same path.
  static let path = "Library/Application Support/BugKit/running.json"

  struct Contents: Codable, Equatable {
    /// The script takes the file only for this process: one an earlier launch left says nothing about this one.
    var pid: Int32
    /// CFBundleVersion, for the same reason: a build from before this file leaves a later build's file in place.
    var build: String
    var onScreen: Bool
    /// `BugKitBusyReason`'s names.
    var busy: [String]
  }

  private let file: URL
  private let pid: Int32
  private let build: String
  private let busy: BugKitBusy
  private let lock = NSLock()
  // On screen until iOS says otherwise: a launch that hasn't settled must not look closed.
  private var onScreen = true

  init(file: URL, pid: Int32 = getpid(), build: String, busy: BugKitBusy = .shared) {
    self.file = file; self.pid = pid; self.build = build; self.busy = busy
    busy.observe { [weak self] in self?.write() }
    write()
  }

  func setOnScreen(_ now: Bool) {
    let changed = lock.withLock {
      defer { onScreen = now }
      return onScreen != now
    }
    if changed { write() }
  }

  /// Synchronous, because iOS suspends the app right after it goes to the background. What it says is read under the
  /// lock, so of two threads the last to write has the newest.
  private func write() {
    lock.withLock {
      let contents = Contents(pid: pid, build: build, onScreen: onScreen, busy: busy.reasons.map(\.rawValue))
      do {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        var options: Data.WritingOptions = [.atomic]
        #if os(iOS)
          // Written and read while the device is locked, also in an app that protects its files more.
          options.insert(.completeFileProtectionUntilFirstUserAuthentication)
        #endif
        try JSONEncoder().encode(contents).write(to: file, options: options)
      } catch {
        // No file means "don't install"; the last one could say idle while a call is on.
        try? FileManager.default.removeItem(at: file)
      }
    }
  }
}

#if canImport(UIKit) && os(iOS) && !targetEnvironment(macCatalyst)
  import UIKit

  @available(iOSApplicationExtension, unavailable)
  extension BugKitRunningState {
    @MainActor private static var current: BugKitRunningState?

    /// Once per process, by `BugReporter`.
    @MainActor static func start() {
      guard current == nil else { return }
      let state = BugKitRunningState(
        file: URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(path),
        build: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "")
      current = state
      for (name, onScreen) in [
        (UIApplication.willEnterForegroundNotification, true), (UIApplication.didBecomeActiveNotification, true),
        (UIApplication.didEnterBackgroundNotification, false),
      ] {
        // No queue: the background one must be written before iOS suspends the app.
        NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { _ in
          state.setOnScreen(onScreen)
        }
      }
      // An app that iOS launches in the background never enters it, so nothing is posted. Asked later, because an app
      // that is being opened also says "background" until its first window connects.
      Task {
        try? await Task.sleep(for: .seconds(2))
        state.setOnScreen(UIApplication.shared.applicationState != .background)
      }
    }
  }
#endif
