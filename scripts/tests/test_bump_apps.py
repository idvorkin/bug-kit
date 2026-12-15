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


WORKSPACE_RESOLVED = "ios/Demo.xcworkspace/xcshareddata/swiftpm/Package.resolved"
def swiftpm_resolved(version):
    return {"originHash": "from-swiftpm", "pins": [
        {"identity": "bug-kit", "kind": "remoteSourceControl", "location": "https://github.com/idvorkin/bug-kit",
         "state": {"revision": "swiftpm", "version": version}}], "version": 3}


# `swift package resolve`, as SwiftPM 6.4 does it (bug-3tv): the named form, `resolve bug-kit --version V`, fails
# with "dependency 'bug-kit' was not found" in a folder that has resolved nothing yet (a fresh worktree); the plain form
# resolves the manifest's pin and writes SwiftPM's own lockfile at it, or at FAKE_RESOLVED_VERSION.
SWIFT_STUB = """#!/usr/bin/env python3
import json, os, re, sys
with open(os.environ["SWIFT_LOG"], "a") as f:
    f.write(os.getcwd() + " " + " ".join(sys.argv[1:]) + "\\n")
if sys.argv[1:3] != ["package", "resolve"]:
    sys.exit("stub: only `swift package resolve`")
if len(sys.argv) > 3 and not os.path.isdir(".build/checkouts"):
    sys.exit("error: dependency '" + sys.argv[3] + "' was not found")
pin = re.search(r'idvorkin/bug-kit"[^)]*?(?:exact|from):\\s*"([0-9.]+)"', open("Package.swift").read())
version = os.environ.get("FAKE_RESOLVED_VERSION") or pin.group(1)
os.makedirs(".build/checkouts/bug-kit", exist_ok=True)
pins = [{"identity": "bug-kit", "kind": "remoteSourceControl", "location": "https://github.com/idvorkin/bug-kit",
         "state": {"revision": "swiftpm", "version": version}}]
open("Package.resolved", "w").write(json.dumps({"originHash": "from-swiftpm", "pins": pins, "version": 3}) + "\\n")
"""


def git(repo, *args):
    return subprocess.run(["git", "-C", str(repo), "-c", "user.name=t", "-c", "user.email=t@localhost", *args],
                          check=True, capture_output=True, text=True).stdout.strip()


def setup(tmp_path):
    kit = tmp_path / "kit"
    kit.mkdir()
    git(kit, "init", "-q")
    git(kit, "commit", "-q", "--allow-empty", "-m", "release")
    git(kit, "tag", "v0.4.14")
    origin = tmp_path / "origin.git"
    git(tmp_path, "init", "-q", "--bare", "-b", "main", str(origin))
    seed = tmp_path / "seed"
    (seed / "ios" / "Demo.xcworkspace" / "xcshareddata" / "swiftpm").mkdir(parents=True)
    git(seed, "init", "-q", "-b", "main")
    (seed / "ios" / "project.yml").write_text(PROJECT)
    (seed / "Package.swift").write_text(PACKAGE)
    (seed / "Package.resolved").write_text(json.dumps(RESOLVED, indent=2) + "\n")
    (seed / WORKSPACE_RESOLVED).write_text(json.dumps({**RESOLVED, "originHash": "stale", "version": 3}) + "\n")
    git(seed, "add", ".")
    git(seed, "commit", "-q", "-m", "app")
    git(seed, "push", "-q", str(origin), "main")
    app = tmp_path / "app"
    git(tmp_path, "clone", "-q", str(origin), str(app))
    bin_dir = tmp_path / "bin"
    bin_dir.mkdir()
    (bin_dir / "swift").write_text(SWIFT_STUB)
    (bin_dir / "swift").chmod(0o755)
    config = tmp_path / "apps.json"
    config.write_text(json.dumps({"apps": [{"name": "demo", "repo": str(app)},
                                           {"name": "gone", "repo": str(tmp_path / "missing")}]}))
    env = {**os.environ, "BUG_KIT_REPO": str(kit), "BUG_KIT_CONFIG": str(config),
           "BUG_KIT_BUMP_DIR": str(tmp_path / "bumps"), "SWIFT_LOG": str(tmp_path / "swift.log"),
           "PATH": f"{bin_dir}{os.pathsep}{os.environ['PATH']}",
           "GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@localhost",
           "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@localhost"}
    return kit, app, env


