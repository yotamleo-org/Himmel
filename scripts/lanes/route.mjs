//   node route.mjs ask --kind <k> [...]       one JSON answer (exit 3 on a refusal)
//   node route.mjs verify --brief <path> ...  the decision again on a brief's own inputs
//   node route.mjs verify --helper ...        the decision on one ROUTE line
//   node route.mjs explain <kind>
//   node route.mjs table --lint | --helper-doc
import { createHash } from 'node:crypto';
import { createRequire } from 'node:module';
import { spawnSync } from 'node:child_process';
import { appendFileSync, existsSync, mkdirSync, readdirSync, readFileSync, realpathSync, writeSync } from 'node:fs';
import { homedir, hostname } from 'node:os';
import { basename, dirname, isAbsolute, join, posix } from 'node:path';
import { fileURLToPath } from 'node:url';
import { claudeCacheReadings, claudeOptOutState, currentAccountHash, defaultClaudeCachePath, formatMeasured, guardState, optOutWinsLine, readCodexBankCache, spentNote } from './bank-status-core.mjs';
import { fundedMaxPctForBank } from './funded-max-pct.mjs';
import { resolveActiveAccessPath, resolveBankTargets, buildCtx, isDormant, loadRegistry as loadBaseRegistry, resolveLanes, runBankStatus } from './resolve.mjs';
import { apiJudgeEligible, applyLanePolicy, effectiveJudgeClass, judgePriority, judgeModel } from '../lib/judge-calibration.mjs';
import { main as runBalanceMachines } from './balance-machines.mjs';
import { loadTrust } from '../lib/trust-paths.mjs';
import { evaluate, loadMatrix } from '../guardrails/egress-matrix-eval.mjs';

const { resolveBash } = createRequire(import.meta.url)('../hooks/run-hook-with-bash.js');
const { listOrThrow, preferredGptModel, shortNames } = createRequire(import.meta.url)('../lib/supported-models.cjs');
const { familyOf } = (() => {
  try { return createRequire(import.meta.url)('../lib/model-family.cjs'); } catch {
    const floor = [['anthropic', /claude|opus|sonnet|haiku|fable/], ['openai', /gpt|codex/], ['google', /gemini|gemma/]];
    return { familyOf: (id) => floor.find(([, re]) => re.test(String(id ?? '').toLowerCase()))?.[0] ?? null };
  }
})();
const modelData = await import('../models/model-data.mjs').catch((e) => {
  if (e.code === 'ERR_MODULE_NOT_FOUND') return null;
  throw e;
});
const creditLedger = await import('../lib/api-credit-state.mjs').catch((e) => {
  if (e.code === 'ERR_MODULE_NOT_FOUND') return null;
  throw e;
});

export const HERE = dirname(fileURLToPath(import.meta.url));
export const REPO_ROOT = join(HERE, '..', '..');
export const TABLE_PATH = join(HERE, 'routing-table.json');

export function loadTable(path = TABLE_PATH) {
  const table = JSON.parse(readFileSync(path, 'utf8'));
  return { ...table, ...modelData?.derivedRungs(), alias: shortNames() };
}

export const withSites = (table) => ({ ...table, rows: [...table.rows, ...(table.site_rows ?? [])] });

const loadRegistry = () => applyLanePolicy(loadBaseRegistry());
const present = (v) => v !== undefined && v !== null && v !== '';
const own = (object, key) => (object && typeof key === 'string' && Object.hasOwn(object, key) ? object[key] : undefined);

export function aliasOfModel(table, model) {
  const given = String(model ?? '').toLowerCase().replace(/\[[^\]]*\]$/, '');
  for (const [alias, id] of Object.entries(table.alias)) {
    if (given === alias || given === id || (given.includes(alias) && id.startsWith(`${given}-`))) return alias;
  }
  return null;
}

const NATIVE_ENTRIES = ['native', 'parent', 'api'];
const KNOWN_PROVIDERS = ['anthropic', 'openai-codex', 'google-antigravity', 'grok-harness'];

const VENDOR_FAMILY = { 'openai-codex': 'openai', 'openai-api': 'openai', 'google-antigravity': 'google', 'grok-harness': 'xai' };
const canonFamily = (name) => VENDOR_FAMILY[name] ?? name;
const vendorFamilyOf = (modelId, provider) => familyOf(modelId) ?? (provider ? canonFamily(provider) : null);
const inExcludedFamily = (ask, modelId, provider) =>
  present(ask.exclude_family) && (vendorFamilyOf(modelId, provider) ?? canonFamily(ask.exclude_family)) === canonFamily(ask.exclude_family);
const EFFORT_ORDER = ['low', 'medium', 'high', 'xhigh', 'max', 'persistent'];
const NATIVE_EFFORTS = ['low', 'medium', 'high', 'xhigh'];
const claudeLanes = (registry) => (registry.lanes ?? []).filter((l) => l.class === 'claude-tier');
const rankedClass = (m) => (present(m?.model_class) && m.model_class !== 'none' ? m.model_class : null);
const onChain = (m, chainName) => Array.isArray(m?.chains) && m.chains.includes(chainName);

function effectiveLane(registry, lane) {
  if (!lane) return lane;
  if (lane.id === 'antigravity-t3-design' || lane.id === 'antigravity-t3-creative' || lane.id === 'antigravity-t3-chief') {
    const base = (registry.lanes ?? []).find((l) => l.id === 'antigravity-t3');
    return base ? { ...base, id: lane.id, label: lane.label, t3Instance: lane.t3Instance } : lane;
  }
  return lane;
}

export function effortsForClass(m, cls) {
  if (!present(m?.model_class) || m.model_class === 'none') return null;
  if (m.class_efforts && typeof m.class_efforts === 'object') {
    const list = m.class_efforts[cls] ?? (m.model_class === cls && !(m.model_class in m.class_efforts) ? m.efforts : null);
    return Array.isArray(list) && list.length ? list : null;
  }
  return m.model_class === cls ? (Array.isArray(m.efforts) ? m.efforts : []) : null;
}

export function classesAtEffort(m, effort) {
  if (!present(m?.model_class) || m.model_class === 'none') return [];
  if (m.class_efforts && typeof m.class_efforts === 'object') {
    return Object.entries(m.class_efforts)
      .filter(([, list]) => Array.isArray(list) && (!present(effort) || list.includes(effort)))
      .map(([cls]) => cls);
  }
  return !present(effort) || (m.efforts ?? []).includes(effort) ? [m.model_class] : [];
}

export function kindAllowedForModel(m, kind) {
  if (!present(kind)) return true;
  if (Array.isArray(m?.allowed_kinds) && !m.allowed_kinds.includes(kind)) return false;
  if (Array.isArray(m?.denied_kinds) && m.denied_kinds.includes(kind)) return false;
  return true;
}

export function classOfModel(table, model, registry) {
  const alias = aliasOfModel(table, model);
  if (alias) {
    return rankedClass(claudeLanes(registry).find((l) => l.id === alias)?.models?.find((m) => m.id === table.alias[alias]));
  }
  const given = String(model ?? '').toLowerCase();
  for (const lane of registry.lanes ?? []) {
    if (lane.class === 'claude-tier') continue;
    const hit = (lane.models ?? []).find((m) => m.id === given);
    if (hit) return rankedClass(hit);
  }
  return null;
}

const subscriptionJudge = (kind, lane) => kind === 'judge' && /^antigravity/i.test(lane ?? '');

function modelLanes(registry, entry, kind) {
  if (!NATIVE_ENTRIES.includes(entry)) {
    return registry.lanes.filter(l => l.id === entry).map(l => effectiveLane(registry, l));
  }
  const lanes = claudeLanes(registry);
  if (entry === 'api' && kind === 'judge' && registry.judge_fallback?.order?.length) {
    for (const lane of registry.lanes.filter(l => ['codex-t3', 'antigravity-t3'].includes(l.id))) {
      const models = lane.models.filter(m => Number.isFinite(judgePriority(registry, lane.provider, m.id)) &&
        apiJudgeEligible(m, lane.provider)).map(m => ({ ...m, chains: ['api'] }));
      lanes.push({ ...lane, id: 'api', models });
    }
  }
  return lanes;
}

function orderJudges(registry, kind, rows) {
  if (kind !== 'judge' || !registry.judge_fallback?.order?.length) return rows;
  const priority = r => judgePriority(registry, r.provider ?? r.lane.provider, r.model.id ?? r.model);
  return rows.sort((a, b) => priority(a) - priority(b));
}

let listed;
function latestFirst(rows) {
  listed ??= listOrThrow().modelsById;
  const place = new Map();
  for (const { model, idx } of rows) {
    const line = listed.get(model.id)?.line;
    if (line) place.set(line, Math.min(idx, place.get(line) ?? idx));
  }
  return rows.map((row) => {
    const entry = listed.get(row.model.id);
    return entry?.status === 'current' ? { ...row, idx: place.get(entry.line) - 0.5 } : row;
  }).sort((a, b) => a.idx - b.idx).map((row, idx) => ({ ...row, idx }));
}

export function rankedModels(registry, entry, cls, chainName, { effort = null, kind = null } = {}) {
  if (subscriptionJudge(kind, entry)) return [];
  const lanes = modelLanes(registry, entry, kind);
  const raw = lanes.flatMap((lane) => latestFirst((lane.models ?? []).map(m => judgeModel(m, kind))
    .filter((m) => Boolean(effortsForClass(m, cls)) && onChain(m, chainName) && kindAllowedForModel(m, kind))
    .map((model, idx) => ({ lane, model, idx }))));
  const preferred = preferredGptModel();
  return orderJudges(registry, kind, raw.sort((a, b) => {
    const specA = Array.isArray(a.model.allowed_kinds) && present(kind) && a.model.allowed_kinds.includes(kind) ? 0 : 1;
    const specB = Array.isArray(b.model.allowed_kinds) && present(kind) && b.model.allowed_kinds.includes(kind) ? 0 : 1;
    if (specA !== specB) return specA - specB;
    const prefA = a.model.prefer_chains?.includes(chainName) ? 0 : 1;
    const prefB = b.model.prefer_chains?.includes(chainName) ? 0 : 1;
    if (prefA !== prefB) return prefA - prefB;
    const fitsWithoutLift = (m) => {
      if (!present(effort)) return 0;
      const ce = effortsForClass(m, cls) ?? [];
      if (ce.includes(effort)) return 0;
      return EFFORT_ORDER.indexOf(effort) > EFFORT_ORDER.indexOf(ce.at(-1)) ? 1 : 2;
    };
    const fitDiff = fitsWithoutLift(a.model) - fitsWithoutLift(b.model);
    if (fitDiff !== 0) return fitDiff;
    const wantA = a.model.id === preferred ? 0 : 1;
    const wantB = b.model.id === preferred ? 0 : 1;
    return wantA !== wantB ? wantA - wantB : a.idx - b.idx;
  })).map(({ lane, model }) => ({ lane, model }));
}

function clampEffort(model, effort) {
  const accepted = model.efforts ?? [];
  if (!present(effort) || accepted.includes(effort)) return present(effort) ? effort : null;
  const below = EFFORT_ORDER.slice(0, EFFORT_ORDER.indexOf(effort)).filter((e) => accepted.includes(e));
  return below.at(-1) ?? undefined;
}

function clampEffortForClass(model, cls, effort, liftFloor = false) {
  const accepted = effortsForClass(model, cls) ?? (model.efforts ?? []);
  if (!present(effort)) {
    return model.class_efforts && accepted.length && liftFloor
      ? { effort: accepted[0], clamped: false, floor_raised: false }
      : { effort: null, clamped: false, floor_raised: false };
  }
  if (accepted.includes(effort)) return { effort, clamped: false, floor_raised: false };
  const idx = EFFORT_ORDER.indexOf(effort);
  if (idx < 0) return undefined;
  const below = EFFORT_ORDER.slice(0, idx).filter((e) => accepted.includes(e));
  if (below.length) return { effort: below.at(-1), clamped: true, floor_raised: false };
  if (liftFloor) {
    const above = EFFORT_ORDER.slice(idx + 1).filter((e) => accepted.includes(e));
    if (above.length) return { effort: above[0], clamped: false, floor_raised: true };
  }
  return undefined;
}

export function resolveModel(registry, { lane, modelClass, chain, effort = null, model = null, named = false, kind = null, liftFloor = false }) {
  const lanes = modelLanes(registry, lane, kind);
  const ranked = lanes.flatMap((l) => (l.models ?? []).map((m) => ({ lane: l, model: judgeModel(m, kind) })));
  const refusal = (next) => ({ refusal: 'no-model-for-class', next });
  if (subscriptionJudge(kind, lane)) return refusal('Antigravity subscription judges are disabled. Use api-gemini.');
  let hit;
  if (present(model)) {
    hit = ranked.find((r) => r.model.id === model);
    if (!hit) return refusal(`lane ${lane} lists no model ${model}`);
    if (rankedClass(hit.model) && !kindAllowedForModel(hit.model, kind)) {
      const bound = Array.isArray(hit.model.allowed_kinds) ? `only runs on kinds ${hit.model.allowed_kinds.join(', ')}` : `is excluded from kind ${kind}`;
      return refusal(`model ${hit.model.id} ${bound}`);
    }
  } else {
    hit = rankedModels(registry, lane, modelClass, chain, { effort, kind })[0];
    if (!hit) {
      const tickets = [...new Set(ranked.map((r) => r.model.measured_by).filter(Boolean))];
      return refusal(`lane ${lane} has no ranked ${modelClass} model for the ${chain} chain${present(kind) ? ` (kind ${kind})` : ''}${tickets.length ? `; ${tickets.join(', ')} measures it` : ''}`);
    }
  }
  const isRanked = Boolean(effortsForClass(hit.model, modelClass)) && onChain(hit.model, chain) && kindAllowedForModel(hit.model, kind);
  const anyRanked = Boolean(rankedClass(hit.model));
  if (!isRanked && (!named || anyRanked)) return refusal(`model ${hit.model.id} is not ranked for ${modelClass} on the ${chain} chain of lane ${lane}`);
  const adj = isRanked
    ? clampEffortForClass(hit.model, modelClass, effort, liftFloor)
    : (() => {
        const c = clampEffort(hit.model, effort);
        return c === undefined ? undefined : { effort: c, clamped: c !== effort && present(effort), floor_raised: false };
      })();
  if (!adj) return refusal(`model ${hit.model.id} accepts no ${isRanked ? `${modelClass} ` : ''}effort at or below ${effort}`);
  const knob = hit.lane.effort_map?.values;
  return {
    laneId: hit.lane.id,
    provider: hit.lane.provider ?? null,
    model: hit.model.id,
    effort_resolved: adj.effort,
    effort_sent: adj.effort === null ? null : (knob?.[adj.effort] ?? adj.effort),
    clamped: adj.clamped,
    floor_raised: adj.floor_raised,
    ranked: isRanked,
    evidence: isRanked ? hit.model.evidence ?? null : null,
  };
}

const fieldOf = (row, f) => (row.pending?.[f] ? row.today?.[f] : row.proposed?.[f]);

function sizeIndex(table, size) {
  return table.effort_rules.sizes.indexOf(size);
}

export function estimateProblem(table, est) {
  if (!Number.isFinite(est?.sigma) || !Number.isFinite(est?.mean_seq) || est.sigma < 0 || est.mean_seq < 0) return 'record has no usable sigma/mean';
  const dod = est.dod;
  if (typeof dod?.passed !== 'boolean') return 'record has no boolean dod.passed: invalid estimate record';
  if (dod.failed !== undefined && !Array.isArray(dod.failed)) return 'record dod.failed is not an array: invalid estimate record';
  if (!dod.passed) return `estimate DoD refused (${(dod.failed ?? []).join(', ') || 'unspecified'})`;
  if (est.range !== undefined) {
    const sizes = table.effort_rules.sizes;
    const r = est.range;
    const pair = Array.isArray(r) && r.length === 2 && r.every((s) => sizes.includes(s));
    if (!pair || sizes.indexOf(r[0]) > sizes.indexOf(r[1])) return 'record range is not a [low, high] pair of sizes in order';
  }
  const ceiling = table.effort_rules.plan_first_sigma_gte;
  if (est.sigma >= ceiling) return `sigma ${est.sigma} >= ${ceiling}: plan-first or split, no implementation worker`;
  return null;
}

