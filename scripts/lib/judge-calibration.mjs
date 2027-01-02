import { lstatSync, readFileSync, realpathSync } from 'node:fs';
import { execFileSync } from 'node:child_process';
import { createRequire } from 'node:module';
import { userInfo } from 'node:os';
import { join } from 'node:path';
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

const explicitChains = new WeakSet();
const PROVIDERS = new Map([['openai', 'openai-codex'], ['gemini', 'google-antigravity']]);
export class LanePolicyError extends Error {}

function requirePolicy(ok, field) {
  if (!ok) throw new LanePolicyError(`invalid lane-policy field: ${field}`);
}

function fields(value, name, keys) {
  requirePolicy(value && typeof value === 'object' && !Array.isArray(value), name);
  if (keys) for (const key of Object.keys(value)) requirePolicy(keys.includes(key), `${name}.${key}`);
}

function mergePolicy(registry, policy) {
  fields(policy, 'root', ['models', 'judge_fallback']);
  const { models = {}, judge_fallback: fallback = {} } = policy;
  fields(models, 'models');
  fields(fallback, 'judge_fallback', ['order', 'allow_same_family_fallback']);
  const table = JSON.parse(readFileSync(new URL('../lanes/routing-table.json', import.meta.url), 'utf8'));
  const kinds = new Set(table.rows.flatMap(row => row.kinds));
  const entries = registry.lanes.flatMap(lane => (lane.models ?? []).map(entry => ({ provider: lane.provider, entry })));
  const changed = new Set();
  for (const [key, patch] of Object.entries(models)) {
    const [provider, model] = key.includes('/') ? key.split('/') : [null, key];
    const matches = entries.filter(row => row.entry.id === model &&
      (provider === null || row.provider === (PROVIDERS.get(provider) ?? provider)));
    requirePolicy(matches.length && key.split('/').length <= 2, `models.${key}`);
    fields(patch, key, ['chains', 'allowed_kinds', 'denied_kinds', 'judge_effort_classes']);
    for (const { entry } of matches) {
      requirePolicy(!changed.has(entry), `overlapping overrides for ${key}`);
      changed.add(entry);
      for (const [field, values] of Object.entries(patch)) {
        const name = `${key}.${field}`;
        if (field === 'judge_effort_classes') {
          fields(values, name);
          for (const [effort, cls] of Object.entries(values)) {
            requirePolicy(entry.efforts?.includes(effort) && table.classes.includes(cls), `${name}.${effort}`);
          }
        } else {
          requirePolicy(Array.isArray(values) && new Set(values).size === values.length &&
            values.every(v => typeof v === 'string' && (field === 'chains' ? Object.hasOwn(table.chains, v) : kinds.has(v))), name);
        }
      }
      Object.assign(entry, patch);
      if (patch.chains) explicitChains.add(entry);
    }
  }
  const { order = [], allow_same_family_fallback: allow = false } = fallback;
  requirePolicy(typeof allow === 'boolean', 'judge_fallback.allow_same_family_fallback');
  requirePolicy(Array.isArray(order), 'judge_fallback.order');
  const seen = new Set();
  for (const item of order) {
    fields(item, 'judge_fallback.order', ['provider', 'model']);
    const provider = PROVIDERS.get(item.provider) ?? item.provider;
    const key = `${provider}/${item.model}`;
    requirePolicy(!seen.has(key) && entries.some(row => row.provider === provider && row.entry.id === item.model), 'judge_fallback.order');
    seen.add(key);
  }
  if (policy.judge_fallback) registry.judge_fallback = fallback;
  return registry;
}

export function applyLanePolicy(registry) {
  let path = 'account home';
  try {
    const station = userInfo().homedir;
    const override = process.env.HIMMEL_LANE_POLICY_PATH;
    path = override || join(station, '.himmel', 'state', 'lane-policy.json');
    if (override) {
      const home = process.env.HOME;
      const account = lstatSync(station, { throwIfNoEntry: false }) ? realpathSync(station) : station;
      if (!home || realpathSync(home) === account || process.env.HIMMEL_POLICY_FOLLOWS_HOME !== '1') {
        throw new LanePolicyError('lane-policy test overrides require a guarded, isolated HOME');
      }
      const guard = fileURLToPath(new URL('./policy.sh', import.meta.url));
      if (!execFileSync('/bin/bash', [guard, 'test-home'], { encoding: 'utf8' })) {
        throw new LanePolicyError('lane-policy test home refused');
      }
    }
    const stat = lstatSync(path, { throwIfNoEntry: false });
    if (!stat) return registry;
    if (!stat.isFile()) throw new LanePolicyError('lane-policy must be a regular file');
    return mergePolicy(registry, JSON.parse(readFileSync(path, 'utf8')));
  } catch (error) {
    if (error instanceof LanePolicyError) throw error;
    throw new LanePolicyError(`cannot read lane-policy ${path}: ${error.code ?? 'invalid JSON'}`);
  }
}

