// scripts/lanes/fanout-plan.mjs
// Deterministic work-type -> lane routing for /fanout.
//
// Fan-out has been a per-dispatch HABIT, not a primitive: /afk-shift
// dispatches with no model named at all, and a destructive worktree cleanup
// was once fanned out to Sonnet (judgement/irreversible work belongs at
// Fable). buildFanoutPlan() is the REFUSAL mechanism — it throws no
// exceptions, it just reports every violation as an error and never emits a
// plan entry for a bad route, so a command built on top of this cannot
// silently dispatch one.
//
// Each item asks the router (route.mjs over routing-table.json) for its lane:
// judgement -> hard-call (needs an authority), reasoning -> audit, research ->
// research, bulk -> extract (Haiku, never spawns further), implementation ->
// build, or edit-list when marked mechanical. Impl routes to native Claude
// subagents only (operator ruling 2026-08-19). Tier selection is the table's,
// never improvised per dispatch.
//
// A caller MAY still name an explicit `lane` for implementation work, but it
// must be a claude-tier lane — impl-class lanes are never a valid /fanout
// destination (impl routes to native Claude subagents only), so
// there's no need to special-case dormancy for them; a claude-tier lane the
// live roster (resolve.mjs --json) marks `dormant` is refused outright too —
// dormant is a policy closure, not merely "unavailable".
import { readFileSync } from 'node:fs';
import { execFileSync } from 'node:child_process';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

import { recommend, describe } from './effort-route.mjs';
import { collect, decide, loadTable, splitAuthority } from './route.mjs';

const SCRIPT_DIR = dirname(fileURLToPath(import.meta.url));

const TYPE_KIND = { judgement: 'hard-call', reasoning: 'audit', research: 'research', bulk: 'extract', implementation: 'build' };
const TYPES = new Set(Object.keys(TYPE_KIND));

// buildFanoutPlan(items, liveLanes) -> { plan, errors }. Pure — no I/O, no
// process.env. `liveLanes` is the array resolve.mjs --json would print (the
// live roster); a lane id not present there can never appear in `plan`.
export function buildFanoutPlan(items, liveLanes, table = loadTable()) {
  const byId = new Map((liveLanes ?? []).map((l) => [l.id, l]));
  const plan = [];
  const errors = [];

  for (const item of items ?? []) {
    const id = item?.id ?? '(unnamed item)';
    const type = item?.type;
    const destructive = Boolean(item?.destructive);

    if (!TYPES.has(type)) {
      errors.push(`${id}: unknown or missing type ${JSON.stringify(type)} (must be one of ${[...TYPES].join(', ')})`);
      continue;
    }
    // The specific defect this guards: destructive/irreversible work
    // routed anywhere but the judgement tier is an ERROR, not a downgrade.
    if (destructive && type !== 'judgement') {
      errors.push(`${id}: destructive/irreversible item routed to '${type}' — REFUSED. Destructive or irreversible work must be type 'judgement' (routes to Fable).`);
      continue;
    }
    // An implementation item the caller marks `mechanical` (a specified edit
    // list, rename sweep, fixture regeneration) defaults to Haiku; an explicit
    // `lane` still wins, and unmarked implementation stays Sonnet.
    const toHaiku = type === 'bulk' || (type === 'implementation' && item?.mechanical && !item?.lane);
    if (toHaiku && item?.spawnsChildren) {
      errors.push(`${id}: bulk/Haiku item requests further spawning — Haiku does NOT spawn further.`);
      continue;
    }

    // An effort record, when supplied, may refuse an implementation
    // worker (sigma too wide) and adds advisory fields; no record = no change.
    let rec = null;
    if (item?.estimate) {
      rec = recommend(item.estimate, table);
      if (type === 'implementation' && rec.action === 'plan-first') {
        errors.push(`${id}: estimate says plan-first — ${describe(rec)}. Dispatch a plan-first or split worker, not implementation.`);
        continue;
      }
    }

    const kind = toHaiku ? (type === 'bulk' ? 'extract' : 'edit-list') : TYPE_KIND[type];
    const ask = { kind };
    if (kind === 'build' && item?.estimate) ask.estimate = item.estimate;
    if (type === 'judgement' && item?.authority) ask.step = splitAuthority(String(item.authority));
    const route = decide(table, collect(ask, { lanes: false }), ask);
    if (route.refusal) {
      errors.push(`${id}: the router refused (${route.refusal}): ${route.next}`);
      continue;
    }

    const laneId = type === 'implementation' && item?.lane ? item.lane : route.alias;
    const lane = byId.get(laneId);
    if (!lane) {
      errors.push(`${id}: lane '${laneId}' is not in the LIVE roster on this machine (run /lanes) — refusing to route to an unavailable lane.`);
      continue;
    }
    // Dormant is a POLICY closure (impl routes to native Claude
    // subagents only), not merely "unavailable" — refuse regardless of type,
    // never route around it just because the lane's own probe still passes.
    if (lane.dormant) {
      errors.push(`${id}: lane '${laneId}' is dormant (${lane.dormant.reason}) — refusing to route fan-out work there.`);
      continue;
    }
    // impl-class lanes are NEVER a valid /fanout destination, dormant or not
    // (impl routes to native Claude subagents only) — every
    // plan entry, including an explicit override, must land on a
    // claude-tier lane, whose id IS the Agent tool's dispatchable model.
    if (lane.class !== 'claude-tier') {
      errors.push(`${id}: lane '${laneId}' is class '${lane.class}' — /fanout only routes to claude-tier lanes (impl routes to native Claude subagents only).`);
      continue;
    }

    // Every emitted item names an explicit model — never blank, never
    // "inherit". `model` is DISPATCHABLE (claude-tier lane ids ARE the Agent
    // tool's model enum: sonnet/opus/haiku/fable), not the human-readable
    // `lane.label` — a prior draft emitted the label here, which the Agent
    // tool's model param would reject verbatim.
    const entry = { id, type, destructive, lane: laneId, model: laneId, label: lane.label, effort: item?.effort || route.effort || 'medium', why: item?.why || '', rule: route.rule };
    if (laneId !== route.alias) entry.routed_lane = route.alias;
    if (rec) Object.assign(entry, { recommended_effort: rec.effort, review: rec.review, advisory: describe(rec) });
    plan.push(entry);
  }
  return { plan, errors };
}

function readItems(path) {
  const raw = path ? readFileSync(path, 'utf8') : readFileSync(0, 'utf8');
  const items = JSON.parse(raw);
  if (!Array.isArray(items)) throw new Error('items must be a JSON array');
  return items;
}

function liveLaneRoster() {
  const out = execFileSync(process.execPath, [join(SCRIPT_DIR, 'resolve.mjs'), '--json'], { encoding: 'utf8' });
  return JSON.parse(out);
}

// --- CLI ---
if (process.argv[1]?.endsWith('fanout-plan.mjs')) {
  let items;
  try { items = readItems(process.argv[2]); }
  catch (e) { process.stderr.write(`fanout-plan: cannot read items — ${e.message}\n`); process.exit(2); }

  const { plan, errors } = buildFanoutPlan(items, liveLaneRoster());
  if (errors.length > 0) {
    process.stderr.write('fanout-plan: REFUSED — fix the items and re-run:\n' + errors.map((e) => `  - ${e}`).join('\n') + '\n');
    process.exit(1);
  }
  process.stdout.write(JSON.stringify(plan, null, 2) + '\n');
  process.exit(0);
}
