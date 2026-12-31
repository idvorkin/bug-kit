#!/usr/bin/env python3
"""The full test round of each new build, for ota-watch.sh (story 108; docs/ops/deploying.md).

An app whose justfile has a `test-release` recipe gets each build sent to the Cockpit held (its docs/builds-contract.md),
and that recipe run on the same commit, in a checkout of its own, beside the build. 0 releases the build. 75 means the
Mac had no room: tried again. Anything else refuses it for good, with one notice.

One round runs at a time over all apps, also over two watchers (~/tmp/agent/locks/test-release.lock): a hotfix that is
already out first, then an app with nothing tested for 12 hours, then the shortest. It takes the app's newest build. A
running round is never restarted by a merge, and goes on when the watcher stops; the next watcher reads its result.

ota-watch.sh calls these; only `step` is for a person, to see what waits:
  test-rounds.py ready                          0 when this machine's Cockpit address and token are here
  test-rounds.py unfinished <app> <main>        print the commit to build before main's: one that was put back after its
                                                round had begun. Its messages go to stderr
  test-rounds.py queue <app> <repo> <commit>    record a build for the next step
  test-rounds.py put-off <app> <commit> <why>   0: not built now, and no round until it is queued again; 1: its round has
                                                begun, so build it
  test-rounds.py built <app> <commit> <worktree> <log> <exit of just ota>
                                                0: packages found in the log; 75: a busy lane, nothing built; 1: neither
  test-rounds.py failed <app> <commit>          its build failed
  test-rounds.py room                           print how busy the processor is; 75: too busy for one more build
  test-rounds.py step                           send, release or refuse, start a round, post notices: whatever is due

Environment: OTA_WATCH_STATE, OTA_WATCH_MAX_CPU, OTA_ROUND_MAX_CPU and OTA_WATCH_NOW as in ota-watch.sh;
OTA_WATCH_THREAD (its --thread);
OTA_COCKPIT_DIR (~/.config/cockpit-mate: config.json with `url`, and `token`);
OTA_ROUND_TIMEOUT (21600 s: a round that takes longer has failed).
"""

import contextlib
import fcntl
import functools
import hashlib
import http.client
import json
import os
import plistlib
import re
import signal
import subprocess
import sys
import time
import urllib.error
import urllib.request
import zipfile
from pathlib import Path

HOME = Path.home()
STATE = Path(os.environ.get("OTA_WATCH_STATE") or HOME / "tmp/agent/ota-watch")
FILE = STATE / "rounds.json"
RESULT = STATE / "round-result.json"
ROUND_LOCK = HOME / "tmp/agent/locks/test-release.lock"
LEDGER = Path(os.environ.get("OTA_UPLOAD_LOG") or HOME / "tmp/agent/notes/ota-uploads.log")
THREAD = os.environ.get("OTA_WATCH_THREAD", "")
BUSY = 75
BUSY_AGAIN = 300
OVERDUE = 12 * 3600
LATE = 3 * 3600
CALL_LIMIT = 900
ASK_EVERY = 300
FORGET = 2 * 86400  # the Cockpit keeps a build that isn't on offer this long


def seconds(name, default):
    return int(os.environ.get(name) or default)


def now():
    return int(os.environ.get("OTA_WATCH_NOW") or time.time())


def say(text):
    print(f"ota-watch {time.strftime('%H:%M:%S')}: {text}", flush=True)


@functools.cache  # a step asks once for each waiting app, with rounds.lock held
def processor_use():
    """Percent of all cores in use over 10 seconds, or None and why there is no reading. Not the load average: on macOS
    that counts waiting threads too, so it is high on a Mac with idle cores."""
    try:
        out = subprocess.run(["iostat", "-n", "0", "-c", "2", "-w", "10"], capture_output=True, text=True, check=True,
                             timeout=30).stdout
        # After two header lines, the first reading is the average since the Mac started. User, system and idle are
        # three characters wide each, so they touch at 100.
        _, _, _, last = out.splitlines()
        return 100 - int(last[6:9]), None
    except (OSError, subprocess.SubprocessError, ValueError) as e:
        return None, str(e)


