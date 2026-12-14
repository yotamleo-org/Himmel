// Promise: JSONL ledger ingestion is lossless, idempotent across rotation, crash and restore, and fails closed.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { spawn, spawnSync } from 'node:child_process';
import { once } from 'node:events';
import { DatabaseSync } from 'node:sqlite';
import { openTelemetryWriter } from '../db.mjs';
import { ingestJsonl, normalize } from '../ingest-jsonl.mjs';
import { restoreTelemetryBackup, runDailyTelemetryBackup } from '../backup.mjs';
import { readEvalTelemetry, readHookTelemetry, readJsonlTelemetryRollups, readUsageTelemetry } from '../read.mjs';
import { compactLedger } from '../../observability/ledger-archive.mjs';

const WRITERS = { 'usage-records': 'scripts/usage/usage-compute.sh', 'eval-runs': 'scripts/eval/lib/eval_runs.py',
  'hook-runs': 'scripts/hooks/run-hook-with-bash.js' };
const IDS = Object.keys(WRITERS);
const KEEP = { 'usage-records': r => r.kind === 'phase-cost', 'eval-runs': r => r.status === 'ok', 'hook-runs': r => r.exit !== 0 };
const archiveUrl = new URL('../../observability/ledger-archive.mjs', import.meta.url).href;
const jsonl = rows => rows.map(r => JSON.stringify(r) + '\n').join('');

function world(t) {
  const root = fs.realpathSync(fs.mkdtempSync(join(tmpdir(), 'telemetry-jsonl-')));
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  fs.mkdirSync(join(root, 'home'));
  fs.mkdirSync(join(root, 'ledgers'));
  const env = { ...process.env, HOME: join(root, 'home'), HIMMEL_TMP_ROOT: root, HIMMEL_TELEMETRY_DB_DIR: join(root, 'telemetry') };
  const paths = {}, rows = [];
  for (const id of IDS) {
    paths[id] = join(root, 'ledgers', id + '.jsonl');
    fs.writeFileSync(paths[id], '', { mode: 0o600 });
    rows.push({ id, default_path: paths[id], writer: WRITERS[id], format: 'jsonl', rotation_active: true,
      rotation: { 'usage-records': 'key-latest-plus-window-zst', 'eval-runs': 'baseline-preserving-zst', 'hook-runs': 'incident-window-zst' }[id] });
  }
  const registry = { ledgers: rows };
  return { root, env, paths, registry, db: join(root, 'telemetry', 'himmel-telemetry.db'),
    append: (id, records) => fs.appendFileSync(paths[id], jsonl(records)),
    ingest: (extra = {}) => ingestJsonl(env, { registry, cwd: root, ...extra }),
    compact: id => compactLedger({ registry, id, writer: WRITERS[id], env, cwd: root, policyOverride: KEEP[id] }) };
}

const childEnv = w => ({ PATH: process.env.PATH, HOME: w.env.HOME, HIMMEL_TMP_ROOT: w.env.HIMMEL_TMP_ROOT, HIMMEL_TELEMETRY_DB_DIR: w.env.HIMMEL_TELEMETRY_DB_DIR });
const usage = n => Array.from({ length: n }, (_, i) => [
  { kind: 'phase-cost', day: `2026-12-0${1 + (i % 3)}`, session: `s${i % 3}`, parent: null, lane: 'impl', class: 'leg', model: 'm', phase: `p${i % 2}`,
    phase_rule: 'r', calls: i + 1, in: 10 * i, out: i, cache_read: 3, cc_5m: 0, cc_1h: 0, usd: i % 4 === 3 ? null : 0.01 * i, mark: 'counted' },
  { ticket: `HIMMEL-${i % 4}`, kind: 'leg', ts: '2026-12-01T00:00:00Z', usd: i, tokens: 5 * i }
]).flat();
const evals = n => Array.from({ length: n }, (_, i) => ({ v: 1, ts: `2026-12-0${1 + (i % 2)}T00:00:00Z`, kind: 'eval-run', eval: 'lane-quality',
  status: i % 3 === 2 ? 'partial' : 'ok', confighash: `c${i % 2}`, metrics: { score: i / 10, other: null }, config: { secret: 'never-stored' } }));
