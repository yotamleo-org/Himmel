// Promise: after a pass every branch and work tree has one row, a pass with no change writes nothing, a computer that was not read closes nothing, a deleted name closes its row, and only tree-rows writes these rows.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import crypto from 'node:crypto';
import { spawnSync, execFileSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import * as D from '../db.mjs';

const STATE = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const BASE = path.join(os.userInfo().homedir, 'himmel_tmp');
fs.mkdirSync(BASE, { recursive: true, mode: 0o700 });
const SCRATCH = fs.mkdtempSync(path.join(BASE, 'state-tree-rows.'));
process.on('exit', () => fs.rmSync(SCRATCH, { recursive: true, force: true }));
let seq = 0;

function sandbox() {
  const root = path.join(SCRATCH, `r${++seq}`);
  const home = path.join(root, 'home');
  const far = path.join(root, 'far');
  const bin = path.join(root, 'bin');
  const repo = path.join(home, 'repo');
  const dbDir = path.join(root, 'state');
  for (const d of [home, bin, far]) fs.mkdirSync(d, { recursive: true, mode: 0o700 });
  fs.writeFileSync(path.join(bin, 'ssh'), `#!/usr/bin/env bash\n[ ! -e '${root}/ssh-down' ] || exit 255\n[ ! -e '${root}/during' ] || . '${root}/during'\ncd '${home}' && PATH='${far}':"$PATH" && export PATH && eval "\${@: -1}"\n`, { mode: 0o755 });
  fs.writeFileSync(path.join(far, 'uname'), '#!/usr/bin/env bash\necho far-host\n', { mode: 0o755 });
  const env = { PATH: `${bin}:${process.env.PATH}`, HOME: home, HIMMEL_TMP_ROOT: SCRATCH, HIMMEL_STATE_DB_DIR: dbDir, GIT_CONFIG_GLOBAL: '/dev/null', GIT_CONFIG_NOSYSTEM: '1', JIRA_PROJECT_KEY: 'PROJ' };
  const git = (...args) => execFileSync('git', ['-C', repo, '-c', 'user.name=t', '-c', 'user.email=t@t', ...args], { env, encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] }).trim();
  execFileSync('git', ['init', '-q', '-b', 'main', repo], { env });
  git('commit', '-q', '--allow-empty', '-m', 'one');
  git('remote', 'add', 'origin', 'https://github.com/o/r');
  const hub = path.join(root, 'hub.git');
  execFileSync('git', ['init', '-q', '--bare', hub], { env });
  git('config', `url.${hub}.insteadOf`, 'https://github.com/o/r');
  const publish = `git -C '${hub}' fetch -q '${repo}' main:main`;
  const pull = (number, head) => git('push', '-q', 'origin', `${head}:refs/pull/${number}/head`);
  const run = (script, ...args) => spawnSync(process.execPath, [path.join(STATE, script), ...args], { env, encoding: 'utf8' });
  assert.equal(run('himmel-state.mjs', 'enable').status, 0);
  const dbPath = path.join(dbDir, 'himmel-state.db');
  const events = () => { const db = D.openReader(dbPath); try { return db.prepare('SELECT count(*) c FROM events').get().c; } finally { db.close(); } };
  const tree = (...args) => run('tree-rows.mjs', ...args);
  const pass = (...args) => { const r = tree('sync', '--repo', repo, ...args); assert.equal(r.status, 0, r.stderr + r.stdout); return r; };
  const rows = (...args) => { const r = tree('list', '--json', ...args); assert.equal(r.status, 0, r.stderr); return JSON.parse(r.stdout); };
  const branch = (name, ...args) => rows('--type', 'branch', ...args).find((r) => r.body.name === name);
  const work = (name) => {
    git('checkout', '-q', '-b', name, 'main');
    git('commit', '-q', '--allow-empty', '-m', name);
    const head = git('rev-parse', 'HEAD');
    git('checkout', '-q', 'main');
    return head;
  };
  return { root, home, repo, env, git, run, tree, pass, rows, branch, work, pull, publish, hub, events, dbPath };
}

test('T1 a new branch with work is in no query before a pass and listed with its head and ticket after it', () => {
  const s = sandbox();
  s.pass();
  const head = s.work('feat/proj-7-thing');
  assert.equal(s.branch('feat/proj-7-thing'), undefined);
  s.pass();
  const r = s.branch('feat/proj-7-thing');
  assert.deepEqual([r.state, r.body.head, r.body.ticket], ['underway', head, 'PROJ-7']);
  assert.deepEqual(s.rows('--ownerless').map((x) => x.body.name), ['feat/proj-7-thing']);
  assert.equal(s.branch('main').state, 'merged');
});

test('T2 a second pass with no change writes no event', () => {
  const s = sandbox();
  s.work('a');
  s.pass();
  const before = s.events();
  assert.match(s.pass().stdout, /: 0 events/);
  assert.equal(s.events(), before);
});

