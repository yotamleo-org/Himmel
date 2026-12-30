import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { DatabaseSync } from 'node:sqlite';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const STATE = path.resolve(HERE, '..');
const CLI = path.join(STATE, 'himmel-state.mjs');
const M = await import(pathToFileURL(path.join(STATE, 'db.mjs')).href);

const REAL_HOME = os.userInfo().homedir;
const TMP_BASE = path.join(REAL_HOME, 'himmel_tmp');
fs.mkdirSync(TMP_BASE, { recursive: true, mode: 0o700 });
const SCRATCH = fs.mkdtempSync(path.join(TMP_BASE, 'state-ledger.'));
fs.chmodSync(SCRATCH, 0o700);
const homeOf = (n) => path.join(SCRATCH, `home${n}`);
process.on('exit', () => fs.rmSync(SCRATCH, { recursive: true, force: true }));

let seq = 0;
const at = (h, m = 0) => `2026-12-01T${String(h).padStart(2, '0')}:${String(m).padStart(2, '0')}:00.000Z`;
const ev = (kind, subject, body, extra = {}) => ({ ts: at(10), kind, subject, actor: 't', actor_role: 'ingest', trust: 'claim', source: 'test', pid: 1, host: 'h', body, ...extra });
const lifecycle = (db, ...events) => M.transact(db, (tx) => { for (const e of events) tx.append(e); }, { lifecycle: true });

function fixture({ pending = false } = {}) {
  const root = path.join(SCRATCH, `r${++seq}`);
  fs.mkdirSync(root, { mode: 0o700 });
  const home = homeOf(seq);
  fs.mkdirSync(home, { mode: 0o700 });
  M.hooks.home = () => home;
  process.env.HOME = home;
  process.env.HIMMEL_TMP_ROOT = SCRATCH;
  process.env.HIMMEL_STATE_DB_DIR = root;
  const dbPath = path.join(root, 'himmel-state.db');
  const db = M.openWriter(dbPath, { create: true });
  process.env.HIMMEL_STATE_NOW = at(7);
  if (pending) {
    const dir = path.join(root, 'v1');
    fs.mkdirSync(dir);
    fs.copyFileSync(path.join(M.SCHEMA_DIR, '001-v1.sql'), path.join(dir, '001-v1.sql'));
    M.migrate(db, { dir });
  } else M.migrate(db);
  delete process.env.HIMMEL_STATE_NOW;
  const scopes = [{ scope: 'status-log', class: 'd' }, { scope: 'workers', class: 'b' }, { scope: 'prs:o/n', class: 'a' }];
  lifecycle(db, ev('state.enable', 'state', { generation: 1, scopes }, { ts: at(8) }));
  M.acquireLease(db, 'run-1');
  const fence = { generation: 1, run: 'run-1' };
  M.transact(db, (tx) => {
    tx.append(ev('ticket.record', 'PROJ-1', { key: 'PROJ-1', state: 'live', leg: 'L', doc: '/d', record_present: 1 }, { ts: at(9) }));
    tx.append(ev('ticket.held', 'PROJ-1', { ticket: 'PROJ-1', kind: 'operator', reason: 'r1', owner: 'o', set_at: at(10), review_by: at(23), review_synthetic: 0 }, { ts: at(10) }));
    tx.append(ev('ticket.hold-released', 'PROJ-1', { ticket: 'PROJ-1' }, { ts: at(11) }));
    tx.append(ev('pr.seen', 'o/n#7', { repo: 'o/n', number: 7, branch: 'proj-1-x', author: 'a', is_draft: 0, is_fork: 0, created_at: at(9), gh_state: 'open', head: 'a'.repeat(40) }, { ts: at(9, 5) }));
    tx.append(ev('hold.row', 's/n1', { slug: 's', name: 'n1', kind: 'row', ticket: 'PROJ-1', label: 'l', doc: '/d', source: 'brief', pr: 'x7' }));
    tx.append(ev('queue.doc', '/a/doc.md', { doc: '/a/doc.md', repo: 'o/n', state: 'active' }));
    tx.append(ev('shadow.gap-open', 'prs:o/n', { scope: 'prs:o/n', why: 'joined', since: at(9), until: at(9, 10), witness: { boot: 'b0', mono: 100 } }, { ts: at(9) }));
    tx.append(ev('shadow.diff', 'a1', { class: 'a', subject: 'pr:o/n#7@/a/doc.md', since: at(9) }));
    tx.append(ev('shadow.diff', 'a2', { class: 'b', subject: 'PROJ-1', since: at(9) }));
    tx.append(ev('shadow.explain', 'a2', { class: 'b', subject: 'PROJ-1', reason: 'known' }, { ts: at(16) }));
    tx.cache('INSERT INTO pr_seen(repo,number,last_seen) VALUES (?,?,?)', ['o/n', 7, at(10)]);
    tx.cache("INSERT INTO assessment(class,scope,generation,last_try,ok) VALUES ('a','prs:o/n',1,'t',1)");
  }, { fence });
  const ledger = path.join(SCRATCH, `ledger${seq}`);
  const env = { ...process.env, HOME: home, HIMMEL_TMP_ROOT: SCRATCH, HIMMEL_STATE_DB_DIR: root };
  for (const k of ['HIMMEL_STATE_NOW', 'HIMMEL_STATE_MONO', 'LEDGER_STATE_DIR', 'LEDGER_ALERT', 'LEDGER_TIMEOUT']) delete env[k];
  const cli = (args, extra = {}) => spawnSync(process.execPath, [CLI, ...args], { env: { ...env, ...extra }, encoding: 'utf8' });
  return { root, home, dbPath, db, ledger, cli, fence, env };
}

