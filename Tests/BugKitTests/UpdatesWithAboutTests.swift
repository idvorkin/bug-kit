// Story 035: an app may merge About into Updates. What the page is called and the order of its parts, for both.

import Testing
@testable import BugKit

@Test func updatesWithoutAboutIsUnchanged() {
  #expect(BugKitUpdatesPage.title(withAbout: false) == "Updates")
  #expect(BugKitUpdatesPage.parts(withAbout: false) == [.thisBuild, .installProblem, .status])
}

@Test func updatesWithAboutPutsWhatToActOnFirstAndAboutLast() {
  #expect(BugKitUpdatesPage.title(withAbout: true) == "About and updates")
  #expect(BugKitUpdatesPage.parts(withAbout: true) == [.installProblem, .status, .about])
}

/// A settings-only app that names no Cockpit has no Updates row; its merged row still opens About.
@Test func aMergedRowWithNoCockpitSettingStillOpensAbout() {
  #expect(BugKitUpdatesPage.row(hidesWithoutCockpit: true, hasCockpit: false, withAbout: false) == .none)
  #expect(BugKitUpdatesPage.row(hidesWithoutCockpit: true, hasCockpit: false, withAbout: true) == .aboutOnly)
  #expect(BugKitUpdatesPage.row(hidesWithoutCockpit: true, hasCockpit: true, withAbout: true) == .updates)
  #expect(BugKitUpdatesPage.row(hidesWithoutCockpit: false, hasCockpit: false, withAbout: false) == .updates)
}
