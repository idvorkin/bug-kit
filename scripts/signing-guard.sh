#!/usr/bin/env bash
# Runs one build. Never contact provisioning through Xcode's Apple ID while the Mac is locked.
# Usage: signing-guard.sh <build-command> [args...]
# A build that authenticates with an App Store Connect API key instead of Xcode's Apple ID session (its arguments
# carry all three of -authenticationKeyPath <readable file>, -authenticationKeyID <id> and
# -authenticationKeyIssuerID <id>) starts at once, locked or not: the locked-screen failure is Xcode's account
# keychain read (#53), which a keyed build doesn't make. Every other build waits for an unlock, as before.
# The account-loss detector (exit 78) applies to every build; for a keyed build "Failed to load credentials" alone,
# in a build that succeeded, is expected and ignored (see the detector below).
# Story 029: a build that passes -allowProvisioningUpdates and names no key gets the Mac's key, when it has one
# (asc-key.sh: ASC_KEY_ID, ASC_ISSUER_ID, ASC_KEY_PATH in the environment, else ~/.config/bug-kit/asc-key.local), its
# three flags right after -allowProvisioningUpdates, so no device build depends on Xcode's Apple ID.
# BUGKIT_ASC_KEY=0 turns that off for one build. The key's values are never printed: the build's output is redacted.
# The guard takes the signing locks itself (signing-locks.sh), so its caller takes none:
#   - a keyed build waits for no other build, except while one that must be alone runs;
#   - a build that passes -allowProvisioningUpdates without a usable key would use the Apple ID: it holds
#     xcode-signing.lock, one at a time, unless a caller holds that already;
#   - BUGKIT_SIGN_ALONE=1, for a build that adds a device or a capability: no other guarded build signs beside it.
# Exits: 75 a signing lock stayed busy for an hour, 78 account loss, 80 the Mac stayed locked, 69 a missing tool or no
# screen-lock state (nothing was built, except at 78); otherwise the build's own.
set -uo pipefail
[ "$#" -gt 0 ] || { echo "usage: signing-guard.sh <build-command> [args...]" >&2; exit 2; }
for tool in ioreg caffeinate perl; do
  command -v "$tool" >/dev/null || { echo "signing_guard: missing $tool; build not started" >&2; exit 69; }
done
build_log=$(mktemp "${TMPDIR:-/tmp}/bugkit-signing.XXXXXX") || exit 1
awake_pid=""
cleanup() {
  # KILL: a child just forked still has this shell's traps and can lose a TERM; the wait would then never end.
  [ -z "$awake_pid" ] || { kill -KILL "$awake_pid"; wait "$awake_pid"; } 2>/dev/null
  rm -f "$build_log"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

args=("$@")
# One scan: whether it provisions, whether it names any key flag, and the key's values (for the lock check below).
provisioning=0 named_key=0
key_path="" key_id="" key_issuer=""
for ((i = 0; i < ${#args[@]}; i++)); do
  case "${args[i]}" in
    -allowProvisioningUpdates) provisioning=1 ;;
    -authenticationKeyPath) named_key=1 key_path=${args[i + 1]:-} ;;
    -authenticationKeyID) named_key=1 key_id=${args[i + 1]:-} ;;
    -authenticationKeyIssuerID) named_key=1 key_issuer=${args[i + 1]:-} ;;
  esac
done
# Story 029: the Mac's key for a provisioning build that names none.
if [ "$provisioning" -eq 1 ] && [ "$named_key" -eq 0 ] && [ "${BUGKIT_ASC_KEY:-1}" != 0 ]; then
  # shellcheck source=asc-key.sh
  . "$(cd "$(dirname "$0")" && pwd)/asc-key.sh"
  asc_key_load
  asc_key_flags
  if asc_key_ready; then
    with_key=()
    for a in "${args[@]}"; do
      with_key+=("$a")
      [ "$a" != -allowProvisioningUpdates ] || with_key+=("${ASC_AUTH[@]}")
    done
    args=("${with_key[@]}")
    key_path=${ASC_AUTH[1]} key_id=$ASC_KEY_ID key_issuer=$ASC_ISSUER_ID
    echo "signing_guard: provisioning with the App Store Connect key, not Xcode's Apple ID" >&2
  fi
fi

# Keyed build: all three key flags, each with a non-empty value, and the key file readable.
keyed=0
if [ -n "$key_path" ] && [ -n "$key_id" ] && [ -n "$key_issuer" ] && [ -r "$key_path" ]; then
  keyed=1
elif [ -n "$key_path$key_id$key_issuer" ]; then
  echo "signing_guard: incomplete App Store Connect key (all of -authenticationKeyPath (readable), -authenticationKeyID and -authenticationKeyIssuerID are needed); treating it as an unkeyed build" >&2