const lines = (file) => fs.readFileSync(file, 'utf8').split('\n').filter(Boolean);

test('recover through the saved head from either side of 002, with no inherited lease', () => {
  const f = fixture({ pending: true });
  const ok = (...args) => {
    const r = f.cli(args);
    assert.equal(r.status, 0, r.stderr + r.stdout);
    return r.stdout;
  };
  const dir = path.join(f.home, '.himmel', 'backups', 'state');
  ok('migrate', 'pending');
  const older = path.join(dir, fs.readdirSync(dir).find(n => n.startsWith('pre-migrate-')));
  const who = { actor: 'chief-test', role: 'chief' };
  const check = () => {};
  const { id } = M.writeRow(f.db, 'open', { ...who, type: 'question', level: 1, data: { text: 'where?' } }, { check });
  M.acquireLease(f.db, f.fence.run);
  ok('export', f.ledger);
  const saved = JSON.parse(ok('backup', 'verified', f.ledger));
  assert.equal(saved.hash, f.db.prepare('SELECT hash FROM events ORDER BY id DESC LIMIT 1').get().hash);
  assert.equal(fs.statSync(saved.file).mode & 0o777, 0o600);
  M.writeRow(f.db, 'claim', { ...who, id }, { check });
  M.write(f.db, [ev('hold.row', 's/n2', { slug: 's', name: 'n2', kind: 'row', ticket: 'PROJ-2', source: 'brief' })], { fence: f.fence });
  ok('slice', 'add', 'PROJ-9', 'C1a', 'import the list');
  assert.match(f.cli(['backup', 'verified', f.ledger]).stderr, /head/);
  ok('export', f.ledger);
  const read = db => ['rows', 'ticket_holds', 'holds', 'slices', 'events'].map(t => db.prepare(`SELECT * FROM ${t} ORDER BY rowid`).all());
  const expected = read(f.db);
  const head = expected.at(-1).at(-1);
  assert.equal(expected[0][0].state, 'claimed');
  assert.equal(expected[2].length, 2);
  f.db.close();
  fs.renameSync(f.dbPath, f.dbPath + '.saved');
  assert.equal(expected[3].length, 1);
  for (const [file, applied] of [[older, ['002-rows.sql', '003-merges-slices.sql', '004-verdicts.sql']], [saved.file, []]]) {
    const result = JSON.parse(ok('restore', file, f.ledger, head.hash));
    assert.deepEqual(result.applied, applied);
    assert.equal(result.hash, head.hash);
    const db = M.openWriter(f.dbPath);
    assert.deepEqual(read(db), expected);
    assert.equal(M.write(db, [ev('hold.gone', 's/n2', { slug: 's', name: 'n2' })], { fence: f.fence }).skipped, 'fenced');
    assert.match(ok('rebuild', f.ledger), /zero differences/);
    db.exec('BEGIN IMMEDIATE');
    const reader = M.openReader(f.dbPath);
    const other = spawnSync(process.execPath, ['--input-type=module', '-e', `
      import { DatabaseSync } from 'node:sqlite';
      const db = new DatabaseSync(process.argv[1]);
      db.prepare('SELECT count(*) FROM rows').get();
      try { db.exec('BEGIN IMMEDIATE'); } catch (e) { if (e.errcode !== 5) throw e; console.log('locked'); }
      db.close();`, f.dbPath], { encoding: 'utf8' });
    assert.equal(other.status, 0, other.stderr);
    assert.equal(other.stdout.trim(), 'locked');
    assert.ok(fs.existsSync(f.dbPath + '-wal'));
    reader.close();
    db.exec('ROLLBACK');
    db.close();
    fs.renameSync(f.dbPath, f.dbPath + '.from-' + applied.length);
  }
});

test('a copy taken at 002 is recovered before and after 003 is applied', () => {
  const f = fixture({ pending: true });
  const two = path.join(f.root, 'v2');
  fs.mkdirSync(two);
  for (const n of ['001-v1.sql', '002-rows.sql']) fs.copyFileSync(path.join(M.SCHEMA_DIR, n), path.join(two, n));
  M.migrate(f.db, { dir: two });
  const ok = (...args) => {
    const r = f.cli(args);
    assert.equal(r.status, 0, r.stderr + r.stdout);
    return r.stdout;
  };
  const restored = (file, hash) => {
    f.db.close();
    fs.renameSync(f.dbPath, `${f.dbPath}.saved-${hash}`);
    return JSON.parse(ok('restore', file, f.ledger, hash)).applied;
  };
  ok('export', f.ledger);
  const at2 = JSON.parse(ok('backup', 'verified', f.ledger));
  assert.deepEqual(restored(at2.file, at2.hash), []);
  f.db = M.openWriter(f.dbPath);
  ok('migrate', 'pending');
  ok('export', f.ledger);
  const at3 = JSON.parse(ok('backup', 'verified', f.ledger));
  assert.match(path.basename(at3.file), /^verified-003-/);
  assert.deepEqual(restored(at2.file, at3.hash), ['003-merges-slices.sql', '004-verdicts.sql']);
  assert.match(ok('rebuild', f.ledger), /zero differences/);
});