function computeFacts(table, snapshot, ask) {
  const est = ask.estimate ?? null;
  const problem = est !== null ? estimateProblem(table, est) : null;
  const guard = est?.g1 === 'yes';
  const top = sizeIndex(table, est?.range?.[1]);
  const trust = snapshot?.trust === 'yes' ? 'yes' : 'no';
  return {
    problem,
    refused: problem !== null,
    trust,
    large: guard || (top >= 0 && top >= sizeIndex(table, table.effort_rules.large_from)),
    small: est !== null && top >= 0 && top <= sizeIndex(table, table.effort_rules.small_top) && !guard && trust !== 'yes',
    finding: ask.phase === 're-judge' && ask.delta_class === 'finding',
    first_non_trust: ask.phase === 'first' && ask.delta_class === 'non-trust',
    first: ask.phase === 'first' ? 'yes' : 'no',
    judge_trust: ask.kind === 'judge' && ask.delta_class === 'trust',
  };
}

function spareValue(snapshot, ask, row, facts, chainName) {
  const value = row.when_spare;
  if (!value || row.pending?.when_spare || ask.step?.rung) return null;
  if (snapshot?.spare?.value !== 'yes' || ask.spare_no || ask.api) return null;
  if ((snapshot.lane ?? 'native') !== 'native') return null;
  const bank = snapshot.lanes ? snapshot.lanes.fable?.bank : (snapshot.native_bank ?? 'spent');
  if (bank === 'spent') return null;
  if (value.chains && !value.chains.includes(chainName)) return null;
  if (value.when && !Object.entries(value.when).every(([k, v]) => facts[k] === v)) return null;
  return value;
}

function rowsMatching(rows, facts) {
  const matched = [];
  for (const r of rows) {
    const when = r.when;
    if (!when) { matched.push(r); continue; }
    if (when.otherwise) { if (matched.length === 0) matched.push(r); continue; }
    if (Object.entries(when).every(([k, v]) => facts[k] === v)) matched.push(r);
  }
  return matched;
}

function candidates(registry, snapshot, chainName, chain, cls, { effort = null, kind = null, provider, exclude_family } = {}) {
  const out = [];
  for (const entry of chain.lanes) {
    const ranked = rankedModels(registry, entry, cls, chainName, { effort, kind })
      .filter(({ lane }) => entry !== 'api' || kind !== 'judge' ||
        (!snapshot.cooldowns?.[lane.provider] && (!provider || provider === lane.provider)))
      .filter(({ model }) => kind !== 'judge' || !effort || effortsForClass(model, cls).includes(effort))
      .filter(({ lane, model }) => !inExcludedFamily({ exclude_family }, model.id, lane.provider ?? (NATIVE_ENTRIES.includes(entry) ? 'anthropic' : null)));
    if (!ranked.length) continue;
    if (NATIVE_ENTRIES.includes(entry)) {
      const alias = ranked[0].lane.id;
      const transport = entry === 'api' && kind === 'judge' && ranked[0].lane.provider !== 'anthropic'
        ? snapshot.apiTransport : null;
      const L = transport ?? snapshot.lanes[entry === 'native' ? alias : entry];
      const bank = entry === 'parent' ? snapshot.lanes[alias]?.bank : L?.bank;
      out.push({ entry, lane: entry === 'native' ? alias : entry, laneId: alias, alias, model: ranked[0].model.id, provider: ranked[0].lane.provider ?? 'anthropic', up: Boolean(L?.up), bank: bank ?? 'unknown', egress: 'allow' });
      continue;
    }
    const models = ranked.map((r) => r.model.id);
    const L = snapshot.lanes[entry];
    const bankOfModel = (id) => L?.models?.[id]?.bank ?? L?.bank ?? 'unknown';
    const fallbackBank = provider ? 'unknown' : 'spent';
    const model = models.find((id) => bankOfModel(id) === 'open') ?? models.find((id) => bankOfModel(id) === fallbackBank) ?? models[0];
    out.push({ entry, lane: entry, laneId: entry, alias: model, model, provider: ranked[0].lane.provider ?? null, up: Boolean(L?.up), bank: bankOfModel(model), note: L?.note ?? '', egress: L?.egress ?? 'deny' });
  }
  return out;
}

const BANK_NOTE = {
  spent: 'bank spent: the lane is returned last and usage-preflight decides whether the launch starts',
  unknown: 'bank unknown: usage-preflight decides whether the launch starts',
};

function baseChainEntryForLane(laneId) {
  if (laneId === 'antigravity-t3-design' || laneId === 'antigravity-t3-creative' || laneId === 'antigravity-t3-chief') return 'antigravity-t3';
  return laneId;
}

function withBankNote(pick) {
  const out = { lane: pick.lane, laneId: pick.laneId, alias: pick.alias, model: pick.model, bank: pick.bank };
  if (BANK_NOTE[pick.bank]) out.bank_note = BANK_NOTE[pick.bank];
  return out;
}

function pickLaneless(table, registry, chain, chainName, cls, ask) {
  const opts = { effort: ask._target_effort ?? null, kind: ask.kind ?? null };
  if (present(ask.named_lane)) {
    const first = rankedModels(registry, baseChainEntryForLane(ask.named_lane), cls, chainName, opts)[0];
    return { lane: ask.named_lane, laneId: ask.named_lane, alias: first?.model.id ?? null, model: first?.model.id ?? null };
  }
  if (present(ask.provider) || present(ask.exclude_family) || ask.kind === 'judge') {
    const ranked = chain.lanes.flatMap(e => rankedModels(registry, e, cls, chainName, opts));
    const first = orderJudges(registry, ask.kind, ranked).find((r) => {
      const provider = r.lane.provider ?? 'anthropic';
      return (!ask.provider || ask.provider === provider) && !inExcludedFamily(ask, r.model.id, provider);
    });
    if (!first) return { no_model: `no eligible ${cls} model for the requested family constraints on the ${chainName} chain` };
    return { lane: null, laneId: first?.lane.id ?? null, alias: aliasOfModel(table, first?.model.id) ?? first?.model.id ?? null, model: first?.model.id ?? null };
  }
  const first = rankedModels(registry, 'native', cls, chainName, opts)[0];
  return { lane: null, laneId: first?.lane.id ?? null, alias: first?.lane.id ?? null, model: first?.model.id ?? null };
}

function isLegacyNamedOnly(registry, chain, named, callerModel) {
  if (!chain.named_only?.includes(named)) return false;
  const baseLane = effectiveLane(registry, (registry.lanes ?? []).find((l) => l.id === named));
  const hasAnyRanked = (baseLane?.models ?? []).some((m) => Boolean(rankedClass(m)));
  if (!hasAnyRanked) return true;
  if (!present(callerModel)) return false;
  const callerEntry = (baseLane?.models ?? []).find((m) => m.id === callerModel);
  return !callerEntry || !rankedClass(callerEntry);
}

function nativeCallerTierDown(table, snapshot, named, callerModel) {
  if (named !== 'native' || !present(callerModel)) return null;
  const tier = aliasOfModel(table, callerModel);
  return tier && !snapshot.lanes[tier]?.up ? tier : null;
}

function pickNamedLane(table, registry, snapshot, chain, chainName, cls, ask) {
  const named = ask.named_lane;
  const entry = baseChainEntryForLane(named);
  if (named === 'antigravity-t3-chief' && ask.kind !== 'chief') return { refuse: `lane ${named} takes ROUTE: chief only, not ${ask.kind}` };
  const L = named === 'native'
    ? { up: claudeLanes(registry).some((l) => snapshot.lanes[l.id]?.up), bank: 'open', egress: 'allow' }
    : snapshot.lanes[named];
  if (isLegacyNamedOnly(registry, chain, named, ask.caller_model)) {
    if (!present(ask.caller_model)) return { refuse: `lane ${named} is used by name with the model the caller names; none was named` };
    if (!L?.up) return { refuse: `lane ${named} is down` };
    if (L.egress !== 'allow') return { refuse: `lane ${named} may not see this content` };
    return { lane: named, laneId: named, alias: aliasOfModel(table, ask.caller_model), model: ask.caller_model, bank: L.bank ?? 'unknown', named: true };
  }
  const onThisChain = chain.lanes.includes(entry) || chain.named_only?.includes(named) || (NATIVE_ENTRIES.includes(named) && chain.lanes.some((e) => NATIVE_ENTRIES.includes(e)));
  if (!onThisChain) return { refuse: `lane ${named} is not on the ${chainName} chain by name` };
  if (!L?.up) return { refuse: `lane ${named} is down` };
  if (!NATIVE_ENTRIES.includes(named) && L.egress !== 'allow') return { refuse: `lane ${named} may not see this content` };
  const nativeLaneOf = (id) => aliasOfModel(table, id)
    ?? claudeLanes(registry).find((l) => (l.models ?? []).some((m) => m.id === id))?.id;
  const bankOfModel = (id) => named === 'parent' || named === 'native'
    ? snapshot.lanes[nativeLaneOf(id)]?.bank ?? 'unknown'
    : L.models?.[id]?.bank ?? snapshot.lanes[entry]?.models?.[id]?.bank ?? L.bank ?? snapshot.lanes[entry]?.bank ?? 'unknown';
  if (present(ask.caller_model)) {
    const downTier = nativeCallerTierDown(table, snapshot, named, ask.caller_model);
    if (downTier) return { refuse: `lane ${downTier} is down` };
    const mBank = bankOfModel(ask.caller_model);
    if (mBank === 'spent') return { bank_refuse: `bank spent on lane ${named} for model ${ask.caller_model}${L.note ?? ''}; refusing rather than downgrading` };
    return { lane: named, laneId: named, alias: aliasOfModel(table, ask.caller_model) ?? ask.caller_model, model: ask.caller_model, bank: mBank };
  }
  const allRanked = rankedModels(registry, named, cls, chainName, { effort: ask._target_effort ?? null, kind: ask.kind ?? null });
  if (!allRanked.length) return { lane: named, laneId: named, alias: null, model: null, bank: L.bank ?? 'unknown' };
  const ranked = named === 'native' ? allRanked.filter((r) => snapshot.lanes[r.lane.id]?.up) : allRanked;
  if (!ranked.length) return { refuse: `lane ${allRanked[0].lane.id} is down` };
  const openOrUnknown = ranked.map((r) => r.model.id).filter((id) => bankOfModel(id) !== 'spent');
  if (!openOrUnknown.length) return { bank_refuse: `bank spent on lane ${named}${L.note ?? allRanked.map((r) => snapshot.lanes[r.lane.id]?.note).find(Boolean) ?? ''}; refusing rather than downgrading` };
  const model = openOrUnknown.find((id) => bankOfModel(id) === 'open') ?? openOrUnknown[0];
  const pickedLaneId = NATIVE_ENTRIES.includes(named) ? ranked.find((r) => r.model.id === model).lane.id : named;
  return withBankNote({ lane: named === 'native' ? pickedLaneId : named, laneId: pickedLaneId, alias: aliasOfModel(table, model) ?? model, model, bank: bankOfModel(model) });
}

function pickPinnedProvider(cands, chainName, cls, ask) {
  const provCands = cands.filter((c) => c.provider === ask.provider);
  if (!provCands.length) return { no_model: `provider ${ask.provider} has no ranked ${cls} model for kind ${ask.kind} on the ${chainName} chain` };
  const upEgress = provCands.filter((c) => c.up && (NATIVE_ENTRIES.includes(c.entry) || c.egress === 'allow'));
  if (!upEgress.length) return { refuse: `no lane of provider ${ask.provider} on the ${chainName} chain may see this content and is up` };
  const nonSpent = upEgress.filter((c) => c.bank !== 'spent');
  if (!nonSpent.length) return { bank_refuse: `bank spent on provider ${ask.provider}${upEgress.find((c) => c.note)?.note ?? ''}; refusing rather than downgrading` };
  return withBankNote(nonSpent.find((c) => c.bank === 'open') ?? nonSpent[0]);
}

function pickExcludedFamily(cands, chainName, cls, ask) {
  const cross = cands.filter((c) => !inExcludedFamily(ask, c.model, c.provider) && c.up && c.egress === 'allow' &&
    (c.bank === 'open' || (c.entry === 'api' && ask.kind === 'judge' && c.bank === 'unknown')));
  if (!cross[0]) return { refuse: `no open lane outside family ${ask.exclude_family} on the ${chainName} chain may see this content and fills ${cls}` };
  return withBankNote(cross[0]);
}

function pickLane(table, registry, snapshot, chainName, cls, ask) {
  const chain = table.chains[chainName];
  if (!snapshot?.lanes) return pickLaneless(table, registry, chain, chainName, cls, ask);
  const apiJudge = chainName === 'api' && ask.kind === 'judge' && ask.named_lane === 'api' && !ask.caller_model;
  if (present(ask.named_lane) && !apiJudge) return pickNamedLane(table, registry, snapshot, chain, chainName, cls, ask);
  const cands = candidates(registry, snapshot, chainName, chain, cls, { effort: ask._target_effort ?? null, kind: ask.kind, provider: ask.provider, exclude_family: ask.exclude_family });
  orderJudges(registry, ask.kind, cands);
  if (present(ask.provider)) return pickPinnedProvider(cands, chainName, cls, ask);
  if (present(ask.exclude_family)) return pickExcludedFamily(cands, chainName, cls, ask);
  const nativeCand = cands.find((c) => NATIVE_ENTRIES.includes(c.entry));
  const eligible = cands.filter((c) => {
    if (!c.up || chain.fallback?.[c.entry] === 'explicit-only') return false;
    if (chain.fallback?.[c.entry] === 'native-spent' && nativeCand?.bank !== 'spent' &&
        !(ask.kind === 'judge' && (!nativeCand || Number.isFinite(judgePriority(registry, c.provider, c.model))))) return false;
    if (c.entry === 'native' || c.entry === 'parent' || c.entry === 'api') return true;
    return c.egress === 'allow' && (c.bank === 'open' || c.bank === 'spent');
  });
  const ordered = [...eligible.filter((c) => c.bank !== 'spent'), ...eligible.filter((c) => c.bank === 'spent')];
  if (!ordered[0]) return { refuse: `no lane of the ${chainName} chain may see this content and is up` };
  return withBankNote(ordered[0]);
}

function routeId(table, row, ask, snapshot, facts, moved, fallback) {
  const step = ask.step?.rung ?? null;
  const pin = present(ask.provider) || present(ask.named_lane) || present(ask.exclude_family)
    ? [ask.provider ?? null, ask.named_lane ?? null, ask.exclude_family ?? null]
    : null;
  const baseParts = row.family === 'helper' || row.family === 'judge'
    ? [table.version, row.id, ask.kind, ask.phase ?? null, ask.delta_class ?? null, ask.head ?? null, step]
    : [table.version, row.id, ask.kind, ask.ticket ?? null, ask.leg ?? null, ask.estimate?.range ?? null, ask.estimate?.dod?.passed ?? null, facts.trust, step];
  const pinned = pin ? [...baseParts, pin] : baseParts;
  const parts = moved ? [...pinned, ['spare', snapshot.spare.account]] : pinned;
  if (fallback) parts.push(['same_family_fallback', fallback.provider, fallback.model]);
  return createHash('sha256').update(JSON.stringify(parts)).digest('hex').slice(0, 12);
}

function callerQualifiedClasses(table, registry, callerModel, callerEffort) {
  const alias = aliasOfModel(table, callerModel);
  if (alias) {
    const c = classOfModel(table, callerModel, registry);
    return c ? [c] : [];
  }
  const given = String(callerModel).toLowerCase();
  for (const l of registry.lanes ?? []) {
    const m = (l.models ?? []).find((x) => x.id === given);
    if (m) return classesAtEffort(m, callerEffort);
  }
  return [];
}

function isLeafForbidden(table, snapshot, facts, ask) {
  if (snapshot?.session_trust === 'yes' || facts.trust === 'yes') return true;
  if ((table.leaf_exclusions?.classes ?? []).includes(snapshot?.class)) return true;
  const normFiles = (ask.files ?? []).map((f) => posix.normalize(f));
  return (table.leaf_exclusions?.path_patterns ?? []).map((p) => new RegExp(p)).some((re) => normFiles.some((f) => re.test(f)));
}

function checkPinFlags(ask, base, refuse) {
  if (present(ask.provider) && !KNOWN_PROVIDERS.includes(ask.provider)) {
    return refuse('unknown-provider', `unknown provider ${JSON.stringify(ask.provider)}; the providers are ${KNOWN_PROVIDERS.join(', ')}`);
  }
  if (present(ask.exclude_family)) {
    if (ask.provider === ask.exclude_family) return refuse('kind-mismatch', `provider ${ask.provider} is also the excluded family`, base.id);
    if (!KNOWN_PROVIDERS.includes(ask.exclude_family)) return refuse('unknown-provider', `unknown family ${JSON.stringify(ask.exclude_family)}; the families are ${KNOWN_PROVIDERS.join(', ')}`);
    if (ask.kind !== 'judge') return refuse('kind-mismatch', `--exclude-family applies only to kind judge, not ${ask.kind}`, base.id);
  }
  return null;
}

