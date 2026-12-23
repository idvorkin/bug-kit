import Foundation

/// Which browser windows are private, told from what Accessibility reads of a window: its app's bundle id, its title
/// and, for Safari, its toolbar (story 090). An app that logs or shares what is in front asks here first.
/// Pure rules on strings: reading the window is the app's part.
public enum PrivateBrowsing {
  /// What the browsers put at the end of a private window's title, as Accessibility reads it.
  /// Seen 2026-11-21: Edge "Example Domain - Microsoft Edge (InPrivate)", Chrome "… - Google Chrome (Incognito)".
  /// Not seen: Brave's "(Private)" and Firefox's "Private Browsing", nor any private window of Arc or Vivaldi, so
  /// theirs may go unrecognised. Safari marks its windows differently: see `safariProfile(toolbarIdentifier:)`.
  /// Every marker here, and Safari's and DuckDuckGo's below, is the English one; other languages are not checked.
  public static let titleMarkers = ["(InPrivate)", "(Incognito)", "(Private)", "Private Browsing"]

  /// The browsers whose titles are checked, with their beta, dev and canary builds (`<id>.<channel>`).
  /// Being listed does not mean its private windows were seen: see `titleMarkers`.
  /// Other apps are never private: a document called "Budget (Private)" keeps its title.
  public static let browsers = [
    "com.microsoft.edgemac", "com.google.Chrome", "com.brave.Browser", "org.mozilla",
    "company.thebrowser.Browser", "com.apple.Safari", "com.apple.SafariTechnologyPreview", "com.vivaldi.Vivaldi",
    "com.duckduckgo.macos.browser",
  ]

  /// DuckDuckGo titles a Fire window this, whatever page it shows (seen 2026-11-29, version 1.x).
  public static let duckDuckGoFireTitle = "Fire Window"

  /// Safari's private profile, as its toolbar names it and as its window titles start ("Private — Start Page").
  public static let safariPrivateProfile = "Private"

  public static func isBrowser(bundle: String?) -> Bool {
    guard let bundle else { return false }
    return browsers.contains { bundle == $0 || bundle.hasPrefix($0 + ".") }
  }

  /// Safari and its own builds (`com.apple.Safari.<channel>`). Safari Technology Preview is its own app
  /// (`com.apple.SafariTechnologyPreview`), assumed (not verified) to have the same toolbar and titles.
  public static func isSafari(bundle: String?) -> Bool {
    guard let bundle else { return false }
    return bundle == "com.apple.Safari" || bundle.hasPrefix("com.apple.Safari.")
      || bundle == "com.apple.SafariTechnologyPreview"
  }

  /// The profile in a Safari window's tab-group button identifier. Seen 2026-11-22 on Safari 26:
  /// "TabGroupPickerButton?Profile=Private&Icon=hammer.fill" for a private window, "…Profile=Personal&…" otherwise.
  public static func safariProfile(toolbarIdentifier: String?) -> String? {
    guard let id = toolbarIdentifier, id.hasPrefix("TabGroupPickerButton?"),
      let query = id.split(separator: "?", maxSplits: 1).last
    else { return nil }
    for pair in query.split(separator: "&") {
      let kv = pair.split(separator: "=", maxSplits: 1)
      if kv.count == 2, kv[0] == "Profile" { return String(kv[1]).removingPercentEncoding ?? String(kv[1]) }
    }
    return nil
  }

  /// Whether the window is recognised as private. A browser window with no title is not; `withholds` keeps it back.
  /// `profile`: Safari's window profile from its toolbar, when it could be read.
  public static func isPrivate(bundle: String?, title: String?, profile: String? = nil) -> Bool {
    guard isBrowser(bundle: bundle) else { return false }
    if isSafari(bundle: bundle) {
      // With profiles Safari starts every title with the profile's name and an em dash.
      if profile == safariPrivateProfile { return true }
      if title?.hasPrefix(safariPrivateProfile + " — ") == true { return true }
    }
    if bundle == "com.duckduckgo.macos.browser", title == duckDuckGoFireTitle { return true }
    guard let title = title?.trimmingCharacters(in: .whitespaces) else { return false }
    return titleMarkers.contains { title.hasSuffix($0) }
  }

  /// Whether to keep a window's contents back: a private one, and also a browser window with no title, which cannot
  /// be told apart. For an app about to share what the window shows.
  public static func withholds(bundle: String?, title: String?, profile: String? = nil) -> Bool {
    guard isBrowser(bundle: bundle) else { return false }
    guard let title, !title.trimmingCharacters(in: .whitespaces).isEmpty else { return true }
    return isPrivate(bundle: bundle, title: title, profile: profile)
  }

  /// The title and URL to store for a window: both nil for a private one. A browser window with no title keeps its
  /// URL and is not marked private; an app that must not store that URL checks `withholds` too.
  public static func redact(
    bundle: String?, title: String?, url: String?, profile: String? = nil
  ) -> (
    title: String?, url: String?, isPrivate: Bool
  ) {
    isPrivate(bundle: bundle, title: title, profile: profile) ? (nil, nil, true) : (title, url, false)
  }
}
