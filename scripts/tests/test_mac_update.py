"""Story 107: the helper that keeps a Mac's apps on the newest tested build, run for real against a Cockpit stand-in that
serves its contract's rows, with small signed bundles in a scratch Applications. Nothing here reads or changes
/Applications, a keychain or what macOS has registered."""

import contextlib
import ctypes
import fcntl
import functools
import hashlib
import http.server
import json
import os
import plistlib
import select
import shutil
import signal
import subprocess
import sys
import threading
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parent))
from local_server import LocalServer  # noqa: E402

ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "scripts" / "mac-update.sh"
SOURCES = [*sorted((ROOT / "Tools" / "mac-update").glob("*.swift")), ROOT / "Sources/BugKit/MacUpdateShared.swift"]
# Each test run uses its own bundle id across all its copies.
APP = f"com.example.kitchen{os.getpid()}"
pytestmark = pytest.mark.skipif(sys.platform != "darwin", reason="needs macOS's codesign and swiftc")


@pytest.fixture(scope="session")
def helper(tmp_path_factory):
    """The helper, built to take its places from the environment and to accept builds no team signed."""
    out = tmp_path_factory.mktemp("helper") / "mac-update"
    subprocess.run(["xcrun", "swiftc", "-D", "UPDATE_TEST", *map(str, SOURCES), "-o", str(out)], check=True, timeout=300)
    return out


@pytest.fixture(scope="session")
def late(tmp_path_factory):
    """A program that stays open, for the app, and a library that starts the app's work at a moment inside the helper's
    run. The library only wraps two calls the helper makes, so the helper itself has no part for this."""
    folder = tmp_path_factory.mktemp("late")
    (folder / "stays-open.c").write_text("#include <unistd.h>\nint main(void) { return pause(); }\n")
    (folder / "starts-work.c").write_text(r"""
#include <notify.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

// Where System Integrity Protection is off, as on GitHub's Macs, the helper's ditto would inherit the library too, and
// Apple's own programs are built for arm64e and refuse it.
__attribute__((constructor)) static void only_in_the_helper(void) { unsetenv("DYLD_INSERT_LIBRARIES"); }

static void reached(const char *moment) {
  static int token;
  if (token || strcmp(moment, getenv("WORK_STARTS"))) return;
  notify_register_check(getenv("BUSY_SIGNAL"), &token);
  notify_set_state(token, 1);
}

static int renames(const char *from, const char *to, unsigned int flags) {
  int result = renamex_np(from, to, flags);
  if (!strcmp(strrchr(to, '/'), "/next")) reached("build beside the app");
  return result;
}

// launchd is among the last processes macOS lists, so the app has been asked by then. The helper asks everyone before
// the download and again before the swap.
static uint32_t asks(const char *name, int *token) {
  static int launchd;
  if (strstr(name, ".1.bugkit.busy") && ++launchd == 2) reached("others being asked");
  return notify_register_check(name, token);
}

__attribute__((used, section("__DATA,__interpose"))) static const struct { const void *mine, *theirs; } calls[] = {
  {renames, renamex_np}, {asks, notify_register_check}};
""")
    program, library = folder / "stays-open", folder / "starts-work.dylib"
    subprocess.run(["xcrun", "clang", str(folder / "stays-open.c"), "-o", str(program)], check=True, timeout=60)
    subprocess.run(["xcrun", "clang", "-dynamiclib", str(folder / "starts-work.c"), "-o", str(library)], check=True,
                   timeout=60)
    return program, library


def make_app(path: Path, number: str, bundle: str = APP, entitlement: str = "com.apple.security.app-sandbox",
             program: Path = Path("/usr/bin/true")) -> Path:
    (path / "Contents/MacOS").mkdir(parents=True)
    (path / "Contents/Resources").mkdir()
    shutil.copy(program, path / "Contents/MacOS/Kitchen")
    (path / "Contents/Resources/recipes.txt").write_text(f"recipes of {number}\n")
    (path / "Contents/Info.plist").write_bytes(plistlib.dumps({
        "CFBundleIdentifier": bundle, "CFBundleExecutable": "Kitchen", "CFBundlePackageType": "APPL",
        "CFBundleVersion": number, "BugKitCommit": hashlib.sha1(number.encode()).hexdigest()}))
    rights = path.parent / f"{path.name}.entitlements"
    rights.write_bytes(plistlib.dumps({entitlement: True}))
    subprocess.run(["codesign", "--force", "--sign", "-", "--entitlements", str(rights), str(path)], check=True,
                   capture_output=True)
    return path


