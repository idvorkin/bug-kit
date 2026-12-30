#!/usr/bin/env bash
# Publish a built, development-signed .app to the over-the-air builds folder (the Cockpit's /builds page), so the
# page is never behind what was just installed on a device. It packages the very bundle the install used, so no
# second build or signing runs. The page writes the install manifest itself from the ipa's Info.plist: only the ipa
# goes. See docs/ops/deploying.md "Over the air".
#
#   scripts/ota-upload.sh <App.app> --name <prefix> [--repo <checkout>] [--built-dirty 0|1] [--force] [--dry-run]
#
#   --name     the file's prefix: <prefix>-<sha8>.ipa (grabber, ea, …)
#   --repo     the checkout it was built from: turns the bundle's short commit into 8 characters, is the fallback
#              when the bundle names no commit (BugKitCommit, GitSha or BUGKIT_COMMIT in its Info.plist), and says
#              whether the commit is main's (its origin/main holds it)
#   --built-dirty  whether the tree had uncommitted changes when it was built, for a bundle whose commit carries no
#              -dirty marker (GitSha); without it, --repo's checkout is asked at upload time
#   --force    copy even when the folder already has that file (otherwise it is only touched, so it sorts newest)
#   --dry-run  say what it would publish; copy nothing
#
# The upload attempt has one OTA_REMOTE_TIMEOUT deadline (default 120 seconds), enforced by python3.
# Past the limit it exits 75 with publication unconfirmed; the device install has already happened.
#
# Where: OTA_HOST and OTA_DIR, else "ota": {"host", "dir"} at the top of ~/.config/bug-kit/apps.json
# (BUG_KIT_CONFIG). Neither: it says so and exits 0, publishing nothing. OTA_UPLOAD=0 turns it off.
# A build from uncommitted changes is published as <prefix>-<sha8>-dirty.ipa, replacing the last one of that name, so
# it never passes for the clean commit. A clean build of a commit not on the repository's main (origin/main, from
# --repo; without --repo, unknown) is published as <prefix>-<sha8>-branch.ipa, so it is never offered as newer than
# main's (bug-e2b). Each run appends one line to ~/tmp/agent/notes/ota-uploads.log.
# A clean build of main is not published when the app has a full test round, a `test-release` recipe in main's justfile
# (story 108): ota-watch.sh sends main's builds held, and they are offered once their round passed.
# Exits: 0 published, already there, nowhere configured, or left to the app's test round; 64 usage; 66 not a signed
# device build; 69 no python3; 75 the upload timed out; 1 the copy failed, or it can't tell whether the app has a
# test round.
set -uo pipefail
kit=$(cd "$(dirname "$0")" && pwd -P) || exit 1
. "$kit/release-common.sh"
. "$kit/ota-remote.sh"
app="" name="" repo="" built_dirty="" force=0 dry=0
usage() { echo "usage: ota-upload.sh <App.app> --name <prefix> [--repo <dir>] [--built-dirty 0|1] [--force] [--dry-run]" >&2; exit 64; }
while [ $# -gt 0 ]; do
  case "$1" in
    --name) [ $# -ge 2 ] || usage; name=$2; shift 2 ;;
    --repo) [ $# -ge 2 ] || usage; repo=$2; shift 2 ;;
    --built-dirty) [ $# -ge 2 ] && [[ "$2" =~ ^[01]$ ]] || usage; built_dirty=$2; shift 2 ;;
    --force) force=1; shift ;;
    --dry-run) dry=1; shift ;;
    -h | --help) sed -n '2,/^set /{ /^set /d; p; }' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    -*) echo "ota-upload: unknown option $1" >&2; exit 64 ;;
    *) app=$1; shift ;;
  esac
