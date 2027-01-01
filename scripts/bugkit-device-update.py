#!/usr/bin/env python3
"""Installs each app's newest tested build on the paired iPhones and iPads this Mac can reach, with no tap (story 109).

  bugkit-device-update.py run                  for every listed app and device: ask the Cockpit, and install a newer released
                                               build or hotfix. An app that is on screen or busy waits for a later pass
  bugkit-device-update.py check                say what `run` would do; fetches the package to look into it, installs nothing
  bugkit-device-update.py schedule [minutes]   `run` every so many minutes (5) with launchd, from now on, as BugKit Device Updater
  bugkit-device-update.py unschedule           stop that

An app is listed by `"auto_install": true` in its entry of ~/.config/bug-kit/apps.json (BUG_KIT_CONFIG), and "cockpit" at
the top is the Cockpit's https address (docs/ops/deploying.md). List one only when it marks its calls, recordings and
unsaved work (docs/integration.md, "Say when the app is busy"): one that marks nothing always looks idle.

A build is installed only over a lower number of the same app, and only while the app is not running, or is off screen and
says that it isn't busy. A running app that doesn't say, such as one with an older BugKit, is left alone. The app is watched
while the build is copied, and the copy is stopped when it is opened or becomes busy, or when the device doesn't answer. One
opened in the last seconds of the copy can still be closed once. The script never opens, quits or deletes the app, and an
app's first install is by hand. An older build put back by hand stays until a build newer than the one left is out.

An app whose Info.plist asks for it (BugKitInstallAtGoodMoment) also waits until it has said that a good moment has come. That
counts for the rest of its day; with no such word, or one that can't be read, nothing is installed (story 111).

Exits: 64 usage or config, 69 the Cockpit or the list of devices is out of reach, 74 this Mac's disk or launchd, 75 another
run is on, 76 an answer that can't be read. A device or an app that has to wait is no failure: 0, and a line. `run` prints a line only when what it
says changed.
"""

import contextlib
import fcntl
import hashlib
import http.client
import json
import os
import plistlib
import re
import signal
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request
import zipfile
from pathlib import Path

HOME = Path.home()
CONFIG = Path(os.environ.get("BUG_KIT_CONFIG") or HOME / ".config/bug-kit/apps.json")
FOLDER = HOME / "Library/Application Support/BugKit device updates"
LOCKS = HOME / "tmp/agent/locks"  # deploy-all.sh and the apps' install recipes hold the same ones
LABEL = "com.bugkit.device-update"
BACKGROUND_ITEM = Path(__file__).resolve().parent / "background-item.sh"
LOG = HOME / "Library/Logs/bugkit-device-update.log"
STATE_FILE = "Library/Application Support/BugKit/running.json"  # BugKitRunningState.path
MOMENT_FILE = "Library/Application Support/BugKit/install-moment.json"  # BugKitInstallMoment.path
MOMENT_KEY = "BugKitInstallAtGoodMoment"
CALL_LIMIT = 60
WATCH_LIMIT = 10  # for each call while a build is copied: the copy goes on until the look has its answers
INSTALL_LIMIT = FETCH_LIMIT = 900
WATCH_EVERY = 1
RETRY_AFTER = 3600
# An extension of another kind may hold what someone is doing: typing on a keyboard, sharing a file.
IDLE_EXTENSIONS = {"com.apple.widgetkit-extension"}


class Stop(Exception):
    def __init__(self, why, code=0):
        super().__init__(why)
        self.code = code


class NoFile(Stop):
    pass


# ---- The Cockpit (its docs/builds-contract.md) ----


class NoRedirect(urllib.request.HTTPRedirectHandler):
    # A package comes from the Cockpit's own address or not at all.
    def redirect_request(self, *args, **kwargs):
        return None


def fetch(url, into=None):
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}), NoRedirect)
    try:
        with opener.open(url, timeout=30) as answer:
            if into is None:
                return answer.read()
            until = time.monotonic() + FETCH_LIMIT  # the timeout above starts again with every piece that comes
            with open(into, "wb") as out:
                while part := answer.read(1 << 20):
                    if time.monotonic() > until:
                        raise TimeoutError(f"the package took more than {FETCH_LIMIT} s")
                    out.write(part)
    except (urllib.error.URLError, http.client.HTTPException, TimeoutError, ConnectionError) as e:
        raise Stop(f"the Cockpit can't be reached ({getattr(e, 'reason', None) or e})", 69) from None


def number(text):
    """None for what can't be compared: 1 is Xcode's placeholder."""
    text = str(text or "").strip()
    return int(text) if re.fullmatch(r"[0-9]+", text) and int(text) > 1 else None