def number(app: Path):
    plist = app / "Contents/Info.plist"
    return plistlib.loads(plist.read_bytes())["CFBundleVersion"] if plist.exists() else None


class Mac:
    """A scratch Applications and shelf, and the Cockpit it asks."""

    def __init__(self, tmp: Path, helper: Path):
        # A name of its own: URLSession names its cache after the program, in a folder macOS picks whatever HOME says. A
        # cache that tests share grows past the full disk test's file limit.
        self.tmp, self.helper = tmp, shutil.copy(helper, tmp / f"mac-update-{os.getpid()}-{tmp.name}")
        self.web, self.rows, self.asked = tmp / "web", [], []
        self.on_package = lambda: None
        (self.web / "builds").mkdir(parents=True)
        (tmp / "Applications").mkdir()
        self.app = tmp / "Applications/Kitchen.app"
        self.shelf = tmp / "shelves" / APP
        # A home of its own, for the other files URLSession keeps: in the real one they grow past that limit too.
        self.env = {**os.environ, "BUG_KIT_CONFIG": str(tmp / "apps.json"), "UPDATE_SHELVES": str(tmp / "shelves"),
                    "CFFIXED_USER_HOME": str(tmp / "home")}
        (tmp / "home").mkdir()
        mac = self

        class Handler(http.server.SimpleHTTPRequestHandler):
            def do_GET(self):
                mac.asked.append(self.path)
                if self.path == f"/builds/index.json?bundle={APP}&platform=mac":
                    body = json.dumps({"builds": mac.rows}).encode()
                    self.send_response(200)
                    self.send_header("Content-Length", str(len(body)))
                    self.end_headers()
                    self.wfile.write(body)
                else:
                    mac.on_package()
                    super().do_GET()

            def log_message(self, *args):
                pass

        self.server = LocalServer(("127.0.0.1", 0), functools.partial(Handler, directory=str(self.web)))
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        self.address = f"http://127.0.0.1:{self.server.server_port}"
        self.configure(APP)

    def configure(self, bundle):
        (self.tmp / "apps.json").write_text(json.dumps({"cockpit": self.address, "apps": [
            {"name": "phone-only", "bundle": "com.example.phone"},
            {"name": "kitchen", "bundle": bundle, "mac": {"app": str(self.app)}}]}))

    def install(self, build: str, **options):
        make_app(self.app, build, **options)

    def offer(self, build: str, state: str = "released", app: Path | None = None, **row):
        """The Cockpit's newest row, as its docs/builds-contract.md shows a Mac build."""
        app = app or make_app(self.tmp / f"built-{build}" / "Kitchen.app", build)
        name = f"kitchen-{build}"
        package = self.web / "builds" / f"{name}.zip"
        subprocess.run(["ditto", "-c", "-k", "--keepParent", str(app), str(package)], check=True)
        self.rows.insert(0, {
            "name": name, "bundle_id": APP, "title": "Kitchen", "version": "2.0", "build": build, "dirty": False,
            "channel": "main", "built_at": "2026-12-29T17:02:11Z", "url": f"{self.address}/builds/{name}.zip",
            "size": package.stat().st_size, "sha256": hashlib.sha256(package.read_bytes()).hexdigest(),
            "state": state, "changes": None, **row})

    def __call__(self, *args, **env):
        return subprocess.run([str(self.helper), *args], capture_output=True, text=True, timeout=60,
                              env={**self.env, **env})

    @property
    def versions(self):
        return number(self.app), number(self.shelf / "previous")

    def fetched(self):
        return [p for p in self.asked if p.endswith(".zip")]


