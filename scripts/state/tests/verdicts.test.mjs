// Promise: every judge paper has one database row that says what its file says, the writer adds it with the file, and a head is found in one query.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { DatabaseSync } from 'node:sqlite';
import * as D from '../db.mjs';
import { judgesDbFile, stateDbJudgesWatermark } from '../verdicts.mjs';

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

const TK = 'HIMMEL-';

function sessions(file) {
  const db = new DatabaseSync(file);
  db.exec(`CREATE TABLE IF NOT EXISTS orchestration_v2_projection_threads(thread_id TEXT PRIMARY KEY, title TEXT, updated_at TEXT, payload_json TEXT);
    CREATE TABLE IF NOT EXISTS orchestration_v2_projection_turn_items(thread_id TEXT, ordinal INTEGER, type TEXT, updated_at TEXT, payload_json TEXT)`);
  const at = (minute) => `2026-01-02T10:${String(minute).padStart(2, '0')}:00Z`;
  const session = (id, title, turns, { updated = 30, settled = true, override = null, relation = 'subagent', model = 'claude-opus-5-6' } = {}) => {
    db.prepare('INSERT OR REPLACE INTO orchestration_v2_projection_threads VALUES (?,?,?,?)').run(id, title, at(updated),
      JSON.stringify({ lineage: { relationshipToParent: relation }, settledAt: settled ? at(updated) : null, settledOverride: override, modelSelection: { model } }));
    db.prepare('DELETE FROM orchestration_v2_projection_turn_items WHERE thread_id=?').run(id);
    turns.forEach(([type, minute, text], n) => db.prepare('INSERT INTO orchestration_v2_projection_turn_items VALUES (?,?,?,?,?)').run(id, n, `${type}_message`, at(minute), JSON.stringify({ text })));
  };
  return { session, close: () => db.close(), at };
}

test('each answer of a judge session is one row without its text, and only new sessions are read again', (t) => {
  const f = fixture(t);
  f.ok('himmel-state.mjs', 'enable');
  paper(f.store, 'q1', 'judge', { at: '2026-01-02T10:05:00Z' });
  f.ok('verdicts.mjs', 'import', f.store);
  const file = path.join(f.scratch, 't3.sqlite');
  const s = sessions(file);
  s.session('one', 'Judge the made-up change', [['user', 6, `Judge ${TK}77, made-up order`], ['assistant', 7, 'looking'], ['assistant', 8, 'Two findings, made-up secret words.'], ['user', 9, 'repaired'], ['assistant', 10, '**None.**']]);
  s.session('two', 'judge 9060', [['user', 11, `ticket ${TK}78`], ['assistant', 12, '**GO**\n\nBlocking findings: none.']]);
  s.session('early', 'Judge an old one', [['user', 1, TK + '1'], ['assistant', 2, 'none']]);
  s.session('open', 'Judge a running one', [['user', 13, TK + '79'], ['assistant', 14, 'reading']], { settled: false, updated: 20 });
  s.session('marked', 'Judge a marked one', [['user', 13, TK + '82'], ['assistant', 14, 'none']], { settled: false, override: 'settled', updated: 21 });
  s.session('reopened', 'Judge a reopened one', [['user', 13, TK + '83'], ['assistant', 14, 'reading again']], { override: 'unsettled', updated: 21 });
  s.session('other', 'Judge a launched thread', [['user', 13, TK + '80'], ['assistant', 14, 'none']], { relation: 'root' });
  s.session('desk', 'the judges desk', [['user', 13, TK + '81'], ['assistant', 14, 'none']]);
  assert.deepEqual(JSON.parse(f.ok('verdicts.mjs', 'threads', file)), { written: 4 });
  const rows = () => f.q("SELECT path, pr, repo, branch, head, verdict, model, points FROM verdicts WHERE path LIKE 't3:%' ORDER BY written_at");
  const row = (at, pr, branch, verdict) => ({ path: `t3:${at}`, pr, repo: 'himmel', branch, head: null, verdict, model: 'claude-opus-5-6', points: '[]' });
  assert.deepEqual(rows(), [row('one#1', null, TK + '77', 'NO-GO'), row('one#2', null, TK + '77', 'GO'), row('two#1', 9060, TK + '78', 'GO'), row('marked#1', null, TK + '82', 'GO')]);
  assert.doesNotMatch(JSON.stringify(f.q('SELECT * FROM verdicts')), /secret words/);
  assert.deepEqual(JSON.parse(f.ok('verdicts.mjs', 'threads', file)), { written: 0 });
  s.session('open', 'Judge a running one', [['user', 13, TK + '79'], ['assistant', 40, 'One finding.']], { updated: 41 });
  assert.deepEqual(JSON.parse(f.ok('verdicts.mjs', 'threads', file)), { written: 1 });
  s.close();
  assert.equal(rows().length, 5);
  assert.deepEqual(JSON.parse(f.ok('verdicts.mjs', 'list')).filter((p) => p.id.startsWith('t3:')).map((p) => [p.pr, p.branch, p.verdict]),
    [[null, TK + '79', 'NO-GO'], [null, TK + '82', 'GO'], [9060, TK + '78', 'GO'], [null, TK + '77', 'GO']]);
  const n = JSON.parse(f.ok('verdicts.mjs', 'numbers'));
  assert.deepEqual([n.go, n.nogo], [3, 3]);
  assert.deepEqual(JSON.parse(f.ok('verdicts.mjs', 'head', HEAD)).map((p) => p.path.startsWith('t3:')), [false]);
});

