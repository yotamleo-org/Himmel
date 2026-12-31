import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawn, spawnSync } from 'node:child_process';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { DatabaseSync } from 'node:sqlite';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const STATE = path.resolve(HERE, '..');
const DB_URL = pathToFileURL(path.join(STATE, 'db.mjs')).href;
const RED_URL = pathToFileURL(path.join(STATE, 'reducers.mjs')).href;
const SCHEMA_DIR = path.join(STATE, 'schema');

const lazy = (url) => import(url).catch((e) => new Proxy({}, { get: (_, k) => { if (k === 'then') return undefined; throw e; } }));
const M = await lazy(DB_URL);
const R = await lazy(RED_URL);

const REAL_HOME = os.userInfo().homedir;
const TMP_BASE = path.join(REAL_HOME, 'himmel_tmp');
fs.mkdirSync(TMP_BASE, { recursive: true, mode: 0o700 });
const SCRATCH = fs.mkdtempSync(path.join(TMP_BASE, 'state-core.'));
fs.chmodSync(SCRATCH, 0o700);
const FAKE_HOME = path.join(SCRATCH, 'home');
fs.mkdirSync(FAKE_HOME, { mode: 0o700 });
process.env.HOME = FAKE_HOME;
process.env.HIMMEL_TMP_ROOT = SCRATCH;
for (const k of ['HIMMEL_STATE_NOW', 'HIMMEL_STATE_MONO', 'HIMMEL_STATE_TEST_PAUSE', 'HIMMEL_STATE_TEST_FAULT', 'HIMMEL_STATE_TEST_BUDGET', 'HIMMEL_STATE_DB_DIR', 'TICKET_STATUS_STATE_DIR', 'HIMMEL_JIRA_MIRROR']) delete process.env[k];
process.on('exit', () => fs.rmSync(SCRATCH, { recursive: true, force: true }));

let seq = 0;
const T0 = '2026-12-01T10:00:00.000Z';
const ev = (kind, subject, body, extra = {}) => ({ ts: '2026-12-01T10:00:00.000Z', kind, subject, actor: 't', actor_role: 'ingest', trust: 'claim', source: 'test', pid: 1, host: 'h', body, ...extra });
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const sleepSync = (ms) => Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, ms);

function newRoot() {
  const root = path.join(SCRATCH, `r${++seq}`);
  fs.mkdirSync(root, { mode: 0o700 });
  process.env.HOME = FAKE_HOME;
  process.env.HIMMEL_STATE_DB_DIR = root;
  M.hooks.home = () => FAKE_HOME;
  return { root, dbPath: path.join(root, 'himmel-state.db') };
}
function opened() {
  const r = newRoot();
  const db = M.openWriter(r.dbPath, { create: true });
  M.migrate(db);
  return { ...r, db };
}
function lifecycle(db, ...events) { return M.transact(db, (tx) => { for (const e of events) tx.append(e); }, { lifecycle: true }); }
function enable(db, scopes = [], generation = 1, run = 'run-1') {
  lifecycle(db, ev('state.enable', 'state', { generation, scopes }));
  M.acquireLease(db, run);
  return { generation, run };
}
const count = (db, sql, p = []) => db.prepare(sql).get(...p).c;
const rows = (db, sql, p = []) => db.prepare(sql).all(...p).map((r) => ({ ...r }));
const meta = (db, k) => db.prepare('SELECT value FROM meta WHERE key=?').get(k)?.value;
const codeOf = (c) => (e) => { assert.equal(e.code, c, `${e.code}: ${e.message}`); return true; };

const CHILD_PRE = `import * as M from ${JSON.stringify(DB_URL)};\nconst ev = ${ev.toString()};\nconst P = process.env.P;\n`;
function child(script, env = {}) {
  return spawn(process.execPath, ['--input-type=module', '-e', CHILD_PRE + script], { env: { ...process.env, ...env }, stdio: ['pipe', 'pipe', 'pipe'] });
}
function done(proc) {
  return new Promise((res) => {
    let out = '', err = '';
    proc.stdout.on('data', (d) => { out += d; });
    proc.stderr.on('data', (d) => { err += d; });
    proc.on('close', (code, sig) => res({ code, sig, out, err }));
  });
}
const run = (script, env) => done(child(script, env));
async function waitLocked(dbPath, ms = 20000) {
  const probe = new DatabaseSync(dbPath);
  probe.exec('PRAGMA busy_timeout=20');
  const t = Date.now();
  while (Date.now() - t < ms) {
    try { probe.exec('BEGIN IMMEDIATE'); probe.exec('ROLLBACK'); await sleep(20); } catch { probe.close(); return; }
  }
  throw new Error('writer never took the lock');
}
function release(root, point) {
  fs.mkdirSync(path.join(root, 'test-release'), { recursive: true, mode: 0o700 });
  fs.writeFileSync(path.join(root, 'test-release', point), '');
}

const TABLES = ['meta', 'event_kinds', 'events', 'tickets', 'ticket_holds', 'holds', 'prs', 'queue_docs', 'queue_holds', 'roster', 'shadow_open', 'open_gaps', 'shadow_subjects', 'merges', 'slices', 'config_files', 'tracks', 'directives', 'merge_queue', 'chief_leases', 'cache_meta', 'ingest_runs', 'ingest_obs', 'scope_obs', 'skip_seen', 'pending_assess', 'cursor', 'assessment', 'pr_seen', 'rows', 'verdicts'];
const VIEWS = ['v_dispatch_blocked', 'v_hold_review_due', 'v_partial_merges', 'v_pr_owner', 'v_unowned_open_prs'];
const INDEXES = ['events_kind', 'events_subject', 'ingest_obs_scope', 'merges_ticket', 'prs_open', 'rows_state', 'slices_state', 'ticket_holds_open', 'verdicts_head', 'verdicts_pr'];
const KINDS = ['state.enable', 'state.disable', 'state.migrate', 'state.cache-reset', 'ticket.record', 'ticket.proof_meta.set', 'pr.go_step', 'ticket.held', 'ticket.hold-released', 'pr.seen', 'pr.gone', 'hold.row', 'hold.gone', 'queue.doc', 'queue.held', 'queue.unheld', 'ingest.cursor-generation', 'ingest.discontinuity', 'ingest.rebase', 'ingest.dropped', 'shadow.scope-add', 'shadow.scope-retire', 'shadow.roster-confirm', 'shadow.pending', 'shadow.diff', 'shadow.clear', 'shadow.explain', 'shadow.gap-open', 'shadow.gap-close', 'shadow.clock-start', 'row.open', 'row.claim', 'row.set', 'row.close', 'merge.recorded', 'slice.added'];
const prRow = (repo, number, branch, extra = {}) => ({ repo, number, branch, author: 'human', is_draft: 0, is_fork: 0, created_at: '2026-12-01T00:00:00Z', ...extra });

test('SC1 migrate creates every table, view, index and kind once', () => {
  const { db } = opened();
  const names = (type) => db.prepare("SELECT name FROM sqlite_master WHERE type=? AND name NOT LIKE 'sqlite_%'").all(type).map((r) => r.name).sort();
  assert.deepEqual(names('table'), [...TABLES].sort());
  assert.deepEqual(names('view'), VIEWS);
  assert.deepEqual(names('index'), INDEXES);
  assert.deepEqual(names('trigger'), ['events_no_delete', 'events_no_update']);
  assert.equal(meta(db, 'schema_version'), '4');
  assert.equal(meta(db, 'writer_min_version'), '1');
  assert.deepEqual(rows(db, 'SELECT kind FROM event_kinds ORDER BY kind').map((r) => r.kind), [...KINDS].sort());
  assert.equal(count(db, "SELECT count(*) c FROM events WHERE kind='state.migrate'"), 4);
  const before = count(db, 'SELECT count(*) c FROM events');
  M.migrate(db);
  assert.equal(count(db, 'SELECT count(*) c FROM events'), before);
});

test('SC2 writer and reader pragmas', () => {
  const { db, dbPath } = opened();
  const pragma = (d, p) => Object.values(d.prepare(`PRAGMA ${p}`).get())[0];
  assert.equal(pragma(db, 'journal_mode'), 'wal');
  assert.equal(pragma(db, 'synchronous'), 2);
  assert.equal(pragma(db, 'foreign_keys'), 1);
  assert.equal(pragma(db, 'busy_timeout'), 10000);
  const rd = M.openReader(dbPath);
  assert.equal(pragma(rd, 'busy_timeout'), 2000);
  assert.throws(() => rd.exec('PRAGMA user_version = 7'));
  rd.close();
});

