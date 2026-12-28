// Tests: scripts/state/import-runs.mjs
// Promise: test runs from rows.jsonl become rows of type run in the state database, idempotently and without secrets, and export and rebuild agree.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawn, spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import * as D from '../db.mjs';


const STATE = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const BASE = path.join(os.userInfo().homedir, 'himmel_tmp');
fs.mkdirSync(BASE, { recursive: true, mode: 0o700 });
const SCRATCH = fs.mkdtempSync(path.join(BASE, 'import-runs.'));
process.on('exit', () => fs.rmSync(SCRATCH, { recursive: true, force: true }));
let seq = 0;

const SHA_A = 'a'.repeat(40);
const SHA_B = 'b'.repeat(40);
const TREE_A = 'c'.repeat(40);
const LOG_SUM = 'd'.repeat(64);
const T0 = 1_766_600_000;

function sandbox(lines, { nowIso = new Date((T0 + 300) * 1000).toISOString() } = {}) {
  const root = path.join(SCRATCH, `r${++seq}`);
  const home = path.join(root, 'home');
  const runsDir = path.join(root, 'runs');
  const dbDir = path.join(root, 'state');
  fs.mkdirSync(home, { recursive: true, mode: 0o700 });
  fs.mkdirSync(runsDir, { recursive: true });
  const env = { PATH: process.env.PATH, HOME: home, HIMMEL_TMP_ROOT: SCRATCH, HIMMEL_STATE_DB_DIR: dbDir, HIMMEL_STATE_NOW: nowIso };
  const node = (file, ...args) => spawnSync(process.execPath, [path.join(STATE, file), ...args], { env, encoding: 'utf8' });
  const put = (evs) => fs.writeFileSync(path.join(runsDir, 'rows.jsonl'), evs.map((e) => (typeof e === 'string' ? e : JSON.stringify(e))).join('\n') + '\n');
  if (lines !== undefined) put(lines);
  const runImport = (target = runsDir) => node('import-runs.mjs', target);
  const importOk = () => { const r = runImport(); assert.equal(r.status, 0, r.stderr + r.stdout); return r.stdout; };
  const cli = (...args) => node('himmel-state.mjs', ...args);
  const ok = (...args) => { const r = cli(...args); assert.equal(r.status, 0, r.stderr + r.stdout); return r.stdout; };
  const events = () => { const db = D.openReader(path.join(dbDir, 'himmel-state.db')); try { return db.prepare('SELECT count(*) c FROM events').get().c; } finally { db.close(); } };
  return { root, runsDir, dbDir, env, put, runImport, importOk, cli, ok, events };
}

const evStart = (id, x = {}) => ({
  id, ev: 'start', at: T0, commit: SHA_A, tree: TREE_A, dirty: 'no',
  suites: 'scripts/state/test-state-rows.sh\nscripts/state/test-state-core.sh',
  ticket: 'PROJ-42', owner: 'thread-7', for: 'builder: check rows', worktree: 'commit:abc', patch: '', ...x,
});

test('missing file or unready database writes nothing and exits 0', () => {
  const s = sandbox(undefined);
  const r0 = s.runImport();
  assert.deepEqual([r0.status, r0.stdout], [0, '']);
  s.put([evStart('run-1')]);
  const r1 = s.runImport();
  assert.equal(r1.status, 0);
  assert.match(r1.stdout, /nothing was written/);
});

