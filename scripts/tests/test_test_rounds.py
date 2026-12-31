"""Story 108: ota-watch.sh sends the build of an app with a test-release recipe to the Cockpit held, runs that recipe
beside the build, and releases or refuses the build by how it ends.

uv run --with pytest pytest scripts/tests/test_test_rounds.py
"""

import contextlib
import fcntl
import hashlib
import http.server
import json
import os
import signal
import subprocess
import sys
import threading
import time
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parent))
from local_server import LocalServer  # noqa: E402
from test_ota_watch import SCRIPT, fake_processor, fake_transport, git  # noqa: E402

pytestmark = pytest.mark.skipif(sys.platform != "darwin", reason="ota-watch.sh runs on a Mac")

TOKEN = "stand-in-token"

# `just` for a stand-in app. What each recipe does is read from files in $KITCHEN, so a test can change it while it runs:
#   recipes  what --summary lists        made     the packages `just ota` makes ("ipa", "zip")
#   private  what it leaves out, as just does with [private] recipes
#   build-waits / round-waits            while the file exists, that recipe doesn't end
#   round-rc, round-notes                how test-release ends, and what it writes in $TEST_RELEASE_NOTES
#   old-kit  an ota-build.sh from before OTA_HOLD, which tries to publish by itself; thread: the --send-thread its recipe names
JUST = r"""#!/usr/bin/env python3
import fcntl, os, pathlib, plistlib, signal, subprocess, sys, time, zipfile
kitchen = pathlib.Path(os.environ["KITCHEN"])
def told(name, default=""):
    return (kitchen / name).read_text().strip() if (kitchen / name).exists() else default
recipe = sys.argv[1]
if recipe == "--summary":
    sys.exit(print(told("recipes", "ota test-release")))
if recipe == "--show":
    sys.exit(sys.argv[2] not in f"{told('recipes', 'ota test-release')} {told('private')}".split())
head = subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip()
app = pathlib.Path.cwd().parent.name
def log(what):
    with open(kitchen / "log", "a") as f:
        f.write(f"{what} {app} {head}\n")
log(recipe)
if recipe == "test-release" and told("cleanup"):
    read, write = os.pipe()
    if os.fork() == 0:
        os.close(write)
        def clean(*_):
            os.read(read, 1)
            for path in (kitchen.parent / "state/round.lock",
                         pathlib.Path.home() / "tmp/agent/locks/test-release.lock"):
                with open(path, "a") as lock:
                    try:
                        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                    except BlockingIOError:
                        continue
                    os._exit(1)
            (kitchen / "cleaned").touch()
            os._exit(0)
        signal.signal(signal.SIGTERM, clean)
        (kitchen / "child-ready").touch()
        signal.pause()
        os._exit(1)
    os.close(read)
while (kitchen / ("build-waits" if recipe == "ota" else "round-waits")).exists():
    time.sleep(0.02)
if recipe == "test-release":
    pathlib.Path(os.environ["TEST_RELEASE_NOTES"]).write_text(told("round-notes"))
    (kitchen / "overdue").write_text(os.environ["TEST_RELEASE_OVERDUE"])
    log("tested")
    sys.exit(int(told("round-rc", "0")))
if "OTA_HOLD" in os.environ:
    log("hold-" + os.environ["OTA_HOLD"])
if told("build-rc"):
    sys.exit(int(told("build-rc")))
out = pathlib.Path("build/ota")
out.mkdir(parents=True, exist_ok=True)
facts = plistlib.dumps({"BugKitCommit": head, "CFBundleShortVersionString": "2.0", "CFBundleVersion": "214",
                        "CFBundleIdentifier": "com.example.kitchen"})
for kind in told("made", "ipa").split():
    package = out / f"Kitchen Timer {head[:8]}.{kind}"
    with zipfile.ZipFile(package, "w") as z:
        z.writestr("Payload/Kitchen.app/Info.plist" if kind == "ipa" else "Kitchen.app/Contents/Info.plist", facts)
    if told("old-kit"):
        host = os.environ["OTA_HOST"]
        dest = f"{os.environ['OTA_DIR']}/{app}-{head[:8]}.ipa"
        thread = told("thread") or os.environ.get("OTA_SEND_THREAD")
        if thread:
            rc = subprocess.call(["larry", "post", "--thread", thread, "--id", "delivery", "--attach", str(package)],
                                 stdin=subprocess.DEVNULL)
            if rc:
                print(f"ota-build: publication to thread {thread} of {app}-{head[:8]}.ipa unconfirmed ({rc}); "
                      f"package at {package}", file=sys.stderr)
            sys.exit(75 if rc else 0)
        if not subprocess.call(["/bin/bash", "-c", 'source "$1"; ota_remote_copy "$2" "$3" "$4"',
                                "copy", os.environ["REMOTE_SCRIPT"], host, dest, str(package)]):
            sys.exit(0)
        print(f"ota-build: publication to {os.environ['OTA_HOST']}:{os.environ['OTA_DIR']}/{app}-{head[:8]}.ipa failed; "
              f"package at {package}", file=sys.stderr)
        sys.exit(75)
    print(f"ota-package: {app}-{head[:8]}.{kind} at {package}")
"""


class Cockpit:
    """A stand-in that keeps the rules of the Cockpit's docs/builds-contract.md this script relies on."""

    def __init__(self):
        self.builds, self.asked, self.down, self.redirect, self.token = {}, [], False, "", TOKEN
        self.answers, self.cut = {}, False
        cockpit = self

        class Handler(http.server.BaseHTTPRequestHandler):
            def answer(self, status, body):
                data = json.dumps(body).encode()
                self.send_response(status)
                if status == 302:
                    self.send_header("Location", cockpit.redirect)
                self.send_header("Content-Length", str(len(data) + (100 if cockpit.cut else 0)))
                self.end_headers()
                self.wfile.write(data)

            def handle_any(self):
                body = self.rfile.read(int(self.headers.get("Content-Length") or 0))
                cockpit.asked.append((self.command, self.path, self.headers.get("Authorization")))
                if cockpit.down:
                    return self.answer(503, {"error": "down"})
                if cockpit.redirect and self.command == "POST":
                    return self.answer(302, {})
                if self.headers.get("Authorization") != f"Bearer {cockpit.token}":
                    return self.answer(401, {"error": "who?"})
                last = self.path.split("/")[-1]
                if last in cockpit.answers:
                    return self.answer(*cockpit.answers[last])
                self.answer(*cockpit.take(self.command, last, body))

            do_GET = do_PUT = do_POST = handle_any

            def log_message(self, *args):
                pass

        self.server = LocalServer(("127.0.0.1", 0), Handler)
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        self.address = f"http://127.0.0.1:{self.server.server_port}"

    def take(self, method, last, body):
        if method == "GET":
            return 200, {"ok": True, "builds": [{"file": f, "state": b["state"]} for f, b in self.builds.items()]}
        if method == "PUT":
            new = last not in self.builds
            self.builds.setdefault(last, {"state": "held", "sha256": hashlib.sha256(body).hexdigest(), "out": False})
            return (201 if new else 200), {"ok": True, "file": last, "state": self.builds[last]["state"]}
        file = json.loads(body)["file"]
        if (last, file) in self.answers:
            return self.answers[last, file]
        build = self.builds.get(file)
        if not build:
            return 404, {"error": "no such build"}
        if last == "release" and build["state"] == "failed":
            return 409, {"error": "its round failed"}
        build["state"] = "released" if last == "release" else "failed"
        build["why"] = json.loads(body).get("why")
        build["out"] = build["out"] or last == "release"
        offered = [{"file": f, "build": "212"} for f, b in self.builds.items() if b["state"] == "released"]
        return 200, {"ok": True, "file": file, "state": build["state"], "went_out": build["out"],
                     "platform": "mac" if file.endswith(".zip") else "ios", "offered": offered[-1] if offered else None}

    def states(self):
        return {f: b["state"] for f, b in self.builds.items()}


