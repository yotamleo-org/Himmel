// Promise: every judge paper has one database row that says what its file says, the writer adds it with the file, and a head is found in one query.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import * as D from '../db.mjs';

const state = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const base = path.join(os.userInfo().homedir, 'himmel_tmp');
fs.mkdirSync(base, { recursive: true, mode: 0o700 });
const HEAD = 'a'.repeat(40);
const NEXT = 'b'.repeat(40);

function fixture(t) {
  const scratch = fs.mkdtempSync(path.join(base, 'state-verdicts.'));
  t.after(() => fs.rmSync(scratch, { recursive: true, force: true }));
  const root = path.join(scratch, 'db'), home = path.join(scratch, 'home'), store = path.join(scratch, 'papers');
  for (const d of [root, home, store]) fs.mkdirSync(d, { mode: 0o700 });
  const env = { PATH: process.env.PATH, HOME: home, HIMMEL_TMP_ROOT: scratch, HIMMEL_STATE_DB_DIR: root, TICKET_STATUS_STATE_DIR: home };
  const run = (script, ...args) => spawnSync(process.execPath, [path.join(state, script), ...args], { env, encoding: 'utf8' });
  const ok = (script, ...args) => { const r = run(script, ...args); assert.equal(r.status, 0, r.stderr + r.stdout); return r.stdout; };
  const file = path.join(root, 'himmel-state.db');
  const q = (sql, ...p) => { const db = D.openReader(file); try { return db.prepare(sql).all(...p).map((r) => ({ ...r })); } finally { db.close(); } };
  return { scratch, root, home, store, env, run, ok, q };
}

function paper(store, qid, name, { answer = 'NO-GO', head = HEAD, at = '2026-01-02T03:04:05Z', header = ['pr: 7', 'branch: feat/made-up', 'model: made-up-model'], body = [] } = {}) {
  const dir = path.join(store, qid);
  fs.mkdirSync(dir, { recursive: true });
  const file = path.join(dir, `${name}.md`);
  fs.writeFileSync(file, [`# VERDICT ${qid} - ${name}`, '', 'writer-session: s', `written-at: ${at}`, '', '## Verdict', '', `**${answer}** for head \`${head}\`.`, '', ...header, '', ...body, ''].join('\n'));
  return file;
}

test('the import makes one row per paper, skips unchanged ones and drops removed ones', (t) => {
  const f = fixture(t);
  f.ok('himmel-state.mjs', 'enable');
  const first = paper(f.store, 'q1', 'judge', { body: ['finding: src/list.js:4', 'note: WHY NO-GO: the list is empty', 'note: smallest repair: fill it', 'note: an aside', 'leftover: ACME-12 the second list', 'leftover: the UTF-8 case'] });
  paper(path.join(f.store, '..', 'other'), 'q3', 'judge', { at: '2026-01-09T00:00:00Z' });
  paper(f.store, 'q2', 'judge', { answer: 'GO', head: NEXT, at: '2026-01-03T00:00:00Z', header: ['pr: 7'], body: ['finding: src/list.js:9'] });
  assert.deepEqual(JSON.parse(f.ok('verdicts.mjs', 'import', f.store)), { written: 2, unchanged: 0, removed: 0 });
  assert.deepEqual(f.q('SELECT qid, name, pr, branch, head, verdict, model, written_at, path FROM verdicts WHERE qid=?', 'q1'),
    [{ qid: 'q1', name: 'judge', pr: 7, branch: 'feat/made-up', head: HEAD, verdict: 'NO-GO', model: 'made-up-model', written_at: '2026-01-02T03:04:05Z', path: first }]);
  const [old] = JSON.parse(f.ok('verdicts.mjs', 'head', HEAD));
  assert.deepEqual(old.points.map((p) => [p.kind, p.state]), [['place', 'closed'], ['why', 'closed'], ['repair', 'closed'], ['leftover', 'filed'], ['leftover', 'closed']]);
  f.ok('verdicts.mjs', 'import', path.join(f.scratch, 'other'));
  assert.deepEqual(JSON.parse(f.ok('verdicts.mjs', 'head', NEXT))[0].points.map((p) => p.state), ['open']);
  const [newest] = JSON.parse(f.ok('verdicts.mjs', 'head', NEXT));
  assert.equal(newest.verdict, 'GO');
  assert.deepEqual(JSON.parse(f.ok('verdicts.mjs', 'import', f.store)), { written: 0, unchanged: 2, removed: 0 });
  paper(f.store, 'q1', 'judge', { answer: 'GO', body: [] });
  fs.rmSync(path.join(f.store, 'q2'), { recursive: true });
  assert.deepEqual(JSON.parse(f.ok('verdicts.mjs', 'import', f.store)), { written: 1, unchanged: 0, removed: 1 });
  assert.deepEqual(f.q('SELECT qid, verdict, points FROM verdicts WHERE path LIKE ?', `${f.store}/%`), [{ qid: 'q1', verdict: 'GO', points: '[]' }]);
});

