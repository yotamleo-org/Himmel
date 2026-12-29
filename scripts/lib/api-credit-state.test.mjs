// secret-free accounting fixtures. No provider calls or credentials.
// Breaks caught: fallback to another account/bank, duplicate spend, automatic
// rollover, stale evidence admission, rounding and concurrent over-reservation.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { spawn, spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { existsSync, mkdtempSync, mkdirSync, readFileSync, rmSync, statSync, symlinkSync, utimesSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const HERE = dirname(fileURLToPath(import.meta.url));
const SUT = join(HERE, 'api-credit-state.mjs');
const BANK = join(HERE, 'usage-preflight.sh');
const T = mkdtempSync(join(tmpdir(), 'api-credit-'));
process.on('exit', () => rmSync(T, { recursive: true, force: true }));
const FAR_RESET = '2099-01-01T00:00:00Z';

function fixture() {
  const dir = mkdtempSync(join(T, 'case-'));
  const now = Math.floor(Date.now() / 1000);
  const config = { version: 1, enforce_budget: true, accounts: {
    A: { organization_id: 'org-a', cycle_id: 'cycle-a', cap_usd: '1.00', reset_at: FAR_RESET },
    B: { organization_id: 'org-b', cycle_id: 'cycle-b', cap_usd: '2.00', reset_at: FAR_RESET },
  } };
  const snapshot = { version: 1, accounts: Object.fromEntries(['A', 'B'].map((account) => [account, {
    organization_id: config.accounts[account].organization_id,
    cycle_id: config.accounts[account].cycle_id,
    grant_usd: '2.00', remaining_usd: '2.00', reconciled_spent_usd: '0',
    starts_at: now - 1000, expires_at: now + 3600, observed_at: now,
    source: 'operator-console-snapshot', exclusive_org: true, discrepancy: false,
  }])) };
  const paths = { config: join(dir, 'config.json'), snapshot: join(dir, 'snapshot.json'), state: join(dir, 'ledger.json') };
  config.ledger_path = paths.state;
  const save = () => {
    writeFileSync(paths.config, JSON.stringify(config));
    writeFileSync(paths.snapshot, JSON.stringify(snapshot));
  };
  save();
  const env = { PATH: process.env.PATH, HOME: dir, TMPDIR: dir,
    HIMMEL_API_CREDIT_CONFIG: paths.config, HIMMEL_API_CREDIT_SNAPSHOT: paths.snapshot,
    HIMMEL_API_CREDIT_STATE: paths.state, HIMMEL_API_ACCOUNT: 'A' };
  const args = (command, extra = []) => [SUT, command, ...extra];
  const call = (command = 'status', extra = []) => {
    const r = spawnSync(process.execPath, args(command, extra), { env, encoding: 'utf8' });
    assert.equal(r.status, 0, r.stderr);
    return JSON.parse(r.stdout);
  };
  return { dir, now, config, snapshot, paths, save, env, args, call };
}

test('API dispatch is OFF even when no native evidence exists', () => {
  const f = fixture();
  writeFileSync(join(f.dir, 'ps'), '#!/bin/bash\nexit 0\n', { mode: 0o700 });
  const r = spawnSync('bash', [BANK], { encoding: 'utf8', env: {
    ...f.env, HIMMEL_FLEET_CAP: '4', HIMMEL_FLEET_SLOTS: join(f.dir, 'slots'),
    FLEET_PS_CMD: join(f.dir, 'ps'), FLEET_PROC: f.dir, CADENCE_USAGE_LANE: 'api',
    CADENCE_USAGE_LEDGER: join(f.dir, 'bank-ledger'), CADENCE_USAGE_LAUNCH: '1',
    CADENCE_USAGE_WORKER: 'HIMMEL-test-api', CADENCE_USAGE_SKIP_REFRESH: '1',
    CADENCE_USAGE_CACHE: join(f.dir, 'no-native-cache'),
  } });
  assert.equal(r.status, 0, r.stderr);
  assert.equal(r.stdout.trim(), 'SKIPPED-BANK');
  assert.match(r.stderr, /api.*dispatch.*OFF/);
});

function bankApi(f, extra = {}) {
  writeFileSync(join(f.dir, 'ps'), '#!/bin/bash\nexit 0\n', { mode: 0o700 });
  return spawnSync('bash', [BANK], { encoding: 'utf8', env: {
    ...f.env, HIMMEL_FLEET_CAP: '4', HIMMEL_FLEET_SLOTS: join(f.dir, 'slots'),
    FLEET_PS_CMD: join(f.dir, 'ps'), FLEET_PROC: f.dir, CADENCE_USAGE_LANE: 'api',
    CADENCE_USAGE_LEDGER: join(f.dir, 'bank-ledger'), CADENCE_USAGE_LAUNCH: '1',
    CADENCE_USAGE_WORKER: 'HIMMEL-test-api', CADENCE_USAGE_SKIP_REFRESH: '1',
    CADENCE_USAGE_CACHE: join(f.dir, 'no-native-cache'), ...extra,
  } });
}

test('opted-in API launch with a funded account proceeds while the native bank is exhausted', () => {
  const f = fixture();
  writeFileSync(join(f.dir, 'native-cache.json'), JSON.stringify({ five_hour: { utilization: 100 }, seven_day: { utilization: 100 } }));
  const r = bankApi(f, { HIMMEL_API_LANE: 'on', CADENCE_USAGE_CACHE: join(f.dir, 'native-cache.json') });
  assert.equal(r.stdout.trim(), 'PROCEED', r.stderr);
});

test('opted-in API launch with an empty account refuses although native is funded', () => {
  const f = fixture();
  f.snapshot.accounts.A.remaining_usd = '0';
  f.save();
  writeFileSync(join(f.dir, 'native-cache.json'), JSON.stringify({ five_hour: { utilization: 1 }, seven_day: { utilization: 1 } }));
  const r = bankApi(f, { HIMMEL_API_LANE: 'on', CADENCE_USAGE_CACHE: join(f.dir, 'native-cache.json') });
  assert.equal(r.stdout.trim(), 'SKIPPED-BANK', r.stderr);
});

test('funded account reports precise estimated headroom without writing spend', () => {
  const f = fixture();
  const row = f.call();
  assert.equal(row.verdict, 'PROCEED');
  assert.equal(row.account, 'A');
  assert.equal(row.available_est_usd, '1.000000');
  assert.equal(row.grant_usd, '2.000000');
  assert.equal(row.reserved_usd, '0.000000');
  assert.equal(row.spent_est_usd, '0.000000');
  assert.equal(row.source, 'operator-console-snapshot');
});

const invalid = [
  ['missing account snapshot', (f) => delete f.snapshot.accounts.A, 'BANK-UNKNOWN'],
  ['stale automatic observation', (f) => { f.snapshot.accounts.A.source = 'automatic-snapshot'; f.snapshot.accounts.A.observed_at = f.now - 601; }, 'BANK-STALE'],
  ['expired grant', (f) => { f.snapshot.accounts.A.expires_at = f.now - 1; }, 'SKIPPED-BANK'],
  ['future observation', (f) => { f.snapshot.accounts.A.observed_at = f.now + 60; }, 'BANK-STALE'],
  ['future grant', (f) => { f.snapshot.accounts.A.starts_at = f.now + 60; }, 'BANK-UNKNOWN'],
  ['wrong cycle', (f) => { f.snapshot.accounts.A.cycle_id = 'other'; }, 'BANK-UNKNOWN'],
  ['wrong org', (f) => { f.snapshot.accounts.A.organization_id = 'other'; }, 'BANK-UNKNOWN'],
  ['shared org configured twice', (f) => { f.config.accounts.B.organization_id = 'org-a'; }, 'BANK-UNKNOWN'],
  ['uncontrolled outside consumers', (f) => { f.snapshot.accounts.A.exclusive_org = false; }, 'BANK-UNKNOWN'],
  ['snapshot discrepancy', (f) => { f.snapshot.accounts.A.discrepancy = true; }, 'BANK-UNKNOWN'],
  ['unknown provenance', (f) => { f.snapshot.accounts.A.source = 'guess'; }, 'BANK-UNKNOWN'],
  ['exhausted A does not borrow funded B', (f) => { f.snapshot.accounts.A.remaining_usd = '0'; }, 'SKIPPED-BANK'],
  ['cap does not exceed verified grant', (f) => { f.config.accounts.A.cap_usd = '3'; }, 'BANK-UNKNOWN'],
  ['invalid cap', (f) => { f.config.accounts.A.cap_usd = 'unlimited'; }, 'BANK-UNKNOWN'],
  ['numeric money rejected', (f) => { f.config.accounts.A.cap_usd = 1; }, 'BANK-UNKNOWN'],
  ['submicro precision rejected', (f) => { f.config.accounts.A.cap_usd = '0.0000001'; }, 'BANK-UNKNOWN'],
  ['negative balance rejected', (f) => { f.snapshot.accounts.A.remaining_usd = '-1'; }, 'BANK-UNKNOWN'],
  ['remaining greater than grant', (f) => { f.snapshot.accounts.A.remaining_usd = '3'; }, 'BANK-UNKNOWN'],
  ['fractional timestamp rejected', (f) => { f.snapshot.accounts.A.observed_at += 0.5; }, 'BANK-UNKNOWN'],
  ['timestamp string rejected', (f) => { f.snapshot.accounts.A.observed_at = String(f.now); }, 'BANK-UNKNOWN'],
  ['invalid interval rejected', (f) => { f.snapshot.accounts.A.starts_at = f.snapshot.accounts.A.expires_at; }, 'BANK-UNKNOWN'],
  ['unrecognized account refused', (f) => { f.env.HIMMEL_API_ACCOUNT = 'C'; }, 'BANK-UNKNOWN'],
  ['account must be explicit', (f) => { delete f.env.HIMMEL_API_ACCOUNT; }, 'BANK-UNKNOWN'],
];
for (const [name, change, verdict] of invalid) {
  test(name, () => {
    const f = fixture(); change(f); f.save();
    assert.equal(f.call().verdict, verdict);
    assert.equal(f.call('reserve', ['--id', 'job', '--usd', '0.01']).verdict, verdict);
  });
}

for (const name of ['config', 'snapshot']) {
  test(`missing ${name} refuses`, () => {
    const f = fixture(); rmSync(f.paths[name]);
    assert.equal(f.call().verdict, 'BANK-UNKNOWN');
  });
  test(`malformed ${name} refuses`, () => {
    const f = fixture(); writeFileSync(f.paths[name], '{');
    assert.equal(f.call().verdict, 'BANK-UNKNOWN');
  });
}

test('reservations isolated by A/B account and no subscription bank consulted', () => {
  const f = fixture();
  assert.equal(f.call('reserve', ['--id', 'job', '--usd', '0.70']).verdict, 'PROCEED');
  assert.equal(f.call().available_est_usd, '0.300000');
  f.env.HIMMEL_API_ACCOUNT = 'B';
  assert.equal(f.call().available_est_usd, '2.000000');
  assert.equal(f.call('reserve', ['--id', 'job', '--usd', '1.50']).verdict, 'PROCEED');
  assert.equal(f.call().available_est_usd, '0.500000');
  f.env.HIMMEL_API_ACCOUNT = 'A';
  assert.equal(f.call().available_est_usd, '0.300000');
});

test('committed reservation outcome survives snapshot freshness boundary during save', async (t) => {
  const f = fixture();
  const { creditState } = await import('./api-credit-state.mjs');
  let calls = 0;
  t.mock.method(Date, 'now', () => (calls++ === 0 ? f.now : f.now + 601) * 1000);
  const result = creditState('reserve', { id: 'job', usd: '0.40' }, f.env);
  assert.equal(result.verdict, 'PROCEED');
  assert.equal(result.job_id, 'job');
  assert.equal(result.reserved_usd, '0.400000');
  assert.equal(result.available_est_usd, '0.600000');
  assert.equal(JSON.parse(readFileSync(f.paths.state)).accounts.A.jobs.job.status, 'reserved');
});

test('duplicate reservation never overwrites or re-admits a job', () => {
  const f = fixture();
  f.call('reserve', ['--id', 'job', '--usd', '0.40']);
  assert.equal(f.call('reserve', ['--id', 'job', '--usd', '0.10']).verdict, 'BANK-UNKNOWN');
  assert.equal(f.call().reserved_usd, '0.400000');
});

test('reservation maximum rejects zero, unknown prices and unsafe job IDs', () => {
  const f = fixture();
  for (const amount of ['0', 'unknown', '1e-2', '0.0000001', '-1']) {
    assert.equal(f.call('reserve', ['--id', 'job', '--usd', amount]).verdict, 'BANK-UNKNOWN');
  }
  assert.equal(f.call('reserve', ['--id', '../job', '--usd', '0.01']).verdict, 'BANK-UNKNOWN');
  assert.equal(f.call().reserved_usd, '0.000000');
});

test('unknown completion retains full reservation across new processes', () => {
  const f = fixture();
  f.call('reserve', ['--id', 'job', '--usd', '1']);
  assert.equal(f.call('unknown', ['--id', 'job']).verdict, 'PROCEED');
  assert.equal(f.call().reserved_usd, '1.000000');
  assert.equal(f.call('reserve', ['--id', 'next', '--usd', '0.000001']).verdict, 'SKIPPED-BANK');
});

test('settlement requires verified terminal completion and reconciles only unused maximum', () => {
  const f = fixture();
  f.call('reserve', ['--id', 'job', '--usd', '0.80']);
  assert.equal(f.call('settle', ['--id', 'job', '--usd', '0.25']).verdict, 'BANK-UNKNOWN');
  assert.equal(f.call().reserved_usd, '0.800000');
  assert.equal(f.call('settle', ['--id', 'job', '--usd', '0.25', '--completion', 'verified']).verdict, 'PROCEED');
  assert.equal(f.call().spent_est_usd, '0.250000');
  assert.equal(f.call().available_est_usd, '0.750000');
  assert.equal(f.call('settle', ['--id', 'job', '--usd', '0', '--completion', 'verified']).verdict, 'BANK-UNKNOWN');
  assert.equal(f.call().spent_est_usd, '0.250000');
});

test('late completion can reconcile after snapshot expiry without admitting new work', () => {
  const f = fixture();
  f.call('reserve', ['--id', 'job', '--usd', '0.80']);
  f.snapshot.accounts.A.expires_at = f.now - 1; f.save();
  assert.equal(f.call('settle', ['--id', 'job', '--usd', '0.25', '--completion', 'verified']).verdict, 'PROCEED');
  assert.equal(f.call().verdict, 'SKIPPED-BANK');
});

test('overspent completion records discrepancy and blocks further admission', () => {
  const f = fixture();
  f.call('reserve', ['--id', 'job', '--usd', '0.10']);
  assert.equal(f.call('settle', ['--id', 'job', '--usd', '0.11', '--completion', 'verified']).verdict, 'BANK-UNKNOWN');
  assert.equal(f.call().verdict, 'BANK-UNKNOWN');
  assert.equal(JSON.parse(readFileSync(f.paths.state)).accounts.A.jobs.job.actual_usd, '0.110000');
});