@pytest.fixture
def mac(tmp_path, helper):
    mac = Mac(tmp_path, helper)
    yield mac
    mac.server.shutdown()
    caches = subprocess.run(["getconf", "DARWIN_USER_CACHE_DIR"], check=True, capture_output=True, text=True).stdout
    shutil.rmtree(Path(caches.strip()) / mac.helper.name, ignore_errors=True)


def busy_signal(bundle: str, pid: int) -> str:
    return f"user.uid.{os.getuid()}.{bundle}.{pid}.bugkit.busy"


def busy(bundle: str):
    """What a running app that is busy tells macOS; released when the token is."""
    lib, token = ctypes.CDLL(None), ctypes.c_int()
    assert lib.notify_register_check(busy_signal(bundle, os.getpid()).encode(), ctypes.byref(token)) == 0
    assert lib.notify_set_state(token, ctypes.c_uint64(1)) == 0

    def done():
        assert lib.notify_set_state(token, ctypes.c_uint64(0)) == 0
        lib.notify_cancel(token)

    return done


def marked(app: Path) -> bool:
    return "com.bugkit.not-fully-tested" in subprocess.run(["xattr", str(app)], capture_output=True, text=True).stdout


def test_a_released_build_is_downloaded_and_swapped_in_and_the_last_one_kept(mac):
    mac.install("5805")
    mac.offer("5823")
    out = mac("run")
    assert out.returncode == 0, out.stdout + out.stderr
    assert mac.versions == ("5823", "5805")
    subprocess.run(["codesign", "--verify", "--deep", "--strict", str(mac.app)], check=True)
    assert sorted(p.name for p in mac.shelf.iterdir()) == ["lock", "previous", "said"], "nothing half-done is left"
    assert mac("run").stdout.count("5823 is the newest") == 1
    assert mac("run").stdout == "", "a pass that changes nothing says nothing"
    assert len(mac.fetched()) == 1


def test_only_a_tested_build_or_a_hotfix_is_taken(mac):
    mac.install("5805")
    mac.offer("5810")
    for build, state in [("5820", "placed"), ("5821", "held"), ("5822", "failed"), ("5823", "left")]:
        mac.offer(build, state=state)
    mac.offer("5824", state=None)
    mac.offer("5825", channel="branch")
    out = mac("run")
    assert mac.versions == ("5810", "5805"), out.stdout
    assert len(mac.fetched()) == 1


def test_a_hotfix_loses_its_mark_when_released_even_with_a_newer_build_waiting(mac):
    mac.install("5805")
    mac.offer("5823", state="hotfix")
    assert "not fully tested" in mac("run").stdout
    assert mac.versions == ("5823", "5805")
    assert marked(mac.app)
    subprocess.run(["codesign", "--verify", "--deep", "--strict", str(mac.app)], check=True)
    mac.rows[0]["state"] = "released"
    mac.offer("5830")
    done = busy(APP)
    try:
        assert "waits: the app is busy" in mac("run").stdout
    finally:
        done()
    assert mac.versions == ("5823", "5805")
    assert not marked(mac.app)


def test_a_lower_build_is_never_installed(mac):
    mac.install("5823")
    mac.offer("5805")
    assert mac("run").returncode == 0
    assert mac.versions == ("5823", None)
    # A list that calls an old package new doesn't get it in either.
    mac.offer("5900", app=make_app(mac.tmp / "old/Kitchen.app", "5700"))
    out = mac("run")
    assert out.returncode == 65 and "holds build 5700, not build 5900" in out.stdout
    assert mac.versions == ("5823", None)


