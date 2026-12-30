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

test('a NO-GO with no line that says why opens on its first note', (t) => {
  const f = fixture(t);
  f.ok('himmel-state.mjs', 'enable');
  paper(f.store, 'q1', 'judge', { body: ['note: the list is empty', 'note: an aside'] });
  f.ok('verdicts.mjs', 'import', f.store);
  assert.deepEqual(JSON.parse(f.ok('verdicts.mjs', 'head', HEAD))[0].points, [{ kind: 'why', text: 'the list is empty', state: 'open' }]);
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
  const imported = f.run('verdicts.mjs', 'import', f.store);
  assert.notEqual(imported.status, 0);
  assert.match(imported.stderr, /himmel-state migrate/);
});

test('write-verdict adds the row together with the paper', (t) => {
  const f = fixture(t);
  f.ok('himmel-state.mjs', 'enable');
  const scratch = `/tmp/claude-${process.getuid()}`;
  fs.mkdirSync(scratch, { recursive: true, mode: 0o700 });
  const evidence = fs.mkdtempSync(path.join(scratch, 'verdicts-test.'));
  t.after(() => fs.rmSync(evidence, { recursive: true, force: true }));
  fs.writeFileSync(path.join(evidence, 'e.md'), 'class: other\nclass-reason: made up\nnote: the list is empty\n');
  const writer = path.join(state, '..', 'handover', 'chief-kit', 'write-verdict.sh');
  const env = { ...f.env, HANDOVER_DIR: f.store, USER_SLUG: 'tuser' };
  const r = spawnSync('bash', [writer, 'q9', 'NO-GO', HEAD, '--branch', 'feat/made-up', '--evidence-file', path.join(evidence, 'e.md'), '--model', 'made-up-model', '--effort', 'high'],
    { env, encoding: 'utf8' });
  assert.equal(r.status, 0, r.stderr);
  assert.doesNotMatch(r.stderr, /database row/);
  const file = fs.realpathSync(r.stdout.trim());
  assert.deepEqual(f.q('SELECT qid, verdict, head, branch, path FROM verdicts'), [{ qid: 'q9', verdict: 'NO-GO', head: HEAD, branch: 'feat/made-up', path: file }]);
});
