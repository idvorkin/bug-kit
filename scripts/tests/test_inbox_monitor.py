"""inbox-monitor.sh under /bin/bash: the listener's filed lines for one app (or all), replay after a re-arm, and the
listener's health as lines."""

import json
import os
import subprocess
import time
from datetime import datetime, timedelta, timezone
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / "inbox-monitor.sh"


def status(state: Path, age_s: int, error=None):
    t = (datetime.now(timezone.utc) - timedelta(seconds=age_s)).strftime("%Y-%m-%dT%H:%M:%S.000Z")
    state.mkdir(parents=True, exist_ok=True)
    (state / "status.json").write_text(json.dumps({"last_poll_started": t, "poll_seconds": 300, "last_error": error}))


def filed(state: Path, app: str, note: str):
    with open(state / "inbox.jsonl", "a") as f:
        f.write(json.dumps({"app": app, "kind": "report", "device": "phone", "ref": "https://x/1", "note": note}) + "\n")


def watch(state: Path, *args: str, seconds: float = 2.5) -> list[str]:
    p = subprocess.Popen(["/bin/bash", str(SCRIPT), *args], stdout=subprocess.PIPE, text=True,
                         env={**os.environ, "BUGS_STATE": str(state), "BUGS_EVERY": "1"})
    time.sleep(seconds)
    p.terminate()
    out, _ = p.communicate(timeout=10)
    return out.splitlines()


def test_prints_only_its_apps_lines_and_replays_after_a_rearm(tmp_path):
    state = tmp_path / "bugs"
    status(state, 10)
    filed(state, "demo", "before")  # no marker yet: starts at the end, so this one is not printed
    p = subprocess.Popen(["/bin/bash", str(SCRIPT), "demo"], stdout=subprocess.PIPE, text=True,
                         env={**os.environ, "BUGS_STATE": str(state), "BUGS_EVERY": "1"})
    time.sleep(1)
    filed(state, "other", "not mine")
    filed(state, "demo", "line\nbreak")
    time.sleep(1.5)
    p.terminate()
    lines = p.communicate(timeout=10)[0].splitlines()
    assert lines == ["filed report phone https://x/1 line break"]
    filed(state, "demo", "while away")
    assert "filed report phone https://x/1 while away" in watch(state, "demo")


def test_with_no_app_every_apps_line_names_its_app(tmp_path):
    state = tmp_path / "bugs"
    status(state, 10)
    (state / "monitor-all.lines").write_text("0")
    filed(state, "a", "one")
    filed(state, "b", "two")
    assert [x for x in watch(state) if x.startswith("filed")] == [
        "filed a report phone https://x/1 one", "filed b report phone https://x/1 two"]


def test_a_stale_failing_or_missing_listener_is_a_line(tmp_path):
    state = tmp_path / "bugs"
    status(state, 3600)
    assert any(x.startswith("listener_stale") for x in watch(state, "demo"))
    status(state, 10, error="devicectl failed")
    assert "listener_error devicectl failed" in watch(state, "demo")
    assert any(x.startswith("listener_missing") for x in watch(tmp_path / "empty", "demo"))
