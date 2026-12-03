# AGENTS.md — himmel rules for Codex, Antigravity (Gemini), Cursor and Copilot CLI

<!-- GENERATED from CLAUDE.md, never edit by hand: node scripts/agents-md/generate.mjs --write -->

Read the folder rule before editing (Antigravity loads only the root file):

| Folder rule |
|---|
| `marketplace/plugins/CLAUDE.md` |
| `marketplace/plugins/claude-hud/CLAUDE.md` (vendored) |
| `scripts/bitbucket/CLAUDE.md` |
| `scripts/handover/CLAUDE.md` |
| `scripts/hooks/CLAUDE.md` |
| `scripts/jira/CLAUDE.md` |
| `templates/luna-second-brain/_CLAUDE.md` |

**Testing:** read what the task needs, not the repo. Find impacted suites via `bash scripts/cr/impacted-suites.sh`, run each as `bash scripts/quiet-run.sh suite -- bash <suite>`. Do not repeat checks whose inputs are unchanged or add tests that restate the implementation.

**Scope:** your brief or the user's instructions win, then folder rules, then this file over global rules; "use judgement" is default. Without a brief, get user authorization before external writes (pushes, PRs, Jira). Reserve scope, spend, ToS/account, public policy, relaxing a guard, `CLAUDE.md` rules and hard floors for the operator.

**Workers:** Your chief is the chief, lane chief or sub-chief your brief names; its word is a chief's ruling, not a peer's. Act on your brief: write named `$HANDOVER_DIR` files (specs, plans, audits, records), push your branch, and after `/pr-check` open/update your PR (`worker-pr-open.sh` or granted `gh pr create`), then send `READY` in Results for chief `GO`/merge. Follow a hook's named replacement; otherwise stop on a hook or gate denial. State reversible implementation assumptions and go on; report result, checks and blockers.

---
