// scripts/lanes/tests/effort-route.test.mjs
import './lib/hermetic-config.mjs';
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readdirSync, readFileSync, writeFileSync } from 'node:fs';
import { spawnSync } from 'node:child_process';
import { join, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';
import { makeTmpDir } from '../../lib/test-tmpdir.mjs';
import * as effortRoute from '../effort-route.mjs';
import { buildFanoutPlan } from '../fanout-plan.mjs';

const { recommend, describe } = effortRoute;
const HERE = dirname(fileURLToPath(import.meta.url));
const REPO = join(HERE, '..', '..', '..');
const FIX = JSON.parse(readFileSync(join(HERE, 'fixtures/effort-routing/records.json'), 'utf8'));
const ASSESS = join(REPO, 'marketplace', 'plugins', 'himmel-ops', 'skills', 'effort-assess', 'effort_assess.py');
const LIVE = [{ id: 'sonnet', label: 'Sonnet', class: 'claude-tier' }, { id: 'opus', label: 'Opus', class: 'claude-tier' }, { id: 'haiku', label: 'Haiku', class: 'claude-tier' }];

function assess(low, high, extra = []) {
  const r = spawnSync('python3', ['-I', ASSESS, 'ticket', '--low', low, '--high', high, '--g1', 'no', '--deps', 'none', '--scope-file', 'scripts/lanes/route.mjs', '--red', 'node --test fails', '--goal', 'one rule table', '--alternative', 'keep the spread', ...extra], { encoding: 'utf8', cwd: REPO });
  return JSON.parse(r.stdout);
}

test('real estimate records route: an XS to S ticket to medium, an M to L ticket to high with review, a refused ticket to plan first', () => {
  const small = recommend(assess('XS', 'S'));
  assert.deepEqual([small.action, small.effort, small.review, small.rule], ['implement', 'medium', false, 'W1']);
  const large = recommend(assess('M', 'L'));
  assert.deepEqual([large.action, large.effort, large.review, large.rule], ['implement', 'high', true, 'W3']);
  const refused = assess('XS', 'XL');
  assert.equal(refused.dod.passed, false);
  const plan = recommend(refused);
  assert.deepEqual([plan.action, plan.effort, plan.review, plan.rule], ['plan-first', null, false, 'P1']);
  assert.equal(plan.suggest_tier_design, true);
});

test('a mid-size record routes to medium with no review, and a guard goal adds the review at high', () => {
  const mid = recommend(assess('S', 'M'));
  assert.deepEqual([mid.effort, mid.review, mid.rule], ['medium', false, 'W2']);
  const guard = recommend(assess('XS', 'S', ['--g1', 'yes']));
  assert.deepEqual([guard.effort, guard.review, guard.rule], ['high', true, 'W3']);
});

test('the recommendation never carries a tier', () => {
  for (const { record } of Object.values(FIX)) {
    const r = recommend(record);
    for (const k of ['tier', 'model', 'lane']) assert.ok(!(k in r), `unexpected key ${k}`);
  }
});

test('plan-first may suggest design; an implement result never does', () => {
  assert.equal(recommend(FIX.too_uncertain.record).suggest_tier_design, true);
  assert.equal(recommend(FIX.small_sure.record).suggest_tier_design, false);
});

test('a G1 record takes high effort plus review', () => {
  const r = recommend(FIX.g1_guard.record);
  assert.deepEqual([r.action, r.effort, r.review], ['implement', 'high', true]);
});

test('a refused DoD record is plan-first', () => {
  assert.equal(recommend({ ...FIX.small_sure.record, dod: { passed: false, failed: ['red'] } }).action, 'plan-first');
});

test('negative sigma or mean is an unusable record, never an implement recommendation', () => {
  for (const bad of [{ sigma: -0.5 }, { mean_seq: -1 }]) {
    assert.equal(recommend({ ...FIX.small_sure.record, ...bad }).action, 'plan-first');
  }
  assert.equal(recommend(null).action, 'plan-first');
});

test('a record with no or non-boolean dod.passed is a validation error, never implement', () => {
  const { dod, ...noDod } = FIX.small_sure.record;
  for (const bad of [noDod, { ...noDod, dod: {} }, { ...noDod, dod: { passed: 'yes' } }, { ...noDod, dod: { passed: 1 } }]) {
    const r = recommend(bad);
    assert.equal(r.action, 'plan-first');
    assert.match(r.reason, /dod/);
  }
});

test('dod.passed false with a non-array dod.failed does not throw', () => {
  for (const failed of ['red', 7, {}, null, undefined]) {
    assert.equal(recommend({ ...FIX.small_sure.record, dod: { passed: false, failed } }).action, 'plan-first');
  }
});

test('describe keeps its text form', () => {
  assert.match(describe(recommend(FIX.g1_guard.record)), /^WORKER_SESSION_EFFORT=high \+ independent review before GO \(/);
  assert.match(describe(recommend(FIX.too_uncertain.record)), /^plan-first or split, no implementation worker \(/);
});

test('the threshold file and its loader are gone', () => {
  assert.deepEqual(readdirSync(join(REPO, 'scripts', 'lanes')).filter((n) => n.startsWith('effort-routing')), []);
  assert.equal('loadConfig' in effortRoute, false);
});

test('the command prints the router answer with the advisory line, and exits 2 on a record it cannot read', () => {
  const dir = makeTmpDir('effort-route-');
  const good = join(dir, 'record.json');
  writeFileSync(good, JSON.stringify(FIX.g1_guard.record));
  const ok = spawnSync(process.execPath, [join(HERE, '..', 'effort-route.mjs'), good], { encoding: 'utf8' });
  assert.equal(ok.status, 0, ok.stderr);
  assert.match(JSON.parse(ok.stdout).advisory, /WORKER_SESSION_EFFORT=high \+ independent review before GO/);
  const bad = join(dir, 'bad.json');
  writeFileSync(bad, '{not json');
  const refused = spawnSync(process.execPath, [join(HERE, '..', 'effort-route.mjs'), bad], { encoding: 'utf8' });
  assert.equal(refused.status, 2);
  assert.match(refused.stderr, /^effort-route: /);
});

test('fanout: plan-first estimate refuses an implementation item', () => {
  const { plan, errors } = buildFanoutPlan([{ id: 'X', type: 'implementation', estimate: FIX.too_uncertain.record }], LIVE);
  assert.deepEqual(plan, []);
  assert.match(errors[0], /plan-first/);
});

test('fanout: an implement estimate adds advisory fields and leaves item.effort alone', () => {
  const { plan, errors } = buildFanoutPlan([{ id: 'X', type: 'implementation', effort: 'low', estimate: FIX.g1_guard.record }], LIVE);
  assert.deepEqual(errors, []);
  assert.equal(plan[0].effort, 'low');
  assert.equal(plan[0].recommended_effort, 'high');
  assert.equal(plan[0].review, true);
  assert.ok(plan[0].advisory);
});

test('fanout: items without an estimate carry the router rule and nothing else new', () => {
  const { plan, errors } = buildFanoutPlan([{ id: 'X', type: 'implementation' }], LIVE);
  assert.deepEqual(errors, []);
  assert.deepEqual(Object.keys(plan[0]).sort(), ['destructive', 'effort', 'id', 'label', 'lane', 'model', 'rule', 'type', 'why']);
});

test('fanout: a plan-first estimate does not refuse non-implementation items, and still surfaces the advisory', () => {
  const { plan, errors } = buildFanoutPlan([{ id: 'R', type: 'reasoning', estimate: FIX.too_uncertain.record }], LIVE);
  assert.deepEqual(errors, []);
  assert.match(plan[0].advisory, /plan-first/);
  assert.equal(plan[0].recommended_effort, null);
});

test('recommend reads the table it is given, not only the default one', () => {
  const table = JSON.parse(readFileSync(join(HERE, '..', 'routing-table.json'), 'utf8'));
  table.rows.find((r) => r.id === 'W2').proposed.effort = 'low';
  assert.equal(recommend({ ...FIX.small_sure.record }, table).effort, 'low');
  assert.equal(recommend({ ...FIX.small_sure.record }).effort, 'medium');
});

test('the removed --config option is refused, not silently ignored', () => {
  const dir = makeTmpDir('effort-route-config-');
  const record = join(dir, 'record.json');
  writeFileSync(record, JSON.stringify(FIX.g1_guard.record));
  const r = spawnSync(process.execPath, [join(HERE, '..', 'effort-route.mjs'), record, '--config', 'old.json'], { encoding: 'utf8' });
  assert.equal(r.status, 2);
  assert.match(r.stderr, /--config/);
});

test('a record that cannot be read reports the plan-first rule id of the table it was given', () => {
  const table = JSON.parse(readFileSync(join(HERE, '..', 'routing-table.json'), 'utf8'));
  table.rows.find((r) => r.id === 'P1').id = 'P9';
  assert.equal(recommend(null, table).rule, 'P9');
  assert.equal(recommend(null).rule, 'P1');
});

test('a record that cannot be read goes through the build decision, not the first plan-first row of any kind', () => {
  const table = JSON.parse(readFileSync(join(HERE, '..', 'routing-table.json'), 'utf8'));
  table.rows.unshift({ id: 'PX', kinds: ['audit'], family: 'helper', when: { refused: true }, refusal: 'plan-first', why: 'x', today: {}, proposed: {}, pending: {}, ruling: {} });
  for (const bad of [null, 'text', 7, [], false, 0, '']) assert.equal(recommend(bad, table).rule, 'P1', JSON.stringify(bad));
});
