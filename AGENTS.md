# Working in BugKit

BugKit is the shared repository for all of the apps. Besides the library, it holds the practices every app follows (README, "Shared practices for every app"). When a bug or practice found in one app applies to all of them, it belongs here.

Use Beads for all repository task tracking. Run `bd prime` at the start of a session and after context recovery, then `bd ready` or `bd list --status=in_progress`. Create a bead before new work, mark it `in_progress`, and close it only after the work and its required validation are complete. Link related GitHub issues with `--external-ref`; GitHub remains the intake for reports and the review surface for PRs.

All git worktrees share the main checkout's Beads database. Issue data lives in Dolt, outside code branches; `.beads/config.yaml` and `.beads/metadata.json` are tracked configuration. Use `bd dolt pull` and `bd dolt push` to sync issue data. JSONL exports are optional interchange files, not backups or the source of truth.

Every code or config change (including `.no-mistakes.yaml`, CI, entitlements and project settings) goes through no-mistakes before merge. Keep its pipeline fixes, follow its branch-sync instructions, and merge only after required checks pass, and as the merge rule in chop-conventions `dev-inner-loop/guardrails.md` says. Do not bypass it with a direct push. Docs-only changes skip the pipeline: README or docs text, a story Status line naming a commit, or a ledger row, whether a follow-up commit or its own PR, is pushed straight to the branch on `origin` (`git push origin <branch>`, not the no-mistakes remote). A follow-up that only names a commit or updates a status needs no new Codex round.

Simulators are shared across repos by lock, not by waiting for none (bug-9b5, docs/ops/simulators.md): each repo boots only its own named simulator, through `scripts/with-simulator.sh <name> -- <command>`, which holds that simulator's lock, keeps the Mac's booted count at its cap (one per 12 GB, at most four, or `BUILD_LANES`), and shuts down only booted simulators no run holds. Never shut down a simulator another run holds.

Several heavy jobs run at once, as many as the Mac's CPU and memory hold: a build waits for no turn and takes no `build.lock`. Signing builds run side by side too, when they carry the App Store Connect key. Run every one as `"$BUG_KIT/scripts/signing-guard.sh" xcodebuild ... -allowProvisioningUpdates`, and install only after the guard succeeds. The guard takes the Mac-wide signing lock itself, and only for a build without the key or one that must sign alone; never wrap a build in `xcode-signing.lock`. An install recipe holds its own app's lock from generation to launch, and the device's lock while it installs (docs/ops/deploying.md, "Which lock a build takes"). Run a build that adds a device or a capability with `BUGKIT_SIGN_ALONE=1`. A build that carries an App Store Connect key (all three `-authenticationKey*` flags) is not held back by a locked screen (docs/ops/signing.md, "Signing on a locked Mac with a key").

Run any simulator or live test through `scripts/with-simulator.sh` on this repo's own simulator: it waits for room, never takes another run's simulator and shuts yours down when the step ends. Bound test commands. Avoid unbounded `tail -f` watchers. Use `/bin/ls` or `rg` instead of the inherited `ls` alias.

One pipeline run per train: finish the whole stack before the first push. Do not push while a run is in flight unless review or test asked for that fix. Never restart the no-mistakes daemon or reboot while runs are active.

Review ends by round 3. Round 1: fix every error and warning together. Round 2: fix errors only and decide the info findings in one pass. Round 3: fix nothing; file everything it raised as Beads issues and approve, but retain any unresolved errors as merge blockers. An ask-user finding is never yours to approve: it goes to whoever started you.

The pipeline Test step is host-only. The driving session owns simulator/device checks, runs them once, and records the evidence and remaining physical-device checks in the PR body.

- **Apple docs and Simulator/Previews: follow the `ios-codev` skill**. It covers looking up Apple APIs on Sosumi before coding, and previews first, then the Simulator, from the CLI on the Mac only. Read [`skills/ios-codev/SKILL.md`](https://github.com/idvorkin/chop-conventions/blob/main/skills/ios-codev/SKILL.md) (lands with chop-conventions #275), or `~/.claude/skills/ios-codev/SKILL.md` once the skill is symlinked.
