"""The shared release scripts (story 048): asc-key.sh, stamp-build-number.sh, check-build-numbers.sh and ota-build.sh,
each run under macOS's /bin/bash (3.2, which can't source a process substitution), with fake xcodebuild, lockf, ssh and
scp. The repositories, plists and packages are real files."""

import fcntl
import os
import plistlib
import shutil
import subprocess
import time
import zipfile
from datetime import datetime, timezone
from pathlib import Path

import pytest

SCRIPTS = Path(__file__).resolve().parents[1]
BASH = "/bin/bash"
needs_mac = pytest.mark.skipif(not shutil.which("plutil"), reason="plutil and PlistBuddy are macOS tools")


def git(repo: Path, *args: str) -> str:
    env = {**os.environ, "GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@e", "GIT_COMMITTER_NAME": "t",
           "GIT_COMMITTER_EMAIL": "t@e"}
    return subprocess.run(["git", "-C", str(repo), *args], check=True, capture_output=True, text=True,
                          env=env).stdout.strip()


def make_repo(path: Path, commits: int = 3) -> Path:
    path.mkdir(parents=True)
    git(path, "init", "-q", "-b", "main")
    for i in range(commits):
        (path / "f.txt").write_text(str(i))
        git(path, "add", "f.txt")
        git(path, "commit", "-q", "-m", f"c{i}")
    return path


def run_bash(script: str, cwd: Path, env: dict, *args: str):
    return subprocess.run([BASH, "-c", script, "t", *args], cwd=cwd, capture_output=True, text=True, env=env)


# ---- asc-key.sh ----

LOAD = ('set -u; . "' + str(SCRIPTS) + '/asc-key.sh"; asc_key_load "$1"; asc_key_flags; '
        'echo "id=${ASC_KEY_ID} issuer=${ASC_ISSUER_ID} path=${ASC_KEY_PATH} n=${#ASC_AUTH[@]}"; '
        'if asc_key_ready; then printf "%s\\n" "${ASC_AUTH[1]}"; fi')


def key_env(tmp_path: Path, **extra) -> dict:
    env = {k: v for k, v in os.environ.items() if not k.startswith("ASC_")}
    env.update({"HOME": str(tmp_path / "home"), **extra})
    return env


def make_key(tmp_path: Path) -> Path:
    key = tmp_path / "secrets" / "AuthKey_TEST.p8"
    key.parent.mkdir(parents=True, exist_ok=True)
    key.write_text("-----BEGIN PRIVATE KEY-----\nfake\n-----END PRIVATE KEY-----\n")
    return key


def test_asc_key_reads_values_line_by_line_and_never_evaluates_them(tmp_path):
    repo = make_repo(tmp_path / "app")
    key = make_key(tmp_path)
    (repo / "scripts").mkdir()
    (repo / "scripts" / "asc-key.local").write_text(
        f'ASC_KEY_ID="KEY$(touch {tmp_path}/pwned)"\r\nASC_ISSUER_ID=issuer-1\nASC_KEY_PATH={key}')
    out = run_bash(LOAD, repo, key_env(tmp_path), "scripts/asc-key.local")
    assert out.returncode == 0, out.stderr
    assert f"id=KEY$(touch {tmp_path}/pwned) issuer=issuer-1 path={key} n=6" in out.stdout
    assert not (tmp_path / "pwned").exists()
    assert str(key.resolve()) == out.stdout.splitlines()[-1]


def test_asc_key_environment_wins_and_a_missing_value_means_no_flags(tmp_path):
    repo = make_repo(tmp_path / "app")
    (repo / "scripts").mkdir()
    (repo / "scripts" / "asc-key.local").write_text("ASC_KEY_ID=fromfile\n")
    out = run_bash(LOAD, repo, key_env(tmp_path, ASC_KEY_ID="fromenv"), "scripts/asc-key.local")
    assert "id=fromenv issuer= path= n=0" in out.stdout


def test_asc_key_a_worktree_falls_back_to_the_main_checkouts_file(tmp_path):
    repo = make_repo(tmp_path / "app")
    key = make_key(tmp_path)
    (repo / "scripts").mkdir()
    (repo / "scripts" / "asc-key.local").write_text(f"ASC_KEY_ID=k\nASC_ISSUER_ID=i\nASC_KEY_PATH={key}\n")
    wt = tmp_path / "wt"
    git(repo, "worktree", "add", "-q", str(wt))
    out = run_bash(LOAD, wt, key_env(tmp_path), "scripts/asc-key.local")
    assert "n=6" in out.stdout
    stored_key = repo / "AuthKey_X.p8"
    key.rename(stored_key)
    key.symlink_to(stored_key)
    out = run_bash(LOAD, wt, key_env(tmp_path), "scripts/asc-key.local")
    assert "n=0" in out.stdout
    assert "inside a Git checkout" in out.stderr


