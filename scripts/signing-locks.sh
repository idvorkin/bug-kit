#!/usr/bin/env bash
# Sourced, never run: the Mac-wide signing locks, for signing-guard.sh and ota-build.sh.
#   xcode-signing.lock   held by a build that would use Xcode's Apple ID, one at a time, and by one that must sign alone
#   signing-alone.lock   shared by every signing build, held alone by one that adds a device or a capability
#   signing-gate.lock    held by a build that waits to sign alone; every other one passes through it first
# (docs/ops/deploying.md, "Which lock a build takes")
SIGNING_LOCKS=$HOME/tmp/agent/locks

# signing_lock <fd> <SH|EX> <what it waits for> [<file>]: lock the file open as <fd> until the caller closes it or ends.
# 75 when it stayed busy for BUG_KIT_SIGNING_WAIT seconds (3600). perl, because lockf(1) takes no shared lock.
# A lock the caller, or a process that started it, holds already counts as taken: a recipe that wraps the guard in
# `lockf xcode-signing.lock`, and ota-build.sh, hold theirs, and waiting for it again would never end. That is asked only
# once the lock is busy, since ps and lsof take seconds on a busy Mac. With <file>, it is that lock the caller may hold.
signing_lock() {
  perl -MFcntl=:flock -e '
    my ($fd, $mode, $what, $wait, $file) = @ARGV;
    $mode = $mode eq "SH" ? LOCK_SH : LOCK_EX;
    open(my $lock, "<&=", $fd) or die "signing_lock: $!\n";
    exit 0 if flock($lock, $mode | LOCK_NB);
    my %parent = map { split } `ps -axo pid=,ppid=`;
    my $caller = getppid;
    my @line;
    for (my $pid = $caller; $pid && $pid > 1; $pid = $parent{$pid}) { push @line, $pid; }
    # By device and inode, with -b: asked for a path, lsof looks at every mounted volume, and a slow network one holds it up.
    my ($dev, $inode) = stat($file // $lock);
    open(my $open, "-|", "lsof", "-nPwb", "-p", join(",", @line), "-F", "pfDi") or die "signing_lock: $!\n";
    my ($pid, $its_fd, $its_dev) = (0, "", 0);
    while (<$open>) {
      if (/^p(\d+)/) { $pid = $1; }
      elsif (/^f(.*)/) { ($its_fd, $its_dev) = ($1, 0); }
      elsif (/^D(.*)/) { $its_dev = hex $1; }
      # The caller has the file open as <fd> only to ask for this lock.
      elsif (/^i(\d+)/) { exit 0 if $1 == $inode && $its_dev == $dev && !($pid == $caller && $its_fd eq $fd); }
    }
    print STDERR "waiting up to $wait s for $what\n";
    # Asks again each second: an alarm that comes just before a blocking flock starts would be lost, and it never ends.
    for (1 .. $wait) { sleep 1; exit 0 if flock($lock, $mode | LOCK_NB); }
    print STDERR "gave up waiting for $what; nothing built\n";
    exit 75;
  ' "$1" "$2" "$3" "${BUG_KIT_SIGNING_WAIT:-3600}" ${4+"$4"}
}

# signing_locks_take <1 when the build would use the Apple ID, else 0>: on descriptors 6 and 7, for this process to close
# (8 only while it waits).
# BUGKIT_SIGN_ALONE=1 asks for a turn with no other signing build. Always xcode-signing.lock first, the order in which a
# recipe that wraps the guard takes them: the other order could leave two builds waiting for each other.
signing_locks_take() {
  local alone=${BUGKIT_SIGN_ALONE:-0} first=$SIGNING_LOCKS/xcode-signing.lock second=$SIGNING_LOCKS/signing-alone.lock
  local mode=SH what="a build that adds a device or a capability" status
  mkdir -p "$SIGNING_LOCKS" || return 1
  # A build that must be alone takes this one too: an app's older recipe holds only this.
  if [ "$1" = 1 ] || [ "$alone" != 0 ]; then
    exec 6<>"$first" || return 1
    signing_lock 6 EX "the signing lock (a build without the key, or one that adds a device or a capability)" || return $?
  fi
  [ "$alone" = 0 ] || { mode=EX what="the signing builds now running, to sign alone"; }
  exec 8<>"$SIGNING_LOCKS/signing-gate.lock" || return 1
  signing_lock 8 "$mode" "$what" "$second"
  status=$?
  [ "$status" = 0 ] || { exec 8>&-; return "$status"; }
  [ "$mode" = EX ] || exec 8>&-
  exec 7<>"$second" || { exec 8>&-; return 1; }
  signing_lock 7 "$mode" "$what"
  status=$?
  exec 8>&-
  return "$status"
}
