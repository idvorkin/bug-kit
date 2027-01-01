"""Story 109: bugkit-device-update.py puts a tested build on each iPhone and iPad it can reach, only over an app that is
closed, or off screen and not busy. The real script runs against a stand-in for devicectl, whose answers have the shape
and the words Xcode 27's gave for a real iPhone and a locked iPad (2026-12-30), and a stand-in for the Cockpit's list.

uv run --with pytest pytest scripts/tests/test_device_update.py
"""

import fcntl
import functools
import hashlib
import http.server
import json
import os
import plistlib
import shutil
import subprocess
import sys
import threading
import time
import zipfile
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parent))
from background_items import BackgroundItems  # noqa: E402
from local_server import LocalServer  # noqa: E402

SCRIPT = Path(__file__).resolve().parents[1] / "bugkit-device-update.py"
APP = "com.example.kitchen"
PHONE, PAD = "00008150-000A00000000001C", "00008122-000B00000000002C"
HOME = "file:///private/var/containers/Bundle/Application/5452EC00-9732-4DDD-9FAA-FB133C3F40CE/Kitchen%20Timer.app/"
KEYBOARD, WIDGET = "PlugIns/Keys.appex", "PlugIns/Glance.appex"

# `xcrun devicectl` for the devices in $DEVICES/<udid>.json: `locked`, `apps` {bundle: build}, `running` {path inside the
# app: pid}, `processes` (the whole list, instead of `running`), `says` (the app's state file), `moment` (the file with its good
# moment), `moment_error` (what reading that one ends with), `refuses` (what an install ends with),
# `silent` (the `device info` that gets no answer) and `opened_at_end` (`running`, from a look during which the copy ends).
# An install goes on while the file copy-waits exists, and changes the device only at its end.
XCRUN = r"""#!/usr/bin/env python3
import json, os, pathlib, plistlib, subprocess, sys, time, zipfile
args = sys.argv[1:]
there = pathlib.Path(os.environ["DEVICES"])
def option(name):
    return args[args.index(name) + 1] if name in args else None
def answer(result):
    pathlib.Path(option("--json-output")).write_text(json.dumps({"info": {"outcome": "success"}, "result": result}))
    sys.exit(0)
def fail(text):
    sys.exit("ERROR: " + text)
with open(there / "asked", "a") as f:
    f.write(" ".join(args) + "\n")
if args[:3] == ["devicectl", "list", "devices"]:
    rows = [json.loads(p.read_text())["row"] for p in sorted(there.glob("*.json"))]
    answer({"devices": rows})
file = there / (option("--device") + ".json")
device = json.loads(file.read_text())
if device.get("locked"):
    fail("The operation failed because the device was still locked. (com.apple.dt.CoreDeviceError error 10003 (0x2713))")
what = args[1:4]
if what == ["device", "info", device.get("silent")]:
    fail(f"timed out after {option('--timeout')} s")
if what == ["device", "info", "apps"]:
    answer({"apps": [{"bundleIdentifier": b, "bundleVersion": v, "url": os.environ["APP_URL"]}
                     for b, v in device["apps"].items()]})
if what == ["device", "info", "processes"]:
    if "opened_at_end" in device and (there / "copying").exists():
        (there / "copy-waits").unlink()
        pid = (there / "copy-pid").read_text()
        while "Z" not in subprocess.run(["ps", "-o", "stat=", "-p", pid], capture_output=True, text=True, check=True).stdout:
            time.sleep(0.02)
        device["running"] = device["opened_at_end"]
    if "processes" in device:
        answer({"runningProcesses": device["processes"]})
    answer({"runningProcesses": [{"executable": "file:///usr/libexec/backboardd", "processIdentifier": 34}] + [
        {"executable": os.environ["APP_URL"] + path.replace(" ", "%20"), "processIdentifier": pid}
        for path, pid in device.get("running", {}).items()]})
if what == ["device", "copy", "from"]:
    asked, source = (option("--domain-type"), option("--domain-identifier")), option("--source")
    held = {"Library/Application Support/BugKit/running.json": "says",
            "Library/Application Support/BugKit/install-moment.json": "moment"}.get(source)
    if asked != ("appDataContainer", "com.example.kitchen"):
        fail(f"no such app {asked}")
    if held == "moment" and device.get("moment_error"):
        fail(device["moment_error"])
    if device.get(held) is None:
        fail(f"There is nothing at the path \u201c{source}\u201d on the device. (com.apple.dt.CoreDeviceError error 7005 (0x1B5D))")
    pathlib.Path(option("--destination")).write_text(device[held])
    sys.exit(0)
if what == ["device", "install", "app"]:
    (there / "copy-pid").write_text(str(os.getpid()))
    (there / "copying").touch()
    while (there / "copy-waits").exists():
        time.sleep(0.02)
    if device.get("refuses"):
        fail(device["refuses"])
    with zipfile.ZipFile(args[-1]) as z:
        info = plistlib.loads(z.read("Payload/Kitchen Timer.app/Info.plist"))
    device["apps"][info["CFBundleIdentifier"]] = info["CFBundleVersion"]
    file.write_text(json.dumps(device))
    sys.exit(0)
sys.exit(f"the stand-in has no {args}")
"""