test('SC3 tx.append, tx.scoped, rollback and cache-only', () => {
  const { db } = opened();
  const fence = enable(db);
  M.transact(db, (tx) => {
    tx.append(ev('ticket.record', 'PROJ-1', { key: 'PROJ-1', state: 'live', record_present: 1 }));
    assert.equal(tx.get('SELECT state FROM tickets WHERE key=?', ['PROJ-1']).state, 'live');
    const seen = tx.scoped((t) => {
      t.append(ev('pr.seen', 'o/n#5', prRow('o/n', 5, 'proj-1-x')));
      t.cache('INSERT INTO pr_seen(repo,number,last_seen) VALUES (?,?,?)', ['o/n', 5, T0]);
      return t.all('SELECT repo, number FROM v_pr_owner').map((r) => ({ ...r }));
    });
    assert.deepEqual(seen, [{ repo: 'o/n', number: 5 }]);
  }, { fence });
  assert.equal(count(db, "SELECT count(*) c FROM events WHERE kind='pr.seen'"), 0);
  assert.equal(count(db, 'SELECT count(*) c FROM prs'), 0);
  assert.equal(count(db, 'SELECT count(*) c FROM pr_seen'), 0);
  assert.equal(count(db, "SELECT count(*) c FROM events WHERE kind='ticket.record'"), 1);
  const evCount = count(db, 'SELECT count(*) c FROM events');
  assert.throws(() => M.transact(db, (tx) => {
    tx.append(ev('ticket.record', 'PROJ-2', { key: 'PROJ-2', state: 'live', record_present: 1 }));
    tx.cache('INSERT INTO pr_seen(repo,number,last_seen) VALUES (?,?,?)', ['o/n', 6, T0]);
    throw new Error('boom');
  }, { fence }), /boom/);
  assert.equal(count(db, 'SELECT count(*) c FROM events'), evCount);
  assert.equal(count(db, "SELECT count(*) c FROM tickets WHERE key='PROJ-2'"), 0);
  assert.equal(count(db, 'SELECT count(*) c FROM pr_seen'), 0);
  assert.throws(() => M.transact(db, (tx) => tx.cache("INSERT INTO tickets(key,state,record_present,event_id) VALUES ('X','live',1,1)"), { fence }), codeOf('cache-only'));
  assert.throws(() => M.transact(db, (tx) => tx.get("WITH x AS (SELECT 1) INSERT INTO meta(key,value) VALUES ('k','v')"), { fence }));
  assert.equal(meta(db, 'k'), undefined);
  assert.throws(() => M.transact(db, (tx) => tx.get('COMMIT'), { fence }), codeOf('bad-call'));
  assert.throws(() => M.transact(db, (tx) => tx.append(ev('ticket.record', 'PROJ-6', { key: 'PROJ-6', state: 'live', record_present: 1 }, { source_key: 7 })), { fence }), codeOf('bad-body'));
  assert.throws(() => M.transact(db, (tx) => {
    tx.append(ev('ticket.record', 'PROJ-3', { key: 'PROJ-3', state: 'live', record_present: 1 }));
    try { tx.append(ev('queue.held', 'nodoc', { doc: 'nodoc', name: 'n' })); } catch (e) { assert.equal(e.code, 'bad-body'); }
  }, { fence }));
  assert.equal(count(db, "SELECT count(*) c FROM tickets WHERE key='PROJ-3'"), 0);
  let held;
  M.transact(db, (tx) => { held = tx; }, { fence });
  assert.throws(() => held.append(ev('ticket.record', 'PROJ-4', { key: 'PROJ-4', state: 'live', record_present: 1 })));
  assert.throws(() => M.transact(db, (tx) => tx.append(ev('ticket.record', 'PROJ-5', { key: 'PROJ-5', state: 'live', record_present: 1 }, { pid: '7' })), { fence }), codeOf('bad-body'));
});

test('SC4 events are append-only', () => {
  const { db } = opened();
  assert.throws(() => db.exec("UPDATE events SET actor='x'"), /events are append-only/);
  assert.throws(() => db.exec('DELETE FROM events'), /events are append-only/);
  const first = db.prepare('SELECT * FROM events WHERE id=1').get();
  const cols = Object.keys(first);
  assert.throws(() => db.prepare(`INSERT OR REPLACE INTO events(${cols.join(',')}) VALUES (${cols.map(() => '?').join(',')})`).run(...cols.map((c) => first[c])), /events are append-only/);
});

test('SC5 verifyChain names the first bad row', () => {
  const { db } = opened();
  const fence = enable(db);
  M.write(db, Array.from({ length: 8 }, (_, i) => ev('ticket.record', `PROJ-${i}`, { key: `PROJ-${i}`, state: 'live', record_present: 1 })), { fence });
  assert.equal(count(db, 'SELECT count(*) c FROM events'), 13);
  const clean = M.verifyChain(db);
  assert.equal(clean.ok, true);
  assert.equal(clean.firstBad, null);
  db.exec('DROP TRIGGER events_no_update');
  const body = db.prepare('SELECT body FROM events WHERE id=5').get().body;
  db.prepare('UPDATE events SET body=? WHERE id=5').run('{"key":"EDIT"}');
  assert.deepEqual({ ...M.verifyChain(db) }, { ok: false, firstBad: 5 });
  db.prepare('UPDATE events SET body=? WHERE id=5').run(body);
  assert.equal(M.verifyChain(db).ok, true);
  db.prepare("UPDATE events SET prev='broken' WHERE id=5").run();
  assert.deepEqual({ ...M.verifyChain(db) }, { ok: false, firstBad: 5 });
  db.prepare('UPDATE events SET body=?, prev=? WHERE id=5').run('{"x":1.5}', db.prepare('SELECT hash FROM events WHERE id=4').get().hash);
  assert.deepEqual({ ...M.verifyChain(db) }, { ok: false, firstBad: 5 });
});

test('SC6 two processes take turns on the lease: ids contiguous, chain verifies', async () => {
  const { db, dbPath } = opened();
  enable(db);
  const script = (tag) => `
    const db = M.openWriter(P);
    const written = db.prepare("SELECT count(*) c FROM events WHERE kind='ticket.record'");
    let ok = 0, i = 0;
    while (ok < 200) {
      const run = '${tag}-' + (i++);
      M.acquireLease(db, run);
      const r = M.write(db, [ev('ticket.record', 'PROJ-${tag}' + ok, { key: 'PROJ-${tag}' + ok, state: 'live', record_present: 1 })], { fence: { generation: 1, run } });
      if (r.skipped) continue;
      ok++;
      while (written.get().c < 2 * ok) Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 1);
    }
    console.log('done');`;
  const kids = ['A', 'B'].map((tag) => child(script(tag), { P: dbPath }));
  const [a, b] = await Promise.all(kids.map((kid) => done(kid).then((r) => { if (r.code !== 0) kids.forEach((k) => k.kill()); return r; })));
  assert.match(a.out, /done/, a.err || b.err);
  assert.match(b.out, /done/, b.err || a.err);
  assert.equal(count(db, "SELECT count(*) c FROM events WHERE kind='ticket.record'"), 400);
  assert.equal(count(db, 'SELECT max(id)-min(id)+1-count(*) c FROM events'), 0);
  assert.equal(M.verifyChain(db).ok, true);
});

test('SC7 unknown kind is refused and leaves nothing', () => {
  const { db } = opened();
  const fence = enable(db);
  const before = count(db, 'SELECT count(*) c FROM events');
  assert.throws(() => M.write(db, [ev('no.such-kind', 'x', {})], { fence }), codeOf('unknown-kind'));
  assert.throws(() => M.write(db, [ev('ticket.record', 'x', { key: 'x', state: 'live', record_present: 1, extra: 1 })], { fence }), codeOf('bad-body'));
  assert.equal(count(db, 'SELECT count(*) c FROM events'), before);
});

