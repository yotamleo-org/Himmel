// Promise: the work lists reach the rows whole and in order, a second run writes nothing, a row somebody else changed stays theirs, and one bad row holds back only itself.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { DatabaseSync } from 'node:sqlite';
import { fileURLToPath } from 'node:url';
import * as D from '../db.mjs';
import { BREAK, needRows, orderRows } from '../import-work.mjs';

const STATE = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const BASE = path.join(os.userInfo().homedir, 'himmel_tmp');
fs.mkdirSync(BASE, { recursive: true, mode: 0o700 });
const SCRATCH = fs.mkdtempSync(path.join(BASE, 'import-work.'));
process.on('exit', () => fs.rmSync(SCRATCH, { recursive: true, force: true }));
let seq = 0;

const piece = (id, x = {}) => ({ id, what: `Piece ${id}`, kind: 'work', state: 'running', owner: 'builder-1', waits: '', next: 'build it', where: 'PROJ-7', changed: '', ts: 1_768_000_000, ...x });
const NEEDS = `# List

## Now, when awake
1. **Swap the account** on both computers, then say so.
2. **Try it once.** In a terminal: \`cd ~/work\`, then type:
   \`echo probe > /nonexistent/file\`

## Later
8a. **A short text.** Yes or no.

## Four questions
Each one is yours.

**A. May the old results stay valid?**
Today everything starts again.
Recommended: yes.

## Done
- 1 Jan the first step
3. **Never shown**
`;

function sandbox(files) {
  const root = path.join(SCRATCH, `r${++seq}`), home = path.join(root, 'home'), lists = path.join(root, 'lists'), dbDir = path.join(root, 'state');
  fs.mkdirSync(home, { recursive: true, mode: 0o700 });
  fs.mkdirSync(lists);
  const env = { PATH: process.env.PATH, HOME: home, HIMMEL_TMP_ROOT: SCRATCH, HIMMEL_STATE_DB_DIR: dbDir };
  const node = (file, ...args) => spawnSync(process.execPath, [path.join(STATE, file), ...args], { env, encoding: 'utf8' });
  const put = (name, text) => fs.writeFileSync(path.join(lists, name), Array.isArray(text) ? text.map((r) => JSON.stringify(r)).join('\n') : text);
  for (const [name, text] of Object.entries(files)) put(name, text);
  const run = (...args) => node('import-work.mjs', lists, ...args);
  const cli = (...args) => { const r = node('himmel-state.mjs', ...args); assert.equal(r.status, 0, r.stderr + r.stdout); return r.stdout; };
  const read = (sql) => { const db = D.openReader(path.join(dbDir, 'himmel-state.db')); try { return db.prepare(sql).all(); } finally { db.close(); } };
  const opened = (r) => Number(r.id.split('-')[1]);
  const rows = (type) => JSON.parse(cli('row', 'list', JSON.stringify({ type }))).sort((a, b) => opened(a) - opened(b));
  const events = () => read('SELECT count(*) c FROM events')[0].c;
  return { put, run, cli, rows, events, lists, home, node };
}
const CONF = JSON.stringify({ ledger: 'ledger.jsonl', needs: 'needs.md' });

const ticket = (n) => `HIMMEL-${n}`;
const wait = (id, wakes, extra) => piece(id, { state: 'waiting', waits: 'another change', wakes, ...extra });
const merged = (s, ...args) => s.node('merge-waits.mjs', '--pr', '42', ...args);
function imported(rows) {
  const s = sandbox({ 'work-import.json': JSON.stringify({ ledger: 'ledger.jsonl' }), 'ledger.jsonl': rows });
  s.cli('enable');
  const r = s.run();
  assert.equal(r.status, 0, r.stderr);
  return s;
}

