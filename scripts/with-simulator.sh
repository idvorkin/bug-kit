#!/usr/bin/env bash
# Run a command with one named simulator held, so several repos share the Mac's simulators safely (#47, bug-9b5).
# A simulator is held while its lock, ~/tmp/agent/locks/sim-<name>.lock (the name with anything but A-Za-z0-9._-
# made _), is held; this script holds it for the whole run. The Mac keeps at most a cap of simulators booted:
# BUG_KIT_SIM_MAX, else BUILD_LANES, else one per 12 GB of memory, at most four, at least one (one booted simulator
# takes about 10 GB). Under the shared gate lock, sim-gate.lock, it counts the booted simulators; at the cap it shuts
# down booted ones no run holds (taking each one's lock while it does) and never one that is held; then it boots this
# one, still under the gate, so two runs cannot both take the last room. It waits while every booted simulator is held
# at the cap, or while this one is booted by a caller outside its lock. It shuts this one down on exit, pass or fail.
# A repo that keeps simulators booted between runs holds each one's lock while a job uses it, so an idle one is
# reclaimable and a busy one is not. Create the command's log files inside the command, so two runs' logs cannot
# interleave. No build.lock is needed around it.
#
#   scripts/with-simulator.sh <name> [--wait <seconds>] -- <command…>
#
#   <name>   the simulator's name in `xcrun simctl list devices available`; the newest runtime's wins. Give each repo its
#            own (`xcrun simctl create <repo>-iphone <device-type>`), never a name another repo uses.
#   --wait   how long to wait for the name's lock, and then for room (default 1200)
#   Each simctl call has a time limit (scripts/bounded.sh), so a stalled one never holds the gate or the name's lock
#   for good: BUG_KIT_SIM_BOOT_TIMEOUT for the boot (default 600 s), BUG_KIT_SIMCTL_TIMEOUT for each list and shutdown
#   (default 120 s). A boot past its limit is a failed boot (exit 1); a list past its limit fails closed (69).
#   The command runs with SIM_UDID set. Exits 75 when another run held <name>, or there was no room, for the whole
#   wait; 2 when no simulator has that name; 69 when simctl cannot list the simulators or the booted ones; 70 when the
#   command passed but the simulator would not shut down.
set -uo pipefail
usage() { echo "usage: with-simulator.sh <name> [--wait <seconds>] -- <command…>" >&2; exit 2; }
name=${1:-}; [ -n "$name" ] || usage; shift
wait=1200
if [ "${1:-}" = --wait ]; then wait=${2:-}; shift 2 || usage; fi
[ "${1:-}" = -- ] || usage; shift
[ $# -gt 0 ] || usage
SIMCTL=${BUG_KIT_SIMCTL:-xcrun simctl}
BOUNDED=$(cd "$(dirname "$0")" && pwd)/bounded.sh
boot_limit=${BUG_KIT_SIM_BOOT_TIMEOUT:-600} call_limit=${BUG_KIT_SIMCTL_TIMEOUT:-120}
simctl() {  # simctl <what> <seconds> <args…>: one bounded simctl call
  local what=$1 secs=$2; shift 2
  "$BOUNDED" "$secs" "$what" -- $SIMCTL "$@"
}

locks=${BUG_KIT_SIM_LOCKS:-$HOME/tmp/agent/locks}
sim_lock() { printf '%s/sim-%s.lock' "$locks" "$(printf '%s' "$1" | tr -c 'A-Za-z0-9._-' '_')"; }

sim_cap() {
  local n mem
  for n in "${BUG_KIT_SIM_MAX:-}" "${BUILD_LANES:-}"; do
    if [[ $n =~ ^[0-9]+$ ]]; then
      n=$((10#$n)); [ "$n" -ge 1 ] || n=1; echo "$n"; return
    fi
  done
  mem=$(sysctl -n hw.memsize 2>/dev/null) || mem=0
  [[ $mem =~ ^[0-9]+$ ]] || mem=0
  n=$((mem / 1073741824 / 12))
  [ "$n" -le 4 ] || n=4
  [ "$n" -ge 1 ] || n=1
  echo "$n"
}

# Under the gate: make room and boot. 0 booted; 75 no room yet (or this one booted outside its lock); 69 no booted list;
# 1 the boot failed.
if [ -n "${BUG_KIT_SIM_ROOM:-}" ]; then
  udid=$BUG_KIT_SIM_ROOM
  listed=$(simctl "listing booted simulators" "$call_limit" list devices booted) ||
    { echo "cannot list booted simulators; nothing ran" >&2; exit 69; }
  if grep -qF "($udid)" <<<"$listed"; then
    echo "$name is booted by a caller outside its lock" >"$BUG_KIT_SIM_WHY"; exit 75
  fi
  cap=$(sim_cap)
  booted=() count=0
  while IFS= read -r line; do
    [ -n "$line" ] && booted+=("$line") && count=$((count + 1))
  done < <(sed -nE 's/^ +(.+) \(([0-9A-F-]{36})\) \(Booted\).*$/\2 \1/p' <<<"$listed")
  for entry in ${booted[@]+"${booted[@]}"}; do
    [ "$count" -ge "$cap" ] || break
    other=${entry%% *} other_name=${entry#* }
    if lockf -k -t 0 "$(sim_lock "$other_name")" "$BOUNDED" "$call_limit" "shutting down $other_name" -- \
      $SIMCTL shutdown "$other" >/dev/null 2>&1; then
      echo "with-simulator: shut down $other_name, which no run held, to make room ($cap at most)" >&2
      count=$((count - 1))
    fi
  done
  if [ "$count" -ge "$cap" ]; then
    echo "$count of $cap simulators booted and held" >"$BUG_KIT_SIM_WHY"; exit 75
  fi
  simctl "booting $name ($udid)" "$boot_limit" bootstatus "$udid" -b >/dev/null ||
    { echo "could not boot $name ($udid)" >&2; exit 1; }
  exit 0
fi

if [ -z "${BUG_KIT_SIM_HELD:-}" ]; then
  mkdir -p "$locks"
  lock=$(sim_lock "$name")
  started=$(mktemp)
  trap 'rm -f "$started"' EXIT
  # -k keeps the file, so a waiter never locks one just removed. lockf itself exits 75 when the wait runs out.
  BUG_KIT_SIM_HELD="$started" lockf -k -t "$wait" "$lock" "$0" "$name" --wait "$wait" -- "$@"
  status=$?
  if [ "$status" = 75 ] && [ ! -s "$started" ]; then
    echo "another run held $name for $wait s; nothing ran" >&2
  fi
  exit "$status"
fi
echo held >"$BUG_KIT_SIM_HELD"
unset BUG_KIT_SIM_HELD

available=$(simctl "listing simulators" "$call_limit" list devices available) ||
  { echo "cannot list simulators; nothing ran" >&2; exit 69; }
udid=$(grep -F -- "    $name (" <<<"$available" | tail -1 | grep -oE '[0-9A-F-]{36}')
[ -n "$udid" ] || { echo "no simulator named $name" >&2; exit 2; }
deadline=$((SECONDS + wait))
why=$(mktemp)
while :; do
  left=$((deadline - SECONDS)); [ "$left" -ge 0 ] || left=0
  BUG_KIT_SIM_ROOM=$udid BUG_KIT_SIM_WHY=$why lockf -k -t "$left" "$locks/sim-gate.lock" "$0" "$name" -- true
  room=$?
  [ "$room" = 75 ] || break
  if [ "$SECONDS" -ge "$deadline" ]; then
    echo "no room for $name for $wait s; nothing ran: $( [ -s "$why" ] && cat "$why" || echo 'another run held the gate')" >&2
    rm -f "$why"; exit 75
  fi
  : >"$why"
  left=$((deadline - SECONDS)); sleep $((left < 5 ? left : 5))
done
rm -f "$why"
# Shut down and verify, so a failed shutdown cannot leave the Mac's one simulator booted behind a passing run.
shutdown_sim() {
  local tries
  for tries in 1 2 3; do
    simctl "shutting down $name" "$call_limit" shutdown "$udid" >/dev/null 2>&1
    listed=$(simctl "listing booted simulators" "$call_limit" list devices booted 2>/dev/null) &&
      ! grep -qF "$udid" <<<"$listed" && return 0
    sleep 1
  done
  echo "could not shut down $name ($udid); shut it down by hand: xcrun simctl shutdown $udid" >&2
  return 1
}
case $room in
  0) ;;
  1) shutdown_sim; exit 1 ;;
  *) exit "$room" ;;
esac
trap 'status=$?; shutdown_sim || { [ "$status" = 0 ] && status=70; }; exit "$status"' EXIT
SIM_UDID=$udid "$@"
