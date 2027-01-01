import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import crypto from 'node:crypto';
import { spawn, spawnSync } from 'node:child_process';
import { fileURLToPath, pathToFileURL } from 'node:url';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const STATE = path.resolve(HERE, '..');
const DB_URL = pathToFileURL(path.join(STATE, 'db.mjs')).href;
const IN_URL = pathToFileURL(path.join(STATE, 'ingest.mjs')).href;

const lazy = (url) => import(url).catch((e) => new Proxy({}, { get: (_, k) => { if (k === 'then') return undefined; throw e; } }));
const M = await lazy(DB_URL);
const I = await lazy(IN_URL);

const REAL_HOME = os.userInfo().homedir;
const TMP_BASE = path.join(process.env.HIMMEL_TMP_ROOT || path.join(REAL_HOME, 'himmel_tmp'));
fs.mkdirSync(TMP_BASE, { recursive: true, mode: 0o700 });
const SCRATCH = fs.mkdtempSync(path.join(TMP_BASE, 'state-ingest.'));
fs.chmodSync(SCRATCH, 0o700);
const FAKE_HOME = path.join(SCRATCH, 'home0');
fs.mkdirSync(FAKE_HOME, { mode: 0o700 });
for (const k of ['HIMMEL_STATE_NOW', 'HIMMEL_STATE_MONO', 'HIMMEL_STATE_TEST_PAUSE', 'HIMMEL_STATE_TEST_FAULT', 'HIMMEL_STATE_TEST_BUDGET', 'HIMMEL_STATE_DB_DIR', 'TICKET_STATUS_STATE_DIR', 'HIMMEL_JIRA_MIRROR']) delete process.env[k];
process.env.HIMMEL_TMP_ROOT = SCRATCH;
process.env.JIRA_PROJECT_KEY = 'ACME';
process.on('exit', () => fs.rmSync(SCRATCH, { recursive: true, force: true }));

const ORIGIN = Date.parse('2026-12-01T00:00:00.000Z');
const T0 = '2026-12-01T10:00:00.000Z';
const min = (n) => ORIGIN + 10 * 3600000 + n * 60000;
const isoOf = (ms) => new Date(ms).toISOString();
const cs = (ms) => Math.round((ms - ORIGIN) / 10);
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const sleepSync = (ms) => Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, ms);
const sha = (b) => crypto.createHash('sha256').update(b).digest('hex');
const rows = (db, sql, p = []) => db.prepare(sql).all(...p).map((r) => ({ ...r }));
const one = (db, sql, p = []) => rows(db, sql, p)[0];
const count = (db, sql, p = []) => Object.values(db.prepare(sql).get(...p))[0];
const meta = (db, k) => db.prepare('SELECT value FROM meta WHERE key=?').get(k)?.value;
const kinds = (db, kind) => rows(db, 'SELECT * FROM events WHERE kind=? ORDER BY id', [kind]).map((r) => ({ ...r, body: JSON.parse(r.body) }));

function at(ms) {
  process.env.HIMMEL_STATE_NOW = isoOf(ms);
  process.env.HIMMEL_STATE_MONO = `b0:${cs(ms)}`;
}

const ev = (kind, subject, body, extra = {}) => ({ ts: T0, kind, subject, actor: 't', actor_role: 'ingest', trust: 'claim', source: 'test', pid: 1, host: 'h', body, ...extra });
const lifecycle = (db, ...events) => M.transact(db, (tx) => { for (const e of events) tx.append(e); }, { lifecycle: true });

let seq = 0;
function world({ generation = 1 } = {}) {
  const n = ++seq;
  const base = path.join(SCRATCH, `w${n}`);
  const mk = (...p) => { const d = path.join(base, ...p); fs.mkdirSync(d, { recursive: true, mode: 0o700 }); return d; };
  const w = {
    n, base, root: mk('db'), home: mk('home'), state: mk('state'), mirror: mk('mirror'), workers: mk('state', 'workers'), holds: mk('home', '.himmel', 'state', 'holds'), g: generation,
  };
  w.env = { HOME: w.home, HIMMEL_STATE_DB_DIR: w.root, TICKET_STATUS_STATE_DIR: w.state, HIMMEL_JIRA_MIRROR: w.mirror, HIMMEL_TMP_ROOT: SCRATCH, JIRA_PROJECT_KEY: 'ACME', FAKE_HOME };
  w.use = () => { Object.assign(process.env, w.env); M.hooks.home = () => FAKE_HOME; return w; };
  w.use();
  M.resolveRoot({ create: true });
  w.spool = path.join(w.root, 'spool');
  w.snap = path.join(w.root, 'snap');
  w.statusLog = path.join(w.state, 'status-events.jsonl');
  w.dbPath = path.join(w.root, 'himmel-state.db');
  w.db = M.openWriter(w.dbPath, { create: true });
  M.migrate(w.db);
  at(min(-60));
  lifecycle(w.db, ev('state.enable', 'state', { generation, scopes: [{ scope: 'status-log', class: 'd' }, { scope: 'workers', class: 'b' }, { scope: 'holds-register', class: 'g' }, { scope: 'jira-mirror:ACME', class: 'c' }] }));
  M.transact(w.db, (tx) => tx.cache("INSERT INTO cache_meta(key,value) VALUES ('epoch',?)", [isoOf(min(-30))]), { lifecycle: true });
  return w;
}

function makeStub(M, db, g, opts = {}) {
  const calls = [];
  const stub = {
    calls,
    pair(tx, cls, scope, ok, sample, w) {
      calls.push({ name: 'pair', cls, scope, ok, sample, w });
      tx.cache('INSERT INTO assessment(class,scope,generation,last_try,last_ok,ok,sample) VALUES (?,?,?,?,?,?,?) ON CONFLICT(class,scope) DO UPDATE SET generation=excluded.generation, last_try=excluded.last_try, last_ok=CASE WHEN excluded.ok=1 THEN excluded.last_ok ELSE assessment.last_ok END, ok=excluded.ok, sample=excluded.sample',
        [cls, scope, g, sample, ok ? sample : null, ok ? 1 : 0, sample]);
    },
    afterScan(tx, scope, set, sample, w) { calls.push({ name: 'afterScan', scope, set, sample, w }); },
    onScopes(tx, scopes, why, atT, until, w) { calls.push({ name: 'onScopes', scopes, why, at: atT, until, w }); },
    mirror(tx, read) { calls.push({ name: 'mirror', read }); },
    observation(h) {
      const readSnap = (d) => {
        const out = {};
        if (!d) return null;
        const walk = (dir, rel) => { for (const e of fs.readdirSync(dir, { withFileTypes: true })) { const p = path.join(dir, e.name); if (e.isDirectory()) walk(p, `${rel}${e.name}/`); else out[`${rel}${e.name}`] = fs.readFileSync(p); } };
        try { walk(d, ''); } catch { return null; }
        return out;
      };
      calls.push({ name: 'observation', h, pendingAtCall: !!db.prepare('SELECT 1 x FROM pending_assess WHERE obs=?').get(h.obs), snapFiles: readSnap(h.snapDir) });
      if (opts.verdict) return opts.verdict(h);
      let stale = false;
      const r = M.transact(db, (tx) => {
        if (h.unassessable) { stub.pair(tx, 'a', `queue:${h.doc}`, false, new Date(h.lo).toISOString(), null); return; }
        if (!tx.get('SELECT 1 x FROM pending_assess WHERE obs=?', [h.obs])) { stale = true; return; }
        tx.cache('DELETE FROM pending_assess WHERE obs=?', [h.obs]);
        tx.cache("UPDATE ingest_obs SET phase='assessed' WHERE obs=? AND phase='applied'", [h.obs]);
        stub.pair(tx, 'a', `queue:${h.doc}`, true, new Date(h.lo).toISOString(), null);
      }, { fence: { generation: h.generation, run: h.run } });
      if (r.skipped) return 'fenced';
      return stale ? 'stale' : 'published';
    },
  };
  return stub;
}

function go(w, opts = {}) {
  w.use();
  const stub = opts.stub ?? makeStub(M, w.db, w.g, opts);
  const out = I.run({ db: w.db, root: w.root, assess: stub, ...opts.run });
  return { out, stub, calls: stub.calls };
}

const CHILD_PRE = `import * as M from ${JSON.stringify(DB_URL)};\nimport * as I from ${JSON.stringify(IN_URL)};\nconst makeStub = ${makeStub.toString()};\nconst E = process.env;\nM.hooks.home = () => E.FAKE_HOME;\nconst db = M.openWriter(E.HIMMEL_STATE_DB_DIR + '/himmel-state.db');\n`;
function child(w, script, env = {}) {
  return spawn(process.execPath, ['--input-type=module', '-e', CHILD_PRE + script], { env: { ...process.env, ...w.env, ...env }, stdio: ['pipe', 'pipe', 'pipe'] });
}
function done(proc) {
  return new Promise((res) => {
    let out = '', err = '';
    proc.stdout.on('data', (d) => { out += d; });
    proc.stderr.on('data', (d) => { err += d; });
    proc.on('close', (code, sig) => res({ code, sig, out, err }));
  });
}
const RUN_SCRIPT = 'const stub = makeStub(M, db, Number(E.G)); const out = I.run({ db, root: E.HIMMEL_STATE_DB_DIR, assess: stub }); console.log(JSON.stringify({ out, calls: stub.calls.map((c) => ({ ...c, h: undefined })) }));';
const childRun = (w, env = {}) => child(w, RUN_SCRIPT, { G: String(w.g), ...env });
async function goc(w, env = {}) {
  w.use();
  const r = await done(childRun(w, { HIMMEL_STATE_NOW: process.env.HIMMEL_STATE_NOW, HIMMEL_STATE_MONO: process.env.HIMMEL_STATE_MONO, ...env }));
  assert.equal(r.code, 0, r.err);
  return lastJson(r.out);
}
function release(w, point) {
  fs.mkdirSync(path.join(w.root, 'test-release'), { recursive: true, mode: 0o700 });
  fs.writeFileSync(path.join(w.root, 'test-release', point), '');
}
async function waitFor(fn, ms = 20000) {
  const t = Date.now();
  while (Date.now() - t < ms) { if (fn()) return; await sleep(20); }
  throw new Error('timed out waiting');
}
const lines = (out) => out.trim().split('\n').filter(Boolean);
const lastJson = (out) => JSON.parse(lines(out).at(-1));

function holdRow(key, o = {}) {
  return JSON.stringify({ ts: '2026-12-01T09:00:00Z', event: 'hold', key, owner: 'chief', reason: 'waiting on review', result: 'moved', ...o });
}
function releaseRow(key, o = {}) { return JSON.stringify({ ts: '2026-12-01T09:30:00Z', event: 'hold-release', key, result: 'moved', ...o }); }
const appendLog = (w, ...ls) => fs.appendFileSync(w.statusLog, `${ls.join('\n')}\n`);

function putRecord(w, key, content) {
  fs.mkdirSync(w.workers, { recursive: true, mode: 0o700 });
  const p = path.join(w.workers, `${key}.json`);
  fs.writeFileSync(p, typeof content === 'string' || Buffer.isBuffer(content) ? content : `${JSON.stringify(content)}\n`);
  return p;
}

const HEX40 = 'a'.repeat(40);
function prLine(n, branch, o = {}) {
  const f = { draft: 'false', author: 'human', cross: 'false', updated: '2026-12-01T09:00:00Z', failing: '0', head: HEX40, created: '2026-11-30T09:00:00Z', labels: '', ...o };
  return [n, branch, f.draft, f.author, f.cross, f.updated, f.failing, f.head, f.created, f.labels].join('\t');
}

let entrySeq = 0;
function putEntry(w, o = {}) {
  const { gen = w.g, lo = min(5), hi = lo + 1000, repo = 'o/n', doc = '/a/doc.md', docRead = 'ok', prs = [], queue = 'queue: -', readOk = 1, limit = 200, extra = {}, mono = {}, name } = o;
  const obs = o.obs ?? `${gen}-${lo}-${++entrySeq}-${crypto.randomBytes(4).toString('hex')}`;
  const dirName = name ?? `${gen}-${obs}.obs`;
  const dir = path.join(w.spool, dirName);
  fs.mkdirSync(dir, { mode: 0o700 });
  const tsv = o.tsv ?? (prs.length ? `${prs.join('\n')}\n` : '');
  const m = {
    generation: gen, obs, lo, hi, boot: 'b0', mono0: cs(lo), mono1: cs(hi), mono2: cs(hi), elapsed: 1, repo_id: repo, repo_dir: w.base, read_ok: readOk, limit,
    rows: o.rows ?? prs.length, grace: 15, doc: docRead === 'none' ? '' : doc, doc_read: docRead, ...extra,
  };
  for (const [k, v] of Object.entries(mono)) { if (v === undefined) delete m[k]; else m[k] = v; }
  const wf = (n, c) => fs.writeFileSync(path.join(dir, n), c, { mode: 0o600 });
  wf('meta.json', JSON.stringify(m));
  wf('prs.tsv', tsv);
  wf('queue.line', docRead === 'ok' ? `${queue}\n` : '');
  wf('owner_keys', '');
  wf('cloud_keys', '');
  wf('tick_unowned', '');
  return { dir, obs, name: dirName, lo, meta: m };
}