function providerConstraintError(ask, provider, laneLabel, modelId = null) {
  if (present(ask.provider) && provider !== ask.provider) {
    return `lane ${laneLabel || 'selected'} resolves to provider ${provider || 'unknown'}, not pinned provider ${ask.provider}`;
  }
  if (present(ask.exclude_family) && ((!provider && !modelId) || inExcludedFamily(ask, modelId, provider))) {
    return `cannot select this lane outside excluded family ${ask.exclude_family}`;
  }
  return null;
}

function checkResolvedLane(ask, lane, resolved, baseId, refuse, snapshot) {
  if (resolved.refusal) return refuse(resolved.refusal, resolved.next, baseId);
  if (ask.kind === 'judge' && lane.lane === 'api' && snapshot.cooldowns?.[resolved.provider]) {
    return refuse('no-lane', `provider ${resolved.provider} is on cooldown`, baseId);
  }
  const err = providerConstraintError(ask, resolved.provider, lane.lane ?? lane.laneId, resolved.model);
  return err ? refuse('no-lane', err, baseId) : null;
}

const chainNameFor = (row, ask) => {
  if (ask.api) return 'api';
  return ask.role === 't3' && row.thread_chain ? row.thread_chain : row.chain;
};

function effortOnModel(model, effort) {
  const accepted = model.efforts ?? [];
  if (accepted.includes(effort)) return effort;
  const at = EFFORT_ORDER.indexOf(effort);
  return EFFORT_ORDER.slice(0, at).findLast((e) => accepted.includes(e)) ?? EFFORT_ORDER.slice(at + 1).find((e) => accepted.includes(e));
}

const pointFit = (p) => {
  if (p.effort === 'top') return 0;
  return p.effort === null ? 1 : 2;
};

function frontierCandidates(row, snapshot, { registry, models, frontier, chain, chainName, kind, effort, ask = {} }) {
  const bandAt = (name) => (models.bands ?? []).findIndex((b) => b.name === name);
  const floor = bandAt(row.frontier.band_floor);
  if (floor < 0 || !chain) return [];
  const inScope = frontier.points.filter((p) => Object.hasOwn(row.frontier.benchmarks, p.benchmark) && (p.kinds === undefined || p.kinds.includes(kind)));
  const shadowed = new Set(modelData.shadowedPoints(inScope));
  const usable = inScope.filter((p) => !shadowed.has(p));
  const pairs = new Map();
  for (const entry of chain.lanes) {
    if (subscriptionJudge(kind, entry) || chain.fallback?.[entry] === 'explicit-only') continue;
    const lanes = NATIVE_ENTRIES.includes(entry) ? claudeLanes(registry) : (registry.lanes ?? []).filter((l) => l.id === entry);
    for (const lane of lanes) {
      const state = snapshot.lanes[entry === 'api' ? entry : lane.id];
      const native = lane.class === 'claude-tier';
      const provider = lane.provider ?? (native ? 'anthropic' : null);
      if (!state?.up || (!native && state.egress !== 'allow')) continue;
      if (ask.provider && ask.provider !== provider) continue;
      if (ask.named_lane && (ask.named_lane === 'native' ? !native : ask.named_lane !== lane.id)) continue;
      for (const m of lane.models ?? []) {
        if (!rankedClass(m) || !onChain(m, chainName) || !kindAllowedForModel(m, kind)) continue;
        if (inExcludedFamily(ask, m.id, provider)) continue;
        if ((state.models?.[m.id]?.bank ?? state.bank) === 'spent') continue;
        if (bandAt(modelData.resolveModelId(models, m.id).band) < floor) continue;
        const laneDefault = [m.effort, lane.effort].find((e) => EFFORT_ORDER.includes(e));
        const fallback = effortOnModel(m, laneDefault ?? effort ?? 'medium');
        for (const p of usable.filter((x) => x.model === m.id)) {
          const at = pointFit(p) === 2 ? p.effort : fallback;
          if (!at || !(m.efforts ?? []).includes(at)) continue;
          const key = `${m.id}@${at}`;
          const pair = pairs.get(key) ?? { model: m.id, effort: at, lane: lane.id, points: new Map() };
          const held = pair.points.get(p.benchmark);
          const better = held && (p.vendor_sourced === held.vendor_sourced ? pointFit(p) > pointFit(held) : !p.vendor_sourced);
          if (!held || better) pair.points.set(p.benchmark, p);
          pairs.set(key, pair);
        }
      }
    }
  }
  return [...pairs.values()];
}

export function scorePairs(pairs, weights) {
  const total = Object.values(weights).reduce((sum, w) => sum + w, 0);
  const best = {};
  const cheapest = {};
  for (const pair of pairs) {
    for (const [b, p] of pair.points) {
      best[b] = Math.max(best[b] ?? 0, p.score);
      if (p.cost_per_task_usd !== null) cheapest[b] = Math.min(cheapest[b] ?? Infinity, p.cost_per_task_usd);
    }
  }
  return pairs.flatMap((pair) => {
    let held = 0;
    let priced = 0;
    let q = 0;
    let c = 0;
    for (const [b, p] of pair.points) {
      held += weights[b];
      q += weights[b] * (p.score / best[b]);
      if (p.cost_per_task_usd === null) continue;
      priced += weights[b];
      c += weights[b] * (p.cost_per_task_usd / cheapest[b]);
    }
    if (held < total / 2) return [];
    return [{ ...pair, q: q / held, c: priced ? c / priced : Infinity }];
  });
}

export const paretoFront = (scored) => scored.filter((a) => !scored.some((b) => b.q > a.q && b.c < a.c));

const round3 = (v) => Math.round(v * 1000) / 1000;
const pairName = (p) => `${p.model}@${p.effort}`;

export function recommend(row, snapshot, context) {
  if (!row?.frontier || !snapshot?.lanes) return null;
  const front = paretoFront(scorePairs(frontierCandidates(row, snapshot, context), row.frontier.benchmarks));
  const floor = row.frontier.q_floor * Math.max(...front.map((p) => p.q));
  const [pick] = front.filter((p) => p.q >= floor).sort((a, b) => (a.c - b.c) || (b.q - a.q) || pairName(a).localeCompare(pairName(b)));
  if (!pick) return null;
  const basis = [...pick.points.values()].some((p) => pointFit(p) < 2) ? 'table' : 'stated';
  return { model: pick.model, effort: pick.effort, lane: pick.lane, q: round3(pick.q), c: Number.isFinite(pick.c) ? round3(pick.c) : null, effort_basis: basis };
}

function withShadowPick(table, snapshot, ask, answer, registry = loadRegistry()) {
  if (answer.refusal || !modelData || !snapshot?.lanes) return answer;
  try {
    const { frontier, data } = modelData.loadFrontier();
    const row = table.rows.find((r) => r.id === answer.rule);
    const chainName = chainNameFor(row, ask);
    const effort = answer.step?.to.split(':')[1] ?? fieldOf(row, 'effort') ?? answer.effort;
    const context = { registry, models: data, frontier, chain: table.chains[chainName], chainName, kind: ask.kind, effort, ask };
    return { ...answer, frontier_pick: recommend(row, snapshot, context), frontier_version: frontier.updated };
  } catch (e) {
    fail(`frontier not read, so no frontier_pick: ${e.message}`);
    return answer;
  }
}

export function lintFrontier(doc, { table, data }) {
  const gaps = [];
  if (doc?.version !== 1) gaps.push('version must be 1');
  if (!/^\d{4}-\d{2}-\d{2}$/.test(doc?.updated)) gaps.push('updated must be a YYYY-MM-DD date');
  const extra = Object.keys(doc ?? {}).filter((k) => !['version', 'updated', 'notes', 'benchmarks', 'points'].includes(k));
  if (extra.length) gaps.push(`unknown keys: ${extra.join(', ')}`);
  const benchmarks = doc?.benchmarks ?? {};
  for (const [id, b] of Object.entries(benchmarks)) if (!b?.label || b.higher_is_better !== true) gaps.push(`benchmark ${id} needs a label and higher_is_better: true`);
  const points = Array.isArray(doc?.points) ? doc.points : [];
  if (!points.length) gaps.push('points must be a non-empty list');
  points.forEach((p, i) => {
    const problem = modelData.pointProblem(p, benchmarks);
    if (problem) gaps.push(`point ${i} (${p?.model} on ${p?.benchmark}) ${problem}`);
  });
  const bands = new Set((data.bands ?? []).map((b) => b.name));
  for (const row of table.rows.filter((r) => r.frontier)) {
    const { benchmarks: weights = {}, band_floor: floor, q_floor: qFloor } = row.frontier;
    const known = Object.keys(weights).length && Object.entries(weights).every(([b, w]) => Object.hasOwn(benchmarks, b) && Number.isFinite(w) && w > 0);
    if (!known || !bands.has(floor) || !(Number.isFinite(qFloor) && qFloor > 0 && qFloor <= 1)) gaps.push(`row ${row.id} has a frontier block with a bad benchmarks, band_floor or q_floor`);
  }
  const registered = new Set(data.models.map((m) => m.id));
  return {
    gaps,
    shadowed: modelData.shadowedPoints(points.filter(Boolean)).map((p) => `${p.model} ${p.effort ?? 'unstated effort'} on ${p.benchmark}`),
    orphans: [...new Set(points.map((p) => p?.model).filter((id) => id && !registered.has(id)))],
  };
}

function frontierLint(table) {
  if (!modelData) { fail('frontier needs scripts/models/model-data.mjs'); return 2; }
  const { frontier, data, warnings } = modelData.loadFrontier();
  const { gaps, shadowed, orphans } = lintFrontier(frontier, { table, data });
  for (const g of [...warnings, ...gaps]) fail(g);
  for (const s of shadowed) process.stdout.write(`frontier lint: shadowed: ${s} (an independent point scores instead)\n`);
  for (const id of orphans) process.stdout.write(`frontier lint: warning: orphan model id ${id} is not in the model registry or the overlay\n`);
  if (warnings.length || gaps.length) return 1;
  process.stdout.write(`frontier lint: ok (${frontier.updated})\n`);
  return 0;
}

export function decide(table, snapshot, ask, registry = loadRegistry()) {
  if (snapshot?.spare?.value !== 'yes') return decideOne(table, snapshot, ask, registry);
  const spared = decideOne(table, snapshot, ask, registry);
  const full = !snapshot.opt_out && !(snapshot.spare.used < table.spare_cap_6h);
  if (spared.spare && !full) return spared;
  const plain = decideOne(table, { ...snapshot, spare: undefined }, ask, registry);
  if (spared.spare) plain[plain.refusal ? 'next' : 'reason'] += '; spare cap reached';
  return plain;
}

function startClass(table, registry, base, ask) {
  let cls = fieldOf(base, 'class');
  let effort = fieldOf(base, 'effort');
  const pending = base.pending ?? {};
  if (base.family === 'chief' && present(ask.caller_model)) {
    const classes = callerQualifiedClasses(table, registry, ask.caller_model, ask.caller_effort);
    const permitted = [cls, 'top'];
    if (pending.class) permitted.push(base.proposed.class);
    cls = permitted.find((candidate) => classes.includes(candidate)) ?? cls;
  } else if (pending.class && present(ask.caller_model)) {
    const classes = callerQualifiedClasses(table, registry, ask.caller_model, ask.caller_effort);
    cls = classes.find((c) => c === base.today.class || c === 'standard') ?? cls;
  }
  if (pending.effort && present(ask.caller_effort) && table.ladder.includes(`${cls}:${ask.caller_effort}`)) effort = ask.caller_effort;
  return { cls, effort };
}

const OPENAI_API_KINDS = ['review', 'critic-spec', 'critic-plan', 'judge', 'consult'];

const wantsCodex = (ask) => ask.provider === 'openai-codex' || String(ask.named_lane ?? '').startsWith('codex-t3');

export function readOpenaiApi(env = process.env) {
  const no = (reason) => ({ ok: false, reason });
  if (!creditLedger) return no('the credit ledger library is missing');
  if (env.HIMMEL_API_LANE !== 'on') return no('the api lane is OFF (HIMMEL_API_LANE is not on)');
  const letter = env.HIMMEL_OPENAI_ACCOUNT;
  if (!creditLedger.ACCOUNTS.includes(letter)) return no('HIMMEL_OPENAI_ACCOUNT names no account');
  const base = {
    ...env,
    HIMMEL_API_ACCOUNT: letter,
    HIMMEL_API_CREDIT_CONFIG: env.HIMMEL_OPENAI_CREDIT_CONFIG || join(homedir(), '.himmel/state/api-credit-openai/config.json'),
    HIMMEL_API_SNAPSHOT_OPTIONAL: '1',
  };
  delete base.HIMMEL_API_CREDIT_STATE;
  const roster = creditLedger.configuredAccount(base);
  if (roster.verdict) return no(`roster: ${roster.reason}`);
  const state = creditLedger.creditState('status', {}, { ...base, HIMMEL_API_CREDIT_SNAPSHOT: join(dirname(roster.ledger_path), 'snapshot.json') });
  if (state.verdict !== 'PROCEED') return no(`ledger: ${state.reason ?? state.verdict}`);
  if (state.marked_exhausted) return no(`account ${letter} is marked out of credit`);
  if (state.key_rejected_at) return no(`account ${letter} had its key rejected`);
  if (!(Number(state.available_est_usd) > 0)) return no(`account ${letter} has no credit left under its cap`);
  return { ok: true, account: letter };
}

function openaiApiRoute(table, registry, ask, { cls, effort, chainName }) {
  const asked = String(ask.caller_model ?? '').startsWith('gpt-') ? ask.caller_model : null;
  const pick = resolveModel(registry, { lane: 'codex-t3', modelClass: cls, chain: chainName, effort, model: asked, kind: ask.kind, liftFloor: true });
  if (pick.refusal) return { why: pick.next };
  const wanted = pick.effort_resolved === 'persistent' ? 'xhigh' : pick.effort_resolved;
  if (ask.kind !== 'judge') return { pick, effort: wanted };
  const rank = (c) => table.classes.indexOf(c);
  const needed = Math.max(rank(cls), rank('deep'));
  const sent = ['high', 'xhigh'].find((e) => EFFORT_ORDER.indexOf(e) >= EFFORT_ORDER.indexOf(wanted) &&
    rank(effectiveJudgeClass('openai', pick.model, e, registry)) >= needed);
  return sent ? { pick, effort: sent } : { why: `${pick.model} has no judge effort for class ${cls}` };
}

const API_JUDGE_USE = {
  launcher: 'bash scripts/api-lane/judge-call.sh',
  limits: 'one question: read-only Read, Glob and Grep on the reviewed commit when that commit is in the checkout, else tool-free with the whole evidence pack in the question; no edits, no commands',
};
const API_ONE_SHOT_USE = {
  launcher: 'node scripts/api-lane/openai-api.mjs',
  limits: 'tool-free one-shot: the prompt carries the whole evidence pack; no edits, no commands',
};

function openaiApiFallback(table, registry, ask, snapshot, lane, at) {
  const api = snapshot?.openaiApi;
  if (!lane.bank_refuse || !api || !OPENAI_API_KINDS.includes(ask.kind) || !wantsCodex(ask)) return null;
  if (!api.ok) return { why: api.reason };
  const cooling = ['openai', 'openai-api'].find((p) => snapshot.cooldowns?.[p]);
  if (cooling) return { why: `provider ${cooling} is on cooldown` };
  if (['openai-codex', 'openai', 'openai-api'].includes(ask.exclude_family)) return { why: `family ${ask.exclude_family} is excluded` };
  const { why, pick, effort } = openaiApiRoute(table, registry, ask, at);
  if (why) return { why };
  return {
    lane: { lane: 'openai-api', model: pick.model, alias: pick.model, bank: 'open' },
    resolved: { ...pick, provider: 'openai-api', effort_resolved: effort, effort_sent: effort },
    extra: { api_fallback: { from: 'openai-codex', because: lane.bank_refuse, ...(ask.kind === 'judge' ? API_JUDGE_USE : API_ONE_SHOT_USE) } },
  };
}