class Home:
    """This Mac, its devices and the Cockpit it asks."""

    def __init__(self, tmp):
        self.tmp, self.web, self.rows, self.asked, self.on_package = tmp, tmp / "web", [], [], lambda: None
        self.devices = tmp / "devices"
        for folder in (self.devices, self.web / "builds", tmp / "bin", tmp / "home"):
            folder.mkdir(parents=True)
        (tmp / "bin/xcrun").write_text(XCRUN)
        (tmp / "bin/xcrun").chmod(0o755)
        home = self

        class Handler(http.server.SimpleHTTPRequestHandler):
            def do_GET(self):
                home.asked.append(self.path)
                if self.path == f"/builds/index.json?bundle={APP}&platform=ios":
                    body = json.dumps({"builds": home.rows}).encode()
                    self.send_response(200)
                    self.send_header("Content-Length", str(len(body)))
                    self.end_headers()
                    self.wfile.write(body)
                else:
                    home.on_package()
                    super().do_GET()

            def log_message(self, *args):
                pass

        self.server = LocalServer(("127.0.0.1", 0), functools.partial(Handler, directory=str(self.web)))
        threading.Thread(target=self.server.serve_forever, daemon=True).start()
        self.address = f"http://127.0.0.1:{self.server.server_port}"
        (tmp / "apps.json").write_text(json.dumps({"cockpit": self.address, "apps": [
            {"name": "by-hand", "bundle": "com.example.byhand"},
            {"name": "kitchen", "bundle": APP, "auto_install": True}]}))
        self.env = {**os.environ, "PATH": f"{tmp / 'bin'}:{os.environ['PATH']}", "HOME": str(tmp / "home"),
                    "BUG_KIT_CONFIG": str(tmp / "apps.json"), "DEVICES": str(self.devices), "APP_URL": HOME}
        self.device(PHONE, "Phone", "iPhone", apps={APP: "1363", "com.example.byhand": "5"})

    def device(self, udid, name="Phone", kind="iPhone", reality="physical", **state):
        """Adds a device, or changes one."""
        file = self.devices / f"{udid}.json"
        now = json.loads(file.read_text()) if file.exists() else {"apps": {}, "row": {
            "connectionProperties": {"pairingState": "paired", "tunnelState": "disconnected"},
            "deviceProperties": {"name": name}, "hardwareProperties": {
                "deviceType": kind, "reality": reality, "udid": udid}}}
        file.write_text(json.dumps({**now, **state}))

    def build(self, udid=PHONE):
        return json.loads((self.devices / f"{udid}.json").read_text())["apps"].get(APP)

    def offer(self, build, state="released", bundle=APP, holds=None, devices=(PHONE, PAD), info=None, **row):
        """The Cockpit's newest row, as its docs/builds-contract.md shows it, and the package it names."""
        package = self.web / f"builds/kitchen-{build}.ipa"
        root = "Payload/Kitchen Timer.app/"
        with zipfile.ZipFile(package, "w") as z:
            z.writestr(root + "Info.plist", plistlib.dumps(
                {"CFBundleIdentifier": bundle, "CFBundleVersion": holds or build, **(info or {})}))
            z.writestr(root + "embedded.mobileprovision", b"\x30\x82signed" + plistlib.dumps(
                {"ProvisionedDevices": list(devices)}) + b"\x00signature")
            for part, kind in [(KEYBOARD, "com.apple.keyboard-service"), (WIDGET, "com.apple.widgetkit-extension")]:
                z.writestr(f"{root}{part}/Info.plist", plistlib.dumps(
                    {"NSExtension": {"NSExtensionPointIdentifier": kind}}))
        self.rows.insert(0, {
            "name": f"kitchen-{build}", "bundle_id": APP, "title": "Kitchen Timer", "version": "2.0", "build": build,
            "dirty": False, "channel": "main", "url": f"{self.address}/builds/kitchen-{build}.ipa",
            "sha256": hashlib.sha256(package.read_bytes()).hexdigest(), "state": state, "changes": None, **row})

    def __call__(self, *args):
        return subprocess.run([sys.executable, str(SCRIPT), *args], capture_output=True, text=True, timeout=60, env=self.env)

    def installs(self):
        return [a for a in (self.devices / "asked").read_text().splitlines() if a.startswith("devicectl device install")]