test('a judge says yes in more than one way', (t) => {
  const f = fixture(t);
  f.ok('himmel-state.mjs', 'enable');
  const file = path.join(f.scratch, 't3.sqlite');
  const s = sessions(file);
  const answers = ['**GO** for exactly abc.', 'SOUND\n\nNothing blocks.', '**1) #12 (`abc`): none**\n\nThe lines are in.',
    '**NO-GO**\n\nOne finding.', '**#12 (`abc`): none in the change; its green run is missing.**', 'None of the two is repaired.', '**NO-GO**\n\nBlocking findings: none. The proof is missing.', 'One finding. Other findings: none.', 'Verdict: GO for abc.', '**(a) GO for abc.** Findings: none.', '**#12 (`abc`): none**, subject to the run.', '**Label: NO-GO** for abc.', '**#12 at `abc`: none.**'];
  s.session('one', 'judge made-up', answers.flatMap((text, n) => [['user', 2 * n, TK + '77'], ['assistant', 2 * n + 1, text]]));
  s.close();
  f.ok('verdicts.mjs', 'threads', file);
  assert.deepEqual(f.q('SELECT verdict FROM verdicts ORDER BY written_at').map((r) => r.verdict), ['GO', 'GO', 'GO', 'NO-GO', 'NO-GO', 'NO-GO', 'NO-GO', 'NO-GO', 'GO', 'GO', 'GO', 'NO-GO', 'GO']);
});

test('with no session store there is nothing to read', (t) => {
  const f = fixture(t);
  f.ok('himmel-state.mjs', 'enable');
  assert.deepEqual(JSON.parse(f.ok('verdicts.mjs', 'threads', path.join(f.scratch, 'none.sqlite'))), { written: 0 });
});

test('the list resolves real tickets from the database or paper header without guessing from epoch branches', (t) => {
  const f = fixture(t);
  f.ok('himmel-state.mjs', 'enable');
  const bucket = path.join(f.store, 'user', 'himmel', 'verdicts');
  const h1 = '1'.repeat(40), h2 = '2'.repeat(40), h3 = '3'.repeat(40), h4 = '4'.repeat(40);
  paper(bucket, 'q1', 'judge', { head: h1, at: '2026-01-05T00:00:00Z', header: ['pr: 9339', 'branch: feat/e20-judges-14220', 'model: made-up-model'] });
  paper(bucket, 'q2', 'judge', { head: h2, at: '2026-01-04T00:00:00Z', header: ['pr: 9340', 'branch: feat/e20-judges-9340', 'model: made-up-model'] });
  paper(bucket, 'q3', 'judge', { head: h3, at: '2026-01-03T00:00:00Z', header: ['pr: 9341', 'branch: feat/e20-no-db-ticket', `ticket: ${TK}14222`, 'model: made-up-model'] });
  paper(bucket, 'q4', 'judge', { head: h4, at: '2026-01-02T00:00:00Z', header: ['pr: 9342', 'branch: feat/e20-judges-9342', 'model: made-up-model'] });
  f.ok('verdicts.mjs', 'import', bucket);
  const db = D.openWriter(path.join(f.root, 'himmel-state.db'));
  try {
    D.acquireLease(db, 'seed');
    D.transact(db, (tx) => {
      const ev = (kind, subject, body) => tx.append({ ts: '2026-01-05T00:00:00Z', kind, subject, actor: 'seed', actor_role: 'ingest', trust: 'claim', source: 'test', pid: 1, host: 'h', body });
      ev('pr.seen', 'o/himmel#9339', { repo: 'o/himmel', number: 9339, branch: 'feat/e20-judges-14220', author: 'a', is_draft: 0, is_fork: 0, created_at: '2026-01-05T00:00:00Z', head: h1 });
      ev('pr.go_step', `${TK}14220`, { number: 9339, head_sha: h1, step: 'judge' });
      ev('merge.recorded', `${TK}14221`, { repo: 'o/himmel', number: 9340, ticket: `${TK}14221`, sha: h2, contract: 'yes' });
      ev('pr.seen', 'o/himmel#9342', { repo: 'o/himmel', number: 9342, branch: 'feat/e20-judges-9342', author: 'a', is_draft: 0, is_fork: 0, created_at: '2026-01-02T00:00:00Z', head: h4 });
    }, { fence: { generation: 1, run: 'seed' } });
  } finally { db.close(); }
  const rows = JSON.parse(f.ok('verdicts.mjs', 'list')).map((p) => [p.pr, p.ticket]);
  assert.deepEqual(rows, [[9339, `${TK}14220`], [9340, `${TK}14221`], [9341, `${TK}14222`], [9342, null]]);
});

