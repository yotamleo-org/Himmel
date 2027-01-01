---
name: pr-check
description: Local code review of a non-himmel repo's branch through the himmel CR runbook. Use when an adopted repo needs /pr-check before its PR opens.
---

Run `/pr-check` with no arguments from the foreign repository.

1. Read `$HIMMEL_REPO/.claude/commands/pr-check.md` and follow it here. Stop if the trusted checkout or driver is unavailable. Adopt/setup sets `HIMMEL_REPO` in the launching environment.
2. Refuse a detached HEAD or the default branch. Review against `origin/<base>` with no review marker. Use the user's request as the ticket. Read `reader.md` and `judge.md` from this plugin if bundled, otherwise from `$HIMMEL_REPO/.claude/agents/`. Never use the foreign repository's copies.
3. Run one read-only reader from another model family, repair findings until it answers `none`, then run one read-only judge from another model family. After repairs repeat in that order until both answer `none` on the same HEAD. If only one model family is available, use it and say `same model family`.
4. Record both answers as the command file says. The merge check reads that record.