def test_another_app_other_entitlements_and_a_changed_file_are_refused_once(mac):
    changed = make_app(mac.tmp / "changed/Kitchen.app", "5903")
    (changed / "Contents/Resources/recipes.txt").write_text("changed after it was signed\n")
    refused = {
        f"is not {APP}": ("5901", make_app(mac.tmp / "other/Kitchen.app", "5901", "com.example.garden")),
        "other entitlements": ("5902", make_app(mac.tmp / "rights/Kitchen.app", "5902", entitlement="com.example.extra")),
        "no valid signature": ("5903", changed),
    }
    mac.install("5805")
    for why, (build, app) in refused.items():
        mac.offer(build, app=app)
        out = mac("run")
        assert out.returncode == 65 and why in out.stdout, out.stdout + out.stderr
        assert mac.versions == ("5805", None), why
    fetched = len(mac.fetched())
    mac("run")
    assert len(mac.fetched()) == fetched, "a refused package is not fetched on every pass"
    mac.offer("5904")
    mac("run")
    assert mac.versions == ("5904", "5805"), "the next good one goes in"


def test_another_teams_app_is_refused(mac):
    """A real app with a valid signature of someone else's: FileMerge, which comes with Xcode."""
    developer = subprocess.run(["xcode-select", "-p"], capture_output=True, text=True, check=True).stdout.strip()
    merge = Path(developer).parent / "Applications/FileMerge.app"
    bundle = plistlib.loads((merge / "Contents/Info.plist").read_bytes())["CFBundleIdentifier"]
    mac.configure(bundle)
    out = mac("install", "kitchen", str(merge), UPDATE_TEAM="ABCDE12345")
    assert out.returncode == 65 and "not signed by this program's team" in out.stderr, out.stderr
    assert not mac.app.exists()
    assert mac("install", "kitchen", str(merge)).returncode == 0, "only its team kept it out"


def test_a_package_with_another_checksum_is_not_installed_and_is_fetched_again(mac):
    mac.install("5805")
    mac.offer("5823")
    right = mac.rows[0]["sha256"]
    mac.rows[0]["sha256"] = "0" * 64
    out = mac("run")
    assert out.returncode == 74 and "another checksum" in out.stdout
    assert mac.versions == ("5805", None)
    mac.rows[0]["sha256"] = right
    mac("run")
    assert mac.versions == ("5823", "5805")


def test_a_refusal_only_applies_to_the_same_build_and_address(mac):
    mac.install("5805")
    for build in ("5823", "5830"):
        mac.offer(build, sha256=None)
        assert f"no checksum for kitchen-{build}" in mac("run").stdout
    mac.offer("5831", url="https://elsewhere.example/builds/kitchen-5831.zip")
    assert mac("run").returncode == 65
    mac.rows[0]["url"] = f"{mac.address}/builds/kitchen-5831.zip"
    assert mac("run").returncode == 0
    assert mac.versions == ("5831", "5805")


@pytest.mark.parametrize("fault", ["full disk", "damaged installed app"])
def test_a_fault_of_this_mac_does_not_block_a_good_build_for_later(mac, fault):
    """A build that is ready is deployed (the rule of 2026-12-29), so only the package's own faults are remembered."""
    mac.install("5805")
    built = make_app(mac.tmp / "built-5823" / "Kitchen.app", "5823")
    (built / "Contents/Resources/photos.bin").write_bytes(bytes(8 << 20))
    subprocess.run(["codesign", "--force", "--sign", "-", "--preserve-metadata=entitlements", str(built)], check=True,
                   capture_output=True)
    mac.offer("5823", app=built)
    recipes = mac.app / "Contents/Resources/recipes.txt"
    if fault == "full disk":
        # A 2 MB limit on files: the small package fits, its unpacked photos do not.
        failed = subprocess.run(["/bin/sh", "-c", 'ulimit -f 2048; exec "$0" run', str(mac.helper)], env=mac.env,
                                capture_output=True, text=True, timeout=60)
        assert "can't be unpacked" in failed.stdout + failed.stderr
    else:
        recipes.write_text("changed\n")
        failed = mac("run")
        assert "the installed app" in failed.stdout + failed.stderr
        recipes.write_text("recipes of 5805\n")
    assert failed.returncode == 74
    assert mac.versions == ("5805", None)
    assert mac("run").returncode == 0
    assert mac.versions == ("5823", "5805") and len(mac.fetched()) == 1