test('T3 a work tree has a row with its maker, the lock shows, and the maker holds the branch born with it', () => {
  const s = sandbox();
  const dir = path.join(s.root, 'wt');
  s.git('worktree', 'add', '-q', '-b', 'b', dir);
  fs.writeFileSync(path.join(s.git('-C', dir, 'rev-parse', '--absolute-git-dir'), 'himmel-owner'), 'made 2026-01-01T00:00:00Z\nthread thread-a\nsession unknown\n');
  s.pass();
  const tree = () => s.rows('--type', 'worktree').find((r) => r.body.path === dir);
  assert.deepEqual([tree().state, tree().body.branch, tree().body.made_by], ['present', 'b', 'thread-a']);
  assert.equal(s.branch('b').body.holder, 'thread-a');
  s.git('worktree', 'lock', dir);
  s.pass();
  assert.equal(tree().state, 'locked');
  s.git('worktree', 'unlock', dir);
  s.git('worktree', 'remove', dir);
  s.pass();
  assert.equal(tree(), undefined);
});

test('T4 a deleted name closes its row as lost or merged and the same name later is a new row', () => {
  const s = sandbox();
  s.work('gone-lost');
  s.git('branch', 'gone-merged', 'main');
  s.pass();
  const first = s.branch('gone-lost').id;
  s.git('branch', '-q', '-D', 'gone-lost', 'gone-merged');
  s.pass();
  const end = (name) => s.branch(name, '--state', 'gone').body.end;
  assert.deepEqual([end('gone-lost'), end('gone-merged')], ['lost', 'merged']);
  s.work('gone-lost');
  s.pass();
  assert.notEqual(s.branch('gone-lost').id, first);
});

test('T5 the other computer is read over ssh, and a failed read closes none of its rows while this one is still written', () => {
  const s = sandbox();
  s.work('a');
  s.pass('--ssh', 'other');
  assert.equal(s.branch('a', '--host', 'other').state, 'underway');
  fs.writeFileSync(path.join(s.root, 'ssh-down'), '');
  s.work('b');
  const r = s.tree('sync', '--repo', s.repo, '--ssh', 'other');
  assert.equal(r.status, 1, r.stderr);
  assert.match(r.stderr, /other was not read whole/);
  assert.equal(s.rows('--type', 'branch', '--state', 'gone').length, 0);
  assert.ok(s.branch('a', '--host', 'other'));
  assert.ok(s.branch('b'));
});

test('T6 with the database disabled a pass exits non-zero and writes nothing', () => {
  const s = sandbox();
  assert.equal(s.run('himmel-state.mjs', 'disable').status, 0);
  const before = s.events();
  const r = s.tree('sync', '--repo', s.repo);
  assert.equal(r.status, 9, r.stderr);
  assert.equal(s.events(), before);
});

test('T7 the first fill takes a sorted state only for the sorted head, and runs once', () => {
  const s = sandbox();
  const kept = s.work('kept');
  s.work('moved');
  const seed = path.join(s.root, 'seed.tsv');
  fs.writeFileSync(seed, `kept\t${kept.slice(0, 10)}\tbuilt\tfinished and left\nmoved\t${'0'.repeat(40)}\taside\told\n`);
  const r = s.tree('fill', seed, '--repo', s.repo);
  assert.equal(r.status, 0, r.stderr);
  assert.deepEqual([s.branch('kept').state, s.branch('kept').body.why], ['built', 'finished and left']);
  assert.equal(s.branch('moved').state, 'underway');
  assert.equal(s.tree('fill', seed, '--repo', s.repo).status, 4);
  s.git('checkout', '-q', 'kept');
  s.git('commit', '-q', '--allow-empty', '-m', 'more');
  s.git('checkout', '-q', 'main');
  s.pass();
  assert.equal(s.branch('kept').state, 'underway');
});

test('T8 a name the secret scan flags is left out and reported, and the others are written', () => {
  const s = sandbox();
  const secret = `ghp_${crypto.randomBytes(30).toString('hex').slice(0, 36)}`;
  s.work(secret);
  s.work('clean');
  const r = s.pass();
  assert.match(r.stderr, /left out/);
  assert.ok(!`${r.stdout}${r.stderr}`.includes(secret));
  assert.ok(s.branch('clean'));
  assert.equal(s.branch(secret), undefined);
});

test('T9 the row commands cannot write branch or worktree rows', () => {
  const s = sandbox();
  s.pass();
  const id = s.branch('main').id;
  const before = s.events();
  const open = s.run('himmel-state.mjs', 'row', 'open', JSON.stringify({ type: 'branch', actor: 'a', role: 'worker', data: { text: 'x' } }));
  const claim = s.run('himmel-state.mjs', 'row', 'claim', JSON.stringify({ id, actor: 'a', role: 'worker' }));
  const tree = s.rows('--type', 'worktree')[0].id;
  const held = s.run('himmel-state.mjs', 'row', 'claim', JSON.stringify({ id: tree, actor: 'a', role: 'worker' }));
  const made = s.run('himmel-state.mjs', 'row', 'open', JSON.stringify({ type: 'worktree', actor: 'a', role: 'worker', data: { text: 'x' } }));
  for (const r of [open, claim, held, made]) assert.match(r.stderr, /only scripts\/state\/tree-rows\.mjs/);
  assert.equal(s.events(), before);
});