const OWNED = ['event_kinds', 'events', 'merges', 'slices', 'tickets', 'ticket_holds', 'holds', 'prs', 'queue_docs', 'queue_holds', 'roster', 'shadow_open', 'open_gaps', 'shadow_subjects', 'rows', 'config_files'];
const dump = (db, t) => db.prepare(`SELECT * FROM ${t} ORDER BY 1,2,3`).all().map((r) => JSON.stringify(r));
function buildAllKinds(db) {
  const at = (h, m = 0) => `2026-12-01T${String(h).padStart(2, '0')}:${String(m).padStart(2, '0')}:00.000Z`;
  const scopes = [{ scope: 'status-log', class: 'd' }, { scope: 'workers', class: 'b' }, { scope: 'holds-register', class: 'g' }, { scope: 'jira-mirror:HIMMEL', class: 'c' }];
  lifecycle(db, ev('state.enable', 'state', { generation: 1, scopes }, { ts: at(8) }));
  M.acquireLease(db, 'run-1');
  const hold = (reason, h, extra = {}) => ev('ticket.held', 'PROJ-1', { ticket: 'PROJ-1', kind: 'operator', reason, owner: 'o', set_at: at(h), review_by: at(23), review_synthetic: 0, ...extra }, { ts: at(h) });
  M.transact(db, (tx) => {
    for (const e of [
      ev('ticket.record', 'PROJ-1', { key: 'PROJ-1', state: 'live', leg: 'L', doc: '/d', record_present: 1 }, { ts: at(9) }),
      ev('ticket.proof_meta.set', 'PROJ-1', { needs_model_call: true }),
      ev('pr.go_step', 'PROJ-1', { number: 7, head_sha: 'a'.repeat(40), step: 'ready' }),
      ev('version.count', 'v1.0.0', { version: 'v1.0.0', at: T0, came_in: 3, done: 1, open: 2 }),
      hold('r1', 10), hold('r2', 9), ev('ticket.hold-released', 'PROJ-1', { ticket: 'PROJ-1' }, { ts: at(11) }),
      { ...hold('r3', 12), subject: 'PROJ-2', body: { ticket: 'PROJ-2', kind: 'gate', reason: 'r3', owner: 'o', set_at: at(12), review_by: at(23), review_synthetic: 1, on: 'PROJ-1', thread: 't', until_date: '2026-12-02' } },
      ev('pr.seen', 'o/n#7', prRow('o/n', 7, 'proj-1-x', { head: 'a'.repeat(40) }), { ts: at(9, 5) }),
      ev('pr.seen', 'o/n#8', prRow('o/n', 8, 'proj-2-y'), { ts: at(9, 6) }),
      ev('pr.gone', 'o/n#8', { repo: 'o/n', number: 8 }, { ts: at(9, 7) }),
      ev('hold.row', 's/n1', { slug: 's', name: 'n1', kind: 'row', ticket: 'PROJ-1', label: 'l', doc: '/d', source: 'brief', pr: 'x7' }),
      ev('hold.row', 's/g1', { slug: 's', name: 'g1', kind: 'grant', ticket: 'PROJ-1', granted_at: at(9), grantor: 'g', session: 'sess' }),
      ev('hold.row', 's/b1', { slug: 's', name: 'b1', kind: 'bad', bytes_sha: 'f'.repeat(64) }),
      ev('hold.gone', 's/b1', { slug: 's', name: 'b1' }),
      ev('queue.doc', '/a/doc.md', { doc: '/a/doc.md', repo: 'o/n', state: 'active' }),
      ev('queue.held', '/a/doc.md', { doc: '/a/doc.md', name: '7' }),
      ev('queue.held', '/a/doc.md', { doc: '/a/doc.md', name: 'PROJ-9' }),
      ev('queue.unheld', '/a/doc.md', { doc: '/a/doc.md', name: '7' }),
      ev('ingest.cursor-generation', 'status-log', { status_log_generation: 2 }),
      ev('ingest.discontinuity', 'status-log', { source: 'status-log', reason: 'x' }),
      ev('ingest.rebase', 'status-log', { source: 'status-log', reason: 'r', status_log_generation: 3, matched: 1, ambiguous: 0, history: 'unverified' }),
      ev('shadow.scope-add', 'prs:o/n', { scope: 'prs:o/n', class: 'a' }),
      ev('shadow.scope-add', 'queue:/a/doc.md', { scope: 'queue:/a/doc.md', class: 'a' }),
      ev('shadow.scope-add', 'queue:/gone', { scope: 'queue:/gone', class: 'a' }),
      ev('shadow.gap-open', 'prs:o/n', { scope: 'prs:o/n', why: 'joined', since: at(9), until: at(9, 10), witness: { boot: 'b0', mono: 100 } }, { ts: at(9) }),
      ev('shadow.gap-open', 'prs:o/n', { scope: 'prs:o/n', why: 'failure', since: at(9, 1), until: at(9, 20), witness: { boot: 'b0', mono: 90 } }, { ts: at(9, 20) }),
      ev('shadow.gap-close', 'prs:o/n', { scope: 'prs:o/n' }, { ts: at(10, 30) }),
      ev('shadow.gap-open', 'queue:/a/doc.md', { scope: 'queue:/a/doc.md', why: 'joined', since: at(9) }),
      ev('shadow.gap-open', 'queue:/gone', { scope: 'queue:/gone', why: 'joined', since: at(9) }),
      ev('ingest.dropped', 'drop:x', { scopes: ['prs:o/n', 'queue:/a/doc.md', 'workers'], covers: [at(13), at(13, 5)], reason: 'drop', witness: { boot: 'b0', mono: 3000 } }),
      ev('ingest.dropped', 'overflow:abc', { overflow: true, id: 'abc', covers: [at(14), at(14, 5)], reason: 'overflow', witness: { boot: 'b1', mono: 50 } }, { source_key: 'overflow:abc' }),
      ev('row.open', 'q-1', { id: 'q-1', type: 'question', level: 1, data: { text: 't' } }, { source_key: 'row-q-1-0-open' }),
      ev('shadow.pending', 'PROJ-1', { class: 'c', subject: 'PROJ-1', op: 'open', since: at(9) }),
      ev('shadow.pending', 'PROJ-1', { class: 'c', subject: 'PROJ-1', op: 'open', since: at(15) }),
      ev('shadow.pending', 'PROJ-3', { class: 'c', subject: 'PROJ-3', op: 'open', since: at(9) }),
      ev('shadow.pending', 'PROJ-3', { class: 'c', subject: 'PROJ-3', op: 'done' }),
      ev('shadow.diff', 'a1', { class: 'a', subject: 'pr:o/n#7@/a/doc.md', since: at(9) }),
      ev('shadow.diff', 'a2', { class: 'b', subject: 'PROJ-1', since: at(9) }),
      ev('shadow.diff', 'a3', { class: 'g', subject: 's/n1', since: at(9) }),
      ev('shadow.explain', 'a2', { class: 'b', subject: 'PROJ-1', reason: 'known' }, { ts: at(16) }),
      ev('shadow.clear', 'a3', { class: 'g', subject: 's/n1' }, { ts: at(16, 5) }),
      ev('shadow.scope-retire', 'queue:/gone', { scope: 'queue:/gone', reason: 'r' }, { ts: at(16, 10) }),
    ]) tx.append(e);
  }, { fence: { generation: 1, run: 'run-1' } });
  const changed = () => db.prepare("SELECT event_id FROM rows WHERE id='q-1'").get().event_id;
  for (const [kind, state] of [['row.claim', 'claimed'], ['row.set', 'answered'], ['row.close', 'delivered']]) {
    lifecycle(db, ev(kind, 'q-1', { id: 'q-1', prev: changed(), state }, { ts: at(17) }));
  }
  lifecycle(db, ev('state.disable', 'state', { generation: 1 }, { ts: at(19) }), ev('state.cache-reset', 'state', { reason: 'x' }, { ts: at(19, 5) }));
  lifecycle(db, ev('state.enable', 'state', { generation: 2, scopes: [] }, { ts: at(20) }));
  M.acquireLease(db, 'run-2');
  M.transact(db, (tx) => {
    tx.append(ev('shadow.roster-confirm', 'roster', { generation: 2, scopes: ['prs:o/n'], reason: 'ok' }, { ts: at(21) }));
    tx.append(ev('shadow.clock-start', 'clock', {}, { ts: at(22) }));
    tx.append(ev('slice.added', 'PROJ-1', { ticket: 'PROJ-1', slice: 'S1', spec: 'first' }, { ts: at(22, 1) }));
    tx.append(ev('merge.recorded', 'PROJ-1', { repo: 'o/n', number: 7, ticket: 'PROJ-1', sha: 'a'.repeat(40), contract: 'no', remaining: 'the other half of it', slice: 'S1' }, { ts: at(22, 2) }));
    tx.append(ev('merge.recorded', 'PROJ-2', { repo: 'o/n', number: 9, ticket: 'PROJ-2', sha: 'b'.repeat(40), contract: 'yes' }, { ts: at(22, 3) }));
    const subject = 'file:/c/config.json';
    const file = { path: '/c/config.json', file: 'config.json' };
    tx.append(ev('config.write', subject, { ...file, action: 'write', sha_after: 'b'.repeat(64), backup: '/c/b1' }));
    const drift = tx.append(ev('config.drift', subject, { ...file, reason: 'unrecorded' }));
    tx.append(ev('config.ack', subject, { ...file, drift: drift.id }));
    tx.cache('INSERT INTO pr_seen(repo,number,last_seen) VALUES (?,?,?)', ['o/n', 7, T0]);
    tx.cache("INSERT INTO assessment(class,scope,generation,last_try,ok) VALUES ('a','prs:o/n',2,'t',1)");
  }, { fence: { generation: 2, run: 'run-2' } });
}
test('SC8 all 40 kinds, replay: owned tables and meta byte-equal, caches empty', () => {
  const src = opened();
  buildAllKinds(src.db);
  const kinds = new Set(rows(src.db, 'SELECT DISTINCT kind FROM events').map((r) => r.kind));
  assert.deepEqual([...kinds].sort(), [...KINDS, 'version.count', 'config.write', 'config.drift', 'config.ack'].sort());
  const dstRoot = newRoot();
  const dst = M.openWriter(dstRoot.dbPath, { create: true });
  dst.exec('BEGIN');
  assert.throws(() => M.replay(src.db, dst));
  assert.equal(dst.isTransaction, true);
  dst.exec('ROLLBACK');
  M.replay(src.db, dst);
  for (const t of OWNED) { assert.deepEqual(dump(dst, t), dump(src.db, t), t); }
  assert.equal(count(src.db, 'SELECT count(*) c FROM pr_seen'), 1);
  for (const t of ['ticket_holds', 'holds', 'roster', 'shadow_open', 'open_gaps', 'shadow_subjects', 'queue_holds', 'prs']) assert.ok(dump(src.db, t).length > 0, `${t} is exercised`);
  for (const k of M.META_EVENT_KEYS) assert.equal(meta(dst, k), meta(src.db, k), k);
  for (const k of ['lifecycle_seq', 'roster_confirmed', 'roster_dirty', 'generation', 'enabled', 'clock_start', 'clean_since']) assert.notEqual(meta(src.db, k), undefined, k);
  assert.equal(meta(dst, 'schema_version'), '4');
  for (const t of M.CACHE_TABLES) assert.equal(count(dst, `SELECT count(*) c FROM ${t}`), 0, t);
  assert.equal(M.verifyChain(dst).ok, true);
  const holds = rows(src.db, "SELECT released_event, review_by FROM ticket_holds WHERE ticket='PROJ-1' ORDER BY event_id");
  assert.equal(holds.length, 2);
});