const hooks = n => Array.from({ length: n }, (_, i) => ({ v: 1, ts: `2026-12-0${1 + (i % 2)}T01:00:00Z`, event: 'PreToolUse', exit: i % 3 === 0 ? 2 : 0,
  elapsed: 5 + i, members: [{ member: 'a.sh', outcome: 'allow' }, { member: 'b.sh', outcome: i % 3 === 0 ? 'deny' : 'allow' },
    ...(i % 5 === 0 ? [{ member: 'c.sh', outcome: 'error' }] : [])] }));
const DATA = { 'usage-records': usage(8), 'eval-runs': evals(9), 'hook-runs': hooks(10) };
const part = (id, from, to) => DATA[id].slice(Math.floor(DATA[id].length * from), Math.floor(DATA[id].length * to));

function dump(file) {
  const db = new DatabaseSync(file, { readOnly: true });
  try {
    const out = {};
    for (const table of ['usage_phase_rollups', 'usage_daily_rollups', 'usage_ticket_rollups', 'eval_run_rollups', 'hook_daily_rollups', 'hook_incident_rollups']) {
      out[table] = db.prepare(`SELECT * FROM ${table} ORDER BY 1,2,3,4`).all();
    }
    out.facts = db.prepare('SELECT ledger_id,ordinal,line_sha256,day,kind,data_json FROM jsonl_occurrence_facts ORDER BY ledger_id,ordinal').all();
    return JSON.parse(JSON.stringify(out));
  } finally { db.close(); }
}
function reference(t) {
  const w = world(t);
  for (const id of IDS) w.append(id, part(id, 0, 1));
  w.ingest();
  return dump(w.db);
}
const count = (w, id) => {
  const db = new DatabaseSync(w.db, { readOnly: true });
  try { return db.prepare('SELECT count(*) c FROM jsonl_occurrence_facts WHERE ledger_id=?').get(id).c; } finally { db.close(); }
};

test('identical bytes at different offsets stay two occurrences', t => {
  const w = world(t);
  const same = { v: 1, ts: '2026-12-01T00:00:00Z', kind: 'eval-run', eval: 'e', status: 'ok', confighash: 'c', metrics: { score: 1 }, config: { secret: 'never-stored' } };
  w.append('eval-runs', [same, same]);
  w.ingest({ ledgers: ['eval-runs'] });
  assert.equal(count(w, 'eval-runs'), 2);
  const db = new DatabaseSync(w.db, { readOnly: true });
  try {
    assert.equal(db.prepare('SELECT count(DISTINCT start_offset) c FROM jsonl_occurrence_facts').get().c, 2);
    assert.equal(db.prepare('SELECT runs FROM eval_run_rollups').get().runs, 2);
    assert.ok(!JSON.stringify(db.prepare('SELECT data_json FROM jsonl_occurrence_facts').all()).includes('never-stored'));
  } finally { db.close(); }
});

test('long session keys stay distinct, nested ticket totals survive, mixed-price phases count as unpriced, unknown ledgers are refused', t => {
  const w = world(t);
  const stem = 'x'.repeat(300);
  const phase = (session, usd, mark) => ({ kind: 'phase-cost', day: '2026-12-01', session, parent: null, lane: 'impl', class: 'leg', model: 'm', phase: 'p',
    phase_rule: 'v1', calls: 2, in: 1, out: 1, cache_read: 0, cc_5m: 0, cc_1h: 0, usd, mark });
  const ticket = { schema: 1, ticket: ['HIMMEL', 9].join('-'), legs: [{ name: 'secret-leg' }], totals: { leg: { calls: 3, in: 7 }, console: { calls: 1 }, judge: {} },
    cr: { rounds: 2, findings: { open: 1 }, est_tokens: 40 }, digest: 'd' };
  w.append('usage-records', [phase(stem + 'a', 1, 'counted'), phase(stem + 'b', 2, 'counted'), phase('mixed', 0.5, 'unpriced'), ticket]);
  w.ingest({ ledgers: ['usage-records'] });
  const db = new DatabaseSync(w.db, { readOnly: true });
  try {
    assert.equal(db.prepare('SELECT count(*) c FROM usage_phase_rollups WHERE length(session) > 300').get().c, 2);
    assert.deepEqual(db.prepare('SELECT unpriced, usd FROM usage_daily_rollups').get(), { __proto__: null, unpriced: 1, usd: 3.5 });
    const row = db.prepare('SELECT totals_json, cr_json FROM usage_ticket_rollups').get();
    assert.deepEqual(JSON.parse(row.totals_json), { console: { calls: 1 }, leg: { calls: 3, in: 7 } });
    assert.deepEqual(JSON.parse(row.cr_json), { est_tokens: 40, rounds: 2 });
    assert.ok(!JSON.stringify(db.prepare('SELECT data_json FROM jsonl_occurrence_facts').all()).includes('secret-leg'));
  } finally { db.close(); }
  assert.throws(() => w.ingest({ ledgers: ['flow-runs'] }), /unsupported telemetry ledger: flow-runs/);
});