test('head-only lookups do not assign another PR or repo ticket when two PRs share a head commit', (t) => {
  const f = fixture(t);
  f.ok('himmel-state.mjs', 'enable');
  const himmel = path.join(f.store, 'user', 'himmel', 'verdicts');
  const other = path.join(f.store, 'user', 'other', 'verdicts');
  const hShared = '5'.repeat(40), hShared2 = '6'.repeat(40), hUnique = '7'.repeat(40);
  paper(himmel, 'q1', 'judge', { head: hShared, at: '2026-01-06T00:00:00Z', header: ['pr: 9401', 'repo: o/himmel', 'branch: feat/e20-judges-14220', 'model: made-up-model'] });
  paper(himmel, 'q2', 'judge', { head: hShared, at: '2026-01-05T00:00:00Z', header: ['pr: 9402', 'repo: o/himmel', 'branch: feat/e20-other', 'model: made-up-model'] });
  paper(other, 'q3', 'judge', { head: hShared, at: '2026-01-04T00:00:00Z', header: ['pr: 9401', 'repo: o/other', 'branch: feat/e20-other-repo', 'model: made-up-model'] });
  paper(other, 'q4', 'judge', { head: hShared, at: '2026-01-03T00:00:00Z', header: ['pr: 9403', 'repo: o/other', 'branch: feat/e20-other-repo2', 'model: made-up-model'] });
  paper(himmel, 'q5', 'judge', { head: hShared2, at: '2026-01-02T00:00:00Z', header: ['pr: 9404', 'repo: o/himmel', 'branch: feat/e20-owner', 'model: made-up-model'] });
  paper(himmel, 'q6', 'judge', { head: hShared2, at: '2026-01-01T00:00:00Z', header: ['pr: 9405', 'repo: o/himmel', 'branch: feat/e20-bystander', 'model: made-up-model'] });
  paper(himmel, 'q7', 'judge', { head: hUnique, at: '2026-01-01T01:00:00Z', header: ['pr: 9406', 'repo: o/himmel', 'branch: feat/e20-single', 'model: made-up-model'] });
  f.ok('verdicts.mjs', 'import', himmel);
  f.ok('verdicts.mjs', 'import', other);
  const db = D.openWriter(path.join(f.root, 'himmel-state.db'));
  try {
    D.acquireLease(db, 'seed');
    D.transact(db, (tx) => {
      const ev = (kind, subject, body) => tx.append({ ts: '2026-01-06T00:00:00Z', kind, subject, actor: 'seed', actor_role: 'ingest', trust: 'claim', source: 'test', pid: 1, host: 'h', body });
      ev('pr.seen', 'o/himmel#9401', { repo: 'o/himmel', number: 9401, branch: 'feat/e20-judges-14220', author: 'a', is_draft: 0, is_fork: 0, created_at: '2026-01-06T00:00:00Z', head: hShared });
      ev('pr.go_step', `${TK}14220`, { number: 9401, head_sha: hShared, step: 'judge' });
      ev('row.open', 'run-shared', { id: 'run-shared', type: 'run', state: 'green', data: { run_id: 'run-shared', commit: hShared, ticket: `${TK}14220` } });
      ev('pr.seen', 'o/himmel#9404', { repo: 'o/himmel', number: 9404, branch: 'feat/acme-44', author: 'a', is_draft: 0, is_fork: 0, created_at: '2026-01-02T00:00:00Z', head: hShared2 });
      ev('pr.seen', 'o/himmel#9406', { repo: 'o/himmel', number: 9406, branch: 'feat/e20-single', author: 'a', is_draft: 0, is_fork: 0, created_at: '2026-01-01T01:00:00Z', head: hUnique });
      ev('row.open', 'run-unique', { id: 'run-unique', type: 'run', state: 'green', data: { run_id: 'run-unique', commit: hUnique, ticket: `${TK}14226` } });
    }, { fence: { generation: 1, run: 'seed' } });
  } finally { db.close(); }
  const got = Object.fromEntries(JSON.parse(f.ok('verdicts.mjs', 'list')).map((p) => [`${p.repo}#${p.pr}`, p.ticket]));
  assert.deepEqual(got, {
    'himmel#9401': `${TK}14220`,
    'himmel#9402': null,
    'other#9401': null,
    'other#9403': null,
    'himmel#9404': 'ACME-44',
    'himmel#9405': null,
    'himmel#9406': `${TK}14226`,
  });
});

