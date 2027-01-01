"""Host tests for bug-listener's pure parts: uv run --with typer --with pytest pytest listener/"""

import errno
import importlib.machinery
import importlib.util
import json
import re
import uuid
from pathlib import Path

import pytest

HERE = Path(__file__).parent
loader = importlib.machinery.SourceFileLoader("bug_listener", str(HERE / "bug-listener"))
spec = importlib.util.spec_from_loader("bug_listener", loader)
bl = importlib.util.module_from_spec(spec)
loader.exec_module(bl)
REAL_FILER = bl.Filer


def cloud_fixture(tmp_path):
    inbox = tmp_path / "cloud"
    identity = str(uuid.uuid4()).upper()
    folder = inbox / identity
    documents = folder / "Documents"
    evidence = documents / "bugs" / "sample" / "screen.png"
    evidence.parent.mkdir(parents=True)
    evidence.write_bytes(b"synthetic screen")
    rec = {"id": identity, "bundle": "local.fixture", "app": "fixture", "note": "fixture note",
           "reported_at": "2026-10-11T00:00:00Z", "folder": "bugs/sample", "files": [],
           "screenshot": "bugs/sample/screen.png", "device": "synthetic"}
    (folder / "report.json").write_text(json.dumps(rec))
    (folder / "files.json").write_text(json.dumps({rec["screenshot"]: len(b"synthetic screen")}))
    a = {"name": "fixture", "bundle": "local.fixture", "tracker": {"kind": "none"}}
    cloud = {"app": "/synthetic/BugKitCloudReader.app", "container": "iCloud.com.example.BugKitReports",
             "inbox": str(inbox), "environment": "Development"}
    cfg = {"apps": [a], "poll_seconds": 300, "cloudkit": cloud}
    return cfg, rec, evidence


def synced(*events):
    output = "\n".join(json.dumps(e) for e in (*events, {"event": "cloudkit_sync", "ok": True, "downloaded": 0}))
    return lambda *args, **kwargs: (0, output, "")


class CloudFakeFiler:
    def __init__(self):
        self.calls = []

    def check(self, a, rec):
        return None

    def file(self, a, rec, key, dev, local):
        self.calls.append((key, local))
        return "filed", "synthetic-ref"


def cloud_summary():
    return {"reachable": 0, "new": 0, "filed": 0, "would_file": 0, "errors": 0, "skipped": 0}


@pytest.fixture
def mac_fixture(listener_state, tmp_path_factory, monkeypatch):
    root = tmp_path_factory.mktemp("mac-app-store")
    a = {"name": "fixture", "bundle": "local.fixture", "tracker": {"kind": "none"},
         "mac_dir": str(root), "log_dir": "Documents/logs", "crash_dir": "Documents/crashes"}
    cfg = {"apps": [a], "poll_seconds": 60}
    filer = CloudFakeFiler()
    monkeypatch.setattr(bl, "Filer", lambda: filer)
    monkeypatch.setattr(bl, "list_devices", lambda: [])  # no paired iPhone or iPad
    return cfg, root, filer


def write_mac_report(root, identity=None, **changes):
    rec = {"id": identity or str(uuid.uuid4()).upper(), "bundle": "local.fixture", "app": "fixture",
           "note": "fixture note", "reported_at": "2026-10-11T00:00:00Z", "folder": "bugs/sample",
           "files": ["bugs/sample/extra.txt"], "screenshot": "bugs/sample/screen.png", "log": "logs/session.jsonl"}
    rec.update(changes)
    (root / "bugs/sample").mkdir(parents=True, exist_ok=True)
    (root / "logs").mkdir(exist_ok=True)
    (root / "bugs/sample/screen.png").write_bytes(b"synthetic screen")
    (root / "bugs/sample/extra.txt").write_text("synthetic evidence")
    (root / "logs/session.jsonl").write_text('{"type":"session_start","started":"2026-10-10T00:00:00Z"}\n')
    with (root / "bugs.jsonl").open("a") as f:
        f.write(json.dumps(rec) + "\n")
    return rec


def test_local_mac_baselines_then_delivers_new_reports_once(mac_fixture, listener_state):
    cfg, root, filer = mac_fixture
    old = write_mac_report(root)
    assert bl.poll(cfg, False)["baselined"] == 1
    rec = write_mac_report(root)
    with (root / "bugs.jsonl").open("a") as f:
        f.write(json.dumps(rec) + "\n")
    result = bl.poll(cfg, False)
    assert result["reachable"] == 1 and result["devices"] == 0 and result["errors"] == 0
    assert [key for key, _ in filer.calls] == [rec["id"]]
    item = json.loads(bl.INBOX.read_text())
    assert item["device"] == "mac" and item["key"] == rec["id"]
    snapshot = Path(item["dir"])
    assert (snapshot / rec["screenshot"]).read_bytes() == b"synthetic screen"
    assert (snapshot / rec["files"][0]).read_text() == "synthetic evidence"
    assert (root / rec["screenshot"]).read_bytes() == b"synthetic screen"
    assert bl.poll(cfg, False)["filed"] == 0
    assert len(filer.calls) == 1
    assert bl.read_status()["mac_stores"] == [{"app": "fixture", "reachable": True}]
    assert old["id"] not in [key for key, _ in filer.calls]


def test_local_mac_missing_evidence_retries_without_losing_report(mac_fixture):
    cfg, root, filer = mac_fixture
    rec = write_mac_report(root)
    (root / rec["log"]).unlink()
    result = bl.poll(cfg, True)
    assert result["errors"] == 1 and not filer.calls
    entry = bl.load_seen()["local.fixture|local-mac"]
    assert entry["pending"][rec["id"]]["reason"] == "evidence"
    (root / rec["log"]).write_text("restored session\n")
    assert bl.poll(cfg, False)["filed"] == 1
    assert len(filer.calls) == 1 and not bl.load_seen()["local.fixture|local-mac"]["pending"]


def test_local_mac_crashes_without_index_and_renamed_files_dedupe(mac_fixture):
    cfg, root, filer = mac_fixture
    crashes = root / "crashes"
    crashes.mkdir()
    crash = crashes / "signal-1791590460.txt"
    crash.write_text("signal 11\nframe 0\n")
    first = bl.poll(cfg, True)
    assert first["crashes"] == 1 and first["filed"] == 1 and first["errors"] == 0
    crash.rename(crashes / "signal-1791590460.reported.txt")
    assert bl.poll(cfg, False)["crashes"] == 0
    assert len(filer.calls) == 1 and len(bl.INBOX.read_text().splitlines()) == 1
    assert (crashes / "signal-1791590460.reported.txt").exists()


def test_local_mac_and_cloud_share_report_receipts(mac_fixture, listener_state):
    cfg, root, filer = mac_fixture
    rec = write_mac_report(root)
    assert bl.poll(cfg, True)["filed"] == 1
    cloud_cfg, cloud_rec, _ = cloud_fixture(listener_state)
    cloud_folder = Path(cloud_cfg["cloudkit"]["inbox"]) / cloud_rec["id"]
    cloud_folder.rename(cloud_folder.with_name(rec["id"]))
    cloud_folder = cloud_folder.with_name(rec["id"])
    cloud_rec["id"] = rec["id"]
    (cloud_folder / "report.json").write_text(json.dumps(cloud_rec))
    bl.poll_cloud_reports(cloud_cfg, bl.load_seen(), filer, cloud_summary(), False)
    assert len(filer.calls) == 1 and len(bl.INBOX.read_text().splitlines()) == 1


def test_cloud_receipt_prevents_local_mac_backfill_duplicate(mac_fixture, listener_state):
    cfg, root, filer = mac_fixture
    cloud_cfg, rec, _ = cloud_fixture(listener_state)
    bl.poll_cloud_reports(cloud_cfg, {}, filer, cloud_summary(), False)
    write_mac_report(root, identity=rec["id"])
    result = bl.poll(cfg, True)
    assert result["skipped"] == 1 and result["filed"] == 0
    assert len(filer.calls) == 1 and len(bl.INBOX.read_text().splitlines()) == 1


def test_local_mac_delivery_survives_broken_device_discovery(mac_fixture, monkeypatch):
    cfg, root, filer = mac_fixture
    write_mac_report(root)
    cfg["apps"].append({"name": "remote", "bundle": "local.remote", "tracker": {"kind": "none"}})
    def broken_devices():
        raise RuntimeError("simulated device discovery failure")
    monkeypatch.setattr(bl, "list_devices", broken_devices)
    result = bl.poll(cfg, True)
    assert result["filed"] == 1 and result["errors"] == 1 and len(filer.calls) == 1
    assert len(bl.INBOX.read_text().splitlines()) == 1


def test_local_mac_retries_inbox_append_without_refiling(mac_fixture):
    cfg, root, filer = mac_fixture
    rec = write_mac_report(root)
    bl.INBOX.mkdir()  # a directory cannot be opened as an append-only inbox file
    assert bl.poll(cfg, True)["errors"] == 1
    assert len(filer.calls) == 1
    assert bl.load_seen()["_deliveries"]["local.fixture:" + rec["id"]]["inbox"] is False
    bl.INBOX.rmdir()
    assert bl.poll(cfg, False)["errors"] == 0
    assert len(filer.calls) == 1 and json.loads(bl.INBOX.read_text())["key"] == rec["id"]


def test_local_mac_doctor_checks_store_root(mac_fixture, listener_state):
    cfg, root, _ = mac_fixture
    config = listener_state / "apps.json"
    config.write_text(json.dumps(cfg))
    checks = {c["check"]: c for c in bl.doctor_checks(config)["checks"]}
    assert checks["mac_store:fixture"]["state"] == "ok"
    root.rmdir()
    checks = {c["check"]: c for c in bl.doctor_checks(config)["checks"]}
    assert checks["mac_store:fixture"]["state"] == "warning"


def test_local_mac_honours_report_marked_filed_by_app(mac_fixture):
    cfg, root, filer = mac_fixture
    marked = write_mac_report(root)
    (root / "bugs/sample/report.json").write_text(json.dumps({**marked, "beads": "mmn-abc"}))
    other = write_mac_report(root, folder="bugs/other", files=[], screenshot=None)
    (root / "bugs/other").mkdir()
    result = bl.poll(cfg, True)  # backfill: only the unmarked report is filed
    assert result["skipped"] == 1 and result["filed"] == 1 and result["errors"] == 0
    assert [key for key, _ in filer.calls] == [other["id"]]
    assert [json.loads(line)["key"] for line in bl.INBOX.read_text().splitlines()] == [other["id"]]
    assert bl.load_seen()["_deliveries"]["local.fixture:" + marked["id"]]["ref"] == "mmn-abc"
    assert bl.poll(cfg, False)["filed"] == 0 and len(filer.calls) == 1


def test_local_mac_baseline_records_app_filed_receipt_for_other_lanes(mac_fixture, listener_state):
    cfg, root, filer = mac_fixture
    cloud_cfg, cloud_rec, _ = cloud_fixture(listener_state)
    marked = write_mac_report(root, identity=cloud_rec["id"])
    (root / "bugs/sample/report.json").write_text(json.dumps({**marked, "beads": "mmn-abc"}))
    assert bl.poll(cfg, False)["baselined"] == 1  # first contact, no backfill
    assert bl.load_seen()["_deliveries"]["local.fixture:" + marked["id"]]["ref"] == "mmn-abc"
    summary = cloud_summary()
    bl.poll_cloud_reports(cloud_cfg, bl.load_seen(), filer, summary, False)
    assert summary["skipped"] == 1 and not filer.calls and not bl.INBOX.exists()


def test_first_poll_app_filed_mac_report_is_not_refiled_from_cloudkit(mac_fixture, listener_state, monkeypatch):
    cfg, root, filer = mac_fixture
    cloud_cfg, cloud_rec, _ = cloud_fixture(listener_state)
    marked = write_mac_report(root, identity=cloud_rec["id"])
    (root / "bugs/sample/report.json").write_text(json.dumps({**marked, "beads": "mmn-abc"}))
    cfg["cloudkit"] = cloud_cfg["cloudkit"]
    monkeypatch.setattr(bl, "sync_cloudkit", lambda cfg, summary, health: None)
    result = bl.poll(cfg, False)  # one poll sees both copies; the CloudKit inbox has no baseline
    assert result["filed"] == 0 and result["skipped"] == 1
    assert not filer.calls and not bl.INBOX.exists()


def test_mac_dir_app_still_polls_paired_devices(mac_fixture, monkeypatch):
    cfg, root, filer = mac_fixture
    write_mac_report(root)
    ipad = {"id": "ipad-id", "dir": "ipad", "type": "iPad", "model": "tablet"}
    ipad_rec = {"id": "IPAD-1", "note": "from the iPad"}
    monkeypatch.setattr(bl, "list_devices", lambda: [ipad])
    monkeypatch.setattr(bl, "probe", lambda dev: {"locked": False})
    real_copy = bl.copy

    def copy(dev, a, source, dest, locked, **kwargs):
        if dev.get("type") == "Mac":
            return real_copy(dev, a, source, dest, locked, **kwargs)
        if source == "Documents/bugs.jsonl":
            dest.parent.mkdir(parents=True, exist_ok=True)
            dest.write_text(json.dumps(ipad_rec) + "\n")
        return True
    monkeypatch.setattr(bl, "copy", copy)
    result = bl.poll(cfg, True)
    assert result["filed"] == 2 and result["errors"] == 0 and result["reachable"] == 2
    assert sorted(json.loads(line)["device"] for line in bl.INBOX.read_text().splitlines()) == ["ipad", "mac"]


@pytest.mark.parametrize("files", [None, ["elsewhere/missing.txt"]])
def test_local_mac_copies_folder_and_log_like_a_device(mac_fixture, files):
    cfg, root, filer = mac_fixture
    rec = write_mac_report(root, files=files)
    result = bl.poll(cfg, True)
    assert result["filed"] == 1 and result["errors"] == 0
    snapshot = Path(json.loads(bl.INBOX.read_text())["dir"])
    assert (snapshot / rec["screenshot"]).read_bytes() == b"synthetic screen"
    assert not (snapshot / "elsewhere").exists()


@pytest.mark.parametrize("escape", ["traversal", "symlink"])
def test_local_mac_rejects_evidence_that_escapes_store(mac_fixture, listener_state, escape):
    cfg, root, filer = mac_fixture
    rec = write_mac_report(root, **({"folder": "../outside"} if escape == "traversal" else {}))
    if escape == "symlink":
        (root / "bugs/sample/escape").symlink_to(listener_state, target_is_directory=True)
    result = bl.poll(cfg, True)
    assert result["errors"] == 1 and not filer.calls and not bl.INBOX.exists()
    assert not (listener_state / "fixture/outside").exists()
    assert rec["id"] in bl.load_seen()["local.fixture|local-mac"]["pending"]


def test_local_mac_dry_run_leaves_delivery_state_untouched(mac_fixture, monkeypatch):
    cfg, root, filer = mac_fixture
    write_mac_report(root)
    monkeypatch.setattr(bl, "DRY", True)
    monkeypatch.setattr(filer, "file", lambda *args: ("would_file", "fixture"))
    result = bl.poll(cfg, True)
    assert result["would_file"] == 1
    assert not bl.SEEN.exists() and not bl.INBOX.exists() and not (bl.STATE / "status.json").exists()


def test_local_mac_config_rejects_relative_and_overlapping_roots(listener_state):
    config = listener_state / "apps.json"
    a = {"name": "fixture", "bundle": "local.fixture"}
    for invalid in ["relative/path", "", str(listener_state), str(listener_state / "nested")]:
        config.write_text(json.dumps({"apps": [{**a, "mac_dir": invalid}]}))
        with pytest.raises(ValueError, match="mac_dir"):
            bl.load_config(config)


def test_cloud_reports_file_once_and_dedupe_later_device_delivery(listener_state):
    cfg, rec, evidence = cloud_fixture(listener_state)
    filer = CloudFakeFiler()
    seen = {}
    summary = cloud_summary()
    bl.poll_cloud_reports(cfg, seen, filer, summary, False)
    bl.poll_cloud_reports(cfg, seen, filer, summary, False)
    assert len(filer.calls) == 1
    assert (filer.calls[0][1] / rec["screenshot"]).read_bytes() == b"synthetic screen"
    # Actual cloud intake must count as delivery across the device lane, even for Beads/inbox trackers.
    entry = {"keys": []}
    assert bl.already_filed(filer, cfg["apps"][0], rec, {"dir": "phone"}, entry, "keys", seen, summary)
    assert entry["keys"] == [rec["id"]]
    assert len(filer.calls) == 1


def test_cloud_reports_dedupe_previous_device_delivery(listener_state):
    cfg, rec, _ = cloud_fixture(listener_state)
    filer = CloudFakeFiler()
    seen = {"_deliveries": {rec["bundle"] + ":" + rec["id"]: {"ref": "device-ref"}}}
    summary = cloud_summary()
    bl.poll_cloud_reports(cfg, seen, filer, summary, False)
    assert not filer.calls
    assert summary["skipped"] == 1


def test_cloud_missing_or_truncated_evidence_stays_pending_then_retries(listener_state):
    cfg, rec, evidence = cloud_fixture(listener_state)
    evidence.write_bytes(b"cut")
    filer, seen, summary = CloudFakeFiler(), {}, cloud_summary()
    bl.poll_cloud_reports(cfg, seen, filer, summary, False)
    entry = seen[rec["bundle"] + "|cloudkit"]
    assert entry["keys"] == [] and rec["id"] in entry["pending"]
    assert summary["errors"] == 1 and not filer.calls
    evidence.write_bytes(b"synthetic screen")
    bl.poll_cloud_reports(cfg, seen, filer, summary, False)
    assert len(filer.calls) == 1 and not entry["pending"]


def test_cloud_payload_path_escape_is_rejected(listener_state):
    cfg, rec, _ = cloud_fixture(listener_state)
    folder = Path(cfg["cloudkit"]["inbox"]) / rec["id"]
    rec["screenshot"] = "../outside.png"
    (folder / "report.json").write_text(json.dumps(rec))
    (folder / "files.json").write_text(json.dumps({rec["screenshot"]: 1}))
    (folder / "outside.png").write_bytes(b"x")
    filer, summary = CloudFakeFiler(), cloud_summary()
    bl.poll_cloud_reports(cfg, {}, filer, summary, False)
    assert not filer.calls and summary["errors"] == 1


def test_cloud_poll_delivers_with_no_paired_devices(listener_state, monkeypatch):
    cfg, _, _ = cloud_fixture(listener_state)
    monkeypatch.setattr(bl, "run", synced())
    monkeypatch.setattr(bl, "list_devices", lambda: [])
    monkeypatch.setattr(bl, "Filer", CloudFakeFiler)
    summary = bl.poll(cfg, False)
    assert summary["devices"] == 0 and summary["filed"] == 1 and summary["reachable"] == 1
    assert summary["errors"] == 0


def test_cloud_dry_run_retains_delivery_state(listener_state, monkeypatch):
    cfg, _, _ = cloud_fixture(listener_state)
    monkeypatch.setattr(bl, "DRY", True)
    bl.poll_cloud_reports(cfg, {}, bl.Filer(), cloud_summary(), False)
    assert not bl.SEEN.exists() and not bl.INBOX.exists()


def test_doctor_checks_reader_signing_without_contacting_cloudkit(listener_state, monkeypatch):
    cloud = listener_state / "cloudkit.json"
    cloud.write_text(json.dumps({"container": "iCloud.com.example.BugKitReports", "environment": "Production",
                                 "app": str(listener_state / "reader.app"), "inbox": str(listener_state / "downloads")}))
    config = listener_state / "apps.json"
    config.write_text(json.dumps({"apps": [{"name": "fixture", "bundle": "local.fixture"}],
                                  "cloudkit_config": str(cloud)}))
    calls = []
    monkeypatch.setattr(bl.shutil, "which", lambda _: None)
    monkeypatch.setattr(bl, "run", lambda cmd, **kwargs: (calls.append(cmd), (0, "", ""))[1])
    checks = {c["check"]: c["state"] for c in bl.doctor_checks(config)["checks"]}
    assert checks["cloudkit_signing"] == "ok" and checks["devicectl"] == "error"
    assert calls == [[str(listener_state / "reader.app/Contents/MacOS/BugKitCloudReader"), "--check-signing",
                      "--container", "iCloud.com.example.BugKitReports", "--environment", "Production"]]


@pytest.mark.parametrize("group, domain, identifier", [
    (None, "appDataContainer", "local.fixture"),
    ("group.local.fixture", "appGroupDataContainer", "group.local.fixture"),
])
def test_copy_uses_configured_container_domain(listener_state, monkeypatch, group, domain, identifier):
    calls = []
    destination = listener_state / "copied" / "bugs.jsonl"
    def fake_run(cmd, **kwargs):
        calls.append(cmd)
        destination.write_text('{"id":"fixture"}\n')
        return 0, "", ""
    monkeypatch.setattr(bl, "run", fake_run)
    a = {"name": "fixture", "bundle": "local.fixture"}
    if group:
        a["app_group"] = group
    assert bl.copy({"id": "fake-device", "dir": "fixture"}, a, "Documents/bugs.jsonl", destination, False)
    cmd = calls[0]
    assert cmd[cmd.index("--domain-type") + 1] == domain
    assert cmd[cmd.index("--domain-identifier") + 1] == identifier
    assert cmd[cmd.index("--source") + 1] == "Documents/bugs.jsonl"
    assert json.loads((listener_state / "listener.log").read_text())["domain"] == domain


@pytest.mark.parametrize("group", ["", "not-a-group", "group.bad/path", 7, None])
def test_config_rejects_invalid_app_group(tmp_path, group):
    config = tmp_path / "apps.json"
    config.write_text(json.dumps({"apps": [{"name": "fixture", "bundle": "local.fixture", "app_group": group}]}))
    with pytest.raises(ValueError, match="app_group"):
        bl.load_config(config)