const events = (db) => count(db, 'SELECT count(*) c FROM events');

test('IG1 the ACME-8288 replay: a wrapped record and an entry with a draft PR leave 4325 unowned in the hand-off', () => {
  const w = world();
  const rec = putRecord(w, 'ACME-8288', { state: 'live' });
  at(min(10));
  go(w);
  assert.equal(one(w.db, "SELECT state FROM tickets WHERE key='ACME-8288'").state, 'live');
  fs.writeFileSync(rec, `${JSON.stringify({ state: 'wrapped', leg: 'x' })}\n`);
  const e = putEntry(w, { lo: min(11), prs: [prLine(4325, 'acme-8288-fix', { draft: 'true' })], queue: 'queue: -' });
  at(min(12));
  const { out, calls } = go(w);
  const obsCall = calls.find((c) => c.name === 'observation');
  assert.ok(obsCall, 'the hand-off was made');
  assert.deepEqual(obsCall.h.dbUnowned, [4325]);
  assert.equal(path.basename(obsCall.h.snapDir), `${e.obs}.${out.run}`);
  assert.deepEqual(obsCall.snapFiles['workers/ACME-8288.json'], fs.readFileSync(rec));
  assert.deepEqual(JSON.parse(obsCall.snapFiles['prs.json']), [{ number: 4325, headRefName: 'acme-8288-fix', isCrossRepository: false, author: { login: 'human' } }]);
  assert.equal(obsCall.snapFiles['doc.md'].toString(), '## Live state\nqueue: -\n');
  assert.equal(obsCall.pendingAtCall, true);
  assert.equal(count(w.db, 'SELECT count(*) c FROM pending_assess'), 0);
  assert.equal(fs.existsSync(obsCall.h.snapDir), false);
  assert.equal(fs.existsSync(e.dir), false);
  assert.equal(obsCall.h.prsComplete, true);
  assert.equal(obsCall.h.generation, 1);
});

test('IG2 a second run over unchanged files and an identical newer entry writes no event', () => {
  const w = world();
  putRecord(w, 'ACME-1', { state: 'live' });
  const prs = [prLine(7, 'acme-1-x')];
  putEntry(w, { lo: min(5), prs });
  at(min(8));
  go(w);
  const before = events(w.db);
  putEntry(w, { lo: min(9), prs });
  at(min(10));
  const { out } = go(w);
  assert.equal(events(w.db), before);
  assert.equal(out.selected, 1);
  assert.equal(one(w.db, 'SELECT outcome FROM ingest_runs WHERE run=?', [out.run]).outcome, 'complete');
});

test('IG3 status log: whole-prefix rule, partial lines, multi-byte offsets, discontinuities and rebase', () => {
  const w = world();
  const full = holdRow('ACME-1', { reason: 'café \u{1F600}' });
  fs.writeFileSync(w.statusLog, `${full}\n${holdRow('ACME-2')}\n${holdRow('ACME-3').slice(0, 20)}`);
  at(min(1));
  go(w);
  assert.equal(count(w.db, "SELECT count(*) c FROM events WHERE kind='ticket.held'"), 2);
  const lastNl = fs.readFileSync(w.statusLog).lastIndexOf(10) + 1;
  let cur = one(w.db, "SELECT * FROM cursor WHERE source='status-log'");
  assert.equal(cur.offset, lastNl);
  assert.equal(cur.offset, Buffer.byteLength(`${full}\n${holdRow('ACME-2')}\n`));
  fs.writeFileSync(w.statusLog, `${full}\n${holdRow('ACME-2')}\n${holdRow('ACME-3')}\n`);
  for (let i = 4; i < 7; i++) {
    at(min(i));
    go(w);
    appendLog(w, holdRow(`ACME-${i}`));
  }
  at(min(8));
  go(w);
  assert.equal(count(w.db, "SELECT count(*) c FROM events WHERE kind='ticket.held'"), 6);
  cur = one(w.db, "SELECT * FROM cursor WHERE source='status-log'");
  const bytes = fs.readFileSync(w.statusLog);
  assert.equal(cur.offset, bytes.length);
  assert.equal(cur.prefix_sha, sha(bytes.subarray(0, cur.offset)));
  const snap = fs.readFileSync(w.statusLog);
  const flip = Buffer.from(snap);
  const at4 = flip.indexOf('ACME-6');
  flip[at4 + 7] = '5'.charCodeAt(0);
  fs.writeFileSync(w.statusLog, flip);
  const evBefore = events(w.db);
  at(min(9));
  go(w);
  assert.equal(count(w.db, "SELECT count(*) c FROM events WHERE kind='ingest.discontinuity'"), 1);
  assert.equal(one(w.db, "SELECT offset FROM cursor WHERE source='status-log'").offset, bytes.length);
  assert.equal(count(w.db, "SELECT count(*) c FROM events WHERE kind='ticket.held'"), 6);
  assert.ok(events(w.db) > evBefore);
  assert.ok(one(w.db, "SELECT 1 x FROM shadow_open WHERE class='d' AND subject='status-log:discontinuity'"));
});

test('IG3 a byte changed 1 MiB before the offset, truncate-and-regrow and replacement are discontinuities', () => {
  for (const mode of ['deep', 'regrow', 'replace']) {
    const w = world();
    const pad = JSON.stringify({ ts: '2026-12-01T09:00:00Z', event: 'other', pad: 'x'.repeat(900) });
    const body = `${holdRow('ACME-1')}\n${Array.from({ length: 1400 }, () => pad).join('\n')}\n${holdRow('ACME-2')}\n`;
    fs.writeFileSync(w.statusLog, body);
    at(min(1));
    go(w);
    assert.equal(count(w.db, "SELECT count(*) c FROM events WHERE kind='ticket.held'"), 2);
    const offset = one(w.db, "SELECT offset FROM cursor WHERE source='status-log'").offset;
    if (mode === 'deep') {
      const b = Buffer.from(body);
      const pos = offset - 1024 * 1024 - 5000;
      b[pos] = b[pos] === 120 ? 121 : 120;
      fs.writeFileSync(w.statusLog, b);
    } else if (mode === 'regrow') {
      fs.truncateSync(w.statusLog, 0);
      fs.writeFileSync(w.statusLog, `${holdRow('ACME-9')}\n`.repeat(3000));
    } else {
      fs.renameSync(w.statusLog, `${w.statusLog}.old`);
      fs.writeFileSync(w.statusLog, body);
    }
    at(min(2));
    go(w);
    assert.equal(count(w.db, "SELECT count(*) c FROM events WHERE kind='ingest.discontinuity'"), 1, mode);
    assert.equal(count(w.db, "SELECT count(*) c FROM events WHERE kind='ticket.held'"), 2, mode);
    assert.equal(one(w.db, "SELECT offset FROM cursor WHERE source='status-log'").offset, offset, mode);
  }
});

test('IG3 a changed st_dev with the same inode and prefix is not a discontinuity; a new inode or a new prefix still is', () => {
  const real = M.hooks.fstat;
  const w = world();
  fs.writeFileSync(w.statusLog, `${holdRow('ACME-1')}\n`);
  at(min(1));
  go(w);
  const before = one(w.db, "SELECT dev_ino FROM cursor WHERE source='status-log'").dev_ino;
  try {
    M.hooks.fstat = (fd) => { const st = real(fd); st.dev += 1; return st; };
    appendLog(w, holdRow('ACME-2'));
    at(min(2));
    go(w);
    assert.equal(count(w.db, "SELECT count(*) c FROM events WHERE kind='ingest.discontinuity'"), 0);
    assert.equal(count(w.db, "SELECT count(*) c FROM events WHERE kind='ticket.held'"), 2);
    const after = one(w.db, "SELECT dev_ino FROM cursor WHERE source='status-log'").dev_ino;
    assert.notEqual(after, before);
    assert.equal(after.split(':')[1], before.split(':')[1]);
    const body = fs.readFileSync(w.statusLog);
    fs.renameSync(w.statusLog, `${w.statusLog}.old`);
    fs.writeFileSync(w.statusLog, body);
    at(min(3));
    go(w);
    assert.deepEqual(kinds(w.db, 'ingest.discontinuity').map((e) => e.body.reason), ['replaced']);
  } finally { M.hooks.fstat = real; }
  const w2 = world();
  fs.writeFileSync(w2.statusLog, `${holdRow('ACME-1')}\n`);
  at(min(1));
  go(w2);
  try {
    M.hooks.fstat = (fd) => { const st = real(fd); st.dev += 1; return st; };
    const b = fs.readFileSync(w2.statusLog);
    b[b.indexOf('ACME-1') + 5] = '7'.charCodeAt(0);
    fs.writeFileSync(w2.statusLog, b);
    at(min(2));
    go(w2);
    assert.deepEqual(kinds(w2.db, 'ingest.discontinuity').map((e) => e.body.reason), ['prefix-changed']);
  } finally { M.hooks.fstat = real; }
});

test('IG3 transaction time splits into lock wait, body and commit, per run and in the metrics', async () => {
  const w = world();
  const holder = [
    "const { DatabaseSync } = require('node:sqlite');",
    'const d = new DatabaseSync(process.argv[1]);',
    "d.exec('PRAGMA busy_timeout=5000'); d.exec('BEGIN IMMEDIATE'); process.stdout.write('locked');",
    "setTimeout(() => d.exec('COMMIT'), 700);",
  ].join(' ');
  const child = spawn(process.execPath, ['-e', holder, w.dbPath], { stdio: ['ignore', 'pipe', 'inherit'] });
  const done = new Promise((res) => child.on('exit', res));
  await new Promise((res) => child.stdout.once('data', res));
  const r = M.transact(w.db, (tx) => tx.cache("INSERT INTO cache_meta(key,value) VALUES ('t','x')"), { lifecycle: true });
  assert.equal(await done, 0);
  assert.ok(r.lockMs >= 300, `lockMs ${r.lockMs}`);
  assert.ok(r.bodyMs >= 0 && r.commitMs >= 0 && r.lockMs + r.bodyMs + r.commitMs <= r.txnMs + 0.001);
  fs.writeFileSync(w.statusLog, `${holdRow('ACME-1')}\n`);
  at(min(1));
  const { out } = go(w);
  for (const k of ['maxLockMs', 'maxBodyMs', 'maxCommitMs']) assert.equal(typeof out[k], 'number', k);
  const split = JSON.parse(one(w.db, 'SELECT value FROM cache_meta WHERE key=?', [`txn:${out.run}`]).value);
  assert.deepEqual(Object.keys(split).sort(), ['max_body_ms', 'max_commit_ms', 'max_lock_ms']);
});

test('IG3 rebaseStatusLog skips imported rows, imports new ones with rebase, counts identical lines and folds by ts', () => {
  const w = world();
  const A = holdRow('ACME-1', { ts: '2026-12-01T09:00:00Z' });
  const B = releaseRow('ACME-1', { ts: '2026-12-01T09:05:00Z' });
  fs.writeFileSync(w.statusLog, `${A}\n${B}\n`);
  at(min(1));
  go(w);
  assert.equal(count(w.db, "SELECT count(*) c FROM events WHERE kind IN ('ticket.held','ticket.hold-released')"), 2);
  const C = holdRow('ACME-1', { ts: '2026-12-01T09:03:00Z', reason: 'late row' });
  fs.renameSync(w.statusLog, `${w.statusLog}.old`);
  fs.writeFileSync(w.statusLog, `${A}\n${B}\n${C}\n${C}\n`);
  at(min(2));
  go(w);
  assert.equal(count(w.db, "SELECT count(*) c FROM events WHERE kind='ingest.discontinuity'"), 1);
  at(min(3));
  const r = I.rebaseStatusLog(w.db, 'replaced log');
  assert.deepEqual({ matched: r.matched, ambiguous: r.ambiguous, imported: r.imported }, { matched: 2, ambiguous: 2, imported: 2 });
  const rb = kinds(w.db, 'ingest.rebase')[0].body;
  assert.equal(rb.history, 'unverified');
  assert.equal(rb.matched, 2);
  assert.equal(rb.ambiguous, 2);
  assert.equal(meta(w.db, 'status_log_generation'), '2');
  const held = kinds(w.db, 'ticket.held');
  assert.equal(held.filter((e) => e.body.rebase).length, 2);
  const th = rows(w.db, 'SELECT * FROM ticket_holds WHERE ticket=? ORDER BY set_at', ['ACME-1']);
  assert.equal(th.length, 3);
  assert.ok(th.every((h) => h.released_event !== null));
  at(min(4));
  go(w);
  appendLog(w, holdRow('ACME-4'));
  at(min(5));
  go(w);
  assert.equal(count(w.db, "SELECT count(*) c FROM events WHERE kind='ticket.held' AND subject='ACME-4'"), 1);
  assert.equal(count(w.db, "SELECT count(*) c FROM events WHERE kind='ingest.discontinuity'"), 1);
});