test('a session split across two logins keeps its exact totals in one phase rollup, and a newer row of one login replaces only that login', t => {
  const w = world(t);
  const phase = (account, calls, usd, mark = 'derived') => ({ kind: 'phase-cost', day: '2026-12-01', session: 's', parent: null, lane: 'claude', class: 'worker', model: 'm', phase: 'p',
    account, phase_rule: 'v1', calls, in: calls, out: 1, cache_read: 10, cc_5m: 0, cc_1h: 0, usd, mark });
  w.append('usage-records', [phase('a'.repeat(16), 2, 1.5), phase('b'.repeat(16), 3, 2.5, 'unpriced'), phase('a'.repeat(16), 4, 3)]);
  w.ingest({ ledgers: ['usage-records'] });
  const db = new DatabaseSync(w.db, { readOnly: true });
  try {
    assert.deepEqual(db.prepare('SELECT calls, tokens_in, cache_read, usd, mark FROM usage_phase_rollups').all().map(r => ({ ...r })), [{ calls: 7, tokens_in: 7, cache_read: 20, usd: 5.5, mark: 'unpriced' }]);
    assert.deepEqual({ ...db.prepare('SELECT phases, calls, usd FROM usage_daily_rollups').get() }, { phases: 1, calls: 7, usd: 5.5 });
  } finally { db.close(); }
});

test('metric limits and pipe characters in grouping fields keep rollups distinct', t => {
  const metrics = Object.fromEntries(Array.from({ length: 60 }, (_, i) => [`m${String(i).padStart(2, '0')}`, i]));
  metrics['x'.repeat(101)] = 1;
  assert.deepEqual(Object.keys(normalize('eval-runs', { eval: 'e', metrics }).data.metrics), Object.keys(metrics).slice(0, 50));
  const w = world(t);
  const row = (member, outcome) => ({ ts: '2026-12-01T00:00:00Z', event: 'a|b', exit: 2, members: [{ member, outcome }] });
  w.append('hook-runs', [row('x|y', 'deny'), row('x', 'y|deny')]);
  w.ingest({ ledgers: ['hook-runs'] });
  const db = new DatabaseSync(w.db, { readOnly: true });
  try {
    assert.equal(db.prepare('SELECT count(*) c FROM hook_incident_rollups').get().c, 2);
    assert.equal(db.prepare('SELECT event FROM hook_daily_rollups').get().event, 'a|b');
  } finally { db.close(); }
});

test('rotations g0 -> g1 -> g2 between ingests equal the unrotated reference', t => {
  const expected = reference(t);
  const w = world(t);
  [[0, 0.3], [0.3, 0.6], [0.6, 1]].forEach(([from, to], step) => {
    for (const id of IDS) w.append(id, part(id, from, to));
    w.ingest();
    if (step < 2) for (const id of IDS) w.compact(id);
  });
  assert.deepEqual(dump(w.db), expected);
  assert.equal(w.ingest().ledgers['hook-runs'].added, 0);
  assert.deepEqual(dump(w.db), expected);
  assert.equal(fs.readdirSync(join(w.root, 'ledgers')).filter(n => n.endsWith('.jsonl.zst')).length, 6);
});

test('rotation before the first ingest and cursor loss replay to the same aggregate', t => {
  const expected = reference(t);
  const w = world(t);
  for (const id of IDS) { w.append(id, part(id, 0, 0.6)); w.compact(id); w.append(id, part(id, 0.6, 1)); }
  w.ingest();
  assert.deepEqual(dump(w.db), expected);
  const db = openTelemetryWriter(w.env, { schema: 2 });
  db.exec('DELETE FROM jsonl_ingest_cursors');
  db.close();
  assert.equal(w.ingest().ledgers['eval-runs'].added, 0);
  assert.deepEqual(dump(w.db), expected);
});

