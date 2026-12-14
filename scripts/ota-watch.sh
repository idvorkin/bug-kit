#!/usr/bin/env bash
# Publish each app's main to the Cockpit's /builds after its merges (story 038, Igor 2026-12-14: every app publishes
# each merge, so installed builds can offer the newer one). One watcher for every app it is given, outside any merge:
# a merge is never slowed by it. Per app it polls origin/main, waits until main has been quiet for a while (a merge
# batch is one build), checks main out into its own worktree (never the person's checkout), and runs the app's
# `just ota` there (bug-kit's ota-build.sh, signed with the App Store Connect key). Apps build one after another,
# and only while the Mac's 5-minute load is under OTA_WATCH_MAX_LOAD.
#
#   scripts/ota-watch.sh [--once] [--thread ID] <app checkout>...
#     --once       one pass over the apps, then exit (a test, or cron)
#     --thread ID  post each failed publish to this Cockpit thread (larry post); default none. A published build
#                  is never posted: /builds is the record, and each post wakes the thread's reader (Larry, 2026-12-14)
#
# Environment: OTA_WATCH_POLL (seconds between passes, 60), OTA_WATCH_QUIET (seconds main must be unchanged before
# building, 600), OTA_WATCH_MAX_LOAD (60), OTA_WATCH_STATE (~/tmp/agent/ota-watch: per app, the last published or
# failed commit and the worktree), OTA_WATCH_NOW (seconds since the epoch, tests only).
#
# Per app: exit 0 from `just ota` records the commit as published; 75 (the lane or the Cockpit was busy) tries again
# next pass; 78 (a signing credential needs a person) and any other failure record the commit as failed, so it is not
# rebuilt until main moves, and say why. A second watcher exits 75 (one lock).
set -uo pipefail
args=("$@")
once=0 thread="" repos=()
while [ $# -gt 0 ]; do
  case "$1" in
    --once) once=1; shift ;;
    --thread) [ $# -ge 2 ] || { echo "ota-watch: --thread needs an id" >&2; exit 64; }; thread=$2; shift 2 ;;
    -h | --help) sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    -*) echo "ota-watch: unknown option $1 (--help)" >&2; exit 64 ;;
    *) repos+=("$1"); shift ;;
  esac
done
[ ${#repos[@]} -gt 0 ] || { echo "ota-watch: name at least one app checkout (--help)" >&2; exit 64; }
poll=${OTA_WATCH_POLL:-60} quiet=${OTA_WATCH_QUIET:-600} max_load=${OTA_WATCH_MAX_LOAD:-60}
state=${OTA_WATCH_STATE:-$HOME/tmp/agent/ota-watch}
mkdir -p "$state" || exit 1

if [ -z "${OTA_WATCH_LOCKED:-}" ]; then
  OTA_WATCH_LOCKED=1 lockf -k -t 0 "$state/watch.lock" /bin/bash "$0" "${args[@]}"
  rc=$?
  [ "$rc" = 75 ] && echo "ota-watch: another watcher is running ($state/watch.lock)" >&2
  exit "$rc"
fi

now() { echo "${OTA_WATCH_NOW:-$(date +%s)}"; }
say() { echo "ota-watch $(date '+%H:%M:%S'): $*"; }
load5() { sysctl -n vm.loadavg 2>/dev/null | awk '{print int($3)}' || echo 0; }
post() {
  [ -n "$thread" ] || return 0
  printf '%s\n' "$2" | larry post --thread "$thread" --id "$1" >/dev/null 2>&1 || say "the post $1 failed"
}

one() { # <checkout>
  local repo name dir head when last wt rc
  repo=$(cd "$1" 2>/dev/null && git rev-parse --show-toplevel 2>/dev/null) || { say "$1: not a git checkout"; return; }
  name=$(basename "$repo") dir=$state/$name
  mkdir -p "$dir" || return
  if ! git -C "$repo" fetch -q origin main 2>/dev/null; then
    say "$name: fetching origin/main failed; next pass"
    return
  fi
  head=$(git -C "$repo" rev-parse --verify --quiet refs/remotes/origin/main) || { say "$name: no origin/main"; return; }
  last=$(cat "$dir/last" 2>/dev/null | cut -d' ' -f1)
  [ "$head" != "$last" ] || return 0
  when=$(git -C "$repo" log -1 --format=%ct "$head")
  if [ $(($(now) - when)) -lt "$quiet" ]; then
    say "$name: ${head:0:8} merged $(($(now) - when)) s ago; building once main is quiet for $quiet s"
    return
  fi
  if [ "$(load5)" -ge "$max_load" ]; then
    say "$name: load $(load5) is at or over $max_load; next pass"
    return
  fi
  wt=$dir/checkout
  if [ ! -e "$wt/.git" ]; then
    git -C "$repo" worktree prune 2>/dev/null
    git -C "$repo" worktree add -q --detach "$wt" "$head" || { say "$name: can't make $wt"; return; }
  fi
  # Main exactly, nothing left over (ignored files, such as the derived data, stay and keep the build quick).
  git -C "$wt" checkout -q --detach -f "$head" && git -C "$wt" clean -fdq || { say "$name: can't check out ${head:0:8}"; return; }
  say "$name: publishing ${head:0:8} ($dir/ota.log)"
  (cd "$wt" && just ota) >"$dir/ota.log" 2>&1
  rc=$?
  case $rc in
    0)
      echo "$head published $(now)" >"$dir/last"
      say "$name: published ${head:0:8}"
      ;;
    75) say "$name: the lane or the Cockpit was busy (75); next pass" ;;
    *)
      echo "$head failed $rc $(now)" >"$dir/last"
      say "$name: just ota failed ($rc) for ${head:0:8}; not retried until main moves. $(tail -3 "$dir/ota.log" | tr '\n' ' ')"
      post "ota-watch-$name-${head:0:12}-failed" "$name: publishing main ${head:0:8} failed ($rc$([ "$rc" = 78 ] && echo ": a signing credential needs a person")). Log: $dir/ota.log"
      ;;
  esac
}

while true; do
  for r in "${repos[@]}"; do one "$r"; done
  [ "$once" = 1 ] && exit 0
  sleep "$poll"
done
