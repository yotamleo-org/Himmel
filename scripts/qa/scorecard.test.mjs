import assert from 'node:assert/strict';
import { spawn, spawnSync } from 'node:child_process';
import { readFileSync, statSync, writeFileSync, writeSync } from 'node:fs';
import { join } from 'node:path';
import { test } from 'node:test';
import { loadBenchmark } from './qa-benchmark.mjs';
import { bundle, put, scratch } from './qa-fixtures.mjs';
import { HERE } from './qa-lib.mjs';
import { append, costRow, readLedger, rulingRow, runRow } from './qa-ledger.mjs';
import { percentile, score, wilson } from './qa-scorecard.mjs';
import { select } from './qa-select.mjs';

const EMPTY = { cases: [], external_costs: [] };
let n = 0;
const run = (over = {}, by = 'checker-1') => runRow(bundle({ run_id: `run-${++n}`, ...over }), null, by);
const rule = (root, disposition, over = {}) => ({ kind: 'qa-ruling', root, disposition, of: null, by: 'chief-1', caught_by: 'none', note: 'read the bundle', ...over });
const at = (pr) => ({ pr, timing: { started: new Date(Date.UTC(2026, 11, 1, 0, pr)).toISOString(), ended: '2026-12-23T10:05:00Z', wall_s: pr } });
const clear = (pr) => run({ ...at(pr), verdict: 'CLEAR-BOUNDED', bounds: 'one screen', root: undefined });

test('precision counts root causes once and counts an unruled alert against it', () => {
  const rows = [run({ root: 'a' }), run({ root: 'a', pr: 8 }), run({ root: 'b' }), run({ root: 'c' }), run({ root: 'd' }), rule('a', 'confirmed'), rule('b', 'false'), rule('d', 'duplicate', { of: 'a' })];
  const { live } = score(rows, EMPTY);
  assert.deepEqual([live.alert_roots, live.confirmed, live.false, live.pending], [3, ['a'], ['b'], ['c']]);
  assert.equal(live.precision.value, 1 / 3);
});

test('zero denominators are not a score', () => {
  const s = score([], EMPTY);
  assert.deepEqual([s.live.precision.value, s.live.latency_s.p50, s.cost.checks.usd.per_confirmed, s.benchmark.all.recall.value, s.advice], [null, null, null, null, 'INSUFFICIENT']);
});

test('MODEL-ONLY and INCONCLUSIVE get no credit even when a ruling says confirmed', () => {
  const model = { id: 'thing', witness: 'OneOwner breaks', replay: 'refuted' };
  const rows = [run({ verdict: 'MODEL-ONLY', root: 'm', model }), run({ verdict: 'INCONCLUSIVE', infra: 'tlc-timeout', root: 'i' }), rule('m', 'confirmed'), rule('i', 'confirmed')];
  const s = score(rows, EMPTY);
  assert.deepEqual([s.live.confirmed, s.live.alert_roots, s.zero_credit.model_only.length, s.zero_credit.inconclusive.length, s.flags.length], [[], 0, 1, 1, 2]);
  assert.throws(() => rulingRow({ root: 'm', disposition: 'confirmed', by: 'chief-1', note: 'read the bundle' }, rows), /only a CONFIRMED run/);
});

test('a checker cannot rule on its own finding and a repeated run does not count twice', () => {
  const a = run({ root: 'a' });
  assert.throws(() => rulingRow({ root: 'a', disposition: 'confirmed', by: 'checker-1', note: 'I am right here' }, [a]), /own finding/);
  const s = score([a, a, rule('a', 'confirmed', { by: 'checker-1' })], EMPTY);
  assert.deepEqual([s.live.runs, s.live.confirmed, s.flags.length], [1, [], 2]);
});

