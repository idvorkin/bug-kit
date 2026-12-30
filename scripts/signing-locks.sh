#!/usr/bin/env bash
# Sourced, never run: the two Mac-wide signing locks, for signing-guard.sh and ota-build.sh.
#   xcode-signing.lock   held by a build that would use Xcode's Apple ID, one at a time
#   signing-alone.lock   shared by every signing build, held alone by one that adds a device or a capability
# (docs/ops/deploying.md, "Which lock a build takes")
SIGNING_LOCKS=$HOME/tmp/agent/locks

# signing_lock <fd> <SH|EX> <what it waits for>: lock the open file <fd> and keep it until the caller closes it or ends.
# 75 when it stayed busy for BUG_KIT_SIGNING_WAIT seconds (3600). perl, because lockf(1) takes no shared lock.
signing_lock() {
  perl -MFcntl=:flock -e '
    my ($fd, $mode, $what, $wait) = @ARGV;
    $mode = $mode eq "SH" ? LOCK_SH : LOCK_EX;
    open(my $lock, "<&=", $fd) or die "signing_lock: $!\n";
    exit 0 if flock($lock, $mode | LOCK_NB);
    print STDERR "waiting up to $wait s for $what\n";
    $SIG{ALRM} = sub { print STDERR "gave up waiting for $what; nothing built\n"; exit 75 };
    alarm $wait;
    flock($lock, $mode) or die "signing_lock: $!\n";
  ' "$1" "$2" "$3" "${BUG_KIT_SIGNING_WAIT:-3600}"
}

# signing_lock_inherited <file>: this process or one that started it has <file> open. A recipe that wraps the guard in
# `lockf xcode-signing.lock`, and ota-build.sh, hold theirs already; waiting for it again would never end.
signing_lock_inherited() {
  local holders pid=$$
  holders=" $(lsof -w -t -- "$1" 2>/dev/null | tr '\n' ' ') "
  while [ "${pid:-0}" -gt 1 ]; do
    case "$holders" in *" $pid "*) return 0 ;; esac
    pid=$(ps -o ppid= -p "$pid" | tr -d ' ')
  done
  return 1
}

# signing_locks_take <1 when the build would use the Apple ID, else 0>: on descriptors 6 and 7, for this process to close.
# BUGKIT_SIGN_ALONE=1 asks for a turn with no other signing build. Always xcode-signing.lock first, the order in which a
# recipe that wraps the guard takes them: the other order could leave two builds waiting for each other.
signing_locks_take() {
  local alone=${BUGKIT_SIGN_ALONE:-0} first=$SIGNING_LOCKS/xcode-signing.lock second=$SIGNING_LOCKS/signing-alone.lock
  mkdir -p "$SIGNING_LOCKS" || return 1
  # A build that must be alone takes this one too: an app's older recipe holds only this.
  if { [ "$1" = 1 ] || [ "$alone" != 0 ]; } && ! signing_lock_inherited "$first"; then
    exec 6<>"$first" || return 1
    signing_lock 6 EX "the signing lock (a build without the key, or one that adds a device or a capability)" || return $?
  fi
  signing_lock_inherited "$second" && return 0
  exec 7<>"$second" || return 1
  if [ "$alone" != 0 ]; then
    signing_lock 7 EX "the signing builds now running, to sign alone"
  else
    signing_lock 7 SH "a build that adds a device or a capability"
  fi
}