def test_asc_key_the_machine_wide_file_serves_an_app_without_its_own(tmp_path):
    repo = make_repo(tmp_path / "app")
    key = make_key(tmp_path)
    env = key_env(tmp_path)
    shared = Path(env["HOME"]) / ".config" / "bug-kit" / "asc-key.local"
    shared.parent.mkdir(parents=True)
    shared.write_text(f"ASC_KEY_ID=k\nASC_ISSUER_ID=i\nASC_KEY_PATH={key}\n")
    out = run_bash(LOAD, repo, env, "scripts/asc-key.local")
    assert "n=6" in out.stdout


def test_asc_key_a_key_file_inside_the_checkout_is_refused(tmp_path):
    repo = make_repo(tmp_path / "app")
    key = repo / "AuthKey_X.p8"
    key.write_text("k")
    env = key_env(tmp_path, ASC_KEY_ID="k", ASC_ISSUER_ID="i", ASC_KEY_PATH=str(key))
    out = run_bash(LOAD, repo, env, "")
    assert "n=0" in out.stdout
    assert "inside a Git checkout" in out.stderr


def test_asc_key_flags_require_a_regular_file(tmp_path):
    repo = make_repo(tmp_path / "app")
    key = make_key(tmp_path)
    env = key_env(tmp_path, ASC_KEY_ID="k", ASC_ISSUER_ID="i", ASC_KEY_PATH=str(key.parent))
    out = run_bash(LOAD, repo, env, "")
    assert "n=0" in out.stdout


# ---- stamp-build-number.sh ----

def stamp(tmp_path: Path, repo: Path, plist: Path, **extra):
    env = {k: v for k, v in os.environ.items() if k not in ("CURRENT_PROJECT_VERSION", "GIT_SHA", "SRCROOT")}
    env.update(extra)
    return subprocess.run([BASH, str(SCRIPTS / "stamp-build-number.sh"), str(plist), str(repo)],
                          capture_output=True, text=True, env=env)


def write_plist(path: Path, **values) -> Path:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(plistlib.dumps({"CFBundleIdentifier": "com.example.app", "CFBundleVersion": "1", **values}))
    return path


@needs_mac
def test_stamp_sets_the_commit_count_and_fills_a_gitsha_placeholder(tmp_path):
    repo = make_repo(tmp_path / "app", commits=4)
    plist = write_plist(tmp_path / "Info.plist", GitSha="dev")
    out = stamp(tmp_path, repo, plist)
    assert out.returncode == 0, out.stderr
    data = plistlib.loads(plist.read_bytes())
    assert data["CFBundleVersion"] == "4"
    assert data["GitSha"] == git(repo, "rev-parse", "--short", "HEAD")


@needs_mac
def test_stamp_writes_when_this_build_was_made_over_an_earlier_builds_time(tmp_path):
    # The built date on the Build page (story 035), in the form BugKitAboutInfo reads.
    repo = make_repo(tmp_path / "app")
    fresh = write_plist(tmp_path / "fresh" / "Info.plist")
    again = write_plist(tmp_path / "again" / "Info.plist", BugKitBuilt="2026-12-01T08:00:00Z")
    for plist in (fresh, again):
        before = datetime.now(timezone.utc).replace(microsecond=0)
        out = stamp(tmp_path, repo, plist)
        assert out.returncode == 0, out.stderr
        built = plistlib.loads(plist.read_bytes())["BugKitBuilt"]
        at = datetime.strptime(built, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=timezone.utc)
        assert before <= at <= datetime.now(timezone.utc)


@needs_mac
def test_stamp_leaves_a_passed_in_build_number_alone(tmp_path):
    repo = make_repo(tmp_path / "app")
    plist = write_plist(tmp_path / "Info.plist", CFBundleVersion="4300")
    out = stamp(tmp_path, repo, plist, CURRENT_PROJECT_VERSION="4300")
    assert out.returncode == 0
    assert plistlib.loads(plist.read_bytes())["CFBundleVersion"] == "4300"
    assert "GitSha" not in plistlib.loads(plist.read_bytes())


@needs_mac
def test_stamp_replaces_the_xcode_template_placeholder(tmp_path):
    repo = make_repo(tmp_path / "app", commits=4)
    plist = write_plist(tmp_path / "Info.plist")
    out = stamp(tmp_path, repo, plist, CURRENT_PROJECT_VERSION="1")
    assert out.returncode == 0, out.stderr
    assert plistlib.loads(plist.read_bytes())["CFBundleVersion"] == "4"