def room(setting, limit):
    """Whether the Mac has room for one more, and what was read. No reading counts as room, or a broken iostat would
    hold every build back for ever."""
    limit, (used, problem) = seconds(setting, limit), processor_use()
    if used is None:
        return True, f"processor use unknown: {problem}"
    return used < limit, f"processor {used}%, limit {limit}%"


def write_json(path, value):
    new = path.with_name(path.name + ".new")
    new.write_text(json.dumps(value, indent=1))
    os.replace(new, path)


# ---- The Cockpit ----


class NoAnswer(Exception):
    """Not confirmed: the same call can be made again."""


class Unwelcome(NoAnswer):
    """As NoAnswer, and it stays so until a person gives this machine a new token."""


class NoRedirect(urllib.request.HTTPRedirectHandler):
    # urllib would carry the token along to wherever a redirect points.
    def redirect_request(self, *args, **kwargs):
        return None


def cockpit():
    """(address, token), both from one folder, so a trial's address never gets the real token."""
    folder = Path(os.environ.get("OTA_COCKPIT_DIR") or HOME / ".config/cockpit-mate")
    try:
        url = str(json.loads((folder / "config.json").read_text())["url"]).rstrip("/")
        token = (folder / "token").read_text().strip()
    except (OSError, ValueError, KeyError, TypeError) as e:
        raise SystemExit(f"test-rounds: no Cockpit address and token in {folder} ({type(e).__name__})")
    if not re.match(r"https://|http://(127\.0\.0\.1|localhost)[:/]", url + "/") or not token:
        raise SystemExit(f"test-rounds: {folder} needs an https url and a token")
    return url, token


def call(method, path, body=None, package=None):
    """(status, answer), or NoAnswer."""
    url, token = cockpit()
    request = urllib.request.Request(url + path, method=method, headers={"Authorization": f"Bearer {token}"})
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}), NoRedirect)

    def late(*_):
        raise NoAnswer(f"no answer within {CALL_LIMIT} s")

    # The socket's own timeout starts again with every piece that moves, so it can't bound a slow upload.
    before = signal.signal(signal.SIGALRM, late)
    signal.alarm(CALL_LIMIT)
    try:
        with contextlib.ExitStack() as stack:
            if package:
                request.data = stack.enter_context(open(package, "rb"))
                request.add_header("Content-Length", str(os.path.getsize(package)))
                request.add_header("Content-Type", "application/octet-stream")
            elif body is not None:
                request.data = json.dumps(body).encode()
                request.add_header("Content-Type", "application/json")
            try:
                answer = stack.enter_context(opener.open(request, timeout=120))
            except urllib.error.HTTPError as e:
                answer = stack.enter_context(e)
            status, text = answer.status, answer.read()
    except (OSError, http.client.HTTPException) as e:
        raise NoAnswer(f"no answer ({getattr(e, 'reason', None) or e})") from None
    finally:
        signal.alarm(0)
        signal.signal(signal.SIGALRM, before)
    try:
        got = json.loads(text)
    except ValueError:
        got = None
    if status in (401, 403):
        raise Unwelcome(f"the Cockpit refused this machine's token ({status}): it needs a new one")
    if status == 404 or (status == 409 and path == "/builds/release"):
        return status, got if isinstance(got, dict) else {}
    if not isinstance(got, dict) or status >= 500 or 300 <= status < 400 or status in (408, 429):
        raise NoAnswer(f"the Cockpit answered {status}")
    return status, got


# ---- What is kept: rounds.json ----


