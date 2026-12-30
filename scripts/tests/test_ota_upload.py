"""ota-upload.sh with stub ssh and scp: what it publishes, under which name, and when it skips."""

import os
import plistlib
import subprocess
import zipfile
from pathlib import Path

import pytest

SCRIPT = Path(__file__).resolve().parents[1] / "ota-upload.sh"
SHA = "89c1cabbf2217ce2abf1c3ff875a985fe502aa0c"
# `just` as far as the script asks it, including optional imports in the selected justfile.
JUST = r"""#!/bin/bash
file=${JUST_JUSTFILE:-justfile}
files=("$file")
while IFS= read -r path; do
    imported=$(dirname "$file")/$path
    if [ -f "$imported" ]; then
        files+=("$imported")
    fi
done < <(sed -n "s/^import? '\([^']*\)'$/\1/p" "$file")
grep -q '^<<<<<<<' "${files[@]}" && { echo "error: Unknown start of token '<'" >&2; exit 1; }
[ "$1" != --show ] || grep -q "^$2:" "${files[@]}"
"""


def setup(tmp_path: Path, info: dict, signed: bool = True):
    app = tmp_path / "Demo App.app"
    (app / "Frameworks").mkdir(parents=True)
    (app / "Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier": "com.example.demo", **info}))
    (app / "Frameworks" / "link").symlink_to("../Info.plist")
    if signed:
        (app / "embedded.mobileprovision").write_text("profile")
    remote = tmp_path / "remote"
    (remote / "builds").mkdir(parents=True)
    bin_dir = tmp_path / "bin"
    bin_dir.mkdir()
    # ssh … -- host <command>: run it in the fake remote home. scp … -- <src> host:<dest>: copy it there.
    (bin_dir / "ssh").write_text(f'#!/bin/bash\nfor a; do last=$a; done\ncd "{remote}" && bash -c "$last"\n')
    (bin_dir / "scp").write_text(
        f'#!/bin/bash\nn=$#; src=${{@:n-1:1}}; dest=${{@:n:1}}\ncp "$src" "{remote}/${{dest#*:}}"\n'
    )
    (bin_dir / "just").write_text(JUST)
    for f in ("ssh", "scp", "just"):
        (bin_dir / f).chmod(0o755)
    env = {
        **os.environ,
        "PATH": f"{bin_dir}:{os.environ['PATH']}",
        "OTA_HOST": "builds-host",
        "OTA_DIR": "builds",
        "OTA_UPLOAD_LOG": str(tmp_path / "ota.log"),
        "BUG_KIT_CONFIG": str(tmp_path / "none.json"),
    }
    return app, remote / "builds", env


def run(app, env, *args):
    return subprocess.run(["/bin/bash", str(SCRIPT), str(app), "--name", "demo", *args], capture_output=True, text=True,
                          env=env, timeout=20)


def test_publishes_the_bundle_named_by_its_commit(tmp_path):
    repo, head = make_repo(tmp_path, dirty=False)
    app, builds, env = setup(tmp_path, {"BugKitCommit": head})
    out = run(app, env, "--repo", str(repo))
    assert out.returncode == 0, out.stdout + out.stderr
    ipa = builds / f"demo-{head[:8]}.ipa"
    with zipfile.ZipFile(ipa) as z:
        names = z.namelist()
        assert "Payload/Demo App.app/Info.plist" in names
        assert plistlib.loads(z.read("Payload/Demo App.app/Info.plist"))["BugKitCommit"] == head
    assert not [p for p in builds.iterdir() if p.name.endswith(".part")]
    assert f"demo-{head[:8]}.ipa ->" in (tmp_path / "ota.log").read_text()


def test_an_existing_build_is_touched_not_copied_again(tmp_path):
    repo, head = make_repo(tmp_path, dirty=False)
    app, builds, env = setup(tmp_path, {"GitSha": head[:8]})
    ipa = builds / f"demo-{head[:8]}.ipa"
    ipa.write_text("earlier")
    os.utime(ipa, (1, 1))
    out = run(app, env, "--repo", str(repo))
    assert out.returncode == 0, out.stderr
    assert ipa.read_text() == "earlier"
    assert ipa.stat().st_mtime > 1
    assert "already on" in out.stdout