@needs_mac
@pytest.mark.parametrize("setting", [{}, {"CURRENT_PROJECT_VERSION": "1"}])
def test_stamp_fails_loudly_when_it_cannot_count_unless_told_it_is_optional(tmp_path, setting):
    plist = write_plist(tmp_path / "Info.plist")
    not_a_repo = tmp_path / "plain"
    not_a_repo.mkdir()
    out = stamp(tmp_path, not_a_repo, plist, **setting)
    assert out.returncode == 1
    assert "error: stamp-build-number: can't count the commits" in out.stderr
    out = stamp(tmp_path, not_a_repo, plist, STAMP_BUILD_NUMBER_OPTIONAL="1", **setting)
    assert out.returncode == 0
    assert "warning" in out.stdout
    assert plistlib.loads(plist.read_bytes())["CFBundleVersion"] == "1"


@needs_mac
def test_stamp_a_shallow_clone_is_refused(tmp_path):
    origin = make_repo(tmp_path / "origin", commits=3)
    shallow = tmp_path / "shallow"
    subprocess.run(["git", "clone", "-q", "--depth", "1", f"file://{origin}", str(shallow)], check=True)
    plist = write_plist(tmp_path / "Info.plist")
    out = stamp(tmp_path, shallow, plist)
    assert out.returncode == 1
    assert "shallow clone" in out.stderr


def test_stamp_requires_an_existing_plist_even_when_the_count_is_optional(tmp_path):
    repo = make_repo(tmp_path / "app")
    out = stamp(tmp_path, repo, tmp_path / "nope.plist", STAMP_BUILD_NUMBER_OPTIONAL="1")
    assert out.returncode == 1
    assert "no Info.plist" in out.stderr


@needs_mac
def test_stamp_fills_an_omitted_build_number_with_an_empty_build_setting(tmp_path):
    repo = make_repo(tmp_path / "app")
    plist = tmp_path / "Info.plist"
    plist.write_bytes(plistlib.dumps({"CFBundleIdentifier": "com.example.app"}))
    out = stamp(tmp_path, repo, plist, CURRENT_PROJECT_VERSION="")
    assert out.returncode == 0, out.stderr
    assert plistlib.loads(plist.read_bytes())["CFBundleVersion"] == "3"


# ---- check-build-numbers.sh ----

def make_app(root: Path, versions: dict) -> Path:
    """versions: {relative bundle dir: CFBundleVersion or None}; "" is the app itself."""
    app = root / "Demo.app"
    for rel, version in versions.items():
        info = {"CFBundleIdentifier": f"com.example.{rel or 'app'}".replace("/", ".")}
        if version is not None:
            info["CFBundleVersion"] = version
        (app / rel).mkdir(parents=True, exist_ok=True)
        (app / rel / "Info.plist").write_bytes(plistlib.dumps(info))
    (app / "Frameworks" / "Lib.framework").mkdir(parents=True)
    (app / "Frameworks" / "Lib.framework" / "Info.plist").write_bytes(
        plistlib.dumps({"CFBundleIdentifier": "lib", "CFBundleVersion": "9"}))
    return app


def check(path: Path, *expected: str):
    return subprocess.run([BASH, str(SCRIPTS / "check-build-numbers.sh"), str(path), *expected],
                          capture_output=True, text=True)


@needs_mac
def test_check_passes_when_every_bundle_agrees_and_skips_frameworks(tmp_path):
    app = make_app(tmp_path, {"": "180", "PlugIns/Keys.appex": "180", "Watch/W.app": "180"})
    out = check(app, "180")
    assert out.returncode == 0, out.stderr
    assert "all 3 bundles are 180" in out.stdout


@needs_mac
@pytest.mark.parametrize("versions,expected,code,message", [
    ({"": "180", "PlugIns/K.appex": "179"}, (), 1, "disagree"),
    ({"": "1", "PlugIns/K.appex": "1"}, (), 1, "placeholder"),
    ({"": "180"}, ("181",), 1, "expected 181"),
    ({"": "180", "PlugIns/K.appex": None}, (), 2, "has no build number"),
    ({"": "180", "Watch/W.app": ""}, (), 2, "has no build number"),
])
def test_check_refuses_a_bad_package(tmp_path, versions, expected, code, message):
    out = check(make_app(tmp_path, versions), *expected)
    assert out.returncode == code
    assert message in out.stderr


@needs_mac
def test_check_reads_an_ipa(tmp_path):
    app = make_app(tmp_path / "src", {"": "42", "PlugIns/K.appex": "42"})
    ipa = tmp_path / "Demo.ipa"
    with zipfile.ZipFile(ipa, "w") as z:
        for f in app.rglob("*"):
            if f.is_file():
                z.write(f, "Payload/" + str(f.relative_to(app.parent)))
    assert check(ipa, "42").returncode == 0