test('recovery refuses a migration file that is not the released one', () => {
  const f = fixture();
  assert.equal(f.cli(['export', f.ledger]).status, 0);
  const inject = path.join(f.root, 'edited.cjs');
  fs.writeFileSync(inject, `
    const fs = require('node:fs'), read = fs.readFileSync;
    fs.readFileSync = (p, ...rest) => {
      const text = read(p, ...rest);
      return String(p).endsWith('003-merges-slices.sql') ? text + '-- edited' : text;
    };`);
  const r = f.cli(['backup', 'verified', f.ledger], { NODE_OPTIONS: '--require ' + inject });
  assert.notEqual(r.status, 0);
  assert.match(r.stderr, /003-merges-slices\.sql is not the released migration/);
  f.db.close();
});

test('a failed directory sync withholds the backup receipt', () => {
  const f = fixture();
  assert.equal(f.cli(['export', f.ledger]).status, 0);
  const inject = path.join(f.root, 'sync.cjs');
  fs.writeFileSync(inject, `
    const fs = require('node:fs'), sync = fs.fsyncSync;
    fs.fsyncSync = fd => {
      if (fs.fstatSync(fd).isDirectory()) throw Error('directory sync failed');
      sync(fd);
    };`);
  const r = f.cli(['backup', 'verified', f.ledger], { NODE_OPTIONS: '--require ' + inject });
  assert.notEqual(r.status, 0);
  assert.match(r.stderr, /directory sync failed/);
  assert.equal(r.stdout, '');
  f.db.close();
});

test('a failed hint update reports the installed database', () => {
  const f = fixture();
  assert.equal(f.cli(['export', f.ledger]).status, 0);
  const { file, hash } = JSON.parse(f.cli(['backup', 'verified', f.ledger]).stdout);
  f.db.close();
  fs.renameSync(f.dbPath, f.dbPath + '.saved');
  const inject = path.join(f.root, 'hint.cjs');
  fs.writeFileSync(inject, `
    const fs = require('node:fs'), rename = fs.renameSync;
    fs.renameSync = (src, dest) => {
      if (dest.endsWith('/active')) throw Error('hint update failed');
      rename(src, dest);
    };`);
  const r = f.cli(['restore', file, f.ledger, hash], { NODE_OPTIONS: '--require ' + inject });
  assert.notEqual(r.status, 0);
  assert.match(r.stderr, /database installed.*hint update failed/);
  assert.equal(r.stdout, '');
  assert.ok(fs.existsSync(f.dbPath));
});

test('a writer left open across a restore is refused and the restored store keeps its writes', () => {
  const f = fixture();
  assert.equal(f.cli(['export', f.ledger]).status, 0);
  const b = f.cli(['backup', 'verified', f.ledger]);
  assert.equal(b.status, 0, b.stderr);
  const { file, hash } = JSON.parse(b.stdout);
  const aside = path.join(f.root, 'aside');
  fs.mkdirSync(aside);
  for (const s of ['', '-wal', '-shm']) if (fs.existsSync(f.dbPath + s)) fs.renameSync(f.dbPath + s, path.join(aside, 'himmel-state.db' + s));
  const who = { actor: 'chief-test', role: 'chief' };
  const check = () => {};
  const open = (db, text) => M.writeRow(db, 'open', { ...who, type: 'question', level: 1, data: { text } }, { check });
  const refused = (fn) => assert.throws(fn, (e) => e.code === 'database-moved');
  refused(() => open(f.db, 'while the destination is empty'));
  const r = f.cli(['restore', file, f.ledger, hash]);
  assert.equal(r.status, 0, r.stderr);
  const fresh = M.openWriter(f.dbPath);
  open(fresh, 'fresh 1');
  refused(() => open(f.db, 'stale row'));
  refused(() => M.write(f.db, [ev('hold.gone', 's/n1', { slug: 's', name: 'n1' })], { fence: f.fence }));
  refused(() => M.acquireLease(f.db, 'run-2'));
  refused(() => M.releaseLease(f.db, 'run-1'));
  refused(() => M.migrate(f.db));
  refused(() => M.transact(f.db, () => assert.fail('the build ran'), { lifecycle: true }));
  refused(() => M.write(f.db, [], { fence: { generation: 99, run: 'gone' } }));
  f.db.close();
  open(fresh, 'fresh 2');
  assert.deepEqual(fresh.prepare('SELECT body FROM rows ORDER BY event_id').all().map((x) => JSON.parse(x.body).text), ['fresh 1', 'fresh 2']);
  assert.ok(M.verifyChain(fresh).ok);
  fresh.close();
});

