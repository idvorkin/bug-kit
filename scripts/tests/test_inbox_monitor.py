"""Exercise the listener's inbox and status protocols through inbox-monitor.sh under /bin/bash."""

import fcntl
import json
import os
import pty
import select
import signal
import subprocess
import sys
import termios
import time
from contextlib import contextmanager
from datetime import datetime, timedelta, timezone
from pathlib import Path

import pytest

SCRIPT = Path(__file__).resolve().parents[1] / "inbox-monitor.sh"


def ago(seconds: int) -> str:
    return (datetime.now(timezone.utc) - timedelta(seconds=seconds)).isoformat(timespec="milliseconds").replace(
        "+00:00", "Z"
    )


def status(state: Path, age_s: int = 0, **fields):
    t = ago(age_s)
    state.mkdir(parents=True, exist_ok=True)
    data = {"last_poll_started": t, "last_poll_completed": t, "last_successful_poll": t, "last_error": None,
            "poll_seconds": 300, "summary": {"errors": 0, "reachable": 1}, **fields}
    next_status = state / "next-status.json"
    next_status.write_text(json.dumps(data))
    next_status.replace(state / "status.json")


def append(state: Path, record: dict):
    with (state / "inbox.jsonl").open("a") as f:
        f.write(json.dumps(record) + "\n")


def filed(state: Path, app: str, note: str, kind: str = "report"):
    append(state, {"app": app, "key": note, "kind": kind, "device": "phone", "ref": "https://x/1", "note": note})


@contextmanager
def watch(state: Path, *args: str, stdout=subprocess.PIPE, **overrides):
    env = {**os.environ, "BUGS_STATE": str(state), "BUGS_EVERY": "", **overrides}
    p = subprocess.Popen(["/bin/bash", str(SCRIPT), *args], stdout=stdout, text=True, env=env)
    try:
        yield p
    finally:
        if p.poll() is None:
            p.terminate()
        if p.stdout is not None:
            p.stdout.close()
        p.wait(timeout=5)


def read_line(p) -> str:
    assert select.select([p.stdout], [], [], 5)[0], "monitor did not emit a line"
    return p.stdout.readline().rstrip("\n")


def wait_for(path: Path):
    deadline = time.monotonic() + 5
    while not path.is_file():
        assert time.monotonic() < deadline, f"{path.name} never appeared"
        time.sleep(0.025)


def wait_for_contents(path: Path, expected: str):
    deadline = time.monotonic() + 5
    while time.monotonic() < deadline:
        # A checkpoint's second line holds hashes; its first is the count.
        if path.is_file() and path.read_text().split("\n")[0].strip() == expected:
            return
        time.sleep(0.025)
    pytest.fail(f"{path.name} never reached {expected}")


def stop(p) -> list[str]:
    p.terminate()
    out, _ = p.communicate(timeout=5)
    assert p.returncode == 0
    return out.splitlines()


def test_quiet_watches_replay_independently_for_named_all_and_every_app(tmp_path):
    state = tmp_path
    status(state)
    filed(state, "all", "before")

    with watch(state) as p:
        wait_for_contents(state / "monitor.lines", "1")
        assert stop(p) == []

    filed(state, "all", "before named watch")
    with watch(state, "all") as p:
        wait_for_contents(state / "monitor-all.lines", "2")
        assert stop(p) == []

    append(state, {"app": "all", "kind": "usage", "sessions": 3})
    filed(state, "other", "other app")
    filed(state, "all", "line\nbreak", kind="crash")

    with watch(state, "all") as p:
        wait_for_contents(state / "monitor-all.lines", "5")
        assert stop(p) == ["filed crash phone https://x/1 line break"]

    with watch(state) as p:
        wait_for_contents(state / "monitor.lines", "5")
        assert stop(p) == [
            "filed all report phone https://x/1 before named watch",
            "filed other report phone https://x/1 other app",
            "filed all crash phone https://x/1 line break",
        ]


def test_live_lines_arrive_while_watching_and_a_junk_line_is_skipped(tmp_path):
    status(tmp_path)
    with watch(tmp_path, "demo") as p:
        wait_for_contents(tmp_path / "monitor-demo.lines", "0")
        filed(tmp_path, "other", "not mine")
        with (tmp_path / "inbox.jsonl").open("a") as f:
            f.write('{"app": "demo", "key"\n')
        append(tmp_path, {"app": "demo", "key": "k", "kind": "report", "note": 42})
        filed(tmp_path, "demo", "live")
        assert read_line(p) == "filed report phone https://x/1 live"
        wait_for_contents(tmp_path / "monitor-demo.lines", "4")
        assert stop(p) == []


def test_failed_output_keeps_the_record_for_replay(tmp_path):
    state = tmp_path
    status(state)
    with watch(state, "demo") as p:
        wait_for_contents(state / "monitor-demo.lines", "0")
        assert stop(p) == []

    filed(state, "demo", "retry me")
    read_fd, write_fd = os.pipe()
    os.close(read_fd)
    with os.fdopen(write_fd, "w") as broken_stdout:
        with watch(state, "demo", stdout=broken_stdout) as p:
            assert p.wait(timeout=5) != 0

    with watch(state, "demo") as p:
        wait_for_contents(state / "monitor-demo.lines", "1")
        assert stop(p) == ["filed report phone https://x/1 retry me"]