@contextlib.contextmanager
def kept():
    STATE.mkdir(parents=True, exist_ok=True)
    with open(STATE / "rounds.lock", "a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        try:
            st = json.loads(FILE.read_text())
        except FileNotFoundError:
            st = {"apps": {}, "running": None, "notices": [], "asked": 0}
        try:
            yield st
        finally:
            write_json(FILE, st)


def said(app, name, key, text):
    """One line for each change of state, not one per pass."""
    if app.get("said") != key:
        app["said"] = key
        say(f"{name}: {text}")


def notice(st, name, build, what, text):
    key = f"ota-watch-{name}-{build['commit'][:12]}-{what}"
    if not any(n["id"] == key for n in st["notices"]):
        st["notices"].append({"id": key, "text": f"{name}: {text}"})
    say(f"{name}: {text.splitlines()[0]}")


def find(app, commit):
    return next((b for b in app["builds"] if b["commit"] == commit), None)


def newer(app, build):
    return app["builds"][app["builds"].index(build) + 1:]


def undecided(app, build):
    """Its round ended without a verdict. A newer build that came meanwhile takes its place, and its age."""
    build["round"] = None
    if not build.get("hotfix"):
        for b in newer(app, build):
            b["since"] = min(b["since"], build["since"])


def pending(app):
    """The builds a round may take: a hotfix that is out untested, and the newest. When the newest has its verdict
    before its package is made, an older one that waits is not the newest."""
    return [b for b in app["builds"] if not b["round"] and not b["skipped"]
            and (b.get("hotfix") or b is app["builds"][-1])]


# ---- The packages of a build ----


def sha256(path):
    digest = hashlib.sha256()
    with open(path, "rb") as f:
        for piece in iter(lambda: f.read(1 << 20), b""):
            digest.update(piece)
    return digest.hexdigest()


def facts(package):
    """(commit, bundle id) as an .ipa's or a zipped Mac app's own Info.plist names them."""
    with zipfile.ZipFile(package) as z:
        inside = r"Payload/[^/]+\.app/Info\.plist|[^/]+\.app/Contents/Info\.plist"
        [plist] = [n for n in z.namelist() if re.fullmatch(inside, n)]
        info = plistlib.loads(z.read(plist))
    for key in ("BugKitCommit", "GitSha", "BUGKIT_COMMIT"):
        if re.fullmatch(r"[0-9a-f]{7,40}(-dirty)?", str(info.get(key))):
            return info[key], info.get("CFBundleIdentifier")
    return None, None


def packages(log, worktree, commit):
    """What `just ota` says it made. An ota-build.sh from before OTA_HOLD names it as an upload that failed."""
    found = {}
    for line in Path(log).read_text(errors="replace").splitlines():
        m = re.match(r"ota-package: (\S+) at (.+)$", line) or re.match(
            r"ota-build: publication to .*?([^/ ]+\.ipa) (?:unconfirmed .*|failed); package at (.+)$", line)
        if m:
            found[m[1]] = os.path.join(worktree, m[2])
    made = []
    for file, path in found.items():
        if not re.fullmatch(rf"[A-Za-z0-9][A-Za-z0-9._-]*-{commit[:8]}\.(ipa|zip)", file):
            raise ValueError(f"{file} is not named for main's {commit[:8]}")
        try:
            marker, bundle = facts(path)
        except (OSError, ValueError, zipfile.BadZipFile, plistlib.InvalidFileException) as e:
            raise ValueError(f"{path} can't be read ({e})")
        if not marker or not commit.startswith(marker):
            raise ValueError(f"{path} says it is {marker}, not {commit[:8]}")
        if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9.-]*", str(bundle)):
            raise ValueError(f"{path} names no bundle id")
        made.append({"file": file, "path": path, "sha256": sha256(path), "bundle": bundle,
                     "sent": False, "tried": False, "decided": False})
    return made


# ---- A round, in a process of its own ----


def free(path):
    """The lock's open file when nobody holds it, else None."""
    path.parent.mkdir(parents=True, exist_ok=True)
    lock = open(path, "a")
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        return lock
    except BlockingIOError:
        lock.close()
        return None


def stop_group(recipe):
    # macOS answers EPERM, not ESRCH, while all that is left of a group is dead and not yet reaped.
    with contextlib.suppress(ProcessLookupError, PermissionError):
        for sign in (signal.SIGTERM, signal.SIGKILL):
            os.killpg(recipe.pid, sign)
            deadline = time.monotonic() + 20
            while time.monotonic() < deadline:
                recipe.poll()
                os.killpg(recipe.pid, 0)
                time.sleep(0.05)