test('one merge names each matching live row once and distinguishes remaining events from a partial ticket', () => {
  const first = `main:${ticket(7)}`, second = `main:${ticket(8)}`;
  const left = [`main:${ticket(70)}`, 'main:#420', 'row:L3', 'date:2099-12-01 09:00', 'thread:abc', 'run:tests', 'person:Pat, check it'].join(' + ');
  const rows = [
    wait('L1', `${first} + main:#42`, { owner: '', where: 'branch@1234' }),
    wait('L2', `${second} + ${left}`, { state: 'open', next: 'publish' }),
    wait('L3', first), wait('L4', first), wait('L5', left),
    wait('L6', 'main:#42', { state: 'running' }),
  ];
  const s = imported(rows);
  assert.equal(s.rows('work')[1].body.wakes, `${second} + ${left}`);
  rows[2].state = 'done';
  rows[3].state = 'letgo';
  s.put('ledger.jsonl', rows);
  assert.equal(s.run().status, 0);
  const count = s.events();
  const title = `feat: [${ticket(7)}] [${ticket(8)}] also mentions ${ticket(70)}`;
  const call = (contract, text = title, repo = 'org/app') => merged(s, '--title', text, '--contract', contract, '--repo', repo, '--origin', 'org/app', '--base', 'main');
  const r = call('yes');
  assert.equal(r.status, 0, r.stderr);
  const lines = r.stdout.trim().split('\n');
  assert.equal(lines.length, 3);
  assert.match(lines[0], /^ALL L1 .*Piece L1.*branch@1234.*owner: empty.*next: build it/);
  assert.doesNotMatch(lines[0], /partial/);
  assert.match(lines[1], /^PART L2 .*owner: builder-1.*next: publish.*partial/);
  assert.ok(lines[1].endsWith(`left: ${left}`));
  assert.match(lines[2], /^ALL L6 .*main:#42/);
  assert.match(call('no').stdout, /^ALL L1 .*partial/m);
  for (const quiet of [call('yes', `Revert "${title}"`), call('yes', title, 'other/app')]) {
    assert.equal(quiet.status, 0, quiet.stderr);
    assert.equal(quiet.stdout, '');
  }
  assert.equal(s.events(), count);
});

test('time gates use the merge minute, changed or removed wakes replace the old ones, and an empty result is explicit', () => {
  const key = ticket(7), wake = `main:${key} after 2026-03-01 12:00`;
  const s = imported([wait('L1', wake)]);
  const at = (minute) => merged(s, '--at', `2026-03-01 ${minute}`, key);
  assert.equal(at('11:59').stdout, 'waits: none\n');
  assert.equal(at('12:00').stdout, 'waits: none\n');
  assert.match(at('12:01').stdout, /^ALL L1 /);
  s.put('ledger.jsonl', [wait('L1', 'main:#42')]);
  assert.equal(s.run().status, 0);
  assert.match(merged(s).stdout, /^ALL L1 /);
  s.put('ledger.jsonl', [piece('L1')]);
  assert.equal(s.run().status, 0);
  assert.equal(at('12:01').stdout, 'waits: none\n');
});

test('a wake of now is over, and a person named without a question is a known wait', () => {
  const s = imported([wait('L1', 'main:#42 + now'), wait('L2', 'main:#42 + person:Pat'), wait('L3', 'now')]);
  const r = merged(s);
  assert.equal(r.status, 0, r.stderr);
  assert.equal(r.stderr.includes('unknown wait'), false, r.stderr);
  const lines = r.stdout.trim().split('\n');
  assert.equal(lines.length, 2);
  assert.match(lines[0], /^ALL L1 /);
  assert.match(lines[1], /^PART L2 .*left: person:Pat$/);
});

test('rows of the order list that wait without a wake are counted beside none', () => {
  const s = sandbox({ 'work-import.json': JSON.stringify({ order: 'order.md' }),
    'order.md': '### Behind\n| What | Tickets | State | Runs or waits |\n|---|---|---|---|\n| One | 1 | ready | waits for line 1 |\n| Two | 2 | ready | waits |\n| Three | 3 | signed | beside |\n' });
  s.cli('enable');
  const run = s.run();
  assert.equal(run.status, 0, run.stderr);
  const r = merged(s);
  assert.equal(r.status, 0, r.stderr);
  assert.equal(r.stdout, 'waits: none\n2 rows of the order list wait without a machine-readable event\n');
});

test('unknown waits keep known matches visible and never produce a false all or none', () => {
  const s = imported([wait('L1', 'main:#42 + mystery:later'), wait('L2', 'date:2026-02-31 13:15'),
    wait('L3', undefined), wait('L4', 'main:#1 + '), wait('L5', 'run:' + 'x'.repeat(1030)), wait('L6', 'main:#42')]);
  const r = merged(s);
  assert.equal(r.status, 1, r.stderr);
  for (const id of ['L1', 'L2', 'L3', 'L4', 'L5']) assert.match(r.stderr, new RegExp(`unknown wait.*${id}`));
  assert.match(r.stdout, /^PART L1 .*left: mystery:later/m);
  assert.match(r.stdout, /^ALL L6 /m);
  const bad = s.node('merge-waits.mjs', '--pr', '9');
  assert.equal(bad.status, 1);
  assert.equal(bad.stdout, '');
  const absent = merged(sandbox({}));
  assert.equal(absent.status, 1);
  assert.match(absent.stderr, /cannot read.*database/);
  assert.equal(absent.stdout, '');
});

test('a ticket key in small letters frees the row that waits for it', () => {
  const s = imported([wait('L1', `main:${ticket(7)}`)]);
  const small = ticket(7).toLowerCase();
  assert.match(merged(s, '--title', `feat: [${small}] finish`, '--contract', 'yes').stdout, /^ALL L1 /);
  assert.match(merged(s, '--contract', 'yes', small).stdout, /^ALL L1 /);
});

test('repository names are compared without regard to capitals', () => {
  const s = imported([wait('L1', 'main:#42')]);
  assert.match(merged(s, '--repo', 'Org/App', '--origin', 'org/app').stdout, /^ALL L1 /);
});

test('one repository name without the other, or an empty one, is a usage error', () => {
  const s = imported([wait('L1', 'main:#42')]);
  for (const args of [['--repo', 'org/app'], ['--origin', 'org/app'], ['--repo', '', '--origin', ''], ['--repo', 'org/app', '--origin', '']]) {
    const r = merged(s, ...args);
    assert.equal(r.status, 64, args.join(' '));
    assert.equal(r.stdout, '');
  }
});

test('an empty base is not main', () => {
  const s = imported([wait('L1', 'main:#42')]);
  const r = merged(s, '--base', '');
  assert.equal(r.status, 0, r.stderr);
  assert.equal(r.stdout, '');
});

test('a pull request number that can never match is an unknown wait', () => {
  const s = imported([wait('L1', 'main:#0'), wait('L2', 'main:#042'), wait('L3', 'main:#42')]);
  const r = merged(s);
  assert.equal(r.status, 1, r.stderr);
  for (const id of ['L1', 'L2']) assert.match(r.stderr, new RegExp(`unknown wait.*${id}`));
  assert.match(r.stdout, /^ALL L3 /m);
});

test('a wake that is not a text is unknown for its row and the report goes on', () => {
  const s = imported([wait('L1', 'main:#42'), wait('L2', 'main:#42')]);
  const db = D.openWriter(path.join(path.dirname(s.lists), 'state', 'himmel-state.db'));
  db.prepare("UPDATE rows SET body=json_set(body,'$.wakes',7) WHERE json_extract(body,'$.src')='ledger:L1'").run();
  db.close();
  const r = merged(s);
  assert.equal(r.status, 1, r.stderr);
  assert.match(r.stderr, /unknown wait on L1: invalid/);
  assert.match(r.stdout, /^ALL L2 /m);
});

test('without the file that names the lists, without a database or before the rows exist nothing is written', () => {
  const s = sandbox({});
  assert.deepEqual([s.run().status, s.run().stdout], [0, '']);
  s.put('work-import.json', CONF);
  const r = s.run();
  assert.equal(r.status, 0);
  assert.match(r.stdout, /nothing was written/);
});

test('the lists become rows, a second run writes nothing, and a change, an end and a removal follow', () => {
  const s = sandbox({ 'work-import.json': CONF, 'needs.md': NEEDS, 'ledger.jsonl': [piece('L1'), piece('L2', { state: 'waiting', owner: '', waits: 'a turn' }), piece('L3', { state: 'done' }), piece('L4', { state: 'open', owner: '-' })] });
  s.cli('enable');
  const first = s.run();
  assert.equal(first.status, 0, first.stderr);
  assert.deepEqual(s.rows('work').map((r) => [r.body.src, r.state, r.body.who, r.body.waits]), [['ledger:L1', 'running', 'builder-1', ''], ['ledger:L2', 'waiting', '', 'a turn'], ['ledger:L4', 'open', '', '']]);
  assert.equal(s.rows('work')[0].body.since, new Date(1_768_000_000_000).toISOString());
  assert.deepEqual(s.rows('need').map((r) => [r.body.no, r.body.text, r.body.part]), [['1', 'Swap the account', 'Now, when awake'], ['2', 'Try it once', 'Now, when awake'], ['8a', 'A short text', 'Later'], ['A', 'May the old results stay valid?', 'Four questions']]);
  assert.deepEqual(s.rows('list').map((r) => [r.body.text, r.body.written]).sort(), ['ledger', 'needs'].map((n) => [n, fs.statSync(path.join(s.lists, n === 'ledger' ? 'ledger.jsonl' : 'needs.md')).mtime.toISOString()]));
  const events = s.events();
  assert.match(s.run().stdout, /, 0 written/);
  assert.equal(s.events(), events);

  s.put('needs.md', NEEDS.replace(/^1\. .*\n/m, ''));
  s.put('ledger.jsonl', [piece('L1', { state: 'done' }), piece('L2', { state: 'running', owner: 'builder-2' }), piece('L4', { state: 'open' })]);
  assert.equal(s.run().status, 0);
  assert.deepEqual(s.rows('work').map((r) => [r.body.src, r.state]), [['ledger:L1', 'done'], ['ledger:L2', 'running'], ['ledger:L4', 'open']]);
  assert.deepEqual(s.rows('need').filter((r) => r.state === 'open').map((r) => [r.body.no, r.body.place]), [['2', '1'], ['8a', '2'], ['A', '3']]);
  assert.match(s.cli('verify'), /chain ok/);
});

test('a row somebody else changed is theirs', () => {
  const s = sandbox({ 'work-import.json': CONF, 'needs.md': NEEDS, 'ledger.jsonl': [piece('L4', { state: 'open', owner: '' })] });
  s.cli('enable');
  s.run();
  const [{ id }] = s.rows('work');
  s.cli('row', 'claim', JSON.stringify({ id, actor: 'thread-9', role: 'worker' }));
  s.put('ledger.jsonl', [piece('L4', { state: 'done' })]);
  assert.equal(s.run().status, 0);
  assert.deepEqual(s.rows('work').map((r) => [r.state, r.owner]), [['claimed', 'thread-9']]);
});

test('a list that cannot be read keeps its rows and fails the run', () => {
  const s = sandbox({ 'work-import.json': CONF, 'needs.md': NEEDS, 'ledger.jsonl': [piece('L1')] });
  s.cli('enable');
  s.run();
  for (const broken of ['{"id":', '']) {
    s.put('ledger.jsonl', broken);
    const r = s.run();
    assert.equal(r.status, 1);
    assert.match(r.stderr, /not read, its rows stay as they are: ledger/);
    assert.deepEqual(s.rows('work').map((x) => x.state), ['running']);
  }
});

test('a list of needs with everything done closes its rows, one that lost its shape keeps them', () => {
  const s = sandbox({ 'work-import.json': JSON.stringify({ needs: 'needs.md' }), 'needs.md': NEEDS });
  const open = () => s.rows('need').filter((r) => r.state === 'open').length;
  s.cli('enable');
  s.run();
  s.put('needs.md', '# List\n\nnothing here\n');
  assert.deepEqual([s.run().status, open()], [1, 4]);
  s.put('needs.md', '# List\n\n## Now\n\n## Done\n1. **Swap the account**\n');
  assert.deepEqual([s.run().status, open()], [0, 0]);
});

test('a list of needs that lost its shape above Done keeps its rows, Windows line ends change nothing', () => {
  const s = sandbox({ 'work-import.json': JSON.stringify({ needs: 'needs.md' }), 'needs.md': NEEDS });
  const open = () => s.rows('need').filter((r) => r.state === 'open').length;
  s.cli('enable');
  s.run();
  s.put('needs.md', NEEDS.replaceAll('\n', '\r\n'));
  assert.deepEqual([s.run().status, open()], [0, 4]);
  const events = s.events();
  for (const point of ['1) **Swap the account**', '- **Swap the account**', ' 1. **Swap the account**', 'Swap the account']) {
    s.put('needs.md', `# List\n\nWritten today.\n\n## Now\n${point}\n\n## Done\n- the first step\n`);
    const r = s.run();
    assert.deepEqual([point, r.status, open(), s.events()], [point, 1, 4, events]);
    assert.match(r.stderr, /not read, its rows stay as they are: needs/);
  }
  s.put('needs.md', '# List\n1) **Swap the account**\n\n## Done\n');
  assert.deepEqual([s.run().status, open()], [1, 4]);
  s.put('needs.md', '# List\n\nWritten today. In order.\n\n## Now\n\n## Done\n### Yesterday\n1. **Swap the account**\n');
  assert.deepEqual([s.run().status, open()], [0, 0]);
});

test('equal titles and a repeated ledger id are rows of their own, and a second run writes nothing', () => {
  const table = (...states) => `### In front\n| # | What | State | Owner |\n|---|---|---|---|\n${states.map((x, i) => `| ${i + 1} | Cheaper checks | ${x} | lead |`).join('\n')}\n`;
  const s = sandbox({ 'work-import.json': JSON.stringify({ ledger: 'ledger.jsonl', needs: 'needs.md', order: 'order.md' }), 'needs.md': `${NEEDS}\n## Later still\n9. **A short text.** Again.\n`,
    'order.md': table('one', 'two', 'three'), 'ledger.jsonl': [piece('L1'), piece('L1', { next: 'test it' }), piece('L2')] });
  const live = (type) => s.rows(type).filter((r) => r.state !== 'done').map((r) => [r.body.src, r.body.next]);
  s.cli('enable');
  assert.equal(s.run().status, 0);
  const work = [['ledger:L1', 'build it'], ['ledger:L1+', 'test it'], ['ledger:L2', 'build it'], ['order:Cheaper checks', 'one'], ['order:Cheaper checks+', 'two'], ['order:Cheaper checks++', 'three']];
  assert.deepEqual(live('work'), work);
  assert.deepEqual(live('need').map((r) => r[0]).filter((x) => x.includes('short')), ['need:A short text', 'need:A short text+']);
  const events = s.events();
  for (let i = 0; i < 3; i++) assert.match(s.run().stdout, /, 0 written/);
  assert.equal(s.events(), events);
  s.put('order.md', table('four', 'five'));
  s.put('ledger.jsonl', [piece('L1', { next: 'ship it' }), piece('L2')]);
  assert.equal(s.run().status, 0);
  assert.deepEqual(live('work'), [['ledger:L1', 'ship it'], ['ledger:L2', 'build it'], ['order:Cheaper checks', 'four'], ['order:Cheaper checks+', 'five']]);
  assert.match(s.cli('verify'), /chain ok/);
});

test('a row with a secret is left out by its number, the others are written', { skip: spawnSync('gitleaks', ['version']).error ? 'gitleaks is not installed' : false }, () => {
  const token = `ghp_${'a1B2c3D4e5F6'.repeat(3)}`;
  const s = sandbox({ 'work-import.json': CONF, 'needs.md': NEEDS, 'ledger.jsonl': [piece('L1'), piece('L2', { next: `use ${token}` }), piece('L3')] });
  s.cli('enable');
  const r = s.run();
  assert.equal(r.status, 1);
  assert.match(r.stderr, /1 refused by the secret scan: ledger:L2/);
  assert.ok(!(r.stderr + r.stdout).includes(token));
  assert.deepEqual(s.rows('work').map((x) => x.body.src), ['ledger:L1', 'ledger:L3']);
  s.put('ledger.jsonl', [piece('L1', { state: 'done' }), piece('L3')]);
  s.run();
  s.put('ledger.jsonl', [piece('L1', { next: `use ${token}` }), piece('L3')]);
  assert.match(s.run().stderr, /1 refused by the secret scan: ledger:L1/);
  assert.equal(s.rows('list').find((x) => x.body.text === 'ledger').body.lost, '1');
});

test('a point keeps its commands and its line breaks', () => {
  const [, two, , four] = needRows(NEEDS);
  assert.equal(two.data.todo, `In a terminal: \`cd ~/work\`, then type:${BREAK}\`echo probe > /nonexistent/file\``);
  assert.equal(four.data.todo, `Today everything starts again.${BREAK}Recommended: yes.`);
  assert.deepEqual(needRows('## Now\n1. **Run it.** ./deploy\n2. **Look**. Then say so.\n').map((r) => r.data.todo), ['./deploy', 'Then say so.']);
});

test('the order of work gives its two tables, first things first', () => {
  const rows = orderRows('### In front\n| # | What | Tickets | State, 02:59 | Owner | Since |\n|---|---|---|---|---|---|\n| 1 | Cheaper checks | 13 | with the judge | lead | 1 Jan |\n\n### Behind, in this order\n| What | Tickets | State | Runs or waits |\n|---|---|---|---|\n| Fewer messages | 14 | signed | beside |\n| One \\| approval | 15 | ready | waits for line 1 |\n\n### Parked\n| What |\n|---|\n| Nothing |\n');
  assert.deepEqual(rows.map((r) => [r.data.text, r.state, r.data.who, r.data.waits, r.data.next, r.data.place]), [
    ['Cheaper checks', 'running', 'lead', '', 'with the judge', '1'], ['Fewer messages', 'running', '', '', 'signed', '2'], ['One | approval', 'waiting', '', 'line 1', 'ready', '3']]);
});

test("the word in front of a line's state sentence is its state, and nobody means no owner", () => {
  const lines = ['MERGING: up', 'BEING BUILT: red', 'WAITING: held', 'NOBODY: unsent', 'plain'].map((said, i) => `| Line ${i} | ${said} | ${i === 2 ? 'waits for a paper' : 'now'} | lead |`);
  const rows = orderRows(`### In front\n| What | State: next step | Runs or waits | Owner |\n|---|---|---|---|\n${lines.join('\n')}\n`);
  assert.deepEqual(rows.map((r) => [r.data.stage, r.state, r.data.who, r.data.waits, r.data.next]), [
    ['merging', 'running', 'lead', '', 'up'], ['being built', 'running', 'lead', '', 'red'], ['waiting', 'waiting', 'lead', 'a paper', 'held'],
    ['nobody', 'open', '', '', 'unsent'], [undefined, 'running', 'lead', '', 'plain']]);
});

test('a bare word needs no colon, and a line keeps what it waits for whatever its word', () => {
  const rows = orderRows('### In front\n| What | State | Runs or waits | Owner |\n|---|---|---|---|\n| A | NOBODY | now | lead |\n| B | MERGING: queued | waits for a paper | lead |\n');
  assert.deepEqual(rows.map((r) => [r.data.stage, r.state, r.data.who, r.data.waits, r.data.next]), [['nobody', 'open', '', '', ''], ['merging', 'running', 'lead', 'a paper', 'queued']]);
});

test('a line that cannot be read or has an unknown state is counted, and the rest is taken in', () => {
  const s = sandbox({ 'work-import.json': JSON.stringify({ ledger: 'ledger.jsonl' }), 'ledger.jsonl': `${JSON.stringify(piece('L1'))}\n{broken\n${JSON.stringify(piece('L2', { state: 'parked' }))}\n${JSON.stringify(piece('L3', { state: 'parked', ts: 'x' }))}` });
  s.cli('enable');
  assert.equal(s.run().status, 1);
  assert.deepEqual(s.rows('work').map((r) => r.body.src), ['ledger:L1']);
  assert.equal(s.rows('list')[0].body.lost, '3');
  assert.match(s.run().stderr, /not read in full, no row is closed: ledger/);
});

const AUDIT = '2030-01-01-made-up';
const HEADER = ['ticket or key', 'what it is', 'ticket status', 'word', 'worth 1-5'];
const tsv = (...lines) => [HEADER, ...lines].map((l) => l.join('\t')).join('\n');
function audited(ledger, ...lines) {
  const s = sandbox({ 'work-import.json': JSON.stringify({ ledger: 'ledger.jsonl', audits: [`${AUDIT}/all.tsv`] }), 'ledger.jsonl': ledger });
  fs.mkdirSync(path.join(s.lists, AUDIT));
  s.put(`${AUDIT}/all.tsv`, tsv(...lines));
  s.cli('enable');
  const r = s.run();
  assert.equal(r.status, 0, r.stderr);
  return s;
}
const LINES = [['PROJ-31', 'Show a year', 'To Do', 'OPEN', '5'], ['PROJ-32', 'Old idea', 'To Do', 'LET GO: nobody needs it', '1'], ['made-up branch', 'Print labels', '', 'OPEN', '2'], ['PROJ-31', 'Show a year', 'To Do', 'OPEN', '5']];
const workData = (s) => s.rows('work').map((r) => [r.body.src, r.state, r.body.pieces, r.body.main, r.body.end, r.body.proof, r.body.why]);

const pieceRows = (s) => s.rows('piece').map((r) => [r.body.key, r.state, r.body.why ?? '']);

test('the pieces of an audit become rows once each, without the ones let go, and a key that leaves the audit is closed until it is back', () => {
  const s = audited([piece('L1')], ...LINES);
  assert.deepEqual(s.rows('piece').map((r) => [r.body.audit, r.body.key, r.body.text, r.body.worth]), [[AUDIT, 'PROJ-31', 'Show a year', '5'], [AUDIT, 'made-up branch', 'Print labels', '2']]);
  assert.equal(s.rows('list').find((r) => r.body.text === `audit:${AUDIT}`).body.count, '2');
  assert.match(s.run().stdout, /, 0 written/);
  s.put(`${AUDIT}/all.tsv`, tsv(LINES[0]));
  assert.equal(s.run().status, 0);
  assert.deepEqual(pieceRows(s), [['PROJ-31', 'open', ''], ['made-up branch', 'done', 'the audit no longer has this key']]);
  assert.match(s.run().stdout, /, 0 written/);
  s.put(`${AUDIT}/all.tsv`, tsv(...LINES));
  assert.equal(s.run().status, 0);
  assert.deepEqual(pieceRows(s), [['PROJ-31', 'open', ''], ['made-up branch', 'open', '']]);
});

test('an audit that is no longer named closes its pieces and its list, a row somebody else changed stays', () => {
  const s = audited([piece('L1')], ...LINES);
  const [{ id }] = s.rows('piece');
  s.cli('row', 'claim', JSON.stringify({ id, actor: 'thread-9', role: 'worker' }));
  s.put('work-import.json', JSON.stringify({ ledger: 'ledger.jsonl', audits: [] }));
  assert.equal(s.run().status, 0);
  assert.deepEqual(pieceRows(s), [['PROJ-31', 'claimed', ''], ['made-up branch', 'done', 'work-import.json no longer names this audit']]);
  assert.deepEqual(s.rows('list').map((r) => [r.body.text, r.state]).sort(), [[`audit:${AUDIT}`, 'done'], ['ledger', 'open']]);
  assert.deepEqual(s.rows('work').map((r) => r.state), ['running']);
  assert.match(s.run().stdout, /, 0 written/);
});

test('a settings file without a list of audits closes no audit row and says so', () => {
  const s = audited([piece('L1')], ...LINES);
  for (const settings of [{}, { ledger: 'ledger.jsonl' }, { ledger: 'ledger.jsonl', audits: null }]) {
    s.put('work-import.json', JSON.stringify(settings));
    const r = s.run();
    assert.equal(r.status, 1);
    assert.match(r.stderr, /has no "audits" list, so no row of an audit is closed/);
    assert.deepEqual(s.rows('piece').map((x) => x.state), ['open', 'open']);
    assert.deepEqual(s.rows('list').map((x) => x.state), ['open', 'open']);
  }
});

test('while a named audit cannot be read no audit row is closed', () => {
  const s = audited([piece('L1')], ...LINES);
  s.put('work-import.json', JSON.stringify({ ledger: 'ledger.jsonl', audits: ['2030-02-02-not-there/all.tsv'] }));
  const r = s.run();
  assert.equal(r.status, 1);
  assert.match(r.stderr, /not read, its rows stay as they are: 2030-02-02-not-there/);
  assert.deepEqual(s.rows('piece').map((x) => x.state), ['open', 'open']);
  assert.deepEqual(s.rows('list').map((x) => x.state), ['open', 'open']);
});

test('a version column assigns a piece, and a piece without one carries none', () => {
  const s = audited([piece('L1')], ...LINES);
  s.put(`${AUDIT}/all.tsv`, [[...HEADER, 'version'], [...LINES[0], 'v1.2.0'], [...LINES[2], '']].map((l) => l.join('\t')).join('\n'));
  assert.equal(s.run().status, 0);
  assert.deepEqual(s.rows('piece').map((r) => [r.body.key, r.body.version]), [['PROJ-31', 'v1.2.0'], ['made-up branch', undefined]]);
  s.put(`${AUDIT}/all.tsv`, [[...HEADER, 'version'], [...LINES[0], ''], [...LINES[2], '']].map((l) => l.join('\t')).join('\n'));
  assert.equal(s.run().status, 0);
  assert.deepEqual(s.rows('piece').map((r) => [r.body.key, r.body.version]), [['PROJ-31', ''], ['made-up branch', undefined]]);
});

test('a ledger row brings the pieces it names, and a closed one is kept with its change or its reason', () => {
  const named = `${AUDIT}#PROJ-31 + ${AUDIT}#made-up branch`;
  const s = audited([
    piece('L1', { piece: named, main: 'part' }), piece('L2', { state: 'done', piece: `${AUDIT}#A`, next: 'merged as PR 12' }), piece('L3', { state: 'done', piece: `${AUDIT}#B`, where: 'commit 1234567' }),
    piece('L4', { state: 'done', piece: `${AUDIT}#C`, next: 'looks fine' }), piece('L5', { state: 'letgo', piece: `${AUDIT}#D`, next: 'the phone does it' }), piece('L6', { state: 'done' }),
    piece('L7', { state: 'done', piece: `${AUDIT}#E`, where: 'feat/made-up@1a2b3c4d5e6f', next: 'overtaken' }),
  ], ...LINES);
  assert.deepEqual(workData(s), [
    ['ledger:L1', 'running', [`${AUDIT}#PROJ-31`, `${AUDIT}#made-up branch`], 'part', undefined, undefined, undefined],
    ['ledger:L2', 'done', [`${AUDIT}#A`], undefined, 'done', 'PR #12', 'merged as PR 12'],
    ['ledger:L3', 'done', [`${AUDIT}#B`], undefined, 'done', 'commit 1234567', 'build it'],
    ['ledger:L4', 'done', [`${AUDIT}#C`], undefined, 'done', '', 'looks fine'],
    ['ledger:L5', 'done', [`${AUDIT}#D`], undefined, 'letgo', '', 'the phone does it'],
    ['ledger:L7', 'done', [`${AUDIT}#E`], undefined, 'done', '', 'overtaken'],
  ]);
  assert.match(s.run().stdout, /, 0 written/);
});

test('a row that is opened again, or names no piece any more, keeps nothing of its end', () => {
  const s = audited([piece('L1', { state: 'done', piece: `${AUDIT}#A`, next: 'PR 12', main: 'part' }), piece('L2', { state: 'done', piece: `${AUDIT}#B`, next: 'PR 13' })], ...LINES);
  s.put('ledger.jsonl', [piece('L1', { piece: `${AUDIT}#A` }), piece('L2', { state: 'done' })]);
  assert.equal(s.run().status, 0);
  assert.deepEqual(workData(s), [['ledger:L1', 'running', [`${AUDIT}#A`], '', '', '', ''], ['ledger:L2', 'done', [], undefined, '', '', '']]);
  assert.match(s.run().stdout, /, 0 written/);
});

test('the hourly worktree audit keeps lost tips visible until they reach main', () => {
  const s = sandbox({});
  s.cli('enable');
  const repo = path.join(s.lists, 'repo'), cache = path.join(s.lists, 'prs');
  const git = (cwd, ...args) => {
    const r = spawnSync('git', args, { cwd, env: { PATH: process.env.PATH, HOME: s.lists, GIT_CONFIG_NOSYSTEM: '1', GIT_COMMITTER_DATE: '2020-01-01T00:00:00Z' }, encoding: 'utf8' });
    assert.equal(r.status, 0, r.stderr);
    return r.stdout.trim();
  };
  git(s.lists, 'init', '-q', '--object-format=sha1', '-b', 'main', repo);
  git(repo, 'config', 'user.email', 'worker@example.invalid');
  git(repo, 'config', 'user.name', 'worker');
  git(repo, 'remote', 'add', 'origin', 'https://github.com/example/project.git');
  fs.mkdirSync(path.join(repo, 'src'));
  fs.writeFileSync(path.join(repo, 'src', 'tracked'), 'original');
  git(repo, 'add', 'src/tracked');
  git(repo, 'commit', '-qm', 'init');
  git(repo, 'update-ref', 'refs/remotes/origin/main', 'HEAD');
  const old = new Date('2020-01-01');
  const make = (name, ...args) => {
    const dir = path.join(s.lists, name);
    git(repo, 'worktree', 'add', '-q', ...args, dir, 'main');
    if (name !== 'landed') git(dir, 'commit', '--allow-empty', '-qm', name);
    if (name !== 'fresh') {
      fs.utimesSync(dir, old, old);
      fs.utimesSync(path.join(dir, '.git'), old, old);
    }
    return git(dir, 'rev-parse', 'HEAD');
  };
  const lost = make('lost', '-b', 'fix/lost'), detached = make('copy', '--detach');
  make('landed', '--detach');
  make('fresh', '-b', 'fix/current');
  make('held', '--lock', '-b', 'fix/held');
  make('working', '-b', 'fix/working');
  make('edited', '-b', 'fix/edited');
  fs.writeFileSync(path.join(s.lists, 'edited', 'src', 'tracked'), 'recent change');
  make('untracked', '-b', 'fix/untracked');
  fs.writeFileSync(path.join(s.lists, 'untracked', 'src', 'new'), 'recent work');
  fs.utimesSync(path.join(s.lists, 'lost', 'src', 'tracked'), old, old);
  const user = path.join(s.home, '.t3', 'userdata');
  fs.mkdirSync(user, { recursive: true });
  const owners = new DatabaseSync(path.join(user, 'statev2.sqlite'));
  owners.exec('CREATE TABLE orchestration_v2_projection_threads(thread_id, payload_json, deleted_at, archived_at)');
  owners.prepare('INSERT INTO orchestration_v2_projection_threads VALUES (?, ?, NULL, NULL)').run('live', JSON.stringify({ worktreePath: path.join(s.lists, 'working') }));
  owners.close();
  const open = make('open', '-b', 'fix/review'), merged = make('merged', '-b', 'fix/done');
  const snapshot = ['# nwo=example/project', '# scope=all', 'example/project\tfix/review\topen\t' + open, 'example/project\tfix/done\tmerged\t' + merged, '# complete rows=2', ''].join('\n');
  const run = () => s.run(repo, cache);
  const missing = run();
  assert.equal(missing.status, 1);
  assert.match(missing.stderr, /worktree inventory unavailable.*ENOENT/);
  s.put('prs', snapshot);
  const first = run();
  assert.equal(first.status, 0, first.stderr);
  assert.deepEqual(s.rows('piece').map((r) => r.body.key).sort(), [lost, detached].sort());
  assert.match(run().stdout, /, 0 written/);
  s.put('work-import.json', '{}');
  assert.equal(s.run().status, 0);
  s.put('work-import.json', '{"audits":[]}');
  assert.equal(s.run().status, 0);
  assert.deepEqual(s.rows('piece').map((r) => r.state), ['open', 'open']);
  assert.deepEqual(s.rows('list').map((r) => r.state), ['open']);
  git(repo, 'worktree', 'remove', path.join(s.lists, 'lost'));
  assert.equal(run().status, 0);
  assert.equal(s.rows('piece').length, 2);
  assert.equal(s.rows('work').length, 0);
  s.put('prs', snapshot.replace('example/project', 'example/foreign'));
  const foreign = run();
  assert.equal(foreign.status, 1);
  assert.match(foreign.stderr, /foreign PR cache/);
  s.put('prs', snapshot.replace('rows=2', 'rows=3'));
  assert.equal(run().status, 1);
  assert.equal(s.rows('piece').length, 2);
  git(repo, 'update-ref', 'refs/remotes/origin/main', lost);
  git(repo, 'remote', 'set-url', 'origin', 'https://github.com/example/fork.git');
  s.put('prs', snapshot.replaceAll('example/project', 'example/fork'));
  assert.equal(run().status, 0);
  assert.equal(s.rows('work').length, 0);
  assert.deepEqual(s.rows('list').map((r) => r.body.count), ['2', '1']);
  git(repo, 'remote', 'set-url', 'origin', 'https://github.com/example/project.git');
  s.put('prs', snapshot);
  assert.equal(run().status, 0);
  assert.deepEqual(s.rows('work').map((r) => [r.body.pieces, r.body.end, r.body.proof]), [[['worktrees-example/project#' + lost], 'done', 'commit ' + lost]]);
  assert.match(run().stdout, /, 0 written/);
});

test('worktree inventory requires an enabled database even without a work list configuration', () => {
  const s = sandbox({});
  const run = () => s.run(s.lists, path.join(s.lists, 'prs'));
  const missing = run();
  assert.equal(missing.status, 1);
  assert.match(missing.stderr, /state database/);
  s.cli('enable');
  s.cli('disable');
  const disabled = run();
  assert.equal(disabled.status, 1);
  assert.match(disabled.stderr, /state database/);
});
