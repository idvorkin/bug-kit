#!/usr/bin/env bash
# Build an app once and install it on every paired iPhone and iPad (and, with --watch, its watch app on the
# watch), beside any other app's builds. The shape of EA `run-device`, CG `native-run-device` and MM `just ipad`,
# for all devices at once. See docs/ops/deploying.md and docs/ops/signing.md.
#
#   scripts/deploy-all.sh <app> [--only <device-dir>[,<device-dir>…]] [--register <device-dir>] [--watch] [--dry-run]
#
#   <app>        a name in ~/.config/bug-kit/apps.json whose entry has a "build" object (see listener/apps.example.json)
#   --only       just these devices, by the model folder names the listener uses (iphone-17-pro, ipad-air-11-inch-m3)
#   --register   build with this device as the destination (with -allowProvisioningDeviceRegistration), for a
#                device not yet in the provisioning profile; a key whose role can register devices, or else the Xcode
#                account signed in and the key turned off: BUGKIT_ASC_KEY=0 deploy-all.sh <app> --register <dev>
#   --watch      also install the embedded watch app ("watch_app" in the build object) on each paired watch
#   --dry-run    print the commands; build and install nothing
#
# Rules it keeps (sources in docs/ops):
#   - an older build never lands last: the whole run holds this app's lock (~/tmp/agent/locks/install-<bundle>.lock) and
#     its build folder's (<derived_data>/bugkit-build.lock), and each install the device's (device-<udid>.lock);
#   - other apps' signing builds don't hold it back: signing-guard.sh takes the signing lock only for a build without the
#     App Store Connect key. A --register run takes it too and signs alone (BUGKIT_SIGN_ALONE=1); set that for a new capability too;
#   - a failed build never installs the previous bundle: success is "BUILD SUCCEEDED" in the output (EA #43);
#   - the app installed is the commit it names: a checkout pulled, switched or edited after the commit is read
#     (under the locks) stops it (65), before the build or after it, with nothing installed (bug-px4n);
#   - after the installs, the installed bundle goes over the air (ota-upload.sh, in the background; never fails the run),
#     but not main's build of an app with a test round (story 108);
#   - for a build without the key, signing-guard.sh waits up to 2 minutes for Mac unlock (then exits 80, nothing built);
#     it prevents display sleep during every build;
#   - the guard signs with the Mac's App Store Connect key when it has one (story 029, docs/ops/signing.md);
#   - the guard's account stop (exit 78: "No Accounts", or "Failed to load credentials" in an unkeyed or failed build)
#     stops the run: tell the person and never retry automatically;
#   - a launch refused because the device is locked (CoreDeviceError 10002) is a soft success: installed, opens when
#     unlocked; a build destination locked at build time ("needs to be unlocked") exits 79 naming the device, not as a
#     build failure; a watch that refuses (1011/4000, usage assertion, timeout) is asleep, not broken.
set -uo pipefail
CONFIG=${BUG_KIT_CONFIG:-$HOME/.config/bug-kit/apps.json}
SIGNING_GUARD=${BUG_KIT_SIGNING_GUARD:-$(cd "$(dirname "$0")" && pwd)/signing-guard.sh}  # the override is for tests
OTA_UPLOADER=$(cd "$(dirname "$0")" && pwd)/ota-upload.sh
# Every devicectl call runs inside this app's lock, so each has a time limit (bug-44r): a stalled device must not
# hold the app's next deploy back for good. BUG_KIT_INSTALL_TIMEOUT bounds each install (default 900 s, above a large
# app over the network); BUG_KIT_DEVICECTL_TIMEOUT the device list and each launch (default 120 s).
BOUNDED=$(cd "$(dirname "$0")" && pwd)/bounded.sh
install_limit=${BUG_KIT_INSTALL_TIMEOUT:-900} call_limit=${BUG_KIT_DEVICECTL_TIMEOUT:-120}
LOCKS=$HOME/tmp/agent/locks
app=${1:?usage: deploy-all.sh <app> [--only devs] [--register dev] [--watch] [--dry-run]}
shift
only="" register="" watch=0 dry=0
while [ $# -gt 0 ]; do
  case "$1" in
    --only) only=$2; shift 2 ;;
    --register) register=$2; shift 2 ;;
    --watch) watch=1; shift ;;
    --dry-run) dry=1; shift ;;
    *) echo "unknown option $1" >&2; exit 2 ;;
  esac
done