def run_round(name, repo, commit, overdue):
    """The round's own process. It holds both locks through descriptors it was started with, so the round counts as
    running until it ends, whatever becomes of the watcher."""
    folder = STATE / name
    checkout, log, notes = folder / "round-checkout", folder / f"round-{commit[:8]}.log", folder / "round-notes"
    recipe = None
    stopping = False
    started = time.time()

    def stop(*_):
        nonlocal stopping
        stopping = True
        if recipe:
            signal.signal(signal.SIGTERM, signal.SIG_IGN)
            stop_group(recipe)
            os._exit(1)

    signal.signal(signal.SIGTERM, stop)
    notes.write_text("")
    for old in sorted(folder.glob("round-*.log"), key=os.path.getmtime)[:-9]:
        old.unlink()
    with open(log, "w") as out:

        def git(where, *args):
            return subprocess.run(["git", "-C", str(where), *args], stdout=out, stderr=out).returncode == 0

        if not (checkout / ".git").exists():
            git(repo, "worktree", "prune")
            git(repo, "worktree", "add", "-q", "--detach", str(checkout), commit)
        # Ignored files stay, such as derived data: they keep the next round quick.
        if not (git(checkout, "checkout", "-q", "--detach", "-f", commit) and git(checkout, "clean", "-fdq")):
            rc, why = BUSY, f"can't check out {commit[:8]}"
        else:
            env = {k: v for k, v in os.environ.items() if not k.startswith("OTA_")}
            env.update(TEST_RELEASE_NOTES=str(notes), TEST_RELEASE_OVERDUE=overdue)
            limit, why = seconds("OTA_ROUND_TIMEOUT", 21600), ""
            try:
                if stopping:
                    return
                recipe = subprocess.Popen(["just", "test-release"], cwd=checkout, env=env, stdin=subprocess.DEVNULL,
                                          stdout=out, stderr=out, start_new_session=True)
                if stopping:
                    stop()
                rc = recipe.wait(limit)
                stop_group(recipe)
            except subprocess.TimeoutExpired:
                rc, why = 124, f"did not finish within {limit} s"
                stop_group(recipe)
            except OSError as e:
                rc, why = BUSY, f"just can't be started ({e})"
    if stopping:
        return
    write_json(RESULT, {"app": name, "commit": commit, "rc": rc, "why": why, "seconds": int(time.time() - started),
                        "notes": notes.read_text(errors="replace").splitlines()})


def start(st, name, app, build):
    """None once its round runs, else why it can't."""
    fits, reading = room("OTA_ROUND_MAX_CPU", 85)
    if not fits:
        return f"the Mac is busy ({reading})"
    everyones = free(ROUND_LOCK)
    if not everyones:
        return "another watcher's round is running"
    own = free(STATE / "round.lock")
    if not own:
        everyones.close()
        return "a round is still running"
    with everyones, own:
        overdue = "1" if is_overdue(app) else "0"
        (STATE / name).mkdir(exist_ok=True)
        with open(STATE / name / "round-runner.log", "w") as errors:
            build["round"] = "running"
            if app.get("said") == f"busy {build['commit']}":
                build["unsaid"] = reading
            else:
                build.pop("unsaid", None)
            st["running"] = {"app": name, "commit": build["commit"]}
            write_json(FILE, st)
            try:
                subprocess.Popen([sys.executable, __file__, "_round", name, app["repo"], build["commit"], overdue],
                                 stdin=subprocess.DEVNULL, stdout=errors, stderr=errors, start_new_session=True,
                                 pass_fds=(everyones.fileno(), own.fileno()))
            except OSError as e:
                build["round"] = None
                build.pop("unsaid", None)
                st["running"] = None
                return f"the round can't be started ({e})"
    # A recipe that keeps finding the Mac busy is one state, however often it is tried.
    if "unsaid" not in build:
        said(app, name, f"round {build['commit']}",
             f"{build['commit'][:8]} is in its full test round ({STATE / name}/round-{build['commit'][:8]}.log; "
             f"{reading})")
    return None


