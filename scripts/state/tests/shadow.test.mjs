import { test, beforeEach, afterEach, after } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import crypto from 'node:crypto';
import { spawn, spawnSync } from 'node:child_process';
import { fileURLToPath, pathToFileURL } from 'node:url';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const STATE = path.resolve(HERE, '..');
const CLI = path.join(STATE, 'himmel-state.mjs');
const url = (f) => pathToFileURL(path.join(STATE, f)).href;
const lazy = (u) => import(u).catch((e) => new Proxy({}, { get: (_, k) => { if (k === 'then') return undefined; throw e; } }));
const M = await lazy(url('db.mjs'));
const I = await lazy(url('ingest.mjs'));
const S = await lazy(url('shadow.mjs'));
const R_ = await lazy(url('reducers.mjs'));

const REAL_HOME = os.userInfo().homedir;
const TMP_BASE = path.join(process.env.HIMMEL_TMP_ROOT || path.join(REAL_HOME, 'himmel_tmp'));
fs.mkdirSync(TMP_BASE, { recursive: true, mode: 0o700 });
const SCRATCH = fs.mkdtempSync(path.join(TMP_BASE, 'state-shadow.'));
fs.chmodSync(SCRATCH, 0o700);
for (const k of ['HIMMEL_STATE_NOW', 'HIMMEL_STATE_MONO', 'HIMMEL_STATE_TEST_PAUSE', 'HIMMEL_STATE_TEST_FAULT', 'HIMMEL_STATE_TEST_BUDGET', 'HIMMEL_STATE_DB_DIR', 'TICKET_STATUS_STATE_DIR', 'HIMMEL_JIRA_MIRROR']) delete process.env[k];
process.env.HIMMEL_TMP_ROOT = SCRATCH;
process.env.JIRA_PROJECT_KEY = 'ACME';
process.on('exit', () => fs.rmSync(SCRATCH, { recursive: true, force: true }));

const live = new Set();
const track = (p) => { live.add(p); p.on('exit', () => live.delete(p)); return p; };
const mark = (s) => { if (process.env.STATE_SHADOW_RUNNING) fs.writeFileSync(process.env.STATE_SHADOW_RUNNING, s); };
beforeEach((t) => mark(t.name));
afterEach(() => { for (const p of live) p.kill('SIGKILL'); });
after(() => mark(''));

const ORIGIN = Date.parse('2026-12-01T00:00:00.000Z');
const min = (n) => ORIGIN + 10 * 3600000 + n * 60000;
const isoOf = (ms) => new Date(ms).toISOString();
const cs = (ms) => Math.round((ms - ORIGIN) / 10);
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const sha = (b) => crypto.createHash('sha256').update(b).digest('hex');
const rows = (db, sql, p = []) => db.prepare(sql).all(...p).map((r) => ({ ...r }));
const one = (db, sql, p = []) => rows(db, sql, p)[0];
const count = (db, sql, p = []) => Object.values(db.prepare(sql).get(...p))[0];
const meta = (db, k) => db.prepare('SELECT value FROM meta WHERE key=?').get(k)?.value;
const kinds = (db, kind) => rows(db, 'SELECT * FROM events WHERE kind=? ORDER BY id', [kind]).map((r) => ({ ...r, body: JSON.parse(r.body) }));
const nEvents = (db) => count(db, 'SELECT count(*) c FROM events');
const gone = (p) => !fs.existsSync(p);

function at(ms, mono) {
  process.env.HIMMEL_STATE_NOW = isoOf(ms);
  process.env.HIMMEL_STATE_MONO = `b0:${mono ?? cs(ms)}`;
}

let seq = 0;
function world({ cliOnly = false } = {}) {
  const n = ++seq;
  const base = path.join(SCRATCH, `w${n}`);
  const mk = (...p) => { const d = path.join(base, ...p); fs.mkdirSync(d, { recursive: true, mode: 0o700 }); return d; };
  const w = { n, base, home: mk('home'), state: mk('state'), mirror: mk('mirror'), workers: mk('state', 'workers'), holds: mk('home', '.himmel', 'state', 'holds') };
  w.root = path.join(base, 'db');
  w.env = { HOME: w.home, HIMMEL_STATE_DB_DIR: w.root, TICKET_STATUS_STATE_DIR: w.state, HIMMEL_JIRA_MIRROR: w.mirror, HIMMEL_TMP_ROOT: SCRATCH, JIRA_PROJECT_KEY: 'ACME' };
  w.use = () => { Object.assign(process.env, w.env); return w; };
  w.use();
  w.spool = path.join(w.root, 'spool');
  w.snap = path.join(w.root, 'snap');
  w.statusLog = path.join(w.state, 'status-events.jsonl');
  w.dbPath = path.join(w.root, 'himmel-state.db');
  w.g = 1;
  w.db = null;
  w.open = () => { w.use(); w.db = M.openWriter(w.dbPath); return w.db; };
  if (!cliOnly) { at(min(-60)); cli(w, ['enable']); w.open(); }
  return w;
}

function cli(w, args, env = {}) {
  w.use();
  return spawnSync(process.execPath, [CLI, ...args], { env: { ...process.env, ...w.env, ...env }, encoding: 'utf8', timeout: 120000 });
}
function cliAsync(w, args, env = {}) {
  w.use();
  const proc = track(spawn(process.execPath, [CLI, ...args], { env: { ...process.env, ...w.env, ...env }, stdio: ['pipe', 'pipe', 'pipe'] }));
  return { proc, result: new Promise((res) => {
    let o = '', e = '';
    proc.stdout.on('data', (d) => { o += d; });
    proc.stderr.on('data', (d) => { e += d; });
    proc.on('close', (code, sig) => res({ status: code, signal: sig, stdout: o, stderr: e }));
  }) };
}
const json = (r) => { assert.equal(r.status, 0, r.stderr); return JSON.parse(r.stdout.trim().split('\n').at(-1)); };
const sstat = (w, env) => json(cli(w, ['shadow-status', '--json'], env));
const cstat = (w, env) => json(cli(w, ['status', '--json'], env));
function release(w, point) {
  fs.mkdirSync(path.join(w.root, 'test-release'), { recursive: true, mode: 0o700 });
  fs.writeFileSync(path.join(w.root, 'test-release', point), '');
}
async function waitFor(fn, ms = 20000) {
  const t = Date.now();
  while (Date.now() - t < ms) { if (fn()) return; await sleep(20); }
  throw new Error('timed out waiting');
}
const activeOf = (w) => { try { return fs.readFileSync(path.join(w.root, 'active'), 'utf8'); } catch { return null; } };

const HEX40 = 'a'.repeat(40);
function prLine(n, branch, o = {}) {
  const f = { draft: 'false', author: 'human', cross: 'false', updated: '2026-12-01T09:00:00Z', failing: '0', head: HEX40, created: '2026-11-30T09:00:00Z', labels: '', ...o };
  return [n, branch, f.draft, f.author, f.cross, f.updated, f.failing, f.head, f.created, f.labels].join('\t');
}
let entrySeq = 0;
function putEntry(w, o = {}) {
  const { gen = w.g, lo = min(5), hi = lo + 1000, repo = 'o/n', doc = '/a/doc.md', docRead = 'ok', prs = [], queue = 'queue: -', readOk = 1, limit = 200, extra = {}, mono = {}, tick, owners, cloud } = o;
  const obs = o.obs ?? `${gen}-${lo}-${++entrySeq}-${crypto.randomBytes(4).toString('hex')}`;
  const dirName = `${gen}-${obs}.obs`;
  const dir = path.join(w.spool, dirName);
  fs.mkdirSync(dir, { mode: 0o700 });
  const m = {
    generation: gen, obs, lo, hi, boot: 'b0', mono0: cs(lo), mono1: cs(hi), mono2: cs(hi), elapsed: 1, repo_id: repo, repo_dir: w.base, read_ok: readOk, limit,
    rows: o.rows ?? prs.length, grace: 15, doc: docRead === 'none' ? '' : doc, doc_read: docRead, ...extra,
  };
  for (const [k, v] of Object.entries(mono)) { if (v === undefined) delete m[k]; else m[k] = v; }
  const wf = (name, c) => fs.writeFileSync(path.join(dir, name), c, { mode: 0o600 });
  wf('meta.json', JSON.stringify(m));
  wf('prs.tsv', prs.length ? `${prs.join('\n')}\n` : '');
  wf('queue.line', docRead === 'ok' ? `${queue}\n` : '');
  wf('owner_keys', owners ?? '');
  wf('cloud_keys', cloud ?? '');
  wf('tick_unowned', tick ?? '');
  return { dir, obs, name: dirName, lo, meta: m };
}
function putDrop(w, o = {}) {
  const gen = o.gen ?? w.g;
  const id = o.id ?? crypto.randomBytes(4).toString('hex');
  const p = path.join(w.spool, `${gen}-${id}.drop`);
  fs.writeFileSync(p, JSON.stringify({ generation: gen, at: isoOf(o.at ?? min(5)), boot: o.boot ?? 'b0', mono: o.mono ?? cs(o.at ?? min(5)), reason: o.reason ?? 'size', scopes: o.scopes ?? [] }), { mode: 0o600 });
  return p;
}
function putRecord(w, key, content) {
  const p = path.join(w.workers, `${key}.json`);
  fs.writeFileSync(p, typeof content === 'string' ? content : `${JSON.stringify(content)}\n`);
  return p;
}
const QUEUE_HELD = 'queue: #12 HELD wake=pr:9 resume=/abs/doc';

function ingest(w, env = {}) { return cli(w, ['ingest', '--json'], env); }
function runIn(w, opts = {}) {
  w.use();
  if (!w.db) w.open();
  const assess = opts.assess ?? S.makeAssess(w.db);
  const out = I.run({ db: w.db, root: w.root, assess, ...(opts.run ?? {}) });
  if (!out.busy && !opts.noClock && ['complete', 'budget-hit', 'empty'].includes(out.outcome)) S.evalClock(w.db);
  return out;
}
const lifeTx = (w, build) => M.transact(w.open(), build, { lifecycle: true });
const SYS = { actor: 't', actor_role: 'system', trust: 'system', source: 'test' };
const stat = (w) => { w.use(); return S.status(w.db ?? w.open(), M.now(), w.spool); };
const confirm = (w) => { assert.equal(cli(w, ['roster', 'confirm', 'checked']).status, 0); };
const fenceTx = (w, build) => {
  w.use();
  const db = w.db ?? w.open();
  const run = `test-${++entrySeq}`;
  M.acquireLease(db, run);
  try { return M.transact(db, build, { fence: { generation: Number(meta(db, 'generation')), run } }); } finally { M.releaseLease(db, run); }
};

test('LC1 no DB: status, ingest and shadow-status print one stderr line, exit 0 and create no root', () => {
  const w = world({ cliOnly: true });
  for (const op of ['status', 'ingest', 'shadow-status']) {
    const r = cli(w, [op]);
    assert.equal(r.status, 0, r.stderr);
    assert.equal(r.stderr.trim().split('\n').length, 1, op);
    assert.equal(r.stdout, '');
  }
  assert.ok(gone(w.root));
});

test('LC2 enable, disable and the hint states', () => {
  const w = world();
  assert.equal(activeOf(w), '1 1\n');
  assert.equal(count(w.db, "SELECT count(*) c FROM events WHERE kind='state.enable'"), 1);
  assert.equal(kinds(w.db, 'state.enable')[0].body.generation, 1);
  const before = nEvents(w.db);
  assert.equal(cli(w, ['enable']).status, 0);
  assert.equal(nEvents(w.db), before);
  assert.equal(cstat(w).active, 'ok');
  fs.rmSync(path.join(w.root, 'active'));
  assert.equal(cstat(w).active, 'missing');
  fs.writeFileSync(path.join(w.root, 'active'), '9 9\n', { mode: 0o600 });
  assert.equal(cstat(w).active, 'mismatch');
  assert.equal(cli(w, ['enable']).status, 0);
  assert.equal(activeOf(w), '1 1\n');
  lifeTx(w, (tx) => {
    tx.cache('INSERT INTO assessment(class,scope,generation,last_try,last_ok,ok,sample) VALUES (?,?,?,?,?,?,?)', ['a', 'prs:o/n', 1, 'x', 'x', 1, 'x']);
    tx.cache('INSERT INTO scope_obs(scope,obs,lo,hi) VALUES (?,?,?,?)', ['prs:o/n', 'o', 1, 2]);
    tx.cache("INSERT INTO cache_meta(key,value) VALUES ('epoch','x')");
    tx.cache('INSERT INTO cursor(source,log_generation,dev_ino,offset,prefix_sha,verified) VALUES (?,?,?,?,?,?)', ['status-log', 1, '1:1', 0, 'x', 'x']);
  });
  const d = cli(w, ['disable']);
  assert.equal(d.status, 0, d.stderr);
  assert.equal(kinds(w.db, 'state.disable').length, 1);
  assert.equal(activeOf(w), null);
  for (const op of [['status'], ['verify'], ['shadow-status']]) assert.equal(cli(w, op).status, 0, op.join(' '));
  assert.equal(sstat(w).state, 'disabled');
  fs.writeFileSync(path.join(w.root, 'active'), '1 2\n', { mode: 0o600 });
  assert.equal(cstat(w).active, 'stray');
  assert.equal(cli(w, ['enable']).status, 0);
  assert.equal(meta(w.db, 'generation'), '2');
  assert.equal(activeOf(w), '2 3\n');
  assert.equal(sstat(w).state, 'awaiting-first-complete');
  for (const t of ['assessment', 'scope_obs', 'pending_assess', 'cache_meta']) assert.equal(count(w.db, `SELECT count(*) c FROM ${t}`), 0, t);
  assert.equal(count(w.db, 'SELECT count(*) c FROM cursor'), 1);
});