def newest(cockpit, bundle):
    """The highest build that passed its test round, or a hotfix; None without one."""
    answer = fetch(f"{cockpit}/builds/index.json?" + urllib.parse.urlencode({"bundle": bundle, "platform": "ios"}))
    try:
        rows = [row for row in json.loads(answer)["builds"]
                if row["bundle_id"] == bundle and row.get("channel") == "main" and not row.get("dirty")
                and row.get("state") in ("released", "hotfix") and number(row.get("build"))]
    except (ValueError, KeyError, TypeError, AttributeError):
        raise Stop("the Cockpit's list of builds can't be read", 76) from None
    return max(rows, key=lambda row: number(row["build"]), default=None)


def sha256(path):
    sums = hashlib.sha256()
    with open(path, "rb") as f:
        while part := f.read(1 << 20):
            sums.update(part)
    return sums.hexdigest()


def package(cockpit, bundle, offer):
    """The build's .ipa, checked against its checksum. One that is here already is not fetched again."""
    want = str(offer.get("sha256") or "").lower()
    if not want:
        raise Stop("the Cockpit names no checksum for it")
    url = urllib.parse.urljoin(cockpit + "/", str(offer.get("url")))
    if urllib.parse.urlsplit(url)[:2] != urllib.parse.urlsplit(cockpit)[:2]:
        raise Stop("its package is not at the Cockpit's own address")
    kept = package_path(bundle)
    if kept.exists() and sha256(kept) == want:
        return kept
    kept.parent.mkdir(parents=True, exist_ok=True)
    new = kept.with_suffix(".new")
    fetch(url, into=new)
    if sha256(new) != want:
        new.unlink()
        raise Stop("its package has another checksum than it should; fetching it again next time")
    os.replace(new, kept)
    return kept


def package_path(bundle):
    return FOLDER / f"{bundle}.ipa"


def contents(ipa, bundle, build, device):
    """(the devices it may be installed on, the folders of extensions that are idle by nature, whether the app asks to wait
    for a good moment on this kind of device)."""
    try:
        with zipfile.ZipFile(ipa) as z:
            names = z.namelist()
            [info] = [n for n in names if re.fullmatch(r"Payload/[^/]+\.app/Info\.plist", n)]
            facts = plistlib.loads(z.read(info))
            root = info[: -len("Info.plist")]
            # The profile is a signed envelope around a plain plist.
            profile = z.read(root + "embedded.mobileprovision")
            profile = plistlib.loads(profile[profile.index(b"<?xml"): profile.index(b"</plist>") + len(b"</plist>")])
            idle = set()
            for name in names:
                part = re.fullmatch(re.escape(root) + r"((?:PlugIns|Extensions)/[^/]+\.appex)/Info\.plist", name)
                if part:
                    plist = plistlib.loads(z.read(name))
                    kind = (plist.get("NSExtension") or {}).get("NSExtensionPointIdentifier") or \
                        (plist.get("EXAppExtensionAttributes") or {}).get("EXExtensionPointIdentifier")
                    if kind in IDLE_EXTENSIONS:
                        idle.add(part[1])
    except (ValueError, KeyError, zipfile.BadZipFile, plistlib.InvalidFileException) as e:
        raise Stop(f"its package can't be read ({type(e).__name__})") from None
    found = facts.get("CFBundleIdentifier"), number(facts.get("CFBundleVersion"))
    if found != (bundle, build):
        raise Stop(f"its package holds {found[0]} build {found[1]}")
    # iOS's own suffix for a key that counts on one kind of device. Anything but a plain false asks.
    asks = facts.get(f"{MOMENT_KEY}~{device.lower()}", facts.get(MOMENT_KEY, False)) is not False
    return profile.get("ProvisionedDevices") or [], idle, asks


# ---- The devices ----


def devicectl(*args, listing=None, limit=CALL_LIMIT):
    """The rows of `listing` in the answer (None: only that it worked), or Stop."""
    with tempfile.TemporaryDirectory() as folder:
        out = Path(folder) / "answer.json"
        try:
            done = subprocess.run(["xcrun", "devicectl", *args, "--timeout", str(limit), "--json-output", str(out)],
                                  stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=limit)
        except subprocess.TimeoutExpired:
            raise Stop(f"no answer within {limit} s") from None
        if done.returncode != 0:
            if "error 10003 " in done.stderr:
                raise Stop("it hasn't been unlocked for a while")
            if "error 7005 " in done.stderr:
                raise NoFile("there is no such file")
            raise Stop("no answer: " + ((done.stderr.strip().splitlines() or ["devicectl failed"])[0])[:160])
        if listing is None:
            return None
        try:
            rows = json.loads(out.read_text())["result"][listing]
            if all(isinstance(row, dict) for row in rows):
                return rows
            raise ValueError(listing)
        except (OSError, ValueError, KeyError, TypeError):
            raise Stop("devicectl's answer can't be read") from None


