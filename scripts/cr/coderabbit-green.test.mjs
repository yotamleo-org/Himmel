// Promise: a finished change gets one CodeRabbit look and no second one, its points reach the builder, and a day without a look is told.
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { appendFileSync, existsSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { after, test } from 'node:test';
import { gitCleanEnv } from '../lanes/git-clean.mjs';
import { isFinished, message, owner, pass, pointsPage, tellChief } from './coderabbit-green.mjs';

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
