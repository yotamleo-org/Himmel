import './lib/hermetic-config.mjs';
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { makeTmpDir } from '../../lib/test-tmpdir.mjs';
import { creditState } from '../../lib/api-credit-state.mjs';
import { collect, decide, loadTable } from '../route.mjs';

const home = makeTmpDir('openai-fallback-');
process.env.HIMMEL_PROVIDER_HEALTH = join(home, 'health');
const table = loadTable();

const roster = (cap) => {
  const dir = makeTmpDir('openai-roster-');
  const config = join(dir, 'config.json');
  writeFileSync(config, JSON.stringify({
    version: 1,
    ledger_path: join(dir, 'ledger.json'),
    accounts: { A: { organization_id: 'org-openai-a', cycle_id: '2026-12', cap_usd: cap } },
  }));
  return { HIMMEL_API_LANE: 'on', HIMMEL_OPENAI_ACCOUNT: 'A', HIMMEL_OPENAI_CREDIT_CONFIG: config };
};

const route = (ask, { env, cls = 'himmel-code', codex = 'spent', providerHealth = {} }) => {
  const full = { class: cls, provider: 'openai-codex', ...ask };
  const snapshot = collect(full, {
    table,
    deps: {
      env: { ...env, ROUTE_SPARE_READING_FILE: join(home, 'none') },
      ctx: { env: {}, pathHas: (c) => c === 'codex', installed: {} },
      statuses: new Map([['codex-t3', { guardState: codex }]]),
      providerHealth,
    },
  });
  return decide(table, snapshot, full);
};

const CRITIC = { kind: 'critic-plan' };
const KINDS = [
  CRITIC,
  { kind: 'critic-spec' },
  { kind: 'review' },
  { kind: 'consult' },
  { kind: 'judge', phase: 'first', delta_class: 'trust', head: 'a'.repeat(40) },
];

for (const ask of KINDS) {
  test(`spent Codex and a funded OpenAI API: ${ask.kind} takes the named API lane`, () => {
    const r = route(ask, { env: roster('5.000000') });
    assert.equal(r.refusal, undefined, r.next);
    assert.equal(r.lane, 'openai-api');
    assert.equal(r.provider, 'openai-api');
    assert.equal(r.model, 'gpt-6.3-astra');
    assert.match(r.api_fallback.limits, /evidence pack/);
    if (ask.kind === 'judge') {
      assert.ok(['high', 'xhigh'].includes(r.effort), r.effort);
      assert.match(r.api_fallback.launcher, /judge-call\.sh/);
    } else {
      assert.match(r.api_fallback.launcher, /openai-api\.mjs/);
    }
  });
}

test('the named codex-t3 lane falls back the same way', () => {
  const r = route({ ...CRITIC, provider: undefined, named_lane: 'codex-t3' }, { env: roster('5.000000') });
  assert.equal(r.lane, 'openai-api', r.next);
});

test('spent Codex and a spent or missing OpenAI API refuse and name both banks', () => {
  const envs = [
    roster('0.000000'),
    { ...roster('5.000000'), HIMMEL_API_LANE: undefined },
    { ...roster('5.000000'), HIMMEL_OPENAI_ACCOUNT: undefined },
    { ...roster('5.000000'), HIMMEL_OPENAI_CREDIT_CONFIG: join(home, 'absent.json') },
  ];
  for (const env of envs) {
    const r = route(CRITIC, { env });
    assert.equal(r.refusal, 'bank-spent');
    assert.match(r.next, /openai-codex subscription bank/);
    assert.match(r.next, /OpenAI API bank also unavailable/);
    assert.equal(r.lane, undefined);
  }
});

test('content the egress matrix denies to openai-api is refused though the API is funded', () => {
  for (const cls of ['handover-state', 'salus', '']) {
    const r = route(CRITIC, { env: roster('5.000000'), cls });
    assert.ok(r.refusal, `class ${cls}`);
    assert.equal(r.lane, undefined);
  }
  const r = route(CRITIC, { env: roster('5.000000'), cls: 'handover-state' });
  assert.match(r.next, /egress refuses class handover-state on openai-api/);
});

test('an API account a failed call marked is refused and never moves to a subscription lane', () => {
  for (const mark of ['exhausted', 'key-rejected']) {
    const env = roster('5.000000');
    const marked = creditState(mark, {}, { ...env, HIMMEL_API_ACCOUNT: 'A', HIMMEL_API_CREDIT_CONFIG: env.HIMMEL_OPENAI_CREDIT_CONFIG });
    assert.equal(marked.verdict, 'PROCEED');
    const r = route(CRITIC, { env });
    assert.equal(r.refusal, 'bank-spent', mark);
    assert.equal(r.lane, undefined);
    assert.equal(r.model, undefined);
  }
});

test('an open Codex bank and a kind the API does not take are unchanged', () => {
  const open = route(CRITIC, { env: roster('5.000000'), codex: 'funded' });
  assert.equal(open.lane, 'codex-t3', open.next);
  assert.equal(open.api_fallback, undefined);
  const build = route({ kind: 'build' }, { env: roster('5.000000') });
  assert.equal(build.refusal, 'bank-spent', build.next);
  assert.doesNotMatch(build.next, /OpenAI API/);
});

test('a cooling OpenAI provider refuses the API fallback and names both banks', () => {
  const until = new Date(Date.now() + 3600000).toISOString();
  for (const provider of ['openai', 'openai-api']) {
    const r = route(CRITIC, { env: roster('5.000000'), providerHealth: { [provider]: { cooldown_until: until } } });
    assert.equal(r.refusal, 'bank-spent', provider);
    assert.match(r.next, /openai-codex subscription bank/);
    assert.match(r.next, /on cooldown/);
    assert.equal(r.lane, undefined);
  }
});

test('an ask that excludes an OpenAI family is refused before any API lane is offered', () => {
  const asks = [
    { ...CRITIC, exclude_family: 'openai-api' },
    { ...CRITIC, exclude_family: 'openai' },
    { ...CRITIC, provider: undefined, named_lane: 'codex-t3', exclude_family: 'openai-codex' },
  ];
  for (const ask of asks) {
    const r = route(ask, { env: roster('5.000000') });
    assert.ok(r.refusal, JSON.stringify(ask));
    assert.equal(r.lane, undefined);
    assert.equal(r.model, undefined);
  }
});

test('a judge ask that excludes the OpenAI family is never given the API fallback', () => {
  const judge = { kind: 'judge', phase: 'first', delta_class: 'trust', head: 'a'.repeat(40), provider: undefined, named_lane: 'codex-t3' };
  for (const family of ['openai-codex', 'openai', 'openai-api']) {
    const r = route({ ...judge, exclude_family: family }, { env: roster('5.000000') });
    assert.ok(r.refusal, family);
    assert.equal(r.lane, undefined, r.lane);
    assert.equal(r.model, undefined);
    assert.equal(r.api_fallback, undefined);
  }
});