export function loadLanesRegistry(lanesPath) {
  const target = lanesPath || new URL('../lanes/lanes.json', import.meta.url);
  return applyLanePolicy(JSON.parse(readFileSync(target, 'utf8')));
}

export function judgePriority(registry, provider, model) {
  const index = registry.judge_fallback?.order?.findIndex(item =>
    (PROVIDERS.get(item.provider) ?? item.provider) === provider && item.model === model);
  return index >= 0 ? index : Infinity;
}

export function laneIdsForProvider(provider) {
  if (typeof provider !== 'string' || !provider) return null;
  if (provider === 'anthropic' || provider === 'claude' || provider === 'claudeAgent' || provider.startsWith('claudeAgent_')) {
    return ['sonnet', 'opus', 'fable'];
  }
  if (provider === 'openai' || provider === 'codex' || provider.startsWith('codex_')) {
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

export function judgeModel(entry, kind) {
  if (kind !== 'judge' || !entry?.judge_effort_classes) return entry;
  const class_efforts = {};
  for (const [effort, cls] of Object.entries(entry.judge_effort_classes)) {
    (class_efforts[cls] ??= []).push(effort);
  }
  return { ...entry, model_class: Object.keys(class_efforts)[0] ?? 'none', class_efforts };
}

export function apiJudgeEligible(entry, provider) {
  return entry.chains?.includes('api') || (provider !== 'anthropic' &&
    !explicitChains.has(entry) && entry.chains?.includes('helper'));
}

export function effectiveJudgeClass(provider, model, effort, registry) {
  const found = providerModelEntry(provider, model, registry);
  if (!found) return null;
  const { entry } = found;
  const api = provider === 'anthropic' || PROVIDERS.has(provider);
  const onChain = api ? apiJudgeEligible(entry, provider) : entry.chains?.includes('helper');
  if (!onChain || entry.denied_kinds?.includes('judge') ||
      (entry.allowed_kinds && !entry.allowed_kinds.includes('judge'))) return null;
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
  const lanes = laneIds.map(id => reg.lanes.find(lane => lane.id === id)).filter(Boolean);
  const models = lanes.flatMap(lane => (lane.models ?? []).map(entry =>
    ({ entry, priority: judgePriority(reg, lane.provider, entry.id) })));
  const preferred = createRequire(import.meta.url)('./supported-models.cjs').preferredGptModel();
  const last = ({ entry }) => (entry.id === preferred ? 0 : 1);
  for (const { entry } of models.sort((a, b) => a.priority - b.priority || last(a) - last(b))) {
    const efforts = entry.judge_effort_classes ? Object.keys(entry.judge_effort_classes) : DEFAULT_EFFORT_ORDER;
    const effort = efforts.find(e => effectiveJudgeClass(provider, entry.id, e, reg) === targetClass);
    if (effort) return { model: entry.id, effort, modelClass: targetClass };
  }
  return null;
}

const isMain = () => { try { return realpathSync(process.argv[1]) === realpathSync(fileURLToPath(import.meta.url)); } catch { return false; } };
if (isMain()) {
  const [cmd, provider, tier, effort] = process.argv.slice(2);
  if (cmd === 'class' && provider && tier && effort) {
    const registry = loadLanesRegistry();
    const alias = laneIdsForProvider(provider)?.includes(tier) && registry.lanes.find(lane => lane.id === tier);
    const model = alias ? alias.models?.[0]?.id : tier;
    process.stdout.write(`${effectiveJudgeClass(provider, model, effort, registry) ?? 'none'}\n`);
    process.exit(0);
  }
  if (cmd !== 'resolve' || !provider || !tier) {
    process.stderr.write('usage: judge-calibration.mjs resolve <provider> <cheap|mid|top|sonnet|opus|fable>\n' +
      '       judge-calibration.mjs class <provider> <model> <effort>\n');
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
