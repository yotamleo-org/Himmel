// Tests: scripts/state/lines.mjs
// Promise: drift names a line whose tickets are all closed or that names a closed one, and a front line whose sentence is old.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const STATE = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const BASE = path.join(os.userInfo().homedir, 'himmel_tmp');
fs.mkdirSync(BASE, { recursive: true, mode: 0o700 });
const SCRATCH = fs.mkdtempSync(path.join(BASE, 'state-drift.'));
process.on('exit', () => fs.rmSync(SCRATCH, { recursive: true, force: true }));

test('drift prints nothing when all is well, else one line per finding', () => {
  const home = path.join(SCRATCH, 'home'), mirror = path.join(home, '.himmel', 'state', 'jira-mirror', 'PROJ');
  fs.mkdirSync(mirror, { recursive: true, mode: 0o700 });
  const ticket = (key, category) => fs.writeFileSync(path.join(mirror, `${key}.md`), `---\nkey: "${key}"\nstatusCategory: "${category}"\n---\n\nstatusCategory: "Done"\n`);
  ticket('PROJ-1', 'To Do');
  ticket('PROJ-2', 'Done');
  const env = { PATH: process.env.PATH, HOME: home, HIMMEL_TMP_ROOT: SCRATCH, HIMMEL_STATE_DB_DIR: path.join(SCRATCH, 'state') };
  const node = (at, script, ...args) => {
    const r = spawnSync(process.execPath, [path.join(STATE, script), ...args], { env: { ...env, HIMMEL_STATE_NOW: at }, encoding: 'utf8' });
    assert.equal(r.status, 0, r.stderr);
    return r.stdout;
  };
  const at = '2026-12-01T10:00:00.000Z';
  const add = (what, tickets, place = '--front') => node(at, 'lines.mjs', 'shift', place, what, '--by', 't', '--why', 'w', '--owner', 'mcp:o', '--tickets', tickets, ...(place === '--front' ? [] : ['--runs', 'word:operator']));
  node(at, 'himmel-state.mjs', 'enable');
  add('open work', 'PROJ-1');
  const threads = path.join(SCRATCH, 'one-running.json'), prs = path.join(SCRATCH, 'no-prs.json');
  fs.writeFileSync(threads, JSON.stringify([{ threadId: 't1', title: 'PROJ-1 build', ticket: 'PROJ-1', state: 'running' }, { threadId: 'mcp:o', title: 'o', ticket: null, state: 'waiting' }]));
  fs.writeFileSync(prs, '[]');
  const quiet = ['--threads', threads, '--prs', prs, '--merged', prs];
  assert.equal(node('2026-12-01T12:00:00.000Z', 'lines.mjs', 'drift', ...quiet), '');
  add('half closed', 'PROJ-1,PROJ-2', '--behind');
  add('all closed', 'PROJ-2', '--park');
  const found = node('2026-12-01T14:00:00.000Z', 'lines.mjs', 'drift', ...quiet).trim().split('\n').map((l) => l.replace(/ l-\d+ /, ' ')).sort();
  assert.deepEqual(found, [
    'dead ticket: all closed: every ticket is closed (PROJ-2)',
    'dead ticket: half closed names closed PROJ-2',
    'old state: open work: no new sentence since 2026-12-01T10:00:00.000Z',
  ]);
});