test('LC3 a kill before the hint is repaired by re-running the op, with no new event', () => {
  const w = world({ cliOnly: true });
  const r = cli(w, ['enable'], { HIMMEL_STATE_TEST_FAULT: 'before-hint' });
  assert.equal(r.signal, 'SIGKILL');
  w.open();
  assert.equal(meta(w.db, 'enabled'), '1');
  assert.equal(activeOf(w), null);
  assert.equal(cstat(w).active, 'missing');
  const s = sstat(w);
  assert.equal(s.clean_days, 0);
  assert.equal(s.active, 'missing');
  const n = nEvents(w.db);
  assert.equal(cli(w, ['enable']).status, 0);
  assert.equal(nEvents(w.db), n);
  assert.equal(activeOf(w), '1 1\n');
  fs.mkdirSync(path.join(w.spool, '1-x.obs'));
  const d = cli(w, ['disable'], { HIMMEL_STATE_TEST_FAULT: 'before-hint' });
  assert.equal(d.signal, 'SIGKILL');
  assert.equal(meta(w.db, 'enabled'), '0');
  assert.equal(activeOf(w), '1 1\n');
  assert.equal(cstat(w).active, 'stray');
  assert.ok(fs.existsSync(path.join(w.spool, '1-x.obs')));
  assert.equal(cli(w, ['disable']).status, 0);
  assert.equal(activeOf(w), null);
  assert.ok(gone(path.join(w.spool, '1-x.obs')));
  assert.equal(kinds(w.db, 'state.disable').length, 1);
});

test('LC4 an in-flight generation-1 entry and drop after disable are discarded silently after enable', () => {
  const w = world();
  assert.equal(cli(w, ['disable']).status, 0);
  at(min(0));
  putEntry(w, { gen: 1, lo: min(1), prs: [prLine(7, 'ACME-7-x')] });
  putDrop(w, { gen: 1, at: min(1), scopes: ['prs:o/n'] });
  assert.equal(cli(w, ['enable']).status, 0);
  w.g = 2;
  const drops = count(w.db, "SELECT count(*) c FROM events WHERE kind='ingest.dropped'");
  const r = json(ingest(w));
  assert.equal(r.discarded['wrong-generation'], 2);
  assert.equal(fs.readdirSync(w.spool).filter((n) => n.startsWith('1-')).length, 0);
  assert.equal(count(w.db, "SELECT count(*) c FROM events WHERE kind='ingest.dropped'"), drops);
  assert.equal(count(w.db, "SELECT count(*) c FROM open_gaps WHERE scope LIKE 'prs:%'"), 0);
  at(min(10));
  putEntry(w, { gen: 2, lo: min(9), prs: [prLine(7, 'ACME-7-x')] });
  json(ingest(w));
  assert.equal(count(w.db, "SELECT count(*) c FROM ingest_obs WHERE phase='assessed' AND scope='prs:o/n'"), 1);
});

test('LC5 verify names the first bad event', () => {
  const w = world();
  assert.equal(cli(w, ['verify']).status, 0);
  const v = json(cli(w, ['verify', '--json']));
  assert.equal(v.ok, true);
  w.db.exec('DROP TRIGGER events_no_update');
  w.db.exec("UPDATE events SET prev='bad' WHERE id=1");
  const r = cli(w, ['verify']);
  assert.equal(r.status, 1);
  assert.match(r.stderr, /event 1\b/);
  const j = cli(w, ['verify', '--json']);
  assert.equal(j.status, 1);
  assert.equal(JSON.parse(j.stdout).first_bad, 1);
});

test('LC6 a disabled ingest purges generations at most the current, and disable waits 30 s for the lock', async () => {
  const w = world();
  for (const op of ['disable', 'enable', 'disable']) assert.equal(cli(w, [op]).status, 0);
  assert.equal(meta(w.db, 'generation'), '2');
  const n = nEvents(w.db);
  for (const name of ['1-a.obs', '2-b.obs', '3-c.obs']) fs.mkdirSync(path.join(w.spool, name));
  for (const name of ['1-a.drop', '2-b.drop', '3-d.drop']) fs.writeFileSync(path.join(w.spool, name), '{}', { mode: 0o600 });
  assert.equal(ingest(w).status, 0);
  assert.deepEqual(fs.readdirSync(w.spool).sort(), ['3-c.obs', '3-d.drop']);
  assert.equal(nEvents(w.db), n);
  assert.equal(cli(w, ['enable']).status, 0);
  fs.mkdirSync(path.join(w.spool, '3-z.obs'));
  const holder = track(spawn(process.execPath, ['--input-type=module', '-e', `import * as M from ${JSON.stringify(url('db.mjs'))}; M.lockIngest(${JSON.stringify(w.root)}); console.log('held'); process.stdin.resume();`], { env: { ...process.env, ...w.env }, stdio: ['pipe', 'pipe', 'ignore'] }));
  await new Promise((r) => holder.stdout.once('data', r));
  const t0 = Date.now();
  const d = await cliAsync(w, ['disable']).result;
  assert.equal(d.status, 0, d.stderr);
  assert.ok(Date.now() - t0 >= 29000);
  assert.equal(meta(w.db, 'enabled'), '0');
  assert.ok(fs.existsSync(path.join(w.spool, '3-z.obs')));
  holder.kill();
  await new Promise((r) => holder.on('exit', r));
  assert.equal(ingest(w).status, 0);
  assert.ok(gone(path.join(w.spool, '3-z.obs')));
});

function mirrorTouch(w, o = {}) {
  const t = Date.parse(process.env.HIMMEL_STATE_NOW);
  fs.writeFileSync(path.join(w.mirror, '.cursor.json'), JSON.stringify({ lastSync: o.lastSync ?? isoOf(t - 60000), total: 0, project: 'ACME' }));
}
function prep(w) {
  if (!fs.existsSync(w.statusLog)) fs.writeFileSync(w.statusLog, '', { mode: 0o600 });
  mirrorTouch(w);
}
const lastRun = (w) => one(w.db, 'SELECT * FROM ingest_runs ORDER BY started DESC, run DESC LIMIT 1');
const holdRow = (key, o = {}) => JSON.stringify({ ts: '2026-12-01T09:00:00Z', event: 'hold', key, owner: 'chief', reason: 'waiting on review', result: 'moved', ...o });

test('LC7 metrics through real ingest runs: kinds, outcomes, input completeness, percentiles and nulls', async () => {
  const w = world();
  const step = (n, o = {}) => {
    at(min(n));
    prep(w);
    if (o.entry) putEntry(w, { lo: min(n) - 20000, prs: [prLine(n, `ACME-${n}-x`)], ...o.entry });
    for (const f of o.files ?? []) fs.writeFileSync(path.join(w.spool, f), '', { mode: 0o600 });
    const r = cli(w, ['ingest', '--json'], o.env);
    return { r, row: lastRun(w) };
  };
  const expectRow = (s, kind, outcome, inputs) => {
    assert.equal(s.row.kind, kind);
    assert.equal(s.row.outcome, outcome);
    assert.equal(s.row.inputs_complete, inputs);
  };
  expectRow(step(1), 'initial', 'complete', 1);
  for (const n of [2, 3, 4]) {
    const s = step(n, { entry: {} });
    expectRow(s, 'incremental', 'complete', 1);
    assert.equal(s.row.selected, 1);
  }
  expectRow(step(5, { entry: { readOk: 0 } }), 'incremental', 'complete', 0);
  const filler = '{"event":"x","result":"nope"}\n'.repeat(100000);
  fs.writeFileSync(w.statusLog, filler);
  expectRow(step(6, { env: { HIMMEL_STATE_TEST_BUDGET: '120000,1' } }), 'incremental', 'budget-hit', 0);
  const seven = step(7, { files: ['skip.0', 'skip.1'] });
  expectRow(seven, 'incremental', 'empty', 1);
  assert.equal(seven.row.skips, 2);
  fs.writeFileSync(path.join(w.spool, 'overflow'), '');
  const eight = step(8, { env: { HIMMEL_STATE_TEST_FAULT: 'after-claim' } });
  assert.equal(eight.r.signal, 'SIGKILL');
  assert.equal(eight.row.ended, null);
  assert.equal(eight.row.outcome, null);
  assert.equal(eight.row.inputs_complete, null);
  at(min(19));
  const m = json(cli(w, ['metrics', '--since', isoOf(min(0)), '--json']));
  assert.deepEqual(m.runs, { initial: { complete: 1 }, incremental: { complete: 4, 'budget-hit': 1, empty: 1, aborted: 1 } });
  assert.equal(m.runs_inputs_incomplete, 2);
  assert.equal(m.incremental.count, 3);
  const ms3 = rows(w.db, "SELECT ms FROM ingest_runs WHERE kind='incremental' AND outcome='complete' AND inputs_complete=1 AND selected>=1").map((r) => r.ms).sort((a, b) => a - b);
  assert.equal(m.incremental.p50_ms, ms3[1]);
  assert.equal(m.incremental.max_ms, ms3[2]);
  assert.equal(m.skips, 2);
  assert.equal(m.discards['prs-incomplete'], 1);
  assert.deepEqual(Object.keys(m).sort(), ['discards', 'drops', 'incremental', 'max_body_ms', 'max_busy_ms', 'max_commit_ms', 'max_lock_ms', 'max_txn_ms', 'runs', 'runs_inputs_incomplete', 'skips', 'stale_assessments']);
  const none = json(cli(w, ['metrics', '--since', isoOf(min(500)), '--json']));
  for (const v of Object.values(none)) assert.equal(v, null);
  at(min(20));
  prep(w);
  putEntry(w, { lo: min(20) - 20000, prs: [prLine(30, 'ACME-30-x')] });
  const paused = cliAsync(w, ['ingest', '--json'], { HIMMEL_STATE_TEST_PAUSE: 'between-txn' });
  await waitFor(() => w.db.prepare('SELECT 1 x FROM pending_assess').get());
  await sleep(1200);
  release(w, 'between-txn');
  assert.equal((await paused.result).status, 0);
  assert.ok(lastRun(w).ms >= 1000);
});

test('LC8 a second open in this process keeps the first connection\'s locks', () => {
  const w = world();
  w.open();
  const other = `import { DatabaseSync } from 'node:sqlite'; const db = new DatabaseSync(process.argv[1]); db.prepare('SELECT count(*) FROM meta').get(); db.close();`;
  const r = spawnSync(process.execPath, ['--input-type=module', '-e', other, w.dbPath], { encoding: 'utf8' });
  assert.equal(r.status, 0, r.stderr);
  assert.ok(fs.existsSync(`${w.dbPath}-wal`), 'another process saw no lock and removed the WAL under this one');
});