test('go_step lookups do not leak across two repos sharing a PR number and head with no PR, merge, or slice rows', (t) => {
  const f = fixture(t);
  f.ok('himmel-state.mjs', 'enable');
  const himmel = path.join(f.store, 'user', 'himmel', 'verdicts');
  const other = path.join(f.store, 'user', 'other', 'verdicts');
  const hShared = '8'.repeat(40);
  const hSolo = '9'.repeat(40);
  paper(himmel, 'q1', 'judge', { head: hShared, at: '2026-01-06T00:00:00Z', header: ['pr: 9410', 'repo: o/himmel', 'branch: feat/e20-alpha', 'model: made-up-model'] });
  paper(other, 'q2', 'judge', { head: hShared, at: '2026-01-05T00:00:00Z', header: ['pr: 9410', 'repo: o/other', 'branch: feat/e20-beta', 'model: made-up-model'] });
  paper(himmel, 'q3', 'judge', { head: hSolo, at: '2026-01-04T00:00:00Z', header: ['pr: 9411', 'repo: o/himmel', 'branch: feat/e20-solo', 'model: made-up-model'] });
  f.ok('verdicts.mjs', 'import', himmel);
  f.ok('verdicts.mjs', 'import', other);
  const db = D.openWriter(path.join(f.root, 'himmel-state.db'));
  try {
    D.acquireLease(db, 'seed');
    D.transact(db, (tx) => {
      const ev = (kind, subject, body) => tx.append({ ts: '2026-01-06T00:00:00Z', kind, subject, actor: 'seed', actor_role: 'ingest', trust: 'claim', source: 'test', pid: 1, host: 'h', body });
      ev('pr.go_step', `${TK}14220`, { number: 9410, head_sha: hShared, step: 'judge' });
      ev('pr.go_step', `${TK}14229`, { number: 9411, head_sha: hSolo, step: 'judge' });
    }, { fence: { generation: 1, run: 'seed' } });
  } finally { db.close(); }
  const got = Object.fromEntries(JSON.parse(f.ok('verdicts.mjs', 'list')).map((p) => [`${p.repo}#${p.pr}`, p.ticket]));
  assert.deepEqual(got, {
    'himmel#9410': null,
    'other#9410': null,
    'himmel#9411': `${TK}14229`,
  });
});

