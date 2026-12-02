#!/usr/bin/env bash
# The over-the-air publish, one copy for every app (story 048; it replaces Context Grabber's, Exercise Analyzer's and
# the voice keyboard's own scripts/…/ota.sh bodies). From the app's checkout, at its committed HEAD:
#   1. resolve the Swift packages (so this bug-kit and its signing guard are the pinned ones, never a stale checkout),
#   2. archive in Release, the build number set to the commit count and BugKitCommit to the commit,
#   3. export it signed for development (method "debugging"; never an App Store export, which a Developer-role App
#      Store Connect key may not sign),
#   4. check every bundle carries that build number (check-build-numbers.sh) and the package names this commit,
#   5. copy <name>-<sha8>.ipa to the Cockpit's builds folder, staged then renamed, within a time limit (a pending
#      Tailscale SSH check otherwise hangs it forever),
#   6. record the deploy (and run --record's command with the full commit).
# Archive and export sign under ~/tmp/agent/locks/xcode-signing.lock through signing-guard.sh, with the App Store
# Connect key when one is configured (asc-key.sh), so they go ahead on a locked Mac (story 028). The whole run holds the
# build lane's lock (--lane-lock).
#
#   ota-build.sh --project ios/App.xcodeproj --scheme App --name vkb [options]
#     --project P | --workspace W   what to build (one of them)
#     --scheme S                    the app's scheme
#     --name PREFIX                 the file's prefix: PREFIX-<sha8>.ipa (grabber, ea, vkb, …)
#     --key-file REL                the app's gitignored key file, relative to the checkout (default scripts/asc-key.local)
#     --require-key                 refuse (exit 78) without a usable key instead of signing with Xcode's Apple ID
#     --derived DIR                 derived data and outputs (default build/ota)
#     --before CMD                  a shell command run first, in the checkout (secrets, xcodegen, …)
#     --setting K=V                 an extra build setting for the archive, repeatable
#     --inputs PATHSPEC             untracked files under it count as uncommitted build inputs, repeatable
#     --lane-lock FILE|none         the build lane's lock (default ~/tmp/agent/locks/build.lock)
#     --timeout SECONDS             the copy's limit (default OTA_REMOTE_TIMEOUT or 120)
#     --record CMD                  run CMD <full commit> after a successful copy (e.g. a deploys ledger)
#     --dry-run                     print the plan and stop
# Where it copies: OTA_HOST and OTA_DIR, else "ota": {"host", "dir"} in ~/.config/bug-kit/apps.json (BUG_KIT_CONFIG),
# as ota-upload.sh.
#
# Exits: 0 built and copied; 1 the build or package is wrong; 64 bad arguments; 65 uncommitted build inputs; 69 no
# signing guard; 75 the lane or the Cockpit was unavailable (the package stays built); 78 a signing credential needs a
# person; otherwise a failed build's own code.
set -uo pipefail
kit=$(cd "$(dirname "$0")" && pwd -P) || exit 1

usage() { sed -n '17,32p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 64; }
project="" workspace="" scheme="" name="" key_file=scripts/asc-key.local require_key=0 derived=build/ota before=""
lane_lock=$HOME/tmp/agent/locks/build.lock limit=${OTA_REMOTE_TIMEOUT:-120} record="" dry=0
settings=() inputs=()
while [ $# -gt 0 ]; do
  case "$1" in
    --project) [ $# -ge 2 ] || usage; project=$2; shift 2 ;;
    --workspace) [ $# -ge 2 ] || usage; workspace=$2; shift 2 ;;
    --scheme) [ $# -ge 2 ] || usage; scheme=$2; shift 2 ;;
    --name) [ $# -ge 2 ] || usage; name=$2; shift 2 ;;
    --key-file) [ $# -ge 2 ] || usage; key_file=$2; shift 2 ;;
    --require-key) require_key=1; shift ;;
    --derived) [ $# -ge 2 ] || usage; derived=$2; shift 2 ;;
    --before) [ $# -ge 2 ] || usage; before=$2; shift 2 ;;
    --setting) [ $# -ge 2 ] && [[ "$2" == *=* ]] || usage; settings+=("$2"); shift 2 ;;
    --inputs) [ $# -ge 2 ] || usage; inputs+=("$2"); shift 2 ;;
    --lane-lock) [ $# -ge 2 ] || usage; lane_lock=$2; shift 2 ;;
    --timeout) [ $# -ge 2 ] || usage; limit=$2; shift 2 ;;
    --record) [ $# -ge 2 ] || usage; record=$2; shift 2 ;;
    --dry-run) dry=1; shift ;;
    -h | --help) sed -n '2,36p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "ota-build: unknown argument $1" >&2; usage ;;
  esac
