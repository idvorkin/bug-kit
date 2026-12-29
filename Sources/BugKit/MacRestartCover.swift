//  *Restarting…* over every window from the moment a restart is decided (story 105), so nothing can be typed, drawn or
//  pressed that the restart would lose.

#if os(macOS) || targetEnvironment(macCatalyst)
  import SwiftUI

  struct MacRestartCover: View {
    var body: some View {
      VStack(spacing: 14) {
        ProgressView().controlSize(.large)
        Text("Restarting…").font(.title3.weight(.semibold))
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(.regularMaterial)
      .ignoresSafeArea()
      .accessibilityElement(children: .combine)
      .accessibilityIdentifier("bugkit-mac-restart-cover")
    }
  }

  #if targetEnvironment(macCatalyst)
    import UIKit

    @MainActor
    final class MacRestartCovers {
      /// Takes every touch itself, whatever its view lets through.
      private final class Window: UIWindow {
        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? { self }
      }

      private var windows: [UIWindow] = []
      private var input: NSObject?
      private var newScenes: NSObjectProtocol?

      var count: Int { windows.count }

      /// Editing ends first, so what was being typed is in its draft. No window becomes key and the app isn't activated.
      /// Returns whether the app's keys, and the clicks on its dialogs' own windows, are dropped as well.
      func show() -> Bool {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        scenes.flatMap(\.windows).forEach { $0.endEditing(true) }
        scenes.forEach(cover)
        newScenes = NotificationCenter.default.addObserver(
          forName: UIScene.willConnectNotification, object: nil, queue: .main
        ) { [weak self] note in
          let scene = note.object as? UIWindowScene
          MainActor.assumeIsolated { if let scene { self?.cover(scene) } }
        }
        input = MacAppKit.dropInput()
        return input != nil
      }

      func hide() {
        if let newScenes { NotificationCenter.default.removeObserver(newScenes) }
        newScenes = nil
        if let input { MacAppKit.takeInput(input) }
        input = nil
        windows.forEach { $0.isHidden = true }
        windows = []
      }

      private func cover(_ scene: UIWindowScene) {
        let window = Window(windowScene: scene)
        window.windowLevel = .alert + 100
        let host = UIHostingController(rootView: MacRestartCover())
        host.view.backgroundColor = .clear
        window.rootViewController = host
        window.accessibilityViewIsModal = true
        window.isHidden = false
        windows.append(window)
      }
    }
  #else
    import AppKit

    @MainActor
    final class MacRestartCovers {
      private var windows: [NSWindow] = []
      private var input: NSObject?

      var count: Int { windows.count }

      /// Editing ends first, so what was being typed is in its draft. No window becomes key and the app isn't activated.
      /// Returns whether the app's keys and clicks are dropped; a window that opens meanwhile has no cover, only that.
      func show() -> Bool {
        for window in MacAppKit.shownWindows.compactMap({ $0 as? NSWindow }) {
          window.makeFirstResponder(nil)
          let cover = NSPanel(
            contentRect: window.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
          cover.isReleasedWhenClosed = false
          cover.isOpaque = false
          cover.backgroundColor = .clear
          cover.contentView = NSHostingView(rootView: MacRestartCover())
          window.addChildWindow(cover, ordered: .above)
          windows.append(cover)
        }
        input = MacAppKit.dropInput()
        return input != nil
      }

      func hide() {
        if let input { MacAppKit.takeInput(input) }
        input = nil
        for window in windows {
          window.parent?.removeChildWindow(window)
          window.close()
        }
        windows = []
      }
    }
  #endif

  #if DEBUG
    #Preview("Restarting, over a window") {
      ZStack {
        List(0..<20) { Text("Row \($0)") }
        MacRestartCover()
      }
    }
  #endif
#endif