test('outside consumption lowers headroom without double-counting reported local spend', () => {
  const f = fixture();
  f.call('reserve', ['--id', 'job', '--usd', '0.50']);
  f.call('settle', ['--id', 'job', '--usd', '0.20', '--completion', 'verified']);
  f.snapshot.accounts.A.remaining_usd = '1.50';
  f.snapshot.accounts.A.reconciled_spent_usd = '0.20'; f.save();
  assert.equal(f.call().spent_est_usd, '0.500000');
  assert.equal(f.call().available_est_usd, '0.500000');
  f.snapshot.accounts.A.reconciled_spent_usd = '0.21'; f.save();
  assert.equal(f.call().verdict, 'BANK-UNKNOWN');
});

test('microdollar arithmetic refuses a one-microdollar overrun without cent rounding', () => {
  const f = fixture(); f.config.accounts.A.cap_usd = '0.010001'; f.save();
  f.call('reserve', ['--id', 'one', '--usd', '0.01']);
  assert.equal(f.call('reserve', ['--id', 'two', '--usd', '0.000002']).verdict, 'SKIPPED-BANK');
  assert.equal(f.call('reserve', ['--id', 'three', '--usd', '0.000001']).verdict, 'PROCEED');
  assert.equal(f.call().available_est_usd, '0.000000');
});

test('calendar rollover does not refill a cycle or abandon unknown reservations', () => {
  const f = fixture(); f.call('reserve', ['--id', 'job', '--usd', '1']);
  assert.equal(f.call().available_est_usd, '0.000000');
  f.config.accounts.A.cycle_id = 'next-month'; f.snapshot.accounts.A.cycle_id = 'next-month'; f.save();
  assert.equal(f.call().verdict, 'BANK-UNKNOWN');
  assert.equal(f.call('reserve', ['--id', 'new', '--usd', '0.01']).verdict, 'BANK-UNKNOWN');
});

test('corrupt existing ledger is not replaced with fresh empty spend', () => {
  const f = fixture(); writeFileSync(f.paths.state, '{');
  assert.equal(f.call('reserve', ['--id', 'job', '--usd', '1']).verdict, 'BANK-UNKNOWN');
  assert.equal(readFileSync(f.paths.state, 'utf8'), '{');
});

test('symlinked ledger alias cannot use a different lock for the same spend', () => {
  const f = fixture(); f.call('reserve', ['--id', 'job', '--usd', '0.50']);
  const alias = join(f.dir, 'alias.json'); symlinkSync(f.paths.state, alias);
  f.env.HIMMEL_API_CREDIT_STATE = alias;
  assert.equal(f.call('reserve', ['--id', 'new', '--usd', '0.50']).verdict, 'BANK-UNKNOWN');
  f.env.HIMMEL_API_CREDIT_STATE = f.paths.state;
  assert.equal(f.call().reserved_usd, '0.500000');
});

test('deleted initialized ledger cannot erase already reserved credit', () => {
  const f = fixture(); f.call('reserve', ['--id', 'job', '--usd', '1']);
  rmSync(f.paths.state);
  assert.equal(f.call('reserve', ['--id', 'new', '--usd', '1']).verdict, 'BANK-UNKNOWN');
});

test('deleting both the ledger and its adjacent sentinel still refuses', () => {
  const f = fixture(); f.call('reserve', ['--id', 'job', '--usd', '1']);
  rmSync(f.paths.state); rmSync(`${f.paths.state}.initialized`);
  assert.equal(f.call('reserve', ['--id', 'new', '--usd', '1']).verdict, 'BANK-UNKNOWN');
  assert.equal(f.call().reason, 'missing-initialized-ledger');
});

test('ledger path is pinned by the config: env override or HOME cannot select another ledger', () => {
  const f = fixture(); f.call('reserve', ['--id', 'job', '--usd', '1']);
  f.env.HIMMEL_API_CREDIT_STATE = join(f.dir, 'other-ledger.json');
  assert.equal(f.call().reason, 'ledger-path-mismatch');
  delete f.env.HIMMEL_API_CREDIT_STATE; f.env.HOME = join(f.dir, 'elsewhere');
  assert.equal(f.call().reserved_usd, '1.000000');
  delete f.config.ledger_path; f.save();
  assert.equal(f.call().reason, 'ledger-path-required');
});

test('zero-cost verified completion releases unknown reservation without grant refill', () => {
  const f = fixture(); f.call('reserve', ['--id', 'job', '--usd', '1']);
  f.call('unknown', ['--id', 'job']);
  assert.equal(f.call('settle', ['--id', 'job', '--usd', '0', '--completion', 'verified']).verdict, 'PROCEED');
  assert.equal(f.call().available_est_usd, '1.000000');
  assert.equal(f.call('reserve', ['--id', 'job', '--usd', '1']).verdict, 'BANK-UNKNOWN');
});

test('corrupt job record cannot silently disappear from totals', () => {
  const f = fixture(); f.call('reserve', ['--id', 'job', '--usd', '1']);
  const state = JSON.parse(readFileSync(f.paths.state));
  state.accounts.A.jobs.job.status = 'lost';
  writeFileSync(f.paths.state, JSON.stringify(state));
  assert.equal(f.call().verdict, 'BANK-UNKNOWN');
});

test('orphan or busy transaction lock fails closed without reclamation', () => {
  const f = fixture(); mkdirSync(`${f.paths.state}.lock`); f.env.HIMMEL_API_LOCK_WAIT_MS = '100';
  assert.equal(f.call('reserve', ['--id', 'job', '--usd', '1']).verdict, 'BANK-UNKNOWN');
});

test('simultaneous last-dollar reservations can admit exactly one at most', async () => {
  const f = fixture();
  const run = (id) => new Promise((resolve, reject) => {
    const p = spawn(process.execPath, f.args('reserve', ['--id', id, '--usd', '1']), { env: f.env });
    let out = ''; p.stdout.on('data', (b) => { out += b; }); p.on('error', reject);
    p.on('close', (code) => { if (code !== 0) reject(new Error(`child ${code}`)); else resolve(JSON.parse(out)); });
  });
  const results = await Promise.all([run('one'), run('two')]);
  assert.equal(results.filter((r) => r.verdict === 'PROCEED').length, 1);
  assert.equal(f.call().reserved_usd, '1.000000');
  assert.equal(f.call().available_est_usd, '0.000000');
});

test('bank read prints API row and does not use native producer', () => {
  const f = fixture();
  writeFileSync(join(f.dir, 'ps'), '#!/bin/bash\nexit 0\n', { mode: 0o700 });
  const r = spawnSync('bash', [BANK], { encoding: 'utf8', env: {
    ...f.env, HIMMEL_FLEET_CAP: '4', HIMMEL_FLEET_SLOTS: join(f.dir, 'slots'),
    FLEET_PS_CMD: join(f.dir, 'ps'), FLEET_PROC: f.dir, CADENCE_USAGE_LANE: 'api',
    CADENCE_USAGE_LEDGER: join(f.dir, 'bank-ledger'), CADENCE_USAGE_SKIP_REFRESH: '1',
    CADENCE_USAGE_PRODUCER: join(f.dir, 'must-not-run'),
  } });
  assert.equal(r.status, 0, r.stderr);
  assert.equal(r.stdout.trim(), 'PROCEED');
  assert.match(r.stderr, /api:A.*grant-cycle=cycle-a.*available-est=1\.000000/);
});

test('an operator snapshot two hours old still admits within the cap', () => {
  const f = fixture();
  f.snapshot.accounts.A.starts_at = f.now - 100000;
  f.snapshot.accounts.A.observed_at = f.now - 7200;
  f.save();
  assert.equal(f.call().verdict, 'PROCEED');
  assert.equal(f.call('reserve', ['--id', 'old', '--usd', '0.50']).verdict, 'PROCEED');
  assert.equal(f.call().available_est_usd, '0.500000');
});

test('a stale operator reading still derives remaining credit from the ledger and refuses at zero', () => {
  const f = fixture();
  f.snapshot.accounts.A.starts_at = f.now - 200000;
  f.snapshot.accounts.A.observed_at = f.now - 86400;
  f.save();
  assert.equal(f.call('reserve', ['--id', 'a', '--usd', '1.00']).verdict, 'PROCEED');
  const over = f.call('reserve', ['--id', 'b', '--usd', '0.01']);
  assert.equal(over.verdict, 'SKIPPED-BANK');
  assert.equal(over.reason, 'insufficient-headroom');
});

test('twenty parallel reserves all succeed under the cap and the next one over it refuses', async () => {
  const f = fixture();
  f.config.accounts.A.cap_usd = '0.20';
  f.save();
  const run = (id) => new Promise((resolve, reject) => {
    const p = spawn(process.execPath, f.args('reserve', ['--id', id, '--usd', '0.01']), { env: f.env });
    let out = ''; p.stdout.on('data', (b) => { out += b; }); p.on('error', reject);
    p.on('close', (code) => { if (code !== 0) reject(new Error(`child ${code}`)); else resolve(JSON.parse(out)); });
  });
  const results = await Promise.all(Array.from({ length: 20 }, (_, i) => run(`p${i}`)));
  assert.deepEqual(results.map((r) => r.verdict), Array(20).fill('PROCEED'), JSON.stringify(results));
  const over = f.call('reserve', ['--id', 'p20', '--usd', '0.01']);
  assert.equal(over.verdict, 'SKIPPED-BANK');
  assert.equal(over.reason, 'insufficient-headroom');
  assert.equal(f.call().reserved_usd, '0.200000');
});

test('an API launch does not move the subscription FLEET count and is not capped by it or by any api cap', () => {
  const f = fixture();
  mkdirSync(join(f.dir, '.himmel'));
  writeFileSync(join(f.dir, '.himmel', 'config.json'), JSON.stringify({ policy: { HIMMEL_FLEET_CAP: 1 } }));
  const launch = (job) => bankApi(f, {
    HIMMEL_API_LANE: 'on', HIMMEL_POLICY_FOLLOWS_HOME: '1',
    CADENCE_USAGE_WORKER: `claude-api:${job}`, CADENCE_USAGE_CALLER_PID: String(process.pid),
  });
  const one = launch('j1');
  assert.equal(one.stdout.trim(), 'PROCEED', one.stderr);
  assert.match(one.stderr, /FLEET native=0 claudex=0 openrouter=0 reserved=0 total=0\/1/);
  const two = launch('j2');
  assert.equal(two.stdout.trim(), 'PROCEED', two.stderr);
  assert.match(two.stderr, /FLEET native=0 claudex=0 openrouter=0 reserved=0 total=0\/1/);
  for (const job of ['j3', 'j4', 'j5', 'j6', 'j7', 'j8', 'j9', 'j10', 'j11', 'j12']) {
    const r = launch(job);
    assert.equal(r.stdout.trim(), 'PROCEED', `${job}: ${r.stderr}`);
    assert.doesNotMatch(r.stderr, /own cap/);
  }
});

const FIXTURE_KEY = 'fixture-admin-key-not-real';
function costStub(pages, seen = []) {
  let i = 0;
  const fn = async (url, init) => {
    seen.push({ url: String(url), headers: init.headers });
    const body = pages[Math.min(i++, pages.length - 1)];
    return { ok: body !== null, status: body === null ? 401 : 200, json: async () => body };
  };
  return fn;
}
const bucket = (...cents) => ({ starting_at: '2026-10-01T00:00:00Z', ending_at: '2026-10-02T00:00:00Z',
  results: cents.map((amount) => ({ amount, currency: 'USD', description: null })) });

test('pull derives remaining from cost-report spend since the grant start, across pages', async () => {
  const f = fixture();
  const { pullSnapshot } = await import('./api-credit-state.mjs');
  const seen = [];
  const env = { ...f.env, ANTHROPIC_ORG_A_KEY: FIXTURE_KEY };
  const r = await pullSnapshot(env, 'A', { fetchImpl: costStub([
    { data: [bucket('50', '25.5')], has_more: true, next_page: 'page_2' },
    { data: [bucket('4.5')], has_more: false, next_page: null },
  ], seen) });
  assert.equal(r.verdict, 'PROCEED', JSON.stringify(r));
  assert.equal(r.remaining_usd, '1.200000');
  const row = JSON.parse(readFileSync(f.paths.snapshot)).accounts.A;
  assert.equal(row.source, 'operator-console-snapshot');
  assert.equal(row.pulled_at, row.observed_at);
  assert.equal(row.remaining_usd, '1.200000');
  assert.equal(seen.length, 2);
  const first = new URL(seen[0].url);
  assert.equal(first.origin + first.pathname, 'https://api.anthropic.com/v1/organizations/cost_report');
  assert.equal(first.searchParams.get('starting_at'), new Date((f.now - 1000) * 1000).toISOString().replace('.000Z', 'Z'));
  assert.equal(new URL(seen[1].url).searchParams.get('page'), 'page_2');
  assert.equal(seen[0].headers['x-api-key'], FIXTURE_KEY);
  assert.equal(JSON.stringify(r).includes(FIXTURE_KEY), false);
  assert.equal(f.call().verdict, 'PROCEED');
});

test('pull reads the key from a dotenv file, and spend over the grant leaves nothing', async () => {
  const f = fixture();
  const { pullSnapshot } = await import('./api-credit-state.mjs');
  const dotenv = join(f.dir, 'dotenv');
  writeFileSync(dotenv, `OTHER=1\nANTHROPIC_ORG_A_KEY="${FIXTURE_KEY}"\n`);
  const seen = [];
  const r = await pullSnapshot({ ...f.env, HIMMEL_DOTENV_FILE: dotenv }, 'A', {
    fetchImpl: costStub([{ data: [bucket('20000')], has_more: false, next_page: null }], seen) });
  assert.equal(r.verdict, 'PROCEED', JSON.stringify(r));
  assert.equal(seen[0].headers['x-api-key'], FIXTURE_KEY);
  assert.equal(r.remaining_usd, '0.000000');
  assert.equal(f.call().verdict, 'SKIPPED-BANK');
});

test('a failed pull names the HTTP status or the network failure, never the key', async () => {
  const f = fixture();
  const { pullSnapshot } = await import('./api-credit-state.mjs');
  const env = { ...f.env, ANTHROPIC_ORG_A_KEY: FIXTURE_KEY };
  const denied = await pullSnapshot(env, 'A', { fetchImpl: costStub([null]) });
  assert.equal(denied.reason, 'cost-report-unavailable');
  assert.equal(denied.detail, 'http-401');
  const forbidden = await pullSnapshot(env, 'A', { fetchImpl: async () => ({ ok: false, status: 403, json: async () => ({}) }) });
  assert.match(forbidden.detail, /^http-403: .*Admin API key.*individual Console accounts/);
  const down = await pullSnapshot(env, 'A', { fetchImpl: async () => { throw new Error(`boom ${FIXTURE_KEY}`); } });
  assert.equal(down.reason, 'cost-report-unavailable');
  assert.equal(down.detail, 'network');
  assert.equal(JSON.stringify([denied, forbidden, down]).includes(FIXTURE_KEY), false);
});