test('explicit paper ticket beats a branch guess and allows single-letter and digit Jira keys while branch guesses stay strict', (t) => {
  const f = fixture(t);
  f.ok('himmel-state.mjs', 'enable');
  const bucket = path.join(f.store, 'user', 'demo', 'verdicts');
  paper(bucket, 'q1', 'judge', { head: '1'.repeat(40), at: '2026-01-08T00:00:00Z', header: ['pr: 9501', 'branch: fix/demo-9', 'ticket: ACME-412', 'model: made-up-model'] });
  paper(bucket, 'q2', 'judge', { head: '2'.repeat(40), at: '2026-01-07T00:00:00Z', header: ['pr: 9502', 'branch: fix/demo-9', 'ticket: ACME-413', 'model: made-up-model'] });
  paper(bucket, 'q3', 'judge', { head: '3'.repeat(40), at: '2026-01-06T00:00:00Z', header: ['pr: 9503', 'branch: fix/demo-9', 'model: made-up-model'] });
  paper(bucket, 'q4', 'judge', { head: '4'.repeat(40), at: '2026-01-05T00:00:00Z', header: ['pr: 9504', 'branch: feat/e20-short', 'ticket: T-3', 'model: made-up-model'] });
  paper(bucket, 'q5', 'judge', { head: '5'.repeat(40), at: '2026-01-04T00:00:00Z', header: ['pr: 9505', 'branch: feat/e20-digit', 'ticket: team2-42', 'model: made-up-model'] });
  paper(bucket, 'q6', 'judge', { head: '6'.repeat(40), at: '2026-01-03T00:00:00Z', header: ['pr: 9506', 'branch: feat/t-3', 'model: made-up-model'] });
  paper(bucket, 'q7', 'judge', { head: '7'.repeat(40), at: '2026-01-02T00:00:00Z', header: ['pr: 9507', 'branch: feat/team2-42', 'model: made-up-model'] });
  paper(bucket, 'q8', 'judge', { head: '8'.repeat(40), at: '2026-01-01T00:00:00Z', header: ['pr: 9508', 'branch: feat/e20-utf', 'ticket: UTF-8', 'model: made-up-model'] });
  f.ok('verdicts.mjs', 'import', bucket);
  const db = D.openWriter(path.join(f.root, 'himmel-state.db'));
  try {
    D.acquireLease(db, 'seed');
    D.transact(db, (tx) => {
      tx.append({ ts: '2026-01-07T00:00:00Z', kind: 'ticket.record', subject: 'DEMO-9', actor: 'seed', actor_role: 'ingest', trust: 'claim', source: 'test', pid: 1, host: 'h',
        body: { key: 'DEMO-9', state: 'live', record_present: 1 } });
      tx.append({ ts: '2026-01-07T00:00:00Z', kind: 'pr.seen', subject: 'o/demo#9502', actor: 'seed', actor_role: 'ingest', trust: 'claim', source: 'test', pid: 1, host: 'h',
        body: { repo: 'o/demo', number: 9502, branch: 'fix/demo-9', author: 'a', is_draft: 0, is_fork: 0, created_at: '2026-01-07T00:00:00Z', head: '2'.repeat(40) } });
    }, { fence: { generation: 1, run: 'seed' } });
  } finally { db.close(); }
  const rows = JSON.parse(f.ok('verdicts.mjs', 'list')).map((p) => [p.pr, p.ticket]);
  assert.deepEqual(rows, [
    [9501, 'ACME-412'],
    [9502, 'ACME-413'],
    [9503, 'DEMO-9'],
    [9504, 'T-3'],
    [9505, 'TEAM2-42'],
    [9506, null],
    [9507, null],
    [9508, null],
  ]);
});

test('head-only go_step fallback does not leak across repos when the originating PR moved to a newer head', (t) => {
  const f = fixture(t);
  f.ok('himmel-state.mjs', 'enable');
  const himmel = path.join(f.store, 'user', 'himmel', 'verdicts');
  const other = path.join(f.store, 'user', 'other', 'verdicts');
  const hNew = 'a'.repeat(40), hOld = 'b'.repeat(40), hNew2 = 'c'.repeat(40), hOld2 = 'd'.repeat(40);
  paper(himmel, 'q1', 'judge', { head: hNew, at: '2026-01-06T00:00:00Z', header: ['pr: 9420', 'repo: o/himmel', 'branch: feat/e20-moved', 'model: made-up-model'] });
  paper(other, 'q2', 'judge', { head: hOld, at: '2026-01-05T00:00:00Z', header: ['pr: 9420', 'repo: o/other', 'branch: feat/e20-foreign', 'model: made-up-model'] });
  paper(himmel, 'q3', 'judge', { head: hNew2, at: '2026-01-04T00:00:00Z', header: ['pr: 9422', 'repo: o/himmel', 'branch: feat/e20-moved-db', 'model: made-up-model'] });
  paper(other, 'q4', 'judge', { head: hOld2, at: '2026-01-03T00:00:00Z', header: ['pr: 9422', 'repo: o/other', 'branch: feat/e20-foreign-db', 'model: made-up-model'] });
  f.ok('verdicts.mjs', 'import', himmel);
  f.ok('verdicts.mjs', 'import', other);
  const db = D.openWriter(path.join(f.root, 'himmel-state.db'));
  try {
    D.acquireLease(db, 'seed');
    D.transact(db, (tx) => {
      const ev = (kind, subject, body) => tx.append({ ts: '2026-01-06T00:00:00Z', kind, subject, actor: 'seed', actor_role: 'ingest', trust: 'claim', source: 'test', pid: 1, host: 'h', body });
      ev('pr.go_step', `${TK}14220`, { number: 9420, head_sha: hOld, step: 'judge' });
      ev('pr.seen', 'o/himmel#9422', { repo: 'o/himmel', number: 9422, branch: 'feat/e20-moved-db', author: 'a', is_draft: 0, is_fork: 0, created_at: '2026-01-04T00:00:00Z', head: hNew2 });
      ev('pr.go_step', `${TK}14222`, { number: 9422, head_sha: hOld2, step: 'judge' });
    }, { fence: { generation: 1, run: 'seed' } });
  } finally { db.close(); }
  const got = Object.fromEntries(JSON.parse(f.ok('verdicts.mjs', 'list')).map((p) => [`${p.repo}#${p.pr}`, p.ticket]));
  assert.deepEqual(got, {
    'himmel#9420': null,
    'other#9420': null,
    'himmel#9422': `${TK}14222`,
    'other#9422': null,
  });
});

