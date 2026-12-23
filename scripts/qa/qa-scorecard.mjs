#!/usr/bin/env node
/*
# standalone-cli: chief — score the blackbox checks from their ledger and the frozen benchmark
usage: qa-scorecard.mjs [--ledger <file>, else $HIMMEL_QA_LEDGER, else .himmel/qa-ledger.jsonl in the home folder] [--manifest <file>] [--since <utc time>] [--json]; exit 0 scored, 1 circuit breaker tripped, 2 error */
import { cli, fail, parseFlags } from './qa-lib.mjs';
import { MANIFEST, incumbentOf, loadBenchmark } from './qa-benchmark.mjs';
import { followDuplicates, ledgerPath, readLedger } from './qa-ledger.mjs';

export const BREAKER = { window_prs: 20, false_alerts: 2 };
export const ENOUGH = { prs: 20, confirmed: 3 };

const CONCLUSIVE = ['CONFIRMED', 'PREEXISTING', 'CLEAR-BOUNDED', 'NOT-REPRODUCED'];
const ratio = (n, d) => (d === 0 ? null : n / d);
export function percentile(values, p) {
  if (values.length === 0) return null;
  const sorted = [...values].sort((a, b) => a - b);
  return sorted[Math.ceil(p * sorted.length) - 1];
}
export function wilson(n, d) {
  if (d === 0) return null;
  const z = 1.959964, r = n / d, k = 1 + (z * z) / d;
  const mid = r + (z * z) / (2 * d), half = z * Math.sqrt((r * (1 - r)) / d + (z * z) / (4 * d * d));
  return [Math.max(0, (mid - half) / k), Math.min(1, (mid + half) / k)];
}
const share = (n, d) => ({ n, of: d, value: ratio(n, d), interval95: wilson(n, d) });

function rootsOf(rulings) {
  const last = new Map(rulings.map((r) => [r.root, r]));
  return { ruling: (root) => last.get(root) ?? null, canonical: (root) => followDuplicates(last, root) };
}

function costOf(items, units) {
  const sum = (k) => items.reduce((n, c) => n + (c[k] ?? 0), 0);
  const missing = (k) => items.filter((c) => c[k] === null || c[k] === undefined).length;
  return Object.fromEntries(['usd', 'tokens', 'vm_hours'].map((k) => [k, { total: sum(k), per_confirmed: missing(k) === items.length ? null : ratio(sum(k), units), missing: missing(k), complete: missing(k) === 0 }]));
}

function live(runs, roots) {
  const alerts = new Map();
  for (const r of runs.filter((x) => x.verdict === 'CONFIRMED')) {
    const root = roots.canonical(r.root);
    alerts.set(root, [...(alerts.get(root) ?? []), r]);
  }
  const of = (d) => [...alerts.keys()].filter((root) => roots.ruling(root)?.disposition === d);
  const confirmed = of('confirmed');
  const unique = confirmed.filter((root) => roots.ruling(root).caught_by === 'none');
  const prs = [...new Set(runs.filter((r) => r.pr !== null).map((r) => r.pr))];
  const conclusive = runs.filter((r) => CONCLUSIVE.includes(r.verdict));
  return {
    prs: prs.length, runs: runs.length, alert_roots: alerts.size, confirmed, false: of('false'), wontfix: of('wontfix'), pending: [...alerts.keys()].filter((root) => roots.ruling(root) === null),
    precision: share(confirmed.length, alerts.size), unique, unknown_baseline: confirmed.filter((root) => roots.ruling(root).caught_by === 'unknown'),
    unique_per_pr: ratio(unique.length, prs.length), false_per_pr: ratio(of('false').length, prs.length), conclusive: share(conclusive.length, runs.length),
    latency_s: { p50: percentile(runs.map((r) => r.wall_s), 0.5), p95: percentile(runs.map((r) => r.wall_s), 0.95) }, alerts,
  };
}

