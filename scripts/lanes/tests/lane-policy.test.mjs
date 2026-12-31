// Promise: operator policy changes eligible routes without weakening pins, class floors or provenance.
import './lib/hermetic-config.mjs';
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdirSync, readFileSync, rmSync, symlinkSync, writeFileSync } from 'node:fs';
import { userInfo } from 'node:os';
import { delimiter, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { makeTmpDir } from '../../lib/test-tmpdir.mjs';
import { effectiveJudgeClass, loadLanesRegistry, resolveJudgeTier } from '../../lib/judge-calibration.mjs';
import { collect, decide, loadTable } from '../route.mjs';

const dir = makeTmpDir('lane-policy-');
const policy = join(dir, 'policy.json');
function fixtureHome(path) {
  process.env.HOME = path;
}
fixtureHome(dir);
process.env.HIMMEL_POLICY_FOLLOWS_HOME = '1';
process.env.HIMMEL_LANE_POLICY_PATH = policy;
const write = value => writeFileSync(policy, JSON.stringify(value));
const table = loadTable();
const ask = { kind: 'judge', phase: 'first', delta_class: 'trust' };
const sol = { provider: 'openai', model: 'gpt-6.2-sol' };
const carbon = { provider: 'gemini', model: 'gemini-4-carbon' };
const open = { up: true, bank: 'open', egress: 'allow' };
const lanes = { parent: open, sonnet: open, opus: open, api: open, 'codex-t3': open, 'antigravity-t3': open };

test('only an absent policy is ignored', () => {
  assert.deepEqual(loadLanesRegistry(), JSON.parse(readFileSync(new URL('../lanes.json', import.meta.url))));
  mkdirSync(policy);
  try { assert.throws(() => loadLanesRegistry(), /lane-policy/); } finally { rmSync(policy, { recursive: true }); }
  symlinkSync(join(dir, 'missing'), policy);
  try { assert.throws(() => loadLanesRegistry(), /lane-policy/); } finally { rmSync(policy); }
  writeFileSync(policy, '{');
  assert.throws(() => decide(table, {}, ask), /lane-policy/);
});

test('reject unknown keys, providers, models, roles, efforts, classes and malformed fallback', () => {
  const model = override => ({ models: { [sol.model]: override } });
  for (const bad of [null, [], { other: {} }, { models: null }, { models: { typo: {} } },
    model({ model_class: 'top' }), model({ chains: ['unknown'] }), model({ allowed_kinds: 'judge' }),
    model({ denied_kinds: ['typo'] }), model({ judge_effort_classes: { max: 'top' } }),
    model({ judge_effort_classes: { high: 'bogus' } }), { judge_fallback: { allow_same_family_fallback: 'true' } },
    ...[null, [sol, sol], ['gemini'], [{ ...sol, provider: 'gemini' }], [{ ...sol, typo: true }]]
      .map(order => ({ judge_fallback: { order } }))]) {
    write(bad);
    assert.throws(() => loadLanesRegistry(), /lane-policy/, JSON.stringify(bad));
  }
});

test('model fields replace defaults for both ordinary and judge routes', () => {
  write({ models: {
    'openai/gpt-6.3-astra': { chains: ['helper'], denied_kinds: ['judge'] },
    [sol.model]: { allowed_kinds: ['judge'], judge_effort_classes: { high: 'standard' } },
  } });
  assert.equal(effectiveJudgeClass('codex', 'gpt-6.3-astra', 'high'), null);
  assert.equal(effectiveJudgeClass('codex', sol.model, 'xhigh'), null);
  assert.equal(resolveJudgeTier('codex', 'mid'), null);
  assert.equal(decide(table, { lanes }, { ...ask, provider: 'openai-codex' }).refusal, 'no-model-for-class');
  assert.equal(decide(table, { lanes }, { kind: 'build', provider: 'openai-codex' }).refusal, 'no-model-for-class');
});

test('ordered judges respect the transport, provider pins, egress, bank and role', () => {
  write({ judge_fallback: { order: [carbon, sol] } });
  assert.equal(resolveJudgeTier('codex', 'mid').model, sol.model);
  for (const snapshot of [{ lanes }, {}]) {
    assert.equal(decide(table, snapshot, ask).model, sol.model);
    assert.equal(decide(table, snapshot, { ...ask, api: true }).model, carbon.model);
    assert.equal(decide(table, snapshot, { ...ask, api: true, exclude_family: 'google-antigravity' }).model, sol.model);
    assert.equal(decide(table, snapshot, { ...ask, api: true, provider: 'openai-codex' }).model, sol.model);
    assert.equal(decide(table, snapshot, { ...ask, provider: 'anthropic' }).provider, 'anthropic');
    assert.equal(decide(table, snapshot, { kind: 'build' }).provider, 'anthropic');
  }
  assert.equal(decide(table, { lanes, cooldowns: { 'google-antigravity': true } }, { ...ask, api: true }).model, sol.model);
  for (const override of [{ up: false }, { bank: 'spent' }, { egress: 'deny' }]) {
    assert.equal(decide(table, { lanes: { ...lanes, 'codex-t3': { ...open, ...override } } }, ask).provider, 'anthropic');
  }
});

test('a same-family fallback is last, opt-in and explicit', () => {
  const excluded = { ...ask, exclude_family: 'anthropic' };
  const only = { lanes: { parent: open, opus: open } };
  write({});
  assert.equal(decide(table, only, excluded).refusal, 'no-lane');
  write({ judge_fallback: { allow_same_family_fallback: true } });
  assert.equal(decide(table, only, excluded).same_family_fallback, true);
  assert.equal(decide(table, only, { ...excluded, require_cross_family: 'true' }).refusal, 'no-lane');
  assert.equal(decide(table, { lanes }, excluded).provider, 'openai-codex');
  assert.equal(decide(table, { lanes }, excluded).same_family_fallback, undefined);
});

test('N3a a live account pin does not change the cross-family judge choice', () => {
  const roster = join(dir, 'api-credit.json');
  writeFileSync(roster, JSON.stringify({ version: 1, ledger_path: join(dir, 'api-ledger.json'),
    accounts: { A: { organization_id: 'org-a', cycle_id: 'cycle-a', cap_usd: '1.00' } } }));
  const script = fileURLToPath(new URL('../../lib/api-affinity.mjs', import.meta.url));
  const pin = (...args) => spawnSync(process.execPath, [script, ...args, '--kind', 'judge', '--model', 'claude-opus-5-6'], { encoding: 'utf8' });
  write({ judge_fallback: { allow_same_family_fallback: true } });
  const request = { ...ask, exclude_family: 'anthropic', require_cross_family: 'true' };
  const choices = () => [{ lanes }, { lanes: { parent: open, opus: open } }].map(snapshot => decide(table, snapshot, request));
  process.env.HIMMEL_API_CREDIT_CONFIG = roster;
  process.env.HIMMEL_API_CREDIT_SNAPSHOT = join(dir, 'api-snapshot.json');
  try {
    const unpinned = choices();
    assert.equal(unpinned[0].provider, 'openai-codex');
    assert.equal(unpinned[1].refusal, 'no-lane');
    assert.equal(unpinned[1].same_family_fallback, undefined);
    assert.equal(pin('set', '--account', 'A', '--ttl', '3600').status, 0);
    assert.equal(pin('get').stdout, 'A\n');
    assert.deepEqual(choices(), unpinned);
  } finally {
    delete process.env.HIMMEL_API_CREDIT_CONFIG;
    delete process.env.HIMMEL_API_CREDIT_SNAPSHOT;
  }
});

test('the station home refuses policy substitution', () => {
  write({ judge_fallback: { allow_same_family_fallback: true } });
  delete process.env.HIMMEL_POLICY_FOLLOWS_HOME;
  try { assert.throws(() => loadLanesRegistry(), /isolated HOME/); } finally { process.env.HIMMEL_POLICY_FOLLOWS_HOME = '1'; }
  fixtureHome(userInfo().homedir);
  const path = process.env.PATH;
  writeFileSync(join(dir, 'bash'), '#!/bin/sh\nprintf "%s" "$HIMMEL_LANE_POLICY_PATH"\n', { mode: 0o700 });
  process.env.PATH = dir + delimiter + path;
  try { assert.throws(() => loadLanesRegistry(), /isolated HOME/); } finally {
    process.env.PATH = path;
    fixtureHome(dir);
  }
});

test('API-only roles and Claude order apply across lanes', () => {
  const opus = 'claude-opus-5-5';
  write({ models: { ['anthropic/' + opus]: { chains: ['api'] } } });
  assert.equal(effectiveJudgeClass('anthropic', opus, 'high'), 'deep');
  assert.equal(effectiveJudgeClass('claude', opus, 'high'), null);
  write({ models: { 'anthropic/claude-sonnet-5-5': { judge_effort_classes: { high: 'deep' } } },
    judge_fallback: { order: [{ provider: 'anthropic', model: opus }] } });
  assert.equal(resolveJudgeTier('claude', 'mid').model, opus);
});

test('a third-party Claude model on the Antigravity lane never judges (decision 2123)', () => {
  for (const model of ['claude-opus-5-5', 'claude-sonnet-5-5']) {
    for (const effort of ['low', 'medium', 'high']) assert.equal(effectiveJudgeClass('gemini', model, effort), null, `${model} at ${effort}`);
  }
  assert.equal(effectiveJudgeClass('gemini', 'gemini-4-carbon', 'high'), 'deep');
});

test('paid OpenAI and Gemini seats require api when chains are overridden', () => {
  for (const seat of [sol, carbon]) {
    const policyFor = chains => ({ models: { [seat.model]: { chains } }, judge_fallback: { order: [seat] } });
    write(policyFor(['api']));
    assert.equal(decide(table, { lanes }, { ...ask, api: true }).model, seat.model);
    assert.equal(effectiveJudgeClass(seat.provider, seat.model, 'high'), 'deep');
    write(policyFor(['helper']));
    assert.notEqual(decide(table, { lanes }, { ...ask, api: true }).model, seat.model);
    assert.equal(effectiveJudgeClass(seat.provider, seat.model, 'high'), null);
  }
});

test('verify --helper honors an explicit cross-family requirement over operator fallback', () => {
  const denied = { denied_kinds: ['judge'] };
  write({ models: { 'gpt-6.3-astra': denied, 'gpt-6.2-sol': denied, 'grok-4.7': denied },
    judge_fallback: { allow_same_family_fallback: true } });
  const route = fileURLToPath(new URL('../route.mjs', import.meta.url));
  const verify = strict => {
    const r = spawnSync(process.execPath, [route, 'verify', '--helper', '--route-line', 'ROUTE: judge first trust abc1234',
      '--exclude-family', 'anthropic', '--require-cross-family', strict, '--model', 'claude-opus-5-6', '--effort', 'high'],
    { encoding: 'utf8', env: { ...process.env, HIMMEL_ROUTE_LEDGER: join(dir, 'ledger.jsonl') } });
    assert.equal(r.status, strict === 'true' ? 1 : 0, r.stderr + r.stdout);
    return JSON.parse(r.stdout);
  };
  assert.equal(verify('false').route.same_family_fallback, true);
  const strict = verify('true');
  assert.equal(strict.ok, false);
  assert.ok(strict.route.refusal);
  assert.equal(strict.route.same_family_fallback, undefined);
});

test('cross-family paid judges need a live transport and an available provider', () => {
  write({ judge_fallback: { order: [carbon, sol] } });
  const request = { ...ask, api: true, class: 'himmel-code', exclude_family: 'openai-codex' };
  const route = (apiTransport, cooldowns = {}) => decide(table, {
    lanes: { api: { up: false, bank: 'spent' } }, apiTransport, cooldowns,
  }, request);
  assert.equal(route({ up: true }).model, carbon.model);
  assert.ok(route({ up: false }).refusal);
  assert.ok(route({ up: true, bank: 'spent' }).refusal);
  assert.ok(route({ up: true }, { 'google-antigravity': true, anthropic: true }).refusal);
});

test('a named API judge with an explicit model respects its provider cooldown', () => {
  write({ judge_fallback: { order: [carbon, sol] } });
  const request = { ...ask, api: true, named_lane: 'api', caller_model: carbon.model };
  const snapshot = { lanes, cooldowns: { 'google-antigravity': true } };
  assert.equal(decide(table, { lanes }, request).model, carbon.model);
  assert.equal(decide(table, snapshot, request).refusal, 'no-lane');
  assert.equal(decide(table, snapshot, { ...request, caller_model: sol.model }).model, sol.model);
});

test('paid judge transport survives only unrelated provider cooldowns', () => {
  write({ judge_fallback: { order: [carbon, sol] } });
  const api = { ...ask, api: true, class: 'himmel-code' };
  const cooled = { cooldown_until: '2026-12-08T12:30:00Z' };
  const snapshot = (apiUp, health = {}) => collect(api, { table, deps: {
    apiUp, statuses: new Map(), ctx: { env: {}, pathHas: () => false, installed: {} },
    now: Date.parse('2026-12-08T12:00:00Z'), providerHealth: { anthropic: cooled, ...health },
  } });
  const paid = snapshot(true);
  assert.equal(decide(table, paid, api).model, carbon.model);
  for (const [provider, seat] of [['google-antigravity', carbon], ['openai-codex', sol]]) {
    const pinned = { ...api, provider };
    assert.equal(decide(table, paid, pinned).model, seat.model);
    assert.equal(decide(table, paid, { ...pinned, named_lane: 'api' }).model, seat.model);
    assert.ok(decide(table, snapshot(false), pinned).refusal);
    assert.ok(decide(table, snapshot(true, { [provider]: cooled }), pinned).refusal);
  }
  assert.ok(decide(table, paid, { ...api, provider: 'anthropic' }).refusal);
  assert.equal(decide(table, snapshot(true, { 'google-antigravity': cooled }), api).model, sol.model);
});

test('recorded fallback has a stable ID distinct from cross-family and other model selections', () => {
  const request = { ...ask, head: 'abcdef1', exclude_family: 'openai-codex' };
  const only = { lanes: { 'codex-t3': open } };
  const cross = decide(table, { lanes }, request);
  const prefer = model => write({ judge_fallback: { order: [{ provider: 'openai', model }], allow_same_family_fallback: true } });
  prefer(sol.model);
  const fallback = decide(table, only, request);
  assert.equal(fallback.same_family_fallback, true);
  assert.equal(fallback.model, sol.model);
  assert.equal(decide(table, only, request).route_id, fallback.route_id);
  assert.equal(decide(table, { lanes }, request).route_id, cross.route_id);
  assert.notEqual(fallback.route_id, cross.route_id);
  prefer('gpt-6.3-astra');
  const astra = decide(table, only, request);
  assert.equal(astra.model, 'gpt-6.3-astra');
  assert.notEqual(astra.route_id, fallback.route_id);
});

test('the class verb prints a judge class or none', () => {
  rmSync(policy, { force: true });
  const script = fileURLToPath(new URL('../../lib/judge-calibration.mjs', import.meta.url));
  const run = args => spawnSync(process.execPath, [script, 'class', ...args], { encoding: 'utf8' });
  for (const [args, want] of [
    [['anthropic', 'claude-fable-5-2', 'high'], 'top'],
    [['anthropic', 'opus', 'high'], 'deep'],
    [['claude', 'opus', 'high'], 'deep'],
    [['anthropic', 'claude-sonnet-5-5', 'high'], 'standard'],
    [['openai', 'gpt-6.3-astra', 'medium'], 'none'],
    [['gemini', 'gemini-4-neon', 'high'], 'deep'],
    [['anthropic', 'no-such-model', 'high'], 'none'],
  ]) {
    const r = run(args);
    assert.equal(r.status, 0, r.stderr);
    assert.equal(r.stdout.trim(), want, args.join(' '));
  }
  assert.equal(run(['anthropic', 'opus']).status, 2);
  const fable = ['anthropic', 'claude-fable-5-2', 'high'];
  writeFileSync(policy, 'not json');
  assert.notEqual(run(fable).status, 0);
  rmSync(policy, { force: true });
  assert.equal(run(fable).stdout.trim(), 'top');
});