test('pull failures leave the snapshot untouched and never echo the key', async () => {
  const f = fixture();
  const { pullSnapshot } = await import('./api-credit-state.mjs');
  const before = readFileSync(f.paths.snapshot, 'utf8');
  const env = { ...f.env, ANTHROPIC_ORG_A_KEY: FIXTURE_KEY };
  const unauthorized = await pullSnapshot(env, 'A', { fetchImpl: costStub([null]) });
  assert.equal(unauthorized.verdict, 'BANK-UNKNOWN');
  assert.equal(unauthorized.reason, 'cost-report-unavailable');
  const thrown = await pullSnapshot(env, 'A', { fetchImpl: async () => { throw new Error(`boom ${FIXTURE_KEY}`); } });
  assert.equal(thrown.reason, 'cost-report-unavailable');
  assert.equal(JSON.stringify(thrown).includes(FIXTURE_KEY), false);
  const nokey = await pullSnapshot({ ...f.env, HIMMEL_DOTENV_FILE: join(f.dir, 'absent') }, 'A', { fetchImpl: costStub([]) });
  assert.equal(nokey.reason, 'admin-key-missing');
  const bad = await pullSnapshot(env, 'A', { fetchImpl: costStub([{ data: [{ results: [{ amount: 'x', currency: 'USD' }] }], has_more: false }]) });
  assert.equal(bad.verdict, 'BANK-UNKNOWN');
  const noFlag = await pullSnapshot(env, 'A', { fetchImpl: costStub([{ data: [bucket('10')] }]) });
  assert.equal(noFlag.reason, 'invalid-cost-report');
  assert.equal(readFileSync(f.paths.snapshot, 'utf8'), before);
  const seenInit = [];
  await pullSnapshot(env, 'A', { fetchImpl: async (u, init) => { seenInit.push(init); return { ok: true, json: async () => ({ data: [], has_more: false }) }; } });
  assert.equal(seenInit[0].redirect, 'error');
});

test('a pull that reports more credit than the row holds keeps the smaller figure', async () => {
  const f = fixture();
  f.snapshot.accounts.A.remaining_usd = '1.00'; f.save();
  const { pullSnapshot } = await import('./api-credit-state.mjs');
  const env = { ...f.env, ANTHROPIC_ORG_A_KEY: FIXTURE_KEY };
  const r = await pullSnapshot(env, 'A', { fetchImpl: costStub([{ data: [bucket('50')], has_more: false, next_page: null }]) });
  assert.equal(r.remaining_usd, '1.000000', JSON.stringify(r));
  assert.equal(JSON.parse(readFileSync(f.paths.snapshot)).accounts.A.remaining_usd, '1.000000');
});

test('a reading or watermark that lands while the pull is in flight refuses the pull', async () => {
  const f = fixture();
  const { pullSnapshot } = await import('./api-credit-state.mjs');
  const env = { ...f.env, ANTHROPIC_ORG_A_KEY: FIXTURE_KEY };
  const fetchImpl = async () => {
    f.snapshot.accounts.A.remaining_usd = '1.50'; f.save();
    return { ok: true, status: 200, json: async () => ({ data: [bucket('10')], has_more: false, next_page: null }) };
  };
  const r = await pullSnapshot(env, 'A', { fetchImpl });
  assert.equal(r.verdict, 'BANK-UNKNOWN');
  assert.equal(r.reason, 'grant-changed');
  assert.equal(JSON.parse(readFileSync(f.paths.snapshot)).accounts.A.remaining_usd, '1.50');
});

test('an empty HIMMEL_API_LOCK_WAIT_MS falls back to the default wait', () => {
  const f = fixture(); f.env.HIMMEL_API_LOCK_WAIT_MS = '';
  const lock = `${f.paths.state}.lock`; mkdirSync(lock);
  const releaser = spawn('sh', ['-c', `sleep 0.3; rmdir '${lock}'`]);
  const r = f.call('reserve', ['--id', 'job', '--usd', '1']);
  releaser.kill();
  assert.equal(r.verdict, 'PROCEED', JSON.stringify(r));
});

const iso = (t) => new Date(t * 1000).toISOString().replace('.000Z', 'Z');

test('the default reset date of both grants is 2026-11-01T00:00:00Z', async () => {
  const { GRANT_RESET_AT } = await import(SUT);
  assert.deepEqual(GRANT_RESET_AT, { A: '2026-11-01T00:00:00Z', B: '2026-11-01T00:00:00Z' });
});

test('the reset date caps a later expiry on the snapshot row', () => {
  const f = fixture();
  f.snapshot.accounts.A.expires_at = f.now + 9 * 86400;
  f.config.accounts.A.reset_at = iso(f.now + 1800);
  f.save();
  assert.equal(f.call().expires_at, f.now + 1800);
});

test('auto routing ranks by the reset date, a tie going to A', () => {
  const f = fixture();
  f.snapshot.accounts.A.expires_at = f.now + 9 * 86400;
  f.snapshot.accounts.B.expires_at = f.now + 5 * 86400;
  f.config.accounts.A.reset_at = iso(f.now + 3600);
  f.config.accounts.B.reset_at = iso(f.now + 3600);
  f.save();
  const pick = JSON.parse(spawnSync(process.execPath, [SUT, 'pick', '--usd', '0.01'], { env: f.env, encoding: 'utf8' }).stdout);
  assert.equal(pick.account, 'A');
});

test('after the reset date the old grant refuses, and a grant starting on it is a fresh cycle', () => {
  const f = fixture();
  f.snapshot.accounts.A.starts_at = f.now - 7200;
  f.snapshot.accounts.A.expires_at = f.now + 9 * 86400;
  f.config.accounts.A.reset_at = iso(f.now - 3600);
  f.save();
  const old = f.call();
  assert.equal(old.verdict, 'SKIPPED-BANK');
  assert.equal(old.reason, 'expired-grant');
  f.snapshot.accounts.A.starts_at = f.now - 1800;
  f.save();
  assert.equal(f.call().verdict, 'PROCEED');
});

test('a malformed reset_at refuses', () => {
  const f = fixture();
  f.config.accounts.A.reset_at = '2026-11-01';
  f.save();
  assert.equal(f.call().verdict, 'BANK-UNKNOWN');
});

function ageJob(f, id, ageSeconds) {
  const ledger = JSON.parse(readFileSync(f.paths.state, 'utf8'));
  const job = ledger.accounts.A.jobs[id];
  if (ageSeconds === null) delete job.reserved_at; else job.reserved_at = f.now - ageSeconds;
  writeFileSync(f.paths.state, JSON.stringify(ledger));
}

test('a reservation older than the call timeout is released, a younger one is kept', () => {
  const f = fixture(); f.env.HIMMEL_API_CALL_TIMEOUT_S = '3600';
  f.call('reserve', ['--id', 'dead', '--usd', '0.30']);
  f.call('reserve', ['--id', 'live', '--usd', '0.20']);
  ageJob(f, 'dead', 7200); ageJob(f, 'live', 60);
  const row = f.call();
  assert.equal(row.reserved_usd, '0.200000');
  assert.equal(row.available_est_usd, '0.800000');
  assert.equal(f.call('reserve', ['--id', 'dead', '--usd', '0.01']).reason, 'duplicate-job');
});

test('a reservation is swept on the timeout it was made with, not the status caller\'s', () => {
  const f = fixture(); f.env.HIMMEL_API_CALL_TIMEOUT_S = '7200';
  f.call('reserve', ['--id', 'long', '--usd', '0.30']);
  ageJob(f, 'long', 5000);
  f.env.HIMMEL_API_CALL_TIMEOUT_S = '3600';
  assert.equal(f.call().reserved_usd, '0.300000');
  ageJob(f, 'long', 8000);
  assert.equal(f.call().reserved_usd, '0.000000');
});

test('a reservation is kept through the launcher\'s five-second kill grace after its timeout', () => {
  const f = fixture(); f.env.HIMMEL_API_CALL_TIMEOUT_S = '3600';
  f.call('reserve', ['--id', 'stopping', '--usd', '0.30']);
  ageJob(f, 'stopping', 3603);
  assert.equal(f.call().reserved_usd, '0.300000');
  ageJob(f, 'stopping', 3606);
  assert.equal(f.call().reserved_usd, '0.000000');
});

test('an unknown or pre-timestamp reservation is released once past the timeout', () => {
  const f = fixture(); f.env.HIMMEL_API_CALL_TIMEOUT_S = '3600';
  f.call('reserve', ['--id', 'lost', '--usd', '0.30']); f.call('unknown', ['--id', 'lost']);
  f.call('reserve', ['--id', 'legacy', '--usd', '0.20']);
  ageJob(f, 'lost', 7200); ageJob(f, 'legacy', null);
  assert.equal(f.call().reserved_usd, '0.000000');
  assert.equal(f.call('reserve', ['--id', 'next', '--usd', '1.00']).verdict, 'PROCEED');
});

test('auto routing proceeds on an operator snapshot older than 24 h while it shows headroom, and a fresh account still wins', () => {
  const f = fixture();
  for (const a of ['A', 'B']) { f.snapshot.accounts[a].starts_at = f.now - 400000; f.snapshot.accounts[a].observed_at = f.now - 90000; }
  f.save();
  const pick = () => JSON.parse(spawnSync(process.execPath, [SUT, 'pick', '--usd', '0.01'], { env: f.env, encoding: 'utf8' }).stdout);
  const stale = pick();
  assert.equal(stale.verdict, 'PROCEED');
  assert.equal(stale.snapshot_stale, true);
  assert.equal(stale.account, 'A');
  f.snapshot.accounts.B.observed_at = f.now - 3600;
  f.save();
  const fresh = pick();
  assert.equal(fresh.account, 'B');
  assert.notEqual(fresh.snapshot_stale, true);
});

const pickUsd = (f, usd, env = f.env) => JSON.parse(spawnSync(process.execPath, [SUT, 'pick', '--usd', usd], { env, encoding: 'utf8' }).stdout);

test('a stale reading never blocks the auto route; the caps and a fresh empty reading still do', () => {
  const f = fixture();
  for (const a of ['A', 'B']) {
    Object.assign(f.snapshot.accounts[a], { starts_at: f.now - 400000, observed_at: f.now - 90000, remaining_usd: '0.00' });
  }
  f.save();
  const stale = pickUsd(f, '0.01');
  assert.equal(stale.verdict, 'PROCEED');
  assert.equal(stale.snapshot_unknown, true);
  assert.equal(stale.account, 'A');
  assert.equal(pickUsd(f, '1.50').account, 'B');
  for (const a of ['A', 'B']) f.snapshot.accounts[a].observed_at = f.now;
  f.save();
  assert.equal(pickUsd(f, '0.01').verdict, 'SKIPPED-BANK');
});

test('with an old reading no estimate refuses a start; the pick and the reserve carry over_estimate', () => {
  const f = fixture();
  for (const a of ['A', 'B']) Object.assign(f.snapshot.accounts[a], { starts_at: f.now - 400000, observed_at: f.now - 90000 });
  f.save();
  const roomy = pickUsd(f, '0.01');
  assert.notEqual(roomy.over_estimate, true);
  const big = pickUsd(f, '2.50');
  assert.equal(big.verdict, 'PROCEED');
  assert.equal(big.over_estimate, true);
  assert.equal(big.snapshot_stale, true);
  const reserveEnv = { ...f.env, HIMMEL_API_ACCOUNT: big.account, HIMMEL_API_SNAPSHOT_OPTIONAL: '1' };
  const reserve = (id) => JSON.parse(spawnSync(process.execPath, [SUT, 'reserve', '--id', id, '--usd', '2.50'], { env: reserveEnv, encoding: 'utf8' }).stdout);
  assert.equal(reserve('r1').verdict, 'PROCEED');
  const second = reserve('r2');
  assert.equal(second.verdict, 'PROCEED');
  assert.equal(second.over_estimate, true);
  const explicit = JSON.parse(spawnSync(process.execPath, [SUT, 'reserve', '--id', 'r3', '--usd', '2.50'], { env: { ...f.env, HIMMEL_API_ACCOUNT: big.account }, encoding: 'utf8' }).stdout);
  assert.notEqual(explicit.verdict, 'PROCEED');
});

test('an over-estimate pick prefers the unmarked account over one marked credit-exhausted', () => {
  const f = fixture();
  for (const a of ['A', 'B']) Object.assign(f.snapshot.accounts[a], { starts_at: f.now - 400000, observed_at: f.now - 90000 });
  f.save();
  const marked = spawnSync(process.execPath, [SUT, 'exhausted'], { env: { ...f.env, HIMMEL_API_ACCOUNT: 'B' }, encoding: 'utf8' });
  assert.equal(marked.status, 0, marked.stderr);
  const r = pickUsd(f, '2.50');
  assert.equal(r.verdict, 'PROCEED');
  assert.equal(r.account, 'A');
  assert.equal(r.over_estimate, true);
});

test('a fresh reading with too little left still refuses a start', () => {
  const f = fixture();
  for (const a of ['A', 'B']) Object.assign(f.snapshot.accounts[a], { observed_at: f.now, remaining_usd: '0.20' });
  f.save();
  assert.equal(pickUsd(f, '0.50').verdict, 'SKIPPED-BANK');
  assert.equal(pickUsd(f, '0.10').verdict, 'PROCEED');
});

test('a missing snapshot, a missing row and an aged-out automatic snapshot all route on the ledger', () => {
  const cases = {
    'file missing': (f) => rmSync(f.paths.snapshot),
    'row missing': (f) => { f.snapshot.accounts = {}; f.save(); },
    'aged-out automatic': (f) => { for (const a of ['A', 'B']) Object.assign(f.snapshot.accounts[a], { source: 'automatic-snapshot', starts_at: f.now - 7200, observed_at: f.now - 3600 }); f.save(); },
  };
  for (const [name, mutate] of Object.entries(cases)) {
    const f = fixture();
    mutate(f);
    const r = pickUsd(f, '0.01');
    assert.equal(r.verdict, 'PROCEED', `${name}: ${JSON.stringify(r)}`);
    assert.equal(r.snapshot_unknown, true, name);
  }
});

const expireGrant = (f, ...accounts) => {
  for (const a of accounts) Object.assign(f.snapshot.accounts[a], { starts_at: f.now - 4000, expires_at: f.now - 10 });
  f.save();
};