def says(pid=4331, build="1363", on_screen=False, busy=()):
    """The app's state file, as BugKitRunningState writes it (RunningStateTests)."""
    return json.dumps({"pid": pid, "build": build, "onScreen": on_screen, "busy": list(busy)})


def moment(at, until):
    """The file with the app's good moment, as BugKitInstallMoment writes it (InstallMomentTests); in hours from now."""
    return json.dumps({"at": time.time() + at * 3600, "until": time.time() + until * 3600})


ASKS = {"BugKitInstallAtGoodMoment": True}


@pytest.fixture
def home(tmp_path):
    home = Home(tmp_path)
    yield home
    home.server.shutdown()


def test_a_released_build_goes_on_every_device_whose_app_is_closed(home):
    home.device(PAD, "Pad", "iPad", apps={APP: "1348"})
    home.device("SIM", "Simulator", reality="simulated", apps={APP: "1"})
    home.offer("1364")
    out = home("run")
    assert out.returncode == 0, out.stderr
    assert (home.build(PHONE), home.build(PAD), home.build("SIM")) == ("1364", "1364", "1")
    assert "kitchen on Phone: installed build 1364 over build 1363" in out.stdout
    assert "kitchen on Pad: installed build 1364 over build 1348" in out.stdout
    assert len([a for a in home.asked if a.endswith(".ipa")]) == 1, "one download serves every device"
    assert not list((home.tmp / "home").rglob("*.ipa")), "the package goes once every device has it"
    assert home("run").stdout.count("build 1364 is the newest") == 2
    assert home("run").stdout == "", "a pass that changes nothing says nothing"


def test_check_installs_nothing(home):
    home.offer("1364")
    assert "would install build 1364 over build 1363" in home("check").stdout
    assert home.build() == "1363" and not home.installs()
    home.rows.clear()
    home.offer("1364", devices=[PAD])
    assert "isn't made for this device" in home("check").stdout


def test_only_a_tested_build_or_a_hotfix_with_a_higher_number_is_taken(home):
    for build, state in [("1370", "placed"), ("1371", "held"), ("1372", "failed"), ("1373", "left"), ("1374", None)]:
        home.offer(build, state=state)
    home.offer("1375", channel="branch")
    home.offer("1376", dirty=True)
    home.offer("1200")
    assert "build 1363 is the newest" in home("run").stdout
    assert not home.installs()
    home.offer("1365", state="hotfix")
    assert "installed build 1365 (a hotfix, not fully tested)" in home("run").stdout
    assert home.build() == "1365"


