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

`scripts/bump-apps.py <version>` fetches each app in `~/.config/bug-kit/apps.json` (`BUG_KIT_CONFIG`) and lists the
pin and lockfile files it would change on the app's default branch (`origin/HEAD`, else `main`). `--apply` never
touches the app's own checkout, so a dirty one or one on a feature branch does not matter: it makes a fresh worktree
from the default branch on a `bugkit-<version>` branch (under a temporary folder, or `BUG_KIT_BUMP_DIR`), edits it there
and commits once. It never pushes: run the app's pipeline from that worktree, and `git worktree remove` it once the
app's PR merges. An app whose branch already exists, or whose commit fails, is named and the others still run.
`--only a,b` narrows it (an unknown name exits 2); `--pin minor` also turns an exact pin into an up-to-next-minor one.

Lockfiles: beside a `Package.swift` pin the script runs `swift package resolve`, so `Package.resolved` is SwiftPM's
own. Where the pin is only in an XcodeGen `project.yml`, it sets BugKit's version and revision in the workspace's
`Package.resolved` and drops its stale `originHash`; the app's first build rewrites that lockfile, to commit in the
same PR. A lockfile is never bumped alone: an app whose pin is in neither file (a plain Xcode project, say) is
reported as "no BugKit pin found" and the run exits 1.

## Scripts from one place

An app's build phases and recipes find BugKit's scripts with `scripts/bugkit-scripts.sh`: `$BUG_KIT`, else
`~/gits/bug-kit`, else the package checkout (CI, or a Mac without a clone). In a build phase:

```sh
k="${BUG_KIT:-$HOME/gits/bug-kit}"; [ -x "$k/scripts/bugkit-scripts.sh" ] || {
  k="$BUILD_DIR"; while [ "$k" != / ] && [ ! -d "$k/SourcePackages/checkouts/bug-kit" ]; do k=$(dirname "$k"); done
  k="$k/SourcePackages/checkouts/bug-kit"; }
scripts=$("$k/scripts/bugkit-scripts.sh" --min 1) || exit 1
"$scripts/whats-new.sh" "$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/whats-new.json" ...
```

`scripts/VERSION` is a whole number raised when a script changes in a way an app relies on; `--min` makes a stale
clone fail with "git pull" instead of running old scripts.
