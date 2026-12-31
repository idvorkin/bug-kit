# Keeping automatic signing working

## The model

- **The projects use automatic signing.** XcodeGen `project.yml` sets `DEVELOPMENT_TEAM: <team-id>` and `CODE_SIGN_STYLE: Automatic`.
- **No fastlane and no hand-made profile.** By default the only credential is the Apple ID session that the Xcode app holds. An app's recipe may instead pass an App Store Connect API key to `xcodebuild` (see [Signing on a locked Mac with a key](#signing-on-a-locked-mac-with-a-key)).
- **Profiles are cached** in `~/Library/Developer/Xcode/UserData/Provisioning Profiles/`. The older `~/Library/MobileDevice/Provisioning Profiles/` is empty on current Xcode.

## Which builds need the account

**No account needed:**
- **Covered builds.** When the cached profiles already cover the device and every entitlement, `-allowProvisioningUpdates` changes nothing and the build signs offline.
- **New plain bundle ids.** The wildcard "iOS Team Provisioning Profile: *" covers a brand-new bundle id with no special capabilities.

**Account needed:** anything that changes the developer portal:
- a device that is not in the profile yet (the first build for a new iPad);
- a new capability or entitlement: iCloud, App Groups, HealthKit.

Without the account these fail with:

```
error: No Accounts: Add a new account in Accounts settings.
error: Provisioning profile "iOS Team Provisioning Profile: <bundle-id>" doesn't include the <X> capability.
error: Provisioning profile "…" doesn't support the iCloud.<bundle-id> iCloud Identifier.
error: Provisioning profile "…" doesn't support the group.<bundle-id> App Group
```

