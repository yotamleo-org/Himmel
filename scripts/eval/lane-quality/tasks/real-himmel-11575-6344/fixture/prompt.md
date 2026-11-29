# Knowledge & steering: long skill reference files open with a table of contents

Impact
When a skill sends the model to a long reference file, the model may read only the top and miss the part it needs. 22 reference files over 100 lines have no contents list.
What
Add a short contents list to the top of our own long reference files and let the lint ask for one.
Why
Found by the three-model audit of agent instruction files on 2026-11-28 (Fable, Astra, Carbon). The operator ruled it High, in v1.1.3. Anthropic's skill authoring guide says: "For reference files longer than 100 lines, include a table of contents at the top." Five of the 22 are ours (the handover skill's references of 105 to 359 lines), plus .claude/skills/test-audit/CAMPAIGN.md and the VM skill's snapshots reference. The rest are vendored.
Plan
1. Add a contents list to the seven himmel-owned reference files under marketplace/plugins/handover/skills/handover/references/, marketplace/plugins/himmel-ops/skills/vm/references/ and .claude/skills/test-audit/.
2. Add an advisory row to scripts/lint/skill-lint.sh for a himmel-owned reference file over 100 lines with no contents list in its first 30 lines.
3. Leave vendored files as they are and note that in the lint's allowlist handling.
DoD
- The lint prints the advisory for a fixture reference of 120 lines with no contents list and is silent when one is present.
- The seven himmel-owned files each open with a contents list.
- The lint run over the tree prints no advisory for a himmel-owned file.
Proof
The advisory row shown on a planted fixture and silent on the tree after the edit.
Agent detail
Writes: marketplace/plugins/handover/skills/handover/references/, marketplace/plugins/himmel-ops/skills/vm/references/, .claude/skills/test-audit/, scripts/lint/skill-lint.sh Source: audit 2026-11-28, finding C4. Guide: https://platform.claude.com/docs/en/agents-and-tools/agent-skills/best-practices. Bump the handover and himmel-ops plugin versions.

## What to deliver

Make the change this ticket asks for, in this repository. It is checked by these test files, which you may add to or change:

- `scripts/lint/test-skill-lint.sh`

The checks it must pass include:

- `scripts/lint/test-skill-lint.sh`: C1: a 120-line reference with no contents list gets the advisory
- `scripts/lint/test-skill-lint.sh`: C2: a 120-line reference with a contents list is silent
- `scripts/lint/test-skill-lint.sh`: C3: a 100-line reference needs no contents list
- `scripts/lint/test-skill-lint.sh`: C4: a contents heading after line 30 does not count
- `scripts/lint/test-skill-lint.sh`: C5: the full-tree scan finds a long reference file
- `scripts/lint/test-skill-lint.sh`: C5: an allowlisted vendored reference is silent
- `scripts/lint/test-skill-lint.sh`: C6: the real tree prints no [ref-no-contents]

Run the tests you touch before you finish. Report what you changed and what you checked.