function resolveRouted(registry, lane, { selection, cls, chainName, effort, ruleId, refuse, snapshot }) {
  const resolved = lane.laneId
    ? resolveModel(registry, { lane: lane.laneId, modelClass: cls, chain: chainName, effort, model: lane.model, named: Boolean(lane.named), kind: selection.kind, liftFloor: true })
    : { provider: null, effort_resolved: effort ?? null, effort_sent: effort ?? null, clamped: false, floor_raised: false, ranked: false, evidence: null };
  return { resolved, error: checkResolvedLane(selection, lane, resolved, ruleId, refuse, snapshot) };
}

function needsDefaultRow(table, registry, ask, pick) {
  const tier = claudeLanes(registry).find((l) => (l.id === pick.laneId || NATIVE_ENTRIES.includes(pick.laneId)) && l.models?.some((m) => m.id === pick.model));
  const latest = table.alias?.[tier?.id];
  if (!latest || pick.model === ask.caller_model || tier.models.some((m) => m.id === latest)) return pick;
  return { no_model: `${latest} is the default ${tier.id} but has no row on that lane in lanes.json` };
}

function decideOne(table, snapshot, ask, registry) {
  const tv = table.version;
  const refuse = (refusal, next, rule = null, extra = {}) => ({ refusal, next, rule: rule ?? refusal, table_version: tv, ...extra });
  const allRows = table.rows.filter((r) => r.kinds.includes(ask.kind));
  if (!allRows.length) {
    const kinds = [...new Set(table.rows.flatMap((r) => r.kinds))].sort();
    return refuse('unknown-kind', `no route is named for kind ${JSON.stringify(ask.kind)}; the kinds are ${kinds.join(', ')}`);
  }
  if (present(ask.stated_kind) && ask.stated_kind !== ask.kind) {
    return refuse('kind-mismatch', `the stated kind ${ask.stated_kind} differs from the computed kind ${ask.kind}; the computed kind routes`);
  }
  if (present(ask.agent_type)) {
    const mapped = own(table.agent_types, ask.agent_type);
    const leafToResearch = ask.kind === 'research' && table.rows.some((r) => r.kinds.includes(mapped) && fieldOf(r, 'class') === 'leaf');
    const alsoKind = own(table.agent_also_kinds, ask.agent_type)?.includes(ask.kind);
    if (mapped && mapped !== ask.kind && !leafToResearch && !alsoKind) return refuse('kind-mismatch', `agent type ${ask.agent_type} is kind ${mapped}, not ${ask.kind}`);
  }

  const facts = computeFacts(table, snapshot, ask);
  const matched = rowsMatching(allRows, facts);
  const base = matched[0];
  if (base.refusal) return refuse(base.refusal, 'route a design leg (kind design) for this ticket, not a build', base.id, { reason: facts.problem });

  const pending = base.pending ?? {};
  const step = ask.step ?? null;

  const chainName = chainNameFor(base, ask);
  const pinError = checkPinFlags(ask, base, refuse);
  if (pinError) return pinError;
  let { cls, effort } = startClass(table, registry, base, ask);
  const spare = spareValue(snapshot, ask, base, facts, chainName);
  let moved = Boolean(spare?.class && !step);
  if (moved) ({ class: cls, effort } = spare);

  const from = `${cls}:${effort}`;
  const at = table.ladder.indexOf(from);
  const to = step?.rung === '+1' && at >= 0 ? table.ladder[at + 1] : null;
  if (to) [cls, effort] = to.split(':');

  if (cls === 'leaf' && isLeafForbidden(table, snapshot, facts, ask)) {
    return refuse('kind-mismatch', `a leaf route is never returned in a trust-path, hooks, vault or PHI session; ask kind research (Sonnet at medium) instead: open the prompt with ROUTE: research, model: sonnet, effort: medium, keeping this agent type or using general-purpose`, base.id);
  }

  if (ask.api && !base.api_ok) return refuse('kind-mismatch', `kind ${ask.kind} has no API route`, base.id);

  let selection = { ...ask, _target_effort: effort };
  let lane = pickLane(table, registry, snapshot, chainName, cls, selection);
  if (ask.exclude_family && !ask.provider && !ask.named_lane && ask.require_cross_family !== 'true' &&
      registry.judge_fallback?.allow_same_family_fallback === true &&
      (lane.refuse || lane.no_model)) {
    selection = { ...selection, provider: ask.exclude_family, exclude_family: null };
    lane = pickLane(table, registry, snapshot, chainName, cls, selection);
  }
  const fell = openaiApiFallback(table, registry, ask, snapshot, lane, { cls, effort, chainName });
  if (fell?.why) return refuse('bank-spent', `${lane.bank_refuse} (openai-codex subscription bank); OpenAI API bank also unavailable: ${fell.why}`, base.id);
  lane = needsDefaultRow(table, registry, ask, fell ? fell.lane : lane);
  if (lane.bank_refuse || lane.no_model || lane.refuse) {
    return lane.bank_refuse ? refuse('bank-spent', lane.bank_refuse, base.id) : refuse(lane.no_model ? 'no-model-for-class' : 'no-lane', lane.no_model ?? lane.refuse, base.id);
  }
  const { resolved, error } = fell ?? resolveRouted(registry, lane, { selection, cls, chainName, effort, ruleId: base.id, refuse, snapshot });
  if (error) return error;

  if (moved && !claudeLanes(registry).some((l) => l.id === lane.laneId)) moved = false;
  const fallback = ask.exclude_family && !selection.exclude_family;
  const id = routeId(table, base, ask, snapshot, facts, moved, fallback && { provider: resolved.provider, model: lane.model });
  const review = matched.map((r) => fieldOf(r, 'review')).find(Boolean) ?? false;
  const { when_spare: _spareMark, ...shownPending } = pending;
  const answer = {
    route_id: id,
    rule: base.id,
    also: matched.slice(1).map((r) => r.id),
    class: cls,
    lane: lane.lane,
    model: lane.model,
    alias: lane.alias,
    effort: resolved.effort_resolved,
    agent_type: fieldOf(base, 'agent_type') ?? null,
    review,
    top_rung: fieldOf(base, 'top_rung'),
    pending: shownPending,
    reason: `${base.id}: ${base.why}`,
    table_version: tv,
  };
  for (const k of ['provider', 'effort_sent', 'clamped', 'ranked', 'evidence']) answer[k] = resolved[k];
  if (fallback) answer.same_family_fallback = true;
  Object.assign(answer, fell?.extra);
  if (lane.bank) answer.bank = lane.bank;
  if (lane.bank_note) answer.bank_note = lane.bank_note;
  if (to) answer.step = { from, to, authority: step.authority, pointer: step.pointer };
  if (moved) answer.spare = { account: snapshot.spare.account, at: new Date().toISOString() };
  return answer;
}

const BANK = { funded: 'open', spent: 'spent', unknown: 'unknown' };
const bankOf = (status) => BANK[status?.guardState] ?? 'unknown';

function egressOf(lane, corpus, matrix) {
  if (lane.class === 'claude-tier') return 'allow';
  if (!lane.provider) return 'deny';
  const verdict = evaluate(matrix, corpus, lane.provider, 'inference').verdict;
  return verdict === 'allow' || verdict === 'allow+log' ? 'allow' : 'deny';
}

const PREFLIGHT = join(REPO_ROOT, 'scripts', 'lib', 'usage-preflight.sh');
const UNKNOWN_SPARE = { value: 'unknown', account: '?' };

function parseSpare(text) {
  const m = String(text).match(/^bank-preflight: fable_spare=(yes|no|unknown) .*\baccount=([0-9a-f]{16}|\?)(\s|$)/m);
  if (!m || (m[1] === 'yes' && m[2] === '?')) return UNKNOWN_SPARE;
  return { value: m[1], account: m[2] };
}

function readSpare(env, deps) {
  try {
    if (present(env.ROUTE_SPARE_READING_FILE)) return parseSpare(readFileSync(env.ROUTE_SPARE_READING_FILE, 'utf8'));
    const r = (deps.spawn ?? spawnSync)(resolveBash(), [PREFLIGHT, '--fable-spare'], { encoding: 'utf8', env, timeout: 30000 });
    return r.error || r.status !== 0 ? UNKNOWN_SPARE : parseSpare(r.stdout);
  } catch {
    return UNKNOWN_SPARE;
  }
}

const optOutState = (env) => claudeOptOutState(env, Date.now());

let saidOptOutWins = false;
function withOptOut(registry, statuses, env = process.env) {
  const state = optOutState(env);
  if (!state) return statuses;
  const line = saidOptOutWins ? '' : optOutWinsLine(fundedMaxPctForBank('claude', env));
  if (line) process.stderr.write(`route: ${line}`);
  saidOptOutWins = true;
  const note = state === 'spent' ? ' (100% used on the current account)' : '';
  const out = new Map(statuses);
  for (const { lane, quota } of resolveBankTargets(registry, null, ['claude']).withBank) {
    if (resolveActiveAccessPath(quota).ok) out.set(lane, { ...out.get(lane), guardState: state, note });
  }
  return out;
}

function readNativeBank(deps) {
  try {
    if (activeCooldowns(deps.providerHealth ?? readProviderHealth(), deps.now ?? Date.now()).has('anthropic')) return 'spent';
    const registry = deps.registry ?? loadRegistry();
    return bankOf((deps.statuses ?? withOptOut(registry, runBankStatus(REPO_ROOT, process.env, registry, deps.bankExec))).get('fable')) === 'open' ? 'open' : 'spent';
  } catch {
    return 'spent';
  }
}

const hasLiveSpare = (table, kind) => table.rows.some((r) => r.kinds.includes(kind) && r.when_spare && !r.pending?.when_spare);

function noteSpentLanes(registry, snapshot, statuses) {
  for (const { lane, bank, quota } of resolveBankTargets(registry, null, ['claude', 'codex']).withBank) {
    const status = statuses.get(lane);
    if (status?.guardState === 'spent' && snapshot.lanes[lane]) snapshot.lanes[lane].note = status.note ?? spentNote(status.detail, fundedMaxPctForBank(bank, process.env), resolveActiveAccessPath(quota).path?.windows);
  }
}

export function collect(ask, { lanes = true, table = null, deps = {} } = {}) {
  const files = (ask.files ?? []).map((f) => posix.normalize(f));
  const trustRes = files.length ? (deps.trustRes ?? loadTrust()) : [];
  const corpus = ask.class ?? '';
  const snapshot = {
    trust: files.some((f) => trustRes.some((re) => re.test(f))) ? 'yes' : 'no',
    class: corpus,
    session_trust: ask.session_trust === 'yes' ? 'yes' : 'no',
    lanes: null,
  };
  if (!table || hasLiveSpare(table, ask.kind)) {
    const env = deps.env ?? process.env;
    snapshot.spare = ask.spare_no ? { value: 'no', account: '?' } : readSpare(env, deps);
    if (snapshot.spare.value === 'yes' && optOutState(env)) snapshot.opt_out = true;
    snapshot.lane = env.HIMMEL_CLAUDE_LANE || 'native';
    if (!lanes && snapshot.spare.value === 'yes') snapshot.native_bank = readNativeBank(deps);
  }
  if (!lanes) return snapshot;

  const registry = deps.registry ?? loadRegistry();
  const ctx = deps.ctx ?? buildCtx(REPO_ROOT, process.env);
  const matrix = deps.egressMatrix ?? loadMatrix();
  const resolved = new Set(resolveLanes(registry, ctx).map((l) => l.id));
  const cooling = activeCooldowns(deps.providerHealth ?? readProviderHealth(), deps.now ?? Date.now());
  const probeGemini = Boolean(
    cooling.has('anthropic')
    || ask.provider === 'google-antigravity'
    || String(ask.named_lane ?? '').startsWith('antigravity-t3'),
  );
  const statuses = deps.statuses ?? withOptOut(registry, runBankStatus(REPO_ROOT, process.env, registry, deps.bankExec, { probeGemini }));
  snapshot.lanes = {
    parent: { up: true, bank: 'open', egress: 'allow' },
    api: { up: deps.apiUp ?? existsSync(join(REPO_ROOT, 'scripts', 'api-lane')), bank: 'unknown', egress: 'allow' },
  };
  for (const rawLane of registry.lanes ?? []) {
    const l = effectiveLane(registry, rawLane);
    const dormant = isDormant(rawLane, ctx);
    const statusId = rawLane.id === 'antigravity-t3-design' || rawLane.id === 'antigravity-t3-creative' || rawLane.id === 'antigravity-t3-chief' ? 'antigravity-t3' : rawLane.id;
    const entry = { up: resolved.has(rawLane.id) && !dormant, bank: bankOf(statuses.get(statusId)), egress: egressOf(l, corpus, matrix) };
    if (l.models) {
      entry.models = Object.fromEntries(l.models.map((m) => [
        m.id,
        { bank: bankOf(m.quota ? statuses.get(m.id) : statuses.get(statusId)) },
      ]));
    }
    snapshot.lanes[rawLane.id] = entry;
  }
  noteSpentLanes(registry, snapshot, statuses);
  if (OPENAI_API_KINDS.includes(ask.kind) && wantsCodex(ask)) {
    const verdict = evaluate(matrix, corpus, 'openai-api', 'inference').verdict;
    snapshot.openaiApi = verdict === 'allow' || verdict === 'allow+log'
      ? (deps.openaiApi ?? readOpenaiApi(deps.env ?? process.env))
      : { ok: false, reason: `egress refuses class ${corpus || '(none stated; pass --class)'} on openai-api` };
  }
  if (cooling.size) {
    snapshot.cooldowns = Object.fromEntries(cooling);
    if (cooling.has('anthropic')) {
      snapshot.apiTransport = snapshot.lanes.api;
      for (const id of ['parent', 'api']) {
        snapshot.lanes[id] = { ...snapshot.lanes[id], up: false, bank: 'spent', cooldown: true };
      }
    }
    for (const rawLane of registry.lanes ?? []) {
      const eff = effectiveLane(registry, rawLane);
      if (!cooling.has(eff.provider ?? (eff.class === 'claude-tier' ? 'anthropic' : null))) continue;
      const entry = snapshot.lanes[rawLane.id];
      entry.up = false;
      entry.bank = 'spent';
      entry.cooldown = true;
      for (const m of Object.values(entry.models ?? {})) m.bank = 'spent';
    }
  }
  return snapshot;
}

export const providerHealthPath = (env = process.env) => env.HIMMEL_PROVIDER_HEALTH || join(homedir(), '.himmel', 'state', 'provider-health.json');

export function readProviderHealth(path = providerHealthPath()) {
  try {
    const parsed = JSON.parse(readFileSync(path, 'utf8'));
    return parsed && typeof parsed === 'object' && parsed.providers && typeof parsed.providers === 'object' ? parsed.providers : {};
  } catch {
    return {};
  }
}

const ofAnotherAccount = (provider, row) => provider === 'anthropic' && row.account && (currentAccountHash(process.env) ?? row.account) !== row.account;

export function activeCooldowns(providers, now = Date.now()) {
  const out = new Map();
  for (const [provider, row] of Object.entries(providers ?? {})) {
    const until = Date.parse(row?.cooldown_until);
    if (Number.isFinite(until) && until > now && !ofAnotherAccount(provider, row)) out.set(provider, row.cooldown_until);
  }
  return out;
}

export function parseFrontmatter(path) {
  const block = readFileSync(path, 'utf8').match(/^---\r?\n([\s\S]*?)\r?\n---/)?.[1] ?? '';
  const out = {};
  for (const line of block.split(/\r?\n/)) {
    const m = line.match(/^([A-Za-z][\w-]*):\s*(.*)$/);
    if (m) out[m[1]] = m[2].trim();
  }
  for (const key of ['tools', 'disallowedTools']) {
    if (key in out) out[key] = out[key].split(',').map((t) => t.trim()).filter(Boolean);
  }
  return out;
}

const BOOLEAN_FLAGS = new Set(['no-lanes', 'helper', 'bypass', 'api', 'lint', 'helper-doc', 'check-resilience', 'record', 'need-effort', 'escalation', 'keep-line', 'inherit-claude', 'reason-stdin', 'json', 'up-only', 'no-record']);

export function parseArgs(argv) {
  const pos = [];
  const flags = {};
  for (let i = 0; i < argv.length; i += 1) {
    const a = argv[i];
    if (!a.startsWith('--')) { pos.push(a); continue; }
    const equals = a.indexOf('=');
    if (equals > 2) { flags[a.slice(2, equals)] = a.slice(equals + 1); continue; }
    const key = a.slice(2);
    flags[key] = BOOLEAN_FLAGS.has(key) ? true : argv[(i += 1)];
  }
  return { pos, flags };
}