def test_a_cached_package_still_requires_the_cockpits_address(mac):
    mac.install("5805")
    mac.offer("5823", url="https://elsewhere.example/builds/kitchen-5823.zip")
    mac.shelf.mkdir(parents=True)
    shutil.copy(mac.web / "builds/kitchen-5823.zip", mac.shelf / "package.zip")
    assert mac("run").returncode == 65
    assert mac.versions == ("5805", None)


def test_a_package_is_only_fetched_from_the_cockpit(mac):
    mac.install("5805")
    mac.offer("5823", url="https://elsewhere.example/builds/kitchen-5823.zip")
    out = mac("run")
    assert out.returncode == 65 and "not at the Cockpit's own address" in out.stdout
    assert mac.versions == ("5805", None)


def test_nothing_is_put_in_a_busy_apps_place(mac):
    mac.install("5805")
    mac.offer("5823")
    done = busy(APP)
    try:
        assert "waits: the app is busy" in mac("run").stdout
        assert mac.versions == ("5805", None) and mac.fetched() == []
    finally:
        done()
    mac("run")
    assert mac.versions == ("5823", "5805")


def test_the_helper_waits_for_both_busy_copies_even_after_one_finishes(mac):
    mac.install("5805")
    mac.offer("5823")
    first_done = busy(APP)
    try:
        child = """
import sys
from test_mac_update import busy
done = busy(sys.argv[1])
print("busy", flush=True)
sys.stdin.read()
done()
"""
        with subprocess.Popen([sys.executable, "-c", child, APP], cwd=Path(__file__).parent,
                              stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True) as second:
            assert select.select([second.stdout], [], [], 10)[0]
            assert second.stdout.readline().strip() == "busy"
            assert "waits: the app is busy" in mac("run").stdout
            assert mac.versions == ("5805", None)
            second.stdin.close()
            assert second.wait(timeout=10) == 0
        assert mac("run").returncode == 0
        assert mac.versions == ("5805", None) and mac.fetched() == []
    finally:
        first_done()
    assert mac("run").returncode == 0
    assert mac.versions == ("5823", "5805")


def test_an_app_that_gets_busy_during_the_download_is_left_alone(mac):
    mac.install("5805")
    mac.offer("5823")
    done = []
    mac.on_package = lambda: done.append(busy(APP))
    out = mac("run")
    try:
        assert "waits: the app is busy" in out.stdout and mac.versions == ("5805", None)
    finally:
        done[0]()
    mac("run")
    assert mac.versions == ("5823", "5805") and len(mac.fetched()) == 1, "the package was kept for this pass"


@pytest.mark.parametrize("moment", ["others being asked", "build beside the app"])
def test_an_app_that_starts_work_just_before_the_swap_is_left_alone(mac, late, moment):
    """No app's file is replaced under a countdown or a recording that has begun (story 107, "The app is busy"). The
    second build comes while the app still runs from the shelf, not restarted since the first."""
    program, library = late
    mac.install("5805", program=program)
    with subprocess.Popen([str(mac.app / "Contents/MacOS/Kitchen")]) as kitchen:
        try:
            for build, before in [("5823", ("5805", None)), ("5831", ("5823", "5805"))]:
                mac.offer(build)
                out = mac("run", DYLD_INSERT_LIBRARIES=str(library), WORK_STARTS=moment,
                          BUSY_SIGNAL=busy_signal(APP, kitchen.pid))
                assert f"build {build} waits: the app is busy" in out.stdout, out.stdout + out.stderr
                assert mac.versions == before
                assert not (mac.shelf / "next").exists() and not (mac.shelf / "staged").exists()
                # The work ends with that run of the helper, so the next one finds the app idle.
                mac("run", UPDATE_RUNNING=str(mac.shelf / "previous"))
                assert mac.versions == (build, before[0])
        finally:
            kitchen.kill()
    assert len(mac.fetched()) == 2, "each package was kept for the pass after"


