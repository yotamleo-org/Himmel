// Promise: the shadow frontier pick never changes a route or a verify answer, never names a provider the egress matrix denies, and a bad frontier file or overlay never passes the lint.
import './lib/hermetic-config.mjs';
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { chmodSync, existsSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { spawnSync } from 'node:child_process';
import { delimiter, dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { makeTmpDir } from '../../lib/test-tmpdir.mjs';
import { collect, decide, lintFrontier, loadTable, paretoFront, recommend, scorePairs } from '../route.mjs';
import { loadFrontier } from '../../models/model-data.mjs';

const bankHome = makeTmpDir('verify-banks-');
process.env.CLAUDE_USAGE_CACHE = join(bankHome, 'claude');
process.env.CODEX_USAGE_CACHE = join(bankHome, 'codex');
process.env.HIMMEL_PROVIDER_HEALTH = join(bankHome, 'health');

const HERE = dirname(fileURLToPath(import.meta.url));
const REPO = join(HERE, '..', '..', '..');
const ROUTE = join(HERE, '..', 'route.mjs');
const LIVE = JSON.parse(readFileSync(join(HERE, '..', 'lanes.json'), 'utf8'));
const DISPATCHED = ['impl', 'think', 'chief', 'helper', 'api'];
const REGISTRY = { ...LIVE, lanes: LIVE.lanes.map((l) => (l.class === 'claude-tier'
  ? { ...l, models: l.models.map((m) => (m.id.endsWith('-5-5') ? { ...m, chains: DISPATCHED } : m)) } : l)) };
const TABLE = loadTable();
const { frontier: SEED, data: MODELS } = loadFrontier({ overlayPath: '' });
const rowOf = (id) => TABLE.rows.find((r) => r.id === id);
const H12 = rowOf('H12');

const STATUS = ['haiku', 'sonnet', 'opus', 'fable', 'codex-t3', 'antigravity-t3']
  .map((id) => `${id} funded measured weekly used=1% free=99%`).join('\n') + '\n';
const CTX = { env: {}, pathHas: (c) => c === 'codex' || c === 'agy', installed: {} };
const snapshot = (cls, status = STATUS) => collect({ kind: 'implement', class: cls }, {
  deps: { registry: REGISTRY, ctx: CTX, bankExec: () => status, providerHealth: {} },
});

const pick = (row, snap, over = {}) => recommend(row, snap, {
  registry: REGISTRY, models: MODELS, frontier: SEED, chain: TABLE.chains.helper, chainName: 'helper', kind: 'implement', effort: 'medium', ...over,
});

const point = (o) => ({
  model: 'gpt-6.3-astra', effort: 'medium', effort_source: 'stated', benchmark: 'terminal-bench-4.1', score: 50,
  cost_per_task_usd: 1, source: 'https://example.invalid/run', retrieved: '2026-12-12', vendor_sourced: true, ...o,
});
const doc = (points) => ({ ...SEED, points });

test('the implement pick on the seed is Astra at medium with the codex lane open', () => {
  const got = pick(H12, snapshot('himmel-code'));
  assert.deepEqual(got, { model: 'gpt-6.3-astra', effort: 'medium', lane: 'codex-t3', q: 0.997, c: 1.317, effort_basis: 'stated' });
});

test('Neon stays on the frontier beside Astra and wins only under a lower q_floor', () => {
  const lowered = { ...H12, frontier: { ...H12.frontier, q_floor: 0.85 } };
  const got = pick(lowered, snapshot('himmel-code'));
  assert.deepEqual([got.model, got.q, got.c, got.effort_basis], ['gemini-4-neon', 0.897, 1.215, 'table']);
});

test('a class the matrix denies to openai-codex removes Astra, and salus keeps it', () => {
  const adopter = pick(H12, snapshot('adopter-repo'));
  assert.equal(adopter.lane, 'fable');
  assert.equal(adopter.model, 'claude-fable-5-2');
  assert.equal(decide(TABLE, snapshot('adopter-repo'), { kind: 'implement' }, REGISTRY).alias, 'sonnet');
  assert.equal(pick(H12, snapshot('salus')).model, 'gpt-6.3-astra');
});

test('a spent codex bank removes Astra', () => {
  const got = pick(H12, snapshot('himmel-code', STATUS.replace('codex-t3 funded', 'codex-t3 spent')));
  assert.notEqual(got.model, 'gpt-6.3-astra');
});

test('a row with no frontier block, or no scored candidate, has no pick', () => {
  assert.equal(pick(rowOf('H1'), snapshot('himmel-code')), null);
  const referenceOnly = { ...H12, frontier: { ...H12.frontier, benchmarks: { 'terminal-bench-science-0.1': 1 } } };
  assert.equal(pick(referenceOnly, snapshot('himmel-code')), null);
  assert.equal(pick(H12, { ...snapshot('himmel-code'), lanes: null }), null);
});

test('a point with no effort scores only at an effort the model lane accepts, marked table', () => {
  const registry = { lanes: REGISTRY.lanes.map((l) => (l.id === 'opus' ? { ...l, models: l.models.map((m) => ({ ...m, efforts: ['low'] })) } : l)) };
  const got = pick(H12, snapshot('adopter-repo'), { registry, effort: 'high', frontier: doc([point({ model: 'claude-opus-5-5', effort: null }), point({ model: 'claude-opus-5-5', effort: null, benchmark: 'frontiercode-aa-2.0' })]) });
  assert.deepEqual([got.effort, got.effort_basis], ['low', 'table']);
});

test('a point with effort null or top scores at the model lane default, not the row effort', () => {
  for (const effort of [null, 'top']) {
    const frontier = doc(['terminal-bench-4.1', 'frontiercode-aa-2.0'].map((benchmark) => point({ model: 'claude-opus-5-5', effort, benchmark })));
    const got = pick(H12, snapshot('adopter-repo'), { frontier, effort: 'high' });
    assert.deepEqual([got.effort, got.effort_basis], ['medium', 'table'], String(effort));
  }
});

test('the seed carries the independent Vals Code Migration points, and they score', () => {
  const got = SEED.points.filter((p) => p.benchmark === 'vals-code-migration-1.1' && !p.vendor_sourced).map((p) => [p.model, p.score, p.effort]);
  assert.deepEqual(got, [['gemini-4-argon', 70.8, 'top'], ['claude-sonnet-5-5', 86.9, 'top'], ['claude-opus-5-5', 81.0, 'top']]);
  const noFable = STATUS.replace('fable funded', 'fable spent');
  const opus = pick(H12, snapshot('adopter-repo', noFable));
  assert.deepEqual([opus.model, opus.q], ['claude-opus-5-5', 0.986]);
  const spent = noFable.replace('opus funded', 'opus spent');
  assert.equal(pick(H12, snapshot('adopter-repo', spent))?.model, 'claude-sonnet-5-5');
});

test('a point naming an effort the lane lacks yields no candidate', () => {
  const frontier = doc([point({ effort: 'top', benchmark: 'terminal-bench-4.1' }), point({ effort: 'max', model: 'claude-opus-5-5' }), point({ effort: 'max', model: 'claude-opus-5-5', benchmark: 'frontiercode-aa-2.0' })]);
  assert.equal(pick(H12, snapshot('adopter-repo'), { frontier }), null);
});

test('an independent point replaces the vendor point on the same model, effort and benchmark', () => {
  const vendor = point({ score: 99 });
  const independent = point({ score: 10, vendor_sourced: false, cost_per_task_usd: null });
  const frontier = doc([vendor, independent, point({ benchmark: 'frontiercode-aa-2.0', score: 50 })]);
  const got = pick(H12, snapshot('himmel-code'), { frontier });
  assert.equal(got.q, 1);
  assert.equal(got.c, 1);
  const lint = lintFrontier(frontier, { table: TABLE, data: MODELS });
  assert.deepEqual(lint.gaps, []);
  assert.deepEqual(lint.shadowed, ['gpt-6.3-astra medium on terminal-bench-4.1']);
});

test('an independent top-effort point beats the vendor no-effort point on the same candidate', () => {
  const benchmark = 'vals-code-migration-1.1';
  const row = { ...H12, frontier: { ...H12.frontier, q_floor: 0, benchmarks: { [benchmark]: 1 } } };
  const vendor = point({ model: 'claude-opus-5-5', effort: null, benchmark, score: 80.5 });
  const independent = point({ model: 'claude-opus-5-5', effort: 'top', benchmark, score: 81, vendor_sourced: false });
  const rival = point({ model: 'claude-sonnet-5-5', effort: null, benchmark, score: 100, cost_per_task_usd: 100 });
  for (const points of [[vendor, independent, rival], [independent, vendor, rival]]) {
    const got = pick(row, snapshot('adopter-repo'), { frontier: doc(points) });
    assert.deepEqual([got.model, got.effort, got.q], ['claude-opus-5-5', 'medium', 0.81]);
  }
});

test('a candidate with under half the benchmark weight is not scored, and a costless one ranks after priced ones', () => {
  const pairs = [
    { model: 'a', points: new Map([['x', point({ score: 90, cost_per_task_usd: null })], ['y', point({ score: 90, cost_per_task_usd: null })]]) },
    { model: 'b', points: new Map([['x', point({ score: 90 })], ['y', point({ score: 90 })]]) },
    { model: 'c', points: new Map([['y', point({ score: 90 })]]) },
  ];
  const scored = scorePairs(pairs, { x: 2, y: 1 });
  assert.deepEqual(scored.map((p) => [p.model, p.c]), [['a', Infinity], ['b', 1]]);
  assert.equal(paretoFront(scored).length, 2);
});

test('lint fails a bad point', () => {
  for (const bad of [{ vendor_sourced: undefined }, { vendor_sourced: 'yes' }, { cost_per_task_usd: -1 }, { effort_source: 'guess' }, { benchmark: 'nope' }, { score: '50' }, { benchmark: ['terminal-bench-4.1'] }, { extra: 1 }]) {
    const p = point(bad);
    for (const [k, v] of Object.entries(p)) if (v === undefined) delete p[k];
    assert.equal(lintFrontier(doc([p]), { table: TABLE, data: MODELS }).gaps.length, 1, JSON.stringify(bad));
  }
});

test('lint fails a weight or q_floor that is not a number', () => {
  for (const bad of [{ benchmarks: { 'terminal-bench-4.1': '1' } }, { q_floor: '0.97' }]) {
    const table = { rows: [{ ...H12, frontier: { ...H12.frontier, ...bad } }] };
    assert.equal(lintFrontier(SEED, { table, data: MODELS }).gaps.length, 1, JSON.stringify(bad));
  }
});

test('a point scoped to kinds scores only asks of those kinds', () => {
  const frontier = doc(SEED.points.map((p) => (p.model === 'gpt-6.3-astra' && p.kinds === undefined ? { ...p, kinds: ['ui-implement'] } : p)));
  assert.notEqual(pick(H12, snapshot('himmel-code'), { frontier }).model, 'gpt-6.3-astra');
  assert.equal(pick(H12, snapshot('himmel-code'), { frontier, kind: 'ui-implement' }).model, 'gpt-6.3-astra');
});

test('an independent point scoped to other kinds does not hide the vendor point', () => {
  const benchmarks = ['terminal-bench-4.1', 'frontiercode-aa-2.0'];
  const frontier = doc(benchmarks.flatMap((benchmark) => [point({ benchmark }), point({ benchmark, vendor_sourced: false, kinds: ['ui-implement'] })]));
  assert.equal(pick(H12, snapshot('himmel-code'), { frontier }).model, 'gpt-6.3-astra');
});

test('an ask naming the native lane gets no pick from another lane', () => {
  const got = pick(H12, snapshot('himmel-code'), { ask: { named_lane: 'native' } });
  assert.equal(got.lane, 'fable');
});

const dir = makeTmpDir('route-frontier-');
const bin = join(dir, 'bin');
mkdirSync(bin);
writeFileSync(join(dir, 'status.txt'), STATUS);
for (const [name, body] of [['bun', `cat '${join(dir, 'status.txt')}'`], ['codex', 'exit 0']]) {
  writeFileSync(join(bin, name), `#!/bin/sh\n${body}\n`);
  chmodSync(join(bin, name), 0o755);
}
let counter = 0;
function cli(args, env = {}) {
  const ledger = join(dir, `ledger-${counter += 1}.jsonl`);
  const r = spawnSync(process.execPath, [ROUTE, ...args], {
    encoding: 'utf8', cwd: REPO, timeout: 60000,
    env: { ...process.env, PATH: `${bin}${delimiter}${process.env.PATH}`, HIMMEL_ROUTE_LEDGER: ledger, HIMMEL_PROVIDER_HEALTH: join(dir, 'no-health.json'), HIMMEL_MODELS_OVERLAY: '', ...env },
  });
  const rows = existsSync(ledger) ? readFileSync(ledger, 'utf8').split('\n').filter(Boolean).map((l) => JSON.parse(l)) : [];
  return { ...r, rows };
}
const overlay = (name, points) => {
  const path = join(dir, name);
  writeFileSync(path, JSON.stringify({ version: 1, frontier: { points } }));
  return { HIMMEL_MODELS_OVERLAY: path };
};
const ASK = ['ask', '--kind', 'implement', '--class', 'himmel-code', '--record'];

test('ask keeps the table route and records the shadow pick on the answer and the row', () => {
  const r = cli(ASK);
  assert.equal(r.status, 0, r.stderr);
  const answer = JSON.parse(r.stdout);
  assert.equal(answer.alias, 'sonnet');
  assert.equal(answer.frontier_pick.model, 'gpt-6.3-astra');
  assert.equal(answer.frontier_version, SEED.updated);
  assert.deepEqual([r.rows[0].event, r.rows[0].model, r.rows[0].frontier_pick, r.rows[0].frontier_version], ['ask', 'claude-sonnet-5-6', answer.frontier_pick, SEED.updated]);
});

test('ask with no lane read carries no frontier field, and a lane read with no candidate carries a null pick', () => {
  const unread = cli([...ASK, '--no-lanes']);
  assert.ok(!unread.stdout.includes('frontier_'));
  assert.ok(!JSON.stringify(unread.rows).includes('frontier_'));
  const unscored = JSON.parse(cli(['ask', '--kind', 'extract', '--class', 'himmel-code']).stdout);
  assert.equal(unscored.frontier_pick, null);
  assert.equal(unscored.frontier_version, SEED.updated);
});

test('verify records the frontier version without making a shadow pick', () => {
  for (const [event, model, ...extra] of [['ask', 'sonnet'], ['deviation', 'fable', '--reason=the patch crosses several provider boundaries']]) {
    const r = cli(['verify', '--helper', '--route-line', 'ROUTE: implement', '--model', model, '--effort', 'medium', ...extra]);
    assert.equal(r.status, 0, r.stdout + r.stderr);
    assert.ok(!r.stdout.includes('frontier_pick'));
    assert.equal(r.rows.length, 1);
    assert.equal(r.rows[0].event, event);
    assert.equal(r.rows[0].frontier_version, SEED.updated);
    assert.ok(!('frontier_pick' in r.rows[0]));
  }
});

test('frontier --lint passes the seed and flags an orphan id without failing', () => {
  const clean = cli(['frontier', '--lint']);
  assert.equal(clean.status, 0, clean.stderr);
  const r = cli(['frontier', '--lint'], overlay('orphan.json', [point({ model: 'gpt-9-nobody' })]));
  assert.equal(r.status, 0, r.stderr);
  assert.match(r.stdout, /orphan model id gpt-9-nobody/);
});

test('frontier --lint lists a shadowed vendor point', () => {
  const r = cli(['frontier', '--lint'], overlay('shadow.json', [point(), point({ vendor_sourced: false })]));
  assert.equal(r.status, 0, r.stderr);
  assert.match(r.stdout, /shadowed: gpt-6\.3-astra medium on terminal-bench-4\.1/);
});

test('an overlay point replaces the shipped one on the same key and changes the pick', () => {
  const low = ['terminal-bench-4.1', 'frontiercode-aa-2.0', 'vals-code-migration-1.1'].map((benchmark) => point({ benchmark, score: 1 }));
  const env = overlay('override.json', low);
  const merged = loadFrontier({ overlayPath: env.HIMMEL_MODELS_OVERLAY }).frontier.points;
  assert.equal(merged.length, SEED.points.length);
  assert.notEqual(JSON.parse(cli(ASK, env).stdout).frontier_pick.model, 'gpt-6.3-astra');
});

test('an overlay with a negative cost or no vendor_sourced is ignored with a warning and fails lint', () => {
  const unlabelled = point();
  delete unlabelled.vendor_sourced;
  for (const [name, bad] of [['negative.json', point({ cost_per_task_usd: -1 })], ['unlabelled.json', unlabelled]]) {
    const env = overlay(name, [bad]);
    const asked = cli(ASK, env);
    assert.match(asked.stderr, /overlay ignored/);
    assert.equal(JSON.parse(asked.stdout).frontier_pick.model, 'gpt-6.3-astra');
    const linted = cli(['frontier', '--lint'], env);
    assert.equal(linted.status, 1, linted.stdout);
    assert.match(linted.stderr, /overlay ignored/);
  }
});