test('SC9 reader reads, refuses writes and keeps its snapshot', () => {
  const { db, dbPath } = opened();
  const fence = enable(db);
  M.write(db, [ev('ticket.record', 'PROJ-1', { key: 'PROJ-1', state: 'live', record_present: 1 })], { fence });
  const rd = M.openReader(dbPath);
  assert.equal(count(rd, 'SELECT count(*) c FROM tickets'), 1);
  assert.throws(() => rd.exec("INSERT INTO meta(key,value) VALUES ('x','y')"));
  rd.exec('BEGIN');
  assert.equal(count(rd, 'SELECT count(*) c FROM tickets'), 1);
  M.write(db, [ev('ticket.record', 'PROJ-2', { key: 'PROJ-2', state: 'live', record_present: 1 })], { fence });
  assert.equal(count(rd, 'SELECT count(*) c FROM tickets'), 1);
  rd.exec('COMMIT');
  assert.equal(count(rd, 'SELECT count(*) c FROM tickets'), 2);
  rd.close();
});

test('SC10 v_unowned_open_prs per doc', () => {
  const { db } = opened();
  const fence = enable(db);
  const A = '/a/doc.md', B = '/b/doc.md', C = '/c/doc.md', D = '/d/doc.md';
  const rec = (key, state, extra = {}) => ev('ticket.record', key, { key, state, record_present: 1, ...extra });
  const evs = [
    ev('queue.doc', A, { doc: A, repo: 'o/n', state: 'active' }), ev('queue.doc', B, { doc: B, repo: 'o/n', state: 'active' }),
    ev('queue.doc', C, { doc: C, repo: 'o/n', state: 'retired' }), ev('queue.doc', D, { doc: D, repo: 'p/m', state: 'active' }),
    rec('PROJ-1', 'wrapped'), rec('PROJ-2', 'none'), rec('PROJ-3', 'live'), rec('PROJ-4', 'idle'), rec('PROJ-5', 'IDLE-HELD'),
    rec('PROJ-6', 'parked'), rec('PROJ-7', 'unknown', { raw_state: '7' }), rec('PROJ-8', 'unknown', { malformed: 1 }),
    ev('ticket.record', 'PROJ-9', { key: 'PROJ-9', state: 'none', record_present: 0 }),
    ev('pr.seen', 'o/n#101', prRow('o/n', 101, 'proj-1-x', { is_draft: 1 })), ev('pr.seen', 'o/n#102', prRow('o/n', 102, 'proj-2-x')),
    ev('pr.seen', 'o/n#103', prRow('o/n', 103, 'proj-10-x')), ev('pr.seen', 'o/n#104', prRow('o/n', 104, 'proj-9-x')),
    ev('pr.seen', 'o/n#105', prRow('o/n', 105, 'proj-1-y', { is_fork: 1 })), ev('pr.seen', 'o/n#106', prRow('o/n', 106, 'proj-1-z', { author: 'app/dependabot' })),
    ev('pr.seen', 'o/n#107', prRow('o/n', 107, 'proj-1-w', { author: 'Dependabot[bot]' })), ev('pr.seen', 'o/n#108', prRow('o/n', 108, 'dependabot/x')),
    ev('pr.seen', 'o/n#109', prRow('o/n', 109, 'Dependabot/x')), ev('pr.seen', 'o/n#110', prRow('o/n', 110, 'proj-3-x')),
    ev('pr.seen', 'o/n#111', prRow('o/n', 111, 'proj-4-x')), ev('pr.seen', 'o/n#112', prRow('o/n', 112, 'proj-5-x')),
    ev('pr.seen', 'o/n#113', prRow('o/n', 113, 'proj-6-x')), ev('pr.seen', 'o/n#114', prRow('o/n', 114, 'proj-7-x')),
    ev('pr.seen', 'o/n#115', prRow('o/n', 115, 'proj-8-x')), ev('pr.seen', 'o/n#116', prRow('o/n', 116, 'Fix/proj-12-x')),
    ev('pr.seen', 'o/n#117', prRow('o/n', 117, 'proj-1-q')), ev('pr.seen', 'p/m#101', prRow('p/m', 101, 'proj-1-x')),
    ev('queue.held', A, { doc: A, name: '117' }),
  ];
  M.write(db, evs, { fence });
  const nums = (doc) => rows(db, 'SELECT repo, number, ticket FROM v_unowned_open_prs WHERE doc=? ORDER BY repo, number', [doc]);
  assert.deepEqual(nums(A).map((r) => r.number), [101, 102, 103, 104, 109, 116]);
  assert.deepEqual(nums(B).map((r) => r.number), [101, 102, 103, 104, 109, 116, 117]);
  assert.equal(nums(A).find((r) => r.number === 116).ticket, 'PROJ-12');
  assert.deepEqual(nums(C), []);
  assert.deepEqual(nums(D), [{ repo: 'p/m', number: 101, ticket: 'PROJ-1' }]);
});

test('SC11 v_hold_review_due', () => {
  const { db } = opened();
  const fence = enable(db);
  const hold = (t, review_by, synthetic = 0) => ev('ticket.held', t, { ticket: t, kind: 'operator', reason: 'r', owner: 'o', set_at: T0, review_by, review_synthetic: synthetic });
  M.write(db, [hold('PROJ-1', '2020-01-02T23:59:59Z'), hold('PROJ-2', '2020-01-03T00:00:00Z', 1), hold('PROJ-3', '2020-01-02T23:59:59Z'),
    ev('ticket.hold-released', 'PROJ-3', { ticket: 'PROJ-3' }), hold('PROJ-4', '2999-01-01T00:00:00Z')], { fence });
  const due = rows(db, 'SELECT ticket, review_synthetic FROM v_hold_review_due ORDER BY ticket');
  assert.deepEqual(due, [{ ticket: 'PROJ-1', review_synthetic: 0 }, { ticket: 'PROJ-2', review_synthetic: 1 }]);
});

