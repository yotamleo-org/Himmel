// scripts/lanes/route.mjs
// The router: one pure decision function over one table (routing-table.json),
// a collector for the live facts, and the ask / verify / record / explain /
// table commands. It launches nothing, probes no lane itself and holds no budget.
//
//   node route.mjs ask --kind <k> [...]       one JSON answer (exit 3 on a refusal)
//   node route.mjs verify --brief <path> ...  the decision again on a brief's own inputs
//   node route.mjs verify --helper ...        the decision on one ROUTE line
//   node route.mjs explain <kind>
//   node route.mjs table --lint
import { createHash } from 'node:crypto';
import { existsSync, readFileSync } from 'node:fs';
import { dirname, join, posix } from 'node:path';
import { fileURLToPath } from 'node:url';
import { buildCtx, loadRegistry, resolveLanes, runBankStatus } from './resolve.mjs';
import { loadTrust } from './cloud-route.mjs';
import { evaluate, loadMatrix } from '../guardrails/egress-matrix-eval.mjs';

export const HERE = dirname(fileURLToPath(import.meta.url));
export const REPO_ROOT = join(HERE, '..', '..');
export const TABLE_PATH = join(HERE, 'routing-table.json');

export function loadTable(path = TABLE_PATH) {
  return JSON.parse(readFileSync(path, 'utf8'));
}

const present = (v) => v !== undefined && v !== null && v !== '';

export function classOfModel(table, model) {
  const alias = String(model ?? '').toLowerCase().match(/haiku|sonnet|opus|fable/)?.[0];
  if (!alias) return null;
  return Object.entries(table.class_table.native).find(([, a]) => a === alias)?.[0] ?? null;
}

export function aliasOfModel(model) {
  return String(model ?? '').toLowerCase().match(/haiku|sonnet|opus|fable/)?.[0] ?? null;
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
  const ceiling = table.effort_rules.plan_first_sigma_gte;
  if (est.sigma >= ceiling) return `sigma ${est.sigma} >= ${ceiling}: plan-first or split, no implementation worker`;
  return null;
}

function computeFacts(table, snapshot, ask) {
  const est = ask.estimate ?? null;
  const problem = est ? estimateProblem(table, est) : null;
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
  };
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

const TIER_LINE_NOTE = 'a Tier line opens only on a row 1618 left pending, and its reason opens with one of the sanctioned words followed by a colon and non-blank text';

function validTierPointer(table, pointer) {
  const words = table.authority_kinds['tier-line'].words;
  const m = String(pointer ?? '').match(/^([a-z-]+):\s*(.*)$/s);
  return Boolean(m) && words.includes(m[1]) && m[2].trim() !== '';
}

function openAuthority(table, snapshot, row, step) {
  const kind = step?.authority;
  const spec = table.authority_kinds[kind];
  if (!spec) return { ok: false, next: `unknown authority ${JSON.stringify(kind)}; the kinds are ${Object.keys(table.authority_kinds).join(', ')}` };
  const key = `${kind}:${step.pointer}`;
  switch (spec.opens) {
    case 'by-pointer': {
      const o = snapshot?.openings?.[key];
      return o?.open ? { ok: true } : { ok: false, next: `the ${kind} pointer does not open for this ticket and leg${o?.why ? ` (${o.why})` : ''}` };
    }
    case 'none':
      return { ok: false, next: `${kind} ${step.pointer} is recorded and opens no tier step`, recorded: { authority: kind, pointer: step.pointer, found: snapshot?.openings?.[key]?.recorded ?? false } };
    case 'pending-class-rows':
      return row.tier_line && validTierPointer(table, step.pointer) ? { ok: true } : { ok: false, next: TIER_LINE_NOTE };
    default:
      return { ok: false, next: spec.note ?? `${kind} cannot open a step yet` };
  }
}

function nativeAlias(table, cls) {
  return table.class_table.native[cls] ?? null;
}

function candidates(table, snapshot, chain, cls) {
  const out = [];
  for (const entry of chain.lanes) {
    if (entry === 'native' || entry === 'parent' || entry === 'api') {
      const alias = nativeAlias(table, cls);
      if (!alias) continue;
      const L = entry === 'native' ? snapshot.lanes[alias] : snapshot.lanes[entry];
      out.push({ entry, lane: entry === 'native' ? alias : entry, alias, model: table.alias[alias], up: Boolean(L?.up), bank: L?.bank ?? (entry === 'native' ? 'unknown' : 'open'), egress: 'allow' });
      continue;
    }
    const models = table.class_table[entry]?.[cls];
    if (!models) continue;
    const L = snapshot.lanes[entry];
    const open = models.find((id) => L?.models?.[id]?.bank === 'open');
    const model = open ?? models[0];
    out.push({ entry, lane: entry, alias: model, model, up: Boolean(L?.up), bank: L?.models?.[model]?.bank ?? 'unknown', egress: L?.egress ?? 'deny' });
  }
  return out;
}