def bump(env, *args):
    return subprocess.run([sys.executable, str(SCRIPT), *args], capture_output=True, text=True, env=env, timeout=60)


def committed(tree, path):
    return git(tree, "show", f"bugkit-0.4.14:{path}")


def test_a_dry_run_names_each_file_and_writes_nothing(tmp_path):
    _, app, env = setup(tmp_path)
    out = bump(env, "0.4.14", "--only", "demo")
    assert out.returncode == 0, out.stderr
    for name in ("Package.resolved", "Package.swift", "ios/project.yml", WORKSPACE_RESOLVED):
        assert name in out.stdout
    assert (app / "ios" / "project.yml").read_text() == PROJECT
    assert git(app, "branch", "--list", "bugkit-0.4.14") == ""
    assert not (tmp_path / "bumps").exists() and not (tmp_path / "swift.log").exists()


def test_apply_commits_on_a_worktree_from_origin_and_leaves_the_apps_own_checkout_alone(tmp_path):
    kit, app, env = setup(tmp_path)
    git(app, "switch", "-q", "-c", "feature")
    (app / "feature.txt").write_text("unmerged work\n")
    git(app, "add", "feature.txt")
    git(app, "commit", "-q", "-m", "unmerged feature")
    (app / "Package.swift").write_text(PACKAGE + "// local edit\n")
    out = bump(env, "0.4.14", "--only", "demo", "--apply")
    assert out.returncode == 0, out.stdout + out.stderr
    assert git(app, "branch", "--show-current") == "feature"
    assert (app / "Package.swift").read_text() == PACKAGE + "// local edit\n"
    tree = tmp_path / "bumps" / "demo"
    assert str(tree) in out.stdout and "worktree remove" in out.stdout
    assert git(tree, "rev-parse", "bugkit-0.4.14~1") == git(app, "rev-parse", "origin/main")
    assert git(tree, "status", "--porcelain") == ""
    yml = committed(tree, "ios/project.yml")
    assert "exactVersion: 0.4.14" in yml and "exactVersion: 1.2.3" in yml
    swift = committed(tree, "Package.swift")
    assert 'exact: "0.4.14"' in swift and 'exact: "1.2.3"' in swift
    workspace = json.loads(committed(tree, WORKSPACE_RESOLVED))
    assert "originHash" not in workspace
    pins = {p["identity"]: p["state"] for p in workspace["pins"]}
    assert pins["bug-kit"] == {"revision": git(kit, "rev-parse", "v0.4.14"), "version": "0.4.14"}
    assert pins["other"] == {"revision": "keep", "version": "1.2.3"}
    assert "first build rewrites" in out.stdout


def test_the_resolver_writes_the_lockfile_beside_a_package_swift_pin(tmp_path):
    _, _, env = setup(tmp_path)
    assert bump(env, "0.4.14", "--only", "demo", "--apply").returncode == 0
    tree = tmp_path / "bumps" / "demo"
    log = (tmp_path / "swift.log").read_text().splitlines()
    assert [line.split(" ", 1)[1] for line in log] == ["package resolve"]
    assert Path(log[0].split(" ", 1)[0]).resolve() == tree.resolve()
    assert json.loads(committed(tree, "Package.resolved")) == swiftpm_resolved("0.4.14")


def test_pin_minor_turns_exact_pins_into_up_to_next_minor(tmp_path):
    _, _, env = setup(tmp_path)
    assert bump(env, "0.4.14", "--only", "demo", "--pin", "minor", "--apply").returncode == 0
    tree = tmp_path / "bumps" / "demo"
    assert "minorVersion: 0.4.14" in committed(tree, "ios/project.yml")
    assert '.upToNextMinor(from: "0.4.14")' in committed(tree, "Package.swift")