The apps hit each of these:
- EA, the iCloud container for sync (EA #209/#211), and HealthKit for the watch;
- CG, a new App Group;
- both, a new iPad.

## Checking whether the account is there

- **The only reliable check is one device build that needs the portal.** Grep its output for `No Accounts`.
- **Don't trust `defaults read com.apple.dt.Xcode DVTDeveloperAccountManagerAppleIDLists`.** In Xcode 27 it listed the account while builds failed with No Accounts, and it was empty while a build signed and registered a new device.
- **Do not dump keychain credentials.** Xcode 27 uses the data-protection keychain service
  `com.apple.dt.Xcode.KeychainService`; locked-screen reads can be denied with `-25308`.
- **When reading Xcode's unified log,** use `/usr/bin/log`, because in zsh `log` is a builtin. Read it within the hour. Filter out token, session, password and authorization lines before writing anything down: one search once captured a live session token. The header names to drop are `X-Apple-GS-Token` and `DSESSIONID` (CG), as in `/usr/bin/log show … | grep -v -i -E 'X-Apple-GS-Token|DSESSIONID|token|password|authorization'`.

## Fixing it

0. **First, use the key** ([story 029](#every-signing-build-uses-the-key-story-029)): put `ASC_KEY_ID`, `ASC_ISSUER_ID`
   and `ASC_KEY_PATH` in `~/.config/bug-kit/asc-key.local` (mode 0600, the `.p8` outside every repository). Every
   guarded build then signs without the account, and the steps below are only for what the key's role can't do.
1. Have the person sign in at **Xcode › Settings › Accounts**. There is no command-line sign-in.
2. Unlock the Mac, then run the build that needs the portal, **first and alone** (`BUGKIT_SIGN_ALONE=1`, which
   `--register` sets), through `scripts/signing-guard.sh`, with `BUGKIT_ASC_KEY=0` so the guard doesn't swap the account for the key again
   (`BUGKIT_ASC_KEY=0 scripts/deploy-all.sh <app> --register <device>`). It registers the device or adds the
   capability, and Xcode caches the new profile.
3. From then on, builds that need no new portal change keep working even if the account drops again. The iCloud capability is the usual case: one signing build after sign-in, then cached-profile builds work.

The driver analysis in [BugKit #53](https://github.com/idvorkin/bug-kit/issues/53) attributes the repeated
2026-10-11/12 account losses to provisioning builds while the Mac was locked. On 10-12 the screen locked
at 18:28:16; a lone unsandboxed signing build at 18:36:40 encountered a denied data-protection keychain
read (`-25308`) and Xcode discarded the account. Unlocking afterward did not restore it. Concurrency,
sandboxing, defaults writes and token expiry were ruled out for that incident. The guard keeps
builds that use the Apple ID one at a time; that does not make a locked-screen build safe.

## No provisioning builds while the Mac is locked

The one exception is a build that signs with an App Store Connect key instead of Xcode's Apple ID ([below](#signing-on-a-locked-mac-with-a-key)); everything here holds for every other build.

Every app's signing recipe must run the shared guard, which holds `xcode-signing.lock` itself while such a build waits
and runs ([which lock a build takes](deploying.md#which-lock-a-build-takes)). Cached profiles do
not exempt a command that passes `-allowProvisioningUpdates`: it can still read the account keychain. The guard checks
`ioreg -n Root -d1` for `"CGSSessionScreenIsLocked" = Yes` and waits up to 2 minutes for the person to unlock the
Mac before starting the build. If the Mac is still locked, it exits 80 with "Mac locked, gave up the build turn" and
builds nothing, so it releases the signing lock instead of holding back every other build without the key; unlock the
Mac and requeue. It runs `caffeinate -d -w $$` for its lifetime, including the build, then cleans up the
assertion. `caffeinate -i` alone does not prevent display sleep and the immediate screen lock. The guard
refuses to start if the lock-state query fails or the display assertion process exits.

One-line adoption in each app's existing device recipe, which must run whole (generation, build, install,
launch) under the app's own install lock ([the device build](deploying.md#the-device-build)): prefix only the build,
and install only after it succeeds (substitute its BugKit checkout and build args):

```sh
out=$("$BUG_KIT/scripts/signing-guard.sh" xcodebuild <existing-build-args>) || exit $?   # inside the app's lock
```

`scripts/deploy-all.sh` and the signed `python3 scripts/build-cloudkit-reader.py` path invoke the guard and take
their locks themselves; calling recipes add none. The unsigned reader path needs no guard.

If build output contains **No Accounts** or **Failed to load credentials**, the guard returns 78 even if
the command reports success (for a keyed build, "Failed to load credentials" counts only alongside a signing error, [below](#signing-on-a-locked-mac-with-a-key)). Stop, tell the person, and never retry or install automatically. The person
must unlock and check **Xcode › Settings › Accounts**; sign in again only if needed, then explicitly
request a new guarded attempt. The guard's message also says what to change: an unkeyed build should sign with the
App Store Connect key ([below](#every-signing-build-uses-the-key-story-029)); a keyed build should check the key's role.
Other build failures keep their original nonzero exit status.

The display assertion prevents automatic display sleep; it cannot override a person manually locking
the screen during a build. A build through Xcode's Apple ID needs the Mac left unlocked until signing
finishes. Only that kind does: a build with the App Store Connect key signs on a locked Mac
([below](#signing-on-a-locked-mac-with-a-key)). Host checks use fake ioreg, caffeinate and build tools. The real
`=Yes` wait/unlock behavior and display assertion remain to verify at the next signing build, without starting
a provisioning build while locked.

## Signing on a locked Mac with a key

What else a locked Mac, iPhone or iPad can do: [the shared reference](https://github.com/idvorkin/chop-conventions/blob/main/skills/ios-codev/locked-mac.md). This section is how BugKit's guard signs there.

The locked-screen failure (#53) is Xcode's read of its Apple ID from the data-protection keychain. A build that
authenticates with an **App Store Connect API key** instead never makes that read, so the guard lets it start
on a locked Mac. **Proved 2026-12-01:** with the screen locked, a keyed
`xcodebuild -exportArchive -allowProvisioningUpdates` succeeded and produced a signed .ipa (codesign from the login
keychain works locked, so no separate build keychain is needed), and after the unlock an ordinary unkeyed export
still succeeded, so the account was not dropped. xcodebuild did log `Failed to load credentials … missing
Xcode-Username` during the keyed run; for a keyed build that succeeds, the guard treats that line as noise.

**The contract.** The guard treats a build as keyed only when its arguments carry all three of
`-authenticationKeyPath <file>` (readable), `-authenticationKeyID <id>` and `-authenticationKeyIssuerID <id>`,
the flags `xcodebuild -allowProvisioningUpdates` accepts in place of an Xcode account. A partial key or an
unreadable file is reported and treated as unkeyed: it waits for an unlock as before. Exit 78 still applies to
every build on "No Accounts"; "Failed to load credentials" stops an unkeyed build, and a keyed build only when it
failed with an `error:` line about signing (a provisioning profile, "No profiles for", a signing certificate, a
development team, an account). A keyed build that succeeded, or failed to compile, logs the credentials line on a
locked Mac too: it keeps its own exit status, so a compile error is reported as one and can be fixed and retried.

**The key.** A **team** key: Apple's docs say individual keys can't use the provisioning API. Only an Admin
account creates team keys; give it the smallest role that lets `xcodebuild` update profiles. The `.p8`
downloads once; keep it outside every repository, readable only by its owner (mode 0600). Its id and issuer id
are not secrets in themselves, but keep all three off chat threads and out of commits.

### Every signing build uses the key (story 029)

Since 2026-12-14 the guard adds the key itself: when a build command passes `-allowProvisioningUpdates`
and names no `-authenticationKey*` flag, the guard loads the key (`scripts/asc-key.sh`: `ASC_KEY_ID`,
`ASC_ISSUER_ID` and `ASC_KEY_PATH` in the environment, else `~/.config/bug-kit/asc-key.local`, KEY=value lines,
mode 0600) and puts the three flags right after `-allowProvisioningUpdates`. It says
`signing_guard: provisioning with the App Store Connect key, not Xcode's Apple ID` and never prints the values: it
replaces them with `<redacted>` in the build's output (Xcode echoes its command line), so logs and callers never see
them. So every app's device
recipe and `deploy-all.sh` sign with the key once the Mac has that file, with no change to the recipe; a build that
passes its own key (`ota-build.sh`, an app's `ota`/`testflight`) is left as it is. Without a usable key nothing
changes. `BUGKIT_ASC_KEY=0` turns it off for one build, for the case that really needs the account (signing in again,
then one build first and alone, with `BUGKIT_SIGN_ALONE=1`).

**What the key path reads.** Probed 2026-12-14 on a Mac with Xcode's account list empty: an incremental device
build of an app for the iPad, carrying the key, went through the guard to `BUILD SUCCEEDED`. Its unified log
(`/usr/bin/log show --predicate 'processID == <xcodebuild pid>'`, filtered as above) has no line from
`DVTDeveloperAccountManager`, no `com.apple.dt.Xcode.KeychainService`, no `Xcode-Username` and no `-25308`. Its only
security traffic is the file-based login keychain (CSSM), where codesign finds its identity. That build's cached
profiles already covered the iPad, so it didn't contact the portal; a build that does (a new device or entitlement)
authenticates with the key's JWT. The 12-01 locked export still logged `Failed to load credentials … missing
Xcode-Username`: xcodebuild may look for an account and log the miss, but it doesn't need the account, and a missing
account doesn't fail it. The locked-screen wait stays for every unkeyed build. Keyed builds have skipped it since
story 028. With the key in place, a locked screen no longer puts the account at risk, because the build never asks
the data-protection keychain for it.

**The key's role** still bounds what it can do: a **Developer** key provisions development profiles for devices
already registered. Registering a new device (`--register`) or a distribution export may need App Manager or Admin.
If a keyed build stops on "No Accounts", the key's role is the first thing to check.

**Codesign itself** uses the identity in the login keychain. Check `security show-keychain-info` on it: a
keychain that locks on sleep or after a timeout would fail codesign on a locked Mac even with the key. A login
keychain set to `no-timeout` stays unlocked while the person is logged in.

## Don'ts

- **Don't strip entitlements from `project.yml` to get a build through.** The app then ships without the capability: a widget showed only its placeholder. A new device still fails, because it is in no cached profile (CG, 2026-10-06/07).
- **Don't clear the cached profiles while the account is unreliable.** Builds that work would start failing.
- **Don't run a build that adds a device or a capability beside another signing build**: `BUGKIT_SIGN_ALONE=1` keeps it alone ([deploying.md](deploying.md#which-lock-a-build-takes)). Builds without the key go one at a time; the guard sees to it.

## A new device

1. Find it in `xcrun devicectl list devices`. Keep its id out of the repo: use a gitignored file or none at all, because the scripts here find devices by model.
2. Build once, alone (`--register` waits for the other signing builds and holds back later ones), with that device as the destination and `-allowProvisioningDeviceRegistration`: `scripts/deploy-all.sh <app> --register <device>`. That uses the key; if its role can't register a device, sign the account in and turn the key off for this one build: `BUGKIT_ASC_KEY=0 scripts/deploy-all.sh <app> --register <device>`.
3. From then on, normal builds and installs cover it.

## Simulator builds

Simulator builds need no team:
- EA uses `CODE_SIGNING_ALLOWED=NO`.
- CG uses `CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual`, "signed to run locally, not unsigned": HealthKit refuses an app without its entitlement, even on the simulator.
- A Mac app built ad hoc (`codesign --force --sign -`) loses its Accessibility grant at every rebuild.

## Mac apps signed ad hoc

- **Every rebuild changes an ad-hoc signature, and macOS may ask for camera, microphone or screen-recording access again.** TCC ties the grant to the signature. When relaunching a rebuilt Mac app, tell the person a permission prompt may be waiting. Otherwise the app looks frozen on a blank camera (MM AGENTS.md).
