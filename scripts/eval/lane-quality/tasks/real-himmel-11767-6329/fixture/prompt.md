# Deployment: a worktree adds no himmel plugin install, and installs with a gone path are pruned

Impact
Eight himmel plugins are installed 250 to 265 times each (doctor C76): one user-scope install and about 264 project-scope installs, 223 of them for worktree paths that no longer exist. New ones still arrive every few minutes (installedAt 16:00Z, 16:04Z, 17:28Z, 17:39Z on 2026-11-28). Plugin loading and the plugin list grow without bound.
What
A worktree no longer adds its own project-scope install of the himmel plugins, and the installs whose path is gone are pruned.
Why
Standing rule 36: every new doctor warning gets a worker. scripts/setup/dedupe-plugin-installs.sh defaults to atlassian only and skips stale entries, so it does not clear this.
Plan
1. Find what adds the per-worktree installs (HIMMEL-10664, Done, moved adopt to project-scope installs, is the likely source).
2. Stop it for worktrees of an already-adopted checkout.
3. Extend the dedupe script to prune entries whose path no longer exists, dry run by default.
DoD
- A test row: a worktree creation adds no project-scope install.
- A test row: the dedupe dry run lists entries with a gone path; --apply removes them.
Proof
After the chief's live apply, doctor C76 reads OK and stays OK for a day of worker launches.
Agent detail
Writes: scripts/setup/dedupe-plugin-installs.sh scripts/setup/test-dedupe-plugin-installs.sh, plus the install source once found (a FINDING to the chief before touching adopt.sh). The live apply on ~/.claude/plugins/installed_plugins.json is a chief run.

## What to deliver

Make the change this ticket asks for, in this repository. It is checked by these test files, which you may add to or change:

- `scripts/setup/test-dedupe-plugin-installs.sh`

Run the tests you touch before you finish. Report what you changed and what you checked.