test('a paper replaced by a link loses its row', (t) => {
  const f = fixture(t);
  f.ok('himmel-state.mjs', 'enable');
  const file = paper(f.store, 'q1', 'judge');
  f.ok('verdicts.mjs', 'import', f.store);
  const elsewhere = path.join(f.scratch, 'elsewhere.md');
  fs.renameSync(file, elsewhere);
  fs.symlinkSync(elsewhere, file);
  assert.deepEqual(JSON.parse(f.ok('verdicts.mjs', 'import', f.store)), { written: 0, unchanged: 0, removed: 1 });
  assert.equal(f.q('SELECT * FROM verdicts').length, 0);
});

test('a paper whose folder is now a link loses its row', (t) => {
  const f = fixture(t);
  f.ok('himmel-state.mjs', 'enable');
  paper(f.store, 'q1', 'judge');
  f.ok('verdicts.mjs', 'import', f.store);
  const moved = path.join(f.scratch, 'moved');
  fs.renameSync(path.join(f.store, 'q1'), moved);
  fs.symlinkSync(moved, path.join(f.store, 'q1'));
  assert.deepEqual(JSON.parse(f.ok('verdicts.mjs', 'import', f.store)), { written: 0, unchanged: 0, removed: 1 });
});

test('a NO-GO with no line that says why opens on its first note', (t) => {
  const f = fixture(t);
  f.ok('himmel-state.mjs', 'enable');
  paper(f.store, 'q1', 'judge', { body: ['note: the list is empty', 'note: an aside'] });
  f.ok('verdicts.mjs', 'import', f.store);
  assert.deepEqual(JSON.parse(f.ok('verdicts.mjs', 'head', HEAD))[0].points, [{ kind: 'why', text: 'the list is empty', state: 'open' }]);
});

test('the list holds the newest paper of each pull request, and only a paper with a row can be read', (t) => {
  const f = fixture(t);
  f.ok('himmel-state.mjs', 'enable');
  const bucket = path.join(f.store, 'user', 'demo', 'verdicts');
  paper(bucket, 'q1', 'judge', { body: ['note: the list is empty'] });
  const newest = paper(bucket, 'q2', 'judge', { answer: 'GO', head: NEXT, at: '2026-01-03T00:00:00Z' });
  paper(bucket, 'go-pr-7', 'chief', { answer: 'GO', at: '2026-01-04T00:00:00Z' });
  f.ok('verdicts.mjs', 'import', bucket);
  assert.deepEqual(JSON.parse(f.ok('verdicts.mjs', 'list')).map((p) => [p.repo, p.pr, p.verdict, p.id]), [['demo', 7, 'GO', fs.realpathSync(newest)]]);
  assert.match(f.ok('verdicts.mjs', 'text', fs.realpathSync(newest)), /for head/);
  const other = path.join(f.scratch, 'other.md');
  fs.writeFileSync(other, 'not a paper');
  const refused = f.run('verdicts.mjs', 'text', other);
  assert.notEqual(refused.status, 0);
  assert.equal(refused.stdout, '');
  const at = fs.realpathSync(newest), moved = path.join(f.scratch, 'moved.md');
  fs.renameSync(at, moved);
  fs.symlinkSync(moved, at);
  assert.notEqual(f.run('verdicts.mjs', 'text', at).status, 0);
});

test('a cache reset empties the paper rows, the import fills them again and the ledger still replays', (t) => {
  const f = fixture(t);
  f.ok('himmel-state.mjs', 'enable');
  paper(f.store, 'q1', 'judge');
  f.ok('verdicts.mjs', 'import', f.store);
  const ledger = path.join(f.scratch, 'ledger');
  f.ok('himmel-state.mjs', 'export', ledger);
  assert.match(f.ok('himmel-state.mjs', 'rebuild', ledger), /zero differences/);
  f.ok('himmel-state.mjs', 'cache-reset');
  assert.equal(f.q('SELECT * FROM verdicts').length, 0);
  f.ok('verdicts.mjs', 'import', f.store);
  assert.equal(f.q('SELECT * FROM verdicts').length, 1);
});

