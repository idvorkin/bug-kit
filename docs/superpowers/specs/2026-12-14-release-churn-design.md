# Fewer BugKit releases, and one move for every app

Bead bug-unc. From the bug-kit review of 2026-12-14, finding 7, approved by Igor the same day.

## Summary

Fifteen tags in nine days, seven on one day, four of them with no library change at all; seven apps on five
different pins. A script change forced a tag, and every tag meant seven hand edits. Scripts now run from one place,
tags come at most once a day and only for library changes, apps pin up to the next minor with their lockfile
committed, and one command moves every app onto a release.

## What changes

- **Scripts run from one place.** An app's build phases and recipes run BugKit's scripts from `$BUG_KIT`, else
  `~/gits/bug-kit`, else the copy in its package checkout (a machine with no BugKit clone). A script change reaches
  every app when it merges: no tag, no pin bump. Scripts carry a version; an app states the one it needs, and a stale
  clone says "pull" rather than running old scripts.
- **No tag for a script-only change.** A change that touches only scripts, docs, stories or the listener is merged
  and not tagged.
- **At most one tag a day, from main,** batching what merged that day. A fix that cannot wait gets its own tag, and
  says why in the tag message.
- **Apps pin up to the next minor** (`minorVersion` in XcodeGen, `.upToNextMinor(from:)` in a package) **with the
  lockfile committed**, so the lockfile, not the pin, says which release an app builds with. An app whose project is
  generated and has no committed lockfile keeps an exact pin until it commits one.
- **One command moves every app.** Given a release, it finds each app's pin and lockfile, shows what it would change,
  and with `--apply` puts the change on a new branch with one commit in each app, for that app's pipeline to check and
  push. It never pushes, and never touches the app's own checkout: the change is made in a fresh worktree from the
  app's default branch, so uncommitted work or a feature branch there does not matter. A preview writes nothing,
  not even a fetch. A lockfile is never bumped without its pin, and a resolved version must match the release.

## Non-goals

- Moving the apps (the lead dispatches that) and changing their build phases.
- Splitting the package into several repositories.

## Acceptance criteria

- **Given** BugKit's clone is newer than an app's package checkout **When** the app builds **Then** its build phases
  run the clone's scripts.
- **Given** the clone's scripts are older than the version the app asks for **Then** the build fails saying to pull.
- **Given** a release tag **When** the bump command runs without `--apply` **Then** it lists each app's files it would
  change on the app's default branch and writes nothing; with `--apply` each app has a `bugkit-<version>` branch, in a
  fresh worktree from its default branch, whose pin and lockfile name that release, and other packages are untouched.
- **Given** a day with three merges, one of them scripts only **Then** at most one tag is made that day, and none for
  the scripts.