def is_overdue(app):
    return app["untested_since"] is not None and now() - app["untested_since"] >= OVERDUE


# ---- One step ----


def take_in(st):
    """collect(), with what it took kept before the result is deleted."""
    busy = collect(st)
    if not busy and RESULT.exists():
        write_json(FILE, st)
        RESULT.unlink()
    return busy


def collect(st):
    """Take in the round that ended. True while one still runs."""
    running = st["running"]
    own = free(STATE / "round.lock")
    if not own:
        return True
    own.close()
    try:
        result = json.loads(RESULT.read_text())
    except FileNotFoundError:
        result = {}
    st["running"] = None
    if running and (result.get("app"), result.get("commit")) != (running["app"], running["commit"]):
        name, commit = running["app"], running["commit"]
        build = find(st["apps"][name], commit)
        if build:
            build.pop("unsaid", None)
            undecided(st["apps"][name], build)
            say(f"{name}: the round of {commit[:8]} was cut off; it starts again, on the newest build")
    if not result:
        return False
    name, commit = result["app"], result["commit"]
    app = st["apps"].get(name)
    build = find(app, commit) if app else None
    if not build or build["round"] in ("passed", "failed"):
        return False
    build["skipped"] = False
    short = commit[:8]
    reading = build.pop("unsaid", None)
    if result["rc"] == BUSY:
        undecided(app, build)
        build["not_before"] = now() + BUSY_AGAIN
        app["wait"] = result["why"] or "its test-release found the Mac busy (75)"
        said(app, name, f"busy {build['commit']}",
             f"{short} waits for its test round: {app['wait']}; trying every 5 minutes")
        return False
    if reading is not None:
        say(f"{name}: {short} ran its full test round ({reading})")
    app["seconds"] = result["seconds"]
    build.update(round="failed" if result["rc"] else "passed", rc=result["rc"], why=result["why"],
                 notes=result["notes"])
    return False


def named(build, kind):
    return [line.split(":", 1)[1].strip() for line in build.get("notes", []) if line.startswith(kind + ":")]


def listed(names):
    return ", ".join(names[:20]) + (f" and {len(names) - 20} more" if len(names) > 20 else "")


def not_confirmed(st, name, app, build, p, what, e):
    why = str(e)
    p["tries"] = p.get("tries", 0) + 1
    p["next"] = now() + (600 if p["tries"] == 1 else 3600)
    said(app, name, f"{what} {p['file']} {p['tries'] > 1} {why}",
         f"{what} {p['file']} is not confirmed: {why}. "
         + ("Trying again in 10 minutes" if p["tries"] == 1 else "Trying again hourly"))
    if isinstance(e, Unwelcome) and p["tries"] == 1:
        notice(st, name, build, "token",
               f"{what} {build['commit'][:8]}: {why}. Tested builds are not offered until then.")


def send(st, name, app, build, p):
    try:
        intact = sha256(p["path"]) == p["sha256"]
    except OSError:
        intact = False
    if not intact:
        last = STATE / name / "last"
        recorded = last.read_text().split(" ")[0] if last.exists() else build["commit"]
        if app["newest"] == recorded == build["commit"]:
            if build["build"] == "building":
                return
            last.unlink(missing_ok=True)  # still main: ota-watch.sh builds it again
            build["build"] = "building"
        else:
            p["decided"] = True
        say(f"{name}: {p['file']} is missing or changed; it is not sent")
        return
    p["tried"] = True
    write_json(FILE, st)
    try:
        status, got = call("PUT", f"/builds/{p['file']}", package=p["path"])
        if status in (409, 422):
            p["decided"] = True
            notice(st, name, build, f"not-taken-{tag(p)}",
                   f"the Cockpit did not take the build {p['file']}: {got.get('error') or status}. It is not offered.")
            return
        states = ("held",) if status == 201 else ("held", "hotfix", "released", "failed", "left")
        if (status not in (200, 201) or got.get("ok") is not True or got.get("file") != p["file"]
                or got.get("state") not in states):
            raise NoAnswer(f"the Cockpit answered {status} for {p['file']}")
    except NoAnswer as e:
        not_confirmed(st, name, app, build, p, "sending", e)
        return
    p.update(sent=True, tries=0, next=0)
    if got["state"] == "hotfix":
        build["hotfix"] = True
    ledger(name, f"{p['file']} -> the Cockpit, {got['state']} (sha256 {p['sha256'][:16]})")
    say(f"{name}: {p['file']} is at the Cockpit, {got['state']}")