test('LC8 hint convergence under both interleavings and concurrent enables', async () => {
  let w = world();
  assert.equal(cli(w, ['disable']).status, 0);
  const e = cliAsync(w, ['enable'], { HIMMEL_STATE_TEST_PAUSE: 'hint-after-read' });
  await waitFor(() => meta(w.open(), 'generation') === '2' && meta(w.db, 'enabled') === '1');
  await waitFor(() => fs.existsSync(path.join(w.root, 'test-release', 'hint-after-read.paused')));
  assert.equal(cli(w, ['disable']).status, 0);
  assert.equal(activeOf(w), null);
  release(w, 'hint-after-read');
  assert.equal((await e.result).status, 0);
  assert.equal(activeOf(w), null);
  assert.equal(cstat(w).active, 'ok');
  assert.equal(meta(w.db, 'enabled'), '0');

  w = world();
  const d = cliAsync(w, ['disable'], { HIMMEL_STATE_TEST_PAUSE: 'hint-after-read' });
  await waitFor(() => meta(w.open(), 'enabled') === '0');
  await waitFor(() => fs.existsSync(path.join(w.root, 'test-release', 'hint-after-read.paused')));
  assert.equal(cli(w, ['enable']).status, 0);
  const seq = meta(w.db, 'lifecycle_seq');
  assert.equal(activeOf(w), `2 ${seq}\n`);
  release(w, 'hint-after-read');
  assert.equal((await d.result).status, 0);
  assert.equal(activeOf(w), `2 ${seq}\n`);
  assert.equal(cstat(w).active, 'ok');

  w = world({ cliOnly: true });
  const pair = [cliAsync(w, ['enable']), cliAsync(w, ['enable'])];
  for (const p of pair) assert.equal((await p.result).status, 0);
  w.open();
  assert.equal(meta(w.db, 'generation'), '1');
  assert.equal(count(w.db, "SELECT count(*) c FROM events WHERE kind='state.enable'"), 1);
  assert.equal(activeOf(w), '1 1\n');
});

test('LC9 a purge never deletes a later generation, and a stale transaction 2 is fenced across a generation switch', async () => {
  let w = world();
  assert.equal(cli(w, ['disable']).status, 0);
  assert.equal(cli(w, ['enable']).status, 0);
  w.g = 2;
  fs.mkdirSync(path.join(w.spool, '2-old.obs'));
  const d = cliAsync(w, ['disable'], { HIMMEL_STATE_TEST_PAUSE: 'purge-after-read' });
  await waitFor(() => meta(w.open(), 'enabled') === '0');
  await sleep(400);
  assert.equal(cli(w, ['enable']).status, 0);
  w.g = 3;
  at(min(30));
  prep(w);
  const ent = putEntry(w, { gen: 3, lo: min(29), prs: [prLine(7, 'ACME-7-x')] });
  const drop = putDrop(w, { gen: 3, at: min(29) + 30000, scopes: ['prs:o/n'] });
  release(w, 'purge-after-read');
  assert.equal((await d.result).status, 0);
  assert.ok(gone(path.join(w.spool, '2-old.obs')));
  assert.ok(fs.existsSync(ent.dir) && fs.existsSync(drop));
  at(min(31));
  prep(w);
  lifeTx(w, (tx) => tx.cache("INSERT INTO cache_meta(key,value) VALUES ('epoch',?)", [isoOf(min(20))]));
  assert.equal(ingest(w).status, 0);
  assert.ok(one(w.db, "SELECT * FROM open_gaps WHERE scope='prs:o/n'"));
  assert.equal(one(w.db, "SELECT ok FROM assessment WHERE scope='prs:o/n'").ok, 0);

  w = world();
  at(min(1));
  prep(w);
  lifeTx(w, (tx) => tx.cache("INSERT INTO cache_meta(key,value) VALUES ('epoch',?)", [isoOf(min(-30))]));
  putEntry(w, { lo: min(1) - 20000, prs: [prLine(7, 'ACME-7-x')] });
  const c = cliAsync(w, ['ingest', '--json'], { HIMMEL_STATE_TEST_PAUSE: 'between-txn' });
  await waitFor(() => w.db.prepare('SELECT 1 x FROM pending_assess').get());
  await sleep(300);
  lifeTx(w, (tx) => tx.append({ ...SYS, kind: 'state.disable', subject: 'state', body: { generation: 1, reason: 't' } }));
  lifeTx(w, (tx) => tx.append({ ...SYS, kind: 'state.enable', subject: 'state', body: { generation: 2, scopes: [] } }));
  release(w, 'between-txn');
  const res = await c.result;
  assert.equal(res.status, 0, res.stderr);
  assert.equal(JSON.parse(res.stdout.trim()).outcome, 'stopped');
  assert.equal(count(w.db, 'SELECT count(*) c FROM assessment'), 0);
  assert.equal(count(w.db, "SELECT count(*) c FROM events WHERE kind='shadow.clock-start'"), 0);
  assert.equal(sstat(w).clean_days, 0);
});

test('LC10 cache-reset keeps the owned state and every pair reads unassessed; the status log reports cursor-lost', () => {
  const w = world();
  at(min(1));
  prep(w);
  assert.equal(ingest(w).status, 0);
  confirm(w);
  lifeTx(w, (tx) => {
    tx.append({ ...SYS, kind: 'shadow.diff', subject: 'pr:o/n#7@/a/doc.md', body: { class: 'a', subject: 'pr:o/n#7@/a/doc.md', since: isoOf(min(1)) } });
    tx.append({ ...SYS, kind: 'shadow.gap-open', subject: 'prs:o/n', body: { scope: 'prs:o/n', why: 'failed', since: isoOf(min(1)), until: isoOf(min(1)) } });
  });
  const keep = (s) => ({ open: s.open, gaps: s.gaps, roster: s.roster, clock_start: s.clock_start, clean_since: s.clean_since });
  const before = keep(sstat(w));
  assert.equal(cli(w, ['cache-reset']).status, 0);
  const after = sstat(w);
  assert.deepEqual(keep(after), before);
  assert.ok(after.pairs.every((p) => !p.fresh && p.last_ok === null));
  assert.equal(after.clean_days, 0);
  at(min(2));
  prep(w);
  assert.equal(ingest(w).status, 0);
  assert.ok(one(w.db, "SELECT * FROM shadow_open WHERE subject='status-log:cursor-lost'"));
  assert.ok(one(w.db, "SELECT * FROM shadow_open WHERE subject='pr:o/n#7@/a/doc.md'"));
  assert.equal(cli(w, ['source', 'rebase', 'status-log', 'operator checked']).status, 0);
  at(min(3));
  prep(w);
  assert.equal(ingest(w).status, 0);
  assert.equal(one(w.db, "SELECT ok FROM assessment WHERE scope='status-log'").ok, 1);
  assert.equal(count(w.db, "SELECT count(*) c FROM events WHERE kind='ingest.discontinuity' AND json_extract(body,'$.reason')='cursor-lost'"), 1);
});

test('LC11 an ingest read before cache-reset or a rebase is fenced: stopped, nothing imported', async () => {
  for (const op of ['cache-reset', 'rebase']) {
    const w = world();
    at(min(1));
    prep(w);
    assert.equal(ingest(w).status, 0);
    fs.appendFileSync(w.statusLog, `${holdRow('ACME-5')}\n`);
    const held = () => count(w.db, "SELECT count(*) c FROM events WHERE kind='ticket.held'");
    const c = cliAsync(w, ['ingest', '--json'], { HIMMEL_STATE_TEST_PAUSE: 'after-read' });
    await waitFor(() => one(w.open(), 'SELECT 1 x FROM ingest_runs WHERE ended IS NULL'));
    await sleep(500);
    const r = op === 'cache-reset' ? cli(w, ['cache-reset']) : cli(w, ['source', 'rebase', 'status-log', 'operator checked']);
    assert.equal(r.status, 0, r.stderr);
    const heldBefore = held();
    release(w, 'after-read');
    const res = await c.result;
    assert.equal(res.status, 0, res.stderr);
    assert.equal(JSON.parse(res.stdout.trim()).outcome, 'stopped', op);
    assert.equal(held(), heldBefore);
    assert.equal(count(w.db, 'SELECT count(*) c FROM assessment'), op === 'cache-reset' ? 0 : count(w.db, 'SELECT count(*) c FROM assessment'));
    at(min(2));
    prep(w);
    const next = json(ingest(w));
    assert.notEqual(next.outcome, 'stopped');
    assert.equal(held(), op === 'cache-reset' ? 0 : 1);
  }
});

function seedEpoch(w, ms = min(-30)) {
  lifeTx(w, (tx) => tx.cache("INSERT INTO cache_meta(key,value) VALUES ('epoch',?) ON CONFLICT(key) DO UPDATE SET value=excluded.value", [isoOf(ms)]));
}
function runAt(w, n, o = {}) {
  at(min(n), o.mono);
  if (o.mirror !== false) { prep(w); if (o.lastSync) mirrorTouch(w, { lastSync: o.lastSync }); }
  for (const e of [].concat(o.entry ?? [])) putEntry(w, { lo: min(n) - 20000, ...e });
  return runIn(w, o);
}
function withReducers(patch, fn) {
  const saved = {};
  for (const k of Object.keys(patch)) { saved[k] = R_.reducers[k]; R_.reducers[k] = patch[k](saved[k]); }
  try { return fn(); } finally { Object.assign(R_.reducers, saved); }
}
function stubOracle(w, mode) {
  const p = path.join(w.base, 'oracle.sh');
  fs.writeFileSync(p, `#!/usr/bin/env bash\nfor a in "$@"; do [ "$a" = --held ] && exit 0; done\ncase "$(cat "$(dirname "$0")/mode")" in\n  e3) exit 3;;\n  e2) exit 2;;\n  out) echo garbage; exit 0;;\n  slow) exec sleep 30;;\nesac\n`);
  fs.writeFileSync(path.join(w.base, 'mode'), mode);
  return p;
}
const withOracle = (p, fn) => { const old = I.hooks.orphan; I.hooks.orphan = p; try { return fn(); } finally { I.hooks.orphan = old; } };
const openRows = (w, cls) => rows(w.db, 'SELECT * FROM shadow_open WHERE class=? ORDER BY subject', [cls]);
function renewAll(w, nowMs, skip) {
  at(nowMs);
  fenceTx(w, (tx) => recordRenewals(tx, nowMs, skip));
}
function recordRenewals(tx, nowMs, skip = []) {
  for (const r of tx.all("SELECT scope, class FROM roster WHERE state='required'")) {
    if (skip.some((s) => r.scope.startsWith(s))) continue;
    const sample = r.scope.startsWith('jira-mirror:') ? nowMs - 2 * 3600000 : nowMs - 60000;
    S.recordPair(tx, r.class, r.scope, true, isoOf(sample), { boot: 'b0', mono: cs(sample) });
  }
}
const DOC = '/a/doc.md';
function startedWorld(days = 1, extraEntries = []) {
  const w = world();
  seedEpoch(w);
  runAt(w, 10, { entry: [{ prs: [prLine(7, 'ACME-7-x')] }, ...extraEntries] });
  confirm(w);
  runAt(w, 11, { entry: [{ prs: [prLine(8, 'ACME-8-x')] }] });
  assert.equal(count(w.db, "SELECT count(*) c FROM events WHERE kind='shadow.clock-start'"), 1);
  let t = min(11);
  fenceTx(w, (tx) => {
    for (let k = 0; k < days * 144; k++) {
      t += 10 * 60000;
      at(t);
      recordRenewals(tx, t);
    }
  });
  return { w, t };
}
const diffEv = (subject, cls = 'a') => ({ ...SYS, kind: 'shadow.diff', subject, body: { class: cls, subject, since: isoOf(min(1)) } });
const clearEv = (subject, cls = 'a') => ({ ...SYS, kind: 'shadow.clear', subject, body: { class: cls, subject } });

test('SD1 class (a): oracle parity on one snapshot, counted differences, doc-qualified subjects, oracle failures', () => {
  let w = world();
  seedEpoch(w);
  putRecord(w, 'ACME-5', { state: 'wrapped' });
  const prs = [prLine(5, 'ACME-5-x'), prLine(12, 'ACME-12-y')];
  const seen = [];
  const base = S.makeAssess(w.db);
  const spy = { ...base, observation: (h) => { seen.push({ db: h.dbUnowned, oracle: S.runOracle(h) }); return base.observation(h); } };
  runAt(w, 10, { entry: { prs, queue: QUEUE_HELD }, assess: spy });
  assert.deepEqual(seen[0].db, [5]);
  assert.deepEqual(seen[0].oracle.unmapped, [5]);
  assert.equal(count(w.db, 'SELECT count(*) c FROM shadow_open'), 0);

  w = world();
  seedEpoch(w);
  putRecord(w, 'ACME-5', { state: 'wrapped' });
  const keepLive = (orig) => (tx, row) => orig(tx, row.body.key === 'ACME-5' ? { ...row, body: { ...row.body, state: 'live' } } : row);
  withReducers({ 'ticket.record': keepLive }, () => {
    runAt(w, 10, { entry: { prs, queue: QUEUE_HELD } });
    assert.deepEqual(openRows(w, 'a').map((r) => r.subject), [`pr:o/n#5@${DOC}`]);
    runAt(w, 11, { entry: { prs, queue: QUEUE_HELD } });
  });
  assert.equal(kinds(w.db, 'shadow.diff').filter((e) => e.body.class === 'a').length, 1);
  runAt(w, 12, { entry: { prs, queue: QUEUE_HELD } });
  assert.deepEqual(kinds(w.db, 'shadow.clear').map((e) => e.subject).sort(), ['pr:o/n#5@/a/doc.md', 'workers:ACME-5']);
  assert.equal(openRows(w, 'a').length, 0);

  for (const mode of ['e3', 'e2', 'out', 'slow']) {
    w = world();
    seedEpoch(w);
    lifeTx(w, (tx) => tx.append(diffEv(`pr:o/n#5@${DOC}`)));
    const stub = stubOracle(w, mode);
    withOracle(stub, () => runAt(w, 10, { entry: { prs, queue: QUEUE_HELD } }));
    const a = one(w.db, `SELECT * FROM assessment WHERE scope='queue:${DOC}'`);
    assert.equal(a.ok, 0, mode);
    assert.equal(a.last_ok, null, mode);
    assert.ok(one(w.db, `SELECT * FROM open_gaps WHERE scope='queue:${DOC}'`), mode);
    assert.equal(openRows(w, 'a').length, 1, mode);
    assert.equal(count(w.db, 'SELECT count(*) c FROM pending_assess'), 0, mode);
  }
});

