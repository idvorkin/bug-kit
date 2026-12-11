#!/usr/bin/env bash
# Event stream for an agent Monitor: the issues the listener filed. The listener (listener/bug-listener, always on,
# every few minutes, every paired iPhone and iPad) pulls each new report and crash, files the issue and appends one
# line to ~/tmp/agent/bugs/inbox.jsonl; this prints those lines as they land, so the agent is woken to fix, never to
# file (filing by hand next to a live listener files the same report twice). One copy for every app (story 049; from
# Exercise Analyzer's scripts/bugs-monitor.sh). bugs-monitor.sh is the older mode that polls devices itself.
#
#   scripts/inbox-monitor.sh [app]     # one app's lines, or every app's with none
#   Monitor(command: "<bug-kit>/scripts/inbox-monitor.sh context-grabber", persistent: true)
#
# Lines:
#   filed <kind> <device> <issue url> <note>     (with no app: filed <app> <kind> <device> <issue url> <note>)
#   listener_stale <age…>   status.json shows no poll started or completed for three intervals
#   listener_missing <…>    no status at all
#   listener_error <text>   its last completed poll failed or recorded errors (reaching no device is not an error)
#   listener_ok             back after any of those
# A dead or failing listener must not look like a quiet phone. The lines this monitor has read are kept in
# <state>/monitor-<app>.lines or <state>/monitor.lines (the count, the last lines' ids, a hash of what was read), so a
# re-arm replays what was filed while no monitor ran. In an inbox that was shortened, replaced or rewritten, every line
# whose id is not among the last 500 remembered is shown once, wherever it is, so a report older than those can be shown
# again (inbox-follow.py). With no marker it starts at the end. BUGS_STATE points at another state folder and BUGS_EVERY
# sets the listener check's seconds (tests).
set -uo pipefail
STATE="${BUGS_STATE:-$HOME/tmp/agent/bugs}"
APP=${1:-}
if [ "$#" -gt 1 ] || [[ "$APP" == -* || "$APP" == */* ]]; then
  echo "usage: inbox-monitor.sh [app]" >&2
  exit 64
fi
command -v jq >/dev/null || { echo "inbox-monitor: jq is required" >&2; exit 2; }
command -v python3 >/dev/null || { echo "inbox-monitor: python3 is required" >&2; exit 2; }

listener_state() {
  local status="$STATE/status.json"
  [ -f "$status" ] || { printf '300 missing no %s\n' "$status"; return; }
  jq -ers '
    def epoch: try (sub("\\.[0-9]+Z$"; "Z") | fromdateiso8601) catch null;
    select(length == 1) | .[0] | objects
    | (.poll_seconds | if type == "number" and . > 0 and . <= 2147483647 then ceil else 300 end) as $every
    | (.last_poll_started | epoch) as $started | (.last_poll_completed | epoch) as $completed
    | ((now | floor) - ([$started, $completed] | max // 0)) as $age
    | (if (.last_poll_started != null and $started == null) or
          (.last_poll_completed != null and $completed == null) then "stale unreadable poll timestamp"
       elif $started == null and $completed == null then "missing no poll"
       elif $age > 3 * $every then "stale \($age)s since the last poll activity (every \($every)s)"
       elif $completed == null then "missing no completed poll"
       elif .last_error != null and (.last_error | type) != "string" then "missing invalid last_error"
       elif (.last_error // "") != "" then "error \(.last_error | gsub("[\r\n]"; " "))"
       elif (.summary.errors // 0) != 0 then "error last completed poll recorded \(.summary.errors) error(s)"
       elif .in_progress == true and .last_successful_poll != .last_poll_completed then "hold"
       else "ok"
       end)
    | "\($every) \(.)"' "$status" 2>/dev/null || printf '300 missing invalid %s\n' "$status"
}

watch_listener() {
  set +m
  local state=ok snapshot now every override=${BUGS_EVERY:-}
  [[ "$override" =~ ^[1-9][0-9]{0,8}$ ]] || override=
  while true; do
    snapshot=$(listener_state)
    every=${snapshot%% *}
    now=${snapshot#* }
    if [ "$now" != hold ] && [ "${now%% *}" != "${state%% *}" ]; then
      printf 'listener_%s\n' "$now" || return
      state=$now
    fi
    sleep "${override:-$every}"
  done
}

save_mark() {
  printf '%s\n%s\n%s\n' "$1" "${2:-}" "${3:-}" >"$scratch/lines" && mv -f "$scratch/lines" "$MARK"
}

read_inbox() {
  set +m
  local line text count read_hash id ids=
  while IFS= read -r line; do
    count=${line%%$'\t'*}
    line=${line#*$'\t'}
    read_hash=${line%%$'\t'*}
    line=${line#*$'\t'}
    id=${line%%$'\t'*}
    line=${line#*$'\t'}
    if [ "$id" = - ]; then
      ids=$line
      save_mark "$count" "$ids" "$read_hash" || return 2
      continue
    fi
    text=$(jq -r --arg app "$APP" \
      'objects | select(has("key") and ($app == "" or .app == $app))
       | "filed \(if $app == "" then "\(.app) " else "" end)\(.kind) \(.device) \(.ref // "no-ref") \(.note // "" | gsub("[\r\n]"; " "))"' \
      <<<"$line")
    case $? in
      0) if [ -n "$text" ]; then printf '%s\n' "$text" || return 2; fi ;;
      2|5) echo "skip inbox line $count: unreadable (${line:0:60})" >&2 ;;
      *) return 2 ;;
    esac
    ids="${ids:+$ids }$id"
    save_mark "$count" "$ids" "$read_hash" || return 2
  done
  return 2
}

# Stops every helper this shell started (bash's own job list, so one started a moment ago counts too) and its group.
# A process being created while its group is signalled can miss the signal, so each group is signalled until it is
# empty: TERM for up to 2 s, then KILL for up to 2 s, then it gives up rather than hang (#165).
cleanup() {
  local pid left signal until
  exec 2>/dev/null  # bash announces each helper it sees stopped
  [ -z "$tick" ] || kill "$tick" 2>/dev/null  # in bash's own group, so not stopped below
  for signal in TERM KILL; do
    until=$((SECONDS + 2))
    while true; do
      left=
      for pid in $helpers $(jobs -p); do
        case " $helpers " in *" $pid "*) ;; *) helpers="$helpers $pid" ;; esac
        kill "-$signal" -- "-$pid" 2>/dev/null && left=1
      done
      [ -n "$left" ] || break 2
      [ "$SECONDS" -lt "$until" ] || break
      /bin/sleep 0.05
    done
  done
  rm -rf "$scratch"
}

INBOX="$STATE/inbox.jsonl"
MARK="$STATE/monitor${APP:+-$APP}.lines"
mkdir -p "$STATE" && touch "$INBOX" || exit 2
scratch=$(mktemp -d "$STATE/.monitor.XXXXXX") || exit 2
helpers= stopping= tick=
trap cleanup EXIT
# Only noted here, and acted on between commands: exiting inside the handler could land between starting a helper and
# knowing about it, and a signal just before `wait` would be lost until the helper ended (#165).
trap 'stopping=1' TERM INT
if [ -e "$MARK" ]; then
  if ! read -r read_lines <"$MARK" || ! [[ "$read_lines" =~ ^(0|[1-9][0-9]{0,17})$ ]]; then
    echo "inbox-monitor: invalid checkpoint $MARK" >&2
    exit 2
  fi
else
  read_lines=$(wc -l <"$INBOX") || exit 2
  read_lines=${read_lines//[[:space:]]/}
  save_mark "$read_lines" || exit 2
fi

mkfifo "$scratch/inbox" || exit 2
set -m
python3 "$(dirname "$0")/inbox-follow.py" "$INBOX" "$MARK" >"$scratch/inbox" &
read_inbox <"$scratch/inbox" &
READER=$!
watch_listener &
set +m
while [ -z "$stopping" ] && kill -0 "$READER" 2>/dev/null; do
  # Waits on a background sleep: a TERM or Ctrl-C ends `wait` at once. While it waits for a foreground command, bash
  # 3.2 on GitHub's macOS 15 runner loses about one SIGINT in 200 (never a TERM) and the monitor runs on (#165).
  /bin/sleep 0.5 </dev/null >/dev/null 2>&1 &
  tick=$!
  wait "$tick" 2>/dev/null
done
[ -z "$stopping" ] || exit 0
wait "$READER" 2>/dev/null
