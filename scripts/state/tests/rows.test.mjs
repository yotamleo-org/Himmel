// Promise: a question is a row written without the feed's lease, one claim wins, nothing secret or oversized is stored, export and rebuild agree, and a worktree cannot migrate the live database.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import crypto from 'node:crypto';
import { spawn, spawnSync, execFileSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import * as D from '../db.mjs';
import { main } from '../himmel-state.mjs';

const STATE = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const CLI = path.join(STATE, 'himmel-state.mjs');
const BASE = path.join(os.userInfo().homedir, 'himmel_tmp');
fs.mkdirSync(BASE, { recursive: true, mode: 0o700 });
const SCRATCH = fs.mkdtempSync(path.join(BASE, 'state-rows.'));
process.on('exit', () => fs.rmSync(SCRATCH, { recursive: true, force: true }));
const HEAD = execFileSync('git', ['-C', STATE, 'rev-parse', 'HEAD'], { encoding: 'utf8' }).trim();
const ASKER = 'mcp:launch:135b5cc8752571e68818b1de18c0c0ffcbed807d95789106113050f5ec8dd63a';
let seq = 0;

const ONLY_001 = path.join(SCRATCH, 'schema1');
fs.mkdirSync(ONLY_001);
fs.copyFileSync(path.join(STATE, 'schema', '001-v1.sql'), path.join(ONLY_001, '001-v1.sql'));

function sandbox({ pending = false } = {}) {
  const root = path.join(SCRATCH, `r${++seq}`);
  const home = path.join(root, 'home');
  const dbDir = path.join(root, 'state');
  fs.mkdirSync(home, { recursive: true, mode: 0o700 });
  const env = { PATH: process.env.PATH, HOME: home, HIMMEL_TMP_ROOT: SCRATCH, HIMMEL_STATE_DB_DIR: dbDir };
  const cli = (...args) => spawnSync(process.execPath, [CLI, ...args], { env, encoding: 'utf8' });
  const ok = (...args) => { const r = cli(...args); assert.equal(r.status, 0, r.stderr + r.stdout); return r.stdout; };
  const row = (op, a) => cli('row', op, JSON.stringify(a));
  const rowOk = (op, a) => JSON.parse(ok('row', op, JSON.stringify(a)));
  const dbPath = path.join(dbDir, 'himmel-state.db');
  Object.assign(process.env, env);
  if (pending) {
    fs.mkdirSync(dbDir, { mode: 0o700 });
    const db = D.openWriter(dbPath, { create: true });
    D.migrate(db, { dir: ONLY_001 });
    D.transact(db, (tx) => tx.append({ kind: 'state.enable', subject: 'state', actor: 't', actor_role: 'system', trust: 'system', body: { generation: 1, scopes: [] } }), { lifecycle: true });
    db.close();
  } else ok('enable');
  const events = () => { const db = D.openReader(dbPath); try { return db.prepare('SELECT count(*) c FROM events').get().c; } finally { db.close(); } };
  return { env, cli, ok, row, rowOk, root, home, dbPath, events };
}

const ask = (text, extra = {}) => ({ type: 'question', actor: ASKER, role: 'worker', level: 1, data: { asker: ASKER, text, ...extra } });

test('Q1 an asked question is listed with the time it was opened; asked again it is the same row', () => {
  const s = sandbox();
  const { id } = s.rowOk('open', ask('which port?', { recommendation: 'keep it' }));
  assert.match(id, /^q-[0-9]+$/);
  assert.deepEqual(s.rowOk('open', ask('which port?', { recommendation: 'keep it' })), { id, existing: true });
  const [r] = JSON.parse(s.ok('row', 'list', '{"type":"question"}'));
  assert.deepEqual([r.id, r.state, r.level, r.body.text], [id, 'open', 1, 'which port?']);
  assert.ok(Date.parse(r.opened));
});

test('Q2 a question and an answer with a line break, asked and given again, stay one row and one answer', () => {
  const s = sandbox();
  const { id } = s.rowOk('open', ask('which\nport?'));
  assert.deepEqual(s.rowOk('open', ask('which\nport?')), { id, existing: true });
  const answer = { id, actor: 'chief-t', role: 'chief', data: { answer: 'keep\nit' } };
  s.rowOk('answer', answer);
  const before = s.events();
  assert.equal(s.rowOk('answer', answer).existing, true);
  assert.equal(s.events(), before);
  assert.equal(JSON.parse(s.ok('row', 'list', '{"type":"question"}')).length, 1);
});

test('Q3 of two claims at one moment one wins and the other exits 4 naming the holder', async () => {
  const s = sandbox();
  const { id } = s.rowOk('open', ask('two takers?'));
  const claim = (actor) => new Promise((res) => {
    const p = spawn(process.execPath, [CLI, 'row', 'claim', JSON.stringify({ id, actor, role: 'worker' })], { env: s.env });
    let err = '';
    p.stderr.on('data', (d) => { err += d; });
    p.on('exit', (code) => res({ code, err, actor }));
  });
  const both = await Promise.all([claim('thread-a'), claim('thread-b')]);
  assert.deepEqual(both.map((r) => r.code).sort(), [0, 4], both.map((r) => r.err).join());
  const winner = both.find((r) => r.code === 0).actor;
  assert.match(both.find((r) => r.code === 4).err, new RegExp(`held by ${winner}`));
  const other = s.row('answer', { id, actor: 'thread-c', role: 'chief', data: { answer: 'mine' } });
  assert.equal(other.status, 4, other.stderr);
  s.rowOk('answer', { id, actor: winner, role: 'worker', data: { answer: 'taken' } });
});

test('Q4 claim, release, claim ends claimed', () => {
  const s = sandbox();
  const { id } = s.rowOk('open', ask('again?'));
  const who = { id, actor: 'thread-a', role: 'worker' };
  for (const op of ['claim', 'release', 'claim']) s.rowOk(op, who);
  const [r] = JSON.parse(s.ok('row', 'list', JSON.stringify({ id })));
  assert.deepEqual([r.state, r.owner], ['claimed', 'thread-a']);
});

test('Q5 a secret shape or more than 1000 characters is refused and writes no event', () => {
  const s = sandbox();
  const secret = `ghp_${crypto.randomBytes(24).toString('base64').replace(/[^A-Za-z0-9]/g, 'a')}${'Q7'.repeat(8)}`.slice(0, 40);
  const { id } = s.rowOk('open', ask('a clean one'));
  const before = s.events();
  for (const bad of [`use ${secret} here`, 'x'.repeat(1001)]) {
    const a = s.row('open', ask(bad));
    assert.equal(a.status, 1, a.stderr);
    const b = s.row('answer', { id, actor: 'chief-t', role: 'chief', data: { answer: bad } });
    assert.equal(b.status, 1, b.stderr);
    assert.ok(!`${a.stderr}${b.stderr}`.includes(secret));
  }
  assert.equal(s.events(), before);
  s.ok('export', path.join(s.root, 'ledger'));
});

test('Q5b a secret as the writer, a nested text and a rewritten asker are refused or ignored; two askers get two rows', () => {
  const s = sandbox();
  const secret = `ghp_${crypto.randomBytes(30).toString('hex').slice(0, 36)}`;
  const { id } = s.rowOk('open', ask('same words'));
  const before = s.events();
  assert.equal(s.row('claim', { id, actor: secret, role: 'worker' }).status, 1);
  assert.equal(s.row('open', ask('short', { context: ['x'.repeat(2000)] })).status, 1);
  assert.equal(s.events(), before);
  assert.notEqual(s.rowOk('open', { ...ask('same words'), actor: 'thread-b' }).id, id);
  s.rowOk('answer', { id, actor: 'chief-t', role: 'chief', data: { answer: 'yes', asker: 'thread-x' } });
  assert.equal(JSON.parse(s.ok('row', 'list', JSON.stringify({ id })))[0].body.asker, ASKER);
  assert.equal(s.cli('migrate', 'pendng').status, 2);
});

test('Q6 200 rows and a real head export with the real scanner and rebuild with zero differences', () => {
  const s = sandbox();
  Object.assign(process.env, s.env);
  const db = D.openWriter(s.dbPath);
  const write = (op, a) => D.writeRow(db, op, a, { check: () => {} });
  assert.throws(() => D.writeRow(db, 'open', ask('no scan')), /needs its secret check/);
  const line = { actor: ASKER, role: 'chief', data: { what: 'a line', place: 'front', owner: ASKER, why: 'test' } };
  assert.throws(() => D.writeLine(db, line), /needs its secret check/);
  for (const bad of [() => D.writeRow(db, 'open', ask('late scan'), { check: async () => {} }), () => D.writeLine(db, line, { check: async () => {} })]) assert.throws(bad, /must finish before/);
  for (let i = 0; i < 200; i++) {
    const { id } = write('open', ask(`question ${i}`, { head_sha: HEAD }));
    if (i % 2) write('claim', { id, actor: 'chief-t', role: 'chief' });
    if (i % 3 === 0) write('answer', { id, actor: 'chief-t', role: 'chief', data: { answer: `yes ${i}` } });
    if (i % 9 === 0) write('miss', { id, actor: 'line-pass', role: 'cron' });
    if (i % 6 === 0) write('deliver', { id, actor: 'line-pass', role: 'cron' });
  }
  db.close();
  const ledger = path.join(s.root, 'ledger');
  s.ok('export', ledger);
  const text = fs.readdirSync(ledger).map((f) => fs.readFileSync(path.join(ledger, f), 'utf8')).join('');
  assert.ok(text.includes(HEAD) && !text.includes('"source_key":"row-'));
  const out = s.ok('rebuild', ledger);
  assert.match(out, /rows: 200 rows, 0 differences/);
  assert.match(out, /zero differences/);
});

test('Q7 a row written during a feed run leaves the lease and the run writes on', () => {
  const s = sandbox();
  Object.assign(process.env, s.env);
  const db = D.openWriter(s.dbPath);
  const generation = Number(db.prepare("SELECT value FROM meta WHERE key='generation'").get().value);
  D.acquireLease(db, 'run-1');
  s.rowOk('open', ask('during the feed?'));
  s.ok('go-step', 'set', 'PROJ-1', '7', HEAD, 'ready');
  const r = D.write(db, [{ kind: 'ticket.record', subject: 'PROJ-1', actor: 'f', actor_role: 'ingest', trust: 'claim', body: { key: 'PROJ-1', state: 'live', record_present: 1 } }], { fence: { generation, run: 'run-1' } });
  assert.equal(r.skipped, undefined);
  db.close();
});

test('Q8 with the database disabled go-step set, open and claim exit non-zero', () => {
  const s = sandbox();
  const { id } = s.rowOk('open', ask('before'));
  s.ok('disable');
  assert.equal(s.cli('go-step', 'set', 'PROJ-1', '7', HEAD, 'ready').status, 1);
  assert.equal(s.row('open', ask('after')).status, 9);
  assert.equal(s.row('claim', { id, actor: 'a', role: 'worker' }).status, 9);
});

test('Q9 with the migration pending go-step records, a row exits 9 and the feed still writes', () => {
  const s = sandbox({ pending: true });
  assert.ok(JSON.parse(s.ok('go-step', 'set', 'PROJ-1', '7', HEAD, 'go-signed')).event_id);
  const r = s.row('open', ask('too early'));
  assert.equal(r.status, 9, r.stderr);
  assert.match(r.stderr, /message/);
  const db = D.openWriter(s.dbPath);
  D.acquireLease(db, 'run-1');
  const w = D.write(db, [{ kind: 'ticket.record', subject: 'PROJ-1', actor: 'f', actor_role: 'ingest', trust: 'claim', body: { key: 'PROJ-1', state: 'live', record_present: 1 } }], { fence: { generation: 1, run: 'run-1' } });
  assert.equal(w.skipped, undefined);
  db.close();
});

test('Q10 the third way refuses another kind and a cache write', () => {
  const s = sandbox();
  Object.assign(process.env, s.env);
  const db = D.openWriter(s.dbPath);
  const ev = { kind: 'state.disable', subject: 'state', actor: 't', actor_role: 'system', trust: 'system', body: { generation: 1 } };
  assert.throws(() => D.transact(db, (tx) => tx.append(ev), { rows: true }), (e) => e.code === 'bad-call');
  assert.throws(() => D.transact(db, (tx) => tx.cache('DELETE FROM cache_meta'), { rows: true }), (e) => e.code === 'cache-only');
  db.close();
});

test('Q11 migrate and enable from a worktree refuse the live database, the primary checkout migrates it', () => {
  const home = path.join(SCRATCH, 'live-home');
  const worktree = path.join(SCRATCH, 'wt');
  const primary = path.join(SCRATCH, 'primary');
  fs.mkdirSync(path.join(home, '.himmel', 'state', 'db'), { recursive: true, mode: 0o700 });
  fs.mkdirSync(worktree);
  fs.writeFileSync(path.join(worktree, '.git'), 'gitdir: elsewhere\n');
  fs.mkdirSync(path.join(primary, '.git'), { recursive: true });
  const saved = { home: D.hooks.home, checkout: D.hooks.checkout, env: process.env.HOME };
  delete process.env.HIMMEL_STATE_DB_DIR;
  process.env.HOME = home;
  D.hooks.home = () => home;
  try {
    const dbPath = path.join(home, '.himmel', 'state', 'db', 'himmel-state.db');
    assert.equal(main(['migrate', 'pending']), 0);
    assert.equal(fs.existsSync(dbPath), false);
    const db = D.openWriter(dbPath, { create: true });
    D.migrate(db, { dir: ONLY_001 });
    db.close();
    D.hooks.checkout = () => worktree;
    for (const argv of [['migrate'], ['enable'], ['migrate', 'pending']]) assert.throws(() => main(argv), /worktree/, argv.join(' '));
    D.hooks.checkout = () => primary;
    assert.equal(main(['migrate', 'pending']), 0);
    const backups = path.join(home, '.himmel', 'backups', 'state');
    const kept = fs.readdirSync(backups).filter((f) => f.startsWith('pre-migrate-'));
    assert.equal(kept.length, 1);
    const old = D.openReader(path.join(backups, kept[0]));
    assert.equal(old.prepare("SELECT value FROM meta WHERE key='schema_version'").get().value, '1');
    old.close();
  } finally {
    D.hooks.home = saved.home;
    D.hooks.checkout = saved.checkout;
    process.env.HOME = saved.env;
  }
});

test('Q13 a change that names an older event is refused, and only one answer stands', () => {
  const s = sandbox();
  const { id } = s.rowOk('open', ask('stale?'));
  const answered = s.rowOk('answer', { id, actor: 'chief-t', role: 'chief', data: { answer: 'yes' } });
  assert.equal(s.row('deliver', { id, actor: 'line-pass', role: 'cron', prev: answered.event_id - 1 }).status, 4);
  assert.equal(s.row('answer', { id, actor: 'other', role: 'worker', data: { answer: 'no' } }).status, 4);
  s.rowOk('deliver', { id, actor: 'line-pass', role: 'cron', prev: answered.event_id });
  assert.equal(s.row('claim', { id, actor: 'a', role: 'worker' }).status, 4);
});

const line = (data, extra = {}) => ({ actor: 'chief-t', role: 'chief', data: { why: 'Yotam said so', ...data }, ...extra });
const linesOf = (s) => JSON.parse(s.ok('row', 'list', '{"type":"line"}'));
const inFront = (s) => linesOf(s).filter((r) => r.state === 'front').sort((a, b) => a.body.rank - b.body.rank).map((r) => r.id);

test('L1 a sixth line can go in front and only an explicit step back sends another behind', () => {
  const s = sandbox();
  const behind = s.rowOk('line', line({ what: 'waiting', place: 'behind', owner: 'lead' })).id;
  const ids = [1, 2, 3, 4, 5].map((i) => s.rowOk('line', line({ what: `thing ${i}`, place: 'front', owner: 'lead' })).id);
  const before = s.events();
  const sixth = line({ what: 'new thing', place: 'front', owner: 'lead', rank: '1' });
  const refused = s.row('line', { ...sixth, back: behind });
  assert.equal(refused.status, 4, refused.stderr);
  for (const id of ids) assert.ok(refused.stderr.includes(id), refused.stderr);
  assert.equal(s.events(), before);
  const added = s.rowOk('line', sixth);
  assert.deepEqual(inFront(s), [added.id, ...ids]);
  const next = s.rowOk('line', { ...sixth, back: ids[2] });
  assert.deepEqual(inFront(s), [next.id, added.id, ids[0], ids[1], ids[3], ids[4]]);
  const at = (id) => { const r = linesOf(s).find((x) => x.id === id); return [r.state, r.body.rank, r.owner, r.body.owner]; };
  assert.deepEqual(at(ids[2]), ['behind', 1, 'lead', undefined]);
  assert.deepEqual(at(behind), ['behind', 2, 'lead', undefined]);
});

test('L2 the log gives each write once, with who, why and every line before and after', () => {
  const s = sandbox();
  const a = s.rowOk('line', line({ what: 'first', place: 'front', owner: 'lead', tickets: '' })).id;
  const b = s.rowOk('line', line({ what: 'second', place: 'front', owner: 'lead' })).id;
  const moved = s.rowOk('line', line({ rank: '1', sentence: 'started', why: 'it is urgent' }, { id: b }));
  assert.deepEqual(s.rowOk('line', line({ rank: '1' }, { id: b })), { id: b, place: 'front', rank: 1, existing: true });
  s.rowOk('line', line({ place: 'parked', reverses: String(moved.event_id) }, { id: a }));
  const log = JSON.parse(s.ok('row', 'log', JSON.stringify({ type: 'line', id: a })));
  assert.deepEqual(log.map((w) => [w.actor, w.role, w.why]), [['chief-t', 'chief', 'Yotam said so'], ['chief-t', 'chief', 'it is urgent'], ['chief-t', 'chief', 'Yotam said so']]);
  assert.equal(log[0].changes[0].before, null);
  assert.equal(log[1].event_id, moved.event_id);
  assert.deepEqual(log[1].changes.map((c) => [c.id, c.before.rank, c.after.rank]), [[b, 2, 1], [a, 1, 2]]);
  assert.ok(log[1].changes[0].after.sentence_at);
  assert.equal(log[2].reverses, String(moved.event_id));
  assert.deepEqual([log[2].changes[0].before.place, log[2].changes[0].after.place, log[2].changes[0].after.what], ['front', 'parked', 'first']);
});

test('L3 a line takes no question verb, no missing why and no secret', () => {
  const s = sandbox();
  const { id } = s.rowOk('line', line({ what: 'one', place: 'front', owner: 'lead' }));
  const before = s.events();
  const who = { id, actor: 'a', role: 'worker' };
  assert.equal(s.row('claim', who).status, 1);
  assert.equal(s.row('answer', { ...who, data: { answer: 'x' } }).status, 1);
  assert.equal(s.row('open', { type: 'line', actor: 'a', role: 'worker', data: { text: 'x' } }).status, 1);
  assert.equal(s.row('line', { actor: 'a', role: 'worker', id, data: { place: 'parked' } }).status, 1);
  assert.equal(s.row('line', line({ place: 'nowhere' }, { id })).status, 1);
  assert.equal(s.row('line', line({ sentence: `ghp_${crypto.randomBytes(30).toString('hex').slice(0, 36)}` }, { id })).status, 1);
  assert.equal(s.events(), before);
});

test('legacy non-line ownership stays in the body through claim and replay', () => {
  const s = sandbox();
  const { id } = s.rowOk('open', ask('who reviews?', { owner: 'legacy' }));
  const read = () => s.rowOk('list', { id })[0];
  assert.equal(read().owner, null);
  assert.equal(read().body.owner, 'legacy');
  s.rowOk('claim', { id, actor: 'chief-a', role: 'chief' });
  s.rowOk('answer', { id, actor: 'chief-a', role: 'chief', data: { answer: 'yes' } });
  assert.equal(read().owner, 'chief-a');
  assert.equal(read().body.owner, 'legacy');
  const ledger = path.join(s.root, 'ledger');
  s.ok('export', ledger);
  assert.match(s.ok('rebuild', ledger), /zero differences/);
});

test('L5 an import of many lines carries one time, so no moment shows a part of it', () => {
  const s = sandbox();
  s.rowOk('line', { actor: 'chief-t', role: 'chief', data: Array.from({ length: 40 }, (_, i) => ({ what: `thing ${i}`, place: 'front', owner: 'lead', why: 'import' })) });
  const log = JSON.parse(s.ok('row', 'log', JSON.stringify({ type: 'line' })));
  assert.equal(log.length, 40);
  assert.equal(new Set(log.map((w) => w.ts)).size, 1);
});

test('L4 lines export and rebuild with zero differences', () => {
  const s = sandbox();
  const a = s.rowOk('line', line({ what: 'one', place: 'front', owner: 'lead', tickets: 'PROJ-1,PROJ-2' })).id;
  s.rowOk('line', line({ what: 'two', place: 'front', owner: 'lead', rank: '1' }));
  s.rowOk('line', line({ place: 'dropped', owner: 'other' }, { id: a }));
  const ledger = path.join(s.root, 'ledger');
  s.ok('export', ledger);
  const out = s.ok('rebuild', ledger);
  assert.match(out, /rows: 2 rows, 0 differences/);
  assert.match(out, /zero differences/);
});