test('SD2 classes (b), (g) and (c): counted differences open under a faulty registry and clear under the real one', () => {
  const w = world();
  seedEpoch(w);
  putRecord(w, 'ACME-9', { state: 'live', lock_seen: true });
  fs.mkdirSync(path.join(w.holds, 'slugA'), { recursive: true, mode: 0o700 });
  fs.writeFileSync(path.join(w.holds, 'slugA', 'f'), 'ACME-9\tlbl\t/abs/doc\tbrief\t\n');
  fs.writeFileSync(w.statusLog, `${holdRow('ACME-2')}\n`);
  const mirrorFiles = (lastSync) => {
    for (const [k, labels, cat] of [['ACME-1', ['held'], 'To Do'], ['ACME-3', ['held'], 'Done']]) {
      const f = path.join(w.mirror, `${k}.md`);
      fs.writeFileSync(f, `---\nkey: "${k}"\nstatus: "x"\nstatusCategory: "${cat}"\nlabels: ${JSON.stringify(labels)}\nlinks:\n  blocks: []\n---\n\n# ${k}\n`);
      fs.utimesSync(f, new Date(min(0)), new Date(min(0)));
    }
    fs.writeFileSync(path.join(w.mirror, '.cursor.json'), JSON.stringify({ lastSync, total: 2, project: 'ACME' }));
  };
  const faulty = {
    'ticket.record': (orig) => (tx, row) => orig(tx, { ...row, body: { ...row.body, lock_seen: undefined } }),
    'hold.row': (orig) => (tx, row) => orig(tx, { ...row, body: { ...row.body, doc: undefined } }),
  };
  withReducers(faulty, () => { at(min(10)); mirrorFiles(isoOf(min(9))); runIn(w); });
  assert.deepEqual(openRows(w, 'b').map((r) => r.subject), ['workers:ACME-9']);
  assert.deepEqual(openRows(w, 'g').map((r) => r.subject), ['holds:slugA/f']);
  assert.deepEqual(openRows(w, 'c').map((r) => [r.subject, JSON.parse(one(w.db, 'SELECT body FROM events WHERE kind=? AND subject=?', ['shadow.diff', r.subject]).body).detail]),
    [['ACME-1', 'label-mismatch'], ['ACME-2', 'mirror-missing']]);
  assert.equal(one(w.db, "SELECT last_ok FROM assessment WHERE scope='jira-mirror:ACME'").last_ok, isoOf(min(9)));
  at(min(11));
  mirrorFiles(isoOf(min(10)));
  runIn(w);
  assert.equal(openRows(w, 'b').length + openRows(w, 'g').length, 0);
  assert.equal(openRows(w, 'c').length, 2);
  assert.equal(one(w.db, "SELECT last_ok FROM assessment WHERE scope='jira-mirror:ACME'").last_ok, isoOf(min(10)));
});

test('SD3 the clock: awaiting, start after confirm, seven days, outage gaps, blockers and disable reset', () => {
  let { w, t } = startedWorld(7);
  let s = stat(w);
  assert.equal(s.state, 'running');
  assert.equal(s.clean_days, 7);
  const n = nEvents(w.db);
  sstat(w);
  assert.equal(nEvents(w.db), n);

  const base = (t - min(0)) / 60000;
  runAt(w, base + 10, { entry: { prs: [prLine(9, 'ACME-9-x')] }, lastSync: isoOf(t - 3600000) });
  const before = nEvents(w.db);
  const B = base + 30;
  runAt(w, B, { entry: { prs: [prLine(10, 'ACME-10-x')] }, lastSync: isoOf(min(B) - 3600000) });
  const opened = kinds(w.db, 'shadow.gap-open').filter((e) => e.id > before);
  assert.deepEqual(opened.map((e) => e.subject).sort(), ['holds-register', `prs:o/n`, `queue:${DOC}`, 'status-log', 'workers'].sort());
  for (const e of opened) assert.equal(e.body.why, 'expired');
  assert.equal(kinds(w.db, 'shadow.gap-close').filter((e) => e.id > before).length, 5);
  assert.equal(meta(w.db, 'clean_since'), isoOf(min(B)));
  assert.equal(stat(w).clean_days, 0);

  ({ w } = startedWorld(1));
  const T = min(11) + 144 * 600000;
  at(T);
  assert.equal(stat(w).clean_days, 1);
  lifeTx(w, (tx) => { for (const k of ['a', 'b', 'c']) tx.append(diffEv(`pr:o/n#${k}@${DOC}`)); });
  assert.equal(stat(w).clean_days, 0);
  lifeTx(w, (tx) => { tx.append(clearEv(`pr:o/n#a@${DOC}`)); tx.append(clearEv(`pr:o/n#b@${DOC}`)); });
  assert.equal(stat(w).clean_days, 0);
  lifeTx(w, (tx) => tx.append(clearEv(`pr:o/n#c@${DOC}`)));
  at(T + 24 * 3600000);
  renewAll(w, T + 24 * 3600000);
  assert.equal(stat(w).clean_days, 0, 'a clear moves clean_since to now');

  ({ w, t } = startedWorld(1));
  const other = (n2) => ({ repo: 'x/y', doc: '/b/doc.md', readOk: 0, prs: [prLine(n2, `ACME-${n2}-x`)] });
  runAt(w, (t - min(0)) / 60000 + 10, { entry: other(40) });
  renewAll(w, t + 12 * 60000, ['prs:x/y', 'queue:/b/']);
  assert.equal(stat(w).clean_days, 0);

  ({ w, t } = startedWorld(1));
  const stub = stubOracle(w, 'e2');
  withOracle(stub, () => runAt(w, (t - min(0)) / 60000 + 10, { entry: { prs: [prLine(41, 'ACME-41-x')] } }));
  renewAll(w, t + 11 * 60000, [`queue:${DOC}`]);
  assert.equal(stat(w).clean_days, 0);

  ({ w } = startedWorld(1));
  lifeTx(w, (tx) => tx.append({ ...SYS, kind: 'state.disable', subject: 'state', body: { generation: 1, reason: 't' } }));
  lifeTx(w, (tx) => tx.append({ ...SYS, kind: 'state.enable', subject: 'state', body: { generation: 2, scopes: [] } }));
  s = sstat(w);
  assert.equal(s.state, 'awaiting-first-complete');
  assert.equal(s.roster_confirmed, null);
  assert.equal(s.clean_days, 0);
});

test('SD4 explain is doc-qualified, trust text, and moves clean_since', () => {
  const w = world();
  at(min(5));
  const a = `pr:o/n#7@/abs/docA.md`, b = `pr:o/n#7@/abs/docB.md`;
  lifeTx(w, (tx) => { tx.append(diffEv(a)); tx.append(diffEv(b)); });
  const r = cli(w, ['shadow', 'explain', 'a', a, 'closed by operator']);
  assert.equal(r.status, 0, r.stderr);
  const ex = kinds(w.db, 'shadow.explain');
  assert.equal(ex.length, 1);
  assert.equal(ex[0].trust, 'text');
  assert.equal(one(w.db, 'SELECT state FROM shadow_open WHERE subject=?', [a]).state, 'explained');
  assert.equal(one(w.db, 'SELECT state FROM shadow_open WHERE subject=?', [b]).state, 'open');
  assert.equal(meta(w.db, 'clean_since'), isoOf(min(5)));
  assert.equal(cli(w, ['shadow', 'explain', 'a', 'pr:o/n#99@/none', 'x']).status, 2);
});

test('SD5 JSON key lists are exactly the spec lists', () => {
  const w = world();
  fs.writeFileSync(path.join(w.holds, 'OFF'), '');
  const s = sstat(w);
  assert.deepEqual(Object.keys(s).sort(), [...S.SHADOW_DURABLE_FIELDS, ...S.SHADOW_LIVE_FIELDS].sort());
  assert.deepEqual(Object.keys(s).filter((k) => S.SHADOW_DURABLE_FIELDS.includes(k)).sort(), [...S.SHADOW_DURABLE_FIELDS].sort());
  assert.equal(s.holds_off, true);
  assert.equal(s.clean_days, 0);
  const c = cstat(w);
  assert.deepEqual(Object.keys(c).sort(), ['active', 'enabled', 'generation', 'modes_ok', 'pending_migrations', 'schema_version', 'sources', 'spool', 'writer_min_version']);
  assert.deepEqual(Object.keys(c.spool).sort(), ['drop', 'obs', 'overflow', 'skip', 'tmp']);
  assert.equal(c.pending_migrations, 0);
  fs.rmSync(path.join(w.holds, 'OFF'));
  assert.equal(sstat(w).holds_off, false);
});

test('SD6 replay keeps the durable fields, resets the live ones, and the first run reports cursor-lost', () => {
  const { w } = startedWorld(1);
  const durable = (s) => Object.fromEntries(S.SHADOW_DURABLE_FIELDS.map((k) => [k, s[k]]));
  lifeTx(w, (tx) => tx.append(diffEv(`pr:o/n#3@${DOC}`)));
  const src = durable(sstat(w));
  const w2 = world({ cliOnly: true });
  w2.use();
  M.resolveRoot({ create: true });
  M.replay(w.dbPath, w2.dbPath);
  fs.writeFileSync(path.join(w2.root, 'active'), `${src.generation} ${meta(w2.open(), 'lifecycle_seq')}\n`, { mode: 0o600 });
  const dst = sstat(w2);
  assert.deepEqual(durable(dst), src);
  assert.equal(dst.clean_days, 0);
  assert.ok(dst.pairs.every((p) => !p.fresh && p.last_ok === null));
  assert.equal(cstat(w2).active, 'ok');
  at(min(2000));
  prep(w2);
  assert.equal(ingest(w2).status, 0);
  assert.ok(one(w2.db, "SELECT * FROM shadow_open WHERE subject='status-log:cursor-lost'"));
  assert.ok(one(w2.db, "SELECT * FROM shadow_open WHERE subject=?", [`pr:o/n#3@${DOC}`]));
  assert.equal(sstat(w2).clean_days, 0);
  assert.equal(count(w2.db, "SELECT count(*) c FROM events WHERE kind='ticket.held'"), 0);
  assert.equal(cli(w2, ['source', 'rebase', 'status-log', 'checked']).status, 0);
  at(min(2001));
  prep(w2);
  assert.equal(ingest(w2).status, 0);
  assert.equal(count(w2.db, "SELECT count(*) c FROM events WHERE kind='shadow.gap-close' AND json_extract(body,'$.scope')='status-log'") > 0, true);
  assert.equal(sstat(w2).clean_days, 0);
});

const prSeen = (tx, n, branch, o = {}) => tx.append({
  ...SYS, kind: 'pr.seen', subject: `o/n#${n}`, body: { repo: 'o/n', number: n, branch, author: o.author ?? 'human', is_draft: o.draft ? 1 : 0, is_fork: 0, created_at: o.created ?? '2026-11-30T00:00:00Z', gh_state: 'open' },
});

