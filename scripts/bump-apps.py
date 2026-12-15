#!/usr/bin/env python3
"""Move every app onto one BugKit release (bead bug-unc): one command instead of seven hand edits.

    scripts/bump-apps.py 0.4.14                    # what it would change in each app (nothing is written)
    scripts/bump-apps.py 0.4.14 --apply            # a worktree, a branch and a commit per app; nothing is pushed
    scripts/bump-apps.py 0.4.14 --only context-grabber,audio-debugger --pin minor --apply

The apps are the ones in ~/.config/bug-kit/apps.json (BUG_KIT_CONFIG), each with its `repo`. The app's own checkout
is never touched. With `--apply` each app's origin is fetched; a preview writes nothing and reads origin as last
fetched. The default branch (origin/HEAD, else main) is pinned to one commit, and in it the script finds BugKit's pin
in tracked `project.yml` files (XcodeGen's `packages:` map read entry by entry: exactVersion, minorVersion, from,
majorVersion, block or inline, in any key order) and `Package.swift` files (exact:, from:, .upToNextMinor(from:), an
optional name:). Beside a changed project.yml it sets BugKit's entry in the generated project's tracked lockfile to
the tag's version and revision (read from this BugKit checkout, BUG_KIT_REPO overrides) and drops its stale
`originHash`; beside a changed Package.swift a plain `swift package resolve` of the edited manifest rewrites the
tracked lockfile, and the result must name that version. No other lockfile is touched, and an app where no pin moves is
reported, never committed as a lockfile-only bump. `--pin minor` also turns an exact pin into an up-to-next-minor one; `--pin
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


YAML_KEYS = ("exactVersion", "minorVersion", "majorVersion", "from")
YAML_VERSION = re.compile(r"(?<![^\s,{])(exactVersion|minorVersion|majorVersion|from)(\s*:\s*)"
                          r"(['\"]?)[^'\",}\s#]+(['\"]?)")


def _indent(line: str) -> int:
    return len(line) - len(line.lstrip(" "))


def _is_body(line: str) -> bool:
    stripped = line.strip()
    return bool(stripped) and not stripped.startswith("#")


def bump_yaml(text: str, version: str, pin: str | None) -> tuple[str, bool]:
    """The BugKit package's version key in an XcodeGen project.yml, and whether BugKit's requirement was found. The
    `packages:` map is read entry by entry, so a key order (version before or after `url:`), an inline `{ … }` map or
    a quoted version never reaches another package (bug-0fs). Only the key and the version token change: quotes,
    spacing and comments stay, so a pin already on the version is left byte for byte."""

    def swap(m: re.Match) -> str:
        key = {"minor": "minorVersion", "exact": "exactVersion"}.get(pin or "", m.group(1))
        return f"{key}{m.group(2)}{m.group(3)}{version}{m.group(4)}"

    lines = text.splitlines(keepends=True)
    top = next((i for i, line in enumerate(lines) if re.match(r"^packages:\s*(#.*)?$", line)), None)
    if top is None:
        return text, False
    entries: list[int] = []
    child = None
    end = len(lines)
    for i in range(top + 1, len(lines)):
        if not _is_body(lines[i]):
            continue
        if _indent(lines[i]) == 0:
            end = i
            break
        child = child or _indent(lines[i])
        if _indent(lines[i]) == child:
            entries.append(i)
    found = False
    for n, start in enumerate(entries):
        stop = entries[n + 1] if n + 1 < len(entries) else end
        header = lines[start]
        inline = re.match(r"^(\s*[^:#]+:\s*\{)(.*)(\}\s*(#.*)?\n?)$", header)
        if inline:
            pairs = [part.split(":", 1) for part in inline.group(2).split(",") if ":" in part]
            if not any(k.strip() == "url" and URL in v for k, v in pairs):
                continue
            body, count = YAML_VERSION.subn(swap, inline.group(2))
            found = found or count > 0
            lines[start] = inline.group(1) + body + inline.group(3)
            continue
        body = [i for i in range(start + 1, stop) if _is_body(lines[i]) and _indent(lines[i]) > _indent(header)]
        fields = {}
        for i in body:
            match = re.match(r"^\s*([A-Za-z]+):\s*(.*?)\s*(#.*)?$", lines[i].rstrip("\n"))
            if match:
                fields[i] = match
        if not any(m.group(1) == "url" and URL in m.group(2) for m in fields.values()):
            continue
        for i, m in fields.items():
            if m.group(1) in YAML_KEYS:
                lines[i], count = YAML_VERSION.subn(swap, lines[i], count=1)
                found = found or count > 0
    return "".join(lines), found


SWIFT_FORMS = {"minor": '.upToNextMinor(from: "{v}")', "exact": 'exact: "{v}"', "from": 'from: "{v}"'}


def bump_package_swift(text: str, version: str, pin: str | None) -> tuple[str, bool]:
    """BugKit's requirement in a Package.swift, and whether it was found. Unless `pin` changes its form, only the
    version inside the quotes changes."""
    pattern = re.compile(r'(\.package\(\s*(?:name:\s*"[^"]*",\s*)?url:\s*"[^"]*' + re.escape(URL) + r'[^"]*",\s*)'
                         r'(exact:\s*"[^"]*"|from:\s*"[^"]*"|\.upToNextMinor\(from:\s*"[^"]*"\)|\.exact\("[^"]*"\))')

    def requirement(old: str) -> str:
        form = "minor" if old.startswith(".upToNextMinor") else "exact" if "exact" in old else "from"
        if pin is None or pin == form:
            return re.sub(r'"[^"]*"', f'"{version}"', old)
        return SWIFT_FORMS[pin].format(v=version)

    new, count = pattern.subn(lambda m: m.group(1) + requirement(m.group(2)), text)
    return new, count > 0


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


def show(repo: Path, commit: str, name: str) -> str:
    return subprocess.run(["git", "-C", str(repo), "show", f"{commit}:{name}"], check=True, capture_output=True,
                          text=True).stdout


def xcodegen_lockfiles(repo: Path, commit: str, project: str, tracked: set[str]) -> list[str]:
    """The lockfiles of the project a project.yml generates: `<name>.xcodeproj` or `<name>.xcworkspace` beside it.
    A sibling plain Xcode project's lockfile is never touched (bug-ubi)."""
    match = re.search(r"^name:\s*['\"]?([^'\"\n#]+?)['\"]?\s*(#.*)?$", show(repo, commit, project), re.M)
    if not match:
        return []
    folder = str(Path(project).parent)
    prefix = "" if folder == "." else folder + "/"
    name = match.group(1).strip()
    candidates = [f"{prefix}{name}.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved",
                  f"{prefix}{name}.xcworkspace/xcshareddata/swiftpm/Package.resolved"]
    return [c for c in candidates if c in tracked]


