//  The Build entry's SwiftUI side (story 035): the row "Build 412 · 415 is ready" and the page it opens. What's new and
//  Details are for every platform that folds; the row and the page are for iPhone and iPad, where iOS installs over the
//  air.

#if canImport(SwiftUI) && !os(watchOS)
  import SwiftUI

  /// The build that is running, on top whatever the Cockpit says.
  struct BugKitBuildThisSection: View {
    let page: BugKitBuildPage

    var body: some View {
      Section("This build") {
        LabeledContent("Version", value: page.version)
        LabeledContent("Built") {
          if let built = page.built {
            Text(built, format: .dateTime.year().month().day().hour().minute())
          } else {
            Text("Unknown")
          }
        }
      }
    }
  }

  struct BugKitBuildNewsSection: View {
    let page: BugKitBuildPage
    let entry: BugKitBuildEntry

    private var logger: BugLogger {
      let silent: BugLogger = { _, _ in }
      return entry.logger ?? silent
    }
    /// "Fixed in this build" is true only of this build's own changes.
    private var reports: [BugReport] { page.news.newer == nil ? entry.reports : [] }

    var body: some View {
      let news = page.news
      Section(news.newer == nil ? "What's new in this build" : "What's new since this build") {
        if news.notes.isEmpty, news.items.isEmpty {
          Text("No changes listed.").foregroundStyle(.secondary)
        }
        WhatsNewRows(notes: news.notes, rows: WhatsNewChange.rows(news.items), reports: reports, logger: logger)
        if let month = news.month {
          NavigationLink("Everything new this month") {
            WhatsNewView(feed: month, reports: reports, logger: logger, from: "build")
          }
          .accessibilityIdentifier("bugkit-build-whats-new-all")
        }
      }
    }
  }

  /// Closed until tapped. `keptBuild` shows a build the Cockpit still has, with what installs it; true for an older one.
  struct BugKitBuildDetailsSection<KeptBuild: View>: View {
    let page: BugKitBuildPage
    @ViewBuilder let keptBuild: (CockpitBuild, Bool) -> KeptBuild

    var body: some View {
      Section {
        DisclosureGroup {
          ForEach(page.details.indices, id: \.self) { detail(page.details[$0]) }
        } label: {
          Text("Details").accessibilityIdentifier("bugkit-build-details")
        }
      }
    }

    @ViewBuilder private func detail(_ detail: BugKitBuildPage.Detail) -> some View {
      switch detail {
      case .commit(let commit?, let url?): LabeledContent("Commit") { Link(commit, destination: url) }
      case .commit(let commit, _): LabeledContent("Commit", value: commit ?? "Unknown")
      case .localChanges:
        Text("Includes changes that are in no commit.").font(.caption).foregroundStyle(.secondary)
      case .repository(let url): Link("Repository on GitHub", destination: url)
      case .app(let row): LabeledContent(row.title, value: row.value)
      case .build(let build, let older): keptBuild(build, older)
      case .licence(let licence):
        NavigationLink(licence.name) {
          ScrollView {
            Text(licence.text).font(.footnote).textSelection(.enabled)
              .frame(maxWidth: .infinity, alignment: .leading).padding()
          }
          .navigationTitle(licence.name)
        }
      }
    }
  }
#endif

