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
#   listener_error <text>   its last poll failed (status.json's last_error)
#   listener_ok             back after any of those
# A dead or failing listener must not look like a quiet phone. The lines this monitor has read are kept in
# <state>/monitor-<app>.lines, so a re-arm replays what was filed while no monitor ran; with no marker it starts at
# the end. BUGS_STATE points at another state folder and BUGS_EVERY sets the listener check's seconds (tests).
set -uo pipefail
STATE="${BUGS_STATE:-$HOME/tmp/agent/bugs}"
APP=${1:-}
case "$APP" in -*) echo "usage: inbox-monitor.sh [app]" >&2; exit 64 ;; esac
listener_state() {
  local status="$STATE/status.json" last every age error then
  [ -f "$status" ] || { echo "missing no $status"; return; }
  # The later of the last poll's start and completion: a poll of two locked devices takes ~6.5 min, so completions
  # land ~18 min apart and a healthy listener would read stale three intervals after the previous completion
  # (ea-5k0, 2026-10-14); a hung poll still goes stale three intervals after it started.
  last=$(jq -r '[.last_poll_started, .last_poll_completed] | map(select(. != null)) | max // empty' "$status")
  every=$(jq -r '.poll_seconds // 300' "$status")
  [ -n "$last" ] || { echo "missing no poll in $status"; return; }
  then=$(date -j -u -f '%Y-%m-%dT%H:%M:%S' "${last%%.*}" +%s 2>/dev/null ||
    date -u -d "${last%%.*}" +%s 2>/dev/null) || { echo "stale unreadable last poll $last"; return; }
  age=$(( $(date +%s) - then ))
  if [ "$age" -gt $(( every * 3 )) ]; then echo "stale ${age}s since the last poll activity (every ${every}s)"; return; fi
  error=$(jq -r '.last_error // empty | tostring | gsub("\n"; " ")' "$status")
  if [ -n "$error" ]; then echo "error $error"; else echo ok; fi
}

watch_listener() {
  local state=ok now
  while true; do
    now=$(listener_state)
    if [ "${now%% *}" != "${state%% *}" ]; then
      if [ "$now" = ok ]; then echo "listener_ok"; else echo "listener_$now"; fi
      state=$now
    fi
    sleep "${BUGS_EVERY:-$(jq -r '.poll_seconds // 300' "$STATE/status.json" 2>/dev/null || echo 300)}"
  done
}
watch_listener &
WATCH=$!

mkdir -p "$STATE" && touch "$STATE/inbox.jsonl"
# The inbox lines this app's monitor has read, so a re-arm replays what was filed while no monitor ran (three
# reports were lost in such a gap on 2026-10-15). With no marker yet it starts at the end, as before.
MARK="$STATE/monitor-${APP:-all}.lines"
read_lines=$(cat "$MARK" 2>/dev/null || wc -l < "$STATE/inbox.jsonl")
[ "$read_lines" -le "$(wc -l < "$STATE/inbox.jsonl")" ] || read_lines=0  # the inbox was rotated
( tail -n "+$((read_lines + 1))" -F "$STATE/inbox.jsonl" | while IFS= read -r line; do
    read_lines=$((read_lines + 1))
    jq -r --arg app "$APP" \
      'select($app == "" or .app == $app)
       | "filed \(if $app == "" then "\(.app) " else "" end)\(.kind) \(.device) \(.ref // "no-ref") \(.note // "" | gsub("\n"; " "))"' \
      <<<"$line" 2>/dev/null
    echo "$read_lines" > "$MARK"
  done ) &
PIPE=$!
# The Monitor harness ends the watch by killing this script: take the watcher and the tail pipeline (the subshell's
# children) along, or every expired monitor leaves a `tail -F` behind.
trap 'pkill -P "$PIPE" 2>/dev/null; kill "$PIPE" "$WATCH" 2>/dev/null' EXIT TERM INT
wait "$PIPE"