def test_a_dirty_build_never_takes_the_clean_name(tmp_path):
    app, builds, env = setup(tmp_path, {"BugKitCommit": "89c1cab-dirty"})
    out = run(app, env)
    assert out.returncode == 0, out.stderr
    assert [p.name for p in builds.iterdir()] == ["demo-89c1cab-dirty.ipa"]


def test_nowhere_configured_publishes_nothing_and_succeeds(tmp_path):
    app, builds, env = setup(tmp_path, {"BugKitCommit": SHA})
    del env["OTA_HOST"], env["OTA_DIR"]
    out = run(app, env)
    assert out.returncode == 0
    assert "nothing published" in out.stdout
    assert not list(builds.iterdir())


def test_a_simulator_build_is_refused(tmp_path):
    app, builds, env = setup(tmp_path, {"BugKitCommit": SHA}, signed=False)
    out = run(app, env)
    assert out.returncode == 66
    assert not list(builds.iterdir())


def test_no_commit_and_no_repo_is_refused(tmp_path):
    app, builds, env = setup(tmp_path, {})
    out = run(app, env)
    assert out.returncode == 66
    assert not list(builds.iterdir())


def make_repo(tmp_path: Path, dirty: bool) -> tuple[Path, str]:
    repo = tmp_path / "repo"
    repo.mkdir()
    git = ["git", "-C", str(repo), "-c", "user.name=t", "-c", "user.email=test@localhost"]
    subprocess.run([*git, "init", "-q"], check=True)
    (repo / "a.txt").write_text("a\n")
    subprocess.run([*git, "add", "a.txt"], check=True)
    subprocess.run([*git, "commit", "-q", "-m", "one"], check=True)
    subprocess.run([*git, "update-ref", "refs/remotes/origin/main", "HEAD"], check=True)  # merged to main
    if dirty:
        (repo / "a.txt").write_text("b\n")
    head = subprocess.run([*git, "rev-parse", "HEAD"], capture_output=True, text=True, check=True).stdout.strip()
    return repo, head


def test_a_gitsha_build_from_a_dirty_checkout_never_takes_the_clean_name(tmp_path):
    repo, head = make_repo(tmp_path, dirty=True)
    app, builds, env = setup(tmp_path, {"GitSha": head[:7]})
    (builds / f"demo-{head[:8]}.ipa").write_text("clean")
    out = run(app, env, "--repo", str(repo))
    assert out.returncode == 0, out.stdout + out.stderr
    assert (builds / f"demo-{head[:8]}-dirty.ipa").exists()
    assert (builds / f"demo-{head[:8]}.ipa").read_text() == "clean"


def test_a_gitsha_build_from_a_clean_checkout_takes_the_clean_name(tmp_path):
    repo, head = make_repo(tmp_path, dirty=False)
    app, builds, env = setup(tmp_path, {"GitSha": head[:7]})
    out = run(app, env, "--repo", str(repo))
    assert out.returncode == 0, out.stdout + out.stderr
    assert [p.name for p in builds.iterdir()] == [f"demo-{head[:8]}.ipa"]


def test_a_home_relative_dir_is_the_login_home(tmp_path):
    repo, head = make_repo(tmp_path, dirty=False)
    app, builds, env = setup(tmp_path, {"BugKitCommit": head})
    (builds / f"demo-{head[:8]}.ipa").write_text("earlier")
    out = run(app, {**env, "OTA_DIR": "~/builds"}, "--repo", str(repo))
    assert out.returncode == 0, out.stdout + out.stderr
    assert "already on" in out.stdout
    assert [p.name for p in builds.iterdir()] == [f"demo-{head[:8]}.ipa"]