test('SC12 CHECK constraints refuse bad rows; valid twins succeed', () => {
  const { db } = opened();
  const E = "'2026-12-01T10:00:00.000Z','ticket.record','s','a','ingest','claim','src','h','{}','p'";
  const pairs = [
    ["INSERT INTO tickets(key,state,record_present,event_id) VALUES ('K1','x',1,1)", "INSERT INTO tickets(key,state,record_present,event_id) VALUES ('K1','live',1,1)"],
    ["INSERT INTO tickets(key,state,record_present,malformed,event_id) VALUES ('K2','live',1,2,1)", "INSERT INTO tickets(key,state,record_present,malformed,event_id) VALUES ('K2','live',1,1,1)"],
    ["INSERT INTO ticket_holds(ticket,kind,reason,owner,set_at,review_by,review_synthetic,event_id) VALUES ('K','x','why','o','t','t',0,1)", "INSERT INTO ticket_holds(ticket,kind,reason,owner,set_at,review_by,review_synthetic,event_id) VALUES ('K','gate','why','o','t','t',0,1)"],
    ["INSERT INTO ticket_holds(ticket,kind,reason,owner,set_at,review_by,review_synthetic,event_id) VALUES ('K3','gate','   ','o','t','t',0,1)", "INSERT INTO ticket_holds(ticket,kind,reason,owner,set_at,review_by,review_synthetic,event_id) VALUES ('K3','gate','ok','o','t','t',1,1)"],
    ["INSERT INTO ticket_holds(ticket,kind,reason,owner,set_at,review_by,review_synthetic,event_id) VALUES ('K4','gate','ok','o','t','t',2,1)", "INSERT INTO ticket_holds(ticket,kind,reason,owner,set_at,review_by,review_synthetic,event_id) VALUES ('K4','gate','ok','o','t','t',0,1)"],
    ["INSERT INTO holds(slug,name,kind,ticket,grantor,event_id) VALUES ('s','g','grant','K','g',1)", "INSERT INTO holds(slug,name,kind,ticket,granted_at,grantor,event_id) VALUES ('s','g','grant','K','t','g',1)"],
    ["INSERT INTO holds(slug,name,kind,ticket,event_id) VALUES ('s','r','row','K',1)", "INSERT INTO holds(slug,name,kind,ticket,source,event_id) VALUES ('s','r','row','K','pr',1)"],
    ["INSERT INTO holds(slug,name,kind,event_id) VALUES ('s','b','bad',1)", "INSERT INTO holds(slug,name,kind,bytes_sha,event_id) VALUES ('s','b','bad','x',1)"],
    ["INSERT INTO prs(repo,number,branch,author,gh_state,is_draft,is_fork,created_at,event_id) VALUES ('r',1,'b','a','x',0,0,'t',1)", "INSERT INTO prs(repo,number,branch,author,gh_state,is_draft,is_fork,created_at,event_id) VALUES ('r',1,'b','a','open',0,0,'t',1)"],
    ["INSERT INTO prs(repo,number,branch,author,gh_state,is_draft,is_fork,created_at,event_id) VALUES ('r',2,'b','a','open',2,0,'t',1)", "INSERT INTO prs(repo,number,branch,author,gh_state,is_draft,is_fork,created_at,event_id) VALUES ('r',2,'b','a','open',1,0,'t',1)"],
    ["INSERT INTO roster(scope,class,state,event_id) VALUES ('s1','x','required',1)", "INSERT INTO roster(scope,class,state,event_id) VALUES ('s1','a','required',1)"],
    ["INSERT INTO ingest_runs(run,started,kind) VALUES ('r1','t','x')", "INSERT INTO ingest_runs(run,started,kind) VALUES ('r1','t','initial')"],
    ["INSERT INTO ingest_runs(run,started,kind,outcome) VALUES ('r2','t','initial','x')", "INSERT INTO ingest_runs(run,started,kind,outcome) VALUES ('r2','t','initial','stopped')"],
    ["INSERT INTO ingest_runs(run,started,kind,inputs_complete) VALUES ('r3','t','initial',2)", "INSERT INTO ingest_runs(run,started,kind,inputs_complete) VALUES ('r3','t','initial',1)"],
    ["INSERT INTO ingest_obs(obs,scope,run,lo,phase,ok,complete,rows,ms) VALUES ('o','s','r1','t','x',1,1,1,1)", "INSERT INTO ingest_obs(obs,scope,run,lo,phase,ok,complete,rows,ms) VALUES ('o','s','r1','t','applied',1,1,1,1)"],
    ["INSERT INTO pending_assess(obs,doc,generation,lo,db_unowned,snap,snap_sha,created) VALUES ('o','d',1,1,'not json','s','h','c')", "INSERT INTO pending_assess(obs,doc,generation,lo,db_unowned,snap,snap_sha,created) VALUES ('o','d',1,1,'[1]','s','h','c')"],
    ["INSERT INTO merges(repo,number,ticket,sha,contract,event_id) VALUES ('r',1,'K','s','no',1)", "INSERT INTO merges(repo,number,ticket,sha,contract,remaining,event_id) VALUES ('r',1,'K','s','no','Slices C, B of K',1)"],
    ["INSERT INTO tracks(id,title,floor_pct,priority,merge,generation,event_id) VALUES ('t','t',101,1,'open',1,1)", "INSERT INTO tracks(id,title,floor_pct,priority,merge,generation,event_id) VALUES ('t','t',100,1,'open',1,1)"],
    [`INSERT INTO events(ts,kind,subject,actor,actor_role,trust,source,host,body,prev,hash) VALUES (${E.replace("'ingest'", "'x'")},'h1')`, `INSERT INTO events(ts,kind,subject,actor,actor_role,trust,source,host,body,prev,hash) VALUES (${E},'h2')`],
    [`INSERT INTO events(ts,kind,subject,actor,actor_role,trust,source,host,body,prev,hash) VALUES (${E.replace("'claim'", "'x'")},'h3')`, `INSERT INTO events(ts,kind,subject,actor,actor_role,trust,source,host,body,prev,hash) VALUES (${E.replace("'{}'", "'[]'")},'h4')`],
    [`INSERT INTO events(ts,kind,subject,actor,actor_role,trust,source,host,body,prev,hash) VALUES (${E.replace("'{}'", "'nope'")},'h5')`, `INSERT INTO events(ts,kind,subject,actor,actor_role,trust,source,host,body,prev,hash) VALUES (${E},'h6')`],
  ];
  for (const [bad, good] of pairs) {
    assert.throws(() => db.exec(bad), /constraint|CHECK|json/i, bad);
    db.exec(good);
  }
});

test('SC13 disabled, wrong generation, bad-call; nothing created without a file', async () => {
  const { db, root } = opened();
  const evs = (n) => [ev('ticket.record', 'PROJ-1', { key: 'PROJ-1', state: 'live', record_present: 1 })].slice(0, n);
  const before = count(db, 'SELECT count(*) c FROM events');
  const r = M.write(db, evs(1), { fence: { generation: 0, run: 'x' } });
  assert.equal(r.skipped, 'disabled');
  assert.equal(count(db, 'SELECT count(*) c FROM events'), before);
  lifecycle(db, ev('state.cache-reset', 'state', { reason: 'x' }));
  assert.equal(count(db, 'SELECT count(*) c FROM events'), before + 1);
  const fence = enable(db, [], 4);
  assert.equal(M.write(db, evs(1), { fence: { generation: 3, run: fence.run } }).skipped, 'wrong-generation');
  assert.equal(M.write(db, evs(1), { fence }).skipped, undefined);
  for (const bad of [undefined, {}, { generation: 4 }, { run: 'run-1' }, { generation: '4', run: 'run-1' }]) {
    assert.throws(() => M.transact(db, () => {}, bad === undefined ? {} : { fence: bad }), codeOf('bad-call'));
    assert.throws(() => M.write(db, evs(1), bad === undefined ? {} : { fence: bad }), codeOf('bad-call'));
    assert.equal(db.isTransaction, false);
  }
  const missing = path.join(root, 'absent', 'x.db');
  assert.throws(() => M.openReader(missing));
  assert.equal(fs.existsSync(path.dirname(missing)), false);
  const nofile = path.join(root, 'nofile.db');
  assert.throws(() => M.openWriter(nofile));
  assert.equal(fs.existsSync(nofile), false);
  const { db: wdb } = opened();
  wdb.prepare("UPDATE meta SET value=? WHERE key='writer_min_version'").run(String(M.SCHEMA_MAX + 1));
  assert.throws(() => lifecycle(wdb, ev('state.cache-reset', 'state', { reason: 'x' })), codeOf('schema-too-new'));
});

test('SC14 schema floor and pending migration', () => {
  const { db } = opened();
  const fence = enable(db);
  const w = () => M.write(db, [ev('ticket.record', 'PROJ-1', { key: 'PROJ-1', state: 'live', record_present: 1 })], { fence });
  db.prepare("UPDATE meta SET value=? WHERE key='schema_version'").run(String(M.SCHEMA_MAX + 1));
  assert.equal(w().skipped, undefined);
  db.prepare("UPDATE meta SET value=? WHERE key='writer_min_version'").run(String(M.SCHEMA_MAX + 1));
  assert.throws(w, codeOf('schema-too-new'));
  db.exec("UPDATE meta SET value='1' WHERE key IN ('schema_version','writer_min_version')");
  const dir = fs.mkdtempSync(path.join(SCRATCH, 'mig.'));
  fs.copyFileSync(path.join(SCHEMA_DIR, '001-v1.sql'), path.join(dir, '001-v1.sql'));
  fs.writeFileSync(path.join(dir, '002-x.sql'), '-- writer_min_version: 1\nCREATE TABLE x002(a INTEGER);\n');
  const opts = { fence, schemaDir: dir };
  assert.throws(() => M.write(db, [ev('ticket.record', 'PROJ-1', { key: 'PROJ-1', state: 'live', record_present: 1 })], opts), codeOf('migration-pending'));
  M.migrate(db, { dir });
  assert.equal(meta(db, 'schema_version'), '2');
  M.acquireLease(db, 'run-1', { schemaDir: dir });
  assert.equal(M.write(db, [ev('ticket.record', 'PROJ-1', { key: 'PROJ-1', state: 'live', record_present: 1 })], opts).skipped, undefined);
});

test('SC15 two processes migrate one empty file', async () => {
  const r = newRoot();
  fs.closeSync(fs.openSync(r.dbPath, 'wx', 0o600));
  const script = 'const db = M.openWriter(P); M.migrate(db); console.log("ok");';
  const [a, b] = await Promise.all([run(script, { P: r.dbPath }), run(script, { P: r.dbPath })]);
  assert.match(a.out, /ok/, a.err);
  assert.match(b.out, /ok/, b.err);
  const db = M.openWriter(r.dbPath);
  assert.equal(count(db, "SELECT count(*) c FROM events WHERE kind='state.migrate'"), 4);
  assert.equal(meta(db, 'schema_version'), '4');
});

test('SC16 a routine transaction queued behind a disabling lifecycle one is skipped', async () => {
  const { db, dbPath } = opened();
  const fence = enable(db);
  const script = `const db = M.openWriter(P);
    const r = M.write(db, [ev('ticket.record', 'PROJ-7', { key: 'PROJ-7', state: 'live', record_present: 1 })], { fence: { generation: 1, run: 'run-1' } });
    console.log(JSON.stringify(r.skipped ?? null));`;
  let proc;
  M.transact(db, (tx) => {
    proc = child(script, { P: dbPath });
    sleepSync(800);
    tx.append(ev('state.disable', 'state', { generation: 1 }));
  }, { lifecycle: true });
  const out = await done(proc);
  assert.equal(JSON.parse(out.out), 'disabled', out.err);
  assert.equal(count(db, "SELECT count(*) c FROM events WHERE kind='ticket.record'"), 0);
  assert.equal(fence.generation, 1);
});