test('IG4 hold rows: unmapped results write nothing, invalid holds open class (d) subjects, release and renewal fold', () => {
  const w = world();
  appendLog(w,
    holdRow('ACME-1', { result: 'miss' }), holdRow('ACME-1', { result: 'noop' }), holdRow('ACME-1', { result: 'error' }),
    JSON.stringify({ ts: '2026-12-01T09:00:00Z', event: 'hold', key: 'ACME-2', reason: 'no owner', result: 'moved' }),
    holdRow('ACME-3', { reason: '   ' }));
  at(min(1));
  go(w);
  assert.equal(count(w.db, "SELECT count(*) c FROM events WHERE kind='ticket.held'"), 0);
  assert.equal(count(w.db, "SELECT count(*) c FROM shadow_open WHERE class='d'"), 2);
  const w2 = world();
  const rel = '{"ts":"2026-12-01T09:30:00Z","event":"hold-release","key":"acme-5","result":"moved"}';
  appendLog(w2,
    holdRow('acme-5', { kind: 'gate', on: 'ACME-9', thread: 'abc:1', until: '2026-12-24', ts: '2026-12-01T09:00:00Z' }),
    holdRow('ACME-5', { kind: 'bogus', on: 'bad key', thread: '!!', until: '2026-02-30', ts: '2026-12-01T09:10:00Z' }),
    rel,
    holdRow('ACME-5', { ts: '2026-12-01T09:40:00Z' }),
    holdRow('ACME-5', { ts: '2026-12-01T09:40:00Z' }));
  at(min(1));
  go(w2);
  const held = kinds(w2.db, 'ticket.held');
  assert.equal(held.length, 4);
  assert.equal(held[0].subject, 'ACME-5');
  assert.equal(held[0].body.kind, 'gate');
  assert.equal(held[0].body.on, 'ACME-9');
  assert.equal(held[0].body.review_by, '2026-12-24T23:59:59Z');
  assert.equal(held[0].body.review_synthetic, 0);
  assert.equal(held[1].body.kind, 'unspecified');
  assert.equal(held[1].body.review_synthetic, 1);
  assert.deepEqual(held[1].body.flags.sort(), ['kind-invalid', 'on-invalid', 'review-synthetic', 'thread-invalid', 'until-invalid']);
  assert.equal(held[1].body.on, undefined);
  assert.equal(kinds(w2.db, 'ticket.hold-released').length, 1);
  const th = rows(w2.db, 'SELECT * FROM ticket_holds WHERE ticket=? ORDER BY event_id', ['ACME-5']);
  assert.equal(th.length, 4);
  assert.ok(th[0].released_event === th[1].event_id && th[1].released_event !== null && th[2].released_event === th[3].event_id && th[3].released_event === null);
});

test('IG5 workers: removal, reappearance, state mapping, bounds, transient names and symlinks', () => {
  const w = world();
  const p = putRecord(w, 'ACME-1', { state: 'live' });
  at(min(1));
  go(w);
  fs.rmSync(p);
  at(min(2));
  go(w);
  assert.deepEqual(one(w.db, "SELECT state, record_present FROM tickets WHERE key='ACME-1'"), { state: 'none', record_present: 0 });
  putRecord(w, 'ACME-1', { state: 'parked' });
  at(min(3));
  go(w);
  putRecord(w, 'ACME-1', { state: 'live' });
  at(min(4));
  go(w);
  assert.equal(count(w.db, "SELECT count(*) c FROM events WHERE kind='ticket.record'"), 4);
  const mapping = [['{"leg":"a"}', 'none'], ['{"state":null}', 'none'], ['{"state":false}', 'none']];
  for (const [i, [body, want]] of mapping.entries()) {
    putRecord(w, `ACME-${10 + i}`, body);
  }
  const odd = [['{"state":"wrapped "}', 'wrapped '], ['{"state":7}', '7'], ['{"state":true}', 'true'], ['{"state":{}}', '{}']];
  for (const [i, [body]] of odd.entries()) putRecord(w, `ACME-${20 + i}`, body);
  putRecord(w, 'ACME-30', JSON.stringify({ state: 'wrapped', pad: 'x'.repeat(70 * 1024) }));
  putRecord(w, 'ACME-31', Buffer.from(JSON.stringify({ state: 'live', pad: 'x'.repeat(300 * 1024) })));
  putRecord(w, 'ACME-32', '[1,2]');
  putRecord(w, 'ACME-33', 'not json {');
  fs.writeFileSync(path.join(w.workers, 'ACME-34.json.tmp123'), '{"state":"live"}');
  at(min(5));
  go(w);
  const st = (k) => one(w.db, 'SELECT state, raw_state, malformed FROM tickets WHERE key=?', [k]);
  for (let i = 0; i < 3; i++) assert.equal(st(`ACME-${10 + i}`).state, 'none');
  for (const [i, [, raw]] of odd.entries()) assert.deepEqual(st(`ACME-${20 + i}`), { state: 'unknown', raw_state: raw, malformed: 0 });
  assert.equal(st('ACME-30').state, 'wrapped');
  for (const k of ['ACME-31', 'ACME-32', 'ACME-33']) assert.deepEqual(st(k), { state: 'unknown', raw_state: null, malformed: 1 });
  assert.equal(st('ACME-34'), undefined);
  fs.symlinkSync(path.join(w.base, 'elsewhere.json'), path.join(w.workers, 'ACME-5.json'));
  fs.rmSync(path.join(w.workers, 'ACME-10.json'));
  at(min(6));
  const { calls } = go(w);
  assert.equal(st('ACME-10').state, 'none');
  assert.equal(one(w.db, "SELECT record_present FROM tickets WHERE key='ACME-11'").record_present, 1);
  assert.ok(calls.some((c) => c.name === 'pair' && c.scope === 'workers' && c.ok === false));
  assert.equal(one(w.db, "SELECT record_present FROM tickets WHERE key='ACME-10'").record_present, 1);
});

test('IG6 PR rows: validation, gone once, and only meaningful changes write pr.seen', () => {
  const base = { read_ok: 1, repo_id: 'o/n', limit: 200 };
  const ok = (t, n, m = {}) => I.validatePrRows(t, { ...base, rows: n, ...m }).complete;
  assert.equal(ok(`${prLine(1, 'a-1')}\n`, 1, { read_ok: 0 }), 0);
  assert.equal(ok(`${Array.from({ length: 200 }, (_, i) => prLine(i + 1, `b-${i}`)).join('\n')}\n`, 200), 0);
  assert.equal(ok(`${prLine(1, 'a')}\n${prLine(2, 'b')}\n`, 3), 0);
  assert.equal(ok(`${prLine(1, 'a').split('\t').slice(0, 9).join('\t')}\n`, 1), 0);
  const bad = [{ draft: 'yes' }, { author: '' }, { updated: 'x' }, { failing: '-1' }, { head: 'abc' }];
  for (const b of bad) assert.equal(ok(`${prLine(1, 'a', b)}\n`, 1), 0, JSON.stringify(b));
  assert.equal(ok(`${prLine(0, 'a')}\n`, 1), 0);
  assert.equal(ok(`${prLine(1, '')}\n`, 1), 0);
  assert.equal(ok(`${prLine(1, 'a')}\n${prLine(1, 'b')}\n`, 2), 0);
  assert.equal(ok(`${prLine(1, 'a', { head: '', labels: '' })}\n`, 1), 1);
  assert.equal(ok('', 0), 1);
  assert.equal(ok(`${prLine(1, 'a')}\n`, 1, { repo_id: 'unknown:abcdef012345' }), 0);

  const w = world();
  const run1 = (entry, t) => { putEntry(w, entry); at(t); return go(w); };
  run1({ lo: min(1), prs: [prLine(5, 'acme-5-x'), prLine(6, 'acme-6-y')] }, min(2));
  assert.equal(count(w.db, "SELECT count(*) c FROM prs WHERE gh_state='open'"), 2);
  run1({ lo: min(3), prs: [prLine(5, 'acme-5-x', { draft: 'yes' })], rows: 1 }, min(4));
  assert.equal(count(w.db, "SELECT count(*) c FROM prs WHERE gh_state='open'"), 2);
  run1({ lo: min(5), prs: [prLine(5, 'acme-5-x')] }, min(6));
  assert.equal(one(w.db, 'SELECT gh_state FROM prs WHERE number=6').gh_state, 'gone');
  assert.equal(count(w.db, "SELECT count(*) c FROM events WHERE kind='pr.gone'"), 1);
  run1({ lo: min(7), prs: [prLine(5, 'acme-5-x')] }, min(8));
  assert.equal(count(w.db, "SELECT count(*) c FROM events WHERE kind='pr.gone'"), 1);
  const seen = () => count(w.db, "SELECT count(*) c FROM events WHERE kind='pr.seen'");
  const steps = [['acme-5-z', 'human', 'false'], ['acme-5-z', 'other', 'false'], ['acme-5-z', 'other', 'true']];
  for (const [i, [branch, author, cross]] of steps.entries()) {
    const s0 = seen();
    run1({ lo: min(9 + 2 * i), prs: [prLine(5, branch, { author, cross })] }, min(10 + 2 * i));
    assert.equal(seen(), s0 + 1, `${branch} ${author} ${cross}`);
  }
  const s1 = seen();
  run1({ lo: min(20), prs: [prLine(5, 'acme-5-z', { author: 'other', cross: 'true', updated: '2026-12-02T09:00:00Z', failing: '3' })] }, min(21));
  assert.equal(seen(), s1);
});

test('IG7 holds register: rows, grants, bad content, skipped names, removal and a read-only source', () => {
  const w = world();
  const slug = '%2Fhome%2Fx%2Frepo';
  const sdir = path.join(w.holds, slug);
  fs.mkdirSync(sdir, { mode: 0o700 });
  const wf = (n, c) => fs.writeFileSync(path.join(sdir, n), c);
  wf('scripts%2Fa.sh', 'ACME-1\tlabel\t/abs/doc\tclaim\t\n');
  wf('scripts%2Fb.sh', 'ACME-2\tlabel\t/abs/doc\tpr\tx7\n');
  wf('scripts%2Fa.sh.grant.ACME-3', 'granted\t2026-12-01T08:00:00Z\tchief\tsession-1\n');
  wf('scripts%2Fc.sh', 'garbage without tabs\n');
  wf('%00tmp.1.1', 'ACME-9\tl\td\tbrief\t\n');
  fs.writeFileSync(path.join(w.holds, 'OFF'), 'x\n');
  fs.writeFileSync(path.join(w.holds, 'events.log'), 'x\n');
  const listing = () => [w.holds, sdir].flatMap((d) => fs.readdirSync(d).map((n) => { const s = fs.statSync(path.join(d, n)); return [d, n, s.ino, s.size, s.mode, s.mtimeMs]; }));
  const before = listing();
  at(min(1));
  go(w);
  const h = (n) => one(w.db, 'SELECT * FROM holds WHERE slug=? AND name=?', [slug, n]);
  assert.equal(h('scripts%2Fa.sh').pr, null);
  assert.equal(h('scripts%2Fb.sh').pr, 'x7');
  assert.deepEqual({ kind: h('scripts%2Fa.sh.grant.ACME-3').kind, ticket: h('scripts%2Fa.sh.grant.ACME-3').ticket, g: h('scripts%2Fa.sh.grant.ACME-3').grantor, s: h('scripts%2Fa.sh.grant.ACME-3').session, at: h('scripts%2Fa.sh.grant.ACME-3').granted_at }, { kind: 'grant', ticket: 'ACME-3', g: 'chief', s: 'session-1', at: '2026-12-01T08:00:00Z' });
  assert.deepEqual({ kind: h('scripts%2Fc.sh').kind, sha: h('scripts%2Fc.sh').bytes_sha }, { kind: 'bad', sha: sha('garbage without tabs\n') });
  assert.equal(count(w.db, 'SELECT count(*) c FROM holds'), 4);
  fs.rmSync(path.join(sdir, 'scripts%2Fb.sh'));
  at(min(2));
  go(w);
  assert.equal(count(w.db, "SELECT count(*) c FROM events WHERE kind='hold.gone'"), 1);
  wf('scripts%2Fb.sh', 'ACME-2\tlabel\t/abs/doc\tpr\tx7\n');
  at(min(3));
  const rowsBefore = count(w.db, "SELECT count(*) c FROM events WHERE kind='hold.row'");
  go(w);
  assert.equal(count(w.db, "SELECT count(*) c FROM events WHERE kind='hold.row'"), rowsBefore + 1);
  fs.chmodSync(sdir, 0o000);
  fs.rmSync(path.join(w.holds, 'OFF'));
  at(min(4));
  const { calls } = go(w);
  fs.chmodSync(sdir, 0o700);
  assert.equal(count(w.db, "SELECT count(*) c FROM events WHERE kind='hold.gone'"), 1);
  assert.ok(calls.some((c) => c.name === 'pair' && c.scope === 'holds-register' && c.ok === false));
  const other = path.join(w.holds, 'link');
  fs.symlinkSync(sdir, other);
  at(min(5));
  const r2 = go(w);
  assert.ok(r2.calls.some((c) => c.name === 'pair' && c.scope === 'holds-register' && c.ok === false));
  assert.equal(count(w.db, "SELECT count(*) c FROM events WHERE kind='hold.gone'"), 1);
  fs.rmSync(other);
  fs.writeFileSync(path.join(w.holds, 'OFF'), 'x\n');
  const after = listing();
  at(min(6));
  go(w);
  at(min(7));
  go(w);
  assert.deepEqual(listing().filter((r) => r[1] !== 'scripts%2Fb.sh').map((r) => r.slice(0, 5)), after.filter((r) => r[1] !== 'scripts%2Fb.sh').map((r) => r.slice(0, 5)));
  assert.ok(before.length >= after.length - 1);
});

