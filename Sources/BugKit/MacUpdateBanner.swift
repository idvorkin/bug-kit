//  The Mac's *Build N is ready* banner (story 105), looking like the one on the iPhone, and the menu's item. The modifier
//  exists only in Mac builds, native and Catalyst: an app that shares its root view with iOS puts it in an #if.

#if os(macOS) || targetEnvironment(macCatalyst)
  import SwiftUI

  extension View {
    /// The banner over this window's content when another build is in place; also starts `updater`.
    public func bugKitMacUpdates(_ updater: BugKitMacUpdater) -> some View {
      modifier(MacUpdateBannerHost(updater: updater))
    }
  }

  /// *Restart to Update…* for the app's menu or its menu bar item; nothing when there is nothing to restart into.
  public struct BugKitMacUpdateMenuItem: View {
    @ObservedObject private var updater: BugKitMacUpdater

    public init(_ updater: BugKitMacUpdater) { self.updater = updater }

    public var body: some View {
      if let title = updater.menuTitle { Button(title) { updater.pressMenu() } }
    }
  }

  /// The banner's look and buttons; what they do is its owner's.
  struct MacUpdateBanner: View {
    let words: BugKitMacUpdate.Words
    /// Why a press didn't restart.
    var refusal: String?
    var problem: BugProblem?
    let logger: BugLogger?
    let whatsNew: () -> Void
    let restart: () -> Void
    let close: () -> Void

    var body: some View {
      VStack(alignment: .leading, spacing: 6) {
        // One row where it fits; in a narrow window or large text the buttons go under the title.
        ViewThatFits(in: .horizontal) {
          HStack(spacing: 10) {
            titleRow.fixedSize()
            Spacer(minLength: 4)
            buttons
            closeButton
          }
          VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
              titleRow
              Spacer(minLength: 4)
              closeButton
            }
            ViewThatFits(in: .horizontal) {
              HStack(spacing: 14) { buttons }
              VStack(alignment: .leading, spacing: 8) { buttons }
            }
          }
        }
        if let refusal { Text(refusal).font(.footnote).foregroundStyle(.secondary) }
        if let problem { BugProblemView(problem: problem, logger: logger) }
      }
      .padding(.horizontal, 12).padding(.vertical, 8)
      .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
      .padding(.horizontal, 12).padding(.vertical, 4)
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("bugkit-mac-update-banner")
    }

    private var titleRow: some View {
      HStack(alignment: .firstTextBaseline, spacing: 10) {
        Image(systemName: "arrow.down.app.fill").foregroundStyle(.tint).accessibilityHidden(true)
        Text(words.title).font(.subheadline.weight(.semibold))
      }
    }

    @ViewBuilder private var buttons: some View {
      Button("What's new", action: whatsNew)
        .font(.subheadline)
        .controlSize(.small)
        .fixedSize()
        .accessibilityIdentifier("bugkit-mac-update-whats-new")
      Button(words.button, action: restart)
        .font(.subheadline.weight(.semibold))
        .buttonStyle(.borderedProminent).controlSize(.small)
        .fixedSize()
        .accessibilityIdentifier("bugkit-mac-update-restart")
    }

    private var closeButton: some View {
      Button(action: close) {
        Image(systemName: "xmark").font(.caption.weight(.bold)).foregroundStyle(.secondary)
      }
      .buttonStyle(.borderless)
      .accessibilityLabel("Close")
      .accessibilityIdentifier("bugkit-mac-update-close")
    }
  }

  private struct MacUpdateBannerHost: ViewModifier {
    @ObservedObject var updater: BugKitMacUpdater
    @State private var showingWhatsNew = false

    func body(content: Content) -> some View {
      // Above the content, not a safe-area inset: a NavigationStack ignores one, and the banner covered its top.
      VStack(spacing: 0) {
        if let words = updater.banner {
          MacUpdateBanner(
            words: words, refusal: updater.refusal, problem: updater.problem, logger: updater.logger,
            whatsNew: { showingWhatsNew = true }, restart: { updater.press(from: .banner) }, close: updater.close)
        }
        content
      }
      // Not on the app's first activation: one that opens behind other windows, as after a restart by itself, has none
      // until someone brings it to the front.
      .onAppear(perform: updater.start)
      .sheet(isPresented: $showingWhatsNew) {
        NavigationStack {
          WhatsNewView(feed: updater.feedInPlace(), logger: updater.logger ?? { _, _ in }, from: "mac_update")
            .toolbar {
              ToolbarItem(placement: .confirmationAction) {
                Button("Done") { showingWhatsNew = false }.keyboardShortcut(.cancelAction)
              }
            }
        }
        .frame(minWidth: 420, minHeight: 420)
      }
    }
  }

  #if DEBUG
    #Preview("Mac update banner") {
      let ready = BugKitMacUpdate.Words(title: "Build 5823 is ready", button: "Restart to update", menu: "")
      let hotfix = BugKitMacUpdate.Words(
        title: "Build 5824, not fully tested, is ready", button: "Restart to update", menu: "")
      VStack {
        MacUpdateBanner(words: ready, logger: nil, whatsNew: {}, restart: {}, close: {})
        MacUpdateBanner(words: hotfix, logger: nil, whatsNew: {}, restart: {}, close: {})
        MacUpdateBanner(
          words: ready, refusal: "The app can restart once the call ends.", logger: nil, whatsNew: {}, restart: {},
          close: {})
        MacUpdateBanner(
          words: ready,
          problem: BugProblem(
            message: "Build 5823 would not open, so this one stays open.", context: "BugKitMacUpdater.restart",
            autoFile: false),
          logger: nil, whatsNew: {}, restart: {}, close: {})
      }
      .frame(width: 520)
    }
  #endif
#endif
