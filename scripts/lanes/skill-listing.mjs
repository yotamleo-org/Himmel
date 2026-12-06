// scripts/lanes/skill-listing.mjs
// Keep a profile's REQUIRED skills described in the skill listing.
// Claude Code caps the listing at skillListingBudgetFraction (default 0.01) of
// the context window and, over it, drops descriptions least-invoked first. Two
// levers, both measured live (2 haiku /context calls):
//   skillOverrides {"<bare skill name>": "name-only"}  shrinks NON-plugin skills
//     (user, project, bundled). It is INERT for plugin skills under both the bare
//     and the `plugin:skill` key (the settings docs say so too).
//   skillListingBudgetFraction raises the cap.
import { ROLE_REQUIRES } from './role-requires.mjs';
import { pluginCacheOf, scanCommandTrees, runtimeNamesOf } from './skill-cost.mjs';

export const DEFAULT_FRACTION = 0.01;
export const MAX_FRACTION = 0.05;
const WINDOW = 200_000;
const UNSCANNED_RESERVE = 2500;
const UNSCANNED_MARGIN = 250;

const commandTreeReserve = (configDir) => {
  const skipped = [];
  const cmds = configDir === undefined ? null : scanCommandTrees(configDir, skipped);
  if (!cmds) return UNSCANNED_RESERVE;
  for (const s of skipped) process.stderr.write(`skill-listing: command tree path skipped (${s.code}): ${s.path}\n`);
  return UNSCANNED_MARGIN + cmds.reduce((a, e) => a + describedTokens(e, e.tree), 0);
};

export const BUILTIN_SKILL_NAMES = [
  'update-config', 'keybindings-help', 'code-review', 'simplify', 'fewer-permission-prompts', 'loop',
  'schedule', 'claude-api', 'workflow-authoring', 'run', 'init', 'security-review', 'built-in-browser',
  'chrome-browser', 'computer-use', 'docs', 'docx', 'google-workspace', 'import-memory', 'morning',
  'pdf', 'pptx', 'skill-creator', 'xlsx', 'dataviz',
];

const pluginName = (id) => id.split('@')[0];
const nameOnlyTokens = (name) => Math.ceil(name.length / 3) + 2;

const describedTokens = (e, plugin) => Math.ceil((plugin.length + 1 + e.name.length + 2 + (e.countedRoutingChars ?? 0)) / 4);

export function skillListingSettings({ entries, enabledIds, requiredIds, hiddenSkills = [], window = WINDOW, configDir, cwd, runtimeNames = configDir === undefined ? undefined : runtimeNamesOf(configDir, cwd) }) {
  if (!requiredIds.length) return {};
  const skillOverrides = {};
  let tokens = 0;
  for (const name of BUILTIN_SKILL_NAMES) skillOverrides[name] = 'name-only';
  for (const e of entries) {
    if (e.scope !== 'plugin-skills') skillOverrides[e.name] = 'name-only';
  }
  for (const name of hiddenSkills) skillOverrides[name] = 'user-invocable-only';
  for (const [name, v] of Object.entries(skillOverrides)) if (v === 'name-only') tokens += nameOnlyTokens(name);
  const best = new Map();
  for (const id of enabledIds) {
    const plugin = pluginName(id);
    for (const e of entries) {
      if (e.scope !== 'plugin-skills' || pluginCacheOf(e.path)?.plugin !== plugin) continue;
      const key = `${plugin}:${e.name}`;
      best.set(key, Math.max(best.get(key) ?? 0, describedTokens(e, runtimeNames?.get(id) ?? plugin)));
    }
  }
  for (const t of best.values()) tokens += t;
  tokens += commandTreeReserve(configDir);
  const fraction = Math.max(DEFAULT_FRACTION, Math.ceil((tokens / window) * 1000) / 1000);
  if (fraction > MAX_FRACTION) {
    throw new Error(`skill-listing: computed skillListingBudgetFraction ${fraction} exceeds the ${MAX_FRACTION} sanity cap (${tokens} tok over ${window}); refusing to emit it, check the skill scan`);
  }
  return { skillOverrides, skillListingBudgetFraction: fraction };
}

export const requiredIdsFor = (profile) => ROLE_REQUIRES[profile] ?? [];

export const ROLE_HIDDEN_SKILLS = {
  chief: [
    'artifact-design', 'artifact-diagramming', 'artifact-capabilities', 'plugin-authoring', 'adversarial-verify',
    'dataviz', 'claude-api', 'keybindings-help', 'simplify', 'security-review', 'init', 'docx', 'google-workspace',
    'import-memory', 'morning', 'pdf', 'pptx', 'xlsx', 'skill-creator', 'workflow-authoring', 'fewer-permission-prompts',
  ],
};
export const hiddenSkillsFor = (profile) => ROLE_HIDDEN_SKILLS[profile] ?? [];