test('T10 an open pull request at the head shows as pr with its number, and falls back when it ends without a merge', () => {
  const s = sandbox();
  const head = s.work('p');
  s.pass();
  Object.assign(process.env, s.env);
  const feed = (run, kind, body) => {
    const db = D.openWriter(s.dbPath);
    D.acquireLease(db, run);
    D.write(db, [{ kind, subject: 'o/r#3', actor: 'f', actor_role: 'ingest', trust: 'claim', body: { repo: 'o/r', number: 3, ...body } }], { fence: { generation: 1, run } });
    db.close();
  };
  feed('r1', 'pr.seen', { branch: 'p', author: 'a', is_draft: 0, is_fork: 0, created_at: '2026-01-01T00:00:00Z', head });
  s.pass();
  assert.deepEqual([s.branch('p').state, s.branch('p').body.pr], ['pr', '3']);
  feed('r2', 'pr.gone', {});
  s.pass();
  assert.equal(s.branch('p').state, 'underway');
});

test('T11 a head that moves without a state change is written only once the branch has rested an hour', () => {
  const s = sandbox();
  const first = s.work('busy');
  s.pass();
  const move = (date) => {
    s.git('checkout', '-q', 'busy');
    execFileSync('git', ['-C', s.repo, '-c', 'user.name=t', '-c', 'user.email=t@t', 'commit', '-q', '--allow-empty', '-m', 'more'], { env: { ...s.env, ...(date ? { GIT_COMMITTER_DATE: date } : {}) } });
    const head = s.git('rev-parse', 'HEAD');
    s.git('checkout', '-q', 'main');
    return head;
  };
  move();
  assert.match(s.pass().stdout, /: 0 events/);
  assert.equal(s.branch('busy').body.head, first);
  const rested = move('2026-01-01T00:00:00Z');
  s.pass();
  assert.equal(s.branch('busy').body.head, rested);
});

test('T12 a pass over another checkout closes nothing', () => {
  const s = sandbox();
  s.work('mine');
  s.pass();
  const other = path.join(s.root, 'other');
  execFileSync('git', ['init', '-q', '-b', 'main', other], { env: s.env });
  execFileSync('git', ['-C', other, '-c', 'user.name=t', '-c', 'user.email=t@t', 'commit', '-q', '--allow-empty', '-m', 'one'], { env: s.env });
  const r = s.tree('sync', '--repo', other);
  assert.equal(r.status, 1, r.stderr);
  assert.match(r.stderr, /another checkout/);
  assert.ok(s.branch('mine'));
});

test('T13 a maker stamped after the row holds the branch, and a removed folder shows as prunable', () => {
  const s = sandbox();
  const dir = path.join(s.root, 'wt');
  s.git('worktree', 'add', '-q', '-b', 'late', dir);
  s.pass();
  assert.equal(s.branch('late').body.holder, undefined);
  fs.writeFileSync(path.join(s.git('-C', dir, 'rev-parse', '--absolute-git-dir'), 'himmel-owner'), 'thread thread-b\n');
  s.pass();
  assert.equal(s.branch('late').body.holder, 'thread-b');
  fs.rmSync(dir, { recursive: true });
  s.pass();
  assert.equal(s.branch('late').body.holder, '');
  assert.equal(s.rows('--type', 'worktree').find((r) => r.body.path === dir).body.prunable, 'yes');
});

test('T14 a broken ref name is not printed', () => {
  const s = sandbox();
  s.pass();
  const name = `broken-${crypto.randomBytes(8).toString('hex')}`;
  fs.writeFileSync(path.join(s.repo, '.git', 'refs', 'heads', name), '');
  const r = s.tree('sync', '--repo', s.repo);
  assert.equal(r.status, 1, r.stderr);
  assert.match(r.stderr, /a broken ref/);
  assert.ok(!`${r.stdout}${r.stderr}`.includes(name));
});

test('T15 a squash-merged pull request counts as merged, also once the name is gone, and two of one name are both read', () => {
  const s = sandbox();
  const head = s.work('p');
  s.pass();
  Object.assign(process.env, s.env);
  const feed = (run, number, kind, body, extra = []) => {
    const db = D.openWriter(s.dbPath);
    D.acquireLease(db, run);
    D.write(db, [{ kind, subject: `o/r#${number}`, actor: 'f', actor_role: 'ingest', trust: 'claim', body: { repo: 'o/r', number, ...body } }, ...extra], { fence: { generation: 1, run } });
    db.close();
  };
  const seen = { branch: 'p', author: 'a', is_draft: 0, is_fork: 0, created_at: '2026-01-01T00:00:00Z' };
  feed('r1', 3, 'pr.seen', { ...seen, head });
  feed('r2', 4, 'pr.seen', { ...seen, head: '0'.repeat(40) });
  s.pass();
  assert.deepEqual([s.branch('p').state, s.branch('p').body.pr], ['pr', '3']);
  const db = D.openWriter(s.dbPath);
  D.transact(db, (tx) => tx.append({ kind: 'merge.recorded', subject: 'PROJ-1', actor: 'f', actor_role: 'system', trust: 'exec', body: { repo: 'o/r', number: 3, ticket: 'PROJ-1', sha: '1'.repeat(40), contract: 'yes' } }), { rows: true });
  db.close();
  feed('r3', 3, 'pr.gone', {});
  s.git('branch', '-q', '-D', 'p');
  s.pass();
  assert.equal(s.branch('p', '--state', 'gone').body.end, 'merged');
});