def test_index_tolerates_broken_lines_and_keeps_u2028(tmp_path, monkeypatch):
    monkeypatch.setattr(bl, "STATE", tmp_path)
    monkeypatch.setattr(bl, "LOG", tmp_path / "listener.log")
    good = {"id": "A", "reported_at": "2026-10-10T00:00:00Z", "note": "line sep and \u0085 too"}
    old = {"reported_at": "2026-10-08T04:00:18Z", "note": "fine"}
    # An older app's note with a raw newline: two fragments, neither valid JSON.
    broken = '{"reported_at":"2026-10-09T00:00:00Z","note":"first half\nsecond half"}'
    index = tmp_path / "bugs.jsonl"
    index.write_text(json.dumps(good, ensure_ascii=False) + "\n" + broken + "\n" + json.dumps(old) + "\n\n")
    reports = bl.read_index(index, {"device": "d", "app": "a"})
    assert [k for k, _ in reports] == ["A", "2026-10-08T04:00:18Z"]
    assert reports[0][1]["note"] == good["note"]
    logged = [json.loads(l) for l in (tmp_path / "listener.log").read_text().splitlines()]
    assert [e["event"] for e in logged] == ["line_unreadable", "line_unreadable"]
    assert logged[0]["line"] == 2 and logged[1]["line"] == 3


def test_issue_body_names_the_screenshot_and_carries_both_markers(tmp_path):
    rec = {"id": "X1", "reported_at": "2026-10-10T00:00:00.000Z", "note": "a | b\nc", "screen": "home",
           "screenshot": "bugs/s/screen.png", "log": "logs/app-1.jsonl", "session_t_ms": 5, "context": {"k": 1}}
    dev = {"type": "iPhone", "model": "iPhone 17 Pro", "dir": "iphone-17-pro"}
    body = bl.issue_body(rec, "X1", dev, {"name": "app"}, tmp_path)
    assert "<!-- bug:2026-10-10T00:00:00.000Z -->" in body and "<!-- bug-id:X1 -->" in body
    assert f"| Screenshot | `{tmp_path}/bugs/s/screen.png` on the Mac |" in body and "![" not in body
    assert "| k | 1 |" in body


def test_titles_skip_blank_lines_and_bullets():
    assert bl.title_of({"note": "\n\n- the timer skipped"}) == "the timer skipped"
    assert bl.title_of({"note": "", "reported_at": "T"}) == "Report from the device, T"


def test_report_keys_fall_back_to_reported_at():
    assert bl.report_key({"id": "U"}, "x") == "U"
    assert bl.report_key({"reported_at": "T"}, "x") == "T"
    assert bl.report_key({}, "x").startswith("sha1:")


@pytest.fixture
def listener_state(tmp_path, monkeypatch):
    for name, value in {"STATE": tmp_path, "LOG": tmp_path / "listener.log",
                        "SEEN": tmp_path / "seen.json", "INBOX": tmp_path / "inbox.jsonl", "DRY": False,
                        "MAC_CRASHES": tmp_path / "DiagnosticReports"}.items():
        monkeypatch.setattr(bl, name, value)
    monkeypatch.setattr(bl, "notify", lambda *args: None)
    return tmp_path


@pytest.mark.parametrize("existing", [
    "<!-- bug:T -->\n<!-- bug-id:A -->",
    "<!-- bug:T -->\n<!-- bug-id:A -->\nThe same problem occurs after opening the settings screen",
])
def test_distinct_ids_are_not_deduped_by_timestamp_or_note(listener_state, monkeypatch, existing):
    monkeypatch.setattr(bl, "run", lambda *args, **kwargs: (0, json.dumps([{"body": existing}]), ""))
    rec = {"id": "B", "reported_at": "T", "note": "The same problem occurs after opening the settings screen"}
    assert bl.Filer().check({"tracker": {"kind": "github", "repo": "owner/app"}}, rec) is None


@pytest.mark.parametrize("body", ["<!-- bug:T -->", "<!-- bug:T -->\n<!-- bug-id:A -->"])
def test_existing_legacy_and_uuid_markers_are_respected(listener_state, monkeypatch, body):
    monkeypatch.setattr(bl, "run", lambda *args, **kwargs: (0, json.dumps([{"body": body}]), ""))
    assert bl.Filer().check({"tracker": {"kind": "github", "repo": "owner/app"}},
                           {"id": "A", "reported_at": "T"})[0] == "already_filed"


def test_marker_free_issues_still_match_the_note(listener_state, monkeypatch):
    note = "The timer stopped updating when I opened the settings screen"
    monkeypatch.setattr(bl, "run", lambda *args, **kwargs: (0, json.dumps([{"body": f"> {note}", "number": 7}]), ""))
    assert bl.Filer().check({"tracker": {"kind": "github", "repo": "owner/app"}},
                           {"id": "A", "note": note})[0] == "seen_again"


SEEN_AGAIN_NOTE = "The timer stopped updating when I opened the settings screen"


def seen_again_poll(listener_state, monkeypatch, state, *, backfill=True, comment_rc=0, created=None, reason=None,
                    repeats=1):
    """One device report whose note matches a marker-free issue #7 in `state`; returns the gh calls and copies."""
    dev = {"id": "device-id", "dir": "iphone", "type": "iPhone", "model": "phone"}
    a = {"name": "app", "bundle": "app.bundle", "tracker": {"kind": "github", "repo": "owner/app"},
         "crash_dir": "Documents/crashes"}
    rec = {"id": "B", "reported_at": "2026-11-01T10:00:00Z", "note": SEEN_AGAIN_NOTE, "folder": "bugs/s",
           "log": "logs/session.jsonl", "build": "1.2 (9)"}
    monkeypatch.setattr(bl, "list_devices", lambda: [dev])
    monkeypatch.setattr(bl, "probe", lambda dev: {"locked": False})
    copies, calls = [], []

    def copy(dev, a, source, dest, locked, **kwargs):
        copies.append(source)
        dest.parent.mkdir(parents=True, exist_ok=True)
        if source == "Documents/bugs.jsonl":
            dest.write_text("".join(json.dumps({**rec, "id": f"B{i or ''}"}) + "\n" for i in range(repeats)))
        return source != "Documents/crashes"

    def run(cmd, **kwargs):
        calls.append(cmd)
        if cmd[:3] == ["gh", "issue", "list"]:
            issue = {"body": f"Filed by hand.\n\n> {SEEN_AGAIN_NOTE}", "number": 7, "state": state,
                     "stateReason": reason, "createdAt": created, "url": "https://github.com/owner/app/issues/7"}
            return 0, json.dumps([issue]), ""
        if cmd[:3] == ["gh", "issue", "comment"]:
            return (0, "https://github.com/owner/app/issues/7#issuecomment-1\n", "") if comment_rc == 0 else (1, "", "HTTP 502")
        return 0, "", ""

    monkeypatch.setattr(bl, "copy", copy)
    monkeypatch.setattr(bl, "run", run)
    summary = bl.poll({"apps": [a]}, backfill=backfill)
    return summary, calls, copies


def test_a_repeat_of_a_hand_filed_issue_keeps_its_evidence_and_comments_seen_again(listener_state, monkeypatch):
    summary, calls, copies = seen_again_poll(listener_state, monkeypatch, "OPEN")
    assert "Documents/bugs/s" in copies and "Documents/logs/session.jsonl" in copies  # evidence is pulled
    assert not any(cmd[:3] == ["gh", "issue", "create"] for cmd in calls)
    comment = next(cmd for cmd in calls if cmd[:3] == ["gh", "issue", "comment"])
    assert comment[3] == "7" and comment[comment.index("-R") + 1] == "owner/app"
    body = comment[comment.index("--body") + 1]
    assert body.startswith("**Seen again.**") and "1.2 (9)" in body and "<!-- bug-id:B -->" in body
    assert summary["seen_again"] == 1 and summary["filed"] == 0
    line = json.loads(bl.INBOX.read_text())
    assert line["seen_again"] is True and line["ref"] == "https://github.com/owner/app/issues/7#issuecomment-1"
    assert bl.load_seen()["app.bundle|device-id"]["keys"] == ["B"]
    calls.clear()
    bl.poll({"apps": [{"name": "app", "bundle": "app.bundle", "tracker": {"kind": "github", "repo": "owner/app"},
                       "crash_dir": "Documents/crashes"}]}, backfill=False)
    assert not any(cmd[:3] == ["gh", "issue", "comment"] for cmd in calls)  # once only


def test_a_repeat_of_a_closed_hand_filed_issue_reopens_it(listener_state, monkeypatch):
    summary, calls, _ = seen_again_poll(listener_state, monkeypatch, "CLOSED")
    reopen = next(cmd for cmd in calls if cmd[:3] == ["gh", "issue", "reopen"])
    assert reopen[3] == "7" and "so it is reopened" in reopen[reopen.index("--comment") + 1]
    assert not any(cmd[:3] in (["gh", "issue", "create"], ["gh", "issue", "comment"]) for cmd in calls)
    assert summary["seen_again"] == 1
    assert json.loads(bl.INBOX.read_text())["ref"] == "https://github.com/owner/app/issues/7"


def test_a_second_repeat_in_the_same_poll_comments_on_the_issue_it_reopened(listener_state, monkeypatch):
    summary, calls, _ = seen_again_poll(listener_state, monkeypatch, "CLOSED", repeats=2)
    assert [cmd[:4] for cmd in calls if cmd[:3] in (["gh", "issue", "reopen"], ["gh", "issue", "comment"])] == [
        ["gh", "issue", "reopen", "7"], ["gh", "issue", "comment", "7"]]
    assert summary["seen_again"] == 2


def test_a_report_pasted_into_an_issue_by_hand_is_already_filed_not_seen_again(listener_state, monkeypatch):
    # The issue opened after the report was made (10:00): someone filed this very report by hand.
    summary, calls, _ = seen_again_poll(listener_state, monkeypatch, "CLOSED", created="2026-11-01T10:05:00Z")
    assert not any(cmd[:3] in (["gh", "issue", "create"], ["gh", "issue", "comment"], ["gh", "issue", "reopen"])
                   for cmd in calls)
    assert summary["seen_again"] == 0


def test_a_repeat_of_an_issue_closed_as_not_planned_is_commented_not_reopened(listener_state, monkeypatch):
    summary, calls, _ = seen_again_poll(listener_state, monkeypatch, "CLOSED", created="2026-10-20T09:00:00Z",
                                        reason="NOT_PLANNED")
    assert not any(cmd[:3] == ["gh", "issue", "reopen"] for cmd in calls)
    comment = next(cmd for cmd in calls if cmd[:3] == ["gh", "issue", "comment"])
    assert "so it is reopened" not in comment[comment.index("--body") + 1]
    assert summary["seen_again"] == 1


def test_a_failed_seen_again_comment_stays_pending(listener_state, monkeypatch):
    summary, _, _ = seen_again_poll(listener_state, monkeypatch, "OPEN", comment_rc=1)
    assert summary["errors"] >= 1 and summary["seen_again"] == 0
    assert bl.load_seen()["app.bundle|device-id"]["keys"] == []
    assert not bl.INBOX.exists()


def test_first_contact_still_baselines_reports_matching_a_hand_filed_issue(listener_state, monkeypatch):
    summary, calls, _ = seen_again_poll(listener_state, monkeypatch, "OPEN", backfill=False)
    assert summary["baselined"] == 1 and summary["seen_again"] == 0
    assert not any(cmd[:3] in (["gh", "issue", "create"], ["gh", "issue", "comment"]) for cmd in calls)


@pytest.mark.parametrize("response", ["not JSON", "{}", '[{"body": 7}]'])
def test_invalid_issue_lookup_stops_filing(listener_state, monkeypatch, response):
    monkeypatch.setattr(bl, "run", lambda *args, **kwargs: (0, response, ""))
    assert bl.Filer().check({"tracker": {"kind": "github", "repo": "owner/app"}},
                           {"id": "A", "note": "A note"}) == ("error", None)


def test_a_created_issue_is_cached_by_id_without_a_timestamp(listener_state, monkeypatch):
    responses = iter([(0, "[]", ""), (0, "https://github.com/owner/app/issues/1\n", "")])
    monkeypatch.setattr(bl, "run", lambda *args, **kwargs: next(responses))
    filer = bl.Filer()
    a = {"name": "app", "tracker": {"kind": "github", "repo": "owner/app"}}
    rec = {"id": "A", "note": "A short note"}
    assert filer.check(a, rec) is None
    assert filer.file(a, rec, "A", {"type": "iPhone", "model": "phone"}, listener_state)[0] == "filed"
    assert filer.check(a, rec)[0] == "already_filed"


@pytest.mark.parametrize("failed_source", ["Documents/bugs/s", "Documents/logs/session.jsonl", None])
def test_poll_retries_required_evidence_and_files_duplicate_lines_once(listener_state, monkeypatch, failed_source):
    dev = {"id": "device-id", "dir": "iphone", "type": "iPhone", "model": "phone"}
    a = {"name": "app", "bundle": "app.bundle", "tracker": {"kind": "none"}, "crash_dir": "Documents/crashes"}
    rec = {"id": "A", "note": "A short note", "folder": "bugs/s", "log": "logs/session.jsonl"}
    monkeypatch.setattr(bl, "list_devices", lambda: [dev])
    monkeypatch.setattr(bl, "probe", lambda dev: {"locked": True})

    def copy(dev, a, source, dest, locked, **kwargs):
        dest.parent.mkdir(parents=True, exist_ok=True)
        if source == "Documents/bugs.jsonl":
            dest.write_text((json.dumps(rec) + "\n") * 2)
        # Crashes may never have occurred, so this missing directory must not block a report.
        return source != failed_source

    monkeypatch.setattr(bl, "copy", copy)
    summary = bl.poll({"apps": [a]}, backfill=True)
    keys = bl.load_seen()["app.bundle|device-id"]["keys"]
    if failed_source:
        assert keys == []
        assert summary["errors"] >= 1
        assert not bl.INBOX.exists()
        # The next poll succeeds and must deliver exactly one report.
        failed_source = None
        bl.poll({"apps": [a]}, backfill=False)
    assert bl.load_seen()["app.bundle|device-id"]["keys"] == ["A"]
    assert len(bl.INBOX.read_text().splitlines()) == 1


@pytest.fixture
def crash_device(listener_state, monkeypatch):
    dev = {"id": "device-id", "dir": "iphone", "type": "iPhone", "model": "phone", "pairing": "paired"}
    app = {"name": "app", "bundle": "app.bundle", "tracker": {"kind": "none"}}
    files = {}
    failures = set()
    monkeypatch.setattr(bl, "list_devices", lambda: [dev])
    monkeypatch.setattr(bl, "probe", lambda dev: {"locked": True})
    def copy(dev, a, source, dest, locked, **kwargs):
        if source in failures:
            return False
        if source == "Documents/crashes":
            dest.mkdir(parents=True, exist_ok=True)
            for name, content in files.items():
                (dest / name).write_text(content)
        elif source == "Documents/logs":
            dest.mkdir(parents=True, exist_ok=True)
            (dest / "previous.jsonl").write_text(json.dumps({
                "type": "session_start", "started": "2026-10-10T00:00:00Z", "build": "1 (2)"}) + "\n")
            (dest / "relaunch.jsonl").write_text(json.dumps({
                "type": "session_start", "started": "2026-10-10T01:00:00Z"}) + "\n")
        return True  # No bug index: crashes must still be discovered.
    monkeypatch.setattr(bl, "copy", copy)
    return {"apps": [app], "poll_seconds": 300}, files, failures


def test_crash_discovery_without_manual_reports_and_rename_dedup(crash_device, listener_state):
    cfg, files, _ = crash_device
    epoch = int(bl.parse_time("2026-10-10T00:01:00Z").timestamp())
    bl.poll(cfg, backfill=False)  # successful empty baseline
    files[f"signal-{epoch}.txt"] = "signal 11\nframe 0\n"
    summary = bl.poll(cfg, backfill=False)
    assert summary["crashes"] == 1
    assert len(bl.INBOX.read_text().splitlines()) == 1
    key = json.loads(bl.INBOX.read_text())["key"]
    files[f"signal-{epoch}.reported.txt"] = files.pop(f"signal-{epoch}.txt")
    bl.poll(cfg, backfill=False)
    assert len(bl.INBOX.read_text().splitlines()) == 1
    assert bl.load_seen()["app.bundle|device-id"]["crash_keys"] == [key]
    assert (listener_state / "app/iphone/crashes" / f"signal-{epoch}.txt").exists()
    metadata = json.loads((listener_state / "app/iphone/crashes" / f"signal-{epoch}.txt.report.json").read_text())
    assert metadata["id"] == key
    assert metadata["log"] == "logs/previous.jsonl"


def test_crashes_baseline_separately_from_older_manual_state(crash_device, listener_state):
    cfg, files, _ = crash_device
    bl.save_seen({"app.bundle|device-id": {"keys": [], "since": "old"}})
    files["exception-1791590400.txt"] = "exception NSRangeException\n"
    result = bl.poll(cfg, backfill=False)
    assert result["baselined"] == 1
    assert not bl.INBOX.exists()


def test_crash_backfill_retries_after_log_copy_failure(crash_device, listener_state):
    cfg, files, failures = crash_device
    files["signal-1791590400.txt"] = "signal 6\n"
    failures.update({"Documents/logs", "Documents/bugs.jsonl"})
    bl.poll(cfg, backfill=True)
    entry = bl.load_seen()["app.bundle|device-id"]
    assert entry["crash_keys"] == []
    assert next(iter(entry["pending"].values()))["reason"] == "crash_logs"
    assert not bl.INBOX.exists()
    failures.clear()
    bl.poll(cfg, backfill=False)
    assert len(bl.INBOX.read_text().splitlines()) == 1
    assert not bl.load_seen()["app.bundle|device-id"]["pending"]


def test_crash_session_uses_preceding_start_not_relaunch(crash_device, listener_state, monkeypatch):
    cfg, files, _ = crash_device
    epoch = int(bl.parse_time("2026-10-10T00:01:00Z").timestamp())
    files[f"signal-{epoch}.txt"] = "signal 11\n"
    records = []
    monkeypatch.setattr(bl.Filer, "file", lambda self, a, rec, *args: (records.append(rec) or ("none", "inbox-only")))
    bl.poll(cfg, backfill=True)
    assert records[0]["log"] == "logs/previous.jsonl"
    assert records[0]["session_t_ms"] == 60000
    assert records[0]["build"] == "1 (2)"
    assert records[0]["context"]["session_match"].startswith("inferred")


def test_a_fresh_crash_keeps_its_old_session_log_on_the_mac(crash_device, listener_state, monkeypatch):
    cfg, files, _ = crash_device
    epoch = int(bl.parse_time("2026-10-10T00:01:00Z").timestamp())
    files[f"signal-{epoch}.txt"] = "signal 11\n"
    device_copy = bl.copy

    def copy(dev, a, source, dest, locked, **kwargs):
        ok = device_copy(dev, a, source, dest, locked, **kwargs)
        if source == "Documents/logs":
            for name in ("previous.jsonl", "relaunch.jsonl"):
                aged(dest / name, 40, (dest / name).read_text())
        return ok
    monkeypatch.setattr(bl, "copy", copy)
    bl.poll(cfg, backfill=True)
    logs = listener_state / "app" / "iphone" / "logs"
    assert (logs / "previous.jsonl").exists()
    assert not (logs / "relaunch.jsonl").exists()


def test_metrickit_hangs_file_without_claiming_delivery_is_crash_time(crash_device, listener_state, monkeypatch):
    cfg, files, _ = crash_device
    files["20261010-020000.json"] = json.dumps({"hangDiagnostics": [{"callStackTree": {}}]})
    records = []
    monkeypatch.setattr(bl.Filer, "file", lambda self, a, rec, *args: (records.append(rec) or ("none", "inbox-only")))
    bl.poll(cfg, backfill=True)
    assert records[0]["context"]["hang_count"] == 1
    assert "log" not in records[0]
    assert records[0]["context"]["time_basis"] == "payload interval end"
    assert records[0]["context"]["session_match"] == "unknown"


def test_dry_run_crashes_leave_delivery_and_health_state_unchanged(crash_device, listener_state, monkeypatch):
    cfg, files, _ = crash_device
    files["signal-1791590400.txt"] = "signal 6\n"
    monkeypatch.setattr(bl, "DRY", True)
    result = bl.poll(cfg, backfill=True)
    assert result["would_file"] == 1
    assert not bl.SEEN.exists() and not bl.INBOX.exists()
    assert not (listener_state / "status.json").exists()


def test_crash_ignores_stale_local_files_after_failed_copy(crash_device, listener_state):
    cfg, files, failures = crash_device
    stale = listener_state / "app/iphone/crashes/signal-1791590400.txt"
    stale.parent.mkdir(parents=True)
    stale.write_text("signal 6\n")
    failures.add("Documents/crashes")
    result = bl.poll(cfg, backfill=True)
    assert result["errors"] == 1
    assert not bl.INBOX.exists()


def test_pending_crash_lookup_retries(crash_device, listener_state, monkeypatch):
    cfg, files, _ = crash_device
    files["signal-1791590400.txt"] = "signal 6\n"
    monkeypatch.setattr(bl.Filer, "check", lambda *args: ("error", None))
    bl.poll(cfg, backfill=True)
    assert next(iter(bl.load_seen()["app.bundle|device-id"]["pending"].values()))["reason"] == "tracker_lookup"
    monkeypatch.setattr(bl.Filer, "check", lambda *args: None)
    bl.poll(cfg, backfill=False)
    assert len(bl.INBOX.read_text().splitlines()) == 1


def test_crash_github_dedupe_never_uses_generic_note(listener_state, monkeypatch):
    note = "Automatic MetricKit diagnostics: 1 crash(es), 0 hang(s)"
    monkeypatch.setattr(bl, "run", lambda *args, **kwargs: (0, json.dumps([{"body": note}]), ""))
    assert bl.Filer().check({"tracker": {"kind": "github", "repo": "owner/app"}},
                           {"id": "crash:new", "kind": "crash", "note": note}) is None