test('the breaker trips on two false root causes inside 20 pull requests and not on one or on 21 apart', () => {
  const between = Array.from({ length: 30 }, (_, i) => clear(i + 1));
  const alert = (pr, root) => run({ ...at(pr), root });
  const two = (x, y) => score([...between, alert(x, 'a'), alert(y, 'b'), rule('a', 'false'), rule('b', 'false')], EMPTY);
  assert.equal(two(1, 20).advice, 'TRIPPED');
  assert.equal(two(1, 21).breaker.tripped, false);
  assert.equal(score([...between, alert(1, 'a'), alert(25, 'a'), alert(26, 'b'), rule('a', 'false'), rule('b', 'false')], EMPTY).advice, 'TRIPPED');
  assert.equal(score([...between, alert(1, 'a'), alert(5, 'a'), rule('a', 'false')], EMPTY).breaker.tripped, false);
});

test('a finished NOT-REPRODUCED run is conclusive and earns no credit', () => {
  const rows = [clear(1), { ...clear(2), verdict: 'NOT-REPRODUCED' }];
  const { live } = score(rows, EMPTY);
  assert.deepEqual([live.conclusive.n, live.conclusive.of, live.alert_roots, live.confirmed], [2, 2, 0, []]);
});

test('one leak or isolation breach trips the breaker, in a benchmark run too', () => {
  assert.equal(score([run({ leak: true })], EMPTY).advice, 'TRIPPED');
  assert.equal(score([run({ isolation_breach: true, phase: 'benchmark', case_id: 'x' })], EMPTY).advice, 'TRIPPED');
});

test('KEEP needs 20 pull requests and 3 confirmed root causes', () => {
  const rows = [...Array.from({ length: 20 }, (_, i) => clear(i + 1)), ...['a', 'b', 'c'].flatMap((root) => [run({ pr: 1, root }), rule(root, 'confirmed')])];
  assert.equal(score(rows, EMPTY).advice, 'KEEP');
  assert.equal(score(rows.slice(0, -1), EMPTY).advice, 'INSUFFICIENT');
});

test('benchmark recall counts a case not run as a miss and credits only the right head and root', () => {
  const m = loadBenchmark();
  const c = m.cases.find((x) => x.id === 'page-ci-state');
  const lock = m.cases.find((x) => x.id === 'queue-lock-release-race');
  const clean = m.cases.find((x) => x.kind === 'clean');
  const b = (kase, over) => run({ phase: 'benchmark', pr: null, case_id: kase.id, head: kase.defect?.commit ?? kase.head, root: kase.root ?? 'noise', ...over });
  const s = score([b(c), b(lock), b(m.cases[1], { head: 'c'.repeat(40) }), b(m.cases[2], { root: 'something-else' }), b(clean)], m).benchmark;
  const bugs = m.cases.filter((x) => x.kind === 'bug' && x.status !== 'quarantined');
  assert.deepEqual([s.all.recall.n, s.all.recall.of, s.all.not_run], [2, bugs.length, bugs.length - 3]);
  assert.equal(s.all.incremental_recall.n, 1);
  assert.deepEqual([s.out_of_sample.recall.n, s.wrong_head.length, s.false_positive_rate.value, s.quarantined], [1, 1, 1, 1]);
});

test('percentiles use the nearest rank and intervals stay inside 0 and 1', () => {
  const v = Array.from({ length: 20 }, (_, i) => i + 1);
  assert.deepEqual([percentile(v, 0.5), percentile(v, 0.95), percentile([7], 0.95)], [10, 19, 7]);
  assert.deepEqual(wilson(4, 8).map((x) => Number(x.toFixed(3))), [0.215, 0.785]);
  assert.deepEqual([wilson(0, 0), wilson(0, 5)[0], wilson(5, 5)[1]], [null, 0, 1]);
});

