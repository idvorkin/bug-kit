//  The automatic update check's SwiftUI side (stories 036, 037): `.bugKitUpdates(…)` on the app's root view checks
//  the Cockpit on launch and on each return to the foreground (at most every 30 minutes, `BugKitUpdateMonitor`) and
//  shows "Build N is ready: What's new · Install" until the person installs or closes it, but not while the app is busy
//  (story 103). An app's caution (story 110) is said there and in a dialog of BugKit's own before iOS's question.
//  `.bugKitUpdateNotifications` on the app's scene adds the optional background notification. Both compile on every
//  platform and act only on an iPhone or iPad: an over-the-air install (`itms-services://`) exists only there.

#if canImport(SwiftUI)
  import SwiftUI

  extension View {
    /// Story 036, settings-only: the Cockpit comes from the app's Info.plist key `BugKitCockpitURL`; without a usable
    /// value nothing is checked or shown. `backgroundRefresh`: story 037's task identifier, to post a notification when
    /// a newer build lands while the app is in the background (default off; see `bugKitUpdateNotifications`).
    /// `about` and `extraRows`: what the app's Updates row carries, so *What's new* opens the same page.
    /// `asksOnOpen` (story 104, default off): iOS's install question opens by itself, once per build, when the app is
    /// opened and nothing is busy (`BugKitBusy`). Turn it on only once the app's builds are tested before they are served.
    /// `caution` (story 110): said in the banner, and with `asksOnOpen` in a dialog before iOS's question, each with its
    /// later choice first; that one holds every offer back until `BugKitUpdates.endInstallWait` or the next day.
    @available(*, deprecated, message: "Each app has one Build entry: give bugKitUpdates(_:) its BugKitBuildEntry")
    public func bugKitUpdates(
      logger: BugLogger? = nil, bundle: Bundle = .main, backgroundRefresh: String? = nil,
      about: BugKitAboutInfo? = nil, extraRows: [BugKitAboutRow] = [], asksOnOpen: Bool = false,
      caution: BugKitInstallCaution? = nil
    ) -> some View {
      bugKitUpdates(
        cockpit: BugKitUpdates.cockpitURL(infoDictionary: bundle.infoDictionary ?? [:]),
        running: BugKitRunningBuild(bundle: bundle), logger: logger, backgroundRefresh: backgroundRefresh,
        about: about, extraRows: extraRows, asksOnOpen: asksOnOpen, caution: caution)
    }

    /// Story 036, for an app whose Cockpit address is its own setting: nil checks nothing and shows nothing.
    /// `asksOnOpen` and `caution`: see the settings-only form.
    @available(*, deprecated, message: "Each app has one Build entry: give bugKitUpdates(_:) its BugKitBuildEntry")
    public func bugKitUpdates(
      cockpit: URL?, running: BugKitRunningBuild = BugKitRunningBuild(), logger: BugLogger? = nil,
      backgroundRefresh: String? = nil, about: BugKitAboutInfo? = nil, extraRows: [BugKitAboutRow] = [],
      asksOnOpen: Bool = false, caution: BugKitInstallCaution? = nil
    ) -> some View {
      #if os(iOS) && !targetEnvironment(macCatalyst)
        return modifier(
          BugKitUpdatesBanner(
            cockpit: cockpit, running: running, logger: logger, backgroundRefresh: backgroundRefresh, about: about,
            extraRows: extraRows, asksOnOpen: asksOnOpen, caution: caution))
      #else
        return self
      #endif
    }
  }

  extension View {
    /// Story 036 for an app with one Build entry: *What's new* on the banner opens the page that `BugKitBuildLink`
    /// opens. `backgroundRefresh` and `asksOnOpen`: see the settings-only form.
    public func bugKitUpdates(
      _ entry: BugKitBuildEntry, backgroundRefresh: String? = nil, asksOnOpen: Bool = false
    ) -> some View {
      #if os(iOS) && !targetEnvironment(macCatalyst)
        return modifier(
          BugKitUpdatesBanner(
            cockpit: entry.cockpit, running: entry.running, logger: entry.logger, backgroundRefresh: backgroundRefresh,
            about: nil, extraRows: [], asksOnOpen: asksOnOpen, caution: entry.caution, entry: entry))
      #else
        return self
      #endif
    }
  }

  extension Scene {
    /// Story 037: when iOS gives the app background refresh time under `identifier`, check the Cockpit and post one
    /// notification per newer build. Needs `identifier` in the app's `BGTaskSchedulerPermittedIdentifiers`, `fetch` in
    /// its `UIBackgroundModes`, and the same `identifier` as `.bugKitUpdates(backgroundRefresh:)` on the root view.
    public func bugKitUpdateNotifications(
      _ identifier: String,
      cockpit: URL? = BugKitUpdates.cockpitURL(infoDictionary: Bundle.main.infoDictionary ?? [:]),
      logger: BugLogger? = nil
    ) -> some Scene {
      #if os(iOS) && !targetEnvironment(macCatalyst)
        return backgroundTask(.appRefresh(identifier)) {
          await BugKitUpdateNotifications.run(identifier, cockpit: cockpit, logger: logger)
        }
      #else
        return self
      #endif
    }
  }
