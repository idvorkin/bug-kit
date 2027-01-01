#if canImport(UIKit) && os(iOS)
  import CoreMotion
  import SwiftUI
  import UIKit

  /// The app's side of a report: everything BugKit cannot know by itself.
  public struct BugReporterHooks {
    /// The current screen's name ("home", "playback"), as the app's log names it.
    public var screen: @MainActor () -> String
    /// What the app attaches, read at the moment the dialog opens (EA: exercise, playhead; MM: mode, replay time).
    public var context: @MainActor () -> [String: JSONValue]
    /// The session log's path under the storage root and the milliseconds since it began; nil when the app has none.
    /// With BugKit's `SessionLog`: `{ log.position }`.
    public var sessionLog: @MainActor () -> (path: String, tMs: Int)?
    /// The app's logger. It receives `bug_report_open`, `bug_report`, `bug_report_cancel`, `shake`, the
    /// `dictation_*` events and `error` events.
    public var logger: BugLogger
    /// Extra files for the report's folder (a clip, video segments); nil for none.
    public var extraFiles: BugExtraFiles?
    /// True while something else holds the microphone (a call): the dictation button is off then (CG #239). Only a
    /// look (bug-0pg): asked as the button draws, while dictation starts and its microphone opens, before a rebuild and
    /// before a stop hands the audio back, so it must never take the microphone, nor count a floor that
    /// `acquireMicrophone` gave the dictation.
    public var microphoneBusy: @MainActor () -> Bool
    /// The app taking the microphone for a dictation (its floor), asked once just before the microphone opens, when
    /// `microphoneBusy` has just said no; false refuses as busy. Nil (the default) takes nothing (bug-0pg).
    public var acquireMicrophone: (@MainActor () -> Bool)?
    /// The app taking its floor back (bug-9s9): called once when a dictation that `acquireMicrophone` let take it
    /// ends, by any stop (finish, failure, closing the report, a microphone that failed to open right after the take),
    /// once dictation is no longer busy and has put the audio session back (an `abandon`, or a `stop` that gave up
    /// waiting, doesn't wait for that). Never called for a refused take. Nil (the
    /// default) hands nothing back; the app then treats the dictation as holding the floor only while it is busy.
    public var releaseMicrophone: (@MainActor () -> Void)?
    /// Called before a save that copies the session log, so queued events reach the file (`log.flush()`).
    public var flushLog: @MainActor () -> Void
    /// A fresh streaming recognizer for each dictation; nil uses Apple Speech. Called as each dictation starts, on the
    /// main actor, so read only what is at hand. `AppleDictationProvider(words:logger:)` is Apple Speech told which
    /// words to expect.
    /// The app owns vendor credentials and can supply a server-backed provider.
    public var dictationProvider: (@MainActor @Sendable () -> any BugDictationProvider)?

    public init(
      screen: @escaping @MainActor () -> String = { "" },
      context: @escaping @MainActor () -> [String: JSONValue] = { [:] },
      sessionLog: @escaping @MainActor () -> (path: String, tMs: Int)? = { nil },
      logger: @escaping BugLogger,
      extraFiles: BugExtraFiles? = nil,
      microphoneBusy: @escaping @MainActor () -> Bool = { false },
      flushLog: @escaping @MainActor () -> Void = {},
      dictationProvider: (@MainActor @Sendable () -> any BugDictationProvider)? = nil,
      acquireMicrophone: (@MainActor () -> Bool)? = nil,
      releaseMicrophone: (@MainActor () -> Void)? = nil
    ) {
      self.screen = screen; self.context = context; self.sessionLog = sessionLog; self.logger = logger
      self.extraFiles = extraFiles; self.microphoneBusy = microphoneBusy; self.flushLog = flushLog
      self.dictationProvider = dictationProvider; self.acquireMicrophone = acquireMicrophone
      self.releaseMicrophone = releaseMicrophone
    }
  }

  /// Opens the report dialog and saves what it says. One per app, created at launch:
  ///
  ///     let reporter = BugReporter(hooks: BugReporterHooks(logger: log.logger))
  ///     ContentView().bugReporting(reporter)
  @MainActor
  @available(
    iOSApplicationExtension, unavailable,
    message: "Link BugKit only into the host app; extensions cannot present the app reporter."
  )
  public final class BugReporter: ObservableObject {
    @Published public var flow = BugReportFlow()
    /// The moment the dialog opened: the screen as it was, and the context then.
    @Published public private(set) var screenshot: UIImage?
    @Published public private(set) var context: [String: JSONValue] = [:]
    /// What the last save says, for a status line or a toast.
    @Published public private(set) var lastStatus: String?
    /// Why the last "Log it" did not save, shown in the dialog beside the note it kept; nil once one saves.
    @Published public private(set) var saveProblem: BugProblem?
    /// The most recent outcome to arrive: saved (and queued for upload), failed, or cancelled (#120). It is the latest
    /// event, not the state of the current dialog: a save that finishes after a later cancel leaves this `.saved`.
    @Published public private(set) var lastOutcome: BugReportOutcome?
    /// Called on the main actor after each save, and when the dialog closes without saving, with what became of the
    /// report: an app's "Sent ✓" waits for `.saved` rather than for the dialog to close. Saves finish asynchronously,
    /// so a `.saved` or `.failed` can arrive after a later `.cancelled`; show "Sent ✓" on any `.saved` rather than
    /// resolving on the first outcome.
    public var onOutcome: (@MainActor (BugReportOutcome) -> Void)?

    public let hooks: BugReporterHooks
    public let options: BugReporterOptions
    public let writer: BugReportWriter
    /// Retained across report sheets; cancellation invalidates old permission and service callbacks.
    public private(set) lazy var dictation = NoteDictation(
      logger: hooks.logger, providerFactory: hooks.dictationProvider,
      hostMicrophoneBusy: hooks.microphoneBusy, hostAcquireMicrophone: hooks.acquireMicrophone,
      hostReleaseMicrophone: hooks.releaseMicrophone)
    /// Saves reports the app makes by itself; see `autoReport`.
    public private(set) lazy var auto = BugAutoReporter(writer: writer, options: options.auto)

    /// Saves a report without a dialog, when the app's own check says something went wrong, with a picture of the
    /// screen unless `options.captureScreenshots` is off, the screen keeps itself out or the app isn't in front. The
    /// screen and session log come from the hooks; `files` (a big log) are copied in within `options.auto.maxBytes`.
    /// At most one report per reason per `options.auto.window`; a skip is logged as `bug_report_auto_skipped`.
    public func autoReport(reason: String, context: [String: JSONValue] = [:], files: [URL] = []) {
      hooks.flushLog()
      let auto = auto, screen = hooks.screen(), log = hooks.sessionLog()
      let picture = automaticPicture
      Task {
        await auto.report(
          reason: reason, screen: screen, context: context, files: files, log: log, picture: picture)
      }
    }

    /// Saves the automatic report for an error shown on screen (story 019): what `BugProblemView` files through
    /// `BugProblemFiler.current`, which this reporter sets when it is created. The screen and session log come from
    /// the hooks, and with `richDiagnostics` the recent interactions and the screen's accessibility tree are attached.
    /// It has a picture of the screen as `autoReport(reason:)` does.
    public func autoReport(problem: BugProblem) async {
      hooks.flushLog()
      let auto = auto, screen = hooks.screen(), log = hooks.sessionLog()
      var tree: (@MainActor @Sendable () -> BugDiagnosticsSnapshot)?
      if options.richDiagnostics {
        tree = { [weak self] in self?.diagnosticsSnapshot(in: Self.keyWindow()) ?? BugDiagnosticsSnapshot() }
      }
      await auto.report(problem: problem, screen: screen, log: log, diagnostics: tree, picture: automaticPicture)
    }

    /// Nil when pictures are off: that is the app's setting, not something a report has to explain.
    private var automaticPicture: BugScreenCapture? {
      guard options.captureScreenshots else { return nil }
      return { [weak self] in
        let window = Self.keyWindow()
        let state = window?.windowScene?.activationState
        guard let self, state == .foregroundActive || state == .foregroundInactive else {
          return BugScreenPicture(png: nil, missing: "no screenshot: the app was not in front")
        }
        guard let image = self.picture(of: window) else {
          return BugScreenPicture(png: nil, missing: ReportKeepOutRule.note)
        }
        // Encoding a full screen takes long enough to be felt, and nobody asked for this report.
        return BugScreenPicture(png: await Task.detached { image.pngData() }.value)
      }
    }

    /// Set false to ignore shakes (EA's instrumented run, story 037: a phone in a pocket shakes).
    public var shakeEnabled = true
    private var screen = ""
    private var diagnostics = BugDiagnosticsSnapshot()
    private var capturedLogPosition: (path: String, tMs: Int)?
    private var breadcrumbs: InteractionBreadcrumbs
    private let diagnosticsStarted = ProcessInfo.processInfo.systemUptime
    private var windows = WindowActivity()
    /// One for each active window, by its scene session's identifier: with two side by side, touches in both are seen.
    private var interactions: [String: InteractionCapture] = [:]
    private weak var presented: UIViewController?
    /// The launch hooks have run for this reporter (bug-buu).
    private var launchHooksRan = false
    private let dismissWatcher = DismissWatcher()
    private lazy var motion = ShakeMotion { [weak self] peak in
      self?.hooks.logger("shake", ["source": "motion", "peak_g": .double((peak * 100).rounded() / 100)])
      self?.open(from: .shake)
    }

    public init(
      hooks: BugReporterHooks, options: BugReporterOptions = BugReporterOptions(), store: BugStore = BugStore(),
      info: BugAppInfo? = nil, delivery: (any BugReportDelivery)? = nil
    ) {
      self.hooks = hooks
      self.options = options
      self.breadcrumbs = InteractionBreadcrumbs(capacity: options.interactionLimit)
      let device = "\(BugAppInfo.hardwareModel()) \(UIDevice.current.systemName) \(UIDevice.current.systemVersion)"
      self.writer = BugReportWriter(
        store: store, info: info ?? .fromMainBundle(device: device), logger: hooks.logger,
        copySessionLog: options.copySessionLog, writeReportJSON: options.writeReportJSON, delivery: delivery)
      dismissWatcher.onDismiss = { [weak self] in self?.dismissedBySwipe() }
      BugProblemFiler.current = BugProblemFiler { [weak self] problem in await self?.autoReport(problem: problem) }
      #if !targetEnvironment(macCatalyst)
        BugKitRunningState.start()
      #endif
    }

    /// Captures the screen first, then presents the dialog from the topmost view controller, so it opens over any
    /// sheet, cover or dialog already up instead of replacing it or being swallowed (EA #41, CG #182).
    ///
    /// It opens in the active window on screen. With two windows side by side that can be either: `BugReportButton` and
    /// ⌘I know their own, and an app's own button says which with `open(from:in:)`.
    public func open(from source: BugReportFlow.Source) { open(from: source, in: nil) }

    /// Opens over `window` (the one that was shaken, or that holds the app's own button), or over the active window on
    /// screen when nil.
    public func open(from source: BugReportFlow.Source, in window: UIWindow?) {
      if source == .shake, !shakeEnabled {
        hooks.logger("bug_report_open", ["source": "shake", "ignored": true])
        return
      }
      let stale = flow.isPresented && !dialogOnScreen
      if stale {
        hooks.logger("bug_report_cancel", ["saved": .int(flow.savedThisTime), "stale": true])
        presented = nil
        screenshot = nil
        finish(.cancelled)
      }
      guard flow.open(from: source, dialogOnScreen: !stale) else {
        hooks.logger("bug_report_open", ["source": .string(source.rawValue), "already_open": true])
        return
      }
      present(source: source, in: window ?? Self.keyWindow())
    }

    /// The open report's dialog is still up, or on its way up. A lock or scene teardown can remove it without a
    /// cancel, save or swipe (BugKit #96).
    private var dialogOnScreen: Bool {
      guard let host = presented else { return false }
      return host.viewIfLoaded?.window != nil || host.isBeingPresented
    }

    private func present(source: BugReportFlow.Source, in window: UIWindow?) {
      saveProblem = nil
      diagnostics = diagnosticsSnapshot(in: window)
      capturedLogPosition = hooks.sessionLog()
      screenshot = picture(of: window)
      context = reportContext(in: window)
      screen = hooks.screen()
      guard let top = window?.rootViewController.map(Self.topmost) else {
        hooks.logger("error", ["where": "bug_report_open", "message": "no window to present from"])
        flow.cancel()
        finish(.cancelled)
        return
      }
      let host = UIHostingController(rootView: BugReportSheet(reporter: self))
      host.modalPresentationStyle = .formSheet
      #if targetEnvironment(macCatalyst)
        // A form sheet is a small fixed-size panel on the Mac (#108): open it at most of the window's size instead.
        if let size = window?.bounds.size {
          host.preferredContentSize = CGSize(width: size.width * 0.9, height: size.height * 0.9)
        }
      #endif
      host.presentationController?.delegate = dismissWatcher
      presented = host
      top.present(host, animated: true) { [weak self] in
        if self?.presented !== host { host.dismiss(animated: false) }
      }
      // UIKit drops a presentation it refuses (onto a dialog still closing on the Mac, #107) with only a console
      // warning. A dropped dialog must not leave the report open, and one UIKit shows after all is closed when it
      // finishes appearing.
      guard host.presentingViewController != nil else {
        hooks.logger(
          "error",
          ["where": "bug_report_open", "message": .string("dialog not shown over \(type(of: top))")])
        presented = nil
        screenshot = nil
        flow.cancel()
        finish(.cancelled)
        return
      }
      hooks.logger(
        "bug_report_open",
        [
          "source": .string(source.rawValue), "screen": .string(screen), "screenshot": .bool(screenshot != nil),
          "over": .string(String(describing: type(of: top))),
        ])
    }

    /// `save` for a caller that does not wait for what became of the report.
    public func log(another: Bool, dictating: Bool = false) {
      Task { @MainActor in await save(another: another, dictating: dictating) }
    }

    /// "Log it" or "Log it and another": saves the report and returns what became of it, or nil when there was nothing
    /// to save or a save is under way. Once bugs.jsonl holds it the dialog closes, empties, or (`.recapture`) closes
    /// and reopens over a fresh picture of the screen. When it could not be saved the dialog stays as it was, note
    /// included, and says so (`saveProblem`), so the person can try again (bug-pqh5).
    @discardableResult
    public func save(another: Bool, dictating: Bool = false) async -> BugReportOutcome? {
      let draft = flow.draft
      guard let note = flow.startSaving() else { return nil }
      saveProblem = nil
      let png = screenshot?.pngData()
      let screenshotDropped = flow.screenshotDropped
      let screen = screen, context = context, sessionLog = capturedLogPosition
      let diagnostics = diagnostics
      let writer = writer, extra = hooks.extraFiles
      if options.copySessionLog { hooks.flushLog() }
      let saved = await writer.write(
        note: note, screen: screen, context: context, screenshotPNG: png, log: sessionLog, extraFiles: extra,
        diagnostics: diagnostics, screenshotDropped: screenshotDropped, callerKeepsNote: true)
      let logged = flow.endSaving(
        draft: draft, saved: saved.outcome.isSaved, another: another, style: options.another, dictating: dictating)
      if saved.outcome.isSaved {
        lastStatus =
          saved.report.folder.isEmpty ? "Problem logged, without its picture or files" : "Problem logged. Thanks."
        if logged, !flow.isPresented { closeLogged() }  // keepMoment: the dialog stays, empty
      } else {
        lastStatus = "The report was not saved"
        if flow.isPresented, flow.draft == draft {
          saveProblem = BugProblem(
            message: "The report could not be saved. Your note is still here: try again, or copy the note.",
            context: "BugReportSheet.save", build: writer.info.buildLine,
            extra: [
              "report": .string(saved.report.id.uuidString), "folder_made": .bool(!saved.report.folder.isEmpty),
              "index_written": false,
            ],
            autoFile: false)  // it would go to the same place
        }
      }
      finish(saved.outcome)
      return saved.outcome
    }

    /// Closes the dialog of a report just logged; `.recapture` then opens the next.
    private func closeLogged() {
      let host = presented
      let window = host?.view.window  // the next report opens in the same window
      presented = nil
      screenshot = nil
      // The next report's picture is of the screen underneath, so it waits for this dialog to be gone.
      host?.dismiss(animated: true) { [weak self] in
        self?.reopen(after: host, in: window ?? Self.keyWindow())
      }
    }

    /// `.recapture`: opens the fresh report once `closed` has left `window`. On the Mac the dismissal's completion
    /// runs while the closed dialog is still presented (#107), so the picture would show it and the new dialog,
    /// presented onto it, would be dropped. Waits up to about two seconds, then tries anyway.
    func reopen(after closed: UIViewController?, in window: UIWindow?, tries: Int = 40) {
      if tries > 0, let closed, let root = window?.rootViewController,
        sequence(first: root, next: \.presentedViewController).contains(where: { $0 === closed })
      {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
          self?.reopen(after: closed, in: window, tries: tries - 1)
        }
        return
      }
      guard flow.reopenIfPending() else { return }
      present(source: .another, in: window)
    }

    /// Remove the image from the current moment; context and other evidence remain attached. Ignored while a report is
    /// being saved.
    public func dropScreenshot() {
      guard flow.isPresented, !flow.isSaving, screenshot != nil else { return }
      flow.dropScreenshot()
      screenshot = nil
    }

    public func cancel() {
      hooks.logger("bug_report_cancel", ["saved": .int(flow.savedThisTime)])
      flow.cancel()
      saveProblem = nil
      presented?.dismiss(animated: true)
      presented = nil
      screenshot = nil
      finish(.cancelled)
    }

    private func finish(_ outcome: BugReportOutcome) {
      lastOutcome = outcome
      onOutcome?(outcome)
    }

    /// Runs the simulator hooks once, at launch: `<PREFIX>_BUG` saves reports, `<PREFIX>_SHAKE_AFTER` opens the
    /// dialog. Logs `bug_hook` with what it found.
    public func runLaunchHooks(_ env: [String: String] = ProcessInfo.processInfo.environment) {
      guard let prefix = options.launchHookPrefix else { return }
      let hooks = BugLaunchHooks.parse(env, prefix: prefix)
      // Once per launch (bug-buu): `.bugReporting` runs them on appear, and an app may still call this itself too.
      guard !hooks.isEmpty, !launchHooksRan else { return }
      launchHooksRan = true
      self.hooks.logger(
        "bug_hook",
        [
          "notes": .int(hooks.notes.count), "bug_after": .double(hooks.bugAfter),
          "shake_after": hooks.shakeAfter.map(JSONValue.double) ?? .null,
        ])
      if let after = hooks.shakeAfter {
        Task { @MainActor in
          try? await Task.sleep(for: .seconds(after))
          self.open(from: .hook)
        }
      }
      guard !hooks.notes.isEmpty else { return }
      Task { @MainActor in
        try? await Task.sleep(for: .seconds(hooks.bugAfter))  // allow the app to finish loading its target screen
        let window = Self.keyWindow()
        let png = self.picture(of: window)?.pngData()
        let context = self.reportContext(in: window)
        let diagnostics = self.diagnosticsSnapshot(in: window)
        if self.options.copySessionLog { self.hooks.flushLog() }
        for note in hooks.notes {
          _ = await self.writer.save(
            note: note, screen: self.hooks.screen(), context: context, screenshotPNG: png,
            log: self.hooks.sessionLog(), extraFiles: self.hooks.extraFiles, diagnostics: diagnostics)
        }
      }
    }

    /// What one window says about itself (the `.bugReporting` modifier calls this). Before its view is in a window,
    /// an active one is the active window on screen, and an inactive one is known only when the app has no other.
    func sceneActive(_ active: Bool, in scene: UIWindowScene?) {
      let guess = active || Self.windowScenes.count == 1 ? Self.keyWindow()?.windowScene : nil
      windowActive(active, id: (scene ?? guess)?.session.persistentIdentifier)
    }

    /// The window that appeared active, before it could be named, is `scene`'s. Nothing to add when the guess was right.
    func sceneFound(_ scene: UIWindowScene) {
      let id = scene.session.persistentIdentifier
      if scene.activationState == .foregroundActive, !windows.active.contains(id) { windowActive(true, id: id) }
    }

    /// A window closed for good. It has mostly said that it is inactive by then; one that has not must not leave the
    /// app in front.
    func sceneClosed(_ scene: UIScene) {
      let id = scene.session.persistentIdentifier
      if windows.active.contains(id) { windowActive(false, id: id) }
    }

    /// Touches are watched in every active window, and the gentle shake runs while there is one.
    func windowActive(_ active: Bool, id: String?) {
      let onScreen = Self.windowScenes.filter {
        $0.activationState == .foregroundActive || $0.activationState == .foregroundInactive
      }
      windows.report(id, active: active, onScreen: Set(onScreen.map(\.session.persistentIdentifier)))
      recordInteraction("ui_scene", fields: ["active": .bool(windows.inFront)])
      if options.richDiagnostics { watchTouches() }
      if options.gentleShake {
        if windows.inFront { motion.start() } else { motion.stop() }
      }
    }

    private func watchTouches() {
      for (id, capture) in interactions where !windows.active.contains(id) {
        capture.stop()
        interactions[id] = nil
      }
      for scene in Self.windowScenes {
        let id = scene.session.persistentIdentifier
        guard windows.active.contains(id), let window = Self.keyWindow(of: scene) else { continue }
        let capture =
          interactions[id]
          ?? InteractionCapture { [weak self] event, fields in self?.recordInteraction(event, fields: fields) }
        interactions[id] = capture
        capture.start(in: window)
      }
    }

    /// Add semantic actions for custom SwiftUI controls, keyboard shortcuts or accessibility activation.
    /// Automatic touch breadcrumbs describe physical input; they cannot identify every virtual SwiftUI action.
    public func recordInteraction(_ action: String, fields: [String: JSONValue] = [:]) {
      guard options.richDiagnostics else { return }
      var fields = fields
      fields["screen"] = .string(hooks.screen())
      let t = hooks.sessionLog()?.tMs ?? Int((ProcessInfo.processInfo.systemUptime - diagnosticsStarted) * 1_000)
      breadcrumbs.record(action, tMs: t, fields: fields)
      hooks.logger(action, fields)
    }

    /// The window as it looks, unless pictures are off or a screen in it keeps itself out (bug-d7ej).
    private func picture(of window: UIWindow?) -> UIImage? {
      guard !ReportKeepOut.keepsOut(window) else { return nil }
      return options.screenshot { window.map(Self.snapshot) }
    }

    /// The app's context, and why there is no picture when a screen keeps itself out.
    private func reportContext(in window: UIWindow?) -> [String: JSONValue] {
      var context = hooks.context()
      if ReportKeepOut.keepsOut(window) { context["screenshot"] = .string(ReportKeepOutRule.note) }
      return context
    }

    private func diagnosticsSnapshot(in window: UIWindow?) -> BugDiagnosticsSnapshot {
      BugDiagnosticsSnapshot(
        interactions: options.richDiagnostics ? breadcrumbs.jsonLines : nil,
        accessibility: options.richDiagnostics ? window.map { AccessibilitySnapshot.capture($0) } : nil)
    }

    private func dismissedBySwipe() {
      guard flow.isPresented else { return }
      hooks.logger("bug_report_cancel", ["saved": .int(flow.savedThisTime), "swipe": true])
      flow.cancel()
      presented = nil
      screenshot = nil
      finish(.cancelled)
    }

    private static var windowScenes: [UIWindowScene] {
      UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    }

    /// The key window of `scene`, the one a button or key belongs to; without one, of the active scene on screen.
    static func keyWindow(of scene: UIWindowScene? = nil) -> UIWindow? {
      let windows = windowScenes.flatMap(\.windows)
      let candidates = windows.map { window in
        let state = window.windowScene?.activationState
        return ReportWindowRule.Candidate(
          isKey: window.isKeyWindow, isActive: state == .foregroundActive,
          isOnScreen: state == .foregroundActive || state == .foregroundInactive,
          isAsking: scene != nil && window.windowScene === scene)
      }
      return ReportWindowRule.pick(candidates).map { windows[$0] }
    }

    static func snapshot(_ window: UIWindow) -> UIImage {
      UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
        window.drawHierarchy(in: window.bounds, afterScreenUpdates: false)
      }
    }

    /// The view controller on top of every presented one: present from here, or UIKit refuses (or, with SwiftUI's
    /// `.sheet` on the root, swaps out the sheet that is up).
    public static func topmost(_ root: UIViewController) -> UIViewController {
      var top = root
      while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
      return top
    }
  }

  /// Swipe-to-dismiss on the sheet counts as Cancel.
  @MainActor
  private final class DismissWatcher: NSObject, UIAdaptivePresentationControllerDelegate {
    var onDismiss: (() -> Void)?
    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) { onDismiss?() }
  }

  /// Feeds Core Motion's user acceleration to `ShakeGesture` at 50 Hz. The gesture's state is touched only on the
  /// motion queue (one operation at a time).
  final class ShakeMotion: @unchecked Sendable {
    private let motion = CMMotionManager()
    private let queue = OperationQueue()
    private var gesture = ShakeGesture()
    private let onShake: @MainActor (Double) -> Void

    init(onShake: @escaping @MainActor (Double) -> Void) {
      self.onShake = onShake
      queue.maxConcurrentOperationCount = 1
    }

    func start() {
      guard motion.isDeviceMotionAvailable, !motion.isDeviceMotionActive else { return }
      motion.deviceMotionUpdateInterval = 1.0 / 50
      motion.startDeviceMotionUpdates(to: queue) { [weak self] data, _ in
        guard let self, let data else { return }
        let a = data.userAcceleration
        if let peak = self.gesture.feed(x: a.x, y: a.y, z: a.z, t: data.timestamp) {
          let onShake = self.onShake
          Task { @MainActor in onShake(peak) }
        }
      }
    }

    func stop() { motion.stopDeviceMotionUpdates() }
  }

  /// The dialog: a note (typed or spoken), the screenshot, what is attached, and "Log it" / "Log it and another".
  @available(iOSApplicationExtension, unavailable)
  public struct BugReportSheet: View {
    @ObservedObject var reporter: BugReporter
    @ObservedObject private var dictation: NoteDictation
    @FocusState private var noteFocused: Bool

    public init(reporter: BugReporter) {
      self.reporter = reporter
      _dictation = ObservedObject(wrappedValue: reporter.dictation)
    }

    /// The words being saved stay as they are until the save ends; the field keeps its focus meanwhile.
    private var note: Binding<String> {
      Binding(get: { reporter.flow.note }, set: { if !reporter.flow.isSaving { reporter.flow.note = $0 } })
    }

    public var body: some View {
      NavigationStack {
        Form {
          Section("What went wrong?") {
            HStack(alignment: .top, spacing: 10) {
              TextField(reporter.options.placeholder, text: note, axis: .vertical)
                .lineLimit(3...8)
                .focused($noteFocused)
                .id(reporter.flow.draft)
                .accessibilityIdentifier("report-note")
              if reporter.options.dictation { micButton }
            }
            if dictation.listening {
              Text("Listening… tap stop when done").font(.footnote).foregroundStyle(.secondary)
            }
            if dictation.starting || dictation.processing {
              HStack {
                ProgressView()
                Text(
                  dictation.noSoundYet
                    ? NoteDictation.noSoundNotice
                    : dictation.starting ? "Starting voice input…" : "Finishing voice input…")
              }.font(.footnote).foregroundStyle(.secondary)
            }
            if reporter.options.dictation { BugVoiceInputControls(dictation: dictation, identifierPrefix: "report") }
            if let notice = dictation.notice, !dictation.busy {
              Button(notice) { dictation.toggle(note: reporter.flow.note) { reporter.flow.note = $0 } }
                .font(.footnote).buttonStyle(.borderless)
                .disabled(reporter.hooks.microphoneBusy() || reporter.flow.isSaving)
                .accessibilityIdentifier("report-dictation-resume")
            }
            if let problem = dictation.problem {
              if reporter.options.copyableErrors {
                BugProblemView(
                  problem: BugProblem(
                    message: problem, context: "BugReportSheet.dictation", build: reporter.writer.info.buildLine,
                    extra: dictation.problemState.merging(["mic_busy": .bool(reporter.hooks.microphoneBusy())]) {
                      a, _ in a
                    }),
                  logger: reporter.hooks.logger)
              } else {
                Text(problem).font(.footnote).foregroundStyle(.red).textSelection(.enabled)
              }
            }
            if reporter.flow.isSaving {
              HStack {
                ProgressView()
                Text("Saving…")
              }.font(.footnote).foregroundStyle(.secondary)
            }
            if let problem = reporter.saveProblem {
              if reporter.options.copyableErrors {
                BugProblemView(problem: problem, logger: reporter.hooks.logger, note: reporter.flow.note)
              } else {
                Text(problem.message).font(.footnote).foregroundStyle(.red).textSelection(.enabled)
                CopyNoteButton(note: reporter.flow.note, context: problem.context, logger: reporter.hooks.logger)
              }
            }
            if reporter.flow.savedThisTime > 0 {
              Text("\(reporter.flow.savedThisTime) logged from this moment").font(.footnote).foregroundStyle(.secondary)
            }
            // Under the note too, so it is above the keyboard (a bottom bar sits behind it; CG story 142).
            Button("Log it and another") { logIt(another: true) }
              .disabled(!reporter.flow.canLog || dictation.starting || dictation.processing)
              .accessibilityIdentifier("report-log-it-and-another")
          }
          Section {
            if let shot = reporter.screenshot {
              Image(uiImage: shot).resizable().scaledToFit().frame(maxHeight: 160)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .accessibilityLabel("The screen as it was")
                .overlay(alignment: .topTrailing) {
                  Button(action: reporter.dropScreenshot) {
                    Image(systemName: "xmark.circle.fill")
                      .font(.title2).symbolRenderingMode(.palette)
                      .foregroundStyle(.white, .black.opacity(0.75))
                      .frame(width: 44, height: 44)
                      .contentShape(Rectangle())
                  }
                  .buttonStyle(.plain)
                  .disabled(reporter.flow.isSaving)
                  .accessibilityLabel("Remove screenshot")
                  .accessibilityIdentifier("report-remove-screenshot")
                }
            }
            ForEach(reporter.context.sorted(by: { $0.key < $1.key }), id: \.key) { item in
              LabeledContent(item.key, value: item.value.display)
            }
          } header: {
            Text("Attached automatically")
          } footer: {
            if let note = reporter.options.privacyNote { Text(note) }
          }
        }
        .navigationTitle("Report a problem")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .cancellationAction) {
            Button("Cancel") {
              dictation.stop(why: "cancel")
              reporter.cancel()
            }
            .keyboardShortcut(reporter.options.dialogKeys ? .cancelAction : nil)
          }
          ToolbarItem(placement: .confirmationAction) {
            Button("Log it") { logIt(another: false) }
              .disabled(!reporter.flow.canLog || dictation.starting || dictation.processing)
              .keyboardShortcut(reporter.options.dialogKeys ? KeyboardShortcut(.return, modifiers: .command) : nil)
              .accessibilityIdentifier("report-log-it")
          }
        }
        .background {
          if reporter.options.dialogKeys {
            Button("Log it and another") { logIt(another: true) }
              .keyboardShortcut(.return, modifiers: [.command, .shift])
              .disabled(!reporter.flow.canLog || dictation.starting || dictation.processing)
              .opacity(0)
              .accessibilityHidden(true)
          }
        }
        .onAppear {
          noteFocused = true
          dictateIfCarried()  // `.recapture`: the fresh dialog of a "Log it and another" said while dictating
        }
        .onDisappear { dictation.stop(why: "closed") }  // a swipe down
        .bugKitBusy(reporter.flow.note.isEmpty ? nil : .unsent)
      }
    }

    private var micButton: some View {
      let busy = reporter.hooks.microphoneBusy(), stops = dictation.listening || dictation.starting
      return Button {
        dictation.toggle(note: reporter.flow.note) { reporter.flow.note = $0 }
      } label: {
        Image(systemName: stops ? "stop.circle.fill" : "mic.circle.fill")
          .font(.title)
          .symbolEffect(.pulse, isActive: dictation.listening)
          .foregroundStyle(dictation.listening ? Color.red : Color.accentColor)
      }
      .buttonStyle(.borderless)
      .disabled(
        (busy && !stops) || dictation.processing || reporter.flow.isSaving
      )
      .accessibilityLabel(
        stops
          ? "Stop dictating" : busy ? "Dictation is off while the microphone is in use" : "Speak the note"
      )
      .accessibilityIdentifier("report-dictate")
    }

    private func logIt(another: Bool) {
      let draft = reporter.flow.draft
      let speaking = dictation.busy, dictating = dictation.listening
      Task { @MainActor in
        if speaking {
          guard await dictation.finish(why: "log_it"), reporter.flow.isPresented,
            reporter.flow.draft == draft
          else { return }
        }
        guard await reporter.save(another: another, dictating: dictating)?.isSaved == true else { return }
        dictation.clearNotice()
        if another { noteFocused = true }
        dictateIfCarried()  // `.keepMoment`: this dialog is the fresh report
      }
    }

    /// #121 (CG #341): "Log it and another" while dictating keeps listening, into the fresh report's empty note.
    private func dictateIfCarried() {
      guard reporter.options.dictation, reporter.flow.takeDictateNext() else { return }
      guard dictation.startCarried(note: reporter.flow.note, onText: { reporter.flow.note = $0 }) else { return }
      reporter.hooks.logger("dictation_carried", [:])
    }
  }

  /// For when shaking is awkward (an iPad on a stand, a phone on a tripod).
  @available(iOSApplicationExtension, unavailable)
  public struct BugReportButton: View {
    @ObservedObject var reporter: BugReporter
    @Environment(\.bugReportProbe) private var probe
    let title: String

    public init(_ title: String = "Report a problem", reporter: BugReporter) {
      self.title = title; self.reporter = reporter
    }

    public var body: some View {
      Button {
        reporter.open(from: .button, in: BugReporter.keyWindow(of: probe?.window?.windowScene))
      } label: {
        Label(title, systemImage: "ladybug")
      }
    }
  }

  extension Notification.Name {
    /// Posted on iOS's own shake gesture, whatever holds first responder.
    static let bugKitShake = Notification.Name("BugKitShake")
  }

  // Every responder chain, a presented sheet's or alert's included, ends at its window (#62).
  extension UIWindow {
    override open func motionEnded(_ motion: UIEvent.EventSubtype, with event: UIEvent?) {
      if motion == .motionShake { NotificationCenter.default.post(name: .bugKitShake, object: self) }
      super.motionEnded(motion, with: event)
    }
  }

  /// A view placed in the modifier's hierarchy, so the modifier knows which window, and so scene, it lives in.
  private struct WindowProbe: UIViewRepresentable {
    let view: UIView
    func makeUIView(context: Context) -> UIView { view }
    func updateUIView(_ uiView: UIView, context: Context) {}
  }

  /// A view of no size that knows its window. It gets there after `onAppear`, so it can say when it has.
  private final class BugReportProbe: UIView {
    var onScene: ((UIWindowScene) -> Void)?
    override func didMoveToWindow() {
      super.didMoveToWindow()
      guard let scene = window?.windowScene, let onScene else { return }
      self.onScene = nil
      onScene(scene)
    }
  }

  /// The probe of the `.bugReporting` around a view. Through the environment, so a `BugReportButton` in a menu or a
  /// toolbar, where a view of its own would not be in a window, still knows its scene.
  private struct BugReportProbeKey: EnvironmentKey {
    static let defaultValue: UIView? = nil
  }

  extension EnvironmentValues {
    fileprivate var bugReportProbe: UIView? {
      get { self[BugReportProbeKey.self] }
      set { self[BugReportProbeKey.self] = newValue }
    }
  }

  @available(iOSApplicationExtension, unavailable)
  private struct BugReporting: ViewModifier {
    @ObservedObject var reporter: BugReporter
    @Environment(\.scenePhase) private var scenePhase
    @State private var probe = BugReportProbe()

    func body(content: Content) -> some View {
      content
        .environment(\.bugReportProbe, probe)
        .background {
          if reporter.options.commandI {
            Button("Report a problem") {
              reporter.open(from: .key, in: BugReporter.keyWindow(of: probe.window?.windowScene))
            }
            .keyboardShortcut("i", modifiers: .command)
            .opacity(0)
            .accessibilityHidden(true)
            .frame(width: 0, height: 0)
          }
        }
        .background(WindowProbe(view: probe).frame(width: 0, height: 0).accessibilityHidden(true))
        .onReceive(NotificationCenter.default.publisher(for: .bugKitShake)) { note in
          // Every scene's modifier hears every window's shake; answer only one from this scene.
          guard reporter.options.systemShake, let scene = probe.window?.windowScene,
            (note.object as? UIWindow)?.windowScene === scene
          else { return }
          reporter.hooks.logger("shake", ["source": "system"])
          reporter.open(from: .shake, in: note.object as? UIWindow)
        }
        .onAppear {
          let active = scenePhase == .active, scene = probe.window?.windowScene
          reporter.sceneActive(active, in: scene)
          if active, scene == nil { probe.onScene = { [weak reporter] in reporter?.sceneFound($0) } }
          reporter.runLaunchHooks()  // once per launch, however many scenes appear (bug-buu)
        }
        .onChange(of: scenePhase) { _, phase in
          reporter.sceneActive(phase == .active, in: probe.window?.windowScene)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIScene.didDisconnectNotification)) { note in
          if let scene = note.object as? UIScene { reporter.sceneClosed(scene) }
        }
    }
  }

  extension View {
    /// A shake (hard or, with `gentleShake`, gentle) or ⌘I opens the report dialog.
    @available(iOSApplicationExtension, unavailable)
    public func bugReporting(_ reporter: BugReporter) -> some View {
      modifier(BugReporting(reporter: reporter))
    }
  }
#endif
