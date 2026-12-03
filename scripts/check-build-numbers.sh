#!/usr/bin/env bash
# check-build-numbers.sh <.app or .ipa> [expected]: every bundle inside (the app, a watch app, every extension) has a
# build number (CFBundleVersion), they all agree, it isn't the placeholder "1", and it equals [expected] when given.
# Prints one "<bundle id> <build>" line per bundle. An install whose bundles disagree fails on the device; a build stuck
# at "1" can't be told apart from another. One copy for every app (story 048; from Exercise Analyzer's and the voice
# keyboard's scripts). Frameworks and resource bundles are not checked: they carry their own versions.
#
# Exits: 0 all good; 1 they disagree, are the placeholder or aren't [expected]; 2 a bundle has no build number, or there
# is no app to read.
set -uo pipefail
kit=$(cd "$(dirname "$0")" && pwd -P) || exit 2
. "$kit/release-common.sh"
src=${1:?an .app or .ipa}
want=${2:-}
src=${src%/}
[[ "$src" = /* ]] || src=$PWD/$src
tmp=$(mktemp -d) || exit 2
trap 'rm -rf "$tmp"' EXIT
if [ "${src##*.}" = ipa ]; then
  src=$(release_ipa_app "$src" "$tmp") || exit 2
fi
[ -d "$src" ] && [[ "$src" = *.app ]] || { echo "check-build-numbers: no app at $src" >&2; exit 2; }
find -H "$src" \( -name Frameworks -o -name '*.bundle' \) -prune -o \
  \( -name '*.app' -o -name '*.appex' \) -print0 >"$tmp/bundles" || exit 2
versions=()
while IFS= read -r -d '' bundle; do
  plist=$bundle/Info.plist
  if ! id=$(plutil -extract CFBundleIdentifier raw "$plist" 2>/dev/null) || [ -z "$id" ]; then
    echo "check-build-numbers: $bundle has no readable bundle identifier" >&2
    exit 2
  fi
  if ! v=$(plutil -extract CFBundleVersion raw "$plist" 2>/dev/null) || [ -z "$v" ]; then
    echo "check-build-numbers: $id has no build number" >&2
    exit 2
  fi
  echo "$id $v"
  versions+=("$v")
done <"$tmp/bundles"
[ ${#versions[@]} -gt 0 ] || { echo "check-build-numbers: no bundles in $src" >&2; exit 2; }
first=${versions[0]}
for v in "${versions[@]}"; do
  [ "$v" = "$first" ] || { echo "check-build-numbers: bundles disagree ($first vs $v)" >&2; exit 1; }
done
[ "$first" != 1 ] || { echo "check-build-numbers: still the placeholder build number 1" >&2; exit 1; }
[ -z "$want" ] || [ "$first" = "$want" ] || { echo "check-build-numbers: $first, expected $want" >&2; exit 1; }
echo "check-build-numbers: all ${#versions[@]} bundles are $first"