test('a database moved inside a write is never acknowledged', () => {
  const f = fixture();
  const aside = f.dbPath + '.aside';
  const gone = () => ev('hold.gone', 's/n1', { slug: 's', name: 'n1' });
  const events = () => f.db.prepare('SELECT count(*) c FROM events').get().c;
  const refused = (fn) => assert.throws(fn, (e) => e.code === 'database-moved');
  const before = events();
  refused(() => M.transact(f.db, (tx) => { tx.append(gone()); fs.renameSync(f.dbPath, aside); }, { fence: f.fence }));
  assert.equal(events(), before);
  fs.renameSync(aside, f.dbPath);
  const exec = f.db.exec.bind(f.db);
  f.db.exec = (sql) => { if (sql === 'COMMIT') fs.renameSync(f.dbPath, aside); return exec(sql); };
  refused(() => M.write(f.db, [gone()], { fence: f.fence }));
  f.db.close();
});

test('restore rejects a shortened ledger, a changed copy and an occupied destination', () => {
  const f = fixture();
  assert.equal(f.cli(['export', f.ledger]).status, 0);
  const b = f.cli(['backup', 'verified', f.ledger]);
  assert.equal(b.status, 0, b.stderr);
  const { file, hash } = JSON.parse(b.stdout);
  const restore = () => f.cli(['restore', file, f.ledger, hash]);
  f.db.close();
  const original = fs.readFileSync(f.dbPath);
  assert.match(restore().stderr, /already exists/);
  const broken = new DatabaseSync(file);
  broken.exec("UPDATE holds SET label='changed'");
  broken.close();
  const rejected = restore();
  assert.equal(rejected.status, 1);
  assert.match(rejected.stderr, /holds/);
  assert.deepEqual(fs.readFileSync(f.dbPath), original);
  fs.renameSync(f.dbPath, f.dbPath + '.failed');
  assert.match(restore().stderr, /holds/);
  const log = ledgerFile(f.ledger);
  fs.writeFileSync(log, lines(log).slice(0, -1).join('\n') + '\n');
  assert.match(restore().stderr, /head/);
  assert.equal(fs.existsSync(f.dbPath), false);
});

test('restore requires a stopped feed and standalone files on both sides', () => {
  const f = fixture();
  assert.equal(f.cli(['export', f.ledger]).status, 0);
  const saved = f.cli(['backup', 'verified', f.ledger]);
  assert.equal(saved.status, 0, saved.stderr);
  const { file, hash } = JSON.parse(saved.stdout);
  f.db.close();
  fs.renameSync(f.dbPath, f.dbPath + '.saved');
  const restore = () => f.cli(['restore', file, f.ledger, hash]);
  const fd = fs.openSync(path.join(f.root, 'ingest.lock'), 'w', 0o600);
  try {
    assert.equal(spawnSync('flock', ['-n', '3'], { stdio: ['ignore', 'ignore', 'ignore', fd] }).status, 0);
    assert.match(restore().stderr, /stop the feed/);
  } finally { fs.closeSync(fd); }
  fs.writeFileSync(file + '-wal', 'unsaved', { mode: 0o600 });
  assert.match(restore().stderr, /standalone/);
  fs.renameSync(file + '-wal', f.dbPath + '-wal');
  assert.match(restore().stderr, /already exists/);
  assert.equal(fs.readFileSync(f.dbPath + '-wal', 'utf8'), 'unsaved');
  assert.equal(fs.existsSync(f.dbPath), false);
});
const ledgerFile = (dir) => path.join(dir, fs.readdirSync(dir).find((f) => /^events-.*\.jsonl$/.test(f)));
const SECRET = ['gh', 'p_', 'R7kQ2mX9vB4nL8sT1wZ6cH3dF5gJ0yA2eU4i'].join('');

test('LG1 a fixture database rebuilds from its export alone with zero differences, caches named', () => {
  const f = fixture();
  const ex = f.cli(['export', f.ledger]);
  assert.equal(ex.status, 0, ex.stderr);
  const rows = lines(ledgerFile(f.ledger)).map((l) => JSON.parse(l));
  assert.equal(rows.length, f.db.prepare('SELECT count(*) c FROM events').get().c);
  assert.deepEqual(rows.map((r) => r.id), rows.map((_, i) => i + 1));
  assert.ok(rows.every((r) => r.schema === 4 && typeof r.prev === 'string' && typeof r.hash === 'string'));
  const rb = f.cli(['rebuild', f.ledger]);
  assert.equal(rb.status, 0, rb.stdout + rb.stderr);
  assert.match(rb.stdout, /zero differences/);
  assert.match(rb.stdout, /the chain verifies/);
  for (const t of M.CACHE_TABLES) assert.match(rb.stdout.split('\n').find((l) => l.startsWith('cache tables excluded')), new RegExp(`\\b${t}\\b`));
  for (const t of ['events', 'tickets', 'ticket_holds', 'prs', 'holds', 'queue_docs', 'roster', 'open_gaps', 'shadow_open', 'meta']) assert.match(rb.stdout, new RegExp(`^${t}: \\d+ rows, 0 differences`, 'm'));
  assert.equal(f.db.prepare('SELECT count(*) c FROM pr_seen').get().c, 1, 'the live caches are not empty, and still excluded');
  assert.deepEqual(fs.readdirSync(f.root).filter((n) => n.startsWith('rebuild-')), [], 'the scratch rebuild is removed');
});

