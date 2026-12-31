"""Story 038: ota-watch.sh publishes each app's main after its merges, in a worktree of its own.

uv run --with pytest pytest scripts/tests/test_ota_watch.py
"""

import os
import re
import shutil
import subprocess
import sys
import time
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parent))
from test_release_scripts import ota_setup  # noqa: E402

SCRIPT = Path(__file__).resolve().parent.parent / "ota-watch.sh"


def git(repo: Path, *args: str) -> str:
    return subprocess.run(
        ["git", "-C", str(repo), "-c", "user.name=t", "-c", "user.email=test@localhost", *args],
        capture_output=True, text=True, check=True).stdout.strip()


def fake_processor(bin_dir: Path, used: int):
    """An `iostat` that finds the processor that busy, or as busy as a test writes to iostat.used later. The rest is
    what the real one printed on a Mac on December 31, 2026; its first reading is the average since the Mac started. The
    idle Mac's line is whole as printed: a column is three characters wide, and four at 100."""
    (bin_dir / "iostat.used").write_text(str(used))
    (bin_dir / "iostat").write_text(
        '#!/bin/bash\nused=$(cat "$0.used")\necho "      cpu    load average"\necho " us sy id   1m   5m   15m"\n'
        'echo " 39 20 42  139.94 91.53 91.81"\n'
        '[ "$used" != 0 ] || { echo "  0  0 100  40.27 29.03 12.58"; exit; }\n'
        'user=$((used * 2 / 3))\nprintf "%3d%3d%3d  137.14 92.49 92.14\\n" $user $((used - user)) $((100 - used))\n')
    (bin_dir / "iostat").chmod(0o755)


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
        '#!/bin/bash\n[ "$1" = --summary ] && { echo ota; exit 0; }\n[ "$1" = --show ] && exit 1\n'
        'echo "$PWD $(git rev-parse HEAD) $*" >> "$JUST_LOG"\nexit "${FAKE_RC:-0}"\n')
    (bin_dir / "just").chmod(0o755)
    fake_processor(bin_dir, 39)
    env = {
        **{k: v for k, v in os.environ.items() if not k.startswith("OTA_")},
        "PATH": f"{bin_dir}:{os.environ['PATH']}",
        "OTA_WATCH_STATE": str(tmp_path / "state"),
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


def test_merges_that_never_pause_are_built_after_30_minutes(tmp_path):
    # Story 038: "The wait for main to be quiet has a limit of 30 minutes".
    seed, app, env = setup(tmp_path)
    start = int(time.time())
    for minute in range(0, 31, 5):
        when = start + minute * 60
        git(seed, "commit", "-q", "--allow-empty", "-m", f"at {minute}", "--date", str(when))
        subprocess.run(["git", "-C", str(seed), "-c", "user.name=t", "-c", "user.email=test@localhost", "commit", "-q",
                        "--amend", "--no-edit", "--allow-empty"], env={**os.environ, "GIT_COMMITTER_DATE": f"{when} +0000"}, check=True)
        git(seed, "push", "-q", "origin", "main")
        assert builds(tmp_path) == [], f"built after {minute} minutes"
        watch(app, {**env, "OTA_WATCH_QUIET_MAX": "7200"}, now=when + 1)
    [line] = builds(tmp_path)
    assert line.split(" ")[1] == git(seed, "rev-parse", "HEAD")


def test_the_30_minutes_count_only_while_main_keeps_moving(tmp_path):
    seed, app, env = setup(tmp_path)
    start = int(time.time())
    fake_processor(tmp_path / "bin", 95)
    assert "quiet" in watch(app, env, now=start + 1).stdout
    assert "processor 95%" in watch(app, env, now=start + 700).stdout
    fake_processor(tmp_path / "bin", 39)
    when = start + 3600
    subprocess.run(["git", "-C", str(seed), "-c", "user.name=t", "-c", "user.email=test@localhost", "commit", "-q",
                    "--allow-empty", "-m", "two"], env={**os.environ, "GIT_COMMITTER_DATE": f"{when} +0000"}, check=True)
    git(seed, "push", "-q", "origin", "main")
    assert "quiet" in watch(app, env, now=when + 1).stdout
    assert builds(tmp_path) == []


def two_apps(tmp_path, during):
    """`app` and `other`, of one origin; `during` runs while `app` builds. The third value is one pass over both."""
    seed, app, env = setup(tmp_path)
    other = tmp_path / "other"
    subprocess.run(["git", "clone", "-q", str(tmp_path / "origin.git"), str(other)], check=True)
    just = tmp_path / "bin" / "just"
    just.write_text(just.read_text().replace(
        'exit "${FAKE_RC:-0}"', f'case $PWD in */app/checkout)\n{during} ;; esac\nexit "${{FAKE_RC:-0}}"'))

    def both(now):
        out = subprocess.run(["/bin/bash", str(SCRIPT), "--once", str(app), str(other)], capture_output=True, text=True,
                             env={**env, "OTA_WATCH_NOW": str(now)}, timeout=60)
        assert out.returncode == 0 and out.stderr == "", out.stdout + out.stderr
        return out.stdout

    return seed, other, env, both


def built(tmp_path) -> list[tuple[str, str]]:
    return [(Path(where).parent.name, commit) for where, commit, _ in (line.rsplit(" ", 2) for line in builds(tmp_path))]


def test_the_processor_is_read_again_right_before_each_build(tmp_path):
    seed, other, env, both = two_apps(tmp_path, 'echo 95 > "$(command -v iostat).used"')
    head = git(seed, "rev-parse", "HEAD")
    later = int(time.time()) + 700
    assert "other: the Mac is busy (processor 95%, limit 90%)" in both(later)
    assert built(tmp_path) == [("app", head)]
    fake_processor(tmp_path / "bin", 39)
    watch(other, env, now=later + 700)
    assert built(tmp_path) == [("app", head), ("other", head)]


# bug-el4b: builds start under 90 percent processor use, or the limit that is set, and the log says what was read.
@pytest.mark.parametrize("used, setting, starts", [
    (0, {}, True), (89, {}, True), (90, {}, False), (100, {}, False),
    (70, {"OTA_WATCH_MAX_CPU": "70"}, False), (69, {"OTA_WATCH_MAX_CPU": "70"}, True)])
def test_a_build_starts_only_under_the_processor_limit(tmp_path, used, setting, starts):
    _, app, env = setup(tmp_path)
    fake_processor(tmp_path / "bin", used)
    said = watch(app, {**env, **setting}, now=time.time() + 601).stdout
    assert f"processor {used}%, limit {setting.get('OTA_WATCH_MAX_CPU', 90)}%" in said
    assert ("the Mac is busy" in said) == (not starts)
    assert len(builds(tmp_path)) == starts


@pytest.mark.parametrize("iostat", ["exit 1", "echo ' 39 20 42  139.94 91.53 91.81'", "printf 'a\\nb\\nc\\nd\\n'"])
def test_a_reading_that_cannot_be_taken_stops_no_build(tmp_path, iostat):
    # bug-el4b: "A reading that cannot be taken must not stop builds for ever".
    _, app, env = setup(tmp_path)
    (tmp_path / "bin/iostat").write_text(f"#!/bin/bash\n{iostat}\n")
    said = watch(app, env, now=time.time() + 601).stdout
    assert "processor use unknown: " in said
    assert len(builds(tmp_path)) == 1


def test_the_old_load_limit_is_named_and_not_taken_for_percent(tmp_path):
    # bug-el4b: a Mac whose settings still hold the load limit must not have it read as something else.
    _, app, env = setup(tmp_path)
    said = watch(app, {**env, "OTA_WATCH_MAX_LOAD": "5"}, now=time.time() + 601).stdout
    assert "OTA_WATCH_MAX_LOAD is no longer read" in said and "OTA_WATCH_MAX_CPU" in said
    assert len(builds(tmp_path)) == 1


@pytest.mark.parametrize("nothing_to_build", [False, True])
@pytest.mark.parametrize("quiet", [True, False])
def test_main_moves_while_another_app_builds(tmp_path, quiet, nothing_to_build):
    # bug-bbyt: the app is looked up again at its turn, so it doesn't wait for the next pass once its main is quiet.
    seed = tmp_path / "seed"
    later = int(time.time()) + 7000
    merged = later - (601 if quiet else 60)
    _, other, env, both = two_apps(
        tmp_path, f'GIT_COMMITTER_DATE="{merged} +0000" git -C "{seed}" -c user.name=t -c user.email=test@localhost '
                  f'commit -q --allow-empty -m two\ngit -C "{seed}" push -q origin main')
    old = git(seed, "rev-parse", "HEAD")
    if nothing_to_build:  # when the pass begins: main's commit is already out
        watch(other, env, now=later - 60)
    before = built(tmp_path)
    said = both(later)
    new = git(seed, "rev-parse", "HEAD")
    assert new != old
    assert built(tmp_path)[len(before):] == [("app", old)] + ([("other", new)] if quiet else [])
    assert (f"other: {new[:8]} merged 60 s ago" in said) == (not quiet)
    watch(other, env, now=later + 700)
    assert built(tmp_path)[len(before):] == [("app", old), ("other", new)]


def test_a_missing_checkout_is_logged_once_until_it_recovers(tmp_path):
    _, app, env = setup(tmp_path)
    missing = tmp_path / "missing"
    now = time.time()
    assert watch(missing, env, now).stdout.count("missing: not a git checkout") == 1
    assert watch(missing, env, now).stdout == ""
    app.rename(missing)
    assert "quiet" in watch(missing, env, now).stdout
    missing.rename(app)
    assert "missing: not a git checkout" in watch(missing, env, now).stdout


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
    # Each post wakes the thread's reader; /builds is the record of what was published.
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


# ---- A finished package whose upload wasn't confirmed: sent again, never built again ----

FAKE_JUST = r"""#!/usr/bin/env python3
# just ota with an ota-build.sh that finished the package and couldn't confirm its ssh upload.
import os, plistlib, subprocess, sys, zipfile
if sys.argv[1:] == ["--summary"]:
    sys.exit(print("ota"))
if sys.argv[1] == "--show":
    sys.exit(1)
head = subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip()
with open(os.environ["JUST_LOG"], "a") as f:
    f.write(f"{os.getcwd()} {head} {' '.join(sys.argv[1:])}\n")
rc = int(os.environ.get("FAKE_RC", "0"))
if rc == 75 and not os.environ.get("FAKE_BUSY"):
    out = f"build/ota/Export/demo-{head[:8]}-dev"
    os.makedirs(out, exist_ok=True)
    with zipfile.ZipFile(f"{out}/Demo App.ipa", "w") as z:
        z.writestr("Payload/Demo.app/Info.plist", plistlib.dumps({
            "BugKitCommit": os.environ.get("FAKE_COMMIT", head), "CFBundleShortVersionString": "1.2",
            "CFBundleVersion": "7"}))
    print(f"ota-build: publication to builds-host:some dir/demo-{head[:8]}.ipa " + os.environ.get("FAKE_WORDS",
          "unconfirmed within 120s (a pending Tailscale SSH check?)") + f"; package at {out}/Demo App.ipa", file=sys.stderr)
sys.exit(rc)
"""


@pytest.fixture
def waits(tmp_path):
    """An app whose just ota ends 75 with a package; ssh, scp and larry are stand-ins that log and can fail."""
    if not shutil.which("plutil"):
        pytest.skip("plutil is a macOS tool")
    return Waits(tmp_path)


def fake_transport(remote, down, sent, host="builds-host"):
    return {
        "scp": f'#!/bin/bash\necho scp >> "{sent}"\n[ ! -e "{down}" ] || exit 1\n'
               f'src=${{@:$#-1:1}} dest=${{@:$#}}\n[ "${{dest%%:*}}" = "{host}" ] || exit 1\n'
               f'cp "$src" "{remote}/${{dest#*:}}"\n',
        "ssh": f'#!/bin/bash\n[ ! -e "{down}" ] || exit 255\ncd "{remote}"\n/bin/bash -c "${{@:$#}}"\n',
    }


class Waits:
    def __init__(self, tmp_path: Path):
        self.tmp = tmp_path
        self.seed, self.app, self.env = setup(tmp_path)
        (self.seed / ".gitignore").write_text("build/\n")
        self.push("ignore")
        self.remote = tmp_path / "remote"
        (self.remote / "some dir").mkdir(parents=True)
        self.down = tmp_path / "down"  # while it exists, neither ssh nor larry gets through
        self.down.touch()
        self.sent = tmp_path / "sent.log"
        fakes = {
            "just": FAKE_JUST,
            **fake_transport(self.remote, self.down, self.sent),
            "larry": f'#!/bin/bash\n[ "$1" = threads ] && echo probe >> "{self.sent}"\n'
                     f'[ ! -e "{self.down}" ] || exit 75\n[ "$1" = post ] || exit 0\n'
                     f'{{ echo "$*"; cat; }} >> "{self.sent}"\n'
                     f'exit "${{FAKE_LARRY_RC:-0}}"\n',
        }
        for name, body in fakes.items():
            (tmp_path / "bin" / name).write_text(body)
            (tmp_path / "bin" / name).chmod(0o755)
        self.env.update(OTA_UPLOAD_LOG=str(tmp_path / "uploads.log"), HOME=str(tmp_path / "home"))
        self.env.pop("OTA_SEND_THREAD", None)
        self.t0 = int(time.time()) + 601

    def push(self, name: str) -> str:
        (self.seed / f"{name}.txt").write_text(name)
        git(self.seed, "add", "-A")
        git(self.seed, "commit", "-q", "-m", name)
        git(self.seed, "push", "-q", "origin", "main")
        return self.head()

    def head(self) -> str:
        return git(self.seed, "rev-parse", "HEAD")

    def at(self, minutes: float, *args: str, rc: int = 75, **env) -> str:
        out = watch(self.app, {**self.env, **env}, self.t0 + minutes * 60, rc, *args)
        assert out.returncode == 0 and out.stderr == "", out.stdout + out.stderr
        return out.stdout

    def built(self) -> int:
        return len(builds(self.tmp))

    def tries(self, what: str = "scp") -> int:
        return self.sent.read_text().splitlines().count(what) if self.sent.exists() else 0

    def last(self) -> str:
        path = self.tmp / "state" / "app" / "last"
        return path.read_text() if path.exists() else ""

    def package(self) -> Path:
        [ipa] = (self.tmp / "state" / "app" / "checkout").glob("build/ota/Export/*/*.ipa")
        return ipa


def test_an_unconfirmed_upload_is_sent_again_after_10_minutes_then_hourly_and_never_rebuilt(waits):
    assert "unconfirmed" in waits.at(0)
    assert waits.at(1) == waits.at(9.9) == ""  # nothing changed: nothing said, nothing tried
    assert (waits.built(), waits.tries()) == (1, 0)
    assert "hourly" in waits.at(10)
    assert waits.tries() == 1
    assert waits.at(69.9) == ""
    assert waits.tries() == 1
    assert waits.at(70) == ""  # tried, still waiting: the same state
    assert waits.tries() == 2
    waits.down.unlink()
    assert waits.at(129) == ""
    assert "published" in waits.at(130)
    assert (waits.built(), waits.tries()) == (1, 3)
    head = waits.head()
    assert waits.last().startswith(f"{head} published ")
    [copied] = (waits.remote / "some dir").iterdir()
    assert copied.name == f"demo-{head[:8]}.ipa" and copied.read_bytes() == waits.package().read_bytes()
    record = (waits.tmp / "uploads.log").read_text()
    assert re.search(rf"demo: demo-{head[:8]}\.ipa -> builds-host:some dir/demo-{head[:8]}\.ipa \(build 7, sha256 [0-9a-f]{{16}}", record)
    assert waits.at(200) == ""
    assert waits.built() == 1


def test_a_refused_copy_waits_like_a_timed_out_one(waits):
    waits.at(0, FAKE_WORDS="failed")
    waits.at(5)
    assert waits.built() == 1


def test_a_busy_lane_builds_nothing_so_the_next_pass_tries_again_and_says_so_once(waits):
    assert "busy" in waits.at(0, FAKE_BUSY="1")
    assert waits.at(1, FAKE_BUSY="1") == ""
    assert waits.built() == 2
    fake_processor(waits.tmp / "bin", 80)
    out = waits.at(2, rc=0)
    assert "published" in out
    assert out.count("publishing") == 1 and "processor 80%, limit 90%" in out


def test_a_new_commit_replaces_the_waiting_package(waits):
    old = waits.head()
    waits.at(0)
    waits.down.unlink()
    new = waits.push("two")
    waits.t0 = int(time.time())
    out = waits.at(9)  # due soon, but main moved: never sent, and the new commit waits for quiet
    assert "dropped" in out and "quiet" in out
    assert waits.at(9.5) == ""
    assert waits.tries() == 0
    waits.at(11, rc=0)
    assert waits.last().startswith(f"{new} published")
    waits.at(500)
    assert waits.tries() == 0 and old[:8] not in "".join(p.name for p in (waits.remote / "some dir").iterdir())


@pytest.mark.parametrize("harm", [lambda p: p.unlink(), lambda p: p.write_bytes(b"changed")])
def test_a_missing_or_changed_package_is_built_again_not_sent(waits, harm):
    waits.at(0)
    harm(waits.package())
    waits.at(5)
    assert waits.built() == 1
    assert "building it again" in waits.at(10)
    assert (waits.built(), waits.tries()) == (2, 0)
    waits.at(69)
    assert waits.tries() == 0  # the second wait is the hour
    waits.down.unlink()
    assert "published" in waits.at(70)
    assert waits.built() == 2


def test_a_package_of_another_commit_is_a_failure_and_never_sent(waits):
    waits.down.unlink()
    assert "failed" in waits.at(0, "--send-thread", "t-9", FAKE_COMMIT="0" * 40)
    waits.at(60, "--send-thread", "t-9")
    assert waits.built() == 1 and not waits.sent.exists()


def test_a_waiting_app_does_not_hold_up_the_next(waits):
    other = waits.tmp / "other"
    subprocess.run(["git", "clone", "-q", str(waits.tmp / "origin.git"), str(other)], check=True)
    waits.at(0)
    env = {**waits.env, "FAKE_RC": "0", "OTA_WATCH_NOW": str(waits.t0 + 60)}
    subprocess.run(["/bin/bash", str(SCRIPT), "--once", str(waits.app), str(other)], env=env, check=True)
    assert "published" in (waits.tmp / "state" / "other" / "last").read_text()
    assert "published" not in waits.last() and waits.built() == 2


def test_with_a_send_thread_an_older_ota_builds_package_goes_there_at_once(waits):
    waits.down.unlink()
    assert "published" in waits.at(0, "--send-thread", "t-9")
    head = waits.head()
    assert waits.last().startswith(f"{head} published") and waits.tries() == 0
    text = waits.sent.read_text()
    [post] = [line for line in text.splitlines() if line.startswith("post ")]
    assert "--no-queue" in post and "--thread t-9" in post and post.endswith(f"/demo-{head[:8]}.ipa")
    assert re.fullmatch(r"[A-Za-z0-9_-]{8,64}", re.search(r"--id (\S+)", post)[1]) and head in post
    sha = subprocess.check_output(["shasum", "-a", "256", str(waits.package())], text=True).split()[0]
    for line in ("App: demo", "Version: 1.2", "Build: 7", f"Commit: {head}", "Branch: main", f"sha256: {sha}"):
        assert line in text.splitlines()
    assert "-> thread t-9 (build 7" in (waits.tmp / "uploads.log").read_text()


def test_a_failed_thread_post_keeps_its_destination_without_the_flag(waits):
    waits.down.unlink()
    thread = "test-thread"
    assert "unconfirmed" in waits.at(0, "--send-thread", thread, FAKE_LARRY_RC="1")
    note = waits.tmp / "state" / "app" / "waiting"
    assert f"thread:{thread}" in note.read_text().splitlines()
    assert "published" in waits.at(10)
    posts = [line for line in waits.sent.read_text().splitlines() if line.startswith("post ")]
    assert len(posts) == 2 and all(f"--thread {thread} " in post for post in posts)
    assert waits.tries() == 0 and waits.built() == 1


def test_a_send_that_fails_keeps_the_same_waits_and_the_same_id(waits):
    to = ("--send-thread", "t-9")
    waits.at(0, *to)
    assert waits.tries("probe") == 1  # tried at once; the Cockpit is down
    waits.at(9, *to)
    waits.down.unlink()
    waits.at(10, *to, FAKE_LARRY_RC="1")  # the answer was lost: it may have landed
    waits.at(69, *to)
    assert "published" in waits.at(70, *to)
    ids = re.findall(r"--id (\S+)", waits.sent.read_text())
    assert len(ids) == 2 and len(set(ids)) == 1
    assert waits.built() == 1


def test_send_thread_needs_larry_and_an_id(waits):
    (waits.tmp / "bin" / "larry").unlink()
    env = {**waits.env, "PATH": f"{waits.tmp / 'bin'}:/usr/bin:/bin:/usr/sbin:/sbin"}
    assert watch(waits.app, env, None, 0, "--send-thread", "t-9").returncode == 69
    assert watch(waits.app, env, None, 0, "--send-thread", "").returncode == 64


@pytest.mark.parametrize("thread", [False, True])
def test_the_watcher_reads_the_real_ota_builds_words(waits, thread):
    # The line ota-build.sh prints is the contract between the two; here the real one writes it, by ssh and by larry.
    (waits.tmp / "real").mkdir()
    _, _, env, _ = ota_setup(waits.tmp / "real")
    key = waits.tmp / "real" / "secrets" / "AuthKey_TEST.p8"
    just = waits.tmp / "bin" / "just"
    just.write_text(f'#!/bin/bash\n[ "$1" = --summary ] && {{ echo ota; exit 0; }}\n[ "$1" = --show ] && exit 1\necho "$PWD $(git rev-parse HEAD) $*" >> "$JUST_LOG"\n'
                    f'export PATH="{waits.tmp}/bin:{waits.tmp}/real/bin:$PATH"\n'
                    f'export ASC_KEY_ID=K ASC_ISSUER_ID=I ASC_KEY_PATH="{key}"\n'
                    f'exec /bin/bash "{SCRIPT.parent}/ota-build.sh" --project D.xcodeproj --scheme Demo --name demo\n')
    for name in ("OTA_HOST", "OTA_DIR", "FAKE_CALLS", "BUG_KIT_CONFIG"):
        waits.env[name] = env[name]
    waits.env["OTA_DIR"] = "some dir"
    # The fake lockf serves only ota-build.sh; the watcher's own lock is the system's.
    args = ("--send-thread", "t-9") if thread else ()
    assert "unconfirmed" in waits.at(0, *args), (waits.tmp / "state" / "app" / "ota.log").read_text()
    waits.at(9, *args)
    waits.down.unlink()
    assert "published" in waits.at(10, *args)
    assert waits.built() == 1
    assert waits.tries() == (0 if thread else 2)