test('T16 an inherited GIT_DIR does not turn the pass to another repository', () => {
  const s = sandbox();
  s.work('mine');
  const other = path.join(s.root, 'other');
  execFileSync('git', ['init', '-q', '-b', 'main', other], { env: s.env });
  s.env.GIT_DIR = path.join(other, '.git');
  s.pass();
  assert.ok(s.branch('mine'));
});

test('T17 a removed work tree leaves its branch ownerless again', () => {
  const s = sandbox();
  const dir = path.join(s.root, 'wt');
  s.git('worktree', 'add', '-q', '-b', 'b', dir);
  fs.writeFileSync(path.join(s.git('-C', dir, 'rev-parse', '--absolute-git-dir'), 'himmel-owner'), 'thread thread-a\n');
  s.pass();
  assert.equal(s.branch('b').body.holder, 'thread-a');
  s.git('worktree', 'remove', dir);
  s.pass();
  assert.equal(s.branch('b').body.holder, '');
});

test('T18 a second computer that is this one is refused, and its own main counts for its branches', () => {
  const s = sandbox();
  fs.writeFileSync(path.join(s.root, 'far', 'uname'), `#!/usr/bin/env bash\necho '${os.hostname()}'\n`);
  const r = s.tree('sync', '--repo', s.repo, '--ssh', 'alias');
  assert.equal(r.status, 1, r.stderr);
  assert.match(r.stderr, /is this computer/);
  assert.equal(s.rows('--host', 'alias').length, 0);
  fs.writeFileSync(path.join(s.root, 'far', 'uname'), '#!/usr/bin/env bash\necho far-host\n');
  const far = path.join(s.home, 'far-repo');
  execFileSync('git', ['clone', '-q', s.repo, far], { env: s.env });
  const g = (...a) => execFileSync('git', ['-C', far, '-c', 'user.name=t', '-c', 'user.email=t@t', ...a], { env: s.env });
  g('checkout', '-q', '-b', 'landed');
  g('commit', '-q', '--allow-empty', '-m', 'two');
  g('update-ref', 'refs/remotes/origin/main', 'HEAD');
  s.pass('--ssh', 'other', '--ssh-repo', 'far-repo');
  assert.equal(s.branch('landed', '--host', 'other').state, 'merged');
});

test('T19 the same second checkout under another name is refused', () => {
  const s = sandbox();
  s.pass('--ssh', 'other');
  const r = s.tree('sync', '--repo', s.repo, '--ssh', 'alias');
  assert.equal(r.status, 1, r.stderr);
  assert.match(r.stderr, /under another name/);
  assert.equal(s.rows('--host', 'alias').length, 0);
});

test('T20 a deleted branch whose head is on the second computer main closes as merged', () => {
  const s = sandbox();
  const far = path.join(s.home, 'far-repo');
  execFileSync('git', ['clone', '-q', s.repo, far], { env: s.env });
  const g = (...a) => execFileSync('git', ['-C', far, '-c', 'user.name=t', '-c', 'user.email=t@t', ...a], { env: s.env });
  g('checkout', '-q', '-b', 'later');
  g('commit', '-q', '--allow-empty', '-m', 'two');
  s.pass('--ssh', 'other', '--ssh-repo', 'far-repo');
  g('update-ref', 'refs/remotes/origin/main', 'HEAD');
  g('checkout', '-q', 'main');
  g('branch', '-q', '-D', 'later');
  s.pass('--ssh', 'other', '--ssh-repo', 'far-repo');
  assert.equal(s.branch('later', '--host', 'other', '--state', 'gone').body.end, 'merged');
});

test('T23 a kept pass writes nothing before the first fill and keeps rows after it', () => {
  const s = sandbox();
  s.work('a');
  const before = s.events();
  assert.match(s.pass('--kept').stdout, /: 0 events/);
  assert.equal(s.events(), before);
  s.pass();
  s.work('b');
  s.pass('--kept');
  assert.equal(s.branch('b').state, 'underway');
});