test('runs fold all states, transition from waiting to running to green, filter by ticket and commit, and stay idempotent', () => {
  const s = sandbox([
    evStart('run-wait', { ticket: 'PROJ-42' }),
    evStart('run-live', { ticket: 'PROJ-42', at: T0 + 10 }),
    { id: 'run-live', ev: 'running', at: T0 + 20, place: 'vm-1' },
    evStart('run-stale', { ticket: 'PROJ-42', at: T0 - 9000 }),
    evStart('run-stop', { ticket: 'PROJ-99', at: T0 + 30 }),
    { id: 'run-stop', ev: 'stopped', at: T0 + 40, signal: 'TERM' },
    evStart('run-red', { ticket: 'PROJ-99', commit: SHA_B, at: T0 + 50 }),
    { id: 'run-red', ev: 'sent', at: T0 + 55, commit: SHA_B, tree: TREE_A, dirty: 'yes' },
    { id: 'run-red', ev: 'end', at: T0 + 90, state: 'red', rc: '1', place: 'vm-2', sha256: LOG_SUM, log: '/scratch/logs/run-red.1.log', results: 'scripts/state/test-state-rows.sh\tFAIL\nscripts/state/test-state-core.sh\tPASS' },
  ]);
  s.ok('enable');
  const r1 = s.runImport();
  assert.equal(r1.status, 0, r1.stderr);
  assert.match(r1.stdout, /5 read, 5 written/);
  const byRun = (rows) => Object.fromEntries(rows.map((r) => [r.body.run_id, r]));
  const all = byRun(JSON.parse(s.ok('row', 'list', '{"type":"run"}')));
  assert.equal(all['run-wait'].state, 'waiting');
  assert.deepEqual([all['run-live'].state, all['run-live'].body.place, all['run-live'].owner], ['running', 'vm-1', 'thread-7']);
  assert.equal(all['run-stale'].state, 'noresult');
  assert.deepEqual([all['run-stop'].state, all['run-stop'].body.signal], ['stopped', 'TERM']);
  assert.deepEqual([all['run-red'].state, all['run-red'].body.dirty, all['run-red'].body.rc, all['run-red'].body.log_file, all['run-red'].body.sha256], ['red', true, 1, 'run-red.1.log', LOG_SUM]);
  assert.deepEqual(all['run-red'].body.results, { 'scripts/state/test-state-rows.sh': 'FAIL', 'scripts/state/test-state-core.sh': 'PASS' });

  const proj42 = JSON.parse(s.ok('row', 'list', '{"type":"run","ticket":"PROJ-42"}'));
  assert.deepEqual(proj42.map((r) => r.body.run_id).sort(), ['run-live', 'run-stale', 'run-wait']);
  const byCommit = JSON.parse(s.ok('row', 'list', JSON.stringify({ type: 'run', commit: SHA_B })));
  assert.deepEqual(byCommit.map((r) => r.body.run_id), ['run-red']);

  const evCount = s.events();
  assert.match(s.runImport().stdout, /5 read, 0 written/);
  assert.equal(s.events(), evCount);

  s.put([
    evStart('run-wait', { ticket: 'PROJ-42' }),
    { id: 'run-wait', ev: 'running', at: T0 + 60, place: 'vm-3' },
    { id: 'run-wait', ev: 'end', at: T0 + 120, state: 'green', rc: '0', place: 'vm-3', sha256: LOG_SUM, log: '/scratch/logs/run-wait.1.log', results: 'scripts/state/test-state-rows.sh\tPASS\nscripts/state/test-state-core.sh\tPASS' },
  ]);
  const r2 = s.runImport();
  assert.equal(r2.status, 0, r2.stderr);
  assert.match(r2.stdout, /1 read, 1 written/);
  const updated = byRun(JSON.parse(s.ok('row', 'list', '{"type":"run","ticket":"PROJ-42"}')))['run-wait'];
  assert.equal(updated.id, all['run-wait'].id);
  assert.deepEqual([updated.state, updated.body.rc, updated.body.dirty, updated.body.place], ['green', 0, false, 'vm-3']);
  assert.deepEqual(updated.body.results, { 'scripts/state/test-state-rows.sh': 'PASS', 'scripts/state/test-state-core.sh': 'PASS' });
});

