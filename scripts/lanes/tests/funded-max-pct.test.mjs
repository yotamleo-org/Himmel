// scripts/lanes/tests/funded-max-pct.test.mjs
// The LANE_FUNDED_MAX_PCT clamp. Number.isFinite alone accepts
// negatives, which made every live bank read "spent". The parser must require a
// sane 0..100 value and fall back to the default otherwise.
// The default is 100, the SAME refuse point the dispatch preflight uses, so
// bank-status and the dispatcher cannot disagree.
import './lib/hermetic-config.mjs';
import { afterEach, test } from 'node:test';
import assert from 'node:assert/strict';
import { mkdirSync, rmSync, writeFileSync } from 'node:fs';
import { spawnSync } from 'node:child_process';
import { delimiter, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { DEFAULT_FUNDED_MAX_PCT, fundedMaxPctForBank, parseFundedMaxPct, resolveFundedMaxPct } from '../funded-max-pct.mjs';
import { guardState, spentNote } from '../bank-status-core.mjs';

const configFile = join(process.env.HOME, '.himmel', 'config.json');
const station = (text) => {
  mkdirSync(join(process.env.HOME, '.himmel'), { recursive: true });
  if (text === null) rmSync(configFile, { force: true });
  else writeFileSync(configFile, text);
};
const setting = (value) => station(JSON.stringify({ policy: { FUNDED_MAX_PCT_CODEX: value } }));
afterEach(() => station(null));

test('codex: environment, then the station setting, then 100', () => {
  station(null);
  assert.equal(fundedMaxPctForBank('codex', {}), 100);
  setting('90');
  assert.equal(fundedMaxPctForBank('codex', {}), 90);
  assert.equal(resolveFundedMaxPct({}), 90);
  setting(95);
  assert.equal(fundedMaxPctForBank('codex', {}), 95);
  assert.equal(fundedMaxPctForBank('codex', { LANE_FUNDED_MAX_PCT: '60' }), 60);
  assert.equal(fundedMaxPctForBank('codex', { CLAUDEX_USAGE_REFUSE_PCT: '70' }), 70);
  assert.equal(fundedMaxPctForBank('codex', { LANE_FUNDED_MAX_PCT: 'abc' }), 95);
});

test('the Codex setting does not reach Claude', () => {
  setting('50');
  assert.equal(fundedMaxPctForBank('claude', {}), 100);
  assert.equal(fundedMaxPctForBank('claude', { LANE_FUNDED_MAX_PCT: '60' }), 60);
});

test('an invalid setting or a broken config file gives 100 and never throws', () => {
  for (const bad of ['', 'abc', 0, '0.5', 101, -1, null, true, {}, [90]]) {
    setting(bad);
    assert.equal(fundedMaxPctForBank('codex', {}), 100, JSON.stringify(bad));
  }
  for (const text of ['{', 'null', '[]', '{"policy":null}']) {
    station(text);
    assert.equal(fundedMaxPctForBank('codex', {}), 100, text);
  }
});

test('lane status and route guard agree on a 96% reading, and the refusal names the reading and the limit', () => {
  const now = Date.now();
  const cache = join(process.env.HOME, 'codex.json');
  writeFileSync(cache, JSON.stringify({ capturedAt: new Date(now).toISOString(), limits: [{ usedPercent: 96, windowDurationMins: 10080, resetsAt: new Date(now + 86400000).toISOString() }] }));
  const env = { ...process.env, CODEX_USAGE_CACHE: cache, CLAUDE_USAGE_CACHE: join(process.env.HOME, 'claude.json'), HIMMEL_ROUTE_LEDGER: join(process.env.HOME, 'ledger.jsonl'), HIMMEL_PROVIDER_HEALTH: join(process.env.HOME, 'health.json') };
  delete env.LANE_FUNDED_MAX_PCT;
  delete env.CLAUDEX_USAGE_REFUSE_PCT;
  delete env.CODEX_USAGE_CACHE_TTL_SECONDS;
  const bin = join(process.env.HOME, 'bin');
  mkdirSync(bin, { recursive: true });
  writeFileSync(join(bin, 'codex'), '#!/bin/sh\nexit 0\n', { mode: 0o755 });
  env.PATH = `${bin}${delimiter}${env.PATH}`;
  const script = (name) => fileURLToPath(new URL(`../${name}`, import.meta.url));
  const status = () => {
    const run = spawnSync('bun', [script('usage-status.ts')], { encoding: 'utf8', env });
    assert.equal(run.status, 0, run.error?.message ?? run.stderr);
    return run.stdout.match(/^codex-t3 (\S+)/m)?.[1];
  };
  const route = (...args) => spawnSync(process.execPath, [script('route.mjs'), ...args, '--class', 'himmel-code', '--reason', 'REASON: station limit test'], { encoding: 'utf8', env });
  const verify = () => route('verify', '--helper', '--route-line', 'ROUTE: implement', '--model', 'gpt-6.1-sol', '--effort', 'medium', '--lane', 'codex-t3');
  const ask = () => route('ask', '--kind', 'build', '--provider', 'openai-codex');

  setting('100');
  assert.equal(status(), 'funded');
  assert.equal(verify().status, 0);
  assert.equal(ask().status, 0);

  setting('95');
  assert.equal(status(), 'spent');
  for (const refused of [verify(), ask(), route('ask', '--kind', 'build', '--lane', 'codex-t3')]) {
    assert.notEqual(refused.status, 0);
    assert.match(refused.stdout, /bank-spent/);
    assert.match(refused.stdout, /96% used, limit 95%/);
  }
});

test('the refusal names the reading of the window the lane is judged on, not a shorter one', () => {
  const detail = 'measured 5h used=99% free=1%; weekly used=96% free=4%';
  assert.equal(spentNote(detail, 95, ['weekly']), ' (96% used, limit 95%)');
  assert.equal(spentNote(detail, 95), ' (99% used, limit 95%)');
  assert.equal(spentNote(detail, 100, ['weekly']), '');
});

test('negative values fall back to 100 (the regression: -1 read every bank as spent)', () => {
  assert.equal(parseFundedMaxPct('-1'), 100);
  assert.equal(parseFundedMaxPct('-0.5'), 100);
});

test('values above 100 fall back to 100', () => {
  assert.equal(parseFundedMaxPct('101'), 100);
  assert.equal(parseFundedMaxPct('999'), 100);
});

test('0 and 100 are accepted at the boundaries', () => {
  assert.equal(parseFundedMaxPct('0'), 0);
  assert.equal(parseFundedMaxPct('100'), 100);
});

test('an in-range threshold is honored', () => {
  assert.equal(parseFundedMaxPct('50'), 50);
  assert.equal(parseFundedMaxPct('99.5'), 99.5);
});

test('non-numeric / empty / undefined fall back to 100 (the documented default)', () => {
  assert.equal(parseFundedMaxPct(undefined), 100);
  assert.equal(parseFundedMaxPct(''), 100);
  assert.equal(parseFundedMaxPct('abc'), 100);
});

test('partially numeric values fall back to 100 (CR round 2: parseFloat accepted them)', () => {
  assert.equal(parseFundedMaxPct('50%'), 100);
  assert.equal(parseFundedMaxPct('0invalid'), 100);
  assert.equal(parseFundedMaxPct(' 50 '), 50);
});

test('resolveFundedMaxPct: default 100; LANE_FUNDED_MAX_PCT wins; CLAUDEX_USAGE_REFUSE_PCT is an alias', () => {
  assert.equal(DEFAULT_FUNDED_MAX_PCT, 100);
  assert.equal(resolveFundedMaxPct({}), 100);
  assert.equal(resolveFundedMaxPct({ CLAUDEX_USAGE_REFUSE_PCT: '70' }), 70);
  assert.equal(resolveFundedMaxPct({ LANE_FUNDED_MAX_PCT: '60' }), 60);
  assert.equal(resolveFundedMaxPct({ LANE_FUNDED_MAX_PCT: '60', CLAUDEX_USAGE_REFUSE_PCT: '70' }), 60);
  assert.equal(resolveFundedMaxPct({ LANE_FUNDED_MAX_PCT: 'abc', CLAUDEX_USAGE_REFUSE_PCT: '70' }), 70);
  assert.equal(resolveFundedMaxPct({ LANE_FUNDED_MAX_PCT: '', CLAUDEX_USAGE_REFUSE_PCT: '-3' }), 100);
});

test('resolveFundedMaxPct: the retired CLAUDEX_BANK_REFUSE_PCT is ignored', () => {
  assert.equal(resolveFundedMaxPct({ CLAUDEX_BANK_REFUSE_PCT: '70' }), 100);
  assert.equal(resolveFundedMaxPct({ CLAUDEX_USAGE_REFUSE_PCT: '95', CLAUDEX_BANK_REFUSE_PCT: '70' }), 95);
  assert.equal(resolveFundedMaxPct({ CLAUDEX_USAGE_REFUSE_PCT: 'abc', CLAUDEX_BANK_REFUSE_PCT: '70' }), 100);
  assert.equal(resolveFundedMaxPct({ LANE_FUNDED_MAX_PCT: '60', CLAUDEX_USAGE_REFUSE_PCT: '70' }), 60);
});

const BANKS = ['codex', 'claude', 'antigravity-gemini', 'antigravity-third-party'];

test('every bank is funded at 99% used and spent at 100% under the default', () => {
  const active = { ok: true, path: { kind: 'subscription', windows: ['weekly'] } };
  const at = (usedPct) => ({ kind: 'measured', readings: [{ window: 'weekly', usedPct }] });
  for (const bank of BANKS) {
    assert.equal(fundedMaxPctForBank(bank, {}), 100, bank);
    assert.equal(guardState(at(99), active, fundedMaxPctForBank(bank, {})), 'funded', bank);
    assert.equal(guardState(at(100), active, fundedMaxPctForBank(bank, {})), 'spent', bank);
  }
});

test('only codex takes the alias; every bank takes LANE_FUNDED_MAX_PCT', () => {
  assert.equal(fundedMaxPctForBank('codex', { CLAUDEX_USAGE_REFUSE_PCT: '70' }), 70);
  for (const bank of BANKS) {
    if (bank !== 'codex') assert.equal(fundedMaxPctForBank(bank, { CLAUDEX_USAGE_REFUSE_PCT: '70' }), 100, bank);
    assert.equal(fundedMaxPctForBank(bank, { LANE_FUNDED_MAX_PCT: '60' }), 60, bank);
  }
});