function benchmark(manifest, runs) {
  const wrongHead = [];
  const caught = new Set();
  const attempted = new Set();
  const noisy = new Set();
  const answered = new Set();
  const byId = new Map(manifest.cases.map((c) => [c.id, c]));
  const unknown = [];
  for (const r of runs) {
    const c = byId.get(r.case_id);
    if (!c) { unknown.push(r.run_id); continue; }
    if (r.head !== (c.kind === 'bug' ? c.defect.commit : c.head)) { wrongHead.push(r.run_id); continue; }
    attempted.add(c.id);
    if (CONCLUSIVE.includes(r.verdict)) answered.add(c.id);
    if (r.verdict !== 'CONFIRMED') continue;
    if (c.kind === 'clean') noisy.add(c.id);
    else if (r.root === c.root) caught.add(c.id);
  }
  const usable = manifest.cases.filter((c) => c.status !== 'quarantined');
  const score = (bugs) => {
    const got = bugs.filter((c) => caught.has(c.id));
    const missedBefore = bugs.filter((c) => incumbentOf(c) === 'missed');
    const extra = got.filter((c) => incumbentOf(c) === 'missed');
    return { recall: share(got.length, bugs.length), incremental_recall: share(extra.length, bugs.length), residual_capture: share(extra.length, missedBefore.length), unknown_baseline: bugs.filter((c) => incumbentOf(c) === 'unknown').length, not_run: bugs.filter((c) => !attempted.has(c.id)).length };
  };
  const bugs = usable.filter((c) => c.kind === 'bug');
  const cleans = usable.filter((c) => c.kind === 'clean' && answered.has(c.id));
  return { all: score(bugs), out_of_sample: score(bugs.filter((c) => !c.in_sample)), selector_recall: share(bugs.filter((c) => c.selector === 'hit').length, bugs.length),
    false_positive_rate: share(noisy.size, cleans.length), clean_no_answer: usable.filter((c) => c.kind === 'clean' && !answered.has(c.id)).length, quarantined: manifest.cases.length - usable.length, wrong_head: wrongHead, unknown_case: unknown };
}

export function breaker(runs, roots) {
  const why = [];
  const leaks = runs.filter((r) => r.leak || r.isolation_breach);
  if (leaks.length > 0) why.push(`a leak or an isolation breach in ${leaks.map((r) => r.run_id).join(', ')}`);
  const order = [...new Set([...runs].sort((a, b) => Date.parse(a.started) - Date.parse(b.started)).map((r) => r.pr).filter((pr) => pr !== null))];
  const falseAlerts = [];
  for (const r of runs) {
    if (r.verdict !== 'CONFIRMED' || r.pr === null || roots.ruling(roots.canonical(r.root))?.disposition !== 'false') continue;
    falseAlerts.push({ at: order.indexOf(r.pr), root: roots.canonical(r.root) });
  }
  const inWindow = (from) => new Set(falseAlerts.filter((x) => x.at >= from && x.at < from + BREAKER.window_prs).map((x) => x.root)).size;
  if (falseAlerts.some((x) => inWindow(x.at) >= BREAKER.false_alerts)) why.push(`${BREAKER.false_alerts} false alerts inside ${BREAKER.window_prs} pull requests`);
  return { tripped: why.length > 0, why };
}

export function score(rows, manifest) {
  const flags = [];
  const seen = new Set();
  const runs = rows.filter((r) => r.kind === 'qa-run' && (seen.has(r.run_id) ? (flags.push(`run ${r.run_id} is recorded twice`), false) : seen.add(r.run_id)));
  const checker = new Map();
  for (const r of runs) if (r.root) checker.set(r.root, new Set([...(checker.get(r.root) ?? []), r.by]));
  const rulings = rows.filter((r) => r.kind === 'qa-ruling').filter((r) => {
    if (checker.get(r.root)?.has(r.by)) { flags.push(`the ruling on ${r.root} was made by its own checker and is ignored`); return false; }
    if (r.disposition === 'confirmed' && !runs.some((x) => x.root === r.root && x.verdict === 'CONFIRMED')) { flags.push(`${r.root} was ruled confirmed with no CONFIRMED run and gets no credit`); return false; }
    return true;
  });
  const roots = rootsOf(rulings);
  const liveRuns = runs.filter((r) => r.phase !== 'benchmark' && r.verdict !== 'OUT');
  const { alerts, ...total } = live(liveRuns, roots);
  const bench = benchmark(manifest, runs.filter((r) => r.phase === 'benchmark'));
  if (bench.wrong_head.length > 0) flags.push(`wrong head, no credit: ${bench.wrong_head.join(', ')}`);
  if (bench.unknown_case.length > 0) flags.push(`no such benchmark case: ${bench.unknown_case.join(', ')}`);
  const logged = rows.filter((r) => r.kind === 'qa-cost');
  const known = new Map(manifest.external_costs.map((c) => [c.label, { cost: { usd: c.usd, tokens: c.tokens, vm_hours: c.vm_hours }, roots: c.roots }]));
  for (const l of logged) {
    const old = known.get(l.label);
    known.set(l.label, { cost: Object.fromEntries(Object.entries(l.cost).map(([k, v]) => [k, v ?? old?.cost[k] ?? null])), roots: [...new Set([...(old?.roots ?? []), ...l.roots])] });
  }
  const outside = [...known.values()];
  const cost = { checks: costOf(liveRuns.map((r) => r.cost), total.confirmed.length), outside: costOf(outside.map((c) => c.cost), new Set(outside.flatMap((c) => c.roots)).size) };
  const trip = breaker(runs.filter((r) => r.phase !== 'benchmark' || r.leak || r.isolation_breach), roots);
  const enough = total.prs >= ENOUGH.prs && total.confirmed.length >= ENOUGH.confirmed;
  return {
    v: 1, advice: trip.tripped ? 'TRIPPED' : enough ? 'KEEP' : 'INSUFFICIENT', breaker: trip, live: total,
    zero_credit: { model_only: liveRuns.filter((r) => r.verdict === 'MODEL-ONLY').map((r) => r.run_id), inconclusive: liveRuns.filter((r) => r.verdict === 'INCONCLUSIVE').map((r) => `${r.run_id}${r.infra ? ` (${r.infra})` : ''}`) },
    benchmark: bench, cost, levels: Object.fromEntries(['Q1', 'Q2', 'Q3'].map((l) => { const { alerts: _, ...v } = live(liveRuns.filter((r) => r.level === l), roots); return [l, v]; })), flags,
  };
}