function removeProofRegistration(db) {
  db.exec("DELETE FROM meta WHERE key='proof_kind_registered'");
  db.exec("DELETE FROM event_kinds WHERE kind='ticket.proof_meta.set'");
}

for (const legacy of [false, true]) {
  const origin = legacy ? 'pre-existing' : 'fresh';
  test(`rebuild detects a missing proof kind on ${origin} v1 before the first proof event`, () => {
    const f = fixture();
    if (legacy) {
      removeProofRegistration(f.db);
      M.write(f.db, [ev('ticket.record', 'PROJ-2', { key: 'PROJ-2', state: 'live', record_present: 1 })], { fence: f.fence });
    }
    assert.equal(f.db.prepare("DELETE FROM event_kinds WHERE kind='ticket.proof_meta.set'").run().changes, 1);
    assert.equal(f.cli(['export', f.ledger]).status, 0);
    const rb = f.cli(['rebuild', f.ledger]);
    assert.equal(rb.status, 1, rb.stdout + rb.stderr);
    assert.match(rb.stdout, /event_kinds only_rebuilt: .*ticket.proof_meta.set/);
  });

  test(`proof events verify and rebuild on ${origin} v1 without migration`, () => {
    const f = fixture();
    if (legacy) {
      removeProofRegistration(f.db);
      assert.equal(f.cli(['export', f.ledger]).status, 0);
      const old = f.cli(['rebuild', f.ledger]);
      assert.equal(old.status, 0, old.stdout + old.stderr);
      assert.match(old.stdout, /zero differences/);
      assert.equal(f.db.prepare("SELECT 1 FROM event_kinds WHERE kind='ticket.proof_meta.set'").get(), undefined);
    }
    assert.deepEqual(M.ticketProofMeta(f.db), []);
    const before = f.db.prepare('SELECT count(*) c FROM events').get().c;
    M.transact(f.db, (tx) => {
      M.setTicketProofMeta(tx, { ticket: 'PROJ-1', needs_model_call: false }, ev());
      M.setTicketProofMeta(tx, { ticket: 'PROJ-1', needs_model_call: true, proof_target: 'container' }, ev());
    }, { fence: f.fence });
    assert.equal(f.db.prepare('SELECT count(*) c FROM events').get().c, before + 2);
    assert.equal(f.db.prepare("SELECT value FROM meta WHERE key='schema_version'").get().value, '4');
    assert.equal(M.verifyChain(f.db).ok, true);
    assert.equal(f.cli(['export', f.ledger]).status, 0);
    const rb = f.cli(['rebuild', f.ledger]);
    assert.equal(rb.status, 0, rb.stdout + rb.stderr);
    assert.match(rb.stdout, /zero differences/);
    f.db.exec("UPDATE event_kinds SET doc='edited' WHERE kind='ticket.proof_meta.set'");
    assert.match(f.cli(['rebuild', f.ledger]).stdout, /event_kinds: .* 2 differences/);
  });
}

test('LG2 a row edited in the export stops the rebuild and names the row', () => {
  const f = fixture();
  assert.equal(f.cli(['export', f.ledger]).status, 0);
  const file = ledgerFile(f.ledger);
  const all = lines(file).map((l) => JSON.parse(l));
  all[4].hash = 'f'.repeat(64);
  fs.writeFileSync(file, all.map((r) => `${JSON.stringify(r)}\n`).join(''));
  const rb = f.cli(['rebuild', f.ledger]);
  assert.equal(rb.status, 1);
  assert.match(rb.stderr, /export row 5 \(events-[\d-]+\.jsonl:5\)/);
  assert.match(rb.stderr, /edited/);
  const g = fixture();
  assert.equal(g.cli(['export', g.ledger]).status, 0);
  const file2 = ledgerFile(g.ledger);
  const rows2 = lines(file2).map((l) => JSON.parse(l));
  rows2[2].body = { ...rows2[2].body, reason: 'changed' };
  rows2[2].subject = 'PROJ-9';
  fs.writeFileSync(file2, rows2.map((r) => `${JSON.stringify(r)}\n`).join(''));
  const rb2 = g.cli(['rebuild', g.ledger]);
  assert.equal(rb2.status, 1);
  assert.match(rb2.stderr, /export row 3 /);
});

test('LG3 a secret-shaped value in an event body stops the export and writes nothing', () => {
  const f = fixture();
  assert.equal(f.cli(['export', f.ledger]).status, 0);
  const before = fs.readFileSync(ledgerFile(f.ledger), 'utf8');
  lifecycle(f.db, ev('state.disable', 'state', { generation: 1, reason: `token ${SECRET} was pasted` }, { ts: at(20) }));
  const ex = f.cli(['export', f.ledger]);
  assert.equal(ex.status, 4, ex.stderr);
  assert.match(ex.stderr, /GITLEAKS FINDING/);
  assert.equal(fs.readFileSync(ledgerFile(f.ledger), 'utf8'), before);
  assert.ok(!ex.stderr.includes(SECRET) && !ex.stdout.includes(SECRET), 'the matched text is never printed');
  assert.deepEqual(fs.readdirSync(f.root).filter((n) => n.startsWith('export-check-')), []);
  const clean = fixture();
  lifecycle(clean.db, ev('state.disable', 'state', { generation: 1, reason: 'operator' }, { ts: at(20) }));
  assert.equal(clean.cli(['export', clean.ledger]).status, 0, 'control: the same shape without a secret exports');
});

