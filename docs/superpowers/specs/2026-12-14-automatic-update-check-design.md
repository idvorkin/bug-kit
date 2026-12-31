# Automatic update check: a newer Cockpit build offers itself

Every app should check the Cockpit for a newer build and offer to install it over the web. Stories 036 and 037; it builds on story 035 (Updates, #151), which only runs when the person
opens the Updates screen.

## Goals

- An app that names its Cockpit finds out by itself, without the person opening Settings, that a newer build of it
  is on the Cockpit, and offers to install it with one tap.
- The offer is small and easy to ignore: one banner, dismissed per build, never a dialog and never an error on screen
  when the Cockpit can't be reached. Changed December 29 (story 104): an app whose builds are tested first may also let
  iOS's own install question open by itself, once per build. Off by default.
- Nothing is offered or asked while the app is busy (story 103).
- An app that costs the person something while iOS replaces it says so first, with a choice to put it off (story 110).
  Off by default.
- One line to adopt, in every app, on every platform the app builds for.

## Non-goals

- Installing without the person: iOS asks before every over-the-air install, and that is the point.
- TestFlight or the App Store. Only the Cockpit's development builds.
- A schedule of its own while the app is closed. The optional notification (story 037) runs only when iOS gives the
  app background time.

## What the person sees

- **When it checks.** On launch and each time the app comes back to the foreground, at most once every 30 minutes,
  and only when the app named its Cockpit. An app with no Cockpit never checks and never shows anything. Several
  windows of one app (iPad) share one check.
- **Only main's builds are offered** (bug-e2b). A lane installs its branch builds on the devices, and those are
  published too, so the Cockpit shows what the devices run; but a branch's commit count can be higher than main's,
  so a branch build must never be offered as the newer one. An uploader publishes a build whose commit is not on the
  repository's main as `<prefix>-<sha8>-branch.ipa` (a build from uncommitted changes stays `-dirty`). A listed build
  is main's when the Cockpit says its channel is `main`, or, from a Cockpit that names no channel, when its name ends
  in neither `-branch` nor `-dirty` and it isn't marked dirty. The banner and the Updates screen list and offer main's
  builds only, a remembered offer included; an offer remembered before bug-0fb (which may lack the Cockpit's
  channel) is not read, and the next check finds the offer again. When the Cockpit has only branch builds of this
  app, Updates says so; when this build is a branch build, Updates says that, rather than that it isn't on the
  Cockpit.
- **One order for both.** Main's builds are ordered by build number, highest first (on main the commit count only
  grows), never by when the file was last written (re-publishing an old build touches it). Builds with no usable
  number follow, by date. The banner and the Updates screen use this same list, so they never name different builds.
- **What counts as newer.** A build of this app's own bundle id, with an install link and a commit, that is:
  - when the build numbers can be compared (both whole numbers, as every stamped build's are): a build whose number
    is higher than this build's. The highest such number is offered. A build re-published later (which then sorts
    first on the Cockpit) is not newer for being later, and a build installed by cable that is ahead of the Cockpit
    sees no offer; a build too old to still be listed is offered the newest.
  - otherwise: a build that Updates (story 035) lists as newer than this one, newest first.
  - never this build's own commit, and never a build with the same or a lower number.
- **The banner.** "Build N is ready" (N is the offered build's number, or its version when it has none), with
  *What's new*, *Install* and a close button, at the top of the app.
  - *What's new* opens the Updates screen (story 035) for this app, which lists what each newer build added.
  - *Install* opens the build's over-the-air install link; iOS asks, then installs over the web.
  - **When Install does nothing** (bug-cz4: taps on Install showed no prompt). Apple
    supports opening the link from inside the app ("You can also use openURL from within the app to install the
    update", Apple's *Distribute proprietary in-house apps to Apple devices*), so the app opens it itself first, and
    then watches whether iOS took it:
    - **iOS refuses the link:** the app says so under the banner (or at the top of Updates) as a copyable error with
      the link and the refusal, and opens the Cockpit's builds page in Safari, where Install works.
    - **iOS takes the link but no install prompt appears** (the app is still in front a few seconds later): the same
      copyable error, saying no prompt appeared, with an *Install from Safari* button that opens the builds page.
    - **The prompt appears** (the app leaves the foreground): nothing more.
    - These errors are never filed automatically: they are on screen for the person to copy, and the log has them.
    - The log has two events per tap: `install_open` as soon as iOS answers (the link, whether iOS took it, and the
      builds page when one was opened), and `install_prompt` after the wait (whether the app left the foreground);
      a second tap before the wait is over logs the first one as it stood.
  - Closing it hides that build's offer for good (across launches). A later build, with a different commit, shows
    the banner again.
- **Between checks.** The last offer found is remembered, so a relaunch inside the 30 minutes shows the same banner
  without checking again. After the newer build is installed, the remembered offer is no longer newer and disappears.
- **When the check fails** (offline, Cockpit down, an unreadable answer): nothing on screen. The session log has the
  failure with the address and the reason, the same copyable error the Updates screen shows when opened. A failed
  check still waits the 30 minutes before the next try, so an offline phone doesn't retry on every foreground.
- **The log.** Every check writes one event: what triggered it (launch, foreground, background), the outcome
  (up to date, behind and by how many, not listed, can't compare, no builds, unreachable) and the build offered, if
  any. A skipped check (inside the 30 minutes) writes nothing. Showing, opening, installing and dismissing the banner
  are logged too.

## Optional: a notification while the app is in the background (story 037)

Off unless the app turns it on. When on, and iOS gives the app background refresh time, the app checks the Cockpit
and, when a newer build it hasn't announced (and the person hasn't dismissed) is there, posts one local notification
"Build N of <app> is ready". Tapping it opens the app, where the banner offers it. Each build is announced at most
once. The person is asked for notification permission the first time the app goes to the background with it on.
Turning it on needs the app's background-refresh setting as well as the one line; the integration guide lists both.

## Acceptance criteria

- No Cockpit named: no check, no banner, no log event.
- A newer build listed: the banner names its build number; *Install* opens its install link; *What's new* opens
  Updates.
- Install refused by iOS: a copyable error with the link and the refusal, and the Cockpit's builds page opens in
  Safari. Install taken but no prompt within a few seconds: the same error with *Install from Safari*. Each tap logs
  `install_open`, then `install_prompt`.
- Two checks inside 30 minutes: the second does nothing; one after 30 minutes checks again. A failed check counts.
- Dismissed build: no banner for it on any later check or launch; a newer one shows again.
- A re-published older build sorting first, or a cable build ahead of the Cockpit: no banner.
- A build no longer on the Cockpit, behind the listed ones: the newest listed build is offered.
- Offline: no banner, no error on screen, one logged failure with the reason and address.
- The adoption line compiles in the app on iOS, macOS and watchOS; it does nothing off iOS.
