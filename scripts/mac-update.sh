#!/usr/bin/env bash
# Keeps this Mac's own apps on the newest build that passed its test round (story 107), and puts the last one back. The
# work is Tools/mac-update's, a program signed by the team, because macOS lets a program change an installed app only
# when both are the same team's (App Management).
#
#   mac-update.sh run                     for every listed app: ask the Cockpit, and download, check and swap in a newer
#                                         released build or hotfix. A busy app is left alone until the next pass
#   mac-update.sh check                   say what `run` would do; changes nothing
#   mac-update.sh back <app>              the version before, in place again; again returns to the newer one. `run` never
#                                         brings back the build that was left, only a newer one
#   mac-update.sh install <app> <x.app>   put a build made here in place, also an app's first; the last one is kept
#   mac-update.sh schedule [minutes]      `run` every so many minutes (5) with launchd, from now on, as BugKit App Updater
#                                         (background-item.sh); again after this script or Tools/mac-update changed
#   mac-update.sh unschedule              stop that
#
# <app> is a name or bundle id in ~/.config/bug-kit/apps.json (BUG_KIT_CONFIG). An app is listed by its "mac" entry, and
# "cockpit" at the top is the Cockpit's https address (docs/ops/deploying.md). A build is refused, with nothing changed,
# unless its signature is valid and this team's, it is the same app with the installed one's entitlements, and, in `run`,
# its number is higher than the installed one's and its test round passed (or it is a hotfix).
#
# Nothing quits a running app: it says that a build is ready and restarts itself when nobody uses it (stories 105, 106).
# Exits: 64 usage or config, 65 a refused build, 66 nothing to work on, 69 the Cockpit is out of reach, 74 a fault to
# try again after (the disk, a package that arrived damaged, the installed app's or the helper's own signature),
# 75 another update is running, 76 an answer that can't be read, 77 macOS refused the change: stop and ask the person.
# Environment: MAC_UPDATE_IDENTITY (the signing identity, "Apple Development").
set -uo pipefail
kit=$(cd "$(dirname "$0")/.." && pwd -P) || exit 1
shelves="$HOME/Library/Application Support/BugKit Mac updates"
helper=$shelves/bugkit-mac-update
label=com.bugkit.mac-update
log=$HOME/Library/Logs/bugkit-mac-update.log
usage() { sed -n '2,/^set /{ /^set /d; p; }' "$0" | sed 's/^# \{0,1\}//'; }

# Built and signed once per version of its sources, one run at a time in its folder. codesign uses the login keychain's
# identity, never the Apple ID, so it needs no signing lock.
build() {
  mkdir -p "$shelves" && lockf -k -t 900 "$shelves/bugkit-build.lock" /bin/bash "$kit/scripts/mac-update.sh" _build
}
build_in_turn() {
  local sources=("$kit"/Tools/mac-update/*.swift "$kit/Sources/BugKit/MacUpdateShared.swift") tag
  tag=$(cat "${sources[@]}" | shasum -a 256 | cut -c1-16) || return 1
  if [ "$(cat "$helper.version" 2>/dev/null)" = "$tag" ] && codesign --verify --strict "$helper" 2>/dev/null; then
    return 0
  fi
  xcrun swiftc -O "${sources[@]}" -o "$helper.new" || return 1
  codesign --force --timestamp=none --options runtime \
    --sign "${MAC_UPDATE_IDENTITY:-Apple Development}" --identifier "$label" "$helper.new" || return 1
  mv -f "$helper.new" "$helper" && echo "$tag" >"$helper.version"
}

case ${1:-} in
  _build) build_in_turn ;;
  run | check | back | install)
    build || { echo "mac-update: the helper couldn't be built or signed; nothing changed" >&2; exit 1; }
    exec "$helper" "$@"
    ;;
  schedule)
    minutes=${2:-5}
    [[ $minutes =~ ^[1-9][0-9]{0,3}$ ]] || { echo "mac-update: how many minutes is $minutes?" >&2; exit 64; }
    "$kit/scripts/background-item.sh" check || exit $?
    # launchd's job becomes the signed program itself, so macOS judges its team, and nothing is built or signed unattended.
    build || { echo "mac-update: the helper couldn't be built or signed; nothing changed" >&2; exit 1; }
    mkdir -p "$(dirname "$log")" || exit 74
    plist=$(mktemp -d)/$label.plist || exit 74
    trap 'rm -rf "$(dirname "$plist")"' EXIT
    for entry in ":Label string $label" ":ProgramArguments array" ":ProgramArguments:0 string $helper" \
      ":ProgramArguments:1 string run" ":StartInterval integer $((minutes * 60))" ":RunAtLoad bool true" \
      ":ProcessType string Background" ":StandardOutPath string $log" ":StandardErrorPath string $log"; do
      /usr/libexec/PlistBuddy -c "Add $entry" "$plist" >/dev/null || exit 74
    done
    "$kit/scripts/background-item.sh" install "BugKit App Updater" <"$plist" || exit $?
    echo "mac-update: every $minutes minutes from now on; its log is $log"
    ;;
  unschedule)
    "$kit/scripts/background-item.sh" uninstall "$label" || exit $?
    echo "mac-update: no longer scheduled"
    ;;
  -h | --help) usage ;;
  *) usage >&2; exit 64 ;;
esac