@pytest.mark.parametrize("command", ["back", "run"])
def test_an_interrupted_swap_keeps_the_immediate_predecessor(mac, command):
    mac.install("5830")
    make_app(mac.shelf / "previous", "5805")
    make_app(mac.shelf / "next", "5823")
    if command == "back":
        assert mac("back", "kitchen").returncode == 0
        assert mac.versions == ("5823", "5830")
    else:
        mac.offer("5831")
        assert mac("run", UPDATE_RUNNING=str(mac.shelf / "previous")).returncode == 0
        assert mac.versions == ("5831", "5830")
        assert [number(p) for p in mac.shelf.glob("running-*")] == ["5823"]


def test_back_discards_an_interrupted_staged_build_and_restores_the_kept_one(mac):
    mac.install("5830")
    make_app(mac.shelf / "previous", "5805")
    make_app(mac.shelf / "staged", "5700")
    assert mac("back", "kitchen").returncode == 0
    assert mac.versions == ("5805", "5830")
    assert not (mac.shelf / "staged").exists()


def test_back_puts_the_last_one_in_place_and_the_one_left_stays_away(mac):
    mac.install("5805")
    mac.offer("5823")
    mac("run")
    assert mac("back", "kitchen").returncode == 0
    assert mac.versions == ("5805", "5823")
    assert "you went back from build 5823" in mac("run").stdout
    assert mac.versions == ("5805", "5823")
    mac("back", "kitchen")
    assert mac.versions == ("5823", "5805"), "again returns to the newer one"
    mac("back", "kitchen")
    mac.offer("5830")
    mac("run")
    assert mac.versions == ("5830", "5805"), "a newer one is installed again"


def test_back_with_nothing_kept_changes_nothing(mac):
    mac.install("5805")
    assert mac("back", "kitchen").returncode == 66
    assert mac.versions == ("5805", None)


def test_a_version_that_still_runs_is_not_deleted(mac):
    mac.install("5805")
    mac.offer("5823")
    mac("run")
    mac.offer("5830")
    mac("run", UPDATE_RUNNING=str(mac.shelf / "previous"))
    kept = list(mac.shelf.glob("running-*"))
    assert [number(p) for p in kept] == ["5805"]
    mac.offer("5831")
    mac("run", UPDATE_RUNNING=str(kept[0]))
    assert number(kept[0]) == "5805"
    mac.offer("5832")
    mac("run")
    assert not kept[0].exists(), "it goes once the old app has quit"


def test_the_same_build_again_leaves_the_kept_version(mac):
    mac.install("5805")
    built = make_app(mac.tmp / "built/Kitchen.app", "5823")
    for _ in range(2):
        assert mac("install", "kitchen", str(built)).returncode == 0
        assert mac.versions == ("5823", "5805")


def test_an_app_that_is_not_installed_or_is_a_link_is_left_alone(mac):
    mac.offer("5823")
    assert "first install is by hand" in mac("run").stdout
    assert not mac.app.exists()
    folder = make_app(mac.tmp / "build/Kitchen.app", "5805")
    mac.app.symlink_to(folder)
    out = mac("run")
    assert out.returncode == 65 and "is no app folder" in out.stdout
    assert mac.app.is_symlink() and number(folder) == "5805"


def test_two_updates_at_once_are_one(mac):
    mac.install("5805")
    mac.offer("5823")
    mac.shelf.mkdir(parents=True)
    out = subprocess.run(["lockf", "-k", str(mac.shelf / "lock"), str(mac.helper), "run"], env=mac.env,
                         capture_output=True, text=True, timeout=60)
    assert out.returncode == 75
    assert mac.versions == ("5805", None)


def test_an_unreachable_cockpit_changes_nothing(mac):
    mac.install("5805")
    mac.server.shutdown()
    mac.server.server_close()
    out = mac("run")
    assert out.returncode == 69 and "can't be reached" in out.stdout
    assert mac.versions == ("5805", None)


def test_check_only_says_without_creating_a_shelf_or_taking_the_lock(mac):
    mac.install("5805")
    mac.offer("5823")
    assert "would install build 5823 over build 5805" in mac("check").stdout
    assert mac.versions == ("5805", None) and mac.fetched() == []
    assert not mac.shelf.exists()
    mac.shelf.mkdir(parents=True)
    assert mac("check").returncode == 0
    assert not list(mac.shelf.iterdir())