test('SD7 class (t) tokens, departure reasons with a positive and a negative pair each, and oracle parity details', () => {
  assert.deepEqual(S.parseTick(['#12:40m:dispatch-owed,#13:11m']), [12, 13]);
  assert.deepEqual(S.parseTick(['#12:40m:dispatch-owed', '#13:11m']), [12, 13]);
  assert.deepEqual(S.parseTick(['none']), []);
  assert.equal(S.parseTick(['?']), null);
  const w = world();
  const lo = Date.parse('2026-12-01T10:00:00Z');
  const h = { repo: 'o/n', lo, grace: 15, ownerKeys: ['ACME-3'], cloudKeys: ['ACME-4'] };
  fenceTx(w, (tx) => {
    prSeen(tx, 1, 'ACME-1-x', { draft: true });
    prSeen(tx, 2, 'ACME-2-x', { created: '2026-12-01T09:55:00Z' });
    prSeen(tx, 3, 'ACME-3-x');
    prSeen(tx, 4, 'ACME-4-x');
    prSeen(tx, 5, 'plain-branch');
    prSeen(tx, 6, 'ACME-6-x');
    prSeen(tx, 7, 'bot-x', { author: 'dependabot[bot]' });
    prSeen(tx, 8, 'ACME-8-x');
    prSeen(tx, 9, 'ACME-9-x', { draft: true });
    prSeen(tx, 10, 'ACME-10-x', { created: '2026-11-01T00:00:00Z' });
    tx.append({ ...SYS, kind: 'ticket.record', subject: 'ACME-8', body: { key: 'ACME-8', state: 'live', record_present: 1 } });
    const dep = S.classifyDepartures(tx, h, new Set([7, 8, 9]), new Set([1, 2, 3, 4, 5, 6, 9, 10]));
    assert.deepEqual(dep, { draft: 1, grace: 1, 'lock-owner': 1, cloud: 1, 'no-branch': 1, other: 2, 'dependabot-other-repo': 1, 'record-owner': 1 });
    assert.deepEqual(S.classifyDepartures(tx, h, new Set([1, 9]), new Set([1, 9])), {});
  });
  const cases = [
    ['queue: #12 HELD wake=pr:9', [5, 12]],
    ['queue: acme-12 HELD wake=pr:9 resume=/abs/doc', [5]],
    ['queue: #12, acme-5 HELD wake=pr:9 resume=/abs/doc', []],
  ];
  for (const [queue, unowned] of cases) {
    const w2 = world();
    seedEpoch(w2);
    const seen = [];
    const base = S.makeAssess(w2.db);
    const spy = { ...base, observation: (hh) => { seen.push({ db: hh.dbUnowned, or: S.runOracle(hh) }); return base.observation(hh); } };
    runAt(w2, 10, { entry: { prs: [prLine(12, 'ACME-12-x'), prLine(5, 'ACME-5-x')], queue, tick: '#12:40m,#5:11m' }, assess: spy });
    assert.deepEqual(seen[0].db, unowned, queue);
    assert.deepEqual(seen[0].or.unmapped ?? [], unowned, queue);
    assert.equal(openRows(w2, 'a').length, 0, queue);
  }
  const w3 = world();
  seedEpoch(w3);
  runAt(w3, 10, { entry: { prs: [prLine(12, 'ACME-12-x')], queue: 'queue: #12 HELD wake=pr:9 resume=/abs/doc', tick: '#12:40m' } });
  assert.equal(stat(w3).departures.other, 1);
  assert.equal(openRows(w3, 'a').length, 0);
  runAt(w3, 11, { entry: { prs: [prLine(12, 'ACME-12-x')], queue: 'queue: #12 HELD wake=pr:9 resume=/abs/doc', tick: '?' } });
  assert.equal(count(w3.db, "SELECT count(*) c FROM shadow_open WHERE class='t'"), 0);
});

test('SD7 departures from a retired scope leave shadow-status; active scopes still count', () => {
  const w = world();
  seedEpoch(w);
  lifeTx(w, (tx) => {
    for (const doc of ['/a/live.md', '/a/gone.md']) {
      tx.append({ ...SYS, kind: 'shadow.scope-add', subject: `queue:${doc}`, body: { scope: `queue:${doc}`, class: 'a', reason: 'observed' } });
      tx.cache('INSERT INTO cache_meta(key,value) VALUES (?,?)', [`dep:queue:${doc}`, JSON.stringify(doc === '/a/live.md' ? { grace: 1, other: 2 } : { grace: 10, other: 20 })]);
    }
  });
  assert.deepEqual(stat(w).departures, { grace: 11, other: 22 });
  lifeTx(w, (tx) => tx.append({ ...SYS, kind: 'shadow.scope-retire', subject: 'queue:/a/gone.md', body: { scope: 'queue:/a/gone.md', reason: 'chief ended' } }));
  assert.deepEqual(stat(w).departures, { grace: 1, other: 2 });
});

test('TX1 workers, holds and mirror directory listings happen outside the write transaction', () => {
  const w = world();
  seedEpoch(w);
  const roots = [w.workers, w.holds, w.mirror];
  const real = fs.readdirSync;
  const inside = [];
  const listed = new Set();
  putRecord(w, 'ACME-5', { state: 'wrapped' });
  try {
    fs.readdirSync = (p, o) => {
      const root = roots.find((r) => String(p).startsWith(r));
      if (root) { listed.add(root); if (w.db?.isTransaction) inside.push(String(p)); }
      return real(p, o);
    };
    at(min(10));
    prep(w);
    runIn(w);
  } finally { fs.readdirSync = real; }
  assert.equal(listed.size, 3);
  assert.deepEqual(inside, []);
});

test('SD8 a crash between the transactions retries only the oracle on the retained snapshot; in-transaction re-checks publish nothing', () => {
  let w = world();
  seedEpoch(w);
  const rec = putRecord(w, 'ACME-5', { state: 'wrapped' });
  at(min(10));
  prep(w);
  putEntry(w, { lo: min(10) - 20000, prs: [prLine(5, 'ACME-5-x')] });
  const k = cli(w, ['ingest'], { HIMMEL_STATE_TEST_FAULT: 'between-txn' });
  assert.equal(k.signal, 'SIGKILL');
  assert.equal(count(w.open(), 'SELECT count(*) c FROM pending_assess'), 1);
  const stored = JSON.parse(one(w.db, 'SELECT db_unowned FROM pending_assess').db_unowned);
  assert.deepEqual(stored, [5]);
  fs.writeFileSync(rec, '{"state":"live"}\n');
  at(min(11));
  prep(w);
  assert.equal(ingest(w).status, 0);
  assert.equal(count(w.db, "SELECT count(*) c FROM ingest_obs WHERE phase='assessed' AND scope=?", [`queue:${DOC}`]), 1);
  assert.equal(openRows(w, 'a').length, 0);
  assert.equal(count(w.db, 'SELECT count(*) c FROM pending_assess'), 0);

  w = world();
  seedEpoch(w);
  putRecord(w, 'ACME-5', { state: 'wrapped' });
  at(min(10));
  prep(w);
  putEntry(w, { lo: min(10) - 20000, prs: [prLine(5, 'ACME-5-x')] });
  assert.equal(cli(w, ['ingest'], { HIMMEL_STATE_TEST_FAULT: 'between-txn' }).signal, 'SIGKILL');
  fs.rmSync(path.join(w.open() && w.snap, fs.readdirSync(w.snap)[0]), { recursive: true });
  at(min(11));
  prep(w);
  assert.equal(ingest(w).status, 0);
  assert.equal(count(w.db, "SELECT count(*) c FROM ingest_obs WHERE phase='assessed' AND scope=?", [`queue:${DOC}`]), 0);
  assert.equal(count(w.db, "SELECT count(*) c FROM assessment WHERE scope=?", [`queue:${DOC}`]), 0);

  for (const how of ['newer', 'removed']) {
    w = world();
    seedEpoch(w);
    runAt(w, 10, { entry: { prs: [prLine(5, 'ACME-5-x')] }, assess: { ...S.makeAssess(w.db), observation(hh) {
      const fence = { generation: hh.generation, run: hh.run };
      M.transact(w.db, (tx) => {
        if (how === 'newer') tx.cache("INSERT INTO ingest_obs(obs,scope,run,lo,phase,why,ok,complete,rows,skipped,ms) VALUES ('newer',?,?,?, 'assessed',NULL,1,1,0,NULL,0)", [`queue:${DOC}`, hh.run, isoOf(hh.lo + 60000)]);
        else tx.cache('DELETE FROM pending_assess WHERE obs=?', [hh.obs]);
      }, { fence });
      const before = nEvents(w.db);
      const v = S.makeAssess(w.db).observation(hh);
      assert.equal(v, 'stale');
      assert.equal(nEvents(w.db), before);
      return v;
    } } });
    assert.equal(count(w.db, 'SELECT count(*) c FROM assessment WHERE class=? AND scope=?', ['a', `queue:${DOC}`]), 0, how);
  }
});

test('SD9 drop and overflow markers open gaps that close only on a later sample', () => {
  const w = world();
  seedEpoch(w);
  runAt(w, 10, { entry: [{ prs: [prLine(7, 'ACME-7-x')] }, { doc: '/b/doc.md', prs: [prLine(7, 'ACME-7-x')] }] });
  const T = min(20);
  putDrop(w, { at: T, scopes: [`queue:${DOC}`], id: 'd1' });
  runAt(w, 21);
  assert.deepEqual(rows(w.db, 'SELECT scope FROM open_gaps').map((r) => r.scope).filter((s) => s.startsWith('queue:') || s.startsWith('prs:')), [`queue:${DOC}`]);
  runAt(w, 22, { entry: { lo: min(19), prs: [prLine(7, 'ACME-7-x')] } });
  assert.ok(one(w.db, `SELECT * FROM open_gaps WHERE scope='queue:${DOC}'`));
  putDrop(w, { at: T + 5 * 60000, scopes: [`queue:${DOC}`], id: 'd2' });
  runAt(w, 26);
  assert.equal(one(w.db, `SELECT until FROM open_gaps WHERE scope='queue:${DOC}'`).until, isoOf(T + 5 * 60000));
  runAt(w, 27, { entry: { lo: min(23), prs: [prLine(7, 'ACME-7-x')] } });
  assert.ok(one(w.db, `SELECT * FROM open_gaps WHERE scope='queue:${DOC}'`));
  runAt(w, 28, { entry: { prs: [prLine(7, 'ACME-7-x')] } });
  assert.equal(one(w.db, `SELECT * FROM open_gaps WHERE scope='queue:${DOC}'`), undefined);
  assert.equal(meta(w.db, 'clean_since') >= isoOf(min(28)), true);

  confirm(w);
  putDrop(w, { at: min(30), scopes: ['queue:/c/new.md'], id: 'd3' });
  runAt(w, 31);
  assert.ok(one(w.db, "SELECT * FROM open_gaps WHERE scope='queue:/c/new.md'"));
  assert.equal(meta(w.db, 'roster_dirty'), '1');
  assert.equal(one(w.db, "SELECT state FROM roster WHERE scope='queue:/c/new.md'").state, 'required');

  fs.writeFileSync(path.join(w.spool, 'overflow'), '');
  runAt(w, 32);
  assert.ok(one(w.db, `SELECT * FROM open_gaps WHERE scope='prs:o/n'`));
  assert.ok(one(w.db, `SELECT * FROM open_gaps WHERE scope='queue:/b/doc.md'`));
  assert.equal(count(w.db, "SELECT count(*) c FROM events WHERE kind='ingest.dropped' AND json_extract(body,'$.overflow')=1"), 1);

  const s = startedWorld(1);
  at(s.t);
  assert.equal(stat(s.w).clean_days, 1);
  putDrop(s.w, { at: s.t, scopes: [] });
  assert.equal(stat(s.w).clean_days, 0);
  assert.equal(stat(s.w).pending_losses.length, 1);
  fs.rmSync(path.join(s.w.spool, fs.readdirSync(s.w.spool).find((n) => n.endsWith('.drop'))));
  fs.writeFileSync(path.join(s.w.spool, 'overflow.claimed'), '');
  assert.equal(stat(s.w).clean_days, 0);
});