@pytest.mark.parametrize("state, why", [
    (says(on_screen=True), "the app is on screen"),
    (says(busy=["call", "unsent"]), "the app is busy (call, unsent)"),
    (None, "doesn't say whether it is busy"),
    ("{", "doesn't say whether it is busy"),
    (says(pid=4000), "doesn't say whether it is busy"),
    (says(build="1300"), "doesn't say whether it is busy"),
], ids=["on screen", "busy", "no file", "half a file", "an earlier launch's file", "an earlier build's file"])
def test_a_running_app_that_is_not_known_to_be_idle_waits_until_it_is_closed(home, state, why):
    home.offer("1364")
    home.device(PHONE, running={"Kitchen Timer": 4331}, says=state)
    out = home("run")
    assert out.returncode == 0 and "build 1364 waits: " in out.stdout and why in out.stdout, out.stdout + out.stderr
    assert home.build() == "1363" and not home.installs()
    home.device(PHONE, running={})
    home("run")
    assert home.build() == "1364"


# The first is how Xcode 27's devicectl answered for a simulator while the app ran in it (2026-12-30).
@pytest.mark.parametrize("processes", [
    [{"processIdentifier": 1}, {"processIdentifier": 4331}],
    [{"executable": "file:///usr/libexec/backboardd", "processIdentifier": 34}, {"processIdentifier": 4331}],
    [],
], ids=["no program named", "one not named", "empty"])
def test_a_list_of_processes_that_may_leave_out_the_app_does_not_make_it_closed(home, processes):
    home.offer("1364")
    home.device(PHONE, processes=processes)
    assert "build 1364 waits: the device doesn't say which programs run" in home("run").stdout
    assert home.build() == "1363" and not home.installs()


def test_an_app_off_screen_that_says_it_is_idle_gets_the_build(home):
    home.offer("1364")
    home.device(PHONE, running={"Kitchen Timer": 4331}, says=says())
    home("run")
    assert home.build() == "1364"


# Story 111, bead bug-wqmc: an update takes a watch app away for a while, so its app is replaced only after that day's workout.
@pytest.mark.parametrize("state, why", [
    ({}, "hasn't named one yet"),
    ({"moment": moment(-26, -20)}, "the one it named lasted from "),
    ({"moment": "{"}, "its answer can't be read (JSONDecodeError)"),
    ({"moment": '{"at": 1798769100}'}, "its answer can't be read (KeyError)"),
    ({"moment": '{"at": null, "until": null}'}, "its answer can't be read (TypeError)"),
    ({"moment_error": "The device disconnected immediately after connecting. (com.apple.dt.CoreDeviceError error 4000 (0xFA0))"},
     "its answer can't be read (no answer: ERROR: The device disconnected"),
], ids=["nothing said", "yesterday's", "half a file", "no end", "no times", "no answer"])
def test_an_app_that_asks_for_a_good_moment_waits_until_it_has_named_one_today(home, state, why):
    home.offer("1364", info=ASKS)
    home.device(PHONE, **state)
    for how in ("check", "run"):
        out = home(how)
        assert out.returncode == 0, out.stderr
        assert "build 1364 waits: the app asks to wait for a good moment, and " in out.stdout and why in out.stdout
    assert home.build() == "1363" and not home.installs()
    home.device(PHONE, moment=moment(-1, 5), moment_error=None)
    home("run")
    assert home.build() == "1364"


def test_a_good_moment_does_not_end_a_call(home):
    home.offer("1364", info=ASKS)
    home.device(PHONE, moment=moment(-1, 5), running={"Kitchen Timer": 4331}, says=says(busy=["call"]))
    assert "waits: the app is busy (call)" in home("run").stdout
    assert not home.installs()


