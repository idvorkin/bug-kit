// The adoption snippet in docs/integration.md#mac-apps-that-update-themselves, compiled as a native and a Mac Catalyst app
// would against BugKit (stories 105, 106).
#if os(macOS) || targetEnvironment(macCatalyst)
  import BugKit
  import SwiftUI

  @MainActor private func updateOptions(_ model: DraftModel) -> BugKitMacUpdateOptions {
    var options = BugKitMacUpdateOptions()
    options.save = { await model.save() }
    options.open = { model.openScreens }
    options.nothingToLose = ["Settings"]
    options.testLaunch = !ProcessInfo.processInfo.arguments.filter { $0.hasPrefix("-Example") }.isEmpty
    options.hook = .allowed(
      ProcessInfo.processInfo.environment["EXAMPLE_MAC_UPDATE"], bundleID: Bundle.main.bundleIdentifier,
      realBundleID: "com.example.app", debug: false)
    return options
  }

  @MainActor private final class DraftModel: ObservableObject {
    var openScreens: [String] = []
    func save() async {}
  }

  struct MacUpdateExampleApp: App {
    @StateObject private var updater: BugKitMacUpdater

    init() {
      let model = DraftModel()
      _updater = StateObject(
        wrappedValue: BugKitMacUpdater(
          options: updateOptions(model),
          build: BugKitBuildEntry(
            rows: [BugKitAboutRow(title: "Engine", value: "small")],
            licences: [BugKitLicence(name: "Some library", text: "MIT License …")])))
    }

    var body: some Scene {
      WindowGroup {
        Text("Example").bugKitMacUpdates(updater)
      }
      .commands {
        CommandGroup(replacing: .appInfo) { BugKitBuildMenuItem(updater) }
      }
      #if targetEnvironment(macCatalyst)
        BugKitBuildWindow(updater)
      #endif
    }
  }

  #if os(macOS)
    /// An app whose menus are AppKit's.
    @MainActor func appKitMenu(_ updater: BugKitMacUpdater) -> NSMenu {
      let menu = NSMenu()
      menu.addItem(updater.buildMenuItem())
      return menu
    }
  #endif
#endif