def test_an_existing_bump_branch_is_skipped_and_named(tmp_path):
    _, app, env = setup(tmp_path)
    git(app, "branch", "bugkit-0.4.14")
    out = bump(env, "0.4.14", "--only", "demo", "--apply")
    assert out.returncode == 1
    assert "skipped demo" in out.stdout and "already exists" in out.stdout


def test_a_failing_commit_is_reported_and_the_next_app_still_runs(tmp_path):
    _, app, env = setup(tmp_path)
    second = tmp_path / "second"
    git(tmp_path, "clone", "-q", str(tmp_path / "origin.git"), str(second))
    hooks = tmp_path / "hooks"
    hooks.mkdir()
    (hooks / "pre-commit").write_text("#!/bin/sh\nexit 1\n")
    (hooks / "pre-commit").chmod(0o755)
    git(app, "config", "core.hooksPath", str(hooks))
    config = json.loads(Path(env["BUG_KIT_CONFIG"]).read_text())
    config["apps"] = [{"name": "demo", "repo": str(app)}, {"name": "second", "repo": str(second)}]
    Path(env["BUG_KIT_CONFIG"]).write_text(json.dumps(config))
    out = bump(env, "0.4.14", "--apply")
    assert out.returncode == 1, out.stdout + out.stderr
    assert "failed demo" in out.stdout
    assert git(second, "rev-parse", "--verify", "bugkit-0.4.14")


def test_a_missing_checkout_tag_or_unknown_app_is_reported(tmp_path):
    _, _, env = setup(tmp_path)
    out = bump(env, "0.4.14")
    assert out.returncode == 1 and "gone: skipped, no checkout" in out.stdout
    assert bump(env, "0.4.99").returncode != 0
    assert bump(env, "latest").returncode == 2
    typo = bump(env, "0.4.14", "--only", "demo,contex-grabber")
    assert typo.returncode == 2 and "contex-grabber" in typo.stderr


def test_the_bump_branch_does_not_track_the_apps_main(tmp_path):
    _, app, env = setup(tmp_path)
    assert bump(env, "0.4.14", "--only", "demo", "--apply").returncode == 0
    upstream = subprocess.run(["git", "-C", str(app), "rev-parse", "--abbrev-ref", "bugkit-0.4.14@{upstream}"],
                              capture_output=True, text=True)
    assert upstream.returncode != 0, upstream.stdout


def test_an_app_whose_only_bugkit_mention_is_a_lockfile_is_not_bumped(tmp_path):
    _, app, env = setup(tmp_path)
    seed = tmp_path / "seed"
    git(seed, "rm", "-q", "ios/project.yml", "Package.swift")
    git(seed, "commit", "-q", "-m", "pin lives in a plain Xcode project")
    git(seed, "push", "-q", str(tmp_path / "origin.git"), "main")
    git(app, "fetch", "-q", "origin")  # a preview reads origin as last fetched
    for args in (("0.4.14", "--only", "demo"), ("0.4.14", "--only", "demo", "--apply")):
        out = bump(env, *args)
        assert out.returncode == 1, out.stdout + out.stderr
        assert "demo: no BugKit pin found" in out.stdout
    assert git(app, "branch", "--list", "bugkit-0.4.14") == ""
    assert not (tmp_path / "bumps").exists()


def test_an_only_app_with_no_repo_is_reported(tmp_path):
    _, _, env = setup(tmp_path)
    config = json.loads(Path(env["BUG_KIT_CONFIG"]).read_text())
    config["apps"].append({"name": "listener-only"})
    Path(env["BUG_KIT_CONFIG"]).write_text(json.dumps(config))
    out = bump(env, "0.4.14", "--only", "listener-only")
    assert out.returncode == 1 and "listener-only: skipped, no repo" in out.stdout


# --- round 4 (bug-n78, 0fs, ubi, rvk, 0ok, 9s1, iv5) -----------------------------------------------------------