export function splitAuthority(text) {
  const at = text.indexOf(':');
  return at < 0 ? { authority: text, pointer: '' } : { authority: text.slice(0, at), pointer: text.slice(at + 1) };
}

export function parseRouteLine(line) {
  const m = String(line ?? '').trim().match(/^ROUTE:\s*(.+)$/);
  if (!m) return null;
  const words = m[1].trim().split(/\s+/);
  const kind = words[0];
  if (kind === 'judge') return { kind, phase: words[1], delta_class: words[2], head: words[3] };
  if (words[1] === '+1') return { kind, step: { rung: '+1', ...splitAuthority(words.slice(2).join(' ')) } };
  if (kind === 'hard-call' && words[1]) return { kind, step: splitAuthority(words.slice(1).join(' ').replace(/^([^: ]+) /, '$1:')) };
  return { kind };
}

function askFromFlags(flags) {
  const ask = { kind: flags.kind };
  const set = (key, value) => { if (present(value)) ask[key] = value; };
  set('ticket', flags.ticket);
  set('leg', flags.leg);
  set('session', flags.session);
  set('repo', flags.repo);
  set('role', flags.role);
  set('phase', flags.phase);
  set('delta_class', flags['delta-class']);
  set('caller_model', flags['caller-model']);
  set('caller_effort', flags['caller-effort']);
  set('named_lane', flags.lane);
  set('provider', flags.provider);
  set('exclude_family', flags['exclude-family']);
  set('require_cross_family', flags['require-cross-family']);
  set('class', flags.class);
  set('pr', flags.pr);
  set('head', flags.head);
  set('session_trust', flags['session-trust']);
  set('ruling_bucket', flags['ruling-bucket']);
  set('stated_kind', flags['stated-kind']);
  if (flags.api) ask.api = true;
  if (flags.spare !== undefined) {
    if (flags.spare !== 'no') throw new Error('--spare takes only no');
    ask.spare_no = true;
  }
  if (flags.files) ask.files = flags.files.split(',').filter(Boolean);
  if (flags.estimate) ask.estimate = JSON.parse(readFileSync(flags.estimate, 'utf8'));
  if (flags.step || flags.authority) {
    ask.step = { ...(flags.step ? { rung: flags.step } : {}), ...(flags.authority ? splitAuthority(flags.authority) : {}) };
  }
  return ask;
}

function parseBrief(path) {
  const text = [...outsideFences(readFileSync(path, 'utf8'))].join('\n');
  const line = (re) => text.match(re)?.[1]?.trim();
  const files = (line(/^> \*\*Writes:\*\* (.*)$/m) ?? '')
    .replace(/[,;`]/g, ' ')
    .split(/\s+/).map((f) => f.replace(/[.:)\]]+$/, '')).filter(Boolean);
  const brief = { text, files };
  const record = line(/^> \*\*Effort-record:\*\* (.+)$/m);
  if (record) brief.estimate = JSON.parse(readFileSync(record, 'utf8'));
  const stepLine = line(/^(?:> \*\*)?Route-step:(?:\*\*)? \+1 (.+)$/m);
  if (stepLine) brief.step = { rung: '+1', ...splitAuthority(stepLine) };
  if (/^(?:> \*\*)?Route-spare:(?:\*\*)? no\s*$/m.test(text)) brief.spare_no = true;
  brief.kind = text.match(/^(?:> \*\*)?Route:(?:\*\*)? (\S+) (\S+) (\S+) (\S+) (\S+) (\S+)\s*$/m)?.[2];
  return brief;
}

export function laneOfInstance(instance) {
  if (!present(instance)) return null;
  const v = String(instance).toLowerCase();
  if (v === 'codex' || v.startsWith('codex_') || v.startsWith('codex-') || v === 'openai-codex' || v === 'openai_codex' || v === 'openai') return 'codex-t3';
  if (v === 'antigravity_chief' || v === 'antigravity-t3-chief') return 'antigravity-t3-chief';
  if (v === 'antigravity_design' || v.startsWith('antigravity_design_') || v === 'antigravity-t3-design') return 'antigravity-t3-design';
  if (v === 'antigravity_creative' || v.startsWith('antigravity_creative_') || v === 'antigravity-t3-creative') return 'antigravity-t3-creative';
  if (v === 'agy' || v.startsWith('agy_') || v.startsWith('agy-') || v === 'antigravity' || v.startsWith('antigravity_') || v.startsWith('antigravity-') || v === 'google-antigravity' || v === 'google_antigravity') return 'antigravity-t3';
  if (v === 'claude' || v.startsWith('claude_') || v.startsWith('claude-') || v === 'claudeagent' || v.startsWith('claudeagent_') || v.startsWith('claudeagent-') || v === 'anthropic' || v === 'native') return 'native';
  return null;
}

function findModelLaneId(registry, model, lane = null) {
  const given = String(model ?? '').toLowerCase();
  const nonClaude = (registry.lanes ?? []).find((l) => l.class !== 'claude-tier' && (l.models ?? []).some((m) => m.id === given));
  return familyOf(given) === 'anthropic' && lane !== nonClaude?.id ? null : nonClaude?.id ?? null;
}

function compareNative(route, given, claudeAlias, isChief, instLane, add) {
  if (given.model) {
    const gotAlias = claudeAlias ?? given.model;
    if (gotAlias !== route.alias) add('model', route.alias, given.model);
  }
  if (given.effort) {
    const chiefEffortOk = isChief && present(route.effort) && NATIVE_EFFORTS.includes(given.effort) && EFFORT_ORDER.indexOf(given.effort) >= EFFORT_ORDER.indexOf(route.effort);
    if (!chiefEffortOk && given.effort !== route.effort) add('effort', route.effort, given.effort);
  }
  if (given.lane && route.lane !== null && given.lane !== route.lane) add('lane', route.lane, given.lane);
  if (instLane === 'native' && present(route.provider) && route.provider !== 'anthropic') add('lane', route.lane ?? route.provider, given.instance);
}

function compareCrossLane(table, registry, route, ask, given, baseRow, instLane, isChief, differences, add) {
  const targetLaneId = instLane ?? findModelLaneId(registry, given.model, given.lane);
  const baseLaneId = baseChainEntryForLane(targetLaneId);
  const chainName = ask.role === 't3' && baseRow?.thread_chain ? baseRow.thread_chain : (baseRow?.chain ?? 'helper');
  const rec = baseLaneId ? resolveModel(registry, { lane: baseLaneId, modelClass: route.class, chain: chainName, effort: route.effort, kind: ask.kind, liftFloor: true }) : null;
  const recModel = rec && !rec.refusal ? rec.model : (route.model ?? route.alias);
  const recEffort = rec && !rec.refusal ? (rec.effort_resolved ?? route.effort) : route.effort;
  const laneObj = baseLaneId ? effectiveLane(registry, (registry.lanes ?? []).find((l) => l.id === baseLaneId)) : null;
  if (laneObj) {
    const err = providerConstraintError(ask, laneObj.provider ?? 'anthropic', targetLaneId, given.model);
    if (err) return { kindRefusal: refused(table, 'no-lane', err, route.rule) };
  }
  const m = judgeModel(laneObj?.models?.find((x) => x.id === String(given.model ?? '').toLowerCase()), ask.kind);
  if (!m || !rankedClass(m) || !onChain(m, chainName)) {
    add('model', recModel, given.model);
    return { differences, recModel, recEffort };
  }
  if (!kindAllowedForModel(m, ask.kind)) {
    const bound = Array.isArray(m.allowed_kinds) ? `runs only on kinds ${m.allowed_kinds.join(', ')}` : `is excluded from kind ${ask.kind}`;
    return { kindRefusal: refused(table, 'kind-mismatch', `model ${m.id} ${bound}; use ${recModel} at effort ${recEffort}`, route.rule) };
  }
  const allowedClasses = isChief ? new Set([route.class, 'top']) : new Set([route.class]);
  const matchedCls = classesAtEffort(m, given.effort).find((c) => allowedClasses.has(c));
  if (!matchedCls) {
    const anyCls = [...allowedClasses].find((c) => Boolean(effortsForClass(m, c)));
    if (anyCls && present(given.effort)) {
      const needed = clampEffortForClass(m, anyCls, route.effort, true)?.effort ?? effortsForClass(m, anyCls)[0];
      add('effort', needed, given.effort);
      return { differences, recModel: m.id, recEffort: needed };
    } else {
      add('model', recModel, given.model);
    }
    return { differences, recModel, recEffort };
  }
  const floor = clampEffortForClass(m, matchedCls, route.effort, true)?.effort ?? route.effort;
  if (present(given.effort) && present(floor) && EFFORT_ORDER.indexOf(given.effort) < EFFORT_ORDER.indexOf(floor)) add('effort', floor, given.effort);
  if (given.lane && route.lane !== null && given.lane !== targetLaneId && given.lane !== route.lane) add('lane', targetLaneId ?? route.lane, given.lane);
  const selectedEffort = present(given.effort) && !differences.length ? given.effort : floor;
  const effective = resolveModel(registry, { lane: baseLaneId, model: m.id, modelClass: matchedCls, chain: chainName, effort: selectedEffort, kind: ask.kind });
  return { differences, recModel: m.id, recEffort: floor, effective, matchedCls, targetLaneId };
}

function compare(table, route, ask, given, registry = loadRegistry()) {
  const differences = [];
  const add = (field, wanted, got) => differences.push({ field, route: wanted, given: got });
  if (given.kind && given.kind !== ask.kind) add('kind', ask.kind, given.kind);
  const instLane = laneOfInstance(given.instance);
  if (present(given.instance) && !instLane) {
    return { kindRefusal: refused(table, 'no-lane', `no ranked driver lane for instance ${given.instance}`, route.rule) };
  }
  if (subscriptionJudge(ask.kind, instLane) || subscriptionJudge(ask.kind, given.lane)) {
    return { kindRefusal: refused(table, 'no-lane', 'Antigravity subscription judges are disabled. Use api-gemini.', route.rule) };
  }
  const gateLane = instLane ?? (String(given.lane ?? '').startsWith('antigravity-t3') ? given.lane : null);
  if (gateLane?.startsWith('antigravity-t3')) {
    if (ask.kind === 'chief' && gateLane !== 'antigravity-t3-chief') {
      return { kindRefusal: refused(table, 'chief-instance', `ROUTE: chief on Antigravity runs only on the antigravity_chief instance, not ${given.instance ?? given.lane}`, route.rule) };
    }
    if (ask.kind !== 'chief' && gateLane === 'antigravity-t3-chief') {
      return { kindRefusal: refused(table, 'chief-only-instance', `the antigravity_chief instance takes ROUTE: chief only, not ${ask.kind}`, route.rule) };
    }
  }
  const baseRow = table.rows.find((r) => r.id === route.rule);
  const isChief = baseRow?.family === 'chief';
  const claudeAlias = aliasOfModel(table, given.model);
  if (!((instLane && instLane !== 'native') || (present(given.model) && !claudeAlias))) {
    compareNative(route, given, claudeAlias, isChief, instLane, add);
    return { differences, recEffort: isChief && !differences.length ? given.effort : undefined };
  }
  return compareCrossLane(table, registry, route, ask, given, baseRow, instLane, isChief, differences, add);
}

function outcome(table, snapshot, ask, given, registry = loadRegistry()) {
  const route = decide(table, snapshot, ask, registry);
  if (route.refusal) return { ok: false, route, differences: [{ field: 'refusal', route: route.refusal, given: route.next }] };
  if (route.same_family_fallback) ask = { ...ask, provider: route.provider, exclude_family: null };
  const cmp = compare(table, route, ask, given, registry);
  if (cmp.kindRefusal) return { ...cmp.kindRefusal, recommendation: route };
  if (cmp.effective && !cmp.differences.length && !given.instance && !given.lane && !ask.provider && aliasOfModel(table, ask.caller_model)) {
    return { ok: false, route, differences: [{ field: 'model', route: route.model, given: given.model }] };
  }
  if (!cmp.differences.length && !cmp.effective && present(cmp.recEffort)) {
    return { ok: true, route: { ...route, effort: cmp.recEffort, effort_sent: cmp.recEffort }, differences: [] };
  }
  if (!cmp.differences.length && cmp.effective) {
    const { effective, targetLaneId } = cmp;
    if (effective.refusal) return refused(table, effective.refusal, effective.next, route.rule);
    const err = providerConstraintError(ask, effective.provider, targetLaneId, effective.model);
    if (err) return refused(table, 'no-lane', err, route.rule);
    const effectiveRoute = { ...route, class: cmp.matchedCls, lane: targetLaneId, alias: aliasOfModel(table, effective.model) ?? effective.model,
      model: effective.model, provider: effective.provider, effort: effective.effort_resolved, effort_sent: effective.effort_sent,
      clamped: effective.clamped, ranked: effective.ranked, evidence: effective.evidence };
    delete effectiveRoute.bank;
    delete effectiveRoute.bank_note;
    const laneInfo = snapshot?.lanes?.[targetLaneId] ?? snapshot?.lanes?.[effective.laneId];
    const bank = laneInfo?.models?.[effective.model]?.bank ?? laneInfo?.bank;
    if (bank) effectiveRoute.bank = bank;
    if (BANK_NOTE[bank]) effectiveRoute.bank_note = BANK_NOTE[bank];
    return { ok: true, route: effectiveRoute, differences: [] };
  }
  const effectiveRoute = cmp.recModel ? { ...route, model: cmp.recModel, effort: cmp.recEffort ?? route.effort } : route;
  return { ok: cmp.differences.length === 0, route: effectiveRoute, differences: cmp.differences };
}

const print = (value, compact = false) => process.stdout.write(`${JSON.stringify(value, null, compact ? 0 : 2)}\n`);
const fail = (message) => process.stderr.write(`route: ${message}\n`);

export function ledgerPath(env = process.env) {
  if (present(env.HIMMEL_ROUTE_LEDGER)) return env.HIMMEL_ROUTE_LEDGER;
  const store = present(env.HIMMEL_USAGE_STORE) ? env.HIMMEL_USAGE_STORE : join(env.HOME || homedir(), '.himmel', 'state', 'usage');
  return join(store, 'route-ledger.jsonl');
}

function parseRow(line) {
  let row = null;
  try { row = JSON.parse(line); } catch { return null; }
  return row && typeof row === 'object' && !Array.isArray(row) ? row : null;
}

export function readLedger(path) {
  let text;
  try { text = readFileSync(path, 'utf8'); } catch (e) {
    if (e.code === 'ENOENT') return [];
    throw e;
  }
  const rows = [];
  for (const line of text.split('\n')) {
    if (!line) continue;
    const row = parseRow(line);
    if (row) rows.push(row);
  }
  return rows;
}

const sameRow = (a, b) => a.event === b.event && (a.key_digest && b.key_digest ? a.key_digest === b.key_digest : a.key === b.key) && (a.route_id ?? a.refusal) === (b.route_id ?? b.refusal);

const SPARE_WINDOW_MS = 6 * 3600 * 1000;
const recentSpare = (r, now) => now - Date.parse(r.spare?.at) < SPARE_WINDOW_MS;

export function appendLedger(path, rows) {
  const seen = readLedger(path);
  const fresh = [];
  for (const row of rows) {
    if (row.key && [...seen, ...fresh].some((r) => sameRow(r, row) && (!row.spare || recentSpare(r, Date.now())))) continue;
    fresh.push({ v: 1, ts: row.time, host: hostname(), source: 'route', kind: row.event, ...row });
  }
  if (!fresh.length) return 0;
  mkdirSync(dirname(path), { recursive: true });
  appendFileSync(path, fresh.map((r) => `${JSON.stringify(r)}\n`).join(''));
  return fresh.length;
}

const digest = (v) => createHash('sha256').update(String(v ?? '')).digest('hex');
const sameKey = (r, key) => (r.key_digest ? r.key_digest === digest(key) : (r.key ?? '') === short(key));

function spareUsed(rows, account, ask, key, now = Date.now()) {
  const own = ask.step?.authority ? digest(ask.step.pointer) : null;
  const launches = new Set();
  rows.forEach((r, i) => {
    if (r.spare?.account !== account || !recentSpare(r, now)) return;
    if ((own && r.pointer_digest === own) || (key && sameKey(r, key))) return;
    launches.add(r.pointer_digest ?? (r.key ? r.key_digest : `row-${i}`));
  });
  return launches.size;
}

const ASKED_FIELDS = [['kind', 'kind'], ['ticket', 'ticket'], ['leg', 'leg'], ['repo', 'repo'], ['phase', 'phase'], ['delta_class', 'delta_class'], ['head', 'head'], ['caller_model', 'model'], ['caller_effort', 'effort'], ['named_lane', 'lane'], ['agent_type', 'agent_type'], ['need_effort', 'need_effort']];
const short = (v) => String(v).slice(0, 200);

function askedOf(ask) {
  const asked = {};
  for (const [from, to] of ASKED_FIELDS) if (present(ask[from])) asked[to] = typeof ask[from] === 'boolean' ? ask[from] : short(ask[from]);
  if (ask.estimate) asked.estimate = 'recorded';
  return asked;
}

function ledgerRows(table, ask, answer, who, record) {
  const route = who.verify ? answer.route : answer;
  const head = { v: 2, kind: ask.kind ?? 'unknown', table_version: table.version, asked: askedOf(ask), time: new Date().toISOString() };
  for (const k of ['session', 'tool_use_id']) if (present(who[k])) head[k] = short(who[k]);
  head.key = short(who.key ?? '');
  head.key_digest = digest(who.key);
  const id = { route_id: route.route_id, rule: route.rule };
  for (const key of ['ticket', 'leg']) if (ask[key]) head[key] = short(ask[key]);
  if (who.verify) {
    for (const k of ['caller', 'kind', 'kind_source', 'given', 'recommended', 'warnings', 'frontier_version']) {
      if (answer[k] !== undefined) head[k] = answer[k];
    }
    if (answer.no_reason) return [{ event: 'refusal', refusal: 'no-reason', differs: answer.differs, ...id, ...head }];
    if (answer.deviation) return [{ event: 'deviation', ...id, ...head, ...answer.deviation }];
    if (answer.reason) Object.assign(head, { reason: answer.reason, reason_source: answer.reason_source });
  }
  if (route.refusal) return [{ event: 'refusal', refusal: route.refusal, rule: route.rule, ...head }];
  const chosen = {};
  if (present(route.model ?? route.alias)) chosen.model = short(route.model ?? route.alias);
  if (present(route.effort)) chosen.effort = short(route.effort);
  if (present(route.class)) chosen.class = short(route.class);
  if (present(route.provider)) chosen.provider = short(route.provider);
  if (present(route.effort_sent)) chosen.effort_sent = short(route.effort_sent);
  if (route.same_family_fallback) chosen.same_family_fallback = true;
  if (route.clamped !== undefined) chosen.clamped = route.clamped;
  if (route.ranked !== undefined) chosen.ranked = route.ranked;
  if (!record && !route.spare && !ask.step) return [];
  const shadow = route.frontier_version === undefined ? {} : { frontier_pick: route.frontier_pick, frontier_version: route.frontier_version };
  if (!who.verify && ask.step?.pointer) {
    const { reason, reason_source } = readReason(table, {}, { step: ask.step });
    if (reason) Object.assign(head, { reason, reason_source });
  }
  return [{ event: 'ask', ...id, ...chosen, ...shadow, spare: route.spare, ...head }];
}

function writeLedger(path, rows) {
  try {
    appendLedger(path, rows);
    return true;
  } catch (e) {
    fail(`ledger not written at ${path}: ${e.message}`);
    return false;
  }
}

function underSpareLock(path, snapshot, ask, who, run) {
  if (snapshot?.spare?.value !== 'yes') return run(snapshot);
  const off = () => run({ ...snapshot, spare: undefined });
  let withDirLock;
  try {
    ({ withDirLock } = createRequire(import.meta.url)('../lib/dir-lock.mjs'));
    mkdirSync(dirname(path), { recursive: true });
  } catch { return off(); }
  try {
    return withDirLock(`${path}.spare.lock`, { waitMs: 5000, crashAfterS: 30 }, () => {
      let rows;
      try { rows = readLedger(path); } catch { return off(); }
      return run({ ...snapshot, spare: { ...snapshot.spare, used: spareUsed(rows, snapshot.spare.account, ask, who.key) } });
    });
  } catch (e) {
    if (e.code !== 'DIRLOCK') throw e;
    return off();
  }
}

function settle(path, snapshot, ask, who, evaluate, rowsOf) {
  return underSpareLock(path, snapshot, ask, who, (snap) => {
    const answer = evaluate(snap);
    const route = answer.route === undefined ? answer : answer.route;
    if (route === null) return answer;
    if (writeLedger(path, rowsOf(answer))) return answer;
    if (answer.deviation) throw new Error('cannot record deviation in route ledger');
    if (!route.spare) return answer;
    return evaluate({ ...snap, spare: undefined });
  });
}

function cachedBanks(registry, env = process.env) {
  const now = Date.now();
  const result = {};
  try {
    const path = env.CODEX_USAGE_CACHE || join(env.HOME || homedir(), '.himmel', 'cache', 'codex-bank.json');
    const ttl = Number(env.CODEX_USAGE_CACHE_TTL_SECONDS);
    result.codex = readCodexBankCache(readFileSync(path, 'utf8'), now, ttl > 0 ? ttl : 21600);
  } catch { result.codex = null; }
  try {
    const cache = JSON.parse(readFileSync(defaultClaudeCachePath(env), 'utf8'));
    result.claude = { kind: 'measured', readings: claudeCacheReadings(cache, now, env).readings };
  } catch { result.claude = null; }
  const banks = new Map();
  for (const { lane, bank, quota } of resolveBankTargets(registry, null, ['claude', 'codex']).withBank) {
    if (!result[bank]) continue;
    const maxPct = fundedMaxPctForBank(bank, env);
    const active = resolveActiveAccessPath(quota);
    const state = guardState(result[bank], active, maxPct);
    const note = state === 'spent' ? spentNote(formatMeasured(result[bank].readings ?? []), maxPct, active.path?.windows) : '';
    banks.set(lane, { guardState: state, note });
  }
  return withOptOut(registry, banks, env);
}

function modelInfo(table, data, model) {
  const alias = aliasOfModel(table, model);
  const id = alias ? table.alias[alias] : model;
  if (data && id) return modelData.resolveModelId(data, id);
  return { id: id || null, family: alias ? 'claude' : null, rank: null, band: null, registered: Boolean(alias), warnings: [] };
}

function checkGiven(table, flags, deps, model) {
  const instance = flags.instance;
  const inherit = !flags.model && !instance && (!flags['keep-line'] || flags['inherit-claude']);
  const familyLane = { claude: 'native', gpt: 'codex-t3', gemini: 'antigravity-t3', grok: 'grok-t3' };
  const fromModel = inherit || model.family === 'claude' ? 'native'
    : findModelLaneId(deps.registry, model.id) ?? own(familyLane, model.family);
  const id = instance ? laneOfInstance(instance) : fromModel;
  if (flags.lane && !NATIVE_ENTRIES.includes(flags.lane) && flags.lane !== id) {
    const named = checkGivenLane(table, flags, deps, model, flags.lane);
    if (named) return named;
  }
  return checkGivenLane(table, flags, deps, model, id === 'native' ? aliasOfModel(table, flags.model) ?? 'sonnet' : id);
}

function checkGivenLane(table, flags, deps, model, laneId) {
  const lane = effectiveLane(deps.registry, deps.registry.lanes.find((l) => l.id === laneId));
  const native = lane?.class === 'claude-tier';
  const provider = native ? 'anthropic' : lane?.provider ?? 'unknown';
  if (!native) {
    const explicit = flags.class !== undefined;
    if (!explicit && flags.cwd) flags.class = walkupClass(flags.cwd) || undefined;
    if ((explicit || flags.class || flags['keep-line']) && egressOf({ provider }, flags.class ?? '', loadMatrix()) !== 'allow') {
      return refused(table, 'egress', `the ${provider} lane may not see this content`);
    }
  }
  const bank = deps.statuses.get(model.id) ?? deps.statuses.get(baseChainEntryForLane(laneId));
  if (bankOf(bank) === 'spent' || deps.cooling.has(provider)) return refused(table, 'bank-spent', `the ${provider} bank is spent${bank?.note ?? ''}`);
  return null;
}

export function keepForLane(table, laneId, { cwd = process.cwd(), env = process.env } = {}) {
  const registry = loadRegistry();
  const deps = { registry, statuses: cachedBanks(registry), cooling: activeCooldowns(readProviderHealth(), Date.now()) };
  return checkGivenLane(table, { cwd, class: env.HIMMEL_ROUTE_CLASS || undefined, 'keep-line': true }, deps, { id: null }, laneId);
}

function* outsideFences(text) {
  let fence;
  for (const line of text.split(/\r\n?|\n/)) {
    const prefix = line.match(/^[ \t]*(?:>[ \t]*)*/)[0];
    const depth = prefix.replace(/[ \t]/g, '').length;
    if (fence && depth < fence.depth) fence = null;
    const content = line.slice(prefix.length);
    const marker = content.match(/^(?:`{3,}|~{3,})/)?.[0];
    if (fence) {
      if (depth === fence.depth && marker?.startsWith(fence.marker) && /^[ \t]*$/.test(content.slice(marker.length))) fence = null;
      continue;
    }
    if (marker) {
      fence = { depth, marker };
      continue;
    }
    yield line;
  }
}

