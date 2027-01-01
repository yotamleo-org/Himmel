// scripts/lanes/tests/fanout-plan.test.mjs
import './lib/hermetic-config.mjs';
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { join } from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { makeTmpDir } from '../../lib/test-tmpdir.mjs';
import { readFileSync, writeFileSync } from 'node:fs';
import { buildFanoutPlan } from '../fanout-plan.mjs';

const REG = JSON.parse(readFileSync(new URL('../lanes.json', import.meta.url), 'utf8'));

const LIVE = [
  { id: 'haiku', label: 'Haiku', class: 'claude-tier' },
  { id: 'sonnet', label: 'Sonnet 5', class: 'claude-tier' },
  { id: 'opus', label: 'Opus 4.8', class: 'claude-tier' },
  { id: 'fable', label: 'Fable 5', class: 'claude-tier' },
  { id: 'impl-fixture', label: 'fixture impl lane', class: 'impl' },
  { id: 'hermes-oneshot', label: 'hermes one-shot', class: 'impl', dormant: { reason: 'impl routes to native Claude subagents only (operator ruling 2026-08-19); opt in per-dispatch', optInEnv: 'HERMES_ONESHOT_LANE_OK' } },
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

test('judgement recommends H9 without authority and an off-route launch needs a reason', () => {
  const item = { id: 'cleanup', type: 'judgement', destructive: true };
  for (const authority of [undefined, 'tier-line:because: i said so', WHY]) {
    const { plan, errors } = buildFanoutPlan([{ ...item, authority }], LIVE);
    assert.deepEqual(errors, []);
    assert.equal(plan[0].rule, 'H9');
  }
  const home = makeTmpDir('fanout-reason-');
  const ledger = join(home, 'ledger');
  const env = { ...process.env, HOME: home, HIMMEL_ROUTE_LEDGER: ledger, HIMMEL_PROVIDER_HEALTH: join(home, 'health'),
    CLAUDE_USAGE_CACHE: join(home, 'claude'), CODEX_USAGE_CACHE: join(home, 'codex') };
  writeFileSync(ledger, '{"event":"refusal","refusal":"mismatch"}\n');
  const route = fileURLToPath(new URL('../route.mjs', import.meta.url));
  const launch = (...extra) => spawnSync(process.execPath, [route, 'verify', '--helper', '--route-line', 'ROUTE: hard-call',
    '--model', 'opus', '--effort', 'high', ...extra], { encoding: 'utf8', env });
  assert.equal(JSON.parse(launch().stdout).no_reason, true);
  assert.equal(JSON.parse(launch('--reason=' + WHY).stdout).deviation.reason, WHY);
  assert.deepEqual(readFileSync(ledger, 'utf8').trim().split('\n').map((s) => JSON.parse(s)).map((r) => r.refusal ?? r.event),
    ['mismatch', 'no-reason', 'deviation']);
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
  assert.deepEqual(plan.map((p) => p.effort), ['high', 'medium', 'medium', 'medium', 'medium', 'medium'], 'an item with no effort takes the router effort');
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
  assert.match(errors[0], /add a `reason`/);
});

test('an impl-class lane is refused for implementation work even when NOT dormant', () => {
  const { plan, errors } = buildFanoutPlan(
    [{ id: 'x', type: 'implementation', lane: 'hypothetical-impl' }],
    LIVE,
  );
  assert.deepEqual(plan, []);
  assert.match(errors[0], /add a `reason`/);
});

test('a dormant lane is refused even though it is present in the live roster', () => {
  const { plan, errors } = buildFanoutPlan(
    [{ id: 'x', type: 'implementation', lane: 'hermes-oneshot' }],
    LIVE,
  );
  assert.deepEqual(plan, []);
  assert.match(errors[0], /is dormant/);
});

test('a live impl lane is refused as an impl-class lane, not as a dormant one', () => {
  const { plan, errors } = buildFanoutPlan(
    [{ id: 'x', type: 'implementation', lane: 'impl-fixture' }],
    LIVE,
  );
  assert.deepEqual(plan, []);
  assert.match(errors[0], /add a `reason`/);
});

test('G8c: a bulk item that asks to spawn plans — Haiku is not a leaf', () => {
  const { plan, errors } = buildFanoutPlan([{ id: 'x', type: 'bulk', spawnsChildren: true }], LIVE);
  assert.deepEqual(errors, []);
  assert.equal(plan[0].lane, 'haiku');
});

test('G8c: a destructive implementation item needs a valid reason, and then carries it', () => {
  const item = { id: 'x', type: 'implementation', destructive: true };
  for (const reason of [undefined, 'because', 'x x x x x x']) {
    assert.deepEqual(buildFanoutPlan([{ ...item, reason }], LIVE).plan, [], String(reason));
  }
  const { plan, errors } = buildFanoutPlan([{ ...item, reason: WHY }], LIVE);
  assert.deepEqual(errors, []);
  assert.deepEqual(plan[0].deviation, { reason: WHY });
});

test('G8c: a lane off claude-tier needs a reason, and KEEP still applies to it', () => {
  const lanes = [...LIVE, { id: 'codex-t3', label: 'Codex T3', class: 'impl' }];
  const item = { id: 'x', type: 'implementation', lane: 'codex-t3' };
  assert.match(buildFanoutPlan([item], lanes).errors[0], /add a `reason`/);
  const ok = buildFanoutPlan([{ ...item, reason: WHY }], lanes, undefined, () => null);
  assert.deepEqual(ok.errors, []);
  assert.deepEqual(ok.plan[0].deviation, { reason: WHY });
  const kept = buildFanoutPlan([{ ...item, reason: WHY }], lanes, undefined, () => ({ route: { refusal: 'bank-spent', next: 'the bank is spent' } }));
  assert.deepEqual(kept.plan, []);
  assert.match(kept.errors[0], /bank-spent.*does not lift/);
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

test('mechanical never overrides a caller-named lane', () => {
  const named = buildFanoutPlan([{ id: 'hard', type: 'implementation', mechanical: true, lane: 'opus' }], LIVE);
  assert.deepEqual(named.errors, []);
  assert.equal(named.plan[0].lane, 'opus');
});

test('a caller-named implementation lane is recorded as an override of the routed lane', () => {
  const named = buildFanoutPlan([{ id: 'hard', type: 'implementation', lane: 'opus' }], LIVE);
  assert.deepEqual(named.errors, []);
  assert.deepEqual([named.plan[0].lane, named.plan[0].routed_lane, named.plan[0].rule], ['opus', 'sonnet', 'W2']);
  const plain = buildFanoutPlan([{ id: 'plain', type: 'implementation' }], LIVE);
  assert.equal('routed_lane' in plain.plan[0], false);
});