test('cost per confirmed bug covers checks and logged waves, and says when a number is missing', () => {
  const manifest = { cases: [], external_costs: [{ label: 'wave-7', usd: null, tokens: null, vm_hours: 2, roots: ['x', 'y'] }] };
  const rows = [run({ root: 'a', cost: { usd: 3, tokens: 900, vm_hours: 0.5 } }), run({ root: 'b', cost: { usd: null, tokens: 100, vm_hours: 0 } }), rule('a', 'confirmed'), rule('b', 'false')];
  const before = score(rows, manifest).cost;
  assert.deepEqual([before.checks.usd, before.checks.tokens.per_confirmed], [{ total: 3, per_confirmed: 3, missing: 1, complete: false }, 1000]);
  assert.deepEqual([before.outside.vm_hours.per_confirmed, before.outside.usd.per_confirmed], [1, null]);
  const logged = costRow({ label: 'wave-7', source: 'the usage ledger', usd: '10', tokens: '5000', 'vm-hours': '2', root: ['x', 'y'] });
  assert.deepEqual(score([...rows, logged], manifest).cost.outside.usd, { total: 10, per_confirmed: 5, missing: 0, complete: true });
  assert.throws(() => costRow({ label: 'w', source: 's', usd: '-1' }), /0 or more/);
});

test('the ledger only appends, is private, and refuses private text and a bad bundle', (t) => {
  const dir = scratch(t);
  const ledger = join(dir, 'ledger.jsonl');
  append(ledger, run(), { identity: [] });
  const first = readFileSync(ledger, 'utf8');
  append(ledger, run(), { identity: [] });
  assert.ok(readFileSync(ledger, 'utf8').startsWith(first));
  assert.equal(statSync(ledger).mode & 0o777, 0o600);
  assert.deepEqual(Object.keys(readLedger(ledger)[0]).slice(0, 5), ['v', 'ts', 'host', 'source', 'kind']);
  assert.throws(() => append(ledger, rule('a', 'false', { note: ['someone', 'example.org'].join('@') }), { identity: [] }), /private text \(email\)/);
  assert.throws(() => runRow(bundle({ artifacts: [] }), dir, 'checker-1'), /prose is not evidence/);
  assert.equal(readLedger(ledger).length, 2);
});

test('the commands record a run, a ruling and a cost and print the score', (t) => {
  const dir = scratch(t);
  put(dir, 'page.txt', 'page');
  writeFileSync(join(dir, 'bundle.json'), JSON.stringify(bundle()));
  const ledger = join(dir, 'l.jsonl');
  const cli = (name, ...args) => spawnSync(process.execPath, [join(HERE, name), ...args], { encoding: 'utf8' });
  const add = ['run', '--ledger', ledger, '--bundle', join(dir, 'bundle.json'), '--by', 'checker-1'];
  assert.equal(cli('qa-ledger.mjs', ...add).status, 0);
  assert.match(cli('qa-ledger.mjs', ...add).stderr, /already recorded/);
  assert.equal(cli('qa-ledger.mjs', 'ruling', '--ledger', ledger, '--root', 'wrong-count', '--disposition', 'confirmed', '--caught-by', 'none', '--by', 'chief-1', '--note', 'reran it, same result').status, 0);
  assert.equal(cli('qa-ledger.mjs', 'cost', '--ledger', ledger, '--label', 'status-page-audit', '--tokens', '10', '--source', 'usage ledger').status, 0);
  const s = cli('qa-scorecard.mjs', '--ledger', ledger, '--json');
  assert.equal(s.status, 0, s.stderr);
  assert.deepEqual(JSON.parse(s.stdout).live.unique, ['wrong-count']);
  assert.match(cli('qa-scorecard.mjs', '--ledger', ledger).stdout, /^advice +INSUFFICIENT/);
});

test('the frozen benchmark loads and says truly which cases the selector reaches', () => {
  const m = loadBenchmark();
  for (const c of m.cases.filter((x) => x.kind === 'bug')) assert.equal(select(c.surface).levels.includes(c.level) ? 'hit' : 'miss', c.selector, c.id);
  assert.ok(m.cases.filter((c) => c.kind === 'clean').length >= 8);
});

test('a clean case that gave no answer is not counted as quiet', () => {
  const m = loadBenchmark();
  const [a, b] = m.cases.filter((x) => x.kind === 'clean');
  const on = (c, over) => run({ phase: 'benchmark', pr: null, case_id: c.id, head: c.head, ...over });
  const s = score([on(a, { root: 'noise' }), on(b, { verdict: 'INCONCLUSIVE', infra: 'blocked', root: undefined })], m).benchmark;
  assert.deepEqual([s.false_positive_rate.n, s.false_positive_rate.of], [1, 1]);
});