def tag(p):
    return hashlib.sha256(p["file"].encode()).hexdigest()[:12]


def ledger(name, text):
    with contextlib.suppress(OSError):
        LEDGER.parent.mkdir(parents=True, exist_ok=True)
        with open(LEDGER, "a") as f:
            f.write(f"{time.strftime('%Y-%m-%d %H:%M:%S')} {name}: {text}\n")


def decide(st, name, app, build, p):
    """Release or refuse one package whose round ended."""
    passed = build["round"] == "passed"
    body = {"file": p["file"]}
    if not passed:
        why = listed(named(build, "failed")) or build["why"] or f"test-release ended with {build['rc']}"
        body["why"] = why[:500]
    try:
        status, got = call("POST", "/builds/" + ("release" if passed else "refuse"), body)
        if status == 200:
            states = ("released", "left") if passed else ("failed", "left")
            platform = "mac" if p["file"].endswith(".zip") else "ios"
            if (got.get("ok") is not True or got.get("file") != p["file"] or got.get("state") not in states
                    or not isinstance(got.get("went_out"), bool) or got.get("platform", platform) != platform):
                raise NoAnswer(f"unexpected decision for {p['file']}")
            got["platform"] = platform
        elif status != 404 and not (passed and status == 409):
            raise NoAnswer(f"the Cockpit answered {status} for {p['file']}")
    except NoAnswer as e:
        not_confirmed(st, name, app, build, p, "releasing" if passed else "refusing", e)
        return
    if passed and status == 404:
        p["sent"] = False
        say(f"{name}: {p['file']} is gone from the Cockpit; sending it again")
        return
    p["decided"] = True
    if passed:
        offered = status == 200 and got.get("state") == "released"
        if offered:
            build["released"] = True
            app["untested_since"] = min((b["since"] for b in newer(app, build) if not b["skipped"]
                                         and b["round"] != "failed" and not b.get("released")), default=None)
        text = "released: its full test round passed" if offered else (
            f"not released: {got.get('error') or 'its state there is ' + str(got.get('state'))}")
        ledger(name, f"{p['file']} {text}")
        say(f"{name}: {p['file']} {text}")
    elif status == 200 and got["went_out"]:
        build["was_out"] = True
        hotfix_failed(st, name, app, build, p, got)


def finish(st, name, app, build):
    short, left = build["commit"][:8], left_to_do(app, build)
    if build["round"] == "passed" and left:
        notice(st, name, build, "round-notes",
               "\n".join([f"{short} passed its full test round, with something left to do.", *left]))
    elif build["round"] == "failed" and not build.get("was_out"):
        notice(st, name, build, "round-failed", "\n".join(
            [f"{short} failed its full test round and is not offered.", *what_failed(name, app, build)]))
    if build["round"]:
        app["told"] = named(build, "flaky") + named(build, "skipped")
    app["builds"].remove(build)


def left_to_do(app, build):
    shaky, skipped = named(build, "flaky"), named(build, "skipped")
    if all(n in app["told"] for n in shaky + skipped):
        return []
    return ([f"Passed only when tried again, to repair: {listed(shaky)}"] if shaky else []) + (
        [f"Not run, to run later: {listed(skipped)}"] if skipped else [])


def what_failed(name, app, build):
    tests = listed(named(build, "failed"))
    return [f"What failed: {tests}" if tests else
            f"The round {build['why']}." if build["why"] else f"test-release ended with {build['rc']}.",
            *left_to_do(app, build), f"Log: {STATE / name}/round-{build['commit'][:8]}.log"]


