"""Host-only signing checks: every OS/build command is fake; no signing or display changes."""
import contextlib
import fcntl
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


# Ends a test that hangs, and measures nothing: starting a program takes a second or more on a Mac busy with other builds.
HANGS = 60


def guarded(env, *args):
    return subprocess.run([str(GUARD), "fake-build", *args], env=env, cwd=env["GUARD_TEST_ROOT"],
                          capture_output=True, text=True, timeout=HANGS)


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
def test_reader_signed_path_wraps_guard_holds_its_folder_and_stops_before_install(tmp_path, monkeypatch, unsigned):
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
        folder = fake_root / "DerivedData/CloudKitReader/bugkit-build.lock"
        with folder.open() as other, pytest.raises(BlockingIOError):  # two builds in one folder stop each other
            fcntl.flock(other, fcntl.LOCK_EX | fcntl.LOCK_NB)
        return subprocess.CompletedProcess(args, 0 if args[0] == "xcodegen" else 78)

    monkeypatch.setattr(module.subprocess, "run", fake_run)
    assert module.main() == 78
    build = calls[1]
    if unsigned:
        assert build[0] == "xcodebuild" and "CODE_SIGNING_ALLOWED=NO" in build
        assert not any("signing-guard" in arg for arg in build)
    else:
        assert build[:2] == [str(fake_root / "scripts/signing-guard.sh"), "xcodebuild"]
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


# "Test it, then remove the lock" (Igor, 2026-12-30): two builds signed with the key at the same moment broke nothing, so
# only a build that would use the Apple ID takes the Mac-wide signing lock, and one that adds a device or a capability,
# which was not tried beside another, stays alone. Real kernel locks under a temporary HOME; the builds are fake.

UNLOCKED = '"CGSSessionScreenIsLocked" = No'


def lock_file(tmp_path, name):
    path = tmp_path / "tmp/agent/locks" / f"{name}.lock"
    path.parent.mkdir(parents=True, exist_ok=True)
    return path


@contextlib.contextmanager
def held_elsewhere(path, mode="EX"):
    """A process beside the build holds the lock: one that this process held would count as the build's own caller's."""
    script = ("import fcntl, sys; f = open(sys.argv[1], 'a'); fcntl.flock(f, getattr(fcntl, 'LOCK_' + sys.argv[2])); "
              "print('held', flush=True); sys.stdin.read()")
    with subprocess.Popen([sys.executable, "-c", script, str(path), mode], stdin=subprocess.PIPE,
                          stdout=subprocess.PIPE, text=True) as holder:
        assert holder.stdout.readline() == "held\n"
        yield
        holder.stdin.close()


def lock_env(tmp_path, build):
    """The guard's fakes, a build that reports who else could lock what, and the arguments for one kind of build."""
    env = fake_tools(tmp_path, [UNLOCKED])
    env["BUG_KIT_SIGNING_WAIT"] = "1"
    tool(tmp_path / "bin", "fake-build", '''import fcntl, json, os, sys
with open(os.path.join(os.environ["GUARD_TEST_ROOT"], "builds.jsonl"), "a") as f:
    f.write(json.dumps(sys.argv[1:]) + "\\n")
for name in ("xcode-signing", "signing-alone"):
    with open(os.path.join(os.environ["HOME"], "tmp/agent/locks", name + ".lock"), "a") as f:
        state = "held"
        for mode, answer in ((fcntl.LOCK_SH, "shared"), (fcntl.LOCK_EX, "free")):
            try:
                fcntl.flock(f, mode | fcntl.LOCK_NB)
                state = answer
            except BlockingIOError:
                pass
    print(name, state)
''')
    if "alone" in build:
        env["BUGKIT_SIGN_ALONE"] = "1"
    if "keyed" in build.split():
        mac_key(tmp_path)
    return env


@pytest.mark.parametrize("build,signing,alone", [
    ("keyed", "free", "shared"),
    ("with no key", "held", "shared"),
    ("keyed alone", "held", "held"),
])
def test_which_signing_locks_a_build_holds_while_it_runs(tmp_path, build, signing, alone):
    env = lock_env(tmp_path, build)
    lock_file(tmp_path, "xcode-signing")
    result = guarded(env, "-allowProvisioningUpdates")
    assert result.returncode == 0, result.stderr
    assert result.stdout.splitlines() == [f"xcode-signing {signing}", f"signing-alone {alone}"]


