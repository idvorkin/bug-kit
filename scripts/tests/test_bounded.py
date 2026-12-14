"""bounded.sh: a time limit on one command, for calls made while a Mac-wide lock is held (bug-44r)."""

import os
from pathlib import Path
import subprocess
import time

SCRIPT = Path(__file__).resolve().parents[2] / "scripts" / "bounded.sh"


def bounded(*args):
    return subprocess.run(["/bin/bash", str(SCRIPT), *args], capture_output=True, text=True, timeout=30)


def test_a_command_that_finishes_keeps_its_status_and_output():
    out = bounded("5", "echoing", "--", "sh", "-c", "echo hi; exit 3")
    assert out.returncode == 3 and out.stdout == "hi\n" and out.stderr == ""


def test_a_hang_stops_at_the_limit_with_124_and_says_what_it_was():
    t0 = time.monotonic()
    out = bounded("1", "installing on iphone", "--", "sleep", "20")
    assert out.returncode == 124
    assert time.monotonic() - t0 < 10
    assert "installing on iphone did not finish within 1 s" in out.stderr


def test_the_whole_process_group_goes_not_only_the_first_process(tmp_path):
    # xcrun starts the real tool as its child: stopping xcrun alone would leave the tool holding the device.
    pidfile = tmp_path / "child"
    out = bounded("1", "a tool behind a launcher", "--", "sh", "-c", f"sleep 20 & echo $! >{pidfile}; wait")
    assert out.returncode == 124
    child = int(pidfile.read_text())
    for _ in range(50):
        try:
            os.kill(child, 0)
        except ProcessLookupError:
            break
        time.sleep(0.1)
    else:
        raise AssertionError("the child outlived the limit")


def test_a_bad_limit_is_a_usage_error():
    assert bounded("soon", "x", "--", "true").returncode == 2


def bounded_on_a_terminal(*args):
    # A person at a terminal: stdin is a tty.
    primary, secondary = os.openpty()
    try:
        return subprocess.run(["/bin/bash", str(SCRIPT), *args], stdin=secondary, capture_output=True, text=True,
                              timeout=30)
    finally:
        os.close(primary)
        os.close(secondary)


def test_on_a_terminal_without_tty_the_whole_process_group_still_goes(tmp_path):
    pidfile = tmp_path / "child"
    out = bounded_on_a_terminal("1", "a tool behind a launcher", "--", "sh", "-c",
                                f"sleep 20 & echo $! >{pidfile}; wait")
    assert out.returncode == 124
    child = int(pidfile.read_text())
    for _ in range(50):
        try:
            os.kill(child, 0)
        except ProcessLookupError:
            break
        time.sleep(0.1)
    else:
        raise AssertionError("the child outlived the limit")


def test_tty_without_a_terminal_still_gives_the_command_its_own_process_group():
    out = bounded("--tty", "5", "a group", "--", "sh", "-c", "ps -o pgid= -p $$")
    assert out.returncode == 0, out.stderr
    assert int(out.stdout) != os.getpgrp()


def test_tty_on_a_terminal_keeps_the_command_in_the_callers_process_group_so_it_can_prompt():
    out = bounded_on_a_terminal("--tty", "5", "a prompt", "--", "sh", "-c", "ps -o pgid= -p $$")
    assert out.returncode == 0, out.stderr
    assert int(out.stdout) == os.getpgrp()


def test_tty_on_a_terminal_a_hang_still_stops_at_the_limit_with_124():
    t0 = time.monotonic()
    out = bounded_on_a_terminal("--tty", "1", "a prompt nobody answered", "--", "sleep", "20")
    assert out.returncode == 124
    assert time.monotonic() - t0 < 10
    assert "a prompt nobody answered did not finish within 1 s" in out.stderr