test('SC17 a failing migration leaves version 1 and nothing of 002', () => {
  const db = M.openWriter(newRoot().dbPath, { create: true });
  const dir = fs.mkdtempSync(path.join(SCRATCH, 'mig.'));
  fs.copyFileSync(path.join(SCHEMA_DIR, '001-v1.sql'), path.join(dir, '001-v1.sql'));
  M.migrate(db, { dir });
  fs.writeFileSync(path.join(dir, '002-bad.sql'), '-- writer_min_version: 1\nCREATE TABLE t002(a INTEGER);\nINSERT INTO no_such_table VALUES (1);\n');
  const before = count(db, 'SELECT count(*) c FROM events');
  assert.throws(() => M.migrate(db, { dir }));
  assert.equal(meta(db, 'schema_version'), '1');
  assert.equal(count(db, "SELECT count(*) c FROM sqlite_master WHERE name='t002'"), 0);
  assert.equal(count(db, 'SELECT count(*) c FROM events'), before);
  assert.equal(db.isTransaction, false);
});

function mkfake(name) { const h = path.join(SCRATCH, name); fs.mkdirSync(h, { mode: 0o700 }); return h; }
function defaultEnv(home) {
  delete process.env.HIMMEL_STATE_DB_DIR;
  process.env.HOME = home;
  M.hooks.home = () => home;
}
const code2 = (re) => (e) => { assert.equal(e.code, 'containment', e.message); if (re) assert.match(e.message, re); return true; };

test('SC18 containment: default root components, modes and homes', () => {
  const home = mkfake(`h${++seq}`);
  defaultEnv(home);
  const made = M.resolveRoot({ create: true });
  assert.equal(made.root, path.join(home, '.himmel', 'state', 'db'));
  for (const d of ['', 'spool', 'snap']) assert.equal(fs.statSync(path.join(made.root, d)).mode & 0o777, 0o700, d);
  const p = M.openWriter(made.dbPath, { create: true });
  M.migrate(p);
  p.close();
  assert.equal(fs.statSync(made.dbPath).mode & 0o777, 0o600);
  assert.equal(M.resolveRoot().dbPath, made.dbPath);
  assert.ok(made.sources.stateDir.endsWith(path.join('.himmel', 'state')));
  for (const d of ['spool', 'snap', '']) {
    const target = path.join(made.root, d);
    fs.chmodSync(target, 0o755);
    assert.throws(() => M.resolveRoot(), code2(), d);
    fs.chmodSync(target, 0o700);
  }
  fs.chmodSync(made.dbPath, 0o644);
  assert.throws(() => M.resolveRoot(), code2());
  assert.throws(() => M.openWriter(made.dbPath), code2());
  fs.chmodSync(made.dbPath, 0o600);
  const realLstat = M.hooks.lstat;
  M.hooks.lstat = (p) => { const s = realLstat(p); if (p === made.dbPath) s.uid = 0; return s; };
  assert.throws(() => M.openWriter(made.dbPath), code2());
  M.hooks.lstat = realLstat;
  M.openWriter(made.dbPath).close();
  for (const comp of ['.himmel', path.join('.himmel', 'state'), path.join('.himmel', 'state', 'db')]) {
    const h = mkfake(`h${++seq}`);
    defaultEnv(h);
    M.resolveRoot({ create: true });
    const target = path.join(h, comp);
    const moved = `${target}.real`;
    fs.renameSync(target, moved);
    fs.symlinkSync(moved, target);
    assert.throws(() => M.resolveRoot(), code2(), comp);
  }
  const g = mkfake(`h${++seq}`);
  fs.mkdirSync(path.join(g, '.git'));
  defaultEnv(g);
  assert.throws(() => M.resolveRoot({ create: true }), code2());
  const h2 = mkfake(`h${++seq}`);
  defaultEnv(h2);
  process.env.HOME = path.join(SCRATCH, 'elsewhere');
  assert.throws(() => M.resolveRoot(), code2());
});

test('SC18 containment: overrides', () => {
  const home = mkfake(`h${++seq}`);
  fs.mkdirSync(path.join(home, '.himmel'), { mode: 0o700 });
  M.hooks.home = () => home;
  process.env.HOME = home;
  const ok = path.join(SCRATCH, `ov${++seq}`);
  fs.mkdirSync(ok, { mode: 0o700 });
  process.env.HIMMEL_STATE_DB_DIR = ok;
  assert.equal(M.resolveRoot().root, ok);
  assert.equal(M.resolveRoot().override, true);
  const outside = path.join(REAL_HOME, `himmel_tmp_outside_${process.pid}`);
  fs.mkdirSync(outside, { mode: 0o700 });
  try {
    process.env.HIMMEL_STATE_DB_DIR = outside;
    assert.throws(() => M.resolveRoot(), code2(/scratch/));
  } finally { fs.rmSync(outside, { recursive: true, force: true }); }
  process.env.HIMMEL_TMP_ROOT = home;
  process.env.HIMMEL_STATE_DB_DIR = path.join(home, '.himmel', 'db');
  assert.throws(() => M.resolveRoot(), code2(/\.himmel/));
  process.env.HIMMEL_TMP_ROOT = SCRATCH;
  const nested = path.join(SCRATCH, `n${++seq}`);
  fs.mkdirSync(path.join(nested, 'home', '.himmel'), { recursive: true, mode: 0o700 });
  M.hooks.home = () => path.join(nested, 'home');
  process.env.HIMMEL_STATE_DB_DIR = nested;
  assert.throws(() => M.resolveRoot(), code2(/\.himmel/));
  M.hooks.home = () => FAKE_HOME;
  const tree = path.join(SCRATCH, `t${++seq}`);
  fs.mkdirSync(path.join(tree, '.git'), { recursive: true, mode: 0o700 });
  fs.mkdirSync(path.join(tree, 'db'), { mode: 0o700 });
  process.env.HIMMEL_STATE_DB_DIR = path.join(tree, 'db');
  assert.throws(() => M.resolveRoot(), code2(/\.git/));
  const real = path.join(SCRATCH, `rl${++seq}`);
  fs.mkdirSync(real, { mode: 0o700 });
  const link = path.join(SCRATCH, `ln${++seq}`);
  fs.symlinkSync(real, link);
  process.env.HIMMEL_STATE_DB_DIR = link;
  assert.throws(() => M.resolveRoot(), code2(/symlink/));
  process.env.HIMMEL_STATE_DB_DIR = real;
  process.env.HOME = REAL_HOME;
  assert.throws(() => M.resolveRoot(), code2(/HOME/));
  process.env.HOME = FAKE_HOME;
});

test('SC18 containment: seams are honored only under an accepted override and their grammar', () => {
  const { root } = newRoot();
  const saved = { ...process.env };
  const restore = () => { for (const k of Object.keys(process.env)) if (!(k in saved)) delete process.env[k]; Object.assign(process.env, saved); };
  try {
    process.env.HIMMEL_STATE_NOW = '2020-01-01T00:00:00.000Z';
    assert.equal(M.now(), '2020-01-01T00:00:00.000Z');
    process.env.HIMMEL_STATE_MONO = 'b0:5000';
    assert.deepEqual({ ...M.witness() }, { boot: 'b0', mono: 5000 });
    process.env.HIMMEL_STATE_TEST_BUDGET = '120000,1';
    assert.deepEqual({ ...M.testBudget() }, { budgetMs: 120000, shareMs: 1 });
    delete process.env.HIMMEL_STATE_DB_DIR;
    assert.notEqual(M.now(), '2020-01-01T00:00:00.000Z');
    assert.ok(Date.now() - Date.parse(M.now()) < 5000);
    assert.notEqual(M.witness().boot, 'b0');
    assert.equal(M.testBudget(), null);
    process.env.HIMMEL_STATE_DB_DIR = root;
    for (const [k, v] of [['HIMMEL_STATE_NOW', 'yesterday'], ['HIMMEL_STATE_MONO', 'up'], ['HIMMEL_STATE_TEST_BUDGET', '1'], ['HIMMEL_STATE_TEST_BUDGET', '0,5']]) {
      process.env[k] = v;
    }
    assert.ok(Date.now() - Date.parse(M.now()) < 5000);
    assert.notEqual(M.witness().boot, 'up');
    assert.equal(M.testBudget(), null);
    process.env.HIMMEL_STATE_TEST_PAUSE = '../x';
    process.env.HIMMEL_STATE_TEST_FAULT = '../x';
    M.seam('after-commit');
    process.env.HIMMEL_STATE_NOW = '2020-01-01T00:00:00.000Z';
    delete process.env.HIMMEL_STATE_MONO;
    const w1 = M.witness();
    sleepSync(30);
    assert.deepEqual({ ...M.witness() }, { ...w1 });
  } finally { restore(); }
});

