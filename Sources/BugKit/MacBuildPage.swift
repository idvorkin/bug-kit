//  The Mac's Build page (story 105): the iPhone's (BuildUI.swift), except that here the build in Applications is what
//  waits, and restarting is what installs it.

#if os(macOS) || targetEnvironment(macCatalyst)
  import SwiftUI

  struct MacBuildPage: View {
    @ObservedObject var updater: BugKitMacUpdater

    var body: some View {
      let page = updater.page
      NavigationStack {
        Form {
          BugKitBuildThisSection(page: page)
          Section { status }
          BugKitBuildNewsSection(page: page, entry: updater.build)
          BugKitBuildDetailsSection(page: page) { _, _ in EmptyView() }
        }
        .formStyle(.grouped)
        .navigationTitle(Text(verbatim: page.title))
        .accessibilityIdentifier("bugkit-build")
      }
      .frame(minWidth: 380, minHeight: 320)
      .onAppear { updater.look() }
    }

    @ViewBuilder private var status: some View {
      switch updater.status {
      case .ready(let words):
        HStack {
          Label(words.title, systemImage: "arrow.down.app.fill").font(.headline)
          Spacer()
          Button(words.button) { updater.press(from: .build) }
            .buttonStyle(.borderedProminent)
            .disabled(updater.waitLine != nil || updater.restarting)
            .accessibilityIdentifier("bugkit-build-restart")
        }
        if let line = updater.waitLine ?? updater.refusal { Text(line).foregroundStyle(.secondary) }
        if let problem = updater.problem { BugProblemView(problem: problem, logger: updater.logger) }
      case .upToDate:
        // No list: the update helper asks the Cockpit, and this page only reads what it put in Applications.
        let title = BugKitUpdatesPage.upToDateTitle(
          running: updater.build.running, index: CockpitBuildIndex(builds: []))
        Label(LocalizedStringKey(title), systemImage: "checkmark.circle.fill").foregroundStyle(.green)
      case .unreadable:
        BugProblemView(
          problem: BugProblem(
            message: "Can't read the build in Applications", context: "BugKitMacUpdater.readInPlace",
            build: updater.build.running.buildLine,
            extra: ["app": .string(Bundle.main.bundleURL.lastPathComponent)], autoFile: false),
          logger: updater.logger)
        Button("Retry") { updater.look() }
      case .fixed(let why):
        Text(why).foregroundStyle(.secondary)
      }
    }
  }
#endif
