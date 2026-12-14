#!/usr/bin/env python3
"""Move every app onto one BugKit release (bead bug-unc): one command instead of seven hand edits.

    scripts/bump-apps.py 0.4.14                    # what it would change in each app (nothing is written)
    scripts/bump-apps.py 0.4.14 --apply            # a branch and a commit in each app; nothing is pushed
    scripts/bump-apps.py 0.4.14 --only context-grabber,audio-debugger --pin minor --apply

The apps are the ones in ~/.config/bug-kit/apps.json (BUG_KIT_CONFIG), each with its `repo`. In each app it finds
BugKit's pin in tracked `project.yml` (XcodeGen: exactVersion, minorVersion, from, majorVersion) and `Package.swift`
(exact:, from:, .upToNextMinor(from:)) files, and BugKit's entry in tracked `Package.resolved` lockfiles, whose
version and revision it sets to the tag's (read from this BugKit checkout, BUG_KIT_REPO overrides). `--pin minor`
also turns an exact pin into an up-to-next-minor one; `--pin exact` the other way. With `--apply` each app must be
clean; the change goes on a new branch `bugkit-<version>` with one commit, for the app's own pipeline to validate and
push. Exit 0 when every app was handled, 1 when one was skipped or failed, 2 on bad arguments.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import subprocess
import sys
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
    keys = "exactVersion|minorVersion|majorVersion|from|version"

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
    out = json.dumps(data, indent=2, separators=(",", " : "))
    return out + ("\n" if text.endswith("\n") else "")


def plan(repo: Path, version: str, revision: str, pin: str | None) -> dict[Path, str]:
    changes: dict[Path, str] = {}
    for name in git(repo, "ls-files").splitlines():
        path = repo / name
        base = path.name
        if base not in ("project.yml", "Package.swift", "Package.resolved") or not path.is_file():
            continue
        text = path.read_text()
        if URL not in text:
            continue
        if base == "project.yml":
            new = bump_yaml(text, version, pin)
        elif base == "Package.swift":
            new = bump_package_swift(text, version, pin)
        else:
            new = bump_resolved(text, version, revision)
        if new != text:
            changes[path] = new
    return changes


def main() -> int:
    parser = argparse.ArgumentParser(description="Move every app onto one BugKit release.")
    parser.add_argument("version", help="the release, without the v: 0.4.14")
    parser.add_argument("--apply", action="store_true", help="write a branch and a commit in each app")
    parser.add_argument("--only", help="comma-separated app names from apps.json")
    parser.add_argument("--pin", choices=["minor", "exact"], help="also change the pin's form")
    parser.add_argument("--config", default=os.environ.get("BUG_KIT_CONFIG", "~/.config/bug-kit/apps.json"))
    args = parser.parse_args()
    if not re.fullmatch(r"\d+\.\d+\.\d+", args.version):
        parser.error("version must look like 0.4.14")
    revision = tag_revision(args.version)
    apps = json.loads(Path(args.config).expanduser().read_text())["apps"]
    only = set(args.only.split(",")) if args.only else None
    failed = False
    for app in apps:
        if only is not None and app["name"] not in only or not app.get("repo"):
            continue
        repo = Path(app["repo"]).expanduser()
        if not (repo / ".git").exists():
            print(f"== {app['name']}: skipped, no checkout at {repo}")
            failed = True
            continue
        changes = plan(repo, args.version, revision, args.pin)
        if not changes:
            print(f"== {app['name']}: already on {args.version} (or no BugKit pin found)")
            continue
        print(f"== {app['name']}: " + ", ".join(str(p.relative_to(repo)) for p in sorted(changes)))
        if not args.apply:
            continue
        if git(repo, "status", "--porcelain", "--untracked-files=no"):
            print(f"   skipped: {repo} has uncommitted changes")
            failed = True
            continue
        branch = f"bugkit-{args.version}"
        try:
            git(repo, "switch", "-c", branch)
        except subprocess.CalledProcessError as error:
            print(f"   skipped: cannot make branch {branch}: {error.stderr.strip()}")
            failed = True
            continue
        for path, text in changes.items():
            path.write_text(text)
        git(repo, "add", *[str(p) for p in changes])
        git(repo, "commit", "-q", "-m", f"chore: BugKit {args.version}")
        print(f"   committed on {branch}: run the app's pipeline to validate and push it")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
