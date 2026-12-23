---
description: Prune merged worktrees, optionally make one. Use when worktrees pile up or a new one is needed.
argument-hint: "[branch-name] [--prune-only] [--only <path|branch>] [--no-prune] [--no-install] [--dry-run|--plan] [--apply] [--report] [--include-landed] [--max N] [--verbose]"
---

Combined worktree gardener.

Default behavior: prune any non-primary worktree whose PR is merged (preferred signal: `gh pr list --state merged`; falls back to `[gone]` branch tracking when gh is unavailable). When a branch name is supplied, also creates the new worktree afterwards.

Run:

```bash
bash scripts/clean-garden.sh $ARGUMENTS
```

All removals go through `scripts/worktree.sh prune`; `clean.sh` and `clean-garden.sh` only forward to it. Plan first, then apply:

```bash
bash scripts/worktree.sh prune --plan
bash scripts/worktree.sh prune --apply
```

`--plan` prints every removal, unlock and backup ref and changes nothing (with `--report` it still refreshes the remote-tracking refs). A merged tree, T3 and `himmel_tmp/` ones included, is removed only with a merged PR at its exact head, clean tracked files, no live process inside and no FRESH queue lock; the older parked, superseded and detached reclaim paths under `.claude/worktrees/` are unchanged. A stale lock is released only on that same proof, and only when it carries no reason (or names a dead claude agent pid); never on macOS. `--include-landed` also removes a tree with no open PR and at least 95% of its added lines already on main, after writing `refs/himmel-prune-backup/<timestamp>/<branch>`. `--max <n>` caps removals per run. `--report` adds the remote-orphan accounting dump, which is off by default so the nightly run stays fast.

Common invocations:
- `/clean_garden` — prune only (no create).
- `/clean_garden feat/foo` — prune merged + create `feat/foo` worktree.
- `/clean_garden --dry-run` — show what would be pruned.
- `/clean_garden feat/bar --no-prune` — skip prune, just create.
- `/clean_garden --prune-only` — same as no args; explicit form.
- `/clean_garden --only <worktree-path|branch>` — prune exactly that one worktree (all gates still apply; non-zero exit if it is not a candidate). Use this, not a bare sweep, when other sessions may be live.
- `/clean_garden --health` — read-only sweep health check: prints only alarm lines (`LOST-COMMITS`, `STUCK`, `SWEEP-ERROR`), nothing when healthy; exit 1 if any. Takes no other flag; `himmel-doctor` C42 runs it.

Single-purpose siblings (same script, mode flag pinned):
- `/clean` — prune-only (`worktree.sh prune`), manual-only: to clean up merged worktrees only, ask the operator to run `/clean`, or run `/clean_garden` with no argument.
- `/worktree <branch>` — create-only (`worktree.sh new --no-prune <branch>`). Use when starting a fresh feature without touching existing worktrees.

Branch naming for create: `type/slug` where type ∈ feat|fix|chore|docs|refactor|test. Worktree path is derived as `.claude/worktrees/<type>+<slug>`.

After the OK line for create, switch to the new worktree (`cd <printed-path>`), do work, commit with conventional message, push, open PR.
