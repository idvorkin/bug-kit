// Story 035: an app may merge About into Updates. What the page is called and the order of its parts, for both.

import Testing
@testable import BugKit

#if canImport(SwiftUI)
  import SwiftUI
#endif

@Test func updatesWithoutAboutIsUnchanged() {
  #expect(BugKitUpdatesPage.title(withAbout: false) == "Updates")
  #expect(BugKitUpdatesPage.parts(withAbout: false) == [.thisBuild, .installProblem, .status])
}

@Test func updatesWithAboutPutsWhatToActOnFirstAndAboutLast() {
  #expect(BugKitUpdatesPage.title(withAbout: true) == "About and updates")
  #expect(BugKitUpdatesPage.parts(withAbout: true) == [.installProblem, .status, .about])
}

#if canImport(SwiftUI)
  /// Both titles are localized keys, so an app that passes no About and translates "Updates" sees what it saw before.
  @Test func bothTitlesAreLookedUpAsLocalizedKeys() {
    #expect(BugKitUpdatesPage.titleKey(withAbout: false) == LocalizedStringKey("Updates"))
    #expect(BugKitUpdatesPage.titleKey(withAbout: true) == LocalizedStringKey("About and updates"))
  }
#endif

/// A settings-only app that names no Cockpit has no Updates row; its merged row still opens the About it was given.
@Test func aMergedRowWithNoCockpitSettingStillOpensAbout() {
  let about = BugKitAboutInfo(infoDictionary: ["CFBundleName": "Sample"])
  #expect(BugKitUpdatesPage.row(hidesWithoutCockpit: true, hasCockpit: false, about: nil) == .none)
  #expect(BugKitUpdatesPage.row(hidesWithoutCockpit: true, hasCockpit: false, about: about) == .aboutOnly(about))
  #expect(BugKitUpdatesPage.row(hidesWithoutCockpit: true, hasCockpit: true, about: about) == .updates)
  #expect(BugKitUpdatesPage.row(hidesWithoutCockpit: false, hasCockpit: false, about: nil) == .updates)
}
