"""deploy-all.sh --dry-run with a stub xcrun: the build settings it would pass."""

import json
import os
import shlex
import subprocess
from pathlib import Path

SCRIPT = Path(__file__).resolve().parents[1] / "deploy-all.sh"

DEVICES = {
    "result": {
        "devices": [
            {
                "identifier": "core-1",
                "hardwareProperties": {
                    "reality": "physical",
                    "udid": "hw-1",
                    "deviceType": "iPhone",
                    "marketingName": "iPhone 17 Pro",
                },
            }
        ]
    }
}


def setup(tmp_path: Path, dirty: bool):
    repo = tmp_path / "repo"
    repo.mkdir()
    git = ["git", "-C", str(repo), "-c", "user.name=t", "-c", "user.email=test@localhost"]
    subprocess.run([*git[:3], "init", "-q"], check=True)
    (repo / "a.txt").write_text("a\n")
    subprocess.run([*git, "add", "a.txt"], check=True)
    subprocess.run([*git, "commit", "-q", "-m", "one"], check=True)
    subprocess.run([*git, "tag", "v1"], check=True)  # a tag must not leak into {describe}
    if dirty:
        (repo / "a.txt").write_text("b\n")
    sha = subprocess.run([*git[:3], "rev-parse", "--short", "HEAD"], capture_output=True, text=True).stdout.strip()

    config = tmp_path / "apps.json"
    config.write_text(
        json.dumps(
            {
                "apps": [
                    {
                        "name": "demo",
                        "bundle": "com.example.demo",
                        "repo": str(repo),
                        "build": {
                            "scheme": "Demo",
                            "project": "Demo.xcodeproj",
                            "app": "Build/Demo.app",
                            "settings": ["BUGKIT_COMMIT={describe}", "GIT_SHA={sha}"],
                        },
                    }
                ]
            }
        )
    )
    bin_dir = tmp_path / "bin"
    bin_dir.mkdir()
    (tmp_path / "devices.json").write_text(json.dumps(DEVICES))
    stub = bin_dir / "xcrun"
    # `xcrun devicectl list devices --json-output <file>`: copy the canned list there.
    stub.write_text(f'#!/bin/bash\nfor a; do last=$a; done\ncp "{tmp_path}/devices.json" "$last"\n')
    stub.chmod(0o755)
    # A temporary HOME, so a real run's locks are the test's own.
    env = {**os.environ, "PATH": f"{bin_dir}:{os.environ['PATH']}", "BUG_KIT_CONFIG": str(config), "HOME": str(tmp_path)}
    return env, sha


def dry_run(env):
    """The commands it would run are printed on stderr (fd 3), the progress on stdout."""
    out = subprocess.run([str(SCRIPT), "demo", "--dry-run"], capture_output=True, text=True, env=env)
    out.commands = out.stderr
    return out


def test_describe_is_the_short_commit(tmp_path):
    env, sha = setup(tmp_path, dirty=False)
    out = dry_run(env)
    assert out.returncode == 0, out.stderr
    assert f"BUGKIT_COMMIT={sha} " in out.commands
    assert f"GIT_SHA={sha} " in out.commands
    assert "v1" not in out.commands


def test_describe_says_dirty_for_uncommitted_changes(tmp_path):
    env, sha = setup(tmp_path, dirty=True)
    out = dry_run(env)
    assert out.returncode == 0, out.stderr
    assert f"BUGKIT_COMMIT={sha}-dirty " in out.commands


def test_the_installed_bundle_goes_over_the_air_under_its_ota_name(tmp_path):
    env, _ = setup(tmp_path, dirty=False)
    out = dry_run(env)
    assert out.returncode == 0, out.stderr
    assert "ota-upload.sh " in out.commands and "/Build/Demo.app --name demo --repo " in out.commands


def test_ota_upload_off_leaves_it_out(tmp_path):
    env, _ = setup(tmp_path, dirty=False)
    out = dry_run({**env, "OTA_UPLOAD": "0"})
    assert out.returncode == 0, out.stderr
    assert "ota-upload.sh" not in out.commands


def uploader_args(commands: str) -> list[str]:
    line = next(l for l in commands.splitlines() if "ota-upload.sh" in l)
    return shlex.split(line)


def test_started_by_a_relative_path_it_still_finds_the_uploader(tmp_path):
    env, _ = setup(tmp_path, dirty=False)
    root = SCRIPT.parents[1]
    out = subprocess.run(
        ["scripts/deploy-all.sh", "demo", "--dry-run"], capture_output=True, text=True, env=env, cwd=root
    )
    assert out.returncode == 0, out.stderr
    uploader = next(a for a in uploader_args(out.stderr) if a.endswith("ota-upload.sh"))
    assert Path(uploader).resolve() == SCRIPT.parent / "ota-upload.sh"


def test_the_uploader_is_told_whether_the_build_was_dirty(tmp_path):
    for dirty, flag in ((False, "0"), (True, "1")):
        (tmp_path / flag).mkdir()
        env, _ = setup(tmp_path / flag, dirty=dirty)
        args = uploader_args(dry_run(env).commands)
        assert args[args.index("--built-dirty") + 1] == flag


# Story 029: a real (not dry) run with a fake guard, devicectl, pgrep and sleep; nothing is built or installed.

