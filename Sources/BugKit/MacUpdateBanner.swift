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
  @available(*, deprecated, message: "Each app has one Build entry: BugKitBuildMenuItem")
  public struct BugKitMacUpdateMenuItem: View {
    @ObservedObject private var updater: BugKitMacUpdater

    public init(_ updater: BugKitMacUpdater) { self.updater = updater }

    public var body: some View {
      if let title = updater.menuTitle, let key = updater.inPlace?.key {
        Button(title) { updater.press(from: .menu, offeredKey: key) }
      }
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
    // Explicit wrapper storage: the @State macro needs a plugin the Command Line Tools don't ship (docs/integration.md).
    private var showingWhatsNew = SwiftUI.State<Bool>(initialValue: false)
    #if targetEnvironment(macCatalyst)
      @Environment(\.openWindow) private var openWindow
    #endif

    init(updater: BugKitMacUpdater) { self.updater = updater }

    /// The Build window; a Catalyst app that doesn't have one yet keeps the sheet.
    private func whatsNew() {
      #if targetEnvironment(macCatalyst)
        if !updater.hasBuildWindow { return showingWhatsNew.wrappedValue = true }
      #endif
      updater.openBuild()
    }

    func body(content: Content) -> some View {
      // Above the content, not a safe-area inset: a NavigationStack ignores one, and the banner covered its top.
      VStack(spacing: 0) {
        if let words = updater.banner, let key = updater.inPlace?.key {
          MacUpdateBanner(
            words: words, refusal: updater.refusal, problem: updater.problem, logger: updater.logger,
            whatsNew: whatsNew, restart: { updater.press(from: .banner, offeredKey: key) },
            close: updater.close)
        }
        content
      }
      #if targetEnvironment(macCatalyst)
        .onAppear { updater.openWindow = openWindow }
      #endif
      .sheet(isPresented: showingWhatsNew.projectedValue) {
        NavigationStack {
          WhatsNewView(feed: updater.feedInPlace(), logger: updater.logger ?? { _, _ in }, from: "mac_update")
            .toolbar {
              ToolbarItem(placement: .confirmationAction) {
                Button("Done") { showingWhatsNew.wrappedValue = false }.keyboardShortcut(.cancelAction)
              }
            }
        }
        .frame(minWidth: 420, minHeight: 420)
      }
    }
  }
#endif