test('known PR ticket beats runByHead when paper has no explicit ticket, while explicit paper ticket still beats both', (t) => {
  const f = fixture(t);
  f.ok('himmel-state.mjs', 'enable');
  const bucket = path.join(f.store, 'user', 'demo', 'verdicts');
  const hKnown = '1'.repeat(40), hExplicit = '2'.repeat(40), hGuess = '3'.repeat(40);
  paper(bucket, 'q1', 'judge', { head: hKnown, at: '2026-01-08T00:00:00Z', header: ['pr: 9510', 'repo: o/demo', 'branch: fix/demo-9', 'model: made-up-model'] });
  paper(bucket, 'q2', 'judge', { head: hExplicit, at: '2026-01-07T00:00:00Z', header: ['pr: 9511', 'repo: o/demo', 'branch: fix/demo-9', 'ticket: ACME-414', 'model: made-up-model'] });
  paper(bucket, 'q3', 'judge', { head: hGuess, at: '2026-01-06T00:00:00Z', header: ['pr: 9512', 'repo: o/demo', 'branch: fix/unknown-7', 'model: made-up-model'] });
  f.ok('verdicts.mjs', 'import', bucket);
  const db = D.openWriter(path.join(f.root, 'himmel-state.db'));
  try {
    D.acquireLease(db, 'seed');
    D.transact(db, (tx) => {
      const ev = (kind, subject, body) => tx.append({ ts: '2026-01-08T00:00:00Z', kind, subject, actor: 'seed', actor_role: 'ingest', trust: 'claim', source: 'test', pid: 1, host: 'h', body });
      ev('ticket.record', 'DEMO-9', { key: 'DEMO-9', state: 'live', record_present: 1 });
      ev('pr.seen', 'o/demo#9510', { repo: 'o/demo', number: 9510, branch: 'fix/demo-9', author: 'a', is_draft: 0, is_fork: 0, created_at: '2026-01-08T00:00:00Z', head: hKnown });
      ev('row.open', 'run-known', { id: 'run-known', type: 'run', state: 'green', data: { run_id: 'run-known', commit: hKnown, ticket: `${TK}99999` } });
      ev('pr.seen', 'o/demo#9511', { repo: 'o/demo', number: 9511, branch: 'fix/demo-9', author: 'a', is_draft: 0, is_fork: 0, created_at: '2026-01-07T00:00:00Z', head: hExplicit });
      ev('row.open', 'run-explicit', { id: 'run-explicit', type: 'run', state: 'green', data: { run_id: 'run-explicit', commit: hExplicit, ticket: `${TK}88888` } });
      ev('pr.seen', 'o/demo#9512', { repo: 'o/demo', number: 9512, branch: 'fix/unknown-7', author: 'a', is_draft: 0, is_fork: 0, created_at: '2026-01-06T00:00:00Z', head: hGuess });
      ev('row.open', 'run-guess', { id: 'run-guess', type: 'run', state: 'green', data: { run_id: 'run-guess', commit: hGuess, ticket: `${TK}77777` } });
    }, { fence: { generation: 1, run: 'seed' } });
  } finally { db.close(); }
  const rows = JSON.parse(f.ok('verdicts.mjs', 'list')).map((p) => [p.pr, p.ticket]);
  assert.deepEqual(rows, [
    [9510, 'DEMO-9'],
    [9511, 'ACME-414'],
    [9512, `${TK}77777`],
  ]);
});