@pytest.fixture
def cli_config(listener_state):
    path = listener_state / "apps.json"
    path.write_text(json.dumps({"apps": [{"name": "app", "bundle": "b", "tracker": {"kind": "none"}}]}))
    return path


def invoke(args):
    from typer.testing import CliRunner
    return CliRunner().invoke(bl.app, args)


def test_old_cli_flags_still_poll(cli_config, monkeypatch):
    calls = []
    monkeypatch.setattr(bl, "poll", lambda cfg, backfill: (calls.append(backfill) or {"errors": 0, "reachable": 1}))
    result = invoke(["--config", str(cli_config), "--once", "--dry-run", "--backfill"])
    assert result.exit_code == 0, result.output
    assert calls == [True]


def test_doctor_json_checks_setup_without_filing(cli_config, monkeypatch):
    monkeypatch.setattr(bl, "poll", lambda *args: pytest.fail("doctor must not poll"))
    monkeypatch.setattr(bl, "list_devices", lambda: [])
    monkeypatch.setattr(bl.shutil, "which", lambda name: f"/fake/{name}")
    monkeypatch.setattr(bl, "run", lambda *args, **kwargs: (0, "", ""))
    result = invoke(["doctor", "--config", str(cli_config), "--json"])
    assert result.exit_code == 0, result.output
    data = json.loads(result.output)
    assert data["ok"]
    assert {c["check"] for c in data["checks"]} >= {"config", "state_directory", "devicectl", "devices", "tracker:app"}
    assert not bl.INBOX.exists() and not bl.SEEN.exists()


def test_doctor_reports_bad_config_and_missing_tools(cli_config, monkeypatch):
    cli_config.write_text('{"apps": [{"name": "../bad", "bundle": "b"}]}')
    monkeypatch.setattr(bl.shutil, "which", lambda name: None)
    result = invoke(["--config", str(cli_config), "doctor", "--json"])
    assert result.exit_code == 1
    data = json.loads(result.output)
    assert not data["ok"]
    assert any(c["check"] == "config" and c["state"] == "error" for c in data["checks"])


def test_status_reads_pending_and_last_success_without_external_calls(cli_config, monkeypatch):
    monkeypatch.setattr(bl, "run", lambda *args, **kwargs: pytest.fail("status must be offline"))
    bl.save_status({"last_poll_completed": bl.now(), "last_successful_poll": bl.now(), "summary": {"reachable": 1, "errors": 0}})
    bl.save_seen({"b|d": {"pending": {"K": {"app": "app", "device": "phone", "key": "K", "reason": "evidence"}}}})
    result = invoke(["status", "--config", str(cli_config), "--json"])
    assert result.exit_code == 1
    data = json.loads(result.output)
    assert not data["stale"] and data["last_successful_poll"]
    assert data["pending"][0]["reason"] == "evidence"


def test_status_distinguishes_healthy_stale_and_never_run(cli_config):
    result = invoke(["status", "--config", str(cli_config), "--json"])
    assert result.exit_code == 1 and json.loads(result.output)["stale"]
    bl.save_status({"last_poll_completed": bl.now(), "summary": {"reachable": 1, "errors": 0}})
    result = invoke(["status", "--config", str(cli_config), "--json"])
    assert result.exit_code == 0 and json.loads(result.output)["ok"]
    bl.save_status({"last_poll_completed": "2000-01-01T00:00:00Z", "summary": {"reachable": 1}})
    result = invoke(["status", "--config", str(cli_config), "--json"])
    assert result.exit_code == 1 and json.loads(result.output)["stale"]


@pytest.mark.parametrize("reachable", [True, False])
def test_offline_paired_device_is_not_a_poll_error(cli_config, monkeypatch, reachable):
    phone = {"id": "phone-id", "dir": "iphone", "type": "iPhone", "model": "phone"}
    ipad = {"id": "ipad-id", "dir": "ipad", "type": "iPad", "model": "tablet"}
    monkeypatch.setattr(bl, "list_devices", lambda: [phone, ipad])
    monkeypatch.setattr(bl, "probe", lambda dev: {"locked": False} if reachable and dev is phone else None)
    monkeypatch.setattr(bl, "copy", lambda *args, **kwargs: True)
    result = invoke(["--config", str(cli_config), "--once"])
    assert result.exit_code == (0 if reachable else 1), result.output
    state = bl.read_status()
    assert state["summary"]["errors"] == 0 and state["summary"]["reachable"] == int(reachable)
    assert [d["reachable"] for d in state["devices"]] == [reachable, False]
    assert ("last_successful_poll" in state) == reachable
    result = invoke(["status", "--config", str(cli_config), "--json"])
    assert result.exit_code == (0 if reachable else 1), result.output
    assert json.loads(result.output)["ok"] == reachable


def test_poll_failure_preserves_last_success_and_records_error(listener_state, monkeypatch):
    bl.save_status({"last_successful_poll": "before"})
    monkeypatch.setattr(bl, "list_devices", lambda: (_ for _ in ()).throw(RuntimeError("device lookup failed")))
    with pytest.raises(RuntimeError):
        bl.poll({"apps": []}, False)
    state = bl.read_status()
    assert state["last_successful_poll"] == "before"
    assert state["last_error"] == "device lookup failed"
    assert not state["in_progress"]


def test_crash_does_not_match_manual_report_at_same_second(listener_state, monkeypatch):
    monkeypatch.setattr(bl, "run", lambda *args, **kwargs: (0, '[{"body":"<!-- bug:T -->"}]', ""))
    rec = {"id": "crash:new", "kind": "crash", "reported_at": "T", "note": "Automatic crash"}
    a = {"name": "app", "tracker": {"kind": "github", "repo": "owner/app"}}
    assert bl.Filer().check(a, rec) is None
    body = bl.issue_body(rec, rec["id"], {"type": "iPhone", "model": "phone"}, a, listener_state)
    assert "<!-- bug:T -->" not in body
    assert "<!-- bug-id:crash:new -->" in body


NO_FILE_NODE = ("ERROR: Failed to retrieve the file node for Documents/crashes "
                "(com.apple.dt.CoreDeviceError error 7000 (0x1B58))")
NOT_INSTALLED_ERR = ("ERROR: An unknown error occurred. (com.apple.dt.CoreDeviceError error -1 (0xFFFFFFFF)) | "
                 "---------------------------------------- | "
                 "The operation couldn’t be completed. (ContainerLookupErrorDomain error -1.)")
DISCONNECTED = ("ERROR: The device disconnected immediately after connecting. "
                "(com.apple.dt.CoreDeviceError error 4000 (0xFA0))")


def answer_app_list(apps, rc=0):
    """devicectl device info apps: writes the --json-output file the way devicectl does, listing `apps`."""
    def answer(cmd):
        if rc == 0:
            Path(cmd[cmd.index("--json-output") + 1]).write_text(json.dumps({"result": {"apps": apps}}))
        return rc, "", "" if rc == 0 else "ERROR: The device is not connected."
    return answer


def is_app_list(cmd):
    return cmd[:5] == ["xcrun", "devicectl", "device", "info", "apps"]


@pytest.mark.parametrize("rc,err,expected", [(1, "No such file or directory", True),
    (127, "No such file or directory: xcrun", False), (124, "timed out", False), (1, "device unreachable", False),
    # devicectl's own wording (#39): a folder the app never made, an app not installed on this device, a real drop
    (1, NO_FILE_NODE, True), (1, NOT_INSTALLED_ERR, True), (1, DISCONNECTED, False)])
def test_optional_copy_distinguishes_missing_evidence_from_tool_failures(listener_state, monkeypatch, rc, err, expected):
    app_list = answer_app_list([])
    monkeypatch.setattr(bl, "run", lambda cmd, **kwargs: app_list(cmd) if is_app_list(cmd) else (rc, "", err))
    got = bl.copy({"id": "d", "dir": "phone"}, {"bundle": "b", "name": "app"}, "Documents/crashes",
                  listener_state / "copy", False, allow_missing=True)
    assert bool(got) is expected
    assert (got == bl.NOT_INSTALLED) is (err == NOT_INSTALLED_ERR)


@pytest.mark.parametrize("rc", [0, 1])
def test_doctor_checks_github_auth_without_creating_issues(cli_config, monkeypatch, rc):
    cli_config.write_text(json.dumps({"apps": [{"name": "app", "bundle": "b",
        "tracker": {"kind": "github", "repo": "owner/app"}}]}))
    commands = []
    monkeypatch.setattr(bl.shutil, "which", lambda name: f"/fake/{name}" if name != "xcrun" else None)
    def run(command, **kwargs):
        commands.append(command)
        return (rc if command[:3] == ["gh", "auth", "status"] else 0), "[]", ""
    monkeypatch.setattr(bl, "run", run)
    data = bl.doctor_checks(cli_config)
    check = next(c for c in data["checks"] if c["check"] == "tracker:app")
    assert check["state"] == ("ok" if rc == 0 else "error")
    assert all("create" not in command for command in commands)
    assert any(command[:3] == ["gh", "auth", "status"] for command in commands)


def test_status_corrupt_state_exits_two(cli_config, listener_state):
    bl.SEEN.write_text("[]")
    result = invoke(["status", "--config", str(cli_config), "--json"])
    assert result.exit_code == 2
    assert not json.loads(result.output)["ok"]


AUTO = {"id": "AUTO1", "reported_at": "2026-10-10T12:00:00.000Z", "source": "auto", "reason": "call_failed",
        "note": "Automatic report: call_failed", "screen": "call", "files": ["bugs/x/call.jsonl"],
        "context": {"calls": 3}}
DEV = {"type": "iPhone", "model": "iPhone 17 Pro", "dir": "iphone-17-pro"}


def test_auto_reports_get_their_own_title_body_and_label(tmp_path):
    assert bl.title_of(AUTO) == "Automatic report: call_failed"
    assert bl.labels_of(AUTO) == ["bug", "auto"]
    assert bl.labels_of({"note": "x"}) == ["bug"]
    body = bl.issue_body(AUTO, "AUTO1", DEV, {"name": "app"}, tmp_path)
    assert body.startswith("**Automatic report from the iPhone**")
    assert "| Reason | call_failed |" in body and "<!-- bug-id:AUTO1 -->" in body
    assert "| source |" not in body  # source and reason are fixed fields, not context


def test_auto_reports_are_filed_with_the_auto_label(tmp_path, monkeypatch, listener_state):
    monkeypatch.setattr(bl, "DRY", False)
    calls = []
    monkeypatch.setattr(bl, "run", lambda cmd, **kw: (calls.append(cmd), (0, "https://example.invalid/1\n", ""))[1])
    app = {"name": "app", "tracker": {"kind": "github", "repo": "owner/app"}}
    assert bl.Filer().file(app, AUTO, "AUTO1", DEV, tmp_path) == ("filed", "https://example.invalid/1")
    cmd = calls[0]
    assert cmd[cmd.index("--title") + 1] == "Automatic report: call_failed"
    assert [cmd[i + 1] for i, a in enumerate(cmd) if a == "--label"] == ["bug", "auto"]


def test_auto_reports_dedupe_by_id_not_by_their_shared_note(monkeypatch):
    filer = bl.Filer()
    filer.filed_markers["owner/app"] = {"<!-- bug-id:AUTO1 -->"}
    filer.bodies["owner/app"] = [{"body": "Automatic report: call_failed_while_dialing at the start", "number": 1}]
    app = {"name": "app", "tracker": {"kind": "github", "repo": "owner/app"}}
    assert filer.check(app, AUTO) == ("already_filed", "owner/app")
    second = {**AUTO, "id": "AUTO2", "reason": "call_failed_while_dialing",
              "note": "Automatic report: call_failed_while_dialing"}
    assert filer.check(app, second) is None  # the same note as an earlier auto issue is not a duplicate


def test_auto_report_does_not_match_a_manual_legacy_timestamp(listener_state, monkeypatch):
    body = f"<!-- bug:{AUTO['reported_at']} -->"
    monkeypatch.setattr(bl, "run", lambda *args, **kwargs: (0, json.dumps([{"body": body}]), ""))
    app = {"name": "app", "tracker": {"kind": "github", "repo": "owner/app"}}
    assert bl.Filer().check(app, AUTO) is None


def test_live_cloud_poll_runs_before_broken_device_discovery_and_hands_off_in_one_poll(listener_state, monkeypatch):
    cfg, rec, _ = cloud_fixture(listener_state)
    calls = []
    def native(cmd, **kwargs):
        calls.append(cmd)
        if len(calls) == 1:
            assert not bl.INBOX.exists()
        return 0, json.dumps({"event": "cloudkit_downloaded", "id": rec["id"], "bundle": rec["bundle"]}) + "\n" + json.dumps({"event": "cloudkit_sync", "ok": True, "downloaded": 1}), ""
    def broken_devices():
        assert calls, "device discovery ran before CloudKit"
        raise RuntimeError("offline tool")
    monkeypatch.setattr(bl, "run", native)
    monkeypatch.setattr(bl, "list_devices", broken_devices)
    monkeypatch.setattr(bl, "Filer", CloudFakeFiler)
    summary = bl.poll(cfg, False)
    assert summary["filed"] == 1 and summary["reachable"] == 1
    assert summary["errors"] == 1  # discovery failure does not suppress the actual handoff
    assert json.loads(bl.INBOX.read_text())["key"] == rec["id"]
    assert calls[0][0] == "/synthetic/BugKitCloudReader.app/Contents/MacOS/BugKitCloudReader"
    events = [json.loads(line) for line in bl.LOG.read_text().splitlines()]
    for hop in ("cloudkit_downloaded", "file", "inbox"):
        assert any(e["event"] == hop and e["key"] == rec["id"] for e in events)
    bl.poll(cfg, False)
    assert len(bl.INBOX.read_text().splitlines()) == 1


@pytest.mark.parametrize("rc, output", [(124, ""), (1, '{"event":"cloudkit_sync","ok":false}'), (0, "no completion")])
def test_cloud_sync_failure_never_reports_healthy_even_with_existing_downloads(listener_state, monkeypatch, rc, output):
    cfg, _, _ = cloud_fixture(listener_state)
    monkeypatch.setattr(bl, "run", lambda *args, **kwargs: (rc, output, "private details are not logged"))
    monkeypatch.setattr(bl, "Filer", CloudFakeFiler)
    monkeypatch.setattr(bl, "list_devices", lambda: [])
    summary = bl.poll(cfg, False)
    assert summary["errors"] >= 1 and summary["reachable"] == 0
    assert summary["filed"] == 1  # previously downloaded reports still reach the agent
    assert bl.read_status()["cloudkit"]["ok"] is False
    assert "private details" not in bl.LOG.read_text()


def test_cloud_sync_relays_failed_report_uuid_without_untrusted_text(listener_state, monkeypatch):
    cfg, rec, _ = cloud_fixture(listener_state)
    failed = "a1b2c3d4-0000-4000-8000-000000000001"
    output = "\n".join(json.dumps(e) for e in (
        {"event": "cloudkit_report_pending", "id": failed, "reason": "download or evidence validation failed"},
        {"event": "cloudkit_report_pending", "reason": "listing failed or record metadata is invalid"},
        {"event": "cloudkit_report_pending", "id": "console-test-record\nprivate details", "reason": "private details"},
        {"event": "cloudkit_report_pending", "id": failed, "reason": ["private details"]},
        {"event": "cloudkit_sync", "ok": False, "code": 2}))
    monkeypatch.setattr(bl, "run", lambda *args, **kwargs: (1, output, ""))
    health = {}
    bl.sync_cloudkit(cfg, cloud_summary(), health)
    events = [json.loads(line) for line in bl.LOG.read_text().splitlines()]
    pending = [e for e in events if e["event"] == "cloudkit_report_pending"]
    assert [e["key"] for e in pending] == [failed.upper(), None, None, failed.upper()]
    assert [e["reason"] for e in pending] == ["download or evidence validation failed",
                                              "listing failed or record metadata is invalid", "unknown", "unknown"]
    assert "private details" not in bl.LOG.read_text()
    assert health["cloudkit"]["ok"] is False


def test_cloudkit_config_resolves_private_file_and_dry_run_does_not_launch_it(listener_state, monkeypatch):
    cloud = listener_state / "cloudkit.json"
    cloud.write_text(json.dumps({"container": "iCloud.com.example.BugKitReports", "environment": "Development",
                                "app": str(listener_state / "reader.app"), "inbox": str(listener_state / "downloads")}))
    config = listener_state / "apps.json"
    config.write_text(json.dumps({"apps": [{"name": "fixture", "bundle": "local.fixture"}],
                                  "cloudkit_config": str(cloud)}))
    cfg = bl.load_config(config)
    assert cfg["cloudkit"]["inbox"] == str(listener_state / "downloads")
    monkeypatch.setattr(bl, "DRY", True)
    monkeypatch.setattr(bl, "run", lambda *a, **k: pytest.fail("dry run launched CloudKit"))
    bl.sync_cloudkit(cfg, cloud_summary(), {})


def test_inbox_history_prevents_duplicate_after_seen_store_loss(listener_state):
    cfg, rec, _ = cloud_fixture(listener_state)
    filer = CloudFakeFiler()
    bl.poll_cloud_reports(cfg, {}, filer, cloud_summary(), False)
    bl.SEEN.unlink()
    seen = bl.load_seen()
    bl.poll_cloud_reports(cfg, seen, filer, cloud_summary(), False)
    assert len(filer.calls) == 1
    assert len(bl.INBOX.read_text().splitlines()) == 1


def test_inbox_bundle_receipts_survive_renamed_app_and_seen_store_loss(listener_state):
    cfg, rec, _ = cloud_fixture(listener_state)
    filer = CloudFakeFiler()  # cannot look up an existing issue, like an inbox/Beads tracker
    bl.poll_cloud_reports(cfg, {}, filer, cloud_summary(), False)
    receipt = json.loads(bl.INBOX.read_text())
    assert receipt["bundle"] == rec["bundle"]
    cfg["apps"][0]["name"] = "renamed-fixture"
    bl.SEEN.unlink()
    seen = bl.load_seen()
    summary = cloud_summary()
    bl.poll_cloud_reports(cfg, seen, filer, summary, False)
    assert len(filer.calls) == 1
    assert summary["skipped"] == 1
    assert len(bl.INBOX.read_text().splitlines()) == 1
    # Recovery also dedupes a subsequent device pull under the new display name.
    assert bl.already_filed(filer, cfg["apps"][0], rec, {"dir": "phone"}, {"keys": []},
                            "keys", seen, cloud_summary())


def test_bundle_receipt_does_not_suppress_another_bundle_with_same_display_name(listener_state):
    cfg, rec, _ = cloud_fixture(listener_state)
    bl.INBOX.write_text(json.dumps({"app": "fixture", "bundle": "local.other",
                                   "key": rec["id"], "ref": "other-ref"}) + "\n")
    filer = CloudFakeFiler()
    seen = bl.load_seen()
    assert not bl.already_filed(filer, cfg["apps"][0], rec, {"dir": "phone"}, {"keys": []},
                                "keys", seen, cloud_summary())


def test_legacy_inbox_lines_still_recover_by_name(listener_state):
    cfg, rec, _ = cloud_fixture(listener_state)
    bl.INBOX.write_text(json.dumps({"app": "fixture", "key": rec["id"], "ref": "legacy-ref"}) + "\n")
    seen = bl.load_seen()
    filer = CloudFakeFiler()
    assert bl.already_filed(filer, cfg["apps"][0], rec, {"dir": "phone"}, {"keys": []},
                            "keys", seen, cloud_summary())
    assert not filer.calls


def test_tracker_acknowledgement_survives_failed_inbox_append_and_retries_without_refiling(listener_state, monkeypatch):
    cfg, rec, _ = cloud_fixture(listener_state)
    filer, seen = CloudFakeFiler(), {}
    inbox = bl.INBOX
    monkeypatch.setattr(bl, "INBOX", listener_state)  # directory cannot be appended to
    summary = cloud_summary()
    bl.poll_cloud_reports(cfg, seen, filer, summary, False)
    assert len(filer.calls) == 1 and summary["errors"] == 1
    assert seen["_deliveries"][rec["bundle"] + ":" + rec["id"]]["inbox"] is False
    monkeypatch.setattr(bl, "INBOX", inbox)
    bl.poll_cloud_reports(cfg, seen, filer, cloud_summary(), False)
    assert len(filer.calls) == 1
    assert json.loads(inbox.read_text())["key"] == rec["id"]


def test_cloud_issue_body_names_actual_nested_log_path(listener_state):
    cfg, rec, _ = cloud_fixture(listener_state)
    rec["log"] = "logs/nested/session.jsonl"
    documents = Path(cfg["cloudkit"]["inbox"]) / rec["id"] / "Documents"
    body = bl.issue_body(rec, rec["id"], {"type": "CloudKit"}, cfg["apps"][0], documents)
    assert str(documents / rec["log"]) in body


def test_cloud_sync_exposes_index_action_without_raw_server_details(listener_state, monkeypatch):
    cfg, _, _ = cloud_fixture(listener_state)
    output = json.dumps({"event": "cloudkit_sync", "ok": False, "code": 12,
                         "reason": "missing_query_index", "hint": "private container details",
                         "message": "private account details"})
    monkeypatch.setattr(bl, "run", lambda *args, **kwargs: (1, output, "raw private CKError"))
    health, summary = {}, cloud_summary()
    bl.sync_cloudkit(cfg, summary, health)
    assert health["cloudkit"]["ok"] is False
    assert health["cloudkit"]["code"] == 12
    assert health["cloudkit"]["reason"] == "missing_query_index"
    assert "recordName Queryable" in health["cloudkit"]["action"]
    assert summary["errors"] == 1
    events = [json.loads(line) for line in bl.LOG.read_text().splitlines()]
    assert events[-1]["code"] == 12 and events[-1]["reason"] == "missing_query_index"
    assert "private" not in bl.LOG.read_text()


