"""The shared release scripts (story 048): asc-key.sh, stamp-build-number.sh, check-build-numbers.sh and ota-build.sh,
each run under macOS's /bin/bash (3.2, which can't source a process substitution), with fake xcodebuild, lockf, ssh and
scp. The repositories, plists and packages are real files."""

import os
import plistlib
import shutil
import subprocess
import zipfile
from pathlib import Path

import pytest

SCRIPTS = Path(__file__).resolve().parents[1]
BASH = "/bin/bash" if Path("/bin/bash").exists() else shutil.which("bash")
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
        'echo "id=${ASC_KEY_ID} issuer=${ASC_ISSUER_ID} path=${ASC_KEY_PATH} n=${#ASC_AUTH[@]}"; asc_key_mode')


def key_env(tmp_path: Path, **extra) -> dict:
    env = {k: v for k, v in os.environ.items() if not k.startswith("ASC_")}
    env.update({"HOME": str(tmp_path / "home"), "BUG_KIT_ASC_KEY": str(tmp_path / "none.local"), **extra})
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
    assert "App Store Connect key" in out.stdout


def test_asc_key_environment_wins_and_a_missing_value_means_no_flags(tmp_path):
    repo = make_repo(tmp_path / "app")
    (repo / "scripts").mkdir()
    (repo / "scripts" / "asc-key.local").write_text("ASC_KEY_ID=fromfile\n")
    out = run_bash(LOAD, repo, key_env(tmp_path, ASC_KEY_ID="fromenv"), "scripts/asc-key.local")
    assert "id=fromenv issuer= path= n=0" in out.stdout
    assert "Xcode's Apple ID" in out.stdout


def test_asc_key_a_worktree_falls_back_to_the_main_checkouts_file_unless_told_not_to(tmp_path):
    repo = make_repo(tmp_path / "app")
    key = make_key(tmp_path)
    (repo / "scripts").mkdir()
    (repo / "scripts" / "asc-key.local").write_text(f"ASC_KEY_ID=k\nASC_ISSUER_ID=i\nASC_KEY_PATH={key}\n")
    wt = tmp_path / "wt"
    git(repo, "worktree", "add", "-q", str(wt))
    out = run_bash(LOAD, wt, key_env(tmp_path), "scripts/asc-key.local")
    assert "n=6" in out.stdout
    out = run_bash(LOAD, wt, key_env(tmp_path, ASC_KEY_LOCAL_ONLY="1"), "scripts/asc-key.local")
    assert "n=0" in out.stdout


def test_asc_key_the_machine_wide_file_serves_an_app_without_its_own(tmp_path):
    repo = make_repo(tmp_path / "app")
    key = make_key(tmp_path)
    shared = tmp_path / "shared.local"
    shared.write_text(f"ASC_KEY_ID=k\nASC_ISSUER_ID=i\nASC_KEY_PATH={key}\n")
    out = run_bash(LOAD, repo, key_env(tmp_path, BUG_KIT_ASC_KEY=str(shared)), "scripts/asc-key.local")
    assert "n=6" in out.stdout


def test_asc_key_a_key_file_inside_the_checkout_is_refused(tmp_path):
    repo = make_repo(tmp_path / "app")
    key = repo / "AuthKey_X.p8"
    key.write_text("k")
    env = key_env(tmp_path, ASC_KEY_ID="k", ASC_ISSUER_ID="i", ASC_KEY_PATH=str(key))
    out = run_bash(LOAD, repo, env, "")
    assert "n=0" in out.stdout
    assert "inside this checkout" in out.stderr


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
def test_stamp_leaves_a_passed_in_build_number_alone(tmp_path):
    repo = make_repo(tmp_path / "app")
    plist = write_plist(tmp_path / "Info.plist", CFBundleVersion="4300")
    out = stamp(tmp_path, repo, plist, CURRENT_PROJECT_VERSION="4300")
    assert out.returncode == 0
    assert plistlib.loads(plist.read_bytes())["CFBundleVersion"] == "4300"
    assert "GitSha" not in plistlib.loads(plist.read_bytes())


@needs_mac
def test_stamp_fails_loudly_when_it_cannot_count_unless_told_it_is_optional(tmp_path):
    plist = write_plist(tmp_path / "Info.plist")
    not_a_repo = tmp_path / "plain"
    not_a_repo.mkdir()
    out = stamp(tmp_path, not_a_repo, plist)
    assert out.returncode == 1
    assert "error: stamp-build-number: can't count the commits" in out.stderr
    out = stamp(tmp_path, not_a_repo, plist, STAMP_BUILD_NUMBER_OPTIONAL="1")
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


def test_stamp_a_missing_plist_is_only_a_warning(tmp_path):
    repo = make_repo(tmp_path / "app")
    out = stamp(tmp_path, repo, tmp_path / "nope.plist")
    assert out.returncode == 0
    assert "warning: no Info.plist" in out.stdout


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


# ---- ota-build.sh ----