@needs_mac
@pytest.mark.parametrize("plist_contents", [None, {"CFBundleVersion": "180"}])
def test_check_requires_an_identifier_and_plist_for_each_extension(tmp_path, plist_contents):
    app = make_app(tmp_path, {"": "180"})
    ext = app / "PlugIns" / "K.appex"
    ext.mkdir(parents=True)
    if plist_contents is not None:
        (ext / "Info.plist").write_bytes(plistlib.dumps(plist_contents))
    out = check(app)
    assert out.returncode == 2
    assert "K.appex has no readable bundle identifier" in out.stderr


# ---- ota-build.sh ----

FAKE_XCODEBUILD = r'''#!/usr/bin/env python3
import os, plistlib, sys, zipfile
from pathlib import Path
a = sys.argv[1:]
with open(os.environ["FAKE_CALLS"], "a") as f:
    f.write(" ".join(a) + "\n")
def opt(name):
    return a[a.index(name) + 1] if name in a else None
if "FAKE_SIGN_TOGETHER" in os.environ and a[-1:] == ["archive"]:
    import time
    signing = Path(os.environ["FAKE_SIGN_TOGETHER"])
    (signing / str(os.getpid())).touch()
    end = time.monotonic() + 60
    while len(list(signing.iterdir())) < 2:
        if time.monotonic() > end:
            sys.exit("no other build signed beside this one")
        time.sleep(0.02)
settings = dict(x.split("=", 1) for x in a if "=" in x and not x.startswith("-"))
if "-resolvePackageDependencies" in a:
    if os.environ.get("FAKE_RESOLVE_HANG"):
        import time
        time.sleep(60)
    guard = Path(opt("-clonedSourcePackagesDirPath")) / "checkouts" / "bug-kit" / "scripts" / "signing-guard.sh"
    guard.parent.mkdir(parents=True, exist_ok=True)
    guard.write_text('#!/bin/bash\necho "guard: $*" >>"$FAKE_CALLS.guard"\nexec "$@"\n')
    guard.chmod(0o755)
    sys.exit(0)
if a and a[-1] == "archive":
    arch = Path(opt("-archivePath"))
    app = arch / "Products" / "Applications" / "Demo.app"
    app.mkdir(parents=True)
    (arch / "Info.plist").write_bytes(plistlib.dumps({"ApplicationProperties": {"Team": "TEAM123"}}))
    v = settings.get("CURRENT_PROJECT_VERSION", "1")
    (app / "Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier": "com.example.demo", "CFBundleVersion": v,
        os.environ.get("FAKE_COMMIT_KEY", "BugKitCommit"): settings.get("BUGKIT_COMMIT", ""),
        **({"BugKitCommit": os.environ["FAKE_COMMIT"]} if "FAKE_COMMIT" in os.environ else {})}))
    watch = app / "Watch" / "W.app"
    watch.mkdir(parents=True)
    (watch / "Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier": "com.example.demo.w",
        "CFBundleVersion": v}, fmt=plistlib.FMT_BINARY))
    ext = app / "PlugIns" / "K.appex"
    ext.mkdir(parents=True)
    (ext / "Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier": "com.example.demo.k",
        "CFBundleVersion": os.environ.get("FAKE_EXT_VERSION", v)}))
    print("** ARCHIVE SUCCEEDED **")
    sys.exit(int(os.environ.get("FAKE_ARCHIVE_RC", "0")))
if "-exportArchive" in a:
    arch, out = Path(opt("-archivePath")), Path(opt("-exportPath"))
    opts = plistlib.loads((Path(opt("-exportOptionsPlist"))).read_bytes())
    assert opts["method"] == "debugging", opts
    app = arch / "Products" / "Applications" / "Demo.app"
    with zipfile.ZipFile(out / "Demo.ipa", "w") as z:
        for f in app.rglob("*"):
            if f.is_file():
                z.write(f, "Payload/" + str(f.relative_to(app.parent)))
    print("** EXPORT SUCCEEDED **")
    sys.exit(0)
sys.exit(2)
'''

FAKE_LOCKF = r'''#!/usr/bin/env python3
# lockf -t seconds fd: take the real lock, or give up at once. FAKE_LOCKF_WAITING names a file to make, then wait.
import fcntl, os, sys
try:
    fcntl.flock(int(sys.argv[3]), fcntl.LOCK_EX | fcntl.LOCK_NB)
except BlockingIOError:
    if "FAKE_LOCKF_WAITING" not in os.environ:
        sys.exit(75)
    open(os.environ["FAKE_LOCKF_WAITING"], "w").close()
    fcntl.flock(int(sys.argv[3]), fcntl.LOCK_EX)
'''


