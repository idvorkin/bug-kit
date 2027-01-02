//  The few things of AppKit's an app needs to restart itself (stories 105, 106), reached through the Objective-C runtime
//  because a Catalyst app can't import AppKit; one path for both kinds of Mac app. One that is missing answers "not
//  known", and then the app doesn't restart by itself.

#if os(macOS) || targetEnvironment(macCatalyst)
  import Foundation

  #if targetEnvironment(macCatalyst)
    import UIKit
  #else
    import AppKit
  #endif

  @MainActor
  enum MacAppKit {
    static let becameActive = Notification.Name("NSApplicationDidBecomeActiveNotification")

    private static var app: NSObject? {
      (NSClassFromString("NSApplication") as? NSObject.Type)?.value(forKey: "sharedApplication") as? NSObject
    }

    /// Seconds since anyone touched this Mac's keyboard, mouse or trackpad, in any app.
    static var idleSeconds: Double? {
      typealias Function = @convention(c) (Int32, UInt32) -> Double
      guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGEventSourceSecondsSinceLastEventType")
      else { return nil }
      // The combined session state (0), any input event (~0).
      let seconds = unsafeBitCast(symbol, to: Function.self)(0, ~0)
      return seconds.isFinite && seconds >= 0 ? seconds : nil
    }

    /// The app's own windows on screen, without its menu bar item's and those attached to another (a popover, a cover).
    static var shownWindows: [NSObject] {
      let windows = app?.value(forKey: "windows") as? [NSObject] ?? []
      return windows.filter {
        flag($0, "visible") && $0.value(forKey: "parentWindow") == nil
          && !NSStringFromClass(type(of: $0)).contains("StatusBar")
      }
    }

    private static func flag(_ window: NSObject, _ key: String) -> Bool { window.value(forKey: key) as? Bool ?? false }

    /// Whether a sheet or a dialog waits for an answer.
    static var hasDialog: Bool {
      app?.value(forKey: "modalWindow") != nil || shownWindows.contains { $0.value(forKey: "attachedSheet") != nil }
    }

    /// Hidden, behind or in front. UIKit can't say: a Catalyst app behind another one still calls itself active.
    /// `keepsWindows`: the app opens as it was by itself, so no arrangement of its windows is lost.
    static func place(keepsWindows: Bool) -> BugKitMacUpdate.Place {
      guard let app, let windows = app.value(forKey: "windows") as? [NSObject],
        let hidden = app.value(forKey: "hidden") as? Bool, let active = app.value(forKey: "active") as? Bool
      else { return .unreturnable }
      let seen: BugKitMacUpdate.Place = hidden ? .hidden : active ? .front : .behind
      if keepsWindows { return seen }
      let shown = shownWindows
      let fullScreen = 1 << 14  // NSWindow.StyleMask.fullScreen
      let read = windows.map { window in
        #if targetEnvironment(macCatalyst)
          let hasTitle = true
        #else
          let hasTitle = (window as? NSWindow).map { $0.styleMask.contains(.titled) && !($0 is NSPanel) } ?? false
        #endif
        return BugKitMacUpdate.Window(
          isShown: shown.contains(window), hasTitle: hasTitle, inDock: flag(window, "miniaturized"),
          isAway: !flag(window, "onActiveSpace")
            || ((window.value(forKey: "styleMask") as? Int ?? fullScreen) & fullScreen) != 0,
          isBuild: MacBuildWindow.isOne(window))
      }
      #if targetEnvironment(macCatalyst)
        let scenes: Int? = UIApplication.shared.connectedScenes.count {
          $0 is UIWindowScene && $0 !== MacBuildWindow.scene
        }
      #else
        let scenes: Int? = nil
      #endif
      // NSApplicationActivationPolicyAccessory is 1.
      return BugKitMacUpdate.place(
        seen, windows: read, scenes: scenes, menuBarApp: app.value(forKey: "activationPolicy") as? Int == 1)
    }

    /// Opens the app at `url` as a new copy, hidden, behind or in front; nil once it runs, else why it doesn't.
    static func open(
      _ url: URL, as place: BugKitMacUpdate.Place, completion: @escaping @MainActor @Sendable (NSError?) -> Void
    ) {
      let missing = NSError(
        domain: "MacAppKit", code: 1, userInfo: [NSLocalizedDescriptionKey: "macOS offers no way to open an app here"])
      let selector = NSSelectorFromString("openApplicationAtURL:configuration:completionHandler:")
      guard
        let workspace = (NSClassFromString("NSWorkspace") as? NSObject.Type)?.value(forKey: "sharedWorkspace")
          as? NSObject, workspace.responds(to: selector),
        let configuration = (NSClassFromString("NSWorkspaceOpenConfiguration") as? NSObject.Type)?.init()
      else { return completion(missing) }
      configuration.setValue(true, forKey: "createsNewApplicationInstance")
      configuration.setValue(place == .front, forKey: "activates")
      configuration.setValue(place == .hidden, forKey: "hides")
      typealias Done = @convention(block) @Sendable (NSObject?, NSError?) -> Void
      // `@escaping`: NSWorkspace keeps the block and calls it later, and Swift aborts the app for one it was told stays.
      typealias Method = @convention(c) (NSObject, Selector, NSURL, NSObject, @escaping Done) -> Void
      let method = unsafeBitCast(workspace.method(for: selector), to: Method.self)
      method(workspace, selector, url as NSURL, configuration) { _, error in
        Task { @MainActor in completion(error) }
      }
    }

    /// Drops the keys, clicks, drags, scrolls and gestures meant for any of this app's windows, dialogs' own included,
    /// until `takeInput` gets what this returns; nil when macOS offers no way. The menu bar, which has no window, works.
    static func dropInput() -> NSObject? {
      typealias Handler = @convention(block) (NSObject) -> NSObject?
      typealias Method = @convention(c) (AnyClass, Selector, UInt64, @escaping Handler) -> NSObject?
      let selector = NSSelectorFromString("addLocalMonitorForEventsMatchingMask:handler:")
      guard let event = NSClassFromString("NSEvent"), let method = class_getClassMethod(event, selector) else {
        return nil
      }
      // NSEvent.EventType, without the ups and ends: what was begun before may end.
      let types: [UInt64] = [1, 3, 6, 7, 10, 18, 19, 22, 23, 25, 27, 29, 30, 31, 32, 34, 37]
      let keyDown = 10
      let add = unsafeBitCast(method_getImplementation(method), to: Method.self)
      return add(event, selector, types.reduce(0) { $0 | 1 << $1 }) { event in
        let isKey = event.value(forKey: "type") as? Int == keyDown
        return isKey || event.value(forKey: "window") != nil ? nil : event
      }
    }

    static func takeInput(_ monitor: NSObject) {
      let event = NSClassFromString("NSEvent") as? NSObject.Type
      _ = event?.perform(NSSelectorFromString("removeMonitor:"), with: monitor)
    }

    /// A normal quit.
    static func quit() {
      guard let app else { exit(0) }
      app.perform(NSSelectorFromString("terminate:"), with: nil)
    }
  }
#endif