test('SD10 two docs on one repo with a kill between the transactions: selected, superseded and applied sets', () => {
  const w = world();
  seedEpoch(w);
  const docB = '/b/doc.md';
  at(min(13));
  prep(w);
  lifeTx(w, (tx) => tx.append(diffEv(`pr:o/n#7@${DOC}`)));
  putEntry(w, { lo: min(10), prs: [prLine(7, 'ACME-7-x'), prLine(8, 'ACME-8-x')] });
  putEntry(w, { lo: min(11), doc: docB, prs: [prLine(8, 'ACME-8-x'), prLine(9, 'ACME-9-x')] });
  putEntry(w, { lo: min(12), readOk: 0, prs: [] });
  assert.equal(cli(w, ['ingest'], { HIMMEL_STATE_TEST_FAULT: 'between-txn' }).signal, 'SIGKILL');
  putRecord(w, 'ACME-9', { state: 'live' });
  at(min(14));
  prep(w);
  assert.equal(ingest(w).status, 0);
  const obs = rows(w.db, 'SELECT scope, phase, why, lo FROM ingest_obs ORDER BY lo, scope');
  const find = (scope, lo) => obs.find((o) => o.scope === scope && o.lo === isoOf(lo));
  assert.equal(find(`queue:${DOC}`, min(10)).why, 'superseded');
  assert.equal(find(`queue:${docB}`, min(11)).phase, 'assessed');
  assert.equal(find(`queue:${DOC}`, min(12)).phase, 'discarded');
  assert.equal(find(`queue:${DOC}`, min(12)).why, 'prs-incomplete');
  assert.deepEqual(rows(w.db, "SELECT number FROM prs WHERE gh_state='open' ORDER BY number").map((r) => r.number), [8, 9]);
  assert.deepEqual(openRows(w, 'a').map((r) => r.subject), [`pr:o/n#7@${DOC}`]);
  assert.ok(one(w.db, `SELECT * FROM open_gaps WHERE scope='queue:${DOC}'`));
});

test('SD11 roster membership: an unobserved confirmed scope blocks the clock; a new chief restarts credit at the later of success and confirm', () => {
  let w = world();
  seedEpoch(w);
  runAt(w, 10, { entry: { prs: [prLine(7, 'ACME-7-x')] } });
  assert.equal(cli(w, ['scope', 'add', 'queue:/never/doc.md', 'chief not yet seen']).status, 0);
  confirm(w);
  runAt(w, 11, { entry: { prs: [prLine(8, 'ACME-8-x')] } });
  runAt(w, 12, { entry: { prs: [prLine(9, 'ACME-9-x')] } });
  assert.equal(count(w.db, "SELECT count(*) c FROM events WHERE kind='shadow.clock-start'"), 0);
  assert.equal(stat(w).pairs.find((p) => p.scope === 'queue:/never/doc.md').fresh, false);
  assert.equal(cli(w, ['scope', 'retire', 'queue:/never/doc.md', 'gone']).status, 0);
  confirm(w);
  runAt(w, 13, { entry: { prs: [prLine(10, 'ACME-10-x')] } });
  assert.equal(count(w.db, "SELECT count(*) c FROM events WHERE kind='shadow.clock-start'"), 1);

  const s = startedWorld(1);
  w = s.w;
  at(s.t);
  assert.equal(stat(w).clean_days, 1);
  const T = (s.t - min(0)) / 60000;
  runAt(w, T + 10, { entry: { doc: '/c/doc.md', prs: [prLine(11, 'ACME-11-x')] } });
  assert.equal(meta(w.db, 'roster_dirty'), '1');
  assert.equal(stat(w).clean_days, 0);
  at(min(T + 10) + 60000);
  const conf = cli(w, ['roster', 'confirm', 'new chief']);
  assert.equal(conf.status, 0);
  assert.equal(meta(w.db, 'clean_since'), isoOf(min(T + 10) + 60000));
});

test('SD12 sample-time freshness and stale spool temp entries', () => {
  const w = world();
  seedEpoch(w);
  runAt(w, 10, { entry: { prs: [prLine(7, 'ACME-7-x')] } });
  confirm(w);
  runAt(w, 11, { entry: { prs: [prLine(8, 'ACME-8-x')] } });
  assert.equal(count(w.db, "SELECT count(*) c FROM events WHERE kind='shadow.clock-start'"), 1);
  at(min(36));
  prep(w);
  putEntry(w, { lo: min(36) - 20 * 60000, prs: [prLine(9, 'ACME-9-x')] });
  runIn(w);
  const s = stat(w);
  assert.equal(one(w.db, `SELECT ok FROM assessment WHERE scope='queue:${DOC}'`).ok, 1);
  assert.equal(s.pairs.find((p) => p.scope === `queue:${DOC}`).fresh, false);
  assert.equal(s.clean_days, 0);
  const s2 = startedWorld(1);
  at(s2.t);
  assert.equal(stat(s2.w).clean_days, 1);
  const tmp = path.join(s2.w.spool, '1-old.tmp');
  fs.mkdirSync(tmp);
  fs.utimesSync(tmp, new Date(s2.t - 11 * 60000), new Date(s2.t - 11 * 60000));
  assert.equal(stat(s2.w).clean_days, 0);
  fs.rmSync(tmp, { recursive: true });
  assert.equal(stat(s2.w).clean_days, 1);
});

test('SD12 an unreadable spool entry marks the scan stale and a drop is judged by the snapshot generation', (t) => {
  const dir = fs.mkdtempSync(path.join(SCRATCH, 'spoolscan.'));
  fs.writeFileSync(path.join(dir, '2-a.drop'), '');
  const scan = S.spoolScan(dir, 1, new Date(ORIGIN).toISOString());
  assert.deepEqual(scan.losses, []);
  assert.deepEqual(scan.drops, [{ n: '2-a.drop', gen: 2 }]);
  assert.equal(scan.stale, false);
  if (process.getuid && process.getuid() === 0) { t.skip('root reads through a mode 0 directory'); return; }
  fs.chmodSync(dir, 0o444);
  try {
    assert.equal(S.spoolScan(dir, 1, new Date(ORIGIN).toISOString()).stale, true);
  } finally { fs.chmodSync(dir, 0o700); }
  assert.equal(S.spoolScan(path.join(dir, 'missing'), 1, new Date(ORIGIN).toISOString()).stale, false);
  assert.equal(S.spoolScan(path.join(dir, '2-a.drop', 'x'), 1, new Date(ORIGIN).toISOString()).stale, true);
});

test('SD13 mirror bounds, deferral, held label without a hold and a wrong project', () => {
  const w = world();
  seedEpoch(w);
  const L = min(100);
  at(L + 60000);
  fenceTx(w, (tx) => S.recordPair(tx, 'c', 'jira-mirror:ACME', true, isoOf(L), { boot: 'b0', mono: cs(L) }));
  const fresh = (ms) => { at(ms); return stat(w).pairs.find((p) => p.scope === 'jira-mirror:ACME').fresh; };
  assert.equal(fresh(L + 24 * 3600000 - 60000), true);
  assert.equal(fresh(L + 24 * 3600000 + 60000), false);
  const n0 = nEvents(w.db);
  at(L + 25 * 3600000);
  mirrorTouch(w, { lastSync: isoOf(L + 25 * 3600000 - 60000) });
  runIn(w);
  const opened = kinds(w.db, 'shadow.gap-open').filter((e) => e.id > n0 && e.subject === 'jira-mirror:ACME');
  assert.equal(opened[0].body.since, isoOf(L + 24 * 3600000));
  assert.equal(opened[0].body.why, 'expired');
  assert.equal(one(w.db, "SELECT * FROM open_gaps WHERE scope='jira-mirror:ACME'"), undefined);
  assert.equal(one(w.db, "SELECT ok FROM assessment WHERE scope='jira-mirror:ACME'").ok, 1);
  at(L + 26 * 3600000);
  fs.writeFileSync(path.join(w.mirror, '.cursor.json'), JSON.stringify({ lastSync: isoOf(L + 26 * 3600000 - 60000), total: 0, project: 'ACME', complete: false }));
  runIn(w);
  assert.equal(one(w.db, "SELECT ok FROM assessment WHERE scope='jira-mirror:ACME'").ok, 1);
  fs.writeFileSync(path.join(w.mirror, '.cursor.json'), JSON.stringify({ lastSync: isoOf(L + 26 * 3600000 - 60000), total: 0, project: 'OTHER' }));
  runIn(w);
  assert.equal(one(w.db, "SELECT ok FROM assessment WHERE scope='jira-mirror:ACME'").ok, 0);
  assert.ok(one(w.db, "SELECT * FROM open_gaps WHERE scope='jira-mirror:ACME'"));
});

test('SD14 two docs on one repo: a difference is doc-qualified and cleared only by that doc', () => {
  for (const reversed of [false, true]) {
    const w = world();
    seedEpoch(w);
    const docB = '/b/doc.md';
    const A = { lo: min(1), prs: [prLine(7, 'ACME-7-x'), prLine(8, 'ACME-8-x')], queue: 'queue: #7 HELD wake=pr:9 resume=/abs/doc' };
    const B = { lo: min(2), doc: docB, prs: [prLine(7, 'ACME-7-x'), prLine(9, 'ACME-9-x')] };
    const dropHeldA = (orig) => (tx, row) => (row.body.doc === DOC && row.body.name === '7' ? undefined : orig(tx, row));
    at(min(5));
    prep(w);
    withReducers({ 'queue.held': dropHeldA }, () => {
      if (!reversed) { putEntry(w, A); putEntry(w, B); runIn(w); } else { putEntry(w, B); runIn(w); putEntry(w, A); runIn(w); }
    });
    assert.deepEqual(openRows(w, 'a').map((r) => r.subject), [`pr:o/n#7@${DOC}`], `reversed ${reversed}`);
    assert.equal(one(w.db, "SELECT last_ok FROM assessment WHERE scope='prs:o/n'").last_ok, isoOf(min(2)));
    at(min(6));
    putEntry(w, { ...B, lo: min(3), prs: [prLine(7, 'ACME-7-x'), prLine(9, 'ACME-9-x')] });
    runIn(w);
    assert.equal(openRows(w, 'a').length, 1);
    at(min(7));
    putEntry(w, { ...A, lo: min(3) + 10000, readOk: 0, prs: [] });
    runIn(w);
    assert.equal(openRows(w, 'a').length, 1);
    assert.ok(one(w.db, `SELECT * FROM open_gaps WHERE scope='queue:${DOC}'`));
    at(min(8));
    putEntry(w, { ...A, lo: min(4) });
    runIn(w);
    assert.equal(openRows(w, 'a').length, 0, `reversed ${reversed}`);
    assert.equal(one(w.db, "SELECT last_ok FROM assessment WHERE scope='prs:o/n'").last_ok, isoOf(min(4)));
  }
});

test('SD15 a failed doc fails only its queue scope at once, and its gap closes only after the failed read boundary', () => {
  const w = world();
  seedEpoch(w);
  const docB = '/b/doc.md';
  runAt(w, 10, { entry: [{ prs: [prLine(7, 'ACME-7-x')] }, { doc: docB, prs: [prLine(7, 'ACME-7-x')] }] });
  confirm(w);
  lifeTx(w, (tx) => tx.append(diffEv(`pr:o/n#7@${DOC}`)));
  const X = min(20);
  at(X + 60000);
  prep(w);
  putEntry(w, { lo: X, docRead: 'error', prs: [prLine(7, 'ACME-7-x')], mono: { mono0: 1000, mono1: 1200, mono2: 1500 } });
  putEntry(w, { lo: X + 100, doc: docB, prs: [prLine(7, 'ACME-7-x')] });
  runIn(w);
  assert.equal(one(w.db, `SELECT ok FROM assessment WHERE scope='queue:${DOC}'`).ok, 0);
  assert.equal(one(w.db, `SELECT ok FROM assessment WHERE scope='queue:${docB}'`).ok, 1);
  assert.equal(one(w.db, "SELECT ok FROM assessment WHERE scope='prs:o/n'").ok, 1);
  assert.equal(one(w.db, `SELECT until_mono FROM open_gaps WHERE scope='queue:${DOC}'`).until_mono, '{"b0":1500}');
  assert.equal(openRows(w, 'a').length, 1);
  assert.equal(stat(w).clean_days, 0);
  at(X + 120000);
  prep(w);
  putEntry(w, { lo: X + 3000, prs: [prLine(7, 'ACME-7-x')], mono: { mono0: 1300, mono1: 1400, mono2: 1400 } });
  runIn(w);
  assert.equal(one(w.db, `SELECT phase FROM ingest_obs WHERE scope=? ORDER BY lo DESC LIMIT 1`, [`queue:${DOC}`]).phase, 'assessed');
  assert.equal(one(w.db, `SELECT ok FROM assessment WHERE scope='queue:${DOC}'`).ok, 0);
  assert.ok(one(w.db, `SELECT * FROM open_gaps WHERE scope='queue:${DOC}'`));
  at(X + 180000);
  prep(w);
  putEntry(w, { lo: X + 10000, prs: [prLine(7, 'ACME-7-x')], mono: { mono0: 1600, mono1: 1700, mono2: 1700 } });
  runIn(w);
  assert.equal(one(w.db, `SELECT ok FROM assessment WHERE scope='queue:${DOC}'`).ok, 1);
  assert.equal(one(w.db, `SELECT * FROM open_gaps WHERE scope='queue:${DOC}'`), undefined);
});