test('a cross-repo PR-number go_step does not override an explicit paper ticket, and a pre-PR number:0 go_step never assigns across repos', (t) => {
  const f = fixture(t);
  f.ok('himmel-state.mjs', 'enable');
  const himmel = path.join(f.store, 'user', 'himmel', 'verdicts');
  const other = path.join(f.store, 'user', 'other', 'verdicts');
  const hLocal = '1'.repeat(40), hForeign = '2'.repeat(40), hPrePr = '3'.repeat(40);
  paper(himmel, 'q1', 'judge', { head: hLocal, at: '2026-01-08T00:00:00Z', header: ['pr: 9430', 'repo: o/himmel', 'branch: feat/e20-local', `ticket: ${TK}14230`, 'model: made-up-model'] });
  paper(other, 'q2', 'judge', { head: hForeign, at: '2026-01-07T00:00:00Z', header: ['pr: 9430', 'repo: o/other', 'branch: feat/e20-foreign', 'model: made-up-model'] });
  paper(other, 'q3', 'judge', { head: hPrePr, at: '2026-01-06T00:00:00Z', header: ['pr: 9431', 'repo: o/other', 'branch: feat/e20-prepr-other', 'model: made-up-model'] });
  f.ok('verdicts.mjs', 'import', himmel);
  f.ok('verdicts.mjs', 'import', other);
  const db = D.openWriter(path.join(f.root, 'himmel-state.db'));
  try {
    D.acquireLease(db, 'seed');
    D.transact(db, (tx) => {
      const ev = (kind, subject, body) => tx.append({ ts: '2026-01-08T00:00:00Z', kind, subject, actor: 'seed', actor_role: 'ingest', trust: 'claim', source: 'test', pid: 1, host: 'h', body });
      ev('pr.seen', 'o/himmel#9430', { repo: 'o/himmel', number: 9430, branch: 'feat/e20-local', author: 'a', is_draft: 0, is_fork: 0, created_at: '2026-01-08T00:00:00Z', head: hLocal });
      ev('pr.go_step', 'OTHER-99', { number: 9430, head_sha: hForeign, step: 'judge' });
      ev('pr.seen', 'o/other#9431', { repo: 'o/other', number: 9431, branch: 'feat/e20-prepr-other', author: 'a', is_draft: 0, is_fork: 0, created_at: '2026-01-06T00:00:00Z', head: hPrePr });
      ev('pr.go_step', `${TK}14231`, { number: 0, head_sha: hPrePr, step: 'reviewed' });
    }, { fence: { generation: 1, run: 'seed' } });
  } finally { db.close(); }
  const got = Object.fromEntries(JSON.parse(f.ok('verdicts.mjs', 'list')).map((p) => [`${p.repo}#${p.pr}`, p.ticket]));
  assert.deepEqual(got, {
    'himmel#9430': `${TK}14230`,
    'other#9430': null,
    'other#9431': null,
  });
});

