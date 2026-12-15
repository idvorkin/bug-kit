# Releasing BugKit

[Back to ops](README.md). Bead bug-unc (the review of 2026-12-14: fifteen tags in nine days, four with no library
change, seven apps on five pins).

## When to tag

- **Only for a library change**: something under `Sources/`, `Package.swift` or a resource an app's build compiles.
  A change to `scripts/`, `listener/`, `Tools/`, docs or stories is merged and not tagged: apps run the scripts from
  one place (below), and the listener and the Mac reader run from `~/gits/bug-kit`.
- **At most once a day, from main**, batching what merged that day: `git tag -a v0.X.Y -m "v0.X.Y: <one line per
  change, with its bead or issue>" && git push origin v0.X.Y`. A fix that cannot wait gets its own tag; its message
  says why.
- Patch (`0.4.x`) for fixes and additions that keep every app building; minor (`0.x.0`) for a change an app must act
  on (a removed or renamed API, a new required Info.plist key, a new hook contract). Apps pin up to the next minor,
  so a minor is never picked up by surprise.

## Pins and lockfiles

Apps pin up to the next minor and commit the lockfile, so the lockfile says which release an app builds with:

- XcodeGen: `BugKit: { url: https://github.com/idvorkin/bug-kit, minorVersion: 0.4.14 }`, and commit the
  workspace's `Package.resolved`.
- SwiftPM: `.package(url: "https://github.com/idvorkin/bug-kit", .upToNextMinor(from: "0.4.14"))`, and commit
  `Package.resolved`.

An app whose project is generated and that does not commit a lockfile yet keeps `exactVersion` until it does, or a
fresh resolve would take whatever patch is newest. The delivery format between apps and the Mac reader is versioned in
its own payload, so apps on different patches still interoperate.

## Moving the apps

`scripts/bump-apps.py <version>` lists, for each app in `~/.config/bug-kit/apps.json` (`BUG_KIT_CONFIG`), the pin
and lockfile files it would change on the app's default branch (`origin/HEAD`, else `main`), pinned to one commit it
names. A preview writes nothing, not even a fetch: it reads origin as last fetched. `--apply` fetches first and never
touches the app's own checkout, so a dirty one or one on a feature branch does not matter: it makes a fresh worktree
from that commit on a `bugkit-<version>` branch (under a temporary folder, or `BUG_KIT_BUMP_DIR`, resolved to an
absolute path), edits it there and commits once. It never pushes: run the app's pipeline from that worktree, and
`git worktree remove` it once the app's PR merges. An app whose branch already exists, or whose commit fails, is named
and the others still run. `--only a,b` narrows it (an unknown or empty name exits 2); `--pin minor` also turns an exact
pin into an up-to-next-minor one.

Pins: in an XcodeGen `project.yml` the `packages:` map is read entry by entry, so BugKit's entry is found whatever the
key order, block or inline `{ … }`, quoted or not, and no other package is touched. In a `Package.swift`,
`.package(url:…)` or `.package(name:url:…)` with `exact:`, `from:` or `.upToNextMinor(from:)`.

Lockfiles: beside a changed `Package.swift` the script runs a plain `swift package resolve` of the edited manifest (the
named form, `resolve bug-kit --version`, fails in a fresh worktree that has resolved nothing yet: bug-3tv) and
checks that the lockfile then names that version, else it commits nothing for that app. Beside a changed `project.yml`
it edits only the lockfile of the project that file generates (`<name>.xcodeproj` or `<name>.xcworkspace`): BugKit's
version and revision, and it drops the stale `originHash`; the app's first build rewrites that lockfile, to commit in
the same PR. No other lockfile is touched (a sibling plain Xcode project keeps its own), and a lockfile is never
bumped alone. An app whose BugKit requirement is already at the version is reported "already on" (exit 0, so a rerun
is quiet); only the version token is edited, so quotes, spacing and comments stay. An app where no BugKit requirement
is recognised (a range, a `.pbxproj` pin) is reported as "no BugKit pin found" and the run exits 1.

## Scripts from one place

An app's build phases and recipes find BugKit's scripts with `scripts/bugkit-scripts.sh`: `$BUG_KIT`, else
`~/gits/bug-kit`, else the package checkout (CI, or a Mac without a clone). In a build phase:

```sh
# Find any copy of the resolver, then let it choose which scripts to run.
for k in "${BUG_KIT:-}" "$HOME/gits/bug-kit"; do [ -n "$k" ] && [ -x "$k/scripts/bugkit-scripts.sh" ] && break; k=""; done
if [ -z "$k" ]; then
  k="$BUILD_DIR"; while [ "$k" != / ] && [ ! -d "$k/SourcePackages/checkouts/bug-kit" ]; do k=$(dirname "$k"); done
  k="$k/SourcePackages/checkouts/bug-kit"
fi
scripts=$("$k/scripts/bugkit-scripts.sh" --min 1) || exit 1
"$scripts/whats-new.sh" "$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/whats-new.json" ...
```

The resolver itself prefers `$BUG_KIT`, then `~/gits/bug-kit`, then the package checkout, whichever copy of it runs. A
clone from before it existed counts as scripts version 0, so `--min 1` tells it to pull rather than quietly using an
older checkout.

`scripts/VERSION` is a whole number raised when a script changes in a way an app relies on; `--min` makes a stale
clone fail with "git pull" instead of running old scripts.