test('IG8 repoId forms, and an unknown repo is named once and never written to prs', () => {
  const repoA = fs.mkdtempSync(path.join(SCRATCH, "repo."));
  const git = (...a) => { const r = spawnSyncGit(repoA, a); assert.equal(r.status, 0, r.stderr); };
  git('init', '-q');
  const env = (o) => ({ ...o });
  assert.equal(I.repoId(repoA, env({ GH_REPO: 'Acme/Widgets' })), 'acme/widgets');
  assert.equal(I.repoId(repoA, env({ GH_REPO: 'github.com/Acme/Widgets' })), 'acme/widgets');
  assert.equal(I.repoId(repoA, env({ GH_REPO: 'https://github.com/Acme/Widgets.git' })), 'acme/widgets');
  git('remote', 'add', 'origin', 'git@github.com:Acme/Origin.git');
  assert.equal(I.repoId(repoA, {}), 'acme/origin');
  git('remote', 'set-url', 'origin', 'ssh://git@github.com/Acme/Origin3');
  assert.equal(I.repoId(repoA, {}), 'acme/origin3');
  git('remote', 'set-url', 'origin', 'https://github.com/Acme/Origin2.git');
  assert.equal(I.repoId(repoA, {}), 'acme/origin2');
  git('remote', 'add', 'upstream', 'https://github.com/Up/Stream.git');
  git('config', 'remote.upstream.gh-resolved', 'base');
  assert.equal(I.repoId(repoA, {}), 'up/stream');
  git('config', 'remote.upstream.gh-resolved', 'OtherOrg/Repo');
  assert.equal(I.repoId(repoA, {}), 'otherorg/repo');
  const w2 = world();
  const repoB = fs.mkdtempSync(path.join(SCRATCH, "repo."));
  spawnSyncGit(repoB, ['init', '-q']);
  spawnSyncGit(repoB, ['remote', 'add', 'origin', 'https://gitlab.com/g/p.git']);
  const unknown = I.repoId(repoB, {});
  assert.match(unknown, /^unknown:[0-9a-f]{12}$/);
  putEntry(w2, { lo: min(5), repo: unknown, prs: [prLine(3, 'acme-3-x')] });
  at(min(6));
  const { calls } = go(w2);
  assert.equal(calls.filter((c) => c.name === 'onScopes' && c.scopes.includes(`prs:${unknown}`)).length, 1);
  assert.equal(count(w2.db, 'SELECT count(*) c FROM prs'), 0);
  assert.ok(calls.some((c) => c.name === 'pair' && c.scope === `prs:${unknown}` && c.ok === false));
});

function spawnSyncGit(cwd, args) {
  return spawnSync('git', ['-C', cwd, ...args], { encoding: 'utf8', env: { ...process.env, GIT_CONFIG_GLOBAL: '/dev/null', GIT_CONFIG_NOSYSTEM: '1' } });
}

test('IG9 a status log over 4 MiB progresses by chunk, equals one run, and survives a kill mid-commit', async () => {
  const pad = (i) => holdRow(`ACME-${100 + (i % 50)}`, { ts: `2026-12-01T09:${String(i % 60).padStart(2, '0')}:00Z`, reason: `row ${i} ${'y'.repeat(700)}` });
  const content = `${Array.from({ length: 6000 }, (_, i) => pad(i)).join('\n')}\n`;
  assert.ok(Buffer.byteLength(content) > 4 * 1024 * 1024);
  const a = world();
  fs.writeFileSync(a.statusLog, content);
  at(min(1));
  go(a);
  const total = count(a.db, "SELECT count(*) c FROM events WHERE kind='ticket.held'");
  assert.equal(total, 6000);
  const b = world();
  fs.writeFileSync(b.statusLog, content);
  let prev = 0, runs = 0;
  for (;;) {
    at(min(1 + runs));
    const { out } = go(b, { run: { shareMs: 1 } });
    runs++;
    const c = one(b.db, "SELECT * FROM cursor WHERE source='status-log'");
    const bytes = fs.readFileSync(b.statusLog);
    assert.equal(c.prefix_sha, sha(bytes.subarray(0, c.offset)));
    assert.ok(c.offset > prev);
    prev = c.offset;
    if (c.offset === bytes.length) { assert.equal(out.inputsComplete, 0 + (out.inputsComplete ? 1 : 0)); break; }
    assert.equal(one(b.db, 'SELECT outcome FROM ingest_runs WHERE run=?', [out.run]).outcome, 'budget-hit');
  }
  assert.ok(runs >= 4, `${runs} runs`);
  assert.equal(count(b.db, "SELECT count(*) c FROM events WHERE kind='ticket.held'"), 6000);
  assert.deepEqual(rows(b.db, 'SELECT ticket, event_id, released_event FROM ticket_holds ORDER BY ticket, event_id').length, rows(a.db, 'SELECT ticket FROM ticket_holds').length);
  const f = world();
  fs.writeFileSync(f.statusLog, content);
  at(min(1));
  const p = child(f, 'const stub = makeStub(M, db, 1); I.run({ db, root: E.HIMMEL_STATE_DB_DIR, assess: stub, shareMs: 1 });', { HIMMEL_STATE_TEST_FAULT: 'after-append', HIMMEL_STATE_NOW: process.env.HIMMEL_STATE_NOW, HIMMEL_STATE_MONO: process.env.HIMMEL_STATE_MONO });
  const res = await done(p);
  assert.equal(res.sig, 'SIGKILL');
  f.use();
  const second = M.openReader(f.dbPath);
  assert.equal(count(second, "SELECT count(*) c FROM events WHERE kind='ticket.held'"), 0);
  assert.equal(count(second, 'SELECT count(*) c FROM cursor'), 0);
  second.close();
  for (let i = 0; i < 12; i++) { at(min(2 + i)); go(f, { run: { shareMs: 1 } }); }
  assert.equal(count(f.db, "SELECT count(*) c FROM events WHERE kind='ticket.held'"), 6000);
  const t0 = performance.now();
  const big = world();
  fs.writeFileSync(big.statusLog, `${'z'.repeat(1000)}\n`.repeat(14000));
  at(min(1));
  go(big);
  at(min(2));
  go(big);
  console.log(`# IG9 14 MB whole-prefix check, two runs: ${Math.round(performance.now() - t0)} ms`);
});

test('IG10 selection and ordering: newest entry per doc, window rules, generation, epoch and ingest_obs', () => {
  const w = world();
  const prs = (...n) => n.map((x) => prLine(x, `acme-${x}-b`));
  const e1 = putEntry(w, { lo: min(1), prs: prs(1) });
  const e2 = putEntry(w, { lo: min(2), prs: prs(1, 2) });
  const e3 = putEntry(w, { lo: min(3), prs: prs(1, 2), readOk: 0 });
  const wrong = putEntry(w, { gen: 0, lo: min(4), prs: prs(1), name: `0-0-${min(4)}-9-aaaaaaaa.obs`, obs: `0-${min(4)}-9-aaaaaaaa` });
  at(min(10));
  const { calls, out } = go(w);
  assert.equal(out.selected, 1);
  assert.deepEqual(rows(w.db, 'SELECT obs, phase, why FROM ingest_obs WHERE scope=? ORDER BY obs', ['queue:/a/doc.md']).map((r) => `${r.phase}:${r.why}`).sort(), ['discarded:doc-ok'.replace('doc-ok', 'prs-incomplete'), 'discarded:superseded', 'discarded:superseded'].sort());
  assert.ok(calls.some((c) => c.name === 'pair' && c.scope === 'prs:o/n' && c.ok === false));
  assert.ok(!calls.some((c) => c.name === 'observation'));
  assert.equal(count(w.db, 'SELECT count(*) c FROM prs'), 0);
  assert.equal(out.discarded['wrong-generation'], 1);
  assert.equal(fs.existsSync(wrong.dir), false);
  for (const e of [e1, e2, e3]) assert.equal(fs.existsSync(e.dir), false);
  assert.equal(count(w.db, 'SELECT count(*) c FROM ingest_runs WHERE run=?', [out.run]), 1);

  const x = putEntry(w, { lo: min(20), hi: min(20) + 5000, prs: prs(1, 2), doc: '/a/doc.md' });
  at(min(21));
  go(w);
  assert.equal(count(w.db, 'SELECT count(*) c FROM prs'), 2);
  const overlap = putEntry(w, { lo: min(20) + 2000, hi: min(20) + 9000, prs: prs(1), doc: '/b/doc.md' });
  at(min(22));
  const r3 = go(w);
  assert.equal(count(w.db, "SELECT count(*) c FROM prs WHERE gh_state='open'"), 2);
  assert.equal(r3.calls.find((c) => c.name === 'observation').h.dbUnowned.length, 1);
  assert.equal(fs.existsSync(overlap.dir), false);
  const later = putEntry(w, { lo: min(30), prs: prs(1), doc: '/b/doc.md' });
  const tie1 = putEntry(w, { lo: min(31), prs: prs(1), doc: '/c/doc.md', obs: `1-${min(31)}-1-00000001` });
  const tie2 = putEntry(w, { lo: min(31), prs: prs(1), doc: '/d/doc.md', obs: `1-${min(31)}-1-00000002` });
  at(min(32));
  const r4 = go(w);
  assert.equal(count(w.db, "SELECT count(*) c FROM prs WHERE gh_state='open'"), 1);
  const order = r4.calls.filter((c) => c.name === 'observation').map((c) => c.h.obs);
  assert.deepEqual(order, [later.obs, tie1.obs, tie2.obs]);
  assert.ok(fs.existsSync(tie1.dir) === false && fs.existsSync(later.dir) === false);
  const stale = putEntry(w, { lo: min(30) - 1000, prs: prs(1), doc: '/b/doc.md' });
  at(min(33));
  const r5 = go(w);
  assert.equal(r5.out.discarded.stale, 1);
  assert.equal(fs.existsSync(stale.dir), false);
  M.transact(w.db, (tx) => tx.append(ev('state.cache-reset', 'state', {})), { lifecycle: true });
  M.transact(w.db, (tx) => tx.cache("INSERT INTO cache_meta(key,value) VALUES ('epoch',?)", [isoOf(min(40))]), { lifecycle: true });
  const preEpoch = putEntry(w, { lo: min(39), prs: prs(1), doc: '/e/doc.md' });
  const postEpoch = putEntry(w, { lo: min(41), prs: prs(1), doc: '/f/doc.md' });
  at(min(42));
  const r6 = go(w);
  assert.equal(r6.out.discarded.stale, 1);
  assert.deepEqual(r6.calls.filter((c) => c.name === 'observation').map((c) => c.h.obs), [postEpoch.obs]);
  assert.equal(fs.existsSync(preEpoch.dir), false);
  const phases = rows(w.db, 'SELECT scope, phase FROM ingest_obs WHERE obs=?', [postEpoch.obs]);
  assert.deepEqual(phases.map((p) => p.scope).sort(), ['prs:o/n', 'queue:/f/doc.md']);
  const runRow = one(w.db, 'SELECT * FROM ingest_runs WHERE run=?', [r6.out.run]);
  assert.equal(runRow.selected, 1);
  void x;
});