test('SC18 containment: sources and checked opens', () => {
  const { root } = newRoot();
  const real = path.join(SCRATCH, `src${++seq}`);
  fs.mkdirSync(path.join(real, 'a', 'b'), { recursive: true, mode: 0o700 });
  assert.equal(M.checkSourceDir(path.join(real, 'a', 'b')), path.join(real, 'a', 'b'));
  const linked = path.join(SCRATCH, `lk${++seq}`);
  fs.mkdirSync(linked, { mode: 0o700 });
  fs.symlinkSync(path.join(real, 'a'), path.join(linked, 'a'));
  assert.throws(() => M.checkSourceDir(path.join(linked, 'a', 'b')), code2());
  const f = path.join(real, 'a', 'f.txt');
  fs.writeFileSync(f, 'hello', { mode: 0o600 });
  const got = M.openChecked(f, 100);
  assert.equal(Buffer.from(got.bytes).toString(), 'hello');
  assert.ok(got.ident.devIno.includes(':'));
  assert.throws(() => M.openChecked(f, 3), code2());
  fs.symlinkSync(f, path.join(real, 'a', 'link'));
  assert.throws(() => M.openChecked(path.join(real, 'a', 'link'), 100), code2());
  const fifo = path.join(real, 'a', 'fifo');
  assert.equal(spawnSync('mkfifo', [fifo]).status, 0);
  assert.throws(() => M.openChecked(fifo, 100), code2());
  const realFstat = M.hooks.fstat;
  M.hooks.fstat = (fd) => { const s = realFstat(fd); return { isFile: () => s.isFile(), isDirectory: () => s.isDirectory(), uid: s.uid + 1, size: s.size, mode: s.mode, dev: s.dev, ino: s.ino, mtimeMs: s.mtimeMs }; };
  assert.throws(() => M.openChecked(f, 100), code2());
  M.hooks.fstat = realFstat;
  assert.throws(() => M.openChecked(path.join(real, 'a', 'nope'), 100), (e) => e.code === 'ENOENT');
  assert.ok(root);
});

test('SC19 canonical encoding and index-only lookups at one million events', () => {
  const base = { id: 1, ts: T0, kind: 'k', subject: 's', actor: 'a', actor_role: 'ingest', trust: 'claim', source: 'x', source_key: null, writer_head: null, pid: 1, host: 'h' };
  assert.equal(M.canonical({ ...base, body: { b: 1, a: { d: [1, { z: 1, y: 2 }], c: null } } }), M.canonical({ ...base, body: '{"a":{"c":null,"d":[1,{"y":2,"z":1}]},"b":1}' }));
  assert.throws(() => M.canonical({ ...base, body: { x: 1.5 } }), codeOf('bad-body'));
  assert.equal(M.canonical({ ...base, body: {} }), JSON.stringify([1, T0, 'k', 's', 'a', 'ingest', 'claim', 'x', null, null, 1, 'h', {}]));
  const { db } = opened();
  db.exec(`WITH RECURSIVE c(x) AS (SELECT 1 UNION ALL SELECT x+1 FROM c WHERE x < 1000000)
    INSERT INTO events(ts,kind,subject,actor,actor_role,trust,source,host,body,prev,hash)
    SELECT '${T0}','ticket.record','PROJ-'||(x%5000),'a','ingest','claim','s','h','{}','p','h'||x FROM c`);
  assert.ok(count(db, 'SELECT count(*) c FROM events') >= 1000000);
  const plan = (sql) => db.prepare(`EXPLAIN QUERY PLAN ${sql}`).all().map((r) => r.detail).join(' | ');
  for (const v of VIEWS) assert.doesNotMatch(plan(`SELECT * FROM ${v}`), /(SCAN|SEARCH) events\b/, v);
  assert.doesNotMatch(plan("SELECT * FROM v_unowned_open_prs WHERE doc='d'"), /SCAN (p|prs)\b/);
  for (const sql of ["SELECT * FROM prs WHERE repo='o/n' AND number=7", "SELECT * FROM ticket_holds WHERE ticket='K' AND released_event IS NULL",
    "SELECT * FROM ingest_obs WHERE scope='s' ORDER BY lo", "SELECT * FROM events WHERE subject='PROJ-1' ORDER BY id", "SELECT id FROM events WHERE source_key='k'"]) {
    const p = plan(sql);
    assert.match(p, /SEARCH/, sql);
    assert.doesNotMatch(p, /SCAN/, sql);
  }
});

test('SC20 a stale observation re-reads inside the transaction', async () => {
  const { db, dbPath, root } = opened();
  enable(db);
  M.write(db, [ev('pr.seen', 'o/n#9', prRow('o/n', 9, 'proj-1-x'))], { fence: { generation: 1, run: 'run-1' } });
  const script = `const db = M.openWriter(P);
    const r = M.transact(db, (tx) => {
      const p = tx.get('SELECT gh_state FROM prs WHERE repo=? AND number=?', ['o/n', 9]);
      if (p.gh_state === 'open') tx.append(ev('pr.gone', 'o/n#9', { repo: 'o/n', number: 9 }));
    }, { fence: { generation: 1, run: 'run-1' } });
    console.log(JSON.stringify(r.ids));`;
  const a = child(script, { P: dbPath, HIMMEL_STATE_TEST_PAUSE: 'after-begin' });
  const aDone = done(a);
  await waitLocked(dbPath);
  const b = child(script, { P: dbPath });
  const bDone = done(b);
  await sleep(400);
  release(root, 'after-begin');
  const [ra, rb] = await Promise.all([aDone, bDone]);
  assert.equal(ra.code, 0, ra.err);
  assert.equal(rb.code, 0, rb.err);
  assert.equal(JSON.parse(ra.out).length, 1);
  assert.deepEqual(JSON.parse(rb.out), []);
  assert.equal(count(db, "SELECT count(*) c FROM events WHERE kind='pr.gone'"), 1);
});

test('SC21 a writer killed after append leaves nothing; the retry equals an uninterrupted run', async () => {
  const body = `const db = M.openWriter(P);
    const r = M.transact(db, (tx) => {
      tx.cache("INSERT OR REPLACE INTO cursor(source,log_generation,dev_ino,offset,prefix_sha,verified) VALUES ('status-log',1,'1:2',10,'abc','2026-12-01T10:00:00.000Z')");
      tx.append(ev('ticket.record', 'PROJ-1', { key: 'PROJ-1', state: 'live', record_present: 1 }));
    }, { fence: { generation: 1, run: 'run-1' } });
    console.log(JSON.stringify(r.ids));`;
  const a = opened();
  enable(a.db);
  const base = count(a.db, 'SELECT count(*) c FROM events');
  const killed = await run(body, { P: a.dbPath, HIMMEL_STATE_TEST_FAULT: 'after-append' });
  assert.equal(killed.sig, 'SIGKILL');
  const second = M.openReader(a.dbPath);
  assert.equal(count(second, 'SELECT count(*) c FROM events'), base);
  assert.equal(count(second, 'SELECT count(*) c FROM tickets'), 0);
  assert.equal(count(second, 'SELECT count(*) c FROM cursor'), 0);
  second.close();
  const retry = await run(body, { P: a.dbPath });
  assert.equal(retry.code, 0, retry.err);
  const c = opened();
  enable(c.db);
  const control = await run(body, { P: c.dbPath });
  assert.equal(control.code, 0, control.err);
  const shape = (db) => ({
    events: rows(db, "SELECT kind, subject, body FROM events WHERE kind='ticket.record'"), tickets: rows(db, 'SELECT key, state FROM tickets'),
    cursor: rows(db, 'SELECT * FROM cursor'),
  });
  assert.deepEqual(shape(a.db), shape(c.db));
  assert.equal(shape(a.db).events.length, 1);
});

test('SC22 a duplicate source_key appends nothing and runs no reducer; the retry after commit is a no-op', async () => {
  const { db, dbPath } = opened();
  const fence = enable(db);
  let calls = 0;
  const reducers = { 'ticket.record': () => { calls++; } };
  const mk = () => ev('ticket.record', 'PROJ-1', { key: 'PROJ-1', state: 'live', record_present: 1 }, { source_key: 'se:1:100' });
  const out = [];
  M.transact(db, (tx) => { out.push(tx.append(mk())); out.push(tx.append(mk())); }, { fence, reducers });
  assert.equal(out[0].duplicate, undefined);
  assert.deepEqual(out[1], { duplicate: true });
  assert.equal(calls, 1);
  assert.equal(count(db, "SELECT count(*) c FROM events WHERE source_key='se:1:100'"), 1);
  const marker = `const db = M.openWriter(P);
    const r = M.transact(db, (tx) => tx.append(ev('ingest.dropped', 'drop:abc', { scopes: ['prs:o/n'], covers: ['2026-12-01T10:00:00.000Z', '2026-12-01T10:00:00.000Z'], reason: 'drop', witness: { boot: 'b0', mono: 1 } }, { source_key: 'drop:abc' })), { fence: { generation: 1, run: 'run-1' } });
    console.log(JSON.stringify(r.ids));`;
  const killed = await run(marker, { P: dbPath, HIMMEL_STATE_TEST_FAULT: 'after-commit' });
  assert.equal(killed.sig, 'SIGKILL');
  assert.equal(count(db, "SELECT count(*) c FROM events WHERE source_key='drop:abc'"), 1);
  const retry = await run(marker, { P: dbPath });
  assert.equal(retry.code, 0, retry.err);
  assert.equal(count(db, "SELECT count(*) c FROM events WHERE source_key='drop:abc'"), 1);
  assert.equal(count(db, "SELECT count(*) c FROM events WHERE kind='ingest.dropped'"), 1);
});

