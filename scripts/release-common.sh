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