#if canImport(UIKit) && os(iOS) && !targetEnvironment(macCatalyst)
  /// The app's one Build row, inside a `NavigationStack`: "Build 412", or "Build 412 · 415 is ready" in the app's tint,
  /// also after the banner was closed. It takes the place of `BugKitAboutLink`, `BugKitUpdatesLink` and a What's new row.
  public struct BugKitBuildLink: View {
    private let entry: BugKitBuildEntry
    @State private var newest: CockpitBuild?

    public init(_ entry: BugKitBuildEntry) { self.entry = entry }

    private var monitor: BugKitUpdateMonitor {
      BugKitUpdateMonitor(cockpit: entry.cockpit, running: entry.running, logger: entry.logger)
    }

    public var body: some View {
      NavigationLink {
        BugKitBuildView(entry)
      } label: {
        Label {
          Text(verbatim: BugKitUpdates.entryLine(running: entry.running, newest: newest))
            .foregroundStyle(newest == nil ? AnyShapeStyle(.primary) : AnyShapeStyle(.tint))
        } icon: {
          Image(systemName: newest == nil ? "info.circle" : "arrow.down.app.fill")
        }
      }
      .accessibilityIdentifier("bugkit-build-link")
      .onAppear { newest = monitor.newest }
      .onReceive(NotificationCenter.default.publisher(for: BugKitUpdateMonitor.changed)) { _ in
        newest = monitor.newest
      }
      .task(id: monitor.source) {
        newest = monitor.newest
        await monitor.checkIfDue(.entry)
      }
    }
  }

  /// "Build 412": this build's version and date, a newer build with Install, then what's new, then the details, closed. Inside a
  /// `NavigationStack`; `BugKitBuildLink` and the banner open it.
  public struct BugKitBuildView: View {
    private let entry: BugKitBuildEntry
    private let load: @Sendable (URL) async throws -> Data
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var source: BugKitUpdateMonitor.Source?
    @State private var fetched: Result<CockpitBuildIndex, BugKitUpdatesFailure>?
    @State private var remembered: CockpitBuild?
    @StateObject private var installs = BugKitInstallTracker()
    /// The build whose Install was tapped last, so a problem stands beside that button.
    @State private var asked: CockpitBuild?
    /// Why no build may be installed now (story 103); nil when nothing is busy.
    @State private var waitLine: String?

    public init(
      _ entry: BugKitBuildEntry, load: @escaping @Sendable (URL) async throws -> Data = BugKitUpdates.urlSessionLoad
    ) {
      self.entry = entry; self.load = load
    }

    private var monitor: BugKitUpdateMonitor {
      BugKitUpdateMonitor(cockpit: entry.cockpit, running: entry.running, logger: entry.logger, load: load)
    }

    public var body: some View {
      let current = source == monitor.source
      let page = BugKitBuildPage(entry, remembered: current ? remembered : nil, fetched: current ? fetched : nil)
      List {
        ForEach(page.parts, id: \.self) { part in
          switch part {
          // No identifier on a Section: it would take the place of those of the rows inside it, Install's too.
          case .thisBuild: BugKitBuildThisSection(page: page)
          case .status: Section { status(page) }
          case .whatsNew: BugKitBuildNewsSection(page: page, entry: entry)
          case .details: BugKitBuildDetailsSection(page: page) { keptBuild($0, older: $1) }
          }
        }
      }
      .navigationTitle(Text(verbatim: page.title))
      .accessibilityIdentifier("bugkit-build")
      .refreshable { await refresh() }
      .onAppear {
        remembered = monitor.newest
        waitLine = BugKitBusy.shared.waitLine
      }
      .task(id: monitor.source) {
        if source != monitor.source {
          source = monitor.source
          fetched = nil
          remembered = monitor.newest
        }
        await refresh()
      }
      .onReceive(NotificationCenter.default.publisher(for: BugKitUpdateMonitor.changed)) { change in
        remembered = monitor.newest
        if entry.offersUpdates, source == monitor.source, let index = monitor.index(from: change) {
          fetched = .success(index)
        }
      }
      .onReceive(NotificationCenter.default.publisher(for: BugKitBusy.changed)) { _ in
        waitLine = BugKitBusy.shared.waitLine
      }
    }

    @ViewBuilder private func status(_ page: BugKitBuildPage) -> some View {
      switch page.status {
      case .checking:
        HStack {
          ProgressView(); Text("Checking the Cockpit…")
        }
      case .ready(let build):
        buttonRow {
          readyLabel(build).frame(maxWidth: .infinity, alignment: .leading)
          installButton(build, id: "bugkit-updates-install-newest").buttonStyle(.borderedProminent)
        }
        if let caution = entry.caution {
          Text(caution.sentence).accessibilityIdentifier("bugkit-build-caution")
        }
        if let waitLine { Text(waitLine).accessibilityIdentifier("bugkit-updates-waits") }
      case .upToDate(let listing):
        VStack(alignment: .leading, spacing: 4) {
          if case .success(let index)? = fetched {
            let title = BugKitUpdatesPage.upToDateTitle(running: entry.running, index: index)
            Label(LocalizedStringKey(title), systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            Text(BugKitUpdatesPage.upToDateLine(listing, running: entry.running, index: index))
              .font(.caption).foregroundStyle(.secondary)
          }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("bugkit-updates-up-to-date")
      case .branchBuild: Text("This is a branch build. Only main's builds are offered here.")
      case .cantTell: Text("This build can't be compared with the Cockpit's builds. They are under Details.")
      case .noBuilds(onlyBranches: true):
        Text("The Cockpit has only branch builds of this app. Only main's builds are offered here.")
      case .noBuilds(onlyBranches: false): Text("The Cockpit has no builds of this app.")
      case .unreachable(let failure):
        BugProblemView(problem: failure.problem(build: entry.running.buildLine), logger: entry.logger)
        Button("Retry") { Task { await refresh() } }.accessibilityIdentifier("bugkit-build-retry")
      }
      if installs.problem != nil, !page.keeps(asked) { installProblem }
    }

    /// A build with its button beside it, or under it at the largest text sizes.
    private func buttonRow(@ViewBuilder _ content: () -> some View) -> some View {
      let row =
        textSize.isAccessibilitySize
        ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout())
      return row { content() }
    }

    private func readyLabel(_ build: CockpitBuild) -> some View {
      Label {
        Text(verbatim: BugKitUpdates.readyLine(build))
      } icon: {
        Image(systemName: "arrow.down.app.fill").foregroundStyle(.tint)
      }
      .font(.headline)
      .accessibilityIdentifier("bugkit-build-ready")
    }

    private var installProblem: some View {
      BugKitInstallProblemView(tracker: installs, logger: entry.logger, waits: waitLine != nil) {
        entry.logger?("ui", $0)
      }
    }

    private func keptBuild(_ build: CockpitBuild, older: Bool) -> some View {
      VStack(alignment: .leading, spacing: 4) {
        buttonRow {
          VStack(alignment: .leading, spacing: 1) {
            Text(verbatim: BugKitUpdates.label(build))
            if let date = build.builtDate {
              Text(date, format: .dateTime.month().day().hour().minute()).font(.caption).foregroundStyle(.secondary)
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          if build.installURL != nil {
            installButton(build, older: older, id: "bugkit-updates-install-\(build.name)").buttonStyle(.borderless)
          }
        }
        if build.installURL != nil {
          if let caution = entry.caution { Text(caution.sentence).font(.caption).foregroundStyle(.secondary) }
          if let waitLine { Text(waitLine).font(.caption).foregroundStyle(.secondary) }
        }
        if installs.problem != nil, asked == build { installProblem }
      }
    }

    private func installButton(_ build: CockpitBuild, older: Bool = false, id: String) -> some View {
      Button(BugKitUpdates.installTitle(build, older: older, otherwise: "Install")) {
        entry.logger?("ui", ["action": .string("install_update"), "build": .string(build.name)])
        monitor.markAsked(build)
        asked = build
        installs.install(build, cockpit: entry.cockpit, running: entry.running, openURL: openURL) {
          entry.logger?("ui", $0)
        }
      }
      .disabled(waitLine != nil)
      .accessibilityLabel(
        Text(
          verbatim: BugKitUpdates.installTitle(
            build, older: older, otherwise: "Install \(BugKitUpdates.label(build))"))
      )
      .accessibilityIdentifier(id)
    }

    private func refresh() async {
      guard entry.offersUpdates, let answer = await monitor.check(), source == monitor.source else { return }
      fetched = answer
      var fields: [String: JSONValue] = ["action": .string("check_updates")]
      switch answer {
      case .success(let index):
        fields.merge(
          BugKitUpdateMonitor.fields(BugKitUpdates.status(running: entry.running, index: index)),
          uniquingKeysWith: { $1 })
      case .failure(let failure):
        fields["status"] = .string("unreachable"); fields["reason"] = .string(failure.reason)
      }
      entry.logger?("ui", fields)
    }
  }
#endif