def test_retry_does_not_announce_recovery_until_a_poll_succeeds(tmp_path):
    prior_success = ago(3700)
    status(tmp_path, last_poll_completed=ago(3600), last_successful_poll=prior_success,
           last_error="devicectl failed")
    with watch(tmp_path, "demo", BUGS_EVERY="1") as p:
        assert read_line(p) == "listener_error devicectl failed"
        status(tmp_path, last_poll_completed=ago(3600), last_successful_poll=prior_success, in_progress=True)
        assert not select.select([p.stdout], [], [], 1.5)[0]

        status(tmp_path)
        assert read_line(p) == "listener_ok"
        status(tmp_path, last_successful_poll=prior_success, summary={"errors": 1, "reachable": 1})
        assert read_line(p) == "listener_error last completed poll recorded 1 error(s)"
        status(tmp_path, last_successful_poll=prior_success, summary={"errors": 1, "reachable": 1}, in_progress=True)
        assert not select.select([p.stdout], [], [], 1.5)[0]


@pytest.mark.parametrize(("fields", "expected"), [
    (None, "missing"),
    ({"last_poll_started": ago(3600), "last_poll_completed": ago(3600)}, "stale"),
    ({"last_poll_started": "oops"}, "stale"),
    ({"last_poll_completed": {}}, "stale"),
    ({"last_error": 42}, "missing"),
    ({"last_poll_completed": None, "last_successful_poll": None}, "missing"),
])
def test_reports_missing_stale_and_invalid_status(tmp_path, fields, expected):
    if fields is not None:
        status(tmp_path, **fields)
    with watch(tmp_path, "demo") as p:
        assert read_line(p).startswith(f"listener_{expected} ")


def test_an_away_phone_is_quiet_and_counts_as_recovery(tmp_path):
    away = {"last_successful_poll": ago(3600), "summary": {"errors": 0, "reachable": 0}}
    status(tmp_path, **away)
    with watch(tmp_path, "demo", BUGS_EVERY="1") as p:
        assert not select.select([p.stdout], [], [], 1.5)[0]
        status(tmp_path, **away, in_progress=True)
        assert not select.select([p.stdout], [], [], 1.5)[0]
        status(tmp_path, **{**away, "last_error": "devicectl failed"})
        assert read_line(p) == "listener_error devicectl failed"
        status(tmp_path, **away)
        assert read_line(p) == "listener_ok"


def test_invalid_interval_uses_default_and_shutdown_stops_sleep(tmp_path):
    status(tmp_path, age_s=1200, poll_seconds="oops")
    sleep = tmp_path / "sleep"
    slept = tmp_path / "slept"
    sleep.write_text('#!/bin/bash\n' f'printf "%s\\n" "$1" > "{slept}"\n' 'exec /bin/sleep "$1"\n')
    sleep.chmod(0o755)

    with watch(tmp_path, PATH=f"{tmp_path}:{os.environ['PATH']}") as p:
        assert "since the last poll activity (every 300s)" in read_line(p)
        wait_for_contents(slept, "300")
        assert stop(p) == []


def test_a_helper_that_ignores_term_does_not_hang_shutdown(tmp_path):
    # bug-kit #165: shutdown is bounded, and what ignores TERM gets KILL.
    status(tmp_path)
    helper = tmp_path / "python3"
    started = tmp_path / "started"
    helper.write_text(f"#!/bin/bash\ntrap '' TERM\necho $$ > \"{started}.new\"\nmv \"{started}.new\" \"{started}\"\n"
                    f'exec "{sys.executable}" "$@"\n')
    helper.chmod(0o755)
    with watch(tmp_path, "demo", PATH=f"{tmp_path}:{os.environ['PATH']}") as p:
        wait_for(started)
        pid = int(started.read_text())
        try:
            assert stop(p) == []
            with pytest.raises(ProcessLookupError):
                os.kill(pid, 0)
        finally:
            try:
                os.kill(pid, 9)
            except ProcessLookupError:
                pass


def test_ctrl_c_in_a_terminal_stops_the_monitor_and_its_helpers(tmp_path):
    status(tmp_path)
    helper = tmp_path / "python3"
    started = tmp_path / "started"
    helper.write_text(f"#!/bin/bash\necho $$ > \"{started}.new\"\nmv \"{started}.new\" \"{started}\"\n"
                    f'exec "{sys.executable}" "$@"\n')
    helper.chmod(0o755)
    env = {**os.environ, "BUGS_STATE": str(tmp_path), "BUGS_EVERY": "",
           "PATH": f"{tmp_path}:{os.environ['PATH']}"}
    master, slave = pty.openpty()
    modes = termios.tcgetattr(slave)
    modes[3] &= ~termios.ECHO
    termios.tcsetattr(slave, termios.TCSANOW, modes)
    p = subprocess.Popen(["/bin/bash", str(SCRIPT), "demo"], stdin=slave, stdout=subprocess.PIPE, stderr=slave,
                         text=True, env=env, start_new_session=True,
                         preexec_fn=lambda: fcntl.ioctl(2, termios.TIOCSCTTY, 0))
    os.close(slave)
    try:
        wait_for(started)
        pid = int(started.read_text())
        time.sleep(1)
        os.write(master, b"\x03")
        out, _ = p.communicate(timeout=5)
        assert p.returncode == 0
        assert out == ""
        with pytest.raises(ProcessLookupError):
            os.killpg(pid, 0)
    finally:
        if p.poll() is None:
            p.send_signal(signal.SIGTERM)
            p.wait(timeout=5)
        p.stdout.close()
        os.close(master)