def test_an_app_can_ask_for_a_good_moment_on_the_iphone_only(home):
    home.device(PAD, "Pad", "iPad", apps={APP: "1363"})
    home.offer("1364", info={"BugKitInstallAtGoodMoment~iphone": True})
    home("run")
    assert (home.build(PHONE), home.build(PAD)) == ("1363", "1364")


def test_a_keyboard_in_use_waits_and_a_widget_does_not(home):
    home.offer("1364")
    home.device(PHONE, running={f"{KEYBOARD}/Keys": 5832})
    assert "waits: Keys, a part of the app, is in use" in home("run").stdout
    assert home.build() == "1363"
    home.device(PHONE, running={f"{WIDGET}/Glance": 7384})
    assert "would install build 1364 over build 1363" in home("check").stdout
    home("run")
    assert home.build() == "1364"


@pytest.mark.parametrize("change, why", [
    ({"running": {"Kitchen Timer": 4400}, "says": says(pid=4400, on_screen=True)},
     "the app is on screen, so its copy was stopped"),
    ({"running": {"Kitchen Timer": 4331}, "says": says(busy=["recording"])},
     "the app is busy (recording), so its copy was stopped"),
    ({"silent": "processes"}, "timed out after 10 s), so its copy was stopped"),
    ({"locked": True}, "it hasn't been unlocked for a while"),
], ids=["opened", "became busy", "no answer about the programs", "no answer at all"])
def test_an_app_not_known_to_be_idle_while_the_build_is_copied_stops_the_copy(home, change, why):
    home.offer("1364")
    (home.devices / "copy-waits").touch()
    run = subprocess.Popen([sys.executable, str(SCRIPT), "run"], env=home.env, stdout=subprocess.PIPE, text=True)
    until = time.monotonic() + 30
    while not (home.devices / "copying").exists():
        assert time.monotonic() < until and run.poll() is None
        time.sleep(0.02)
    home.device(PHONE, **change)
    out = run.communicate(timeout=30)[0]
    (home.devices / "copy-waits").unlink()
    assert "build 1364 waits: " in out and why in out
    assert home.build() == "1363"
    home.device(PHONE, running={}, silent=None, locked=False)
    home("run")
    assert home.build() == "1364", "that was no failure: the next pass tries again"


def test_a_copy_that_ends_during_the_look_that_would_stop_it_counts_as_installed(home):
    home.offer("1364")
    (home.devices / "copy-waits").touch()
    home.device(PHONE, opened_at_end={"Kitchen Timer": 4400}, says=says(pid=4400, on_screen=True))
    out = home("run")
    assert out.returncode == 0 and "installed build 1364 over build 1363" in out.stdout, out.stdout + out.stderr


def test_an_older_build_put_back_by_hand_stays_until_a_newer_one_is_out(home):
    home.offer("1364")
    home("run")
    home.device(PHONE, apps={APP: "1350"})
    assert "an older one was put back" in home("run").stdout
    assert home.build() == "1350"
    home.offer("1366")
    home("run")
    assert home.build() == "1366"


def test_an_app_that_is_missing_or_has_no_number_is_left_to_a_person(home):
    home.offer("1364")
    home.device(PHONE, apps={APP: "1"})
    home.device(PAD, "Pad", "iPad")
    out = home("run").stdout
    assert "kitchen on Phone: the installed build, 1, can't be compared" in out and "on Pad" not in out
    assert not home.installs()


@pytest.mark.parametrize("wrong, why", [
    ({"sha256": "0" * 64}, "another checksum"),
    ({"sha256": None}, "names no checksum"),
    ({"url": "http://127.0.0.1:9/builds/kitchen-1364.ipa"}, "not at the Cockpit's own address"),
    ({"holds": "1200"}, f"holds {APP} build 1200"),
    ({"bundle": "com.example.garden"}, "holds com.example.garden build 1364"),
    ({"devices": [PAD]}, "isn't made for this device"),
])
def test_a_package_that_is_not_what_was_offered_is_refused(home, wrong, why):
    home.offer("1364", **wrong)
    assert why in home("run").stdout
    assert home.build() == "1363" and not home.installs()


