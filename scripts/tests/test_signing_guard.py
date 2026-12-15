"""Host-only signing checks: every OS/build command is fake; no signing or display changes."""
import importlib.util
import json
import os
import shutil
from pathlib import Path
import subprocess
import sys

import pytest

ROOT = Path(__file__).resolve().parents[2]
GUARD = ROOT / "scripts/signing-guard.sh"
# The cheap fakes' interpreter: dash starts in about half the time of bash-as-sh (both ship with macOS).
SH = shutil.which("dash") or "/bin/sh"


def tool(folder, name, body, interpreter=sys.executable):
    path = folder / name
    path.write_text(f"#!{interpreter}\n" + body)
    path.chmod(0o755)
    return path


def fake_tools(tmp_path, states):
    folder = tmp_path / "bin"
    folder.mkdir()
    # One state per line: ioreg's Nth call answers the Nth, and the last one from then on.
    (tmp_path / "states").write_text("".join(f"{s}\n" for s in states))
    # Isolated from the real Mac's App Store Connect key (story 029): a temporary HOME, no ASC_* values, and the
    # build run outside any Git checkout, so only a test that sets up a key gets one.
    env = {k: v for k, v in os.environ.items() if not k.startswith("ASC_") and k != "BUGKIT_ASC_KEY"}
    env.update(PATH=f"{folder}:{os.environ['PATH']}", GUARD_TEST_ROOT=str(tmp_path), HOME=str(tmp_path))
    # bug-4v3: the fakes the guard runs on every poll (ioreg, sleep) and caffeinate are POSIX sh, not Python. A
    # locked Mac polls 24 times; 49 Python start-ups took the run past the 10 s hang watchdog under load, while
    # sh starts in a few milliseconds. ioreg answers only once caffeinate has recorded itself, so every test sees
    # the display assertion in place before the guard's first poll, ordered by that event rather than a clock.
    tool(folder, "ioreg", '''set -eu
root=$GUARD_TEST_ROOT
[ "$*" = "-n Root -d1" ] || { echo "fake ioreg: unexpected arguments: $*" >&2; exit 2; }
until [ -s "$root/caffeinate.json" ]; do /bin/sleep 0.01; done
# Shell builtins only, so a poll costs one process: answer state number <calls so far>, the last one from then on.
calls=0; [ ! -f "$root/ioreg-calls" ] || read -r calls < "$root/ioreg-calls"
echo $((calls + 1)) > "$root/ioreg-calls"
i=0; current=
while IFS= read -r line; do
  current=$line
  [ "$i" -lt "$calls" ] || break
  i=$((i + 1))
done < "$root/states"
[ "$current" != error ] || exit 1
printf '%s\\n' "$current"
''', interpreter=SH)
    tool(folder, "caffeinate", '''root=$GUARD_TEST_ROOT
printf '{"args": ["%s", "%s", "%s"], "pid": %d}\\n' "$1" "$2" "$3" "$$" > "$root/caffeinate.json.part"
/bin/mv -f "$root/caffeinate.json.part" "$root/caffeinate.json"
exec /bin/sleep 86400  # same pid: the guard's kill ends it
''', interpreter=SH)
    # A guard that keeps polling past its 24 is stopped by the poll count, not by the subprocess watchdog.
    tool(folder, "sleep", '''[ "$*" = 5 ] || { echo "fake sleep: unexpected arguments: $*" >&2; exit 2; }
echo wait >> "$GUARD_TEST_ROOT/waited"
n=0; [ ! -f "$GUARD_TEST_ROOT/sleeps" ] || read -r n < "$GUARD_TEST_ROOT/sleeps"
n=$((n + 1)); echo "$n" > "$GUARD_TEST_ROOT/sleeps"
if [ "$n" -gt 24 ]; then echo "fake sleep: the guard polled more than 24 times; stopping it" >&2; kill -TERM "$PPID"; fi
''', interpreter=SH)
    tool(folder, "fake-build", '''import json, os, pathlib, sys
root = pathlib.Path(os.environ['GUARD_TEST_ROOT'])
with (root / 'builds.jsonl').open('a') as f: f.write(json.dumps(sys.argv[1:]) + '\\n')
if os.environ.get('GUARD_TEST_ECHO_ARGS'):  # like Xcode's "Command line invocation"
    print('Command line invocation:\\n    xcodebuild ' + ' '.join(sys.argv[1:]), file=sys.stderr, flush=True)
print(os.environ.get('GUARD_TEST_OUTPUT', '** BUILD SUCCEEDED **'))
sys.exit(int(os.environ.get('GUARD_TEST_EXIT', '0')))
''')
    return env


