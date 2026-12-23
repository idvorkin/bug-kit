# Private browsing

Stories 090–099: telling a private browser window from a normal one, for the Mac apps that note or share what is in
front. Two of our Mac apps had a copy each of the same rules. They are `BugKitPrivateBrowsing`, a library of its own in
this package: Foundation only, linking nothing else of BugKit.

## 090: One answer to "is this browser window private?"

**Summary**: an app gives a window's bundle id, title and Safari profile, and hears whether it is private and what of
it may be kept.

**From**: two of our Mac apps, which each had a copy of `PrivateBrowsing`.

**Status**:
- `PrivateBrowsing` in the new `BugKitPrivateBrowsing` product. Host (Mac): `PrivateBrowsingTests` (both apps' cases).
  The markers were read from real Edge, Chrome, Safari and DuckDuckGo windows, in English only; Brave's and Firefox's
  markers, and Safari Technology Preview's, are not checked on a real window yet. Arc and Vivaldi are listed, but no
  private window of either has been seen, so theirs may go unrecognised. Reading the window through Accessibility is
  each app's rung.

**Use Case**: as the person using these Mac apps, I want private browsing kept out of all of them by the same rules, so
that a browser's new marker is learned once and no app keeps what another holds back.

**Acceptance Criteria**:
```gherkin
Scenario: A private window
  Given an Edge InPrivate, Chrome Incognito, Firefox private or DuckDuckGo Fire window
  When an app asks what it may store
  Then it gets no title and no URL, and hears that the window is private

Scenario: A normal window
  Given a browser window whose page title has "(Incognito)" in the middle
  Then its title and URL are kept, because the marker counts only at the end, where the browser puts it

Scenario: Safari
  Given a Safari window whose toolbar names the profile "Private", or whose title starts with "Private — "
  Then it is private
  And a page called "Private equity" in a normal window is not

Scenario: Another app
  Given a spreadsheet called "Budget (Private)"
  Then it is not private, because only browsers have private windows

Scenario: A browser window with no title
  Given a browser window whose title could not be read
  When an app asks whether to hold it back before sharing what it shows
  Then the answer is yes, because it cannot be told from a private one
  And it is not reported as private
```
