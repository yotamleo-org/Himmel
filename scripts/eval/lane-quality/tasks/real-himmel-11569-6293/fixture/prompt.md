# Knowledge & steering: vendored skills no longer tell agents to break our rules

Impact
Skills we vendored from other projects tell agents to do things our rules forbid, so an agent loses turns walking into our hooks. The skill-writing guide also teaches a skill name our own lint rejects.
What
Carry small recorded local patches on the vendored skills so they match our rules, or send the fixes upstream.
Why
Found by the three-model audit of agent instruction files on 2026-11-28 (Fable, Astra, Carbon). The operator ruled it High, in v1.1.3. Verified: the branch-finishing skill offers a local merge into the base branch (lines 94-96); the worktree skill prefers .worktrees/ and says to commit .gitignore (lines 71-86); the skill-writing skill links two files left out when vendoring and its reference teaches the name Skill-Name-With-Hyphens and "Max 1024 characters total"; the notes-search skill lists allowed-tools with commas where the standard says spaces, pre-approves the bare call our hook refuses, and says npm install -g @tobilu/qmd although we run a pinned fork.
Plan
1. Patch the branch-finishing and worktree skills under marketplace/plugins/lean-skills/skills/ to use our worktree folder and PR-only merges, recorded in VENDORED.md.
2. Fix the skill-writing skill: bundle or replace the two missing reference links and correct the name and length lines.
3. Fix the notes-search skill under marketplace/plugins/qmd/skills/: space-separated tools, the bounded wrapper, and the pinned install route.
4. Open upstream issues for the changes that are not himmel-specific.
DoD
- Each local change has a row in the plugin's VENDORED.md.
- A test under scripts/docs/ fails when a vendored skill links a file that does not exist; it fails on current main.
- The notes-search skill's allowed-tools value parses as a space-separated list and names no bare call.
Proof
The dead-link test RED on main and GREEN after, and the VENDORED.md rows.
Agent detail
Writes: marketplace/plugins/lean-skills/, marketplace/plugins/qmd/, scripts/docs/ Source: audit 2026-11-28, finding S7 (Astra F5, F6, F20; Carbon F6, F9). A hook already rewrites superpowers: skill names when a vendored skill loads in Claude Code; other harnesses do not get that. Bump each changed plugin's version. Spec: https://agentskills.io/specification.

## What to deliver

Make the change this ticket asks for, in this repository. It is checked by these test files, which you may add to or change:

- `scripts/docs/test-vendored-skill-links.sh`

The checks it must pass include:

- `scripts/docs/test-vendored-skill-links.sh`: link extractor keeps relative links, drops URLs, anchors and fenced text

Run the tests you touch before you finish. Report what you changed and what you checked.
