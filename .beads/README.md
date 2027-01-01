# BugKit issue tracking

BugKit uses Beads (`bd`) for agent work. The issue prefix is `bug`. GitHub reports and PRs link to beads through external references; the Dolt database is the task source of truth.

```sh
bd prime
bd ready
bd create "Describe the work" --type task --description "Why and acceptance criteria"
bd update <id> --status in_progress
bd close <id> --reason "What shipped and how it was verified"
```

Every worktree uses the main checkout's `.beads/embeddeddolt` database. This directory is ignored by Git. Code commits carry configuration only. JSONL exports are optional interchange, not backups.

**Beads never go to GitHub; this repository is public.** Add no GitHub address as a beads remote and commit no bead export. `dolt.local-only` in `.beads/config.yaml` makes `bd dolt push` and `bd dolt pull` do nothing. A computer that syncs beads through a private remote turns local-only off in its own `.beads/config.local.yaml`, which Git ignores.

To set up a private remote, keep this order:

1. Run `bd dolt remote list`. A database made with the old setup can still hold the GitHub address. Remove any GitHub entry with `bd dolt remote remove <name>`.
2. With local-only still on, run `BD_DOLT_LOCAL_ONLY=false bd dolt remote add private <url>`. Never name the remote `origin`: bd then commits its address to the tracked `.beads/config.yaml`.
3. Only then set `dolt.local-only: false` in `.beads/config.local.yaml`. Do not run `bd config unset dolt.local-only`, which bd suggests: it removes the setting from the tracked file.

Sync by name, with `bd dolt push private` and `bd dolt pull private`. Plain `bd dolt push` and `bd sync` look for `origin` and fail.

GitHub holds no copy of the list, so a fresh clone starts without it. Work from the main checkout that has the list, or fill a new one from a private remote. Never reinitialize an existing database.

See [agent instructions](../AGENTS.md) for validation and simulator coordination, and [the README](../README.md#beads-work-tracking) for the work-tracking overview.
