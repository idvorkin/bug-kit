#!/usr/bin/env bash
# Publish each app's main to the Cockpit's /builds after its merges (story 038: every app publishes
# each merge, so installed builds can offer the newer one). One watcher for every app it is given, outside any merge:
# a merge is never slowed by it. Per app it polls origin/main, waits until main has been quiet for a while (a merge
# batch is one build), checks main out into its own worktree (never the person's checkout), and runs the app's
# `just ota` there (bug-kit's ota-build.sh, signed with the App Store Connect key). Apps build one after another,
# each from its main as it is at its turn, and only while the Mac's processor is less than OTA_WATCH_MAX_CPU
# percent busy.
#
# An app whose justfile has a `test-release` recipe, its full test round, is offered only what passed it (story 108):
# its build goes to the Cockpit held, the round runs beside the build, and its end releases or refuses it. That is
# test-rounds.py's part, beside this script; an app without the recipe is published as soon as it is built.
#
#   scripts/ota-watch.sh [--once] [--thread ID] [--send-thread ID] <app checkout>...
#     --once       one pass over the apps, then exit (a test, or cron)
#     --thread ID  post each failed publish and the test rounds' notices to this Cockpit thread (larry post); default
#                  none. A published build is never posted: /builds is the record, and each post wakes the thread's
#                  reader
#     --send-thread ID  send the packages to this Cockpit thread (larry post) instead of over ssh; default ssh.
#                  Not for an app with a test round: its packages go straight to the Cockpit
#
#   scripts/ota-watch.sh install [--thread ID] [--send-thread ID] <app checkout>...
#                  run it so from now on and at each login, as App Build Watcher (background-item.sh).
#                  Set the watch and build options in the environment when running install.
#                  Run install again to change the apps or threads. It restarts a running watcher.
#   scripts/ota-watch.sh uninstall    stop that
#
# Environment: OTA_WATCH_POLL (seconds between passes, 60), OTA_WATCH_QUIET (seconds main must be unchanged before
# building, 600; it waits for that 30 minutes at most), OTA_WATCH_MAX_CPU (90) and OTA_ROUND_MAX_CPU
# (85: some of a round's tests measure time), the percent of all cores in use from which no build and no round starts,
# OTA_WATCH_STATE (~/tmp/agent/ota-watch: per app, the last built or failed commit and the worktree), OTA_WATCH_NOW
# (seconds since the epoch, tests only); for the test rounds, test-rounds.py --help.
#
# Per app without a test round: exit 0 from `just ota` records the commit as published; 75 with no package (the lane
# was busy) tries again next pass; 75 with a finished package (its upload unconfirmed) sends only that package again,
# after 10 minutes and then hourly, and builds again only when main moves or the package is gone or changed; 78 (a
# signing credential needs a person) and any other failure record the commit as failed, so it is not rebuilt until
# main moves, and say why.
# A second watcher exits 75 (one lock). The log has a line per change of state, not per pass.
set -uo pipefail
kit=$(cd "$(dirname "$0")" && pwd -P) || exit 1
. "$kit/release-common.sh"
. "$kit/ota-remote.sh"
label=com.$(id -un).ota-watch.bugkit
installing=0
case ${1:-} in
  install) installing=1; shift ;;
  uninstall) exec "$kit/background-item.sh" uninstall "$label" ;;
esac
args=("$@")
once=0 thread="" send_thread="" repos=()
while [ $# -gt 0 ]; do
  case "$1" in
    --once) once=1; shift ;;
    --thread) [ $# -ge 2 ] || { echo "ota-watch: --thread needs an id" >&2; exit 64; }; thread=$2; shift 2 ;;
    --send-thread)
      [ $# -ge 2 ] && [ -n "$2" ] || { echo "ota-watch: --send-thread needs an id" >&2; exit 64; }
      send_thread=$2; shift 2 ;;
    -h | --help) sed -n '2,/^set /{ /^set /d; p; }' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    -*) echo "ota-watch: unknown option $1 (--help)" >&2; exit 64 ;;
    *) repos+=("$1"); shift ;;
  esac
