"""bugkit-scripts.sh: which BugKit's scripts an app runs (bug-unc)."""

import os
from pathlib import Path
import shutil
import subprocess

SCRIPTS = Path(__file__).resolve().parents[1]


def kit(root: Path, version: str = "1") -> Path:
    (root / "scripts").mkdir(parents=True)
    shutil.copy(SCRIPTS / "bugkit-scripts.sh", root / "scripts" / "bugkit-scripts.sh")
    (root / "scripts" / "VERSION").write_text(version + "\n")
    return root


def run(tmp_path, *args, **env):
    full = {k: v for k, v in os.environ.items() if k not in ("BUG_KIT", "BUILD_DIR")}
    full.update(HOME=str(tmp_path / "home"), **env)
    return subprocess.run(["/bin/bash", str(SCRIPTS / "bugkit-scripts.sh"), *args], capture_output=True, text=True,
                          env=full, timeout=30)


def test_bug_kit_wins_then_the_home_clone_then_the_package_checkout(tmp_path):
    own = kit(tmp_path / "own")
    home = kit(tmp_path / "home" / "gits" / "bug-kit")
    build = tmp_path / "derived" / "Build" / "Products"
    build.mkdir(parents=True)
    checkout = kit(tmp_path / "derived" / "SourcePackages" / "checkouts" / "bug-kit")
    assert run(tmp_path, BUG_KIT=str(own), BUILD_DIR=str(build)).stdout.strip() == f"{own}/scripts"
    assert run(tmp_path, BUILD_DIR=str(build)).stdout.strip() == f"{home}/scripts"
    shutil.rmtree(home)
    assert run(tmp_path, BUILD_DIR=str(build)).stdout.strip() == f"{checkout}/scripts"


def test_a_stale_clone_says_pull_instead_of_running_old_scripts(tmp_path):
    kit(tmp_path / "home" / "gits" / "bug-kit", version="1")
    out = run(tmp_path, "--min", "2")
    assert out.returncode == 3 and "git -C" in out.stderr and "pull" in out.stderr
    assert run(tmp_path, "--min", "1").returncode == 0


def test_no_scripts_anywhere_exits_2_with_the_clone_hint(tmp_path):
    out = run(tmp_path)
    assert out.returncode == 2 and "clone" in out.stderr
