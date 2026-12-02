#!/usr/bin/env bash
# Every build of an app, its watch app and its extensions carries the commit count as its build number
# (CFBundleVersion), whoever builds it: an over-the-air package, a cable or network install (deploy-all runs xcodebuild
# itself), Xcode or a simulator run. Without it every build reads "1.0 (1)", so no build can be told from another, and
# an over-the-air install of a same-numbered build can do nothing. Each target stamps its own built Info.plist with the
# same count, so the app and everything embedded agree, which an install requires. One copy for every app (story 048;
# from Context Grabber's, Exercise Analyzer's and the voice keyboard's scripts).
#
# Usage, as an Xcode run-script build phase on every target, after the Info.plist is processed and before signing
# (input: "$(TARGET_BUILD_DIR)/$(INFOPLIST_PATH)"):
#   "$SRCROOT/<path to bug-kit>/scripts/stamp-build-number.sh" "$TARGET_BUILD_DIR/$INFOPLIST_PATH" [repo]
# repo defaults to the git checkout holding $SRCROOT (or the current directory).
#
# An explicit CURRENT_PROJECT_VERSION other than "1" always wins: this only replaces the placeholder. GitSha is filled
# with the short commit only where the plist already has the key and nobody passed GIT_SHA.
# When the commits can't be counted (a shallow clone, no git, not a checkout) the build FAILS and says why: a build that
# quietly stays "1" is the bug this exists to prevent. STAMP_BUILD_NUMBER_OPTIONAL=1 makes that a warning (a build
# outside any checkout, e.g. from an exported source tree). A missing plist is always only a warning.
set -uo pipefail
plist=${1:?the built Info.plist}
start=${SRCROOT:-.}
repo=${2:-$(git -C "$start" rev-parse --show-toplevel 2>/dev/null || echo "$start")}
buddy=${PLIST_BUDDY:-/usr/libexec/PlistBuddy}
[ -f "$plist" ] || { echo "stamp-build-number: warning: no Info.plist at $plist; left as built"; exit 0; }

fail() {
  if [ "${STAMP_BUILD_NUMBER_OPTIONAL:-0}" = 1 ]; then
    echo "stamp-build-number: warning: $1; CFBundleVersion stays as built"
    return 0
  fi
  echo "error: stamp-build-number: $1 (STAMP_BUILD_NUMBER_OPTIONAL=1 builds anyway, as build 1)" >&2
  exit 1
}

if [ "${CURRENT_PROJECT_VERSION:-1}" = 1 ]; then
  if [ "$(git -C "$repo" rev-parse --is-shallow-repository 2>/dev/null)" = true ]; then
    fail "a shallow clone can't count its commits (git fetch --unshallow)"
  elif count=$(git -C "$repo" rev-list --count HEAD 2>/dev/null) && [ -n "$count" ]; then
    "$buddy" -c "Set :CFBundleVersion $count" "$plist" || fail "can't write CFBundleVersion into $plist"
    echo "stamp-build-number: CFBundleVersion $count"
  else
    fail "can't count the commits in $repo"
  fi
fi

if [ "${GIT_SHA:-dev}" = dev ] && "$buddy" -c "Print :GitSha" "$plist" >/dev/null 2>&1; then
  if sha=$(git -C "$repo" rev-parse --short HEAD 2>/dev/null) && [ -n "$sha" ]; then
    "$buddy" -c "Set :GitSha $sha" "$plist" && echo "stamp-build-number: GitSha $sha"
  fi
fi
exit 0