def plan(repo: Path, commit: str, version: str, revision: str,
         pin: str | None) -> tuple[dict[str, str], list[str], bool]:
    """New contents of each pin and hand-edited lockfile at `commit` the bump changes, by path in the repo, the
    tracked lockfiles `swift package resolve` rewrites beside each changed Package.swift, and whether any BugKit
    requirement was recognised."""
    tracked = set(git(repo, "ls-tree", "-r", "--name-only", commit).splitlines())
    changes: dict[str, str] = {}
    resolved_by_swift: list[str] = []
    found = False
    for name in sorted(tracked):
        base = Path(name).name
        if base not in ("project.yml", "Package.swift"):
            continue
        text = show(repo, commit, name)
        if URL not in text:
            continue
        new, matched = bump_yaml(text, version, pin) if base == "project.yml" else \
            bump_package_swift(text, version, pin)
        found = found or matched
        if new == text:
            continue
        changes[name] = new
        if base == "project.yml":
            for lockfile in xcodegen_lockfiles(repo, commit, name, tracked):
                old = show(repo, commit, lockfile)
                if URL in old:
                    changes[lockfile] = bump_resolved(old, version, revision)
        else:
            beside = str(Path(name).with_name("Package.resolved"))
            if beside in tracked:
                resolved_by_swift.append(beside)
    return changes, resolved_by_swift, found


