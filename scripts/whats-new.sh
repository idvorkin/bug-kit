#!/usr/bin/env bash
# What's new, made at build time (CG story 148): the app's last month of `git log` plus its stories' summaries,
# written as the JSON the app bundles and `WhatsNewFeed.decode` reads. Never fails the build: without git history
# or a compiler the app gets an empty feed and says "nothing new". A change shown in its commit's own words loses the
# commit's "feat(chat): " and the bead id at its end (#217). A commit's story comes from its title or message, or from
# the story that names the commit on its Status line or the commit's bead on its Issues or Status line (#221).
# Lines are grouped by the merge that brought them, one row per change (story 100). The lines written for each
# roll-out's readers, <repo>/docs/whats-new/2026-10-06.md with two to five lines in each, stand at the top of their day
# (story 101); none is fine.
#
#   scripts/whats-new.sh <out.json> [--repo <dir>] [--stories <dir>] [--path <git pathspec>]… [--tooling <story file>]…
#                        [--base-url <url>] [--days N] [--fixed-reports]
#   scripts/whats-new.sh --check <base>..<head> [--each-merge] [--repo …] [--stories …] [--path …]… [--tooling …]…
#
#   --repo      the app's checkout (default: the current directory's git root)
#   --stories   its user stories, "### User Story NNN:" + "- **Summary:**" (default: <repo>/docs/stories)
#   --path      only commits touching this path; give it again for more, ':(exclude)…' for tests (CG: native)
#   --tooling   a story file (its name in the stories folder) about building and testing the app: never news
#   --base-url  where the stories folder is on the web, for each change's link, e.g.
#               https://github.com/<owner>/<repo>/blob/main/docs/stories/
#   --fixed-reports  also read the repo's issues with `gh` (one call, 20 s cap), so a change whose commit says
#               "Fixes #N" carries the bug reports issue #N holds (`<!-- bug-id:… -->`): the device then shows the
#               person's own report as "Fixed in this build". Without `gh`, auth or network the feed just omits them.
#   --check     write nothing; say whether the commits of the range, taken as one change, give a line. For a branch's
#               tests and a deploy recipe, never for a build phase. Exit 0: a line, or nothing to show; 1: a change to
#               the app that What's new would not mention; 3: it can't tell (no history, no such commit, no compiler).
#   --each-merge  with --check: judge each merge (or commit made straight on the branch) of the range on its own; where
#               main was merged in under git's own title, main's changes one by one too, and not that merge
#
# As an Xcode (XcodeGen) build phase, with BugKit checked out by SwiftPM:
#   script: '"$BUILD_DIR/../../SourcePackages/checkouts/bug-kit/scripts/whats-new.sh" \
#     "$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/whats-new.json" --repo "$SRCROOT" --base-url "<url>"'
set -uo pipefail
usage="usage: whats-new.sh <out.json> [options] | --check <base>..<head> [--each-merge] [options]"
out="" range="" each_merge="" repo="" stories="" base="" days=30 fixed_reports=""
paths=() tooling=()
[ $# -gt 0 ] || { echo "$usage" >&2; exit 2; }
case "$1" in --*) ;; *) out=$1; shift ;; esac
while [ $# -gt 0 ]; do
  case "$1" in
    --fixed-reports) fixed_reports=1; shift; continue ;;
    --each-merge) each_merge=1; shift; continue ;;
    --check | --repo | --stories | --path | --tooling | --base-url | --days) ;;
    *) echo "whats-new: unknown option $1" >&2; exit 2 ;;
  esac
  [ $# -ge 2 ] || { echo "whats-new: $1 needs a value" >&2; exit 2; }
  case "$1" in
    --check) range=$2 ;;
    --repo) repo=$2 ;;
    --stories) stories=$2 ;;
    --path) [ -z "$2" ] || paths+=("$2") ;;
    --tooling) tooling+=(--tooling "$2") ;;
    --base-url) base=$2 ;;
    --days) days=$2 ;;
  esac
  shift 2
done
if [ -n "$out" ] && [ -n "$range" ] || [ -z "$out$range" ]; then echo "$usage" >&2; exit 2; fi
kit=$(cd "$(dirname "$0")/.." && pwd)
repo=${repo:-$(git rev-parse --show-toplevel 2>/dev/null || pwd)}
stories=${stories:-$repo/docs/stories}
cache=${DERIVED_FILE_DIR:-${TMPDIR:-/tmp}/bugkit-whats-new}
mkdir -p "$cache"
work=$(mktemp -d "$cache/run.XXXXXX") || work=""
trap '[ -z "$work" ] || rm -rf "$work"' EXIT
cannot() {
  if [ -n "$range" ]; then echo "whats-new: not checked: $1" >&2; exit 3; fi
  echo "whats-new: $1; writing an empty feed" >&2
  printf '{"days":[],"generated":""}\n' >"$out"
  exit 0
}
[ -z "$out" ] || mkdir -p "$(dirname "$out")"
[ -n "$work" ] || cannot "no scratch folder in $cache"