def push_seed(tmp_path, path, text, message):
    seed = tmp_path / "seed"
    (seed / path).parent.mkdir(parents=True, exist_ok=True)
    (seed / path).write_text(text)
    git(seed, "add", path)
    git(seed, "commit", "-q", "-m", message)
    git(seed, "push", "-q", str(tmp_path / "origin.git"), "main")


VERSION_FIRST = """name: Demo
packages:
  BugKit:
    exactVersion: "0.4.12"
    url: https://github.com/idvorkin/bug-kit
  Other:
    exactVersion: 1.2.3
    url: https://github.com/example/other
"""


def test_a_version_first_block_moves_bugkit_only_and_never_the_next_package(tmp_path):
    _, app, env = setup(tmp_path)
    push_seed(tmp_path, "ios/project.yml", VERSION_FIRST, "version-first pins")
    assert bump(env, "0.4.14", "--only", "demo", "--apply").returncode == 0
    yml = committed(tmp_path / "bumps" / "demo", "ios/project.yml")
    assert '  BugKit:\n    exactVersion: "0.4.14"\n' in yml
    assert "  Other:\n    exactVersion: 1.2.3\n" in yml


def test_an_inline_version_first_quoted_pin_and_a_named_package_are_moved(tmp_path):
    _, app, env = setup(tmp_path)
    push_seed(tmp_path, "ios/project.yml",
              "name: Demo\npackages:\n  BugKit: { exactVersion: \"0.4.12\", url: https://github.com/idvorkin/bug-kit }\n",
              "inline")
    push_seed(tmp_path, "Package.swift", PACKAGE.replace('.package(url: "https://github.com/idvorkin/bug-kit"',
                                                         '.package(name: "BugKit", url: "https://github.com/idvorkin/bug-kit"'),
              "named")
    assert bump(env, "0.4.14", "--only", "demo", "--apply").returncode == 0
    tree = tmp_path / "bumps" / "demo"
    assert 'BugKit: { exactVersion: "0.4.14", url: https://github.com/idvorkin/bug-kit }' in committed(tree, "ios/project.yml")
    assert 'name: "BugKit", url: "https://github.com/idvorkin/bug-kit", exact: "0.4.14"' in committed(tree, "Package.swift")


def test_a_sibling_plain_xcode_projects_lockfile_is_left_alone(tmp_path):
    _, app, env = setup(tmp_path)
    plain = "ios/Plain.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
    push_seed(tmp_path, plain, json.dumps(RESOLVED) + "\n", "a plain Xcode project with its own exact pin")
    assert bump(env, "0.4.14", "--only", "demo", "--apply").returncode == 0
    tree = tmp_path / "bumps" / "demo"
    assert json.loads(committed(tree, plain)) == RESOLVED
    assert json.loads(committed(tree, WORKSPACE_RESOLVED))["pins"][0]["state"]["version"] == "0.4.14"


def test_a_resolve_that_lands_on_another_release_commits_nothing(tmp_path):
    _, app, env = setup(tmp_path)
    out = bump({**env, "FAKE_RESOLVED_VERSION": "0.4.15"}, "0.4.14", "--only", "demo", "--apply")
    assert out.returncode == 1, out.stdout + out.stderr
    assert "resolved BugKit to 0.4.15, not 0.4.14" in out.stdout
    assert git(app, "rev-parse", "bugkit-0.4.14") == git(app, "rev-parse", "origin/main")


def test_a_preview_does_not_fetch_and_names_the_commit_it_read(tmp_path):
    _, app, env = setup(tmp_path)
    before = git(app, "rev-parse", "origin/main")
    push_seed(tmp_path, "later.txt", "x\n", "a later commit on origin")
    out = bump(env, "0.4.14", "--only", "demo")
    assert out.returncode == 0, out.stdout + out.stderr
    assert git(app, "rev-parse", "origin/main") == before
    later = git(tmp_path / "seed", "rev-parse", "HEAD")
    assert not (app / ".git" / "FETCH_HEAD").exists() or later not in (app / ".git" / "FETCH_HEAD").read_text()
    assert before[:8] in out.stdout and "as last fetched" in out.stdout


