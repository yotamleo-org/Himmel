// scripts/lanes/fanout-plan.mjs
// Deterministic work-type -> lane routing for /fanout.
//
// Fan-out has been a per-dispatch HABIT, not a primitive: /afk-shift
// dispatches with no model named at all, and a destructive worktree cleanup
// was once fanned out to Sonnet (judgement/irreversible work belongs at
// Fable). buildFanoutPlan() reports every violation as an error and never emits a plan
// entry for one, so a command built on top of this cannot silently dispatch it.
//
// Off its recommendation (a destructive item on a type other than `judgement`,
// or a named lane that is not claude-tier) an item plans only with a valid
// `reason` (or `authority`), recorded as the entry's `deviation`; the router's
// KEEP answer (spent bank, egress) still applies to the lane. A lane the live
// roster (resolve.mjs --json) marks `dormant` is refused outright: dormant is a
// policy closure, not merely "unavailable".
import { readFileSync } from 'node:fs';
import { execFileSync } from 'node:child_process';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

import { recommend, describe } from './effort-route.mjs';
import { collect, decide, keepForLane, loadTable, reasonProblem, splitAuthority } from './route.mjs';

const SCRIPT_DIR = dirname(fileURLToPath(import.meta.url));

const TYPE_KIND = { judgement: 'hard-call', reasoning: 'audit', research: 'research', bulk: 'extract', implementation: 'build' };
const TYPES = new Set(Object.keys(TYPE_KIND));

export function buildFanoutPlan(items, liveLanes, table = loadTable(), keep = keepForLane) {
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
    const why = String(item?.reason ?? item?.authority ?? '').trim();
    const reason = why && !reasonProblem(table.reason_rules, why) ? why : null;
    let deviation = null;
    if (destructive && type !== 'judgement') {
      if (!reason) {
        errors.push(`${id}: destructive/irreversible item routed to '${type}' — REFUSED. The recommendation is type 'judgement' (routes to Fable); add a \`reason\` to plan it as '${type}'.`);
        continue;
      }
      deviation = { reason };
    }
    const toHaiku = type === 'bulk' || (type === 'implementation' && item?.mechanical && !item?.lane);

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
    if (lane.dormant) {
      errors.push(`${id}: lane '${laneId}' is dormant (${lane.dormant.reason}) — refusing to route fan-out work there.`);
      continue;
    }
    if (lane.class !== 'claude-tier') {
      if (!reason) {
        errors.push(`${id}: lane '${laneId}' is class '${lane.class}' — /fanout recommends claude-tier lanes; add a \`reason\` to use it.`);
        continue;
      }
      const refusal = keep(table, laneId);
      if (refusal) {
        errors.push(`${id}: lane '${laneId}' refused (${refusal.route.refusal}): ${refusal.route.next}. A reason does not lift it.`);
        continue;
      }
      deviation = { reason };
    }

    const entry = { id, type, destructive, lane: laneId, model: laneId, label: lane.label, effort: item?.effort || route.effort || 'medium', why: item?.why || '', rule: route.rule };
    if (laneId !== route.alias) entry.routed_lane = route.alias;
    if (deviation) entry.deviation = deviation;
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