test('known PR ticket beats a cross-repo PR-number go_step without paper ticket, and go_step contradicting another repo PR head is ignored', (t) => {
  const f = fixture(t);
  f.ok('himmel-state.mjs', 'enable');
  const himmel = path.join(f.store, 'user', 'himmel', 'verdicts');
  const other = path.join(f.store, 'user', 'other', 'verdicts');
  const hLocal = '1'.repeat(40), hForeign = '2'.repeat(40), hLocal2 = '4'.repeat(40), hForeign2 = '5'.repeat(40);
  paper(himmel, 'q1', 'judge', { head: hLocal, at: '2026-01-08T00:00:00Z', header: ['pr: 9430', 'repo: o/himmel', 'branch: feat/e20-local', 'model: made-up-model'] });
  paper(other, 'q2', 'judge', { head: hForeign, at: '2026-01-07T00:00:00Z', header: ['pr: 9430', 'repo: o/other', 'branch: feat/e20-foreign', 'model: made-up-model'] });
  paper(himmel, 'q3', 'judge', { head: hLocal2, at: '2026-01-06T00:00:00Z', header: ['pr: 9432', 'repo: o/himmel', 'branch: feat/e20-unregistered', 'model: made-up-model'] });
  paper(other, 'q4', 'judge', { head: hForeign2, at: '2026-01-05T00:00:00Z', header: ['pr: 9999', 'repo: o/other', 'branch: feat/e20-other-head', 'model: made-up-model'] });
  f.ok('verdicts.mjs', 'import', himmel);
  f.ok('verdicts.mjs', 'import', other);
  const db = D.openWriter(path.join(f.root, 'himmel-state.db'));
  try {
    D.acquireLease(db, 'seed');
    D.transact(db, (tx) => {
      const ev = (kind, subject, body) => tx.append({ ts: '2026-01-08T00:00:00Z', kind, subject, actor: 'seed', actor_role: 'ingest', trust: 'claim', source: 'test', pid: 1, host: 'h', body });
      ev('ticket.record', `${TK}14230`, { key: `${TK}14230`, state: 'live', record_present: 1 });
      ev('pr.seen', 'o/himmel#9430', { repo: 'o/himmel', number: 9430, branch: `feat/${TK.toLowerCase()}14230-local`, author: 'a', is_draft: 0, is_fork: 0, created_at: '2026-01-08T00:00:00Z', head: hLocal });
      ev('pr.go_step', 'OTHER-99', { number: 9430, head_sha: hForeign, step: 'judge' });
      ev('pr.seen', 'o/himmel#9432', { repo: 'o/himmel', number: 9432, branch: 'feat/e20-unregistered', author: 'a', is_draft: 0, is_fork: 0, created_at: '2026-01-06T00:00:00Z', head: hLocal2 });
      ev('pr.seen', 'o/other#9999', { repo: 'o/other', number: 9999, branch: 'feat/e20-other-head', author: 'a', is_draft: 0, is_fork: 0, created_at: '2026-01-05T00:00:00Z', head: hForeign2 });
      ev('pr.go_step', 'OTHER-98', { number: 9432, head_sha: hForeign2, step: 'judge' });
    }, { fence: { generation: 1, run: 'seed' } });
  } finally { db.close(); }
  const got = Object.fromEntries(JSON.parse(f.ok('verdicts.mjs', 'list')).map((p) => [`${p.repo}#${p.pr}`, p.ticket]));
  assert.deepEqual(got, {
    'himmel#9430': `${TK}14230`,
    'other#9430': null,
    'himmel#9432': null,
    'other#9999': null,
  });
});

test('stateDbJudgesWatermark fails closed without opening SQLite on symlinked or out-of-scratch database paths', (t) => {
  const f = fixture(t);
  f.ok('himmel-state.mjs', 'enable');
  const dbPath = path.join(f.root, 'himmel-state.db');
  const validFile = judgesDbFile(f.env);
  assert.equal(validFile, dbPath);
  const validStamp = stateDbJudgesWatermark(DatabaseSync, validFile);
  assert.match(validStamp ?? '', /^db:sql:/);

  let opens = 0;
  class SpyDatabase {
    constructor(...args) {
      opens++;
      return new DatabaseSync(...args);
    }
  }

  const outside = fs.mkdtempSync(path.join(base, 'state-outside.'));
  t.after(() => fs.rmSync(outside, { recursive: true, force: true }));
  fs.chmodSync(outside, 0o700);
  const outsideDb = path.join(outside, 'himmel-state.db');
  fs.copyFileSync(dbPath, outsideDb);
  fs.chmodSync(outsideDb, 0o600);
  const outsideEnv = { ...f.env, HIMMEL_STATE_DB_DIR: outside };
  const outsideFile = judgesDbFile(outsideEnv);
  assert.equal(stateDbJudgesWatermark(SpyDatabase, outsideFile), null);
  assert.equal(stateDbJudgesWatermark(SpyDatabase, outsideFile, outsideEnv), null);
  assert.equal(opens, 0);

  const moved = path.join(f.scratch, 'elsewhere.db');
  fs.renameSync(dbPath, moved);
  fs.symlinkSync(moved, dbPath);
  assert.equal(stateDbJudgesWatermark(SpyDatabase, validFile), null);
  const symlinkFile = judgesDbFile(f.env);
  assert.equal(stateDbJudgesWatermark(SpyDatabase, symlinkFile), null);
  assert.equal(stateDbJudgesWatermark(SpyDatabase, dbPath, f.env), null);
  assert.equal(opens, 0);
});
