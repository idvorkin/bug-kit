# Building and deploying to the phone, the iPad and the watch

## The device build

Every app's device recipe has this shape: EA `build-device` and `run-device`, CG `native-build-device`, MM `just ipad`.

The whole run, from generation to launch, holds the app's own lock; the guard wraps only the build, and the
install starts only after the guarded build succeeded ([which lock a build takes](#which-lock-a-build-takes)):

```sh
mkdir -p ~/tmp/agent/locks
lockf -k -t 3600 ~/tmp/agent/locks/install-<bundle-id>.lock scripts/device.sh   # the app's recipe body, below
```

```bash
#!/usr/bin/env bash
# scripts/device.sh: runs under the app's install lock; takes no signing lock, the guard does
set -uo pipefail
xcodegen generate || exit 1            # if the project is generated: after any project.yml change, or the build uses the old one
out=$("$BUG_KIT/scripts/signing-guard.sh" \
  xcodebuild -project App.xcodeproj -scheme App -derivedDataPath Build \
  -destination "platform=iOS,id=<udid>" \
  -allowProvisioningUpdates -allowProvisioningDeviceRegistration build)   # the guard's own messages stay on stderr
build_status=$?
echo "$out" | grep -E "error:|BUILD (SUCCEEDED|FAILED)"
[ "$build_status" -eq 0 ] || exit "$build_status"   # including 78, account loss: never install or retry
echo "$out" | grep -q "BUILD SUCCEEDED" || exit 1
lockf -k -t 3600 ~/tmp/agent/locks/device-<udid>.lock \
  xcrun devicectl device install app --device <udid> Build/Build/Products/Debug-iphoneos/App.app || exit 1
xcrun devicectl device process launch --device <udid> <bundle-id>
```

- **`-allowProvisioningUpdates` lets Xcode create and refresh profiles. `-allowProvisioningDeviceRegistration` lets it add a new device to the team.** Every device recipe passes both.
- **Never pass `-sdk`.** It breaks the watch target (EA).
- **Run device builds with the sandbox off.** Provisioning needs it.
- **Quote product paths.** Some contain spaces (`Magic Monitor.app`).
- **Bake the commit into the app** with build settings (`BUGKIT_COMMIT=$(git describe --always --dirty --exclude='*')`), so reports and About say which build is running. `--dirty` keeps a build from uncommitted changes from passing for a clean commit (MM). In `deploy-all.sh`'s config that is `"BUGKIT_COMMIT={describe}"`. It reads the commit once it holds the app's lock (a pull while it waits for the lock is simply what gets built) and exits 65 with nothing installed when the checkout's commit, branch or tracked files change before the build ends (a tracked lockfile the build itself rewrites counts: commit it, or deploy again to install it as `-dirty`).

## A failed build must not install the old one

The recipe above captures the guarded build's output, which the guard merges with the build's stderr, and
requires both a zero status and "BUILD SUCCEEDED" before the install. Don't add `2>&1` to the capture: it would
also swallow the guard's own "Mac is locked; waiting" and "build not started" messages.

- **`xcodebuild … | grep BUILD` alone exits 0 on "BUILD FAILED".** The next step then installed the previous bundle (EA #43). The same holds for `swift test | tail`: use `pipefail` (EA #51).
- **A failed install must not go on to launch the copy already on the device** (MM).
- **The same holds for a Mac tool built with `swift build` and then run.** A failed build leaves the last good
  binary in `.build/`, and the recipe runs it on the new input as if nothing had happened (EA #51). Capture and
  require "Build complete":

  ```bash
  out=$(swift build -c release --product tool 2>&1)
  echo "$out" | grep -E "error:|Build complete" || true
  echo "$out" | grep -q "Build complete" || exit 1
  .build/release/tool …
  ```

## Save the evidence before any relaunch

- **A relaunch destroys evidence.** A new launch starts a new log, and an app with a rolling buffer (video segments,
  an in-memory ring) prunes or drops what the person was just looking at. At MM, a relaunch once wiped 4 minutes of
  video, and a bare `pkill` wiped 7 more (mmn-1ui).
- **So every recipe that quits, kills or reinstalls the app first copies the newest session log and the buffer** to
  a timestamped folder, e.g. `~/tmp/agent/<app>/captures/<yyyyMMdd-HHmmss>/`. Print the wall-clock span the copy
  covers. MM's `_quit-app` runs `scripts/grab.sh 300` (the last 5 minutes) before every relaunch.
- **The same command runs on demand** (`just grab [secs]`) when the person says "that just happened". With
  `SessionLog(clocks: [.wall])`, `scripts/log-tool.sh around <log> HH:MM:SS` then slices the log at that time.
- **On a device**, `deploy-all.sh` installs over the running app. Run `pull-reports.sh <app>` first when a session
  is in progress.
- The copy itself is per app (which buffer, which folder). The rule is the shared part.

## Which lock a build takes

A build signed with the App Store Connect key waits for no other app's build, except one that must sign alone. On 2026-12-30 two apps signed with the key
at the same moment, four times out of four, with nothing broken. The locks are kernel locks (`lockf`, `flock`), so none goes
stale. In `~/tmp/agent/locks`, unless named otherwise:

| Lock | Who holds it, and when | Why |
|---|---|---|
| `xcode-signing.lock` | `signing-guard.sh`, during a build that would use Xcode's Apple ID: `-allowProvisioningUpdates` without a usable key; also with `BUGKIT_SIGN_ALONE=1`, since an app's older recipe holds only this one | such builds were never tried side by side, and one can cost the account ([signing.md](signing.md#no-provisioning-builds-while-the-mac-is-locked)) |
| `signing-alone.lock` | `signing-guard.sh` and `ota-build.sh`: shared by every signing build, held alone with `BUGKIT_SIGN_ALONE=1` | adding a device or a capability beside another signing build was not tried |
| `<derived data>/bugkit-build.lock` | `deploy-all.sh`, `ota-build.sh` and `build-cloudkit-reader.py`, for the whole run | two builds in one folder stop with Xcode's "database is locked" |
| `install-<bundle-id>.lock` | an install recipe and `deploy-all.sh`, from generation to launch; `bugkit-device-update.py`, for its install | an older build of the app, also one from another worktree, never lands last |
| `device-<udid>.lock` | the same three, around each `devicectl device install` | one install at a time on a device; `<udid>` is its hardware UDID, as in `-destination id=` |

- **An app's recipe never takes `xcode-signing.lock`.** The guard knows whether the build has the key. A recipe that still
  wraps the guard in it works, but holds back every build without the key, and waits for them.
  Until it takes `install-<bundle-id>.lock`, it is not kept apart from `deploy-all.sh` for the same app.
- **Drop that wrapper only with a guard that takes the lock itself** (`scripts/VERSION` 3, or the app's pinned BugKit
  from the release with it). With an older guard, a build without the key would run without the lock.
- **A build that adds a device or a capability runs alone:** set `BUGKIT_SIGN_ALONE=1` for it
  (`deploy-all.sh --register` does). It waits for the signing builds that run, and later ones wait for it:
  it holds `signing-gate.lock` while it waits, and every other signing build passes through that lock first.
- **Exit 75:** a lock stayed busy for an hour. Nothing was built or, for the device's lock, installed.
- **`-k` keeps the lock's file,** so a waiter never locks one that was just removed.
- **A simulator test beside a signing build can fail on a busy Mac** (EA): its waits run out, or a check reads the previous result. Run it again alone before you trust a failure.
- **Create build logs inside the app's lock.** A log file made before `lockf` is shared by every waiting run, so a failing build can read another run's `BUILD SUCCEEDED` (CG #298). Create it in the locked command, with a per-run name (`mktemp`). For a simulator, run the command through `scripts/with-simulator.sh` ([simulators.md](simulators.md)).

## Build once, install everywhere

`scripts/deploy-all.sh <app>` does this:

1. It takes the app's lock and its build folder's ([above](#which-lock-a-build-takes)).
2. It builds once, for the first device, through the guard, which prevents display sleep. Without the key, the guard
   also takes the signing lock and waits for Mac unlock. Account-access errors stop the run without retrying or installing.
3. It installs and launches on each paired iPhone and iPad.
4. Once at least one device took the build, it starts [the uploader](#over-the-air-after-a-cable-install) in the background unless `OTA_UPLOAD=0`.

It needs a `build` object in the app's entry in `~/.config/bug-kit/apps.json` (see `listener/apps.example.json`).

What happens on each device:
- **Locked device:** don't wait for an unlock: [what a locked Mac, iPhone or iPad can do](https://github.com/idvorkin/chop-conventions/blob/main/skills/ios-codev/locked-mac.md). The script counts a launch refused by the lock (CoreDeviceError 10002) as a soft success and says the app is installed and opens when unlocked.
- **Mac locked at build time, without the key:** the signing guard waits up to 2 minutes for the Mac to be unlocked, then exits 80 with "Mac locked, gave up the build turn"; the script passes 80 through, not as a build failure. Nothing was built and the signing lock is released: unlock the Mac and requeue.
- **Device locked at build time:** if `xcodebuild` times out with "The device needs to be unlocked to continue" (seen on an iPad on 2026-10-12, #51), the script exits 79 with "<device> is locked: unlock it and deploy again" instead of reporting a build failure. Nothing was built; unlock the device and run it again.
- **New device:** a device not yet in the provisioning profile fails to install a build made for another device. Run one build with that device as the destination: `deploy-all.sh <app> --register <device>`. It signs with the App Store Connect key; if the key's role can't register a device, sign the Xcode account in and turn the key off for that build: `BUGKIT_ASC_KEY=0 deploy-all.sh <app> --register <device>`. After that the cached profile lists it. CG registered an iPad this way on 2026-10-07. See [signing.md](signing.md).
- **The watch:** the watch app is embedded in the phone build (`App.app/Watch/AppWatch.app`), so `--watch` installs it from the same product. The watch takes an install only when it is on the wrist and awake. Errors 1011 or 4000, a "usage assertion" failure, or a timeout mean it is asleep, not that the build is bad. Say so instead of retrying.
- **Stalled device:** every devicectl call runs inside the app's lock, so each has a time limit (`scripts/bounded.sh`): the device list and each launch `BUG_KIT_DEVICECTL_TIMEOUT` (default 120 s), each phone or watch install `BUG_KIT_INSTALL_TIMEOUT` (default 900 s). A stalled device list stops the run (1); a stalled install counts as that device's failure and the loop goes on; a stalled launch reports the app installed but not opened. The output says which call did not finish within how long, and the lock is let go.
- **Unverified:** that one `Debug-iphoneos` product installs on every device already in the profile. It follows from how automatic signing embeds the team profile, but no repo had done it in a script before `deploy-all.sh`, and `deploy-all.sh` has only been dry-run.

## Over the air after a cable install

A person installs a development build from a page (the Cockpit's `/builds`) when the Mac can't reach the device.

`scripts/ota-upload.sh <App.app> --name <prefix> [--repo <checkout>]` zips the bundle into `Payload/` as an ipa and
copies it to `<prefix>-<sha8>.ipa`. It packages the same bytes the install used, so there is no second build or
signing. `deploy-all.sh` runs it after the installs; an app's own install recipe (EA `run-device`, CG
`native-run-device`, MM `just ipad`) adds one line after its install, `"$HOME/gits/bug-kit/scripts/ota-upload.sh" … || true`,
skipped when the script is absent.

- **Where it goes:** `OTA_HOST` and `OTA_DIR`, else `"ota": {"host": …, "dir": …}` at the top of `apps.json`; a
  relative `dir` (or one starting `~/`) is under the host's login home. With neither it publishes nothing and says so. The prefix is the app entry's `ota_name`, else its `name`.
  `OTA_UPLOAD=0` turns it off.
- **Named by the bundle's own commit** (the first of `BugKitCommit`, `GitSha` or `BUGKIT_COMMIT` in its Info.plist
  that is a commit, so an `unknown` stamp is skipped), not the checkout's HEAD. A build from uncommitted changes
  becomes `<prefix>-<sha8>-dirty.ipa` and replaces the last one of that name, so it never passes for the clean commit.
- **Main's builds only are offered** (bug-e2b): a clean build whose commit isn't on the checkout's `origin/main` (or
  any build without `--repo`) is published as `<prefix>-<sha8>-branch.ipa`, and
  `ota-build.sh` does the same for a HEAD not on main. Updates and the automatic banner list only main's builds, so a
  lane's branch build, whose commit count can be higher than main's, is on the page but never offered as newer.
- **Clean builds of main** (bug-0k4o): the uploader checks the justfile and its imports at the checkout's last fetched
  `origin/main`, even when the installed commit is older. If `origin/main` is absent, it uses `origin/HEAD`.
  With no justfile or no `test-release` recipe, it publishes the bundle. If `just` is missing or can't read the
  justfile, the uploader publishes nothing and exits 1.
  A public or private `test-release` recipe makes the uploader skip the upload and exit 0. `--force` cannot override this.
  The Cockpit accepts one package per filename, so even a held copy would block the [watcher's tested package](#tested-before-it-is-offered-test-release)
  for that commit. Branch and dirty builds bypass this check.
- **Already there:** the file is touched rather than copied, so the page, which shows the newest per app per day,
  puts it on top.
- **Never fails the deploy.** `deploy-all.sh` starts it in the background with its output closed (a caller's `tee`
  doesn't wait on it, and the app's lock is released at once). Each result is one line in
  `~/tmp/agent/notes/ota-uploads.log`.
- **Only a signed device build** (an `embedded.mobileprovision` in the bundle) is published. A development profile
  installs only on the devices it lists. The page writes the install manifest itself from the ipa's Info.plist, so
  the ipa goes alone.

- **Bounded:** `python3` enforces one `OTA_REMOTE_TIMEOUT` deadline (default 120 seconds) for the upload attempt,
  including the existing-file check, touch, and staged copy. A pending Tailscale SSH check can hang (2026-12-01).
  At the deadline the script exits 75 and reports that publication is unconfirmed.

## Over the air without an install: `ota-build.sh` and the shared release scripts

An app's `just ota` publishes its committed HEAD with no device attached, on a locked Mac. The body is one shared
script (story 048), so the apps' own `ota.sh` copies become a one-line recipe:

```sh
"$KIT/scripts/ota-build.sh" --project ios/App.xcodeproj --scheme App --name vkb --before "cd ios && ./gen-secrets.sh"
```

It requires an App Store Connect key, resolves the packages, then uses the resolved BugKit checkout's
`signing-guard.sh` for both signing steps. It archives in Release with the build number set to the commit count,
exports **for development only** (a Developer-role App Store
Connect key may not use cloud distribution signing, so there is no App Store export), checks every bundle with
`check-build-numbers.sh` and checks the package names this commit. By default it stages and renames the copy of
`<name>-<sha8>.ipa` over SSH within `OTA_REMOTE_TIMEOUT`. For a Cockpit post, use `--send-thread ID` or set
`OTA_SEND_THREAD`. Either way, an unconfirmed upload leaves the exported package on disk and exits 75.
The checkout must stay clean, including untracked files. Ignore generated files such as the derived-data directory
in Git. Repeat `--inputs PATHSPEC` to scope
the untracked check explicitly. It runs beside other builds, signing builds and simulators. It waits up to an hour for another build in its own
`--derived` folder, and for a build that [must sign alone](#which-lock-a-build-takes).
`--before` and package resolution run while the folder's lock is held, so each has a time limit
(`BUG_KIT_BEFORE_TIMEOUT`, default 1800 s; `BUG_KIT_RESOLVE_TIMEOUT`, default 900 s); past it the run stops (1).

- `scripts/asc-key.sh`, sourced: `asc_key_load <app's local file>; asc_key_flags` fills `ASC_AUTH` with the three
  `-authenticationKey*` flags. Values come from the environment, the app's gitignored `KEY=value` file, the main
  checkout's copy of it when run from a worktree, then
  `~/.config/bug-kit/asc-key.local` for every app. Read line by line, never sourced (macOS's `/bin/bash` 3.2 can't
  source a process substitution). The resolved key file must be readable and outside Git checkouts. The values are
  never printed.
- `scripts/stamp-build-number.sh "$TARGET_BUILD_DIR/$INFOPLIST_PATH"`, a run-script build phase on **every** target
  (app, watch app, extensions): stamps the commit count as `CFBundleVersion` when `CURRENT_PROJECT_VERSION` is unset,
  empty or `1`, the Xcode template's placeholder. Any other value is left alone. The script fills `GitSha` where
  the plist has the key and no SHA was provided, and always writes `BugKitBuilt`, the time of this build (UTC). It **fails the build** when it can't count (a shallow clone, no git):
  a build that quietly stays "1" can't be told from another, and an over-the-air install of an equal number can do
  nothing. `STAMP_BUILD_NUMBER_OPTIONAL=1` warns and keeps the built version when history is unavailable.
- `scripts/check-build-numbers.sh <.app|.ipa> [expected]`: every bundle has a build number, they agree, it isn't "1".

## Every merge on /builds: `ota-watch.sh`

Story 038. One watcher publishes every app's main after its merges, outside the merge (a merge never waits for it):

```sh
scripts/ota-watch.sh --thread <cockpit thread> ~/gits/example-app ~/gits/other-app …   # foreground
scripts/ota-watch.sh install --thread <cockpit thread> ~/gits/example-app …              # from now on, at each login
scripts/ota-watch.sh uninstall
```

Run `install` from the main checkout to start the [background watcher](README.md#background-jobs). Set the watcher,
test round and delivery options when you install. The job saves only the environment variables listed in the
`install` block of [ota-watch.sh](../../scripts/ota-watch.sh). For example, to choose a state directory with spaces in its name:

```sh
OTA_WATCH_STATE="$HOME/Build State" scripts/ota-watch.sh install ~/gits/example-app
```

For `--thread` or `--send-thread`, put `larry` on the watcher's launch PATH, for example in `~/.local/bin`.
Run `install` again between builds to change the settings, apps or threads. It restarts the watcher and interrupts
any build in progress. The launch log is `~/tmp/agent/ota-watch/launchd.log`.

Each pass (every `OTA_WATCH_POLL`, 60 s) fetches each app's `origin/main`. Once main has been unchanged for
`OTA_WATCH_QUIET` (600 s, so a merge batch is one build), or has kept moving for 30 minutes, and
the Mac's processor is less than `OTA_WATCH_MAX_CPU` percent busy (90, all cores together, measured by `iostat` over
10 seconds), it checks main out into `~/tmp/agent/ota-watch/<app>/checkout`, a worktree of its own, and runs the app's
`just ota` there, one app at a time. The builds before an app's own can take hours, so at its turn it is looked up again:
main as it is by then is built, once it has been quiet, and the processor is read again. That goes too for an app that had
nothing to build when the pass began. 0 records the commit as published; 75 is a wait (below); any other exit
(78: a signing credential needs a person) is recorded as a failure and that commit isn't retried until main moves.
`--thread` posts failure notices and the [test rounds'](#tested-before-it-is-offered-test-release). Use `--send-thread`
for the packages of apps without a test round.
The worktree keeps its ignored derived data between builds. A gitignored input an app's `just ota` needs (a model,
secrets from the environment) must be reachable from that worktree.

A 75 means one of two things, told apart by the line `ota-build.sh` prints once a package is finished,
`ota-build: publication to … ; package at <ipa>`:

- **No such line: a lock stayed busy (a build that must sign alone, or another build in the same `--derived` folder).** Nothing was built; the next pass runs `just ota` again.
- **The line is there: the package is built, its upload unconfirmed.** The watcher checks that the package names main's
  commit, notes it with its checksum in `<app>/waiting`, and sends only the package again: 10 minutes after the first
  attempt ended, then an hour after each one that fails. It builds again only when main moves, or when the package is
  missing or fails its checksum when it is due. The watcher records a successful retry in `<app>/last` and
  `ota-uploads.log`. Each retry replaces the previous output in `<app>/upload.log`.

This needs nothing from the apps: `ota-build.sh` has printed that line since story 048, so an app's pinned BugKit can
stay where it is. The log has one line per change of state, not one per pass.

Once started, a build or round runs at normal priority. Only the processor limits checked before a start,
`OTA_WATCH_MAX_CPU` and [`OTA_ROUND_MAX_CPU`](#tested-before-it-is-offered-test-release), hold the watcher back on a busy
Mac. A watcher whose launch job still says `ProcessType` `Background` was installed by an older BugKit, and its work gets
next to no processor time there: run `install` again.

The watcher logs processor use and the limit when a build or round starts or waits for the Mac to be less busy.
After a busy lane, it logs the retry's reading when the build or round finishes without another busy result.
If `iostat` fails or gives no usable reading within 30 seconds, the watcher logs why and lets the build or round proceed.
The watcher ignores the old load average limit, `OTA_WATCH_MAX_LOAD`, and warns at startup if it is still set.

**`--send-thread ID`** sends the packages to that Cockpit thread instead of over ssh, for a server whose ssh needs an
approval that runs out: `larry post --no-queue --attach <name>-<sha8>.ipa`, with the app, version, build, commit,
branch and sha256 in the message. Whoever reads the thread puts the package on the builds page, so "published" in the
watcher's record then means "arrived on the thread". The post's id is made from the commit and the file name, so
sending the same package twice leaves one post. The watcher hands the thread to `just ota` as `OTA_SEND_THREAD`; a
pinned `ota-build.sh` older than that option still tries ssh first, up to its time limit. If ssh succeeds, the watcher
records publication there. If the upload is unconfirmed, the watcher posts the retained package immediately.

On each retry, `--send-thread ID` overrides the saved destination. Without the flag, the watcher uses the saved
destination, including a thread from an earlier attempt.

The watcher and publisher require `larry` on the PATH for thread delivery (exit 69 if missing). Each attempt runs
`larry threads --limit 1` within `OTA_LARRY_PROBE` (30 s), then posts the package within `OTA_LARRY_TIMEOUT` (900 s).

## Tested before it is offered: `test-release`

Story 108. An app whose justfile has a `test-release` recipe is offered only builds that passed it. The watcher sends
each build to the Cockpit **held**, runs the recipe on the same commit beside the build, and releases or refuses the
build by how the recipe ends. An app without the recipe is published as before, as soon as it is built.

The recipe is the app's full test round. It runs in `~/tmp/agent/ota-watch/<app>/round-checkout`, a worktree of its own
that keeps its ignored files.

| It ends with | Means |
|---|---|
| 0 | passed: the build is released |
| 75 | no room on the Mac (no free simulator or lane): tried again after 5 minutes, nothing is decided |
| anything else, or no end within `OTA_ROUND_TIMEOUT` (6 hours) | failed: the build is never offered, and one notice goes to `--thread` |

Known failures and quarantined tests don't fail a round, and neither does a test that passes on its second try: the
recipe decides that and exits 0. It tells the watcher about tests by name, one line each, in the file
`$TEST_RELEASE_NOTES`:

- `failed: <test>`: named in the failure's notice.
- `flaky: <test>`: passed only when tried again. Named once in a notice, also when the round failed, to be repaired.
- `skipped: <test> (<why>)`: not run, such as a test whose permission window needs a person. Named once, to be run later.

`TEST_RELEASE_OVERDUE=1` says that new builds have waited 12 hours without one that passed, so a recipe that shares
lanes with branch work can take them first. Only a release ends those 12 hours: a failed round, or a build that failed
to build, leaves them running.

**Which round runs:** one at a time over all apps and watchers (`~/tmp/agent/locks/test-release.lock`), and only while
the Mac's processor is less than `OTA_ROUND_MAX_CPU` percent busy (85, lower than for a build because some of its tests
measure time). A hotfix that is already out goes first, then an app that is overdue, then
the shortest by its last run. The watcher queues the due heads of all its apps before choosing a round for that pass.
A round takes the app's newest build; older ones that had none stay held. A merge never
restarts a running round, and a build that passed is released even when main has moved. A build whose round has begun is
made however busy the Mac is and although main moved; any other is put off, and gets no round until the watcher queues it
again. If builds wait 3 hours without a round, one notice says why, also when the Mac was too busy to build them.

**A build that is put back after its round began**, because its lane stayed busy, the watcher stopped mid-build, or its
package went missing before it was sent, is made before main's newer commit, so that round counts. The newest build
comes right after, with a round of its own. Main's newer commit goes first in these cases:

- The round failed: its notice goes out when the newer commit is queued, and the build isn't made.
- The round found no room or was cut off: the next round is the newest build's.
- The build still isn't made 12 hours after it was queued: main may have the repair of what holds it back.

**After a restart:** a round goes on without the watcher, and the next watcher reads its result. One that was cut off
starts again on the newest build, without a new build of the package.

**The build must not publish itself.** The watcher sets `OTA_HOLD=1` for `just ota`. `ota-build.sh` then sends nothing
and prints `ota-package: <name>-<sha8>.ipa at <path>`; one from an older pin can't reach the host it is given nor post
to a thread (`scripts/held/larry` stands in for `larry`), and the watcher sends the package it leaves. A recipe that
builds in another way must send nothing under `OTA_HOLD` and print that line itself, once for each package. A Mac app's
is a `.zip` (`ditto -c -k --keepParent Example.app …`), and an app for both can print two: one round decides both. Each
is sent and decided by itself, so one that the Cockpit doesn't confirm doesn't delay the other's release or refusal. A
failed hotfix is told at once; the build's other notice waits until both are decided.

See [Over the air after a cable install](#over-the-air-after-a-cable-install) for the uploader's check.

These packages always go straight to the Cockpit's address below; `--send-thread` and the ssh host don't apply to them.

**The Cockpit's address and token** are the machine's own, `url` in `~/.config/cockpit-mate/config.json` and the `token`
file beside it (`OTA_COCKPIT_DIR` for another folder). Without them such an app isn't built. A call that isn't confirmed
is made again after 10 minutes, then hourly. A package the Cockpit won't take (409, 422) is not sent again; one notice
says why.

**A hotfix** is sent out at the Cockpit, on its owner's word. Its round still runs; if it fails, the build is taken off
the builds page and a notice for each package that was out says at once how to go back.

`scripts/test-rounds.py step` does whatever is due by hand. Give it the watcher's thread as `OTA_WATCH_THREAD`: without
one, waiting notices are dropped, not posted. `~/tmp/agent/ota-watch/rounds.json` holds what waits. To stop
a round, end the `test-rounds.py _round` process: it stops its recipe too.

## Mac apps: `mac-update.sh`

Story 107. A helper on each Mac keeps the listed apps on the newest released build or hotfix. In
`~/.config/bug-kit/apps.json` (see `listener/apps.example.json`), `cockpit` at the top is the Cockpit's https address,
and an app with a `mac` entry is listed: `"mac": {"app": "/Applications/Example.app"}`, plus `"bundle"` when the Mac app
has another bundle id.

```sh
scripts/mac-update.sh check                  # preview the update without changing apps
scripts/mac-update.sh run                    # check and update all listed apps once
scripts/mac-update.sh schedule               # every 5 minutes from now on
scripts/mac-update.sh back example-app       # the version before; again returns to the newer one
scripts/mac-update.sh install example-app Build/…/Example.app   # a build made here, or an app's first install
scripts/mac-update.sh unschedule
```

Both updaters use [background jobs](README.md#background-jobs) for scheduling.

- **What it takes:** from the Cockpit's `/builds/index.json?bundle=…&platform=mac`, the highest clean build of main that is
  `released`, or a `hotfix`, which it marks so that the app says "not fully tested". Only when its number is higher than
  the installed one's. When the installed hotfix's round passes, the helper clears its mark even if a newer build waits.
- **What it refuses, changing nothing:** a package from another address or with another checksum; a signature that isn't
  valid, or is another team's; another app; other entitlements than the installed app's; another number than announced.
  The helper remembers a refused package by build number, checksum, address and installed number. A checksum mismatch
  can mean a short download, so the next pass fetches it again. A fault of the Mac itself, such as a full disk, is not
  remembered either: the next pass tries the same package.
- **A build with changed entitlements is installed by hand,** with the app removed from Applications first: what an app may
  do doesn't change unseen.
- **It never quits or opens an app.** The running one notices and restarts itself (stories 105 and 106). The helper
  waits while any copy is busy or it can't read the process list or a busy signal. It checks again as the last step
  before the swap, asking the copies that run from Applications or its own folder once more at the very end, and keeps
  the package if it has to wait.
- **Going back** keeps the build that was left away for good; a newer one is installed as usual. The one version before is
  kept in `~/Library/Application Support/BugKit Mac updates/<bundle id>`. If a swap stopped before moving the old
  version there, the next install or rollback checks `next` first. It recovers that copy only if it is older than the
  installed build and passes the signature, app and entitlement checks. Both discard an interrupted copy in `staged`.
- **Signing:** macOS lets a program replace an app only when both are signed by the same team. The script builds the
  helper and signs it with the Mac's "Apple Development" identity (`MAC_UPDATE_IDENTITY` for another), so each Mac needs
  one. The schedule runs the signed program and never signs. Run `schedule` again after an update of BugKit.
- **Log:** `~/Library/Logs/bugkit-mac-update.log`, one line when an app's outcome changes. Exit codes are in the
  script's header; 77 means macOS refused the change, so stop and ask the person.

## iPhone and iPad with no tap: `bugkit-device-update.py`

Story 109. One Mac installs the newest released build or hotfix of each listed app on every paired iPhone and iPad it can
reach. In `~/.config/bug-kit/apps.json`, `cockpit` at the top is the Cockpit's https address, and an app with
`"auto_install": true` is listed.

```sh
scripts/bugkit-device-update.py check          # fetch the packages and say what it would install; installs nothing
scripts/bugkit-device-update.py run            # one pass over the listed apps and the devices
scripts/bugkit-device-update.py schedule       # every 5 minutes from now on
scripts/bugkit-device-update.py unschedule
```

- **List an app only when it marks its calls, recordings, timers and unsaved work**
  ([busy](../integration.md#say-when-the-app-is-busy)). One that marks nothing looks idle as soon as it is off screen.
- **What it takes:** from `/builds/index.json?bundle=…&platform=ios`, the highest clean build of main that is `released`
  or a `hotfix`, when its number is higher than the installed one's. The package must have the announced checksum, app and
  number, come from the Cockpit's own address, and list the device in its profile.
  A build placed on the builds page by hand has no announced checksum, even once it is released, so it is never installed
  this way; one sent to the Cockpit's web address has it.
- **When it installs:** the app is not running, or it is off screen and says that it isn't busy. The app says so in a file
  in its own folder ([what it holds](../report-format.md#running-state)), which the script reads with `devicectl`. A running app
  whose file is missing, unreadable or from another launch or build is left alone. So an app's first build with this BugKit
  arrives only while the app is closed, or by hand.
- **An app that seldom stops** may never be found closed. Larry was running at every look of a trial on a real iPad, so it
  gets nothing this way until its installed build writes that file.
- **Parts of the app** that run by themselves, such as a keyboard or a share sheet, hold an install too. Widgets don't.
- **Opened during the copy:** the script looks again every second or so while the build is copied, and stops the copy when
  the app comes on screen or becomes busy, or when the device doesn't answer (10 s for each question). The next pass tries
  again. An app opened in the last seconds before iOS swaps it can still be closed once: a look takes that long.
- **It never opens, quits or deletes the app,** and a first install is by hand. iOS ends an app that was off screen when
  it is replaced; it opens as usual.
- **Going back:** install the older build from the builds page. The script leaves it there until a build newer than the
  one that was left is released.
- **Not reachable:** a device that is away, or that nobody unlocked for a while (`devicectl` error 10003), is asked again at
  the next pass. A locked one that was unlocked recently takes the build.
- **After a failed install** of a build it tries that build again after an hour, so a device that refuses it doesn't get a
  large copy on every pass.
- **Locks:** it takes the app's `install-<bundle-id>.lock` and the device's lock, as `deploy-all.sh` does, but doesn't wait for
  them: the next pass tries again.
- **Log:** `~/Library/Logs/bugkit-device-update.log`, one line when what it says about an app or a device changes. Its
  memory and the package being installed are in `~/Library/Application Support/BugKit device updates`.
- **Schedule it from the main checkout.** launchd runs the script where it lies, so an update of that checkout is in use at
  the next pass. The job itself changes only when `schedule` runs again. Do that when it still says `ProcessType`
  `Background`: at that priority on a busy Mac, `devicectl` can take longer than the 10 s above.

## Destination errors

- **"destination not found"** means the device is not on the network or not paired. Unlock it and retry; it is not a signing problem.
- **`devicectl` needs no Apple account.** Installing and launching keep working when signing does not.
