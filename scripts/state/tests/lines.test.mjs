// Promise: a shift of the order of work is one write with before and after, the earlier order can be read back, and the fill order is imported once.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { orderAt, toImport } from '../lines.mjs';

const STATE = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const BASE = path.join(os.userInfo().homedir, 'himmel_tmp');
fs.mkdirSync(BASE, { recursive: true, mode: 0o700 });
const SCRATCH = fs.mkdtempSync(path.join(BASE, 'state-lines.'));
process.on('exit', () => fs.rmSync(SCRATCH, { recursive: true, force: true }));
let seq = 0;

function sandbox() {
  const root = path.join(SCRATCH, `r${++seq}`), home = path.join(root, 'home');
  fs.mkdirSync(home, { recursive: true, mode: 0o700 });
  const env = { PATH: process.env.PATH, HOME: home, HIMMEL_TMP_ROOT: SCRATCH, HIMMEL_STATE_DB_DIR: path.join(root, 'state') };
  const node = (script, ...args) => spawnSync(process.execPath, [path.join(STATE, script), ...args], { env, encoding: 'utf8' });
  assert.equal(node('himmel-state.mjs', 'enable').status, 0);
  const lines = (...args) => node('lines.mjs', ...args);
  const ok = (...args) => { const r = lines(...args); assert.equal(r.status, 0, r.stderr); return r.stdout; };
  const rows = (op) => JSON.parse(node('himmel-state.mjs', 'row', op, '{"type":"line"}').stdout);
  const add = (what) => ok('shift', '--front', what, '--by', 't', '--why', 'asked', '--owner', 'lead');
  return { lines, ok, rows, add };
}
const front = (s) => s.rows('list').filter((r) => r.state === 'front').sort((a, b) => a.body.rank - b.body.rank).map((r) => r.body.what);

test('a shift puts its line first, and a sixth line in front needs the one that steps back', () => {
  const s = sandbox();
  for (const what of ['a', 'b', 'c', 'd', 'e']) s.add(what);
  assert.deepEqual(front(s), ['e', 'd', 'c', 'b', 'a']);
  const refused = s.lines('shift', '--front', 'f', '--by', 't', '--why', 'asked', '--owner', 'lead');
  assert.notEqual(refused.status, 0);
  assert.equal(front(s).length, 5);
  const last = s.rows('list').find((r) => r.body.what === 'a').id;
  const printed = s.ok('shift', '--front', 'f', '--by', 't', '--why', 'asked', '--owner', 'lead', '--back', last);
  assert.deepEqual(front(s), ['f', 'e', 'd', 'c', 'b']);
  assert.match(printed, /behind:\n {2}1\. l-[0-9]+ a/);
  const write = s.rows('log').at(-1);
  assert.equal(write.why, 'asked');
  assert.deepEqual(write.changes.find((c) => c.id === last).before.place, 'front');
  assert.deepEqual(write.changes.find((c) => c.id === last).after.place, 'behind');
});

test('the earlier order can be read back after a line is parked, and a state sentence is kept', () => {
  const s = sandbox();
  s.add('a');
  s.add('b');
  const id = s.rows('list').find((r) => r.body.what === 'b').id;
  const before = s.rows('log').at(-1).ts;
  s.ok('state', id, 'half built', '--by', 't', '--branch', 'feat/x');
  s.ok('shift', '--park', id, '--by', 't', '--why', 'later', '--state', 'waits for a word');
  assert.deepEqual(front(s), ['a']);
  const row = s.rows('list').find((r) => r.id === id);
  assert.deepEqual([row.state, row.body.sentence, row.body.branch], ['parked', 'waits for a word', 'feat/x']);
  const then = orderAt(s.rows('log'), Date.parse(before)).filter((l) => l.place === 'front').map((l) => l.what).sort();
  assert.deepEqual(then, ['a', 'b']);
});

test('an import that stopped half way takes only the rest, and a finished one is refused', () => {
  const buckets = ['a', 'b', 'c', 'd', 'e', 'f', 'g'].map((title) => ({ title, waves: [], hold: title === 'b' }));
  assert.deepEqual(toImport(buckets, new Set()).map((l) => l.place), ['front', 'parked', 'front', 'front', 'front', 'front', 'behind']);
  assert.deepEqual(toImport(buckets, new Set(['a', 'b', 'c', 'd', 'e', 'f'])).map((l) => [l.what, l.place]), [['g', 'behind']]);
  assert.equal(toImport(buckets, new Set(buckets.map((b) => b.title))), null);
  assert.equal(toImport(buckets, new Set(['a', 'other'])), null);
});

test('a line command without a writer or a reason writes nothing', () => {
  const s = sandbox();
  for (const args of [['shift', '--front', 'a', '--why', 'w', '--owner', 'o'], ['shift', '--front', 'a', '--by', 't', '--owner', 'o'], ['shift', '--front', 'a', '--by', 't', '--why', 'w'], ['state', 'l-1', 'x']]) {
    assert.equal(s.lines(...args).status, 2, args.join(' '));
  }
  assert.deepEqual(s.rows('list'), []);
});
