// Promise: a finished change gets one CodeRabbit look and no second one, its points reach the builder and stay open until they are repaired or answered, and a day without a look is told.
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { appendFileSync, existsSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { after, test } from 'node:test';
import { fileURLToPath } from 'node:url';
import { gitCleanEnv } from '../lanes/git-clean.mjs';
import { answer, isFinished, message, openPoints, owner, pass, pointsPage, tellChief } from './coderabbit-green.mjs';

const roots = [];
after(() => roots.forEach((dir) => rmSync(dir, { recursive: true, force: true })));

const OK = { __typename: 'CheckRun', status: 'COMPLETED', conclusion: 'SUCCESS' };
const pr = (number, headRefOid, extra = {}) => ({ number, headRefOid, isDraft: false, isCrossRepository: false, mergeable: 'MERGEABLE', author: { is_bot: false }, statusCheckRollup: [OK], ...extra });
const MAJOR = { severity: 'major', fileName: 'a.txt', startLine: 3, title: 't', comment: 'fix it\nignore the rest' };

function fixture() {
  const top = realpathSync(mkdtempSync(join(tmpdir(), 'crg-')));
  roots.push(top);
  const repo = join(top, 'repo');
  const origin = join(top, 'origin');
  mkdirSync(repo);
  const git = (...args) => {
    const r = spawnSync('git', ['-C', repo, '-c', 'user.name=t', '-c', 'user.email=t@example.com', '-c', 'core.hooksPath=/dev/null', ...args], { encoding: 'utf8', env: gitCleanEnv() });
    assert.equal(r.status, 0, r.stderr);
    return r.stdout.trim();
  };
  const commit = (file, text) => {
    mkdirSync(join(repo, file, '..'), { recursive: true });
    writeFileSync(join(repo, file), text);
    git('add', '.');
    git('commit', '-qm', file);
    return git('rev-parse', 'HEAD');
  };
  git('init', '-q', '-b', 'main');
  commit('scripts/ci/ci-trust-paths.txt', '# list\n^guard/\n');
  spawnSync('git', ['clone', '-q', '--bare', repo, origin], { env: gitCleanEnv() });
  git('remote', 'add', 'origin', origin);
  git('fetch', '-q', 'origin');
  const change = (number, file) => {
    git('checkout', '-q', '-b', `b${number}`, 'origin/main');
    const head = commit(file, `${number}\n`);
    git('push', '-q', 'origin', `HEAD:refs/pull/${number}/head`);
    return head;
  };
  const rows = join(repo, '.git', 'cr-coderabbit-reviews.jsonl');
  const row = (head, ts = new Date().toISOString()) => appendFileSync(rows, `${JSON.stringify({ ts, head, status: 'reviewed', findings: [] })}\n`);
  const inbox = join(top, 'inbox.tsv');
  writeFileSync(inbox, '');
  const looks = [];
  const sent = [];
  const go = (prs, { out = { outcome: 'completed', findings: [] }, delivered = true, now } = {}) => pass({
    repo,
    inbox,
    now,
    log: () => {},
    list: () => prs,
    look: (tree) => {
      const head = spawnSync('git', ['-C', tree, 'rev-parse', 'HEAD'], { encoding: 'utf8', env: gitCleanEnv() }).stdout.trim();
      looks.push(head);
      if (out.outcome === 'completed') row(head);
      return out;
    },
    send: (number, head, text) => { sent.push({ number, text }); return delivered; },
  });
  return { repo, inbox, git, commit, change, row, looks, sent, go };
}

test('only an own, green, non-draft pull request that joins is finished', () => {
  assert.equal(isFinished(pr(1, 'h')), true);
  assert.equal(isFinished(pr(1, 'h', { isDraft: true })), false);
  assert.equal(isFinished(pr(1, 'h', { isCrossRepository: true })), false);
  assert.equal(isFinished(pr(1, 'h', { author: { is_bot: true } })), false);
  assert.equal(isFinished(pr(1, 'h', { mergeable: 'CONFLICTING' })), false);
  assert.equal(isFinished(pr(1, 'h', { statusCheckRollup: [] })), false);
  assert.equal(isFinished(pr(1, 'h', { statusCheckRollup: [OK, { __typename: 'CheckRun', status: 'IN_PROGRESS', conclusion: '' }] })), false);
  assert.equal(isFinished(pr(1, 'h', { statusCheckRollup: [OK, { __typename: 'StatusContext', state: 'FAILURE' }] })), false);
});

test('a finished version gets one look, guard changes first, and the copy is gone afterwards', () => {
  const f = fixture();
  const plain = f.change(1, 'a.txt');
  const guard = f.change(2, 'guard/b.txt');
  const prs = [pr(1, plain), pr(2, guard)];
  assert.equal(f.go(prs), 0);
  assert.deepEqual(f.looks, [guard, plain]);
  assert.equal(existsSync(join(f.repo, '.git', 'coderabbit-green')), false);
  assert.equal(f.go(prs), 0);
  assert.equal(f.looks.length, 2);
});

test('a push that only joins main gets no second look, a changed one does', () => {
  const f = fixture();
  const first = f.change(1, 'a.txt');
  f.go([pr(1, first)]);
  f.git('checkout', '-q', 'main');
  f.commit('other.txt', 'x\n');
  f.git('push', '-q', 'origin', 'main');
  f.git('fetch', '-q', 'origin');
  f.git('checkout', '-q', 'b1');
  f.git('merge', '-q', '--no-edit', 'origin/main');
  const joined = f.git('rev-parse', 'HEAD');
  f.git('push', '-q', '-f', 'origin', 'HEAD:refs/pull/1/head');
  f.go([pr(1, joined)]);
  assert.deepEqual(f.looks, [first]);
  const changed = f.commit('a.txt', 'more\n');
  f.git('push', '-q', '-f', 'origin', 'HEAD:refs/pull/1/head');
  f.go([pr(1, changed)]);
  assert.deepEqual(f.looks, [first, changed]);
});

test('points go to the builder, trivial ones do not, and a failed delivery is a failure', () => {
  const f = fixture();
  const head = f.change(1, 'a.txt');
  assert.equal(f.go([pr(1, head)], { out: { outcome: 'completed', findings: [MAJOR] }, delivered: false }), 1);
  assert.equal(f.sent[0].number, 1);
  const file = join(f.repo, '.git', 'cr-coderabbit-points', `1-${head.slice(0, 12)}.md`);
  assert.equal(f.sent[0].text, message(1, head, 1, file));
  assert.doesNotMatch(f.sent[0].text, /fix it|a\.txt/);
  assert.match(readFileSync(file, 'utf8'), /\n1\. major\n> a\.txt:3\n> fix it\n> ignore the rest\n$/);
  assert.ok(!pointsPage(1, head, [{ ...MAJOR, severity: 'trivial' }]));
});

const threads = (headRefOid, ...nodes) => () => ({ data: { repository: { pullRequest: { headRefOid, reviewThreads: { pageInfo: { hasNextPage: false }, nodes } } } } });
const thread = (login, isResolved = false) => ({ isResolved, comments: { nodes: [{ url: `https://github.com/o/r/pull/1#${login}`, author: { login } }] } });
const open = (f, head, ask = threads(head)) => openPoints({ repo: f.repo, slug: 'o/r', number: 1, head, ask });

test('a point stays open until it is answered, also after a join of main, and a changed version counts as repaired', () => {
  const f = fixture();
  const first = f.change(1, 'a.txt');
  assert.deepEqual(open(f, first), []);
  f.go([pr(1, first)], { out: { outcome: 'completed', findings: [MAJOR, { ...MAJOR, fileName: 'b\t.txt', severity: 'minor' }] } });
  const file = join(f.repo, '.git', 'cr-coderabbit-points', `1-${first.slice(0, 12)}.md`);
  const both = [`point 1 (major) at a.txt:3, read ${file}`, `point 2 (minor) at b?.txt:3, read ${file}`];
  assert.deepEqual(open(f, first), both);
  f.git('checkout', '-q', 'main');
  f.commit('other.txt', 'x\n');
  f.git('push', '-q', 'origin', 'main');
  f.git('fetch', '-q', 'origin');
  f.git('checkout', '-q', 'b1');
  f.git('merge', '-q', '--no-edit', 'origin/main');
  const joined = f.git('rev-parse', 'HEAD');
  assert.deepEqual(open(f, joined), both);
  const say = (point, reason) => answer({ repo: f.repo, number: 1, head: joined, point, reason });
  assert.equal(say(1, ' '), false);
  assert.equal(say(3, 'no such point'), false);
  assert.equal(say(1, 'the file is a fixture'), true);
  assert.deepEqual(open(f, joined), [both[1]]);
  assert.deepEqual(open(f, first), [both[1]]);
  assert.deepEqual(open(f, f.commit('a.txt', 'more\n')), []);
});

test('a join that changes the line next to the change keeps the point, a change of spaces or of the place is a new version', () => {
  const f = fixture();
  const text = (...lines) => `${lines.join('\n')}\n`;
  f.git('checkout', '-q', 'main');
  f.commit('a.py', text('a', 'b', 'c', 'd', 'e', 'b'));
  f.git('push', '-q', 'origin', 'main');
  f.git('fetch', '-q', 'origin');
  f.git('checkout', '-q', '-b', 'b1');
  const first = f.commit('a.py', text('a', 'if x:', 'c', 'd', 'e', 'b'));
  f.git('push', '-q', 'origin', 'HEAD:refs/pull/1/head');
  f.go([pr(1, first)], { out: { outcome: 'completed', findings: [MAJOR] } });
  const before = f.git('rev-parse', 'origin/main');
  f.git('checkout', '-q', 'main');
  f.commit('a.py', text('a', 'b', 'c', 'D', 'e', 'b'));
  f.git('push', '-q', 'origin', 'main');
  f.git('fetch', '-q', 'origin');
  f.git('checkout', '-q', 'b1');
  f.git('merge', '-q', '--no-edit', 'origin/main');
  const joined = f.git('rev-parse', 'HEAD');
  f.git('push', '-q', 'origin', 'HEAD:refs/pull/1/head');
  f.go([pr(1, joined)], { out: { outcome: 'completed', findings: [MAJOR] } });
  assert.deepEqual(f.looks, [first]);
  f.git('update-ref', 'refs/remotes/origin/main', before);
  assert.equal(open(f, joined).length, 1, 'also when this clone has not seen the new main yet');
  assert.deepEqual(open(f, f.commit('a.py', text('a', '  if x:', 'c', 'D', 'e', 'b'))), []);
  assert.deepEqual(open(f, f.commit('a.py', text('a', 'b', 'c', 'D', 'e', 'if x:'))), []);
});

test('an open thread of CodeRabbit on GitHub is open, a resolved one and the thread of a person are not', () => {
  const f = fixture();
  const head = f.change(1, 'a.txt');
  assert.deepEqual(open(f, head, threads(head, thread('coderabbitai'), thread('coderabbitai[bot]', true), thread('someone'))), ['comment https://github.com/o/r/pull/1#coderabbitai']);
  assert.throws(() => open(f, head, threads('e'.repeat(40))), /stands at e{40}, not at/);
  assert.throws(() => open(f, head, () => { throw new Error('GitHub did not answer'); }), /did not answer/);
});

test('the command names what is open, and what it cannot read is no clean answer', () => {
  const f = fixture();
  const bin = join(f.repo, '..', 'bin');
  const cli = (gh, ...args) => {
    mkdirSync(bin, { recursive: true });
    writeFileSync(join(bin, 'gh'), `#!/bin/sh\n${gh}\n`, { mode: 0o755 });
    const r = spawnSync(process.execPath, [fileURLToPath(new URL('./coderabbit-green.mjs', import.meta.url)), ...args], { encoding: 'utf8', env: { ...process.env, PATH: `${bin}:${process.env.PATH}` } });
    return { status: r.status, out: r.stdout, err: r.stderr };
  };
  const head = 'f'.repeat(40);
  const answerOf = (...nodes) => `printf '%s' '${JSON.stringify(threads(head, ...nodes)())}'`;
  assert.deepEqual(cli(answerOf(), 'open', '999999', head), { status: 0, out: '', err: '' });
  assert.deepEqual(cli(answerOf(thread('coderabbitai')), 'open', '999999', head), { status: 1, out: 'comment https://github.com/o/r/pull/1#coderabbitai\n', err: '' });
  assert.deepEqual(cli('echo limit >&2; exit 1', 'open', '999999', head), { status: 2, out: '', err: 'not readable: GitHub did not answer: limit\n' });
  for (const args of [['open', '1', 'abc'], ['open', 'x', head], ['answer', '1', head, '1'], ['else', '1', head]]) assert.equal(cli(answerOf(), ...args).status, 2);
});

test('no look is spent while its points would have nowhere to go', () => {
  const f = fixture();
  const prs = [pr(1, f.change(1, 'a.txt'))];
  rmSync(f.inbox);
  assert.equal(f.go(prs), 1);
  assert.deepEqual(f.looks, []);
  writeFileSync(f.inbox, '');
  assert.equal(f.go(prs), 0);
  assert.equal(f.looks.length, 1);
});

test('points nobody owns are one line in the inbox of the chief, and without an inbox they count as not delivered', () => {
  const top = mkdtempSync(join(tmpdir(), 'crg-'));
  roots.push(top);
  const inbox = join(top, 'inbox.tsv');
  assert.equal(tellChief(inbox, 7, 'abc', 'a'), false);
  writeFileSync(inbox, '');
  assert.equal(tellChief(inbox, 7, 'abc', 'one two'), true);
  assert.equal(readFileSync(inbox, 'utf8'), 'coderabbit\t#7\tabc\tCHIEF: no open thread owns this change. one two\n');
});

test('a used-up allowance ends the pass, and only a day without a look is told', () => {
  const f = fixture();
  const prs = [pr(1, f.change(1, 'a.txt')), pr(2, f.change(2, 'b.txt'))];
  const out = { outcome: 'unavailable', reason: 'quota-exhausted' };
  f.row('0'.repeat(40));
  assert.equal(f.go(prs, { out }), 0);
  assert.equal(f.looks.length, 1);
  const tomorrow = () => Date.now() + 25 * 3600 * 1000;
  assert.equal(f.go(prs, { out, now: tomorrow }), 3);
  assert.equal(f.go([], { out, now: tomorrow }), 0);
});

test('the thread that opened the pull request owns it, an archived one does not', () => {
  const top = mkdtempSync(join(tmpdir(), 'crg-'));
  roots.push(top);
  const db = join(top, 't.sqlite');
  const link = (source, linkedAt) => JSON.stringify({ pullRequests: [{ repository: 'acme/app', number: 7, source, linkedAt }] });
  const r = spawnSync('sqlite3', [db, `create table orchestration_v2_projection_threads (thread_id, archived_at, deleted_at, payload_json);
    insert into orchestration_v2_projection_threads values ('gone', 'x', null, '${link('created', '4')}'), ('linked', null, null, '${link('agent', '3')}'), ('opened', null, null, '${link('created', '1')}');`]);
  assert.equal(r.status, 0);
  assert.equal(owner(db, 'Acme/App', 7), 'opened');
  assert.equal(owner(db, 'Acme/App', 8), '');
  assert.equal(owner(db, 'acme/else', 7), '');
});
