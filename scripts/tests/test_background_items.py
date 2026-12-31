"""Igor, 2026-12-31: "I never wanted to say UV. I wanted to say what the thing actually is." Each job that BugKit keeps
running in the background is installed under a name that says what it is, and still runs its real command.

uv run --with typer --with pytest pytest scripts/tests/test_background_items.py
"""

import getpass
import json
import os
import shutil
import subprocess
import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parent))
from background_items import BackgroundItems  # noqa: E402

ROOT = Path(__file__).resolve().parents[2]
pytestmark = pytest.mark.skipif(sys.platform != "darwin", reason="background items are a Mac's")


class Mac:
    """A scratch home with BugKit's main checkout in it, as on a real Mac."""

    def __init__(self, home: Path) -> None:
        self.home, self.kit = home, home / "gits/bug-kit"
        (self.kit / ".git").mkdir(parents=True)
        for folder in ("scripts", "listener"):
            shutil.copytree(ROOT / folder, self.kit / folder, ignore=shutil.ignore_patterns("tests", "__pycache__"))
        self.items = BackgroundItems(home)
        (home / "bin").mkdir()
        (home / "bin/larry").write_text("#!/bin/bash\n")
        (home / "bin/larry").chmod(0o755)
        self.app = home / "gits/example-app"
        self.app.mkdir()
        self.settings = home / ".config/bug-kit"
        self.settings.mkdir(parents=True)

    def run(self, *command, **kw):
        env = {**os.environ, "HOME": str(self.home), "PATH": f"{self.home}/bin:{os.environ['PATH']}"}
        return subprocess.run([str(part) for part in command], env=env, capture_output=True, text=True, timeout=60, **kw)

    def watcher(self, *args):
        return self.run("/bin/bash", self.kit / "scripts/ota-watch.sh", *args, cwd=self.home / "gits")

    def listener(self, *args):
        return self.run(sys.executable, self.kit / "listener/bug-listener", *args, cwd=self.settings)


@pytest.fixture
def mac(tmp_path):
    return Mac(tmp_path.resolve())


def test_the_build_watcher_is_installed_by_name_with_what_it_was_given(mac):
    out = mac.watcher("install", "--thread", "builds", "--send-thread", "packages", "example-app")
    assert out.returncode == 0, out.stderr
    assert mac.items.names() == ["App Build Watcher"]
    job = mac.items.job("App Build Watcher")
    assert job["Label"] == f"com.{getpass.getuser()}.ota-watch.bugkit"
    command = job["ProgramArguments"]
    start = command.index(str(mac.kit / "scripts/ota-watch.sh"))
    assert command[start + 1:] == ["--thread", "builds", "--send-thread", "packages", str(mac.app)]
    assert job["KeepAlive"] and job["RunAtLoad"]
    assert Path(job["StandardOutPath"]).parent.is_dir()  # launchd makes the file, not its folder

    # What stands before the watcher starts it, with or without the settings file.
    assert mac.run(*command[:start], "/bin/echo", "it", "runs").stdout == "it runs\n"
    (mac.settings / "ota-watch.env").write_text("OTA_WATCH_QUIET=900\n")
    assert "OTA_WATCH_QUIET=900" in mac.run(*command[:start], "/usr/bin/env").stdout.splitlines()

    assert mac.watcher("uninstall").returncode == 0
    assert mac.items.removed() == [job["Label"]]


def test_the_bug_listener_is_installed_by_name_with_its_own_settings(mac):
    (mac.settings / "apps.listener.json").write_text(json.dumps({"apps": [
        {"name": "example", "bundle": "com.example.app", "repo": str(mac.app), "tracker": {"kind": "none"}}]}))
    out = mac.listener("--config", "apps.listener.json", "install", "--interval", "60")
    assert out.returncode == 0, out.stdout + out.stderr
    assert mac.items.names() == ["BugKit Bug Listener"]
    job = mac.items.job("BugKit Bug Listener")
    assert job["Label"] == f"com.{getpass.getuser()}.bug-listener"
    assert job["ProgramArguments"] == [str(mac.kit / "listener/bug-listener"), "--config",
                                       str(mac.settings / "apps.listener.json"), "--interval", "60"]
    assert job["KeepAlive"] and job["RunAtLoad"]
    assert Path(job["StandardOutPath"]).parent.is_dir()

    assert mac.listener("uninstall").returncode == 0
    assert mac.items.removed() == [job["Label"]]


def test_a_job_that_could_not_run_is_not_installed(mac):
    """An installed job starts again at each login, so what it needs has to be there for good."""
    assert mac.watcher("install", "no-such-app").returncode == 64
    assert mac.watcher("install", "--once", "example-app").returncode == 64
    assert mac.listener("--config", "no-such-file.json", "install").returncode == 2
    (mac.settings / "apps.json").write_text('{"apps": []}')
    (mac.kit / ".git").rmdir()
    (mac.kit / ".git").write_text("gitdir: elsewhere\n")  # a worktree, which may go away
    assert mac.watcher("install", "example-app").returncode == 64
    assert mac.listener("install").returncode == 2
    assert mac.items.names() == []


def test_without_the_tool_the_installer_says_what_is_missing(mac):
    shutil.rmtree(mac.home / ".claude")
    out = mac.watcher("install", "example-app")
    assert out.returncode == 69 and "chop-conventions" in out.stderr
    assert "installed" not in out.stdout
