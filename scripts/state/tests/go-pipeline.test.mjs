// Promise: GO pipeline steps (ready, checklist, judge, chief, go-signed, manual-merge, merged) are recorded per PR head in the hash-chained state db, read back latest-first, replayed identically, and bad input is refused.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import * as D from '../db.mjs';

const STATE = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const CLI = path.join(STATE, 'himmel-state.mjs');
const BASE = path.join(os.userInfo().homedir, 'himmel_tmp');
fs.mkdirSync(BASE, { recursive: true, mode: 0o700 });
const SCRATCH = fs.mkdtempSync(path.join(BASE, 'state-go.'));
process.on('exit', () => fs.rmSync(SCRATCH, { recursive: true, force: true }));
let seq = 0;
const A = 'a'.repeat(40);
const B = 'b'.repeat(40);

function sandbox() {
  const root = path.join(SCRATCH, `r${++seq}`);
  const home = path.join(root, 'home');
  fs.mkdirSync(home, { recursive: true, mode: 0o700 });
  const env = { PATH: process.env.PATH, HOME: home, HIMMEL_TMP_ROOT: SCRATCH, HIMMEL_STATE_DB_DIR: path.join(root, 'state'), HIMMEL_STATE_NOW: '2026-12-01T10:00:00.000Z' };
  const cli = (...args) => spawnSync(process.execPath, [CLI, ...args], { env, encoding: 'utf8' });
  const ok = (...args) => { const r = cli(...args); assert.equal(r.status, 0, r.stderr + r.stdout); return r.stdout; };
  ok('enable');
  return { cli, ok, root };
}

test('GO1 every step is recorded and the latest step and head steps read back', () => {
  const { ok } = sandbox();
  for (const step of ['ready', 'checklist', 'judge', 'chief', 'go-signed', 'merged']) ok('go-step', 'set', 'PROJ-1', '7', A, step);
  const [row] = JSON.parse(ok('go-step', 'list', 'PROJ-1'));
  assert.deepEqual([row.ticket, row.pr, row.head_sha, row.step, row.actor], ['PROJ-1', 7, A, 'merged', 'operator']);
  assert.deepEqual(row.steps, ['ready', 'checklist', 'judge', 'chief', 'go-signed', 'merged']);
  assert.deepEqual(JSON.parse(ok('go-step', 'get', 'PROJ-1', '7')), row);
  assert.equal(JSON.parse(ok('verify', '--json')).ok, true);
});

test('GO2 a manual merge is its own step and a new head starts a fresh step list', () => {
  const { ok } = sandbox();
  ok('go-step', 'set', 'PROJ-2', '8', A, 'go-signed');
  ok('go-step', 'set', 'PROJ-2', '8', A, 'manual-merge', 'merged on github by operator');
  let [row] = JSON.parse(ok('go-step', 'list', 'PROJ-2', '8'));
  assert.deepEqual([row.step, row.note, row.steps], ['manual-merge', 'merged on github by operator', ['go-signed', 'manual-merge']]);
  ok('go-step', 'set', 'PROJ-2', '8', B, 'ready');
  [row] = JSON.parse(ok('go-step', 'list', 'PROJ-2', '8'));
  assert.deepEqual([row.head_sha, row.step, row.steps], [B, 'ready', ['ready']]);
  ok('go-step', 'set', 'PROJ-3', '9', A, 'ready');
  assert.deepEqual(JSON.parse(ok('go-step', 'list')).map((r) => [r.ticket, r.pr]), [['PROJ-2', 8], ['PROJ-3', 9]]);
});

test('GO3 a repeated source key records once', () => {
  const { ok } = sandbox();
  const first = JSON.parse(ok('go-step', 'set', 'PROJ-1', '7', A, 'ready', '--source-key', 'k1'));
  assert.ok(first.event_id);
  assert.deepEqual(JSON.parse(ok('go-step', 'set', 'PROJ-1', '7', A, 'ready', '--source-key', 'k1')), { duplicate: true });
  const rows = JSON.parse(ok('go-step', 'list'));
  assert.equal(rows.length, 1);
  assert.equal(rows[0].event_id, first.event_id);
});

test('GO4 an unknown step, bad pr, bad head or bad ticket is refused and nothing is written', () => {
  const { cli, ok } = sandbox();
  assert.equal(cli('go-step', 'set', 'PROJ-1', '7', A, 'approved').status, 1);
  assert.equal(cli('go-step', 'set', 'PROJ-1', '7', 'abc123', 'ready').status, 1);
  assert.equal(cli('go-step', 'set', 'PROJ-1', '7', A.toUpperCase(), 'ready').status, 1);
  assert.equal(cli('go-step', 'set', 'PROJ-1', '0', A, 'ready').status, 1);
  assert.equal(cli('go-step', 'set', 'not a key', '7', A, 'ready').status, 1);
  assert.equal(cli('go-step', 'set', 'PROJ-1', 'x', A, 'ready').status, 2);
  assert.equal(cli('go-step', 'set', 'PROJ-1', '7', A).status, 2);
  assert.equal(cli('go-step', 'get', 'PROJ-1').status, 2);
  assert.equal(cli('go-step', 'bogus').status, 2);
  assert.deepEqual(JSON.parse(ok('go-step', 'list')), []);
  assert.equal(cli('disable').status, 0);
  assert.equal(cli('go-step', 'set', 'PROJ-1', '7', A, 'ready').status, 1);
});

