#!/usr/bin/env bash
# Prints the BugKit scripts folder an app's build phases and recipes should run (bead bug-unc). Scripts run from one
# place, so a script change reaches every app when it merges, with no tag and no pin bump. The first that has this
# script wins: $BUG_KIT/scripts, then ~/gits/bug-kit/scripts, then the SwiftPM checkout's (--checkout <dir>, or found by
# walking up from $BUILD_DIR to SourcePackages/checkouts/bug-kit), which a machine without a BugKit clone (CI) uses.
#
#   scripts/bugkit-scripts.sh [--min <n>] [--checkout <dir>]
#
#   --min   fail unless that folder's scripts/VERSION is at least <n>: an app states the script version it needs, and a
#           stale ~/gits/bug-kit says "git pull" instead of running old scripts (exit 3)
# Exit 2 when no candidate has the scripts.
set -uo pipefail
min=0 checkout=""
while [ $# -gt 0 ]; do
  case "$1" in
    --min) [ $# -ge 2 ] || { echo "bugkit-scripts: --min needs a number" >&2; exit 2; }; min=$2; shift 2 ;;
    --checkout) [ $# -ge 2 ] || { echo "bugkit-scripts: --checkout needs a folder" >&2; exit 2; }; checkout=$2; shift 2 ;;
    *) echo "usage: bugkit-scripts.sh [--min <n>] [--checkout <dir>]" >&2; exit 2 ;;
  esac
done
[[ "$min" =~ ^[0-9]+$ ]] || { echo "bugkit-scripts: --min must be a whole number" >&2; exit 2; }
if [ -z "$checkout" ] && [ -n "${BUILD_DIR:-}" ]; then
  d=$BUILD_DIR
  while [ "$d" != / ] && [ ! -d "$d/SourcePackages/checkouts/bug-kit" ]; do d=$(dirname "$d"); done
  [ "$d" != / ] && checkout=$d/SourcePackages/checkouts/bug-kit
fi
for kit in "${BUG_KIT:-}" "$HOME/gits/bug-kit" "$checkout"; do
  # Any BugKit scripts folder counts, also one from before this resolver and scripts/VERSION existed: it is version
  # 0, so an app that asks for a minimum is told to pull rather than skipping past it to an older checkout (bug-6id).
  [ -n "$kit" ] && [ -f "$kit/scripts/whats-new.sh" ] || continue
  have=$(cat "$kit/scripts/VERSION" 2>/dev/null || echo 0)
  [[ "$have" =~ ^[0-9]+$ ]] || have=0
  if [ "$have" -lt "$min" ]; then
    echo "bugkit-scripts: $kit has scripts version $have, this app needs $min: git -C $kit pull" >&2
    exit 3
  fi
  echo "$kit/scripts"
  exit 0
done
echo "bugkit-scripts: no BugKit scripts in \$BUG_KIT, ~/gits/bug-kit or the SwiftPM checkout (clone https://github.com/idvorkin/bug-kit to ~/gits/bug-kit)" >&2
exit 2
