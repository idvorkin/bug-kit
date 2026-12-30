#!/usr/bin/env bash
# The over-the-air publish, one copy for every app (story 048; it replaces Context Grabber's, Exercise Analyzer's and
# the voice keyboard's own scripts/…/ota.sh bodies). From the app's checkout, at its committed HEAD:
#   1. resolve the Swift packages (so this bug-kit and its signing guard are the pinned ones, never a stale checkout),
#   2. archive in Release, the build number set to the commit count and BugKitCommit to the commit,
#   3. export it signed for development (method "debugging"; never an App Store export, which a Developer-role App
#      Store Connect key may not sign),
#   4. check every bundle carries that build number (check-build-numbers.sh) and the package names this commit,
#   5. copy <name>-<sha8>.ipa to the Cockpit's builds folder, staged then renamed, within a time limit (a pending
#      Tailscale SSH check otherwise hangs it forever), and record the upload.
# Archive and export use the App Store Connect key through signing-guard.sh, so they go ahead on a locked Mac (story 028)
# and beside any other app's signing build. It waits only for a build that adds a device or a capability, and for another
# build in the same --derived folder.
#
#   ota-build.sh --project ios/App.xcodeproj --scheme App --name vkb [options]
#     --project P | --workspace W   what to build (one of them)
#     --scheme S                    the app's scheme
#     --name PREFIX                 the file's prefix: PREFIX-<sha8>.ipa (grabber, ea, vkb, …)
#     --key-file REL                the app's gitignored key file, relative to the checkout (default scripts/asc-key.local)
#     --derived DIR                 derived data and outputs (default build/ota)
#     --before CMD                  a shell command run first, in the checkout (secrets, xcodegen, …)
#     --setting K=V                 an extra build setting for the archive, repeatable
#     --inputs PATHSPEC             scope untracked input checks, repeatable (default: whole checkout)
#     --build-lock-held             accepted and ignored: no build lock is taken any more
#     --send-thread ID              post the package to this Cockpit thread (larry post) and use no ssh; default
#                                   OTA_SEND_THREAD, which ota-watch.sh --send-thread sets
# OTA_HOLD=1 sends nothing: the package stays here and its line, "ota-package: <file> at <path>", is for ota-watch.sh,
# which sends it to the Cockpit to be held until its test round passes (story 108).
# Where it copies: OTA_HOST and OTA_DIR, else "ota": {"host", "dir"} in ~/.config/bug-kit/apps.json (BUG_KIT_CONFIG),
# as ota-upload.sh. The copy uses python3 and OTA_REMOTE_TIMEOUT (default 120 seconds).
#
# Exits: 0 built and copied; 1 the build or package is wrong; 64 bad arguments; 65 uncommitted build inputs; 69 no
# signing guard, python3 or larry; 75 a lock or the Cockpit was unavailable (an exported package stays built);
# 78 a signing credential needs a person; otherwise a failed build's own code.
set -uo pipefail
kit=$(cd "$(dirname "$0")" && pwd -P) || exit 1

usage() { sed -n '/^#   ota-build\.sh/,/^# Where/{ /^# Where/d; p; }' "$0" | sed 's/^# \{0,1\}//' >&2; exit 64; }
project="" workspace="" scheme="" name="" key_file=scripts/asc-key.local derived=build/ota before=""
send_thread=${OTA_SEND_THREAD:-}
settings=() inputs=()
while [ $# -gt 0 ]; do
  case "$1" in
    --project) [ $# -ge 2 ] || usage; project=$2; shift 2 ;;
    --workspace) [ $# -ge 2 ] || usage; workspace=$2; shift 2 ;;
    --scheme) [ $# -ge 2 ] || usage; scheme=$2; shift 2 ;;
    --name) [ $# -ge 2 ] || usage; name=$2; shift 2 ;;
    --key-file) [ $# -ge 2 ] || usage; key_file=$2; shift 2 ;;
    --derived) [ $# -ge 2 ] || usage; derived=$2; shift 2 ;;
    --before) [ $# -ge 2 ] || usage; before=$2; shift 2 ;;
    --setting)
      [ $# -ge 2 ] && [[ "$2" =~ ^[A-Za-z_][A-Za-z0-9_]*= ]] || usage
      case "$2" in BUGKIT_COMMIT=* | CURRENT_PROJECT_VERSION=*) usage ;; esac
      settings+=("$2"); shift 2 ;;
    --inputs) [ $# -ge 2 ] || usage; inputs+=("$2"); shift 2 ;;
    --build-lock-held) shift ;;
    --send-thread) [ $# -ge 2 ] && [ -n "$2" ] || usage; send_thread=$2; shift 2 ;;
    -h | --help) sed -n '2,/^set /{ /^set /d; p; }' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "ota-build: unknown argument $1" >&2; usage ;;
  esac