class Kitchen:
    def __init__(self, tmp: Path, cockpit: Cockpit):
        self.tmp, self.cockpit, self.dir = tmp, cockpit, tmp / "kitchen"
        for folder in ("kitchen", "bin", "home", "sign-in"):
            (tmp / folder).mkdir()
        (tmp / "sign-in/config.json").write_text(json.dumps({"url": cockpit.address, "host": "a-mac"}))
        (tmp / "sign-in/token").write_text(TOKEN + "\n")
        posts = tmp / "posts"
        posts.mkdir()
        for name, body in {
            "just": JUST,
            "larry": f'#!/bin/bash\nwhile [ $# -gt 0 ]; do [ "$1" = --id ] && id=$2; shift; done\n'
                     f'cat >> "{posts}/$id"; echo --- >> "{posts}/$id"\n',
        }.items():
            (tmp / "bin" / name).write_text(body)
            (tmp / "bin" / name).chmod(0o755)
        self.processor(39)
        self.t0 = int(time.time()) + 601
        self.apps = [self.app("timer")]
        self.env = {**{k: v for k, v in os.environ.items() if not k.startswith("OTA_")},
                    "PATH": f"{tmp / 'bin'}:{os.environ['PATH']}", "HOME": str(tmp / "home"), "KITCHEN": str(self.dir),
                    "OTA_WATCH_STATE": str(tmp / "state"),
                    "OTA_COCKPIT_DIR": str(tmp / "sign-in"), "OTA_WATCH_QUIET": "600"}

    def step(self, minutes):
        """What a person runs by hand, or the watcher beside a build."""
        subprocess.run([sys.executable, str(SCRIPT.parent / "test-rounds.py"), "step"], check=True, timeout=30,
                       env={**self.env, "OTA_WATCH_THREAD": "t-1", "OTA_WATCH_NOW": str(self.t0 + minutes * 60)})
        self.settle()

    @contextlib.contextmanager
    def another_watchers_round(self):
        path = self.tmp / "home/tmp/agent/locks/test-release.lock"
        path.parent.mkdir(parents=True, exist_ok=True)
        with open(path, "a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            yield

    def processor(self, used):
        fake_processor(self.tmp / "bin", used)

    def app(self, name):
        origin, seed = self.tmp / f"{name}.git", self.tmp / f"{name}-seed"
        subprocess.run(["git", "init", "-q", "--bare", "-b", "main", str(origin)], check=True)
        subprocess.run(["git", "clone", "-q", str(origin), str(seed)], check=True, capture_output=True)
        git(seed, "checkout", "-q", "-b", "main")
        (seed / ".gitignore").write_text("build/\n")
        self.merge(name)
        subprocess.run(["git", "clone", "-q", str(origin), str(self.tmp / name)], check=True, capture_output=True)
        return self.tmp / name

    def merge(self, name="timer", minute=-601 / 60):
        seed = self.tmp / f"{name}-seed"
        git(seed, "add", "-A")
        subprocess.run(["git", "-C", str(seed), "-c", "user.name=t", "-c", "user.email=test@localhost", "commit", "-q",
                        "--allow-empty", "-m", f"merge {time.time_ns()}"], check=True,
                       env={**os.environ, "GIT_COMMITTER_DATE": f"{self.t0 + round(minute * 60)} +0000"})
        git(seed, "push", "-q", "origin", "main")
        return git(seed, "rev-parse", "HEAD")

    def tell(self, name, text=""):
        (self.dir / name).write_text(text)

    def untell(self, name):
        (self.dir / name).unlink()

    def command(self):
        return ["/bin/bash", str(SCRIPT), "--once", "--thread", "t-1", "--send-thread", "t-1", *map(str, self.apps)]

    def start(self):
        """A pass of the watcher that a test stops, or lets go on."""
        return subprocess.Popen(self.command(), start_new_session=True,
                                env={**self.env, "OTA_WATCH_NOW": str(self.t0)})

    def cut_off(self):
        """The running round ends as it does when the Mac restarts."""
        runner = subprocess.check_output(["pgrep", "-f", f"_round timer {self.apps[0].resolve()} "], text=True).split()
        os.kill(int(runner[0]), signal.SIGTERM)
        self.settle()

    @staticmethod
    def kill(watcher):
        """With all it runs but the round, as a logout does."""
        with contextlib.suppress(ProcessLookupError, PermissionError):
            os.killpg(watcher.pid, signal.SIGKILL)
        watcher.wait(30)

    def at(self, minutes, settle=True, **env):
        """One pass of the watcher, that many minutes on; then the round it may have started comes to its end."""
        out = subprocess.run(self.command(), capture_output=True, text=True, timeout=60,
                             env={**self.env, "OTA_WATCH_NOW": str(self.t0 + int(minutes * 60)), **env})
        assert out.returncode == 0 and out.stderr == "", out.stdout + out.stderr
        if settle:
            self.settle()
        return out.stdout

    def settle(self):
        """No round runs: its lock is free."""
        with open(self.tmp / "state/round.lock", "a") as lock:
            until(lambda: self.took(lock), "the round to end")

    @staticmethod
    def took(lock):
        with contextlib.suppress(BlockingIOError):
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            return True

    def did(self, what):
        log = self.dir / "log"
        rows = [line.split(" ") for line in log.read_text().splitlines()] if log.exists() else []
        return [(app, commit) for did, app, commit in rows if did == what]

    def notices(self):
        return {p.name: p.read_text() for p in (self.tmp / "posts").iterdir()}


def until(true, what):
    for _ in range(1500):
        if true():
            return
        time.sleep(0.02)
    raise AssertionError(f"waited 30 s for {what}")


@pytest.fixture
def kitchen(tmp_path):
    cockpit = Cockpit()
    yield Kitchen(tmp_path, cockpit)
    cockpit.server.shutdown()


def file(commit, kind="ipa", app="timer"):
    return f"{app}-{commit[:8]}.{kind}"


def test_a_build_is_held_until_its_round_passes_even_when_main_has_moved(kitchen):
    commit = git(kitchen.apps[0], "rev-parse", "HEAD")
    kitchen.tell("made", "ipa zip")  # an app for the iPhone and for the Mac: one round, two packages
    kitchen.tell("round-waits")
    kitchen.at(0, settle=False)
    assert kitchen.cockpit.states() == {file(commit): "held", file(commit, "zip"): "held"}
    newer = kitchen.merge()
    kitchen.at(1, settle=False)
    assert set(kitchen.cockpit.states().values()) == {"held"}
    kitchen.untell("round-waits")
    kitchen.settle()
    kitchen.tell("round-waits")
    kitchen.at(2, settle=False)
    assert kitchen.cockpit.states() == {file(commit): "released", file(commit, "zip"): "released",
                                        file(newer): "held", file(newer, "zip"): "held"}
    kitchen.untell("round-waits")
    kitchen.settle()
    assert kitchen.notices() == {}
    assert {who for *_, who in kitchen.cockpit.asked} == {f"Bearer {TOKEN}"}


def test_the_round_runs_beside_the_build(kitchen):
    commit = git(kitchen.apps[0], "rev-parse", "HEAD")
    kitchen.tell("build-waits")
    watcher = subprocess.Popen(kitchen.command(), env={**kitchen.env, "OTA_WATCH_NOW": str(kitchen.t0)})
    try:
        until(lambda: kitchen.did("tested") and kitchen.did("ota"), "the round to end while the build goes on")
        kitchen.settle()
        assert kitchen.did("ota") == [("timer", commit)] and kitchen.cockpit.states() == {}
    finally:
        kitchen.untell("build-waits")
        watcher.wait(30)
    kitchen.at(1)
    assert kitchen.cockpit.states() == {file(commit): "released"}


def test_a_failed_round_holds_the_build_for_good_with_one_notice(kitchen):
    commit = git(kitchen.apps[0], "rev-parse", "HEAD")
    kitchen.tell("round-rc", "1")
    kitchen.tell("round-notes", "failed: TimerTests/rings\nknown: TimerTests/snooze\n")
    for minute in range(4):
        kitchen.at(minute)
    assert kitchen.cockpit.states() == {file(commit): "failed"}
    assert kitchen.cockpit.builds[file(commit)]["why"] == "TimerTests/rings"
    [text] = kitchen.notices().values()
    assert text.count("---") == 1 and "failed its full test round" in text
    assert "TimerTests/rings" in text and "snooze" not in text
    assert kitchen.did("test-release") == kitchen.did("ota") == [("timer", commit)]


def test_merges_during_a_round_lead_to_one_round_on_the_newest(kitchen):
    first = git(kitchen.apps[0], "rev-parse", "HEAD")
    kitchen.tell("round-waits")
    kitchen.at(0, settle=False)
    merges = []
    for n in range(3):
        merges.append(kitchen.merge())
        kitchen.at(20 * (n + 1), settle=False)
    assert kitchen.did("test-release") == [("timer", first)]
    kitchen.untell("round-waits")
    kitchen.settle()
    kitchen.at(70)
    kitchen.at(71)
    assert [commit for _, commit in kitchen.did("test-release")] == [first, merges[-1]]
    states = kitchen.cockpit.states()
    assert [states[file(c)] for c in [first, *merges]] == ["released", "held", "held", "released"]


def test_a_round_goes_on_without_the_watcher_and_the_next_one_takes_its_result(kitchen):
    commit = git(kitchen.apps[0], "rev-parse", "HEAD")
    kitchen.tell("round-waits")
    watcher = kitchen.start()
    until(lambda: kitchen.did("test-release") and kitchen.cockpit.states(), "the round and the held build")
    kitchen.kill(watcher)
    kitchen.untell("round-waits")
    kitchen.settle()
    kitchen.at(1)
    assert kitchen.cockpit.states() == {file(commit): "released"}
    assert kitchen.did("test-release") == [("timer", commit)]


def test_a_round_that_was_cut_off_starts_again_without_a_new_build(kitchen):
    commit = git(kitchen.apps[0], "rev-parse", "HEAD")
    kitchen.tell("round-waits")
    kitchen.tell("cleanup", "yes")
    kitchen.at(0, settle=False)
    until(lambda: (kitchen.dir / "child-ready").exists(), "the recipe's child")
    kitchen.cut_off()
    assert (kitchen.dir / "cleaned").exists()
    kitchen.untell("cleanup")
    kitchen.untell("round-waits")
    assert "cut off" in kitchen.at(1)
    kitchen.at(2)
    assert kitchen.cockpit.states() == {file(commit): "released"}
    assert kitchen.did("test-release") == [("timer", commit)] * 2 and kitchen.did("ota") == [("timer", commit)]


@pytest.mark.parametrize("outage", [False, True])
def test_a_round_reports_the_reading_that_got_it_past_a_busy_lane(kitchen, outage):
    # bug-el4b: log the retry's reading once even if an upload fails while the round runs.
    kitchen.cockpit.down = outage
    kitchen.tell("round-rc", "75")
    kitchen.tell("round-waits")
    kitchen.at(0, settle=False)
    kitchen.untell("round-waits")
    kitchen.settle()
    assert "found the Mac busy" in kitchen.at(1)
    if not outage:
        assert "full test round" not in kitchen.at(6)
        assert "found the Mac busy" not in kitchen.at(7)
    kitchen.tell("round-rc", "0")
    kitchen.processor(80)
    kitchen.tell("round-waits")
    assert "full test round" not in kitchen.at(6 if outage else 12, settle=False)
    if outage:
        assert "not confirmed" in kitchen.at(10, settle=False)
    kitchen.untell("round-waits")
    kitchen.settle()
    out = kitchen.at(14)
    assert out.count("ran its full test round") == 1
    assert "ran its full test round (processor 80%, limit 85%)" in out


def test_a_busy_mac_is_reported_and_refuses_nothing(kitchen):
    commit = git(kitchen.apps[0], "rev-parse", "HEAD")
    kitchen.tell("round-rc", "75")
    kitchen.tell("round-waits")
    assert "is in its full test round" in kitchen.at(0, settle=False)
    kitchen.untell("round-waits")
    kitchen.settle()
    assert "found the Mac busy" in kitchen.at(1)
    kitchen.at(179)
    assert kitchen.notices() == {}
    kitchen.at(181)
    kitchen.at(187)
    kitchen.at(400)
    [text] = kitchen.notices().values()
    assert text.count("---") == 1 and "waited 3 hours" in text and "found the Mac busy" in text
    assert kitchen.cockpit.states() == {file(commit): "held"}
    # A busy Mac starts no round either.
    kitchen.tell("round-rc", "0")
    tried = len(kitchen.did("test-release"))
    kitchen.processor(95)
    assert "waits for its test round: the Mac is busy (processor 95%, limit 85%)" in kitchen.at(800)
    assert len(kitchen.did("test-release")) == tried
    kitchen.processor(39)
    kitchen.at(801)
    # Nothing tested for 12 hours: the recipe is told, so that it can take its lanes first.
    assert (kitchen.dir / "overdue").read_text() == "1"
    kitchen.at(802)
    assert kitchen.cockpit.states() == {file(commit): "released"}


def test_a_hotfix_still_gets_its_round_and_a_failure_names_the_way_back(kitchen):
    good = git(kitchen.apps[0], "rev-parse", "HEAD")
    kitchen.at(0)
    kitchen.at(1)
    kitchen.tell("round-rc", "75")
    hotfix = kitchen.merge()
    kitchen.at(20)
    kitchen.at(21)
    kitchen.cockpit.builds[file(hotfix)].update(state="hotfix", out=True)  # Igor's word, given at the Cockpit
    newer = kitchen.merge()
    kitchen.tell("round-waits")
    kitchen.at(40, settle=False)
    kitchen.tell("round-rc", "1")
    kitchen.untell("round-waits")
    kitchen.settle()
    kitchen.tell("round-rc", "0")
    kitchen.at(50)
    kitchen.at(51)
    states = kitchen.cockpit.states()
    assert [states[file(c)] for c in (good, hotfix, newer)] == ["released", "failed", "released"]
    [text] = kitchen.notices().values()
    assert text.count("---") == 1 and file(hotfix) in text
    assert "after it was already out" in text and "install build 212 from the builds page over it" in text


@pytest.mark.parametrize("busy", [True, False])
def test_one_round_runs_at_a_time_and_the_short_ones_go_first(kitchen, busy):
    kitchen.apps.append(kitchen.app("oven"))
    rounds = kitchen.tmp / "state/rounds.json"
    kitchen.at(0)
    kitchen.at(1)
    kitchen.at(2)
    st = json.loads(rounds.read_text())
    st["apps"]["timer"]["seconds"], st["apps"]["oven"]["seconds"] = 4600, 60  # as measured on their last rounds
    rounds.write_text(json.dumps(st))
    # Both have a new build while another watcher's round runs.
    timer, oven = kitchen.merge("timer"), kitchen.merge("oven")
    everyones = kitchen.tmp / "home/tmp/agent/locks/test-release.lock"
    before = kitchen.did("test-release")
    if busy:
        with open(everyones, "a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX)
            assert "another watcher's round is running" in kitchen.at(20, OTA_ROUND_LOCK=str(kitchen.tmp / "mine"))
            assert kitchen.did("test-release") == before
    kitchen.tell("round-waits")
    kitchen.at(21 if busy else 20, settle=False)
    kitchen.at(22, settle=False)
    until(lambda: kitchen.did("test-release") != before, "a round")
    assert kitchen.did("test-release")[len(before):] == [("oven", oven)]
    kitchen.untell("round-waits")
    kitchen.settle()
    kitchen.at(23)
    assert kitchen.did("test-release")[len(before):] == [("oven", oven), ("timer", timer)]


def test_a_cockpit_that_does_not_answer_gets_the_build_and_the_release_later(kitchen):
    commit = git(kitchen.apps[0], "rev-parse", "HEAD")
    kitchen.cockpit.down = True
    assert "not confirmed" in kitchen.at(0)
    tries = len(kitchen.cockpit.asked)
    assert kitchen.at(9) == "" and len(kitchen.cockpit.asked) == tries
    kitchen.cockpit.down = False
    kitchen.at(10)
    assert kitchen.cockpit.states() == {file(commit): "released"}
    assert kitchen.did("ota") == kitchen.did("test-release") == [("timer", commit)]


def test_a_refused_token_is_told_once_and_goes_nowhere_else(kitchen):
    commit = git(kitchen.apps[0], "rev-parse", "HEAD")
    kitchen.cockpit.token = "a new one"
    for minute in (0, 10, 70):
        kitchen.at(minute)
    [text] = kitchen.notices().values()
    assert text.count("---") == 1 and "token" in text and TOKEN not in text
    kitchen.cockpit.token = TOKEN
    elsewhere = Cockpit()
    kitchen.cockpit.redirect = elsewhere.address + "/builds/x"
    kitchen.at(130)
    assert kitchen.cockpit.asked[-1][0] == "POST" and elsewhere.asked == []
    elsewhere.server.shutdown()
    kitchen.cockpit.redirect = ""
    kitchen.at(190)
    assert kitchen.cockpit.states() == {file(commit): "released"}


@pytest.mark.parametrize("thread", [False, True])
def test_an_older_ota_build_cannot_publish_a_build_that_must_be_held(kitchen, thread):
    commit = git(kitchen.apps[0], "rev-parse", "HEAD")
    kitchen.tell("old-kit", "yes")
    if thread:
        kitchen.tell("thread", "t-9")
    remote = kitchen.tmp / "remote"
    (remote / "held").mkdir(parents=True)
    for name, body in fake_transport(remote, kitchen.tmp / "down", kitchen.tmp / "sent").items():
        path = kitchen.tmp / "bin" / name
        path.write_text(body)
        path.chmod(0o755)
    kitchen.env.update(REMOTE_SCRIPT=str(SCRIPT.parent / "ota-remote.sh"), OTA_HOST="builds-host", OTA_DIR="held")
    kitchen.tell("round-waits")
    kitchen.at(0, settle=False)
    assert kitchen.cockpit.states() == {file(commit): "held"} and kitchen.notices() == {}
    assert not list((remote / "held").iterdir())
    assert (kitchen.tmp / "sent").exists() != thread
    kitchen.untell("round-waits")


def test_without_a_way_to_hold_it_nothing_is_built(kitchen):
    (kitchen.tmp / "sign-in/token").unlink()
    assert "must be held" in kitchen.at(0)
    assert kitchen.did("ota") == [] and kitchen.notices() == {}


def test_a_build_that_fails_leaves_the_one_before_it_to_be_tested(kitchen):
    kitchen.tell("round-rc", "75")
    good = git(kitchen.apps[0], "rev-parse", "HEAD")
    kitchen.at(0)
    kitchen.merge()
    kitchen.tell("build-rc", "1")
    kitchen.tell("round-rc", "0")
    kitchen.at(20)
    kitchen.at(30)
    kitchen.at(31)
    assert kitchen.cockpit.states() == {file(good): "released"}
    [text] = kitchen.notices().values()
    assert "publishing main" in text and "failed (1)" in text


def test_a_test_that_passed_on_its_second_try_releases_and_is_named_once(kitchen):
    first = git(kitchen.apps[0], "rev-parse", "HEAD")
    kitchen.tell("round-notes", "flaky: TimerTests/ticks\nskipped: MicTests/hears (the Mac was locked)\n")
    kitchen.at(0)
    kitchen.at(1)
    second = kitchen.merge()
    kitchen.at(20)
    kitchen.at(21)
    assert set(kitchen.cockpit.states().values()) == {"released"} and first != second
    [text] = kitchen.notices().values()
    assert text.count("---") == 1
    assert "to repair: TimerTests/ticks" in text and "to run later: MicTests/hears (the Mac was locked)" in text


def test_a_round_that_never_ends_is_stopped_and_has_failed(kitchen):
    commit = git(kitchen.apps[0], "rev-parse", "HEAD")
    kitchen.tell("round-waits")
    kitchen.tell("cleanup", "yes")
    kitchen.at(0, OTA_ROUND_TIMEOUT="1")
    assert (kitchen.dir / "cleaned").exists()
    kitchen.at(1)
    assert kitchen.cockpit.states() == {file(commit): "failed"}
    [text] = kitchen.notices().values()
    assert "did not finish within 1 s" in text


def test_a_restart_during_refusal_keeps_the_failed_verdict(kitchen):
    commit = git(kitchen.apps[0], "rev-parse", "HEAD")
    kitchen.tell("round-rc", "1")
    kitchen.tell("round-waits")
    kitchen.at(0, settle=False)
    kitchen.untell("round-waits")
    kitchen.settle()
    result = kitchen.tmp / "state/round-result.json"
    verdict = result.read_bytes()
    crash = """
import os, runpy, sys
main = runpy.run_path(sys.argv[1])["main"]
main.__globals__["call"] = lambda *args, **kwargs: os._exit(88)
main(["step"])
"""
    out = subprocess.run([sys.executable, "-c", crash, str(SCRIPT.parent / "test-rounds.py")],
                         env=kitchen.env, timeout=30)
    assert out.returncode == 88
    result.write_bytes(verdict)
    kitchen.tell("round-rc", "0")
    kitchen.at(1)
    kitchen.at(2)
    assert kitchen.did("test-release") == [("timer", commit)]
    assert kitchen.cockpit.states() == {file(commit): "failed"}


@pytest.mark.parametrize("rc, state", [("0", "released"), ("1", "failed")])
@pytest.mark.parametrize("outage", ["upload", "decision"])
@pytest.mark.parametrize("missing, ready", [("zip", "ipa"), ("ipa", "zip")])
def test_each_package_gets_its_verdict_during_a_sibling_outage(kitchen, rc, state, outage, missing, ready):
    commit = git(kitchen.apps[0], "rev-parse", "HEAD")
    blocked, available = file(commit, missing), file(commit, ready)
    kitchen.tell("made", "ipa zip")
    kitchen.tell("round-rc", rc)
    kitchen.tell("round-waits")
    action = "release" if rc == "0" else "refuse"
    key = blocked if outage == "upload" else (action, blocked)
    kitchen.cockpit.answers[key] = (503, {})
    kitchen.at(0, settle=False)
    if rc == "1":
        kitchen.cockpit.builds[available].update(state="hotfix", out=True)
    kitchen.untell("round-waits")
    kitchen.settle()
    kitchen.at(1)
    expected = {available: state}
    if outage == "decision":
        expected[blocked] = "held"
    assert kitchen.cockpit.states() == expected
    told = kitchen.notices()
    del kitchen.cockpit.answers[key]
    kitchen.at(10 if outage == "upload" else 11)
    assert kitchen.cockpit.states() == {available: state, blocked: state}
    assert kitchen.did("test-release") == [("timer", commit)]
    if rc == "1":
        # The way back is told at once, not when the other package's outage ends.
        assert told == kitchen.notices()
        [text] = told.values()
        assert text.count("---") == 1 and available in text and blocked not in text
        assert ("mac-update.sh back com.example.kitchen\n" in text) == (ready == "zip")
    else:
        assert kitchen.notices() == {}


@pytest.mark.parametrize("launch", ["crash", "unrecorded", "failed"])
def test_restart_at_runner_launch(kitchen, launch):
    commit = git(kitchen.apps[0], "rev-parse", "HEAD")
    kitchen.tell("round-rc", "1")
    lock = kitchen.tmp / "home/tmp/agent/locks/test-release.lock"
    lock.parent.mkdir(parents=True)
    with open(lock, "a") as held:
        fcntl.flock(held, fcntl.LOCK_EX)
        kitchen.at(0)
    crash = """
import os, runpy, subprocess, sys
main = runpy.run_path(sys.argv[1])["main"]
spawn = subprocess.Popen
def launch(*args, **kwargs):
    if "_round" not in args[0]:
        return spawn(*args, **kwargs)
    if sys.argv[2] == "failed":
        raise OSError("runner unavailable")
    spawn(*args, **kwargs).wait(timeout=30)
    os._exit(88)
subprocess.Popen = launch
main(["step"])
"""
    out = subprocess.run([sys.executable, "-c", crash, str(SCRIPT.parent / "test-rounds.py"), launch],
                         env=kitchen.env, timeout=40)
    state = kitchen.tmp / "state/rounds.json"
    saved = json.loads(state.read_text())
    build = saved["apps"]["timer"]["builds"][0]
    if launch == "failed":
        assert out.returncode == 0 and saved["running"] is None and build["round"] is None
        kitchen.at(1)
        kitchen.at(2)
    else:
        assert out.returncode == 88
        assert saved["running"] == {"app": "timer", "commit": commit} and build["round"] == "running"
        if launch == "unrecorded":
            saved["running"] = build["round"] = None
            state.write_text(json.dumps(saved))
        kitchen.tell("round-rc", "0")
        kitchen.at(1)
    assert kitchen.cockpit.states() == {file(commit): "failed"}
    assert kitchen.did("test-release") == [("timer", commit)]


@pytest.mark.parametrize("lost", [False, True])
def test_hotfix_discovery_before_ranking_or_expiry(kitchen, lost):
    commit = git(kitchen.apps[0], "rev-parse", "HEAD")
    lock = kitchen.tmp / "home/tmp/agent/locks/test-release.lock"
    lock.parent.mkdir(parents=True)
    with open(lock, "a") as held:
        fcntl.flock(held, fcntl.LOCK_EX)
        if lost:
            kitchen.cockpit.answers[file(commit)] = (503, {})
        kitchen.at(0)
        kitchen.cockpit.builds[file(commit)] = {"state": "hotfix", "out": True}
        if lost:
            kitchen.merge()
            kitchen.at(2)
    kitchen.apps.append(kitchen.app("oven"))
    kitchen.apps.reverse()
    kitchen.tell("round-waits")
    kitchen.at(6, settle=False)
    until(lambda: kitchen.did("test-release"), "the first round")
    assert kitchen.did("test-release") == [("timer", commit)]
    kitchen.untell("round-waits")
    kitchen.settle()


@pytest.mark.parametrize("action, status, state, wrong_file", [
    ("release", 200, "held", False), ("refuse", 409, "failed", False), ("refuse", 200, "released", False),
    ("release", 200, "released", True), ("refuse", 200, "failed", True),
])
def test_only_a_matching_decision_finishes_a_package(kitchen, action, status, state, wrong_file):
    commit = git(kitchen.apps[0], "rev-parse", "HEAD")
    if action == "refuse":
        kitchen.tell("round-rc", "1")
    kitchen.tell("round-waits")
    kitchen.at(0, settle=False)
    answered = "other.ipa" if wrong_file else file(commit)
    kitchen.cockpit.answers[action] = (status, {"ok": True, "file": answered, "state": state,
                                               "went_out": True, "platform": "ios"})
    kitchen.untell("round-waits")
    kitchen.settle()
    assert "not confirmed" in kitchen.at(1)
    assert kitchen.notices() == {}
    del kitchen.cockpit.answers[action]
    kitchen.at(10)
    assert kitchen.cockpit.states() == {file(commit): "held"}
    kitchen.at(11)
    assert kitchen.cockpit.states() == {file(commit): "failed" if action == "refuse" else "released"}


def test_bad_upload_confirmation_and_missing_rollback_number(kitchen):
    commit = git(kitchen.apps[0], "rev-parse", "HEAD")
    kitchen.tell("round-rc", "1")
    kitchen.cockpit.answers[file(commit)] = (201, {"ok": True, "file": "other.ipa", "state": "held"})
    assert "not confirmed" in kitchen.at(0)
    kitchen.cockpit.answers["refuse"] = (200, {"ok": True, "file": file(commit), "state": "failed",
                                               "went_out": True, "platform": "ios", "offered": ["bad"]})
    del kitchen.cockpit.answers[file(commit)]
    kitchen.at(10)
    [text] = kitchen.notices().values()
    assert "builds page has the way back" in text


def test_a_release_while_the_next_round_runs_keeps_its_clock(kitchen):
    kitchen.tell("round-waits")
    kitchen.at(0, settle=False)
    kitchen.untell("round-waits")
    kitchen.settle()
    kitchen.cockpit.down = True
    kitchen.tell("round-waits")
    kitchen.merge()
    kitchen.at(1, settle=False)
    kitchen.cockpit.down = False
    kitchen.at(11, settle=False)
    kitchen.tell("round-rc", "75")
    kitchen.untell("round-waits")
    kitchen.settle()
    kitchen.at(12)
    kitchen.at(721)
    assert (kitchen.dir / "overdue").read_text() == "1"


@pytest.mark.parametrize("what", ["build-rc", "round-rc"])
def test_only_a_release_stops_the_12_hour_clock(kitchen, what):
    kitchen.tell(what, "1")
    kitchen.at(0)
    kitchen.at(1)
    kitchen.untell(what)
    kitchen.merge()
    kitchen.at(730)
    assert (kitchen.dir / "overdue").read_text() == "1"
    kitchen.at(731)
    kitchen.merge()
    kitchen.at(1500)
    assert (kitchen.dir / "overdue").read_text() == "0"


def test_legacy_build_clears_an_inherited_hold(kitchen):
    kitchen.tell("recipes", "ota")
    kitchen.at(0, OTA_HOLD="1")
    assert kitchen.did("ota") and not kitchen.did("hold-1")


def test_a_private_recipe_holds_the_build_too(kitchen):
    commit = git(kitchen.apps[0], "rev-parse", "HEAD")
    kitchen.tell("recipes", "ota")
    kitchen.tell("private", "test-release")
    kitchen.tell("round-waits")
    kitchen.at(0, settle=False)
    assert kitchen.cockpit.states() == {file(commit): "held"} and kitchen.did("hold-1") == [("timer", commit)]
    kitchen.untell("round-waits")
    kitchen.settle()


@pytest.mark.parametrize("rc, state", [("0", "released"), ("1", "failed")])
def test_a_round_quicker_than_its_build_never_lets_an_older_build_have_the_next(kitchen, rc, state):
    # "Each round takes only the newest build."
    older = git(kitchen.apps[0], "rev-parse", "HEAD")
    lock = kitchen.tmp / "home/tmp/agent/locks/test-release.lock"
    lock.parent.mkdir(parents=True)
    with open(lock, "a") as held:
        fcntl.flock(held, fcntl.LOCK_EX)
        kitchen.at(0)
    newest = kitchen.merge()
    kitchen.tell("round-rc", rc)
    kitchen.tell("build-waits")
    env = {**kitchen.env, "OTA_WATCH_NOW": str(kitchen.t0 + 1200)}
    watcher = subprocess.Popen(kitchen.command(), env=env)
    try:
        until(lambda: kitchen.did("tested"), "the round to end while the build goes on")
        kitchen.settle()
        step = [sys.executable, str(SCRIPT.parent / "test-rounds.py"), "step"]
        subprocess.run(step, env=env, check=True, timeout=30)
        kitchen.settle()
    finally:
        kitchen.untell("build-waits")
        watcher.wait(30)
    kitchen.at(30)
    kitchen.at(31)
    assert kitchen.did("test-release") == [("timer", newest)]
    assert kitchen.cockpit.states() == {file(older): "held", file(newest): state}


def test_a_hotfix_of_two_packages_is_told_once_for_each(kitchen):
    commit = git(kitchen.apps[0], "rev-parse", "HEAD")
    kitchen.tell("made", "ipa zip")
    kitchen.tell("round-rc", "1")
    kitchen.tell("round-waits")
    kitchen.at(0, settle=False)
    for build in kitchen.cockpit.builds.values():
        build.update(state="hotfix", out=True)
    kitchen.untell("round-waits")
    kitchen.settle()
    kitchen.at(1)
    kitchen.at(2)
    texts = kitchen.notices().values()
    assert [text.count("---") for text in texts] == [1, 1]
    assert {f for f in kitchen.cockpit.states() for text in texts if f in text.splitlines()[0]} == {
        file(commit), file(commit, "zip")}


def test_a_recipe_that_ends_just_as_it_is_stopped_is_no_error():
    # macOS refuses a signal (EPERM) to a group whose processes are dead and not yet reaped.
    stop = """
import os, runpy, subprocess, sys, time
stop_group = runpy.run_path(sys.argv[1])["stop_group"]
recipe = subprocess.Popen(["true"], start_new_session=True)
try:
    while True:
        os.killpg(recipe.pid, 0)
        time.sleep(0.01)
except PermissionError:
    pass
stop_group(recipe)
"""
    out = subprocess.run([sys.executable, "-c", stop, str(SCRIPT.parent / "test-rounds.py")], timeout=30,
                         capture_output=True, text=True)
    assert out.returncode == 0, out.stderr


@pytest.mark.parametrize("status", [409, 422])
def test_a_build_the_cockpit_will_not_take_is_told_once_and_not_sent_again(kitchen, status):
    commit = git(kitchen.apps[0], "rev-parse", "HEAD")
    kitchen.cockpit.answers[file(commit)] = (status, {"error": "its build number is not a number"})
    for minute in (0, 1, 11, 80):
        kitchen.at(minute)
    [text] = kitchen.notices().values()
    assert text.count("---") == 1 and file(commit) in text and "its build number is not a number" in text
    assert [method for method, *_ in kitchen.cockpit.asked].count("PUT") == 1


def test_an_answer_that_is_cut_off_is_asked_for_again(kitchen):
    commit = git(kitchen.apps[0], "rev-parse", "HEAD")
    kitchen.cockpit.cut = True
    assert "not confirmed" in kitchen.at(0)
    kitchen.cockpit.cut = False
    kitchen.at(10)
    assert kitchen.cockpit.states() == {file(commit): "released"}


def test_a_shaky_test_is_named_when_the_round_failed_too(kitchen):
    kitchen.tell("round-rc", "1")
    kitchen.tell("round-notes", "failed: TimerTests/rings\nflaky: TimerTests/ticks\n")
    kitchen.at(0)
    kitchen.at(1)
    [text] = kitchen.notices().values()
    assert "What failed: TimerTests/rings" in text and "to repair: TimerTests/ticks" in text


def test_the_first_package_released_ends_the_wait_for_a_tested_build(kitchen):
    commit = git(kitchen.apps[0], "rev-parse", "HEAD")
    kitchen.tell("made", "ipa zip")
    kitchen.cockpit.answers[file(commit, "zip")] = (503, {})
    kitchen.at(0)
    kitchen.at(1)
    assert kitchen.cockpit.states() == {file(commit): "released"}
    kitchen.merge()
    kitchen.at(730)  # 12 hours after the first build, 10 minutes after the second
    assert (kitchen.dir / "overdue").read_text() == "0"


def test_a_package_lost_after_main_moved_does_not_keep_its_build_waiting(kitchen):
    lost = git(kitchen.apps[0], "rev-parse", "HEAD")
    kitchen.cockpit.answers[file(lost)] = (503, {})
    kitchen.tell("round-waits")
    kitchen.at(0, settle=False)
    newer = kitchen.merge()
    kitchen.at(20, settle=False)
    [package] = (kitchen.tmp / "state/timer/checkout/build/ota").glob(f"*{lost[:8]}.ipa")
    package.unlink()
    kitchen.untell("round-waits")
    kitchen.settle()
    for minute in (80, 81, 82):
        kitchen.at(minute)
    assert kitchen.cockpit.states() == {file(newer): "released"}
    st = json.loads((kitchen.tmp / "state/rounds.json").read_text())["apps"]["timer"]
    assert st["builds"] == [] and st["untested_since"] is None


def test_a_package_lost_before_the_next_build_is_queued_still_gets_its_verdict(kitchen):
    lost = git(kitchen.apps[0], "rev-parse", "HEAD")
    kitchen.cockpit.answers[file(lost)] = (503, {})
    kitchen.tell("round-rc", "1")
    kitchen.at(0)
    kitchen.step(1)
    [package] = (kitchen.tmp / "state/timer/checkout/build/ota").glob(f"*{lost[:8]}.ipa")
    package.unlink()
    newer = kitchen.merge()
    kitchen.step(10)  # the watcher has not seen the merge yet
    assert kitchen.notices() == {}
    kitchen.tell("round-rc", "0")
    kitchen.at(20)
    kitchen.at(21)
    [text] = kitchen.notices().values()
    assert f"{lost[:8]} failed its full test round" in text
    assert kitchen.cockpit.states() == {file(newer): "released"}


def test_a_build_put_off_for_a_busy_mac_gets_no_round_until_it_is_built(kitchen):
    commit = git(kitchen.apps[0], "rev-parse", "HEAD")
    kitchen.processor(95)
    with kitchen.another_watchers_round():
        assert "the Mac is busy (processor 95%, limit 90%)" in kitchen.at(0)
    kitchen.step(1)
    assert kitchen.did("ota") == kitchen.did("test-release") == []
    kitchen.processor(39)
    kitchen.at(2)
    kitchen.at(3)
    assert kitchen.did("ota") == kitchen.did("test-release") == [("timer", commit)]
    assert kitchen.cockpit.states() == {file(commit): "released"}


def test_a_build_whose_round_has_begun_is_made_on_a_busy_mac(kitchen):
    commit = git(kitchen.apps[0], "rev-parse", "HEAD")
    kitchen.at(0, OTA_WATCH_MAX_CPU="39")
    kitchen.at(1)
    assert kitchen.cockpit.states() == {file(commit): "released"}


@pytest.mark.parametrize("begun", [True, False])
def test_main_moves_while_another_app_builds(kitchen, begun):
    # "The tested build goes out even if main has moved", and "each round takes only the newest build".
    kitchen.apps.append(kitchen.app("oven"))  # equal so far, so the first round is oven's, by name
    second = "oven" if begun else "timer"
    if not begun:
        kitchen.apps.reverse()
    old = git(kitchen.tmp / second, "rev-parse", "HEAD")
    kitchen.tell("build-waits")
    with contextlib.nullcontext() if begun else kitchen.another_watchers_round():
        watcher = subprocess.Popen(kitchen.command(), env={**kitchen.env, "OTA_WATCH_NOW": str(kitchen.t0)})
        try:
            until(lambda: kitchen.did("ota") and (kitchen.did("tested") or not begun), "the first build and round")
            new = kitchen.merge(second)
        finally:
            kitchen.untell("build-waits")
            watcher.wait(60)
    kitchen.settle()
    # bug-bbyt: what main is at the app's turn is built then, not in the next pass.
    assert [commit for app, commit in kitchen.did("ota") if app == second] == [old if begun else new]
    for minute in (20, 21, 22):
        kitchen.at(minute)
    states = kitchen.cockpit.states()
    assert states.get(file(old, app=second)) == ("released" if begun else None)
    assert states[file(new, app=second)] == "released"
    assert ((second, old) in kitchen.did("test-release")) == begun


def test_a_mac_too_busy_to_build_is_reported_and_its_wait_counts(kitchen):
    kitchen.processor(95)
    kitchen.at(0)
    kitchen.merge()
    kitchen.at(100)
    kitchen.at(179)
    assert kitchen.notices() == {}
    kitchen.at(181)
    kitchen.merge()
    kitchen.at(300)
    [text] = kitchen.notices().values()
    assert text.count("---") == 1 and "waited 3 hours" in text and "the Mac is busy (processor 95%" in text
    assert kitchen.did("ota") == kitchen.did("test-release") == []
    kitchen.processor(39)
    kitchen.at(721)
    assert (kitchen.dir / "overdue").read_text() == "1"


# bug-el4b: rounds start under 85 percent, or the limit that is set; a build may start where a round still waits.
@pytest.mark.parametrize("used, setting, starts", [(0, {}, True), (84, {}, True), (85, {}, False), (89, {}, False),
                                                   (50, {"OTA_ROUND_MAX_CPU": "50"}, False)])
def test_a_round_starts_only_under_its_own_lower_limit(kitchen, used, setting, starts):
    commit = git(kitchen.apps[0], "rev-parse", "HEAD")
    kitchen.processor(used)
    said = kitchen.at(0, **setting)
    assert f"processor {used}%, limit {setting.get('OTA_ROUND_MAX_CPU', 85)}%" in said
    assert kitchen.did("ota") == [("timer", commit)]
    assert kitchen.did("test-release") == ([("timer", commit)] if starts else [])


def test_a_reading_that_cannot_be_taken_stops_no_round(kitchen):
    # bug-el4b: "A reading that cannot be taken must not stop builds for ever".
    (kitchen.tmp / "bin/iostat").write_text("#!/bin/bash\nexit 1\n")
    said = kitchen.at(0)
    assert any("is in its full test round" in line and "processor use unknown: " in line
               for line in said.splitlines())
    assert len(kitchen.did("test-release")) == 1


def test_the_apps_own_round_is_not_a_wait_for_one(kitchen):
    kitchen.tell("round-waits")
    kitchen.at(0, settle=False)
    kitchen.merge()
    kitchen.at(170, settle=False)
    kitchen.at(181, settle=False)
    assert kitchen.notices() == {}
    kitchen.untell("round-waits")
    kitchen.settle()
    with kitchen.another_watchers_round():
        kitchen.at(182)
        kitchen.at(349)
        assert kitchen.notices() == {}
        kitchen.at(351)
    [text] = kitchen.notices().values()
    assert "waited 3 hours" in text and "another watcher's round is running" in text


def test_a_newer_build_takes_over_the_wait_of_one_whose_round_found_no_room(kitchen):
    kitchen.tell("round-rc", "75")
    kitchen.tell("round-waits")
    kitchen.at(0, settle=False)
    kitchen.merge()
    kitchen.at(100, settle=False)
    kitchen.untell("round-waits")
    kitchen.settle()
    with kitchen.another_watchers_round():
        kitchen.at(101)
        assert kitchen.notices() == {}
        kitchen.at(181)
    [text] = kitchen.notices().values()
    assert "waited 3 hours" in text


def test_a_wait_for_another_apps_round_names_that_app(kitchen):
    kitchen.apps.append(kitchen.app("oven"))
    kitchen.tell("round-waits")
    kitchen.at(0, settle=False)
    kitchen.at(181, settle=False)
    [text] = kitchen.notices().values()
    assert text.startswith("timer: ") and "oven's round is running" in text
    kitchen.untell("round-waits")
    kitchen.settle()


# ---- A build that is put back after its round began (bug-hk85) ----


@pytest.mark.parametrize("ended", [True, False])
@pytest.mark.parametrize("put_back", ["busy lane", "stopped watcher"])
def test_a_round_is_not_lost_when_main_moves_before_its_build_is_made(kitchen, put_back, ended):
    tested = git(kitchen.apps[0], "rev-parse", "HEAD")
    kitchen.tell("round-waits")
    if put_back == "busy lane":
        kitchen.tell("build-rc", "75")
        kitchen.at(0, settle=False)
        kitchen.untell("build-rc")
    else:
        kitchen.tell("build-waits")
        watcher = kitchen.start()
        until(lambda: kitchen.did("test-release") and kitchen.did("ota"), "the round and the build")
        kitchen.kill(watcher)
        kitchen.untell("build-waits")
    if ended:
        kitchen.untell("round-waits")
        kitchen.settle()
    newer = kitchen.merge()
    kitchen.at(20, settle=False)
    assert kitchen.did("ota") == [("timer", tested)] * 2
    assert kitchen.cockpit.states() == {file(tested): "released" if ended else "held"}
    if not ended:
        kitchen.untell("round-waits")
        kitchen.settle()
    for minute in (21, 22):
        kitchen.at(minute)
    assert kitchen.cockpit.states() == {file(tested): "released", file(newer): "released"}
    assert kitchen.did("test-release") == [("timer", tested), ("timer", newer)]
    assert kitchen.did("ota") == [("timer", tested), ("timer", tested), ("timer", newer)]


def test_a_round_is_not_lost_when_main_moves_before_its_missing_package_is_made_again(kitchen):
    tested = git(kitchen.apps[0], "rev-parse", "HEAD")
    kitchen.cockpit.answers[file(tested)] = (503, {})
    kitchen.at(0)
    [package] = (kitchen.tmp / "state/timer/checkout/build/ota").glob("*.ipa")
    package.unlink()
    kitchen.step(10)
    del kitchen.cockpit.answers[file(tested)]
    newer = kitchen.merge()
    for minute in (20, 21, 22):
        kitchen.at(minute)
    assert kitchen.cockpit.states() == {file(tested): "released", file(newer): "released"}
    assert kitchen.did("test-release") == [("timer", tested), ("timer", newer)]


def test_a_failed_round_is_told_without_making_its_build_once_main_has_moved(kitchen):
    failed = git(kitchen.apps[0], "rev-parse", "HEAD")
    kitchen.tell("build-rc", "75")
    kitchen.tell("round-rc", "1")
    kitchen.at(0)
    kitchen.untell("build-rc")
    kitchen.untell("round-rc")
    newer = kitchen.merge()
    kitchen.at(20)
    kitchen.at(21)
    [text] = kitchen.notices().values()
    assert text.count("---") == 1 and f"{failed[:8]} failed its full test round" in text
    assert kitchen.did("ota") == kitchen.did("test-release") == [("timer", failed), ("timer", newer)]
    assert kitchen.cockpit.states() == {file(newer): "released"}


def test_a_failed_round_whose_build_is_not_made_never_lets_an_older_build_have_the_next(kitchen):
    waiting = git(kitchen.apps[0], "rev-parse", "HEAD")
    with kitchen.another_watchers_round():
        kitchen.at(0)
    failed = kitchen.merge()
    kitchen.tell("build-rc", "75")
    kitchen.tell("round-rc", "1")
    kitchen.at(20)
    kitchen.untell("build-rc")
    kitchen.untell("round-rc")
    newer = kitchen.merge(minute=39)
    assert "merged 60 s ago" in kitchen.at(40)
    assert kitchen.did("test-release") == [("timer", failed)]
    for minute in (50, 51, 52):
        kitchen.at(minute)
    assert kitchen.did("test-release") == [("timer", failed), ("timer", newer)]
    assert kitchen.did("ota") == [("timer", waiting), ("timer", failed), ("timer", newer)]
    assert kitchen.cockpit.states() == {file(waiting): "held", file(newer): "released"}
    [text] = kitchen.notices().values()
    assert text.count("---") == 1 and f"{failed[:8]} failed its full test round" in text


@pytest.mark.parametrize("end", ["no room", "cut off"])
def test_a_round_without_a_verdict_leaves_the_next_one_to_the_newest_build(kitchen, end):
    older = git(kitchen.apps[0], "rev-parse", "HEAD")
    kitchen.tell("build-rc", "75")
    if end == "no room":
        kitchen.tell("round-rc", "75")
        kitchen.at(0)
        kitchen.untell("round-rc")
    else:
        kitchen.tell("round-waits")
        kitchen.at(0, settle=False)
        until(lambda: kitchen.did("test-release"), "the round")
        kitchen.cut_off()
        kitchen.untell("round-waits")
    kitchen.untell("build-rc")
    newer = kitchen.merge()
    kitchen.at(20)
    kitchen.at(21)
    assert kitchen.did("ota") == kitchen.did("test-release") == [("timer", older), ("timer", newer)]
    assert kitchen.cockpit.states() == {file(newer): "released"}


def test_a_build_put_back_for_a_busy_lane_gets_no_round_until_it_is_tried_again(kitchen):
    commit = git(kitchen.apps[0], "rev-parse", "HEAD")
    kitchen.tell("build-rc", "75")
    with kitchen.another_watchers_round():
        kitchen.at(0)
    kitchen.step(1)  # as beside another app's build
    assert kitchen.did("test-release") == []
    kitchen.untell("build-rc")
    kitchen.processor(80)
    out = kitchen.at(2)
    assert any("publishing" in line and "processor 80%, limit 90%" in line for line in out.splitlines())
    kitchen.at(3)
    assert kitchen.did("test-release") == [("timer", commit)]
    assert kitchen.cockpit.states() == {file(commit): "released"}


def test_an_unfinished_build_without_a_round_leaves_it_to_mains_newer_one(kitchen):
    older = git(kitchen.apps[0], "rev-parse", "HEAD")
    kitchen.tell("build-waits")
    with kitchen.another_watchers_round():
        watcher = kitchen.start()
        until(lambda: kitchen.did("ota"), "the build")
        kitchen.kill(watcher)
    kitchen.untell("build-waits")
    newer = kitchen.merge(minute=19)
    assert "merged 60 s ago" in kitchen.at(20)  # not quiet yet, so nothing is queued in its place
    assert kitchen.did("test-release") == []
    kitchen.at(30)
    kitchen.at(31)
    assert kitchen.did("ota") == [("timer", older), ("timer", newer)]
    assert kitchen.did("test-release") == [("timer", newer)]


def test_a_build_that_is_put_back_for_12_hours_makes_way_for_main(kitchen):
    # What main has now may be the repair of what puts the build back.
    stuck = git(kitchen.apps[0], "rev-parse", "HEAD")
    kitchen.tell("build-rc", "75")
    kitchen.at(0)
    newer = kitchen.merge()
    kitchen.at(719)
    assert kitchen.did("ota") == [("timer", stuck)] * 2
    kitchen.untell("build-rc")
    kitchen.at(720)
    kitchen.at(721)
    assert kitchen.did("ota")[2:] == [("timer", newer)]
    assert kitchen.cockpit.states() == {file(newer): "released"}