function* reasonLines(text) {
  for (const line of outsideFences(text)) {
    const match = line.match(/^[ \t]*(> \*\*Reason:\*\*|REASON:|ESCALATION:)[ \t]*(.*)$/);
    if (match) yield [match[1] === 'ESCALATION:' ? 'ESCALATION' : 'REASON', match[2]];
    const tier = line.match(/^> \*\*Tier:\*\* \S+ — (.+?:\s*\S.*)$/);
    if (tier) yield ['tier', tier[1]];
    const effort = line.match(/^> \*\*Effort exception:\*\* (\S+) — (.+)$/);
    if (effort) yield ['effort', `effort ${effort[1]}: ${effort[2]}`];
  }
}

export function reasonProblem(rules, text) {
  const normalize = (s) => s.toLowerCase().replace(/[^a-z0-9]+/g, ' ').trim();
  if (/<[^>]*>/.test(text)) return 'template span';
  if (rules.placeholder_reasons.some((p) => normalize(p) === normalize(text))) return 'placeholder';
  if ([...text].length < rules.min_reason_chars) return 'too short';
  if (new Set(text.toLowerCase().match(/[a-z]{3,}/g)).size < 2) return 'fewer than two distinct words';
  return null;
}

function readReason(table, flags, done) {
  const raw = flags['reason-stdin'] ? readFileSync(0, 'utf8').trim() : flags.reason;
  const candidates = [];
  if (typeof raw === 'string') {
    if (/[\r\n]/.test(raw) || /^\s*(?:REASON:|ESCALATION:|> \*\*Reason:)/.test(raw)) candidates.push(...reasonLines(raw));
    else candidates.push([flags['reason-source'] || 'REASON', raw]);
  }
  if (done.text) candidates.push(...reasonLines(done.text));
  if (done.step?.pointer?.trim()) candidates.push([done.step.authority, `${done.step.authority}:${done.step.pointer}`]);
  let problem;
  for (const [source, candidate] of candidates) {
    const reason = candidate.replace(/\p{Cc}/gu, ' ').trim();
    const invalid = reasonProblem(table.reason_rules, reason);
    if (!invalid) return { reason: short(reason), reason_source: short(source) };
    problem ??= invalid;
  }
  return { problem };
}

function priceDelta(table, row, ask, registry, models, frontier, recommended, given) {
  if (!row?.frontier || !frontier || !recommended) return null;
  const chainName = chainNameFor(row, ask);
  const chain = table.chains[chainName];
  const lanes = Object.fromEntries([...registry.lanes, { id: 'api' }].map((l) => [l.id, { up: true, egress: 'allow' }]));
  const pairs = frontierCandidates(row, { lanes }, { registry, models, frontier, chain, chainName, kind: ask.kind, effort: fieldOf(row, 'effort') });
  const scored = scorePairs(pairs, row.frontier.benchmarks);
  const cost = (pair) => scored.find((p) => pairName(p) === pairName(pair))?.c;
  const ratio = cost(given) / cost(recommended);
  return Number.isFinite(ratio) && ratio > 0 ? round3(ratio - 1) : null;
}

function verifyDecision(table, flags, deps, done, result) {
  const { ask, given, step } = done;
  const { route, differences, recommendation } = result;
  if (!route) return result;
  const label = route.refusal;
  if (label && (!['kind-mismatch', 'no-route', 'no-effort', 'no-model-for-class', 'unknown-kind', 'unknown-provider', 'no-lane'].includes(label)
    || (label === 'no-lane' && (!recommendation || subscriptionJudge(ask.kind, laneOfInstance(given.instance)) || subscriptionJudge(ask.kind, given.lane)))
    || (ask.api && !table.rows.find((row) => row.id === route.rule)?.api_ok))) return result;
  const warnings = [...deps.model.warnings];
  if (done.selfDeclared) warnings.push('self-declared');
  if (label === 'unknown-kind' || label === 'unknown-provider' || label === 'no-route') warnings.push(label);
  if (ask.exclude_family && ask.kind !== 'judge' && label === 'kind-mismatch') warnings.push('unknown-provider');
  if (flags.instance && !laneOfInstance(flags.instance)) warnings.push('unregistered-instance');
  const kind = label === 'unknown-kind' ? 'unknown' : ask.kind ?? 'unknown';
  const row = table.rows.find((r) => r.id === route.rule);
  const target = done.recommendation ?? recommendation ?? route;
  const recommended = target.model ? [{ model: target.model, effort: target.effort, basis: 'table' }] : [];
  const { id: model, registered, band, rank } = deps.model;
  const caller = modelInfo(table, deps.data, flags['caller-model']);
  const info = {
    kind, ...(done.selfDeclared ? { kind_source: 'self-declared' } : {}),
    caller: { model: caller.id, effort: flags['caller-effort'] ?? null, band: caller.band, rank: caller.rank },
    recommended, given: { model, effort: given.effort ?? null, band, rank, registered, instance: given.instance || null },
    warnings, frontier_version: deps.frontier?.updated ?? null,
  };
  if (step?.rung && !differences.length) differences.push({ field: 'step', route: null, given: step.rung });
  const { problem, ...reason } = done.reason;
  if (result.ok && !differences.length) return { ...result, ...reason, ...info };
  info.differs = differences.map((d) => d.field);
  if (!reason.reason) {
    if (label) {
      route.refusal = 'no-reason';
      route.next += ` (${label}); add REASON: <why>`;
    }
    return { ...result, ...info, no_reason: true, ok: false, ...(problem ? { reason_error: problem } : {}) };
  }
  const first = modelInfo(table, deps.data, target.model);
  const direction = rank == null || first.rank == null ? 'unknown' : rank === first.rank ? 'same-rank' : rank > first.rank ? 'up' : 'down';
  const band_step = direction === 'unknown' ? null : table.classes.indexOf(band) - table.classes.indexOf(first.band);
  const cost_delta = priceDelta(table, row, ask, deps.registry, deps.data, deps.frontier, recommended[0], info.given);
  const deviation = { ...info, ...reason, direction, band_step, cost_delta };
  return { ...result, ok: true, kind, warnings, deviation, route: label && target === route ? { rule: route.rule, table_version: table.version } : target };
}

function verifyBrief(table, flags, deps) {
  const brief = parseBrief(flags.brief);
  const stepped = brief.step?.rung === '+1';
  const ask = askFromFlags({ ...flags, lane: undefined, files: undefined, estimate: undefined, step: undefined, authority: undefined, 'caller-model': stepped ? undefined : flags.model, 'caller-effort': stepped ? undefined : flags.effort });
  if (brief.files.length) ask.files = brief.files;
  if (brief.estimate !== undefined) ask.estimate = brief.estimate;
  if (brief.spare_no) ask.spare_no = true;
  const selfDeclared = Boolean(brief.kind && brief.kind !== ask.kind);
  const computed = { ...ask };
  if (selfDeclared) ask.kind = brief.kind;
  const given = { model: flags.model, effort: flags.effort, lane: flags.lane, instance: flags.instance };
  const evaluate = (snapshot) => {
    if (selfDeclared && computed.kind === 'build' && computed.estimate !== undefined) {
      const plan = decide(table, snapshot, computed, deps.registry);
      if (plan.refusal === 'plan-first') return refused(table, plan.refusal, plan.next, plan.rule);
    }
    return outcome(table, snapshot, ask, given, deps.registry);
  };
  return { ask, given, selfDeclared, step: brief.step, text: brief.text, snapshot: collect(ask, { lanes: true, table, deps }), evaluate };
}