test('pick never answers PROCEED for an account whose status reads expired-grant', () => {
  const f = fixture();
  expireGrant(f, 'A');
  assert.equal(f.call().reason, 'expired-grant');
  delete f.snapshot.accounts.B; f.save();
  const r = pickUsd(f, '0.01');
  assert.equal(r.verdict, 'PROCEED', JSON.stringify(r));
  assert.equal(r.account, 'B');
  const only = pickOnly(f, '0.01', 'A');
  assert.notEqual(only.verdict, 'PROCEED', JSON.stringify(only));
});

test('with every account expired, pick refuses with no account', () => {
  const f = fixture();
  expireGrant(f, 'A', 'B');
  const r = pickUsd(f, '0.01');
  assert.equal(r.verdict, 'SKIPPED-BANK', JSON.stringify(r));
  assert.equal(r.reason, 'no-account-with-headroom');
  assert.equal(r.account, undefined);
});

test('an expired grant also refuses a reserve under optional routing', () => {
  const f = fixture();
  expireGrant(f, 'A');
  const r = JSON.parse(spawnSync(process.execPath, [SUT, 'reserve', '--id', 'j1', '--usd', '0.01'],
    { env: { ...f.env, HIMMEL_API_SNAPSHOT_OPTIONAL: '1' }, encoding: 'utf8' }).stdout);
  assert.equal(r.verdict, 'SKIPPED-BANK', JSON.stringify(r));
  assert.equal(r.reason, 'expired-grant');
});

test('a snapshot flagged unverified or discrepant never routes on the ledger, whatever else is malformed in it', () => {
  const flags = { discrepancy: { discrepancy: true }, 'not exclusive': { exclusive_org: false }, 'unknown source': { source: 'hand-edited' },
    'exclusive flag absent': { exclusive_org: undefined }, 'discrepancy flag absent': { discrepancy: undefined },
    'source absent': { source: undefined }, 'discrepancy wrong shape': { discrepancy: 'no' } };
  for (const [name, flag] of Object.entries(flags)) {
    const f = fixture();
    Object.assign(f.snapshot.accounts.A, flag, { remaining_usd: 'abc' });
    Object.assign(f.snapshot.accounts.B, flag, { remaining_usd: 'abc' });
    f.save();
    const r = pickUsd(f, '0.01');
    assert.notEqual(r.verdict, 'PROCEED', `${name}: ${JSON.stringify(r)}`);
  }
});

test('the optional-snapshot flag lets reserve run with no snapshot; an explicit call still refuses', () => {
  const f = fixture();
  rmSync(f.paths.snapshot);
  const run = (env) => JSON.parse(spawnSync(process.execPath, [SUT, 'reserve', '--id', 'j1', '--usd', '0.50'], { env, encoding: 'utf8' }).stdout);
  assert.notEqual(run(f.env).verdict, 'PROCEED');
  const r = run({ ...f.env, HIMMEL_API_SNAPSHOT_OPTIONAL: '1' });
  assert.equal(r.verdict, 'PROCEED');
  assert.equal(r.source, 'ledger-only');
  assert.equal(r.reserved_usd, '0.500000');
});

test('an account marked exhausted is skipped, returns after an hour or a newer reading, and still serves when it is the only one', () => {
  const f = fixture();
  for (const a of ['A', 'B']) f.snapshot.accounts[a].observed_at = f.now - 200;
  f.save();
  const mark = (account) => JSON.parse(spawnSync(process.execPath, [SUT, 'exhausted'], { env: { ...f.env, HIMMEL_API_ACCOUNT: account }, encoding: 'utf8' }).stdout);
  const setAt = (account, at) => {
    const ledger = JSON.parse(readFileSync(f.paths.state, 'utf8'));
    ledger.accounts[account].exhausted_at = at;
    writeFileSync(f.paths.state, JSON.stringify(ledger));
  };
  assert.equal(pickUsd(f, '0.01').account, 'A');
  assert.equal(mark('A').verdict, 'PROCEED');
  assert.equal(pickUsd(f, '0.01').account, 'B');
  assert.equal(mark('B').verdict, 'PROCEED');
  setAt('A', f.now - 100); setAt('B', f.now - 50);
  assert.equal(pickUsd(f, '0.01').account, 'A');
  setAt('A', f.now - 50); setAt('B', f.now - 100);
  assert.equal(pickUsd(f, '0.01').account, 'B');
  setAt('A', f.now - 4000); setAt('B', f.now - 50);
  assert.equal(pickUsd(f, '0.01').account, 'A');
  f.snapshot.accounts.B.observed_at = f.now - 10;
  f.save();
  setAt('A', f.now - 50);
  assert.equal(pickUsd(f, '0.01').account, 'B');
  assert.equal(JSON.parse(readFileSync(f.paths.state, 'utf8')).accounts.A.discrepancy, false);
});

test('the bank line shows the snapshot age and flags one past 24 h', () => {
  const f = fixture();
  f.snapshot.accounts.A.starts_at = f.now - 400000;
  f.snapshot.accounts.A.observed_at = f.now - 90000;
  f.save();
  const r = spawnSync(process.execPath, [SUT, 'status'], { env: { ...f.env, HIMMEL_API_CREDIT_FORMAT: 'bank' }, encoding: 'utf8' });
  assert.match(r.stderr, /age=9000\d .*stale-snapshot/);
  assert.equal(r.stdout.trim(), 'PROCEED');
});

function withC(f) {
  f.config.accounts.C = { organization_id: 'org-c', cycle_id: 'cycle-c', cap_usd: '200.00', reset_at: FAR_RESET };
  f.snapshot.accounts.C = { ...f.snapshot.accounts.A, organization_id: 'org-c', cycle_id: 'cycle-c', grant_usd: '200.00', remaining_usd: '200.00', expires_at: f.now + 60 };
  f.save();
}

test('one account row outside the account set (E) refuses every pick with invalid-account-config; C and D rows do not', () => {
  const f = fixture();
  withC(f);
  withD(f);
  assert.equal(pickUsd(f, '0.01').verdict, 'PROCEED');
  f.config.accounts.E = { organization_id: 'org-e', cycle_id: 'cycle-e', cap_usd: '1.00', reset_at: FAR_RESET };
  f.save();
  assert.deepEqual(pickUsd(f, '0.01'), { verdict: 'BANK-UNKNOWN', reason: 'invalid-account-config' });
});

function withD(f) {
  f.config.accounts.D = { organization_id: 'org-d', cycle_id: 'cycle-d', cap_usd: '50.00', reset_at: FAR_RESET };
  f.snapshot.accounts.D = { ...f.snapshot.accounts.A, organization_id: 'org-d', cycle_id: 'cycle-d', grant_usd: '50.00', remaining_usd: '50.00', expires_at: f.now + 30 };
  f.save();
}

test('account D reports its own cap by the explicit name; E is account-required', () => {
  const f = fixture();
  withD(f);
  const run = (account) => spawnSync(process.execPath, [SUT, 'status', '--usd', '1'], { env: { ...f.env, HIMMEL_API_ACCOUNT: account }, encoding: 'utf8' });
  const d = run('D');
  assert.equal(d.status, 0, d.stderr);
  assert.equal(JSON.parse(d.stdout).verdict, 'PROCEED');
  assert.equal(JSON.parse(run('E').stdout).reason, 'account-required');
});

test('auto ranks D like A, B and C: a funded D that expires first wins, and --only B,D answers D', () => {
  const f = fixture();
  withC(f);
  withD(f);
  const pick = (...extra) => JSON.parse(spawnSync(process.execPath, [SUT, 'pick', '--usd', '0.01', ...extra], { env: f.env, encoding: 'utf8' }).stdout);
  assert.equal(pick().account, 'D');
  assert.equal(pick('--only', 'B,D').account, 'D');
  f.snapshot.accounts.D.remaining_usd = '0';
  f.save();
  assert.equal(pick().account, 'C');
});

test('account C reports its own 200.00 cap by the explicit name', () => {
  const f = fixture();
  withC(f);
  const r = spawnSync(process.execPath, [SUT, 'status', '--usd', '1'], { env: { ...f.env, HIMMEL_API_ACCOUNT: 'C' }, encoding: 'utf8' });
  assert.equal(r.status, 0, r.stderr);
  assert.equal(JSON.parse(r.stdout).verdict, 'PROCEED');
});

test('auto ranks C like A and B: the earliest-expiring funded account wins, an empty C does not', () => {
  const f = fixture();
  withC(f);
  const pick = (budget) => spawnSync(process.execPath, [SUT, 'pick', '--usd', budget], { env: f.env, encoding: 'utf8' });
  assert.equal(JSON.parse(pick('0.01').stdout).account, 'C');
  f.snapshot.accounts.C.remaining_usd = '0';
  f.save();
  const r = pick('0.01');
  assert.equal(r.status, 0, r.stderr);
  assert.ok(['A', 'B'].includes(JSON.parse(r.stdout).account), r.stdout);
});

const pickOnly = (f, usd, only) => JSON.parse(spawnSync(process.execPath, [SUT, 'pick', '--usd', usd, ...(only ? ['--only', only] : [])], { env: f.env, encoding: 'utf8' }).stdout);

test('pick --only B returns B although A expires first; with no --only A still wins', () => {
  const f = fixture();
  f.snapshot.accounts.B.expires_at = f.now + 7200;
  f.save();
  assert.equal(pickOnly(f, '0.01').account, 'A');
  assert.equal(pickOnly(f, '0.01', 'B').account, 'B');
  assert.equal(pickOnly(f, '0.01', 'B,A').account, 'A');
});

test('pick --only C with no C row is no-role-account-configured, never A or B', () => {
  const f = fixture();
  assert.deepEqual(pickOnly(f, '0.01', 'C'), { verdict: 'SKIPPED-BANK', reason: 'no-role-account-configured' });
});

test('a stale B short of the budget still answers B for a role mapped to B, never A', () => {
  const f = fixture();
  f.config.accounts.A.cap_usd = '5.00';
  f.snapshot.accounts.A.grant_usd = '5.00';
  f.snapshot.accounts.A.remaining_usd = '5.00';
  Object.assign(f.snapshot.accounts.B, { starts_at: f.now - 400000, observed_at: f.now - 90000 });
  f.save();
  assert.equal(pickOnly(f, '3.00').account, 'A');
  const r = pickOnly(f, '3.00', 'B');
  assert.equal(r.account, 'B');
  assert.equal(r.over_estimate, true);
});

test('a fresh B short of the budget is refused for a role mapped to B, never served by A', () => {
  const f = fixture();
  f.snapshot.accounts.B.remaining_usd = '0.20';
  f.save();
  assert.equal(pickOnly(f, '0.50').account, 'A');
  assert.equal(pickOnly(f, '0.50', 'B').verdict, 'SKIPPED-BANK');
});

test('pick --only with an unknown letter or a bare flag is invalid-arguments', () => {
  const f = fixture();
  assert.deepEqual(pickOnly(f, '0.01', 'E'), { verdict: 'BANK-UNKNOWN', reason: 'invalid-arguments' });
  const r = spawnSync(process.execPath, [SUT, 'pick', '--usd', '0.01', '--only'], { env: f.env, encoding: 'utf8' });
  assert.deepEqual(JSON.parse(r.stdout), { verdict: 'BANK-UNKNOWN', reason: 'invalid-arguments' });
});

const accountsOut = (f) => {
  const r = spawnSync(process.execPath, [SUT, 'accounts'], { env: f.env, encoding: 'utf8' });
  assert.equal(r.status, 0, r.stderr);
  return JSON.parse(r.stdout);
};
const tagOf = (f, account = 'A') => accountsOut(f).find((x) => x.account === account);
const mark = (f, account = 'A') => spawnSync(process.execPath, [SUT, 'exhausted'], { env: { ...f.env, HIMMEL_API_ACCOUNT: account }, encoding: 'utf8' });

test('the accounts CLI tags a funded fresh account room and absent C and D not configured', () => {
  const f = fixture();
  const rows = accountsOut(f);
  assert.deepEqual(rows.map((x) => x.account), ['A', 'B', 'C', 'D']);
  assert.deepEqual(rows[0], { account: 'A', configured: true, cap_usd: '1.000000', tag: 'room', key: 'none' });
  assert.deepEqual(rows[2], { account: 'C', configured: false, cap_usd: null, tag: 'not configured', key: 'none' });
  assert.deepEqual(rows[3], { account: 'D', configured: false, cap_usd: null, tag: 'not configured', key: 'none' });
});

const keyWithUnprintedFifthFromEnd = (l) => `sk-ant-dummy-account-${l.toLowerCase()}-key-0000^${l}k4w`;
const writeKey = (f, l, key = keyWithUnprintedFifthFromEnd(l)) => writeFileSync(join(f.dir, `key-${l}.env`), `ANTHROPIC_API_KEY=${key}\n`, { mode: 0o600 });

test('the accounts CLI shows each configured key as its last 4 characters, and key: none with no readable key', () => {
  const f = fixture();
  withC(f);
  withD(f);
  for (const l of ['A', 'C', 'D']) writeKey(f, l);
  const r = spawnSync(process.execPath, [SUT, 'accounts'], { env: f.env, encoding: 'utf8' });
  assert.equal(r.status, 0, r.stderr);
  const rows = JSON.parse(r.stdout);
  for (const l of ['A', 'C', 'D']) assert.equal(rows.find((x) => x.account === l).key, `...${l}k4w`, l);
  assert.equal(rows.find((x) => x.account === 'B').key, 'none');
  for (const text of [r.stdout, r.stderr]) {
    assert.ok(!text.includes('^'), 'the 5th character from the end of a key leaked');
    for (const l of ['A', 'C', 'D']) assert.ok(!text.includes(keyWithUnprintedFifthFromEnd(l).slice(0, -4)), `the head of key ${l} leaked`);
  }
});

test('a key file with no ANTHROPIC_API_KEY line or an empty value shows key: none', () => {
  const f = fixture();
  writeFileSync(join(f.dir, 'key-A.env'), 'OTHER=1\n', { mode: 0o600 });
  writeKey(f, 'B', '');
  const rows = accountsOut(f);
  assert.equal(rows.find((x) => x.account === 'A').key, 'none');
  assert.equal(rows.find((x) => x.account === 'B').key, 'none');
});

test('the accounts CLI tags a reading older than 24 h stale reading and a missing row no reading', () => {
  const f = fixture();
  Object.assign(f.snapshot.accounts.A, { starts_at: f.now - 400000, observed_at: f.now - 90000 });
  delete f.snapshot.accounts.B;
  f.save();
  assert.equal(tagOf(f, 'A').tag, 'stale reading');
  assert.equal(tagOf(f, 'B').tag, 'no reading');
});