def hotfix_failed(st, name, app, build, p, got):
    """At once for each package that was out, whatever becomes of the build's others."""
    on = got.get("offered")
    number = on.get("build") if isinstance(on, dict) else None
    if got["platform"] == "mac":
        back = f"The way back on a Mac that has it: scripts/mac-update.sh back {p['bundle']}"
    elif type(number) in (int, str) and re.fullmatch(r"[0-9]+", str(number)):
        back = (f"The way back on an iPhone or iPad that has it: install build {number} from the builds page over it. "
                "Do not delete the app.")
    else:
        back = "The builds page has the way back. Do not delete the app."
    notice(st, name, build, f"hotfix-failed-{tag(p)}", "\n".join(
        [f"{p['file']} failed its full test round after it was already out. The builds page no longer offers it.",
         back, *what_failed(name, app, build)]))


def unfinished(st, name, main):
    """The build that was put back and must be made before main's newer commit, or None: without its package, the round
    that runs for it or passed is lost. One that failed needs no package, and is told when main's commit is queued. One
    without a round waits for main's to take its place."""
    app = st["apps"].get(name, {"builds": []})
    for build in [b for b in app["builds"] if b["build"] == "building" and b["commit"] != main]:
        # Not for ever: a build that is put back each time may need what main has now.
        if build["round"] in ("running", "passed") and now() - build["queued"] < OVERDUE:
            return build
        if not build["packages"] and not build["round"]:
            build["due"] = False
            app["wait"] = "main moved before its build"
    return None


def supersede(st):
    """A newer build is here, so an older one without a round gets none, unless it went out as a hotfix."""
    out = []
    for app in st["apps"].values():
        newest = max((i for i, b in enumerate(app["builds"]) if b["build"] == "built"), default=0)
        for b in app["builds"][:newest]:
            if not b["round"] and not b["skipped"] and not b.get("hotfix"):
                b["skipped"] = True
                st["asked"] = 0
        out += [b for b in app["builds"] if not b["round"] and any(p["tried"] or p["sent"] for p in b["packages"])]
    if not out or now() - st["asked"] < ASK_EVERY:
        return
    st["asked"] = now()
    try:
        status, got = call("GET", "/builds/state.json")
    except NoAnswer:
        return
    if status != 200 or not isinstance(got.get("builds"), list):
        return
    hot = {row["file"] for row in got["builds"] if isinstance(row, dict) and row.get("state") == "hotfix"
           and isinstance(row.get("file"), str)}
    for b in out:
        if any(p["file"] in hot for p in b["packages"]):
            b.update(skipped=False, hotfix=True)
    for app in st["apps"].values():
        app["builds"] = [b for b in app["builds"] if not b["skipped"] or now() - b["queued"] < FORGET]


def begin(st):
    """Start the round whose turn it is, or say why none can start."""
    turn = [(not b.get("hotfix"), not is_overdue(app), app["seconds"], name, b)
            for name, app in st["apps"].items() for b in pending(app)
            if b["due"] and b["not_before"] <= now()]
    for *_, name, build in sorted(turn, key=lambda t: t[:4]):
        app = st["apps"][name]
        why = start(st, name, app, build)
        if not why:
            return
        app["wait"] = why
        said(app, name, f"waits {build['commit']} {app['wait'].split('(')[0]}",
             f"{build['commit'][:8]} waits for its test round: {app['wait']}")


def late(st):
    running = st["running"]["app"] if st["running"] else None
    for name, app in st["apps"].items():
        since = min((b["since"] for b in pending(app)), default=None)
        if since is None or running == name or app["late_told"] == since or now() - since < LATE:
            continue
        app["late_told"] = since
        why = f"{running}'s round is running" if running else app["wait"] or "a round is still running"
        notice(st, name, pending(app)[-1], "round-late",
               f"new builds have waited {(now() - since) // 3600} hours for a full test round: {why}. They stay held.")