test('T21 waits names what each unmerged branch waits for, ownerless first', () => {
  const s = sandbox();
  const head = s.work('feat/proj-8-thing');
  s.pass();
  const due = () => { const r = s.tree('waits', '--json'); assert.equal(r.status, 0, r.stderr); return JSON.parse(r.stdout); };
  assert.deepEqual(due().map((w) => [w.wait, w.who, w.name, w.ticket, w.head]), [['not known', '', 'feat/proj-8-thing', 'PROJ-8', head]]);
  const dir = path.join(s.root, 'wt');
  s.git('worktree', 'add', '-q', '-b', 'mine', dir, 'feat/proj-8-thing');
  fs.writeFileSync(path.join(s.git('-C', dir, 'rev-parse', '--absolute-git-dir'), 'himmel-owner'), 'made 2026-01-01T00:00:00Z\nthread thread-a\nsession unknown\n');
  s.pass();
  assert.deepEqual(due().map((w) => [w.name, w.who]), [['feat/proj-8-thing', ''], ['mine', 'thread-a']]);
  assert.notEqual(s.tree('waits', '--repo', s.repo).status, 0);
});

test('T22 waits follows the state of the branch and the furthest step recorded at its head', () => {
  const s = sandbox();
  const J = 'the independent reviewer (judge)', C = 'the chief', M = 'the agent or the chief';
  const cases = [
    ['under', 'underway', '', [], ['not known', '']],
    ['proj-1-built', 'built', '', [], ['Review it', J]],
    ['built-reviewed', 'built', '', ['reviewed'], ['Run the checks', '']],
    ['built-passed', 'built', '', ['reviewed', 'checks-passed'], ['Report ready', '']],
    ['built-refused', 'built', '', ['checks-passed', 'checks-refused'], ['Fix it and run the checks again', '']],
    ['built-repaired', 'built', '', ['checks-refused', 'checks-passed'], ['Report ready', '']],
    ['approved', 'approved', '', [], ['Upload it', '']],
    ['approved-up', 'approved', '1', [], ['not known', '']],
    ['open', 'pr', '2', [], ['not known', '']],
    ['recorded', 'pr', '3', ['recorded'], ['Finish the checks and report ready', '']],
    ['ready', 'pr', '4', ['ready'], ['Go through the final checklist', C]],
    ['checklist', 'pr', '5', ['ready', 'checklist'], ['Decide on the go', C]],
    ['judged', 'pr', '6', ['ready', 'judge'], ['Sign the go', C]],
    ['refused-late', 'pr', '14', [], ['Fix it and run the checks again', '']],
    ['chief-read', 'pr', '7', ['chief'], ['Sign the go', C]],
    ['signed', 'pr', '8', ['judge', 'go-signed'], ['Merge it', M]],
    ['signed-recorded', 'pr', '9', ['go-signed', 'recorded'], ['Merge it', M]],
    ['signed-late-ready', 'pr', '10', ['go-signed', 'ready'], ['Merge it', M]],
    ['by-hand', 'pr', '11', ['go-signed', 'manual-merge'], null],
    ['landed', 'pr', '12', ['merged'], null],
    ['older-head', 'pr', '13', [], ['Report ready again', '']],
    ['landed-unnumbered', 'underway', '', [], null],
    ['signed-unnumbered', 'underway', '', [], ['not known', '']],
  ];
  const heads = new Map(cases.map(([name]) => [name, s.work(name)]));
  const seed = path.join(s.root, 'seed.tsv');
  fs.writeFileSync(seed, cases.map(([name, state, pr]) => [name, heads.get(name), state, '', '', '', pr].join('\t')).join('\n') + '\n');
  const filled = s.tree('fill', seed, '--repo', s.repo);
  assert.equal(filled.status, 0, filled.stderr + filled.stdout);
  for (const [name, , pr, steps] of cases) {
    for (const step of steps) {
      const r = s.run('himmel-state.mjs', 'go-step', 'set', 'PROJ-1', pr || '0', heads.get(name), step);
      assert.equal(r.status, 0, r.stderr + r.stdout);
    }
  }
  assert.equal(s.run('himmel-state.mjs', 'go-step', 'set', 'PROJ-1', '99', heads.get('open'), 'go-signed').status, 0);
  assert.equal(s.run('himmel-state.mjs', 'go-step', 'set', 'PROJ-1', '13', s.git('rev-parse', 'main'), 'ready').status, 0);
  assert.equal(s.run('himmel-state.mjs', 'go-step', 'set', 'PROJ-2', '0', heads.get('proj-1-built'), 'checks-refused').status, 0);
  assert.equal(s.run('himmel-state.mjs', 'go-step', 'set', 'PROJ-1', '14', heads.get('refused-late'), 'checks-passed').status, 0);
  assert.equal(s.run('himmel-state.mjs', 'go-step', 'set', 'PROJ-1', '0', heads.get('refused-late'), 'checks-refused').status, 0);
  assert.equal(s.run('himmel-state.mjs', 'go-step', 'set', 'PROJ-1', '20', heads.get('landed-unnumbered'), 'merged').status, 0);
  assert.equal(s.run('himmel-state.mjs', 'go-step', 'set', 'PROJ-1', '21', heads.get('signed-unnumbered'), 'go-signed').status, 0);
  const r = s.tree('waits', '--json');
  assert.equal(r.status, 0, r.stderr);
  const list = JSON.parse(r.stdout);
  assert.deepEqual(list.filter((w) => !(Date.parse(w.since) > 0)), []);
  const got = Object.fromEntries(list.map((w) => [w.name, [w.wait, w.who]]));
  assert.deepEqual(got, Object.fromEntries(cases.filter((c) => c[4]).map((c) => [c[0], c[4]])));
  console.log(s.tree('waits').stdout);
});