test('the accounts CLI tags last resort, marked exhausted and no room', () => {
  const f = fixture();
  assert.equal(JSON.parse(spawnSync(process.execPath, [SUT, 'reserve', '--id', 'j1', '--usd', '1.00'], { env: f.env, encoding: 'utf8' }).stdout).verdict, 'PROCEED');
  Object.assign(f.snapshot.accounts.A, { starts_at: f.now - 400000, observed_at: f.now - 90000 });
  f.save();
  assert.equal(tagOf(f, 'A').tag, 'last resort');
  const g = fixture();
  assert.equal(mark(g, 'B').status, 0);
  assert.equal(tagOf(g, 'B').tag, 'marked exhausted');
  const h = fixture();
  h.snapshot.accounts.A.remaining_usd = '0';
  h.save();
  assert.equal(tagOf(h, 'A').tag, 'no room');
});

test('the accounts CLI tags an identity mismatch unknown and shows the reason', () => {
  const f = fixture();
  f.snapshot.accounts.A.organization_id = 'someone-else';
  f.save();
  const row = tagOf(f, 'A');
  assert.equal(row.tag, 'unknown');
  assert.equal(row.reason, 'identity-or-cycle-mismatch');
});

test('the accounts CLI output carries no organization, key or cycle id', () => {
  const f = fixture();
  f.config.accounts.A.key_id = 'key-secret-looking';
  f.save();
  const text = spawnSync(process.execPath, [SUT, 'accounts'], { env: f.env, encoding: 'utf8' }).stdout;
  for (const word of ['organization_id', 'key_id', 'cycle_id', 'org-a', 'cycle-a', 'key-secret-looking']) assert.ok(!text.includes(word), word);
});

test('the accounts CLI reports an unreadable account config with the reason the read returned', () => {
  const f = fixture();
  writeFileSync(f.paths.config, '{not json');
  assert.deepEqual(accountsOut(f), { accounts: 'unreadable', reason: 'unreadable-state' });
  f.config.accounts.E = { organization_id: 'org-e', cycle_id: 'cycle-e', cap_usd: '1.00' };
  f.save();
  assert.deepEqual(accountsOut(f), { accounts: 'unreadable', reason: 'invalid-account-config' });
});

const pickRows = (f, usd, only) => JSON.parse(spawnSync(process.execPath, [SUT, 'pick', '--usd', usd, '--only', only, '--rows'], { env: f.env, encoding: 'utf8' }).stdout);

test('pick --only A --rows on a corrupt ledger carries the row with BANK-UNKNOWN; without --rows the refusal is unchanged', () => {
  const f = fixture(); writeFileSync(f.paths.state, '{');
  const r = pickRows(f, '0.01', 'A');
  assert.notEqual(r.verdict, 'PROCEED', JSON.stringify(r));
  assert.deepEqual(r.rows, [{ account: 'A', verdict: 'BANK-UNKNOWN', reason: 'unreadable-state' }], JSON.stringify(r));
  assert.deepEqual(pickOnly(f, '0.01', 'A'), { verdict: 'SKIPPED-BANK', reason: 'no-account-with-headroom' });
});

test('a no-room refusal under --rows carries the row its own verdict', () => {
  const f = fixture();
  Object.assign(f.snapshot.accounts.A, { observed_at: f.now, remaining_usd: '0.00' });
  Object.assign(f.snapshot.accounts.B, { observed_at: f.now, remaining_usd: '0.20' });
  f.save();
  assert.deepEqual(pickRows(f, '0.50', 'A').rows, [{ account: 'A', verdict: 'SKIPPED-BANK', reason: 'insufficient-headroom' }]);
  const b = pickRows(f, '0.50', 'B,A');
  assert.equal(b.verdict, 'SKIPPED-BANK', JSON.stringify(b));
  assert.deepEqual(b.rows, [{ account: 'A', verdict: 'SKIPPED-BANK', reason: 'insufficient-headroom' }, { account: 'B', verdict: 'SKIPPED-BANK', reason: 'insufficient-headroom' }]);
});

const keyVerb = (f, verb, account = 'A') => spawnSync(process.execPath, [SUT, verb], { env: { ...f.env, HIMMEL_API_ACCOUNT: account }, encoding: 'utf8' });
const ledger = (f) => JSON.parse(readFileSync(f.paths.state, 'utf8'));

test('K1: key-rejected sets key_rejected_at on the account row and accounts tags it key rejected, ahead of marked exhausted', () => {
  const f = fixture();
  const r = keyVerb(f, 'key-rejected');
  assert.equal(r.status, 0, r.stderr);
  assert.equal(Number.isInteger(ledger(f).accounts.A.key_rejected_at), true);
  assert.equal(tagOf(f, 'A').tag, 'key rejected');
  assert.equal(tagOf(f, 'B').tag, 'room');
  assert.equal(mark(f, 'A').status, 0);
  assert.equal(tagOf(f, 'A').tag, 'key rejected');
});

test('K2: key-ok clears the mark, prints cleared, and the tag returns to the credit tag', () => {
  const f = fixture();
  assert.equal(keyVerb(f, 'key-rejected').status, 0);
  const r = keyVerb(f, 'key-ok');
  assert.equal(r.status, 0, r.stderr);
  assert.equal(r.stdout, 'cleared\n');
  assert.equal(Object.hasOwn(ledger(f).accounts.A, 'key_rejected_at'), false);
  assert.equal(tagOf(f, 'A').tag, 'room');
});

test('K3: key-ok with no mark prints none and leaves the ledger bytes and mtime unchanged', () => {
  const f = fixture();
  assert.equal(mark(f, 'A').status, 0);
  const before = readFileSync(f.paths.state);
  const mtime = statSync(f.paths.state).mtimeMs;
  const r = keyVerb(f, 'key-ok');
  assert.equal(r.status, 0, r.stderr);
  assert.equal(r.stdout, 'none\n');
  assert.deepEqual(readFileSync(f.paths.state), before);
  assert.equal(statSync(f.paths.state).mtimeMs, mtime);
  const g = fixture();
  assert.equal(keyVerb(g, 'key-ok').stdout, 'none\n');
  assert.equal(existsSync(g.paths.state), false);
});

test('K4: clear-exhausted removes the exhausted mark, prints cleared, and the tag returns to the credit tag', () => {
  const f = fixture();
  assert.equal(mark(f, 'A').status, 0);
  assert.equal(tagOf(f, 'A').tag, 'marked exhausted');
  const r = keyVerb(f, 'clear-exhausted');
  assert.equal(r.status, 0, r.stderr);
  assert.equal(r.stdout, 'cleared\n');
  assert.equal(Object.hasOwn(ledger(f).accounts.A, 'exhausted_at'), false);
  assert.equal(tagOf(f, 'A').tag, 'room');
});

test('K5: clear-exhausted with no mark prints none and leaves the ledger bytes unchanged', () => {
  const f = fixture();
  assert.equal(keyVerb(f, 'key-rejected').status, 0);
  const before = readFileSync(f.paths.state);
  const r = keyVerb(f, 'clear-exhausted');
  assert.equal(r.status, 0, r.stderr);
  assert.equal(r.stdout, 'none\n');
  assert.deepEqual(readFileSync(f.paths.state), before);
  const g = fixture();
  assert.equal(keyVerb(g, 'clear-exhausted').stdout, 'none\n');
  assert.equal(existsSync(g.paths.state), false);
});

const LOCK_TIMEOUT = { HIMMEL_API_CALL_TIMEOUT_S: '60', HIMMEL_API_LOCK_WAIT_MS: '100' };
const age = (path, seconds) => { const t = Date.now() / 1000 - seconds; utimesSync(path, t, t); };
const statusOf = (f, extra = {}) => JSON.parse(spawnSync(process.execPath, f.args('status'), { env: { ...f.env, ...extra }, encoding: 'utf8' }).stdout);

test('an empty lock older than the call timeout with no live holder is recovered, and status reads normally', () => {
  const f = fixture();
  const lock = `${f.paths.state}.lock`;
  mkdirSync(lock); age(lock, 120);
  const r = statusOf(f, LOCK_TIMEOUT);
  assert.equal(r.verdict, 'PROCEED', JSON.stringify(r));
  assert.equal(existsSync(lock), false);
  const g = fixture();
  mkdirSync(`${g.paths.state}.lock`);
  const y = statusOf(g, LOCK_TIMEOUT);
  assert.equal(y.reason, 'ledger-locked-or-unwritable');
  assert.equal(existsSync(`${g.paths.state}.lock`), true);
});

test('a lock that holds a file, or whose recorded holder is alive, is left alone however old, and the refusal names the path and age', () => {
  const f = fixture();
  const lock = `${f.paths.state}.lock`;
  mkdirSync(lock); writeFileSync(join(lock, 'ledger.json'), '{}'); age(lock, 120);
  const r = statusOf(f, LOCK_TIMEOUT);
  assert.equal(r.reason, 'ledger-locked-or-unwritable');
  assert.ok(r.detail.includes(lock), r.detail);
  assert.match(r.detail, /age 1[0-9]{2}s/);
  assert.equal(existsSync(join(lock, 'ledger.json')), true);
  const g = fixture();
  const held = `${g.paths.state}.lock`;
  const holder = spawn('sleep', ['30']);
  try {
    mkdirSync(held); writeFileSync(`${held}.pid`, `${holder.pid}\n`); age(held, 120);
    assert.equal(statusOf(g, LOCK_TIMEOUT).reason, 'ledger-locked-or-unwritable');
    assert.equal(existsSync(held), true);
  } finally { holder.kill(); }
  const h = fixture();
  const dead = `${h.paths.state}.lock`;
  const gone = spawnSync('sh', ['-c', 'echo $$']).stdout.toString().trim();
  mkdirSync(dead); writeFileSync(`${dead}.pid`, `${gone}\n`); age(dead, 120);
  assert.equal(statusOf(h, LOCK_TIMEOUT).verdict, 'PROCEED');
  assert.equal(existsSync(dead), false);
});

test('a stale empty ledger lock behind a stale empty reclaim lock is reclaimed, and the next status reads PROCEED', () => {
  const f = fixture();
  const lock = `${f.paths.state}.lock`;
  const guard = `${lock}.reclaim`;
  mkdirSync(lock); mkdirSync(guard); age(lock, 120); age(guard, 120);
  const r = statusOf(f, LOCK_TIMEOUT);
  assert.equal(r.verdict, 'PROCEED', JSON.stringify(r));
  assert.equal(existsSync(lock), false);
  assert.equal(existsSync(guard), false);
});

const guardOf = (lock, n) => { const s = statSync(lock); return `${lock}.reclaim.${s.ino}-${Math.floor(s.mtimeMs)}.${n}`; };

test('a crashed reclaim of this lock is superseded after the bound, and its guard goes with the lock', () => {
  const f = fixture();
  const lock = `${f.paths.state}.lock`;
  mkdirSync(lock); age(lock, 120);
  const first = guardOf(lock, 0);
  const second = guardOf(lock, 1);
  mkdirSync(first); age(first, 120);
  const r = statusOf(f, LOCK_TIMEOUT);
  assert.equal(r.verdict, 'PROCEED', JSON.stringify(r));
  for (const p of [lock, first, second]) assert.equal(existsSync(p), false, p);
});

test('a young reclaim guard, one that holds a file, or one with a live holder keeps the lock and is left alone', () => {
  for (const shape of ['young', 'contents', 'live-holder']) {
    const f = fixture();
    const lock = `${f.paths.state}.lock`;
    mkdirSync(lock); age(lock, 120);
    const guard = guardOf(lock, 0);
    mkdirSync(guard);
    if (shape === 'contents') writeFileSync(join(guard, 'x'), '');
    if (shape === 'live-holder') writeFileSync(`${guard}.pid`, `${process.pid}\n`);
    if (shape !== 'young') age(guard, 120);
    assert.equal(statusOf(f, LOCK_TIMEOUT).reason, 'ledger-locked-or-unwritable', shape);
    assert.equal(existsSync(guard), true, shape);
    assert.equal(existsSync(lock), true, shape);
  }
});

test('a ledger lock whose recorded holder is alive is never reclaimed, even past a stale reclaim lock', () => {
  const f = fixture();
  const lock = `${f.paths.state}.lock`;
  const guard = `${lock}.reclaim`;
  mkdirSync(lock); writeFileSync(`${lock}.pid`, `${process.pid}\n`); mkdirSync(guard); age(lock, 120); age(guard, 120);
  assert.equal(statusOf(f, LOCK_TIMEOUT).reason, 'ledger-locked-or-unwritable');
  assert.equal(existsSync(lock), true);
});

test('a new grant row counts the spend its reading already billed once, and spend from before the grant not at all', () => {
  const f = fixture();
  const starts = Math.floor(Date.parse(`${new Date().toISOString().slice(0, 10)}T00:00:00Z`) / 1000);
  const ledger = { version: 1, accounts: { A: { organization_id: 'org-a', cycle_id: 'cycle-a', discrepancy: false, jobs: {
    before: { status: 'settled', maximum_usd: '1.000000', actual_usd: '1.000000', reserved_at: starts - 100, timeout_s: 60 },
    inside: { status: 'settled', maximum_usd: '0.500000', actual_usd: '0.500000', reserved_at: Math.min(starts + 1, f.now), timeout_s: 60 },
  } } } };
  writeFileSync(f.paths.state, JSON.stringify(ledger));
  const day = (t) => new Date(t * 1000).toISOString().slice(0, 10);
  const r = spawnSync(process.execPath, [join(HERE, '..', 'api-lane', 'grant-snapshot.mjs'), 'A', '1.40', '2.00', day(starts), day(starts + 30 * 86400)],
    { env: f.env, encoding: 'utf8' });
  assert.equal(r.status, 0, r.stdout + r.stderr);
  const s = statusOf(f);
  assert.equal(s.spent_est_usd, '0.600000', JSON.stringify(s));
  assert.equal(s.verdict, 'PROCEED');
});

test('accounts C and D with a snapshot row and no reset_at read their snapshot, never invalid-config', () => {
  const f = fixture();
  withC(f);
  delete f.config.accounts.C.reset_at;
  f.save();
  const r = statusOf(f, { HIMMEL_API_ACCOUNT: 'C' });
  assert.equal(r.verdict, 'PROCEED', JSON.stringify(r));
  assert.equal(r.source, 'operator-console-snapshot');
});

test('status names an exhaustion mark still in force, and not one that a clear removed', () => {
  const f = fixture();
  f.snapshot.accounts.A.observed_at = f.now - 200; f.save();
  f.call('exhausted');
  assert.equal(f.call().marked_exhausted, true);
  assert.equal(spawnSync(process.execPath, f.args('clear-exhausted'), { env: f.env, encoding: 'utf8' }).stdout, 'cleared\n');
  assert.equal(f.call().marked_exhausted, false);
});

