// The router and the lane status with and without the user's standing opt-out.
// Promise: both give the same answer for one reading, and the opt-out leaves only a used-up account refused.
import './lib/hermetic-config.mjs';
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { chmodSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { userInfo } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { makeTmpDir } from '../../lib/test-tmpdir.mjs';

const LANES = join(dirname(fileURLToPath(import.meta.url)), '..');
const REPO = join(LANES, '..', '..');
const ROUTE = join(LANES, 'route.mjs');
const UUID = 'uuid-usage-opt-out';
const ME = createHash('sha256').update(UUID).digest('hex').slice(0, 16);
const OTHER = '0123456789abcdef';
const NOW = Math.floor(Date.now() / 1000);
const AHEAD = NOW + 3600;

const reading = (account, five, week, { age = 0, reset = AHEAD } = {}) => JSON.stringify({
  account, primaries_refreshed_at: NOW - age,
  five_hour: { utilization: five, resets_at: reset }, seven_day: { utilization: week, resets_at: reset },
});
const OPT_OUTS = {
  without: null,
  untrusted: { account: OTHER, set_by: userInfo().username, mode: 0o666 },
  'set by another': { account: ME, set_by: 'somebody-else', mode: 0o600 },
  with: { account: OTHER, set_by: userInfo().username, mode: 0o600 },
};
const clock = (epoch, minutes, zone) => new Date((epoch + minutes * 60) * 1000).toISOString().replace(/\.000Z$/, zone);
const CASES = [
  ['no value', null, 'unknown', 'funded'],
  ["another account's value", reading(OTHER, 100, 100), 'spent', 'funded'],
  ['an old value', reading(ME, 10, 99, { age: 7200 }), 'funded', 'funded'],
  ['a damaged file', '{"five_hour":{"utili', 'unknown', 'funded'],
  ['a damaged number', reading(ME, 10, '1.2.3'), 'unknown', 'funded'],
  ['a list in place of a number', reading(ME, 10, [100]), 'unknown', 'funded'],
  ['99, current', reading(ME, 99, 99), 'funded', 'funded'],
  ['100, current', reading(ME, 10, 100), 'spent', 'spent'],
  ['100, old', reading(ME, 10, 100, { age: 7200 }), 'spent', 'spent'],
  ['100, old, reset not readable', reading(ME, 10, 100, { age: 7200, reset: null }), 'unknown', 'spent'],
  ['100, old, reset passed', reading(ME, 10, 100, { age: 7200, reset: NOW - 60 }), 'unknown', 'funded'],
  ['100, old, reset passed, written as +01:00', reading(ME, 10, 100, { age: 7200, reset: clock(NOW - 60, 60, '+01:00') }), 'unknown', 'funded'],
  ['100, old, reset ahead, written as -05:30', reading(ME, 10, 100, { age: 7200, reset: clock(NOW + 3600, -330, '.123456-05:30') }), 'spent', 'spent'],
];

function station(optOut, cache, more = {}, limits = {}) {
  const home = makeTmpDir('usage-opt-out-');
  mkdirSync(join(home, '.himmel', 'state'), { recursive: true });
  writeFileSync(join(home, '.claude.json'), JSON.stringify({ oauthAccount: { accountUuid: UUID } }));
  if (cache !== null) writeFileSync(join(home, 'cache.json'), cache);
  if (optOut) {
    const { mode, ...who } = optOut;
    const path = join(home, '.himmel', 'state', 'usage-lift.json');
    writeFileSync(path, JSON.stringify({ window: 'seven_day', until: 1, standing: true, ...who }));
    chmodSync(path, mode);
  }
  const env = {
    ...process.env, HOME: home, CLAUDE_USAGE_CACHE: join(home, 'cache.json'), CODEX_USAGE_CACHE: join(home, 'no-codex.json'),
    HIMMEL_PROVIDER_HEALTH: join(home, 'no-health.json'), HIMMEL_ROUTE_LEDGER: join(home, 'route-ledger.jsonl'),
    HIMMEL_LANE_POLICY_PATH: join(home, 'lane-policy.json'), HIMMEL_CLAUDE_LANE: '', LUNA_VAULT: '', LUNA_VAULT_PATH: '', ...more,
  };
  for (const name of ['USAGE_LIFT_FILE', 'CLAUDE_ACCOUNT_CONFIG', 'CLAUDE_CONFIG_DIR', 'LANE_FUNDED_MAX_PCT', 'CADENCE_USAGE_CACHE', 'LANES_REGISTRY']) delete env[name];
  Object.assign(env, limits);
  return (command, ...args) => spawnSync(command, args, { encoding: 'utf8', cwd: REPO, env, timeout: 60000 });
}
const laneStatus = (run) => run('bun', join(LANES, 'usage-status.ts')).stdout.match(/^opus (\S+) /m)?.[1];
const ASK = [ROUTE, 'ask', '--kind', 'design', '--lane', 'native', '--spare', 'no'];
const stateOfRoute = (route) => (route.refusal === 'bank-spent' ? 'spent' : { open: 'funded' }[route.bank] ?? route.bank);
const VERIFY = [ROUTE, 'verify', '--helper', '--route-line', 'ROUTE: research', '--model', 'sonnet', '--effort', 'medium', '--no-record'];

const bunMissing = spawnSync('bun', ['--version']).status === 0 ? undefined : 'bun is not installed';

for (const [state, optOut] of Object.entries(OPT_OUTS)) {
  for (const [name, cache, plain, opted] of CASES) {
    const want = state === 'with' ? opted : plain;
    test(`opt-out ${state}: ${name}: lane status`, { skip: bunMissing }, () => {
      assert.equal(laneStatus(station(optOut, cache)), want);
    });
    test(`opt-out ${state}: ${name}: router`, { skip: bunMissing }, () => {
      const asked = station(optOut, cache)(process.execPath, ...ASK);
      assert.equal(stateOfRoute(JSON.parse(asked.stdout)), want, asked.stdout + asked.stderr);
    });
    test(`opt-out ${state}: ${name}: router check of a helper start`, () => {
      const checked = station(optOut, cache)(process.execPath, ...VERIFY);
      const { refusal } = JSON.parse(checked.stdout).route;
      assert.equal(refusal, want === 'spent' ? 'bank-spent' : undefined, checked.stdout + checked.stderr);
    });
  }

  const answers = (run) => [laneStatus(run), stateOfRoute(JSON.parse(run(process.execPath, ...ASK).stdout)),
    JSON.parse(run(process.execPath, ...VERIFY).stdout).route.refusal ?? 'funded'];
  test(`opt-out ${state}: a lane limit set to 90, used 95`, { skip: bunMissing }, () => {
    const run = station(optOut, reading(ME, 10, 95), {}, { LANE_FUNDED_MAX_PCT: '90' });
    assert.deepEqual(answers(run), state === 'with' ? ['funded', 'funded', 'funded'] : ['spent', 'spent', 'bank-spent']);
  });
  test(`opt-out ${state}: one line says that the opt-out wins over a lane limit`, { skip: bunMissing }, () => {
    const lines = (limits) => [['bun', join(LANES, 'usage-status.ts')], [process.execPath, ...ASK], [process.execPath, ...VERIFY]]
      .map((call) => station(optOut, reading(ME, 10, 95), {}, limits)(...call).stderr.match(/opt-out wins over LANE_FUNDED_MAX_PCT=90/g)?.length ?? 0);
    assert.deepEqual(lines({ LANE_FUNDED_MAX_PCT: '90' }), state === 'with' ? [1, 1, 1] : [0, 0, 0]);
    assert.deepEqual(lines({}), [0, 0, 0]);
  });
  test(`opt-out ${state}: the pre-check's own reading file says 100`, { skip: bunMissing }, () => {
    const dir = makeTmpDir('usage-opt-out-cadence-');
    writeFileSync(join(dir, 'cache.json'), reading(ME, 10, 100));
    const run = station(optOut, reading(ME, 10, 20), {}, { CADENCE_USAGE_CACHE: join(dir, 'cache.json') });
    assert.deepEqual(answers(run), state === 'with' ? ['spent', 'spent', 'bank-spent'] : ['funded', 'funded', 'funded']);
    assert.match(run('bun', join(LANES, 'usage-status.ts')).stdout, state === 'with' ? /^opus .*weekly used=100%/m : /^opus .*weekly used=20%/m);
  });

  test(`opt-out ${state}: a refusal at 100 beside a 95 names no lane limit`, { skip: bunMissing }, () => {
    const cache = JSON.parse(reading(ME, 100, 95));
    cache.five_hour.resets_at = null;
    const run = station(optOut, JSON.stringify(cache), {}, { LANE_FUNDED_MAX_PCT: '90' });
    for (const answer of [JSON.parse(run(process.execPath, ...ASK).stdout), JSON.parse(run(process.execPath, ...VERIFY).stdout).route]) {
      const next = answer.next ?? '';
      if (state === 'with') assert.match(next, /100% used on the current account/);
      else assert.doesNotMatch(next, /current account/);
      if (state === 'with') assert.doesNotMatch(next, /95%|limit 90%/);
    }
  });

  test(`opt-out ${state}: a failed refresh after a switch: router`, () => {
    const bin = makeTmpDir('usage-opt-out-bin-');
    writeFileSync(join(bin, 'bun'), '#!/bin/sh\nexit 1\n', { mode: 0o755 });
    const asked = station(optOut, reading(OTHER, 100, 100), { PATH: `${bin}:${process.env.PATH}` })(process.execPath, ...ASK);
    assert.equal(stateOfRoute(JSON.parse(asked.stdout)), state === 'with' ? 'funded' : 'unknown', asked.stdout + asked.stderr);
  });

  test(`opt-out ${state}: a third Fable start within six hours`, { skip: bunMissing }, () => {
    const dir = makeTmpDir('usage-opt-out-spare-');
    const table = JSON.parse(readFileSync(join(LANES, 'routing-table.json'), 'utf8'));
    for (const row of table.rows) if (row.when_spare) delete row.pending.when_spare;
    writeFileSync(join(dir, 'table.json'), JSON.stringify(table));
    writeFileSync(join(dir, 'spare.txt'), `bank-preflight: fable_spare=yes left=40.0 reset_in=72h window=fable account=${ME} window_binding=fable\n`);
    const run = station(optOut, reading(ME, 10, 20), { HIMMEL_ROUTE_TABLE: join(dir, 'table.json'), ROUTE_SPARE_READING_FILE: join(dir, 'spare.txt') });
    const picks = ['N1', 'N2', 'N3'].map((leg) => {
      const asked = run(process.execPath, ROUTE, 'ask', '--kind', 'design', '--ticket', 'PROJ-5', '--leg', leg);
      return JSON.parse(asked.stdout).alias;
    });
    assert.deepEqual(picks, ['fable', 'fable', state === 'with' ? 'fable' : 'opus']);
  });
}