@pytest.mark.parametrize("build,busy,mode,starts", [
    ("keyed", "xcode-signing", "EX", True),  # another app's install recipe, or a build with the Apple ID
    ("keyed", "signing-alone", "SH", True),  # another keyed build
    ("keyed", "signing-alone", "EX", False),  # a build that adds a device
    ("with no key", "xcode-signing", "EX", False),
    ("keyed alone", "xcode-signing", "EX", False),
    ("keyed alone", "signing-alone", "SH", False),
])
def test_what_a_build_waits_for(tmp_path, build, busy, mode, starts):
    env = lock_env(tmp_path, build)
    with held_elsewhere(lock_file(tmp_path, busy), mode):
        result = guarded(env, "-allowProvisioningUpdates")
    assert result.returncode == (0 if starts else 75), result.stderr
    assert ("signing-alone" in result.stdout) == starts  # the build ran, or nothing was built
    assert ("nothing built" in result.stderr) != starts


@pytest.mark.parametrize("build", ["with no key", "keyed alone"])
@pytest.mark.parametrize("caller", ["recipe", "ota-build"])
def test_a_lock_the_caller_holds_already_is_not_waited_for(tmp_path, build, caller):
    env = lock_env(tmp_path, build)
    command = [str(GUARD), "fake-build", "-allowProvisioningUpdates"]
    if caller == "recipe":  # an app's recipe from before the guard took the lock itself
        command = ["lockf", "-k", str(lock_file(tmp_path, "xcode-signing")), *command]
    else:
        locks = ROOT / "scripts/signing-locks.sh"
        command = ["/bin/bash", "-c", '. "$0" && signing_locks_take 0 && "$@"', str(locks), *command]
    result = subprocess.run(command, env=env, cwd=tmp_path, capture_output=True, text=True, timeout=HANGS)
    assert result.returncode == 0, result.stderr
    assert "xcode-signing held" in result.stdout


def started(env, *command, **kwargs):
    return subprocess.Popen(command, env=env, cwd=env["GUARD_TEST_ROOT"], stdout=subprocess.PIPE,
                            stderr=subprocess.PIPE, text=True, **kwargs)


def until_it_waits_or_ends(run):
    return any("waiting up to" in line for line in run.stderr)


def alone_and_later(env):
    """A build that must sign alone, once it waits for the one that runs, and then a keyed one, once it waits or ended."""
    env = {**env, "BUG_KIT_SIGNING_WAIT": str(HANGS)}
    alone = started({**env, "BUGKIT_SIGN_ALONE": "1"}, str(GUARD), "fake-build", "alone", "-allowProvisioningUpdates")
    assert until_it_waits_or_ends(alone)
    later = started(env, str(GUARD), "fake-build", "later", "-allowProvisioningUpdates")
    until_it_waits_or_ends(later)
    return alone, later


def test_a_later_build_waits_for_one_that_waits_to_sign_alone(tmp_path):
    """The intent: a run that adds a device or a capability stays alone, and later builds wait for it (story 03)."""
    env = lock_env(tmp_path, "keyed")
    with held_elsewhere(lock_file(tmp_path, "signing-alone"), "SH"):
        runs = alone_and_later(env)
    assert [run.wait(timeout=HANGS) for run in runs] == [0, 0]
    assert [build[0] for build in builds(tmp_path)] == ["alone", "later"]


def test_a_running_builds_own_guard_goes_ahead_of_one_that_waits_to_sign_alone(tmp_path):
    """The intent: a run that adds a device or a capability stays alone, so it waits for the builds that run (story 03).
    ota-build.sh holds signing-alone.lock before it starts the guard: a guard that waited behind the other would never end."""
    env = lock_env(tmp_path, "keyed")
    script = '. "$0" && signing_locks_take 0 && echo held && read -r && "$@"'
    running = started(env, "/bin/bash", "-c", script, str(ROOT / "scripts/signing-locks.sh"),
                      str(GUARD), "fake-build", "running", "-allowProvisioningUpdates", stdin=subprocess.PIPE)
    assert running.stdout.readline() == "held\n"
    runs = alone_and_later(env)
    _, errors = running.communicate("\n", timeout=HANGS)
    assert running.returncode == 0, errors
    assert [run.wait(timeout=HANGS) for run in runs] == [0, 0]
    assert [build[0] for build in builds(tmp_path)] == ["running", "alone", "later"]