def ota_setup(tmp_path: Path, key: bool = True):
    repo = make_repo(tmp_path / "app", commits=5)
    (repo / ".gitignore").write_text("build/\nscripts/asc-key.local\n")
    git(repo, "add", ".gitignore")
    git(repo, "commit", "-q", "-m", "ignore")
    git(repo, "update-ref", "refs/remotes/origin/main", "HEAD")  # merged to main (bug-e2b)
    if key:
        keyfile = make_key(tmp_path)
        (repo / "scripts").mkdir()
        (repo / "scripts" / "asc-key.local").write_text(f"ASC_KEY_ID=K\nASC_ISSUER_ID=I\nASC_KEY_PATH={keyfile}\n")
    remote = tmp_path / "remote"
    (remote / "builds").mkdir(parents=True)
    bin_dir = tmp_path / "bin"
    bin_dir.mkdir()
    (bin_dir / "xcodebuild").write_text(FAKE_XCODEBUILD)
    (bin_dir / "lockf").write_text(FAKE_LOCKF)
    (bin_dir / "ssh").write_text(f'#!/bin/bash\ncd "{remote}" || exit 1\n'
                                 'while [ $# -gt 0 ]; do [ "$1" = -- ] && { shift 2; break; }; shift; done\n'
                                 '/bin/bash -c "$*"\n')
    (bin_dir / "scp").write_text(f'#!/bin/bash\n[ -n "$FAKE_SCP_HANG" ] && sleep 30\n'
                                 '[ -n "$FAKE_COPY_GO" ] && mkdir "$HOME/copying" 2>/dev/null && '
                                 'while [ ! -e "$FAKE_COPY_GO" ]; do sleep 0.02; done\n'
                                 f'n=$#; src=${{@:n-1:1}}; dest=${{@:n:1}}\ncp "$src" "{remote}/${{dest#*:}}"\n')
    for f in bin_dir.iterdir():
        f.chmod(0o755)
    calls = tmp_path / "calls"
    env = {k: v for k, v in os.environ.items() if not k.startswith("ASC_")}
    env.update({"PATH": f"{bin_dir}:{os.environ['PATH']}", "HOME": str(tmp_path / "home"),
                "OTA_HOST": "builds-host", "OTA_DIR": "builds",
                "OTA_UPLOAD_LOG": str(tmp_path / "ota.log"),
                "FAKE_CALLS": str(calls), "BUG_KIT_CONFIG": str(tmp_path / "none.json")})
    return repo, remote / "builds", env, calls


def ota(repo: Path, env: dict, *args: str):
    return subprocess.run([BASH, str(SCRIPTS / "ota-build.sh"), "--project", "Demo.xcodeproj", "--scheme", "Demo",
                           "--name", "demo", *args], cwd=repo, capture_output=True, text=True, env=env, timeout=120)


@needs_mac
def test_ota_build_of_a_commit_not_on_main_is_marked_branch(tmp_path):
    # bug-e2b: a branch's commit count can be higher than main's; its build must never be offered as newer.
    repo, builds, env, calls = ota_setup(tmp_path)
    git(repo, "update-ref", "refs/remotes/origin/main", "HEAD~1")
    out = ota(repo, env)
    assert out.returncode == 0, out.stdout + out.stderr
    commit = git(repo, "rev-parse", "HEAD")
    assert (builds / f"demo-{commit[:8]}-branch.ipa").exists()
    assert not (builds / f"demo-{commit[:8]}.ipa").exists()


@needs_mac
def test_ota_build_archives_exports_checks_and_publishes_with_the_key(tmp_path):
    repo, builds, env, calls = ota_setup(tmp_path)
    out = ota(repo, env)
    assert out.returncode == 0, out.stdout + out.stderr
    commit = git(repo, "rev-parse", "HEAD")
    ipa = builds / f"demo-{commit[:8]}.ipa"
    assert ipa.exists()
    assert not [p for p in builds.iterdir() if p.name.endswith(".part")]
    log = calls.read_text()
    assert log.splitlines()[0].startswith("-resolvePackageDependencies")  # packages resolved before any build
    archive = next(line for line in log.splitlines() if line.endswith("archive"))
    assert "CURRENT_PROJECT_VERSION=6" in archive and f"BUGKIT_COMMIT={commit}" in archive
    assert "-authenticationKeyID K" in archive and "-authenticationKeyIssuerID I" in archive
    assert "App Store" not in log and "app-store" not in log
    assert (calls.parent / "calls.guard").read_text().count("guard:") == 2  # archive and export both signed through it
    assert f"demo-{commit[:8]}.ipa ->" in (tmp_path / "ota.log").read_text()
    assert "K" not in out.stdout.replace("OK", "")  # the key id is never printed