def paired():
    """[(name, udid, "iPhone" or "iPad")] of the real iPhones and iPads, whether they can be reached now or not."""
    try:
        found = devicectl("list", "devices", listing="devices")
        return [(d["deviceProperties"]["name"], d["hardwareProperties"]["udid"], d["hardwareProperties"]["deviceType"])
                for d in found
                if d["hardwareProperties"].get("reality") == "physical"
                and d["hardwareProperties"].get("deviceType") in ("iPhone", "iPad")
                and d["connectionProperties"].get("pairingState") == "paired"]
    except (Stop, KeyError, TypeError) as e:
        raise Stop(f"the list of devices can't be read ({e})", 69) from None


def installed(udid, limit=CALL_LIMIT):
    """{bundle id: (build, the app's folder on the device)}"""
    return {a.get("bundleIdentifier"): (a.get("bundleVersion"), folder(a["url"]))
            for a in devicectl("device", "info", "apps", "--device", udid, listing="apps", limit=limit) if a.get("url")}


def folder(url):
    return urllib.parse.unquote(urllib.parse.urlsplit(url).path).rstrip("/")


def app_file(udid, bundle, path, limit=CALL_LIMIT):
    """The JSON in a file of the app's own folder."""
    with tempfile.TemporaryDirectory() as there:
        copy = Path(there) / "file.json"
        devicectl("device", "copy", "from", "--device", udid, "--domain-type", "appDataContainer",
                  "--domain-identifier", bundle, "--source", path, "--destination", str(copy), limit=limit)
        return json.loads(copy.read_text())


def moment_to_come(udid, bundle):
    """Why an app that asks to wait for a good moment still waits; None on the day it named one. In doubt it waits."""
    try:
        said = app_file(udid, bundle, MOMENT_FILE)
        since, until = said["at"], said["until"]
        # The device worked out the end of its day, so its time zone may differ from this Mac's.
        if since <= time.time() < until:
            return None
        since, until = (time.strftime("%F %H:%M", time.localtime(t)) for t in (since, until))
    except NoFile:
        return "the app asks to wait for a good moment, and hasn't named one yet"
    except (Stop, OSError, ValueError, KeyError, TypeError, OverflowError) as e:
        why = str(e) if isinstance(e, Stop) else type(e).__name__
        return f"the app asks to wait for a good moment, and its answer can't be read ({why})"
    return f"the app asks to wait for a good moment, and the one it named lasted from {since} to {until}"


def holds(udid, bundle, idle_extensions, limit=CALL_LIMIT):
    """Why nothing may be installed over the app now; None when it may. In doubt it may not."""
    build, home = installed(udid, limit).get(bundle, (None, None))
    if home is None:
        return "the app is no longer there"
    mains = []
    processes = devicectl("device", "info", "processes", "--device", udid, listing="runningProcesses",
                          limit=limit)
    # For a simulator devicectl lists processes without their programs; a device whose list is like that may run the app.
    if not processes or not all(isinstance(p.get("executable"), str) for p in processes):
        return "the device doesn't say which programs run"
    for process in processes:
        path = folder(process["executable"])
        if not path.startswith(home + "/"):
            continue
        inside = path[len(home) + 1:]
        if "/" not in inside:
            mains.append(process.get("processIdentifier"))
        elif not any(inside.startswith(e + "/") for e in idle_extensions):
            return f"{inside.split('/')[-1]}, a part of the app, is in use"
    if not mains:
        return None
    try:
        state = app_file(udid, bundle, STATE_FILE, limit)
        pid, of, on_screen, busy = state["pid"], state["build"], state["onScreen"], state["busy"]
    except (Stop, OSError, ValueError, KeyError, TypeError):
        return "the app is running and doesn't say whether it is busy"
    if mains != [pid] or of != build or on_screen not in (True, False) or not isinstance(busy, list):
        return "the app is running and doesn't say whether it is busy"
    if on_screen:
        return "the app is on screen"
    return f"the app is busy ({', '.join(map(str, busy))})" if busy else None