test('logging one missing cost keeps the costs and roots already known', () => {
  const manifest = { cases: [], external_costs: [{ label: 'wave-7', usd: null, tokens: null, vm_hours: 2, roots: ['x', 'y'] }] };
  const { outside } = score([costRow({ label: 'wave-7', source: 'usage ledger', tokens: '5000' })], manifest).cost;
  assert.deepEqual([outside.tokens.per_confirmed, outside.vm_hours.per_confirmed], [2500, 1]);
});

test('duplicate rulings cannot form a circle', () => {
  const rows = ['a', 'b', 'c'].map((root) => run({ root }));
  const dup = (root, of) => ({ root, of, disposition: 'duplicate', by: 'chief-1', note: 'the same cause' });
  rows.push(rulingRow(dup('a', 'b'), rows));
  rows.push(rulingRow(dup('b', 'c'), rows));
  assert.throws(() => rulingRow(dup('c', 'a'), rows), /already a duplicate/);
  assert.equal(rulingRow(dup('a', 'c'), rows).of, 'c');
});

test('of several writers at once only one records a label, and no lock is left', async (t) => {
  const ledger = join(scratch(t), 'l.jsonl');
  const one = () => new Promise((done) => spawn(process.execPath, [join(HERE, 'qa-ledger.mjs'), 'cost', '--ledger', ledger, '--label', 'wave', '--tokens', '1', '--source', 'usage ledger']).once('exit', done));
  const exits = await Promise.all(Array.from({ length: 6 }, one));
  assert.deepEqual([exits.filter((x) => x === 0).length, readLedger(ledger).length], [1, 1]);
  assert.throws(() => statSync(`${ledger}.lock`), /ENOENT/);
});

test('a row cut short by a full disk is taken back out', (t) => {
  const ledger = join(scratch(t), 'l.jsonl');
  append(ledger, run(), { identity: [] });
  const before = readFileSync(ledger, 'utf8');
  const half = (fd, line) => writeSync(fd, line.slice(0, 20));
  assert.throws(() => append(ledger, run(), { identity: [], write: half }), /row was not written/);
  assert.equal(readFileSync(ledger, 'utf8'), before);
});

test('a writer told to stop finishes its row and leaves no lock', async (t) => {
  const file = join(scratch(t), 'l.jsonl');
  const code = `import { append, locked } from ${JSON.stringify(join(HERE, 'qa-ledger.mjs'))}; locked(${JSON.stringify(file)}, () => { process.stdout.write('held'); Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 500); append(${JSON.stringify(file)}, { kind: 'qa-cost', label: 'wave' }, { identity: [] }); });`;
  const child = spawn(process.execPath, ['--input-type=module', '-e', code], { stdio: ['ignore', 'pipe', 'inherit'] });
  child.stdout.once('data', () => child.kill('SIGTERM'));
  await new Promise((done) => child.once('exit', done));
  assert.throws(() => statSync(`${file}.lock`), /ENOENT/);
  assert.equal(readLedger(file)[0].label, 'wave');
});

test('a ledger whose last row has no line end is refused before anything is added', (t) => {
  const ledger = put(scratch(t), 'l.jsonl', '{"v":1,"kind":"qa-cost","label":"a"}');
  assert.throws(() => readLedger(ledger), /last ledger line is cut short/);
  const r = spawnSync(process.execPath, [join(HERE, 'qa-ledger.mjs'), 'cost', '--ledger', ledger, '--label', 'b', '--source', 'x', '--usd', '1'], { encoding: 'utf8' });
  assert.equal(r.status, 2);
  assert.match(r.stderr, /cut short/);
  assert.equal(readFileSync(ledger, 'utf8'), '{"v":1,"kind":"qa-cost","label":"a"}');
});
