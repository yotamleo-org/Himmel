# higgsfield-prompting@himmel

Himmel-authored prompting guide for the `higgsfield` CLI models and workflows, distilled from
Higgsfield's Creator Hub help center and per-model blog guides.

| Skill | Use |
|---|---|
| `higgsfield-prompting` | structure prompts for Higgsfield image and video models, pick the right model family, and read per-model syntax rules before calling `higgsfield generate` |

The skill keeps its top-level `SKILL.md` short and stores per-model prompting details in
`skills/higgsfield-prompting/references/` so only the target model's rules load into context.
The plugin ships no hooks, agents, commands, MCP servers or scripts, and grants no autonomy.

## Where it is on

- **Claude Code:** enabled in the `design-imagegen` add-on profile of
  `scripts/lanes/plugin-profiles.json`. Base, floor, worker, lane and chief profiles resolve it off.
- **Antigravity (`antigravity_design`, `antigravity_creative`):** loaded from this plugin's
  `skills/` directory via `localSkills` in `scripts/t3/antigravity-profiles.json` (and excluded from
  the plugin scan to prevent duplicates), trading one niche Higgsfield skill on each profile to stay
  within the 22-skill ceiling.
- **Codex (`codex_design`, `codex_creative`):** inherited from Antigravity via `fromAgy` and pinned
  in `requireSkills` in `scripts/codex/codex-profiles.json`.

## Remove it (one step)

```bash
claude plugin disable higgsfield-prompting@himmel
```

or, to delete it:

```bash
claude plugin uninstall higgsfield-prompting@himmel
```
