"""Story 038: ota-watch.sh publishes each app's main after its merges, in a worktree of its own.

uv run --with pytest pytest scripts/tests/test_ota_watch.py
"""

import os
import subprocess
import time
from pathlib import Path

SCRIPT = Path(__file__).resolve().parent.parent / "ota-watch.sh"


def git(repo: Path, *args: str) -> str:
    return subprocess.run(
        ["git", "-C", str(repo), "-c", "user.name=t", "-c", "user.email=test@localhost", *args],
        capture_output=True, text=True, check=True).stdout.strip()


def setup(tmp_path: Path):
    origin = tmp_path / "origin.git"
    subprocess.run(["git", "init", "-q", "--bare", "-b", "main", str(origin)], check=True)
    seed = tmp_path / "seed"
    subprocess.run(["git", "clone", "-q", str(origin), str(seed)], check=True, capture_output=True)
    git(seed, "checkout", "-q", "-b", "main")
    (seed / "justfile").write_text("ota:\n    echo built\n")
    git(seed, "add", "justfile")
    git(seed, "commit", "-q", "-m", "one")
    git(seed, "push", "-q", "origin", "main")
    app = tmp_path / "app"
    subprocess.run(["git", "clone", "-q", str(origin), str(app)], check=True, capture_output=True)
    (app / "local.txt").write_text("the person's work in progress\n")  # never touched by the watcher
    bin_dir = tmp_path / "bin"
    bin_dir.mkdir()
    # A fake `just`: records where it ran and at which commit, exits with $FAKE_RC.
    (bin_dir / "just").write_text(
        '#!/bin/bash\necho "$PWD $(git rev-parse HEAD) $*" >> "$JUST_LOG"\nexit "${FAKE_RC:-0}"\n')
    (bin_dir / "just").chmod(0o755)
    env = {
        **os.environ,
        "PATH": f"{bin_dir}:{os.environ['PATH']}",
        "OTA_WATCH_STATE": str(tmp_path / "state"),
        "OTA_WATCH_MAX_LOAD": "100000",
        "OTA_WATCH_QUIET": "600",
        "JUST_LOG": str(tmp_path / "just.log"),
    }
    return seed, app, env


def watch(app: Path, env: dict, now: float | None = None, rc: int = 0, *args: str):
    env = {**env, "FAKE_RC": str(rc)}
    if now is not None:
        env["OTA_WATCH_NOW"] = str(int(now))
    return subprocess.run(["/bin/bash", str(SCRIPT), "--once", *args, str(app)], capture_output=True, text=True,
                          env=env, timeout=60)


def builds(tmp_path: Path) -> list[str]:
    log = tmp_path / "just.log"
    return log.read_text().splitlines() if log.exists() else []


def test_main_is_published_once_it_is_quiet_in_a_worktree_of_its_own(tmp_path):
    seed, app, env = setup(tmp_path)
    head = git(seed, "rev-parse", "HEAD")
    out = watch(app, env, now=time.time())  # just merged: wait
    assert out.returncode == 0, out.stdout + out.stderr
    assert builds(tmp_path) == []
    assert "quiet" in out.stdout
    out = watch(app, env, now=time.time() + 601)
    assert out.returncode == 0, out.stdout + out.stderr
    [line] = builds(tmp_path)
    where, commit, recipe = line.split(" ")
    assert commit == head and recipe == "ota"
    assert Path(where).resolve() == (tmp_path / "state" / "app" / "checkout").resolve()
    assert (app / "local.txt").exists() and git(app, "status", "--porcelain") == "?? local.txt"
    # Nothing new on main: nothing built.
    watch(app, env, now=time.time() + 1200)
    assert len(builds(tmp_path)) == 1


def test_a_failure_is_not_retried_until_main_moves_and_a_busy_lane_is(tmp_path):
    seed, app, env = setup(tmp_path)
    later = time.time() + 601
    out = watch(app, env, now=later, rc=78)
    assert "a signing credential" in out.stdout or "failed (78)" in out.stdout
    watch(app, env, now=later)
    assert len(builds(tmp_path)) == 1  # the failed commit waits for main to move
    (seed / "two.txt").write_text("2\n")
    git(seed, "add", "two.txt")
    git(seed, "commit", "-q", "-m", "two")
    git(seed, "push", "-q", "origin", "main")
    later = time.time() + 1300
    watch(app, env, now=later, rc=75)  # busy: tried again next pass
    watch(app, env, now=later)
    lines = builds(tmp_path)
    assert len(lines) == 3 and lines[-1].split(" ")[1] == git(seed, "rev-parse", "HEAD")


def test_a_second_watcher_exits_75(tmp_path):
    seed, app, env = setup(tmp_path)
    state = tmp_path / "state"
    state.mkdir()
    holder = subprocess.Popen(["lockf", "-k", str(state / "watch.lock"), "sleep", "5"])
    try:
        time.sleep(0.5)
        out = watch(app, env)
        assert out.returncode == 75
    finally:
        holder.kill()


def test_with_a_thread_only_a_failed_publish_is_posted(tmp_path):
    # Larry, 2026-12-14: each post wakes his session; /builds is the record of what was published.
    seed, app, env = setup(tmp_path)
    posts = tmp_path / "posts.log"
    larry = tmp_path / "bin" / "larry"
    larry.write_text(f'#!/bin/bash\n{{ echo "$*"; cat; }} >> "{posts}"\n')
    larry.chmod(0o755)

    def push(n: int):
        (seed / f"f{n}.txt").write_text(str(n))
        git(seed, "add", f"f{n}.txt")
        git(seed, "commit", "-q", "-m", f"c{n}")
        git(seed, "push", "-q", "origin", "main")

    later = time.time() + 601
    watch(app, env, later, 0, "--thread", "t-1")  # published: nothing posted
    assert len(builds(tmp_path)) == 1
    assert not posts.exists()
    push(2)
    later += 700
    watch(app, env, later, 75, "--thread", "t-1")  # busy, tried again: nothing posted
    assert not posts.exists()
    watch(app, env, later, 78, "--thread", "t-1")  # a credential needs a person: posted once
    text = posts.read_text()
    assert "--thread t-1" in text and "failed (78" in text and "signing credential" in text
    push(3)
    later += 700
    watch(app, env, later, 1, "--thread", "t-1")  # any other failure: posted
    assert posts.read_text().count("--thread t-1") == 2
