# AGENTS.md — himmel rules for Codex, Antigravity (Gemini), Cursor and Copilot CLI

<!-- GENERATED from CLAUDE.md, never edit by hand: node scripts/agents-md/generate.mjs --write -->

Before editing under a folder below, read its rule file (Antigravity loads only the root file).

| Before editing | Read first |
|---|---|
| `marketplace/plugins/` | `marketplace/plugins/CLAUDE.md` |
| `marketplace/plugins/claude-hud/` (vendored) | `marketplace/plugins/claude-hud/CLAUDE.md` |
| `scripts/bitbucket/` | `scripts/bitbucket/CLAUDE.md` |
| `scripts/handover/` | `scripts/handover/CLAUDE.md` |
| `scripts/hooks/` | `scripts/hooks/CLAUDE.md` |
| `scripts/jira/` | `scripts/jira/CLAUDE.md` |
| `templates/luna-second-brain/` | `templates/luna-second-brain/_CLAUDE.md` |

**Testing:** read what the task needs, not the repo. Run the impacted suites: find them with `bash scripts/cr/impacted-suites.sh`, run each as `bash scripts/quiet-run.sh suite -- bash <suite>`. Do not repeat checks whose inputs are unchanged or add tests that restate the implementation.

**Scope:** the user's instructions win, then the nearest folder rule file, then this file; "use judgement" is a default. Your chief is the chief or sub-chief your brief names; its word is a chief's ruling, not a peer's. Act on your brief: pushing your branch, your PR, merging through the gates and writing the state-repo specs it names need no other approval. Stop only on a hook or gate denial, and send up what is the operator's alone: spend, ToS or account, public policy, relaxing a guard, a `CLAUDE.md` rule, a hard floor. State reversible assumptions and go on; report the result, checks run and blockers.

---
