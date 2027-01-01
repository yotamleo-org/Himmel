import assert from 'node:assert/strict';
import { spawn, spawnSync } from 'node:child_process';
import { chmodSync, cpSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, symlinkSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { after, test } from 'node:test';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { gitCleanEnv } from '../lanes/git-clean.mjs';
import { countReviews } from '../handover/coderabbit-count.mjs';
import { allHimmelOrigins, branchExists, classifyCheckout, held, isHimmelOrigin, judgeDisposition, normalizeReview, run, summary } from './coderabbit-local.mjs';

const roots = [];
after(() => roots.forEach((dir) => rmSync(dir, { recursive: true, force: true })));

const USAGE = (remaining) => JSON.stringify({ type: 'status', phase: 'usage', includedReviews: { state: 'available', remaining, limit: 10 } });
const FINDING = JSON.stringify({ type: 'finding', severity: 'major', fileName: 'a.txt', title: 't', codegenInstructions: 'fix it', startLine: 1 });
const COMPLETE = (extra = {}) => JSON.stringify({ type: 'complete', status: 'review_completed', findings: 0, ...extra });

function sh(dir, ...args) {
  const r = spawnSync('git', ['-C', dir, '-c', 'user.name=t', '-c', 'user.email=t@example.com', '-c', 'core.hooksPath=/dev/null', ...args], { encoding: 'utf8', env: gitCleanEnv() });
  assert.equal(r.status, 0, r.stderr);
  return r.stdout.trim();
}

function fixture({ usage = USAGE(5), review = [COMPLETE()], exit = 0 } = {}) {
  const top = mkdtempSync(join(tmpdir(), 'crl-'));
  roots.push(top);
  const repo = join(top, 'repo');
  mkdirSync(repo);
  sh(repo, 'init', '-q', '-b', 'main');
  writeFileSync(join(repo, 'a.txt'), 'one\n');
  sh(repo, 'add', '.');
  sh(repo, 'commit', '-qm', 'base');
  sh(repo, 'checkout', '-qb', 'feat');
  writeFileSync(join(repo, 'a.txt'), 'two\n');
  sh(repo, 'commit', '-qam', 'change');
  const log = join(top, 'calls.log');
  const cli = join(top, 'coderabbit');
  writeFileSync(join(top, 'usage'), `${usage}\n`);
  writeFileSync(join(top, 'review'), `${review.join('\n')}\n`);
  writeFileSync(cli, `#!/usr/bin/env bash\nprintf '%s\\n' "$*" >> '${log}'\nif [ "$1" = usage ]; then cat '${top}/usage'; exit 0; fi\ncat '${top}/review'\nexit ${exit}\n`);
  chmodSync(cli, 0o755);
  const calls = () => (existsSync(log) ? readFileSync(log, 'utf8').trim().split('\n') : []);
  const opts = { cwd: repo, base: 'main', cli, stateDir: join(top, 'state'), classify: () => 'himmel-code' };
  return { top, repo, opts, calls, reviews: () => calls().filter((c) => c.startsWith('review')) };
}

test('findings from NDJSON are normalized and a blocking gate is completed', () => {
  const f = fixture({ review: [FINDING, COMPLETE({ findings: 1, gate: { status: 'blocked' } })], exit: 2 });
  const out = run(f.opts);
  assert.equal(out.outcome, 'completed');
  assert.equal(out.blocking, true);
  assert.deepEqual(out.findings.map((x) => [x.severity, x.fileName, x.comment]), [['major', 'a.txt', 'fix it']]);
  const mb = sh(f.repo, 'merge-base', 'main', 'HEAD');
  assert.deepEqual(f.reviews(), [`review --committed --base-commit ${mb} --deep --agent --gate major`]);
});

test('a completed result is cached by input hash and a new head misses', () => {
  const f = fixture();
  assert.equal(run(f.opts).outcome, 'completed');
  assert.equal(run(f.opts).cached, true);
  assert.equal(f.reviews().length, 1);
  writeFileSync(join(f.repo, 'a.txt'), 'three\n');
  sh(f.repo, 'commit', '-qam', 'more');
  assert.equal(run(f.opts).cached, undefined);
  assert.equal(f.reviews().length, 2);
});

test('partial completion, stale checkpoint and malformed output are never completed', () => {
  const cases = [
    [[COMPLETE({ unreviewedFileCount: 3 })], 0, 'unreviewed-files'],
    [[COMPLETE({ outcome: 'failed' })], 0, 'outcome-failed'],
    [[COMPLETE({ reused: true })], 0, 'stale-checkpoint'],
    [[COMPLETE({ status: 'review_skipped' })], 0, 'review_skipped'],
    [['not json', COMPLETE()], 0, 'malformed-output'],
    [[FINDING], 0, 'no-complete-event'],
    [[COMPLETE()], 1, 'exit-1'],
    [[COMPLETE({ findings: 2 })], 0, 'findings-missing'],
    [[COMPLETE({ findings: 'many' })], 0, 'findings-missing'],
    [[COMPLETE()], 2, 'gate-without-finding'],
    [[JSON.stringify({ type: 'error', message: 'boom' }), COMPLETE()], 0, 'error-event'],
  ];
  for (const [review, exit, reason] of cases) {
    const f = fixture({ review, exit });
    const out = run(f.opts);
    assert.deepEqual([out.outcome, out.reason], ['incomplete', reason]);
    run(f.opts);
    assert.equal(f.reviews().length, 2, `${reason} must not be cached`);
  }
});

test('exhausted or unreadable quota refuses without a review', () => {
  for (const [usage, reason] of [[USAGE(0), 'quota-exhausted'], ['garbage', 'quota-unknown']]) {
    const f = fixture({ usage });
    const out = run(f.opts);
    assert.deepEqual([out.outcome, out.reason], ['unavailable', reason]);
    assert.equal(f.reviews().length, 0);
  }
});

test('a rate-limit error is unavailable and its retry window is honored', () => {
  const f = fixture({ review: [JSON.stringify({ type: 'error', errorType: 'rate_limit', message: 'Review limit reached, try in 7 minutes' })], exit: 1 });
  const out = run({ ...f.opts, now: () => 1000 });
  assert.deepEqual([out.outcome, out.reason, out.retryAfterMs], ['unavailable', 'rate-limited', 420000]);
  const calls = f.calls().length;
  assert.equal(run({ ...f.opts, now: () => 2000 }).reason, 'rate-limited');
  assert.equal(f.calls().length, calls);
});

test('a live lock holder past the wait limit refuses; a dead one is reclaimed', () => {
  const f = fixture();
  mkdirSync(f.opts.stateDir, { recursive: true });
  writeFileSync(join(f.opts.stateDir, 'review.lock'), String(process.pid));
  assert.equal(run({ ...f.opts, waitMs: 0 }).reason, 'busy');
  assert.equal(f.calls().length, 0);
  writeFileSync(join(f.opts.stateDir, 'review.lock'), String(spawnSync('true').pid));
  assert.equal(run(f.opts).outcome, 'completed');
});

const deadPid = () => spawnSync('true').pid;

function snapshot(repo, stateDir, pid) {
  const tag = `${sh(repo, 'rev-parse', 'HEAD').slice(0, 12)}-${pid}-1`;
  const dir = join(stateDir, `snapshot-${tag}`);
  const branch = `coderabbit-local/${tag}`;
  mkdirSync(stateDir, { recursive: true });
  sh(repo, 'worktree', 'add', '-q', '-b', branch, dir);
  return { dir, branch };
}

const hasBranch = (repo, branch) => sh(repo, 'branch', '--list', branch) !== '';

test('the lock holder reaps dead-PID snapshot worktrees, husks and their branches', () => {
  const f = fixture();
  const pid = deadPid();
  const own = snapshot(f.repo, f.opts.stateDir, pid);
  const other = fixture();
  const foreign = snapshot(other.repo, f.opts.stateDir, deadPid());
  const husk = join(f.opts.stateDir, `snapshot-0123456789ab-${pid}-2`);
  mkdirSync(join(husk, 'sub'), { recursive: true });
  const bystander = 'coderabbit-local/unrelated';
  sh(f.repo, 'branch', bystander);
  assert.equal(run(f.opts).outcome, 'completed');
  for (const [repo, { dir, branch }] of [[f.repo, own], [other.repo, foreign]]) {
    assert.equal(existsSync(dir), false, dir);
    assert.equal(hasBranch(repo, branch), false, branch);
    assert.equal(sh(repo, 'worktree', 'list').split('\n').length, 1);
  }
  assert.equal(existsSync(husk), false);
  assert.equal(hasBranch(f.repo, bystander), true);
});

test('a live-PID or still-held snapshot and its branch are preserved', async () => {
  const f = fixture();
  const kept = [snapshot(f.repo, f.opts.stateDir, process.pid), snapshot(f.repo, f.opts.stateDir, 1)];
  let child;
  if (process.platform === 'linux') {
    const busy = snapshot(f.repo, f.opts.stateDir, deadPid());
    child = spawn('sleep', ['60'], { cwd: busy.dir, stdio: 'ignore' });
    await new Promise((done) => child.on('spawn', done));
    kept.push(busy);
  }
  try {
    assert.equal(run(f.opts).outcome, 'completed');
    for (const { dir, branch } of kept) {
      assert.equal(existsSync(join(dir, 'a.txt')), true, dir);
      assert.equal(hasBranch(f.repo, branch), true, branch);
    }
  } finally {
    child?.kill();
  }
});

const HAS_LSOF = process.platform === 'darwin' && !spawnSync('lsof', ['-v'], { stdio: 'ignore' }).error;
const darwinOnly = { skip: HAS_LSOF ? false : 'needs macOS with lsof' };
const waitSpawn = (child) => new Promise((done) => child.on('spawn', done));

test('macOS: a live process whose cwd is inside a dead-PID snapshot keeps it', darwinOnly, async () => {
  const f = fixture();
  const busy = snapshot(f.repo, f.opts.stateDir, deadPid());
  const child = spawn('sleep', ['60'], { cwd: busy.dir, stdio: 'ignore' });
  await waitSpawn(child);
  try {
    assert.equal(run(f.opts).outcome, 'completed');
    assert.equal(existsSync(join(busy.dir, 'a.txt')), true);
    assert.equal(hasBranch(f.repo, busy.branch), true);
  } finally {
    child.kill();
  }
});

test('macOS: a live process holding a file open inside a dead-PID snapshot keeps it', darwinOnly, async () => {
  const f = fixture();
  const busy = snapshot(f.repo, f.opts.stateDir, deadPid());
  const child = spawn('sh', ['-c', 'exec 3<"$1"; exec sleep 60', 'sh', join(busy.dir, 'a.txt')], { cwd: tmpdir(), stdio: 'ignore' });
  await waitSpawn(child);
  try {
    assert.equal(run(f.opts).outcome, 'completed');
    assert.equal(existsSync(join(busy.dir, 'a.txt')), true);
    assert.equal(hasBranch(f.repo, busy.branch), true);
  } finally {
    child.kill();
  }
});

test('macOS: an unheld dead-PID snapshot is not held and is still reaped', darwinOnly, () => {
  const f = fixture();
  const idle = snapshot(f.repo, f.opts.stateDir, deadPid());
  assert.equal(held(idle.dir), false);
  assert.equal(run(f.opts).outcome, 'completed');
  assert.equal(existsSync(idle.dir), false);
  assert.equal(hasBranch(f.repo, idle.branch), false);
});

test('macOS: a missing lsof binary fails closed', darwinOnly, () => {
  const dir = mkdtempSync(join(tmpdir(), 'held-'));
  const saved = process.env.PATH;
  process.env.PATH = mkdtempSync(join(tmpdir(), 'nopath-'));
  try {
    assert.equal(held(dir), true);
  } finally {
    process.env.PATH = saved;
    rmSync(dir, { recursive: true, force: true });
  }
});

test('the darwin holder check fails closed on every lsof outcome but a clean no-match', () => {
  const dir = mkdtempSync(join(tmpdir(), 'held-'));
  const check = (out) => held(dir, { platform: 'darwin', lsof: () => out });
  try {
    assert.equal(check({ status: 1, stdout: '', stderr: '' }), false, 'clean no-match');
    assert.equal(check({ status: 0, stdout: 'p123\nfcwd\n', stderr: '' }), true, 'holder found');
    assert.equal(check({ status: 1, stdout: 'p123\n', stderr: '' }), true, 'holder with exit 1');
    assert.equal(check({ status: null, signal: 'SIGTERM', error: Object.assign(new Error('spawnSync lsof ETIMEDOUT'), { code: 'ETIMEDOUT' }), stdout: '', stderr: '' }), true, 'timeout');
    assert.equal(check({ status: null, error: Object.assign(new Error('spawnSync lsof ENOENT'), { code: 'ENOENT' }), stdout: null, stderr: null }), true, 'lsof missing');
    assert.equal(check({ status: 1, stdout: '', stderr: "lsof: WARNING: can't stat()" }), true, 'warning on stderr');
    assert.equal(check({ status: 2, stdout: '', stderr: '' }), true, 'unexpected status');
    assert.equal(check(undefined), true, 'no result');
    assert.equal(held(dir, { platform: 'darwin', lsof: () => { throw new Error('boom'); } }), true, 'throws');
    assert.equal(held(join(dir, 'gone'), { platform: 'darwin', lsof: () => ({ status: 1, stdout: '', stderr: '' }) }), true, 'unresolvable dir');
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('symlinks, non-snapshot entries and plain files in the state directory are preserved', () => {
  const f = fixture();
  const pid = deadPid();
  const outside = join(f.top, 'outside');
  mkdirSync(outside);
  writeFileSync(join(outside, 'keep'), 'x\n');
  mkdirSync(f.opts.stateDir, { recursive: true });
  const link = join(f.opts.stateDir, `snapshot-0123456789ab-${pid}-1`);
  symlinkSync(outside, link);
  const file = join(f.opts.stateDir, `snapshot-0123456789ab-${pid}-2`);
  writeFileSync(file, 'x\n');
  const others = ['notes', `snapshot-..-${pid}-1`, `snapshot-0123456789ab-${pid}-3.bak`].map((name) => join(f.opts.stateDir, name));
  others.forEach((dir) => mkdirSync(dir));
  assert.equal(run(f.opts).outcome, 'completed');
  for (const path of [join(outside, 'keep'), link, file, ...others]) assert.equal(existsSync(path), true, path);
});

test('an unusable PID in a snapshot name counts as alive', () => {
  const f = fixture();
  mkdirSync(f.opts.stateDir, { recursive: true });
  const dirs = ['99999999999999', '2147483648', '0'].map((pid) => join(f.opts.stateDir, `snapshot-0123456789ab-${pid}-1`));
  dirs.forEach((dir) => mkdirSync(dir));
  assert.equal(run(f.opts).outcome, 'completed');
  for (const dir of dirs) assert.equal(existsSync(dir), true, dir);
});

test('a snapshot whose owning repository cannot be found is kept and logged', () => {
  const f = fixture();
  const dir = join(f.opts.stateDir, `snapshot-0123456789ab-${deadPid()}-1`);
  mkdirSync(dir, { recursive: true });
  writeFileSync(join(dir, '.git'), `gitdir: ${join(f.top, 'missing')}\n`);
  writeFileSync(join(dir, 'keep'), 'x\n');
  const logged = [];
  const write = process.stderr.write;
  process.stderr.write = (text) => { logged.push(String(text)); return true; };
  try {
    assert.equal(run(f.opts).outcome, 'completed');
  } finally {
    process.stderr.write = write;
  }
  assert.equal(existsSync(join(dir, 'keep')), true);
  assert.match(logged.join(''), /could not reap snapshot-0123456789ab-\d+-1: cannot find the repository/);
});

test('a branch lookup that fails is an error, not an absent branch', () => {
  const f = fixture();
  sh(f.repo, 'branch', 'coderabbit-local/here');
  assert.equal(branchExists(f.repo, 'coderabbit-local/here'), true);
  assert.equal(branchExists(f.repo, 'coderabbit-local/absent'), false);
  assert.throws(() => branchExists(f.top, 'coderabbit-local/here'), /cannot look up/);
});

test('a registered snapshot under a path with a newline is not taken for a husk', () => {
  const f = fixture();
  const stateDir = join(f.top, 'sta\nte');
  const locked = snapshot(f.repo, stateDir, deadPid());
  sh(f.repo, 'worktree', 'lock', locked.dir);
  assert.equal(run({ ...f.opts, stateDir }).outcome, 'completed');
  assert.equal(existsSync(join(locked.dir, 'a.txt')), true);
  assert.equal(hasBranch(f.repo, locked.branch), true);
});

test('a symlinked state directory is never reaped through', () => {
  const f = fixture();
  const real = join(f.top, 'real-state');
  const dead = snapshot(f.repo, real, deadPid());
  symlinkSync(real, f.opts.stateDir);
  assert.equal(run(f.opts).outcome, 'completed');
  assert.equal(existsSync(join(dead.dir, 'a.txt')), true);
  assert.equal(hasBranch(f.repo, dead.branch), true);
});

test('an unregistered husk is removed and its orphaned dead-PID branch is reaped by the branch sweep', () => {
  const f = fixture();
  const tag = `0123456789ab-${deadPid()}-1`;
  const branch = `coderabbit-local/${tag}`;
  sh(f.repo, 'branch', branch);
  const husk = join(f.opts.stateDir, `snapshot-${tag}`);
  mkdirSync(husk, { recursive: true });
  assert.equal(run(f.opts).outcome, 'completed');
  assert.equal(existsSync(husk), false);
  assert.equal(hasBranch(f.repo, branch), false);
});

test('an orphaned dead-PID coderabbit-local branch with no snapshot directory is reaped', () => {
  const f = fixture();
  const orphan = `coderabbit-local/0123456789ab-${deadPid()}-1`;
  sh(f.repo, 'branch', orphan);
  assert.equal(existsSync(join(f.opts.stateDir, `snapshot-${orphan.slice('coderabbit-local/'.length)}`)), false);
  assert.equal(run(f.opts).outcome, 'completed');
  assert.equal(hasBranch(f.repo, orphan), false);
});

test('a live-PID coderabbit-local branch and unrelated branches are never reaped', () => {
  const f = fixture();
  const dead = deadPid();
  const kept = [
    `coderabbit-local/0123456789ab-${process.pid}-1`,
    'coderabbit-local/unrelated',
    `coderabbit-local/${dead}`,
    `coderabbit-local/0123456789ab-${dead}-1.bak`,
    `other/0123456789ab-${dead}-1`,
    `feature-0123456789ab-${dead}-1`,
  ];
  kept.forEach((branch) => sh(f.repo, 'branch', branch));
  assert.equal(run(f.opts).outcome, 'completed');
  for (const branch of [...kept, 'main', 'feat']) assert.equal(hasBranch(f.repo, branch), true, branch);
});

test('a dead-PID coderabbit-local branch checked out in a registered worktree is never reaped', () => {
  const f = fixture();
  const branch = `coderabbit-local/0123456789ab-${deadPid()}-1`;
  const elsewhere = join(f.top, 'elsewhere');
  sh(f.repo, 'worktree', 'add', '-q', '-b', branch, elsewhere);
  assert.equal(run(f.opts).outcome, 'completed');
  assert.equal(hasBranch(f.repo, branch), true);
  assert.equal(existsSync(join(elsewhere, 'a.txt')), true);
});

test('a snapshot that cannot be removed is kept and does not mask the review', () => {
  const f = fixture();
  const locked = snapshot(f.repo, f.opts.stateDir, deadPid());
  sh(f.repo, 'worktree', 'lock', locked.dir);
  assert.equal(run(f.opts).outcome, 'completed');
  assert.equal(existsSync(locked.dir), true);
  assert.equal(hasBranch(f.repo, locked.branch), true);
});

const rows = (repo) => readFileSync(join(repo, '.git', 'cr-coderabbit-reviews.jsonl'), 'utf8').trim().split('\n').map((l) => JSON.parse(l));

test('a second review waits for the lock, then runs and writes its row', () => {
  const f = fixture();
  mkdirSync(f.opts.stateDir, { recursive: true });
  const lock = join(f.opts.stateDir, 'review.lock');
  const holder = spawn('sh', ['-c', 'sleep 2; rm "$1"', 'sh', lock], { stdio: 'ignore' });
  writeFileSync(lock, String(holder.pid));
  const out = run(f.opts);
  assert.equal(out.outcome, 'completed');
  assert.equal(f.reviews().length, 1);
  assert.deepEqual(rows(f.repo).map((r) => [r.status, r.head]), [['started', out.head], ['reviewed', out.head]]);
});

test('a review that did not run has a row with its reason', () => {
  const f = fixture({ usage: USAGE(0) });
  run(f.opts);
  const last = rows(f.repo).at(-1);
  assert.deepEqual([last.status, last.reason, last.branch], ['not-run', 'quota-exhausted', 'feat']);
});

test('the count gives one result per head and whether a later commit changed the named line', () => {
  const f = fixture({ review: [FINDING, COMPLETE({ findings: 1, gate: { status: 'blocked' } })], exit: 2 });
  run(f.opts);
  writeFileSync(join(f.repo, 'a.txt'), 'three\n');
  sh(f.repo, 'commit', '-qam', 'fix');
  const second = sh(f.repo, 'rev-parse', 'HEAD');
  const reviews = [...rows(f.repo), { ts: new Date(Date.now() + 1000).toISOString(), branch: 'feat', head: second, status: 'started' }];
  const got = countReviews({ repo: f.repo, reviews, ledger: [{ ts: reviews[0].ts, head: 'f'.repeat(40) }] });
  assert.deepEqual(got, { heads: 2, reviewed: 1, notRun: { interrupted: 1 }, noRow: 1, findings: 1, ranks: { major: 1 }, followed: 1, acted: 1 });
  assert.equal(countReviews({ repo: f.repo, reviews, since: '2999-01-01' }).heads, 0);
});

test('the rows keep the branch the review started on', () => {
  const f = fixture();
  writeFileSync(f.opts.cli, `#!/usr/bin/env bash\nif [ "$1" = usage ]; then cat '${f.top}/usage'; exit 0; fi\ngit -C '${f.repo}' checkout -qb elsewhere\ncat '${f.top}/review'\n`);
  run(f.opts);
  assert.deepEqual(rows(f.repo).map((r) => r.branch), ['feat', 'feat']);
});

test('the count sees a fix not reviewed yet, from a subdirectory, and cuts the window by time', () => {
  const f = fixture({ review: [FINDING, COMPLETE({ findings: 1, gate: { status: 'blocked' } })], exit: 2 });
  run(f.opts);
  writeFileSync(join(f.repo, 'a.txt'), 'three\n');
  sh(f.repo, 'commit', '-qam', 'fix');
  mkdirSync(join(f.repo, 'sub'));
  const got = countReviews({ repo: join(f.repo, 'sub'), reviews: rows(f.repo) });
  assert.deepEqual([got.followed, got.acted], [1, 1]);
  const late = [{ ts: '2026-01-01T12:00:00.500Z', head: 'f'.repeat(40), status: 'started' }];
  assert.equal(countReviews({ repo: f.repo, reviews: late, until: '2026-01-01T12:00:00Z' }).heads, 0);
});

test('the count names unreviewed heads when CodeRabbit wrote no row at all', () => {
  const f = fixture();
  writeFileSync(join(f.repo, '.git', 'cr-critic-scores.jsonl'), `${JSON.stringify({ kind: 'avail', ts: '2026-01-01T00:00:00Z', head: 'f'.repeat(40) })}\n`);
  const env = gitCleanEnv();
  delete env.CR_LEDGER;
  const r = spawnSync(process.execPath, [join(dirname(fileURLToPath(import.meta.url)), '../handover/coderabbit-count.mjs')], { cwd: f.repo, encoding: 'utf8', env });
  assert.equal(r.status, 0, r.stderr);
  assert.match(r.stdout, /heads another reviewer saw with no CodeRabbit row: 1/);
});

test('the old place of the count gives the same exports, runs nothing when loaded, and runs when started', async () => {
  const f = fixture();
  writeFileSync(join(f.repo, '.git', 'cr-critic-scores.jsonl'), `${JSON.stringify({ kind: 'avail', ts: '2026-01-01T00:00:00Z', head: 'f'.repeat(40) })}\n`);
  const env = gitCleanEnv();
  delete env.CR_LEDGER;
  const here = dirname(fileURLToPath(import.meta.url));
  const old = join(here, 'coderabbit-count.mjs');
  const moved = join(here, '../handover/coderabbit-count.mjs');
  const node = (...args) => {
    const r = spawnSync(process.execPath, args, { cwd: f.repo, encoding: 'utf8', env });
    return [r.status, r.stdout, r.stderr];
  };
  assert.deepEqual(node('--input-type=module', '-e', `await import(${JSON.stringify(pathToFileURL(old).href)})`), [0, '', '']);
  const before = await import(pathToFileURL(old).href);
  const now = await import(pathToFileURL(moved).href);
  assert.deepEqual(Object.keys(before), ['countReviews', 'report']);
  assert.equal(before.countReviews, now.countReviews);
  assert.match(node(old)[1], /heads another reviewer saw/);
  assert.deepEqual(node(old), node(moved));
  assert.equal(node(old, '--bad')[0], 64);
});

test('a dirty or untracked checkout sends nothing', () => {
  const f = fixture();
  writeFileSync(join(f.repo, 'new.txt'), 'x\n');
  assert.equal(run(f.opts).reason, 'dirty-checkout');
  assert.equal(f.calls().length, 0);
});

test('private corpora are refused before any CLI call', () => {
  for (const corpus of ['salus', 'luna-personal', 'handover-state', 'adopter-repo', 'operator-repos', 'jira-mirror', '']) {
    const f = fixture();
    const out = run({ ...f.opts, classify: () => corpus });
    assert.deepEqual([out.outcome, out.reason], ['unavailable', 'egress-refused'], corpus);
    assert.equal(f.calls().length, 0);
  }
});

test('the real classifier refuses a foreign repo and a salus-marked repo', () => {
  const f = fixture();
  assert.equal(classifyCheckout(f.repo), '');
  writeFileSync(join(f.top, '.salus'), '');
  assert.equal(classifyCheckout(f.repo), 'salus');
  assert.equal(run({ ...f.opts, classify: classifyCheckout }).reason, 'egress-refused');
  assert.equal(f.calls().length, 0);
});

const HERE_ROOT = fileURLToPath(new URL('../..', import.meta.url)).replace(/\/$/, '');
const HERE_ORIGIN = spawnSync('git', ['-C', HERE_ROOT, 'config', '--get', 'remote.origin.url'], { encoding: 'utf8', env: gitCleanEnv() }).stdout;

test('the real classifier allows this checkout', { skip: !isHimmelOrigin(HERE_ORIGIN) }, () => {
  assert.equal(classifyCheckout(HERE_ROOT), 'himmel-code');
});

test('a linked himmel worktree outside the primary tree is himmel code', async () => {
  const top = mkdtempSync(join(tmpdir(), 'cr-linked-'));
  roots.push(top);
  const primary = join(top, 'primary');
  const linked = join(top, 'linked');
  for (const dir of ['guardrails', 'lib', 'lanes', 'cr']) {
    cpSync(join(HERE_ROOT, 'scripts', dir), join(primary, 'scripts', dir), { recursive: true });
  }
  sh(primary, 'init', '-q', '-b', 'main');
  sh(primary, 'remote', 'add', 'origin', 'https://github.com/yotamleo-org/Himmel.git');
  sh(primary, 'add', '.');
  sh(primary, '-c', 'user.name=t', '-c', 'user.email=t@t', 'commit', '-qm', 'base');
  sh(primary, 'worktree', 'add', '-q', linked);
  const copy = await import(pathToFileURL(join(primary, 'scripts', 'cr', 'coderabbit-local.mjs')).href);
  assert.equal(copy.classifyCheckout(linked), 'himmel-code');
  writeFileSync(join(linked, '.salus'), '');
  assert.equal(copy.classifyCheckout(linked), 'salus');
  rmSync(join(linked, '.salus'));
  sh(primary, 'remote', 'set-url', 'origin', 'https://github.com/someone/else.git');
  assert.equal(copy.classifyCheckout(linked), '');
});

test('a changed file under a nested salus marker is refused', () => {
  const f = fixture();
  mkdirSync(join(f.repo, 'sub'));
  writeFileSync(join(f.repo, 'sub', '.salus'), '');
  writeFileSync(join(f.repo, 'sub', 'b.txt'), 'x\n');
  sh(f.repo, 'add', '.');
  sh(f.repo, 'commit', '-qm', 'sub');
  assert.equal(run(f.opts).reason, 'egress-refused');
  assert.equal(f.calls().length, 0);
});

test('a request for paid credits is unavailable', () => {
  const out = normalizeReview({ stdout: JSON.stringify({ type: 'action_required', status: 'awaiting_confirmation' }), status: 1 });
  assert.deepEqual([out.outcome, out.reason], ['unavailable', 'needs-paid-credits']);
});

test('a salus subtree deleted on the branch is still refused', () => {
  const f = fixture();
  sh(f.repo, 'checkout', '-q', 'main');
  mkdirSync(join(f.repo, 'sub'));
  writeFileSync(join(f.repo, 'sub', '.salus'), '');
  writeFileSync(join(f.repo, 'sub', 'b.txt'), 'private\n');
  sh(f.repo, 'add', '.');
  sh(f.repo, 'commit', '-qm', 'marked');
  sh(f.repo, 'checkout', '-qb', 'drop');
  sh(f.repo, 'rm', '-qr', 'sub');
  sh(f.repo, 'commit', '-qm', 'drop');
  assert.equal(run(f.opts).reason, 'egress-refused');
  assert.equal(f.calls().length, 0);
});

test('the review runs on the approved head even if the source checkout moves', () => {
  const f = fixture();
  const approved = sh(f.repo, 'rev-parse', 'HEAD');
  const seen = join(f.top, 'seen');
  writeFileSync(f.opts.cli, `#!/usr/bin/env bash
if [ "$1" = usage ]; then git -C '${f.repo}' -c user.name=t -c user.email=t@example.com -c core.hooksPath=/dev/null commit -q --allow-empty -m moved; cat '${f.top}/usage'; exit 0; fi
git rev-parse HEAD > '${seen}'
cat '${f.top}/review'
`);
  assert.equal(run(f.opts).outcome, 'completed');
  assert.notEqual(sh(f.repo, 'rev-parse', 'HEAD'), approved);
  assert.equal(readFileSync(seen, 'utf8').trim(), approved);
  assert.equal(sh(f.repo, 'worktree', 'list').split('\n').length, 1);
  assert.equal(sh(f.repo, 'branch', '--list', 'coderabbit-local/*'), '');
});

test('a branch left behind by an earlier run is neither reset nor deleted', () => {
  const f = fixture();
  const stale = `coderabbit-local/${process.pid}`;
  sh(f.repo, 'branch', stale, 'main');
  assert.equal(run(f.opts).outcome, 'completed');
  assert.equal(sh(f.repo, 'rev-parse', stale), sh(f.repo, 'rev-parse', 'main'));
});

test('a committed .salus directory is refused', () => {
  const f = fixture();
  mkdirSync(join(f.repo, '.salus'));
  writeFileSync(join(f.repo, '.salus', 'note.txt'), 'x\n');
  sh(f.repo, 'add', '-f', '.');
  sh(f.repo, 'commit', '-qm', 'marked');
  assert.equal(run(f.opts).reason, 'egress-refused');
  assert.equal(f.calls().length, 0);
});

test('an unauthenticated CLI is unavailable for auth on usage and on review', () => {
  const required = (phase) => JSON.stringify({ type: 'action_required', phase, action: 'authenticate' });
  const f = fixture();
  writeFileSync(f.opts.cli, `#!/usr/bin/env bash\necho '${required('usage')}'\nexit 1\n`);
  assert.deepEqual([run(f.opts).outcome, run(f.opts).reason], ['unavailable', 'auth']);
  const out = normalizeReview({ stdout: JSON.stringify({ type: 'action_required', phase: 'auth', action: 'open_fallback_url' }), status: null });
  assert.deepEqual([out.outcome, out.reason], ['unavailable', 'auth']);
});

test('a missing CLI is unavailable', () => {
  const f = fixture();
  assert.equal(run({ ...f.opts, cli: join(f.top, 'absent') }).reason, 'cli-missing');
});

test('the summary line says PASS, FAIL or NOT REVIEWED and names blocking findings', () => {
  const clean = fixture();
  assert.match(summary(run(clean.opts)), /^coderabbit-local: PASS/);
  const dirty = fixture({ review: [FINDING, COMPLETE({ findings: 1, gate: { status: 'blocked' } })], exit: 2 });
  assert.match(summary(run(dirty.opts)), /^coderabbit-local: FAIL.*\n {2}major a\.txt:1 t\n {2}no disposition: .+$/s);
  const empty = fixture({ usage: USAGE(0) });
  assert.match(summary(run(empty.opts)), /^coderabbit-local: NOT REVIEWED \(quota-exhausted\)/);
});

const REAL_CLI = spawnSync('coderabbit', ['--version'], { encoding: 'utf8', timeout: 30000 });
const noCli = { skip: REAL_CLI.error ? 'coderabbit is not on PATH' : false };

test('the installed CLI accepts the flags the adapter passes', noCli, () => {
  assert.match(REAL_CLI.stdout, /\d+\.\d+\.\d+/);
  const help = spawnSync('coderabbit', ['review', '--help'], { encoding: 'utf8', timeout: 30000 }).stdout;
  for (const flag of ['--committed', '--base-commit', '--deep', '--agent', '--gate', 'major']) assert.match(help, new RegExp(flag), flag);
});

test('the installed CLI without credentials is refused before any review', noCli, () => {
  const f = fixture();
  writeFileSync(f.opts.cli, `#!/usr/bin/env bash\n[ "$1" = usage ] || { echo "$1" > '${f.top}/reviewed'; exit 99; }\nexec coderabbit "$@"\n`);
  const saved = { ...process.env };
  for (const key of Object.keys(process.env)) if (/^(CODERABBIT|XDG)_/.test(key)) delete process.env[key];
  process.env.HOME = f.top;
  try {
    const out = run(f.opts);
    assert.deepEqual([out.outcome, out.reason], ['unavailable', 'auth']);
    assert.equal(existsSync(join(f.top, 'reviewed')), false);
  } finally {
    Object.assign(process.env, saved);
  }
});

function judged({ answer = 'GO', judge = 'claude-opus-5-6', provider = 'claudeAgent_console-judge', lane = 'claude-t3', author = 'gpt-6.2-sol' } = {}) {
  const f = fixture({ review: [FINDING, COMPLETE({ findings: 1, gate: { status: 'blocked' } })], exit: 2 });
  const { top, repo } = f;
  const overrides = {
    HOME: join(top, 'home'),
    HIMMEL_POLICY_FOLLOWS_HOME: '1',
    HIMMEL_LANE_POLICY_PATH: join(top, 'home', 'no-lane-policy.json'),
    HANDOVER_DIR: join(top, 'handover'),
    HIMMELCTL_CACHE_DIR: join(top, 'cache'),
    HIMMEL_TMP_ROOT: join(top, 'disktmp'),
    HIMMEL_ROUTE_LEDGER: join(top, 'route-ledger.jsonl'),
    CR_LEDGER: join(repo, '.git', 'cr-critic-scores.jsonl'),
    HIMMEL_REPO: repo,
    USER_SLUG: 'tuser',
    T3_SEND_BIN: join(top, 't3'),
  };
  const unset = ['CLAUDE_CODE_SESSION_ID', 'HIMMEL_CONSOLE_LEG', 'HIMMEL_CONSOLE_JUDGE', 'HIMMEL_CONSOLE_JUDGE_QID', 'HIMMEL_CONSOLE_JUDGE_NOVERDICT', 'HIMMEL_CONSOLE_RELAY', 'HIMMEL_OPEN_FAMILIES'];
  const keys = [...unset, ...Object.keys(overrides)];
  const saved = Object.fromEntries(keys.map((key) => [key, process.env[key]]));
  for (const key of unset) delete process.env[key];
  Object.assign(process.env, overrides);
  const restore = () => {
    for (const key of keys) {
      if (saved[key] === undefined) delete process.env[key];
      else process.env[key] = saved[key];
    }
  };
  for (const dir of [join(overrides.HOME, '.config', 'himmel'), overrides.HANDOVER_DIR, overrides.HIMMELCTL_CACHE_DIR, overrides.HIMMEL_TMP_ROOT]) mkdirSync(dir, { recursive: true });
  writeFileSync(join(overrides.HOME, '.config', 'himmel', 'go-hmac.key'), `${'0123456789abcdef'.repeat(4)}\n`, { mode: 0o600 });
  const tool = (cmd, args) => {
    const r = spawnSync(cmd, args, { cwd: repo, encoding: 'utf8', env: gitCleanEnv() });
    assert.equal(r.status, 0, `${args.join(' ')}: ${r.stderr}${r.stdout}`);
    return r.stdout.trim();
  };
  const script = (path) => join(HERE_ROOT, 'scripts', path);
  sh(repo, 'remote', 'add', 'origin', HERE_ORIGIN.trim());
  sh(repo, 'update-ref', 'refs/remotes/origin/main', 'main');
  const head = sh(repo, 'rev-parse', 'HEAD');
  writeFileSync(overrides.T3_SEND_BIN, `#!/usr/bin/env bash\nprintf '{"thread":{"threadId":"judge-1","providerInstanceId":"${provider}","model":"${judge}","options":[{"id":"reasoningEffort","value":"high"}],"createdBy":"agent"},"error":null}\\n'\n`);
  chmodSync(overrides.T3_SEND_BIN, 0o755);
  tool('bash', [script('cr/set-impl-family.sh'), '--model', author, '--source', 't3:author-1', '--actor', 'launcher', '--worktree', repo]);
  const route = JSON.parse(tool('node', [script('lanes/route.mjs'), 'ask', '--kind', 'judge', '--phase', 'first', '--delta-class', 'trust', '--head', head, '--no-lanes', '--record'])).route_id;
  tool('bash', [script('handover/launch-record.sh'), 'w1', 'bare', lane, 'judge', 't3:judge-1', judge, route, 'high', '--provider', provider, '--head', head, '--branch', 'feat']);
  const scratch = tool('bash', ['-c', `. "${script('lib/himmel-tmp.sh')}" && { himmel_judge_scratch_root || himmel_judge_scratch_legacy_root; }`]).trim();
  mkdirSync(scratch, { recursive: true, mode: 0o700 });
  const evidenceDir = mkdtempSync(join(scratch, 'crl-ev-'));
  roots.push(evidenceDir);
  const evidence = join(evidenceDir, 'ev.md');
  writeFileSync(evidence, answer === 'GO' ? 'adjudicated\n' : 'class: other\nclass-reason: veto\n\nadjudicated\n');
  const record = tool('bash', [script('handover/chief-kit/write-verdict.sh'), 'q1', answer, head, '--branch', 'feat', '--evidence-file', evidence, '--model', judge, '--effort', 'high', '--provider', provider, '--thread-id', 'judge-1', '--route-id', route]);
  return { ...f, head, restore, record };
}

function withVerdict(options, check) {
  const f = judged(options);
  try {
    check(f);
  } finally {
    f.restore();
  }
}

function refused(f, why) {
  const out = run(f.opts);
  assert.equal(out.blocking, true);
  assert.equal(out.disposition, undefined);
  assert.match(out.dispositionRefused, why);
  assert.match(summary(out), /^coderabbit-local: FAIL/);
}

test('an unadjudicated major finding stays blocking', () => withVerdict({}, (f) => {
  rmSync(f.record);
  refused(f, /no signed judge GO/);
}));

test('a signed cross-family judge GO at the exact head and branch waives the findings and prints them', () => withVerdict({}, (f) => {
  const out = run(f.opts);
  assert.deepEqual(out.disposition, { by: 'judge:q1/judge', head: f.head, branch: 'feat' }, out.dispositionRefused);
  assert.match(summary(out), /^coderabbit-local: DISPOSITIONED .*judge:q1\/judge.*\n {2}major a\.txt:1 t$/);
  const cached = run(f.opts);
  assert.equal(cached.cached, true);
  assert.equal(cached.disposition.by, 'judge:q1/judge');
  rmSync(f.record);
  refused(f, /no signed judge GO/);
}));

test('a GO for an earlier head does not cover a new commit', () => withVerdict({}, (f) => {
  sh(f.repo, 'commit', '-q', '--allow-empty', '-m', 'more');
  refused(f, /no signed judge GO/);
}));

test('a GO bound to another branch is refused', () => withVerdict({}, (f) => {
  sh(f.repo, 'checkout', '-qb', 'other');
  refused(f, /not bound to branch other/);
}));

test('a detached checkout is refused', () => withVerdict({}, (f) => {
  sh(f.repo, 'checkout', '-q', '--detach');
  refused(f, /detached HEAD/);
}));

test('an unsigned, forged or edited record is refused', () => withVerdict({}, (f) => {
  const signed = readFileSync(f.record, 'utf8');
  for (const text of [signed.replace(/^mac: .*\n/m, ''), signed.replace(/^mac: .*$/m, `mac: ${'0'.repeat(64)}`), signed.replace('adjudicated', 'rewritten')]) {
    writeFileSync(f.record, text);
    refused(f, /no valid mac/);
  }
}));

test('a corrupt record is refused', () => withVerdict({}, (f) => {
  writeFileSync(f.record, `${readFileSync(f.record, 'utf8')}\0`);
  refused(f, /cannot read .* whole/);
}));

test('a NO-GO naming the head vetoes a signed GO', () => withVerdict({}, (f) => {
  const other = join(dirname(dirname(f.record)), 'q2');
  mkdirSync(other);
  writeFileSync(join(other, 'judge.md'), `## Verdict\n\n**NO-GO** for head \`${f.head}\`.\n`);
  refused(f, /q2\/judge\.md rules NO-GO/);
}));

test('a signed NO-GO is not a disposition', () => withVerdict({ answer: 'NO-GO' }, (f) => {
  refused(f, /rules NO-GO/);
}));

test('a judge of the author family is refused', () => withVerdict({ author: 'claude-opus-5-6' },(f) => {
  refused(f, /matches author family|different judge family/);
}));

test('only the Himmel origin counts as himmel', () => {
  const own = 'https://github.com/yotamleo-org/Himmel';
  assert.equal(allHimmelOrigins([own]), true);
  assert.equal(allHimmelOrigins([own, 'https://github.com/acme/widget.git']), false);
  assert.equal(allHimmelOrigins([]), false);
  for (const url of ['https://github.com/yotamleo-org/Himmel', 'git@github.com:yotamleo-org/Himmel.git']) {
    assert.equal(isHimmelOrigin(url), true, url);
  }
  for (const url of ['https://github.com/acme/widget.git', 'https://example.com/github.com/yotamleo-org/Himmel', '', null]) {
    assert.equal(isHimmelOrigin(url), false, String(url));
  }
});

test('the judge disposition asks the route verifier for the branch-scoped API judge GO', () => {
  const f = fixture();
  const anchor = mkdtempSync(join(tmpdir(), 'crl-anchor-'));
  roots.push(anchor);
  const head = sh(f.repo, 'rev-parse', 'HEAD');
  const lib = join(anchor, 'scripts', 'lib');
  const verdicts = join(anchor, 'root', 'u', 'b', 'verdicts', 'q1');
  const seen = join(anchor, 'seen');
  mkdirSync(lib, { recursive: true });
  mkdirSync(verdicts, { recursive: true });
  writeFileSync(join(verdicts, 'judge.md'), `## Verdict\n\n**GO** for head \`${head}\`.\n`);
  writeFileSync(join(lib, 'handover-path.sh'), '');
  writeFileSync(join(lib, 'go-gate.sh'), [
    `go_resolve_root() { printf '%s\\n' '${join(anchor, 'root')}'; }`,
    "go_verdict_scope() { printf 'u/b\\n'; }",
    'go_verdict_snapshot() { GO_VERDICT_SNAP=$(cat "$1"); }',
    "go_verdict_line() { grep -m1 '^[*][*]' \"$1\"; }",
    "go_header_lines() { printf 'branch: feat\\n'; }",
    'go_verdict_mac_ok_text() { return 0; }',
    `go_check_verdict_route() { printf '%s %s %s' "\${7:-}" "\${8:-}" "\${9:-}" > '${seen}'; }`,
  ].join('\n'));
  const out = judgeDisposition(f.repo, head, anchor);
  assert.deepEqual(out, { by: 'judge:q1/judge', head, branch: 'feat' });
  assert.equal(readFileSync(seen, 'utf8'), 'branch-disposition q1/judge.md main');
  judgeDisposition(f.repo, head, anchor, 'origin/feat/parent');
  assert.equal(readFileSync(seen, 'utf8'), 'branch-disposition q1/judge.md feat/parent');
});
