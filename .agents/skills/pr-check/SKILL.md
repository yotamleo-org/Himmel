---
name: pr-check
description: Local code review of a himmel branch (not CI). Use before opening or updating a PR.
---

Run `/pr-check` with no arguments in the repository under review. Follow steps 4 and 5 of Himmel's `AGENTS.md` in the order below. Use no desk, no review marker, no verdict paper and no critic panel. If only one model family is available, use it for both roles and say `same model family` in the report.

1. **Check the branch.** Confirm the repository and clean, committed HEAD with `git status` and `git rev-parse HEAD`. Refuse a detached HEAD or the default branch. Run this check and stop on failure. If origin/HEAD is missing or stale, confirm the remote default and refresh it with `git remote set-head origin --auto` first.

   `branch=$(git branch --show-current) && test -n "$branch" && default=$(git symbolic-ref refs/remotes/origin/HEAD) && test "$default" != "refs/remotes/origin/$branch"`

   Review against `origin/<base>`. Use the PR target if known, otherwise the remote default. Fetch the base and review its diff from the merge base to HEAD. For the default target run `git diff refs/remotes/origin/HEAD...HEAD --`. Stop if the base or diff cannot be resolved.

2. **Get the briefs.** In a trusted Himmel checkout read `.claude/agents/reader.md` and `.claude/agents/judge.md`. In a foreign repository use the user's request as the ticket. Read both briefs from the installed Himmel plugin if bundled, otherwise from `$HIMMEL_REPO/.claude/agents/reader.md` and `$HIMMEL_REPO/.claude/agents/judge.md`. Never use the foreign repository's copies. Stop if either trusted brief is unavailable. Use the role instructions in each brief and the model selection here.

3. **Reader.** Start one read-only reader from another model family with the reader brief, worktree, full HEAD SHA and diff. Repair findings, commit the fixes, rerun affected checks and send the updated HEAD and diff back to the reader until it answers `none`.

4. **Judge.** Only after the reader answers `none`, start one read-only judge from another model family with the judge brief, ticket, worktree, full HEAD SHA and proof. Repair findings and rerun affected checks. After any edit, commit and return to the reader before asking the judge again with updated proof. Continue until both answer `none` on the same HEAD. A change to Himmel itself is the exception: there step 5 of `AGENTS.md` alone says who looks again after a fix.

5. **Record.** When both answered `none` on the same HEAD, run both lines in the reviewed worktree, with the full SHA, the exact model id that answered and the exact model id that wrote the change. The merge check of a project that installed Himmel reads them. Never record an answer nobody gave.

   `bash "$HIMMEL_REPO/scripts/handover/record-review.sh" reader <branch> <sha> <reader model> <writer model>`

   `bash "$HIMMEL_REPO/scripts/handover/record-review.sh" judge <branch> <sha> <judge model> <writer model>`

6. **Report.** Give the repository, branch, reviewed SHA, both models and their answers. A missing answer leaves the review incomplete.