def resolved_version(path: Path) -> str | None:
    try:
        pins = json.loads(path.read_text()).get("pins", [])
    except (OSError, ValueError):
        return None
    return next((p.get("state", {}).get("version") for p in pins if URL in str(p.get("location", ""))), None)


def apply(repo: Path, name: str, commit: str, version: str, changes: dict[str, str],
          resolved_by_swift: list[str]) -> bool:
    branch = f"bugkit-{version}"
    if subprocess.run(["git", "-C", str(repo), "rev-parse", "--verify", "--quiet", f"refs/heads/{branch}"],
                      capture_output=True).returncode == 0:
        print(f"   skipped {name}: branch {branch} already exists in {repo}")
        return False
    # Absolute, so git (run in the app) and this script (run here) mean the same folder (bug-9s1).
    parent = Path(os.environ["BUG_KIT_BUMP_DIR"]).expanduser().resolve() if os.environ.get("BUG_KIT_BUMP_DIR") \
        else Path(tempfile.mkdtemp(prefix=f"bugkit-{version}-"))
    tree = parent / name
    git(repo, "worktree", "add", "-q", "--no-track", "-b", branch, str(tree), commit)
    for path, text in changes.items():
        (tree / path).write_text(text)
    staged = list(changes)
    for lockfile in resolved_by_swift:
        folder = (tree / lockfile).parent
        # A plain resolve of the edited manifest: the named form (`resolve bug-kit --version`) fails in a fresh worktree,
        # which has resolved nothing yet (bug-3tv). Checked below: a range could resolve to a newer patch (bug-rvk).
        subprocess.run(["swift", "package", "resolve"], cwd=folder, check=True, capture_output=True, text=True)
        got = resolved_version(tree / lockfile)
        if got != version:
            print(f"   failed {name}: {lockfile} resolved BugKit to {got}, not {version}; nothing committed in {tree}")
            return False
        staged.append(lockfile)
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
    only = set(args.only.split(",")) if args.only is not None else None
    if only is not None and "" in only:
        parser.error("--only names an empty app (bug-iv5)")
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
            # A preview writes nothing, not even a fetch: it reads origin as last fetched (bug-0ok).
            if args.apply:
                git(repo, "fetch", "-q", "origin")
            ref = default_branch(repo)
            # One commit for the plan and the worktree, so a fetch meanwhile cannot mix two trees (bug-n78).
            commit = git(repo, "rev-parse", "--verify", f"{ref}^{{commit}}")
            at = f"{ref} at {commit[:8]}" + ("" if args.apply else ", as last fetched")
            changes, resolved_by_swift, found = plan(repo, commit, args.version, revision, args.pin)
            if not changes and found:
                print(f"== {app['name']}: {at} is already on {args.version}")
                continue
            if not changes:
                print(f"== {app['name']}: no BugKit pin found to move in {at} (the pin is in a form or file this does"
                      " not edit)")
                failed = True
                continue
            listed = sorted(changes) + [f"{p} (swift package resolve)" for p in resolved_by_swift]
            print(f"== {app['name']}: {at}: " + ", ".join(listed))
            if args.apply and not apply(repo, app["name"], commit, args.version, changes, resolved_by_swift):
                failed = True
        except (subprocess.CalledProcessError, OSError) as error:
            detail = getattr(error, "stderr", None) or str(error)
            print(f"   failed {app['name']}: {str(detail).strip()}")
            failed = True
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
