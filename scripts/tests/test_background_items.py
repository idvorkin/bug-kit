"""Igor, 2026-12-31: "I never wanted to say UV. I wanted to say what the thing actually is." Each job that BugKit keeps
running in the background is installed under a name that says what it is, and still runs its real command.

uv run --with typer --with pytest pytest scripts/tests/test_background_items.py
"""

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
        larry = home / ".local/bin/larry"
        larry.parent.mkdir(parents=True)
        larry.write_text('#!/bin/bash\necho "$0"\n')
        larry.chmod(0o755)
        self.app = home / "gits/example-app"
        self.app.mkdir()
        self.settings = home / ".config/bug-kit"
        self.settings.mkdir(parents=True)

    def run(self, *command, env=None, **kw):
        if env is None:
            env = {**os.environ, "HOME": str(self.home), "LOGNAME": "stale-account",
                   "PATH": f"{self.home}/bin:{os.environ['PATH']}", "BUG_KIT_CONFIG": str(self.settings / "apps.json")}
        return subprocess.run([str(part) for part in command], env=env, capture_output=True, text=True, timeout=60, **kw)

    def watcher(self, *args):
        return self.run("/bin/bash", self.kit / "scripts/ota-watch.sh", *args, cwd=self.home / "gits")

    def listener(self, *args):
        return self.run(sys.executable, self.kit / "listener/bug-listener", *args, cwd=self.settings)


@pytest.fixture
def mac(tmp_path):
    return Mac(tmp_path.resolve())


def test_the_build_watcher_is_installed_by_name_with_what_it_was_given(mac):
    state = str(mac.home / "Build State")
    out = mac.run("env", f"OTA_WATCH_STATE={state}", "OTA_WATCH_POLL=90", "/bin/bash", mac.kit / "scripts/ota-watch.sh",
                  "install", "--thread", "builds", "--send-thread", "packages", "example-app", cwd=mac.home / "gits")
    assert out.returncode == 0, out.stderr
    assert mac.items.names() == ["App Build Watcher"]
    job = mac.items.job("App Build Watcher")
    assert job["Label"] == f"com.{subprocess.check_output(['id', '-un'], text=True).strip()}.ota-watch.bugkit"
    assert job["ProgramArguments"] == [str(mac.kit / "scripts/ota-watch.sh"), "--thread", "builds",
                                       "--send-thread", "packages", str(mac.app)]
    assert job["KeepAlive"] and job["RunAtLoad"]
    assert "ProcessType" not in job  # Background would starve its builds and rounds on a busy Mac
    assert Path(job["StandardOutPath"]).parent.is_dir()  # launchd makes the file, not its folder

    # Only the launch environment is available when the watcher starts again.
    env = {"HOME": str(mac.home), **job["EnvironmentVariables"]}
    assert env["OTA_WATCH_STATE"] == state and env["OTA_WATCH_POLL"] == "90"
    assert mac.run("larry", env=env).stdout == f"{mac.home}/.local/bin/larry\n"

    assert mac.watcher("uninstall").returncode == 0
    assert mac.items.removed() == [job["Label"]]


def test_the_bug_listener_is_installed_by_name_with_its_own_settings(mac):
    (mac.settings / "apps.listener.json").write_text(json.dumps({"apps": [
        {"name": "example", "bundle": "com.example.app", "repo": str(mac.app), "tracker": {"kind": "none"}}]}))
    out = mac.listener("--config", "apps.listener.json", "install", "--interval", "60")
    assert out.returncode == 0, out.stdout + out.stderr
    assert mac.items.names() == ["BugKit Bug Listener"]
    job = mac.items.job("BugKit Bug Listener")
    assert job["Label"] == f"com.{subprocess.check_output(['id', '-un'], text=True).strip()}.bug-listener"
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
    (mac.settings / "apps.json").write_text('{"apps": [{"name": "example", "bundle": "com.example.app"}]}')
    for flag in ("--once", "--dry-run", "--backfill"):
        for command in ("install", "uninstall"):
            out = mac.listener(flag, command)
            assert out.returncode == 2 and "poll" in out.stdout, out
    assert not any(mac.items.kept.iterdir())
    (mac.kit / ".git").rmdir()
    (mac.kit / ".git").write_text("gitdir: elsewhere\n")  # a worktree, which may go away
    assert mac.watcher("install", "example-app").returncode == 64
    assert mac.listener("install").returncode == 2
    assert mac.items.names() == []


def test_without_the_tool_each_installer_leaves_the_home_alone(mac):
    """The missing skill must stop preparation, including rebuilding an already scheduled helper."""
    shutil.rmtree(mac.home / ".claude")
    (mac.settings / "apps.json").write_text(json.dumps({"cockpit": "https://example.org", "apps": [
        {"name": "example", "bundle": "com.example.app", "auto_install": True}]}))
    helper = mac.home / "Library/Application Support/BugKit Mac updates/bugkit-mac-update"
    helper.parent.mkdir(parents=True)
    helper.write_bytes(b"old helper")
    shutil.copytree(ROOT / "Tools/mac-update", mac.kit / "Tools/mac-update")
    (mac.kit / "Sources/BugKit").mkdir(parents=True)
    shutil.copy(ROOT / "Sources/BugKit/MacUpdateShared.swift", mac.kit / "Sources/BugKit")
    for name, body in {"lockf": 'shift 4; exec "$@"', "codesign": "exit 0",
                       "xcrun": 'for a; do last=$a; done; echo built >"$last"'}.items():
        stub = mac.home / "bin" / name
        stub.write_text(f"#!/bin/bash\n{body}\n")
        stub.chmod(0o755)

    scripts = mac.kit / "scripts"
    before = set(mac.home.rglob("*"))
    for command, code in [
        (("/bin/bash", scripts / "ota-watch.sh", "install", mac.app), 69),
        ((sys.executable, mac.kit / "listener/bug-listener", "install"), 69),
        (("/bin/bash", scripts / "mac-update.sh", "schedule"), 69),
        ((sys.executable, scripts / "bugkit-device-update.py", "schedule"), 74),
    ]:
        out = mac.run(*command)
        assert out.returncode == code and "chop-conventions" in out.stderr, out
        assert "installed" not in out.stdout
        assert set(mac.home.rglob("*")) == before
        assert helper.read_bytes() == b"old helper"
