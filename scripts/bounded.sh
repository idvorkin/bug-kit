#!/usr/bin/env bash
# Run one command with a time limit (bug-44r). For device, simulator and package calls made while a Mac-wide lock is
# held (signing, build, the simulator gate): one stalled call must not hold every other lane's lock for good.
#
#   scripts/bounded.sh [--tty] <seconds> <what> -- <command…>
#
# The command runs in its own process group, so a launcher's child (xcrun's devicectl or simctl) goes with it. At the
# limit the group gets TERM, then KILL 3 s later, and this exits 124 after "<what> did not finish within <s> s" on
# stderr. Otherwise it exits with the command's status. INT, TERM and HUP sent here reach the command's group too.
# --tty is for a command a person may have to answer (ota-build's --before): when stdin is a terminal, the command
# stays in the caller's group, so it can read a prompt and Ctrl-C reaches it, and only the command itself is stopped at
# the limit, not what it started. Without a terminal on stdin --tty changes nothing. The same `perl alarm` idea as
# pull-reports.sh's reader, with the group added.
set -uo pipefail
tty=0
if [ "${1:-}" = --tty ]; then tty=1; shift; fi
secs=${1:-} what=${2:-}
[[ "$secs" =~ ^[1-9][0-9]*$ ]] && [ -n "$what" ] && [ "${3:-}" = -- ] && [ $# -gt 3 ] || {
  echo "usage: bounded.sh [--tty] <seconds> <what> -- <command…>" >&2; exit 2; }
shift 3
exec perl -e '
  use POSIX ();
  my ($tty, $secs, $what) = (shift, shift, shift);
  my $own = !($tty && -t STDIN);
  my $pid = fork;
  die "bounded: fork: $!\n" unless defined $pid;
  if (!$pid) { setpgrp(0, 0) if $own; exec { $ARGV[0] } @ARGV or die "bounded: $ARGV[0]: $!\n"; }
  setpgrp($pid, $pid) if $own;  # also from here, so a signal sent before the child ran still finds its group
  my $target = $own ? -$pid : $pid;
  for my $sig (qw(INT TERM HUP)) { $SIG{$sig} = sub { kill $sig => $target; }; }
  $SIG{ALRM} = sub {
    kill TERM => $target;
    my $gone;
    for (1 .. 30) { last if $gone = waitpid($pid, POSIX::WNOHANG()) > 0; select(undef, undef, undef, 0.1); }
    kill KILL => $target if $own || !$gone;
    print STDERR "$what did not finish within $secs s; stopped it so the lock it was holding is let go\n";
    exit 124;
  };
  alarm $secs;
  while (1) {
    my $done = waitpid($pid, 0);
    last if $done == $pid;
    next if $done == -1 && $!{EINTR};
    die "bounded: wait: $!\n";
  }
  exit($? & 127 ? 128 + ($? & 127) : $? >> 8);
' "$tty" "$secs" "$what" "$@"