def post(st):
    for n in list(st["notices"]):
        if THREAD:
            try:
                sent = subprocess.run(["larry", "post", "--thread", THREAD, "--id", n["id"]], input=n["text"] + "\n",
                                      text=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=120)
            except (OSError, subprocess.TimeoutExpired):
                return
            if sent.returncode:
                return
        st["notices"].remove(n)


def step(st):
    busy = take_in(st)
    # First, while the newest build is still kept: once it is finished, nothing says that an older one is not the newest.
    supersede(st)
    for name, app in st["apps"].items():
        for build in list(app["builds"]):
            if build["skipped"] or not build["packages"]:
                continue
            for p in build["packages"]:
                if p["decided"] or p.get("next", 0) > now():
                    continue
                if not p["sent"]:
                    send(st, name, app, build, p)
                if p["sent"] and build["round"] in ("passed", "failed"):
                    decide(st, name, app, build, p)
            if all(p["decided"] for p in build["packages"]) and build["round"] != "running":
                finish(st, name, app, build)
    if not busy:
        begin(st)
    late(st)
    post(st)


def main(argv):
    if argv[:1] == ["_round"]:
        return run_round(*argv[1:])
    if argv in (["-h"], ["--help"], []):
        print(__doc__)
        return 0 if argv else 64
    verb, *args = argv
    if verb == "ready" and not args:
        cockpit()
        return 0
    if verb == "room" and not args:
        fits, reading = room("OTA_WATCH_MAX_CPU", 90)
        print(reading)
        return 0 if fits else BUSY
    if (verb, len(args)) not in (("unfinished", 2), ("queue", 3), ("put-off", 3), ("built", 5), ("failed", 2),
                                 ("step", 0)):
        print("test-rounds: unknown command (--help)", file=sys.stderr)
        return 64
    if verb in ("step", "unfinished") and not FILE.exists():
        return 0
    with kept() as st:
        rc = 0
        if verb == "unfinished":
            with contextlib.redirect_stdout(sys.stderr):
                take_in(st)
                build = unfinished(st, *args)
            if build:
                print(build["commit"])
        elif verb == "queue":
            name, repo, commit = args
            app = st["apps"].setdefault(name, {"builds": [], "seconds": 0, "told": [], "untested_since": None,
                                               "late_told": None, "wait": None})
            app.update(repo=repo, newest=commit)
            before = app["builds"][-1] if app["builds"] else None
            for b in [b for b in app["builds"] if not b["packages"] and b["commit"] != commit]:
                if b["round"] == "failed":
                    finish(st, name, app, b)
                else:
                    app["builds"].remove(b)
            if not find(app, commit):
                superseded = before and not (before["round"] or before["skipped"] or before.get("hotfix"))
                app["builds"].append({"commit": commit, "queued": now(), "build": "building", "packages": [],
                                      "since": before["since"] if superseded else now(),
                                      "round": None, "skipped": False, "not_before": 0})
                if app["untested_since"] is None:
                    app["untested_since"] = now()
            for b in app["builds"]:
                b["due"] = True
        elif verb == "put-off":
            name, commit, why = args
            app = st["apps"][name]
            build = find(app, commit)
            if build["round"]:
                return 1
            build["due"] = False
            app["wait"] = why
        elif verb == "built":
            name, commit, worktree, log, code = args
            app = st["apps"][name]
            try:
                made = packages(log, worktree, commit)
                if not made:
                    if code == "75":
                        return 75
                    raise ValueError("just ota named no package")
                build = find(app, commit)
                previous = {p["file"]: p for p in build["packages"]}
                for p in made:
                    if p["file"] not in previous or not previous[p["file"]]["sent"]:
                        previous[p["file"]] = p
                build.update(build="built", packages=list(previous.values()))
            except ValueError as e:
                print(f"test-rounds: {e}", file=sys.stderr)
                rc = 1
        elif verb == "failed":
            app = st["apps"][args[0]]
            build = find(app, args[1])
            if build:
                # One that is at the Cockpit since an earlier build of this commit still gets its verdict.
                build.update(build="built", packages=[p for p in build["packages"] if p["sent"]])
                if not build["packages"]:
                    app["builds"].remove(build)
        else:
            step(st)
    return rc


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