def line(note: str) -> str:
    return json.dumps({"app": "demo", "key": note, "kind": "report", "device": "phone", "ref": "https://x/1",
                       "note": note}) + "\n"


def lines(*notes: str) -> str:
    return "".join(line(note) for note in notes)


def shown(note: str) -> str:
    return f"filed report phone https://x/1 {note}"


def count_is(state: Path, expected: int):
    mark = state / "monitor-demo.lines"
    deadline = time.monotonic() + 5
    while time.monotonic() < deadline:
        if mark.is_file() and mark.read_text().split("\n")[0] == str(expected):
            return
        time.sleep(0.025)
    pytest.fail(f"checkpoint is {mark.read_text().split()[:1]}, not {expected}")


def read_up_to(state: Path, *notes: str):
    """A monitor that has shown these notes and stopped."""
    status(state)
    with watch(state, "demo") as p:
        count_is(state, 0)
        for note in notes:
            filed(state, "demo", note)
        assert [read_line(p) for _ in notes] == [shown(note) for note in notes]
        count_is(state, len(notes))
        assert stop(p) == []


@pytest.mark.parametrize("kept", [("new",), ("a", "new"), ("c", "new"), ("a", "b", "c", "new")])
def test_an_inbox_shortened_or_rewritten_while_not_watching_misses_and_repeats_nothing(tmp_path, kept):
    # bug-5mh case 1: the checkpoint said 3 lines, so a shorter inbox's line was never shown.
    read_up_to(tmp_path, "a", "b", "c")
    (tmp_path / "inbox.jsonl").write_text(lines(*kept))
    with watch(tmp_path, "demo") as p:
        assert read_line(p) == shown("new")
        count_is(tmp_path, len(kept))
        filed(tmp_path, "demo", "later")
        assert read_line(p) == shown("later")
        count_is(tmp_path, len(kept) + 1)
        assert stop(p) == []
    with watch(tmp_path, "demo") as p:
        count_is(tmp_path, len(kept) + 1)
        time.sleep(1)
        assert stop(p) == []


def test_an_older_checkpoint_past_the_end_starts_at_the_top(tmp_path):
    status(tmp_path)
    (tmp_path / "monitor-demo.lines").write_text("5\n")
    (tmp_path / "inbox.jsonl").write_text(lines("only"))
    with watch(tmp_path, "demo") as p:
        assert read_line(p) == shown("only")
        count_is(tmp_path, 1)
        assert stop(p) == []


@pytest.mark.parametrize("how", ["replaced", "cut in place"])
@pytest.mark.parametrize("kept", [("new",), ("a", "new"), ("c", "new"), ("x", "y", "z", "new")])
def test_an_inbox_changed_while_watching_misses_and_repeats_nothing(tmp_path, how, kept):
    # bug-5mh cases 2 and 3: a replaced inbox went quiet for good, one cut in place was shown again from the top.
    status(tmp_path)
    inbox = tmp_path / "inbox.jsonl"
    with watch(tmp_path, "demo") as p:
        count_is(tmp_path, 0)
        for note in ("a", "b", "c"):
            filed(tmp_path, "demo", note)
        assert [read_line(p) for _ in range(3)] == [shown("a"), shown("b"), shown("c")]
        if how == "replaced":
            (tmp_path / "next").write_text(lines(*kept))
            (tmp_path / "next").replace(inbox)
        else:
            inbox.write_text(lines(*kept))
        fresh = [note for note in kept if note not in ("a", "b", "c")]
        assert [read_line(p) for _ in fresh] == [shown(note) for note in fresh]
        count_is(tmp_path, len(kept))
        filed(tmp_path, "demo", "later")
        assert read_line(p) == shown("later")
        count_is(tmp_path, len(kept) + 1)
        assert stop(p) == []


def test_a_line_still_being_written_is_shown_once_when_it_is_whole(tmp_path):
    status(tmp_path)
    with watch(tmp_path, "demo") as p:
        count_is(tmp_path, 0)
        with (tmp_path / "inbox.jsonl").open("a") as f:
            f.write(line("half")[:20])
            f.flush()
            assert not select.select([p.stdout], [], [], 1.5)[0]
            f.write(line("half")[20:])
        assert read_line(p) == shown("half")
        assert stop(p) == []
