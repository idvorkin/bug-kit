//  Updates (story 035, #151): the shared screen. Up to date, or newer builds with Install for the newest and what
//  each newer build added; "Can't reach the Cockpit" with a copyable error when the list can't be read. iOS only:
//  an over-the-air install (`itms-services://`) exists only there.

#if canImport(UIKit) && os(iOS)
  import SwiftUI

  @available(*, deprecated, message: "Each app has one Build entry: BugKitBuildView")
  public struct BugKitUpdatesView: View {
    private let list: UpdatesList

    /// `cockpit`: the Cockpit's base URL (the app's own setting); nil shows "Can't reach the Cockpit".
    /// `about`: merges About into this page, for an app that wants one page rather than two: the update first, then
    /// About's rows and `extraRows` in place of "This build". Without it `extraRows` are not shown.
    /// `caution` (story 110): its sentence stands above the Install buttons.
    public init(
      cockpit: URL?, running: BugKitRunningBuild = BugKitRunningBuild(), logger: BugLogger? = nil,
      load: @escaping @Sendable (URL) async throws -> Data = BugKitUpdates.urlSessionLoad,
      about: BugKitAboutInfo? = nil, extraRows: [BugKitAboutRow] = [], caution: BugKitInstallCaution? = nil
    ) {
      list = UpdatesList(
        cockpit: cockpit, running: running, logger: logger, load: load, about: about, extraRows: extraRows,
        caution: caution)
    }

    public var body: some View { list }
  }

  /// The old Updates page, which the banner opens in an app without a Build entry.
  struct UpdatesList: View {
    private let cockpit: URL?
    private let running: BugKitRunningBuild
    private let logger: BugLogger?
    private let load: @Sendable (URL) async throws -> Data
    private let about: BugKitAboutInfo?
    private let extraRows: [BugKitAboutRow]
    private let caution: BugKitInstallCaution?
    @Environment(\.openURL) private var openURL
    @State private var source: BugKitUpdateMonitor.Source?
    @State private var result: Result<BugKitUpdateStatus, BugKitUpdatesFailure>?
    /// The list the status came from, for the branch-build wording (bug-0fb).
    @State private var index: CockpitBuildIndex?
    @StateObject private var installs = BugKitInstallTracker()
    /// Why no build may be installed now (story 103); nil when nothing is busy.
    @State private var waitLine: String?

    init(
      cockpit: URL?, running: BugKitRunningBuild, logger: BugLogger?,
      load: @escaping @Sendable (URL) async throws -> Data = BugKitUpdates.urlSessionLoad,
      about: BugKitAboutInfo?, extraRows: [BugKitAboutRow], caution: BugKitInstallCaution?
    ) {
      self.cockpit = cockpit; self.running = running; self.logger = logger; self.load = load
      self.about = about; self.extraRows = extraRows; self.caution = caution
    }

    private var monitor: BugKitUpdateMonitor {
      BugKitUpdateMonitor(cockpit: cockpit, running: running, load: load)
    }

    var body: some View {
      List {
        ForEach(BugKitUpdatesPage.parts(withAbout: about != nil), id: \.self) { part($0) }
      }
      .navigationTitle(BugKitUpdatesPage.titleKey(withAbout: about != nil))
      .accessibilityIdentifier("bugkit-updates")
      .refreshable { await refresh() }
      .task(id: monitor.source) {
        if source != monitor.source {
          source = monitor.source
          result = nil
          index = nil
        }
        await refresh()
      }
      .onReceive(NotificationCenter.default.publisher(for: BugKitUpdateMonitor.changed)) { change in
        if source == monitor.source, let index = monitor.index(from: change) {
          show(.success(index))
        }
      }
      .onReceive(NotificationCenter.default.publisher(for: BugKitBusy.changed)) { _ in
        waitLine = BugKitBusy.shared.waitLine
      }
    }

    @ViewBuilder private func part(_ part: BugKitUpdatesPage.Part) -> some View {
      switch part {
      case .thisBuild:
        Section("This build") {
          LabeledContent("Version", value: "\(running.version) (\(running.build))")
          LabeledContent("Commit", value: running.shortCommit ?? "Unknown")
          if running.dirty {
            Text("Includes local changes.").font(.caption).foregroundStyle(.secondary)
          }
        }
      case .installProblem:
        if installs.problem != nil {
          Section {
            BugKitInstallProblemView(tracker: installs, logger: logger, waits: waitLine != nil) { logger?("ui", $0) }
          }
        }
      case .status:
        if let waitLine {
          Section { Text(waitLine).accessibilityIdentifier("bugkit-updates-waits") }
        }
        switch source == monitor.source ? result : nil {
        case nil:
          Section {
            HStack {
              ProgressView(); Text("Checking the Cockpit…")
            }
          }
        case .failure(let failure)?:
          Section {
            BugProblemView(problem: failure.problem(build: running.buildLine), logger: logger)
            Button("Retry") { Task { await refresh() } }
          }
        case .success(let status)?:
          if let index { statusSections(status, index: index) }
        }
      case .about:
        if let about { BugKitAboutSections(info: about, extraRows: extraRows) }
      }
    }

    // No identifier on a Section: it would take the place of those of the rows inside it, Install's too.
    @ViewBuilder private func statusSections(_ status: BugKitUpdateStatus, index: CockpitBuildIndex) -> some View {
      switch status {
      case .upToDate(let listing):
        Section {
          let title = BugKitUpdatesPage.upToDateTitle(running: running, index: index, ordinary: "Up to date")
          Label(LocalizedStringKey(title), systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            .accessibilityIdentifier("bugkit-updates-up-to-date")
          Text(BugKitUpdatesPage.upToDateLine(listing, running: running, index: index))
            .font(.caption).foregroundStyle(.secondary)
        }
      case .behind(let newer):
        Section {
          Label(
            newer.count == 1 ? "A newer build is on the Cockpit" : "\(newer.count) newer builds are on the Cockpit",
            systemImage: "arrow.down.circle"
          )
          .accessibilityIdentifier("bugkit-updates-behind")
          Text("The Cockpit keeps one build a day for a week, so this counts kept builds, not commits.")
            .font(.caption).foregroundStyle(.secondary)
          installNewest(newer, index: index)
        }
        buildList(newer, title: "Newer builds", index: index)
      case .notListed(let builds):
        Section {
          Group {
            if BugKitUpdates.isBranchBuild(running: running, index: index) {
              Text("This is a branch build. Updates offers main's builds only.")
            } else {
              Text(
                "This build isn't one of main's builds on the Cockpit (a local or branch build, or older than its page keeps)."
              )
            }
          }
          .accessibilityIdentifier("bugkit-updates-not-listed")
          installNewest(builds, index: index)
        }
        buildList(builds, title: "Builds on the Cockpit", index: index)
      case .cantCompare(let builds):
        Section {
          Text(LocalizedStringKey(BugKitUpdatesPage.comparisonLine(running: running, index: index)))
            .accessibilityIdentifier("bugkit-updates-cant-compare")
          installNewest(builds, index: index)
        }
        buildList(builds, title: "Builds on the Cockpit", index: index)
      case .noBuilds:
        Section {
          Group {
            if BugKitUpdates.onlyBranchBuilds(running: running, index: index) {
              Text("The Cockpit has only branch builds of this app; Updates offers main's builds only.")
            } else {
              Text("The Cockpit has no builds of this app.")
            }
          }
          .accessibilityIdentifier("bugkit-updates-no-builds")
        }
      }
    }

    @ViewBuilder private func installNewest(_ builds: [BugKitNewerBuild], index: CockpitBuildIndex) -> some View {
      if let line = BugKitUpdatesPage.cautionLine(caution, above: builds) {
        Text(line)
      }
      if let newest = BugKitUpdatesPage.newestToInstall(running: running, index: index) {
        installButton(newest, title: "Install the newest", id: "bugkit-updates-install-newest")
      } else if BugKitUpdates.comparesByNumber(running, in: index),
        !BugKitUpdates.isBranchBuild(running: running, index: index)
      {
        Text(LocalizedStringKey(BugKitUpdatesPage.upToDateTitle(running: running, index: index)))
      }
    }

    @ViewBuilder private func buildList(
      _ builds: [BugKitNewerBuild], title: String, index: CockpitBuildIndex
    ) -> some View {
      Section(title) {
        ForEach(builds) { entry in
          VStack(alignment: .leading, spacing: 4) {
            HStack {
              Text(entry.build.versionAndBuild).font(.headline)
              Spacer()
              if let date = entry.build.builtDate {
                Text(date, format: .dateTime.month().day().hour().minute()).font(.caption).foregroundStyle(.secondary)
              }
            }
            if BugKitUpdates.commit(of: entry.build) != nil, let sha = entry.build.shortSHA {
              Text(sha + (entry.build.dirty == true ? "-dirty" : "")).font(.caption.monospaced())
                .foregroundStyle(.secondary)
            } else {
              Text("Commit unknown").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(entry.notes) { note in
              ForEach(Array(note.lines.enumerated()), id: \.offset) { _, line in Text(line).font(.subheadline.bold()) }
            }
            if entry.added.isEmpty, entry.notes.isEmpty {
              Text("No story changes listed.").font(.caption).foregroundStyle(.secondary)
            } else {
              ForEach(WhatsNewChange.rows(entry.added)) { row in
                VStack(alignment: .leading, spacing: 1) {
                  Text("• " + row.text).font(.subheadline)
                  if let count = row.count { Text(count).font(.caption2).foregroundStyle(.secondary) }
                }
              }
            }
            installButton(
              entry.build,
              title: BugKitUpdates.installTitle(
                entry.build, older: BugKitUpdates.isOlder(entry.build, than: running, in: index),
                otherwise: "Install this build")
            ).font(.caption)
          }
          .padding(.vertical, 2)
        }
      }
    }

    /// `id`: the accessibility identifier; a build's own row uses `bugkit-updates-install-<name>`, so the status
    /// section's "Install the newest" names itself apart.
    @ViewBuilder private func installButton(_ build: CockpitBuild, title: String, id: String? = nil) -> some View {
      if build.installURL != nil {
        Button(title) {
          logger?("ui", ["action": .string("install_update"), "build": .string(build.name)])
          monitor.markAsked(build)
          installs.install(build, cockpit: cockpit, running: running, openURL: openURL) { logger?("ui", $0) }
        }
        .buttonStyle(.borderless)
        .disabled(waitLine != nil)
        .accessibilityIdentifier(id ?? "bugkit-updates-install-\(build.name)")
      }
    }

    @discardableResult
    private func show(
      _ fetched: Result<CockpitBuildIndex, BugKitUpdatesFailure>
    ) -> Result<
      BugKitUpdateStatus, BugKitUpdatesFailure
    > {
      index = try? fetched.get()
      let outcome = fetched.map { BugKitUpdates.status(running: running, index: $0) }
      result = outcome
      return outcome
    }

    private func refresh() async {
      waitLine = BugKitBusy.shared.waitLine
      guard let fetched = await monitor.check(), source == monitor.source else { return }
      let outcome = show(fetched)
      var fields: [String: JSONValue] = ["action": .string("check_updates")]
      switch outcome {
      case .success(.upToDate): fields["status"] = .string("up_to_date")
      case .success(.behind(let newer)):
        fields["status"] = .string("behind"); fields["behind"] = .int(newer.count)
      case .success(.notListed): fields["status"] = .string("not_listed")
      case .success(.cantCompare): fields["status"] = .string("cant_compare")
      case .success(.noBuilds): fields["status"] = .string("no_builds")
      case .failure(let failure): fields["status"] = .string("unreachable"); fields["reason"] = .string(failure.reason)
      }
      logger?("ui", fields)
    }
  }

  /// Place inside a Settings NavigationStack. When you pass `about`, this link replaces `BugKitAboutLink`.
  @available(*, deprecated, message: "Each app has one Build entry: BugKitBuildLink")
  public struct BugKitUpdatesLink: View {
    private let cockpit: URL?
    private let running: BugKitRunningBuild
    private let logger: BugLogger?
    /// Only the Info.plist initializer hides Updates when the Cockpit address is missing.
    private let hideWithoutCockpit: Bool
    private let about: BugKitAboutInfo?
    private let extraRows: [BugKitAboutRow]
    private let caution: BugKitInstallCaution?

    /// `about` and `extraRows`: one row and one page for About and Updates (`BugKitUpdatesView`), in place of
    /// `BugKitAboutLink`. `caution`: the one `.bugKitUpdates(…)` gets.
    public init(
      cockpit: URL?, running: BugKitRunningBuild = BugKitRunningBuild(), logger: BugLogger? = nil,
      about: BugKitAboutInfo? = nil, extraRows: [BugKitAboutRow] = [], caution: BugKitInstallCaution? = nil
    ) {
      self.cockpit = cockpit; self.running = running; self.logger = logger; self.hideWithoutCockpit = false
      self.about = about; self.extraRows = extraRows; self.caution = caution
    }

    /// Settings-only: the Cockpit comes from the app's Info.plist key `BugKitCockpitURL`
    /// (`BugKitUpdates.cockpitURL(infoDictionary:)`); without a usable value it shows no Updates row,
    /// and with `about` a plain About row.
    public init(
      logger: BugLogger? = nil, bundle: Bundle = .main, about: BugKitAboutInfo? = nil,
      extraRows: [BugKitAboutRow] = [], caution: BugKitInstallCaution? = nil
    ) {
      self.cockpit = BugKitUpdates.cockpitURL(infoDictionary: bundle.infoDictionary ?? [:])
      self.running = BugKitRunningBuild(bundle: bundle); self.logger = logger; self.hideWithoutCockpit = true
      self.about = about; self.extraRows = extraRows; self.caution = caution
    }

    public var body: some View {
      switch BugKitUpdatesPage.row(hidesWithoutCockpit: hideWithoutCockpit, hasCockpit: cockpit != nil, about: about) {
      case .none: EmptyView()
      case .aboutOnly(let info): BugKitAboutLink(info: info, extraRows: extraRows)
      case .updates:
        NavigationLink {
          BugKitUpdatesView(
            cockpit: cockpit, running: running, logger: logger, about: about, extraRows: extraRows, caution: caution)
        } label: {
          Label(
            BugKitUpdatesPage.titleKey(withAbout: about != nil),
            systemImage: about == nil ? "arrow.down.app" : "info.circle")
        }
        .accessibilityIdentifier("bugkit-updates-link")
      }
    }
  }
#endif