@needs_mac
def test_ota_build_refuses_uncommitted_inputs(tmp_path):
    repo, builds, env, _ = ota_setup(tmp_path)
    (repo / "f.txt").write_text("changed")
    out = ota(repo, env)
    assert out.returncode == 65
    assert "uncommitted" in out.stderr
    git(repo, "checkout", "f.txt")
    (repo / "Sources").mkdir()
    (repo / "Sources" / "New.swift").write_text("")
    assert ota(repo, env).returncode == 65
    assert ota(repo, env, "--inputs", "Sources").returncode == 65
    assert list(builds.iterdir()) == []
    assert ota(repo, env, "--inputs", "Other").returncode == 0


@needs_mac
def test_ota_build_without_a_key_refuses(tmp_path):
    repo, builds, env, calls = ota_setup(tmp_path, key=False)
    out = ota(repo, env)
    assert out.returncode == 78
    assert not calls.exists()


@needs_mac
def test_ota_build_copies_nothing_when_the_bundles_disagree(tmp_path):
    repo, builds, env, _ = ota_setup(tmp_path)
    env["FAKE_EXT_VERSION"] = "5"
    out = ota(repo, env)
    assert out.returncode == 1
    assert "bundles disagree" in out.stderr
    assert list(builds.iterdir()) == []


@needs_mac
@pytest.mark.parametrize("marker", ["0123456789abcdef0123456789abcdef01234567", "dirty"])
def test_ota_build_copies_nothing_when_the_package_names_another_commit(tmp_path, marker):
    repo, builds, env, _ = ota_setup(tmp_path)
    env["FAKE_COMMIT"] = git(repo, "rev-parse", "HEAD") + "-dirty" if marker == "dirty" else marker
    out = ota(repo, env)
    assert out.returncode == 1
    assert "doesn't say it is" in out.stderr
    assert list(builds.iterdir()) == []


@needs_mac
def test_ota_build_a_hanging_copy_stops_at_the_limit_and_keeps_the_package(tmp_path):
    repo, builds, env, _ = ota_setup(tmp_path)
    env["FAKE_SCP_HANG"] = "1"
    env["OTA_REMOTE_TIMEOUT"] = "2"
    out = ota(repo, env)
    assert out.returncode == 75
    assert "within 2s" in out.stderr and "Tailscale" in out.stderr
    assert list(builds.iterdir()) == []
    assert list((repo / "build" / "ota" / "Export").glob("*/Demo.ipa"))


@needs_mac
@pytest.mark.parametrize("on_main", [True, False])
def test_ota_build_sends_to_a_thread_without_ssh(tmp_path, on_main):
    repo, builds, env, _ = ota_setup(tmp_path)
    if not on_main:
        git(repo, "update-ref", "refs/remotes/origin/main", "HEAD~1")
        git(repo, "checkout", "-q", "-b", "topic")
    bin_dir = tmp_path / "bin"
    for name in ("ssh", "scp"):
        (bin_dir / name).write_text(f'#!/bin/bash\ntouch "{tmp_path}/ssh-used"\n')
    larry = bin_dir / "larry"
    larry.write_text(f'#!/bin/bash\n[ "$1" = post ] || exit 0\n{{ echo "$*"; cat; }} >> "{tmp_path}/posts"\n')
    larry.chmod(0o755)
    del env["OTA_HOST"], env["OTA_DIR"]
    out = ota(repo, env, "--send-thread", "t-9")
    assert out.returncode == 0, out.stdout + out.stderr
    commit = git(repo, "rev-parse", "HEAD")
    posts = (tmp_path / "posts").read_text().splitlines()
    assert "--thread t-9" in posts[0]
    assert posts[0].endswith(f"/demo-{commit[:8]}.ipa" if on_main else f"/demo-{commit[:8]}-branch.ipa")
    assert f"Commit: {commit}" in posts and ("Branch: main" if on_main else "Branch: topic") in posts
    assert not (tmp_path / "ssh-used").exists() and list(builds.iterdir()) == []
    larry.write_text("#!/bin/bash\nexit 75\n")
    out = ota(repo, env, "--send-thread", "t-9")
    assert out.returncode == 75 and "package at" in out.stderr
    larry.unlink()
    env["PATH"] = f"{bin_dir}:/usr/bin:/bin:/usr/sbin:/sbin"
    assert ota(repo, env, "--send-thread", "t-9").returncode == 69