def real_run(tmp_path: Path, guard_output: str, guard_exit: int, *args: str, other_build: str = "", guard_stderr: str = ""):
    env, _ = setup(tmp_path, dirty=False)
    bin_dir = tmp_path / "bin"
    (bin_dir / "xcrun").write_text(
        f'#!/bin/bash\ncase "$*" in *"list devices"*) for a; do last=$a; done; cp "{tmp_path}/devices.json" "$last" ;;\n'
        f'*) echo "$*" >>"{tmp_path}/xcrun.log" ;; esac\n'
    )
    guard = tmp_path / "fake-guard.sh"
    guard.write_text(f'#!/bin/bash\nprintf "%s\\n" "$*" >"{tmp_path}/guard.args"\necho "${{BUGKIT_SIGN_ALONE:-}}" >"{tmp_path}/guard.alone"\nprintf "%b\\n" {guard_output!r}\nprintf "%b" {guard_stderr!r} >&2\nexit {guard_exit}\n')
    guard.chmod(0o755)
    # pgrep: another signing build that never ends (its command line carries a key).
    (bin_dir / "pgrep").write_text(
        f'#!/bin/bash\n[ -n "{other_build}" ] || exit 1\n'
        f'case "$1" in -fl) echo "4242 {other_build}" ;; *) echo 4242 ;; esac\n'
    )
    (bin_dir / "sleep").write_text(f'#!/bin/bash\necho "$*" >>"{tmp_path}/sleeps"\n')
    for name in ("pgrep", "sleep"):
        (bin_dir / name).chmod(0o755)
    env.update(BUG_KIT_LOCKED="1", BUG_KIT_SIGNING_GUARD=str(guard), OTA_UPLOAD="0")
    return subprocess.run([str(SCRIPT), "demo", *args], capture_output=True, text=True, env=env, timeout=30)


def test_a_keyed_build_that_succeeds_despite_the_credentials_line_installs(tmp_path):
    out = real_run(tmp_path, "DVTDeveloperAccountManager: Failed to load credentials\n** BUILD SUCCEEDED **", 0)
    assert out.returncode == 0, out.stdout + out.stderr
    assert "installed" in out.stdout
    assert "device install app" in (tmp_path / "xcrun.log").read_text()


def test_the_guards_account_stop_stops_the_deploy(tmp_path):
    stop = "signing_guard: Xcode account access failed. Stop: do not retry or install.\\n"
    out = real_run(tmp_path, "error: No Accounts", 78, guard_stderr=stop)
    assert out.returncode == 78
    assert out.stderr.count("do not retry") == 1  # the guard's advice, passed through once
    assert not (tmp_path / "xcrun.log").exists()


def test_the_build_goes_through_the_guard_with_provisioning_updates(tmp_path):
    real_run(tmp_path, "** BUILD SUCCEEDED **", 0)
    args = (tmp_path / "guard.args").read_text().split()
    assert args[0] == "xcodebuild" and "-allowProvisioningUpdates" in args


# "Test it, then remove the lock" (Igor, 2026-12-30): another app's signing build holds no deploy back.
def test_another_signing_build_is_neither_waited_for_nor_printed(tmp_path):
    other = "xcodebuild -allowProvisioningUpdates -authenticationKeyID SECRETKEY -authenticationKeyIssuerID SECRETISSUER"
    out = real_run(tmp_path, "** BUILD SUCCEEDED **", 0, other_build=other)
    assert out.returncode == 0, out.stdout + out.stderr
    assert "device install app" in (tmp_path / "xcrun.log").read_text()
    assert not (tmp_path / "sleeps").exists()
    assert "SECRETKEY" not in out.stdout + out.stderr and "SECRETISSUER" not in out.stdout + out.stderr


# Two signings at once were tried for registered devices and known capabilities only, so a run that adds a device stays alone.
def test_only_a_run_that_registers_a_device_asks_to_sign_alone(tmp_path):
    for args, alone in (((), ""), (("--register", "iphone-17-pro"), "1")):
        folder = tmp_path / (alone or "0")
        folder.mkdir()
        out = real_run(folder, "** BUILD SUCCEEDED **", 0, *args)
        assert out.returncode == 0, out.stdout + out.stderr
        assert (folder / "guard.alone").read_text().strip() == alone


def test_a_signing_lock_that_stays_busy_is_not_a_failed_build(tmp_path):
    out = real_run(tmp_path, "", 75, guard_stderr="gave up waiting; nothing built\\n")
    assert out.returncode == 75
    assert "build failed" not in out.stderr
    assert not (tmp_path / "xcrun.log").exists()


# A deploy of the same app can take long: the next one waits up to an hour for it, and for a build in the same folder.
def test_a_deploy_waits_up_to_an_hour_for_its_app_and_its_build_folder(tmp_path):
    env, _ = setup(tmp_path, dirty=False)
    lockf = tmp_path / "bin" / "lockf"
    lockf.write_text(f'#!/bin/bash\necho "$*" >"{tmp_path}/lockf.args"\nexit 75\n')
    lockf.chmod(0o755)
    env = {k: v for k, v in env.items() if k != "BUG_KIT_LOCKED"}
    out = subprocess.run([str(SCRIPT), "demo"], capture_output=True, text=True, env=env)
    assert out.returncode == 75
    assert "up to an hour" in out.stdout
    app_lock = tmp_path / "tmp/agent/locks/install-com.example.demo.lock"
    folder_lock = tmp_path / "repo/Build/bugkit-build.lock"
    asked = (tmp_path / "lockf.args").read_text().replace("/./", "/")
    assert asked.startswith(f"-k -t 3600 {app_lock} lockf -k -t 3600 {folder_lock} ")