@pytest.mark.parametrize("code, reason", [(True, "missing_query_index"), ("12", ["private"]),
                                          (999999999, {"private": "data"}), (12, "private reason")])
def test_cloud_sync_drops_untrusted_diagnostics(listener_state, monkeypatch, code, reason):
    cfg, _, _ = cloud_fixture(listener_state)
    output = json.dumps({"event": "cloudkit_sync", "ok": False, "code": code, "reason": reason})
    monkeypatch.setattr(bl, "run", lambda *args, **kwargs: (1, output, "private stderr"))
    health = {}
    bl.sync_cloudkit(cfg, cloud_summary(), health)
    assert health["cloudkit"]["ok"] is False
    assert "action" not in health["cloudkit"]
    assert "private" not in bl.LOG.read_text()


def test_cloud_sync_success_does_not_keep_failure_diagnostics(listener_state, monkeypatch):
    cfg, _, _ = cloud_fixture(listener_state)
    output = '\n'.join(json.dumps(e) for e in (
        {"event": "cloudkit_sync", "ok": False, "code": 12, "reason": "missing_query_index"},
        {"event": "cloudkit_sync", "ok": True, "downloaded": 0}))
    monkeypatch.setattr(bl, "run", lambda *args, **kwargs: (0, output, ""))
    health = {}
    bl.sync_cloudkit(cfg, cloud_summary(), health)
    assert health["cloudkit"]["ok"] is True
    assert "code" not in health["cloudkit"] and "action" not in health["cloudkit"]


@pytest.mark.parametrize("lose_seen_store", [False, True])
def test_device_first_then_cloudkit_keeps_one_tracker_and_one_inbox_line(listener_state, monkeypatch, lose_seen_store):
    cfg, rec, _ = cloud_fixture(listener_state)
    folder = Path(cfg["cloudkit"]["inbox"]) / rec["id"]
    staged = listener_state / "reader-payload"
    folder.rename(staged)
    filer = CloudFakeFiler()
    seen, summary = {}, cloud_summary()
    device_entry = {"keys": []}
    # Exercise the actual device delivery/receipt write rather than seed a claimed success.
    assert bl.deliver(filer, cfg["apps"][0], rec, {"dir": "phone", "type": "iPhone"},
                      listener_state, device_entry, "keys", seen, summary)
    assert len(filer.calls) == 1
    assert len(bl.INBOX.read_text().splitlines()) == 1
    if lose_seen_store:
        bl.SEEN.unlink()
    assert not folder.exists()
    def reader(cmd, **kwargs):
        # Fake only the native reader boundary; publish after USB has filed.
        assert "--inbox" in cmd
        staged.rename(folder)
        return 0, json.dumps({"event": "cloudkit_sync", "ok": True, "downloaded": 1}), ""
    monkeypatch.setattr(bl, "run", reader)
    monkeypatch.setattr(bl, "list_devices", lambda: [])
    monkeypatch.setattr(bl, "Filer", lambda: filer)
    result = bl.poll(cfg, False)
    assert result["skipped"] == 1 and result["filed"] == 0 and result["errors"] == 0
    bl.poll_cloud_reports(cfg, bl.load_seen(), filer, cloud_summary(), False)
    assert bl.read_status()["cloudkit"]["downloaded"] == 1
    assert json.loads((folder / "report.json").read_text())["id"] == rec["id"]
    assert (folder / "Documents" / rec["screenshot"]).read_bytes() == b"synthetic screen"
    assert len(filer.calls) == 1
    lines = [json.loads(line) for line in bl.INBOX.read_text().splitlines()]
    assert len(lines) == 1 and lines[0]["key"] == rec["id"]
    assert lines[0]["ref"] == "synthetic-ref"
    assert summary["filed"] == 1 and summary["errors"] == 0


@pytest.mark.parametrize("downloaded", [0, 3])
def test_cloud_sync_retains_valid_download_count_in_status_and_log(listener_state, monkeypatch, downloaded):
    cfg, _, _ = cloud_fixture(listener_state)
    output = json.dumps({"event": "cloudkit_sync", "ok": True, "downloaded": downloaded})
    monkeypatch.setattr(bl, "run", lambda *a, **k: (0, output, ""))
    monkeypatch.setattr(bl, "list_devices", lambda: [])
    monkeypatch.setattr(bl, "Filer", CloudFakeFiler)
    bl.poll(cfg, False)
    assert bl.read_status()["cloudkit"]["downloaded"] == downloaded
    events = [json.loads(line) for line in bl.LOG.read_text().splitlines()]
    sync = next(e for e in events if e["event"] == "cloudkit_sync")
    assert sync["ok"] is True and sync["downloaded"] == downloaded


@pytest.mark.parametrize("count", [None, True, False, -1, 1.5, "2", [], {}])
def test_cloud_sync_rejects_invalid_download_count(listener_state, monkeypatch, count):
    cfg, _, _ = cloud_fixture(listener_state)
    event = {"event": "cloudkit_sync", "ok": True}
    if count is not None:
        event["downloaded"] = count
    monkeypatch.setattr(bl, "run", lambda *a, **k: (0, json.dumps(event), ""))
    health = {"cloudkit": {"ok": True, "downloaded": 99}}
    summary = cloud_summary()
    bl.sync_cloudkit(cfg, summary, health)
    assert health["cloudkit"]["ok"] is False
    assert health["cloudkit"]["reason"] == "invalid_download_count"
    assert "downloaded" not in health["cloudkit"]
    assert summary["errors"] == 1 and summary["reachable"] == 0
    event = json.loads(bl.LOG.read_text().splitlines()[-1])
    assert event["ok"] is False and "downloaded" not in event


def test_an_app_not_installed_sets_no_baseline_until_it_is(listener_state, monkeypatch):
    dev = {"id": "device-id", "dir": "iphone", "type": "iPhone", "model": "phone", "pairing": "paired"}
    cfg = {"apps": [{"name": "app", "bundle": "app.bundle", "tracker": {"kind": "none"}}], "poll_seconds": 300}
    monkeypatch.setattr(bl, "list_devices", lambda: [dev])
    monkeypatch.setattr(bl, "probe", lambda dev: {"locked": False})
    installed = []
    report = {"id": "OLD", "reported_at": "2026-10-11T00:00:00Z", "note": "made before the listener saw the app"}
    def run(cmd, **kwargs):
        if is_app_list(cmd):
            return answer_app_list([{"bundleIdentifier": "app.bundle"}] if installed else [])(cmd)
        source, dest = cmd[cmd.index("--source") + 1], Path(cmd[cmd.index("--destination") + 1])
        if not installed:
            return 1, "", NOT_INSTALLED_ERR
        if source == "Documents/bugs.jsonl":
            dest.write_text(json.dumps(report) + "\n")
            return 0, "", ""
        return 1, "", NO_FILE_NODE
    monkeypatch.setattr(bl, "run", run)
    first = bl.poll(cfg, backfill=False)
    assert first["errors"] == 0 and first["baselined"] == 0
    assert set(bl.load_seen().get("app.bundle|device-id", {})) <= {"since"}
    installed.append(True)
    second = bl.poll(cfg, backfill=False)  # first contact now: the report already there is baselined, not filed
    assert second["baselined"] == 1 and second["new"] == 0 and not bl.INBOX.exists()


@pytest.mark.parametrize("app_list", [answer_app_list([{"bundleIdentifier": "app.bundle"}]), answer_app_list([], rc=1)],
                         ids=["installed-with-bad-app-group", "app-list-fails"])
def test_a_container_lookup_failure_not_confirmed_by_the_app_list_is_an_error(listener_state, monkeypatch, app_list):
    dev = {"id": "device-id", "dir": "iphone", "type": "iPhone", "model": "phone", "pairing": "paired"}
    cfg = {"apps": [{"name": "app", "bundle": "app.bundle", "app_group": "group.wrong", "tracker": {"kind": "none"}}],
           "poll_seconds": 300}
    monkeypatch.setattr(bl, "list_devices", lambda: [dev])
    monkeypatch.setattr(bl, "probe", lambda dev: {"locked": False})
    asked = []
    def run(cmd, **kwargs):
        if is_app_list(cmd):
            asked.append(cmd[cmd.index("--bundle-id") + 1])
            return app_list(cmd)
        return 1, "", NOT_INSTALLED_ERR
    monkeypatch.setattr(bl, "run", run)
    summary = bl.poll(cfg, backfill=False)
    assert summary["errors"] >= 1 and summary["baselined"] == 0
    assert asked and set(asked) == {"app.bundle"}
    copies = [json.loads(l) for l in bl.LOG.read_text().splitlines() if json.loads(l)["event"] == "copy"]
    assert copies and all(c["ok"] is False and c["error"] == "container_lookup_failed" for c in copies)


class MarkerFiler(CloudFakeFiler):
    """GitHub issue markers: ids in `filed` already have an issue; `lookup_ok` False is a failed issue read."""

    def __init__(self, filed=()):
        super().__init__()
        self.filed, self.lookup_ok = set(filed), True

    def check(self, a, rec):
        if not self.lookup_ok:
            return "error", None
        return ("already_filed", a["tracker"]["repo"]) if rec["id"] in self.filed else None


def test_first_contact_files_reports_that_have_no_issue(mac_fixture, monkeypatch):
    cfg, root, _ = mac_fixture
    cfg["apps"][0]["tracker"] = {"kind": "github", "repo": "example/app"}
    filed, unfiled = write_mac_report(root), write_mac_report(root, note="never filed")
    filer = MarkerFiler(filed=[filed["id"]])
    monkeypatch.setattr(bl, "Filer", lambda: filer)
    result = bl.poll(cfg, False)  # first contact, no backfill (#65)
    assert result["baselined"] == 1 and result["filed"] == 1
    assert [key for key, _ in filer.calls] == [unfiled["id"]]
    assert bl.poll(cfg, False)["filed"] == 0 and len(filer.calls) == 1


def test_first_contact_waits_for_a_readable_tracker_before_baselining(mac_fixture, monkeypatch):
    cfg, root, _ = mac_fixture
    cfg["apps"][0]["tracker"] = {"kind": "github", "repo": "example/app"}
    unfiled = write_mac_report(root)
    filer = MarkerFiler()
    filer.lookup_ok = False
    monkeypatch.setattr(bl, "Filer", lambda: filer)
    result = bl.poll(cfg, False)
    assert result["errors"] == 1 and result["baselined"] == 0 and not filer.calls
    assert "keys" not in bl.load_seen()["local.fixture|local-mac"]
    filer.lookup_ok = True
    assert bl.poll(cfg, False)["filed"] == 1
    assert [key for key, _ in filer.calls] == [unfiled["id"]]


def test_a_full_issue_page_is_not_a_complete_marker_list(listener_state, monkeypatch):
    # gh caps the list at --limit: a full result may hide the issue that already holds this report's marker (#71).
    monkeypatch.setattr(bl, "ISSUE_LIMIT", 2)
    monkeypatch.setattr(bl, "run", lambda *args, **kwargs: (0, json.dumps([{"body": "a"}, {"body": "b"}]), ""))
    a = {"name": "app", "tracker": {"kind": "github", "repo": "owner/app"}}
    assert bl.Filer().check(a, {"id": "NEW", "reported_at": "T", "note": "x"}) == ("error", None)


# --- usage summary (VISION: "which screens and features each app used") ------------------------------------


def session_log(path, started, *events):
    path.parent.mkdir(parents=True, exist_ok=True)
    lines = [{"type": "session_start", "t": 0, "started": started}] + list(events)
    path.write_text("\n".join(json.dumps(e) for e in lines) + "\nnot json\n")


def iso(delta_days=0):
    moment = bl.dt.datetime.now(bl.dt.timezone.utc) - bl.dt.timedelta(days=delta_days)
    return moment.isoformat(timespec="milliseconds").replace("+00:00", "Z")


def test_usage_counts_screens_and_controls_of_recent_sessions_only(tmp_path):
    session_log(tmp_path / "iphone" / "logs" / "new.jsonl", iso(1),
                {"type": "ui_touch_begin", "t": 10, "screen": "home", "identifier": "start"},
                {"type": "ui_tap", "t": 20, "screen": "home", "identifier": "start"},
                {"type": "ui_control", "t": 30, "screen": "settings", "identifier": "units"},
                {"type": "ui", "t": 40, "screen": "settings", "action": "export", "from": "tap"},
                {"type": "ui_scene", "t": 50, "active": False},
                {"type": "set_saved", "t": 120000})
    session_log(tmp_path / "iphone" / "logs" / "old.jsonl", iso(30), {"type": "ui_tap", "t": 5, "screen": "old"})
    since = bl.dt.datetime.now(bl.dt.timezone.utc) - bl.dt.timedelta(days=7)
    result = bl.usage_summary(sorted(tmp_path.rglob("*.jsonl")), since)
    assert result["sessions"] == 1 and result["days_active"] == 1 and result["devices"] == {"iphone": 1}
    assert result["minutes"] == 2.0  # the last t in the session
    assert result["actions"] == 3  # touch halves and scene changes are not uses
    assert dict(result["screens"]) == {"home": 1, "settings": 2}
    assert dict(result["controls"]) == {"start": 1, "units": 1, "export": 1}


@pytest.fixture
def usage_device(listener_state, monkeypatch):
    dev = {"id": "device-id", "dir": "iphone", "type": "iPhone", "model": "phone"}
    app = {"name": "app", "bundle": "app.bundle", "tracker": {"kind": "none"}}
    copies = []
    monkeypatch.setattr(bl, "list_devices", lambda: [dev])
    monkeypatch.setattr(bl, "probe", lambda dev: {"locked": False})

    def copy(dev, a, source, dest, locked, **kwargs):
        copies.append(source)
        if source == "Documents/logs":
            session_log(dest / "app-1.jsonl", iso(1), {"type": "ui_tap", "t": 60000, "screen": "home", "identifier": "go"})
        return True

    monkeypatch.setattr(bl, "copy", copy)
    return {"apps": [app], "poll_seconds": 300, "usage_days": 7}, copies


def usage_lines():
    if not bl.INBOX.exists():
        return []
    return [json.loads(l) for l in bl.INBOX.read_text().splitlines() if json.loads(l).get("kind") == "usage"]


def test_the_weekly_usage_line_waits_a_week_then_pulls_the_logs_once(usage_device, listener_state):
    cfg, copies = usage_device
    bl.poll(cfg, False)  # the first poll only starts the clock
    assert usage_lines() == [] and "Documents/logs" not in copies
    status = bl.read_status()
    assert bl.parse_time(status["usage_last"]) is not None
    status["usage_last"] = iso(8)
    bl.save_status(status)
    bl.poll(cfg, False)
    assert copies.count("Documents/logs") == 1
    (line,) = usage_lines()
    assert line["app"] == "app" and line["days"] == 7 and line["sessions"] == 1
    assert line["screens"] == [["home", 1]] and line["controls"] == [["go", 1]]
    assert (listener_state / "app" / "iphone" / "logs" / "app-1.jsonl").exists()
    bl.poll(cfg, False)  # not due again for a week
    assert copies.count("Documents/logs") == 1 and len(usage_lines()) == 1


def test_a_failed_usage_pull_marks_the_line_partial_and_waits_a_week(usage_device, listener_state, monkeypatch):
    cfg, copies = usage_device
    calls = []

    def timed_out(dev, a, source, dest, locked, **kwargs):
        calls.append(source)
        return source != "Documents/logs"  # the log folder copy times out; reports still copy

    monkeypatch.setattr(bl, "copy", timed_out)
    bl.save_status({"usage_last": iso(8)})
    bl.poll(cfg, False)
    (line,) = usage_lines()
    assert line["unread_devices"] == ["iphone"]
    assert calls.count("Documents/logs") == 1
    bl.poll(cfg, False)  # the next poll does not pull every log folder again
    assert calls.count("Documents/logs") == 1 and len(usage_lines()) == 1


def test_an_offline_device_or_mac_store_marks_the_usage_line_partial(usage_device, listener_state, monkeypatch, tmp_path):
    cfg, copies = usage_device
    iphone = {"id": "device-id", "dir": "iphone", "type": "iPhone", "model": "phone"}
    ipad = {"id": "ipad-id", "dir": "ipad", "type": "iPad", "model": "tablet"}
    monkeypatch.setattr(bl, "list_devices", lambda: [iphone, ipad])
    monkeypatch.setattr(bl, "probe", lambda dev: {"locked": False} if dev is iphone else None)  # the iPad is asleep
    cfg["apps"].append({"name": "macapp", "bundle": "mac.bundle", "tracker": {"kind": "none"},
                        "mac_dir": str(tmp_path / "missing-store")})
    bl.save_status({"usage_last": iso(8)})
    bl.poll(cfg, False)
    lines = {line["app"]: line for line in usage_lines()}
    assert lines["app"]["unread_devices"] == ["ipad"]
    assert lines["macapp"]["unread_devices"] == ["ipad", "mac"]


def test_usage_days_zero_turns_the_summary_off(usage_device, listener_state):
    cfg, copies = usage_device
    cfg["usage_days"] = 0
    bl.save_status({"usage_last": iso(30)})
    bl.poll(cfg, False)
    assert usage_lines() == [] and "Documents/logs" not in copies


def test_usage_days_must_be_a_whole_number(listener_state):
    path = listener_state / "apps.json"
    path.write_text(json.dumps({"apps": [{"name": "app", "bundle": "b"}], "usage_days": -1}))
    with pytest.raises(ValueError, match="usage_days"):
        bl.load_config(path)


def test_usage_command_reads_pulled_logs_without_contacting_devices(cli_config, listener_state, monkeypatch):
    monkeypatch.setattr(bl, "run", lambda *args, **kwargs: pytest.fail("usage must not contact devices"))
    session_log(listener_state / "app" / "iphone" / "logs" / "a.jsonl", iso(2),
                {"type": "ui_tap", "t": 1000, "screen": "home", "identifier": "go"})
    result = invoke(["usage", "--config", str(cli_config), "--json"])
    assert result.exit_code == 0, result.output
    data = json.loads(result.output)
    assert data["app"] == "app" and data["sessions"] == 1 and data["controls"] == [["go", 1]]
    text = invoke(["usage", "--config", str(cli_config)])
    assert "app: 1 session(s)" in text.output and "home 1" in text.output


def aged(path, days, text="{}\n"):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text)
    moment = bl.time.time() - days * 86400
    bl.os.utime(path, (moment, moment))
    return path


def test_local_logs_older_than_the_retention_go_unless_a_report_names_them(listener_state):
    local = listener_state / "app" / "iphone"
    old = aged(local / "logs" / "old.jsonl", 31)
    fresh = aged(local / "logs" / "fresh.jsonl", 2)
    reported = aged(local / "logs" / "reported.jsonl", 40)
    crashed = aged(local / "logs" / "nested" / "crashed.jsonl", 40)
    (local / "bugs.jsonl").write_text(json.dumps({"id": "A", "log": "logs/reported.jsonl"}) + "\nnot json\n")
    (local / "crashes").mkdir(parents=True)
    (local / "crashes" / "signal-1.txt.report.json").write_text(json.dumps({"log": "logs/nested/crashed.jsonl"}))
    bl.prune_local_logs(local)
    assert not old.exists()
    assert fresh.exists() and reported.exists() and crashed.exists()
    (event,) = [json.loads(l) for l in bl.LOG.read_text().splitlines() if json.loads(l)["event"] == "logs_pruned"]
    assert event["count"] == 1 and event["kept_for_reports"] == 2 and event["bytes"] == 3


def test_an_unreadable_report_index_prunes_nothing(listener_state):
    local = listener_state / "app" / "iphone"
    old = aged(local / "logs" / "old.jsonl", 31)
    (local / "bugs.jsonl").write_bytes(b"\xff\xfe")  # not UTF-8: which logs reports name is unknown
    bl.prune_local_logs(local)
    assert old.exists()


def test_a_dry_run_prunes_nothing(listener_state, monkeypatch):
    monkeypatch.setattr(bl, "DRY", True)
    old = aged(listener_state / "app" / "iphone" / "logs" / "old.jsonl", 31)
    bl.prune_local_logs(listener_state / "app" / "iphone")
    assert old.exists()


def test_the_weekly_usage_pull_prunes_old_local_logs(usage_device, listener_state):
    cfg, copies = usage_device
    stale = aged(listener_state / "app" / "iphone" / "logs" / "gone-from-device.jsonl", 45)
    bl.poll(cfg, False)
    status = bl.read_status()
    status["usage_last"] = iso(8)
    bl.save_status(status)
    bl.poll(cfg, False)
    assert copies.count("Documents/logs") == 1
    assert (listener_state / "app" / "iphone" / "logs" / "app-1.jsonl").exists()
    assert not stale.exists()


# --- one listener at a time (bug-s5l) -------------------------------------------------------------------------


def hold_poll_lock(state):
    import fcntl
    held = open(state / "listener.lock", "a")
    fcntl.flock(held, fcntl.LOCK_EX | fcntl.LOCK_NB)
    return held


def test_once_waits_for_a_poll_in_flight_and_gives_up_without_polling(cli_config, listener_state, monkeypatch):
    calls = []
    monkeypatch.setattr(bl, "poll", lambda cfg, backfill: (calls.append(1) or {"errors": 0, "reachable": 1}))
    monkeypatch.setattr(bl, "LOCK_WAIT_SECONDS", 0.3)
    held = hold_poll_lock(listener_state)
    try:
        result = invoke(["--config", str(cli_config), "--once"])
    finally:
        held.close()
    assert result.exit_code == 1, result.output
    assert calls == []  # two polls at once each replace seen.json and file the same report twice
    events = [json.loads(line) for line in (listener_state / "listener.log").read_text().splitlines()]
    assert any(e["event"] == "listener_busy" for e in events)