const HEAD = '0123456789abcdef0123456789abcdef01234567';
const goKey = (step, number, head) => `go-${step}-${number}-${head}`;
const goEv = (f, over = {}, extra = {}) => {
  const body = { number: 7, head_sha: HEAD, step: 'merged', note: 'ok', ...over };
  lifecycle(f.db, ev('pr.go_step', 'PROJ-1', body, { ts: at(20), source_key: goKey(body.step, body.number, body.head_sha), ...extra }));
};
const rewrite = (file, edit) => {
  const all = lines(file).map((l) => JSON.parse(l));
  edit(all.at(-1));
  fs.writeFileSync(file, all.map((r) => `${JSON.stringify(r)}\n`).join(''));
};
const refused = (f) => {
  const ex = f.cli(['export', f.ledger]);
  assert.equal(ex.status, 4, ex.stderr);
  assert.match(ex.stderr, /GITLEAKS FINDING/);
  assert.equal(fs.existsSync(f.ledger) ? fs.readdirSync(f.ledger).length : 0, 0, 'nothing was written');
};
const exported = (f) => {
  const ex = f.cli(['export', f.ledger]);
  assert.equal(ex.status, 0, ex.stderr);
  const rb = f.cli(['rebuild', f.ledger]);
  assert.equal(rb.status, 0, rb.stdout + rb.stderr);
  assert.match(rb.stdout, /zero differences/);
  return lines(ledgerFile(f.ledger));
};

test('LG14 a merged GO step exports with a marker in place of its derived source_key and rebuilds', () => {
  const f = fixture();
  goEv(f);
  const out = exported(f);
  assert.deepEqual(JSON.parse(out.at(-1)).source_key, { derived: 'go-step' });
  assert.ok(!out.join('\n').includes('go-merged-'));
});

test('LG15 a secret-shaped note in a GO step body still stops the export', () => {
  const f = fixture();
  goEv(f, { note: `token ${SECRET} was pasted` });
  refused(f);
});

test('LG16 a secret-shaped source_key that is not derivable is exported whole, so it stops the export', () => {
  const f = fixture();
  goEv(f, {}, { source_key: SECRET });
  refused(f);
});

test('LG17 a non-hex head_sha is not elided, even with a matching source_key', () => {
  const f = fixture();
  goEv(f);
  f.db.close();
  const raw = new DatabaseSync(f.dbPath);
  raw.exec('DROP TRIGGER events_no_update');
  const row = raw.prepare('SELECT * FROM events ORDER BY id DESC LIMIT 1').get();
  row.body = JSON.stringify({ ...JSON.parse(row.body), head_sha: SECRET });
  row.source_key = goKey('merged', 7, SECRET);
  const hash = createHash('sha256').update(`${row.prev}\n${M.canonical(row)}`).digest('hex');
  raw.prepare('UPDATE events SET body=?, source_key=?, hash=? WHERE id=?').run(row.body, row.source_key, hash, row.id);
  raw.close();
  refused(f);
});

test('LG18 a tampered marker row is refused as edited', () => {
  const edits = {
    head: (r) => { r.body.head_sha = 'f'.repeat(40); },
    kind: (r) => { r.kind = 'state.disable'; },
    extraKey: (r) => { r.source_key.more = 1; },
    value: (r) => { r.source_key.derived = 'other'; },
    badBody: (r) => { r.body.number = '7'; },
    array: (r) => { r.source_key = ['go-step']; },
  };
  for (const [name, edit] of Object.entries(edits)) {
    const f = fixture();
    goEv(f);
    exported(f);
    rewrite(ledgerFile(f.ledger), edit);
    const rb = f.cli(['rebuild', f.ledger]);
    assert.equal(rb.status, 1, `${name}: ${rb.stdout}${rb.stderr}`);
    assert.match(rb.stderr, /export row \d+ .*edited/, name);
  }
});

test('LG19 a GO step with a null or benign source_key round-trips unchanged', () => {
  for (const source_key of [null, 'go-custom-key']) {
    const f = fixture();
    goEv(f, {}, { source_key });
    assert.equal(JSON.parse(exported(f).at(-1)).source_key, source_key);
  }
});

test('LG20 older plain lines followed by marker lines rebuild with zero differences', () => {
  const f = fixture();
  assert.equal(f.cli(['export', f.ledger]).status, 0);
  const before = fs.readFileSync(ledgerFile(f.ledger), 'utf8');
  goEv(f, { step: 'go-signed' });
  goEv(f);
  const out = exported(f);
  assert.ok(fs.readFileSync(ledgerFile(f.ledger), 'utf8').startsWith(before));
  assert.equal(out.filter((l) => l.includes('"derived":"go-step"')).length, 2);
});