test('under optional routing a fresh reading with too little left is only our estimate: our cap admits, and refuses past it', () => {
  const f = fixture();
  f.snapshot.accounts.A.remaining_usd = '0'; f.save();
  const opt = { ...f.env, HIMMEL_API_SNAPSHOT_OPTIONAL: '1' };
  const reserve = (id, usd) => JSON.parse(spawnSync(process.execPath, f.args('reserve', ['--id', id, '--usd', usd]), { env: opt, encoding: 'utf8' }).stdout);
  const ok = reserve('one', '0.60');
  assert.equal(ok.verdict, 'PROCEED', JSON.stringify(ok));
  assert.equal(ok.over_estimate, true);
  const over = reserve('two', '0.60');
  assert.equal(over.verdict, 'SKIPPED-BANK');
  assert.equal(over.reason, 'over-cap');
  assert.equal(f.call('reserve', ['--id', 'three', '--usd', '0.10']).verdict, 'SKIPPED-BANK');
});

test('batch job kind holds maximum_usd past call timeout, never zero-sweeps, and settles late without already-settled', () => {
  const f = fixture();
  f.snapshot.accounts.A.starts_at = f.now - 200000;
  f.save();
  f.env.HIMMEL_API_CALL_TIMEOUT_S = '60';
  const badKind = f.call('reserve', ['--id', 'bad-k', '--usd', '0.10', '--kind', 'bogus']);
  assert.equal(badKind.verdict, 'BANK-UNKNOWN');
  assert.equal(badKind.reason, 'invalid-job-kind');

  const res = f.call('reserve', ['--id', 'batch-1', '--usd', '0.40', '--kind', 'batch', '--intent', 'intent-batch-1']);
  assert.equal(res.verdict, 'PROCEED', JSON.stringify(res));
  assert.equal(res.reserved_usd, '0.400000');
  const afterReserve = ledger(f).accounts.A.jobs['batch-1'];
  assert.equal(afterReserve.kind, 'batch');
  assert.equal(afterReserve.intent, 'intent-batch-1');

  ageJob(f, 'batch-1', 86400);
  const st1 = f.call();
  assert.equal(st1.reserved_usd, '0.400000');
  assert.equal(st1.available_est_usd, '0.600000');
  assert.equal(ledger(f).accounts.A.jobs['batch-1'].status, 'reserved');

  assert.equal(f.call('unknown', ['--id', 'batch-1']).verdict, 'PROCEED');
  const st2 = f.call();
  assert.equal(st2.reserved_usd, '0.400000');
  assert.equal(ledger(f).accounts.A.jobs['batch-1'].status, 'unknown');

  const settled = f.call('settle', ['--id', 'batch-1', '--usd', '0.12', '--completion', 'verified']);
  assert.equal(settled.verdict, 'PROCEED', JSON.stringify(settled));
  assert.equal(settled.reason, 'settled');
  assert.equal(f.call().spent_est_usd, '0.120000');
  assert.equal(f.call().reserved_usd, '0.000000');
});

test('batch submission intent blocks duplicate unsettled reserve and operation persists the provider batch name', () => {
  const f = fixture();
  const r1 = f.call('reserve', ['--id', 'b1', '--usd', '0.30', '--kind', 'batch', '--intent', 'sha256:abc123']);
  assert.equal(r1.verdict, 'PROCEED', JSON.stringify(r1));

  const op = f.call('operation', ['--id', 'b1', '--operation', 'batches/op-42']);
  assert.equal(op.verdict, 'PROCEED', JSON.stringify(op));
  assert.equal(op.operation_id, 'batches/op-42');
  assert.equal(ledger(f).accounts.A.jobs.b1.operation_id, 'batches/op-42');

  const sameOp = f.call('operation', ['--id', 'b1', '--operation', 'batches/op-42']);
  assert.equal(sameOp.verdict, 'PROCEED');
  const diffOp = f.call('operation', ['--id', 'b1', '--operation', 'batches/op-99']);
  assert.equal(diffOp.verdict, 'BANK-UNKNOWN');
  assert.equal(diffOp.reason, 'operation-already-set');

  const dup = f.call('reserve', ['--id', 'b2', '--usd', '0.30', '--kind', 'batch', '--intent', 'sha256:abc123']);
  assert.equal(dup.verdict, 'BANK-UNKNOWN');
  assert.equal(dup.reason, 'duplicate-intent');
  assert.ok(dup.detail.includes('b1') && dup.detail.includes('batches/op-42'), JSON.stringify(dup));

  assert.equal(f.call('settle', ['--id', 'b1', '--usd', '0.10', '--completion', 'verified']).verdict, 'PROCEED');
  const again = f.call('reserve', ['--id', 'b2', '--usd', '0.30', '--kind', 'batch', '--intent', 'sha256:abc123']);
  assert.equal(again.verdict, 'PROCEED', JSON.stringify(again));
});

test('lock crash-reclaim age is decoupled from a 24 hour job timeout', () => {
  const f = fixture();
  const lock = `${f.paths.state}.lock`;
  mkdirSync(lock); age(lock, 120);
  const env24h = { HIMMEL_API_CALL_TIMEOUT_S: '86400', HIMMEL_API_LOCK_WAIT_MS: '100' };
  const r = statusOf(f, env24h);
  assert.equal(r.verdict, 'PROCEED', JSON.stringify(r));
  assert.equal(existsSync(lock), false);

  const g = fixture();
  const young = `${g.paths.state}.lock`;
  mkdirSync(young); age(young, 10);
  const y = statusOf(g, env24h);
  assert.equal(y.reason, 'ledger-locked-or-unwritable');
  assert.equal(existsSync(young), true);
});

test('explicit monthly rollover refuses unsettled or discrepant accounts and advances a settled cycle', () => {
  const f = fixture();
  assert.equal(f.call('reserve', ['--id', 'j1', '--usd', '0.50']).verdict, 'PROCEED');
  assert.equal(f.call('reserve', ['--id', 'b1', '--usd', '0.25', '--kind', 'batch']).verdict, 'PROCEED');
  f.config.accounts.A.cycle_id = '2026-12';
  f.snapshot.accounts.A.cycle_id = '2026-12';
  f.save();

  assert.equal(f.call().verdict, 'BANK-UNKNOWN');
  const blocked = f.call('rollover', ['--cycle', '2026-12']);
  assert.equal(blocked.verdict, 'BANK-UNKNOWN');
  assert.equal(blocked.reason, 'unsettled-jobs');

  f.config.accounts.A.cycle_id = 'cycle-a';
  f.snapshot.accounts.A.cycle_id = 'cycle-a';
  f.save();
  assert.equal(f.call('settle', ['--id', 'j1', '--usd', '0.40', '--completion', 'verified']).verdict, 'PROCEED');
  assert.equal(f.call('settle', ['--id', 'b1', '--usd', '0.20', '--completion', 'verified']).verdict, 'PROCEED');

  f.config.accounts.A.cycle_id = '2026-12';
  f.snapshot.accounts.A.cycle_id = '2026-12';
  f.save();
  assert.equal(f.call('rollover', ['--cycle', 'wrong']).reason, 'cycle-mismatch');

  const rolled = f.call('rollover', ['--cycle', '2026-12']);
  assert.equal(rolled.verdict, 'PROCEED', JSON.stringify(rolled));
  assert.equal(rolled.rollover, 'completed');
  assert.equal(rolled.previous_cycle_id, 'cycle-a');
  assert.equal(rolled.cycle_id, '2026-12');
  assert.equal(rolled.prior_settled_usd, '0.600000');

  const row = ledger(f).accounts.A;
  assert.equal(row.cycle_id, '2026-12');
  assert.deepEqual(row.jobs, {});
  assert.equal(row.prior_cycles.length, 1);
  assert.equal(row.prior_cycles[0].cycle_id, 'cycle-a');
  assert.equal(row.prior_cycles[0].settled_usd, '0.600000');
  assert.equal(row.prior_cycles[0].job_count, 2);

  const st = f.call();
  assert.equal(st.verdict, 'PROCEED', JSON.stringify(st));
  assert.equal(st.available_est_usd, '1.000000');
  assert.equal(f.call('reserve', ['--id', 'dec-1', '--usd', '0.90']).verdict, 'PROCEED');

  const d = fixture();
  assert.equal(d.call('reserve', ['--id', 'over', '--usd', '0.10']).verdict, 'PROCEED');
  assert.equal(d.call('settle', ['--id', 'over', '--usd', '0.20', '--completion', 'verified']).reason, 'reservation-overrun');
  d.config.accounts.A.cycle_id = '2026-12';
  d.snapshot.accounts.A.cycle_id = '2026-12';
  d.save();
  const disc = d.call('rollover', ['--cycle', '2026-12']);
  assert.equal(disc.verdict, 'BANK-UNKNOWN');
  assert.equal(disc.reason, 'unverified-or-discrepant');

  f.config.accounts.A.cycle_id = 'cycle-a';
  f.snapshot.accounts.A.cycle_id = 'cycle-a';
  f.save();
  const reopen = f.call('rollover', ['--cycle', 'cycle-a']);
  assert.equal(reopen.verdict, 'BANK-UNKNOWN');
  assert.equal(reopen.reason, 'cycle-already-closed');

  const m = fixture();
  assert.equal(m.call('reserve', ['--id', 'ma', '--usd', '0.10']).verdict, 'PROCEED');
  assert.equal(m.call('settle', ['--id', 'ma', '--usd', '0.05', '--completion', 'verified']).verdict, 'PROCEED');
  const bEnv = { ...m.env, HIMMEL_API_ACCOUNT: 'B' };
  const callB = (cmd, extra = []) => JSON.parse(spawnSync(process.execPath, m.args(cmd, extra), { env: bEnv, encoding: 'utf8' }).stdout);
  assert.equal(callB('reserve', ['--id', 'mb', '--usd', '0.20']).verdict, 'PROCEED');
  assert.equal(callB('settle', ['--id', 'mb', '--usd', '0.10', '--completion', 'verified']).verdict, 'PROCEED');
  m.config.accounts.A.cycle_id = '2026-12';
  m.config.accounts.B.cycle_id = '2026-12';
  m.snapshot.accounts.A.cycle_id = '2026-12';
  m.snapshot.accounts.B.cycle_id = '2026-12';
  m.save();
  assert.equal(m.call('rollover', ['--cycle', '2026-12']).rollover, 'completed');
  assert.equal(callB('rollover', ['--cycle', '2026-12']).rollover, 'completed');
  assert.equal(m.call().verdict, 'PROCEED');
  assert.equal(callB('status').verdict, 'PROCEED');
});

function keepFixture(available) {
  const f = fixture();
  f.config.accounts.A.cap_usd = available;
  f.snapshot.accounts.A.grant_usd = '30.00';
  f.snapshot.accounts.A.remaining_usd = '30.00';
  f.save();
  return f;
}
const jobCount = (f) => (existsSync(f.paths.state) ? Object.keys(JSON.parse(readFileSync(f.paths.state, 'utf8')).accounts.A?.jobs ?? {}).length : 0);
const reserveKeep = (f, id, keep = '25') => new Promise((resolve, reject) => {
  const p = spawn(process.execPath, f.args('reserve', ['--id', id, '--usd', '1', '--keep-usd', keep]), { env: f.env });
  let out = ''; p.stdout.on('data', (b) => { out += b; }); p.on('error', reject);
  p.on('close', (code) => { if (code !== 0) reject(new Error(`child ${code}`)); else resolve(JSON.parse(out)); });
});

test('QK1 reserve with keep_usd refuses reserve-floor below the reserve and reserves nothing', () => {
  const f = keepFixture('25.50');
  const r = f.call('reserve', ['--id', 'job', '--usd', '1', '--keep-usd', '25']);
  assert.equal(r.verdict, 'SKIPPED-BANK');
  assert.equal(r.reason, 'reserve-floor');
  assert.equal(jobCount(f), 0);
  const ok = keepFixture('26.50');
  assert.equal(ok.call('reserve', ['--id', 'job', '--usd', '1', '--keep-usd', '25']).verdict, 'PROCEED');
  assert.equal(jobCount(ok), 1);
});

test('QK2 two simultaneous reserves with keep_usd admit exactly one and keep the reserve', async () => {
  const f = keepFixture('26.50');
  const results = await Promise.all([reserveKeep(f, 'one'), reserveKeep(f, 'two')]);
  assert.equal(results.filter((r) => r.verdict === 'PROCEED').length, 1);
  assert.equal(results.filter((r) => r.reason === 'reserve-floor').length, 1);
  assert.ok(Number(f.call().available_est_usd) >= 25);
});

test('QK3 a reserve without keep_usd may use the reserve after QK2', async () => {
  const f = keepFixture('26.50');
  const results = await Promise.all([reserveKeep(f, 'one'), reserveKeep(f, 'two')]);
  assert.equal(results.filter((r) => r.verdict === 'PROCEED').length, 1);
  assert.equal(f.call('reserve', ['--id', 'standby', '--usd', '1']).verdict, 'PROCEED');
  assert.equal(jobCount(f), 2);
});

test('QK1 a malformed keep_usd is refused as invalid-money and reserves nothing', () => {
  const f = keepFixture('26.50');
  for (const bad of ['1.1234567', 'abc']) {
    const r = f.call('reserve', ['--id', 'job', '--usd', '1', '--keep-usd', bad]);
    assert.equal(r.verdict, 'BANK-UNKNOWN');
    assert.equal(r.reason, 'invalid-money');
  }
  assert.equal(jobCount(f), 0);
});

test('QK4 reserve without keep_usd near the cap is unchanged', () => {
  const f = keepFixture('1.00');
  assert.equal(f.call('reserve', ['--id', 'job', '--usd', '1']).verdict, 'PROCEED');
  assert.equal(f.call('reserve', ['--id', 'next', '--usd', '0.000001']).verdict, 'SKIPPED-BANK');
});

const at = (iso) => Math.floor(Date.parse(iso) / 1000);
function monthly(extra = {}) {
  const f = fixture();
  f.config.accounts = { A: { organization_id: 'org-openai-a', cycle_id: '2026-12', cap_usd: '100.000000', reset_day: 27, ...extra } };
  f.save();
  rmSync(f.paths.snapshot, { force: true });
  f.env.HIMMEL_API_SNAPSHOT_OPTIONAL = '1';
  return f;
}

