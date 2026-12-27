ota_remote_ready() {
  limit=${OTA_REMOTE_TIMEOUT:-120}
  [[ "$limit" =~ ^[1-9][0-9]*$ ]] || {
    echo "$1: OTA_REMOTE_TIMEOUT must be a positive number of seconds" >&2
    return 64
  }
  command -v python3 >/dev/null || {
    echo "$1: missing python3 for the upload deadline" >&2
    return 69
  }
}

ota_remote_run() {
  python3 - "$limit" /bin/bash -uo pipefail -c '. "$1"; shift; "$@"' ota-remote "$kit/ota-remote.sh" "$@" <<'PY'
import os
import signal
import subprocess
import sys

with subprocess.Popen(sys.argv[2:], start_new_session=True) as worker:
    try:
        status = worker.wait(timeout=int(sys.argv[1]))
    except subprocess.TimeoutExpired:
        status = 124
    finally:
        if worker.poll() is None:
            os.killpg(worker.pid, signal.SIGKILL)
sys.exit(status)
PY
}

ota_remote_quote() { printf "'%s'" "${1//\'/\'\"\'\"\'}"; }

ota_remote_ssh() {
  ssh -n -o BatchMode=yes -o ConnectTimeout=15 -- "$1" "$2"
}

ota_remote_copy() {
  local host=$1 published=$2 ipa=$3 stage
  stage="${published%/*}/.${published##*/}.$$.$RANDOM.part"
  if scp -q -o BatchMode=yes -o ConnectTimeout=15 -- "$ipa" "$host:$stage" &&
    ota_remote_ssh "$host" "mv -f -- $(ota_remote_quote "$stage") $(ota_remote_quote "$published")"; then
    return 0
  fi
  ota_remote_ssh "$host" "rm -f -- $(ota_remote_quote "$stage")" >/dev/null 2>&1 || :
  return 1
}

# A package as a post on a Cockpit thread (story 038), for a server whose ssh needs an approval. The post's id is made
# from the commit and the file's name, so a resend is one post, and a branch build never takes the id of main's.
#   ota_larry_send <thread> <ipa> <file name> <app> <commit> <branch> <sha256> <version> <build>
# 0: it arrived. Anything else: not confirmed, and the same call can be made again.
ota_larry_send() {
  local tmp status
  limit=${OTA_LARRY_PROBE:-30} ota_remote_run ota_larry_answers || return
  tmp=$(mktemp -d) || return 1
  # The post carries the file's own name. A clone (cp -c) costs no disk.
  if cp -c "$2" "$tmp/$3" && [ "$(ota_sha256 "$tmp/$3")" = "$7" ]; then
    limit=${OTA_LARRY_TIMEOUT:-900} ota_remote_run ota_larry_post "$1" "$tmp/$3" "${@:4}"
    status=$?
  else
    echo "ota: $2 can't be read or changed since it was checked; not sent" >&2
    status=1
  fi
  rm -rf "$tmp"
  return "$status"
}

ota_sha256() { shasum -a 256 "$1" 2>/dev/null | cut -d' ' -f1; }

ota_larry_answers() { larry threads --limit 1 >/dev/null; }

ota_larry_post() {
  local thread=$1 ipa=$2 file=${2##*/} app=$3 commit=$4 branch=$5 sum=$6 version=$7 build=$8 id
  id=ota-${commit:0:40}-$(printf '%s' "$file" | shasum | cut -c1-12)
  larry post --no-queue --agent "BugKit publisher" --thread "$thread" --id "$id" --attach "$ipa" >/dev/null <<EOF
A build for the builds page: $file
App: $app
Version: $version
Build: $build
Commit: $commit
Branch: $branch
sha256: $sum
Please put the attached package on the builds page.
EOF
}

ota_remote_upload_app() {
  local host=$1 published=$2 app=$3 tmp=$4 lookup=$5
  if [ "$lookup" = 1 ]; then
    ota_remote_ssh "$host" "test -f $(ota_remote_quote "$published")" >/dev/null 2>&1
    case $? in
      0)
        ota_remote_ssh "$host" "touch -- $(ota_remote_quote "$published")" >/dev/null 2>&1 && return 10
        return 1
        ;;
      1) ;;
      *) return 1 ;;
    esac
  fi
  mkdir -p "$tmp/Payload" &&
    ditto "$app" "$tmp/Payload/$(basename "$app")" &&
    (cd "$tmp" && zip -qry -X pkg.ipa Payload) || return 2
  ota_remote_copy "$host" "$published" "$tmp/pkg.ipa"
}
