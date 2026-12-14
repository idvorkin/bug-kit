#!/usr/bin/env python3
"""Move every app onto one BugKit release (bead bug-unc): one command instead of seven hand edits.

    scripts/bump-apps.py 0.4.14                    # what it would change in each app (nothing is written)
    scripts/bump-apps.py 0.4.14 --apply            # a worktree, a branch and a commit per app; nothing is pushed
    scripts/bump-apps.py 0.4.14 --only context-grabber,audio-debugger --pin minor --apply

The apps are the ones in ~/.config/bug-kit/apps.json (BUG_KIT_CONFIG), each with its `repo`. The app's own checkout
is never touched: each app's origin is fetched and its default branch (origin/HEAD, else main) is read. In it the
script finds BugKit's pin in tracked `project.yml` (XcodeGen: exactVersion, minorVersion, from, majorVersion) and
`Package.swift` (exact:, from:, .upToNextMinor(from:)) files, and BugKit's entry in tracked `Package.resolved`
lockfiles, whose version and revision it sets to the tag's (read from this BugKit checkout, BUG_KIT_REPO overrides)
and whose stale `originHash` it drops. `--pin minor` also turns an exact pin into an up-to-next-minor one; `--pin
exact` the other way. With `--apply` the change goes on a new branch `bugkit-<version>` in a fresh worktree of the app
(under a temporary folder, or BUG_KIT_BUMP_DIR) with one commit; `swift package resolve` rewrites the lockfile beside
each changed Package.swift. The app's pipeline runs from that worktree; remove it once the app's PR merges. Exit 0
when every app was handled, 1 when one was skipped or failed, 2 on bad arguments or an unknown --only name.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import subprocess
import sys
import tempfile
from pathlib import Path

URL = "github.com/idvorkin/bug-kit"
KIT = Path(os.environ.get("BUG_KIT_REPO") or Path(__file__).resolve().parents[1])


def git(repo: Path, *args: str) -> str:
    return subprocess.run(["git", "-C", str(repo), *args], check=True, capture_output=True, text=True).stdout.strip()


def tag_revision(version: str) -> str:
    try:
        return git(KIT, "rev-list", "-n", "1", f"v{version}")
    except subprocess.CalledProcessError:
        sys.exit(f"bump-apps: no tag v{version} in {KIT} (git -C {KIT} fetch --tags)")


def bump_yaml(text: str, version: str, pin: str | None) -> str:
    """The BugKit package's version key in an XcodeGen project.yml, block or inline form."""
    keys = "exactVersion|minorVersion|majorVersion|from"

    def key_for(old: str) -> str:
        if pin == "minor":
            return "minorVersion"
        if pin == "exact":
            return "exactVersion"
        return old

    inline = re.compile(r"(\{[^}\n]*" + re.escape(URL) + r"[^}\n]*?)\b(" + keys + r"):\s*[0-9][0-9.]*")
    text = inline.sub(lambda m: f"{m.group(1)}{key_for(m.group(2))}: {version}", text)
    block = re.compile(r"(url:\s*\S*" + re.escape(URL) + r"\S*\n(?:[ \t]+(?!url:)\S.*\n){0,4}?[ \t]+)(" + keys
                       + r"):\s*[0-9][0-9.]*")
    return block.sub(lambda m: f"{m.group(1)}{key_for(m.group(2))}: {version}", text)


def bump_package_swift(text: str, version: str, pin: str | None) -> str:
    pattern = re.compile(r'(\.package\(\s*url:\s*"[^"]*' + re.escape(URL) + r'[^"]*",\s*)'
                         r'(exact:\s*"[^"]*"|from:\s*"[^"]*"|\.upToNextMinor\(from:\s*"[^"]*"\))')

    def requirement(old: str) -> str:
        form = pin or ("minor" if old.startswith(".upToNextMinor") else "exact" if old.startswith("exact") else "from")
        return {"minor": f'.upToNextMinor(from: "{version}")', "exact": f'exact: "{version}"',
                "from": f'from: "{version}"'}[form]

    return pattern.sub(lambda m: m.group(1) + requirement(m.group(2)), text)


def bump_resolved(text: str, version: str, revision: str) -> str:
    data = json.loads(text)
    for pin in data.get("pins", []):
        if URL in str(pin.get("location", "")):
            pin["state"] = {**pin.get("state", {}), "revision": revision, "version": version}
            pin["state"].pop("branch", None)
    data.pop("originHash", None)
    out = json.dumps(data, indent=2, separators=(",", " : "))
    return out + ("\n" if text.endswith("\n") else "")


def default_branch(repo: Path) -> str:
    try:
        return git(repo, "symbolic-ref", "--short", "refs/remotes/origin/HEAD")
    except subprocess.CalledProcessError:
        return "origin/main"