def guarded(env, *args):
    return subprocess.run([str(GUARD), "fake-build", *args], env=env, cwd=env["GUARD_TEST_ROOT"],
                          capture_output=True, text=True, timeout=10)


def test_locked_mac_waits_until_unlock_then_builds_once_with_display_assertion(tmp_path):
    env = fake_tools(tmp_path, ['"CGSSessionScreenIsLocked"=Yes',
                               '"CGSSessionScreenIsLocked" = Yes',
                               '"CGSSessionScreenIsLocked" = No'])
    result = guarded(env, "path with spaces", "-allowProvisioningUpdates")
    assert result.returncode == 0, result.stderr
    assert (tmp_path / "waited").read_text().splitlines() == ["wait", "wait"]
    assert [json.loads(x) for x in (tmp_path / "builds.jsonl").read_text().splitlines()] == [
        ["path with spaces", "-allowProvisioningUpdates"]]
    assertion = json.loads((tmp_path / "caffeinate.json").read_text())
    assert assertion["args"][0:2] == ["-d", "-w"]
    assert assertion["args"][2].isdigit()
    with pytest.raises(ProcessLookupError):
        os.kill(assertion["pid"], 0)  # guard must release and reap its helper
    assert "waiting" in result.stderr and "Mac unlocked" in result.stderr


@pytest.mark.parametrize("state", ['"CGSSessionScreenIsLocked" = No', '+-o Root <class IORegistryEntry>'])
def test_unlocked_or_absent_lock_flag_builds_without_waiting(tmp_path, state):
    env = fake_tools(tmp_path, [state])
    result = guarded(env)
    assert result.returncode == 0, result.stderr
    assert not (tmp_path / "waited").exists()
    assert (tmp_path / "builds.jsonl").exists()


@pytest.mark.parametrize("state", ["error", ""])
def test_unreadable_lock_state_never_starts_build(tmp_path, state):
    env = fake_tools(tmp_path, [state])
    result = guarded(env)
    assert result.returncode == 69
    assert "build not started" in result.stderr
    assert not (tmp_path / "builds.jsonl").exists()


@pytest.mark.parametrize("message", ["error: No Accounts: Add a new account",
                                    "DVTDeveloperAccountManager:critical Failed to load credentials"])
@pytest.mark.parametrize("status", [0, 65])
def test_account_loss_is_fatal_even_after_success_and_never_retried(tmp_path, message, status):
    env = fake_tools(tmp_path, ['"CGSSessionScreenIsLocked" = No'])
    env.update(GUARD_TEST_OUTPUT=message + "\n** BUILD SUCCEEDED **", GUARD_TEST_EXIT=str(status))
    result = guarded(env)
    assert result.returncode == 78
    assert "do not retry or install" in result.stderr
    assert len((tmp_path / "builds.jsonl").read_text().splitlines()) == 1


def test_other_build_failure_preserves_exit_status(tmp_path):
    env = fake_tools(tmp_path, ['"CGSSessionScreenIsLocked" = No'])
    env.update(GUARD_TEST_OUTPUT="error: compile failed", GUARD_TEST_EXIT="65")
    result = guarded(env)
    assert result.returncode == 65
    assert "account access failed" not in result.stderr