test('SIGKILL before commit leaves nothing; after commit the retry adds nothing', t => {
  const expected = reference(t);
  for (const phase of ['before-commit', 'after-commit']) {
    const w = world(t);
    for (const id of IDS) w.append(id, part(id, 0, 1));
    const run = spawnSync(process.execPath, ['--input-type=module', '-e', `
      import { ingestJsonl } from ${JSON.stringify(new URL('../ingest-jsonl.mjs', import.meta.url).href)};
      const [registry, env, cwd, phase] = process.argv.slice(1);
      ingestJsonl(JSON.parse(env), { registry: JSON.parse(registry), cwd, onPhase: at => { if (at === phase) process.kill(process.pid, 'SIGKILL'); } });
    `, JSON.stringify(w.registry), JSON.stringify(childEnv(w)), w.root, phase], { encoding: 'utf8' });
    assert.equal(run.signal, 'SIGKILL');
    const before = new DatabaseSync(w.db, { readOnly: true });
    try { assert.equal(before.prepare('SELECT count(*) c FROM jsonl_occurrence_facts').get().c > 0, phase === 'after-commit'); } finally { before.close(); }
    assert.equal(w.ingest().ledgers['eval-runs'].added, phase === 'after-commit' ? 0 : DATA['eval-runs'].length);
    assert.deepEqual(dump(w.db), expected);
  }
});

test('backup, restore and re-ingest recover the exact aggregate', t => {
  const expected = reference(t);
  const w = world(t);
  for (const id of IDS) w.append(id, part(id, 0, 0.4));
  w.ingest();
  const { backupPath } = runDailyTelemetryBackup(w.env, { now: '2026-12-05T00:00:00Z' });
  for (const id of IDS) w.append(id, part(id, 0.4, 1));
  w.ingest();
  assert.deepEqual(dump(w.db), expected);
  restoreTelemetryBackup(w.env, { backupPath, maintenance: true, now: '2026-12-06T00:00:00Z' });
  assert.equal(readUsageTelemetry(w.env).available, false);
  assert.notDeepEqual(dump(w.db), expected);
  w.ingest();
  assert.deepEqual(dump(w.db), expected);
  assert.equal(readJsonlTelemetryRollups(w.env).available, true);
});

test('the schema minimum retains rows at the catalog head; unknown versions are refused', t => {
  const w = world(t);
  const v1 = openTelemetryWriter(w.env);
  v1.exec("INSERT INTO ingest_cursors VALUES('t3','i',1,'a','2026-12-01','2026-12-01','2026-12-01')");
  assert.equal(v1.prepare('PRAGMA user_version').get().user_version, 3);
  v1.close();
  const v2 = openTelemetryWriter(w.env, { schema: 2 });
  assert.equal(v2.prepare('PRAGMA user_version').get().user_version, 3);
  assert.equal(v2.prepare('SELECT count(*) c FROM ingest_cursors').get().c, 1);
  v2.exec('PRAGMA user_version = 4');
  v2.close();
  assert.throws(() => openTelemetryWriter(w.env, { schema: 2 }), /unsupported telemetry schema/);
});

test('torn tail, malformed row, bad manifest, replaced inode, truncation and identity reset fail closed', t => {
  const w = world(t);
  w.append('hook-runs', hooks(4));
  w.ingest({ ledgers: ['hook-runs'] });
  const path = w.paths['hook-runs'], ingest = () => w.ingest({ ledgers: ['hook-runs'] });
  const good = dump(w.db);

  fs.appendFileSync(path, JSON.stringify(hooks(6)[5]));
  assert.throws(ingest, /torn JSONL/);
  assert.deepEqual(dump(w.db), good);
  fs.appendFileSync(path, '\n');
  assert.equal(ingest().ledgers['hook-runs'].added, 1);
  const complete = dump(w.db);

  fs.appendFileSync(path, '{not json}\n');
  assert.throws(ingest, /malformed JSONL/);
  assert.deepEqual(dump(w.db), complete);
  const content = fs.readFileSync(path);
  fs.writeFileSync(path, content.subarray(0, content.length - '{not json}\n'.length));
  assert.equal(ingest().ledgers['hook-runs'].added, 0);

  const manifest = path + '.manifest.json', manifestBytes = fs.readFileSync(manifest);
  fs.writeFileSync(manifest, manifestBytes.toString().replace('"generation":0', '"generation":7'));
  assert.throws(ingest, /integrity|mapping/);
  fs.rmSync(manifest);
  assert.throws(ingest, /identity changed/);
  fs.writeFileSync(manifest, manifestBytes);
  assert.equal(ingest().ledgers['hook-runs'].added, 0);

  fs.copyFileSync(path, path + '.copy');
  fs.renameSync(path + '.copy', path);
  assert.throws(ingest, /hot generation or prefix hash mismatch/);
  fs.writeFileSync(path, fs.readFileSync(path).subarray(0, 40));
  assert.throws(ingest);
  assert.deepEqual(dump(w.db), complete);
});