test('T24 a squash merge without a merge record counts as merged by the pull request head and its number on main', () => {
  const s = sandbox();
  s.pull(5, s.work('squashed'));
  s.pull(6, s.work('never-merged'));
  s.pull(7, s.work('gone-after'));
  s.pull(8, s.work('went-on'));
  s.git('checkout', '-q', 'went-on');
  s.git('commit', '-q', '--allow-empty', '-m', 'more');
  s.git('checkout', '-q', 'main');
  for (const subject of ['feat: a (#5)', 'fix: after (#6) again', 'feat: c (#7)', 'feat: d (#8)']) s.git('commit', '-q', '--allow-empty', '-m', subject);
  s.pass();
  assert.deepEqual(['squashed', 'never-merged', 'gone-after', 'went-on'].map((n) => s.branch(n).state), ['merged', 'underway', 'merged', 'underway']);
  s.git('branch', '-q', '-D', 'gone-after');
  s.pass();
  assert.equal(s.branch('gone-after', '--state', 'gone').body.end, 'merged');
});

test('T25 with the pull request heads unreadable the pass still writes, says so, and keeps a merged row merged', () => {
  const s = sandbox();
  s.pull(5, s.work('squashed'));
  s.git('commit', '-q', '--allow-empty', '-m', 'feat: a (#5)');
  s.pass();
  fs.rmSync(s.hub, { recursive: true });
  s.work('later');
  const r = s.pass();
  assert.match(r.stderr, /pull request heads were not read/);
  assert.deepEqual([s.branch('squashed').state, s.branch('later').state], ['merged', 'underway']);
});

test('T26 a name deleted while the pull request heads are unreadable stays open until they are read again', () => {
  const s = sandbox();
  s.pull(5, s.work('squashed'));
  s.pass();
  s.git('commit', '-q', '--allow-empty', '-m', 'feat: a (#5)');
  s.git('branch', '-q', '-D', 'squashed');
  fs.renameSync(s.hub, `${s.hub}.away`);
  s.pass();
  assert.equal(s.branch('squashed').state, 'underway');
  fs.renameSync(`${s.hub}.away`, s.hub);
  s.pass();
  assert.equal(s.branch('squashed', '--state', 'gone').body.end, 'merged');
});

test('T27 a subject on main that names an open pull request does not make its head merged', () => {
  const s = sandbox();
  const head = s.work('still-open');
  s.pull(9, head);
  Object.assign(process.env, s.env);
  const db = D.openWriter(s.dbPath);
  D.acquireLease(db, 'r1');
  D.write(db, [{ kind: 'pr.seen', subject: 'o/r#9', actor: 'f', actor_role: 'ingest', trust: 'claim', body: { repo: 'o/r', number: 9, branch: 'still-open', author: 'a', is_draft: 0, is_fork: 0, created_at: '2026-01-01T00:00:00Z', head } }], { fence: { generation: 1, run: 'r1' } });
  db.close();
  s.git('commit', '-q', '--allow-empty', '-m', 'docs: a note (#9)');
  s.pass();
  assert.equal(s.branch('still-open').state, 'pr');
  s.git('checkout', '-q', 'still-open');
  s.git('commit', '-q', '--allow-empty', '-m', 'last push');
  s.pull(9, s.git('rev-parse', 'HEAD'));
  s.git('checkout', '-q', 'main');
  s.git('branch', '-q', '-D', 'still-open');
  s.pass();
  assert.equal(s.branch('still-open').state, 'pr');
  const after = D.openWriter(s.dbPath);
  D.acquireLease(after, 'r2');
  D.write(after, [{ kind: 'pr.gone', subject: 'o/r#9', actor: 'f', actor_role: 'ingest', trust: 'claim', body: { repo: 'o/r', number: 9 } }], { fence: { generation: 1, run: 'r2' } });
  after.close();
  s.pass();
  assert.equal(s.branch('still-open', '--state', 'gone').body.end, 'merged');
});

test('T28 a name deleted before main here has the squash commit stays open until main is fetched', () => {
  const s = sandbox();
  s.pull(5, s.work('squashed'));
  s.pass();
  s.git('commit', '-q', '--allow-empty', '-m', 'feat: a (#5)');
  const theirs = s.git('rev-parse', 'HEAD');
  execFileSync('bash', ['-c', s.publish], { env: s.env });
  s.git('reset', '-q', '--keep', 'HEAD~1');
  s.git('branch', '-q', '-D', 'squashed');
  s.pass();
  assert.equal(s.branch('squashed').state, 'underway');
  s.git('merge', '-q', '--ff-only', theirs);
  s.pass();
  assert.equal(s.branch('squashed', '--state', 'gone').body.end, 'merged');
});