core="$kit/Sources/BugKit/WhatsNew.swift"
main="$kit/Tools/whats-new/main.swift"
# Named by its source: two BugKit checkouts on one Mac (an app's pin, the clone) share the scratch folder.
tool="$cache/bugkit-whats-new-$(cat "$core" "$main" | cksum | tr -d ' ')"
if [ ! -x "$tool" ]; then
  # A host build: Xcode's environment points SDKROOT and the architectures at the device or the simulator.
  env -i PATH=/usr/bin:/bin HOME="$HOME" ${DEVELOPER_DIR:+DEVELOPER_DIR="$DEVELOPER_DIR"} \
    xcrun --sdk macosx swiftc -module-name WhatsNewTool -o "$work/bugkit-whats-new" "$core" "$main" >&2 || cannot "swiftc failed"
  mv -f "$work/bugkit-whats-new" "$tool"
fi
# The repo's bead prefix (example_app's ids are example-app-…), so the ids that end subjects are left out.
beads=$(sed -n 's/.*"dolt_database": *"\([A-Za-z0-9_-]*\)".*/\1/p' "$repo/.beads/metadata.json" 2>/dev/null | tr _ -)
read_stories=(--stories "$stories" --base-url "$base" --bead-prefix "$beads" ${tooling[@]+"${tooling[@]}"})
log() { git -C "$repo" log --format='%h%x1f%cI%x1f%s%x1f%b%x1f%p%x1e' "$@" 2>/dev/null; }

revisions=(HEAD)
if [ -n "$range" ]; then
  case "$range" in ?*..?*) ;; *) echo "whats-new: --check needs <base>..<head>" >&2; exit 2 ;; esac
  from=${range%%..*} to=${range##*..}
  for end in "$from" "$to"; do
    git -C "$repo" rev-parse -q --verify "$end^{commit}" >/dev/null 2>&1 || cannot "no commit $end in $repo"
  done
  revisions+=("$from" "$to")
fi
git -C "$repo" rev-list --all "${revisions[@]}" >"$work/ids.txt" || cannot "can't read commit ids"
read_stories+=(--full-ids "$work/ids.txt")

if [ -n "$range" ]; then
  if [ -n "$each_merge" ]; then
    log "$from..$to" >"$work/history.txt" || cannot "can't read $range"
    names=$("$tool" "${read_stories[@]}" --changes "$work/history.txt") || cannot "can't read $range"
  else
    names=$range
  fi
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    if [ -n "$each_merge" ]; then one="${name%% *}^1..${name%% *}"; else one="$from..$to"; fi
    printf '\035%s\034' "$name"
    log "$one" -- ${paths[@]+"${paths[@]}"} || cannot "can't read $one"
    printf '\034'
    log "$one" || cannot "can't read $one"
  done <<<"$names" >"$work/changes.txt" || cannot "can't read $range"
  "$tool" "${read_stories[@]}" --check "$work/changes.txt"
  status=$?
  [ "$status" -le 1 ] || cannot "the tool failed"
  exit "$status"
fi

# A merge shows on the day it arrived (story 100), and its branch's commits can be weeks older.
since="$((days + 60)).days"
log --since="$since" -- ${paths[@]+"${paths[@]}"} >"$work/log.txt" || cannot "no git history"
log --since="$since" >"$work/history.txt" || cannot "no git history"
issues=""
if [ -n "$fixed_reports" ]; then
  # Xcode's PATH has no Homebrew. A hung network call must not hold the build: cap it, then carry on without.
  gh=$(PATH="$PATH:/opt/homebrew/bin:/usr/local/bin" command -v gh)
  if [ -n "$gh" ]; then
    (cd "$repo" && exec "$gh" issue list --state all --limit 1000 --json number,body) >"$work/issues.json" 2>/dev/null &
    pid=$!
    (sleep 20; kill "$pid") >/dev/null 2>&1 &  # its own fds: Xcode waits for every holder of the phase's output
    watchdog=$!
    if wait "$pid"; then issues="$work/issues.json"; else echo "whats-new: gh issue list failed; no fixed reports" >&2; fi
    kill "$watchdog" 2>/dev/null
  else
    echo "whats-new: no gh; no fixed reports" >&2
  fi
fi
"$tool" "${read_stories[@]}" --log "$work/log.txt" --history "$work/history.txt" --notes "$repo/docs/whats-new" --out "$out" --days "$days" --issues "$issues" || cannot "the tool failed"
