# Vendored files in humanizer@himmel

Inventory for humanizer@himmel. Source: `blader/humanizer`,
pinned at `4440bf266fc1958ed52729e830c0c9139f6dbfc3` (commit of 2026-12-30,
skill version 5.0.2), MIT, (c) 2025 Siqi Chen.

| path | upstream path | deviation |
|---|---|---|
| `skills/humanizer/SKILL.md` | `SKILL.md` | one frontmatter line added (`disable-model-invocation: true`) and one HTML-comment header under the frontmatter naming source, sha and deviation; the pattern sections (§1-§26, upstream headings A-F) moved to `skills/humanizer/references/` with a `## Pattern catalog` index in their place; every other body line byte-identical |
| `skills/humanizer/references/` (three files) | `SKILL.md` | the moved sections verbatim, each file under an added title and `## Contents` list |
| `LICENSE` | `LICENSE` | none (verbatim) |

Not vendored: upstream's `README.md`, `CHANGELOG.md`, `AGENTS.md`,
`agents/openai.yaml`, `tests/`, `assets/`, the second copy of the skill at
`skills/humanizer/SKILL.md`, the Cursor, Codex and Claude plugin manifests, and
the GitHub templates and workflows. The manifest and README here are himmel's own.

Re-sync: re-copy `SKILL.md` and `LICENSE` at a new commit, re-add the
frontmatter line and header, redo the `references/` split (skill-lint
caps the body at 20,000 bytes), update the sha here, in the header, in
`scripts/docs/licence-records.md` and in
`scripts/lanes/tests/humanizer-plugin.test.mjs`.