test('IG11 one file owner: a second run is busy and touches nothing; a revoked first run ends fenced', async () => {
  const w = world();
  putRecord(w, 'ACME-1', { state: 'live' });
  const e = putEntry(w, { lo: min(5), prs: [prLine(7, 'acme-1-x')] });
  at(min(10));
  const first = childRun(w, { HIMMEL_STATE_TEST_PAUSE: 'after-lease', HIMMEL_STATE_NOW: process.env.HIMMEL_STATE_NOW, HIMMEL_STATE_MONO: process.env.HIMMEL_STATE_MONO });
  const firstDone = done(first);
  await waitFor(() => count(w.db, 'SELECT count(*) c FROM cache_meta WHERE key=\'lease\'') === 1);
  const list = () => [w.spool, w.snap].flatMap((d) => fs.readdirSync(d).map((n) => { const s = fs.statSync(path.join(d, n)); return [d, n, s.ino, s.mtimeMs]; }));
  const before = list();
  const runsBefore = count(w.db, 'SELECT count(*) c FROM ingest_runs');
  at(min(10) + 3600000);
  const second = await done(childRun(w, { HIMMEL_STATE_NOW: process.env.HIMMEL_STATE_NOW, HIMMEL_STATE_MONO: process.env.HIMMEL_STATE_MONO }));
  assert.equal(lastJson(second.out).out.busy, true, second.err);
  assert.equal(count(w.db, 'SELECT count(*) c FROM ingest_runs'), runsBefore);
  assert.deepEqual(list(), before);
  w.use();
  M.transact(w.db, (tx) => tx.append(ev('shadow.roster-confirm', 'state', { generation: 1, scopes: [], reason: 'x' })), { lifecycle: true });
  const third = await done(childRun(w, { HIMMEL_STATE_NOW: process.env.HIMMEL_STATE_NOW, HIMMEL_STATE_MONO: process.env.HIMMEL_STATE_MONO }));
  assert.equal(lastJson(third.out).out.busy, true);
  release(w, 'after-lease');
  const res = await firstDone;
  assert.equal(lastJson(res.out).out.outcome, 'stopped', res.err);
  assert.equal(fs.existsSync(e.dir), true);
  assert.equal(count(w.db, 'SELECT count(*) c FROM prs'), 0);
  at(min(11));
  const { out } = go(w);
  assert.equal(out.busy, undefined);
  assert.equal(count(w.db, 'SELECT count(*) c FROM prs'), 1);
  const ev1 = events(w.db);
  const k = rows(w.db, "SELECT id FROM events WHERE kind='ticket.record'").length;
  assert.equal(k, 1);
  assert.ok(ev1 > 0);
});

test('IG12 lost cursor: a discontinuity and a gap, no import; a first start imports; rebase resumes', () => {
  const w = world();
  fs.writeFileSync(w.statusLog, `${holdRow('ACME-1')}\n`);
  at(min(1));
  go(w);
  assert.equal(count(w.db, "SELECT count(*) c FROM events WHERE kind='ticket.held'"), 1);
  M.transact(w.db, (tx) => tx.append(ev('state.cache-reset', 'state', {})), { lifecycle: true });
  appendLog(w, holdRow('ACME-2'));
  const tickets = rows(w.db, 'SELECT * FROM ticket_holds');
  at(min(2));
  const { calls } = go(w);
  assert.equal(count(w.db, "SELECT count(*) c FROM events WHERE kind='ingest.discontinuity'"), 1);
  assert.equal(kinds(w.db, 'ingest.discontinuity')[0].body.reason, 'cursor-lost');
  assert.equal(count(w.db, "SELECT count(*) c FROM shadow_open WHERE class='d'"), 1);
  assert.ok(calls.some((c) => c.name === 'pair' && c.scope === 'status-log' && c.ok === false));
  assert.equal(count(w.db, "SELECT count(*) c FROM events WHERE kind='ticket.held'"), 1);
  assert.deepEqual(rows(w.db, 'SELECT * FROM ticket_holds'), tickets);
  at(min(3));
  go(w);
  assert.equal(count(w.db, "SELECT count(*) c FROM events WHERE kind='ingest.discontinuity'"), 1);
  const w2 = world();
  lifecycle(w2.db, ev('ingest.cursor-generation', 'status-log', { status_log_generation: 1 }));
  fs.writeFileSync(w2.statusLog, `${holdRow('ACME-1')}\n`);
  at(min(1));
  go(w2);
  assert.equal(kinds(w2.db, 'ingest.discontinuity')[0].body.reason, 'cursor-lost');
  assert.equal(count(w2.db, "SELECT count(*) c FROM events WHERE kind='ticket.held'"), 0);
  at(min(2));
  I.rebaseStatusLog(w2.db, 'recovered');
  appendLog(w2, holdRow('ACME-2'));
  at(min(3));
  go(w2);
  assert.equal(count(w2.db, "SELECT count(*) c FROM events WHERE kind='ticket.held'"), 2);
  const w3 = world();
  fs.writeFileSync(w3.statusLog, `${holdRow('ACME-1')}\n`);
  at(min(1));
  go(w3);
  assert.equal(count(w3.db, "SELECT count(*) c FROM events WHERE kind='ticket.held'"), 1);
  assert.equal(count(w3.db, "SELECT count(*) c FROM events WHERE kind='ingest.cursor-generation'"), 1);
});

test('IG13 an unreadable workers/ is incomplete while the holds register commits; a bad JSON line opens one subject', () => {
  const w = world();
  putRecord(w, 'ACME-1', { state: 'live' });
  at(min(1));
  go(w);
  const sdir = path.join(w.holds, 'slug');
  fs.mkdirSync(sdir, { mode: 0o700 });
  fs.writeFileSync(path.join(sdir, 'f'), 'ACME-1\tl\td\tbrief\t\n');
  fs.chmodSync(w.workers, 0o000);
  const e0 = count(w.db, "SELECT count(*) c FROM events WHERE kind='ticket.record'");
  at(min(2));
  const { calls, out } = go(w);
  fs.chmodSync(w.workers, 0o700);
  assert.equal(count(w.db, "SELECT count(*) c FROM events WHERE kind='ticket.record'"), e0);
  assert.equal(one(w.db, "SELECT state FROM tickets WHERE key='ACME-1'").state, 'live');
  assert.ok(calls.some((c) => c.name === 'pair' && c.scope === 'workers' && c.ok === false));
  assert.equal(count(w.db, "SELECT count(*) c FROM holds"), 1);
  assert.equal(out.inputsComplete, 0);
  appendLog(w, '{"ts": broken', holdRow('ACME-8'));
  at(min(3));
  go(w);
  assert.equal(count(w.db, "SELECT count(*) c FROM events WHERE kind='ticket.held'"), 1);
  assert.equal(count(w.db, "SELECT count(*) c FROM shadow_open WHERE class='d'"), 1);
});

test('IG14 queue holds through heldNames on real --held output', () => {
  assert.equal(path.resolve(I.hooks.orphan), path.resolve(STATE, '..', 'handover', 'orphan-pr-check.sh'));
  const kl = path.join(SCRATCH, 'kitless-orphan');
  fs.mkdirSync(path.join(kl, 'scripts', 'handover'), { recursive: true, mode: 0o700 });
  fs.symlinkSync(path.resolve(STATE, '..', 'lib'), path.join(kl, 'scripts', 'lib'));
  fs.copyFileSync(path.resolve(STATE, '..', 'handover', 'orphan-pr-check.sh'), path.join(kl, 'scripts', 'handover', 'orphan-pr-check.sh'));
  assert.equal(fs.existsSync(path.join(kl, 'scripts', 'handover', 'chief-kit')), false);
  const klDoc = path.join(SCRATCH, `held-kl.${++entrySeq}.md`);
  fs.writeFileSync(klDoc, '## Live state\nqueue: #12, acme-7 HELD wake=pr:9 resume=/abs/doc\n');
  const klRel = path.relative(path.resolve(STATE, '..', '..'), I.hooks.orphan);
  const klRun = spawnSync('bash', [path.join(kl, klRel), '--held', '--doc', klDoc], {
    encoding: 'utf8', env: { ...process.env, TICKET_STATUS_STATE_DIR: SCRATCH },
  });
  assert.equal(klRun.status, 0, klRun.stderr);
  assert.deepEqual(I.heldNames(klRun.stdout), ['12', 'ACME-7']);
  const t = (seg) => {
    const docFile = path.join(SCRATCH, `held-doc.${++entrySeq}.md`);
    fs.writeFileSync(docFile, `## Live state\nqueue: ${seg}\n`);
    const r = spawnSync('bash', [I.hooks.orphan, '--held', '--doc', docFile], { encoding: 'utf8', env: { ...process.env, TICKET_STATUS_STATE_DIR: SCRATCH } });
    assert.equal(r.status, 0, r.stderr);
    return I.heldNames(r.stdout);
  };
  assert.deepEqual(t('#12 HELD'), []);
  assert.deepEqual(t('#12 HELD wake=pr:9'), []);
  assert.deepEqual(t('HELD wake=pr:9 resume=/abs/doc'), []);
  assert.deepEqual(t('#12, acme-7 HELD wake=pr:9 resume=/abs/doc'), ['12', 'ACME-7']);
  assert.deepEqual(I.heldNames(''), []);
  assert.equal(I.heldNames('a\tb\tc\n'), null);
  const w = world();
  const stubDir = path.join(w.base, 'stub');
  fs.mkdirSync(stubDir, { mode: 0o700 });
  const stub = path.join(stubDir, 'held.sh');
  fs.writeFileSync(stub, '#!/usr/bin/env bash\nexit 3\n', { mode: 0o700 });
  const keep = I.hooks.orphan;
  I.hooks.orphan = stub;
  putEntry(w, { lo: min(5), prs: [prLine(7, 'acme-1-x')] });
  at(min(6));
  const { calls } = go(w);
  I.hooks.orphan = keep;
  assert.ok(calls.some((c) => c.name === 'pair' && c.scope === 'queue:/a/doc.md' && c.ok === false));
  assert.ok(!calls.some((c) => c.name === 'observation'));
  const w2 = world();
  putEntry(w2, { lo: min(5), prs: [prLine(7, 'acme-1-x')], queue: 'queue: #7 HELD wake=pr:9 resume=/abs/doc' });
  at(min(6));
  const r2 = go(w2);
  assert.ok(r2.calls.some((c) => c.name === 'observation'));
  assert.deepEqual(rows(w2.db, 'SELECT name FROM queue_holds'), [{ name: '7' }]);
  const w3 = world();
  putEntry(w3, { lo: min(5), prs: [prLine(7, 'acme-1-x')], queue: '' });
  at(min(6));
  const r3 = go(w3);
  assert.ok(r3.calls.some((c) => c.name === 'observation'));
});