def install(udid, ipa, still_held):
    """Copies the build over and watches the app meanwhile: (why the copy was stopped, why it failed). A look without an
    answer stops it too: the app may have been opened."""
    with tempfile.TemporaryFile("w+") as said:
        began = time.monotonic()
        copy = subprocess.Popen(["xcrun", "devicectl", "device", "install", "app", "--device", udid, str(ipa)],
                                stdin=subprocess.DEVNULL, stdout=said, stderr=said, start_new_session=True)
        stopped = failed = None
        try:
            while not (stopped or failed):
                with contextlib.suppress(subprocess.TimeoutExpired):
                    copy.wait(WATCH_EVERY)
                    break
                if time.monotonic() - began > INSTALL_LIMIT:
                    failed = f"it didn't finish within {INSTALL_LIMIT} s"
                else:
                    try:
                        stopped = still_held()
                    except Stop as e:
                        stopped = f"the device stopped answering ({e})"
        finally:
            # macOS answers PermissionError for a group whose last process ended and wasn't waited for.
            if copy.poll() is None:
                with contextlib.suppress(ProcessLookupError, PermissionError):
                    os.killpg(copy.pid, signal.SIGTERM)
                with contextlib.suppress(subprocess.TimeoutExpired):
                    copy.wait(10)
            if copy.poll() is None:
                with contextlib.suppress(ProcessLookupError, PermissionError):
                    os.killpg(copy.pid, signal.SIGKILL)
            copy.wait()
        if not (stopped or failed) and copy.returncode != 0:
            said.seek(0)
            lines = [line.strip() for line in said if line.strip()]
            failed = next((line for line in lines if "error" in line.lower()), "devicectl failed")[:200]
        return stopped, failed


# ---- One app on one device ----


@contextlib.contextmanager
def held(name):
    """The lock `name`, or Stop: whoever has it installs or builds, and the next pass tries again."""
    LOCKS.mkdir(parents=True, exist_ok=True)
    with open(LOCKS / name, "a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise Stop("another install is on") from None
        yield


def update(cockpit, bundle, udid, kind, there, offer, note, dry):
    """What came of it, in words. `note` is what is remembered of this app on this device."""
    have = number(there[0])
    if have is None:
        return f"the installed build, {there[0]}, can't be compared; install a numbered one by hand first"
    # Going back is installing an older build by hand: the build the owner left is not offered again.
    note["top"] = max(have, note.get("top", 0))
    build = number(offer["build"]) if offer else 0
    if build <= have:
        return f"build {have} is the newest"
    words = f"build {build}" + (" (a hotfix, not fully tested)" if offer["state"] == "hotfix" else "")
    if build <= note["top"]:
        return f"{words} isn't installed: build {note['top']} was here, and an older one was put back"
    failed = note.get("failed") or {}
    if failed.get("build") == build and time.time() < failed["next"]:
        return failed["said"]

    ipa = package(cockpit, bundle, offer)
    devices, idle_extensions, asks = contents(ipa, bundle, build, kind)
    if udid not in devices:
        return f"{words} isn't made for this device; it has to be registered first (deploy-all.sh --register)"

    def waits():
        return (asks and moment_to_come(udid, bundle)) or holds(udid, bundle, idle_extensions)

    if dry:
        why = waits()
        return f"{words} waits: {why}" if why else f"would install {words} over build {have}"
    with held(f"install-{bundle}.lock"), held(f"device-{udid}.lock"):
        # Both may have changed since: the package and other installs take minutes.
        again = newest(cockpit, bundle)
        if not again or (again["build"], again.get("sha256")) != (offer["build"], offer.get("sha256")):
            return f"{words} waits: the Cockpit's offer just changed"
        if number(installed(udid).get(bundle, (None, None))[0]) != have:
            return f"{words} waits: the installed build just changed"
        # The last look, right before the copy.
        why = waits()
        if why:
            return f"{words} waits: {why}"
        stopped, why = install(udid, ipa, lambda: holds(udid, bundle, idle_extensions, WATCH_LIMIT))
        # What the device has now decides, not how the copy ended: one stopped at its very end is installed.
        now = number(installed(udid).get(bundle, (None, None))[0])
    if now == build:
        note.pop("failed", None)
        note["top"] = build
        return f"installed {words} over build {have}"
    if stopped:
        return f"{words} waits: {stopped}, so its copy was stopped"
    said = f"{words} was not installed: {why or 'devicectl said it was, and it is not there'}"
    note["failed"] = {"build": build, "said": said, "next": time.time() + RETRY_AFTER}
    return said


# ---- The passes ----


def config():
    try:
        root = json.loads(CONFIG.read_text())
        cockpit = str(root.get("cockpit") or "").rstrip("/")
        apps = [(a["name"], a["bundle"]) for a in root["apps"] if a.get("auto_install") is True]
    except (OSError, ValueError, KeyError, TypeError, AttributeError):
        raise Stop(f"{CONFIG} can't be read", 64) from None
    if not re.match(r"https://[^/]|http://127\.0\.0\.1[:/]", cockpit):
        raise Stop(f'{CONFIG} names no "cockpit" address with https', 64)
    if not apps:
        raise Stop(f'no app in {CONFIG} has "auto_install": true', 64)
    for name, bundle in apps:
        if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9.-]*", str(bundle)):
            raise Stop(f"{name} needs a bundle id in {CONFIG}", 64)
    return cockpit, apps