def test_a_build_the_cockpit_took_back_during_the_download_is_not_installed(home):
    home.offer("1364")
    home.on_package = lambda: home.rows[0].update(state="failed")
    assert "the Cockpit's offer just changed" in home("run").stdout
    assert not home.installs()


def test_a_higher_build_installed_by_hand_during_the_download_stays(home):
    home.offer("1364")
    home.on_package = lambda: home.device(PHONE, apps={APP: "1400"})
    assert "the installed build just changed" in home("run").stdout
    assert home.build() == "1400" and not home.installs()


def test_a_device_out_of_reach_is_tried_again_and_holds_back_no_other(home):
    home.device(PAD, "Pad", "iPad", apps={APP: "1363"}, locked=True)
    home.offer("1364")
    out = home("run")
    assert out.returncode == 0 and "Pad: can't be reached: it hasn't been unlocked for a while" in out.stdout
    assert (home.build(PHONE), home.build(PAD)) == ("1364", "1363")
    assert home("run").stdout.count("Pad") == 0, "said once"
    home.device(PAD, locked=False)
    home("run")
    assert home.build(PAD) == "1364"


def test_a_failed_install_is_tried_again_after_an_hour(home):
    home.offer("1364")
    home.device(PHONE, refuses="Not enough storage. (com.apple.dt.CoreDeviceError error 3002 (0xBBA))")
    memory = home.tmp / "home/Library/Application Support/BugKit device updates/memory.json"

    def due():
        return json.loads(memory.read_text())[f"{APP} {PHONE}"]["failed"]["next"] - time.time()

    assert "build 1364 was not installed: ERROR: Not enough storage." in home("run").stdout
    assert 3540 < due() <= 3600
    home("run")
    assert len(home.installs()) == 1
    notes = json.loads(memory.read_text())
    notes[f"{APP} {PHONE}"]["failed"]["next"] = 0
    memory.write_text(json.dumps(notes))
    home("run")
    assert len(home.installs()) == 2 and 3540 < due() <= 3600


@pytest.mark.parametrize("lock", [f"install-{APP}.lock", f"device-{PHONE}.lock"])
def test_it_waits_for_another_install_of_the_app_or_on_the_device(home, lock):
    home.offer("1364")
    locks = home.tmp / "home/tmp/agent/locks"
    locks.mkdir(parents=True)
    with open(locks / lock, "w") as other:
        fcntl.flock(other, fcntl.LOCK_EX)
        assert "build 1364 waits: another install is on" in home("run").stdout
        assert not home.installs()
    home("run")
    assert home.build() == "1364"


def test_without_the_cockpit_no_device_is_asked(home):
    home.server.shutdown()
    home.server.server_close()
    out = home("run")
    assert out.returncode == 69 and "the Cockpit can't be reached" in out.stdout
    assert not (home.devices / "asked").exists()


def test_the_schedule_runs_the_script_as_bugkit_device_updater_and_not_from_a_worktree(home):
    """The name is Igor's ask of 2026-12-31 (test_background_items.py)."""
    kit = home.tmp / "kit"
    (kit / "scripts").mkdir(parents=True)
    script = kit / "scripts" / SCRIPT.name
    shutil.copy(SCRIPT, script)
    shutil.copy(SCRIPT.parent / "background-item.sh", kit / "scripts")
    items = BackgroundItems(home.tmp / "home")

    def run(*args):
        return subprocess.run([str(script), *args], capture_output=True, text=True, env=home.env, timeout=60)

    (kit / ".git").write_text("gitdir: elsewhere\n")
    assert run("schedule", "10").returncode == 64 and items.names() == []
    (kit / ".git").unlink()
    (kit / ".git").mkdir()
    assert run("schedule", "10").returncode == 0
    made = items.job("BugKit Device Updater")
    assert made["ProgramArguments"] == [str(script), "run"] and made["StartInterval"] == 600
    assert run("unschedule").returncode == 0
    assert items.removed() == ["com.bugkit.device-update"]
