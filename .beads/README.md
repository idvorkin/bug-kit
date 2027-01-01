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

Before turning local-only off, run `bd dolt remote list`: a database made with the old setup can still hold the GitHub address. Remove any GitHub entry with `bd dolt remote remove <name>`, then add the private remote with `bd dolt remote add <name> <url>`. Do not turn local-only off with no remote stored, because `bd dolt push --yes` then uses this repository's GitHub origin.

GitHub holds no copy of the list, so a fresh clone starts without it. Work from the main checkout that has the list, or fill a new one from a private remote. Never reinitialize an existing database.

See [agent instructions](../AGENTS.md) for validation and simulator coordination, and [the README](../README.md#beads-work-tracking) for the work-tracking overview.