test('IG15 markers: drops, overflow claims, skips, identity across crashes and the loss fence', async () => {
  const w = world();
  const dropBody = (o = {}) => JSON.stringify({ generation: 2, at: isoOf(min(5)), boot: 'b0', mono: cs(min(5)), reason: 'size', scopes: ['prs:o/n'], ...o });
  lifecycle(w.db, ev('state.disable', 'state', { generation: 1 }));
  lifecycle(w.db, ev('state.enable', 'state', { generation: 2, scopes: [{ scope: 'prs:o/n', class: 'a' }] }));
  M.transact(w.db, (tx) => tx.cache("INSERT INTO cache_meta(key,value) VALUES ('epoch',?)", [isoOf(min(-30))]), { lifecycle: true });
  w.g = 2;
  const dropFile = path.join(w.spool, '2-x.drop');
  fs.writeFileSync(dropFile, dropBody());
  fs.writeFileSync(path.join(w.spool, '1-y.drop'), dropBody({ generation: 1 }));
  at(min(10));
  const { calls, out } = await goc(w);
  assert.equal(kinds(w.db, 'ingest.dropped').length, 1);
  const d = kinds(w.db, 'ingest.dropped')[0];
  assert.deepEqual(d.body.covers, [isoOf(min(5)), isoOf(min(5))]);
  assert.equal(d.source_key, 'drop:2-x');
  assert.equal(fs.existsSync(dropFile), false);
  assert.equal(fs.existsSync(path.join(w.spool, '1-y.drop')), false);
  const oc = calls.filter((c) => c.name === 'onScopes');
  assert.equal(oc.length, 1);
  assert.equal(oc[0].until, isoOf(min(5)));
  assert.deepEqual(oc[0].scopes, ['prs:o/n']);
  assert.equal(out.drops, 1);
  assert.equal(one(w.db, 'SELECT drops FROM ingest_runs WHERE run=?', [out.run]).drops, 1);

  fs.writeFileSync(path.join(w.spool, '2-z.drop'), dropBody({ scopes: ['prs:unknown/x'] }));
  at(min(11));
  const r2 = await goc(w);
  assert.deepEqual(r2.calls.find((c) => c.name === 'onScopes').scopes, ['prs:unknown/x']);
  fs.writeFileSync(path.join(w.spool, '2-n.drop'), 'null');
  at(min(12));
  const rNull = await goc(w);
  assert.equal(rNull.out.drops, 1);
  assert.equal(fs.existsSync(path.join(w.spool, '2-n.drop')), false);
  at(min(11));
  const faultDrop = path.join(w.spool, '2-f.drop');
  fs.writeFileSync(faultDrop, dropBody());
  at(min(12));
  const pf = await done(child(w, RUN_SCRIPT, { G: '2', HIMMEL_STATE_TEST_FAULT: 'after-commit', HIMMEL_STATE_NOW: process.env.HIMMEL_STATE_NOW, HIMMEL_STATE_MONO: process.env.HIMMEL_STATE_MONO }));
  assert.equal(pf.sig, 'SIGKILL', pf.err + pf.out);
  assert.equal(fs.existsSync(faultDrop), true);
  const nBefore = kinds(w.db, 'ingest.dropped').length;
  at(min(13));
  await goc(w);
  assert.equal(fs.existsSync(faultDrop), false);
  assert.ok(kinds(w.db, 'ingest.dropped').length >= nBefore);
  assert.equal(count(w.db, "SELECT count(*) c FROM events WHERE kind='ingest.dropped' AND source_key='drop:2-f'"), 1);

  const ov = path.join(w.spool, 'overflow');
  fs.writeFileSync(ov, '');
  fs.utimesSync(ov, new Date(min(-5)), new Date(min(-5)));
  at(min(20));
  const r3 = await goc(w);
  const od = kinds(w.db, 'ingest.dropped').find((e) => e.source_key?.startsWith('overflow:'));
  assert.ok(od);
  assert.equal(od.body.overflow, true);
  assert.equal(od.body.covers[0], one(w.db, "SELECT ts FROM events WHERE kind='state.enable' AND json_extract(body,'$.generation')=2").ts);
  assert.equal(fs.existsSync(path.join(w.spool, 'overflow.claimed')), false);
  assert.equal(fs.existsSync(ov), false);
  void r3;

  fs.writeFileSync(ov, '');
  at(min(21));
  const c1 = await done(child(w, RUN_SCRIPT, { G: '2', HIMMEL_STATE_TEST_FAULT: 'after-claim', HIMMEL_STATE_NOW: process.env.HIMMEL_STATE_NOW, HIMMEL_STATE_MONO: process.env.HIMMEL_STATE_MONO }));
  assert.equal(c1.sig, 'SIGKILL', c1.err + c1.out);
  assert.equal(fs.readFileSync(path.join(w.spool, 'overflow.claimed'), 'utf8'), '');
  fs.writeFileSync(ov, '');
  at(min(22));
  const nOv = kinds(w.db, 'ingest.dropped').filter((e) => e.source_key?.startsWith('overflow:')).length;
  await goc(w);
  assert.equal(kinds(w.db, 'ingest.dropped').filter((e) => e.source_key?.startsWith('overflow:')).length, nOv + 2);
  assert.deepEqual(fs.readdirSync(w.spool).filter((n) => n.startsWith('overflow')), []);

  fs.writeFileSync(ov, '');
  at(min(23));
  const c2 = await done(child(w, RUN_SCRIPT, { G: '2', HIMMEL_STATE_TEST_FAULT: 'after-claim-line', HIMMEL_STATE_NOW: process.env.HIMMEL_STATE_NOW, HIMMEL_STATE_MONO: process.env.HIMMEL_STATE_MONO }));
  assert.equal(c2.sig, 'SIGKILL', c2.err + c2.out);
  const line = fs.readFileSync(path.join(w.spool, 'overflow.claimed'), 'utf8');
  assert.match(line, /^[0-9a-f]{32} \S+ \S+\n$/);
  at(min(24));
  await goc(w);
  assert.equal(count(w.db, 'SELECT count(*) c FROM events WHERE source_key=?', [`overflow:${line.split(' ')[0]}`]), 1);
  assert.equal(kinds(w.db, 'ingest.dropped').find((e) => e.source_key === `overflow:${line.split(' ')[0]}`).body.covers[0] !== undefined, true);

  const trunc = path.join(w.spool, 'overflow.claimed');
  fs.writeFileSync(trunc, '3f9a');
  at(min(25));
  await goc(w);
  assert.equal(fs.existsSync(trunc), false);
  const newest = kinds(w.db, 'ingest.dropped').filter((e) => e.source_key?.startsWith('overflow:')).at(-1);
  assert.ok(newest.body.covers[0] <= newest.body.covers[1]);

  const skipFile = path.join(w.spool, 'skip.0');
  fs.writeFileSync(skipFile, '');
  at(min(26));
  const s1 = await goc(w);
  assert.equal(s1.out.skips, 1);
  assert.equal(fs.existsSync(skipFile), false);
  fs.writeFileSync(path.join(w.spool, 'skip.1'), '3f9');
  fs.writeFileSync(path.join(w.spool, 'skip.2'), '');
  at(min(27));
  const s2 = await goc(w);
  assert.equal(s2.out.skips, 2);
  assert.equal(count(w.db, 'SELECT count(*) c FROM skip_seen'), 3);

  fs.writeFileSync(skipFile, '');
  at(min(28));
  const k = await done(child(w, RUN_SCRIPT, { G: '2', HIMMEL_STATE_TEST_FAULT: 'after-marker-commit', HIMMEL_STATE_NOW: process.env.HIMMEL_STATE_NOW, HIMMEL_STATE_MONO: process.env.HIMMEL_STATE_MONO }));
  assert.equal(k.sig, 'SIGKILL', k.err + k.out);
  const token = fs.readFileSync(skipFile, 'utf8');
  assert.match(token, /^[0-9a-f]{32}\n$/);
  assert.equal(count(w.db, 'SELECT count(*) c FROM skip_seen WHERE id=?', [token.trim()]), 1);
  assert.equal(count(w.db, 'SELECT skips c FROM ingest_runs WHERE skips=1 AND run IN (SELECT run FROM skip_seen WHERE id=?)', [token.trim()]), 1);
  lifecycle(w.db, ev('state.disable', 'state', { generation: 2 }));
  lifecycle(w.db, ev('state.enable', 'state', { generation: 3, scopes: [] }));
  M.transact(w.db, (tx) => tx.cache("INSERT INTO cache_meta(key,value) VALUES ('epoch',?)", [isoOf(min(-30))]), { lifecycle: true });
  w.g = 3;
  const ids = count(w.db, 'SELECT count(*) c FROM skip_seen');
  at(min(29));
  const retry = await goc(w);
  assert.equal(retry.out.skips, 0);
  assert.equal(count(w.db, 'SELECT count(*) c FROM skip_seen'), ids);
  assert.equal(fs.existsSync(skipFile), false);
  fs.writeFileSync(skipFile, '');
  at(min(30));
  await goc(w);
  assert.equal(count(w.db, 'SELECT count(*) c FROM skip_seen'), ids + 1);
});

test('IG15 loss fence: a later entry lo ends covers; a held spool.lock leaves markers; stray names are refused', async () => {
  const w = world();
  lifecycle(w.db, ev('state.disable', 'state', { generation: 1 }));
  lifecycle(w.db, ev('state.enable', 'state', { generation: 2, scopes: [{ scope: 'prs:o/n', class: 'a' }, { scope: 'queue:/a/doc.md', class: 'a' }] }));
  M.transact(w.db, (tx) => tx.cache("INSERT INTO cache_meta(key,value) VALUES ('epoch',?)", [isoOf(min(100))]), { lifecycle: true });
  w.g = 2;
  const T1 = min(1), T2 = min(60);
  putEntry(w, { gen: 3, lo: T1, prs: [prLine(1, 'a-1')] });
  putEntry(w, { gen: 3, lo: T2, prs: [prLine(1, 'a-1')] });
  fs.writeFileSync(path.join(w.spool, '2-d.drop'), JSON.stringify({ generation: 2, at: isoOf(min(5)), boot: 'b0', mono: cs(min(5)), reason: 'full', scopes: ['prs:o/n'] }));
  fs.writeFileSync(path.join(w.spool, 'overflow'), '');
  fs.utimesSync(path.join(w.spool, 'overflow'), new Date(min(2)), new Date(min(2)));
  const spoolFd = fs.openSync(path.join(w.root, 'spool.lock'), 'w', 0o600);
  try {
    assert.equal(spawnSync('flock', ['-n', '3'], { stdio: ['ignore', 'ignore', 'inherit', spoolFd] }).status, 0);
    at(min(10));
    const blocked = await goc(w);
    assert.equal(kinds(w.db, 'ingest.dropped').length, 0);
    assert.equal(fs.existsSync(path.join(w.spool, '2-d.drop')), true);
    assert.equal(fs.existsSync(path.join(w.spool, 'overflow')), true);
    assert.equal(blocked.out.inputsComplete, 0);
  } finally { fs.closeSync(spoolFd); }
  at(min(10));
  await goc(w);
  const dd = kinds(w.db, 'ingest.dropped');
  const drop = dd.find((e) => e.source_key === 'drop:2-d');
  assert.deepEqual(drop.body.covers, [isoOf(min(5)), isoOf(T2)]);
  const ovr = dd.find((e) => e.source_key.startsWith('overflow:'));
  assert.equal(ovr.body.covers[1], isoOf(T2));
  at(min(11));
  const before = dd.length;
  await goc(w);
  assert.equal(kinds(w.db, 'ingest.dropped').length, before);

  const w2 = world();
  fs.symlinkSync(w2.workers, path.join(w2.base, 'wlink'));
  const keep = w2.env.TICKET_STATUS_STATE_DIR;
  void keep;
  fs.rmSync(w2.workers, { recursive: true });
  fs.symlinkSync(path.join(w2.base, 'wlink'), w2.workers);
  at(min(1));
  const a = go(w2);
  assert.ok(a.calls.some((c) => c.name === 'pair' && c.scope === 'workers' && c.ok === false));
  const w3 = world();
  fs.symlinkSync(path.join(w3.base, 'real.jsonl'), w3.statusLog);
  fs.writeFileSync(path.join(w3.base, 'real.jsonl'), `${holdRow('ACME-1')}\n`);
  at(min(1));
  const b = go(w3);
  assert.equal(count(w3.db, "SELECT count(*) c FROM events WHERE kind='ticket.held'"), 0);
  assert.equal(b.out.inputsComplete, 0);
  const w4 = world();
  const realUid = M.hooks.uid;
  const realLstat = M.hooks.lstat;
  fs.writeFileSync(path.join(w4.mirror, '.cursor.json'), JSON.stringify({ lastSync: isoOf(min(0)), total: 0, project: 'ACME' }));
  M.hooks.lstat = (p) => { const s = realLstat(p); return p === w4.mirror ? Object.assign(Object.create(Object.getPrototypeOf(s)), s, { uid: s.uid + 1 }) : s; };
  at(min(1));
  const c = go(w4);
  M.hooks.lstat = realLstat;
  M.hooks.uid = realUid;
  assert.ok(c.calls.some((x) => x.name === 'pair' && x.scope === 'jira-mirror:ACME' && x.ok === false));
  assert.ok(!c.calls.some((x) => x.name === 'mirror'));
});

test('IG16 cross-doc coherence and late arrival', () => {
  const w = world();
  putRecord(w, 'ACME-9', { state: 'wrapped' });
  const pr7 = prLine(7, 'acme-9-x');
  const pr8 = prLine(8, 'acme-8-x');
  putEntry(w, { lo: min(5), hi: min(5) + 1000, prs: [pr7, pr8], doc: '/a/doc.md' });
  putEntry(w, { lo: min(6), hi: min(6) + 1000, prs: [pr8], doc: '/b/doc.md' });
  at(min(10));
  const r = go(w);
  const calls = r.calls.filter((c) => c.name === 'observation');
  assert.deepEqual(calls.map((c) => c.h.doc), ['/a/doc.md', '/b/doc.md']);
  assert.ok(calls[0].h.dbUnowned.includes(7));
  assert.ok(!calls[1].h.dbUnowned.includes(7));
  assert.equal(one(w.db, 'SELECT gh_state FROM prs WHERE number=7').gh_state, 'gone');
  assert.equal(count(w.db, "SELECT count(*) c FROM events WHERE kind='pr.gone' AND subject='o/n#7'"), 1);
  const w2 = world();
  putRecord(w2, 'ACME-9', { state: 'wrapped' });
  putEntry(w2, { lo: min(6), hi: min(6) + 1000, prs: [pr8], doc: '/b/doc.md' });
  at(min(10));
  go(w2);
  putEntry(w2, { lo: min(5), hi: min(5) + 1000, prs: [pr7, pr8], doc: '/a/doc.md' });
  at(min(11));
  const r2 = go(w2);
  const call = r2.calls.find((c) => c.name === 'observation');
  assert.ok(call.h.dbUnowned.includes(7));
  assert.equal(one(w2.db, 'SELECT * FROM prs WHERE number=7'), undefined);
  assert.equal(count(w2.db, "SELECT count(*) c FROM events WHERE kind='pr.seen' AND subject='o/n#7'"), 0);
});

