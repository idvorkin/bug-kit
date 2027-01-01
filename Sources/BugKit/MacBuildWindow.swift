//  The Mac's one Build entry and its window (story 105), for SwiftUI and for plain AppKit menus.

#if os(macOS) || targetEnvironment(macCatalyst)
  import Combine
  import SwiftUI

  /// *Build 412*, or *Build 412 · 415 is ready*: opens the Build window, also with Command-U. It takes the place of
  /// macOS's own About: `CommandGroup(replacing: .appInfo) { BugKitBuildMenuItem(updater) }`. It is always there, since
  /// SwiftUI puts an item that comes and goes into a menu only when the menu opens, and its shortcut is dead until then.
  public struct BugKitBuildMenuItem: View {
    @ObservedObject private var updater: BugKitMacUpdater
    #if targetEnvironment(macCatalyst)
      @Environment(\.openWindow) private var openWindow
    #endif

    public init(_ updater: BugKitMacUpdater) { self.updater = updater }

    public var body: some View {
      Button {
        #if targetEnvironment(macCatalyst)
          updater.openWindow = openWindow
        #endif
        updater.openBuild()
      } label: {
        if updater.menuTitle == nil {
          Text(updater.entryLine)
        } else {
          Label(updater.entryLine, systemImage: "arrow.down.app.fill").labelStyle(.titleAndIcon)
        }
      }
      .keyboardShortcut("u")
    }
  }

  #if targetEnvironment(macCatalyst)
    import UIKit

    /// The Build window of a Mac Catalyst app, one more scene beside the app's own. It needs
    /// `UIApplicationSupportsMultipleScenes`. A native app needs no scene for it.
    public struct BugKitBuildWindow: Scene {
      private let updater: BugKitMacUpdater

      public init(_ updater: BugKitMacUpdater) {
        self.updater = updater
        updater.hasBuildWindow = true
      }

      public var body: some Scene {
        // By a value, so a second press brings the open one forward.
        WindowGroup(id: MacBuildWindow.id, for: String.self) { _ in
          MacBuildPage(updater: updater).background(MacBuildSceneReader(title: updater.page.title))
        }
      }
    }

    @MainActor
    enum MacBuildWindow {
      static let id = "bugkit-build"
      fileprivate(set) static weak var scene: UIWindowScene?

      static func show(_ updater: BugKitMacUpdater) { updater.openWindow?(id: id, value: id) }

      /// UIKit doesn't say which AppKit window is a scene's; both carry its title.
      static func isOne(_ window: NSObject) -> Bool {
        guard let title = scene?.title, !title.isEmpty else { return false }
        return window.value(forKey: "title") as? String == title
      }
    }

    private struct MacBuildSceneReader: UIViewRepresentable {
      let title: String

      final class Reader: UIView {
        var title = ""

        override func didMoveToWindow() {
          super.didMoveToWindow()
          guard let scene = window?.windowScene else { return }
          MacBuildWindow.scene = scene
          scene.title = title  // SwiftUI leaves the app's name there, which the app's own window has too.
          scene.sizeRestrictions?.maximumSize = CGSize(width: 720, height: 1200)
        }
      }

      func makeUIView(context: Context) -> Reader {
        let reader = Reader()
        reader.title = title
        return reader
      }

      func updateUIView(_ view: Reader, context: Context) {}
    }
  #else
    import AppKit

    @MainActor
    enum MacBuildWindow {
      private static let id = NSUserInterfaceItemIdentifier("bugkit-build")
      private static var window: NSWindow?

      static func show(_ updater: BugKitMacUpdater) {
        let shown = window.flatMap { $0.isVisible || $0.isMiniaturized ? $0 : nil } ?? make(updater)
        window = shown
        NSApplication.shared.activate(ignoringOtherApps: true)
        shown.makeKeyAndOrderFront(nil)
      }

      private static func make(_ updater: BugKitMacUpdater) -> NSWindow {
        let host = NSHostingController(rootView: MacBuildPage(updater: updater))
        host.sceneBridgingOptions = .all
        let window = NSWindow(contentViewController: host)
        window.identifier = id
        window.title = updater.page.title
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.setContentSize(NSSize(width: 460, height: 560))
        window.center()
        return window
      }

      static func isOne(_ window: NSObject) -> Bool { (window as? NSWindow)?.identifier == id }
    }

    extension BugKitMacUpdater {
      /// The Build entry for a menu the app builds with AppKit. It says what is true for as long as it exists.
      public func buildMenuItem() -> NSMenuItem {
        let item = NSMenuItem(title: entryLine, action: #selector(MacBuildMenuTarget.open), keyEquivalent: "u")
        let target = MacBuildMenuTarget(self, item: item)
        item.target = target
        item.representedObject = target  // `target` is weak.
        return item
      }
    }

    @MainActor
    private final class MacBuildMenuTarget: NSObject {
      private let updater: BugKitMacUpdater
      private var following: AnyCancellable?

      init(_ updater: BugKitMacUpdater, item: NSMenuItem) {
        self.updater = updater
        super.init()
        // `$inPlace` tells before the value is set; the main queue's next turn reads the new one.
        following = updater.$inPlace.receive(on: DispatchQueue.main).sink { [weak updater, weak item] _ in
          MainActor.assumeIsolated {
            guard let updater, let item else { return }
            item.title = updater.entryLine
            item.image = updater.menuTitle.flatMap { _ in
              NSImage(systemSymbolName: "arrow.down.app.fill", accessibilityDescription: nil)
            }
          }
        }
      }

      @objc func open() { updater.openBuild() }
    }
  #endif
#endif
