// scripts/lanes/tests/fanout-plan.test.mjs
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { buildFanoutPlan } from '../fanout-plan.mjs';

const REG = JSON.parse(readFileSync(new URL('../lanes.json', import.meta.url), 'utf8'));
const CLAUDEX = REG.lanes.find((l) => l.id === 'claudex');

const LIVE = [
  { id: 'haiku', label: 'Haiku', class: 'claude-tier' },
  { id: 'sonnet', label: 'Sonnet 5', class: 'claude-tier' },
  { id: 'opus', label: 'Opus 4.8', class: 'claude-tier' },
  { id: 'fable', label: 'Fable 5', class: 'claude-tier' },
  { id: CLAUDEX.id, label: CLAUDEX.label, class: CLAUDEX.class, ...(CLAUDEX.dormant ? { dormant: CLAUDEX.dormant } : {}) },
  { id: 'hermes-oneshot', label: 'hermes one-shot', class: 'impl', dormant: { reason: 'impl routes to native Claude subagents only (operator ruling 2026-08-19, HIMMEL-1967); opt in per-dispatch', optInEnv: 'HERMES_ONESHOT_LANE_OK' } },
  { id: 'hermes-critics', label: 'hermes critics', class: 'critic' },
  { id: 'hypothetical-impl', label: 'hypothetical impl lane', class: 'impl' },
];

const WHY = 'tier-line:design: a destructive cleanup is a judgement call';

test('happy path — one item per type resolves to the invariant tier with an explicit model', () => {
  const items = [
    { id: 'A', type: 'judgement', authority: WHY },
    { id: 'B', type: 'reasoning' },
    { id: 'C', type: 'research' },
    { id: 'D', type: 'bulk' },
    { id: 'E', type: 'implementation' },
  ];
  const { plan, errors } = buildFanoutPlan(items, LIVE);
  assert.deepEqual(errors, []);
  assert.deepEqual(plan.map((p) => p.lane), ['fable', 'opus', 'sonnet', 'haiku', 'sonnet']);
  for (const p of plan) {
    assert.ok(p.model, `${p.id} must name an explicit model`);
    assert.equal(p.model, p.lane, `${p.id}: model must equal the dispatchable lane id, not the label`);
    assert.ok(p.label, `${p.id} must also carry a human-readable label`);
  }
});

test('destructive item routed below judgement is REFUSED, not downgraded', () => {
  const { plan, errors } = buildFanoutPlan(
    [{ id: 'cleanup', type: 'implementation', destructive: true }],
    LIVE,
  );
  assert.deepEqual(plan, []);
  assert.match(errors[0], /REFUSED/);
  assert.match(errors[0], /judgement/);
});

test('destructive + judgement is allowed (the correct route)', () => {
  const { plan, errors } = buildFanoutPlan([{ id: 'cleanup', type: 'judgement', destructive: true, authority: WHY }], LIVE);
  assert.deepEqual(errors, []);
  assert.equal(plan[0].lane, 'fable');
});

test('a judgement item with no authority the router can open is refused, not sent to Fable', () => {
  const none = buildFanoutPlan([{ id: 'cleanup', type: 'judgement', destructive: true }], LIVE);
  assert.deepEqual(none.plan, []);
  assert.match(none.errors[0], /no-authority/);
  const word = buildFanoutPlan([{ id: 'cleanup', type: 'judgement', authority: 'tier-line:because: i said so' }], LIVE);
  assert.deepEqual(word.plan, []);
});

test('the fan-out plan names the router rule per item', () => {
  const items = [
    { id: 'A', type: 'judgement', authority: WHY },
    { id: 'B', type: 'reasoning' },
    { id: 'C', type: 'research' },
    { id: 'D', type: 'bulk' },
    { id: 'E', type: 'implementation' },
    { id: 'F', type: 'implementation', mechanical: true },
  ];
  const { plan, errors } = buildFanoutPlan(items, LIVE);
  assert.deepEqual(errors, []);
  assert.deepEqual(plan.map((p) => p.rule), ['H9', 'H5', 'H3', 'H1', 'W2', 'H2']);
  assert.deepEqual(plan.map((p) => p.effort), ['high', 'high', 'medium', 'medium', 'high', 'medium'], 'an item with no effort takes the router effort');
  assert.equal(buildFanoutPlan([{ id: 'G', type: 'research', effort: 'low' }], LIVE).plan[0].effort, 'low', 'a stated effort is kept');
});