test('IG17 bounds: oversize record or snapshot is unassessable; err rotation; modes; snapshot cleanup; symlink faults', () => {
  const w = world();
  putRecord(w, 'ACME-5', Buffer.from(JSON.stringify({ state: 'live', pad: 'x'.repeat(300 * 1024) })));
  putEntry(w, { lo: min(5), prs: [prLine(7, 'acme-5-x')] });
  at(min(6));
  const a = go(w);
  const call = a.calls.find((c) => c.name === 'observation');
  assert.equal(call.h.unassessable, true);
  assert.equal(call.h.snapDir, null);
  assert.deepEqual(fs.readdirSync(w.snap), []);
  const w2 = world();
  const many = Array.from({ length: 70 }, (_, i) => `ACME-${i + 1}`);
  for (const k of many) putRecord(w2, k, Buffer.from(JSON.stringify({ state: 'live', pad: 'x'.repeat(250 * 1024) })));
  putEntry(w2, { lo: min(5), prs: many.map((k, i) => prLine(i + 1, `${k.toLowerCase()}-x`)) });
  at(min(6));
  const b = go(w2);
  assert.equal(b.calls.find((c) => c.name === 'observation').h.unassessable, true);
  const w3 = world();
  fs.writeFileSync(path.join(w3.root, 'ingest.err'), `${'2026-12-01T00:00:00.000Z source-fault workers 1\n'.repeat(1500)}`, { mode: 0o600 });
  putRecord(w3, 'ACME-1', { state: 'live' });
  putEntry(w3, { lo: min(5), prs: [prLine(7, 'acme-1-x')] });
  const keepSnap = path.join(w3.snap, 'keepme.run');
  const dropSnap = path.join(w3.snap, 'dropme.run');
  const mirrorLeft = path.join(w3.snap, 'mirror.oldrun');
  for (const d of [keepSnap, dropSnap, mirrorLeft]) fs.mkdirSync(d, { mode: 0o700 });
  fs.writeFileSync(path.join(keepSnap, 'f'), 'x');
  lifecycle(w3.db, ev('shadow.roster-confirm', 'state', { generation: 1, scopes: [], reason: 'x' }));
  let seen = null;
  const stub = makeStub(M, w3.db, 1);
  const orig = stub.observation;
  stub.observation = (h) => { seen = { mode: fs.statSync(h.snapDir).mode & 0o777, files: fs.readdirSync(h.snapDir).map((n) => fs.statSync(path.join(h.snapDir, n)).mode & 0o777), keep: fs.existsSync(keepSnap), drop: fs.existsSync(dropSnap), mirror: fs.existsSync(mirrorLeft) }; return orig(h); };
  at(min(6));
  const c = go(w3, { stub });
  assert.equal(seen.mode, 0o700);
  assert.ok(seen.files.every((m) => m === 0o600 || m === 0o700));
  assert.equal(seen.drop, false);
  assert.equal(seen.mirror, false);
  assert.ok(fs.existsSync(path.join(w3.root, 'ingest.err.1')));
  const errText = fs.readFileSync(path.join(w3.root, 'ingest.err'), 'utf8');
  assert.ok(errText.split('\n').filter(Boolean).every((l) => /^\S+ \S+ \S+ \S+$/.test(l)));
  void c;
  const w4 = world();
  fs.symlinkSync(path.join(w4.base, 'nowhere'), path.join(w4.holds, 'slug'));
  fs.mkdirSync(path.join(w4.base, 'nowhere'));
  at(min(1));
  const d = go(w4);
  assert.ok(d.calls.some((x) => x.name === 'pair' && x.scope === 'holds-register' && x.ok === false));
});

test('IG18 mirror reader against real shapes', () => {
  const w = world();
  const writeMirror = (n, cursor, o = {}) => {
    fs.mkdirSync(w.mirror, { recursive: true, mode: 0o700 });
    for (const f of fs.readdirSync(w.mirror)) fs.rmSync(path.join(w.mirror, f), { recursive: true, force: true });
    const keys = [];
    for (let i = 1; i <= n; i++) {
      const k = `ACME-${i}`;
      keys.push(k);
      const labels = o.held?.includes(k) ? ['held', 'x'] : ['x'];
      const file = path.join(w.mirror, `${k}.md`);
      fs.writeFileSync(file, `---\nkey: "${k}"\nstatus: "To Do"\nstatusCategory: "${o.done?.includes(k) ? 'Done' : 'To Do'}"\nlabels: ${JSON.stringify(labels)}\nlinks:\n  blocks: []\n---\n\n# ${k}: s\n`);
      fs.utimesSync(file, new Date(min(0)), new Date(min(0)));
    }
    if (cursor) fs.writeFileSync(path.join(w.mirror, '.cursor.json'), JSON.stringify(cursor));
    return keys;
  };
  const good = { lastSync: isoOf(min(0) + 60000), total: 3, project: 'ACME' };
  const mirrorCalls = (cursor, n, o) => { writeMirror(n, cursor, o); at(min(5)); return go(w).calls; };
  let calls = mirrorCalls(good, 3, { held: ['ACME-2'], done: ['ACME-3'] });
  const m = calls.find((c) => c.name === 'mirror');
  assert.ok(m, 'complete read reaches assess.mirror: ' + JSON.stringify(calls.filter((c) => c.scope && c.scope.startsWith('jira')).map((c) => [c.name, c.ok])));
  assert.deepEqual(m.read.held, ['ACME-2']);
  assert.deepEqual(m.read.done, ['ACME-3']);
  assert.equal(m.read.lastSync, good.lastSync);
  assert.equal(fs.readdirSync(w.snap).length, 0);
  const faultCases = [
    { ...good, project: 'OTHER' }, { lastSync: good.lastSync, total: 3 }, { ...good, total: -1 }, { ...good, total: '3' }, { ...good, lastSync: isoOf(min(5) + 10 * 60000) },
  ];
  for (const c of faultCases) {
    calls = mirrorCalls(c, 3);
    assert.ok(calls.some((x) => x.name === 'pair' && x.scope === 'jira-mirror:ACME' && x.ok === false), JSON.stringify(c));
    assert.ok(!calls.some((x) => x.name === 'mirror'));
  }
  calls = mirrorCalls({ ...good, complete: false }, 3);
  assert.ok(!calls.some((x) => x.name === 'mirror') && !calls.some((x) => x.name === 'pair' && x.scope === 'jira-mirror:ACME'));
  calls = mirrorCalls(good, 2);
  assert.ok(!calls.some((x) => x.name === 'mirror') && !calls.some((x) => x.name === 'pair' && x.scope === 'jira-mirror:ACME'));
  writeMirror(3, good);
  const future = new Date(Date.parse(good.lastSync) + 120000);
  fs.utimesSync(path.join(w.mirror, 'ACME-1.md'), future, future);
  at(min(5));
  calls = go(w).calls;
  assert.ok(!calls.some((x) => x.name === 'mirror'));
  for (const hook of ['delete', 'rewrite']) {
    writeMirror(3, good);
    I.hooks.mirrorMid = () => {
      if (hook === 'delete') fs.rmSync(path.join(w.mirror, 'ACME-2.md'));
      else fs.writeFileSync(path.join(w.mirror, '.cursor.json'), JSON.stringify({ ...good, lastSync: isoOf(min(0) + 70000) }));
    };
    at(min(5));
    calls = go(w).calls;
    I.hooks.mirrorMid = () => {};
    assert.ok(!calls.some((x) => x.name === 'mirror'), hook);
  }
  writeMirror(3, good);
  fs.writeFileSync(path.join(w.mirror, 'ACME-2.md'), 'no front matter');
  fs.utimesSync(path.join(w.mirror, 'ACME-2.md'), new Date(min(0)), new Date(min(0)));
  at(min(5));
  calls = go(w).calls;
  assert.ok(calls.some((x) => x.name === 'pair' && x.scope === 'jira-mirror:ACME' && x.ok === false));
  writeMirror(3, null);
  fs.symlinkSync(path.join(w.base, 'c.json'), path.join(w.mirror, '.cursor.json'));
  at(min(5));
  calls = go(w).calls;
  assert.ok(calls.some((x) => x.name === 'pair' && x.scope === 'jira-mirror:ACME' && x.ok === false));
  fs.rmSync(path.join(w.mirror, '.cursor.json'));
  spawnSync('mkfifo', [path.join(w.mirror, '.cursor.json')]);
  at(min(5));
  calls = go(w).calls;
  assert.ok(calls.some((x) => x.name === 'pair' && x.scope === 'jira-mirror:ACME' && x.ok === false));
});

test('IG19 fencing by lifecycle ops: a rebase or cache-reset between read and commit stops the run', async () => {
  const w = world();
  fs.writeFileSync(w.statusLog, `${holdRow('ACME-1')}\n`);
  at(min(1));
  const p = childRun(w, { HIMMEL_STATE_TEST_PAUSE: 'after-read', HIMMEL_STATE_NOW: process.env.HIMMEL_STATE_NOW, HIMMEL_STATE_MONO: process.env.HIMMEL_STATE_MONO });
  const pd = done(p);
  await waitFor(() => count(w.db, "SELECT count(*) c FROM cache_meta WHERE key='lease'") === 1);
  await sleep(600);
  w.use();
  fs.writeFileSync(w.statusLog, `${holdRow('ACME-1')}\n${holdRow('ACME-2')}\n`);
  I.rebaseStatusLog(w.db, 'swap');
  const imported = count(w.db, "SELECT count(*) c FROM events WHERE kind='ticket.held'");
  release(w, 'after-read');
  const res = await pd;
  assert.equal(lastJson(res.out).out.outcome, 'stopped', res.err);
  assert.equal(count(w.db, "SELECT count(*) c FROM events WHERE kind='ticket.held'"), imported);
  assert.equal(one(w.db, "SELECT offset FROM cursor WHERE source='status-log'").offset, fs.readFileSync(w.statusLog).length);

  const w2 = world();
  putRecord(w2, 'ACME-1', { state: 'live' });
  at(min(1));
  const p2 = childRun(w2, { HIMMEL_STATE_TEST_PAUSE: 'after-read', HIMMEL_STATE_NOW: process.env.HIMMEL_STATE_NOW, HIMMEL_STATE_MONO: process.env.HIMMEL_STATE_MONO });
  const pd2 = done(p2);
  await waitFor(() => count(w2.db, "SELECT count(*) c FROM cache_meta WHERE key='lease'") === 1);
  await sleep(600);
  w2.use();
  M.transact(w2.db, (tx) => tx.append(ev('state.cache-reset', 'state', {})), { lifecycle: true });
  release(w2, 'after-read');
  const r2 = await pd2;
  assert.equal(lastJson(r2.out).out.outcome, 'stopped', r2.err);
  assert.equal(count(w2.db, 'SELECT count(*) c FROM assessment'), 0);
  assert.equal(count(w2.db, "SELECT count(*) c FROM events WHERE kind='ticket.record'"), 0);

  const w3 = world();
  putEntry(w3, { lo: min(5), prs: [prLine(7, 'acme-1-x')] });
  at(min(6));
  go(w3);
  const stuck = putEntry(w3, { lo: min(7), prs: [prLine(7, 'acme-1-x')], obs: undefined });
  M.transact(w3.db, (tx) => tx.cache("INSERT INTO ingest_obs(obs,scope,run,lo,phase,ok,complete,rows,ms) VALUES (?,?,?,?,?,1,1,0,0)", [stuck.obs, 'prs:o/n', 'x', T0, 'applied']), { lifecycle: true });
  at(min(8));
  const { calls } = go(w3);
  assert.ok(!calls.some((c) => c.name === 'observation' && c.h.obs === stuck.obs));
});