test('GO5 export then rebuild replays the steps with zero differences', () => {
  const { ok, root } = sandbox();
  ok('go-step', 'set', 'PROJ-1', '7', A, 'ready');
  ok('go-step', 'set', 'PROJ-1', '7', A, 'judge', 'verdict pass');
  const ledger = path.join(root, 'ledger');
  ok('export', ledger);
  assert.match(ok('rebuild', ledger), /zero differences/);
});

test('GO6 an empty, blank or missing --source-key value is refused and nothing is written', () => {
  const { cli, ok } = sandbox();
  for (const tail of [['--source-key'], ['--source-key', ''], ['--source-key', '   '], ['--source-key', '--json']]) {
    const r = cli('go-step', 'set', 'PROJ-1', '7', A, 'ready', ...tail);
    assert.equal(r.status, 2, JSON.stringify(tail));
    assert.match(r.stderr, /source-key/);
  }
  assert.deepEqual(JSON.parse(ok('go-step', 'list')), []);
  assert.ok(JSON.parse(ok('go-step', 'set', 'PROJ-1', '7', A, 'ready', '--source-key', 'k1')).event_id);
  assert.ok(JSON.parse(ok('go-step', 'set', 'PROJ-1', '7', A, 'ready', '--source-key', '--Ab1234')).event_id);
});

test('GO7 go-step list and get read both queries from one snapshot even when a writer commits between them', () => {
  const { ok, root } = sandbox();
  ok('go-step', 'set', 'PROJ-1', '7', A, 'ready');
  const dbFile = fs.readdirSync(path.join(root, 'state')).find((f) => f.endsWith('.db') || f.endsWith('.sqlite'));
  const real = D.openReader(path.join(root, 'state', dbFile));
  let fired = false;
  const racing = {
    exec: (sql) => real.exec(sql),
    get isTransaction() { return real.isTransaction; },
    prepare(sql) {
      const st = real.prepare(sql);
      if (!/GROUP BY/.test(sql)) return st;
      return { all: (...a) => { const r = st.all(...a); if (!fired) { fired = true; ok('go-step', 'set', 'PROJ-1', '7', A, 'judge'); } return r; } };
    },
  };
  try {
    const [row] = D.goSteps(racing, { ticket: 'PROJ-1', number: 7 });
    assert.equal(fired, true);
    assert.deepEqual([row.step, row.steps], ['ready', ['ready']]);
  } finally { real.close(); }
  assert.deepEqual(JSON.parse(ok('go-step', 'get', 'PROJ-1', '7')).steps, ['ready', 'judge']);
});

test('GO8 where answers one ticket: head, its steps, older heads apart, and pre-PR steps with no number', () => {
  const { cli, ok } = sandbox();
  ok('go-step', 'set', 'PROJ-4', '0', A, 'reviewed');
  ok('go-step', 'set', 'PROJ-4', '0', B, 'checks-refused', 'body');
  ok('go-step', 'set', 'PROJ-4', '0', B, 'checks-passed');
  const got = JSON.parse(ok('where', 'PROJ-4'));
  assert.equal(got.head, B);
  assert.deepEqual(got.steps.map((s) => [s.step, s.note]), [['checks-refused', 'body'], ['checks-passed', null]]);
  assert.deepEqual(got.older_steps.map((s) => [s.step, s.head_sha]), [['reviewed', A]]);
  assert.deepEqual([got.prs, got.merged, got.runs], [[], [], []]);
  assert.equal(cli('go-step', 'set', 'PROJ-4', '0', B, 'go-signed').status, 1);
  assert.equal(cli('where').status, 2);
});

test('GO9 where takes no head from a pull request that was closed unmerged', () => {
  const { ok, root } = sandbox();
  const db = D.openWriter(path.join(root, 'state', 'himmel-state.db'));
  try {
    D.transact(db, (tx) => tx.append({ actor: 'fixture', actor_role: 'system', trust: 'system', source: 'test', kind: 'pr.seen', subject: 'pr:7',
      body: { repo: 'example/repo', number: 7, branch: 'feat/proj-5-old', author: 'demo', is_draft: 0, is_fork: 0, created_at: '2026-01-01T00:00:00Z', head: A, gh_state: 'gone' } }), { lifecycle: true });
  } finally { db.close(); }
  ok('go-step', 'set', 'PROJ-5', '0', B, 'checks-passed');
  const got = JSON.parse(ok('where', 'PROJ-5'));
  assert.deepEqual(got.prs.map((p) => [p.number, p.gh_state]), [[7, 'gone']]);
  assert.equal(got.head, B);
  assert.deepEqual(got.steps.map((s) => s.step), ['checks-passed']);
});