done
[ -n "$app" ] && [ -n "$name" ] || usage
[[ "$name" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || { echo "ota-upload: --name must be letters, digits, . _ -" >&2; exit 64; }
log=${OTA_UPLOAD_LOG:-$HOME/tmp/agent/notes/ota-uploads.log}
note() { echo "ota-upload: $*"; mkdir -p "$(dirname "$log")" 2>/dev/null && echo "$(date '+%F %T') $name: $*" >>"$log" || true; }

[ "${OTA_UPLOAD:-1}" != 0 ] || { echo "ota-upload: off (OTA_UPLOAD=0)"; exit 0; }
config=${BUG_KIT_CONFIG:-$HOME/.config/bug-kit/apps.json}
host=${OTA_HOST:-$(jq -r '.ota.host // empty' "$config" 2>/dev/null)}
dir=${OTA_DIR:-$(jq -r '.ota.dir // empty' "$config" 2>/dev/null)}
[ -n "$host" ] && [ -n "$dir" ] || { note "no OTA_HOST/OTA_DIR and no \"ota\" in $config; nothing published"; exit 0; }
dir=${dir#\~/}

app=${app%/}
info=$app/Info.plist
[ -f "$info" ] || { note "no $info: not an app bundle"; exit 66; }
[ -f "$app/embedded.mobileprovision" ] || { note "$app has no embedded.mobileprovision: not a signed device build"; exit 66; }

# The commit the bundle says it was built from, else the checkout's.
release_commit_marker "$info"
commit=$commit_marker marked=0 dirty=0
[ -z "$commit_marker_key" ] || [ "$commit_marker_key" = GitSha ] || marked=1
case $commit in *-dirty) dirty=1; marked=1; commit=${commit%-dirty} ;; esac
[ "$marked" = 1 ] || [ -z "$built_dirty" ] || dirty=$built_dirty
if [ -z "$commit" ] && [ -n "$repo" ]; then
  commit=$(git -C "$repo" rev-parse HEAD 2>/dev/null) || commit=""
  [ -z "$commit" ] || note "the bundle names no commit; using $repo's HEAD"
fi
[[ "$commit" =~ ^[0-9a-f]{4,40}$ ]] || { note "can't tell which commit $app was built from (no BugKitCommit/GitSha, no --repo)"; exit 66; }
if [ -n "$repo" ] && full=$(git -C "$repo" rev-parse --verify --quiet "$commit^{commit}" 2>/dev/null); then
  commit=$full
  [ "$marked" = 1 ] || [ -n "$built_dirty" ] || [ "$full" != "$(git -C "$repo" rev-parse HEAD 2>/dev/null)" ] ||
    [ -z "$(git -C "$repo" status --porcelain --untracked-files=no 2>/dev/null)" ] || dirty=1
fi
sha=${commit:0:8}
# bug-e2b: a clean build of a commit not on the repository's main is marked "-branch", so it is never offered as the
# newer build (a branch's commit count can be higher than main's).
channel=branch
[ "$dirty" = 1 ] || channel=$(release_channel "$repo" "$commit")
suffix=""
[ "$dirty" = 1 ] && suffix=-dirty
[ "$dirty" = 0 ] && [ "$channel" != main ] && suffix=-branch
file=$name-$sha$suffix.ipa
published=$dir/$file

# Not sent held either: the Cockpit takes one package for each name, so this one would keep the tested one of the same
# commit out (409).
if [ -z "$suffix" ]; then
  why=$(release_main_has_round "$repo" 2>&1)
  case $? in
    0) note "$file is not published from here: the app has a test-release recipe, so main's builds are offered only after their full test round"; exit 0 ;;
    1) ;;
    *) note "$file is not published: can't tell whether the app has a test-release recipe ($(head -1 <<<"$why"))"; exit 1 ;;
  esac
fi

if [ "$dry" = 1 ]; then
  echo "ota-upload: dry run: would package $app as $host:$published"
  exit 0
fi
ota_remote_ready ota-upload || exit $?
tmp=$(mktemp -d) || exit 1
trap 'rm -rf "$tmp"' EXIT
lookup=0
[ "$dirty" = 0 ] && [ "$force" = 0 ] && lookup=1
t0=$(date +%s)
ota_remote_run ota_remote_upload_app "$host" "$published" "$app" "$tmp" "$lookup"
case $? in
  0) ;;
  10) note "$file already on $host (touched, so it sorts newest)"; exit 0 ;;
  2) note "can't package $app"; exit 1 ;;
  124)
    note "the upload of $file to $host didn't finish within ${limit}s (a pending Tailscale SSH check?); publication unconfirmed"
    exit 75
    ;;
  *) note "the upload of $file to $host failed; publication unconfirmed"; exit 1 ;;
esac
sum=$(shasum -a 256 "$tmp/pkg.ipa" | cut -c1-16)
size=$(($(stat -f %z "$tmp/pkg.ipa") / 1048576))
note "$file -> $host:$published ($size MB, sha256 $sum, $(($(date +%s) - t0)) s)"