def test_once_polls_after_the_other_poll_lets_go(cli_config, listener_state, monkeypatch):
    import threading
    calls = []
    monkeypatch.setattr(bl, "poll", lambda cfg, backfill: (calls.append(1) or {"errors": 0, "reachable": 1}))
    monkeypatch.setattr(bl, "LOCK_WAIT_SECONDS", 10)
    held = hold_poll_lock(listener_state)
    threading.Timer(0.3, held.close).start()
    result = invoke(["--config", str(cli_config), "--once"])
    assert result.exit_code == 0, result.output
    assert calls == [1]


def test_the_always_on_loop_skips_a_tick_while_another_poll_runs(cli_config, listener_state, monkeypatch):
    calls = []
    monkeypatch.setattr(bl, "poll", lambda cfg, backfill: (calls.append(1) or {"errors": 0, "reachable": 1}))

    class Stop(Exception):
        pass

    def sleep(_):
        raise Stop
    monkeypatch.setattr(bl.time, "sleep", sleep)
    held = hold_poll_lock(listener_state)
    try:
        with pytest.raises(Stop):
            bl.poll_loop({"apps": [], "poll_seconds": 300}, once=False, backfill=False)
    finally:
        held.close()
    assert calls == []
    events = [json.loads(line) for line in (listener_state / "listener.log").read_text().splitlines()]
    assert any(e["event"] == "poll_skipped" for e in events)


# --- beads: look up the marker before creating (bug-s5l) ------------------------------------------------------


def beads_app(tmp_path):
    return {"name": "app", "bundle": "b", "tracker": {"kind": "beads"}, "repo": str(tmp_path)}


def test_beads_report_already_filed_is_not_created_again(listener_state, monkeypatch):
    calls = []

    def fake_run(cmd, **kwargs):
        calls.append(cmd)
        return 0, json.dumps([{"id": "app-7", "description": "<!-- bug-id:A -->"}]), ""
    monkeypatch.setattr(bl, "run", fake_run)
    outcome = bl.Filer().check(beads_app(listener_state), {"id": "A", "reported_at": "T", "note": "a note"})
    assert outcome == ("already_filed", "app-7")
    assert calls and calls[0][:2] == ["bd", "list"] and "<!-- bug-id:A -->" in calls[0]
    assert not any(c[:2] == ["bd", "create"] for c in calls)


def test_beads_report_not_yet_filed_goes_on(listener_state, monkeypatch):
    monkeypatch.setattr(bl, "run", lambda cmd, **kwargs: (0, "[]", ""))
    assert bl.Filer().check(beads_app(listener_state), {"id": "A", "note": "a note"}) is None


@pytest.mark.parametrize("response", [(1, "", "dolt is locked"), (0, "not json", ""), (0, "{}", "")])
def test_beads_failed_lookup_stops_filing(listener_state, monkeypatch, response):
    monkeypatch.setattr(bl, "run", lambda cmd, **kwargs: response)
    assert bl.Filer().check(beads_app(listener_state), {"id": "A", "note": "a note"}) == ("error", None)


def test_beads_created_in_this_poll_is_known_without_another_lookup(listener_state, monkeypatch):
    responses = iter([(0, "[]", ""), (0, json.dumps({"id": "app-9"}), "")])
    monkeypatch.setattr(bl, "run", lambda cmd, **kwargs: next(responses))
    filer, a, rec = bl.Filer(), beads_app(listener_state), {"id": "A", "note": "a note"}
    assert filer.check(a, rec) is None
    assert filer.file(a, rec, "A", {"type": "iPhone", "model": "phone"}, listener_state) == ("filed", "app-9")
    assert filer.check(a, rec) == ("already_filed", "app-9")


def test_beads_first_contact_baselines_without_running_bd(mac_fixture, monkeypatch):
    cfg, root, _ = mac_fixture
    cfg["apps"][0]["tracker"] = {"kind": "beads"}
    cfg["apps"][0]["repo"] = str(root)
    write_mac_report(root)
    write_mac_report(root, note="another")
    monkeypatch.setattr(bl, "Filer", REAL_FILER)
    bd_calls = []
    real_run = bl.run

    def fake_run(cmd, **kwargs):
        if cmd[:1] == ["bd"]:
            bd_calls.append(cmd)
            return 1, "", "dolt is locked"
        return real_run(cmd, **kwargs)
    monkeypatch.setattr(bl, "run", fake_run)
    result = bl.poll(cfg, False)  # first contact, no backfill
    assert result["baselined"] == 2 and result["errors"] == 0 and result["filed"] == 0
    assert bd_calls == []


# --- a create that went through after the listener stopped waiting (bug-xkni) ----------------------------------


class LateTracker:
    """A fake gh or bd whose create makes the issue (unless `makes` is False) but does not answer in time."""

    def __init__(self, kind, answer=(124, "", "timed out after 90 s"), makes=True, opened="2026-10-12T00:00:00Z"):
        self.kind, self.answer, self.issues, self.creates = kind, answer, [], 0
        self.makes, self.opened, self.comments = makes, opened, 0

    def __call__(self, cmd, **kwargs):
        if cmd[:3] == ["gh", "issue", "list"]:
            return 0, json.dumps([{"body": b, "number": n, "state": "OPEN", "createdAt": self.opened,
                                   "url": f"https://example.com/issues/{n}"}
                                  for n, b in enumerate(self.issues, 1)]), ""
        if cmd[:2] == ["bd", "list"]:
            marker = cmd[cmd.index("--desc-contains") + 1]
            return 0, json.dumps([{"id": f"app-{n}"} for n, b in enumerate(self.issues, 1) if marker in b]), ""
        if cmd[:3] == ["gh", "issue", "create"] or cmd[:2] == ["bd", "create"]:
            self.creates += 1
            if self.makes:
                self.issues.append(cmd[cmd.index("--body" if self.kind == "github" else "-d") + 1])
            if isinstance(self.answer, BaseException):
                raise self.answer
            return self.answer
        if cmd[:3] == ["gh", "repo", "view"]:
            return 0, "PUBLIC\n", ""
        if cmd[:3] == ["gh", "issue", "comment"]:
            self.comments += 1
            return self.answer
        raise AssertionError(cmd)


def late_app(mac_fixture, monkeypatch, kind, **tracker):
    cfg, root, _ = mac_fixture
    cfg["apps"][0]["tracker"] = {"kind": kind, **({"repo": "owner/app"} if kind == "github" else {})}
    cfg["apps"][0]["repo"] = str(root)
    fake = LateTracker(kind, **tracker)
    notices = []
    monkeypatch.setattr(bl, "Filer", REAL_FILER)
    monkeypatch.setattr(bl, "run", fake)
    monkeypatch.setattr(bl, "notify", lambda *args: notices.append(args))
    bl.poll(cfg, False)  # first contact with an empty store
    return cfg, root, fake, notices


def inbox():
    return [json.loads(line) for line in bl.INBOX.read_text().splitlines()] if bl.INBOX.exists() else []


@pytest.mark.parametrize("kind, ref", [("github", "https://example.com/issues/1"), ("beads", "app-1")])
def test_a_create_that_times_out_after_making_the_issue_still_reaches_the_inbox_once(mac_fixture, monkeypatch, kind, ref):
    cfg, root, fake, notices = late_app(mac_fixture, monkeypatch, kind)
    rec = write_mac_report(root)
    assert bl.poll(cfg, False)["errors"] == 1 and not inbox()
    assert bl.poll(cfg, False)["errors"] == 0
    bl.poll(cfg, False)
    assert fake.creates == 1
    assert [(line["key"], line["ref"]) for line in inbox()] == [(rec["id"], ref)]
    assert len(notices) == 1


def test_a_late_create_is_remembered_through_a_failed_lookup(mac_fixture, monkeypatch):
    cfg, root, fake, _ = late_app(mac_fixture, monkeypatch, "github")
    write_mac_report(root)
    bl.poll(cfg, False)
    monkeypatch.setattr(bl, "run", lambda cmd, **kwargs: (1, "", "no network"))
    assert bl.poll(cfg, False)["errors"] == 1
    monkeypatch.setattr(bl, "run", fake)
    bl.poll(cfg, False)
    assert fake.creates == 1 and len(inbox()) == 1


def test_a_listener_stopped_while_it_files_hands_the_report_over_when_it_is_back(mac_fixture, monkeypatch):
    cfg, root, fake, _ = late_app(mac_fixture, monkeypatch, "github", answer=KeyboardInterrupt())
    write_mac_report(root)
    with pytest.raises(KeyboardInterrupt):
        bl.poll(cfg, False)
    bl.poll(cfg, False)
    assert fake.creates == 1 and len(inbox()) == 1


def test_a_late_create_is_not_repeated_by_the_same_reports_second_lane(listener_state, monkeypatch):
    fake = LateTracker("github")
    monkeypatch.setattr(bl, "run", fake)
    a = {"name": "app", "bundle": "b", "tracker": {"kind": "github", "repo": "owner/app"}}
    rec = {"id": "A", "reported_at": "2026-10-11T00:00:00Z", "note": "a note"}
    filer = bl.Filer()
    assert filer.check(a, rec) is None
    assert filer.file(a, rec, "A", {"type": "iPhone", "model": "phone"}, listener_state)[0] == "error"
    assert filer.check(a, rec)[0] == "already_filed"  # the same poll's CloudKit copy


def test_a_report_someone_else_filed_still_wakes_nobody(mac_fixture, monkeypatch):
    cfg, root, fake, notices = late_app(mac_fixture, monkeypatch, "github")
    rec = write_mac_report(root)
    fake.issues.append(f"filed by the app's own script <!-- bug-id:{rec['id']} -->")
    bl.poll(cfg, False)
    assert fake.creates == 0 and not inbox() and not notices


POSSIBLY = "filed, possibly by someone else"
NO_TOOL = (127, "", "no such file")
REFUSED = (1, "", "connection reset")
LONG_NOTE = "the made-up settings screen shows an empty list after a restart"


def marked(rec):
    return f"filed by the app's own script <!-- bug-id:{rec['id']} -->"


@pytest.mark.parametrize("kind", ["github", "beads"])
@pytest.mark.parametrize("answer", [REFUSED, (124, "", "timed out after 90 s")])
def test_an_issue_found_after_a_failed_create_is_announced_once_as_possibly_someone_elses(
        mac_fixture, monkeypatch, kind, answer):
    cfg, root, fake, notices = late_app(mac_fixture, monkeypatch, kind, answer=answer)
    rec = write_mac_report(root)
    for _ in range(3):
        bl.poll(cfg, False)
    assert fake.creates == 1
    assert [(line["key"], line["filing"]) for line in inbox()] == [(rec["id"], POSSIBLY)]
    assert len(notices) == 1 and POSSIBLY in notices[0][1]


@pytest.mark.parametrize("kind", ["github", "beads"])
def test_a_create_that_never_ran_leaves_somebody_elses_issue_quiet(mac_fixture, monkeypatch, kind):
    cfg, root, fake, notices = late_app(mac_fixture, monkeypatch, kind, answer=NO_TOOL, makes=False)
    rec = write_mac_report(root)
    assert bl.poll(cfg, False)["errors"] == 1 and fake.creates == 1
    fake.issues.append(marked(rec))
    assert bl.poll(cfg, False)["skipped"] == 1
    assert not inbox() and not notices


def test_a_tracker_config_error_leaves_somebody_elses_issue_quiet(mac_fixture, monkeypatch):
    cfg, root, fake, notices = late_app(mac_fixture, monkeypatch, "beads")
    rec = write_mac_report(root)
    repo = cfg["apps"][0].pop("repo")
    assert bl.poll(cfg, False)["errors"] == 1 and fake.creates == 0
    cfg["apps"][0]["repo"] = repo
    fake.issues.append(marked(rec))
    assert bl.poll(cfg, False)["skipped"] == 1
    assert not inbox() and not notices


@pytest.mark.parametrize("kind", ["github", "beads"])
def test_a_missing_tool_does_not_forget_an_earlier_create_that_may_have_worked(mac_fixture, monkeypatch, kind):
    cfg, root, fake, notices = late_app(mac_fixture, monkeypatch, kind, answer=REFUSED, makes=False)
    rec = write_mac_report(root)
    bl.poll(cfg, False)
    fake.answer = NO_TOOL
    bl.poll(cfg, False)
    fake.issues.append(marked(rec))
    bl.poll(cfg, False)
    assert [line["key"] for line in inbox()] == [rec["id"]] and len(notices) == 1


def test_a_failed_seen_again_comment_leaves_somebody_elses_issue_quiet(mac_fixture, monkeypatch):
    cfg, root, fake, notices = late_app(mac_fixture, monkeypatch, "github", answer=REFUSED,
                                        opened="2026-10-01T00:00:00Z")
    fake.issues.append(LONG_NOTE)
    rec = write_mac_report(root, note=LONG_NOTE)
    assert bl.poll(cfg, False)["errors"] == 1 and (fake.comments, fake.creates) == (1, 0)
    fake.issues.append(marked(rec))
    assert bl.poll(cfg, False)["skipped"] == 1
    assert not inbox() and not notices


def test_a_seen_again_report_gets_an_ordinary_inbox_line_and_leaves_no_note(mac_fixture, monkeypatch):
    cfg, root, fake, notices = late_app(mac_fixture, monkeypatch, "github", answer=(0, "https://example.com/c/1", ""),
                                        opened="2026-10-01T00:00:00Z")
    fake.issues.append(LONG_NOTE)
    write_mac_report(root, note=LONG_NOTE)
    bl.poll(cfg, False)
    assert [line["seen_again"] for line in inbox()] == [True] and "filing" not in inbox()[0]
    assert POSSIBLY not in notices[0][1]
    assert not bl.load_seen().get("_creating")


def test_a_pasted_note_after_a_failed_create_is_not_announced(mac_fixture, monkeypatch):
    cfg, root, fake, notices = late_app(mac_fixture, monkeypatch, "github", answer=REFUSED, makes=False)
    write_mac_report(root, note=LONG_NOTE)
    assert bl.poll(cfg, False)["errors"] == 1
    fake.issues.append(f"opened by hand: {LONG_NOTE}")
    assert bl.poll(cfg, False)["skipped"] == 1
    assert fake.creates == 1 and not inbox() and not notices


def test_a_failed_inbox_append_keeps_the_possibly_someone_elses_wording(mac_fixture, monkeypatch):
    cfg, root, fake, notices = late_app(mac_fixture, monkeypatch, "github")
    write_mac_report(root)
    bl.poll(cfg, False)
    real = bl.INBOX
    monkeypatch.setattr(bl, "INBOX", root)  # a directory cannot be appended to
    try:
        bl.poll(cfg, False)
    except OSError:
        pass
    assert not notices
    monkeypatch.setattr(bl, "INBOX", real)
    bl.poll(cfg, False)
    assert fake.creates == 1
    assert [line["filing"] for line in inbox()] == [POSSIBLY]
    assert len(notices) == 1 and POSSIBLY in notices[0][1]


def test_an_ordinary_inbox_line_has_no_filing_field(mac_fixture, monkeypatch):
    cfg, root, _, notices = late_app(mac_fixture, monkeypatch, "github", answer=(0, "https://example.com/issues/1", ""))
    write_mac_report(root)
    bl.poll(cfg, False)
    assert len(inbox()) == 1 and "filing" not in inbox()[0]
    assert len(notices) == 1 and POSSIBLY not in notices[0][1]


# --- a CloudKit copy that came without its biggest files, completed by the next device pull (bug-b1lc) ----------


class Tracker:
    """A fake gh or bd that keeps issues and their comments."""

    def __init__(self, kind):
        self.kind, self.issues, self.comments, self.fail = kind, [], [], False
        self.answers, self.hidden = [], False  # what the next creates answer; whether lookups miss the issues
        self.comment_tries, self.late_comment = 0, False  # whether a comment is posted but times out
        self.visibility, self.pictures = (0, "PUBLIC\n", ""), []  # what GitHub says of the repo; what was uploaded
        self.picture_rc, self.visibility_of = 0, {}  # by "owner/repo", where the repos differ

    def create(self, body, answer):
        rc = self.answers.pop(0) if self.answers else 0
        if rc != 127:
            self.issues.append(body)
        return (rc, "", "a made-up failure") if rc else (0, answer(len(self.issues)), "")

    def __call__(self, cmd, **kwargs):
        if self.hidden and (cmd[:3] == ["gh", "issue", "list"] or cmd[:2] == ["bd", "list"]):
            return 0, "[]", ""
        if cmd[:3] == ["gh", "issue", "list"]:
            return 0, json.dumps([{"body": b, "number": n, "state": "OPEN", "url": f"https://github.com/owner/app/issues/{n}"}
                                  for n, b in enumerate(self.issues, 1)]), ""
        if cmd[:2] == ["bd", "list"]:
            marker = cmd[cmd.index("--desc-contains") + 1]
            return 0, json.dumps([{"id": f"app-{n}"} for n, b in enumerate(self.issues, 1) if marker in b]), ""
        if cmd[:3] == ["gh", "issue", "create"]:
            return self.create(cmd[cmd.index("--body") + 1], lambda n: f"https://github.com/owner/app/issues/{n}")
        if cmd[:2] == ["bd", "create"]:
            return self.create(cmd[cmd.index("-d") + 1], lambda n: json.dumps({"id": f"app-{n}"}))
        if cmd[:3] == ["gh", "repo", "view"]:
            return self.visibility_of.get("/".join(cmd[3].split("/")[-2:]), self.visibility)
        if "--attach" in cmd:
            self.pictures.append((cmd[2], cmd[3], cmd[cmd.index("--attach") + 1]))
            return self.picture_rc, "", "a made-up failure" if self.picture_rc else ""
        if cmd[:3] == ["gh", "issue", "comment"] or cmd[:3] == ["bd", "comments", "add"]:
            self.comment_tries += 1
            if self.fail:
                return 1, "", "no network"
            self.comments.append((cmd[3], cmd[-1]))
            return (124, "", "timed out after 90 s") if self.late_comment else (0, "", "")
        raise AssertionError(cmd)


@pytest.fixture
def incomplete(mac_fixture, listener_state, monkeypatch):
    """`go(kind)`: a report whose CloudKit copy came without its clip is filed; the device's copy has everything.
    `filed=False` stops when the CloudKit copy has come and the listener has not looked yet."""
    def go(kind, filed=True):
        cfg, root, _ = mac_fixture
        a = cfg["apps"][0]
        a["tracker"] = {"kind": kind, **({"repo": "owner/app"} if kind == "github" else {})}
        a["repo"] = str(root)
        fake = Tracker(kind)
        monkeypatch.setattr(bl, "Filer", REAL_FILER)
        monkeypatch.setattr(bl, "run", fake)
        monkeypatch.setattr(bl, "sync_cloudkit", lambda cfg, summary, health: None)
        bl.poll(cfg, False)  # first contact with the empty device store
        cloud_cfg, rec, _ = cloud_fixture(listener_state)
        rec["context"] = {"mode": "demo", "not_uploaded": {"bugs/sample/extra.txt": {"bytes": 31_000_000}}}
        (Path(cloud_cfg["cloudkit"]["inbox"]) / rec["id"] / "report.json").write_text(json.dumps(rec))
        cfg["cloudkit"] = cloud_cfg["cloudkit"]
        if filed:
            assert bl.poll(cfg, False)["filed"] == 1
        return cfg, root, rec, fake
    return go


def as_phone(cfg, root, monkeypatch):
    """The store at `root` becomes a paired iPhone's, which a poll reads after CloudKit, already met while empty."""
    a = cfg["apps"][0]
    store, real_copy = {**a, "mac_dir": a.pop("mac_dir")}, bl.copy
    phone = {"id": "phone-id", "dir": "phone", "type": "iPhone", "model": "phone"}
    monkeypatch.setattr(bl, "list_devices", lambda: [phone])
    monkeypatch.setattr(bl, "probe", lambda dev: {"locked": False})
    monkeypatch.setattr(bl, "copy", lambda dev, _, *args, **kwargs: real_copy({**dev, "type": "Mac"}, store, *args, **kwargs))
    cloud = cfg.pop("cloudkit")
    assert bl.poll(cfg, False)["errors"] == 0
    cfg["cloudkit"] = cloud


@pytest.fixture
def notices(monkeypatch):
    shown = []
    monkeypatch.setattr(bl, "notify", lambda *args: shown.append(args))
    return shown


def cut_cloud_evidence(cfg, rec):
    (Path(cfg["cloudkit"]["inbox"]) / rec["id"] / "Documents" / rec["screenshot"]).write_bytes(b"cut")


REFS = [("github", "https://github.com/owner/app/issues/1"), ("beads", "app-1")]


@pytest.mark.parametrize("kind, ref", REFS)
def test_an_incomplete_cloud_report_names_what_is_missing(incomplete, kind, ref):
    _, _, _, fake = incomplete(kind)
    assert "| Not uploaded | `bugs/sample/extra.txt` (31.0 MB) |" in fake.issues[0]
    complete = next(line for line in fake.issues[0].splitlines() if line.startswith("| Complete |"))
    for said in ("missing from this copy", "still on the device", "may come later", "comments here", "pull the device"):
        assert said in complete
    assert "| mode | demo |" in fake.issues[0]
    assert "not_uploaded" not in fake.issues[0]
    assert [line["not_uploaded"] for line in inbox()] == [{"bugs/sample/extra.txt": {"bytes": 31_000_000}}]


@pytest.mark.parametrize("kind, ref", REFS)
def test_the_next_device_pull_completes_the_same_issue_once(incomplete, kind, ref):
    cfg, root, rec, fake = incomplete(kind)
    write_mac_report(root, identity=rec["id"])
    result = bl.poll(cfg, False)
    assert result["completed"] == 1 and result["filed"] == 0 and result["errors"] == 0
    bl.poll(cfg, False)
    assert len(fake.issues) == 1
    assert [target for target, _ in fake.comments] == [ref]
    pulled = bl.STATE / "fixture" / "mac" / "bugs/sample/extra.txt"
    assert pulled.read_text() == "synthetic evidence" and bl.tilde(pulled) in fake.comments[0][1]
    lines = inbox()
    assert [(line["key"], line["ref"], line.get("completes")) for line in lines] == [
        (rec["id"], ref, None), (rec["id"], ref, True)]
    assert "not_uploaded" not in lines[1] and lines[1]["dir"] == str(bl.STATE / "fixture" / "mac")


