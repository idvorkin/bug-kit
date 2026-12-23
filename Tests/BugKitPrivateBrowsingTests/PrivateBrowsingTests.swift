import BugKitPrivateBrowsing
import Testing

// Story 090. The Edge, Chrome, Safari and DuckDuckGo markers are the ones read from real windows, in English (dates in
// PrivateBrowsing). Firefox's title and Safari Technology Preview's profile are assumed, not read from a real window.
private let edge = "com.microsoft.edgemac"
private let chrome = "com.google.Chrome"
private let safari = "com.apple.Safari"
private let duckDuckGo = "com.duckduckgo.macos.browser"
private let url = "https://example.com/"

@Test(arguments: [
  (edge, "Example Domain - Microsoft Edge (InPrivate)"),
  ("com.microsoft.edgemac.Dev", "Example Domain - Microsoft Edge Dev (InPrivate)"),
  (chrome, "Example Domain - Google Chrome (Incognito)"),
  ("org.mozilla.firefox", "Example — Private Browsing"),
  (duckDuckGo, "Fire Window"),
])
func aPrivateWindowLosesItsTitleAndURL(bundle: String, title: String) {
  let kept = PrivateBrowsing.redact(bundle: bundle, title: title, url: url)
  #expect(kept.title == nil && kept.url == nil && kept.isPrivate)
  #expect(PrivateBrowsing.isPrivate(bundle: bundle, title: title))
  #expect(PrivateBrowsing.withholds(bundle: bundle, title: title))
}

// The marker counts only at the end, where the browser puts it, not inside a page's own title.
@Test(arguments: [
  (edge, "Cockpit - Microsoft Edge"),
  (edge, "Why (Incognito) mode leaks - Microsoft Edge"),
  (duckDuckGo, "Example Domain"),
])
func aNormalWindowKeepsThem(bundle: String, title: String) {
  let kept = PrivateBrowsing.redact(bundle: bundle, title: title, url: url)
  #expect(kept.title == title && kept.url == url && !kept.isPrivate)
  #expect(!PrivateBrowsing.withholds(bundle: bundle, title: title))
}

@Test(
  arguments: [
    ("com.microsoft.Excel", "Budget (Private)"),
    ("com.apple.Notes", "Fire Window"),
    ("com.google.ChromeRemoteDesktop", "Notes (Private)"),
    (nil, "Example Domain - Microsoft Edge (InPrivate)"),
    ("com.apple.Notes", nil),
  ] as [(String?, String?)])
func onlyBrowsersHavePrivateWindows(bundle: String?, title: String?) {
  let kept = PrivateBrowsing.redact(bundle: bundle, title: title, url: url)
  #expect(kept.title == title && kept.url == url && !kept.isPrivate)
  #expect(!PrivateBrowsing.withholds(bundle: bundle, title: title))
}

@Test(arguments: [nil, "", "  "] as [String?])
func aBrowserWindowWithNoTitleIsWithheldButNotCalledPrivate(title: String?) {
  #expect(!PrivateBrowsing.isPrivate(bundle: edge, title: title))
  #expect(PrivateBrowsing.withholds(bundle: edge, title: title))
}

@Test func safarisProfileIsReadFromItsToolbar() {
  func profile(_ id: String?) -> String? { PrivateBrowsing.safariProfile(toolbarIdentifier: id) }
  #expect(profile("TabGroupPickerButton?Profile=Private&Icon=hammer.fill") == "Private")
  #expect(profile("TabGroupPickerButton?Profile=Personal&Icon=person.fill") == "Personal")
  #expect(profile("TabGroupPickerButton?Icon=person.fill&Profile=Side%20Work") == "Side Work")
  #expect(profile("SidebarButton") == nil)
  #expect(profile(nil) == nil)
}

@Test func aSafariWindowIsPrivateByItsProfileOrItsTitle() {
  // By the toolbar's profile, whatever the title.
  #expect(PrivateBrowsing.isPrivate(bundle: safari, title: "Example Domain", profile: "Private"))
  #expect(PrivateBrowsing.isPrivate(bundle: "com.apple.SafariTechnologyPreview", title: "x", profile: "Private"))
  #expect(PrivateBrowsing.withholds(bundle: safari, title: "Example Domain", profile: "Private"))
  // By the title alone, when the toolbar could not be read.
  #expect(PrivateBrowsing.isPrivate(bundle: safari, title: "Private — Start Page"))
  // A normal window, and a page whose own title starts with "Private".
  #expect(!PrivateBrowsing.isPrivate(bundle: safari, title: "Personal — Example Domain", profile: "Personal"))
  #expect(!PrivateBrowsing.isPrivate(bundle: safari, title: "Private equity - Wikipedia"))
  // Another browser's "Private —" title is not Safari's marker.
  #expect(!PrivateBrowsing.isPrivate(bundle: chrome, title: "Private — notes - Google Chrome"))
}

@Test func safariIsToldFromAppsWithASimilarBundleID() {
  #expect(PrivateBrowsing.isSafari(bundle: safari))
  #expect(PrivateBrowsing.isSafari(bundle: "com.apple.SafariTechnologyPreview"))
  #expect(!PrivateBrowsing.isSafari(bundle: "com.apple.SafariServices"))
  #expect(!PrivateBrowsing.isSafari(bundle: nil))
}