test('only the runner file supplies runs, and export rebuilds them unchanged', () => {
  const s = sandbox([evStart('file-1'), { id: 'file-1', ev: 'end', at: T0 + 30, state: 'green', rc: 0, sha256: LOG_SUM, results: 'scripts/state/test-state-rows.sh\tPASS' }]);
  s.ok('enable');
  assert.match(s.importOk(), /1 written/);
  const [first] = JSON.parse(s.ok('row', 'list', '{"type":"run"}'));
  assert.equal(first.state, 'green');
  s.put([evStart('file-1')]);
  assert.match(s.importOk(), /0 written/);
  assert.equal(JSON.parse(s.ok('row', 'list', '{"type":"run"}'))[0].state, 'green');
  assert.equal(s.cli('row', 'claim', JSON.stringify({ id: first.id, actor: 'a', role: 'worker' })).status, 1);
  assert.equal(s.cli('row', 'open', JSON.stringify({ type: 'run', actor: 'a', role: 'worker', data: { text: 'x' } })).status, 1);
  const ledger = path.join(s.root, 'ledger');
  s.ok('export', ledger);
  const rebuilt = s.ok('rebuild', ledger);
  assert.match(rebuilt, /rows: 1 rows, 0 differences/);
  assert.match(rebuilt, /zero differences/);
});

test('a run with a secret in body or run_id is refused by line number without leaking the id, and malformed lines are skipped with exit 1', () => {
  const token = `ghp_${'a1B2c3D4e5F6'.repeat(3)}`;
  const tokenId = `ghp_${'z9Y8x7W6v5U4'.repeat(3)}`;
  const s = sandbox([
    evStart('run-good', { ticket: 'PROJ-1' }),
    evStart('run-secret', { ticket: 'PROJ-1', for: `leak ${token}` }),
    evStart(tokenId, { ticket: 'PROJ-1' }),
    '{broken-json',
  ]);
  s.ok('enable');
  const r = s.runImport();
  assert.equal(r.status, 1);
  assert.match(r.stderr, /2 refused by the secret scan \(lines 2, 3\)/);
  assert.match(r.stderr, /1 unreadable lines skipped/);
  assert.ok(!(r.stderr + r.stdout).includes(token));
  assert.ok(!(r.stderr + r.stdout).includes(tokenId));
  assert.ok(!(r.stderr + r.stdout).includes('run-secret'));
  const stored = JSON.parse(s.ok('row', 'list', '{"type":"run"}'));
  assert.deepEqual(stored.map((x) => x.body.run_id), ['run-good']);
});

test('concurrent imports of unseen runs write each run once with no duplicates', async () => {
  const runs = Array.from({ length: 10 }, (_, i) => evStart(`run-c${i + 1}`, { ticket: 'PROJ-55' }));
  const s = sandbox(runs);
  s.ok('enable');
  const spawnImport = () => new Promise((res) => {
    const p = spawn(process.execPath, [path.join(STATE, 'import-runs.mjs'), s.runsDir], { env: s.env });
    let out = '', err = '';
    p.stdout.on('data', (d) => { out += d; });
    p.stderr.on('data', (d) => { err += d; });
    p.on('close', (code) => res({ code, out, err }));
  });
  const results = await Promise.all([spawnImport(), spawnImport(), spawnImport(), spawnImport()]);
  for (const r of results) assert.equal(r.code, 0, r.stderr + r.out);
  const stored = JSON.parse(s.ok('row', 'list', '{"type":"run","ticket":"PROJ-55"}'));
  assert.deepEqual(stored.map((x) => x.body.run_id).sort(), runs.map((r) => r.id).sort());
});

test('out-of-range numeric timestamps are skipped as unreadable without aborting valid runs', () => {
  const s = sandbox([
    evStart('run-ok', { ticket: 'PROJ-1' }),
    evStart('run-huge-ts', { at: 1e20 }),
    evStart('run-neg-ts', { at: -1e20 }),
  ]);
  s.ok('enable');
  const r = s.runImport();
  assert.equal(r.status, 1);
  assert.match(r.stderr, /2 unreadable lines skipped/);
  const stored = JSON.parse(s.ok('row', 'list', '{"type":"run"}'));
  assert.deepEqual(stored.map((x) => x.body.run_id), ['run-ok']);
});