const BANK_NOTE = {
  spent: 'bank spent: the lane is returned last and usage-preflight decides whether the launch starts',
  unknown: 'bank unknown: usage-preflight decides whether the launch starts',
};

function pickLane(table, snapshot, chainName, cls, ask) {
  const chain = table.chains[chainName];
  const nativeA = nativeAlias(table, cls);
  if (!snapshot?.lanes) return { lane: null, alias: nativeA, model: table.alias[nativeA] ?? null };
  if (ask.named_lane) {
    const named = ask.named_lane;
    const L = snapshot.lanes[named];
    if (!chain.named_only?.includes(named)) return { refuse: `lane ${named} is not on the ${chainName} chain by name` };
    if (!L?.up) return { refuse: `lane ${named} is down` };
    if (L.egress !== 'allow') return { refuse: `lane ${named} may not see this content` };
    return { lane: named, alias: aliasOfModel(ask.caller_model), model: ask.caller_model ?? null, bank: L.bank ?? 'unknown' };
  }
  const cands = candidates(table, snapshot, chain, cls);
  const nativeCand = cands.find((c) => c.entry === 'native');
  const eligible = cands.filter((c) => {
    if (!c.up) return false;
    if (chain.fallback?.[c.entry] === 'native-spent' && nativeCand?.bank !== 'spent') return false;
    if (c.entry === 'native' || c.entry === 'parent' || c.entry === 'api') return true;
    return c.egress === 'allow' && (c.bank === 'open' || c.bank === 'spent');
  });
  const ordered = [...eligible.filter((c) => c.bank !== 'spent'), ...eligible.filter((c) => c.bank === 'spent')];
  const pick = ordered[0];
  if (!pick) return { refuse: `no lane of the ${chainName} chain may see this content and is up` };
  const out = { lane: pick.lane, alias: pick.alias, model: pick.model, bank: pick.bank };
  if (BANK_NOTE[pick.bank]) out.bank_note = BANK_NOTE[pick.bank];
  return out;
}

function routeId(table, row, ask, snapshot, facts) {
  const step = ask.step ? [ask.step.rung ?? null, ask.step.authority ?? null, ask.step.pointer ?? null] : null;
  const parts = row.family === 'helper' || row.family === 'judge'
    ? [table.version, row.id, ask.kind, ask.phase ?? null, ask.delta_class ?? null, ask.head ?? null, step]
    : [table.version, row.id, ask.kind, ask.ticket ?? null, ask.leg ?? null, ask.estimate?.range ?? null, ask.estimate?.dod?.passed ?? null, facts.trust, step];
  return createHash('sha256').update(JSON.stringify(parts)).digest('hex').slice(0, 12);
}

