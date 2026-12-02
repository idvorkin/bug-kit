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
src=${1:?an .app or .ipa}
want=${2:-}
if [ "${src##*.}" = ipa ]; then
  tmp=$(mktemp -d) || exit 2
  trap 'rm -rf "$tmp"' EXIT
  unzip -q -o "$src" -d "$tmp" || { echo "check-build-numbers: can't unzip $src" >&2; exit 2; }
  src=$(find "$tmp/Payload" -maxdepth 1 -name '*.app' | head -1)
fi
[ -n "$src" ] && [ -d "$src" ] || { echo "check-build-numbers: no app at ${src:-the package}" >&2; exit 2; }
versions=()
while IFS= read -r plist; do
  case "$plist" in */Frameworks/* | *.bundle/*) continue ;; esac
  id=$(plutil -extract CFBundleIdentifier raw "$plist" 2>/dev/null) || continue
  v=$(plutil -extract CFBundleVersion raw "$plist" 2>/dev/null) || {
    echo "check-build-numbers: $id has no build number" >&2
    exit 2
  }
  echo "$id $v"
  versions+=("$v")
done < <(find "$src" -name Info.plist -not -path '*/Frameworks/*' | sort)
[ ${#versions[@]} -gt 0 ] || { echo "check-build-numbers: no bundles in $src" >&2; exit 2; }
first=${versions[0]}
for v in "${versions[@]}"; do
  [ "$v" = "$first" ] || { echo "check-build-numbers: bundles disagree ($first vs $v)" >&2; exit 1; }
done
[ "$first" != 1 ] || { echo "check-build-numbers: still the placeholder build number 1" >&2; exit 1; }
[ -z "$want" ] || [ "$first" = "$want" ] || { echo "check-build-numbers: $first, expected $want" >&2; exit 1; }
echo "check-build-numbers: all ${#versions[@]} bundles are $first"