test('non-ENOENT stat errors exit 1 with a message, and an empty database file exits 0 as not ready', () => {
  const s = sandbox([evStart('run-1')]);
  const plainFile = path.join(s.root, 'not-a-dir');
  fs.writeFileSync(plainFile, 'x');
  const badPath = s.runImport(path.join(plainFile, 'rows.jsonl'));
  assert.equal(badPath.status, 1, badPath.stdout + badPath.stderr);
  assert.match(badPath.stderr, /cannot read/);

  fs.mkdirSync(s.dbDir, { recursive: true, mode: 0o700 });
  fs.writeFileSync(path.join(s.dbDir, 'himmel-state.db'), '', { mode: 0o600 });
  const emptyDb = s.runImport();
  assert.equal(emptyDb.status, 0, emptyDb.stderr);
  assert.match(emptyDb.stdout, /nothing was written/);
});

test('the run scan sees the exact export before any run is written', async () => {
  const { applyRunChanges, foldRuns } = await import('../import-runs.mjs');
  const { exportLine } = await import('../ledger.mjs');
  const s = sandbox([]);
  s.ok('enable');
  const db = D.openWriter(path.join(s.dbDir, 'himmel-state.db'));
  try {
    const runs = foldRuns([evStart('one'), evStart('two')].map((e) => JSON.stringify(e)).join('\n'), T0 + 1);
    const count = () => db.prepare("SELECT count(*) n FROM rows WHERE type='run'").get().n;
    const rejected = applyRunChanges({}, db, runs, () => {
      assert.equal(count(), 0);
      throw new D.StateDbError('secret-found');
    });
    assert.deepEqual(rejected.refused, [1, 2]);
    let scanned;
    applyRunChanges({}, db, runs, (_, text) => { assert.equal(count(), 0); scanned = text; });
    assert.equal(count(), 2);
    const events = db.prepare("SELECT * FROM events WHERE actor='import-runs' ORDER BY id").all();
    assert.equal(scanned, events.map((e) => exportLine(e, D.SCHEMA_MAX)).join(''));
  } finally { db.close(); }
});

test('applyRunChanges refuses an asynchronous secret scan callback and writes nothing', async () => {
  const { applyRunChanges, foldRuns } = await import('../import-runs.mjs');
  const s = sandbox([]);
  s.ok('enable');
  Object.assign(process.env, s.env);
  const R = D.resolveRoot();
  const db = D.openWriter(R.dbPath);
  const before = s.events();
  try {
    const runs = foldRuns(JSON.stringify(evStart('run-async')), T0 + 10);
    assert.throws(() => applyRunChanges(R, db, runs, async () => {}), /must finish before/);
  } finally { db.close(); }
  assert.equal(s.events(), before);
});

test('foldRuns marks a run dirty when sent commits differ from one another', async () => {
  const { foldRuns } = await import('../import-runs.mjs');
  const text = [
    evStart('run-moved'),
    { id: 'run-moved', ev: 'sent', at: T0 + 1, commit: SHA_A, tree: TREE_A, dirty: 'no' },
    { id: 'run-moved', ev: 'sent', at: T0 + 2, commit: SHA_B, tree: TREE_A, dirty: 'no' },
  ].map((e) => JSON.stringify(e)).join('\n');
  const [r] = foldRuns(text, T0 + 10);
  assert.equal(r.fields.dirty, true);
  assert.equal(r.fields.commit, SHA_B);
});

test('a boolean exit code cannot become an integer result', () => {
  const s = sandbox([evStart('bad-rc'), { id: 'bad-rc', ev: 'end', at: T0 + 1, state: 'red', rc: true }]);
  s.ok('enable');
  s.importOk();
  const [r] = JSON.parse(s.ok('row', 'list', '{"type":"run"}'));
  assert.equal(r.body.rc, undefined);
});