const helperKinds = (table) => {
  const kinds = table.rows.filter((r) => r.family === 'helper' || r.family === 'judge').flatMap((r) => r.kinds);
  return [...new Set(kinds.length ? kinds : table.rows.flatMap((r) => r.kinds))].sort();
};

const NAME_PART = /^[A-Za-z0-9_-]+$/;

function agentFiles(dir) {
  let entries;
  try { entries = readdirSync(dir, { withFileTypes: true }); } catch { return []; }
  return entries.sort((a, b) => (a.name < b.name ? -1 : 1)).flatMap((e) => {
    const path = join(dir, e.name);
    if (e.isDirectory()) return agentFiles(path);
    return e.name.endsWith('.md') ? [path] : [];
  });
}

export function agentPin(type, env = process.env) {
  const parts = String(type ?? '').split(':');
  if (parts.length > 2 || !parts.every((p) => NAME_PART.test(p))) return null;
  if (parts.length === 2) {
    const file = join(REPO_ROOT, 'marketplace', 'plugins', parts[0], 'agents', `${parts[1]}.md`);
    return existsSync(file) ? parseFrontmatter(file).effort ?? null : null;
  }
  const roots = [present(env.CLAUDE_PROJECT_DIR) ? join(env.CLAUDE_PROJECT_DIR, '.claude', 'agents') : null, join(env.HOME || homedir(), '.claude', 'agents')].filter(Boolean);
  for (const root of roots) {
    for (const file of agentFiles(root)) {
      const fm = parseFrontmatter(file);
      if ((fm.name ?? basename(file, '.md')) === type) return fm.effort ?? null;
    }
  }
  return null;
}

export function walkupClass(path) {
  const fence = join(REPO_ROOT, 'scripts', 'guardrails', 'graphify-fence.sh');
  if (!existsSync(fence)) return 'unreadable';
  const r = spawnSync(resolveBash(), [fence, '--classify-walkup', path], { encoding: 'utf8' });
  if (r.error || r.status !== 0) return 'unreadable';
  return r.stdout.trim().split('\n')[0];
}

function refused(table, refusal, next, rule = refusal) {
  const route = { refusal, next, rule, table_version: table.version };
  return { ok: false, route, differences: [{ field: 'refusal', route: refusal, given: next }] };
}

function verifyHelper(table, flags, deps) {
  const type = flags['agent-type'];
  const mapped = present(type) ? own(table.agent_types, type) : undefined;
  const need = Boolean(flags['need-effort']);
  let parsed = parseRouteLine(flags['route-line']);
  if (!parsed && mapped === 'judge') {
    if (present(flags['delta-judge'])) parsed = parseRouteLine(`ROUTE: judge re-judge finding ${flags['delta-judge']}`);
  }
  if (!parsed && typeof mapped === 'string') parsed = { kind: mapped };
  if (!parsed && present(type) && mapped === undefined) return { ask: null, result: { ok: true, route: null, unmapped: type } };
  const { step, ...selection } = parsed ?? {};
  const ask = { ...selection, caller_model: flags['caller-model'] ?? flags.model, caller_effort: flags['caller-effort'] ?? flags.effort, need_effort: need };
  const given = { model: flags.model, effort: flags.effort, instance: flags.instance, lane: flags.lane };
  const selfDeclared = Boolean(mapped && mapped !== ask.kind);
  if (present(type)) ask.agent_type = type;
  if (!parsed) {
    const next = `no ROUTE line and no agent type that names a kind: open the prompt with ROUTE: <kind>; the kinds are ${helperKinds(table).join(', ')}`;
    return { ask, given, result: refused(table, 'no-route', next) };
  }
  for (const key of ['ticket', 'leg', 'pr', 'repo', 'session', 'role', 'provider']) if (present(flags[key])) ask[key] = flags[key];
  if (present(flags['exclude-family'])) ask.exclude_family = flags['exclude-family'];
  if (present(flags['require-cross-family'])) ask.require_cross_family = flags['require-cross-family'];
  if (flags.files) ask.files = flags.files.split(',').filter(Boolean);
  if (flags['session-trust']) ask.session_trust = flags['session-trust'];
  if (flags.class) ask.class = flags.class;
  if (need && !present(given.effort) && present(type)) given.effort = ask.caller_effort = agentPin(type) ?? undefined;
  const selectionAsk = selfDeclared ? { ...ask, agent_type: undefined } : ask;
  const done = { ask, given, step, selfDeclared };
  const evaluate = (snapshot) => {
    let result = outcome(table, snapshot, selectionAsk, given, deps.registry);
    if (!present(ask.class) && present(flags.cwd) && !result.route.refusal && result.route.class === 'leaf') {
      ask.class = walkupClass(flags.cwd);
      snapshot = { ...snapshot, class: ask.class };
      result = outcome(table, snapshot, selectionAsk, given, deps.registry);
    }
    if (result.route.refusal === 'kind-mismatch' && result.route.next.includes('a leaf route')) {
      done.recommendation = decide(table, snapshot, { kind: 'research' }, deps.registry);
    }
    if (need && result.ok && !present(given.effort)) {
      done.recommendation = result.route;
      result = refused(table, 'no-effort', `this session offers the effort field; pass effort: ${result.route.effort}`, result.route.rule);
    }
    const route = result.route;
    const at = route.refusal ? -1 : table.ladder.indexOf(`${route.class}:${route.effort}`);
    const nextRung = at >= 0 && at + 1 <= table.ladder.indexOf(route.top_rung) ? table.ladder[at + 1] : null;
    return { ...result, kind: ask.kind, ...(nextRung ? { next_rung: nextRung } : {}) };
  };
  done.snapshot = collect(ask, { lanes: false, table, deps });
  done.evaluate = evaluate;
  return done;
}

export const stripFrontmatter = (text) => text.replace(/^---\r?\n(?:---|[\s\S]*?\r?\n---)[ \t]*(?:\r?\n|$)/, '');

export function lintInputs() {
  const dir = join(REPO_ROOT, '.claude', 'agents');
  const read = (root, file, prefix = '') => {
    const path = join(root, file);
    const fm = parseFrontmatter(path);
    const body = stripFrontmatter(readFileSync(path, 'utf8'));
    return { file, path, ...fm, name: `${prefix}${fm.name ?? file.replace(/\.md$/, '')}`, body };
  };
  const plugin = join(REPO_ROOT, 'marketplace', 'plugins', 'himmel-ops', 'agents');
  const agents = [
    ...readdirSync(dir).filter((n) => n.endsWith('.md')).sort().map((file) => read(dir, file)),
    ...readdirSync(plugin).filter((n) => n.endsWith('.md')).sort().map((file) => read(plugin, file, 'himmel-ops:')),
  ];
  return {
    registry: JSON.parse(readFileSync(join(HERE, 'lanes.json'), 'utf8')),
    agents,
    paragraphs: readParagraphs(readFileSync(join(HERE, 'haiku-paragraphs.md'), 'utf8')),
  };
}

const squash = (text) => String(text ?? '').replace(/\s+/g, ' ').trim();

function readParagraphs(markdown) {
  const between = (name) => squash(markdown.match(new RegExp(`<!-- ${name}:start -->([\\s\\S]*?)<!-- ${name}:end -->`))?.[1]);
  return { keep: between('keep-working'), check: between('real-check') };
}

const EDIT_TOOLS = ['Edit', 'Write', 'NotebookEdit', 'MultiEdit'];

function lintParagraphs(row, byName, paragraphs) {
  const gaps = [];
  const live = row.proposed.class === 'leaf' && !row.pending?.class && row.proposed.agent_type;
  if (!live) return gaps;
  const agent = byName.get(row.proposed.agent_type);
  if (!agent || !paragraphs) return gaps;
  const body = squash(agent.body);
  const removed = Array.isArray(agent.disallowedTools) ? agent.disallowedTools : [];
  const edits = EDIT_TOOLS.some((t) => !removed.includes(t) && (!Array.isArray(agent.tools) || agent.tools.includes(t)));
  if (!paragraphs.keep || !body.includes(paragraphs.keep)) gaps.push(`${row.id} is a Haiku row but agent file ${agent.name} lacks the keep-working paragraph of scripts/lanes/haiku-paragraphs.md`);
  if (edits && (!paragraphs.check || !body.includes(paragraphs.check))) gaps.push(`${row.id} is a Haiku row and agent file ${agent.name} can edit, but it lacks the real-check paragraph of scripts/lanes/haiku-paragraphs.md`);
  return gaps;
}

const WAITS_ON = /(Ask \d|ticket \d+)/;
const DECISION_NUMBER = /^\d{3,4}( item \d+)?$/;

const servesChain = (table, chainName, lane) => (table.chains[chainName]?.lanes ?? []).some((entry) => (NATIVE_ENTRIES.includes(entry) ? lane.class === 'claude-tier' : entry === lane.id));

function lintModels(table, registry) {
  const gaps = [];
  const classes = new Set(table.classes);
  const tableKinds = new Set(table.rows.flatMap((r) => r.kinds));
  const every = [];
  for (const lane of registry.lanes ?? []) {
    for (const m of lane.models ?? []) {
      every.push(m.id);
      const where = `model ${m.id} on lane ${lane.id}`;
      if (!present(m.model_class)) { gaps.push(`${where} has no model_class (none when unranked)`); continue; }
      if (m.efforts !== undefined && !(Array.isArray(m.efforts) && m.efforts.length && m.efforts.every((e) => table.efforts.includes(e)))) gaps.push(`${where} lists efforts the table does not have`);
      if (m.model_class === 'none') continue;
      if (!classes.has(m.model_class)) gaps.push(`${where} is class ${m.model_class}, which the table does not have`);
      if (m.class_efforts !== undefined) {
        if (!m.class_efforts || typeof m.class_efforts !== 'object' || Array.isArray(m.class_efforts)) {
          gaps.push(`${where} has a non-object class_efforts`);
        } else {
          for (const [cls, effs] of Object.entries(m.class_efforts)) {
            if (!classes.has(cls)) gaps.push(`${where} class_efforts names class ${cls}, which the table does not have`);
            if (!Array.isArray(effs) || !effs.length || !effs.every((e) => (m.efforts ?? table.efforts).includes(e))) {
              gaps.push(`${where} class_efforts.${cls} must be a non-empty subset of the model's efforts`);
            }
          }
        }
      }
      for (const field of ['allowed_kinds', 'denied_kinds']) {
        if (m[field] !== undefined) {
          if (!Array.isArray(m[field]) || !m[field].every((k) => tableKinds.has(k))) {
            gaps.push(`${where} ${field} lists a kind the routing table does not have`);
          }
        }
      }
      if (!present(m.evidence)) gaps.push(`ranked ${where} has no evidence`);
      if (!Array.isArray(m.chains) || !m.chains.length) gaps.push(`ranked ${where} is ranked for no chain`);
      for (const chainName of Array.isArray(m.chains) ? m.chains : []) {
        if (!table.chains[chainName]) gaps.push(`${where} is ranked for chain ${chainName}, which the routing table does not have`);
        else if (!servesChain(table, chainName, lane)) gaps.push(`${where} is ranked for chain ${chainName}, but the chain in routing-table.json does not run lane ${lane.id}`);
      }
    }
  }
  const claude = new Map(claudeLanes(registry).map((l) => [l.id, l]));
  for (const [alias, id] of Object.entries(table.alias)) {
    if (!claude.has(alias)) gaps.push(`alias ${alias} names lane ${alias}, which is not a Claude tier lane in lanes.json`);
    else if (!claude.get(alias).models?.some((m) => m.id === id)) gaps.push(`alias ${alias} is ${id}, which lane ${alias} does not list`);
  }
  const { data, modelsById } = listOrThrow();
  for (const [family, id] of Object.entries(data.family_defaults)) {
    if (!table.alias[family] && !every.includes(id) && every.some((m) => modelsById.get(m)?.family === family)) gaps.push(`${id} is the default ${family} model, which no lane lists`);
  }
  for (const row of table.rows) {
    const named = JSON.stringify(row);
    for (const id of every) if (named.includes(`"${id}"`)) gaps.push(`row ${row.id} names model ${id}; a row names a class`);
    const chains = [row.chain, row.thread_chain, row.api_ok ? 'api' : null].filter(Boolean);
    const wanted = new Set([row.today?.class, row.proposed?.class].filter(Boolean));
    for (const chainName of chains) {
      for (const cls of wanted) {
        if (!rankedModels(registry, 'native', cls, chainName).length) gaps.push(`row ${row.id} asks for class ${cls} on the ${chainName} chain, and no ranked Claude model fills it`);
      }
    }
  }
  return gaps;
}

function lintLanes(table, registry) {
  const gaps = lintModels(table, registry);
  const laneIds = new Set((registry.lanes ?? []).map((l) => l.id));
  for (const [name, chain] of Object.entries(table.chains)) {
    for (const entry of chain.lanes) {
      if (!NATIVE_ENTRIES.includes(entry) && !laneIds.has(entry)) gaps.push(`chain ${name} names lane ${entry}, which is not in lanes.json`);
    }
    for (const named of chain.named_only ?? []) if (!laneIds.has(named)) gaps.push(`chain ${name} names lane ${named} by name, which is not in lanes.json`);
  }
  return gaps;
}

function lintFields(row) {
  const gaps = [];
  const ladder = new Set(row.ladder);
  for (const side of ['today', 'proposed']) {
    const v = row[side];
    if (v.top_rung && !ladder.has(v.top_rung)) gaps.push(`${row.id} ${side} top_rung ${v.top_rung} is not on the ladder`);
    if (v.class && v.effort && !ladder.has(`${v.class}:${v.effort}`)) gaps.push(`${row.id} ${side} ${v.class}:${v.effort} is not on the ladder`);
  }
  for (const [field, waits] of Object.entries(row.pending ?? {})) {
    if (!WAITS_ON.test(waits)) gaps.push(`${row.id} ${field} waits on no ask or ticket (${JSON.stringify(waits)})`);
  }
  for (const [field, ruling] of Object.entries(row.ruling ?? {})) {
    if (!DECISION_NUMBER.test(ruling)) gaps.push(`${row.id} ${field} ruling ${JSON.stringify(ruling)} is not a decision number`);
  }
  for (const field of new Set([...Object.keys(row.today), ...Object.keys(row.proposed)])) {
    const changed = JSON.stringify(row.today[field]) !== JSON.stringify(row.proposed[field]);
    if (changed && !row.ruling?.[field] && !row.pending?.[field]) {
      gaps.push(`${row.id} ${field} changes from ${JSON.stringify(row.today[field])} to ${JSON.stringify(row.proposed[field])} and names no ruling`);
    }
  }
  return gaps;
}

function lintSpare(table, row) {
  const value = row.when_spare;
  if (!value) return [];
  const gaps = [];
  const where = `${row.id} when_spare`;
  if (value.class || value.effort) {
    const rung = `${value.class}:${value.effort}`;
    const at = table.ladder.indexOf(rung);
    const below = table.ladder.indexOf(`${fieldOf(row, 'class')}:${fieldOf(row, 'effort')}`);
    if (at < 0) gaps.push(`${where} ${rung} is not on the ladder`);
    else if (EFFORT_ORDER.indexOf(value.effort) > EFFORT_ORDER.indexOf('high')) gaps.push(`${where} ${rung} is above effort high`);
    else if (at < below) gaps.push(`${where} ${rung} is below the row's default`);
  }
  for (const chainName of value.chains ?? []) if (!table.chains[chainName]) gaps.push(`${where} names chain ${chainName}, which the table does not have`);
  return gaps;
}

function lintAgentTypes(row, byName) {
  const gaps = [];
  for (const type of new Set([row.today.agent_type, row.proposed.agent_type].filter(Boolean))) {
    const agent = byName.get(type);
    if (!agent) gaps.push(`${row.id} names agent type ${type}, which has no agent file`);
  }
  return gaps;
}

function lintPins(table, agents, registry) {
  const gaps = [];
  const snapshot = { trust: 'no', class: 'himmel-code', session_trust: 'no', lanes: null, openings: {} };
  for (const agent of agents) {
    if (!agent.model && !agent.effort) continue;
    const kind = table.agent_types?.[agent.name];
    if (kind === undefined) { gaps.push(`agent file ${agent.name} names no kind in the agent-type map`); continue; }
    if (kind === null) continue;
    const r = decide(table, snapshot, { kind, phase: 'first' }, registry);
    if (r.refusal) continue;
    if (agent.model && !r.pending.class && aliasOfModel(table, agent.model) !== r.alias) gaps.push(`agent file ${agent.name} pins model ${agent.model}; its row ${r.rule} says ${r.alias}`);
    if (agent.effort && !r.pending.effort && agent.effort !== r.effort) gaps.push(`agent file ${agent.name} pins effort ${agent.effort}; its row ${r.rule} says ${r.effort}`);
  }
  return gaps;
}