test('monthly credit: a 100 USD month refuses past the cap and renews on the 27th (fixed clock)', async (t) => {
  const f = monthly();
  const { creditState } = await import('./api-credit-state.mjs');
  let clock = at('2026-12-10T12:00:00Z');
  t.mock.method(Date, 'now', () => clock * 1000);
  const run = (command, options) => creditState(command, options, f.env);
  assert.equal(run('status').available_est_usd, '100.000000');
  for (const [id, usd] of [['one', '60.000000'], ['two', '40.000000']]) {
    assert.equal(run('reserve', { id, usd }).verdict, 'PROCEED');
    assert.equal(run('settle', { id, usd, completion: 'verified' }).verdict, 'PROCEED');
  }
  const spent = run('status');
  assert.equal(spent.available_est_usd, '0.000000');
  assert.equal(spent.spent_est_usd, '100.000000');
  const over = run('reserve', { id: 'three', usd: '0.01' });
  assert.equal(over.over_estimate, true, 'a reservation past the 100 USD month is over the estimate and the launcher refuses it');
  assert.equal(run('settle', { id: 'three', usd: '0', completion: 'verified' }).verdict, 'PROCEED');
  clock = at('2026-12-26T23:59:59Z');
  assert.equal(run('status').available_est_usd, '0.000000', 'one second before the 27th the month is still spent');
  clock = at('2026-12-27T00:00:00Z');
  const renewed = run('status');
  assert.equal(renewed.available_est_usd, '100.000000', 'on the 27th the 100 USD renews');
  assert.equal(renewed.spent_est_usd, '0.000000');
  assert.equal(renewed.expires_at, at('2027-01-27T00:00:00Z'));
  const fresh = run('reserve', { id: 'four', usd: '99.000000' });
  assert.equal(fresh.verdict, 'PROCEED');
  assert.equal(fresh.over_estimate, undefined);
  assert.equal(run('settle', { id: 'four', usd: '99.000000', completion: 'verified' }).verdict, 'PROCEED');
  clock = at('2027-01-26T23:59:59Z');
  assert.equal(run('status').available_est_usd, '1.000000', 'the new month carries only its own spend and reservation');
});

test('monthly credit: the monthly reset crosses a year boundary', async (t) => {
  const f = monthly();
  const { creditState } = await import('./api-credit-state.mjs');
  let clock = at('2027-01-05T00:00:00Z');
  t.mock.method(Date, 'now', () => clock * 1000);
  const run = (command, options) => creditState(command, options, f.env);
  assert.equal(run('reserve', { id: 'jan', usd: '30' }).verdict, 'PROCEED');
  assert.equal(run('settle', { id: 'jan', usd: '30', completion: 'verified' }).verdict, 'PROCEED');
  clock = at('2027-01-26T00:00:00Z');
  assert.equal(run('status').available_est_usd, '70.000000');
  assert.equal(run('status').expires_at, at('2027-01-27T00:00:00Z'));
  clock = at('2027-01-27T00:00:00Z');
  assert.equal(run('status').available_est_usd, '100.000000');
  assert.equal(run('status').expires_at, at('2027-02-27T00:00:00Z'));
});

test('monthly credit: reset_day must be a whole day from 1 to 28', () => {
  for (const bad of [0, 29, 27.5, '27', null]) {
    const f = monthly({ reset_day: bad });
    const r = spawnSync(process.execPath, f.args('status'), { env: f.env, encoding: 'utf8' });
    assert.equal(JSON.parse(r.stdout).reason, 'invalid-config', String(bad));
  }
});

test('monthly credit: the accounts listing shows the monthly balance and the reset date', async (t) => {
  const f = monthly();
  t.mock.method(Date, 'now', () => at('2026-12-10T12:00:00Z') * 1000);
  const { accountTags } = await import('./api-credit-state.mjs');
  const row = accountTags(f.env).find((x) => x.account === 'A');
  assert.equal(row.available_est_usd, '100.000000');
  assert.equal(row.resets_at, '2026-12-27T00:00:00Z');
});

const V = 'v1.1.3';
const NO_ACCOUNT = { HIMMEL_API_ACCOUNT: undefined };
const proofEnv = (f, env) => Object.fromEntries(Object.entries({ ...f.env, ...env }).filter(([, v]) => v !== undefined));
const proofRun = (f, command, extra, env = {}) => {
  const r = spawnSync(process.execPath, [SUT, command, ...extra], { env: proofEnv(f, env), encoding: 'utf8' });
  assert.equal(r.status, 0, r.stderr);
  return JSON.parse(r.stdout);
};
const dgs = (n, salt = '') => Array.from({ length: n }, (_, i) => createHash('sha256').update(`${salt}${i + 1}`).digest('hex'));
const rowsOf = (anchor) => Number(String(anchor).split(':')[0]);
const reserveArgs = (id, usd, o = {}) => ['--id', id, '--usd', usd, '--proof', o.proof ?? `${V}:ACME-1`,
  '--allowance-usd', o.allow ?? '10', '--allowance-proofs', o.proofs ?? 'ACME-1,ACME-2', '--allowance-anchor', o.anchor ?? '1:O-R1-0001',
  ...(o.noChain ? [] : ['--allowance-chain', (o.chain ?? dgs(rowsOf(o.anchor ?? '1:x'), o.salt)).join(',')])];
const proofReserve = (f, id, usd, o = {}, env = {}) => proofRun(f, 'reserve', reserveArgs(id, usd, o), env);
const roomy = (f) => {
  for (const account of ['A', 'B']) {
    f.config.accounts[account].cap_usd = '100.00';
    Object.assign(f.snapshot.accounts[account], { grant_usd: '100.00', remaining_usd: '100.00' });
  }
  f.save();
};
const seed = (f, rows = 1, last = 'O-R1-0001', salt = '') => roomy(f) ?? proofRun(f, 'proof-anchor', ['--version', V, '--rows', String(rows), '--last', last, '--chain', dgs(rows, salt).join(',')], NO_ACCOUNT);
const anchorAt = (rows, last, salt = '') => ({ rows, last, digest: dgs(rows, salt)[rows - 1] });

test('P-18: a proof reserve on a ledger that never saw the version is refused unseeded; after proof-anchor it proceeds', () => {
  const f = fixture();
  const refused = proofReserve(f, `proof:${V}:ACME-1:j1`, '1');
  assert.equal(refused.reason, 'proof state unseeded');
  assert.notEqual(refused.verdict, 'PROCEED');
  assert.equal(existsSync(f.paths.state), false);
  seed(f);
  const ok = proofReserve(f, `proof:${V}:ACME-1:j1`, '1');
  assert.equal(ok.verdict, 'PROCEED', JSON.stringify(ok));
  assert.deepEqual(ok.allowance, { usd: '10.000000', booked: '1.000000', left: '9.000000' });
});

test('R16: proof-anchor only raises; --reset sets it exactly, refuses under CLAUDECODE, and --carry-usd books one settled carry job', () => {
  const f = fixture();
  seed(f, 3, 'O-R1-0003');
  assert.equal(seed(f, 2, 'O-R1-0002').reason, 'chain shrank');
  assert.equal(seed(f, 3, 'O-R1-9999').reason, 'chain shrank');
  assert.equal(seed(f, 3, 'O-R1-0003').changed, false);
  assert.deepEqual(ledger(f).proof_anchors[V], anchorAt(3, 'O-R1-0003'));
  seed(f, 5, 'O-R1-0005');
  assert.deepEqual(ledger(f).proof_anchors[V], anchorAt(5, 'O-R1-0005'));
  const agent = proofRun(f, 'proof-anchor', ['--reset', '--version', V, '--rows', '1', '--last', 'O-R1-0001', '--chain', dgs(1).join(',')], { ...NO_ACCOUNT, CLAUDECODE: '1' });
  assert.notEqual(agent.verdict, 'PROCEED');
  assert.deepEqual(ledger(f).proof_anchors[V], anchorAt(5, 'O-R1-0005'));
  const reset = proofRun(f, 'proof-anchor', ['--reset', '--version', V, '--rows', '1', '--last', 'O-R1-0001', '--chain', dgs(1).join(','), '--carry-usd', '2.5'], { ...NO_ACCOUNT, CLAUDECODE: undefined });
  assert.equal(reset.verdict, 'PROCEED');
  assert.deepEqual(ledger(f).proof_anchors[V], anchorAt(1, 'O-R1-0001'));
  const carry = Object.entries(ledger(f).accounts.A.jobs).filter(([k]) => k.startsWith(`proof:${V}:carry:`));
  assert.equal(carry.length, 1);
  assert.equal(carry[0][1].status, 'settled');
  assert.equal(carry[0][1].actual_usd, '2.500000');
  const status = proofRun(f, 'proof-status', ['--version', V, '--allowance-usd', '10'], NO_ACCOUNT);
  assert.deepEqual(status, { version: V, usd: '10.000000', booked: '2.500000', left: '7.500000', by_proof: { carry: '2.500000' } });
});

test('R17: proof-status books exactly as reserve does: settled and not released is actual, anything else is maximum, across accounts', () => {
  const f = fixture();
  seed(f);
  assert.equal(proofReserve(f, `proof:${V}:ACME-1:a1`, '1').verdict, 'PROCEED');
  assert.equal(proofReserve(f, `proof:${V}:ACME-1:a2`, '2').verdict, 'PROCEED');
  proofRun(f, 'settle', ['--id', `proof:${V}:ACME-1:a1`, '--usd', '0.4', '--completion', 'verified']);
  const b = proofReserve(f, `proof:${V}:ACME-2:b1`, '3', { proof: `${V}:ACME-2` },{ HIMMEL_API_ACCOUNT: 'B' });
  assert.equal(b.verdict, 'PROCEED', JSON.stringify(b));
  const st = proofRun(f, 'proof-status', ['--version', V, '--allowance-usd', '10'], NO_ACCOUNT);
  assert.deepEqual(st, { version: V, usd: '10.000000', booked: '5.400000', left: '4.600000', by_proof: { 'ACME-1': '2.400000', 'ACME-2': '3.000000' } });
  assert.deepEqual(b.allowance, { usd: '10.000000', booked: '5.400000', left: '4.600000' });
  assert.equal(proofRun(f, 'proof-status', ['--version', 'v9.9.9', '--allowance-usd', '10'], NO_ACCOUNT).booked, '0.000000');
});

test('R15: two accounts reserving at once against one allowance never book past it', async () => {
  const f = fixture();
  seed(f);
  const go = (account, n) => new Promise((done) => {
    const c = spawn(process.execPath, [SUT, 'reserve', ...reserveArgs(`proof:${V}:ACME-1:${account}${n}`, '3')],
      { env: proofEnv(f, { HIMMEL_API_ACCOUNT: account }), stdio: ['ignore', 'pipe', 'pipe'] });
    let out = '';
    c.stdout.on('data', (d) => { out += d; });
    c.on('close', () => done(JSON.parse(out)));
  });
  const got = await Promise.all([go('A', 1), go('B', 1), go('A', 2), go('B', 2), go('A', 3), go('B', 3)]);
  assert.equal(got.filter((r) => r.verdict === 'PROCEED').length, 3, JSON.stringify(got));
  assert.equal(got.filter((r) => r.verdict === 'SKIPPED-ALLOWANCE').length, 3);
  assert.equal(proofRun(f, 'proof-status', ['--version', V, '--allowance-usd', '10'], NO_ACCOUNT).booked, '9.000000');
});

test('P-4: a missing or mismatched --proof against the job id prefix is invalid-identity and writes nothing', () => {
  const f = fixture();
  seed(f);
  assert.equal(proofRun(f, 'reserve', ['--id', `proof:${V}:ACME-1:j`, '--usd', '1']).reason, 'invalid-identity');
  for (const [id, o] of [['plain-job', {}], [`proof:${V}:ACME-2:j`, {}], ['proof:v1.1.4:ACME-1:j', {}], [`proof:${V}:ACME-1:j`, { proof: 'bad' }]]) {
    assert.equal(proofReserve(f, id, '1', o).reason, 'invalid-identity', id);
  }
  assert.equal(ledger(f).accounts?.A, undefined);
});

test('P-10: a reader chain shorter than the stored anchor, or the same length with another last row, is refused as shrunk', () => {
  const f = fixture();
  seed(f, 3, 'O-R1-0003');
  assert.equal(proofReserve(f, `proof:${V}:ACME-1:s1`, '1', { anchor: '2:O-R1-0002' }).reason, 'chain shrank');
  assert.equal(proofReserve(f, `proof:${V}:ACME-1:s2`, '1', { anchor: '3:O-R1-0009' }).reason, 'chain shrank');
  assert.equal(proofReserve(f, `proof:${V}:ACME-1:s3`, '1', { anchor: '3:O-R1-0003' }).verdict, 'PROCEED');
  assert.equal(proofReserve(f, `proof:${V}:ACME-1:s4`, '1', { anchor: '4:O-R1-0004' }).verdict, 'PROCEED');
  assert.deepEqual(ledger(f).proof_anchors[V], anchorAt(4, 'O-R1-0004'));
});

test('P-13: an over-allowance reserve is SKIPPED-ALLOWANCE and writes no job, whatever enforce_budget says', () => {
  for (const enforce of [true, false]) {
    const f = fixture();
    f.config.enforce_budget = enforce;
    f.save();
    seed(f);
    assert.equal(proofReserve(f, `proof:${V}:ACME-1:o1`, '6').verdict, 'PROCEED');
    const over = proofReserve(f, `proof:${V}:ACME-1:o2`, '4.000001');
    assert.equal(over.verdict, 'SKIPPED-ALLOWANCE', JSON.stringify(over));
    assert.equal(Object.keys(ledger(f).accounts.A.jobs).length, 1);
    assert.equal(proofReserve(f, `proof:${V}:ACME-1:o3`, '4').verdict, 'PROCEED');
    assert.equal(proofReserve(f, `proof:${V}:ACME-9:o4`, '0.1', { proof: `${V}:ACME-9` }).verdict, 'SKIPPED-ALLOWANCE');
  }
});

test('proof-anchor and proof-status run with no account set, and refuse a bad argument', () => {
  const f = fixture();
  assert.equal(proofRun(f, 'proof-status', ['--version', V, '--allowance-usd', '5'], NO_ACCOUNT).left, '5.000000');
  assert.notEqual(proofRun(f, 'proof-anchor', ['--version', V, '--rows', 'x', '--last', 'O-1'], NO_ACCOUNT).verdict, 'PROCEED');
  assert.notEqual(proofRun(f, 'proof-anchor', ['--version', V, '--rows', '1'], NO_ACCOUNT).verdict, 'PROCEED');
  assert.notEqual(proofRun(f, 'proof-anchor', ['--version', V, '--rows', '1', '--last', 'O-1'], NO_ACCOUNT).verdict, 'PROCEED', 'the chain digest list is required');
  assert.notEqual(proofRun(f, 'proof-anchor', ['--version', V, '--rows', '2', '--last', 'O-2', '--chain', dgs(1).join(',')], NO_ACCOUNT).verdict, 'PROCEED', 'one digest per row');
});

test('a mid-ledger row rewrite that keeps the row count and last id is refused as a rewritten chain', () => {
  const f = fixture();
  seed(f, 3, 'O-R1-0003');
  const same = proofReserve(f, `proof:${V}:ACME-1:w1`, '1', { anchor: '3:O-R1-0003', salt: 'forged-' });
  assert.equal(same.reason, 'chain rewritten', JSON.stringify(same));
  assert.notEqual(same.verdict, 'PROCEED');
  assert.equal(proofReserve(f, `proof:${V}:ACME-1:w2`, '1', { anchor: '3:O-R1-0003' }).verdict, 'PROCEED');
  const anchor = proofRun(f, 'proof-anchor', ['--version', V, '--rows', '3', '--last', 'O-R1-0003', '--chain', dgs(3, 'forged-').join(',')], NO_ACCOUNT);
  assert.equal(anchor.reason, 'chain rewritten');
  assert.deepEqual(ledger(f).proof_anchors[V], anchorAt(3, 'O-R1-0003'));
});

