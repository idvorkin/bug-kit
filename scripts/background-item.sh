#!/usr/bin/env bash
# Puts one of BugKit's own background jobs on this Mac under a small signed app with a real name, so that macOS shows, say,
# BugKit Bug Listener in Login Items and its notices instead of bash or a script's file name. The jobs' own commands call
# it (ota-watch.sh install, bug-listener install, mac-update.sh schedule, bugkit-device-update.py schedule).
#
#   background-item.sh check                check that the tool is available before preparing a job
#   background-item.sh install <name>       start the launch agent whose plist is on standard input, now and at each login,
#                                           shown as <name>; one with the same label is replaced and restarted
#   background-item.sh uninstall <label>    stop it, and remove its plist and app
#
# The work is chop-conventions' background-item tool, from ~/.claude/skills or ~/gits/chop-conventions. Exits: 64 usage,
# 69 that tool is not on this Mac, else the tool's own (1 with a reason when it refused).
set -uo pipefail
case ${1:-}:$# in
  check:1 | install:2 | uninstall:2) ;;
  *) sed -n '2,/^set /{ /^set /d; p; }' "$0" | sed 's/^# \{0,1\}//' >&2; exit 64 ;;
esac
for tool in "$HOME/.claude/skills" "$HOME/gits/chop-conventions/skills"; do
  tool=$tool/background-item/background_item.py
  [ -x "$tool" ] || continue
  case $1 in
    check) exit 0 ;;
    install) exec "$tool" install --name "$2" - ;;
    uninstall) exec "$tool" uninstall "$2" ;;
  esac
done
echo "background-item: the background-item skill is missing; clone https://github.com/idvorkin/chop-conventions to ~/gits" >&2
exit 69