#endif

#if canImport(UIKit) && os(iOS) && !targetEnvironment(macCatalyst)
  import BackgroundTasks
  import UserNotifications

  extension BugKitOpening {
    /// Watches the app itself, not a window's scenePhase, and for as long as the app runs.
    static let shared: BugKitOpening = {
      let opening = BugKitOpening()
      NotificationCenter.default.addObserver(
        forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
      ) { _ in
        MainActor.assumeIsolated { opening.leave() }
      }
      return opening
    }()
  }

  struct BugKitUpdatesBanner: ViewModifier {
    let cockpit: URL?
    let running: BugKitRunningBuild
    let logger: BugLogger?
    let backgroundRefresh: String?
    let about: BugKitAboutInfo?
    let extraRows: [BugKitAboutRow]
    let asksOnOpen: Bool
    let caution: BugKitInstallCaution?
    /// The app's one Build entry, whose page *What's new* then opens in place of Updates.
    var entry: BugKitBuildEntry?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @State private var offer: CockpitBuild?
    @State private var shown: String?
    /// When the app was opened, while this window is in front.
    @State private var openedAt: Date?
    @State private var showingWhatsNew = false
    @StateObject private var installs = BugKitInstallTracker()
    @StateObject private var dialog = BugKitCautionDialog()
    /// How far a caution's banner moves the app down; measured, since its text wraps with the width and the text size.
    @State private var cautionHeight: CGFloat = 0

    @MainActor private var monitor: BugKitUpdateMonitor {
      BugKitUpdateMonitor(cockpit: cockpit, running: running, logger: logger)
    }

    func body(content: Content) -> some View {
      // A caution's banner is several lines high, and a `NavigationStack` doesn't make room for a safe area inset: its
      // title and first rows would stay covered, so the whole app moves down by the banner's height. Padding, not a
      // stack around the app: inside a `VStack` Exercise Analyzer's `NavigationStack` was built three times at launch,
      // and the page it opened there never showed.
      content
        .padding(.top, offer != nil && caution != nil ? cautionHeight : 0)
        // The height comes after the offer's own animation. Moved at once, a page already open keeps its old top inset,
        // and 52 points stay empty under its navigation bar until someone scrolls.
        .animation(.default, value: cautionHeight)
        .overlay(alignment: .top) {
          if let offer, caution != nil {
            banner(offer).onGeometryChange(for: CGFloat.self) {
              $0.size.height
            } action: {
              cautionHeight = $0
            }
          }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
          if let offer, caution == nil { banner(offer) }
        }
        .animation(.default, value: offer?.name)
        .background { if caution != nil { BugKitCautionDialog.Anchor(dialog: dialog, onWindow: ask) } }
        .sheet(isPresented: $showingWhatsNew) {
          NavigationStack {
            Group {
              if let entry {
                BugKitBuildView(entry)
              } else {
                UpdatesList(
                  cockpit: cockpit, running: running, logger: logger, about: about, extraRows: extraRows,
                  caution: caution)
              }
            }
            .toolbar {
              ToolbarItem(placement: .confirmationAction) { Button("Done") { showingWhatsNew = false } }
            }
          }
        }
        .task(id: monitor.source) {
          // No change of phase comes for a view that appears once the app is in front, as behind a loading screen.
          if scenePhase == .active { openedAt = BugKitOpening.shared.window(inFront: true) }
          await check(.launch)
        }
        .onChange(of: scenePhase) { _, phase in
          openedAt = BugKitOpening.shared.window(inFront: phase == .active)
          switch phase {
          case .active: Task { await check(.foreground) }
          case .background:
            if let backgroundRefresh, cockpit != nil {
              BugKitUpdateNotifications.schedule(backgroundRefresh, logger: logger, askPermission: true)
            }
          default: break
          }
        }
        .onReceive(NotificationCenter.default.publisher(for: BugKitUpdateMonitor.changed)) { _ in follow() }
        .onReceive(NotificationCenter.default.publisher(for: BugKitBusy.changed)) { _ in
          follow()
          // An app can be busy for a moment at each opening, until it knows whether something is going on.
          if !BugKitBusy.shared.isBusy { ask() }
        }
    }

    @MainActor private func follow() {
      offer = monitor.banner
      if dialog.close(unlessFor: offer) { BugKitOpening.shared.returnCaution() }
    }

    @MainActor private func check(_ trigger: BugKitUpdateTrigger) async {
      follow()
      await monitor.checkIfDue(trigger)
      guard !Task.isCancelled else { return }
      follow()
      ask()
    }

    /// The question of this opening, if one is due: a caution's dialog, or iOS's own (story 104).
    @MainActor private func ask() {
      guard asksOnOpen else { return }
      if let caution {
        guard dialog.hasWindow, let build = monitor.nextQuestion(openedAt: openedAt),
          BugKitOpening.shared.takeCaution(for: dialog, close: { [dialog] in dialog.close() }),
          dialog.show(caution, for: build, later: { monitor.installLater(build) }, install: { install(build) })
        else { return }
        monitor.log("ask_caution", build)
      } else if let build = monitor.takeQuestion(openedAt: openedAt) {
        installs.install(build, cockpit: cockpit, running: running, openURL: openURL, automatic: true) {
          logger?("updates", $0)
        }
      }
    }

    /// A tap on *Install* in the banner, or on *Install now* there or in the dialog.
    @MainActor private func install(_ build: CockpitBuild) {
      monitor.log("install_update", build)
      monitor.markAsked(build)
      installs.install(build, cockpit: cockpit, running: running, openURL: openURL) { logger?("updates", $0) }
    }

    private func banner(_ build: CockpitBuild) -> some View {
      VStack(alignment: .leading, spacing: 6) {
        bannerRow(build)
        if let caution, build.installURL != nil { cautionRows(caution, build) }
        BugKitInstallProblemView(tracker: installs, logger: logger) { logger?("updates", $0) }
      }
      .padding(.horizontal, 12).padding(.vertical, 8)
      .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
      .padding(.horizontal, 12).padding(.vertical, 4)
      .transition(.move(edge: .top).combined(with: .opacity))
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("bugkit-update-banner")
      .onAppear {
        // Once per build per window, not on every redraw.
        guard shown != build.name else { return }
        shown = build.name
        monitor.log("show_update", build)
      }
    }

    private func bannerRow(_ build: CockpitBuild) -> some View {
      HStack(spacing: 10) {
        Image(systemName: "arrow.down.app.fill").foregroundStyle(.tint).accessibilityHidden(true)
        Text(BugKitUpdates.readyLine(build))
          .font(.subheadline.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
        Spacer(minLength: 4)
        Button("What's new") {
          monitor.log("open_whats_new", build)
          showingWhatsNew = true
        }
        .font(.subheadline)
        .accessibilityIdentifier("bugkit-update-banner-whats-new")
        if caution == nil, build.installURL != nil {
          Button("Install") { install(build) }
            .font(.subheadline.weight(.semibold))
            .buttonStyle(.borderedProminent).controlSize(.small)
            .accessibilityIdentifier("bugkit-update-banner-install")
        }
        Button {
          monitor.dismiss()
        } label: {
          Image(systemName: "xmark").font(.caption.weight(.bold)).foregroundStyle(.secondary)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("Close")
        .accessibilityIdentifier("bugkit-update-banner-close")
      }
    }

    @ViewBuilder private func cautionRows(_ caution: BugKitInstallCaution, _ build: CockpitBuild) -> some View {
      Text(caution.sentence)
        .font(.subheadline)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityIdentifier("bugkit-update-banner-caution")
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 10) { cautionChoices(caution, build) }
        VStack(alignment: .leading, spacing: 8) { cautionChoices(caution, build) }
      }
    }

    @ViewBuilder private func cautionChoices(_ caution: BugKitInstallCaution, _ build: CockpitBuild) -> some View {
      Button(caution.later) { monitor.installLater(build) }
        .font(.subheadline.weight(.semibold))
        .buttonStyle(.borderedProminent).controlSize(.small)
        .accessibilityIdentifier("bugkit-update-banner-later")
      Button("Install now") { install(build) }
        .font(.subheadline)
        .buttonStyle(.bordered).controlSize(.small)
        .accessibilityIdentifier("bugkit-update-banner-install")
    }
  }

  /// Story 037: the background check and its notification.
  enum BugKitUpdateNotifications {
    /// Ask iOS for background refresh time no sooner than the check interval; the first time, ask to notify.
    static func schedule(_ identifier: String, logger: BugLogger?, askPermission: Bool) {
      let request = BGAppRefreshTaskRequest(identifier: identifier)
      request.earliestBeginDate = Date(timeIntervalSinceNow: BugKitUpdates.checkInterval)
      do {
        try BGTaskScheduler.shared.submit(request)
      } catch {
        logger?(
          "updates",
          [
            "action": .string("schedule_background_check"), "error": .string("Can't schedule the update check"),
            "context": .string("BugKitUpdateNotifications.schedule"), "reason": .string("\(error)"),
            "identifier": .string(identifier),
          ])
      }
      guard askPermission else { return }
      UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, error in
        var fields: [String: JSONValue] = [
          "action": .string("notification_permission"), "granted": .bool(granted),
        ]
        if let error { fields["reason"] = .string("\(error)") }
        logger?("updates", fields)
      }
    }

    @MainActor private static func backgroundCheck(cockpit: URL?, logger: BugLogger?) async -> CockpitBuild? {
      await BugKitUpdateMonitor(cockpit: cockpit, logger: logger).backgroundCheck()
    }

    static func run(_ identifier: String, cockpit: URL?, logger: BugLogger?) async {
      guard cockpit != nil else { return }
      schedule(identifier, logger: logger, askPermission: false)
      guard let build = await backgroundCheck(cockpit: cockpit, logger: logger) else { return }
      let app =
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
        ?? (Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String) ?? "the app"
      let content = UNMutableNotificationContent()
      content.title = "\(BugKitUpdates.label(build)) of \(app) is ready"
      content.body = "Open \(app) to install it."
      content.sound = .default
      do {
        try await UNUserNotificationCenter.current().add(
          UNNotificationRequest(identifier: "bugkit-update-\(build.name)", content: content, trigger: nil))
      } catch {
        logger?(
          "updates",
          [
            "action": .string("announce_update"), "error": .string("Can't post the update notification"),
            "context": .string("BugKitUpdateNotifications.run"), "reason": .string("\(error)"),
            "offer": .string(build.name),
          ])
      }
    }
  }
#endif