@pytest.mark.parametrize("kind", ["github", "beads"])
def test_a_first_contact_does_not_baseline_away_an_incomplete_report(incomplete, kind):
    cfg, root, rec, fake = incomplete(kind)
    seen = json.loads(bl.SEEN.read_text())
    del seen["local.fixture|local-mac"]  # as for a device this Mac has not met yet
    bl.SEEN.write_text(json.dumps(seen))
    write_mac_report(root, identity=rec["id"])
    assert bl.poll(cfg, False)["completed"] == 1
    assert len(fake.issues) == 1 and len(fake.comments) == 1


def test_a_completion_whose_comment_fails_is_tried_again(incomplete):
    cfg, root, rec, fake = incomplete("github")
    write_mac_report(root, identity=rec["id"])
    fake.fail = True
    result = bl.poll(cfg, False)
    assert result["errors"] == 1 and result["completed"] == 0 and len(inbox()) == 1
    fake.fail = False
    assert bl.poll(cfg, False)["completed"] == 1
    assert len(fake.issues) == 1 and len(fake.comments) == 1 and len(inbox()) == 2


def test_a_completion_waits_for_all_of_the_devices_evidence(incomplete):
    cfg, root, rec, fake = incomplete("github")
    write_mac_report(root, identity=rec["id"])
    (root / "logs/session.jsonl").unlink()
    assert bl.poll(cfg, False)["errors"] == 1
    assert not fake.comments and len(inbox()) == 1


def test_a_complete_cloud_report_is_not_pulled_again(incomplete, listener_state):
    cfg, root, rec, fake = incomplete("github")
    write_mac_report(root, identity=rec["id"])
    bl.poll(cfg, False)
    folder = Path(cfg["cloudkit"]["inbox"]) / rec["id"]
    whole = {**rec, "id": str(uuid.uuid4()).upper(), "context": {}, "note": "another made-up note"}
    folder.rename(folder.with_name(whole["id"]))
    (folder.with_name(whole["id"]) / "report.json").write_text(json.dumps(whole))
    assert bl.poll(cfg, False)["filed"] == 1
    write_mac_report(root, identity=whole["id"])
    result = bl.poll(cfg, False)
    assert result["skipped"] == 1 and result["completed"] == 0 and len(fake.comments) == 1


def test_a_device_pull_before_the_cloud_copy_leaves_nothing_to_complete(incomplete, listener_state):
    cfg, root, rec, fake = incomplete("github")
    other = {**rec, "id": str(uuid.uuid4()).upper(), "note": "pulled over the cable first"}
    write_mac_report(root, identity=other["id"], note=other["note"])
    assert bl.poll(cfg, False)["filed"] == 1
    folder = Path(cfg["cloudkit"]["inbox"]) / rec["id"]
    folder.rename(folder.with_name(other["id"]))
    (folder.with_name(other["id"]) / "report.json").write_text(json.dumps(other))
    bl.poll(cfg, False)
    assert len(fake.issues) == 2 and not fake.comments and len(inbox()) == 2


def test_a_dry_run_completes_nothing(incomplete, monkeypatch):
    cfg, root, rec, fake = incomplete("github")
    write_mac_report(root, identity=rec["id"])
    monkeypatch.setattr(bl, "DRY", True)
    bl.poll(cfg, False)
    assert not fake.comments and len(inbox()) == 1


@pytest.mark.parametrize("kind, ref", REFS)
def test_a_late_cloud_create_found_by_the_device_lane_is_completed_in_the_same_poll(
        incomplete, notices, monkeypatch, kind, ref):
    cfg, root, rec, fake = incomplete(kind, filed=False)
    as_phone(cfg, root, monkeypatch)
    write_mac_report(root, identity=rec["id"])
    fake.answers = [124]
    assert bl.poll(cfg, False)["completed"] == 1
    for _ in range(3):
        assert bl.poll(cfg, False)["errors"] == 0
    assert len(fake.issues) == 1 and [target for target, _ in fake.comments] == [ref]
    [line] = inbox()
    assert (line["key"], line["ref"], line["device"], line["filing"]) == (rec["id"], ref, "phone", POSSIBLY)
    assert "completes" not in line and "not_uploaded" not in line
    assert len(notices) == 1 and POSSIBLY in notices[0][1]


def test_a_device_create_that_never_ran_keeps_what_the_late_cloud_create_left_out(incomplete, notices, monkeypatch):
    cfg, root, rec, fake = incomplete("github", filed=False)
    as_phone(cfg, root, monkeypatch)
    write_mac_report(root, identity=rec["id"])
    fake.answers, fake.hidden = [124, 127], True
    assert bl.poll(cfg, False)["errors"] == 2 and not inbox()
    fake.hidden = False
    cut_cloud_evidence(cfg, rec)
    assert bl.poll(cfg, False)["completed"] == 1
    assert len(fake.issues) == 1 and len(fake.comments) == 1 and len(inbox()) == 1


def test_a_report_baselined_before_its_cloud_copy_came_is_completed(incomplete):
    cfg, root, rec, fake = incomplete("beads", filed=False)
    seen = json.loads(bl.SEEN.read_text())
    del seen["local.fixture|local-mac"]
    bl.SEEN.write_text(json.dumps(seen))
    write_mac_report(root, identity=rec["id"])
    cloud = cfg.pop("cloudkit")
    assert bl.poll(cfg, False)["baselined"] == 1
    cfg["cloudkit"] = cloud
    assert bl.poll(cfg, False)["filed"] == 1
    assert bl.poll(cfg, False)["completed"] == 1
    assert bl.poll(cfg, False)["completed"] == 0
    assert len(fake.issues) == 1 and len(fake.comments) == 1
    assert [line.get("completes") for line in inbox()] == [None, True]
    assert bl.load_seen()["local.fixture|local-mac"]["keys"] == [rec["id"]]


@pytest.mark.parametrize("broken", ["inbox", "evidence"])
def test_a_device_pull_writes_the_ordinary_line_the_cloud_lane_could_not(incomplete, notices, monkeypatch, broken):
    cfg, root, rec, fake = incomplete("github", filed=False)
    fake.answers = [124]
    assert bl.poll(cfg, False)["errors"] == 1
    real = bl.INBOX
    if broken == "inbox":
        monkeypatch.setattr(bl, "INBOX", root)  # a directory cannot be appended to
    else:
        cut_cloud_evidence(cfg, rec)
    assert bl.poll(cfg, False)["errors"] == 1 and not notices
    monkeypatch.setattr(bl, "INBOX", real)
    write_mac_report(root, identity=rec["id"])
    assert bl.poll(cfg, False)["completed"] == 1
    bl.poll(cfg, False)
    assert len(fake.issues) == 1 and len(fake.comments) == 1 and len(notices) == 1
    [line] = inbox()
    assert line["filing"] == POSSIBLY and line["device"] == "mac"
    assert "completes" not in line and "not_uploaded" not in line


def test_a_plain_time_note_from_before_takes_the_missing_files_from_the_report(incomplete):
    cfg, root, rec, fake = incomplete("github", filed=False)
    fake.answers = [124]
    bl.poll(cfg, False)
    seen = json.loads(bl.SEEN.read_text())
    seen["_creating"] = {f"local.fixture:{rec['id']}": "2026-10-11T00:00:00Z"}
    bl.SEEN.write_text(json.dumps(seen))
    assert bl.poll(cfg, False)["errors"] == 0
    assert inbox()[0]["filing"] == POSSIBLY and inbox()[0]["not_uploaded"] == rec["context"]["not_uploaded"]
    write_mac_report(root, identity=rec["id"])
    assert bl.poll(cfg, False)["completed"] == 1
    assert len(fake.issues) == 1 and len(fake.comments) == 1


@pytest.mark.parametrize("size, shown", [
    (0, "0 bytes"), (200, "200 bytes"), (999, "999 bytes"), (1000, "1 kB"), (49_000, "49 kB"), (999_999, "999 kB"),
    (1_000_000, "1.0 MB"), (31_000_000, "31.0 MB"), (None, "size unknown")])
def test_a_missing_files_size_is_readable_at_any_size(tmp_path, size, shown):
    rec = {"id": "A", "note": "a made-up note",
           "context": {"not_uploaded": {"logs/run.jsonl": {"bytes": size, "kept_end_bytes": size}}}}
    body = bl.issue_body(rec, "A", {"type": "CloudKit", "model": "phone"}, {"name": "fixture"}, tmp_path)
    assert f"| Not uploaded | `logs/run.jsonl` ({shown}; the last {shown} came) |" in body


class BrokenInbox:
    """The inbox file, readable, whose next `times` appends fail: at the open, or at the write (a full disk)."""

    def __init__(self, real, at, times=10**6):
        self.real, self.at, self.times = real, at, times

    def __getattr__(self, name):
        return getattr(self.real, name)

    def open(self, mode):
        if self.at == "open" and self.times:
            self.times -= 1
            raise PermissionError(errno.EACCES, "not writable")
        f = self.real.open(mode)
        return FullDisk(f) if self.at == "write" else f


class FullDisk:
    def __init__(self, f):
        self.f = f

    def __enter__(self):
        return self

    def __exit__(self, *_):
        self.close()

    def close(self):
        self.f.close()

    def write(self, _):
        raise OSError(errno.ENOSPC, "No space left on device")


@pytest.mark.parametrize("handed_over", [True, False])
@pytest.mark.parametrize("at, comments", [("open", 0), ("write", 1)])
def test_a_failing_inbox_never_repeats_the_completion_comment(
        incomplete, notices, monkeypatch, at, comments, handed_over):
    cfg, root, rec, fake = incomplete("github", filed=False)
    real = bl.INBOX
    if handed_over:
        assert bl.poll(cfg, False)["filed"] == 1
    else:
        fake.answers = [124]
        bl.poll(cfg, False)
    monkeypatch.setattr(bl, "INBOX", BrokenInbox(real, at))
    if not handed_over:
        bl.poll(cfg, False)  # the CloudKit lane finds the issue, and its append fails
    before = len(inbox())
    write_mac_report(root, identity=rec["id"])
    for _ in range(3):
        assert bl.poll(cfg, False)["errors"] >= 1
        assert len(fake.comments) == comments
    assert len(inbox()) == before == int(handed_over)
    assert bl.load_seen()["local.fixture|local-mac"]["pending"][rec["id"]]["reason"] == "inbox"
    monkeypatch.setattr(bl, "INBOX", real)
    for _ in range(3):
        assert bl.poll(cfg, False)["errors"] == 0
    assert len(fake.issues) == 1 and len(fake.comments) == 1
    line = inbox()[-1]
    assert len(inbox()) == before + 1 and len(notices) == 1
    assert (line.get("completes"), line.get("filing")) == ((True, None) if handed_over else (None, POSSIBLY))


def test_no_completion_comment_is_posted_when_its_try_cannot_be_saved(incomplete, monkeypatch):
    cfg, root, rec, fake = incomplete("github")
    write_mac_report(root, identity=rec["id"])
    real = bl.save_seen

    def full_disk(seen):
        if any("comment" in receipt for receipt in seen["_deliveries"].values()):
            raise OSError(errno.ENOSPC, "No space left on device")
        real(seen)
    monkeypatch.setattr(bl, "save_seen", full_disk)
    for _ in range(3):
        assert bl.poll(cfg, False)["errors"] >= 1
    assert fake.comment_tries == 0 and len(inbox()) == 1
    monkeypatch.setattr(bl, "save_seen", real)
    assert bl.poll(cfg, False)["completed"] == 1
    assert len(fake.comments) == 1 and len(inbox()) == 2


def test_a_completion_comment_that_posts_and_times_out_is_not_repeated(incomplete):
    cfg, root, rec, fake = incomplete("github")
    write_mac_report(root, identity=rec["id"])
    fake.late_comment = True
    assert bl.poll(cfg, False)["completed"] == 1
    bl.poll(cfg, False)
    assert len(fake.comments) == 1 and [line.get("completes") for line in inbox()] == [None, True]


def test_a_completion_comment_that_always_fails_is_given_up_after_ten_tries(incomplete):
    cfg, root, rec, fake = incomplete("github")
    write_mac_report(root, identity=rec["id"])
    fake.fail = True
    for tried in range(1, 10):
        assert bl.poll(cfg, False)["completed"] == 0
        assert fake.comment_tries == tried and len(inbox()) == 1
    assert bl.poll(cfg, False)["completed"] == 1
    for _ in range(2):
        assert bl.poll(cfg, False)["errors"] == 0
    assert fake.comment_tries == 10 and [line.get("completes") for line in inbox()] == [None, True]


def test_a_completion_the_inbox_refuses_does_not_stop_the_devices_later_reports(incomplete, monkeypatch):
    cfg, root, rec, fake = incomplete("github")
    write_mac_report(root, identity=rec["id"])
    later = write_mac_report(root, note="a later made-up note")
    monkeypatch.setattr(bl, "INBOX", BrokenInbox(bl.INBOX, "open", times=1))
    result = bl.poll(cfg, False)
    assert result["filed"] == 1 and result["completed"] == 0 and result["errors"] == 1
    assert inbox()[-1]["key"] == later["id"]


# --- each new report reaches the program set as `event_command` (bug-gk7k) --------------------------------------


@pytest.fixture
def taker(mac_fixture, tmp_path_factory):
    """`event_command` is a program that writes down each event it takes. It fails while the file `down` is beside it,
    and refuses an event whose text holds what the file `refused` says. The app's empty store was met before."""
    cfg, root, _ = mac_fixture
    folder = tmp_path_factory.mktemp("event taker")  # a space, as in many real paths
    (folder / "taken").mkdir()
    program = folder / "take"
    program.write_text("""#!/bin/sh
cd "$(dirname "$0")" || exit 9
[ ! -e down ] || { echo "nobody answers" >&2; exit 1; }
cat > arriving
[ ! -e refused ] || ! grep -q -f refused arriving || { echo "refused" >&2; exit 2; }
mv arriving "taken/$(ls taken | wc -l | tr -d ' ') $1"
""")
    program.chmod(0o755)
    path = folder / "apps.json"
    path.write_text(json.dumps({**cfg, "event_command": f"'{program}' {{id}}"}))
    cfg = bl.load_config(path)
    assert bl.poll(cfg, False)["errors"] == 0
    return cfg, root, folder


def taken(folder):
    """(id, text) of each event, in the order they were taken."""
    files = sorted((folder / "taken").iterdir(), key=lambda f: int(f.name.split()[0]))
    return [(f.name.split()[1], f.read_text()) for f in files]


def new_report(root, **changes):
    return write_mac_report(root, **{"reported_at": bl.now(), **changes})


def test_a_new_report_is_sent_once_in_the_reporters_own_words(taker):
    cfg, root, folder = taker
    cfg["apps"][0]["tracker"] = {"kind": "github", "repo": "owner/app"}
    note = 'The card turns over twice.\n\nI said "turn it", then it did – and again. Größe 😀 | $(date) `x`'
    rec = new_report(root, note=note, app="Card Trainer", build="2.0.0 (8614)", commit="c74bba2f1",
                     device="iPhone18,1 iOS 27.2.1")
    assert bl.poll(cfg, False)["filed"] == 1
    bl.poll(cfg, False)
    [(_, text)] = taken(folder)
    assert note in text and "Automatic" not in text
    for said in ("Card Trainer (fixture)", "2.0.0 (8614)", "commit c74bba2f1", "iPhone18,1 iOS 27.2.1",
                 "Issue: synthetic-ref\n"):
        assert said in text
    picture = text.split("Picture: ")[1].rsplit(" on ", 1)[0]
    assert Path(picture).read_bytes() == b"synthetic screen" and picture.endswith(rec["screenshot"])


def test_an_event_nobody_takes_never_stops_the_filing_and_is_sent_later(taker):
    cfg, root, folder = taker
    (folder / "down").touch()
    rec = new_report(root)
    result = bl.poll(cfg, False)
    assert result["filed"] == 1 and result["errors"] == 0 and [line["key"] for line in inbox()] == [rec["id"]]
    status = json.loads(invoke(["status", "--config", str(folder / "apps.json"), "--json"]).output)
    assert status["unsent"] == 1 and not status["ok"]
    (folder / "down").unlink()
    for _ in range(2):  # each poll starts from seen.json alone, as after a restart
        bl.poll(cfg, False)
    assert [rec["note"] in text for _, text in taken(folder)] == [True]
    status = json.loads(invoke(["status", "--config", str(folder / "apps.json"), "--json"]).output)
    assert status["unsent"] == 0 and status["ok"]


def test_the_takers_answer_stays_out_of_the_log_and_pane(taker, capsys):
    cfg, root, folder = taker
    program = folder / "take"
    program.write_text(program.read_text().replace('cd "$(dirname "$0")" || exit 9',
                       'cd "$(dirname "$0")" || exit 9\necho synthetic-private-output\necho synthetic-private-error >&2'))
    (folder / "down").touch()
    new_report(root)
    assert bl.poll(cfg, False)["unsent"] == 1
    (folder / "down").unlink()
    assert bl.poll(cfg, False)["unsent"] == 0
    output = capsys.readouterr()
    log = bl.LOG.read_text()
    assert "synthetic-private-" not in log + output.out + output.err
    [(event, _)] = taken(folder)
    attempts = [json.loads(line) for line in log.splitlines()]
    assert [(row["event"], row["rc"], row["tries"]) for row in attempts if row.get("id") == event
            and row["event"] in ("event_kept", "event_sent")] == [("event_kept", 1, 1), ("event_sent", 0, 2)]


def test_a_cloudkit_event_names_the_picture_left_on_the_device(taker, listener_state, monkeypatch):
    cfg, _, folder = taker
    cloud, rec, picture = cloud_fixture(listener_state)
    cfg["cloudkit"] = cloud["cloudkit"]
    monkeypatch.setattr(bl, "sync_cloudkit", lambda cfg, summary, health: None)
    rec.update(reported_at=bl.now(), context={"not_uploaded": {rec.pop("screenshot"): {"bytes": 31_000_000}}})
    picture.unlink()
    download = Path(cfg["cloudkit"]["inbox"]) / rec["id"]
    (download / "report.json").write_text(json.dumps(rec))
    (download / "files.json").write_text("{}")
    assert bl.poll(cfg, False)["filed"] == 1
    [(_, text)] = taken(folder)
    assert "Picture: the app left it out of the upload" in text and "next reaches the device" in text


def test_a_waiting_cloudkit_event_gets_the_device_picture_on_completion(taker, listener_state, monkeypatch):
    cfg, root, folder = taker
    cfg["apps"][0]["tracker"] = {"kind": "github", "repo": "owner/app"}
    monkeypatch.setattr(bl, "Filer", REAL_FILER)
    monkeypatch.setattr(bl, "run", Tracker("github"))
    cloud, rec, picture = cloud_fixture(listener_state)
    cfg["cloudkit"] = cloud["cloudkit"]
    monkeypatch.setattr(bl, "sync_cloudkit", lambda cfg, summary, health: None)
    rec.update(reported_at=bl.now(), context={"not_uploaded": {rec.pop("screenshot"): {"bytes": 31_000_000}}})
    picture.unlink()
    download = Path(cfg["cloudkit"]["inbox"]) / rec["id"]
    (download / "report.json").write_text(json.dumps(rec))
    (download / "files.json").write_text("{}")
    (folder / "down").touch()
    assert bl.poll(cfg, False)["unsent"] == 1
    [(identity, waiting)] = bl.load_seen()["_events"]["queue"].items()
    write_mac_report(root, identity=rec["id"], note="device copy")
    assert bl.poll(cfg, False)["completed"] == 1
    updated = bl.load_seen()["_events"]["queue"][identity]
    assert updated["tries"] == 2 and updated["queued"] == waiting["queued"] and updated["faults"] == waiting["faults"]
    (folder / "down").unlink()
    bl.poll(cfg, False)
    [(sent_id, text)] = taken(folder)
    assert sent_id == identity and text.splitlines()[:-1] == waiting["text"].splitlines()[:-1]
    assert text.splitlines()[-1] == f"Picture: {bl.STATE / 'fixture/mac/bugs/sample/screen.png'} on {bl.os.uname().nodename}"


def test_a_taker_that_prints_invalid_utf8_still_takes_the_event_once(taker):
    cfg, root, folder = taker
    with (folder / "take").open("a") as program:
        program.write("printf '\\377'\nprintf '\\376' >&2\n")
    rec = new_report(root)
    result = bl.poll(cfg, False)
    assert result["filed"] == 1 and result["errors"] == result["unsent"] == 0
    health = bl.read_status()
    assert health["last_error"] is None and health["last_successful_poll"] == health["last_poll_completed"]
    bl.poll(cfg, False)
    assert [rec["note"] in text for _, text in taken(folder)] == [True]


def test_turning_events_off_keeps_only_the_events_already_waiting(taker, monkeypatch):
    cfg, root, folder = taker
    (folder / "down").touch()
    first = new_report(root, note="waiting")
    assert bl.poll(cfg, False)["unsent"] == 1
    (folder / "down").unlink()
    disabled = {key: value for key, value in cfg.items() if key != "event_command"}
    before = bl.SEEN.read_bytes()
    with monkeypatch.context() as dry:
        dry.setattr(bl, "DRY", True)
        bl.poll(disabled, False)
    assert bl.SEEN.read_bytes() == before
    second = new_report(root, note="while off")
    assert bl.poll(disabled, False)["filed"] == 1
    assert not taken(folder)
    (folder / "off.json").write_text(json.dumps({key: value for key, value in json.loads(
        (folder / "apps.json").read_text()).items() if key != "event_command"}))
    status = json.loads(invoke(["status", "--config", str(folder / "off.json"), "--json"]).output)
    assert status["unsent"] == 1 and status["ok"]
    new_report(root, note="still off")
    resumed = bl.dt.datetime.now(bl.dt.timezone.utc) + bl.dt.timedelta(minutes=5)
    monkeypatch.setattr(bl, "now", resumed.isoformat)
    assert bl.poll(cfg, False)["filed"] == 1
    assert [first["note"] in text for _, text in taken(folder)] == [True]
    third = new_report(root, note="back on")
    assert bl.poll(cfg, False)["filed"] == 1
    assert [third["note"] in text for _, text in taken(folder)] == [False, True]
    assert second["id"] in [line["key"] for line in inbox()]