def run(dry):
    cockpit, apps = config()
    # Ended by launchd or a shutdown, it still stops its copy.
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(143))
    FOLDER.mkdir(parents=True, exist_ok=True)
    with open(FOLDER / "run.lock", "a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise Stop("another run is on", 75) from None
        return passes(cockpit, apps, dry)


def passes(cockpit, apps, dry):
    memory = FOLDER / "memory.json"
    try:
        notes = json.loads(memory.read_text())
    except (OSError, ValueError):
        notes = {}
    code = 0

    def say(name, note, line):
        if dry or note.get("said") != line:
            print(f"{time.strftime('%F %T')} {name}: {line}", flush=True)
        note["said"] = line

    def keep():
        if not dry:
            new = memory.with_suffix(".new")
            new.write_text(json.dumps(notes, indent=1))
            os.replace(new, memory)

    offers = {}
    for name, bundle in apps:
        note = notes.setdefault(bundle, {})
        try:
            offers[bundle] = newest(cockpit, bundle)
            note.pop("said", None)
        except Stop as e:
            say(name, note, f"{e}; nothing changed")
            code = max(code, e.code)
    wanted = set()
    if offers:
        for device, udid, kind in paired():
            note = notes.setdefault(udid, {})
            try:
                there = installed(udid)
                note.pop("said", None)
            except Stop as e:
                say(device, note, f"can't be reached: {e}")
                wanted |= set(offers)
                continue
            for name, bundle in apps:
                if bundle not in offers or bundle not in there:
                    continue
                note = notes.setdefault(f"{bundle} {udid}", {})
                try:
                    line = update(cockpit, bundle, udid, kind, there[bundle], offers[bundle], note, dry)
                except (Stop, OSError) as e:
                    line = f"build {offers[bundle]['build']} waits: {e}"
                    code = max(code, getattr(e, "code", 74))
                if number(offers[bundle]["build"] if offers[bundle] else 0) != number(note.get("top")):
                    wanted.add(bundle)
                say(f"{name} on {device}", note, line)
                keep()
    keep()
    if not dry:
        for bundle in set(offers) - wanted:
            package_path(bundle).unlink(missing_ok=True)
    return code


def schedule(minutes):
    if not re.fullmatch(r"[1-9][0-9]{0,3}", minutes):
        raise Stop(f"how many minutes is {minutes}?", 64)
    script = Path(__file__).resolve()
    if (script.parents[1] / ".git").is_file():
        raise Stop("this is a worktree, which may go away; schedule it from the main checkout", 64)
    config()
    if subprocess.run([str(BACKGROUND_ITEM), "check"]).returncode != 0:
        raise Stop("the schedule wasn't set up", 74)
    LOG.parent.mkdir(parents=True, exist_ok=True)
    job = plistlib.dumps({
        "Label": LABEL, "ProgramArguments": [str(script), "run"], "StartInterval": int(minutes) * 60, "RunAtLoad": True,
        "ProcessType": "Background", "StandardOutPath": str(LOG), "StandardErrorPath": str(LOG)})
    if subprocess.run([str(BACKGROUND_ITEM), "install", "BugKit Device Updater"], input=job).returncode != 0:
        raise Stop("the schedule wasn't set up", 74)
    print(f"bugkit-device-update: every {minutes} minutes from now on; its log is {LOG}")


def unschedule():
    if subprocess.run([str(BACKGROUND_ITEM), "uninstall", LABEL]).returncode != 0:
        raise Stop("the schedule wasn't removed", 74)
    print("bugkit-device-update: no longer scheduled")


def main(args):
    try:
        if args in (["run"], ["check"]):
            return run(dry=args == ["check"])
        if args[:1] == ["schedule"] and len(args) <= 2:
            return schedule(args[1] if len(args) == 2 else "5")
        if args == ["unschedule"]:
            return unschedule()
        if args in (["-h"], ["--help"]):
            return print(__doc__.strip())
        raise Stop("usage: run | check | schedule [minutes] | unschedule (--help)", 64)
    except Stop as e:
        print(f"bugkit-device-update: {e}", file=sys.stderr)
        return e.code


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