test('LG4 export appends only the new events, in id order, and repairs a torn tail', () => {
  const f = fixture();
  assert.equal(f.cli(['export', f.ledger]).status, 0);
  const file = ledgerFile(f.ledger);
  const first = fs.readFileSync(file, 'utf8');
  assert.match(f.cli(['export', f.ledger]).stdout, /nothing new/);
  lifecycle(f.db, ev('state.disable', 'state', { generation: 1, reason: 'operator' }, { ts: at(20) }));
  fs.appendFileSync(file, '{"v":1,"id":99,"torn');
  const ex = f.cli(['export', f.ledger]);
  assert.equal(ex.status, 0, ex.stderr);
  const now = fs.readFileSync(file, 'utf8');
  assert.ok(now.startsWith(first), 'the earlier bytes are untouched');
  const rows = lines(file).map((l) => JSON.parse(l));
  assert.equal(rows.length, f.db.prepare('SELECT count(*) c FROM events').get().c);
  assert.equal(rows.at(-1).kind, 'state.disable');
  assert.equal(rows.at(-1).prev, rows.at(-2).hash);
  const other = fixture();
  const diverged = other.cli(['export', f.ledger]);
  assert.equal(diverged.status, 1);
  assert.match(diverged.stderr, /another database or an older copy/);
});

test('LG5 backup writes a verified 0600 copy and keeps the newest 10', () => {
  const f = fixture();
  const dir = path.join(f.home, '.himmel', 'backups', 'state');
  for (let i = 0; i < 12; i++) {
    const r = f.cli(['backup'], { HIMMEL_STATE_NOW: `2026-12-01T${String(10 + i).padStart(2, '0')}:00:00.000Z` });
    assert.equal(r.status, 0, r.stderr);
  }
  const names = fs.readdirSync(dir).sort();
  assert.equal(names.length, 10);
  assert.equal(names[0], 'himmel-state-20261201T120000Z.db');
  assert.equal(names.at(-1), 'himmel-state-20261201T210000Z.db');
  assert.equal(fs.statSync(path.join(dir, names.at(-1))).mode & 0o777, 0o600);
  const copy = new DatabaseSync(path.join(dir, names.at(-1)), { readOnly: true });
  assert.equal(M.verifyChain(copy).ok, true);
  assert.equal(copy.prepare('SELECT count(*) c FROM events').get().c, f.db.prepare('SELECT count(*) c FROM events').get().c);
  copy.close();
});

test('LG6 a live table changed outside the reducers is a difference, not a pass', () => {
  const f = fixture();
  assert.equal(f.cli(['export', f.ledger]).status, 0);
  f.db.exec("UPDATE tickets SET leg='ROGUE' WHERE key='PROJ-1'");
  const rb = f.cli(['rebuild', f.ledger]);
  assert.equal(rb.status, 1);
  assert.match(rb.stdout, /^tickets: 1 rows, 2 differences/m);
  assert.match(rb.stdout, /only_live: .*ROGUE/);
  assert.match(rb.stdout, /1 differences|2 differences/);
});

test('LG7 a live database ahead of its export is told to export first, not reported as a diff', () => {
  const f = fixture();
  assert.equal(f.cli(['export', f.ledger]).status, 0);
  lifecycle(f.db, ev('state.disable', 'state', { generation: 1, reason: 'operator' }, { ts: at(20) }));
  const rb = f.cli(['rebuild', f.ledger]);
  assert.equal(rb.status, 1);
  assert.match(rb.stderr, /run himmel-state export first/);
  const g = fixture();
  assert.equal(g.cli(['backup']).status, 0);
  lifecycle(g.db, ev('state.disable', 'state', { generation: 1, reason: 'operator' }, { ts: at(20) }));
  assert.equal(g.cli(['export', g.ledger]).status, 0);
  g.db.close();
  const dir = path.join(g.home, '.himmel', 'backups', 'state');
  fs.copyFileSync(path.join(dir, fs.readdirSync(dir)[0]), g.dbPath);
  for (const s of ['-wal', '-shm']) fs.rmSync(g.dbPath + s, { force: true });
  const older = g.cli(['rebuild', g.ledger]);
  assert.equal(older.status, 1, older.stdout + older.stderr);
  assert.match(older.stdout, /1 exported events past the end of the live database/);
});

test('LG10 a second export while one holds the lock writes nothing', () => {
  const f = fixture();
  const fd = fs.openSync(path.join(f.root, 'export.lock'), 'w', 0o600);
  assert.equal(spawnSync('flock', ['-n', '3'], { stdio: ['ignore', 'ignore', 'ignore', fd] }).status, 0);
  const busy = f.cli(['export', f.ledger]);
  assert.equal(busy.status, 1);
  assert.match(busy.stderr, /another export is running/);
  assert.equal(fs.existsSync(f.ledger), false);
  fs.closeSync(fd);
  assert.equal(f.cli(['export', f.ledger]).status, 0, 'control: the same export runs once the lock is free');
});

