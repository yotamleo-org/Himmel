# Vault — Claude Rules

> **Read [`_CLAUDE.md`](_CLAUDE.md) before any vault work.** It is the full operating manual and the
> source of truth. This file is only a pointer, and the vault template replaces it on every upgrade,
> so do not edit it.

## Hooks

Never install the pre-commit stage hook with the stock pre-commit installer in this vault: that stage
stashes unstaged changes and rolls back other sessions' unsaved work (`_CLAUDE.md`, "pre-commit trap").
On a new clone run `bash scripts/hooks/install-nostash-hooks.sh` once instead.
