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