const wb = (ms) => ({ boot: 'b0', mono: cs(ms) });
const pair = (w, scope, ok, sample, wit, cls = scope.startsWith('queue:') || scope.startsWith('prs:') ? 'a' : 'd') => fenceTx(w, (tx) => S.recordPair(tx, cls, scope, ok, isoOf(sample), wit));
const gapOf = (w, scope) => one(w.db, 'SELECT * FROM open_gaps WHERE scope=?', [scope]);
const dropEv = (covers, scopes, witness, extra = {}) => ({ ...SYS, kind: 'ingest.dropped', subject: 'ingest', body: { covers: covers.map(isoOf), reason: 'drop', ...(scopes ? { scopes } : { overflow: true }), witness, ...extra } });

test('SD16 G0 needs every required pair fresh together', () => {
  const w = world();
  for (const s of ['workers', 'holds-register', 'jira-mirror:ACME']) assert.equal(cli(w, ['scope', 'retire', s, 'test']).status, 0);
  assert.equal(cli(w, ['scope', 'add', 'queue:/q.md', 'chief']).status, 0);
  confirm(w);
  const T = (m) => min(m);
  const clock = () => count(w.db, "SELECT count(*) c FROM events WHERE kind='shadow.clock-start'");
  const open0 = nEvents(w.db);
  at(T(0));
  pair(w, 'status-log', true, T(0), wb(T(0)));
  const first = rows(w.db, "SELECT kind FROM events WHERE id>? AND subject='status-log' ORDER BY id", [open0]).map((r) => r.kind);
  assert.deepEqual(first, ['shadow.gap-open', 'shadow.gap-close']);
  at(T(5));
  pair(w, 'queue:/q.md', true, T(5), wb(T(5)));
  at(T(20));
  fenceTx(w, () => {});
  S.evalClock(w.db);
  assert.equal(clock(), 0);
  at(T(20));
  pair(w, 'queue:/q.md', true, T(20), wb(T(20)));
  assert.equal(S.evalClock(w.db), false);
  at(T(25));
  pair(w, 'status-log', true, T(25), wb(T(25)));
  assert.ok(kinds(w.db, 'shadow.gap-open').some((e) => e.subject === 'status-log' && e.body.why === 'expired' && e.body.since === isoOf(T(15))));
  pair(w, 'queue:/q.md', true, T(25), wb(T(25)));
  assert.equal(S.evalClock(w.db), true);
  assert.equal(clock(), 1);
  assert.equal(kinds(w.db, 'shadow.clock-start')[0].ts, isoOf(T(25)));
});

test('SD17 class (c) pending baselines expire into a gap that closes only after they are compared', () => {
  let w = world();
  seedEpoch(w);
  const X = min(10);
  prep(w);
  const hold = (ts) => holdRow('ACME-4', { ts: isoOf(ts) });
  at(X);
  fs.appendFileSync(w.statusLog, `${hold(X - 30000)}\n`);
  mirrorTouch(w, { lastSync: isoOf(X - 60000) });
  runIn(w);
  for (let k = 1; k <= 25; k++) {
    const now = X + k * 3600000;
    at(now);
    fs.appendFileSync(w.statusLog, `${hold(now - 30000)}\n`);
    mirrorTouch(w);
    runIn(w);
  }
  assert.equal(kinds(w.db, 'shadow.pending').filter((e) => e.body.op === 'open').length, 1);
  assert.equal(one(w.db, 'SELECT pending_since FROM shadow_subjects').pending_since, isoOf(X - 30000));
  const g = gapOf(w, 'jira-mirror:ACME');
  assert.equal(g.why, 'pending-expired');
  assert.equal(g.since, isoOf(X - 30000 + 86400000));
  fs.appendFileSync(w.statusLog, `${JSON.stringify({ ts: isoOf(X + 25 * 3600000 - 120000), event: 'hold-release', key: 'ACME-4', result: 'moved' })}\n`);
  at(X + 26 * 3600000);
  mirrorTouch(w);
  runIn(w);
  assert.equal(count(w.db, 'SELECT count(*) c FROM shadow_subjects'), 0);
  assert.ok(gapOf(w, 'jira-mirror:ACME'));
  at(X + 27 * 3600000);
  mirrorTouch(w);
  runIn(w);
  assert.equal(gapOf(w, 'jira-mirror:ACME'), undefined);

  const s = startedWorld(1);
  w = s.w;
  const tX = s.t + 10 * 60000;
  at(tX);
  fs.appendFileSync(w.statusLog, `${hold(tX - 30000)}\n`);
  mirrorTouch(w, { lastSync: isoOf(tX - 60000) });
  runIn(w);
  assert.equal(count(w.db, 'SELECT count(*) c FROM shadow_subjects'), 1);
  renewAll(w, tX);
  for (let t = tX + 10 * 60000; t <= tX + 23 * 3600000 + 50 * 60000; t += 10 * 60000) renewAll(w, t);
  at(tX + 23 * 3600000 + 59 * 60000);
  assert.ok(stat(w).clean_days >= 1, 'clean_days >= 1');
  at(tX + 24 * 3600000 + 60000);
  const late = stat(w);
  assert.equal(late.clean_days, 0);
  assert.equal(late.pending.length, 1);
  assert.equal(cli(w, ['cache-reset']).status, 0);
  assert.equal(count(w.db, 'SELECT count(*) c FROM shadow_subjects'), 1);
  assert.equal(one(w.db, 'SELECT pending_since FROM shadow_subjects').pending_since, isoOf(tX - 30000));
  fs.appendFileSync(w.statusLog, `${JSON.stringify({ ts: isoOf(tX + 60000), event: 'hold-release', key: 'ACME-4', result: 'moved' })}\n`);
  const runT = tX + 24 * 3600000 + 2 * 60000;
  at(runT);
  mirrorTouch(w, { lastSync: isoOf(tX + 5 * 60000) });
  runIn(w);
  const gap = gapOf(w, 'jira-mirror:ACME');
  assert.equal(gap.why, 'pending-expired');
  assert.equal(gap.since, isoOf(tX - 30000 + 86400000));
  assert.equal(gap.until, isoOf(runT));
  assert.equal(count(w.db, 'SELECT count(*) c FROM shadow_subjects'), 0);
  at(runT + 10 * 60000);
  mirrorTouch(w);
  runIn(w);
  assert.equal(gapOf(w, 'jira-mirror:ACME'), undefined);
});

test('SD18 gap boundaries only grow; losses before a success hold it open; the assessor branch after a cache loss', () => {
  let w = world();
  const m = (n) => min(n);
  at(m(0));
  pair(w, 'prs:o/n', true, m(0), wb(m(0)));
  at(m(5)); pair(w, 'prs:o/n', false, m(5), wb(m(5)));
  at(m(10)); pair(w, 'prs:o/n', false, m(10), wb(m(10)));
  assert.equal(gapOf(w, 'prs:o/n').until, isoOf(m(10)));
  at(m(11)); pair(w, 'prs:o/n', true, m(7), wb(m(7)));
  let a = one(w.db, "SELECT * FROM assessment WHERE scope='prs:o/n'");
  assert.equal(a.last_ok, isoOf(m(7)));
  assert.equal(a.ok, 0);
  assert.ok(gapOf(w, 'prs:o/n'));
  at(m(12)); pair(w, 'prs:o/n', true, m(12), wb(m(12)));
  assert.equal(one(w.db, "SELECT ok FROM assessment WHERE scope='prs:o/n'").ok, 1);
  assert.equal(gapOf(w, 'prs:o/n'), undefined);

  w = world();
  at(m(0)); pair(w, 'queue:/q.md', true, m(0), wb(m(0)));
  at(m(11));
  fenceTx(w, (tx) => { tx.append(dropEv([m(5), m(5)], null, wb(m(5)))); tx.append(dropEv([m(10), m(10)], null, wb(m(10)))); });
  pair(w, 'queue:/q.md', true, m(7), wb(m(7)));
  a = one(w.db, "SELECT * FROM assessment WHERE scope='queue:/q.md'");
  assert.equal(a.last_ok, isoOf(m(7)));
  assert.equal(a.ok, 0);
  assert.ok(gapOf(w, 'queue:/q.md'));

  w = world();
  at(m(0)); pair(w, 'queue:/q.md', true, m(0), wb(m(0)));
  at(m(10));
  fenceTx(w, (tx) => tx.append(dropEv([m(10), m(10)], ['queue:/q.md'], wb(m(10)))));
  assert.equal(cli(w, ['cache-reset']).status, 0);
  const n = nEvents(w.db);
  at(m(11));
  pair(w, 'queue:/q.md', true, m(10) - 60000, wb(m(10) - 60000));
  a = one(w.db, "SELECT * FROM assessment WHERE scope='queue:/q.md'");
  assert.equal(a.last_ok, isoOf(m(10) - 60000));
  assert.equal(a.ok, 0);
  assert.equal(nEvents(w.db), n);
  assert.equal(gapOf(w, 'queue:/q.md').until, isoOf(m(10)));
  pair(w, 'queue:/q.md', true, m(10) + 60000, wb(m(10) + 60000));
  assert.equal(one(w.db, "SELECT ok FROM assessment WHERE scope='queue:/q.md'").ok, 1);
  assert.equal(gapOf(w, 'queue:/q.md'), undefined);
});

test('SD19 nonnegative age: a clock stepped back makes pairs stale without writing, and recovers', () => {
  const { w, t } = startedWorld(25 / 24);
  at(t);
  let s = stat(w);
  assert.equal(s.clean_days, 1);
  assert.ok(s.roster_confirmed && !s.roster_dirty);
  assert.deepEqual([s.gaps, s.open, s.pending, s.pending_losses], [[], [], [], []]);
  assert.ok(s.pairs.every((p) => p.fresh));
  assert.equal(fs.readdirSync(w.spool).length, 0);
  const cleanSince = meta(w.db, 'clean_since');
  const n = nEvents(w.db);
  at(t - 3 * 60000, cs(t) + 6000);
  s = stat(w);
  assert.ok(rows(w.db, 'SELECT ok FROM assessment').every((r) => r.ok === 1));
  assert.deepEqual(s.pairs.filter((p) => !p.fresh).map((p) => p.scope).sort(), ['holds-register', 'prs:o/n', `queue:${DOC}`, 'status-log', 'workers'].sort());
  assert.equal(s.clean_days, 0);
  assert.equal(nEvents(w.db), n);
  at(t - 60000, cs(t) + 18000);
  s = stat(w);
  assert.ok(s.pairs.every((p) => p.fresh));
  assert.equal(s.clean_days, 1);
  assert.equal(meta(w.db, 'clean_since'), cleanSince);
});

test('SD20 no clock start while any sample is dated ahead of the clock', () => {
  const w = world();
  seedEpoch(w);
  runAt(w, 10, { entry: { prs: [prLine(7, 'ACME-7-x')] } });
  confirm(w);
  const E = 20;
  const ahead = isoOf(min(E) + 120000);
  const clock = () => count(w.db, "SELECT count(*) c FROM events WHERE kind='shadow.clock-start'");
  runAt(w, E, { entry: { prs: [prLine(8, 'ACME-8-x')] }, lastSync: ahead });
  assert.equal(clock(), 0);
  assert.deepEqual(stat(w).pairs.filter((p) => !p.fresh).map((p) => p.scope), ['jira-mirror:ACME']);
  assert.deepEqual([stat(w).gaps.length, stat(w).open.length, stat(w).pending.length], [0, 0, 0]);
  runAt(w, E + 1, { entry: { prs: [prLine(9, 'ACME-9-x')] }, lastSync: ahead });
  assert.equal(clock(), 0);
  runAt(w, E + 2, { entry: { prs: [prLine(10, 'ACME-10-x')] }, lastSync: ahead });
  assert.equal(clock(), 1);
  assert.ok(stat(w).pairs.every((p) => p.fresh));
});