test('LG9 the hourly runner backs up then exports, and a failed export raises an alert instead of clearing it', () => {
  const f = fixture();
  const bucket = path.join(SCRATCH, `bucket${seq}`);
  fs.mkdirSync(bucket);
  const run = () => spawnSync('bash', [path.join(STATE, 'state-ledger.sh'), 'run'], {
    env: { ...f.env, HIMMEL_TEST_FIXTURE: '1', LEDGER_CLI: CLI, HIMMEL_BUCKET_DIR: bucket, CADENCE_ALERT_SEND_CMD: 'true' }, encoding: 'utf8',
  });
  const ok = run();
  assert.equal(ok.status, 0, ok.stderr);
  assert.equal(fs.readdirSync(path.join(f.home, '.himmel', 'backups', 'state')).length, 1);
  assert.equal(lines(ledgerFile(path.join(bucket, 'state-ledger'))).length, f.db.prepare('SELECT count(*) c FROM events').get().c);
  const heads = fs.readFileSync(path.join(f.home, '.himmel', 'state', 'state-ledger.log'), 'utf8').split('\n').filter((l) => l.startsWith('== '));
  assert.equal(heads.length, 2);
  for (const [i, kind] of ['backup', 'export'].entries()) {
    assert.match(heads[i], new RegExp(`^== v=1 ts=\\d{4}-\\d{2}-\\d{2}T[\\d:]{8}Z host=\\S+ source=state-ledger kind=${kind} rc=0$`));
  }
  lifecycle(f.db, ev('state.disable', 'state', { generation: 1, reason: `token ${SECRET} was pasted` }, { ts: at(20) }));
  const bad = run();
  assert.equal(bad.status, 1);
  assert.match(bad.stderr, /FAILED export rc=4/);
  const sent = path.join(f.home, '.himmel', 'state', 'cadence-alert-sent');
  assert.equal(fs.readdirSync(sent).filter((n) => n.startsWith('state-ledger.')).length, 1, 'one alert was raised');
  const g = fixture();
  const early = spawnSync('bash', [path.join(STATE, 'state-ledger.sh'), 'run'], {
    env: { ...g.env, HIMMEL_TEST_FIXTURE: '0', LEDGER_CLI: CLI, HIMMEL_BUCKET_DIR: bucket, CADENCE_ALERT_SEND_CMD: 'true' }, encoding: 'utf8',
  });
  assert.equal(early.status, 1);
  assert.equal(fs.readdirSync(path.join(g.home, '.himmel', 'state', 'cadence-alert-sent')).filter((n) => n.startsWith('state-ledger.')).length, 1, 'a failure before the first step alerts too');
});

test('LG11 health reports an export that belongs to another database', () => {
  const f = fixture();
  const off = (reason) => ev('state.disable', 'state', { generation: 1, reason }, { ts: at(20) });
  lifecycle(f.db, off('first'));
  assert.equal(f.cli(['export', f.ledger]).status, 0);
  assert.equal(JSON.parse(f.cli(['health', f.ledger]).stdout).export_diverged, false);
  const other = fixture();
  lifecycle(other.db, off('second'));
  const h = JSON.parse(other.cli(['health', f.ledger]).stdout);
  assert.equal(h.export_ahead, false);
  assert.equal(h.export_diverged, true);
});

test('LG12 a ledger directory aliased into the database directory is refused', () => {
  const f = fixture();
  const alias = path.join(SCRATCH, `alias${seq}`);
  fs.symlinkSync(f.root, alias);
  const ex = f.cli(['export', alias]);
  assert.equal(ex.status, 2, ex.stderr);
  assert.match(ex.stderr, /overlaps the state database directory/);
});

test('LG13 a symlinked day file is refused and its target is left alone', () => {
  const f = fixture();
  const target = path.join(SCRATCH, `outside${seq}`);
  fs.writeFileSync(target, 'unfinished line');
  fs.mkdirSync(f.ledger);
  fs.symlinkSync(target, path.join(f.ledger, 'events-2026-12-01.jsonl'));
  const ex = f.cli(['export', f.ledger]);
  assert.equal(ex.status, 2, ex.stderr);
  assert.match(ex.stderr, /is not a regular file/);
  assert.equal(fs.readFileSync(target, 'utf8'), 'unfinished line');
});

test('LG8 health reports the chain, the export lag, the last exported kind and the backup age', () => {
  const f = fixture();
  const h0 = JSON.parse(f.cli(['health', f.ledger]).stdout);
  assert.equal(h0.db_present, true);
  assert.equal(h0.chain_ok, true);
  assert.equal(h0.exported_id, null);
  assert.ok(h0.lag_seconds > 3600, 'the fixture events are old and unexported');
  assert.equal(h0.newest_backup, null);
  assert.equal(f.cli(['export', f.ledger]).status, 0);
  assert.equal(f.cli(['backup']).status, 0);
  const h1 = JSON.parse(f.cli(['health', f.ledger]).stdout);
  assert.equal(h1.lag_seconds, 0);
  assert.equal(h1.exported_kind, 'shadow.explain');
  assert.ok(h1.backup_age_seconds < 60);
  f.db.close();
  const raw = new DatabaseSync(f.dbPath);
  raw.exec('DROP TRIGGER events_no_update');
  raw.exec("UPDATE events SET subject='tampered' WHERE id=3");
  raw.close();
  const h2 = JSON.parse(f.cli(['health', f.ledger]).stdout);
  assert.equal(h2.chain_ok, false);
  assert.equal(h2.first_bad, 3);
  fs.rmSync(f.dbPath);
  for (const s of ['-wal', '-shm']) fs.rmSync(f.dbPath + s, { force: true });
  const h3 = JSON.parse(f.cli(['health', f.ledger]).stdout);
  assert.equal(h3.db_present, false);
  assert.equal(h3.exported_kind, 'shadow.explain');
});
