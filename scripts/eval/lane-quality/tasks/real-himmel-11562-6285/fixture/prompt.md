# Knowledge & steering: the vault template manual names only what exists

Impact
Every adopter's vault gets a manual that contradicts itself and sends agents to commands that do not exist. An agent working in a vault follows it and fails, or guesses.
What
Correct the vault template's two instruction files so they agree with each other and name only commands and scripts that exist, and bring the manual under the 200-line target.
Why
Found by the three-model audit of agent instruction files on 2026-11-28 (Fable, Astra, Carbon). The operator ruled it must fix, critical, in v1.1.3. Verified in templates/luna-second-brain/: AGENTS.md:5 says the manual prefers the obsidian-vault MCP while _CLAUDE.md:90-92 says no vault MCP is loaded; _CLAUDE.md:141, 176, 191, 306 name /obsidian-init, /obsidian-reconcile and /obsidian-challenge, which no plugin provides; AGENTS.md:6 gives bash scripts/lib/qmd-bounded.sh, which is not in the template; _CLAUDE.md:273-275 calls git switch -c worktree isolation; the manual is 306 lines against Anthropic's 200-line target.
Plan
1. Rewrite templates/luna-second-brain/AGENTS.md to drop the MCP claim and give the himmel search wrapper by absolute path.
2. Remove or replace the three dead commands in templates/luna-second-brain/_CLAUDE.md.
3. State in the manual whether a branch or a separate worktree is required, and align the template hook message in templates/luna-second-brain/scripts/hooks/check-worktree-isolation.sh.
4. Move the template catalogue and recovery steps into linked reference files so the manual is at most 200 lines.
5. Add a test under scripts/docs/ that fails when the manual names a slash command no plugin provides.
DoD
- wc -l templates/luna-second-brain/_CLAUDE.md prints 200 or less.
- The new test passes; it fails on current main, naming the three dead commands.
- Every script path in the two files exists in the template or is given as a himmel absolute path.
- The two files make the same statement about the vault MCP.
Proof
The dead-command test RED on main and GREEN after, with a control command that exists (/contra) passing both times.
Agent detail
Writes: templates/luna-second-brain/AGENTS.md, templates/luna-second-brain/_CLAUDE.md, templates/luna-second-brain/scripts/hooks/, scripts/docs/ Source: audit 2026-11-28, finding M7 (Astra F9, F13, F22; Carbon F8). /archive-clips does exist and stays. The luna upgrade overwrites template config, so check the upgrade path keeps adopter edits. Memory guidance: https://code.claude.com/docs/en/memory.

## What to deliver

Make the change this ticket asks for, in this repository. It is checked by these test files, which you may add to or change:

- `scripts/docs/test-vault-manual-commands.sh`

The checks it must pass include:

- `scripts/docs/test-vault-manual-commands.sh`: the vault manual names only commands a plugin provides
- `scripts/docs/test-vault-manual-commands.sh`: control: /contra is named in _CLAUDE.md and provided
- `scripts/docs/test-vault-manual-commands.sh`: fixture: only /not-a-real-command is flagged
- `scripts/docs/test-vault-manual-commands.sh`: fixture: a missing manual file and a directory are reported

Run the tests you touch before you finish. Report what you changed and what you checked.