def plan(repo: Path, ref: str, version: str, revision: str, pin: str | None) -> dict[str, str]:
    """New contents of each tracked pin or lockfile at `ref` that the bump changes, by path in the repo."""
    changes: dict[str, str] = {}
    for name in git(repo, "ls-tree", "-r", "--name-only", ref).splitlines():
        base = Path(name).name
        if base not in ("project.yml", "Package.swift", "Package.resolved"):
            continue
        text = subprocess.run(["git", "-C", str(repo), "show", f"{ref}:{name}"], check=True, capture_output=True,
                              text=True).stdout
        if URL not in text:
            continue
        if base == "project.yml":
            new = bump_yaml(text, version, pin)
        elif base == "Package.swift":
            new = bump_package_swift(text, version, pin)
        else:
            new = bump_resolved(text, version, revision)
        if new != text:
            changes[name] = new
    return changes


def apply(repo: Path, name: str, ref: str, version: str, changes: dict[str, str]) -> bool:
    branch = f"bugkit-{version}"
    if subprocess.run(["git", "-C", str(repo), "rev-parse", "--verify", "--quiet", f"refs/heads/{branch}"],
                      capture_output=True).returncode == 0:
        print(f"   skipped {name}: branch {branch} already exists in {repo}")
        return False
    parent = Path(os.environ["BUG_KIT_BUMP_DIR"]) if os.environ.get("BUG_KIT_BUMP_DIR") else \
        Path(tempfile.mkdtemp(prefix=f"bugkit-{version}-"))
    tree = parent / name
    git(repo, "worktree", "add", "-q", "--no-track", "-b", branch, str(tree), ref)
    for path, text in changes.items():
        (tree / path).write_text(text)
    staged = list(changes)
    for path in changes:
        if Path(path).name == "Package.swift":
            folder = (tree / path).parent
            subprocess.run(["swift", "package", "resolve"], cwd=folder, check=True, capture_output=True, text=True)
            if (folder / "Package.resolved").exists():
                staged.append(str((folder / "Package.resolved").relative_to(tree)))
    git(tree, "add", "--", *sorted(set(staged)))
    git(tree, "commit", "-q", "-m", f"chore: BugKit {version}")
    print(f"   committed on {branch} in {tree}: run the app's pipeline from there to validate and push it;"
          f" after its PR merges, git -C {repo} worktree remove {tree}")
    if any(Path(p).name == "project.yml" for p in changes):
        print("   the app's first build rewrites its Package.resolved (originHash): commit that in the same PR")
    return True


def main() -> int:
    parser = argparse.ArgumentParser(description="Move every app onto one BugKit release.")
    parser.add_argument("version", help="the release, without the v: 0.4.14")
    parser.add_argument("--apply", action="store_true", help="a worktree, a branch and a commit in each app")
    parser.add_argument("--only", help="comma-separated app names from apps.json")
    parser.add_argument("--pin", choices=["minor", "exact"], help="also change the pin's form")
    args = parser.parse_args()
    if not re.fullmatch(r"\d+\.\d+\.\d+", args.version):
        parser.error("version must look like 0.4.14")
    revision = tag_revision(args.version)
    config = Path(os.environ.get("BUG_KIT_CONFIG", "~/.config/bug-kit/apps.json")).expanduser()
    apps = json.loads(config.read_text())["apps"]
    only = set(args.only.split(",")) if args.only else None
    unknown = sorted((only or set()) - {app["name"] for app in apps})
    if unknown:
        parser.error(f"not in {config}: {', '.join(unknown)}")
    failed = False
    for app in apps:
        if only is not None and app["name"] not in only:
            continue
        if not app.get("repo"):
            if only is not None:
                print(f"== {app['name']}: skipped, no repo in {config}")
                failed = True
            continue
        repo = Path(app["repo"]).expanduser()
        if not (repo / ".git").exists():
            print(f"== {app['name']}: skipped, no checkout at {repo}")
            failed = True
            continue
        try:
            git(repo, "fetch", "-q", "origin")
            ref = default_branch(repo)
            changes = plan(repo, ref, args.version, revision, args.pin)
            if not changes:
                print(f"== {app['name']}: {ref} already on {args.version} (or no BugKit pin found)")
                continue
            if all(Path(p).name == "Package.resolved" for p in changes):
                print(f"== {app['name']}: no BugKit pin found in {ref} (only its Package.resolved would change)")
                failed = True
                continue
            print(f"== {app['name']}: {ref}: " + ", ".join(sorted(changes)))
            if args.apply and not apply(repo, app["name"], ref, args.version, changes):
                failed = True
        except (subprocess.CalledProcessError, OSError) as error:
            detail = getattr(error, "stderr", None) or str(error)
            print(f"   failed {app['name']}: {str(detail).strip()}")
            failed = True
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