done
[ -n "$scheme" ] && [ -n "$name" ] || usage
[ -n "$project$workspace" ] && [ -z "$project" -o -z "$workspace" ] || {
  echo "ota-build: give one of --project or --workspace" >&2
  exit 64
}
[[ "$name" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || { echo "ota-build: --name must be letters, digits, . _ -" >&2; exit 64; }
where=(-project "$project")
[ -z "$workspace" ] || where=(-workspace "$workspace")

repo=$(git rev-parse --show-toplevel 2>/dev/null) || { echo "ota-build: run it from the app's checkout" >&2; exit 64; }
cd "$repo" || exit 1
config=${BUG_KIT_CONFIG:-$HOME/.config/bug-kit/apps.json}
host=${OTA_HOST:-$(jq -r '.ota.host // empty' "$config" 2>/dev/null)}
dir=${OTA_DIR:-$(jq -r '.ota.dir // empty' "$config" 2>/dev/null)}
dir=${dir#\~/}
log=${OTA_UPLOAD_LOG:-$HOME/tmp/agent/notes/ota-uploads.log}

# shellcheck source=asc-key.sh
. "$kit/asc-key.sh"
. "$kit/release-common.sh"
. "$kit/ota-remote.sh"
. "$kit/signing-locks.sh"

hold=${OTA_HOLD:-}
if [ "$hold" = 1 ]; then
  send_thread=""
elif [ -n "$send_thread" ]; then
  command -v larry >/dev/null || { echo "ota-build: --send-thread needs larry on the PATH" >&2; exit 69; }
else
  [ -n "$host" ] && [ -n "$dir" ] || { echo "ota-build: no OTA_HOST/OTA_DIR and no \"ota\" in $config" >&2; exit 64; }
fi
ota_remote_ready ota-build || exit $?

mkdir -p "$derived" || exit 1
# Held to the end: two builds in one folder stop each other (Xcode's "database is locked"), and a second run of the same
# commit would delete the package while the first is still sending it.
exec 9<>"$derived/bugkit-build.lock" || exit 1
lockf -t 3600 9 || { echo "ota-build: another build is still using $derived" >&2; exit 75; }

asc_key_load "$key_file"
asc_key_flags
if ! asc_key_ready; then
  echo "ota-build: no usable App Store Connect key (set ASC_KEY_ID, ASC_ISSUER_ID, ASC_KEY_PATH in $key_file)" >&2
  exit 78
fi

commit=$(git rev-parse --verify HEAD) || exit 1
sha=${commit:0:8}
count=$(release_commit_count "$repo" "$commit") || exit 1
# bug-e2b: a commit not on the repository's main is published as <name>-<sha8>-branch.ipa, never offered as newer.
channel=$(release_channel "$repo" "$commit")
file=$name-$sha$([ "$channel" = main ] || echo -branch).ipa
archive=$derived/Archives/$name-$sha.xcarchive
out=$derived/Export/$name-$sha-dev
packages=$derived/SourcePackages

check_checkout() {
  local head dirty untracked
  head=$(git rev-parse --verify HEAD) || exit 1
  if [ "$head" != "$commit" ]; then
    echo "ota-build: HEAD changed from $commit to $head during the release" >&2
    exit 65
  fi
  dirty=$(git status --porcelain=v1 --untracked-files=no --ignore-submodules=none) || exit 1
  untracked=$(git ls-files --others --exclude-standard -- ${inputs[@]+"${inputs[@]}"}) || exit 1
  if [ -n "$dirty$untracked" ]; then
    echo "ota-build: the checkout has uncommitted build inputs; commit or stash them first:" >&2
    printf '%s\n%s\n' "$dirty" "$untracked" | sed '/^$/d; s/^/  /' >&2
    exit 65
  fi
}

check_checkout
# Both run while the folder's lock is held, so each has a time limit (bug-44r): a stalled fetch must not hold the app's
# next build back for good. BUG_KIT_BEFORE_TIMEOUT (default 1800 s) and
# BUG_KIT_RESOLVE_TIMEOUT (default 900 s).
bounded=$kit/bounded.sh
if [ -n "$before" ]; then
  "$bounded" --tty "${BUG_KIT_BEFORE_TIMEOUT:-1800}" "ota-build: --before" -- /bin/bash -c "$before" ||
    { echo "ota-build: --before failed" >&2; exit 1; }
fi
mkdir -p "$derived/Archives" "$derived/logs" || exit 1
"$bounded" "${BUG_KIT_RESOLVE_TIMEOUT:-900}" "ota-build: resolving packages" -- \
  xcodebuild -resolvePackageDependencies "${where[@]}" -scheme "$scheme" -derivedDataPath "$derived" \
  -clonedSourcePackagesDirPath "$packages" -quiet ||
  { echo "ota-build: resolving packages failed" >&2; exit 1; }
guard=$packages/checkouts/bug-kit/scripts/signing-guard.sh
[ -x "$guard" ] || { echo "ota-build: no signing guard at $guard" >&2; exit 69; }
check_checkout

# The app's pinned guard may be too old to take these itself.
signing_locks_take 0 || exit $?

t0=$(date +%s)
echo "ota-build: archiving $name at $sha, build $count, signing with the App Store Connect key ($derived/logs/archive.log)"
rm -rf "$archive" || exit 1
/bin/bash "$guard" xcodebuild "${where[@]}" -scheme "$scheme" -configuration Release \
  -destination generic/platform=iOS -derivedDataPath "$derived" -archivePath "$archive" \
  -clonedSourcePackagesDirPath "$packages" -disableAutomaticPackageResolution \
  -allowProvisioningUpdates "${ASC_AUTH[@]}" \
  BUGKIT_COMMIT="$commit" CURRENT_PROJECT_VERSION="$count" ${settings[@]+"${settings[@]}"} \
  archive >"$derived/logs/archive.log" 2>&1
rc=$?
grep -E 'error:' "$derived/logs/archive.log" | sort -u | head -20 >&2
[ "$rc" -eq 0 ] || { echo "ota-build: archive failed ($rc; 78: the Xcode account, tell the person)" >&2; exit "$rc"; }
grep -q "ARCHIVE SUCCEEDED" "$derived/logs/archive.log" ||
  { echo "ota-build: no ARCHIVE SUCCEEDED in $derived/logs/archive.log" >&2; exit 1; }
t1=$(date +%s)

team=$(/usr/libexec/PlistBuddy -c 'Print :ApplicationProperties:Team' "$archive/Info.plist" 2>/dev/null) || team=""
rm -rf "$out" && mkdir -p "$out" || exit 1
{
  echo '<?xml version="1.0" encoding="UTF-8"?>'
  echo '<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">'
  echo '<plist version="1.0"><dict>'
  echo '<key>method</key><string>debugging</string><key>signingStyle</key><string>automatic</string>'
  [ -z "$team" ] || echo "<key>teamID</key><string>$team</string>"
  echo '<key>thinning</key><string>&lt;none&gt;</string>'
  echo '</dict></plist>'
} >"$out/ExportOptions.plist" || exit 1
echo "ota-build: exporting development-signed ($derived/logs/export.log)"
/bin/bash "$guard" xcodebuild -exportArchive -archivePath "$archive" -exportPath "$out" \
  -exportOptionsPlist "$out/ExportOptions.plist" -allowProvisioningUpdates "${ASC_AUTH[@]}" \
  >"$derived/logs/export.log" 2>&1
rc=$?
if [ "$rc" -ne 0 ] || ! grep -q "EXPORT SUCCEEDED" "$derived/logs/export.log"; then
  tail -20 "$derived/logs/export.log" >&2
  echo "ota-build: export failed ($rc)" >&2
  exit $((rc == 0 ? 1 : rc))
fi
exec 6>&- 7>&-
ipas=("$out/"*.ipa)
ipa=${ipas[0]}
[ "${#ipas[@]}" -eq 1 ] && [ -f "$ipa" ] || { echo "ota-build: expected one .ipa in $out" >&2; exit 1; }
t2=$(date +%s)

tmp=$(mktemp -d) || exit 1
trap 'rm -rf "$tmp"' EXIT
app=$(release_ipa_app "$ipa" "$tmp") || exit 1
/bin/bash "$kit/check-build-numbers.sh" "$app" "$count" || {
  echo "ota-build: $ipa's build numbers are wrong; nothing copied" >&2
  exit 1
}
release_commit_marker "$app/Info.plist"
if [ -z "$commit_marker" ] || [[ "$commit_marker" = *-dirty ]] ||
  [ "$(git rev-parse --verify --quiet "$commit_marker^{commit}")" != "$commit" ]; then
  echo "ota-build: the package doesn't say it is $commit (BugKitCommit/GitSha/BUGKIT_COMMIT); nothing copied" >&2
  exit 1
fi

full_sum=$(ota_sha256 "$ipa") && [ -n "$full_sum" ] || exit 1
sum=${full_sum:0:16}
check_checkout
if [ "$hold" = 1 ]; then
  echo "ota-package: $file at $ipa"
  echo "ota-build: $file is built and not sent (build $count, sha256 $sum; archive $((t1 - t0)) s, export $((t2 - t1)) s)"
  exit 0
fi
# ota-watch.sh reads the "publication to … ; package at …" lines below to send the package again without a build: their
# words are a contract, also with the versions apps have pinned.
if [ -n "$send_thread" ]; then
  dest="thread $send_thread"
  branch=main
  [ "$channel" = main ] || branch=$(git branch --show-current)
  ota_larry_send "$send_thread" "$ipa" "$file" "$name" "$commit" "${branch:-none, not on main}" "$full_sum" \
    "$(plutil -extract CFBundleShortVersionString raw "$app/Info.plist" 2>/dev/null || echo unknown)" "$count"
else
  dest=$host:$dir/$file
  ota_remote_run ota_remote_copy "$host" "$dir/$file" "$ipa"
fi
rc=$?
if [ "$rc" != 0 ] && [ -n "$send_thread" ]; then
  echo "ota-build: publication to thread $send_thread of $file unconfirmed ($rc); package at $ipa" >&2
  exit 75
fi
case $rc in
  0) ;;
  124)
    echo "ota-build: publication to $host:$dir/$file unconfirmed within ${limit}s (a pending Tailscale SSH check?); package at $ipa" >&2
    exit 75
    ;;
  *)
    echo "ota-build: publication to $host:$dir/$file failed; package at $ipa" >&2
    exit 75
    ;;
esac
t3=$(date +%s)
line="$file -> $dest (build $count, sha256 $sum; archive $((t1 - t0)) s, export $((t2 - t1)) s, copy $((t3 - t2)) s)"
echo "ota-build: $line"
mkdir -p "$(dirname "$log")" 2>/dev/null && echo "$(date '+%F %T') $name: $line" >>"$log" || true
exit 0