@pytest.mark.parametrize("tracker", ["none", "github"])
def test_first_contact_after_the_setting_sends_only_what_was_made_since(taker, tmp_path, monkeypatch, tracker):
    cfg, _, folder = taker
    store = tmp_path / "reached-later"
    cfg["apps"].append({**cfg["apps"][0], "name": "later", "bundle": "local.later", "mac_dir": str(store),
                        "tracker": {"kind": tracker, "repo": "owner/app"}})
    assert bl.poll(cfg, False)["new"] == 0
    (store / "crashes").mkdir(parents=True)
    since = int(bl.parse_time(json.loads(bl.SEEN.read_text())["_events"]["since"]).timestamp())
    write_mac_report(store, note="made before")
    write_mac_report(store, note="made since", reported_at=bl.now())
    (store / "crashes" / f"signal-{since - 1}.txt").write_text("signal 5\n" + HANDLER + MERGE)
    (store / "crashes" / f"signal-{since}.txt").write_text("signal 5\n" + HANDLER + INK)
    bl.poll(cfg, False)
    bl.poll(cfg, False)
    sent = [text for _, text in taken(folder)]
    assert len(sent) == 2 and "made since" in sent[0] and f"signal-{since}.txt" in sent[1]
    # An app with an issue list has its older reports filed at first contact; its older crashes never are.
    assert [line["note"] for line in inbox() if line["kind"] == "report"] == (
        ["made before", "made since"] if tracker == "github" else ["made since"])
    assert [line["note"] for line in inbox() if line["kind"] == "crash"] == [f"Automatic signal crash: signal-{since}.txt"]


def test_first_contact_comments_only_on_repeats_since_activation(taker, tmp_path, monkeypatch):
    cfg, _, folder = taker
    store = tmp_path / "reached-later"
    cfg["apps"].append({**cfg["apps"][0], "name": "later", "bundle": "local.later", "mac_dir": str(store),
                        "tracker": {"kind": "github", "repo": "owner/app"}})
    fake = LateTracker("github", answer=(0, "https://example.com/c/1", ""), opened="2026-01-01T00:00:00Z")
    fake.issues.append(LONG_NOTE)
    monkeypatch.setattr(bl, "Filer", REAL_FILER)
    monkeypatch.setattr(bl, "run", fake)
    write_mac_report(store, note=LONG_NOTE, reported_at="2026-01-02T00:00:00Z")
    rec = new_report(store, note=LONG_NOTE)
    assert bl.poll(cfg, False)["seen_again"] == 1
    bl.poll(cfg, False)
    assert (fake.comments, fake.creates) == (1, 0)
    assert [(line["key"], line["seen_again"]) for line in inbox()] == [(rec["id"], True)]
    [(_, text)] = taken(folder)
    assert LONG_NOTE in text and "https://example.com/c/1" in text


def test_a_refused_event_does_not_hold_up_the_others(taker):
    cfg, root, folder = taker
    (folder / "refused").write_text("the one it refuses\n")
    new_report(root, note="the one it refuses")
    new_report(root, note="the one behind it")
    for _ in range(3):
        bl.poll(cfg, False)
    assert ["the one behind it" in text for _, text in taken(folder)] == [True]
    (folder / "refused").unlink()
    bl.poll(cfg, False)
    assert len(taken(folder)) == 2


def test_reactivation_respects_milliseconds_in_the_same_second(taker, monkeypatch):
    cfg, root, folder = taker
    bl.poll({**cfg, "event_command": None}, False)
    monkeypatch.setattr(bl, "now", lambda: "2026-12-31T12:00:00.800Z")
    bl.poll(cfg, False)
    for fraction in ("000", "100", "800", "900"):
        write_mac_report(root, note=fraction, reported_at=f"2026-12-31T12:00:00.{fraction}Z")
    assert bl.poll(cfg, False)["filed"] == 4
    assert [text.splitlines()[1] for _, text in taken(folder)] == [
        'The reporter\'s own words: "800"', 'The reporter\'s own words: "900"']


def test_a_report_from_before_the_setting_is_filed_but_not_sent(taker):
    cfg, root, folder = taker
    old = write_mac_report(root, reported_at="2026-10-11T00:00:00Z")
    assert bl.poll(cfg, False)["filed"] == 1
    assert [line["key"] for line in inbox()] == [old["id"]] and not taken(folder)


@pytest.mark.parametrize("stopped", ["before the inbox line", "after the inbox line"])
def test_a_listener_stopped_at_the_hand_over_still_sends_the_event_once(taker, monkeypatch, stopped):
    cfg, root, folder = taker
    real, rec = bl.hand_over, new_report(root)

    def hand_over(*args):
        if stopped == "after the inbox line":
            real(*args)
        raise KeyboardInterrupt
    monkeypatch.setattr(bl, "hand_over", hand_over)
    with pytest.raises(KeyboardInterrupt):
        bl.poll(cfg, False)
    assert not taken(folder)
    monkeypatch.setattr(bl, "hand_over", real)
    for _ in range(2):
        bl.poll(cfg, False)
    assert len(taken(folder)) == 1 and [line["key"] for line in inbox()] == [rec["id"]]


def test_an_inbox_line_tried_again_sends_no_second_event(taker, monkeypatch):
    cfg, root, folder = taker
    new_report(root)
    monkeypatch.setattr(bl, "INBOX", BrokenInbox(bl.INBOX, "open", times=1))
    for _ in range(3):
        bl.poll(cfg, False)
    assert len(taken(folder)) == 1 and len(inbox()) == 1


def test_the_day_starts_when_the_taker_recovers(taker, monkeypatch):
    cfg, root, folder = taker
    elapsed = bl.dt.timedelta()

    class Clock(bl.dt.datetime):
        @classmethod
        def now(cls, tz=None):
            return super().now(tz) + elapsed

    monkeypatch.setattr(bl.dt, "datetime", Clock)
    (folder / "down").touch()
    new_report(root, source="auto", reason="Cards.read")
    assert bl.poll(cfg, False)["unsent"] == 1
    elapsed += bl.dt.timedelta(hours=25)
    new_report(root, source="auto", reason="Cards.read")
    assert bl.poll(cfg, False)["filed"] == 1
    (folder / "down").unlink()
    assert bl.poll(cfg, False)["unsent"] == 0
    assert len(taken(folder)) == 1
    elapsed += bl.dt.timedelta(hours=6)
    new_report(root, source="auto", reason="Cards.read")
    assert bl.poll(cfg, False)["filed"] == 1
    assert len(taken(folder)) == 1


def test_the_same_automatic_error_is_sent_at_most_once_a_day(taker):
    cfg, root, folder = taker

    def error(reason):
        new_report(root, source="auto", reason=reason, note=f"{reason}: the folder is gone", screenshot=None)
        return bl.poll(cfg, False)["filed"]
    assert [error("Cards.read"), error("Cards.read"), error("Cards.write")] == [1, 1, 1]
    texts = [text for _, text in taken(folder)]
    assert [next(line for line in text.splitlines() if line.startswith("Reason: ")) for text in texts] == [
        "Reason: Cards.read.", "Reason: Cards.write."]
    assert all(text.startswith("Automatic error report, which nobody wrote") and "Picture: none." in text for text in texts)
    seen = json.loads(bl.SEEN.read_text())
    yesterday = (bl.dt.datetime.now(bl.dt.timezone.utc) - bl.dt.timedelta(hours=24, minutes=1)).isoformat()
    seen["_events"]["faults"] = {fault: yesterday for fault in seen["_events"]["faults"]}
    bl.SEEN.write_text(json.dumps(seen))
    error("Cards.read")
    assert len(taken(folder)) == 3


# The layout and the system frames are those of crashes an iPad wrote; the app's own frames are made up.
HANDLER = """0   Cards.debug.dylib                   0x0000000104041188 $s6BugKit15writeSignalFileyys5Int32VF + 1852
1   Cards.debug.dylib                   0x000000010403fc58 $s6BugKit15writeSignalFileyys5Int32VF + 172
2   Cards.debug.dylib                   0x000000010403e944 $s6BugKit18crashSignalHandleryys5Int32VF + 96
3   Cards.debug.dylib                   0x000000010403e8dc $s6BugKit18crashSignalHandleryys5Int32VFTo + 12
4   libsystem_platform.dylib            0x000000019542121c BE97AAD8-FA2C-35F4-9EA7-E2C41DB756AB + 16924
"""
INK = """5   PencilKit                           0x00000001d41a55b0 $s9PencilKit5PKInkV7inkTypeAA12PKInkingToolV03InkE0Ovg + 60
6   Cards.debug.dylib                   0x00000001039f2c74 $s5Cards10WhiteboardC7strokesSayAA6StrokeVGyF + 5312
7   libswiftCore.dylib                  0x000000018ae1e008 $sSTsE7flatMapySay7ElementQyd__Gqd__ABQzKXEKSTRd__lF + 948
8   PaperKit                            0x00000001e682de88 997D9802-D462-3CCF-9A39-024870E5EE7E + 2018952
"""
MERGE = """5   libswiftCore.dylib                  0x000000018af2a9a8 $ss17_assertionFailure__4file4line5flagss5NeverOs12StaticStringV + 176
6   Coherence                           0x00000001c6a250f0 1B8E2C0D-7D9C-3F43-9A55-0A4D3F1C7E21 + 151792
7   PaperKit                            0x00000001e6b14a14 997D9802-D462-3CCF-9A39-024870E5EE7E + 5070868
"""


def relaunched(frames):
    """The same crash after another launch: every address moved, every place in the code stayed."""
    return re.sub(r"0x0000000(\w{9})", lambda m: f"0x0000000{int(m[1], 16) + 0x4C8000:09x}", frames)


def metrickit(kind, *frames, **meta):
    """A payload whose attributed thread has `frames` ("binary+offset") in MetricKit's nested form, first one outermost."""
    level = []
    for frame in reversed(frames):
        binary, offset = frame.rsplit("+", 1)
        level = [{"binaryName": binary, "offsetIntoBinaryTextSegment": int(offset), "sampleCount": 1, "subFrames": level}]
    stacks = [{"threadAttributed": False, "callStackRootFrames": [{"binaryName": "libsystem_kernel.dylib",
                                                                   "offsetIntoBinaryTextSegment": 3284, "sampleCount": 1}]},
              {"threadAttributed": True, "callStackRootFrames": level}]
    return json.dumps({f"{kind}Diagnostics": [{"diagnosticMetaData": meta, "callStackTree": {"callStacks": stacks}}]})


RAISED = ("libsystem_kernel.dylib+45564", "libsystem_pthread.dylib+29760", "libsystem_c.dylib+498028", "libc++abi.dylib+15772",
          "libobjc.A.dylib+201748", "CoreFoundation+1123812")
ASKED = ("HealthKit+1320284", "Cards+2271840", "Cards+2200469")
STARTED = ("dyld+21943", "Cards+88123", "SwiftUI+268815", "UIKitCore+762315", "GraphicsServices+3875", "CoreFoundation+243699")
KILLED = ("libsystem_kernel.dylib+3284", "libdispatch.dylib+120988", "libxpc.dylib+105184", "Foundation+228804")


@pytest.mark.parametrize("name, one, other, same", [
    ("signal.txt", "signal 5\n" + HANDLER + INK, "signal 5\n" + relaunched(HANDLER + INK), True),
    ("signal.txt", "signal 5\n" + HANDLER + INK, "signal 5\n" + HANDLER + MERGE, False),
    ("signal.txt", "signal 5\n" + HANDLER + INK, "signal 11\n" + HANDLER + INK, False),
    ("payload.json", metrickit("crash", *RAISED, *ASKED, "SwiftUI+268815", exceptionType=10, signal=6),
     metrickit("crash", *RAISED, *ASKED, "UIKitCore+762315", "Cards+88123", exceptionType=10, signal=6), True),
    ("payload.json", metrickit("crash", *RAISED, "HealthKit+1320284", exceptionType=10, signal=6),
     metrickit("crash", *RAISED, "AVFAudio+459484", exceptionType=10, signal=6), False),
    ("payload.json", metrickit("crash", *KILLED, "FileProvider+25780", exceptionType=10, signal=9),
     metrickit("crash", *KILLED, "PhotoLibraryServicesCore+553504", exceptionType=10, signal=9), False),
    ("payload.json", metrickit("hang", *STARTED, "Cards+5211660", "libsystem_kernel.dylib+3284"),
     metrickit("hang", *STARTED, "Cards+7331188", "libsystem_kernel.dylib+3284"), False)],
    ids=["relaunched", "another place", "another signal", "reached another way", "another raise", "another kill", "another hang"])
def test_crashes_count_as_one_fault_only_when_the_same_place_failed(listener_state, name, one, other, same):
    faults = []
    for text in (one, other):
        (listener_state / name).write_text(text)
        kind = "metrickit" if name.endswith(".json") else "signal"
        faults.append(bl.faults_of({"id": text, "files": [name], "context": {"diagnostic_kind": kind}}, listener_state))
    assert (faults[0] == faults[1]) is same
    assert not any("unreadable" in fault for fault in faults[0] | faults[1])


@pytest.mark.parametrize("known_crash", [False, True])
def test_a_paired_crash_does_not_hide_a_new_hang(taker, known_crash):
    cfg, root, folder = taker
    crashes = root / "crashes"
    crashes.mkdir()
    at = int(bl.time.time()) + 60
    payload = json.loads(metrickit("crash", *RAISED, *ASKED, exceptionType=10, signal=6))

    def write(seconds):
        stamp = bl.dt.datetime.fromtimestamp(at + seconds, bl.dt.timezone.utc).strftime("%Y%m%d-%H%M%S")
        (crashes / f"{stamp}.json").write_text(json.dumps(payload))
        assert bl.poll(cfg, False)["filed"] == 1

    if known_crash:
        write(-30)
    (crashes / f"signal-{at}.txt").write_text("signal 5\n" + HANDLER + INK)
    assert bl.poll(cfg, False)["filed"] == 1
    before = len(taken(folder))
    payload.update(json.loads(metrickit("hang", *STARTED, "Cards+5211660")))
    write(0)
    assert len(taken(folder)) == before + 1
    (crashes / f"signal-{at + 30}.txt").write_text("signal 5\n" + HANDLER + INK)
    assert bl.poll(cfg, False)["filed"] == 1
    assert len(taken(folder)) == before + 1
    write(30)
    assert len(taken(folder)) == before + 1
    del payload["hangDiagnostics"]
    write(60)
    assert len(taken(folder)) == before + (1 if known_crash else 2)


def test_a_hang_alone_does_not_pair_with_a_signal(taker):
    cfg, root, folder = taker
    crashes = root / "crashes"
    crashes.mkdir()
    at = int(bl.time.time()) + 60
    stamp = bl.dt.datetime.fromtimestamp(at, bl.dt.timezone.utc).strftime("%Y%m%d-%H%M%S")
    (crashes / f"{stamp}.json").write_text(metrickit("hang", *STARTED, "Cards+5211660"))
    assert bl.poll(cfg, False)["filed"] == 1
    (crashes / f"signal-{at}.txt").write_text("signal 5\n" + HANDLER + INK)
    assert bl.poll(cfg, False)["filed"] == 1
    assert len(taken(folder)) == 2


def test_a_metrickit_event_names_each_diagnostic_build_once(taker):
    cfg, root, folder = taker
    crashes = root / "crashes"
    crashes.mkdir()
    at = int(bl.time.time()) + 60
    stamp = bl.dt.datetime.fromtimestamp(at, bl.dt.timezone.utc).strftime("%Y%m%d-%H%M%S")
    payload = json.loads(metrickit("crash", *RAISED, *ASKED, appVersion="2.0.0", appBuildVersion="8515"))
    payload["crashDiagnostics"] *= 2
    payload.update(json.loads(metrickit("hang", *STARTED, "Cards+5211660", appVersion="2.1.0", appBuildVersion="8600")))
    (crashes / f"{stamp}.json").write_text(json.dumps(payload))
    assert bl.poll(cfg, False)["filed"] == 1
    [(_, text)] = taken(folder)
    assert "2.0.0 (8515), 2.1.0 (8600)" in text and text.count("8515") == 1


def test_a_late_metrickit_payload_is_filed_without_sending_the_crash_again(taker, monkeypatch):
    cfg, root, folder = taker
    crashes = root / "crashes"
    crashes.mkdir()
    at = int(bl.time.time()) + 60
    (crashes / f"signal-{at}.txt").write_text("signal 5\n" + HANDLER + INK)
    assert bl.poll(cfg, False)["filed"] == 1
    stamp = bl.dt.datetime.fromtimestamp(at, bl.dt.timezone.utc).strftime("%Y%m%d-%H%M%S")
    (crashes / f"{stamp}.json").write_text(
        metrickit("crash", "PencilKit+3343824", "Cards.debug.dylib+7335028", exceptionType=6, signal=5))

    class Sunday(bl.dt.datetime):
        @classmethod
        def now(cls, tz=None):
            return super().now(tz) + bl.dt.timedelta(days=2)

    monkeypatch.setattr(bl.dt, "datetime", Sunday)
    assert bl.poll(cfg, False)["filed"] == 1
    assert len(inbox()) == 2 and len(taken(folder)) == 1
    again = bl.dt.datetime.fromtimestamp(at + 2 * 86400 + 3600, bl.dt.timezone.utc).strftime("%Y%m%d-%H%M%S")
    bl.shutil.copy(crashes / f"{stamp}.json", crashes / f"{again}.json")
    assert bl.poll(cfg, False)["filed"] == 1
    assert len(taken(folder)) == 2  # the payload that was not sent did not start the day for this one


def test_a_crash_is_sent_once_although_ios_hands_it_over_twice(taker):
    cfg, root, folder = taker
    crashes = root / "crashes"
    crashes.mkdir()
    at = int(bl.time.time()) + 60  # after the setting, whatever the fraction of this second

    def signal(seconds, frames):
        (crashes / f"signal-{at + seconds}.txt").write_text("signal 5\n" + HANDLER + frames)
    signal(0, INK)
    assert bl.poll(cfg, False)["filed"] == 1
    stamp = bl.dt.datetime.fromtimestamp(at, bl.dt.timezone.utc).strftime("%Y%m%d-%H%M%S")
    (crashes / f"{stamp}.json").write_text(
        metrickit("crash", "PencilKit+3343824", "Cards.debug.dylib+7335028", exceptionType=6, signal=5))
    assert bl.poll(cfg, False)["filed"] == 1
    signal(90, relaunched(INK))
    assert bl.poll(cfg, False)["filed"] == 1
    [(_, text)] = taken(folder)
    assert text.startswith("Automatic crash or hang report, which nobody wrote")
    crash_file = text.split("Crash file: ")[1].rsplit(" on ", 1)[0]
    assert Path(crash_file).read_text() == "signal 5\n" + HANDLER + INK
    signal(120, MERGE)
    bl.poll(cfg, False)
    assert len(taken(folder)) == 2


# --- a Mac app's MetricKit crash gets macOS's call stack, and a simulator's is not a bug (seen 2026-12-28) ------


def mac_time(epoch):
    return bl.dt.datetime.fromtimestamp(epoch + 0.7009, bl.dt.timezone.utc).strftime("%Y-%m-%d %H:%M:%S.%f")[:-2] + " +0000"


def write_mac_crash(pid, epoch, *, symbol="Deck.turnTopCard()", platform=6, folder="."):
    """A crash file in the shape macOS 27 writes: one line about the file, then the crash."""
    folder = bl.MAC_CRASHES / folder
    folder.mkdir(parents=True, exist_ok=True)
    head = {"app_name": "Cards", "name": "Cards", "app_version": "2.0.0", "build_version": "8515", "platform": platform,
            "bundleID": "local.fixture", "bug_type": "309", "os_version": "macOS 27.3.1 (26C91)"}
    body = {"pid": pid, "procName": "Cards", "captureTime": mac_time(epoch), "faultingThread": 1,
            "exception": {"type": "EXC_BREAKPOINT", "signal": "SIGTRAP", "codes": "0x0000000000000001, 0x000000018e81565c"},
            "termination": {"code": 5, "namespace": "SIGNAL", "indicator": "Trace/BPT trap: 5", "byProc": "exc handler"},
            "asi": {"libswiftCore.dylib": ["Cards/Deck.swift:41: Fatal error: Index out of range"]},
            "threads": [{"id": 7, "frames": [{"imageOffset": 3284, "symbol": "mach_msg2_trap", "symbolLocation": 8, "imageIndex": 2}]},
                        {"id": 8, "triggered": True, "queue": "com.apple.main-thread", "frames": [
                            {"imageOffset": 2102876, "symbol": "_assertionFailure", "symbolLocation": 176, "imageIndex": 1},
                            {"imageOffset": 11975932, "symbol": symbol, "symbolLocation": 40, "imageIndex": 0,
                             "sourceFile": "Deck.swift", "sourceLine": 41},
                            {"imageOffset": 204688, "imageIndex": 0}]}],
            "usedImages": [{"name": "Cards"}, {"name": "libswiftCore.dylib"}, {"name": "libsystem_kernel.dylib"}]}
    path = folder / f"Cards-{pid}-{epoch}.ips"
    path.write_text(json.dumps(head) + "\n" + json.dumps(body, indent=2))
    return path