test('drift names outside work, an unmanned front line, a settled owner, a lying branch, an unrecorded shift and a wait nobody takes', () => {
  const root = path.join(SCRATCH, 'second'), home = path.join(root, 'home'), repo = path.join(root, 'repo'), bucket = path.join(root, 'bucket');
  for (const dir of [home, repo, bucket]) fs.mkdirSync(dir, { recursive: true, mode: 0o700 });
  const env = { PATH: process.env.PATH, HOME: home, HIMMEL_TMP_ROOT: SCRATCH, HIMMEL_STATE_DB_DIR: path.join(root, 'state') };
  const run = (command, args, extra = {}) => {
    const r = spawnSync(command, args, { env: { ...env, ...extra }, encoding: 'utf8' });
    assert.equal(r.status, 0, r.stderr);
    return r.stdout;
  };
  const old = { GIT_COMMITTER_DATE: '2026-11-01T10:00:00Z', GIT_AUTHOR_DATE: '2026-11-01T10:00:00Z' };
  const git = (...args) => run('git', ['-C', repo, '-c', 'user.name=t', '-c', 'user.email=t@example.com', ...args], old);
  git('init', '-q', '-b', 'main');
  git('commit', '-q', '--allow-empty', '-m', 'base');
  git('update-ref', 'refs/remotes/origin/main', 'HEAD');
  git('checkout', '-q', '-b', 'feat/left');
  git('commit', '-q', '--allow-empty', '-m', 'work');
  const work = git('rev-parse', 'HEAD').trim();
  git('checkout', '-q', '-b', 'feat/squashed');
  git('commit', '-q', '--allow-empty', '-m', 'merged as a squash');
  const squashed = git('rev-parse', 'HEAD').trim();

  const at = '2026-12-01T10:00:00.000Z';
  const state = (script, ...args) => run(process.execPath, [path.join(STATE, script), ...args], { HIMMEL_STATE_NOW: at });
  state('himmel-state.mjs', 'enable');
  state('lines.mjs', 'shift', '--front', 'unmanned', '--by', 't', '--why', 'w', '--owner', 'thread:gone');
  state('lines.mjs', 'shift', '--park', 'left behind', '--by', 't', '--why', 'w', '--owner', 'thread:lead', '--runs', 'word:operator');

  const left = JSON.parse(state('himmel-state.mjs', 'row', 'list', '{"type":"line"}')).find((r) => r.body.what === 'left behind').id;
  state('lines.mjs', 'state', left, 'parked', '--by', 't', '--branch', 'feat/left');
  state('lines.mjs', 'shift', '--park', 'already merged', '--by', 't', '--why', 'w', '--owner', 'thread:lead', '--runs', 'word:operator');
  const done = JSON.parse(state('himmel-state.mjs', 'row', 'list', '{"type":"line"}')).find((r) => r.body.what === 'already merged').id;
  state('lines.mjs', 'state', done, 'parked', '--by', 't', '--branch', 'feat/squashed');

  const file = (name, text) => { const p = path.join(root, name); fs.writeFileSync(p, text); return p; };
  const threads = file('threads.json', JSON.stringify([
    { threadId: 'thread:lead', title: 'lead', ticket: null, state: 'waiting' },
    { threadId: 'thread:stray', title: 'PROJ-9 stray build', ticket: 'PROJ-9', state: 'running' },
    { threadId: 'thread:chief', title: 'the chief', ticket: null, state: 'running', role: 'chief' },
    { threadId: 'thread:judge', title: 'a judge', ticket: null, state: 'running', role: 'judge' },
    { threadId: 'thread:reader', title: 'Reader #1', ticket: null, state: 'running', role: 'builder' },
  ]));
  const doc = file('chief.md', '- SHIFT 2026-12-01T11:00:00Z web first\n');
  const wait = (id, text, head) => JSON.stringify({ op: 'add', id, kind: 'step', chief: 'c', epoch: '18', text, metadata: { taker: 'thread:gone', head } }) + '\n';
  fs.writeFileSync(path.join(bucket, 'owed.jsonl'), wait('o1', 'merge the fix', work) + wait('o2', 'already in', squashed)
    + wait('o3', 'a patch', { path: '/nowhere.patch', sha256: '0'.repeat(64) }));
  const next = file('next.md', 'nothing carried\n');
  fs.writeFileSync(doc, '- SHIFT 2026-12-01T11:00:00Z web first\n\n## Live state\nPROJ-7 is open\n');
  fs.mkdirSync(path.join(home, '.himmel', 'state', 'jira-mirror', 'PROJ'), { recursive: true });
  fs.writeFileSync(path.join(home, '.himmel', 'state', 'jira-mirror', 'PROJ', 'PROJ-7.md'), '---\nstatusCategory: "To Do"\n---\n');
  const merged = file('merged.json', JSON.stringify([{ headRefOid: squashed }]));

  const out = run(process.execPath, [path.join(STATE, 'lines.mjs'), 'drift', '--threads', threads, '--prs', file('prs.json', '[]'), '--repo', repo, '--doc', doc, '--bucket', bucket, '--next', next, '--merged', merged],
    { HIMMEL_STATE_NOW: '2026-12-01T12:00:00.000Z' });
  assert.deepEqual(out.trim().split('\n').map((l) => l.replace(/ l-\d+ /, ' ')).sort(), [
    'lying: left behind: branch feat/left has commits, no pull request and no agent for a day',
    'no taker: merge the fix: thread:gone is settled and ' + work + ' is not on main',
    'nobody on it: unmanned: no running agent and no open pull request',
    'not carried: PROJ-7 is open, in the old chief\'s files and not in the successor\'s doc',
    'not checked: a patch: thread:gone is settled and drift cannot tell whether its patch is on main',
    'old record: a SHIFT or GOAL word of 2026-12-01T11:00:00Z is newer than the record',
    'outside: PROJ-9 stray build (thread:stray) is on no line',
    'settled owner: unmanned: thread:gone is not an open thread of this project',
  ].sort());
  const bin = path.join(root, 'bin');
  fs.mkdirSync(bin);
  const github = (body) => {
    fs.writeFileSync(path.join(bin, 'gh'), `#!/bin/sh\n${body}\n`, { mode: 0o755 });
    return run(process.execPath, [path.join(STATE, 'lines.mjs'), 'drift', '--threads', threads, '--prs', file('prs.json', '[]'), '--repo', repo, '--bucket', bucket],
      { HIMMEL_STATE_NOW: '2026-12-01T12:00:00.000Z', PATH: `${bin}:${process.env.PATH}` });
  };
  const answers = github(`case "$2" in *${squashed}*) echo '["${squashed}"]';; *) echo 'gh: No commit found for SHA (HTTP 422)' >&2; exit 1;; esac`);
  assert.match(answers, /^lying: l-\d+ left behind: /m);
  assert.match(answers, /^no taker: merge the fix: /m);
  assert.doesNotMatch(answers, /already (in|merged)/);
  const silent = github("echo 'no network' >&2; exit 1");
  assert.match(silent, /^not checked: l-\d+ left behind: whether branch feat\/left was merged$/m);
  assert.match(silent, /^not checked: merge the fix: /m);
  fs.writeFileSync(doc, '- 18:19 as the SHIFT 18:11 said\n- GOAL 2026-12-01T09:00:00Z\nnew order, SHIFT 05:50\n');
  assert.match(run(process.execPath, [path.join(STATE, 'lines.mjs'), 'drift', '--threads', threads, '--prs', file('prs.json', '[]'), '--merged', merged, '--repo', repo, '--doc', doc]),
    /^not checked: 2 SHIFT or GOAL words in the chief doc carry no date$/m);
});