test('T29 a merge and delete while the other computer is being read closes no row as lost', () => {
  const s = sandbox();
  s.pull(5, s.work('squashed'));
  execFileSync('bash', ['-c', s.publish], { env: s.env });
  s.pass('--ssh', 'other');
  const g = `git -C '${s.repo}' -c user.name=t -c user.email=t@t`;
  fs.writeFileSync(path.join(s.root, 'during'), `${g} commit -q --allow-empty -m 'feat: a (#5)' && ${s.publish} && ${g} reset -q --keep HEAD~1 && ${g} branch -q -D squashed\n`);
  s.pass('--ssh', 'other');
  assert.equal(s.git('-C', s.hub, 'log', '-1', '--format=%s', 'main'), 'feat: a (#5)');
  assert.equal(s.git('branch', '--list', 'squashed'), '');
  assert.equal(s.branch('squashed', '--host', 'other').state, 'underway');
});

test('T30 the merge step closes the rows of the merged branch, and a later pass does not open them again', () => {
  const s = sandbox();
  const dir = path.join(s.root, 'wt');
  const commit = (m) => s.git('-C', dir, 'commit', '-q', '--allow-empty', '-m', m);
  s.git('worktree', 'add', '-q', '-b', 'feat/x', dir);
  commit('work');
  const head = s.git('rev-parse', 'feat/x');
  s.pass();
  const r = s.tree('merged', '--repo', s.repo, '--branch', 'feat/x', '--head', head, '--pr', '5');
  assert.equal(r.status, 0, r.stderr);
  assert.match(r.stdout, /2 rows closed/);
  assert.equal(s.branch('feat/x'), undefined);
  assert.equal(s.rows('--type', 'worktree').some((w) => w.body.branch === 'feat/x'), false);
  assert.deepEqual(s.rows('--state', 'gone').map((x) => [x.type, x.body.end]).sort(), [['branch', 'merged'], ['worktree', 'merged']]);
  assert.match(s.pass().stdout, /: 0 events/);
  commit('more');
  s.pass();
  assert.equal(s.branch('feat/x').state, 'underway');
  assert.equal(s.rows('--type', 'worktree').some((w) => w.body.branch === 'feat/x'), true);
});

test('T31 the merge step leaves a branch with work beyond the merged head open', () => {
  const s = sandbox();
  const head = s.work('feat/x');
  s.git('checkout', '-q', 'feat/x');
  s.git('commit', '-q', '--allow-empty', '-m', 'not merged');
  s.git('checkout', '-q', 'main');
  s.pass();
  const r = s.tree('merged', '--repo', s.repo, '--branch', 'feat/x', '--head', head);
  assert.match(r.stdout, /0 rows closed/, r.stderr);
  assert.equal(s.branch('feat/x').state, 'underway');
});

test('T32 the merge step closes the other computer row only at exactly the merged head', () => {
  const s = sandbox();
  execFileSync('git', ['clone', '-q', s.repo, path.join(s.home, 'theirs')], { env: s.env });
  const head = s.git('rev-parse', 'main');
  s.pass('--ssh', 'far', '--ssh-repo', 'theirs');
  const other = s.git('commit-tree', '-m', 'apart', s.git('rev-parse', 'main^{tree}'));
  assert.match(s.tree('merged', '--repo', s.repo, '--branch', 'main', '--head', other).stdout, /0 rows closed/);
  const unrelated = path.join(s.root, 'unrelated');
  execFileSync('git', ['clone', '-q', s.repo, unrelated], { env: s.env });
  assert.match(s.tree('merged', '--repo', unrelated, '--branch', 'main', '--head', head).stdout, /: 0 rows closed/);
  assert.match(s.tree('merged', '--repo', s.repo, '--branch', 'main', '--head', head).stdout, /rows closed/);
  assert.equal(s.rows('--type', 'branch', '--host', 'far').length, 0);
});

test('T33 closed rows stay closed for a tree with no known owner and for a branch that catches up to the merged head', () => {
  const s = sandbox();
  const dir = path.join(s.root, 'wt');
  s.git('worktree', 'add', '-q', '-b', 'feat/x', dir);
  fs.writeFileSync(path.join(s.repo, '.git', 'worktrees', 'wt', 'himmel-owner'), 'thread unknown\nmade 2026-01-01T00:00:00Z\n');
  const behind = s.git('rev-parse', 'feat/x');
  s.git('-C', dir, 'commit', '-q', '--allow-empty', '-m', 'work');
  const head = s.git('rev-parse', 'feat/x');
  s.git('-C', dir, 'reset', '-q', '--hard', behind);
  s.pass();
  assert.match(s.tree('merged', '--repo', s.repo, '--branch', 'feat/x', '--head', head).stdout, /2 rows closed/);
  assert.match(s.pass().stdout, /: 0 events/);
  s.git('-C', dir, 'reset', '-q', '--hard', head);
  assert.match(s.pass().stdout, /: 0 events/);
});