def write_payload(root, epoch, *pids, hang=False):
    """What MetricKit hands a Mac app: the crash's own second, and often no frame for the crashed thread."""
    at = bl.dt.datetime.fromtimestamp(epoch, bl.dt.timezone.utc)
    crashes = [json.loads(metrickit("crash", pid=pid, bundleIdentifier="local.fixture", appVersion="2.0.0",
                                    appBuildVersion="8515", exceptionType=6, signal=5))["crashDiagnostics"][0] for pid in pids]
    payload = {"timeStampBegin": f"{at:%Y-%m-%d %H:%M:%S}", "timeStampEnd": f"{at:%Y-%m-%d %H:%M:%S}", "crashDiagnostics": crashes}
    if hang:
        payload.update(json.loads(metrickit("hang", *STARTED, "Cards+5211660", bundleIdentifier="local.fixture")))
    (root / "crashes").mkdir(exist_ok=True)
    (root / f"crashes/{at:%Y%m%d-%H%M%S}.json").write_text(json.dumps(payload))


def logged(event):
    return [row for row in map(json.loads, bl.LOG.read_text().splitlines()) if row["event"] == event]


@pytest.mark.parametrize("folder", [".", "Retired"])
def test_a_mac_crash_comes_with_the_call_stack_macos_kept(taker, folder):
    cfg, root, taken_in = taker
    at = int(bl.time.time()) + 60
    write_mac_crash(4242, at, folder=folder)
    write_mac_crash(4242, at - 86400, symbol="Yesterday.sameNumber()")
    write_mac_crash(4243, at, symbol="Neighbour.sameSecond()")
    write_payload(root, at, 4242)
    assert bl.poll(cfg, False)["filed"] == 1
    [(_, text)] = taken(taken_in)
    stack = Path(text.split("Call stack: ")[1].split(" on ")[0]).read_text()
    for said in ("process 4242", "EXC_BREAKPOINT, SIGTRAP", "Fatal error: Index out of range", "Crashed thread 1",
                 "Deck.turnTopCard() + 40 (Deck.swift:41)", "+204688"):
        assert said in stack
    assert "sameNumber" not in stack and "sameSecond" not in stack and "mach_msg2_trap" not in stack
    [record] = (Path(inbox()[-1]["dir"]) / "crashes").glob("*.report.json")
    kept = [Path(inbox()[-1]["dir"]) / name for name in json.loads(record.read_text())["files"]]
    assert all(path.is_file() for path in kept) and [path.suffix for path in kept] == [".json", ".ips", ".txt", ".json"]


def test_a_crash_in_a_simulator_files_nothing_and_logs_one_line(taker):
    cfg, root, taken_in = taker
    at = int(bl.time.time()) + 60
    write_mac_crash(4242, at, platform=7)
    write_payload(root, at, 4242)
    for _ in range(2):
        result = bl.poll(cfg, False)
        assert result["filed"] == result["crashes"] == result["errors"] == 0
    assert not taken(taken_in) and not bl.INBOX.exists()
    assert [row["mac_files"] for row in logged("simulator_crash")] == [[f"Cards-4242-{at}.ips"]] and not logged("crash")


@pytest.mark.parametrize("others", [{"pids": (4243,)}, {"hang": True}])
def test_a_simulator_crash_does_not_hide_what_came_with_it(taker, others):
    cfg, root, _ = taker
    at = int(bl.time.time()) + 60
    write_mac_crash(4242, at, platform=7)
    write_mac_crash(4243, at)
    write_payload(root, at, 4242, *others.get("pids", ()), hang=others.get("hang", False))
    assert bl.poll(cfg, False)["filed"] == 1 and not logged("simulator_crash")
    stacks = {path.name.split(".mac-")[1]: path.read_text() for path in (Path(inbox()[-1]["dir"]) / "crashes").glob("*.mac-*.txt")}
    assert {name: "ran in a simulator" in text for name, text in stacks.items()} == {
        "4242.txt": True, **{f"{pid}.txt": False for pid in others.get("pids", ())}}


@pytest.mark.parametrize("folder", ["missing", "refused", "another day's"])
def test_a_mac_crash_without_macos_file_is_filed_and_says_so(taker, folder):
    cfg, root, taken_in = taker
    at = int(bl.time.time()) + 60
    if folder != "missing":
        write_mac_crash(4242, at if folder == "refused" else at - 86400, platform=7)
    if folder == "refused":
        bl.MAC_CRASHES.chmod(0)
    write_payload(root, at, 4242)
    try:
        assert bl.poll(cfg, False)["filed"] == 1
    finally:
        if folder == "refused":
            bl.MAC_CRASHES.chmod(0o700)
    [(_, text)] = taken(taken_in)
    assert "Crash file: " in text and "Call stack" not in text
    [record] = (Path(inbox()[-1]["dir"]) / "crashes").glob("*.report.json")
    assert json.loads(record.read_text())["context"]["mac_crash_files"].startswith("0 of 1 ")
    assert bool(logged("mac_crashes_unreadable")) == (folder == "refused")


# --- a Mac folder that stays unreadable is told (the Mac app's folder of 2026-12-21 to 31, which nobody heard of) -----


@pytest.fixture
def clock(monkeypatch):
    """Hours to add to the real time."""
    ahead = {"hours": 0}

    class Clock(bl.dt.datetime):
        @classmethod
        def now(cls, tz=None):
            return super().now(tz) + bl.dt.timedelta(hours=ahead["hours"])
    monkeypatch.setattr(bl.dt, "datetime", Clock)
    return ahead


def test_a_mac_folder_unreadable_for_a_day_is_told_once(taker, clock):
    cfg, root, taken_in = taker

    def told_after(hours):
        clock["hours"] = hours
        bl.poll(cfg, False)
        return len(taken(taken_in))
    try:
        root.chmod(0)
        assert [told_after(hours) for hours in (1, 24, 26, 60)] == [0, 0, 1, 1]
        root.chmod(0o700)
        assert told_after(61) == 1
        root.chmod(0)
        assert [told_after(hours) for hours in (62, 80, 87)] == [1, 1, 2]
    finally:
        root.chmod(0o700)
    text = taken(taken_in)[0][1]
    assert "fixture's Mac app" in text and str(root) in text and "Permission denied" in text


def test_short_gaps_and_a_folder_never_read_are_not_told(taker, clock, tmp_path_factory):
    cfg, root, taken_in = taker
    cfg["apps"].append({**cfg["apps"][0], "name": "later", "bundle": "local.later",
                        "mac_dir": str(tmp_path_factory.mktemp("none") / "not made yet")})
    try:
        for hours in range(0, 60, 10):  # away at every second look, never for a day at a time
            root.chmod(0 if hours % 20 else 0o700)
            clock["hours"] = hours
            bl.poll(cfg, False)
    finally:
        root.chmod(0o700)
    assert not taken(taken_in) and not logged("mac_store_unreadable")


@pytest.mark.parametrize("command", ["take-event", 7, "take '{id}"])
def test_an_event_command_that_cannot_work_is_refused(cli_config, command):
    cfg = json.loads(cli_config.read_text())
    cli_config.write_text(json.dumps({**cfg, "event_command": command}))
    with pytest.raises(ValueError):
        bl.load_config(cli_config)


# --- evidence that can never be copied does not hold a report back for ever (bug-gk7k) --------------------------


# What devicectl said at every look about a report folder that was on the iPhone with nothing in it.
NOTHING_COPIED = ("ERROR: The file “20261231-202348” couldn’t be opened because there is no such file. "
                  "(NSCocoaErrorDomain error 260 (0x104)) | The operation couldn’t be completed. No such file or directory "
                  "(NSPOSIXErrorDomain error 2)")


@pytest.mark.parametrize("files, listing_rc, screenshot, filed", [
    ([], 0, None, True),
    ([{"name": "screen.png"}], 0, None, False),
    ([], 1, None, False),  # a folder that is not there
    ([], 0, "bugs/20261231-202348/screen.png", False)],
    ids=["empty", "not empty", "not there", "should hold a picture"])
def test_a_report_folder_that_is_empty_on_the_device_is_not_a_failed_copy(
        listener_state, monkeypatch, files, listing_rc, screenshot, filed):
    rec = {"id": "1E8E6042-4ED1-4B13-ADAD-0CF8304383B3", "source": "auto", "reason": "Cards.read", "note": "Cards.read failed",
           "reported_at": "2026-12-31T20:23:48Z", "folder": "bugs/20261231-202348", "files": [], "screenshot": screenshot}

    def run(cmd, **kwargs):
        source = cmd[cmd.index("--source") + 1] if "--source" in cmd else None
        if source == "Documents/bugs.jsonl":
            Path(cmd[cmd.index("--destination") + 1]).write_text(json.dumps(rec) + "\n")
            return 0, "", ""
        if source == "Documents/crashes":
            return 1, "", NO_FILE_NODE
        if source == "Documents/bugs/20261231-202348":
            return 1, "", NOTHING_COPIED
        assert cmd[:5] == ["xcrun", "devicectl", "device", "info", "files"], cmd
        assert cmd[cmd.index("--subdirectory") + 1] == "Documents/bugs/20261231-202348"
        Path(cmd[cmd.index("--json-output") + 1]).write_text(json.dumps({"result": {"files": files}}))
        return listing_rc, "", ""
    monkeypatch.setattr(bl, "run", run)
    monkeypatch.setattr(bl, "list_devices", lambda: [{"id": "phone-id", "dir": "iphone", "type": "iPhone", "model": "phone"}])
    monkeypatch.setattr(bl, "probe", lambda dev: {"locked": False})
    cfg = {"apps": [{"name": "app", "bundle": "app.bundle", "tracker": {"kind": "none"}}]}
    assert bl.poll(cfg, True)["errors"] == (0 if filed else 1)
    assert [line["key"] for line in inbox()] == ([rec["id"]] if filed else [])


@pytest.mark.parametrize("first", ["bugs/sample", "logs/session.jsonl"])
def test_failed_copies_count_separately_for_the_folder_and_log(mac_fixture, first):
    cfg, root, _ = mac_fixture
    bl.poll(cfg, False)
    rec = write_mac_report(root)
    other = rec["log"] if first == rec["folder"] else rec["folder"]
    (root / first).rename(root / "away")
    for _ in range(5):
        assert bl.poll(cfg, False)["errors"] == 1 and not inbox()
    (root / "away").rename(root / first)
    (root / other).rename(root / "away")
    assert bl.poll(cfg, False)["errors"] == 1 and not inbox()
    (root / "away").rename(root / other)
    assert bl.poll(cfg, False)["filed"] == 1
    [line] = inbox()
    assert "not_copied" not in line and line["key"] == rec["id"]
    assert (Path(line["dir"]) / rec["log"]).is_file() and (Path(line["dir"]) / rec["screenshot"]).is_file()


def test_a_report_whose_evidence_never_copies_is_filed_at_the_sixth_look(mac_fixture, monkeypatch):
    cfg, root, _ = mac_fixture
    cfg["apps"][0]["tracker"] = {"kind": "github", "repo": "owner/app"}
    fake = Tracker("github")
    monkeypatch.setattr(bl, "Filer", REAL_FILER)
    monkeypatch.setattr(bl, "run", fake)
    bl.poll(cfg, False)
    rec = write_mac_report(root, note="the words must not be lost")
    bl.shutil.rmtree(root / "bugs/sample")
    for _ in range(5):
        assert bl.poll(cfg, False)["errors"] == 1 and not inbox()
    with monkeypatch.context() as patch:  # an unread issue list stops a look before it copies; the count goes on after it
        patch.setattr(bl, "run", lambda cmd, **kwargs: (1, "", "no network"))
        assert bl.poll(cfg, False)["errors"] == 1 and not inbox()
    fake.answers = [127]  # the sixth look gives up on the evidence, but cannot file
    assert bl.poll(cfg, False)["errors"] == 1 and not fake.issues
    assert bl.poll(cfg, False)["errors"] == 0
    assert bl.poll(cfg, False)["new"] == 0
    [body] = fake.issues
    assert "the words must not be lost" in body and "| Not copied | `bugs/sample`" in body
    assert "| Screenshot |" not in body and "| File |" not in body and "pulled to" in body  # the log did copy
    assert [(line["key"], line["not_copied"]) for line in inbox()] == [(rec["id"], ["bugs/sample"])]


def test_a_late_create_keeps_the_evidence_outcome_even_if_the_folder_returns(taker, monkeypatch):
    cfg, root, folder = taker
    cfg["apps"][0]["tracker"] = {"kind": "github", "repo": "owner/app"}
    fake = Tracker("github")
    fake.answers = [124]
    monkeypatch.setattr(bl, "Filer", REAL_FILER)
    monkeypatch.setattr(bl, "run", fake)
    rec = new_report(root)
    missing = root / "bugs/sample"
    missing.rename(root / "away")
    for _ in range(6):
        assert bl.poll(cfg, False)["errors"] == 1 and not inbox()
    [body] = fake.issues
    assert "| Not copied | `bugs/sample`" in body
    (root / "away").rename(missing)
    (root / rec["log"]).unlink()
    assert bl.poll(cfg, False)["errors"] == 0
    assert [(line["key"], line["not_copied"]) for line in inbox()] == [(rec["id"], ["bugs/sample"])]
    [(_, text)] = taken(folder)
    assert "Picture: the report has one, but it is not on the Mac." in text
    assert not bl.load_seen()["local.fixture|local-mac"]["pending"]


def test_a_completion_keeps_the_missing_files_after_a_failed_inbox_write(incomplete, monkeypatch):
    cfg, root, rec, fake = incomplete("github")
    write_mac_report(root, identity=rec["id"])
    missing = root / "bugs/sample"
    missing.rename(root / "away")
    for _ in range(5):
        assert bl.poll(cfg, False)["errors"] == 1
    with monkeypatch.context() as patch:
        patch.setattr(bl, "INBOX", BrokenInbox(bl.INBOX, "write"))
        assert bl.poll(cfg, False)["errors"] == 1
    (root / "away").rename(missing)
    assert bl.poll(cfg, False)["completed"] == 1
    [(_, comment)] = fake.comments
    assert "never came" in comment
    assert inbox()[-1]["not_copied"] == ["bugs/sample"]


def test_a_completion_whose_files_never_copy_ends_at_the_sixth_look(incomplete):
    cfg, root, rec, fake = incomplete("github")
    write_mac_report(root, identity=rec["id"])
    bl.shutil.rmtree(root / "bugs/sample")
    assert [bl.poll(cfg, False)["completed"] for _ in range(7)] == [0, 0, 0, 0, 0, 1, 0]
    [(_, comment)] = fake.comments
    assert "never came" in comment and "`bugs/sample/extra.txt`" in comment and "now on the Mac" not in comment
    assert len(fake.issues) == 1 and [line.get("not_copied") for line in inbox()] == [None, ["bugs/sample"]]


# --- the picture in the issue: only where GitHub asks for a sign-in (the owner's choice of 2026-12-31) ----------


@pytest.fixture
def pictured(mac_fixture, monkeypatch):
    """`go(**app)`: an app filed on GitHub whose first contact is over; the next poll files what is written."""
    def go(**app):
        cfg, root, _ = mac_fixture
        cfg["apps"][0].update({"tracker": {"kind": "github", "repo": "owner/app"}, "repo": str(root), **app})
        fake = Tracker("github")
        monkeypatch.setattr(bl, "Filer", REAL_FILER)
        monkeypatch.setattr(bl, "run", fake)
        bl.poll(cfg, False)
        return cfg, root, fake
    return go


def local_picture():
    return bl.STATE / "fixture" / "mac" / "bugs/sample/screen.png"


def test_a_private_project_s_issue_shows_the_picture_and_names_its_place(pictured):
    cfg, root, fake = pictured()
    fake.visibility = (0, "PRIVATE\n", "")
    write_mac_report(root)
    assert bl.poll(cfg, False)["filed"] == 1
    assert fake.pictures == [("edit", "https://github.com/owner/app/issues/1", f"{local_picture()}#The screen")]
    assert f"`{bl.tilde(local_picture())}` on the Mac" in fake.issues[0]


@pytest.mark.parametrize("answer", [(0, "PUBLIC\n", ""), (0, "INTERNAL\n", ""), (0, "", ""), (1, "", "HTTP 502"),
                                    (1, "PRIVATE\n", "HTTP 502"), (124, "", "timed out after 60 s")])
def test_a_project_not_known_to_be_private_keeps_the_picture_on_the_mac(pictured, answer):
    cfg, root, fake = pictured()
    fake.visibility = answer
    write_mac_report(root)
    assert bl.poll(cfg, False)["filed"] == 1
    assert fake.pictures == []
    assert f"`{bl.tilde(local_picture())}` on the Mac" in fake.issues[0]


def test_github_is_asked_again_for_each_report(pictured):
    cfg, root, fake = pictured()
    fake.visibility = (0, "PRIVATE\n", "")
    write_mac_report(root)
    bl.poll(cfg, False)
    fake.visibility = (0, "PUBLIC\n", "")  # made public meanwhile
    write_mac_report(root, reported_at="2026-10-12T00:00:00Z")
    assert bl.poll(cfg, False)["filed"] == 1
    assert len(fake.issues) == 2 and len(fake.pictures) == 1


def test_an_app_that_shows_dictated_text_keeps_its_screen_out_of_a_private_issue(pictured):
    """Voice Keyboard: dictated text stays out of every issue, and its screens show it."""
    cfg, root, fake = pictured(screen_in_issues=False)
    fake.visibility = (0, "PRIVATE\n", "")
    write_mac_report(root, files=["bugs/sample/accessibility.json"])
    (root / "bugs/sample/accessibility.json").write_text('{"nodes": [{"text": "a made-up dictated sentence"}]}')
    assert bl.poll(cfg, False)["filed"] == 1
    assert fake.pictures == [] and "dictated sentence" not in fake.issues[0]
    for path in (local_picture(), local_picture().with_name("accessibility.json")):
        assert path.is_file() and f"`{bl.tilde(path)}` on the Mac" in fake.issues[0]


def test_what_was_typed_on_screen_stays_out_of_every_issue(pictured):
    cfg, root, fake = pictured()
    fake.visibility = (0, "PRIVATE\n", "")
    write_mac_report(root, files=["bugs/sample/accessibility.json"])
    (root / "bugs/sample/accessibility.json").write_text('{"nodes": [{"text": "a made-up typed sentence"}]}')
    assert bl.poll(cfg, False)["filed"] == 1
    assert "typed sentence" not in fake.issues[0] and "accessibility.json" in fake.issues[0]


def test_a_failed_upload_leaves_the_report_filed_once(pictured):
    cfg, root, fake = pictured()
    fake.visibility, fake.picture_rc = (0, "PRIVATE\n", ""), 1
    write_mac_report(root)
    result = bl.poll(cfg, False)
    assert result["filed"] == 1 and result["errors"] == 0
    bl.poll(cfg, False)
    assert len(fake.issues) == 1 and len(inbox()) == 1
    logged = [json.loads(line) for line in bl.LOG.read_text().splitlines()]
    assert [(e["shown"], e["rc"]) for e in logged if e["event"] == "picture"] == [(False, 1)]


def test_a_repeat_of_a_hand_filed_issue_gets_its_picture_in_a_comment(pictured):
    cfg, root, fake = pictured()
    fake.visibility = (0, "PRIVATE\n", "")
    fake.issues.append(f"Filed by hand.\n\n> {SEEN_AGAIN_NOTE}")
    write_mac_report(root, note=SEEN_AGAIN_NOTE)
    assert bl.poll(cfg, False)["seen_again"] == 1
    assert [(verb, ref) for verb, ref, _ in fake.pictures] == [("comment", "https://github.com/owner/app/issues/1")]


def without_its_picture(incomplete):
    """As `incomplete`, not filed yet: the CloudKit copy came without its screenshot, which the device still has."""
    cfg, root, rec, fake = incomplete("github", filed=False)
    path = Path(cfg["cloudkit"]["inbox"]) / rec["id"] / "report.json"
    shot = rec.pop("screenshot")
    rec["context"]["not_uploaded"] = {shot: {"bytes": 21_000_000}}
    path.write_text(json.dumps(rec))
    sizes = json.loads((path.parent / "files.json").read_text())
    (path.parent / "files.json").write_text(json.dumps({p: n for p, n in sizes.items() if p != shot}))
    (path.parent / "Documents" / shot).unlink(missing_ok=True)
    return cfg, root, rec, fake


def test_a_picture_the_cloud_copy_came_without_is_shown_when_the_device_brings_it(incomplete):
    cfg, root, rec, fake = without_its_picture(incomplete)
    fake.visibility = (0, "PRIVATE\n", "")
    assert bl.poll(cfg, False)["filed"] == 1 and fake.pictures == []
    write_mac_report(root, identity=rec["id"])
    assert bl.poll(cfg, False)["completed"] == 1
    assert fake.pictures == [("comment", "https://github.com/owner/app/issues/1", f"{local_picture()}#The screen")]


def test_a_late_picture_stays_out_of_a_public_issue_when_the_tracker_is_now_a_private_repo(incomplete):
    cfg, root, rec, fake = without_its_picture(incomplete)
    fake.visibility_of = {"owner/app": (0, "PUBLIC\n", ""), "owner/app-private": (0, "PRIVATE\n", "")}
    assert bl.poll(cfg, False)["filed"] == 1
    cfg["apps"][0]["tracker"]["repo"] = "owner/app-private"
    write_mac_report(root, identity=rec["id"])
    assert bl.poll(cfg, False)["completed"] == 1
    assert local_picture().is_file() and fake.pictures == []
    logged = [json.loads(line) for line in bl.LOG.read_text().splitlines()]
    assert [(e["shown"], e["reason"]) for e in logged if e["event"] == "picture"] == [(False, "the repo is PUBLIC")]


@pytest.mark.parametrize("value", ["false", 0, None])
def test_screen_in_issues_must_be_true_or_false(tmp_path, value):
    path = tmp_path / "apps.json"
    path.write_text(json.dumps({"apps": [{"name": "a", "bundle": "b", "screen_in_issues": value}]}))
    with pytest.raises(ValueError, match="screen_in_issues"):
        bl.load_config(path)
