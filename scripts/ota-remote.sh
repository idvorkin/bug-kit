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
