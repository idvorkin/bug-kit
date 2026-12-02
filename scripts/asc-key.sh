#!/usr/bin/env bash
# Sourced, never run: the App Store Connect API key, and the xcodebuild flags that use it. A build with the flags
# authenticates to the developer portal with the key instead of Xcode's Apple ID, so it never reads the Apple ID from
# the data-protection keychain, which a locked screen denies (#53); signing-guard.sh lets such a build start on a
# locked Mac (story 028). One copy for every app (story 048); the apps' own copies came from Context Grabber's
# scripts/native/asc-key.sh, Exercise Analyzer's scripts/asc-key.sh and the voice keyboard's.
#
#   . "$KIT/scripts/asc-key.sh"
#   asc_key_load scripts/asc-key.local   # the app's gitignored KEY=value file, relative to the checkout
#   asc_key_flags                        # ASC_AUTH=(-authenticationKeyPath … -authenticationKeyID … -authenticationKeyIssuerID …)
#   asc_key_mode                         # one line for a plan: which credential provisioning uses
#
# Where the three values come from, first one set wins per value: ASC_KEY_ID, ASC_ISSUER_ID and ASC_KEY_PATH in the
# environment; the app's local file; the same file in the repository's main checkout when this is a worktree (so one
# file serves every worktree; ASC_KEY_LOCAL_ONLY=1 turns that off); then ~/.config/bug-kit/asc-key.local
# (BUG_KIT_ASC_KEY), one file for every app on the Mac. The file holds KEY=value lines; values are read line by line,
# never evaluated or sourced (macOS's /bin/bash 3.2 can't source a process substitution, and a file is data).
# None of the three is ever printed.

# asc_key_load [local-file]: fills ASC_KEY_ID, ASC_ISSUER_ID and ASC_KEY_PATH (~ expanded).
asc_key_load() {
  local rel=${1:-} files=() f k v main
  if [ -n "$rel" ]; then
    files+=("$rel")
    if [ "${ASC_KEY_LOCAL_ONLY:-0}" != 1 ]; then
      main=$(git worktree list --porcelain 2>/dev/null | sed -n '1s/^worktree //p')
      [ -z "$main" ] || files+=("$main/$rel")
    fi
  fi
  files+=("${BUG_KIT_ASC_KEY:-$HOME/.config/bug-kit/asc-key.local}")
  for f in "${files[@]}"; do
    [ -f "$f" ] || continue
    while IFS='=' read -r k v || [ -n "$k" ]; do
      v=${v%$'\r'}
      v=${v#\"} v=${v%\"}
      case "$k" in
        ASC_KEY_ID | ASC_ISSUER_ID | ASC_KEY_PATH) [ -n "${!k:-}" ] || printf -v "$k" '%s' "$v" ;;
      esac
    done <"$f"
  done
  # Always defined afterwards (empty when unset), so a caller under `set -u` can read them.
  ASC_KEY_ID=${ASC_KEY_ID:-}
  ASC_ISSUER_ID=${ASC_ISSUER_ID:-}
  ASC_KEY_PATH=${ASC_KEY_PATH:-}
  ASC_KEY_PATH=${ASC_KEY_PATH/#\~/$HOME}
}

# asc_key_flags: ASC_AUTH, the three -authenticationKey* flags when all three values are set, the key file is readable
# and it sits outside the current checkout (a key must never be one `git add` from a commit); otherwise empty, and the
# build uses Xcode's Apple ID as before. Returns 0 either way; asc_key_ready says which.
asc_key_flags() {
  ASC_AUTH=()
  [ -n "${ASC_KEY_ID:-}" ] && [ -n "${ASC_ISSUER_ID:-}" ] && [ -n "${ASC_KEY_PATH:-}" ] && [ -r "$ASC_KEY_PATH" ] ||
    return 0
  local top keydir
  top=$(git rev-parse --show-toplevel 2>/dev/null) || top=$(pwd -P)
  top=$(cd "$top" && pwd -P)
  keydir=$(cd "$(dirname "$ASC_KEY_PATH")" 2>/dev/null && pwd -P) || return 0
  case "$keydir/" in
    "$top"/*) echo "asc-key: the key file sits inside this checkout; not using it" >&2; return 0 ;;
  esac
  ASC_AUTH=(-authenticationKeyPath "$ASC_KEY_PATH" -authenticationKeyID "$ASC_KEY_ID"
    -authenticationKeyIssuerID "$ASC_ISSUER_ID")
}

# asc_key_ready: true when asc_key_flags produced the flags.
asc_key_ready() { [ ${#ASC_AUTH[@]} -gt 0 ]; }

# asc_key_mode: one line for a plan, naming which credential provisioning uses (never the key's values).
asc_key_mode() {
  if asc_key_ready; then
    echo "the App Store Connect key (not Xcode's Apple ID; goes ahead on a locked Mac)"
  else
    echo "Xcode's Apple ID (waits for an unlock)"
  fi
}