const HELPER_WORK = [
  ['Worker-brief or `workers.json` drafting, wave prep', 'brief-drafter'],
  ['Ticket audit (still open, fixed or partial)', 'ticket-auditor'],
  ['Read-only audit or research with qmd, Jira read, web and the notes vault', 'auditor'],
  ['Per-page docs review', 'page-reviewer'],
  ['A specified edit list ending in a machine check', 'edit-runner'],
  ['Other bulk or mechanical Haiku work (a Haiku child never spawns)', 'haiku-worker'],
  ['A verdict-grade judge call (never a spec or plan critic round or a closure check)', 'judge', 'judge-ro'],
  ['Comment cleanup (`/no-comments`)', 'comment-sicko'],
  ["A closure round's writer (applies the findings in place)", 'closure-writer'],
  ["A closure round's critic (spec or plan, both kinds; never a judge, decision 1606)", 'closure-critic'],
];

export function helperDoc(table, agents) {
  const code = (v) => `\`${v}\``;
  const own = agents.filter((a) => !a.name.includes(':'));
  const named = new Set(HELPER_WORK.flatMap(([, ...names]) => names));
  const groups = [...HELPER_WORK, ...own.filter((a) => !named.has(a.name)).map((a) => [a.description, a.name])];
  const rows = groups.flatMap(([work, ...names]) => {
    const byPin = new Map();
    for (const a of own.filter((x) => names.includes(x.name)).sort((x, y) => names.indexOf(x.name) - names.indexOf(y.name))) {
      const pin = `${code(a.model)} | ${code(a.effort)}`;
      byPin.set(pin, [...(byPin.get(pin) ?? []), code(a.name)]);
    }
    return [...byPin].map(([pin, list]) => `| ${work} | ${list.join(', ')} | ${pin} |`);
  });
  const hard = decide(table, { trust: 'no', class: 'himmel-code', session_trust: 'no', lanes: null, openings: {} }, { kind: 'hard-call' });
  rows.push(`| The one hard call | ${code('general-purpose')} | ${code(hard.alias)} | ${code(hard.effort)} |`);
  return ['| Helper kind | Agent | Model | Effort |', '|---|---|---|---|', ...rows, ''].join('\n');
}

export function lintTable(table, { registry, agents, paragraphs }) {
  const kinds = new Set(table.rows.flatMap((r) => r.kinds));
  const byName = new Map(agents.map((a) => [a.name, a]));
  const gaps = Object.entries(table.agent_types ?? {})
    .filter(([, kind]) => kind && !kinds.has(kind))
    .map(([type, kind]) => `agent type ${type} names kind ${kind}, which has no row`);
  gaps.push(...lintLanes(table, registry));
  for (const row of table.rows) gaps.push(...lintFields({ ...row, ladder: table.ladder }), ...lintSpare(table, row), ...lintAgentTypes(row, byName), ...lintParagraphs(row, byName, paragraphs));
  gaps.push(...lintPins(table, agents, registry));
  const rules = table.reason_rules;
  if (!Number.isInteger(rules?.min_reason_chars) || rules.min_reason_chars < 1) gaps.push('reason_rules.min_reason_chars must be a positive integer');
  if (!Array.isArray(rules?.placeholder_reasons) || !rules.placeholder_reasons.every((v) => typeof v === 'string')) gaps.push('reason_rules.placeholder_reasons must be an array of strings');
  for (const key of Object.keys(rules ?? {})) {
    if (!['min_reason_chars', 'placeholder_reasons'].includes(key)) gaps.push(`unexpected reason_rules key ${key}`);
  }
  for (const [kind, ids] of Object.entries(table.claude_instances ?? {})) {
    if (!kinds.has(kind)) gaps.push(`claude_instances names kind ${kind}, which has no row`);
    if (!Array.isArray(ids) || !ids.length || !ids.every((id) => typeof id === 'string' && /^claudeAgent_[a-z0-9-]+$/.test(id))) {
      gaps.push(`claude_instances.${kind} must list claudeAgent_<profile> ids, never the bare claudeAgent`);
    }
  }
  return gaps;
}

function familiesFor(table, registry, chainName, cls) {
  const chain = table.chains[chainName];
  const out = new Set();
  for (const entry of chain?.lanes ?? []) {
    const native = NATIVE_ENTRIES.includes(entry);
    if (!native && (chain.named_only?.includes(entry) || chain.fallback?.[entry] === 'explicit-only')) continue;
    for (const r of rankedModels(registry, entry, cls, chainName)) out.add(vendorFamilyOf(r.model.id, r.lane.provider ?? 'anthropic'));
  }
  return out;
}

export function resilienceGaps(table, registry) {
  const rule = table.resilience;
  if (!rule) return ['routing-table.json has no resilience block'];
  const min = rule.min_families ?? 2;
  const slots = [
    ...(rule.capability?.classes ?? []).map((cls) => [`capability class ${cls}`, rule.capability.chain, cls]),
    ...(rule.chief?.classes ?? []).map((cls) => [`chief chain class ${cls}`, rule.chief.chain, cls]),
    ...Object.entries(rule.cr_slots ?? {}).map(([name, s]) => [`CR slot ${name}`, s.chain, s.class]),
  ];
  const gaps = [];
  for (const [label, chainName, cls] of slots) {
    const families = familiesFor(table, registry, chainName, cls);
    for (const gone of families) {
      const left = [...families].filter((f) => f !== gone);
      if (left.length < min) gaps.push(`${label} (${chainName}/${cls}): removing ${gone} leaves ${left.length} vendor families (${left.join(', ') || 'none'}); need ${min}`);
    }
    if (families.size < min) gaps.push(`${label} (${chainName}/${cls}): only ${families.size} vendor family (${[...families].join(', ') || 'none'}) before any removal; need ${min}`);
  }
  return gaps;
}

export function routeLines(table = loadTable()) {
  const snapshot = { trust: 'no', class: 'himmel-code', session_trust: 'no', lanes: null, openings: {} };
  const kinds = [...new Set(table.rows.flatMap((r) => r.kinds))];
  return kinds.map((kind) => {
    const r = decide(table, snapshot, { kind, phase: 'first' });
    if (r.refusal) return `- ${kind}: needs ${r.refusal} (rule ${r.rule})`;
    const pending = Object.keys(r.pending);
    const review = r.review ? ` + ${r.review} review` : '';
    return `- ${kind}: ${r.alias} at ${r.effort ?? 'the caller effort'}${review} (rule ${r.rule}${pending.length ? `, pending ${pending.join(' and ')}` : ''})`;
  });
}

function canonicalBrief(path) {
  const parent = dirname(path);
  let directory;
  try {
    directory = realpathSync(parent);
  } catch (error) {
    if (error.code !== 'ENOENT' || dirname(parent) === parent) throw error;
    directory = canonicalBrief(parent);
  }
  return join(directory, basename(path));
}

function deviations(path, flags) {
  const match = /^(\d+)([hd])$/.exec(flags.since ?? '24h');
  const by = flags.by ?? 'kind';
  if (!match || !['reason', 'given', 'caller', 'kind'].includes(by)) throw new Error('use --since 24h|7d and --by reason|given|caller|kind');
  const since = Date.now() - Number(match[1]) * (match[2] === 'd' ? 24 : 1) * 3600000;
  const groups = new Map();
  for (const row of readLedger(path)) {
    if (row.event !== 'deviation' || !(Date.parse(row.time) >= since)) continue;
    if (flags.ticket && row.ticket !== flags.ticket || flags['up-only'] && row.direction !== 'up') continue;
    const group = (by === 'given' || by === 'caller' ? row[by]?.model : row[by]) ?? 'unknown';
    const item = groups.get(group) ?? { group, count: 0, reasons: [], direction: row.direction, cost_delta: 0 };
    item.count++;
    const reason = String(row.reason ?? '').slice(0, 60);
    if (!item.reasons.includes(reason)) item.reasons.push(reason);
    if (row.direction !== item.direction) item.direction = 'mixed';
    item.cost_delta = item.cost_delta !== null && Number.isFinite(row.cost_delta) ? item.cost_delta + row.cost_delta : null;
    groups.set(group, item);
  }
  const output = [...groups.values()].sort((a, b) => b.count - a.count);
  for (const item of output) item.cost_delta = item.cost_delta === null ? 'unpriced' : round3(item.cost_delta / item.count);
  if (flags.json) print(output);
  else for (const item of output) {
    const delta = item.cost_delta === 'unpriced' ? 'unpriced' : `${round3(100 * item.cost_delta)}% mean cost change`;
    process.stdout.write(`${item.group}\t${item.count}\t${item.direction}\t${delta}\t${item.reasons.join(' | ')}\n`);
  }
  return 0;
}

function verifyCommand(table, flags, path, who) {
  const deps = {};
  if (!flags.helper && !(flags.brief && flags.kind)) { fail('verify needs --helper, or --brief with --kind'); return 2; }
  deps.registry = loadRegistry();
  deps.statuses = cachedBanks(deps.registry);
  deps.cooling = activeCooldowns(readProviderHealth(), Date.now());
  deps.data = modelData?.loadModelData().data;
  deps.model = modelInfo(table, deps.data, flags.model);
  const keep = checkGiven(table, flags, deps, deps.model);
  if (flags['keep-line']) writeSync(1, keep ? `keep: refuse ${keep.route.refusal} ${keep.route.next}\n` : 'keep: pass\n');
  if (keep) {
    if (!flags['no-record']) writeLedger(path, ledgerRows(table, { kind: flags.kind ?? parseRouteLine(flags['route-line'])?.kind }, keep, who, true));
    print(keep, flags['keep-line']);
    return flags['keep-line'] ? 3 : 1;
  }
  try { deps.frontier = modelData?.loadFrontier().frontier; } catch (e) { fail(`frontier unavailable: ${e.message}`); }
  const done = flags.helper ? verifyHelper(table, flags, deps) : verifyBrief(table, flags, deps);
  done.reason = readReason(table, flags, done);
  const result = settle(path, done.snapshot, done.ask, who,
    (snap) => verifyDecision(table, flags, deps, done, done.evaluate ? done.evaluate(snap) : done.result),
    (r) => (flags['no-record'] ? [] : ledgerRows(table, done.ask, r, who, true)));
  print(result, flags['keep-line']);
  if (result.deviation) {
    const d = result.deviation;
    process.stderr.write(`route-deviation: ${d.kind} ${pairName(d.given)} (recommended ${d.recommended.map(pairName).join(', ') || 'none'}) reason: ${d.reason} [${d.warnings.join(', ')}]\n`);
  } else if (!result.ok) {
    for (const d of result.differences) fail(`${d.field}: the route says ${JSON.stringify(d.route)}, the launch has ${JSON.stringify(d.given)}`);
    if (result.no_reason) fail(`${result.reason_error ?? 'missing reason'}; add REASON: <why>`);
  }
  return result.ok ? 0 : 1;
}

function escalateCommand(request) {
  const r = spawnSync(process.execPath, [join(HERE, 'escalation-policy.mjs'), request ?? ''], { stdio: 'inherit' });
  return r.status ?? 2;
}

export function main(argv) {
  const { pos, flags } = parseArgs(argv);
  const [command, argument] = pos;
  try {
    if (command === 'machine') return argv[0] === 'machine' ? runBalanceMachines(argv.slice(1)) : (process.stderr.write('machine must be the first argument\n'), 2);
    if (command === 'escalate') return escalateCommand(argument);
    if (command === 'deviations') return deviations(ledgerPath(), flags);
    const table = loadTable(flags.table ?? (process.env.HIMMEL_ROUTE_TABLE || TABLE_PATH));
    const path = ledgerPath();
    const toolUse = present(flags['tool-use-id']) ? flags['tool-use-id'] : '';
    const key = toolUse || (present(flags.brief) ? canonicalBrief(flags.brief) : '');
    const who = { session: flags.session, tool_use_id: toolUse, key, verify: command === 'verify' };
    const deps = {};
    switch (command) {
      case 'ask': {
        if (!flags.kind) { fail('ask needs --kind'); return 2; }
        const ask = askFromFlags(flags);
        deps.registry = loadRegistry();
        const all = withSites(table);
        const snapshot = collect(ask, { lanes: !flags['no-lanes'], table: all, deps });
        const answer = settle(path, snapshot, ask, who, (snap) => withShadowPick(all, snap, ask, decide(all, snap, ask, deps.registry), deps.registry),
          (a) => ledgerRows(all, ask, a, who, Boolean(flags.record)));
        print(answer);
        return answer.refusal ? 3 : 0;
      }
      case 'verify': return verifyCommand(table, flags, path, who);
      case 'table': {
        if (flags['check-resilience']) {
          const gaps = resilienceGaps(withSites(table), loadRegistry());
          for (const g of gaps) fail(g);
          if (gaps.length === 0) process.stdout.write(`table resilience: ok (${table.version}, every slot keeps >= ${table.resilience.min_families ?? 2} vendor families after any one provider is removed)\n`);
          return gaps.length === 0 ? 0 : 1;
        }
        if (flags['helper-doc']) { process.stdout.write(helperDoc(table, lintInputs().agents)); return 0; }
        if (!flags.lint) { fail('table needs --lint, --helper-doc or --check-resilience'); return 2; }
        const gaps = lintTable(withSites(table), lintInputs());
        for (const g of gaps) fail(g);
        for (const note of modelData?.ladderNotes(loadRegistry()) ?? []) process.stdout.write(`table lint: note: ${note}\n`);
        if (gaps.length === 0) process.stdout.write(`table lint: ok (${table.version})\n`);
        return gaps.length === 0 ? 0 : 1;
      }
      case 'frontier': {
        if (!flags.lint) { fail('frontier needs --lint'); return 2; }
        return frontierLint(table);
      }
      case 'ladder': {
        const [, verb, subject] = pos;
        if (!modelData) { fail('ladder needs scripts/models/model-data.mjs'); return 2; }
        if (!['show', 'same', 'resolve'].includes(verb) || (verb !== 'show' && !subject)) { fail('usage: route.mjs ladder show | same <model-or-line> [--family F] | resolve <model>'); return 2; }
        const { data } = modelData.loadModelData();
        if (verb === 'show') print(modelData.showLadder(data));
        else if (verb === 'same') print(modelData.sameTier(data, subject, flags.family));
        else print(modelData.resolveModelId(data, subject));
        return 0;
      }
      case 'routes': {
        process.stdout.write(`Routes (scripts/lanes/route.mjs, table ${table.version}; a pending field returns today's value):\n${routeLines(table).join('\n')}\n`);
        return 0;
      }
      case 'facts': {
        if (!isAbsolute(String(flags.repo ?? ''))) { fail('facts needs --repo <abs path>'); return 2; }
        const { trust } = collect({ files: (flags.files ?? '').split(',').filter(Boolean) }, { lanes: false, deps });
        process.stdout.write(`${JSON.stringify({ trust, class: walkupClass(flags.repo) })}\n`);
        return 0;
      }
      case 'record': {
        if (!flags.bypass) { fail('record needs --bypass'); return 2; }
        const row = { event: 'bypass', table_version: table.version, asked: askedOf({ kind: parseRouteLine(flags['route-line'])?.kind }), time: new Date().toISOString(), key: short(who.key), key_digest: digest(who.key) };
        if (present(flags.caller)) row.caller = short(flags.caller);
        for (const k of ['session', 'tool_use_id']) if (present(who[k])) row[k] = short(who[k]);
        writeLedger(path, [row]);
        return 0;
      }
      case 'explain': {
        const rows = table.rows.filter((r) => r.kinds.includes(argument));
        if (!rows.length) { fail(`no row for ${JSON.stringify(argument)}; a route id is read from the ledger once it exists`); return 1; }
        print({ kind: argument, table_version: table.version, rows });
        return 0;
      }
      default:
        fail('usage: route.mjs <ask|verify|deviations|facts|record|explain|ladder|frontier|machine|escalate> [flags]');
        return 2;
    }
  } catch (e) {
    fail(e.message);
    return 2;
  }
}

if (process.argv[1] && basename(process.argv[1]) === 'route.mjs') process.exitCode = main(process.argv.slice(2));