FAKE_XCODEBUILD = r'''#!/usr/bin/env python3
import os, plistlib, sys, zipfile
from pathlib import Path
a = sys.argv[1:]
with open(os.environ["FAKE_CALLS"], "a") as f:
    f.write(" ".join(a) + "\n")
def opt(name):
    return a[a.index(name) + 1] if name in a else None
settings = dict(x.split("=", 1) for x in a if "=" in x and not x.startswith("-"))
if "-resolvePackageDependencies" in a:
    sys.exit(0)
if a and a[-1] == "archive":
    arch = Path(opt("-archivePath"))
    app = arch / "Products" / "Applications" / "Demo.app"
    app.mkdir(parents=True)
    (arch / "Info.plist").write_bytes(plistlib.dumps({"ApplicationProperties": {"Team": "TEAM123"}}))
    v = settings.get("CURRENT_PROJECT_VERSION", "1")
    (app / "Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier": "com.example.demo", "CFBundleVersion": v,
        "BugKitCommit": os.environ.get("FAKE_COMMIT", settings.get("BUGKIT_COMMIT", ""))}))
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

FAKE_LOCKF = r'''#!/bin/bash
# lockf [-k] [-t n] file|fd [command...]: the fd form returns at once; the command form runs the command.
while [ $# -gt 0 ]; do case "$1" in -k|-s|-w|-n) shift;; -t) shift 2;; *) break;; esac; done
shift
[ $# -eq 0 ] && exit 0
exec "$@"
'''


def ota_setup(tmp_path: Path, key: bool = True):
    repo = make_repo(tmp_path / "app", commits=5)
    (repo / ".gitignore").write_text("build/\nscripts/asc-key.local\n")
    git(repo, "add", ".gitignore")
    git(repo, "commit", "-q", "-m", "ignore")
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
                                 '"$@"\n')
    (bin_dir / "scp").write_text(f'#!/bin/bash\n[ -n "$FAKE_SCP_HANG" ] && sleep 30\n'
                                 f'n=$#; src=${{@:n-1:1}}; dest=${{@:n:1}}\ncp "$src" "{remote}/${{dest#*:}}"\n')
    guard = tmp_path / "guard.sh"
    guard.write_text('#!/bin/bash\necho "guard: $*" >>"$FAKE_CALLS.guard"\nexec "$@"\n')
    for f in [*bin_dir.iterdir(), guard]:
        f.chmod(0o755)
    calls = tmp_path / "calls"
    env = {k: v for k, v in os.environ.items() if not k.startswith("ASC_")}
    env.update({"PATH": f"{bin_dir}:{os.environ['PATH']}", "HOME": str(tmp_path / "home"),
                "BUG_KIT_ASC_KEY": str(tmp_path / "none.local"), "OTA_HOST": "builds-host", "OTA_DIR": "builds",
                "OTA_UPLOAD_LOG": str(tmp_path / "ota.log"), "OTA_SIGNING_GUARD": str(guard),
                "FAKE_CALLS": str(calls), "BUG_KIT_CONFIG": str(tmp_path / "none.json")})
    return repo, remote / "builds", env, calls


def ota(repo: Path, env: dict, *args: str):
    return subprocess.run([BASH, str(SCRIPTS / "ota-build.sh"), "--project", "Demo.xcodeproj", "--scheme", "Demo",
                           "--name", "demo", "--lane-lock", str(repo.parent / "lane.lock"), *args],
                          cwd=repo, capture_output=True, text=True, env=env)


@needs_mac
def test_ota_build_archives_exports_checks_and_publishes_with_the_key(tmp_path):
    repo, builds, env, calls = ota_setup(tmp_path)
    ledger = tmp_path / "ledger"
    out = ota(repo, env, "--require-key", "--record", f"echo >>{ledger}")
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
    assert ledger.read_text().strip() == commit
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
    assert ota(repo, env).returncode == 0  # untracked files only count under --inputs
    assert ota(repo, env, "--inputs", "Sources").returncode == 65


@needs_mac
def test_ota_build_without_a_key_refuses_when_one_is_required(tmp_path):
    repo, builds, env, calls = ota_setup(tmp_path, key=False)
    out = ota(repo, env, "--require-key")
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
def test_ota_build_copies_nothing_when_the_package_names_another_commit(tmp_path):
    repo, builds, env, _ = ota_setup(tmp_path)
    env["FAKE_COMMIT"] = "0123456789abcdef0123456789abcdef01234567"
    out = ota(repo, env)
    assert out.returncode == 1
    assert "doesn't say it is" in out.stderr
    assert list(builds.iterdir()) == []


@needs_mac
def test_ota_build_a_hanging_copy_stops_at_the_limit_and_keeps_the_package(tmp_path):
    repo, builds, env, _ = ota_setup(tmp_path)
    env["FAKE_SCP_HANG"] = "1"
    out = ota(repo, env, "--timeout", "2")
    assert out.returncode == 75
    assert "within 2s" in out.stderr and "Tailscale" in out.stderr
    assert list(builds.iterdir()) == []
    assert list((repo / "build" / "ota" / "Export").glob("*/Demo.ipa"))


def test_ota_build_dry_run_names_the_plan_and_never_the_key(tmp_path):
    repo, builds, env, calls = ota_setup(tmp_path)
    out = ota(repo, env, "--dry-run")
    assert out.returncode == 0
    assert "App Store Connect key" in out.stdout and "demo-" in out.stdout
    assert "ASC_KEY" not in out.stdout and str(tmp_path / "secrets") not in out.stdout
    assert not calls.exists()


def test_ota_build_bad_arguments_exit_64(tmp_path):
    repo, _, env, _ = ota_setup(tmp_path)
    out = subprocess.run([BASH, str(SCRIPTS / "ota-build.sh"), "--scheme", "Demo", "--name", "demo"],
                         cwd=repo, capture_output=True, text=True, env=env)
    assert out.returncode == 64