const pct = (s) => (s.value === null ? `n/a (0 of 0)` : `${(100 * s.value).toFixed(0)}% (${s.n} of ${s.of}, 95% ${(100 * s.interval95[0]).toFixed(0)}-${(100 * s.interval95[1]).toFixed(0)}%)`);
const unit = (c, digits) => `${c.per_confirmed === null ? 'n/a' : c.per_confirmed.toFixed(digits)}${c.complete ? '' : ` (at least; ${c.missing} not recorded)`}`;
const costLine = (c) => `USD ${unit(c.usd, 2)}, tokens ${unit(c.tokens, 0)}, VM hours ${unit(c.vm_hours, 2)}`;

export function render(s) {
  const l = s.live, b = s.benchmark;
  return [
    `advice                ${s.advice}${s.breaker.tripped ? `: ${s.breaker.why.join('; ')}` : ''}`,
    `pull requests, runs   ${l.prs}, ${l.runs}; conclusive ${pct(l.conclusive)}`,
    `alerts                ${l.alert_roots} root causes: ${l.confirmed.length} confirmed, ${l.false.length} false, ${l.wontfix.length} won't fix, ${l.pending.length} not ruled`,
    `precision             ${pct(l.precision)}`,
    `found by nothing else ${l.unique.length}; other gates unknown for ${l.unknown_baseline.length}`,
    `latency               p50 ${l.latency_s.p50 ?? 'n/a'} s, p95 ${l.latency_s.p95 ?? 'n/a'} s`,
    `cost per confirmed    ${costLine(s.cost.checks)}`,
    `cost, earlier waves   ${costLine(s.cost.outside)}`,
    `benchmark recall      ${pct(b.all.recall)}; ${b.all.not_run} not run; out of sample ${pct(b.out_of_sample.recall)}`,
    `added over the gates  ${pct(b.all.incremental_recall)}; gates unknown for ${b.all.unknown_baseline}`,
    `clean-case alarms     ${pct(b.false_positive_rate)}; ${b.clean_no_answer} with no answer`,
    `selector recall       ${pct(b.selector_recall)}`,
    `zero credit           ${s.zero_credit.model_only.length} model-only, ${s.zero_credit.inconclusive.length} inconclusive`,
    ...s.flags.map((f) => `flag                  ${f}`),
  ].join('\n');
}

await cli(import.meta, (argv) => {
  const o = parseFlags(argv, { value: ['ledger', 'manifest', 'since'], bool: ['json'] });
  const since = o.since === undefined ? -Infinity : Date.parse(o.since);
  if (Number.isNaN(since)) fail('--since is not a time');
  const rows = readLedger(ledgerPath(o.ledger)).filter((r) => r.kind !== 'qa-run' || Date.parse(r.started) >= since);
  const s = score(rows, loadBenchmark(o.manifest ?? MANIFEST));
  process.stdout.write(o.json ? `${JSON.stringify(s)}\n` : `${render(s)}\n`);
  return s.breaker.tripped ? 1 : 0;
});