def test_schedule_runs_the_signed_program_itself(tmp_path):
    """launchctl, codesign and xcrun are stand-ins: nothing is scheduled or signed on this Mac."""
    bin_dir, home = tmp_path / "bin", tmp_path / "home"
    bin_dir.mkdir()
    home.mkdir()
    calls = tmp_path / "calls"
    for tool in ("launchctl", "codesign"):
        (bin_dir / tool).write_text(f'#!/bin/bash\necho "{tool} $*" >>"{calls}"\n')
    (bin_dir / "xcrun").write_text('#!/bin/bash\nfor a; do last=$a; done\necho built >"$last"\n')
    for tool in bin_dir.iterdir():
        tool.chmod(0o755)
    env = {**os.environ, "HOME": str(home), "PATH": f"{bin_dir}:{os.environ['PATH']}"}
    run = functools.partial(subprocess.run, capture_output=True, text=True, env=env, timeout=30)
    out = run(["/bin/bash", str(SCRIPT), "schedule", "7"])
    assert out.returncode == 0, out.stderr
    agent = home / "Library/LaunchAgents/com.bugkit.mac-update.plist"
    plist = plistlib.loads(agent.read_bytes())
    helper = home / "Library/Application Support/BugKit Mac updates/bugkit-mac-update"
    assert plist["ProgramArguments"] == [str(helper), "run"] and helper.exists()
    assert plist["StartInterval"] == 420
    assert f"launchctl bootstrap gui/{os.getuid()} {agent}" in calls.read_text()
    assert run(["/bin/bash", str(SCRIPT), "unschedule"]).returncode == 0
    assert not agent.exists()


def test_two_runs_build_the_helper_one_after_the_other_beside_a_signing_build(tmp_path):
    """"Test it, then remove the lock" (Igor, 2026-12-30): signing the helper waits for no other app's signing build, only
    for a run that builds the same file. launchctl, codesign and xcrun are stand-ins, as above."""
    bin_dir, home = tmp_path / "bin", tmp_path / "home"
    bin_dir.mkdir()
    (home / "tmp/agent/locks").mkdir(parents=True)
    log, queued = tmp_path / "log", tmp_path / "queued"
    queued.mkdir()
    (bin_dir / "launchctl").write_text("#!/bin/bash\n")
    (bin_dir / "codesign").write_text(f'#!/bin/bash\n[ "$1" = --verify ] || echo signed >>"{log}"\n')
    # The first compile goes on once both runs have asked for the folder's lock.
    (bin_dir / "xcrun").write_text(f'#!/bin/bash\nfor a; do last=$a; done\necho compiling >>"{log}"\n'
                                   f'until [ "$(/bin/ls "{queued}" | wc -l)" -ge 2 ]; do /bin/sleep 0.02; done\n'
                                   'echo built >"$last"\n')
    (bin_dir / "lockf").write_text(f'#!/bin/bash\ntouch "{queued}/$$"\nexec /usr/bin/lockf "$@"\n')
    for tool in bin_dir.iterdir():
        tool.chmod(0o755)
    env = {**os.environ, "HOME": str(home), "PATH": f"{bin_dir}:{os.environ['PATH']}"}
    with (home / "tmp/agent/locks/xcode-signing.lock").open("w") as signing:
        fcntl.flock(signing, fcntl.LOCK_EX)
        runs = [subprocess.Popen(["/bin/bash", str(SCRIPT), "schedule"], env=env, stdout=subprocess.PIPE,
                                 stderr=subprocess.STDOUT, text=True, start_new_session=True) for _ in range(2)]
        try:
            for run in runs:
                out = run.communicate(timeout=60)[0]
                assert "couldn't be built" not in out, out
        finally:
            for run in runs:  # without the folder's lock both compiles wait for ever, and outlive the test
                with contextlib.suppress(ProcessLookupError):
                    os.killpg(run.pid, signal.SIGKILL)
    assert log.read_text().splitlines() == ["compiling", "signed"]  # the second run found the helper built