test('T34 the work tree row follows what git has checked out there, not what the last pass saw', () => {
  const s = sandbox();
  const head = s.work('feat/x');
  s.pass();
  s.git('checkout', '-q', 'feat/x');
  assert.match(s.tree('merged', '--repo', s.repo, '--branch', 'feat/x', '--head', head).stdout, /2 rows closed/);
  assert.match(s.pass().stdout, /: 0 events/);
});

test('T35 the feed closes the rows of a merged pull request it records, once, and leaves a fork name alone', () => {
  const s = sandbox();
  const dir = path.join(s.root, 'wt');
  s.git('worktree', 'add', '-q', '-b', 'feat/x', dir);
  s.git('-C', dir, 'commit', '-q', '--allow-empty', '-m', 'work');
  const heads = ['feat/x', 'forked', 'broken'].map((n) => (n === 'feat/x' ? s.git('rev-parse', n) : s.work(n)));
  s.pass();
  const gh = path.join(s.root, 'gh'), list = path.join(s.root, 'list');
  fs.writeFileSync(gh, `#!/usr/bin/env bash\necho "$*" >>'${gh}.calls'\ncat '${list}'\n`, { mode: 0o755 });
  Object.assign(s.env, { STATE_FEED_GH_READ: gh, GH_REPO: 'o/r', WORKER_SESSION_JIRA_STATUS: '0' });
  const pr = (number, headRefName, headRefOid, isCrossRepository) => ({ number, title: 'chore: no ticket', mergeCommit: { oid: 'a'.repeat(40) }, mergedAt: '2026-12-30T22:00:00Z', headRefName, headRefOid, isCrossRepository });
  fs.writeFileSync(list, JSON.stringify([pr(1, 'broken', 'no-head', false), pr(2, 'forked', heads[1], true), pr(3, 'feat/x', heads[0], false)]));
  const feed = () => s.run('himmel-state.mjs', 'import', 'github-merges', s.repo, path.join(s.root, 'cursor'));
  const first = feed();
  assert.equal(first.status, 0, first.stderr + first.stdout);
  assert.match(first.stderr, /pull request 1 were not closed/);
  assert.match(fs.readFileSync(`${gh}.calls`, 'utf8'), /headRefName,headRefOid,isCrossRepository/);
  assert.deepEqual(s.rows('--state', 'gone').map((x) => [x.type, x.body.end, x.body.by]).sort(), [['branch', 'merged', 'merge'], ['worktree', 'merged', 'merge']]);
  assert.deepEqual([s.branch('forked').state, s.branch('broken').state], ['underway', 'underway']);
  const events = s.events();
  assert.equal(feed().status, 0);
  assert.equal(s.events(), events);
  assert.equal(fs.readFileSync(`${gh}.calls`, 'utf8').trim().split('\n').length, 2);
});

test('T36 a deleted branch whose recorded head holds work beyond the merged head is not closed as merged', () => {
  const s = sandbox();
  const head = s.work('feat/x');
  s.git('checkout', '-q', 'feat/x');
  s.git('commit', '-q', '--allow-empty', '-m', 'not merged');
  s.git('checkout', '-q', 'main');
  s.pass();
  s.git('branch', '-q', '-D', 'feat/x');
  const r = s.tree('merged', '--repo', s.repo, '--branch', 'feat/x', '--head', head);
  assert.match(r.stdout, /: 0 rows closed/, r.stderr);
  assert.equal(s.branch('feat/x').state, 'underway');
});

test('T37 a merged head that this checkout does not have closes nothing and says so', () => {
  const s = sandbox();
  s.work('feat/x');
  s.pass();
  const r = s.tree('merged', '--repo', s.repo, '--branch', 'feat/x', '--head', 'f'.repeat(40));
  assert.notEqual(r.status, 0);
  assert.match(r.stderr, /merged head is not in this checkout/);
  assert.equal(s.branch('feat/x').state, 'underway');
});

test('T38 a pass that writes while the close reads git makes the close give up, not close the newer rows', () => {
  const s = sandbox();
  const head = s.work('feat/x');
  s.pass();
  const real = execFileSync('bash', ['-c', 'command -v git'], { env: s.env, encoding: 'utf8' }).trim();
  const bin = s.env.PATH.split(':')[0];
  const armed = path.join(s.root, 'armed');
  const shim = [
    '#!/usr/bin/env bash',
    `if [ -e '${armed}' ] && [[ " $* " == *" worktree list "* ]]; then`,
    `  mv '${armed}' '${armed}.used'`,
    `  '${real}' -C '${s.repo}' branch late`,
    `  '${process.execPath}' '${path.join(STATE, 'tree-rows.mjs')}' sync --repo '${s.repo}' >/dev/null`,
    'fi',
    `exec '${real}' "$@"`,
  ];
  fs.writeFileSync(path.join(bin, 'git'), `${shim.join('\n')}\n`, { mode: 0o755 });
  fs.writeFileSync(armed, '');
  const r = s.tree('merged', '--repo', s.repo, '--branch', 'feat/x', '--head', head);
  assert.notEqual(r.status, 0, r.stdout);
  assert.match(r.stderr, /another pass wrote meanwhile/);
  assert.equal(s.branch('feat/x').state, 'underway');
});
