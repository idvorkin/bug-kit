"""check-build-entry against throwaway app checkouts: what it names, with file and line, and what it leaves alone."""

import json
import os
from pathlib import Path
import subprocess

import pytest

SCRIPT = Path(__file__).resolve().parents[1] / "check-build-entry"

PHONE_APP = """import BugKit
import SwiftUI
@main
struct DemoApp: App {
  var body: some Scene { WindowGroup { Home().bugKitUpdates(
    build, asksOnOpen: true) } }
}
"""
PHONE_SETTINGS = """struct Settings: View {
  // BugKitAboutLink() stood here, and Button("About") too.
  var body: some View {
    List {
      BugKitBuildLink(build)
      WhatsNewRow(feed: feed, logger: log) { open() }  /* Label("What's new") */
      Text("https://example.com").accessibilityLabel("Site")
      Label("About Garden", systemImage: "leaf")
    }
  }
}
#Preview {
  List { Button("About") {}; BugKitBuildLink(sample) }
}
"""
MAC_APP = """import AppKit
import BugKit
@main
struct DemoMacApp: App {
  var body: some Scene {
    Window("Demo", id: "main") { Home().bugKitMacUpdates(updater) }
      .commands { CommandGroup(replacing: .appInfo) { BugKitBuildMenuItem(updater) } }
    MenuBarExtra { MenuBarMenu() } label: { Text("Demo") }
  }
}
"""
MENU_BAR = "struct MenuBarMenu: View {\n  var body: some View { BugKitBuildMenuItem(updater) }\n}\n"
GOOD = {"iOS/DemoApp.swift": PHONE_APP, "iOS/Settings.swift": PHONE_SETTINGS, "Mac/DemoMacApp.swift": MAC_APP,
        "Mac/MenuBar.swift": MENU_BAR, "Tests/DemoTests.swift": 'let title = Text("About")\n'}


def git(repo, *args):
    subprocess.run(["git", "-C", str(repo), "-c", "user.name=t", "-c", "user.email=t@example.com", *args], check=True,
                   capture_output=True)


def checkout(repo, files):
    repo.mkdir(parents=True, exist_ok=True)
    if not (repo / ".git").exists():
        git(repo, "init", "-q", "-b", "main")
    for name, text in files.items():
        (repo / name).parent.mkdir(parents=True, exist_ok=True)
        (repo / name).write_text(text)
    git(repo, "add", "-A")
    git(repo, "commit", "-q", "-m", "x")
    return repo


def run(*args, **env):
    done = subprocess.run([str(SCRIPT), *map(str, args)], capture_output=True, text=True, env={**os.environ, **env})
    assert "Traceback" not in done.stderr, done.stderr
    return done.returncode, done.stdout


def test_one_entry_per_platform_passes(tmp_path):
    code, out = run(checkout(tmp_path / "demo", GOOD))
    assert code == 0 and "one Build entry" in out, out


@pytest.mark.parametrize("name, old, new, line, says", [
    ("iOS/Settings.swift", "BugKitBuildLink(build)", "BugKitBuildLink(build); BugKitAboutLink()", 5,
     "old BugKit name: BugKitAboutLink"),
    ("iOS/DemoApp.swift", "build, asksOnOpen: true", "logger: log", 5, "old BugKit name: .bugKitUpdates"),
    ("iOS/Settings.swift", "List { Button", "BugKitUpdatesView(cockpit: nil); List { Button", 13,
     "old BugKit name: BugKitUpdatesView"),  # a preview stops compiling too once the name is gone
    ("iOS/Settings.swift", 'Label("About Garden"', 'Label(\n"What’s New…"', 8, "own item: What’s New…"),
    ("iOS/Settings.swift", 'Label("About Garden", systemImage: "leaf")',
     'LabeledContent("Version", value: v)\nLabeledContent("Commit", value: c)', 8,
     "build row made by hand: Version; Commit"),
    ("iOS/Settings.swift", "BugKitBuildLink(build)", "BugKitBuildLink(build)\nBugKitBuildLink(build)", 6,
     "second Build entry: iPhone and iPad: the first is iOS/Settings.swift:5"),
    ("iOS/Settings.swift", "BugKitBuildLink(build)", "", 3, "no Build entry: iPhone and iPad"),
    ("Mac/DemoMacApp.swift", "replacing: .appInfo", "after: .appInfo", 7, "macOS's own About stays in the app menu"),
    ("Mac/MenuBar.swift", "BugKitBuildMenuItem(updater)", "Button(t) { NSApp.orderFrontStandardAboutPanel(nil) }", 2,
     "macOS's own About panel"),
    ("Mac/MenuBar.swift", "BugKitBuildMenuItem(updater)", 'Button("Restart to Update…") { updater.pressMenu() }', 2,
     "old BugKit name: updater.pressMenu"),
])
def test_names_the_place(tmp_path, name, old, new, line, says):
    assert old in GOOD[name]
    code, out = run(checkout(tmp_path / "demo", {**GOOD, name: GOOD[name].replace(old, new, 1)}))
    where = "iOS/DemoApp.swift" if says.startswith("no Build") else name
    assert code == 1 and f"   {where}:{line}: {says}" in out, out


