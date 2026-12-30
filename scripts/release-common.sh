release_commit_count() {
  local repo=$1 revision=$2 shallow count
  if shallow=$(git -C "$repo" rev-parse --is-shallow-repository 2>/dev/null); then
    if [ "$shallow" = true ]; then
      echo "a shallow clone can't count its commits (git fetch --unshallow)" >&2
      return 1
    fi
    if count=$(git -C "$repo" rev-list --count "$revision" 2>/dev/null) && [[ "$count" =~ ^[1-9][0-9]*$ ]]; then
      printf '%s\n' "$count"
      return 0
    fi
  fi
  echo "can't count the commits in $repo" >&2
  return 1
}

# "main" when the commit is on the checkout's remote main (origin/main, else origin/HEAD), else "branch" (bug-e2b):
# a branch's commit count can be higher than main's, so its build is published as <prefix>-<sha8>-branch.ipa and is
# never offered as the newer one. No remote main known, or no checkout: "branch", the safe answer.
release_channel() {
  local repo=$1 commit=$2 ref
  [ -n "$repo" ] && [ -n "$commit" ] && ref=$(release_main_ref "$repo") &&
    git -C "$repo" merge-base --is-ancestor "$commit" "$ref" 2>/dev/null || { echo branch; return 0; }
  echo main
}

release_main_ref() {
  local ref
  for ref in refs/remotes/origin/main refs/remotes/origin/HEAD; do
    git -C "$1" rev-parse --verify --quiet "$ref" >/dev/null 2>&1 && echo "$ref" && return 0
  done
  return 1
}

# Whether the app in this folder has a full test round, a `test-release` recipe (story 108). 0: yes; 1: no; 2: can't
# tell, with just's own words on stderr. --show, because --summary leaves out a [private] recipe; --summary before it,
# because --show ends the same way for a justfile that can't be read.
release_has_round() { # <folder>
  (cd "$1" && just --summary) >/dev/null || return 2
  (cd "$1" && just --show test-release) >/dev/null 2>&1 || return 1
}

# The same for the checkout's remote main, whatever the checkout itself is on by now. Only the files just reads are taken
# out of the commit: an app's whole tree can be 150 MB. No justfile at all is 1.
release_main_has_round() { # <checkout>
  local ref tmp rc
  ref=$(release_main_ref "$1") && tmp=$(mktemp -d) || return 2
  (
    export GIT_INDEX_FILE=$tmp/index
    cd "$1" && git read-tree "$ref" && mkdir "$tmp/tree" &&
      git ls-files -z -- ':(top,icase,glob)**/justfile' ':(top,icase,glob)**/.justfile' ':(top,icase,glob)**/*.just' |
      git checkout-index -z --stdin --prefix="$tmp/tree/"
  ) || { rm -rf "$tmp"; return 2; }
  rc=1
  if find "$tmp/tree" -maxdepth 1 \( -iname justfile -o -iname .justfile \) | grep -q .; then
    release_has_round "$tmp/tree"
    rc=$?
  fi
  rm -rf "$tmp"
  return "$rc"
}

release_commit_marker() {
  local key value
  commit_marker="" commit_marker_key=""
  for key in BugKitCommit GitSha BUGKIT_COMMIT; do
    if value=$(plutil -extract "$key" raw "$1" 2>/dev/null) && [[ "$value" =~ ^[0-9a-f]{4,40}(-dirty)?$ ]]; then
      commit_marker=$value commit_marker_key=$key
      return 0
    fi
  done
}

# The commit, version and build number an .ipa names: commit_marker, ipa_version, ipa_build.
release_ipa_facts() {
  local tmp app rc=1
  commit_marker="" ipa_version=unknown ipa_build=unknown
  tmp=$(mktemp -d) || return 1
  if app=$(release_ipa_app "$1" "$tmp"); then
    release_commit_marker "$app/Info.plist"
    ipa_version=$(plutil -extract CFBundleShortVersionString raw "$app/Info.plist" 2>/dev/null) || ipa_version=unknown
    ipa_build=$(plutil -extract CFBundleVersion raw "$app/Info.plist" 2>/dev/null) || ipa_build=unknown
    rc=0
  fi
  rm -rf "$tmp"
  return "$rc"
}

release_ipa_app() {
  local ipa=$1 destination=$2 apps
  unzip -q -o "$ipa" -d "$destination" || return 1
  apps=("$destination/Payload/"*.app)
  if [ "${#apps[@]}" -ne 1 ] || [ ! -d "${apps[0]}" ] || [ -L "${apps[0]}" ]; then
    echo "expected one top-level app in $ipa" >&2
    return 1
  fi
  printf '%s\n' "${apps[0]}"
}
