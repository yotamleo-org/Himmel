// scripts/lanes/effort-route.mjs
// Turns an effort-assess record into an ADVISORY WORKER_SESSION_EFFORT recommendation.
// A thin caller of the router (route.mjs, rows P1 and W1 to W4 of routing-table.json): the
// thresholds live in the table. It never names a tier or model: raise effort before tier,
// and Opus/Fable still pass headed-arm-worker.sh's Tier gate.
//
//   node effort-route.mjs record.json
import { readFileSync } from 'node:fs';
import { basename } from 'node:path';
import { collect, decide, loadTable } from './route.mjs';

export function recommend(record, table = loadTable()) {
  const out = (action, effort, review, reason, rule) =>
    ({ action, effort, review, suggest_tier_design: action === 'plan-first', reason, rule });
  if (record === null || typeof record !== 'object') return out('plan-first', null, false, 'record has no usable sigma/mean', table.rows.find((r) => r.refusal === 'plan-first')?.id ?? 'plan-first');
  const ask = { kind: 'build', estimate: record };
  const answer = decide(table, collect(ask, { lanes: false }), ask);
  if (answer.refusal === 'plan-first') return out('plan-first', null, false, answer.reason, answer.rule);
  if (answer.refusal) return out('plan-first', null, false, `${answer.refusal}: ${answer.next}`, answer.rule);
  return out('implement', answer.effort, Boolean(answer.review), answer.reason, answer.rule);
}

export function describe(r) {
  if (r.action === 'plan-first') return `plan-first or split, no implementation worker (${r.reason}); a design slice may justify a Tier line, never written here`;
  return `WORKER_SESSION_EFFORT=${r.effort}${r.review ? ' + independent review before GO' : ''} (${r.reason})`;
}

if (process.argv[1] && basename(process.argv[1]) === 'effort-route.mjs') {
  if (process.argv.includes('--config')) {
    process.stderr.write('effort-route: --config was removed; the rules are the routing table, scripts/lanes/routing-table.json\n');
    process.exit(2);
  }
  try {
    const r = recommend(JSON.parse(readFileSync(process.argv[2], 'utf8')));
    process.stdout.write(JSON.stringify({ ...r, advisory: describe(r) }, null, 2) + '\n');
  } catch (e) {
    process.stderr.write(`effort-route: ${e.message}\n`);
    process.exit(2);
  }
}
