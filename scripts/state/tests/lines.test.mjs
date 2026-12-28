// Promise: a shift of the order of work is one write with before and after, the earlier order can be read back, and the fill order is imported once.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { execFile, spawnSync } from 'node:child_process';
import { createHash, randomBytes } from 'node:crypto';
import { promisify } from 'node:util';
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
  env.HANDOVER_DIR = path.join(root, 'handovers');
  env.USER_SLUG = 't';
  fs.mkdirSync(env.HANDOVER_DIR);
  return { lines, ok, rows, add, env, root, node };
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

test('import keeps source order, parked buckets and the front limit', () => {
  const buckets = ['a', 'b', 'c', 'd', 'e', 'f', 'g'].map((title) => ({ title, waves: [], hold: title === 'b' }));
  assert.deepEqual(toImport(buckets).map((l) => l.place), ['front', 'parked', 'front', 'front', 'front', 'front', 'behind']);
});

const importArgs = ['import-lines', '--by', 'chief-t', '--owner', 'lead'];
function fill(s, second = 'second') {
  const buckets = ['first', second].map((title, i) => ({ id: 'group-' + i, title, waves: [['PROJ-' + (i + 1)]] }));
  const candidate = { overlay: { buckets, kind: 'pivot', opened: '2026-12-01', title: 'work' }, plan: { buckets: [] } };
  const confirm = createHash('sha256').update('0\n' + JSON.stringify(candidate)).digest('hex').slice(0, 12);
  const asked = spawnSync('bash', [path.join(STATE, '../handover/chief-kit/priority.sh'), 'path'], { env: s.env, encoding: 'utf8' });
  assert.equal(asked.status, 0, asked.stderr);
  const record = asked.stdout.trim();
  fs.mkdirSync(path.dirname(record), { recursive: true });
  fs.writeFileSync(record,JSON.stringify({ ...candidate, rev: 1, prev: '', confirm, at: '2026-12-01', by: 't', decision: 1, words: 'order', yes: 'yes' }) + '\n');
}

test('a refused second bucket rolls back the first line and its history, and names the omitted buckets', () => {
  const s = sandbox();
  const secret = 'ghp_' + randomBytes(18).toString('hex');
  for (const bad of ['x'.repeat(1001), secret]) {
    fill(s, bad);
    const r = s.lines(...importArgs);
    assert.equal(r.status, 1, r.stderr);
    assert.deepEqual(s.rows('list'), []);
    assert.deepEqual(s.rows('log'), []);
    assert.match(r.stderr, /group-0.*group-1/);
    assert.ok(!r.stderr.includes(secret));
  }
  fill(s);
  s.ok(...importArgs);
  assert.deepEqual(front(s), ['first', 'second']);
});

test('a manual line with the same title refuses the entire import instead of resuming', () => {
  const s = sandbox();
  fill(s);
  s.add('first');
  const before = s.rows('list');
  const r = s.lines(...importArgs);
  assert.equal(r.status, 4, r.stderr);
  assert.match(r.stderr, /group-0.*group-1/);
  assert.deepEqual(s.rows('list'), before);
});

test('two competing imports and the real feed leave one order and the independent work row', async () => {
  const s = sandbox();
  fill(s);
  fs.writeFileSync(path.join(s.root, 'work-import.json'), JSON.stringify({ ledger: 'ledger.jsonl' }));
  fs.writeFileSync(path.join(s.root, 'ledger.jsonl'), JSON.stringify({ id: 'W1', kind: 'work', state: 'running', what: 'read the order', owner: 'chief-t', ts: 1768000000 }) + '\n');
  const empty = path.join(s.root, 'empty.ts');
  fs.writeFileSync(empty, '');
  const env = { ...s.env, STATE_FEED_WORK_DIR: s.root, STATE_FEED_GH_READ: '/bin/true', STATE_FEED_LINE_PASS: empty,
    STATE_FEED_HOLD_RELEASE: empty, STATE_FEED_RESET_ALERT: empty, CADENCE_ALERT_SEND_CMD: '/bin/true' };
  const exec = promisify(execFile);
  const attempt = () => exec(process.execPath, [path.join(STATE, 'lines.mjs'), ...importArgs], { env }).then(() => ({ code: 0 }), (e) => e);
  const [a, b, feed] = await Promise.all([attempt(), attempt(), exec('bash', [path.join(STATE, 'state-feed-cadence.sh'), 'run', '--repo', s.root], { env })]);
  assert.match(feed.stdout + feed.stderr, /import-work: .*written/);
  assert.equal(JSON.parse(s.node('himmel-state.mjs', 'row', 'list', '{"type":"work"}').stdout)[0].body.src, 'ledger:W1');
  assert.deepEqual([a.code, b.code].sort(), [0, 4], [a.stderr, b.stderr].join());
  assert.match((a.code ? a : b).stderr, /group-0.*group-1/);
  assert.deepEqual(front(s), ['first', 'second']);
  assert.deepEqual(s.rows('list').map((r) => r.body.tickets), ['PROJ-1', 'PROJ-2']);
  assert.equal(s.rows('log').length, 2);
});

test('a line command without a writer or a reason writes nothing', () => {
  const s = sandbox();
  for (const args of [['shift', '--front', 'a', '--why', 'w', '--owner', 'o'], ['shift', '--front', 'a', '--by', 't', '--owner', 'o'], ['shift', '--front', 'a', '--by', 't', '--why', 'w'], ['state', 'l-1', 'x']]) {
    assert.equal(s.lines(...args).status, 2, args.join(' '));
  }
  assert.deepEqual(s.rows('list'), []);
});