def test_an_option_missing_its_value_is_a_usage_error(tmp_path):
    app, _, env = setup(tmp_path, {"BugKitCommit": SHA})
    for opt in ("--name", "--repo"):
        out = subprocess.run(["/bin/bash", str(SCRIPT), str(app), opt], capture_output=True, text=True, env=env, timeout=10)
        assert out.returncode == 64


def test_nowhere_configured_is_logged(tmp_path):
    app, _, env = setup(tmp_path, {"BugKitCommit": SHA})
    del env["OTA_HOST"], env["OTA_DIR"]
    out = run(app, env)
    assert out.returncode == 0
    assert "nothing published" in (tmp_path / "ota.log").read_text()


def test_a_clean_describe_marker_is_trusted_over_a_later_dirty_checkout(tmp_path):
    repo, head = make_repo(tmp_path, dirty=True)
    app, builds, env = setup(tmp_path, {"BUGKIT_COMMIT": head[:7]})
    out = run(app, env, "--repo", str(repo))
    assert out.returncode == 0, out.stdout + out.stderr
    assert [p.name for p in builds.iterdir()] == [f"demo-{head[:8]}.ipa"]


def test_no_commit_in_the_bundle_and_a_dirty_checkout_is_dirty(tmp_path):
    repo, head = make_repo(tmp_path, dirty=True)
    app, builds, env = setup(tmp_path, {})
    out = run(app, env, "--repo", str(repo))
    assert out.returncode == 0, out.stdout + out.stderr
    assert [p.name for p in builds.iterdir()] == [f"demo-{head[:8]}-dirty.ipa"]


def test_the_build_time_dirty_state_decides_over_the_checkout_at_upload_time(tmp_path):
    repo, head = make_repo(tmp_path, dirty=True)
    app, builds, env = setup(tmp_path, {"GitSha": head[:7]})
    out = run(app, env, "--repo", str(repo), "--built-dirty", "0")
    assert out.returncode == 0, out.stdout + out.stderr
    assert [p.name for p in builds.iterdir()] == [f"demo-{head[:8]}.ipa"]


def test_a_build_from_a_dirty_tree_stays_dirty_after_the_checkout_is_cleaned(tmp_path):
    repo, head = make_repo(tmp_path, dirty=False)
    app, builds, env = setup(tmp_path, {"GitSha": head[:7]})
    out = run(app, env, "--repo", str(repo), "--built-dirty", "1")
    assert out.returncode == 0, out.stdout + out.stderr
    assert [p.name for p in builds.iterdir()] == [f"demo-{head[:8]}-dirty.ipa"]


def test_an_unknown_bugkit_commit_falls_through_to_gitsha(tmp_path):
    # Context Grabber through deploy-all: no BUGKIT_COMMIT passed, so the bundle says "unknown" beside a real GitSha.
    repo, head = make_repo(tmp_path, dirty=False)
    app, builds, env = setup(tmp_path, {"BugKitCommit": "unknown", "GitSha": head[:8]})
    out = run(app, env, "--repo", str(repo))
    assert out.returncode == 0, out.stdout + out.stderr
    assert [p.name for p in builds.iterdir()] == [f"demo-{head[:8]}.ipa"]


def test_a_hanging_copy_stops_at_the_limit_and_says_why(tmp_path):
    app, builds, env = setup(tmp_path, {"BugKitCommit": SHA})
    scp = Path(env["PATH"].split(":")[0]) / "scp"
    scp.write_text("#!/bin/bash\nsleep 30\n")
    env["OTA_REMOTE_TIMEOUT"] = "2"
    out = run(app, env)
    assert out.returncode == 75, out.stdout + out.stderr
    assert "within 2s" in out.stdout and "Tailscale" in out.stdout
    assert not [p for p in builds.iterdir() if p.suffix == ".ipa"]