test('without a database the writer call is quiet and the import says so', (t) => {
  const f = fixture(t);
  const file = paper(f.store, 'q1', 'judge');
  const added = f.run('verdicts.mjs', 'add', file);
  assert.deepEqual([added.status, added.stdout, added.stderr], [0, '', '']);
  assert.equal(fs.existsSync(path.join(f.root, 'himmel-state.db')), false);
  assert.equal(f.ok('verdicts.mjs', 'list'), 'null\n');
  assert.equal(f.ok('verdicts.mjs', 'numbers'), 'null\n');
  const imported = f.run('verdicts.mjs', 'import', f.store);
  assert.notEqual(imported.status, 0);
  assert.match(imported.stderr, /himmel-state migrate/);
});

test('the numbers count each judge answer once, by week, reason and model', (t) => {
  const f = fixture(t);
  f.ok('himmel-state.mjs', 'enable');
  const no = (cause, model = 'claude-opus-5-5') => ({ header: ['pr: 7', `model: ${model}`, ...(cause ? [`nogo-cause: ${cause}`] : [])] });
  const yes = (model) => ({ answer: 'GO', header: ['pr: 7', `model: ${model}`] });
  paper(f.store, 'q1', 'judge', { at: '2026-01-05T10:00:00Z', ...no('defect') });
  paper(f.store, 'q2', 'judge', { at: '2026-01-06T10:00:00Z', ...yes('chief:claude-opus-5-5 (read the diff)') });
  paper(f.store, 'q3', 'judge', { at: '2026-01-12T10:00:00Z', head: NEXT, ...no(null, 'unknown') });
  paper(f.store, 'q1', 'import-pr7-judge', { at: '2026-01-05T10:00:00Z', ...no('defect') });
  paper(f.store, 'lane-pr7', 'import-pr7-q1-judge', { at: '2026-01-05T10:00:00Z', ...no('defect') });
  paper(f.store, 'q7', 'lane', { at: '2026-01-05T11:00:00Z', ...no('defect') });
  paper(f.store, 'lane-pr7', 'import-pr7-q7', { at: '2026-01-05T11:00:00Z', ...no('defect') });
  paper(f.store, 'q2', 'bind-pr7-made-up', { at: '2026-01-07T10:00:00Z', ...yes('claude-opus-5-5') });
  paper(f.store, 'q2', 'delta-noop-made-up', { at: '2026-01-08T10:00:00Z', ...yes('claude-opus-5-5') });
  paper(f.store, 'q8', 'import-pr7-judge', { at: '2026-01-12T10:00:00Z', head: NEXT, ...no(null, 'unknown') });
  paper(f.store, 'q6', 'judge', { at: '2026-01-12T10:00:00Z', head: NEXT, ...no(null, 'unknown') });
  paper(f.store, 'go-pr-7', 'chief', { at: '2026-01-13T10:00:00Z', head: NEXT, ...yes('claude-opus-5-5') });
  paper(f.store, 'q5', 'judge', { at: '2026-01-14T10:00:00Z', head: NEXT, ...yes('auto-go') });
  const second = path.join(f.scratch, 'second');
  paper(second, 'q9', 'judge', { at: '2026-01-14T11:00:00Z', ...no(null, 'unknown') });
  paper(f.store, 'q9', 'import-pr7-judge', { at: '2026-01-14T11:00:00Z', ...no(null, 'unknown') });
  f.ok('verdicts.mjs', 'import', second);
  f.ok('verdicts.mjs', 'import', f.store);
  assert.deepEqual(JSON.parse(f.ok('verdicts.mjs', 'numbers')), {
    go: 1, nogo: 7,
    weeks: [{ from: '2026-01-12', go: 0, nogo: 5 }, { from: '2026-01-05', go: 1, nogo: 2 }],
    reasons: [{ cause: null, nogo: 5, flipped: 0 }, { cause: 'defect', nogo: 2, flipped: 2 }],
    models: [{ model: null, go: 0, nogo: 5 }, { model: 'claude-opus-5-5', go: 1, nogo: 2 }],
  });
});