@needs_mac
@pytest.mark.parametrize("hold", ["1", "0", "false", "other"])
def test_ota_build_sends_nothing_when_its_build_is_to_be_held(tmp_path, hold):
    # Story 108: a build with a test round is never on offer before it passed.
    repo, builds, env, _ = ota_setup(tmp_path)
    posts = tmp_path / "posts"
    larry = tmp_path / "bin/larry"
    larry.write_text(f'#!/bin/bash\n[ "$1" != post ] || echo "$*" >> "{posts}"\n')
    larry.chmod(0o755)
    env.update(OTA_HOLD=hold, OTA_SEND_THREAD="t-9")
    out = ota(repo, env)
    assert out.returncode == 0, out.stdout + out.stderr
    assert list(builds.iterdir()) == []
    if hold != "1":
        assert "--attach" in posts.read_text()
        return
    assert not posts.exists()
    [line] = [line for line in out.stdout.splitlines() if line.startswith("ota-package: ")]
    file, package = line.removeprefix("ota-package: ").split(" at ", 1)
    assert file == f"demo-{git(repo, 'rev-parse', 'HEAD')[:8]}.ipa" and (repo / package).is_file()


@needs_mac
@pytest.mark.parametrize("key", ["GitSha", "BUGKIT_COMMIT"])
def test_ota_build_accepts_later_commit_markers(tmp_path, key):
    repo, builds, env, _ = ota_setup(tmp_path)
    env.update(FAKE_COMMIT="unknown", FAKE_COMMIT_KEY=key)
    out = ota(repo, env)
    assert out.returncode == 0, out.stdout + out.stderr
    assert len(list(builds.iterdir())) == 1


@needs_mac
def test_ota_build_publishes_to_a_directory_with_spaces(tmp_path):
    repo, builds, env, _ = ota_setup(tmp_path)
    spaced = builds.parent / "build copies"
    spaced.mkdir()
    out = ota(repo, {**env, "OTA_DIR": "build copies"})
    assert out.returncode == 0, out.stdout + out.stderr
    assert [p.suffix for p in spaced.iterdir()] == [".ipa"]


@needs_mac
def test_ota_build_refuses_a_shallow_clone(tmp_path):
    repo, builds, env, calls = ota_setup(tmp_path)
    shallow = tmp_path / "shallow"
    subprocess.run(["git", "clone", "-q", "--depth", "2", f"file://{repo}", str(shallow)], check=True)
    env.update(ASC_KEY_ID="K", ASC_ISSUER_ID="I", ASC_KEY_PATH=str(make_key(tmp_path)))
    out = ota(shallow, env)
    assert out.returncode == 1
    assert "shallow clone" in out.stderr
    assert not calls.exists()


@needs_mac
@pytest.mark.parametrize("command,message", [
    ("echo changed >f.txt", "uncommitted"),
    ("git -c user.name=t -c user.email=t@e commit -q --allow-empty -m moved", "HEAD changed"),
])
def test_ota_build_refuses_a_checkout_changed_by_preparation(tmp_path, command, message):
    repo, builds, env, calls = ota_setup(tmp_path)
    out = ota(repo, env, "--before", command)
    assert out.returncode == 65
    assert message in out.stderr
    assert not [line for line in calls.read_text().splitlines() if line.endswith("archive")]


# A build that adds a device or a capability was not tried beside another (docs/ops/deploying.md, "Which lock a build
# takes"), and the app's pinned guard, a stand-in here, may be too old to wait for it.
@needs_mac
def test_ota_build_waits_for_a_build_that_must_sign_alone(tmp_path):
    repo, builds, env, calls = ota_setup(tmp_path)
    env["BUG_KIT_SIGNING_WAIT"] = "1"
    path = Path(env["HOME"]) / "tmp" / "agent" / "locks" / "signing-alone.lock"
    path.parent.mkdir(parents=True)
    # A process beside the build holds it: one held here would count as the build's own caller's.
    with subprocess.Popen(["lockf", "-k", str(path), "/bin/bash", "-c", "echo held; read -r _"], stdin=subprocess.PIPE,
                          stdout=subprocess.PIPE, text=True) as holder:
        assert holder.stdout.readline() == "held\n"
        out = ota(repo, env)
        holder.stdin.close()
        assert out.returncode == 75, out.stdout + out.stderr
        assert not [line for line in calls.read_text().splitlines() if line.endswith("archive")]