exec 3>&2  # the terminal's stderr, kept for run() and the guard's own messages when output is captured
run() {  # prints the command; runs it unless --dry-run
  { printf '+ '; printf '%q ' "$@"; echo; } >&3
  [ "$dry" = 1 ] || "$@"
}

cfg=$(jq -c --arg a "$app" '.apps[] | select(.name == $a)' "$CONFIG")
[ -n "$cfg" ] || { echo "no app '$app' in $CONFIG" >&2; exit 2; }
build=$(jq -c '.build // empty' <<<"$cfg")
[ -n "$build" ] || { echo "'$app' has no \"build\" object in $CONFIG" >&2; exit 2; }
repo=$(jq -r '.repo' <<<"$cfg"); repo=${repo/#\~/$HOME}
bundle=$(jq -r '.bundle' <<<"$cfg")
dir="$repo/$(jq -r '.build.dir // "."' <<<"$cfg")"
scheme=$(jq -r '.build.scheme' <<<"$cfg")
project=$(jq -r '.build.project // empty' <<<"$cfg")
workspace=$(jq -r '.build.workspace // empty' <<<"$cfg")
derived=$(jq -r '.build.derived_data // "Build"' <<<"$cfg")
product=$(jq -r '.build.app' <<<"$cfg")
watch_app=$(jq -r '.build.watch_app // empty' <<<"$cfg")
xcodegen=$(jq -r '.build.xcodegen // empty' <<<"$cfg")  # the folder holding project.yml, relative to the repo

# One run at a time per app and per build folder: re-run this script under both locks (kernel locks, dropped when the run
# ends; -k keeps the files so a waiter never locks one just removed). The app's own lock covers a run from another
# worktree, the folder's an ota-build.sh in the same folder. A dry run builds nothing and takes no lock.
if [ "$dry" = 0 ] && [ -z "${BUG_KIT_LOCKED:-}" ]; then
  [ -d "$dir" ] || { echo "no build dir $dir" >&2; exit 2; }
  case $derived in /*) folder=$derived ;; *) folder=$dir/$derived ;; esac
  mkdir -p "$LOCKS" "$folder" || exit 1
  echo "waiting for any other deploy of $app, or build in $folder (up to an hour each)…"
  BUG_KIT_LOCKED=1 exec lockf -k -t 3600 "$LOCKS/install-$bundle.lock" lockf -k -t 3600 "$folder/bugkit-build.lock" \
    "$0" "$app" ${only:+--only "$only"} ${register:+--register "$register"} $([ "$watch" = 1 ] && echo --watch)
fi

settings=()  # bash 3.2 (macOS /bin/bash) has no mapfile
# Build settings: {sha} and {branch} become the repo's short commit and branch (CG bakes them into About);
# {describe} is the short commit plus "-dirty" when the tree has uncommitted changes (MM), for BUGKIT_COMMIT.
# bug-px4n: they are baked into the app, so the code built must still be theirs. checkout prints the commit, the
# branch and a hash of the uncommitted edits to tracked files (what "-dirty" means; other untracked files come and go).
# unchanged stops the run (65) when they no longer match "$before". Outside a git checkout both sides are empty.
checkout() {
  git -C "$repo" rev-parse --verify --quiet HEAD && git -C "$repo" branch --show-current \
    && GIT_OPTIONAL_LOCKS=0 git -C "$repo" diff --no-ext-diff --binary HEAD | shasum
} 2>/dev/null
unchanged() {  # unchanged <what did not happen>
  [ "$(checkout)" = "$before" ] && return
  echo "error: $repo changed (its commit, branch or tracked files) while deploying $describe: $1. Deploy again." >&2
  exit 65
}
before=$(checkout)
sha=$(git -C "$repo" rev-parse --short HEAD 2>/dev/null || echo unknown)
branch=$(git -C "$repo" branch --show-current 2>/dev/null || echo unknown)
describe=$(git -C "$repo" describe --always --dirty --exclude='*' 2>/dev/null || echo unknown)
while IFS= read -r s; do
  [ -n "$s" ] || continue
  s=${s//\{sha\}/$sha}; s=${s//\{describe\}/$describe}; settings+=("${s//\{branch\}/$branch}")
done < <(jq -r '.build.settings // [] | .[]' <<<"$cfg")

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
"$BOUNDED" "$call_limit" "listing devices" -- xcrun devicectl list devices --json-output "$tmp/devices.json" \
  >/dev/null 2>"$tmp/list.err" || { cat "$tmp/list.err" >&2; echo "devicectl list devices failed" >&2; exit 1; }
jq -r '[.result.devices[] | select(.hardwareProperties.reality == "physical")]
       | map({id: .identifier, udid: .hardwareProperties.udid, type: .hardwareProperties.deviceType,
              dir: ((.hardwareProperties.marketingName // .hardwareProperties.productType)
                    | ascii_downcase | gsub("[^a-z0-9]+"; "-") | ltrimstr("-") | rtrimstr("-"))})
       | .[] | "\(.dir) \(.id) \(.udid) \(.type)"' "$tmp/devices.json" >"$tmp/all"
phones=$(awk '$4 == "iPhone" || $4 == "iPad"' "$tmp/all")
if [ -n "$only" ]; then phones=$(grep -E "^($(tr ',' '|' <<<"$only")) " <<<"$phones" || true); fi
[ -n "$phones" ] || { echo "no matching paired iPhone or iPad"; exit 1; }
echo "devices:"; awk '{print "  " $1 " (" $4 ")"}' <<<"$phones"

# The destination: the device being registered, else the first one. Its hardware UDID, as xcodebuild wants.
dest_line=$(if [ -n "$register" ]; then grep "^$register " <<<"$phones"; else head -1 <<<"$phones"; fi)
[ -n "$dest_line" ] || { echo "no device '$register'" >&2; exit 2; }
dest_udid=$(awk '{print $3}' <<<"$dest_line")

cd "$dir" || { echo "no build dir $dir" >&2; exit 2; }
[ "$dry" = 1 ] || unchanged "nothing built"
# After any project.yml change, or the build silently uses the old project.
[ -n "$xcodegen" ] && { (cd "$repo/$xcodegen" && run xcodegen generate --quiet) || { echo "xcodegen failed" >&2; exit 1; }; }
if [ "$dry" = 0 ]; then  # a tracked project file xcodegen rewrote is not a change; another commit or branch still is
  now=$(checkout)
  [ "${now%$'\n'*}" = "${before%$'\n'*}" ] && before=$now
  unchanged "nothing built"
fi

container=(-project "$project"); [ -n "$workspace" ] && container=(-workspace "$workspace")
echo "building $scheme once, for $(awk '{print $1}' <<<"$dest_line")"
if [ "$dry" = 1 ]; then
  run xcodebuild "${container[@]}" -scheme "$scheme" -derivedDataPath "$derived" -destination "platform=iOS,id=$dest_udid" \
    -allowProvisioningUpdates -allowProvisioningDeviceRegistration ${settings[@]+"${settings[@]}"} build
else
  [ -z "$register" ] || export BUGKIT_SIGN_ALONE=1
  out=$("$SIGNING_GUARD" xcodebuild "${container[@]}" -scheme "$scheme" -derivedDataPath "$derived" \
    -destination "platform=iOS,id=$dest_udid" -allowProvisioningUpdates -allowProvisioningDeviceRegistration \
    ${settings[@]+"${settings[@]}"} build 2>&3)
  build_status=$?
  echo "$out" | grep -E "error:|BUILD (SUCCEEDED|FAILED)" | sort -u | head -40
  # The guard decides account loss (78): a keyed build that succeeds logs "Failed to load credentials" as noise.
  # The guard already said why and what to do on stderr.
  [ "$build_status" -eq 78 ] && exit 78
  # The guard already said why on stderr: the Mac stayed locked (80, #77) or a signing lock stayed busy (75).
  case $build_status in 75 | 80) exit "$build_status" ;; esac
  if [ "$build_status" -ne 0 ] && grep -q 'Timed out waiting for all destinations' <<<"$out" \
    && grep -q 'needs to be unlocked' <<<"$out"; then
    echo "$(awk '{print $1}' <<<"$dest_line") is locked: unlock it and deploy again (nothing was built or installed)" >&2
    exit 79
  fi
  [ "$build_status" -eq 0 ] || { echo "build failed: nothing installed" >&2; exit "$build_status"; }
  grep -q "BUILD SUCCEEDED" <<<"$out" || { echo "build failed: nothing installed" >&2; exit 1; }
  unchanged "nothing installed"
fi

# install <seconds> <what> <udid> <device id> <app>: one install at a time per device.
install() {
  mkdir -p "$LOCKS"
  run lockf -k -t 3600 "$LOCKS/device-$3.lock" "$BOUNDED" "$1" "$2" -- \
    xcrun devicectl device install app --device "$4" "$5"
}

status=0 installed=0
while read -r name id udid type; do
  if ! install "$install_limit" install "$udid" "$id" "$product" >"$tmp/install" 2>&1; then
    if grep -q 'did not finish within' "$tmp/install"; then
      echo "== $name: $(grep -m1 'did not finish within' "$tmp/install" | sed 's/;.*//') (device asleep or unreachable?)"
    elif grep -q 'already locked' "$tmp/install"; then
      echo "== $name: not installed: another install on it held it for an hour"
    elif grep -q -i -E 'profile|0xe8008012|not.*(included|registered)' "$tmp/install"; then
      echo "== $name: not in the provisioning profile; run: scripts/deploy-all.sh $app --register $name"
    else
      echo "== $name: install failed: $(grep -m1 -i error "$tmp/install" | cut -c1-140)"
    fi
    status=1
    continue
  fi
  installed=$((installed + 1))
  if run "$BOUNDED" "$call_limit" launch -- xcrun devicectl device process launch --device "$id" "$bundle" \
    >"$tmp/launch" 2>&1; then
    echo "== $name: installed and launched$([ "$dry" = 1 ] && echo " (dry run: nothing was)")"
  elif grep -q 'did not finish within' "$tmp/launch"; then
    echo "== $name: installed; $(grep -m1 'did not finish within' "$tmp/launch" | sed 's/;.*//'), open it by hand"
  elif grep -q -E '10002|could not be, unlocked|locked' "$tmp/launch"; then
    echo "== $name: installed; launch refused while locked (10002), it opens when unlocked"
  else
    echo "== $name: installed; launch failed: $(grep -m1 -i error "$tmp/launch" | cut -c1-140)"
  fi
done <<<"$phones"

# Over the air too (docs/ops/deploying.md "Over the air"): the bundle just installed goes to the builds folder, unless
# ota-upload.sh leaves it to the app's test round. In the background, after the installs, with every output closed: a
# slow copy neither holds the app's lock nor keeps a caller's pipe open, and a failed one never fails the deploy (its
# log says why).
if [ "$installed" -gt 0 ] && [ "${OTA_UPLOAD:-1}" != 0 ]; then
  ota_name=$(jq -r '.ota_name // .name' <<<"$cfg")
  ota_log=${OTA_UPLOAD_LOG:-$HOME/tmp/agent/notes/ota-uploads.log}
  built_dirty=0; case $describe in *-dirty) built_dirty=1 ;; esac
  if [ "$dry" = 1 ]; then
    run "$OTA_UPLOADER" "$PWD/$product" --name "$ota_name" --repo "$repo" --built-dirty "$built_dirty"
  else
    mkdir -p "$(dirname "$ota_log")"
    "$OTA_UPLOADER" "$PWD/$product" --name "$ota_name" --repo "$repo" --built-dirty "$built_dirty" </dev/null >/dev/null 2>>"$ota_log" 3>&- &
    if [ -n "${OTA_HOST:-$(jq -r '.ota.host // empty' "$CONFIG")}" ] && [ -n "${OTA_DIR:-$(jq -r '.ota.dir // empty' "$CONFIG")}" ]; then
      echo "over the air: ota-upload.sh has ${ota_name}'s build, in the background; whether it was published is in $ota_log"
    fi
  fi
fi

if [ "$watch" = 1 ]; then
  [ -n "$watch_app" ] || { echo "--watch: no \"watch_app\" in the build object" >&2; exit 2; }
  while read -r name id udid type; do
    if install "$install_limit" "watch install" "$udid" "$id" "$watch_app" >"$tmp/watch" 2>&1; then
      echo "== $name: watch app installed"
    elif grep -q 'did not finish within' "$tmp/watch"; then
      echo "== $name: $(grep -m1 'did not finish within' "$tmp/watch" | sed 's/;.*//') (watch asleep or unreachable?)"
      status=1
    elif grep -q 'already locked' "$tmp/watch"; then
      echo "== $name: watch app not installed: another install on it held it for an hour"
      status=1
    elif grep -q -E '1011|4000|usage assertion|timed out|Timeout' "$tmp/watch"; then
      echo "== $name: the watch is asleep (not on the wrist and awake); install again when it is"
    else
      echo "== $name: watch install failed: $(grep -m1 -i error "$tmp/watch" | cut -c1-140)"; status=1
    fi
  done < <(awk '$4 == "appleWatch"' "$tmp/all")
fi
exit $status