@pytest.mark.parametrize("unsigned", [False, True])
def test_reader_signed_path_wraps_guard_inside_lock_and_stops_before_install(tmp_path, monkeypatch, unsigned):
    spec = importlib.util.spec_from_file_location("guarded_reader_build", ROOT / "scripts/build-cloudkit-reader.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    fake_root = tmp_path / "repo"
    monkeypatch.setattr(module, "__file__", str(fake_root / "scripts/build-cloudkit-reader.py"))
    # Keep all generated files and lock-directory setup in this test's private fixture.
    monkeypatch.setattr(module.Path, "home", classmethod(lambda cls: tmp_path))
    config = tmp_path / "config.json"
    destination = tmp_path / "Reader.app"
    config.write_text(json.dumps({"team": "YOURTEAMID", "bundle": "com.example.Reader",
                                  "container": "iCloud.com.example.Reports", "environment": "Development",
                                  "app": str(destination)}))
    monkeypatch.setattr(sys, "argv", ["reader", "--config", str(config)] + (["--unsigned"] if unsigned else []))
    calls = []
    streams = []

    def fake_run(args, **kwargs):
        calls.append(args)
        streams.append(kwargs.get("stderr"))
        return subprocess.CompletedProcess(args, 0 if args[0] == "xcodegen" else 78)

    monkeypatch.setattr(module.subprocess, "run", fake_run)
    assert module.main() == 78
    build = calls[1]
    if unsigned:
        assert build[0] == "xcodebuild" and "CODE_SIGNING_ALLOWED=NO" in build
        assert not any("signing-guard" in arg for arg in build)
    else:
        assert build[:4] == ["lockf", "-k", "-t", "900"]
        assert build[5:7] == [str(fake_root / "scripts/signing-guard.sh"), "xcodebuild"]
        assert streams[1] is None  # guard wait/stop messages reach the terminal, not only the log
    assert len(calls) == 2
    assert not destination.exists()


def test_a_mac_that_stays_locked_gives_up_the_build_turn_after_two_minutes(tmp_path):
    env = fake_tools(tmp_path, ['"CGSSessionScreenIsLocked" = Yes'])
    result = guarded(env)
    assert result.returncode == 80, result.stderr
    assert len((tmp_path / "waited").read_text().splitlines()) == 24  # 24 polls, 5 s apart (#77)
    assert "Mac locked, gave up the build turn" in result.stderr
    assert not (tmp_path / "builds.jsonl").exists()
    with pytest.raises(ProcessLookupError):
        os.kill(json.loads((tmp_path / "caffeinate.json").read_text())["pid"], 0)


LOCKED = '"CGSSessionScreenIsLocked" = Yes'


def key_args(tmp_path, path=None, key_id="FAKEKEYID", issuer="fake-issuer"):
    """The three App Store Connect key flags, with a made-up key file (never a real key)."""
    if path is None:
        path = tmp_path / "AuthKey_FAKE.p8"
        path.write_text("not a real key\n")
    args = []
    if path is not False:
        args += ["-authenticationKeyPath", str(path)]
    if key_id:
        args += ["-authenticationKeyID", key_id]
    if issuer:
        args += ["-authenticationKeyIssuerID", issuer]
    return args


def test_keyed_build_on_a_locked_mac_starts_at_once(tmp_path):
    # The locked-screen failure is Xcode's Apple ID keychain read (#53); a keyed build never makes it.
    env = fake_tools(tmp_path, [LOCKED])
    args = ["-allowProvisioningUpdates", *key_args(tmp_path)]
    result = guarded(env, *args)
    assert result.returncode == 0, result.stderr
    assert not (tmp_path / "waited").exists()
    assert [json.loads(x) for x in (tmp_path / "builds.jsonl").read_text().splitlines()] == [args]
    assert "App Store Connect key" in result.stderr


@pytest.mark.parametrize("missing", ["path", "id", "issuer", "unreadable"])
def test_incomplete_or_unreadable_key_still_waits_for_an_unlock(tmp_path, missing):
    env = fake_tools(tmp_path, [LOCKED, LOCKED, '"CGSSessionScreenIsLocked" = No'])
    kwargs = {"path": False} if missing == "path" else {"key_id": ""} if missing == "id" else \
        {"issuer": ""} if missing == "issuer" else {"path": tmp_path / "missing.p8"}
    result = guarded(env, "-allowProvisioningUpdates", *key_args(tmp_path, **kwargs))
    assert result.returncode == 0, result.stderr
    assert (tmp_path / "waited").read_text().splitlines() == ["wait", "wait"]
    assert "incomplete App Store Connect key" in result.stderr


def test_keyed_build_still_stops_on_account_loss(tmp_path):
    env = fake_tools(tmp_path, [LOCKED])
    env.update(GUARD_TEST_OUTPUT="error: No Accounts: Add a new account\n** BUILD SUCCEEDED **")
    result = guarded(env, "-allowProvisioningUpdates", *key_args(tmp_path))
    assert result.returncode == 78
    assert "do not retry or install" in result.stderr


def test_keyed_build_on_an_unlocked_mac_builds_without_the_locked_note(tmp_path):
    env = fake_tools(tmp_path, ['"CGSSessionScreenIsLocked" = No'])
    result = guarded(env, *key_args(tmp_path))
    assert result.returncode == 0, result.stderr
    assert "App Store Connect key" not in result.stderr


def test_keyed_build_that_succeeds_ignores_the_credentials_noise(tmp_path):
    # Proved 2026-12-01: a locked keyed export logged "Failed to load credentials" yet succeeded, and the account stayed.
    env = fake_tools(tmp_path, [LOCKED])
    env.update(GUARD_TEST_OUTPUT="DVTDeveloperAccountManager:critical Failed to load credentials\n** EXPORT SUCCEEDED **")
    result = guarded(env, "-allowProvisioningUpdates", *key_args(tmp_path))
    assert result.returncode == 0, result.stderr
    assert "account access failed" not in result.stderr


def test_keyed_build_that_fails_with_credentials_message_stops(tmp_path):
    env = fake_tools(tmp_path, [LOCKED])
    env.update(GUARD_TEST_OUTPUT="DVTDeveloperAccountManager:critical Failed to load credentials\n"
               "error: No profiles for 'com.example.app' were found", GUARD_TEST_EXIT="65")
    result = guarded(env, "-allowProvisioningUpdates", *key_args(tmp_path))
    assert result.returncode == 78
    assert "do not retry or install" in result.stderr


# Story 029: the guard adds the Mac's key to a provisioning build that names none.

def mac_key(tmp_path, key_id="MACKEYID01", issuer="mac-issuer-01", where=None):
    """A made-up key in the Mac-wide BugKit file under the test's HOME (never a real key)."""
    folder = where or tmp_path / "keys"
    folder.mkdir(parents=True, exist_ok=True)
    key = folder / "AuthKey_MAC.p8"
    key.write_text("not a real key\n")
    config = tmp_path / ".config/bug-kit"
    config.mkdir(parents=True, exist_ok=True)
    (config / "asc-key.local").write_text(f"ASC_KEY_ID={key_id}\nASC_ISSUER_ID={issuer}\nASC_KEY_PATH={key}\n")
    return key


def builds(tmp_path):
    return [json.loads(x) for x in (tmp_path / "builds.jsonl").read_text().splitlines()]


def test_the_macs_key_goes_right_after_allow_provisioning_updates(tmp_path):
    env = fake_tools(tmp_path, ['"CGSSessionScreenIsLocked" = No'])
    key = mac_key(tmp_path)
    result = guarded(env, "-scheme", "App", "-allowProvisioningUpdates", "-allowProvisioningDeviceRegistration", "build")
    assert result.returncode == 0, result.stderr
    assert builds(tmp_path) == [["-scheme", "App", "-allowProvisioningUpdates",
                                 "-authenticationKeyPath", str(key.resolve()), "-authenticationKeyID", "MACKEYID01",
                                 "-authenticationKeyIssuerID", "mac-issuer-01",
                                 "-allowProvisioningDeviceRegistration", "build"]]
    assert "provisioning with the App Store Connect key" in result.stderr
    for secret in ("MACKEYID01", "mac-issuer-01", "AuthKey_MAC"):
        assert secret not in result.stderr


def test_the_key_from_the_environment_is_used_too(tmp_path):
    env = fake_tools(tmp_path, ['"CGSSessionScreenIsLocked" = No'])
    key = tmp_path / "env-key/AuthKey_ENV.p8"
    key.parent.mkdir()
    key.write_text("not a real key\n")
    env.update(ASC_KEY_ID="ENVKEY", ASC_ISSUER_ID="env-issuer", ASC_KEY_PATH=str(key))
    result = guarded(env, "-allowProvisioningUpdates", "build")
    assert result.returncode == 0, result.stderr
    assert builds(tmp_path)[0][1:7] == ["-authenticationKeyPath", str(key.resolve()), "-authenticationKeyID", "ENVKEY",
                                        "-authenticationKeyIssuerID", "env-issuer"]


def test_a_locked_mac_with_the_macs_key_builds_at_once(tmp_path):
    env = fake_tools(tmp_path, [LOCKED])
    mac_key(tmp_path)
    result = guarded(env, "-allowProvisioningUpdates", "build")
    assert result.returncode == 0, result.stderr
    assert not (tmp_path / "waited").exists()
    assert "-authenticationKeyID" in builds(tmp_path)[0]


@pytest.mark.parametrize("case", ["no-provisioning", "own-key", "no-key", "turned-off", "unreadable", "in-checkout"])
def test_the_command_runs_as_given(tmp_path, case):
    env = fake_tools(tmp_path, ['"CGSSessionScreenIsLocked" = No'])
    args = ["-allowProvisioningUpdates", "build"]
    if case != "no-key":
        key = mac_key(tmp_path)
    if case == "no-provisioning":
        args = ["build"]
    elif case == "own-key":
        args = ["-allowProvisioningUpdates", *key_args(tmp_path), "build"]
    elif case == "turned-off":
        env["BUGKIT_ASC_KEY"] = "0"
    elif case == "unreadable":
        key.unlink()
    elif case == "in-checkout":
        repo = tmp_path / "checkout"
        repo.mkdir()
        subprocess.run(["git", "init", "-q", str(repo)], check=True)
        mac_key(tmp_path, where=repo)
    result = guarded(env, *args)
    assert result.returncode == 0, result.stderr
    assert builds(tmp_path) == [args]
    assert "provisioning with the App Store Connect key" not in result.stderr


def test_turned_off_on_a_locked_mac_waits_like_any_unkeyed_build(tmp_path):
    env = fake_tools(tmp_path, [LOCKED, '"CGSSessionScreenIsLocked" = No'])
    mac_key(tmp_path)
    env["BUGKIT_ASC_KEY"] = "0"
    result = guarded(env, "-allowProvisioningUpdates", "build")
    assert result.returncode == 0, result.stderr
    assert (tmp_path / "waited").read_text().splitlines() == ["wait"]


def test_an_unkeyed_build_that_loses_the_account_says_to_use_the_key(tmp_path):
    env = fake_tools(tmp_path, ['"CGSSessionScreenIsLocked" = No'])
    env.update(GUARD_TEST_OUTPUT="error: No Accounts: Add a new account", GUARD_TEST_EXIT="65")
    result = guarded(env, "-allowProvisioningUpdates", "build")
    assert result.returncode == 78
    assert "do not retry or install" in result.stderr
    assert "App Store Connect key" in result.stderr and "~/.config/bug-kit/asc-key.local" in result.stderr


def test_a_keyed_build_that_loses_the_account_names_the_keys_role(tmp_path):
    env = fake_tools(tmp_path, ['"CGSSessionScreenIsLocked" = No'])
    mac_key(tmp_path)
    env.update(GUARD_TEST_OUTPUT="error: No Accounts: Add a new account", GUARD_TEST_EXIT="65")
    result = guarded(env, "-allowProvisioningUpdates", "build")
    assert result.returncode == 78
    assert "role" in result.stderr
    assert "MACKEYID01" not in result.stderr


@pytest.mark.parametrize("source", ["injected", "caller"])
def test_the_keys_values_never_reach_the_builds_output(tmp_path, source):
    env = fake_tools(tmp_path, ['"CGSSessionScreenIsLocked" = No'])
    env.update(GUARD_TEST_ECHO_ARGS="1")
    if source == "injected":
        key = mac_key(tmp_path)
        secrets = ["MACKEYID01", "mac-issuer-01", str(key), str(key.resolve())]
        result = guarded(env, "-allowProvisioningUpdates", "build")
    else:
        key = tmp_path / "own/AuthKey_OWN.p8"
        key.parent.mkdir()
        key.write_text("not a real key\n")
        secrets = ["OWNKEYID", "own-issuer", str(key), str(key.resolve())]
        result = guarded(env, "-allowProvisioningUpdates", *key_args(tmp_path, path=key, key_id="OWNKEYID",
                                                                     issuer="own-issuer"), "build")
    assert result.returncode == 0, result.stderr
    assert "-authenticationKeyID" in builds(tmp_path)[0]
    assert "Command line invocation" in result.stdout and "-authenticationKeyID <redacted>" in result.stdout
    for secret in secrets:
        assert secret not in result.stdout + result.stderr


@pytest.mark.parametrize("injected", [False, True])
def test_a_keyed_compile_error_on_a_locked_mac_is_a_build_failure_not_account_loss(tmp_path, injected):
    # A locked Mac makes xcodebuild log "Failed to load credentials" in every keyed build, so that line in a build
    # that failed to compile is not account loss: the build's own status comes back and it may be fixed and retried.
    env = fake_tools(tmp_path, [LOCKED])
    env.update(GUARD_TEST_OUTPUT="DVTDeveloperAccountManager:critical Failed to load credentials\n"
               "Foo.swift:3:5: error: cannot find 'bar' in scope\n** BUILD FAILED **", GUARD_TEST_EXIT="65")
    if injected:
        mac_key(tmp_path)
        args = ["-allowProvisioningUpdates", "build"]
    else:
        args = ["-allowProvisioningUpdates", *key_args(tmp_path), "build"]
    result = guarded(env, *args)
    assert result.returncode == 65, result.stderr
    assert "account access failed" not in result.stderr
    assert not (tmp_path / "waited").exists()


@pytest.mark.parametrize("line", ["Foo.swift:3:5: error: value of type 'Session' has no member 'accountID'",
                                  "Foo.swift:4:9: error: cannot find 'CredentialStore' in scope",
                                  "Foo.swift:5:1: error: missing argument for parameter 'token' in call to authenticate(token:)",
                                  "Foo.swift:6:2: error: cannot find 'signingCertificate' in scope",
                                  "Foo.m:1:9: fatal error: 'Account Kit/Account.h' file not found"])
def test_a_keyed_compile_error_naming_account_words_on_a_locked_mac_is_not_account_loss(tmp_path, line):
    # Swift errors about identifiers such as accountID are compile errors, not Xcode's signing diagnostics.
    env = fake_tools(tmp_path, [LOCKED])
    env.update(GUARD_TEST_OUTPUT="DVTDeveloperAccountManager:critical Failed to load credentials\n" + line
               + "\n** BUILD FAILED **", GUARD_TEST_EXIT="65")
    mac_key(tmp_path)
    result = guarded(env, "-allowProvisioningUpdates", "build")
    assert result.returncode == 65, result.stderr
    assert "account access failed" not in result.stderr


@pytest.mark.parametrize("line", ["error: No profiles for 'com.example.app' were found",
                                  'error: No signing certificate "iOS Development" found',
                                  'error: Provisioning profile "iOS Team Provisioning Profile: com.example.app" '
                                  "doesn't include the iCloud capability.",
                                  'error: Signing for "App" requires a development team.',
                                  "error: exportArchive: No signing certificate \"iOS Distribution\" found",
                                  "error: There are no accounts registered with Xcode.",
                                  'error: "App" requires a provisioning profile. Select a provisioning profile in the '
                                  "Signing & Capabilities editor.",
                                  'error: exportArchive: "App.app" requires a provisioning profile with the iCloud feature.',
                                  "error: Failed to create provisioning profile."])
def test_a_keyed_build_that_fails_on_signing_with_the_credentials_line_stops(tmp_path, line):
    env = fake_tools(tmp_path, [LOCKED])
    env.update(GUARD_TEST_OUTPUT="DVTDeveloperAccountManager:critical Failed to load credentials\n" + line,
               GUARD_TEST_EXIT="65")
    result = guarded(env, "-allowProvisioningUpdates", *key_args(tmp_path), "build")
    assert result.returncode == 78
    assert "do not retry or install" in result.stderr