test('SC23 lock, lease, fence, gap maxima and witness merge', async () => {
  const { db, dbPath, root } = opened();
  const holder = child(`console.log(M.lockIngest(process.env.R)); process.stdin.resume(); process.stdin.on('end', () => process.exit(0));`, { R: root });
  const first = await new Promise((res) => holder.stdout.once('data', (d) => res(String(d).trim())));
  assert.equal(first, 'ok');
  assert.equal(M.lockIngest(root), 'busy');
  holder.kill('SIGKILL');
  await done(holder);
  assert.equal(M.lockIngest(root), 'ok');
  assert.equal(fs.statSync(path.join(root, 'ingest.lock')).mode & 0o777, 0o600);
  const fence = enable(db, [], 1, 'A');
  const evs = () => [ev('ticket.record', 'PROJ-1', { key: 'PROJ-1', state: 'live', record_present: 1 })];
  assert.equal(M.write(db, evs(), { fence }).skipped, undefined);
  M.acquireLease(db, 'B');
  assert.equal(M.write(db, evs(), { fence }).skipped, 'fenced');
  M.releaseLease(db, 'A');
  assert.match(db.prepare("SELECT value FROM cache_meta WHERE key='lease'").get().value, /"B"/);
  M.releaseLease(db, 'B');
  assert.equal(count(db, "SELECT count(*) c FROM cache_meta WHERE key='lease'"), 0);
  M.acquireLease(db, 'C');
  const script = `const db = M.openWriter(P);
    const r = M.write(db, [ev('ticket.record', 'PROJ-5', { key: 'PROJ-5', state: 'live', record_present: 1 })], { fence: { generation: 1, run: 'C' } });
    console.log(JSON.stringify(r.skipped ?? null));`;
  const paused = child(script, { P: dbPath, HIMMEL_STATE_TEST_PAUSE: 'before-begin' });
  const pausedDone = done(paused);
  await sleep(500);
  lifecycle(db, ev('state.cache-reset', 'state', { reason: 'x' }));
  release(root, 'before-begin');
  const res = await pausedDone;
  assert.equal(JSON.parse(res.out), 'fenced', res.err);
  assert.equal(count(db, "SELECT count(*) c FROM tickets WHERE key='PROJ-5'"), 0);
  M.acquireLease(db, 'D');
  const f2 = { generation: 1, run: 'D' };
  const gap = (since, until) => ev('shadow.gap-open', 'prs:o/n', { scope: 'prs:o/n', why: 'failure', since, until });
  M.write(db, [ev('shadow.scope-add', 'prs:o/n', { scope: 'prs:o/n', class: 'a' }), gap('2026-12-01T10:00:00.000Z', '2026-12-01T10:05:00.000Z'), gap('2026-12-01T10:02:00.000Z', '2026-12-01T10:03:00.000Z')], { fence: f2 });
  const g1 = rows(db, "SELECT since, until FROM open_gaps WHERE scope='prs:o/n'");
  assert.deepEqual(g1, [{ since: '2026-12-01T10:00:00.000Z', until: '2026-12-01T10:05:00.000Z' }]);
  const drop = (b, m) => ev('ingest.dropped', 'drop:' + b + m, { scopes: ['prs:o/n'], covers: ['2026-12-01T10:00:00.000Z', '2026-12-01T10:05:00.000Z'], reason: 'drop', witness: { boot: b, mono: m } }, { source_key: `drop:${b}${m}` });
  M.write(db, [drop('b0', 3000), drop('b0', 2800), drop('b1', 50)], { fence: f2 });
  const maxima = () => JSON.parse(db.prepare("SELECT until_mono FROM open_gaps WHERE scope='prs:o/n'").get().until_mono);
  assert.deepEqual(maxima(), { b0: 3000, b1: 50 });
  const dstRoot = newRoot();
  const dst = M.openWriter(dstRoot.dbPath, { create: true });
  M.replay(db, dst);
  assert.deepEqual(rows(dst, "SELECT * FROM open_gaps WHERE scope='prs:o/n'"), rows(db, "SELECT * FROM open_gaps WHERE scope='prs:o/n'"));
  assert.deepEqual(JSON.parse(dst.prepare("SELECT until_mono FROM open_gaps WHERE scope='prs:o/n'").get().until_mono), { b0: 3000, b1: 50 });
  assert.equal(R.reducers['shadow.gap-open'] instanceof Function, true);
});

test('ticket proof writes are fenced, strictly typed and atomic', () => {
  const { db } = opened();
  const fence = enable(db);
  const set = (body, f = fence) => M.setTicketProofMeta(db, { ticket: 'PROJ-1', ...body }, { ...ev(), fence: f });
  assert.equal(set({ needs_model_call: true }, { ...fence, run: 'old' }).skipped, 'fenced');
  for (const ticket of ['not a key', 'P-', ' P-1', 'P-1\n']) {
    assert.throws(() => set({ ticket, needs_model_call: true }), codeOf('bad-body'));
    assert.throws(() => M.ticketProofMeta(db, { ticket }), codeOf('bad-call'));
  }
  for (const needs_model_call of [undefined, null, 0, 1, 'false', [], {}]) {
    assert.throws(() => set({ needs_model_call }), codeOf('bad-body'));
  }
  for (const proof_target of ['laptop', 'sandbox\n', '', null, 1, false]) {
    assert.throws(() => set({ needs_model_call: true, proof_target }), codeOf('bad-body'));
  }
  assert.equal(count(db, "SELECT count(*) c FROM events WHERE kind='ticket.proof_meta.set'"), 0);
  assert.deepEqual(M.ticketProofMeta(db), []);
});

test('ticket proof filters use the latest event and retain previous answers in the chain', () => {
  const { db } = opened();
  const opts = { ...ev(), fence: enable(db) };
  const set = (ticket, needs_model_call, proof_target) => M.setTicketProofMeta(db, { ticket, needs_model_call, proof_target }, opts);
  set('P-1', true, 'full_vm');
  set('P-2', false, 'container');
  set('P-3', true, 'microvm');
  set('P-4', true, 'container');
  const last = set('P-1', false);
  const keys = (filter) => M.ticketProofMeta(db, filter).map((r) => r.ticket);
  assert.throws(() => keys({ needs_model_call: 'false' }), codeOf('bad-call'));
  assert.throws(() => keys({ proof_target: 'laptop' }), codeOf('bad-call'));
  assert.deepEqual(keys({ needs_model_call: false }), ['P-1', 'P-2']);
  assert.deepEqual(keys({ proof_target: 'container' }), ['P-2', 'P-4']);
  assert.deepEqual(keys({ proof_target: 'container', needs_model_call: true }), ['P-4']);
  assert.deepEqual(keys({ proof_target: 'full_vm' }), []);
  const { ts } = db.prepare('SELECT ts FROM events WHERE id=?').get(last.ids[0]);
  assert.deepEqual({ ...M.ticketProofMeta(db, { ticket: 'P-1' })[0] },
    { ticket: 'P-1', needs_model_call: 0, proof_target: 'sandbox', updated_at: ts, event_id: last.ids[0] });
  assert.deepEqual(rows(db, "SELECT body FROM events WHERE subject='P-1' ORDER BY id").map(r => JSON.parse(r.body)),
    [{ needs_model_call: true, proof_target: 'full_vm' }, { needs_model_call: false, proof_target: 'sandbox' }]);
  assert.ok(M.verifyChain(db).ok);
});

test('proof CLI enables, sets and lists without an ingest lease', () => {
  const { dbPath } = newRoot();
  const cli = (...args) => spawnSync(process.execPath, [path.join(STATE, 'himmel-state.mjs'), ...args], { encoding: 'utf8' });
  const enabled = cli('enable');
  assert.equal(enabled.status, 0, enabled.stderr);
  const result = cli('proof', 'set', 'PROJ-1', 'true', 'microvm');
  assert.equal(result.status, 0, result.stderr);
  const list = cli('proof', 'list', 'PROJ-1');
  assert.equal(list.status, 0, list.stderr);
  const db = M.openReader(dbPath);
  const { event_id } = JSON.parse(result.stdout);
  const { ts } = db.prepare("SELECT ts FROM events WHERE id=? AND actor_role='operator'").get(event_id);
  assert.deepEqual(JSON.parse(list.stdout), [
    { ticket: 'PROJ-1', needs_model_call: 1, proof_target: 'microvm', updated_at: ts, event_id },
  ]);
  assert.deepEqual(JSON.parse(cli('proof', 'list', 'P-2').stdout), []);
  assert.equal(cli('proof', 'set', 'P-1', '1').status, 2);
  assert.equal(cli('proof', 'set', 'P-1', 'true', 'laptop').status, 1);
  assert.equal(cli('proof', 'set', 'P-1', 'true', 'sandbox', 'extra').status, 2);
  assert.equal(cli('disable').status, 0);
  assert.equal(cli('proof', 'set', 'P-1', 'false').status, 1);
  assert.equal(M.ticketProofMeta(db).length, 1);
  db.close();
});
