import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';

const TIER_TO_CLASS = new Map([
  ['cheap', 'standard'],
  ['sonnet', 'standard'],
  ['mid', 'deep'],
  ['opus', 'deep'],
  ['top', 'top'],
  ['fable', 'top'],
]);

const DEFAULT_EFFORT_ORDER = ['high', 'xhigh', 'medium', 'low'];

export function loadLanesRegistry(lanesPath) {
  const target = lanesPath || process.env.HIMMEL_LANES_JSON || new URL('../lanes/lanes.json', import.meta.url);
  return JSON.parse(readFileSync(target, 'utf8'));
}

export function laneIdsForProvider(provider) {
  if (typeof provider !== 'string' || !provider) return null;
  if (provider === 'claude' || provider === 'claudeAgent' || provider.startsWith('claudeAgent_')) {
    return ['sonnet', 'opus', 'fable'];
  }
  if (provider === 'codex' || provider.startsWith('codex_')) {
    return ['codex-t3'];
  }
  if (provider === 'antigravity' || provider.startsWith('antigravity_') || provider === 'gemini') {
    return ['antigravity-t3'];
  }
  return null;
}

export function providerModelEntry(provider, model, registry) {
  const laneIds = laneIdsForProvider(provider);
  if (!laneIds) return null;
  const reg = registry || loadLanesRegistry();
  for (const laneId of laneIds) {
    const lane = (reg.lanes ?? []).find(l => l.id === laneId);
    if (!lane) continue;
    const entry = (lane.models ?? []).find(m => m.id === model);
    if (entry) return { lane, entry };
  }
  return null;
}

export function effectiveJudgeClass(provider, model, effort, registry) {
  const found = providerModelEntry(provider, model, registry);
  if (!found) return null;
  const { entry } = found;
  if (Array.isArray(entry.efforts) && (!effort || !entry.efforts.includes(effort))) {
    return null;
  }
  if (entry.judge_effort_classes && typeof entry.judge_effort_classes === 'object') {
    const mapped = entry.judge_effort_classes[effort];
    return typeof mapped === 'string' && mapped && mapped !== 'none' ? mapped : null;
  }
  if (typeof entry.model_class === 'string' && entry.model_class && entry.model_class !== 'none') {
    return entry.model_class;
  }
  return null;
}

export function resolveJudgeTier(provider, tier, registry) {
  const targetClass = TIER_TO_CLASS.get(tier);
  if (!targetClass) return null;
  const laneIds = laneIdsForProvider(provider);
  if (!laneIds) return null;
  const reg = registry || loadLanesRegistry();
  for (const laneId of laneIds) {
    const lane = (reg.lanes ?? []).find(l => l.id === laneId);
    if (!lane) continue;
    for (const entry of lane.models ?? []) {
      const allowed = Array.isArray(entry.efforts) ? entry.efforts : [];
      if (entry.judge_effort_classes && typeof entry.judge_effort_classes === 'object') {
        for (const [eff, cls] of Object.entries(entry.judge_effort_classes)) {
          if (cls === targetClass && (!allowed.length || allowed.includes(eff))) {
            return { model: entry.id, effort: eff, modelClass: targetClass };
          }
        }
      } else if (entry.model_class === targetClass) {
        const eff = DEFAULT_EFFORT_ORDER.find(e => !allowed.length || allowed.includes(e)) || 'high';
        return { model: entry.id, effort: eff, modelClass: targetClass };
      }
    }
  }
  return null;
}

const isMain = process.argv[1] && fileURLToPath(import.meta.url) === process.argv[1];
if (isMain) {
  const [cmd, provider, tier] = process.argv.slice(2);
  if (cmd !== 'resolve' || !provider || !tier) {
    process.stderr.write('usage: judge-calibration.mjs resolve <provider> <cheap|mid|top|sonnet|opus|fable>\n');
    process.exit(2);
  }
  if (!TIER_TO_CLASS.has(tier)) {
    process.stderr.write(`judge-calibration: unknown tier '${tier}'\n`);
    process.exit(2);
  }
  const laneIds = laneIdsForProvider(provider);
  if (!laneIds) {
    process.stderr.write(`judge-calibration: unranked provider '${provider}' has no calibrated judge tier in lanes.json\n`);
    process.exit(2);
  }
  const resolved = resolveJudgeTier(provider, tier);
  if (!resolved) {
    process.stderr.write(`judge-calibration: unranked tier '${tier}' for provider '${provider}' in lanes.json\n`);
    process.exit(2);
  }
  process.stdout.write(`${resolved.model} ${resolved.effort}\n`);
}