done
[ -n "$scheme" ] && [ -n "$name" ] || usage
[ -n "$project$workspace" ] && [ -z "$project" -o -z "$workspace" ] || {
  echo "ota-build: give one of --project or --workspace" >&2
  exit 64
}
[[ "$name" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || { echo "ota-build: --name must be letters, digits, . _ -" >&2; exit 64; }
[[ "$limit" =~ ^[1-9][0-9]*$ ]] || { echo "ota-build: --timeout must be a positive number of seconds" >&2; exit 64; }
where=(-project "$project")
[ -z "$workspace" ] || where=(-workspace "$workspace")

repo=$(git rev-parse --show-toplevel 2>/dev/null) || { echo "ota-build: run it from the app's checkout" >&2; exit 64; }
cd "$repo" || exit 1
config=${BUG_KIT_CONFIG:-$HOME/.config/bug-kit/apps.json}
host=${OTA_HOST:-$(jq -r '.ota.host // empty' "$config" 2>/dev/null)}
dir=${OTA_DIR:-$(jq -r '.ota.dir // empty' "$config" 2>/dev/null)}
dir=${dir#\~/}
log=${OTA_UPLOAD_LOG:-$HOME/tmp/agent/notes/ota-uploads.log}
guard=${OTA_SIGNING_GUARD:-$kit/signing-guard.sh}

# shellcheck source=asc-key.sh
. "$kit/asc-key.sh"
asc_key_load "$key_file"
asc_key_flags

commit=$(git rev-parse HEAD) || exit 1
sha=${commit:0:8}
count=$(git rev-list --count "$commit") || exit 1
file=$name-$sha.ipa
archive=$derived/Archives/$name-$sha.xcarchive
out=$derived/Export/$name-$sha-dev

if [ "$dry" = 1 ]; then
  echo "ota-build: dry run, from $repo:"
  echo "  build:    $scheme at $sha, build $count"
  echo "  signs:    with $(asc_key_mode)"
  echo "  archive:  $archive"
  echo "  export:   $out (development)"
  echo "  copy:     ${host:-<no OTA_HOST>}:${dir:-<no OTA_DIR>}/$file within ${limit}s"
  exit 0
fi

[ -n "$host" ] && [ -n "$dir" ] || { echo "ota-build: no OTA_HOST/OTA_DIR and no \"ota\" in $config" >&2; exit 64; }
if [ "$require_key" = 1 ] && ! asc_key_ready; then
  echo "ota-build: no usable App Store Connect key (set ASC_KEY_ID, ASC_ISSUER_ID, ASC_KEY_PATH in $key_file)" >&2
  exit 78
fi
[ -x "$guard" ] || { echo "ota-build: no signing guard at $guard" >&2; exit 69; }

# The build lane, for the whole run (an fd lock, so the before-step and both builds sit inside it).
if [ "$lane_lock" != none ]; then
  mkdir -p "$(dirname "$lane_lock")" || exit 1
  exec 9<>"$lane_lock" || exit 1
  lockf -t 3600 9 || { echo "ota-build: the build lane ($lane_lock) stayed busy" >&2; exit 75; }
fi

dirty=$(git status --porcelain=v1 --untracked-files=no) || exit 1
untracked=""
[ ${#inputs[@]} -eq 0 ] || untracked=$(git ls-files --others --exclude-standard -- "${inputs[@]}") || exit 1
if [ -n "$dirty$untracked" ]; then
  echo "ota-build: the checkout has uncommitted build inputs; commit or stash them first:" >&2
  printf '%s\n%s\n' "$dirty" "$untracked" | sed '/^$/d; s/^/  /' >&2
  exit 65
fi

if [ -n "$before" ]; then
  /bin/bash -c "$before" || { echo "ota-build: --before failed" >&2; exit 1; }
fi
mkdir -p "$derived/Archives" "$derived/logs" || exit 1
xcodebuild -resolvePackageDependencies "${where[@]}" -scheme "$scheme" -derivedDataPath "$derived" -quiet ||
  { echo "ota-build: resolving packages failed" >&2; exit 1; }

signing=$HOME/tmp/agent/locks/xcode-signing.lock
t0=$(date +%s)
echo "ota-build: archiving $name at $sha, build $count, signing with $(asc_key_mode) ($derived/logs/archive.log)"
rm -rf "$archive"
lockf -k "$signing" "$guard" xcodebuild "${where[@]}" -scheme "$scheme" -configuration Release \
  -destination generic/platform=iOS -derivedDataPath "$derived" -archivePath "$archive" \
  -allowProvisioningUpdates ${ASC_AUTH[@]+"${ASC_AUTH[@]}"} \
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
lockf -k "$signing" "$guard" xcodebuild -exportArchive -archivePath "$archive" -exportPath "$out" \
  -exportOptionsPlist "$out/ExportOptions.plist" -allowProvisioningUpdates ${ASC_AUTH[@]+"${ASC_AUTH[@]}"} \
  >"$derived/logs/export.log" 2>&1
rc=$?
if [ "$rc" -ne 0 ] || ! grep -q "EXPORT SUCCEEDED" "$derived/logs/export.log"; then
  tail -20 "$derived/logs/export.log" >&2
  echo "ota-build: export failed ($rc)" >&2
  exit $((rc == 0 ? 1 : rc))
fi
ipa=$(find "$out" -maxdepth 1 -name '*.ipa' | head -1)
[ -f "$ipa" ] || { echo "ota-build: the export left no .ipa in $out" >&2; exit 1; }
t2=$(date +%s)

"$kit/check-build-numbers.sh" "$ipa" "$count" || { echo "ota-build: $ipa's build numbers are wrong; nothing copied" >&2; exit 1; }
plist=$(mktemp) || exit 1
trap 'rm -f "$plist"' EXIT
unzip -p "$ipa" 'Payload/*.app/Info.plist' >"$plist" 2>/dev/null || { echo "ota-build: can't read $ipa" >&2; exit 1; }
said=$(plutil -extract BugKitCommit raw "$plist" 2>/dev/null || plutil -extract GitSha raw "$plist" 2>/dev/null) || said=""
case "$commit" in
  "$said"*) [ ${#said} -ge 7 ] || said="" ;;
  *) said="" ;;
esac
[ -n "$said" ] || { echo "ota-build: the package doesn't say it is $commit (BugKitCommit/GitSha); nothing copied" >&2; exit 1; }

sum=$(shasum -a 256 "$ipa" | cut -c1-16)
stage="$dir/.$file.$$.$RANDOM.part"
if ! timeout -s KILL "${limit}s" /bin/bash -c '
  scp -q -o BatchMode=yes -o ConnectTimeout=15 -- "$1" "$2:$3" &&
    ssh -o BatchMode=yes -o ConnectTimeout=15 -- "$2" mv -f -- "$3" "$4" && exit 0
  ssh -o BatchMode=yes -o ConnectTimeout=15 -- "$2" rm -f -- "$3" >/dev/null 2>&1
  exit 1
' ota-build "$ipa" "$host" "$stage" "$dir/$file"; then
  echo "ota-build: couldn't copy to $host:$dir/$file within ${limit}s (a pending Tailscale SSH check?);" \
    "the package is built at $ipa: fix the copy and rerun" >&2
  exit 75
fi
t3=$(date +%s)
line="$file -> $host:$dir/$file (build $count, sha256 $sum; archive $((t1 - t0)) s, export $((t2 - t1)) s, copy $((t3 - t2)) s)"
echo "ota-build: $line"
mkdir -p "$(dirname "$log")" 2>/dev/null && echo "$(date '+%F %T') $name: $line" >>"$log" || true
if [ -n "$record" ]; then
  /bin/bash -c "$record \"\$1\"" record "$commit" || echo "ota-build: warning: --record failed; the build is published" >&2
fi
exit 0