# Neither another build or simulator (build.lock) nor a build with the Apple ID or an app's older recipe
# (xcode-signing.lock) holds a publish back: it signs with the key.
@needs_mac
@pytest.mark.parametrize("lock,args", [("build", ()), ("build", ("--build-lock-held",)), ("xcode-signing", ())])
def test_ota_build_runs_beside_a_job_that_holds_a_mac_wide_lock(tmp_path, lock, args):
    repo, builds, env, _ = ota_setup(tmp_path)
    path = Path(env["HOME"]) / "tmp" / "agent" / "locks" / f"{lock}.lock"
    path.parent.mkdir(parents=True)
    with path.open("w") as held:
        fcntl.flock(held, fcntl.LOCK_EX)
        out = ota(repo, env, *args)
    assert out.returncode == 0, out.stdout + out.stderr
    assert len(list(builds.iterdir())) == 1


def ota_beside(env: dict, first: Path, second: Path, reached: Path, go: Path):
    """Start a run, start another once the first made `reached`, and make `go` once the second waits or has ended.
    Returns whether the second waited, and both runs' output and exit code."""
    waiting = go.with_name("waiting")
    env["FAKE_LOCKF_WAITING"] = str(waiting)
    runs = []

    def until(done):
        end = time.monotonic() + 120
        while not done() and time.monotonic() < end:
            time.sleep(0.02)

    for repo in (first, second):
        runs.append(subprocess.Popen([BASH, str(SCRIPTS / "ota-build.sh"), "--project", "Demo.xcodeproj", "--scheme",
                                      "Demo", "--name", repo.name], cwd=repo, stdout=subprocess.PIPE,
                                     stderr=subprocess.STDOUT, text=True, env=env))
        if len(runs) == 1:
            until(lambda: reached.exists() or runs[0].poll() is not None)
    until(lambda: waiting.exists() or runs[1].poll() is not None)
    waited = waiting.exists()
    go.touch()
    return waited, [(run.communicate(timeout=120)[0], run.returncode) for run in runs]


# "Test it, then remove the lock" (Igor, 2026-12-30): two apps signed with the key at the same moment broke nothing.
@needs_mac
def test_two_apps_ota_builds_sign_at_the_same_moment_and_both_publish(tmp_path):
    repo, builds, env, _ = ota_setup(tmp_path)
    other = tmp_path / "other"
    shutil.copytree(repo, other, symlinks=True)
    env["FAKE_SIGN_TOGETHER"] = str(tmp_path / "signing")
    (tmp_path / "signing").mkdir()
    runs = [subprocess.Popen([BASH, str(SCRIPTS / "ota-build.sh"), "--project", "Demo.xcodeproj", "--scheme", "Demo",
                              "--name", folder.name], cwd=folder, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                             text=True, env=env) for folder in (repo, other)]
    for run in runs:
        out = run.communicate(timeout=120)[0]
        assert run.returncode == 0, out
    sha = git(repo, "rev-parse", "HEAD")[:8]
    assert sorted(p.name for p in builds.iterdir()) == [f"app-{sha}.ipa", f"other-{sha}.ipa"]


# A second run of the same commit must not delete the package being copied.
@needs_mac
def test_a_second_ota_build_of_one_checkout_waits_for_the_first_ones_copy(tmp_path):
    repo, _, env, _ = ota_setup(tmp_path)
    env["FAKE_COPY_GO"] = str(tmp_path / "go")
    waited, runs = ota_beside(env, repo, repo, Path(env["HOME"]) / "copying", tmp_path / "go")
    for out, code in runs:
        assert code == 0, out
    assert waited


def test_ota_build_bad_arguments_exit_64(tmp_path):
    repo, _, env, _ = ota_setup(tmp_path)
    out = subprocess.run([BASH, str(SCRIPTS / "ota-build.sh"), "--scheme", "Demo", "--name", "demo"],
                         cwd=repo, capture_output=True, text=True, env=env)
    assert out.returncode == 64


# bug-44r: package resolution and --before run while the build folder's lock is held: each stops at a limit.
@needs_mac
def test_ota_build_a_hanging_package_resolution_stops_at_its_limit(tmp_path):
    repo, builds, env, calls = ota_setup(tmp_path)
    env.update(FAKE_RESOLVE_HANG="1", BUG_KIT_RESOLVE_TIMEOUT="1")
    out = ota(repo, env)
    assert out.returncode == 1, out.stdout + out.stderr
    assert "resolving packages did not finish within 1 s" in out.stderr
    assert not [line for line in calls.read_text().splitlines() if line.endswith("archive")]
    assert list(builds.iterdir()) == []


@needs_mac
def test_ota_build_a_hanging_before_step_stops_at_its_limit(tmp_path):
    repo, builds, env, calls = ota_setup(tmp_path)
    env["BUG_KIT_BEFORE_TIMEOUT"] = "1"
    out = ota(repo, env, "--before", "sleep 20")
    assert out.returncode == 1, out.stdout + out.stderr
    assert "--before did not finish within 1 s" in out.stderr
    assert not calls.exists()