@pytest.mark.parametrize("operation", ["test", "touch", "mv"])
def test_a_hanging_remote_command_is_unconfirmed(tmp_path, operation):
    repo, head = make_repo(tmp_path, dirty=False)
    app, builds, env = setup(tmp_path, {"BugKitCommit": head})
    ipa = builds / f"demo-{head[:8]}.ipa"
    if operation == "touch":
        ipa.write_text("earlier")
        os.utime(ipa, (1, 1))
    ssh = Path(env["PATH"].split(":")[0]) / "ssh"
    ssh.write_text(ssh.read_text().replace("cd ", f'case "$last" in {operation}\\ *) sleep 30;; esac\ncd ', 1))
    out = run(app, {**env, "OTA_REMOTE_TIMEOUT": "2"}, "--repo", str(repo))
    assert out.returncode == 75, out.stdout + out.stderr
    assert "unconfirmed" in out.stdout and "already on" not in out.stdout
    if operation == "touch":
        assert ipa.stat().st_mtime == 1
    else:
        assert not ipa.exists()


def test_a_failed_touch_is_not_reported_as_published(tmp_path):
    repo, head = make_repo(tmp_path, dirty=False)
    app, builds, env = setup(tmp_path, {"BugKitCommit": head})
    (builds / f"demo-{head[:8]}.ipa").write_text("earlier")
    ssh = Path(env["PATH"].split(":")[0]) / "ssh"
    ssh.write_text(ssh.read_text().replace("cd ", 'case "$last" in touch\\ *) exit 255;; esac\ncd ', 1))
    out = run(app, env, "--repo", str(repo))
    assert out.returncode == 1
    assert "already on" not in out.stdout


def test_a_clean_build_not_on_main_is_marked_branch(tmp_path):
    # bug-e2b: a lane's branch build can have a higher commit count than main's; it must never be offered as newer.
    repo, head = make_repo(tmp_path, dirty=False)
    git = ["git", "-C", str(repo), "-c", "user.name=t", "-c", "user.email=test@localhost"]
    (repo / "a.txt").write_text("branch\n")
    subprocess.run([*git, "commit", "-q", "-am", "two"], check=True)
    branch_head = subprocess.run([*git, "rev-parse", "HEAD"], capture_output=True, text=True, check=True).stdout.strip()
    app, builds, env = setup(tmp_path, {"BugKitCommit": branch_head})
    out = run(app, env, "--repo", str(repo))
    assert out.returncode == 0, out.stdout + out.stderr
    assert [p.name for p in builds.iterdir()] == [f"demo-{branch_head[:8]}-branch.ipa"]


def test_without_a_repo_a_build_is_marked_branch(tmp_path):
    app, builds, env = setup(tmp_path, {"BugKitCommit": SHA})
    out = run(app, env)
    assert out.returncode == 0, out.stdout + out.stderr
    assert [p.name for p in builds.iterdir()] == ["demo-89c1cabb-branch.ipa"]


# bug-0k4o (story 108): only a build that passed its app's full test round is offered, also after a cable install.

OTA = "ota:\n    kit/ota-build.sh --name demo\n"
ROUND = "\ntest-release:\n    scripts/full-round.sh\n"


def commit_justfile(repo: Path, text: str) -> str:
    git = ["git", "-C", str(repo), "-c", "user.name=t", "-c", "user.email=test@localhost"]
    (repo / "justfile").write_text(text)
    subprocess.run([*git, "add", "justfile"], check=True)
    subprocess.run([*git, "commit", "-q", "-m", "justfile"], check=True)
    return subprocess.run([*git, "rev-parse", "HEAD"], capture_output=True, text=True, check=True).stdout.strip()


def merge(repo: Path):
    subprocess.run(["git", "-C", str(repo), "update-ref", "refs/remotes/origin/main", "HEAD"], check=True)


def test_a_main_build_of_an_app_with_a_test_round_is_not_published(tmp_path):
    repo, _ = make_repo(tmp_path, dirty=False)
    head = commit_justfile(repo, OTA + ROUND)
    merge(repo)
    app, builds, env = setup(tmp_path, {"BugKitCommit": head})
    out = run(app, env, "--repo", str(repo), "--force")
    assert out.returncode == 0, out.stdout + out.stderr
    assert not list(builds.iterdir())
    assert f"demo-{head[:8]}.ipa is not published" in (tmp_path / "ota.log").read_text()