test('SD21 boot-time witnesses decide closing, expiry and freshness', () => {
  const H = min(120);
  const h = (s) => H + s * 1000;
  const Q = 'queue:/q.md';
  const fresh = () => {
    const w = world();
    at(h(-600), 100);
    pair(w, Q, true, h(-600), { boot: 'b0', mono: 100 });
    return w;
  };
  let w = fresh();
  at(h(120), 5000);
  fenceTx(w, (tx) => tx.append(dropEv([h(30), h(30)], [Q], { boot: 'b0', mono: 3000 })));
  pair(w, Q, true, h(60), { boot: 'b0', mono: 2900 });
  assert.ok(gapOf(w, Q));
  pair(w, Q, true, h(65), { boot: 'b0', mono: 3100 });
  assert.equal(gapOf(w, Q), undefined);

  w = world();
  at(h(0), 0);
  pair(w, Q, true, h(0), { boot: 'b0', mono: 0 });
  at(h(3000), 200000);
  const before = nEvents(w.db);
  pair(w, Q, true, h(600), { boot: 'b0', mono: 180000 });
  const ex = kinds(w.db, 'shadow.gap-open').filter((e) => e.id > before)[0];
  assert.equal(ex.body.until, isoOf(h(900)));
  assert.deepEqual(ex.body.witness, { boot: 'b0', mono: 90000 });
  assert.ok(gapOf(w, Q));
  pair(w, Q, true, h(960), { boot: 'b0', mono: 216000 });
  assert.equal(gapOf(w, Q), undefined);

  w = world();
  at(h(0), 0);
  pair(w, Q, true, h(0), { boot: 'b0', mono: 0 });
  at(h(600), 120000);
  assert.equal(stat(w).pairs.find((p) => p.scope === Q).fresh, false);

  w = world();
  at(h(0), 100);
  pair(w, Q, false, h(0), { boot: 'b0', mono: 5000 });
  pair(w, 'queue:/q2.md', true, h(0), { boot: 'b0', mono: 90 });
  process.env.HIMMEL_STATE_MONO = 'b1:100';
  at(h(60));
  process.env.HIMMEL_STATE_MONO = 'b1:100';
  pair(w, Q, true, h(60), { boot: 'b2', mono: 10 });
  assert.ok(gapOf(w, Q));
  pair(w, Q, true, h(120), { boot: 'b1', mono: 10 });
  assert.equal(gapOf(w, Q), undefined);
  assert.equal(stat(w).pairs.find((p) => p.scope === 'queue:/q2.md').fresh, false);
  const n = nEvents(w.db);
  pair(w, 'queue:/q2.md', true, h(300), { boot: 'b1', mono: 500 });
  assert.equal(one(w.db, "SELECT ok_boot FROM assessment WHERE scope='queue:/q2.md'").ok_boot, 'b1');
  assert.equal(kinds(w.db, 'shadow.gap-open').filter((e) => e.id > n).length, 0);

  w = fresh();
  at(h(120), 5000);
  fenceTx(w, (tx) => tx.append(dropEv([h(30), h(30)], [Q], { boot: 'b0', mono: 3000 })));
  pair(w, Q, true, h(90), null);
  assert.ok(gapOf(w, Q));

  w = fresh();
  at(h(0), 5000);
  pair(w, Q, false, h(0), { boot: 'b0', mono: 1200 });
  assert.equal(gapOf(w, Q).until_mono, '{"b0":1200}');
  pair(w, Q, true, h(30), { boot: 'b0', mono: 1100 });
  assert.equal(one(w.db, `SELECT ok FROM assessment WHERE scope=?`, [Q]).ok, 0);
  assert.ok(gapOf(w, Q));
  pair(w, Q, true, h(40), { boot: 'b0', mono: 1300 });
  assert.equal(gapOf(w, Q), undefined);
  pair(w, Q, false, h(50), null);
  assert.equal(gapOf(w, Q).until_mono, '{"b0":5000}');
  pair(w, Q, true, h(55), { boot: 'b0', mono: 4000 });
  assert.ok(gapOf(w, Q));

  w = fresh();
  at(h(120), 5000);
  fenceTx(w, (tx) => { tx.append(dropEv([h(10), h(10)], [Q], { boot: 'b0', mono: 3000 })); tx.append(dropEv([h(5), h(5)], [Q], { boot: 'b0', mono: 2800 })); });
  assert.equal(gapOf(w, Q).until_mono, '{"b0":3000}');
  pair(w, Q, true, h(60), { boot: 'b0', mono: 2900 });
  assert.ok(gapOf(w, Q));
  pair(w, Q, true, h(70), { boot: 'b0', mono: 3100 });
  assert.equal(gapOf(w, Q), undefined);
});

test('SD22 overlapping observations on one repo never let a later-sampled entry close an earlier failure', () => {
  const w = world();
  const sec = (n) => ORIGIN + n * 1000;
  seedEpoch(w, sec(-1000));
  const C = '/c/doc.md';
  at(sec(60));
  prep(w);
  putEntry(w, { lo: sec(50), doc: C, prs: [prLine(7, 'ACME-7-x')] });
  runIn(w);
  assert.equal(one(w.db, "SELECT last_ok FROM assessment WHERE scope='prs:o/n'").last_ok, isoOf(sec(50)));
  const docB = '/b/doc.md';
  putEntry(w, { lo: sec(99), hi: sec(113), readOk: 0, prs: [], mono: { mono0: 9900, mono1: 11200, mono2: 11200 } });
  at(sec(115));
  prep(w);
  runIn(w);
  const g = gapOf(w, 'prs:o/n');
  assert.equal(g.until, isoOf(sec(99)));
  assert.equal(g.until_mono, '{"b0":11200}');
  putEntry(w, { lo: sec(104), hi: sec(110), doc: docB, prs: [prLine(7, 'ACME-7-x')], mono: { mono0: 10500, mono1: 10900, mono2: 10900 } });
  at(sec(120));
  prep(w);
  runIn(w);
  assert.equal(one(w.db, 'SELECT phase FROM ingest_obs WHERE scope=?', [`queue:${docB}`]).phase, 'assessed');
  const a = one(w.db, "SELECT * FROM assessment WHERE scope='prs:o/n'");
  assert.equal(a.last_ok, isoOf(sec(104)));
  assert.equal(a.ok, 0);
  assert.ok(gapOf(w, 'prs:o/n'));
  putEntry(w, { lo: sec(121), hi: sec(122), prs: [prLine(7, 'ACME-7-x')], mono: { mono0: 12000, mono1: 12100, mono2: 12100 } });
  at(sec(125));
  prep(w);
  runIn(w);
  assert.equal(gapOf(w, 'prs:o/n'), undefined);
  assert.equal(one(w.db, "SELECT ok FROM assessment WHERE scope='prs:o/n'").ok, 1);
});

const plainOverflow = (w, mtime) => {
  const p = path.join(w.spool, 'overflow');
  fs.writeFileSync(p, '', { mode: 0o600 });
  fs.utimesSync(p, new Date(mtime), new Date(mtime));
};
const overflowEvents = (w) => kinds(w.db, 'ingest.dropped').filter((e) => e.body.overflow);
const spoolMarkers = (w) => fs.readdirSync(w.spool).filter((n) => n === 'overflow' || n === 'overflow.claimed').sort();
function genWorld(cycles, atMin) {
  const w = world();
  seedEpoch(w, min(-30));
  at(min(1));
  prep(w);
  putEntry(w, { lo: min(1) - 20000, prs: [prLine(7, 'ACME-7-x')] });
  assert.equal(ingest(w).status, 0);
  for (let i = 0; i < cycles; i++) {
    at(min(atMin + i * 5));
    assert.equal(cli(w, ['disable']).status, 0);
    assert.equal(cli(w, ['enable']).status, 0);
  }
  w.g = 1 + cycles;
  return w;
}

test('LC12 a retained claimed overflow across a lifecycle change is charged once to the new generation', () => {
  const E = min(20);
  const cases = [
    ['after-claim', 2, (w, before) => { assert.equal(before.length, 0); }],
    ['after-claim-line', 2, (w, before, id) => { assert.ok(id); }],
    ['after-marker-commit', 1, (w, before) => { assert.equal(before.length, 1); }],
  ];
  for (const [fault, delta, check] of cases) {
    const w = genWorld(1, 10);
    seedEpoch(w, min(5));
    at(min(11));
    plainOverflow(w, min(9));
    const k = cli(w, ['ingest'], { HIMMEL_STATE_TEST_FAULT: fault });
    assert.equal(k.signal, 'SIGKILL', fault);
    assert.deepEqual(spoolMarkers(w), ['overflow.claimed'], fault);
    const before = overflowEvents(w);
    let id = null;
    if (fault !== 'after-claim') id = fs.readFileSync(path.join(w.spool, 'overflow.claimed'), 'utf8').split(' ')[0];
    check(w, before, id);
    at(min(15));
    assert.equal(cli(w, ['disable']).status, 0);
    at(E);
    assert.equal(cli(w, ['enable']).status, 0);
    assert.equal(meta(w.open(), 'generation'), '3');
    w.g = 3;
    seedEpoch(w, min(5));
    plainOverflow(w, min(21));
    at(min(22));
    prep(w);
    assert.equal(ingest(w).status, 0);
    const after = overflowEvents(w);
    assert.equal(after.length - before.length, delta, fault);
    assert.equal(new Set(after.map((e) => e.body.id)).size, after.length);
    const news = after.filter((e) => !before.some((b) => b.id === e.id));
    assert.deepEqual(news.at(-1).body.covers, [isoOf(min(21)), isoOf(min(22))], fault);
    if (delta === 2) {
      assert.deepEqual(news[0].body.covers, [isoOf(E), isoOf(min(22))], fault);
      if (id) assert.equal(news[0].body.id, id);
    } else assert.deepEqual(before[0], after[0]);
    assert.deepEqual(spoolMarkers(w), [], fault);
    assert.equal(gapOf(w, 'prs:o/n').until, isoOf(min(22)));
    assert.equal(gapOf(w, `queue:${DOC}`).until, isoOf(min(22)));
    runAt(w, 24, { entry: { lo: min(23), prs: [prLine(7, 'ACME-7-x')] } });
    assert.equal(gapOf(w, 'prs:o/n'), undefined, 'no open gap on prs:o/n');
    assert.equal(gapOf(w, `queue:${DOC}`), undefined, fault);
  }
});

test('LC12 backward clock: no overflow is dropped unrecorded and no entry dated before the import closes its gap', () => {
  const w = genWorld(2, 120);
  assert.equal(meta(w.open(), 'generation'), '3');
  at(min(125));
  seedEpoch(w, min(120));
  prep(w);
  const M = cs(min(125));
  process.env.HIMMEL_STATE_NOW = isoOf(min(123) + 20000);
  process.env.HIMMEL_STATE_MONO = `b0:${M + 6000}`;
  putEntry(w, { lo: min(124), prs: [prLine(7, 'ACME-7-x')] });
  plainOverflow(w, min(123) + 10000);
  mirrorTouch(w, { lastSync: isoOf(min(123)) });
  assert.equal(ingest(w).status, 0);
  const ev = overflowEvents(w);
  assert.equal(ev.length, 1);
  assert.deepEqual(ev[0].body.covers, [isoOf(min(125)), isoOf(min(125))]);
  const a = one(w.db, `SELECT * FROM assessment WHERE scope='queue:${DOC}'`);
  assert.equal(a.last_ok, isoOf(min(124)));
  assert.equal(a.ok, 0);
  assert.equal(one(w.db, `SELECT phase FROM ingest_obs WHERE scope='queue:${DOC}' ORDER BY lo DESC`).phase, 'assessed');
  assert.ok(gapOf(w, `queue:${DOC}`));
  process.env.HIMMEL_STATE_NOW = isoOf(min(127));
  process.env.HIMMEL_STATE_MONO = `b0:${M + 18000}`;
  putEntry(w, { lo: min(126), prs: [prLine(7, 'ACME-7-x')], mono: { mono0: M + 12000, mono1: M + 12100, mono2: M + 12100 } });
  mirrorTouch(w, { lastSync: isoOf(min(126)) });
  assert.equal(ingest(w).status, 0);
  assert.equal(gapOf(w, `queue:${DOC}`), undefined);
  assert.equal(one(w.db, `SELECT ok FROM assessment WHERE scope='queue:${DOC}'`).ok, 1);
});

test('LC12 backward clock: a marker newer than the claim is charged at its creation, and a retry adds nothing', () => {
  const w = genWorld(0, 100);
  at(min(120));
  seedEpoch(w, min(110));
  plainOverflow(w, min(125));
  process.env.HIMMEL_STATE_NOW = isoOf(min(124));
  process.env.HIMMEL_STATE_MONO = `b0:${cs(min(125))}`;
  prep(w);
  const k = cli(w, ['ingest'], { HIMMEL_STATE_TEST_FAULT: 'after-marker-commit' });
  assert.equal(k.signal, 'SIGKILL');
  w.open();
  assert.equal(overflowEvents(w).length, 1);
  assert.deepEqual(overflowEvents(w)[0].body.covers, [isoOf(min(125)), isoOf(min(125))]);
  assert.equal(ingest(w).status, 0);
  assert.equal(overflowEvents(w).length, 1);
  assert.deepEqual(spoolMarkers(w), []);
});