fi

# shellcheck source=signing-locks.sh
. "$(cd "$(dirname "$0")" && pwd)/signing-locks.sh"
if [ "$provisioning" -eq 1 ]; then
  signing_locks_take $((1 - keyed)) || exit $?
fi

# After the locks, so a wait for them keeps no display awake. Neither it nor the build inherits them: a build service that
# outlives the build would hold them.
caffeinate -d -w $$ 6>&- 7>&- &
awake_pid=$!
waiting=0
polls=0  # a locked Mac gets 24 polls 5 s apart, then the caller's build turn and lock go back (#77)
while :; do
  if ! state=$(ioreg -n Root -d1); then
    echo "signing_guard: cannot read screen-lock state; build not started" >&2
    exit 69
  fi
  if [ -z "$state" ]; then
    echo "signing_guard: empty screen-lock state; build not started" >&2
    exit 69
  fi
  if ! kill -0 "$awake_pid" 2>/dev/null; then
    echo "signing_guard: display-sleep assertion failed; build not started" >&2
    exit 69
  fi
  if ! grep -qE '"CGSSessionScreenIsLocked"[[:space:]]*=[[:space:]]*(Yes|true)' <<<"$state"; then
    break
  fi
  if [ "$keyed" -eq 1 ]; then
    echo "signing_guard: Mac is locked; building with the App Store Connect key, not Xcode's Apple ID" >&2
    break
  fi
  [ "$waiting" -ne 0 ] || echo "signing_guard: Mac is locked; waiting for the person to unlock it" >&2
  waiting=1
  if [ "$polls" -ge 24 ]; then
    echo "signing_guard: Mac locked, gave up the build turn after 2 minutes; nothing built. Unlock the Mac and requeue." >&2
    exit 80
  fi
  polls=$((polls + 1))
  sleep 5
done
[ "$waiting" -eq 0 ] || echo "signing_guard: Mac unlocked; starting build" >&2

# The build's output (Xcode echoes its command line) reaches callers and logs with the key's values redacted.
"${args[@]}" 2>&1 6>&- 7>&- \
  | REDACT_PATH=$key_path REDACT_REAL=$(realpath -- "$key_path" 2>/dev/null) REDACT_ID=$key_id REDACT_ISSUER=$key_issuer \
    perl -pe 'BEGIN { $| = 1; @r = sort { length $b <=> length $a } grep { length } @ENV{qw(REDACT_PATH REDACT_REAL REDACT_ID REDACT_ISSUER)} }
      for my $r (@r) { s/\Q$r\E/<redacted>/g }' \
  | tee "$build_log"
statuses=("${PIPESTATUS[@]}")
# Account loss. An unkeyed build stops on either message. A keyed build reads no Apple ID, but xcodebuild still logs
# "Failed to load credentials" on a locked Mac while the key does the work (proved 2026-12-01: a locked keyed export
# succeeded and the account was still there after the unlock), so for a keyed build that message alone is noise: only
# "No Accounts", or "Failed to load credentials" in a build that failed on signing (one of Xcode's own error lines about a
# profile, a signing certificate, a development team or an account, not any error that mentions those words), stops it.
# A keyed build that failed to compile on a locked Mac also logs the credentials line; it keeps its own exit status,
# since it can be fixed and built again.
account_lost=0
signing_error="error: (exportArchive: )?(No Accounts|There are no accounts registered|No account for team|No profiles for|No signing certificate|Provisioning profile|Failed to create provisioning profile|.*requires a provisioning profile|Signing for|.*requires a development team)"
if grep -qi 'No Accounts' "$build_log"; then
  account_lost=1
elif grep -qi 'Failed to load credentials' "$build_log"; then
  if [ "$keyed" -eq 0 ]; then
    account_lost=1
  elif [ "${statuses[0]}" -ne 0 ] && grep -qiE "$signing_error" "$build_log"; then
    account_lost=1
  fi
fi
if [ "$account_lost" -eq 1 ]; then
  echo "signing_guard: Xcode account access failed. Stop: do not retry or install. Unlock the Mac and ask the person to check Xcode Settings > Accounts (docs/ops/signing.md)." >&2
  if [ "$keyed" -eq 1 ]; then
    echo "signing_guard: this build carried the App Store Connect key, yet asked for the account: check the key's role." >&2
  else
    echo "signing_guard: sign with the App Store Connect key instead, so no build needs the account: ASC_KEY_ID, ASC_ISSUER_ID and ASC_KEY_PATH in ~/.config/bug-kit/asc-key.local (docs/ops/signing.md, story 029)." >&2
  fi
  exit 78
fi
for s in "${statuses[@]}"; do [ "$s" -eq 0 ] || exit "$s"; done
exit 0
