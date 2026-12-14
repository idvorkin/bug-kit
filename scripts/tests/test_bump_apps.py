"""bump-apps.py against throwaway app repos and a throwaway BugKit with one tag (bug-unc)."""

import json
import os
from pathlib import Path
import subprocess
import sys

SCRIPT = Path(__file__).resolve().parents[1] / "bump-apps.py"

PROJECT = """name: Demo
packages:
  BugKit:
    url: https://github.com/idvorkin/bug-kit
    exactVersion: 0.4.12
  Other:
    url: https://github.com/example/other
    exactVersion: 1.2.3
"""
PACKAGE = """let package = Package(
  dependencies: [
    .package(url: "https://github.com/idvorkin/bug-kit", exact: "0.4.12"),
    .package(url: "https://github.com/example/other", exact: "1.2.3"),
  ])
"""
RESOLVED = {"pins": [
    {"identity": "bug-kit", "kind": "remoteSourceControl", "location": "https://github.com/idvorkin/bug-kit",
     "state": {"revision": "old", "version": "0.4.12"}},
    {"identity": "other", "kind": "remoteSourceControl", "location": "https://github.com/example/other",
     "state": {"revision": "keep", "version": "1.2.3"}}], "version": 2}


def git(repo, *args):
    return subprocess.run(["git", "-C", str(repo), "-c", "user.name=t", "-c", "user.email=t@localhost", *args],
                          check=True, capture_output=True, text=True).stdout.strip()


def setup(tmp_path):
    kit = tmp_path / "kit"
    kit.mkdir()
    git(kit, "init", "-q")
    git(kit, "commit", "-q", "--allow-empty", "-m", "release")
    git(kit, "tag", "v0.4.14")
    app = tmp_path / "app"
    (app / "ios").mkdir(parents=True)
    git(app, "init", "-q")
    (app / "ios" / "project.yml").write_text(PROJECT)
    (app / "Package.swift").write_text(PACKAGE)
    (app / "Package.resolved").write_text(json.dumps(RESOLVED, indent=2) + "\n")
    git(app, "add", ".")
    git(app, "commit", "-q", "-m", "app")
    config = tmp_path / "apps.json"
    config.write_text(json.dumps({"apps": [{"name": "demo", "repo": str(app)},
                                           {"name": "gone", "repo": str(tmp_path / "missing")}]}))
    env = {**os.environ, "BUG_KIT_REPO": str(kit), "BUG_KIT_CONFIG": str(config)}
    return kit, app, env


def bump(env, *args):
    return subprocess.run([sys.executable, str(SCRIPT), *args], capture_output=True, text=True, env=env, timeout=60)


def test_a_dry_run_names_each_file_and_writes_nothing(tmp_path):
    _, app, env = setup(tmp_path)
    out = bump(env, "0.4.14", "--only", "demo")
    assert out.returncode == 0, out.stderr
    assert "Package.resolved" in out.stdout and "Package.swift" in out.stdout and "ios/project.yml" in out.stdout
    assert (app / "ios" / "project.yml").read_text() == PROJECT
    assert git(app, "branch", "--show-current") in ("main", "master")


def test_apply_moves_every_pin_and_the_lockfile_onto_the_tag_and_leaves_other_packages(tmp_path):
    kit, app, env = setup(tmp_path)
    out = bump(env, "0.4.14", "--only", "demo", "--apply")
    assert out.returncode == 0, out.stdout + out.stderr
    assert git(app, "branch", "--show-current") == "bugkit-0.4.14"
    assert git(app, "status", "--porcelain") == ""
    yml = (app / "ios" / "project.yml").read_text()
    assert "exactVersion: 0.4.14" in yml and "exactVersion: 1.2.3" in yml
    swift = (app / "Package.swift").read_text()
    assert 'exact: "0.4.14"' in swift and 'exact: "1.2.3"' in swift
    pins = {p["identity"]: p["state"] for p in json.loads((app / "Package.resolved").read_text())["pins"]}
    assert pins["bug-kit"] == {"revision": git(kit, "rev-parse", "v0.4.14"), "version": "0.4.14"}
    assert pins["other"] == {"revision": "keep", "version": "1.2.3"}


def test_pin_minor_turns_exact_pins_into_up_to_next_minor(tmp_path):
    _, app, env = setup(tmp_path)
    assert bump(env, "0.4.14", "--only", "demo", "--pin", "minor", "--apply").returncode == 0
    assert "minorVersion: 0.4.14" in (app / "ios" / "project.yml").read_text()
    assert '.upToNextMinor(from: "0.4.14")' in (app / "Package.swift").read_text()


def test_an_app_with_uncommitted_changes_is_skipped_and_the_run_says_so(tmp_path):
    _, app, env = setup(tmp_path)
    (app / "Package.swift").write_text(PACKAGE + "// local edit\n")
    out = bump(env, "0.4.14", "--only", "demo", "--apply")
    assert out.returncode == 1
    assert "uncommitted changes" in out.stdout
    assert git(app, "branch", "--show-current") != "bugkit-0.4.14"


def test_a_missing_checkout_or_tag_is_reported(tmp_path):
    _, _, env = setup(tmp_path)
    out = bump(env, "0.4.14")
    assert out.returncode == 1 and "gone: skipped, no checkout" in out.stdout
    assert bump(env, "0.4.99").returncode != 0
    assert bump(env, "latest").returncode == 2