done
[ ${#repos[@]} -gt 0 ] || { echo "ota-watch: name at least one app checkout (--help)" >&2; exit 64; }
poll=${OTA_WATCH_POLL:-60} quiet=${OTA_WATCH_QUIET:-600} quiet_max=1800
state=${OTA_WATCH_STATE:-$HOME/tmp/agent/ota-watch}
log=${OTA_UPLOAD_LOG:-$HOME/tmp/agent/notes/ota-uploads.log}
if [ "$installing" = 1 ]; then
  [ "$once" = 0 ] || { echo "ota-watch: an installed watcher runs on; leave out --once" >&2; exit 64; }
  [ ! -f "$kit/../.git" ] || { echo "ota-watch: this is a worktree, which may go away; install from the main checkout" >&2; exit 64; }
  for i in "${!repos[@]}"; do
    repos[i]=$(cd "${repos[i]}" && pwd -P) || exit 64
  done
  "$kit/background-item.sh" check || exit $?
  launch_path=$HOME/.local/bin:/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin
  if [ -n "$thread$send_thread" ]; then
    PATH="$launch_path" command -v larry >/dev/null || { echo "ota-watch: thread delivery needs larry on the launch PATH" >&2; exit 69; }
  fi
  launchd_log=$HOME/tmp/agent/ota-watch/launchd.log
  mkdir -p "$(dirname "$launchd_log")" || exit 74
  python3 -c '
import os, plistlib, sys
label, log, path, *command = sys.argv[1:]
settings = {"PATH": path}
for key in ("OTA_WATCH_POLL", "OTA_WATCH_QUIET", "OTA_WATCH_MAX_CPU", "OTA_WATCH_STATE",
            "OTA_ROUND_MAX_CPU", "OTA_ROUND_TIMEOUT", "OTA_UPLOAD_LOG", "OTA_HOST",
            "OTA_DIR", "OTA_COCKPIT_DIR", "OTA_REMOTE_TIMEOUT", "OTA_LARRY_TIMEOUT"):
    if key in os.environ:
        settings[key] = os.environ[key]
# No ProcessType: as a Background job its builds and rounds get next to no processor time on a busy Mac.
sys.stdout.buffer.write(plistlib.dumps({
    "Label": label,
    "ProgramArguments": command,
    "EnvironmentVariables": settings,
    "RunAtLoad": True, "KeepAlive": True, "ThrottleInterval": 60,
    "StandardOutPath": log, "StandardErrorPath": log}))
' "$label" "$launchd_log" "$launch_path" "$kit/ota-watch.sh" ${thread:+--thread "$thread"} \
    ${send_thread:+--send-thread "$send_thread"} "${repos[@]}" |
    "$kit/background-item.sh" install "App Build Watcher" || exit $?
  echo "ota-watch: installed as App Build Watcher; its log is $launchd_log"
  exit 0
fi
if [ -n "$send_thread" ]; then
  command -v larry >/dev/null || { echo "ota-watch: --send-thread needs larry on the PATH" >&2; exit 69; }
  export OTA_SEND_THREAD=$send_thread
fi
mkdir -p "$state" || exit 1
export OTA_WATCH_STATE=$state OTA_WATCH_THREAD=$thread

if [ -z "${OTA_WATCH_LOCKED:-}" ]; then
  OTA_WATCH_LOCKED=1 lockf -k -t 0 "$state/watch.lock" /bin/bash "$0" "${args[@]}"
  rc=$?
  [ "$rc" = 75 ] && echo "ota-watch: another watcher is running ($state/watch.lock)" >&2
  exit "$rc"
fi

now() { echo "${OTA_WATCH_NOW:-$(date +%s)}"; }
say() { echo "ota-watch $(date '+%H:%M:%S'): $*"; }
post() {
  [ -n "$thread" ] || return 0
  printf '%s\n' "$2" | larry post --thread "$thread" --id "$1" >/dev/null 2>&1 || say "the post $1 failed"
}

rounds() { python3 "$kit/test-rounds.py" "$@"; }

[ -z "${OTA_WATCH_MAX_LOAD:-}" ] ||
  say "OTA_WATCH_MAX_LOAD is no longer read: it was a load average. Set OTA_WATCH_MAX_CPU and OTA_ROUND_MAX_CPU, in percent"

# Rounds end, and packages come due, while another app builds for an hour. TERM waits for a running step to finish.
rounds_beside() {
  local nap
  trap 'kill "$nap" 2>/dev/null; exit 0' TERM
  while kill -0 $$ 2>/dev/null; do
    sleep "$poll" >/dev/null 2>&1 &
    nap=$!
    wait "$nap"
    rounds step
  done
}

# `just ota` in the app's worktree, its output in ota.log, with the rounds going on beside it.
build() { # [NAME=value | -u NAME]… for its environment
  local beside rc
  build_ran=1
  rounds_beside &
  beside=$!
  (cd "$wt" && env "$@" just ota) >"$dir/ota.log" 2>&1
  rc=$?
  kill "$beside" 2>/dev/null
  wait "$beside" 2>/dev/null
  return "$rc"
}

# Said once per state: nothing when the app's last line was for the same key.
state_is() { # <key> <line>
  [ "$(cat "$dir/said" 2>/dev/null)" != "$1" ] || return 0
  echo "$1" >"$dir/said"
  say "$name: $2"
}

# The package waiting to be sent, one value per line in $dir/waiting.
waiting_read() {
  w_commit="" w_fails=0 w_next=0 w_sum="" w_file="" w_dest="" w_version="" w_build="" w_ipa=""
  [ -f "$dir/waiting" ] || return 0
  {
    read -r w_commit; read -r w_fails; read -r w_next; read -r w_sum; read -r w_file; read -r w_dest
    read -r w_version; read -r w_build; read -r w_ipa
  } <"$dir/waiting"
  [[ "$w_fails" =~ ^[0-9]+$ && "$w_next" =~ ^[0-9]+$ && -n "$w_ipa" ]] || w_commit=""
}
waiting_write() {
  printf '%s\n' "$w_commit" "$w_fails" "$w_next" "$w_sum" "$w_file" "$w_dest" "$w_version" "$w_build" "$w_ipa" \
    >"$dir/waiting.new" && mv -f "$dir/waiting.new" "$dir/waiting"
}
waiting_line() {
  local at
  at=$(date -r "$w_next" '+%H:%M')
  if [ "$w_fails" -le 1 ]; then
    state_is "waiting $w_commit" "${w_commit:0:8} is built, its upload unconfirmed; sending it again at $at, no new build ($dir/upload.log)"
  else
    state_is "hourly $w_commit" "${w_commit:0:8} is still not confirmed; sending it again hourly, next at $at"
  fi
}
waiting_failed() {
  w_fails=$((w_fails + 1))
  w_next=$(($(now) + (w_fails == 1 ? 600 : 3600)))
  waiting_write || say "$name: can't write $dir/waiting"
  waiting_line
}

# The finished package `just ota` left when its upload wasn't confirmed, from ota-build.sh's own line (every version
# since story 048 prints it). 0: noted; 1: no such line, so nothing was built; 2: not a package of this commit.
waiting_note() { # <worktree> <head>
  local line fails=0
  local by_thread='^ota-build: publication to thread ([^ ]+) of ([^/ ]+\.ipa) unconfirmed .*; package at (.+)$'
  local by_ssh='^ota-build: publication to ([^: ]+:.*/([^/]+\.ipa)) (unconfirmed .*|failed); package at (.+)$'
  line=$(grep -E '^ota-build: publication to .*; package at ' "$dir/ota.log" | tail -1)
  [ "$w_commit" != "$2" ] || fails=$w_fails
  if [[ "$line" =~ $by_thread ]]; then
    w_dest=thread:${BASH_REMATCH[1]} w_file=${BASH_REMATCH[2]} w_ipa=${BASH_REMATCH[3]}
  elif [[ "$line" =~ $by_ssh ]]; then
    w_dest=ssh:${BASH_REMATCH[1]} w_file=${BASH_REMATCH[2]} w_ipa=${BASH_REMATCH[4]}
  else
    return 1
  fi
  [[ "$w_ipa" = /* ]] || w_ipa=$1/$w_ipa
  if [[ "$w_file" != *-"${2:0:8}".ipa ]] || ! release_ipa_facts "$w_ipa" 2>>"$dir/ota.log" ||
    [[ ! "$commit_marker" =~ ^[0-9a-f]+$ ]] ||
    [ "$(git -C "$1" rev-parse --verify --quiet "$commit_marker^{commit}")" != "$2" ]; then
    echo "ota-watch: the package at $w_ipa can't be read or isn't $2; not sent" >>"$dir/ota.log"
    return 2
  fi
  w_commit=$2 w_fails=$fails w_next=0 w_version=$ipa_version w_build=$ipa_build
  w_sum=$(ota_sha256 "$w_ipa")
}

# Send the waiting package, main's commit by the fetch of this very pass, and record it as `just ota` would.
waiting_send() {
  local dest shown prefix
  prefix=${w_file%-"${w_commit:0:8}".ipa}
  [ -z "$send_thread" ] || w_dest=thread:$send_thread
  case $w_dest in
    thread:*)
      shown="thread ${w_dest#thread:}"
      ota_larry_send "${w_dest#thread:}" "$w_ipa" "$w_file" "$prefix" "$w_commit" main "$w_sum" "$w_version" "$w_build"
      ;;
    *)
      dest=${w_dest#ssh:} shown=$dest
      ota_remote_ready ota-watch && ota_remote_run ota_remote_copy "${dest%%:*}" "${dest#*:}" "$w_ipa"
      ;;
  esac >"$dir/upload.log" 2>&1 || {
    echo "ota-watch: not confirmed ($?) at $(date '+%F %T')" >>"$dir/upload.log"
    waiting_failed
    return
  }
  echo "$w_commit published $(now)" >"$dir/last"
  rm -f "$dir/waiting" "$dir/unquiet"
  mkdir -p "$(dirname "$log")" 2>/dev/null &&
    echo "$(date '+%F %T') $prefix: $w_file -> $shown (build $w_build, sha256 ${w_sum:0:16}; sent by ota-watch)" >>"$log"
  state_is "published $w_commit" "published ${w_commit:0:8} to $shown"
}

# Whether discover()'s commit, main's own, is to be built now. Uses its variables.
main_is_due() {
  last=$(cat "$dir/last" 2>/dev/null | cut -d' ' -f1)
  waiting_read
  if [ -n "$w_commit" ] && [ "$w_commit" != "$head" ]; then
    say "$name: main moved to ${head:0:8}; the waiting package of ${w_commit:0:8} is dropped"
    rm -f "$dir/waiting"
    w_commit=""
  fi
  [ "$head" != "$last" ] || { rm -f "$dir/waiting" "$dir/said"; return 1; }
  if [ -n "$w_commit" ]; then
    [ "$(now)" -ge "$w_next" ] || { waiting_line; return 1; }
    if [ -n "$w_sum" ] && [ "$(ota_sha256 "$w_ipa")" = "$w_sum" ]; then
      waiting_send
      return 1
    fi
    state_is "gone $head" "the waiting package of ${head:0:8} is missing or changed; building it again"
  fi
  when=$(git -C "$repo" log -1 --format=%ct "$head")
  if [ $(($(now) - when)) -lt "$quiet" ]; then
    since=$(cat "$dir/unquiet" 2>/dev/null)
    [[ "$since" =~ ^[0-9]+$ ]] || { since=$(now); echo "$since" >"$dir/unquiet"; }
    if [ $(($(now) - since)) -lt "$quiet_max" ]; then
      state_is "quiet $head" "${head:0:8} merged $(($(now) - when)) s ago; building once main is quiet for $quiet s, or in $quiet_max s"
      return 1
    fi
  else
    rm -f "$dir/unquiet"
  fi
  return 0
}

# Fetch an app's main and make its checkout ready to build. Its commit goes into heads, or "" when nothing is to build.
discover() { # <place in repos>
  local repo name dir head when last wt since unfinished round
  local w_commit w_fails w_next w_sum w_file w_dest w_version w_build w_ipa
  repo=$(cd "${repos[$1]}" 2>/dev/null && git rev-parse --show-toplevel 2>/dev/null) || repo=""
  name=$(basename -- "${repo:-${repos[$1]}}") dir=$state/$name
  names[$1]=$name heads[$1]="" modes[$1]=""
  mkdir -p "$dir" || return
  [ -n "$repo" ] || { state_is no-checkout "not a git checkout"; return; }
  if ! git -C "$repo" fetch -q origin main 2>/dev/null; then
    state_is fetch "fetching origin/main failed; trying each pass"
    return
  fi
  head=$(git -C "$repo" rev-parse --verify --quiet refs/remotes/origin/main) || { state_is no-main "no origin/main"; return; }
  # What test-rounds.py says meanwhile is for the log; its answer is the commit alone.
  { unfinished=$(rounds unfinished "$name" "$head" 2>&3); } 3>&1
  if [ -n "$unfinished" ]; then
    head=$unfinished  # it waited its quiet time before its round began
  else
    main_is_due || return 0
  fi
  wt=$dir/checkout
  if [ ! -e "$wt/.git" ]; then
    git -C "$repo" worktree prune 2>/dev/null
    git -C "$repo" worktree add -q --detach "$wt" "$head" || { state_is "make $head" "can't make $wt"; return; }
  fi
  # Main exactly, nothing left over (ignored files, such as the derived data, stay and keep the build quick).
  git -C "$wt" checkout -q --detach -f "$head" && git -C "$wt" clean -fdq ||
    { state_is "checkout $head" "can't check out ${head:0:8}"; return; }
  release_has_round "$wt" 2>"$dir/ota.log"
  round=$?
  # Unknown recipes are a failure, not "no round": that would offer an untested build.
  [ "$round" != 2 ] || { record_failed 1; return; }
  if [ "$round" = 0 ]; then
    if ! rounds ready 2>"$dir/ota.log"; then
      state_is "no-cockpit" "it has a test-release recipe, so its build must be held, and this machine can't: $(tail -1 "$dir/ota.log")"
      return
    fi
    rounds queue "$name" "$repo" "$head" || return
    modes[$1]=held
  else
    modes[$1]=legacy
  fi
  heads[$1]=$head
}

publishing() {
  state_is "publishing $head" "publishing ${head:0:8} ($dir/ota.log${reading:+; $reading})"
}

one() { # <place in repos>
  local name=${names[$1]} head=${heads[$1]} dir wt rc key="" why="" reading=""
  local w_commit w_fails w_next w_sum w_file w_dest w_version w_build w_ipa
  dir=$state/$name wt=$state/$name/checkout
  # The builds before this one may have taken hours since the pass began: what main is now counts, for each app.
  if [ -z "$head" ]; then
    [ "$build_ran" = 0 ] || discover "$1"
  elif ! git -C "$wt" fetch -q origin main 2>/dev/null; then
    key=fetch why="fetching origin/main failed; trying each pass"
  elif [ "$(git -C "$wt" rev-parse --verify --quiet refs/remotes/origin/main)" != "$head" ]; then
    discover "$1"
  fi
  head=${heads[$1]}
  [ -n "$head" ] || return
  if [ -z "$why" ]; then
    reading=$(rounds room)
    [ $? != 75 ] || key="processor $head" why="the Mac is busy ($reading); building once it is under"
  fi
  # A build whose round has begun is made all the same: that round's verdict needs its package.
  if [ -n "$why" ] && { [ "${modes[$1]}" != held ] || rounds put-off "$name" "$head" "$why"; }; then
    state_is "$key" "$why"
    return
  fi
  # A lane that stays busy is one state, however many passes try it.
  [ "$(cat "$dir/said" 2>/dev/null)" = "busy $head" ] || publishing
  if [ "${modes[$1]}" = held ]; then
    held
    return
  fi
  waiting_read
  build -u OTA_HOLD
  rc=$?
  if [ "$rc" = 75 ]; then
    waiting_note "$wt" "$head"
    case $? in
      0)
        publishing
        # Only ssh was tried (an app's older pin): its package goes to the thread now, not in ten minutes.
        if [ -n "$send_thread" ] && [[ "$w_dest" = ssh:* ]]; then waiting_send; else waiting_failed; fi
        return
        ;;
      1)
        state_is "busy $head" "a lock stayed busy (75); trying each pass"
        return
        ;;
      *) rc=1 ;;
    esac
  fi
  publishing
  rm -f "$dir/waiting"
  if [ "$rc" = 0 ]; then
    record published
    state_is "published $head" "published ${head:0:8}"
  else
    record_failed "$rc"
  fi
}

# These use the current app's variables: main's commit is dealt with, so it isn't built again.
record() { # <what became of it>
  echo "$head $1 $(now)" >"$dir/last"
  rm -f "$dir/unquiet"
}
record_failed() { # <exit code>
  record "failed $1"
  state_is "failed $head" "just ota failed ($1) for ${head:0:8}; not retried until main moves. $(tail -3 "$dir/ota.log" | tr '\n' ' ')"
  post "ota-watch-$name-${head:0:12}-failed" "$name: publishing main ${head:0:8} failed ($1$([ "$1" = 78 ] && echo ": a signing credential needs a person")). Log: $dir/ota.log"
}
# The build of an app with a test round, and the round beside it.
held() {
  # An ota-build.sh from before OTA_HOLD would publish by itself. That host can't exist (RFC 2606), so its copy fails
  # and it names the finished package, as for any upload that failed. held/larry does the same for a thread.
  build -u OTA_SEND_THREAD PATH="$kit/held:$PATH" OTA_HOLD=1 OTA_HOST=held.invalid OTA_DIR=held
  rc=$?
  if [ "$rc" = 0 ] || [ "$rc" = 75 ]; then
    rounds built "$name" "$head" "$wt" "$dir/ota.log" "$rc" 2>>"$dir/ota.log"
    rc=$?
    if [ "$rc" = 75 ]; then
      rounds put-off "$name" "$head" "a lock its build needs stayed busy"
      state_is "busy $head" "a lock stayed busy (75); trying each pass"
      return
    fi
  fi
  publishing
  if [ "$rc" = 0 ]; then
    record built
  else
    rounds failed "$name" "$head"
    record_failed "$rc"
  fi
}

while true; do
  names=() heads=() modes=() build_ran=0
  for ((i=0; i<${#repos[@]}; i++)); do discover "$i"; done
  rounds step
  for ((i=0; i<${#repos[@]}; i++)); do
    one "$i"
    [ -z "${heads[$i]}" ] || rounds step
  done
  [ "$once" = 1 ] && exit 0
  sleep "$poll"
done