def test_a_catalyst_app_needs_its_mac_entry_too(tmp_path):
    phone = {n: t for n, t in GOOD.items() if n.startswith("iOS")}
    code, out = run(checkout(tmp_path / "demo", {**phone, "project.yml": "    SUPPORTS_MACCATALYST: YES\n"}))
    assert code == 1 and "no Build entry: Mac" in out and "macOS's own About stays" in out, out


def test_all_reads_origins_main_and_finds_what_the_list_misses(tmp_path):
    gits = tmp_path / "gits"
    origin = checkout(tmp_path / "origin/demo", {"iOS/DemoApp.swift": PHONE_APP})
    gits.mkdir()
    git(gits, "clone", "-q", str(origin), "demo")
    checkout(origin, GOOD)  # merged after the last fetch
    (gits / "demo/iOS/Settings.swift").write_text('Button("About") {}\n')  # work in progress in the checkout
    bad_mac = MAC_APP.replace("BugKitBuildMenuItem(updater)", "BugKitAboutLink()")
    checkout(gits / "private-mic", {**{n.replace("Mac/", "Sources/LogicalMicApp/"): t for n, t in GOOD.items()
                                       if n.startswith("Mac")}, "Sources/AudioDebugger/Mac/Debugger.swift": bad_mac})
    checkout(gits / "audio-debugger", {"Sources/Old.swift": "import BugKit\nBugKitUpdatesLink()\n"})
    checkout(gits / "hand-control", {"Sources/App.swift": "import AppKit\n@main\nstruct Hand: App {}\n"})
    checkout(gits / "new-app", {"App.swift": "import BugKit\n"})
    checkout(gits / "part-only", {"App.swift": "import BugKitPrivateBrowsing\n"})
    apps = [{"name": n, "repo": str(gits / n)} for n in ("demo", "private-mic", "audio-debugger", "hand-control")]
    config = tmp_path / "apps.json"
    config.write_text(json.dumps({"apps": [*apps, {"name": "no-repository"}]}))

    code, out = run("--all", BUG_KIT_CONFIG=str(config))

    assert code == 1
    parts = {p.split(":")[0]: p for p in out.split("== ")[1:]}
    assert "one Build entry" in parts["demo"]
    assert "one Build entry" in parts["private-mic"]
    assert "Sources/AudioDebugger/Mac/Debugger.swift:7: old BugKit name: BugKitAboutLink" in parts["audio-debugger"]
    assert "known exception: it shows no build at all" in parts["hand-control"]
    assert "not read: the app list names no repository" in parts["no-repository"]
    assert "is not in" in parts["new-app"] and "part-only" not in parts
    assert "3 of 5 apps" in out

    code, out = run("--all", "--repo", f"no-repository={gits / 'demo'}", BUG_KIT_CONFIG=str(config))
    assert "4 of 5 apps" in out, out

    checkout(gits / "hand-control", {"Sources/Settings.swift": "BugKitAboutLink()\n"})
    _, out = run("--all", BUG_KIT_CONFIG=str(config))
    assert "== hand-control" in out and "Sources/Settings.swift:1: old BugKit name" in out, out
