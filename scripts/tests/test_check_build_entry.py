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
MENU_BAR = "import BugKit\nstruct MenuBarMenu: View {\n  var body: some View { BugKitBuildMenuItem(updater) }\n}\n"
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
    ("Mac/MenuBar.swift", "BugKitBuildMenuItem(updater)", "Button(t) { NSApp.orderFrontStandardAboutPanel(nil) }", 3,
     "macOS's own About panel"),
    ("Mac/MenuBar.swift", "BugKitBuildMenuItem(updater)", 'Button("Restart to Update…") { updater.pressMenu() }', 3,
     "old BugKit name: updater.pressMenu"),
    ("Mac/MenuBar.swift", "BugKitBuildMenuItem(updater)", "Button(t) { macUpdater?.pressMenu() }", 3,
     "old BugKit name: updater.pressMenu"),
    ("iOS/Settings.swift", "BugKitBuildLink(build)", 'SettingsButtonRow(title: "Updates") {}', 5, "own item: Updates"),
    ("iOS/Settings.swift", "BugKitBuildLink(build)", 'NavigationLink { Page() } label: { Text("About") }', 5,
     "own item: About"),
    ("iOS/Settings.swift", "BugKitBuildLink(build)", 'Button("Version \\(version)") { copy() }', 5,
     "build row made by hand: Version"),
])
def test_names_the_place(tmp_path, name, old, new, line, says):
    assert old in GOOD[name]
    code, out = run(checkout(tmp_path / "demo", {**GOOD, name: GOOD[name].replace(old, new, 1)}))
    where = "iOS/DemoApp.swift" if says.startswith("no Build") else name
    assert code == 1 and f"   {where}:{line}: {says}" in out, out


@pytest.mark.parametrize("path, text", [
    ("iOS/Settings.swift", 'Notification.Name("updates"); SecureField("GitHub", text: $t); Text("updates")'),
    ("iOS/Settings.swift", 'Button("Build") { start() }; Picker("Branch", selection: $b) {}'),
    ("iOS/Settings.swift", 'Section("About") {}; Section { Licences() } header: { Text("About") }'),
    ("iOS/Settings.swift", "Text(row.menuTitle)"),  # the app's own type, in a file without BugKit
    ("Demo Watch App/Settings.swift", "import BugKit\nBugKitAboutLink(); BugKitAboutView()"),
])
def test_leaves_alone(tmp_path, path, text):
    code, out = run(checkout(tmp_path / "demo", {**GOOD, path: GOOD.get(path, "") + text + "\n"}))
    assert code == 0 and "one Build entry" in out, out


@pytest.mark.parametrize("text, says", [
    ("@main @MainActor\nstruct Demo: App {}\n", "App.swift:1: no Build entry: iPhone and iPad"),
    ("@main\nclass AppDelegate: UIResponder, UIApplicationDelegate {}\n",
     "App.swift:1: no Build entry: iPhone and iPad"),
    ("@main\nfinal class AppDelegate: NSObject, NSApplicationDelegate {}\n", "App.swift:1: no Build entry: Mac"),
    ("struct Settings: View {}\n", "no app entry point found"),
    (None, "no Swift file found"),
])
def test_an_app_without_an_entry_fails(tmp_path, text, says):
    code, out = run(checkout(tmp_path / "demo", {"App.swift": text} if text else {"README.md": "x"}))
    assert code == 1 and f"   {says}" in out and ": one Build entry" not in out, out


def test_the_old_audio_debugger_checkout_is_read_whole(tmp_path):
    repo = checkout(tmp_path / "audio-debugger", {**GOOD, "Sources/Old.swift": "BugKitUpdatesLink()\n"})
    code, out = run(repo)
    assert code == 1 and "Sources/Old.swift:1: old BugKit name: BugKitUpdatesLink" in out, out


def test_a_catalyst_app_needs_its_mac_entry_too(tmp_path):
    phone = {n: t for n, t in GOOD.items() if n.startswith("iOS")}
    code, out = run(checkout(tmp_path / "demo", {**phone, "project.yml": "    SUPPORTS_MACCATALYST: YES\n"}))
    assert code == 1 and "no Build entry: Mac" in out and "macOS's own About stays" in out, out


def test_a_catalyst_app_with_mac_names_needs_its_iphone_entry_too(tmp_path):
    app = MAC_APP.replace("import AppKit\n", "")
    app = app.replace('    MenuBarExtra { MenuBarMenu() } label: { Text("Demo") }\n', "")
    app = app.replace("Window(", "WindowGroup(")
    code, out = run(checkout(tmp_path / "demo", {"App.swift": app, "project.yml": "    SUPPORTS_MACCATALYST: YES\n"}))
    assert code == 1 and "App.swift:2: no Build entry: iPhone and iPad" in out and "1 to fix" in out, out


@pytest.mark.parametrize("scene", [
    'Window("Demo", id: "main") { Home() }.commands { DemoCommands() }',
    "WindowGroup { Home() }.commands { CommandGroup(replacing: .appInfo) { BugKitBuildMenuItem(updater) } }",
])
def test_a_mac_app_that_imports_only_swiftui_is_a_mac_app(tmp_path, scene):
    app = f"import SwiftUI\n@main\nstruct Demo: App {{\n  var body: some Scene {{ {scene} }}\n}}\n"
    commands = "CommandGroup(replacing: .appInfo) { BugKitBuildMenuItem(updater) }\n" if "DemoCommands" in scene else ""
    code, out = run(checkout(tmp_path / "demo", {"App.swift": app, "Commands.swift": commands}))
    assert code == 0 and "one Build entry" in out, out


def test_an_appkit_app_may_have_it_in_two_menus(tmp_path):
    files = {"main.swift": "import AppKit\nNSApplication.shared.run()\n",
             "Menus.swift": "appMenu.addItem(updater.buildMenuItem())\nstatusMenu.addItem(updater.buildMenuItem())\n"}
    code, out = run(checkout(tmp_path / "demo", files))
    assert code == 0 and "one Build entry" in out, out
    code, out = run(checkout(tmp_path / "demo", {"More.swift": "dockMenu.addItem(updater.buildMenuItem())\n"}))
    assert code == 1 and "More.swift:1: second Build entry: Mac: the first is Menus.swift:1" in out, out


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
    note = f"note: new-app uses BugKit and is not in {config}"
    assert note in out and "part-only" not in out
    assert "3 of 5 apps" in out

    code, out = run("--all", "--repo", f"no-repository={gits / 'demo'}", BUG_KIT_CONFIG=str(config))
    assert code == 1 and "4 of 5 apps" in out, out

    checkout(gits / "private-mic", {"Sources/AudioDebugger/Mac/Debugger.swift": MAC_APP})
    code, out = run("--all", "--repo", f"no-repository={gits / 'demo'}", BUG_KIT_CONFIG=str(config))
    assert code == 0 and "5 of 5 apps" in out and note in out, out

    checkout(gits / "hand-control", {"Sources/Settings.swift": "BugKitAboutLink()\n"})
    _, out = run("--all", BUG_KIT_CONFIG=str(config))
    assert "== hand-control" in out and "Sources/Settings.swift:1: old BugKit name" in out, out