test('unknown type is refused, not silently inherited', () => {
  const { plan, errors } = buildFanoutPlan([{ id: 'x' }], LIVE);
  assert.deepEqual(plan, []);
  assert.match(errors[0], /unknown or missing type/);
});

test('lane not in the live roster is refused (never a hardcoded lane list)', () => {
  const { plan, errors } = buildFanoutPlan(
    [{ id: 'x', type: 'implementation', lane: 'codex-exec' }],
    LIVE,
  );
  assert.deepEqual(plan, []);
  assert.match(errors[0], /not in the LIVE roster/);
});

test('implementation lane must be class "claude-tier", not e.g. a critic lane', () => {
  const { plan, errors } = buildFanoutPlan(
    [{ id: 'x', type: 'implementation', lane: 'hermes-critics' }],
    LIVE,
  );
  assert.deepEqual(plan, []);
  assert.match(errors[0], /only routes to claude-tier lanes/);
});

test('an impl-class lane is refused for implementation work even when NOT dormant', () => {
  const { plan, errors } = buildFanoutPlan(
    [{ id: 'x', type: 'implementation', lane: 'hypothetical-impl' }],
    LIVE,
  );
  assert.deepEqual(plan, []);
  assert.match(errors[0], /only routes to claude-tier lanes/);
});

test('a dormant lane is refused even though it is present in the live roster', () => {
  const { plan, errors } = buildFanoutPlan(
    [{ id: 'x', type: 'implementation', lane: 'hermes-oneshot' }],
    LIVE,
  );
  assert.deepEqual(plan, []);
  assert.match(errors[0], /is dormant/);
});

test('the live claudex lane is refused as an impl-class lane, not as a dormant one', () => {
  const { plan, errors } = buildFanoutPlan(
    [{ id: 'x', type: 'implementation', lane: 'claudex' }],
    LIVE,
  );
  assert.deepEqual(plan, []);
  assert.match(errors[0], /only routes to claude-tier lanes/);
});

test('bulk item requesting further spawning is refused — Haiku does not spawn', () => {
  const { plan, errors } = buildFanoutPlan([{ id: 'x', type: 'bulk', spawnsChildren: true }], LIVE);
  assert.deepEqual(plan, []);
  assert.match(errors[0], /does NOT spawn/);
});

test('implementation item marked mechanical defaults to Haiku; unmarked stays Sonnet', () => {
  const { plan, errors } = buildFanoutPlan(
    [
      { id: 'rename', type: 'implementation', mechanical: true },
      { id: 'feature', type: 'implementation' },
    ],
    LIVE,
  );
  assert.deepEqual(errors, []);
  assert.deepEqual(plan.map((p) => p.lane), ['haiku', 'sonnet']);
});

test('mechanical never overrides a caller-named lane, and Haiku mechanical items cannot spawn', () => {
  const named = buildFanoutPlan([{ id: 'hard', type: 'implementation', mechanical: true, lane: 'opus' }], LIVE);
  assert.deepEqual(named.errors, []);
  assert.equal(named.plan[0].lane, 'opus');
  const spawn = buildFanoutPlan([{ id: 'm', type: 'implementation', mechanical: true, spawnsChildren: true }], LIVE);
  assert.deepEqual(spawn.plan, []);
  assert.match(spawn.errors[0], /Haiku does NOT spawn/);
});

test('a caller-named implementation lane is recorded as an override of the routed lane', () => {
  const named = buildFanoutPlan([{ id: 'hard', type: 'implementation', lane: 'opus' }], LIVE);
  assert.deepEqual(named.errors, []);
  assert.deepEqual([named.plan[0].lane, named.plan[0].routed_lane, named.plan[0].rule], ['opus', 'sonnet', 'W2']);
  const plain = buildFanoutPlan([{ id: 'plain', type: 'implementation' }], LIVE);
  assert.equal('routed_lane' in plain.plan[0], false);
});