def test_a_main_build_from_before_the_app_got_its_test_round_is_not_published(tmp_path):
    # The checkout is still on that older commit, so its own justfile has no such recipe.
    repo, _ = make_repo(tmp_path, dirty=False)
    before = commit_justfile(repo, OTA)
    commit_justfile(repo, OTA + ROUND)
    merge(repo)
    subprocess.run(["git", "-C", str(repo), "checkout", "-q", "--detach", before], check=True)
    app, builds, env = setup(tmp_path, {"BugKitCommit": before})
    out = run(app, env, "--repo", str(repo))
    assert out.returncode == 0, out.stdout + out.stderr
    assert not list(builds.iterdir())


def test_a_main_build_is_not_published_when_an_optional_import_defines_the_round(tmp_path):
    repo, _ = make_repo(tmp_path, dirty=False)
    (repo / "scripts").mkdir()
    (repo / "scripts/release.recipes").write_text(ROUND)
    subprocess.run(["git", "-C", str(repo), "add", "scripts/release.recipes"], check=True)
    head = commit_justfile(repo, "import? 'scripts/release.recipes'\n" + OTA)
    merge(repo)
    app, builds, env = setup(tmp_path, {"BugKitCommit": head})
    out = run(app, env, "--repo", str(repo))
    assert out.returncode == 0, out.stdout + out.stderr
    assert not list(builds.iterdir())


def test_an_inherited_justfile_cannot_hide_mains_test_round(tmp_path):
    repo, _ = make_repo(tmp_path, dirty=False)
    before = commit_justfile(repo, OTA)
    commit_justfile(repo, OTA + ROUND)
    merge(repo)
    subprocess.run(["git", "-C", str(repo), "checkout", "-q", "--detach", before], check=True)
    app, builds, env = setup(tmp_path, {"BugKitCommit": before})
    env["JUST_JUSTFILE"] = str(repo / "justfile")
    out = run(app, env, "--repo", str(repo))
    assert out.returncode == 0, out.stdout + out.stderr
    assert not list(builds.iterdir())


def test_a_main_build_is_not_published_when_the_recipes_cannot_be_read(tmp_path):
    repo, _ = make_repo(tmp_path, dirty=False)
    head = commit_justfile(repo, f"<<<<<<< HEAD\n{OTA}=======\n{OTA}{ROUND}>>>>>>> round\n")
    merge(repo)
    app, builds, env = setup(tmp_path, {"BugKitCommit": head})
    out = run(app, env, "--repo", str(repo))
    assert out.returncode == 1, out.stdout + out.stderr
    assert not list(builds.iterdir())
    assert "error: Unknown start of token" in (tmp_path / "ota.log").read_text()


def test_a_main_build_of_an_app_without_a_test_round_is_published(tmp_path):
    repo, _ = make_repo(tmp_path, dirty=False)
    head = commit_justfile(repo, OTA)
    merge(repo)
    app, builds, env = setup(tmp_path, {"BugKitCommit": head})
    out = run(app, env, "--repo", str(repo))
    assert out.returncode == 0, out.stdout + out.stderr
    assert [p.name for p in builds.iterdir()] == [f"demo-{head[:8]}.ipa"]


@pytest.mark.parametrize("kind", ["dirty", "branch"])
def test_a_build_that_is_never_offered_as_newer_is_published_beside_a_test_round(tmp_path, kind):
    repo, _ = make_repo(tmp_path, dirty=False)
    head = commit_justfile(repo, OTA + ROUND)
    merge(repo)
    if kind == "branch":
        head = commit_justfile(repo, OTA + ROUND + "\nlint:\n    scripts/lint.sh\n")
    app, builds, env = setup(tmp_path, {"BugKitCommit": head + ("-dirty" if kind == "dirty" else "")})
    out = run(app, env, "--repo", str(repo))
    assert out.returncode == 0, out.stdout + out.stderr
    assert [p.name for p in builds.iterdir()] == [f"demo-{head[:8]}-{kind}.ipa"]