test('a concurrent fenced appender loses no rows', async t => {
  const w = world(t);
  const rows = Array.from({ length: 60 }, (_, i) => ({ ticket: `RACE-${i}`, kind: 'leg', usd: i }));
  const child = spawn(process.execPath, ['--input-type=module', '-e', `
    import { appendFileSync } from 'node:fs';
    import { ledgerLock } from ${JSON.stringify(archiveUrl)};
    const [registry, env, cwd, path, rows] = process.argv.slice(1);
    const opts = { registry: JSON.parse(registry), id: 'usage-records', writer: ${JSON.stringify(WRITERS['usage-records'])}, env: JSON.parse(env), cwd };
    for (const row of JSON.parse(rows)) for (;;) {
      let lock;
      try { lock = ledgerLock(path, opts); } catch (e) { if (/busy/.test(e.message)) continue; throw e; }
      try { appendFileSync(path, JSON.stringify(row) + '\\n'); } finally { lock.release(); }
      break;
    }
  `, JSON.stringify(w.registry), JSON.stringify(childEnv(w)), w.root, w.paths['usage-records'], JSON.stringify(rows)], { stdio: ['ignore', 'ignore', 'pipe'] });
  let stderr = '';
  child.stderr.on('data', d => { stderr += d; });
  const done = once(child, 'exit');
  let finished = false;
  done.then(() => { finished = true; });
  while (!finished) {
    try { w.ingest({ ledgers: ['usage-records'] }); } catch (e) { assert.match(e.message, /busy|torn|changed|already running/); }
    await new Promise(resolve => setImmediate(resolve));
  }
  assert.equal((await done)[0], 0, stderr);
  w.ingest({ ledgers: ['usage-records'] });
  assert.equal(count(w, 'usage-records'), rows.length);
});

test('rollup readers match the store, report unavailable without it, and never read the source JSONL', t => {
  const empty = world(t);
  assert.deepEqual(readUsageTelemetry(empty.env), { available: false, reason: 'no-store' });
  assert.equal(fs.existsSync(empty.db), false);
  const w = world(t);
  w.append('usage-records', usage(4));
  w.ingest({ ledgers: ['usage-records'] });
  assert.equal(readEvalTelemetry(w.env).available, false);
  assert.match(readHookTelemetry(w.env).reason, /no-cursor:hook-runs/);
  w.append('eval-runs', evals(4));
  w.append('hook-runs', hooks(4));
  w.ingest();
  for (const path of Object.values(w.paths)) fs.rmSync(path);
  assert.equal(readJsonlTelemetryRollups(w.env).available, true);
  const plain = value => JSON.parse(JSON.stringify(value));
  const { phases, daily, tickets } = readUsageTelemetry(w.env);
  assert.deepEqual(plain(phases), dump(w.db).usage_phase_rollups);
  assert.deepEqual(plain(daily), dump(w.db).usage_daily_rollups);
  assert.equal(tickets.length, 4);
  assert.deepEqual(plain(readHookTelemetry(w.env).incidents), dump(w.db).hook_incident_rollups);
  const db = openTelemetryWriter(w.env, { schema: 2 });
  db.exec("UPDATE jsonl_ingest_cursors SET complete=0 WHERE ledger_id='eval-runs'");
  db.close();
  assert.match(readEvalTelemetry(w.env).reason, /incomplete:eval-runs/);
});