test('a rewritten or deleted earlier row is caught even when the chain grew past the stored count', () => {
  const f = fixture();
  seed(f, 3, 'O-R1-0003');
  assert.equal(proofReserve(f, `proof:${V}:ACME-1:g1`, '1', { anchor: '5:O-R1-0005', salt: 'forged-' }).reason, 'chain rewritten');
  const dropped = [...dgs(2), ...dgs(5, 'x-').slice(2)];
  assert.equal(proofReserve(f, `proof:${V}:ACME-1:g2`, '1', { anchor: '5:O-R1-0005', chain: dropped }).reason, 'chain rewritten');
  const grown = [...dgs(3), ...dgs(5, 'y-').slice(3)];
  assert.equal(proofReserve(f, `proof:${V}:ACME-1:g3`, '1', { anchor: '5:O-R1-0005', chain: grown }).verdict, 'PROCEED');
  assert.deepEqual(ledger(f).proof_anchors[V], { rows: 5, last: 'O-R1-0005', digest: grown[4] });
  assert.equal(seed(f, 7, 'O-R1-0007', 'z-').reason, 'chain rewritten');
});

test('a reserve with no chain digests, or a malformed list, is refused and writes nothing', () => {
  const f = fixture();
  seed(f);
  for (const o of [{ noChain: true }, { chain: ['abc'] }, { chain: [...dgs(1), ...dgs(1)] }, { chain: [dgs(1)[0].toUpperCase()] }]) {
    const r = proofReserve(f, `proof:${V}:ACME-1:m1`, '1', o);
    assert.notEqual(r.verdict, 'PROCEED', JSON.stringify(o));
  }
  assert.equal(ledger(f).accounts?.A, undefined);
});

test('a chain too long to pass as one argument is refused, and the longest passing chain is accepted', () => {
  const f = fixture();
  roomy(f);
  assert.equal(proofRun(f, 'proof-anchor', ['--version', V, '--rows', '2001', '--last', 'O-R1-2001', '--chain', dgs(2001).join(',')], NO_ACCOUNT).reason, 'invalid-arguments');
  assert.equal(proofRun(f, 'proof-anchor', ['--version', V, '--rows', '2000', '--last', 'O-R1-2000', '--chain', dgs(2000).join(',')], NO_ACCOUNT).verdict, 'PROCEED');
});

test('an anchor stored before the digest existed is accepted once and upgraded in place', () => {
  const f = fixture();
  seed(f, 2, 'O-R1-0002');
  const state = ledger(f);
  state.proof_anchors[V] = { rows: 2, last: 'O-R1-0002' };
  writeFileSync(f.paths.state, JSON.stringify(state));
  assert.equal(proofReserve(f, `proof:${V}:ACME-1:l0`, '1', { anchor: '2:O-R1-0009' }).reason, 'chain shrank');
  assert.equal(proofReserve(f, `proof:${V}:ACME-1:l1`, '1', { anchor: '2:O-R1-0002' }).verdict, 'PROCEED');
  assert.deepEqual(ledger(f).proof_anchors[V], anchorAt(2, 'O-R1-0002'));
});

function rolled(f, spend) {
  seed(f, 1, 'O-R1-0001');
  for (const [n, usd] of spend) {
    assert.equal(proofReserve(f, `proof:${V}:ACME-1:r${n}`, usd).verdict, 'PROCEED');
    assert.equal(f.call('settle', ['--id', `proof:${V}:ACME-1:r${n}`, '--usd', usd, '--completion', 'verified']).verdict, 'PROCEED');
  }
  f.config.accounts.A.cycle_id = '2026-12';
  f.snapshot.accounts.A.cycle_id = '2026-12';
  f.save();
  const r = f.call('rollover', ['--cycle', '2026-12']);
  assert.equal(r.rollover, 'completed', JSON.stringify(r));
}

test('a cycle rollover keeps the settled proof spend booked against the allowance, with no re-seed', () => {
  const f = fixture();
  rolled(f, [[1, '0.30'], [2, '0.20']]);
  assert.deepEqual(ledger(f).accounts.A.jobs, {});
  const st = proofRun(f, 'proof-status', ['--version', V, '--allowance-usd', '1'], NO_ACCOUNT);
  assert.equal(st.booked, '0.500000');
  assert.equal(st.left, '0.500000');
  assert.equal(st.by_proof['ACME-1'], '0.500000');
  const over = proofReserve(f, `proof:${V}:ACME-1:n1`, '0.600000', { allow: '1' });
  assert.equal(over.verdict, 'SKIPPED-ALLOWANCE', JSON.stringify(over));
  const ok = proofReserve(f, `proof:${V}:ACME-1:n2`, '0.4', { allow: '1' });
  assert.equal(ok.verdict, 'PROCEED', JSON.stringify(ok));
  assert.deepEqual(ok.allowance, { usd: '1.000000', booked: '0.900000', left: '0.100000' });
});

test('proof spend survives two rollovers and counts as seen when the anchor is gone', () => {
  const f = fixture();
  rolled(f, [[1, '0.30']]);
  f.config.accounts.A.cycle_id = '2027-01';
  f.snapshot.accounts.A.cycle_id = '2027-01';
  f.save();
  assert.equal(f.call('rollover', ['--cycle', '2027-01']).rollover, 'completed');
  assert.equal(proofRun(f, 'proof-status', ['--version', V, '--allowance-usd', '1'], NO_ACCOUNT).booked, '0.300000');
  assert.equal(proofRun(f, 'proof-status', ['--version', 'v9.9.9', '--allowance-usd', '1'], NO_ACCOUNT).booked, '0.000000');
});

function expiring() {
  const f = fixture();
  const DAY = 86400;
  f.config.accounts.A.cap_usd = '200.00';
  Object.assign(f.snapshot.accounts.A, { grant_usd: '200.00', remaining_usd: '80.00',
    starts_at: f.now - 21 * DAY, expires_at: f.now + 9 * DAY });
  Object.assign(f.snapshot.accounts.B, { grant_usd: '2.00', remaining_usd: '0' });
  f.save();
  const env = { ...f.env };
  delete env.HIMMEL_API_ACCOUNT;
  const expiry = (extra = []) => {
    const r = spawnSync(process.execPath, [SUT, 'expiry', ...extra], { env, encoding: 'utf8' });
    assert.equal(r.status, 0, r.stderr);
    return r.stdout;
  };
  return { ...f, json: () => JSON.parse(expiry()), text: () => expiry(['--text']).trim().split('\n') };
}

test('expiry: 9 days left with 40 percent unspent raises the alert; a fully spent account does not', () => {
  const f = expiring();
  const [a, b] = f.json().accounts;
  assert.deepEqual([a.account, a.remaining_usd, a.days_left, a.alert], ['A', '80.000000', 9, true]);
  assert.deepEqual([b.account, b.projected_unused_usd, b.alert], ['B', '0.000000', false]);
  const [la, lb] = f.text();
  assert.match(la, /^api-credit A: 80\.00 of 200\.00 usd left, expires \d{4}-\d{2}-\d{2} \(9d\), burn 5\.71\/d, projected unused 28\.\d\d BURN-BEFORE-EXPIRY$/);
  assert.match(lb, /^api-credit B: 0\.00 of 2\.00 usd left, .*projected unused 0\.00$/);
});

test('expiry: local spend after the console reading lowers the remaining credit', () => {
  const f = expiring();
  f.call('reserve', ['--id', 'job-1', '--usd', '10']);
  assert.equal(f.json().accounts[0].remaining_usd, '70.000000');
});

test('expiry: an old reading says its age', () => {
  const f = expiring();
  f.snapshot.accounts.A.observed_at = f.now - 3 * 86400;
  f.save();
  assert.match(f.text()[0], /BURN-BEFORE-EXPIRY \(reading 3d old\)$/);
});

test('expiry: an unreadable credit file says unknown, never nothing', () => {
  for (const file of ['config', 'snapshot']) {
    const f = expiring();
    writeFileSync(f.paths[file], '{');
    assert.deepEqual(f.text(), ['api-credit: unknown (unreadable-state)']);
  }
  const f = expiring();
  delete f.snapshot.accounts.A;
  f.snapshot.accounts.B.remaining_usd = 'lots';
  f.save();
  assert.deepEqual(f.text(), ['api-credit A: unknown (no grant reading)',
    'api-credit B: unknown (unreadable grant reading: invalid-money)']);
});

test('expiry: a path that cannot be looked at is unknown, not a missing file', () => {
  for (const key of ['HIMMEL_API_CREDIT_CONFIG', 'HIMMEL_API_CREDIT_SNAPSHOT', 'ledger_path']) {
    const f = expiring();
    const blocked = join(f.paths.config, 'below-a-file');
    const env = { ...f.env };
    delete env.HIMMEL_API_ACCOUNT;
    if (key === 'ledger_path') { f.config.ledger_path = blocked; f.save(); } else env[key] = blocked;
    const r = spawnSync(process.execPath, [SUT, 'expiry', '--text'], { env, encoding: 'utf8' });
    assert.equal(r.stdout.trim(), 'api-credit: unknown (unreadable-state)', key);
  }
});

test('expiry: a named credit config that is gone is unknown, not an empty setup', () => {
  const f = expiring();
  rmSync(f.paths.config);
  assert.deepEqual(f.text(), ['api-credit: unknown (unreadable-state)']);
});

test('expiry: a null config and an impossible date are named, and hide nothing else', () => {
  const f = expiring();
  f.snapshot.accounts.A.expires_at *= 1000000;
  f.save();
  const [a, b] = f.text();
  assert.equal(a, 'api-credit A: unknown (unreadable grant reading: invalid-timestamp)');
  assert.match(b, /^api-credit B: 0\.00 /);
  writeFileSync(f.paths.config, 'null');
  assert.deepEqual(f.text(), ['api-credit: unknown (invalid-config)']);
});

function released(f, id, usd = '0.30') {
  f.call('reserve', ['--id', id, '--usd', usd]);
  ageJob(f, id, 7200);
  f.call();
}
const jobOf = (f, id) => JSON.parse(readFileSync(f.paths.state, 'utf8')).accounts.A.jobs[id];

test('L1: a sweep-released job accepts one settle, capped at its maximum, repriced, still released, no discrepancy', () => {
  const f = fixture(); f.env.HIMMEL_API_CALL_TIMEOUT_S = '3600';
  released(f, 'late');
  assert.equal(jobOf(f, 'late').released, true);
  const r = f.call('settle', ['--id', 'late', '--usd', '0.12', '--completion', 'verified']);
  assert.equal(r.verdict, 'PROCEED');
  assert.equal(r.reason, 'settled');
  const j = jobOf(f, 'late');
  assert.equal(j.actual_usd, '0.120000');
  assert.equal(j.repriced, true);
  assert.equal(j.released, true);
  released(f, 'huge', '0.30');
  const over = f.call('settle', ['--id', 'huge', '--usd', '9.00', '--completion', 'verified']);
  assert.equal(over.verdict, 'PROCEED');
  assert.equal(jobOf(f, 'huge').actual_usd, '0.300000');
  assert.equal(JSON.parse(readFileSync(f.paths.state, 'utf8')).accounts.A.discrepancy, false);
});

test('L1b: a released proof job refuses the reprice and still counts at its maximum', () => {
  const f = fixture(); f.env.HIMMEL_API_CALL_TIMEOUT_S = '3600';
  seed(f);
  const id = `proof:${V}:ACME-1:late`;
  assert.equal(proofReserve(f, id, '0.30').verdict, 'PROCEED');
  ageJob(f, id, 7200);
  f.call();
  assert.equal(jobOf(f, id).released, true);
  assert.equal(f.call('settle', ['--id', id, '--usd', '0.12', '--completion', 'verified']).reason, 'already-settled');
  assert.equal(jobOf(f, id).actual_usd, '0.000000');
  assert.equal(proofRun(f, 'proof-status', ['--version', V, '--allowance-usd', '10'], NO_ACCOUNT).booked, '0.300000');
});

test('L2: a second settle answers already-settled, and a normally settled job is unchanged', () => {
  const f = fixture(); f.env.HIMMEL_API_CALL_TIMEOUT_S = '3600';
  released(f, 'late');
  f.call('settle', ['--id', 'late', '--usd', '0.12', '--completion', 'verified']);
  assert.equal(f.call('settle', ['--id', 'late', '--usd', '0.05', '--completion', 'verified']).reason, 'already-settled');
  assert.equal(jobOf(f, 'late').actual_usd, '0.120000');
  f.call('reserve', ['--id', 'normal', '--usd', '0.30']);
  f.call('settle', ['--id', 'normal', '--usd', '0.10', '--completion', 'verified']);
  assert.equal(f.call('settle', ['--id', 'normal', '--usd', '0.05', '--completion', 'verified']).reason, 'already-settled');
  assert.equal(jobOf(f, 'normal').actual_usd, '0.100000');
  assert.equal(jobOf(f, 'normal').repriced, undefined);
});

test('L4: a stop signal in the middle of a settle neither ends it nor leaves its lock', () => {
  const f = fixture();
  f.call('reserve', ['--id', 'job', '--usd', '0.30']);
  const hook = join(f.dir, 'term-at-rename.mjs');
  writeFileSync(hook, `import fs from 'node:fs';
import { syncBuiltinESMExports } from 'node:module';
const rename = fs.renameSync;
fs.renameSync = (...a) => { process.kill(process.pid, 'SIGTERM'); return rename(...a); };
syncBuiltinESMExports();
`);
  const r = spawnSync(process.execPath, ['--import', hook, ...f.args('settle', ['--id', 'job', '--usd', '0.12', '--completion', 'verified'])], { env: f.env, encoding: 'utf8' });
  assert.deepEqual([r.signal, r.status], [null, 0], r.stderr);
  assert.equal(JSON.parse(r.stdout).reason, 'settled');
  assert.equal(jobOf(f, 'job').actual_usd, '0.120000');
  assert.equal(existsSync(`${f.paths.state}.lock`), false);
});

test('L3: a repriced job gains one field and no kind', () => {
  const f = fixture(); f.env.HIMMEL_API_CALL_TIMEOUT_S = '3600';
  released(f, 'late');
  f.call('settle', ['--id', 'late', '--usd', '0.12', '--completion', 'verified']);
  assert.deepEqual(Object.keys(jobOf(f, 'late')).sort(), ['actual_usd', 'maximum_usd', 'released', 'repriced', 'reserved_at', 'status', 'timeout_s']);
});
