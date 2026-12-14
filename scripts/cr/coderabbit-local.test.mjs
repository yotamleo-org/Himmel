import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { chmodSync, cpSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { after, test } from 'node:test';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { gitCleanEnv } from '../lanes/git-clean.mjs';
import { allHimmelOrigins, classifyCheckout, isHimmelOrigin, normalizeReview, run, summary } from './coderabbit-local.mjs';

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

test('a live lock holder refuses; a dead one is reclaimed', () => {
  const f = fixture();
  mkdirSync(f.opts.stateDir, { recursive: true });
  writeFileSync(join(f.opts.stateDir, 'review.lock'), String(process.pid));
  assert.equal(run(f.opts).reason, 'busy');
  assert.equal(f.calls().length, 0);
  writeFileSync(join(f.opts.stateDir, 'review.lock'), String(spawnSync('true').pid));
  assert.equal(run(f.opts).outcome, 'completed');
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
  assert.match(summary(run(dirty.opts)), /^coderabbit-local: FAIL.*\n {2}major a\.txt:1 t$/);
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
