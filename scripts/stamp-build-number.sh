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
# A passed-in CURRENT_PROJECT_VERSION is left alone; unset, empty or 1 (the Xcode template's placeholder, which
# check-build-numbers.sh refuses) selects the commit count. GitSha is filled with the short
# commit only where the plist already has the key and nobody passed GIT_SHA.
# BugKitBuilt is always set to the time of this build (ISO 8601, UTC), which About reads as the built date.
# When the commits can't be counted (a shallow clone, no git, not a checkout) the build FAILS and says why: a build that
# quietly stays "1" is the bug this exists to prevent. STAMP_BUILD_NUMBER_OPTIONAL=1 makes that a warning (a build
# outside any checkout, e.g. from an exported source tree).
set -uo pipefail
kit=$(cd "$(dirname "$0")" && pwd -P) || exit 1
. "$kit/release-common.sh"
plist=${1:?the built Info.plist}
start=${SRCROOT:-.}
repo=${2:-$(git -C "$start" rev-parse --show-toplevel 2>/dev/null || echo "$start")}
buddy=/usr/libexec/PlistBuddy

fail() {
  echo "error: stamp-build-number: $1" >&2
  exit 1
}

[ -f "$plist" ] || fail "no Info.plist at $plist"
plutil -lint -- "$plist" >/dev/null || fail "invalid Info.plist at $plist"

if [ "${CURRENT_PROJECT_VERSION:-1}" = 1 ]; then
  if count=$(release_commit_count "$repo" HEAD 2>&1); then
    if "$buddy" -c "Print :CFBundleVersion" "$plist" >/dev/null 2>&1; then
      "$buddy" -c "Set :CFBundleVersion $count" "$plist" || fail "can't write CFBundleVersion into $plist"
    else
      "$buddy" -c "Add :CFBundleVersion string $count" "$plist" || fail "can't write CFBundleVersion into $plist"
    fi
    echo "stamp-build-number: CFBundleVersion $count"
  elif [ "${STAMP_BUILD_NUMBER_OPTIONAL:-0}" = 1 ]; then
    echo "stamp-build-number: warning: $count; CFBundleVersion stays as built"
  else
    fail "$count (STAMP_BUILD_NUMBER_OPTIONAL=1 keeps the built version)"
  fi
fi

# An incremental build can keep the last build's plist, so a time already there is replaced.
built=$(date -u +%Y-%m-%dT%H:%M:%SZ)
"$buddy" -c "Set :BugKitBuilt $built" "$plist" >/dev/null 2>&1 \
  || "$buddy" -c "Add :BugKitBuilt string $built" "$plist" || fail "can't write BugKitBuilt into $plist"
echo "stamp-build-number: BugKitBuilt $built"

if [ "${GIT_SHA:-dev}" = dev ] && "$buddy" -c "Print :GitSha" "$plist" >/dev/null 2>&1; then
  if sha=$(git -C "$repo" rev-parse --short HEAD 2>/dev/null) && [ -n "$sha" ]; then
    "$buddy" -c "Set :GitSha $sha" "$plist" || fail "can't write GitSha into $plist"
    echo "stamp-build-number: GitSha $sha"
  fi
fi
exit 0