def test_a_relative_bump_dir_is_one_folder_for_git_and_the_script(tmp_path):
    _, app, env = setup(tmp_path)
    run_here = tmp_path / "here"
    run_here.mkdir()
    out = subprocess.run([sys.executable, str(SCRIPT), "0.4.14", "--only", "demo", "--apply"], capture_output=True,
                         text=True, env={**env, "BUG_KIT_BUMP_DIR": "bumps-rel"}, cwd=run_here, timeout=60)
    assert out.returncode == 0, out.stdout + out.stderr
    assert git(run_here / "bumps-rel" / "demo", "status", "--porcelain") == ""
    assert not (app / "bumps-rel").exists()


def test_an_empty_only_name_is_refused(tmp_path):
    _, _, env = setup(tmp_path)
    assert bump(env, "0.4.14", "--only", "", "--apply").returncode == 2
    assert bump(env, "0.4.14", "--only", "demo,", "--apply").returncode == 2


# --- round 5: "already on" means BugKit's own requirement is at the release ---------------------------------------


def only_pins(tmp_path, project, package):
    seed = tmp_path / "seed"
    (seed / "ios" / "project.yml").write_text(project)
    (seed / "Package.swift").write_text(package)
    git(seed, "commit", "-q", "--allow-empty", "-am", "pins")
    git(seed, "push", "-q", str(tmp_path / "origin.git"), "main")
    git(tmp_path / "app", "fetch", "-q", "origin")


def test_a_range_pin_bugkit_cannot_edit_is_reported_even_when_it_names_the_release(tmp_path):
    _, _, env = setup(tmp_path)
    only_pins(tmp_path, "name: Demo\n",
              'let package = Package(dependencies: [\n'
              '  .package(url: "https://github.com/idvorkin/bug-kit", "0.4.12"..<"0.4.14"),\n])\n')
    out = bump(env, "0.4.14", "--only", "demo")
    assert out.returncode == 1, out.stdout + out.stderr
    assert "demo: no BugKit pin found" in out.stdout and "already on" not in out.stdout


def test_quoted_and_compact_inline_pins_on_the_release_are_already_on(tmp_path):
    _, _, env = setup(tmp_path)
    for project in ('name: Demo\npackages:\n  BugKit:\n    url: https://github.com/idvorkin/bug-kit\n'
                    '    exactVersion: "0.4.14"\n',
                    "name: Demo\npackages:\n"
                    "  BugKit: {url: https://github.com/idvorkin/bug-kit, exactVersion: 0.4.14}\n"):
        only_pins(tmp_path, project, PACKAGE.replace('exact: "0.4.12"', 'exact: "0.4.14"'))
        out = bump(env, "0.4.14", "--only", "demo")
        assert out.returncode == 0, out.stdout + out.stderr
        assert "demo: origin/main at" in out.stdout and "is already on 0.4.14" in out.stdout


def test_a_trailing_comment_survives_a_bump(tmp_path):
    _, _, env = setup(tmp_path)
    only_pins(tmp_path, PROJECT.replace("exactVersion: 0.4.12", "exactVersion: 0.4.12  # hold: 0.4.13 broke X"),
              PACKAGE)
    assert bump(env, "0.4.14", "--only", "demo", "--apply").returncode == 0
    yml = committed(tmp_path / "bumps" / "demo", "ios/project.yml")
    assert "    exactVersion: 0.4.14  # hold: 0.4.13 broke X\n" in yml


def test_an_app_bumped_once_is_already_on_when_run_again(tmp_path):
    _, app, env = setup(tmp_path)
    assert bump(env, "0.4.14", "--only", "demo", "--apply").returncode == 0
    git(tmp_path / "bumps" / "demo", "push", "-q", "origin", "bugkit-0.4.14:main")
    git(app, "fetch", "-q", "origin")
    out = bump(env, "0.4.14", "--only", "demo")
    assert out.returncode == 0, out.stdout + out.stderr
    assert "is already on 0.4.14" in out.stdout
