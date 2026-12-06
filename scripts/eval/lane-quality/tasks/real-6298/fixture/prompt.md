# Knowledge & steering: every skill description reaches the model whole

Impact
Two skills are offered to the model with half their description missing, so the model cannot see the limits that say when not to use them. Any session that picks a skill by its description is affected.
What
Quote the two descriptions so the whole text is read, and make the skill lint fail when a description is read shorter than it is written.
Why
Found by the three-model audit of agent instruction files on 2026-11-28 (Fable, Astra, Carbon). The operator ruled it must fix, High, in v1.1.3. In YAML a space followed by # starts a comment. marketplace/plugins/himmel-bus/skills/bus/SKILL.md:3 is read as "Use when you hold or send himmel-bus messages (bus" and plugins/himmel-gh/skills/gh-pr-checks/SKILL.md:3 stops at "CI status for", losing "Needs a PR number. Not Jira or local checks." The Agent Skills specification makes the description the only text a model sees when choosing a skill.
Plan
1. Quote the description in the bus and gh-pr-checks skill files.
2. In scripts/lint/skill-lint.sh, add a check that parses each description as YAML and fails when the parsed text is shorter than the written text.
3. Add test rows for the new check: an unquoted  # description fails, a quoted one passes.
4. Bump the versions of the two plugins whose skill files change.
DoD
- Parsing both files as YAML returns the full written description, ending in the scope sentence.
- bash scripts/lint/skill-lint.sh fails on a fixture description holding an unquoted  # and passes on the quoted form.
- The lint run over the whole tree exits 0.
Proof
The new lint row RED on the two current files and GREEN after quoting, with a control fixture that has no # and passes both times.
Agent detail
Writes: marketplace/plugins/himmel-bus/skills/bus/SKILL.md, plugins/himmel-gh/skills/gh-pr-checks/SKILL.md, scripts/lint/ Source: audit 2026-11-28, finding M3. A sweep of all 190 skill, command and agent files found only these two truncations. Spec: https://agentskills.io/specification.

## What to deliver

Make the change this ticket asks for, in this repository. It is checked by these test files, which you may add to or change:

- `scripts/lint/test-skill-lint.sh`

The checks it must pass include:

- `scripts/lint/test-skill-lint.sh`: a trailing comment is not [no-description]
- `scripts/lint/test-skill-lint.sh`: a trailing comment is [desc-truncated]
- `scripts/lint/test-skill-lint.sh`: Y1: [desc-truncated] reports the cut
- `scripts/lint/test-skill-lint.sh`: Y2: base himmel-bus bus file is [desc-truncated]
- `scripts/lint/test-skill-lint.sh`: Y2: base gh-pr-checks file is [desc-truncated]
- `scripts/lint/test-skill-lint.sh`: Y2: base clip-relevance-weekly command is [desc-yaml-error]
- `scripts/lint/test-skill-lint.sh`: Y5: 'a: b' is [desc-yaml-error]
- `scripts/lint/test-skill-lint.sh`: Y5: 'description: true' is [desc-yaml-error] not text
- `scripts/lint/test-skill-lint.sh`: Y5: 'description: true' says it is not text
- `scripts/lint/test-skill-lint.sh`: Y5: an empty 'description:' is [desc-yaml-error]
- `scripts/lint/test-skill-lint.sh`: Y6: no PyYAML prints [desc-yaml-unchecked]
- `scripts/lint/test-skill-lint.sh`: Y6: no PyYAML with CI unset still prints [desc-yaml-unchecked]
- `scripts/lint/test-skill-lint.sh`: Y6: the helper's stderr is printed
- `scripts/lint/test-skill-lint.sh`: Y8: the second file's block names its own path
- `scripts/lint/test-skill-lint.sh`: Y8: the third file's block names its own path
- `scripts/lint/test-skill-lint.sh`: Y8: the clean first file gets no block
- `scripts/lint/test-skill-lint.sh`: Y8: two files with findings count as 2 issues
- `scripts/lint/test-skill-lint.sh`: Y9: the cut is [desc-truncated]
- `scripts/lint/test-skill-lint.sh`: Y10: the cut is [desc-truncated]

Run the tests you touch before you finish. Report what you changed and what you checked.