export function decide(table, snapshot, ask) {
  const tv = table.version;
  const refuse = (refusal, next, rule = null, extra = {}) => ({ refusal, next, rule, table_version: tv, ...extra });
  const allRows = table.rows.filter((r) => r.kinds.includes(ask.kind));
  if (!allRows.length) {
    const kinds = [...new Set(table.rows.flatMap((r) => r.kinds))].sort();
    return refuse('unknown-kind', `no route is named for kind ${JSON.stringify(ask.kind)}; the kinds are ${kinds.join(', ')}`);
  }
  if (present(ask.stated_kind) && ask.stated_kind !== ask.kind) {
    return refuse('kind-mismatch', `the stated kind ${ask.stated_kind} differs from the computed kind ${ask.kind}; the computed kind routes`);
  }
  if (present(ask.agent_type)) {
    const mapped = table.agent_types?.[ask.agent_type];
    if (mapped && mapped !== ask.kind) return refuse('kind-mismatch', `agent type ${ask.agent_type} is kind ${mapped}, not ${ask.kind}`);
  }

  const facts = computeFacts(table, snapshot, ask);
  const matched = rowsMatching(allRows, facts);
  const base = matched[0];
  if (base.refusal) return refuse(base.refusal, 'route a design leg (kind design) for this ticket, not a build', base.id, { reason: facts.problem });

  let cls = fieldOf(base, 'class');
  let effort = fieldOf(base, 'effort');
  const pending = base.pending ?? {};
  const step = ask.step ?? null;

  if (base.requires_authority) {
    if (!step?.authority) return refuse('no-authority', `kind ${ask.kind} needs an authority the router can open (${Object.keys(table.authority_kinds).join(', ')})`, base.id);
    const op = openAuthority(table, snapshot, base, step);
    if (!op.ok) return refuse('no-authority', op.next, base.id, op.recorded ? { recorded: op.recorded } : {});
  }

  if (pending.class && present(ask.caller_model)) {
    const callerClass = classOfModel(table, ask.caller_model);
    if (callerClass) {
      const free = new Set([base.today.class, 'standard']);
      if (free.has(callerClass)) cls = callerClass;
      else {
        const op = step?.authority === 'tier-line' ? openAuthority(table, snapshot, base, step) : { ok: false, next: TIER_LINE_NOTE };
        if (!op.ok) return refuse('no-authority', `${ask.caller_model} on row ${base.id} needs a Tier line: ${op.next}`, base.id);
        cls = callerClass;
      }
    }
  }
  if (pending.effort && present(ask.caller_effort) && table.ladder.includes(`${cls}:${ask.caller_effort}`)) effort = ask.caller_effort;

  let stepNote = null;
  if (step?.rung === '+1') {
    const op = openAuthority(table, snapshot, base, step);
    if (!op.ok) return refuse('no-authority', op.next, base.id, op.recorded ? { recorded: op.recorded } : {});
    const from = `${cls}:${effort}`;
    const at = table.ladder.indexOf(from);
    if (at < 0) return refuse('no-authority', `${from} is not a rung of the ladder, so no step is taken from it`, base.id);
    const to = table.ladder[at + 1];
    if (!to || at + 1 > table.ladder.indexOf(fieldOf(base, 'top_rung'))) {
      return refuse('no-authority', `${from} is the top rung of row ${base.id} on evidence; past it the operator approves`, base.id);
    }
    [cls, effort] = to.split(':');
    stepNote = { from, to, authority: step.authority, pointer: step.pointer };
  }

  const leafForbidden = snapshot?.session_trust === 'yes' || facts.trust === 'yes' || (table.leaf_exclusions.classes ?? []).includes(snapshot?.class);
  if (cls === 'leaf' && leafForbidden) {
    return refuse('kind-mismatch', `a leaf route is never returned in a trust-path, vault or PHI session; ask kind research (Sonnet at medium) instead`, base.id);
  }

  let chainName = base.chain;
  if (ask.api) {
    if (!base.api_ok) return refuse('kind-mismatch', `kind ${ask.kind} has no API route`, base.id);
    chainName = 'api';
  } else if (ask.role === 't3' && base.thread_chain) chainName = base.thread_chain;

  const lane = pickLane(table, snapshot, chainName, cls, ask);
  if (lane.refuse) return refuse('no-lane', lane.refuse, base.id);

  const review = matched.map((r) => fieldOf(r, 'review')).find(Boolean) ?? false;
  const answer = {
    route_id: routeId(table, base, ask, snapshot, facts),
    rule: base.id,
    also: matched.slice(1).map((r) => r.id),
    lane: lane.lane,
    model: lane.model,
    alias: lane.alias,
    effort,
    agent_type: fieldOf(base, 'agent_type') ?? null,
    review,
    top_rung: fieldOf(base, 'top_rung'),
    pending,
    reason: `${base.id}: ${base.why}`,
    table_version: tv,
  };
  if (lane.bank) answer.bank = lane.bank;
  if (lane.bank_note) answer.bank_note = lane.bank_note;
  if (stepNote) answer.step = stepNote;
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

export function collect(ask, { lanes = true, deps = {} } = {}) {
  const files = (ask.files ?? []).map((f) => posix.normalize(f));
  const trustRes = files.length ? (deps.trustRes ?? loadTrust()) : [];
  const corpus = ask.class ?? '';
  const snapshot = {
    trust: files.some((f) => trustRes.some((re) => re.test(f))) ? 'yes' : 'no',
    class: corpus,
    session_trust: ask.session_trust === 'yes' ? 'yes' : 'no',
    lanes: null,
    openings: {},
  };
  if (!lanes) return snapshot;

  const registry = deps.registry ?? loadRegistry();
  const ctx = deps.ctx ?? buildCtx(REPO_ROOT, process.env);
  const matrix = deps.egressMatrix ?? loadMatrix();
  const resolved = new Set(resolveLanes(registry, ctx).map((l) => l.id));
  const statuses = runBankStatus(REPO_ROOT, process.env, registry, deps.bankExec);
  snapshot.lanes = {
    parent: { up: true, bank: 'open', egress: 'allow' },
    api: { up: deps.apiUp ?? existsSync(join(REPO_ROOT, 'scripts', 'api-lane', 'claude-api.sh')), bank: 'unknown', egress: 'allow' },
  };
  for (const l of registry.lanes ?? []) {
    const dormant = l.dormant && !ctx.env?.[l.dormant.optInEnv];
    const entry = { up: resolved.has(l.id) && !dormant, bank: bankOf(statuses.get(l.id)), egress: egressOf(l, corpus, matrix) };
    if (l.models) entry.models = Object.fromEntries(l.models.map((m) => [m.id, { bank: bankOf(statuses.get(m.id)) }]));
    snapshot.lanes[l.id] = entry;
  }
  return snapshot;
}