test('IG20 requested-doc identity and witness selection', () => {
  assert.equal(I.docScope('/a/b/../doc.md'), 'queue:/a/doc.md');
  assert.equal(I.docScope(''), null);
  const w = world();
  const pr = [prLine(7, 'acme-1-x')];
  putEntry(w, { lo: min(1), prs: pr, doc: '/a/doc.md' });
  at(min(2));
  go(w);
  assert.deepEqual(rows(w.db, 'SELECT name FROM queue_holds'), []);
  const seed = (extra, mono) => putEntry(w, { lo: min(10), hi: min(10) + 1200, prs: pr, doc: '/a/b/../doc.md', docRead: 'error', extra, mono: { mono0: 1000, mono1: 1200, mono2: 1500, ...mono } });
  seed({}, {});
  at(min(20));
  process.env.HIMMEL_STATE_MONO = 'b0:5000';
  let r = go(w);
  const pairs = r.calls.filter((c) => c.name === 'pair');
  const q = pairs.find((c) => c.scope === 'queue:/a/doc.md');
  assert.equal(q.ok, false);
  assert.deepEqual(q.w, { boot: 'b0', mono: 1500 });
  assert.deepEqual(pairs.find((c) => c.scope === 'prs:o/n').w, { boot: 'b0', mono: 1000 });
  assert.equal(count(w.db, "SELECT count(*) c FROM assessment WHERE scope='prs:o/n' AND ok=1"), 1);
  for (const variant of [undefined, 'x']) {
    putEntry(w, { lo: min(30), hi: min(30) + 1200, prs: pr, doc: '/a/doc.md', docRead: 'error', mono: { mono0: 1000, mono1: 1200, mono2: variant } });
    at(min(40));
    process.env.HIMMEL_STATE_MONO = 'b0:5000';
    r = go(w);
    assert.deepEqual(r.calls.find((c) => c.name === 'pair' && c.scope === 'queue:/a/doc.md').w, { boot: 'b0', mono: 5000 }, String(variant));
  }
  putEntry(w, { lo: min(50), hi: min(50) + 1200, prs: pr, doc: '/a/doc.md', docRead: 'absent', readOk: 0, mono: { mono0: 1000, mono1: 1200, mono2: 1500 } });
  at(min(60));
  process.env.HIMMEL_STATE_MONO = 'b0:5000';
  r = go(w);
  assert.deepEqual(r.calls.find((c) => c.name === 'pair' && c.scope === 'prs:o/n').w, { boot: 'b0', mono: 1200 });
  assert.equal(r.calls.find((c) => c.name === 'pair' && c.scope === 'queue:/a/doc.md').ok, false);
  putEntry(w, { lo: min(70), hi: min(70) + 1200, prs: pr, doc: '/a/doc.md', readOk: 0, docRead: 'absent', mono: { mono0: 1000, mono1: undefined, mono2: 1500 } });
  at(min(80));
  process.env.HIMMEL_STATE_MONO = 'b0:5000';
  r = go(w);
  assert.deepEqual(r.calls.find((c) => c.name === 'pair' && c.scope === 'prs:o/n').w, { boot: 'b0', mono: 5000 });
  putEntry(w, { lo: min(90), prs: pr, docRead: 'none' });
  at(min(95));
  r = go(w);
  assert.ok(!r.calls.some((c) => c.name === 'pair' && c.scope.startsWith('queue:')));
  assert.ok(r.calls.some((c) => c.name === 'pair' && c.scope === 'prs:o/n' && c.ok === true));
  assert.equal(one(w.db, "SELECT 1 x FROM queue_docs WHERE doc='/a/doc.md'").x, 1);
});

test('IG21 disposition cleanup, ingest_obs retention and skip retention', async () => {
  const w = world();
  const e = putEntry(w, { lo: min(5), prs: [prLine(7, 'acme-1-x')] });
  at(min(6));
  const dead = await done(child(w, RUN_SCRIPT, { G: '1', HIMMEL_STATE_TEST_FAULT: 'after-commit', HIMMEL_STATE_NOW: process.env.HIMMEL_STATE_NOW, HIMMEL_STATE_MONO: process.env.HIMMEL_STATE_MONO }));
  assert.equal(dead.sig, 'SIGKILL');
  w.use();
  const faultsLeft = fs.existsSync(e.dir);
  assert.equal(faultsLeft, true);
  const tail = new Set();
  for (let i = 0; i < 6 && fs.existsSync(e.dir); i++) {
    at(min(7 + i));
    const r = go(w);
    tail.add(r.calls.filter((c) => c.name === 'observation').length);
  }
  assert.equal(fs.existsSync(e.dir), false);

  const w2 = world();
  const old = new Date(Date.parse(isoOf(min(0))) - 40 * 86400000).toISOString();
  M.acquireLease(w2.db, 'seed');
  const entryKept = putEntry(w2, { lo: min(1), prs: [prLine(7, 'acme-1-x')] });
  M.transact(w2.db, (tx) => {
    for (const [obs, dir] of [['1-aaa-1-1', null], [entryKept.obs, entryKept.dir]]) {
      void dir;
      tx.cache("INSERT INTO ingest_obs(obs,scope,run,lo,phase,ok,complete,rows,ms) VALUES (?,?,?,?,'assessed',1,1,0,0)", [obs, 'prs:o/n', 'seed', old]);
    }
  }, { fence: { generation: 1, run: 'seed' } });
  at(min(1));
  go(w2);
  assert.equal(count(w2.db, "SELECT count(*) c FROM ingest_obs WHERE obs='1-aaa-1-1'"), 0);
  fs.rmSync(entryKept.dir, { recursive: true, force: true });
  M.acquireLease(w2.db, 'seed2');
  at(min(2));
  go(w2);
  assert.equal(count(w2.db, 'SELECT count(*) c FROM ingest_obs WHERE obs=?', [entryKept.obs]), 0);

  const w3 = world();
  const t31 = isoOf(min(0) - 31 * 86400000), t1 = isoOf(min(0) - 86400000);
  const tok = (c) => c.repeat(32);
  M.acquireLease(w3.db, 'R1');
  M.transact(w3.db, (tx) => {
    tx.cache("UPDATE ingest_runs SET started=? WHERE run='R1'", [t31]);
    tx.cache('INSERT INTO skip_seen(id,run,at) VALUES (?,?,?)', [tok('1'), 'R1', t31]);
    tx.cache('INSERT INTO skip_seen(id,run,at) VALUES (?,?,?)', [tok('2'), 'R1', t31]);
    tx.cache("INSERT INTO ingest_runs(run,started,kind,skips) VALUES ('R2',?,'incremental',1)", [t1]);
    tx.cache('INSERT INTO skip_seen(id,run,at) VALUES (?,?,?)', [tok('3'), 'R2', t1]);
  }, { fence: { generation: 1, run: 'R1' } });
  fs.writeFileSync(path.join(w3.spool, 'skip.0'), `${tok('1')}\n`);
  fs.writeFileSync(path.join(w3.spool, 'skip.1'), `${tok('3')}\n`);
  fs.writeFileSync(path.join(w3.spool, 'skip.2'), '');
  at(min(5));
  const rr = go(w3);
  assert.equal(rr.out.skips, 1);
  assert.equal(count(w3.db, "SELECT count(*) c FROM ingest_runs WHERE run='R1'"), 0);
  assert.equal(count(w3.db, "SELECT count(*) c FROM skip_seen WHERE run='R1'"), 0);
  assert.equal(one(w3.db, "SELECT skips FROM ingest_runs WHERE run='R2'").skips, 1);
  assert.equal(count(w3.db, 'SELECT count(*) c FROM skip_seen WHERE id=?', [tok('3')]), 1);
  assert.equal(count(w3.db, 'SELECT count(*) c FROM skip_seen WHERE run=?', [rr.out.run]), 1);
  assert.equal(rows(w3.db, 'PRAGMA foreign_key_check').length, 0);
  assert.deepEqual(fs.readdirSync(w3.spool).filter((n) => n.startsWith('skip')), []);

  const w4 = world();
  M.acquireLease(w4.db, 'R1');
  M.transact(w4.db, (tx) => {
    tx.cache("UPDATE ingest_runs SET started=? WHERE run='R1'", [t31]);
    tx.cache('INSERT INTO skip_seen(id,run,at) VALUES (?,?,?)', [tok('1'), 'R1', t31]);
  }, { fence: { generation: 1, run: 'R1' } });
  fs.writeFileSync(path.join(w4.spool, 'skip.0'), '');
  at(min(5));
  const pk = child(w4, RUN_SCRIPT, { G: '1', HIMMEL_STATE_TEST_PAUSE: 'after-marker-commit', HIMMEL_STATE_NOW: process.env.HIMMEL_STATE_NOW, HIMMEL_STATE_MONO: process.env.HIMMEL_STATE_MONO });
  const pkd = done(pk);
  await waitFor(() => count(w4.db, 'SELECT count(*) c FROM skip_seen') === 2);
  fs.writeFileSync(path.join(w4.spool, 'skip.1'), `${tok('1')}\n`);
  release(w4, 'after-marker-commit');
  await pkd;
  w4.use();
  assert.equal(count(w4.db, "SELECT count(*) c FROM ingest_runs WHERE run='R1'"), 1);
  at(min(6));
  const kr = go(w4);
  assert.equal(kr.out.skips, 0);
  assert.equal(count(w4.db, "SELECT count(*) c FROM ingest_runs WHERE run='R1'"), 0);

  const w5 = world();
  M.acquireLease(w5.db, 'R1');
  M.transact(w5.db, (tx) => {
    tx.cache('INSERT INTO skip_seen(id,run,at) VALUES (?,?,?)', [tok('3'), 'R1', t1]);
  }, { fence: { generation: 1, run: 'R1' } });
  M.transact(w5.db, (tx) => tx.append(ev('state.cache-reset', 'state', {})), { lifecycle: true });
  assert.equal(count(w5.db, 'SELECT count(*) c FROM skip_seen'), 0);
  M.transact(w5.db, (tx) => tx.cache("INSERT INTO cache_meta(key,value) VALUES ('epoch',?)", [isoOf(min(-30))]), { lifecycle: true });
  fs.writeFileSync(path.join(w5.spool, 'skip.0'), `${tok('3')}\n`);
  at(min(5));
  const ra = go(w5);
  assert.equal(ra.out.skips, 1);
  assert.equal(count(w5.db, 'SELECT count(*) c FROM skip_seen'), 1);
});

test('IG22 revoked runs and files: a revoked run builds nothing and keeps named snapshots; the next run publishes once', async () => {
  const w = world();
  const keep = path.join(w.snap, 'named.run');
  const drop = path.join(w.snap, 'unnamed.run');
  fs.mkdirSync(keep, { mode: 0o700 });
  fs.mkdirSync(drop, { mode: 0o700 });
  fs.writeFileSync(path.join(keep, 'f'), 'x');
  M.acquireLease(w.db, 'seed');
  M.transact(w.db, (tx) => tx.cache("INSERT INTO pending_assess(obs,doc,generation,lo,db_unowned,snap,snap_sha,created) VALUES ('1-zz-1-1','/z',1,1,'[]',?,'bad',?)", [keep, T0]), { fence: { generation: 1, run: 'seed' } });
  const e = putEntry(w, { lo: min(5), prs: [prLine(7, 'acme-1-x')] });
  M.releaseLease(w.db, 'seed');
  at(min(10));
  const first = childRun(w, { HIMMEL_STATE_TEST_PAUSE: 'after-lease', HIMMEL_STATE_NOW: process.env.HIMMEL_STATE_NOW, HIMMEL_STATE_MONO: process.env.HIMMEL_STATE_MONO });
  const fd = done(first);
  await waitFor(() => count(w.db, "SELECT count(*) c FROM cache_meta WHERE key='lease'") === 1);
  w.use();
  M.transact(w.db, (tx) => tx.append(ev('shadow.roster-confirm', 'state', { generation: 1, scopes: [], reason: 'x' })), { lifecycle: true });
  const busy = await done(childRun(w, { HIMMEL_STATE_NOW: process.env.HIMMEL_STATE_NOW, HIMMEL_STATE_MONO: process.env.HIMMEL_STATE_MONO }));
  assert.equal(lastJson(busy.out).out.busy, true);
  assert.deepEqual(fs.readdirSync(w.snap).sort(), ['named.run', 'unnamed.run']);
  release(w, 'after-lease');
  const res = await fd;
  assert.equal(lastJson(res.out).out.outcome, 'stopped', res.err);
  assert.equal(fs.existsSync(keep), true);
  assert.equal(fs.existsSync(drop), false);
  assert.equal(fs.existsSync(e.dir), true);

  const w2 = world();
  const e2 = putEntry(w2, { lo: min(5), prs: [prLine(7, 'acme-1-x')] });
  fs.writeFileSync(path.join(w2.spool, 'overflow'), '');
  at(min(10));
  const pa = childRun(w2, { HIMMEL_STATE_TEST_PAUSE: 'between-txn', HIMMEL_STATE_NOW: process.env.HIMMEL_STATE_NOW, HIMMEL_STATE_MONO: process.env.HIMMEL_STATE_MONO });
  const pad = done(pa);
  await waitFor(() => count(w2.db, 'SELECT count(*) c FROM pending_assess') === 1);
  w2.use();
  const pend = one(w2.db, 'SELECT * FROM pending_assess');
  M.transact(w2.db, (tx) => tx.append(ev('shadow.roster-confirm', 'state', { generation: 1, scopes: [], reason: 'x' })), { lifecycle: true });
  release(w2, 'between-txn');
  const ra = await pad;
  assert.equal(lastJson(ra.out).out.outcome, 'stopped', ra.err);
  assert.equal(fs.existsSync(pend.snap), true);
  assert.equal(fs.existsSync(e2.dir), true);
  at(min(11));
  const rb = go(w2);
  assert.equal(rb.calls.filter((c) => c.name === 'observation').length, 1);
  assert.equal(rb.calls.find((c) => c.name === 'observation').h.recovered, true);
  assert.equal(fs.existsSync(pend.snap), false);
  assert.equal(fs.existsSync(e2.dir), false);
  assert.equal(count(w2.db, 'SELECT count(*) c FROM pending_assess'), 0);
  assert.equal(kinds(w2.db, 'ingest.dropped').filter((e) => e.source_key.startsWith('overflow:')).length, 1);
  at(min(12));
  const rc = go(w2);
  assert.equal(rc.calls.filter((c) => c.name === 'observation').length, 0);
});
