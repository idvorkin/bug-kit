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

`scripts/bump-apps.py <version>` lists, per app in `~/.config/bug-kit/apps.json`, the pin and lockfile files it would
change. `--apply` puts the change on a `bugkit-<version>` branch with one commit in each app (it never pushes; each
app's pipeline validates it), skipping and naming any app with uncommitted work. `--only a,b` narrows it; `--pin minor`
also turns an exact pin into an up-to-next-minor one.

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
