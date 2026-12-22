// Promise: the registry lint, installer lock and scan root refuse unsafe input.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { spawn, spawnSync } from 'node:child_process';
import fs, { existsSync, lstatSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, readlinkSync, realpathSync, rmSync, symlinkSync, writeFileSync } from 'node:fs';
import { createHash } from 'node:crypto';
import { syncBuiltinESMExports } from 'node:module';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { DatabaseSync } from 'node:sqlite';
import { REGISTRY, autoBase, baseRegistry, lintCheckout, lintRegistry, namedByRegistries } from './optional-tools-lint.mjs';
import { gitClean } from '../lanes/git-clean.mjs';
import { checkScanRoot } from './scan-root.mjs';
import { boundedFetch, createInstallerLock, moveOccupant, switchPointer } from './installer-lock.mjs';

const here = dirname(fileURLToPath(import.meta.url));
const root = join(here, '..', '..');

function scratch(t) {
  const dir = realpathSync(mkdtempSync(join(tmpdir(), 's1-')));
  t.after(() => rmSync(dir, { recursive: true, force: true }));
  return dir;
}

const row = (id, provides) => ({
  id, title: id, plain: id, category: 'x', detect: { path: [id] },
  provides: { plugins: [], skills: [], mcp: [], ...provides },
  default: 'on', sendsDataOffMachine: false, install: { kind: 'user' },
});
const fixture = () => ({
  schema: 1,
  core: { plugins: ['base@himmel'], skills: [], mcp: ['qmd'] },
  tools: [row('higgsfield', { skills: ['higgsfield-generate'] }), row('remotion', { skills: ['remotion-render'] })],
  retiredCopies: [],
});
const named = () => ({
  plugins: new Set(['base@himmel']),
  skills: new Set(['higgsfield-generate', 'remotion-render']),
  mcp: new Set(['qmd']),
});
const lint = (registry, extra = {}) => lintRegistry({ registry, named: named(), ...extra });
const has = (errors, code) => assert.ok(errors.some((e) => e.startsWith(`${code}:`)), `${code} not in ${JSON.stringify(errors)}`);

test('test-optional-tools: a valid registry passes, against itself as base too', () => {
  assert.deepEqual(lint(fixture()), []);
  assert.deepEqual(lint(fixture(), { base: fixture() }), []);
});

test('test-optional-tools: a deleted tool row leaves its names unclaimed', () => {
  const registry = fixture();
  registry.tools.shift();
  has(lint(registry), 'unclaimed');
});

test('test-optional-tools: two owners, an unknown name, an unowned neededBy and a bad row fail', () => {
  const twice = fixture();
  twice.tools[1].provides.skills.push('higgsfield-generate');
  has(lint(twice), 'duplicate-owner');

  const withCore = fixture();
  withCore.core.skills.push('higgsfield-generate');
  has(lint(withCore), 'duplicate-owner');

  const unknown = fixture();
  unknown.core.skills.push('nobody-names-this');
  has(lint(unknown), 'unknown-name');

  has(lint(fixture(), { neededBy: ['stray@himmel'] }), 'needed-by-unclaimed');

  const bad = fixture();
  bad.tools[0].default = 'maybe';
  has(lint(bad), 'bad-shape');
});

test('test-retired-copy: an id that changes owner fails', () => {
  const moved = fixture();
  moved.tools[0].provides.skills = [];
  moved.core.skills.push('higgsfield-generate');
  has(lint(moved, { base: fixture() }), 'owner-changed');
});

test('test-retired-copy: removal needs retirement, and a retired id never returns', () => {
  const removed = fixture();
  removed.tools[0].provides.skills = [];
  const without = named();
  without.skills.delete('higgsfield-generate');
  has(lintRegistry({ registry: removed, base: fixture(), named: without }), 'removed-not-retired');

  removed.retiredCopies = ['skills:higgsfield-generate'];
  assert.deepEqual(lintRegistry({ registry: removed, base: fixture(), named: without }), []);

  const back = fixture();
  back.retiredCopies = ['skills:higgsfield-generate'];
  has(lint(back, { base: removed }), 'retired-resurrected');
  has(lint(fixture(), { base: removed }), 'retired-shrunk');
});

test('test-optional-tools: the committed registry passes over the three real registries', () => {
  assert.deepEqual(lintCheckout(root, 'HEAD'), []);
});

test('test-optional-tools: removing Higgsfield or Remotion from the committed registry fails', () => {
  const load = (p) => JSON.parse(readFileSync(join(root, p), 'utf8'));
  const names = namedByRegistries({
    claude: load('scripts/lanes/plugin-profiles.json'),
    codex: load('scripts/codex/codex-profiles.json'),
    agy: load('scripts/t3/antigravity-profiles.json'),
  });
  for (const id of ['higgsfield', 'remotion']) {
    const registry = load(REGISTRY);
    registry.tools = registry.tools.filter((tool) => tool.id !== id);
    has(lintRegistry({ registry, named: names }), 'unclaimed');
  }
});

test('test-retired-copy: the base revision is read from git, and an unresolvable one fails closed', (t) => {
  const dir = scratch(t);
  process.env.GIT_DIR = join(dir, 'caller.git');
  t.after(() => delete process.env.GIT_DIR);
  const git = (...args) => gitClean(['-C', dir, '-c', 'user.name=t', '-c', 'user.email=t@example.invalid', '-c', 'core.hooksPath=/dev/null', ...args], { stdio: 'pipe' });
  git('init', '-q');
  git('commit', '-q', '--allow-empty', '-m', 'empty');
  assert.equal(baseRegistry(dir, 'HEAD'), null);
  mkdirSync(join(dir, dirname(REGISTRY)), { recursive: true });
  writeFileSync(join(dir, REGISTRY), JSON.stringify(fixture()));
  git('add', REGISTRY);
  git('commit', '-q', '-m', 'registry');
  assert.deepEqual(baseRegistry(dir, 'HEAD'), fixture());
  assert.throws(() => baseRegistry(dir, 'no-such-rev'));
  const run = spawnSync(process.execPath, [join(here, 'optional-tools-lint.mjs'), '--root', dir, '--base-rev', 'no-such-rev'], { encoding: 'utf8' });
  assert.equal(run.status, 2, run.stderr);
});

test('test-optional-tools: a checkout without origin/main lints, and origin/main still enforces', (t) => {
  const dir = scratch(t);
  for (const path of [REGISTRY, 'scripts/lanes/plugin-profiles.json', 'scripts/codex/codex-profiles.json',
    'scripts/t3/antigravity-profiles.json', 'marketplace/.claude-plugin/marketplace.json', 'docs/setup/settings-template.json']) {
    mkdirSync(join(dir, dirname(path)), { recursive: true });
    writeFileSync(join(dir, path), readFileSync(join(root, path)));
  }
  const git = (...args) => gitClean(['-C', dir, '-c', 'user.name=t', '-c', 'user.email=t@example.invalid', '-c', 'core.hooksPath=/dev/null', ...args], { stdio: 'pipe' });
  const run = (...args) => cli('optional-tools-lint.mjs', ...args, '--root', dir);
  const passes = (base) => {
    assert.equal(autoBase(dir), base);
    const result = run('--auto-base');
    assert.equal(result.status, 0, result.stderr);
  };

  passes(null);
  git('init', '-q');
  git('add', '.');
  git('commit', '-q', '-m', 'snapshot');
  passes('HEAD');
  assert.equal(run().status, 2);

  git('update-ref', 'refs/remotes/origin/main', 'HEAD');
  passes(undefined);
  const registry = JSON.parse(readFileSync(join(dir, REGISTRY), 'utf8'));
  registry.retiredCopies.push('skills:gone');
  writeFileSync(join(dir, REGISTRY), JSON.stringify(registry));
  git('commit', '-q', '-am', 'retire');
  git('update-ref', 'refs/remotes/origin/main', 'HEAD');
  git('checkout', '-q', '--orphan', 'other');
  registry.retiredCopies.pop();
  writeFileSync(join(dir, REGISTRY), JSON.stringify(registry));
  git('commit', '-q', '-am', 'unrelated');
  assert.equal(autoBase(dir), 'origin/main');
  const shrunk = run('--auto-base');
  assert.equal(shrunk.status, 1, shrunk.stderr);
  assert.match(shrunk.stderr, /retired-shrunk/);
});

test('test-scan-root-noncanonical: canonical passes, other spellings and symlinks are refused', (t) => {
  const dir = scratch(t);
  mkdirSync(join(dir, 'real', 'sub'), { recursive: true });
  symlinkSync(join(dir, 'real'), join(dir, 'link'));
  assert.equal(checkScanRoot(join(dir, 'real', 'sub')).ok, true);

  for (const spelling of ['real/sub', '', '/', `${dir}/real/../real`, `${dir}/./real`, `${dir}//real`, `/${dir}/real`, `${dir}/real/`, `${dir}/real/..`, `${dir}/link/../real`, undefined]) {
    assert.equal(checkScanRoot(spelling).reason, 'scan-root-noncanonical', String(spelling));
  }
  for (const linked of [join(dir, 'link'), join(dir, 'link', 'sub')]) {
    const result = checkScanRoot(linked);
    assert.deepEqual([result.ok, result.reason], [false, 'skipped: symlink'], linked);
  }
  assert.equal(checkScanRoot(join(dir, 'absent')).ok, false);
});

const scratchLock = (t) => createInstallerLock({ path: join(scratch(t), 'state', 'installer.lock') });

const lockImport = `import { createInstallerLock } from ${JSON.stringify(new URL('./installer-lock.mjs', import.meta.url).href)};`;
const lockEnv = (path) => ({ ...process.env, HIMMEL_INSTALLER_LOCK: path });

function holder(t, path) {
  const child = spawn(process.execPath, ['--input-type=module', '-e', `
    ${lockImport}
    await createInstallerLock().run(() => new Promise((done) => {
      process.stdout.write('held');
      process.stdin.on('end', done).resume();
    }));
  `], { env: lockEnv(path), stdio: ['pipe', 'pipe', 'inherit'] });
  t.after(() => child.kill('SIGKILL'));
  const exited = new Promise((resolve) => child.on('exit', resolve));
  const held = new Promise((resolve, reject) => {
    child.stdout.once('data', resolve);
    child.once('exit', (status) => reject(new Error(`holder exited ${status} without the lock`)));
  });
  return { child, exited, held };
}

test('test-installer-lock: a second process excludes this one until it releases or is killed', async (t) => {
  const path = join(scratch(t), 'installer.lock');
  const lock = createInstallerLock({ path });
  const refused = () => assert.rejects(lock.run(() => assert.fail('ran while held'), { waitMs: 100 }), { code: 'installer-lock-timeout' });

  const clean = holder(t, path);
  await clean.held;
  await refused();
  const waiting = lock.run(() => 'after-release');
  clean.child.stdin.end();
  assert.equal(await waiting, 'after-release');
  assert.equal(await clean.exited, 0);

  const killed = holder(t, path);
  await killed.held;
  await refused();
  killed.child.kill('SIGKILL');
  await killed.exited;
  assert.equal(await lock.run(() => 'after-kill', { waitMs: 0 }), 'after-kill');

  const contend = () => spawnSync(process.execPath, ['--input-type=module', '-e',
    `${lockImport} await createInstallerLock().run(() => {}, { waitMs: 100 });`], { env: lockEnv(path), encoding: 'utf8' });
  const blocked = await lock.run(contend);
  assert.notEqual(blocked.status, 0);
  assert.match(blocked.stderr, /installer-lock-timeout/);
  const free = contend();
  assert.equal(free.status, 0, free.stderr);
  assert.equal(existsSync(path), true);
});

test('test-installer-lock: operations serialize and a waiter times out without running', async (t) => {
  const lock = scratchLock(t);
  const order = [];
  let finish;
  const first = lock.run(async () => {
    order.push('first-start');
    await new Promise((r) => { finish = r; });
    order.push('first-end');
  });
  let ran = false;
  await assert.rejects(lock.run(() => { ran = true; }, { waitMs: 20 }), { code: 'installer-lock-timeout' });
  const second = lock.run(() => order.push('second'), { waitMs: 5000 });
  finish();
  await Promise.all([first, second]);
  assert.equal(ran, false);
  assert.deepEqual(order, ['first-start', 'first-end', 'second']);
  assert.equal(await lock.run(() => 'free', { waitMs: 0 }), 'free');
});

test('test-installer-lock: a hung fetch times out, aborts and frees the lock', async (t) => {
  const lock = scratchLock(t);
  let aborted = false;
  const hung = lock.run(() => boundedFetch((signal) => new Promise(() => {
    signal.addEventListener('abort', () => { aborted = true; });
  }), 20));
  const next = lock.run(() => 'ran');
  await assert.rejects(hung, { code: 'fetch-timeout' });
  assert.equal(await next, 'ran');
  assert.equal(aborted, true);
  assert.equal(await boundedFetch(async () => 'bytes', 1000), 'bytes');
});

test('test-occupant-to-bad: a non-symlink occupant moves to bad/ before the pointer replaces it', (t) => {
  const dir = scratch(t);
  const cache = join(dir, 'cache');
  const pointer = join(dir, 'pointer');
  const generation = join(dir, 'generation');
  mkdirSync(generation);
  const now = new Date('2026-01-02T03:04:05.678Z');

  mkdirSync(pointer);
  writeFileSync(join(pointer, 'mine'), 'directory bytes');
  const first = switchPointer(pointer, generation, cache, now);
  assert.equal(first, join(cache, 'bad', '20260102T030405Z-0'));
  assert.equal(readFileSync(join(first, 'mine'), 'utf8'), 'directory bytes');
  assert.equal(readlinkSync(pointer), generation);

  assert.equal(switchPointer(pointer, generation, cache, now), null);
  assert.equal(readdirSync(join(cache, 'bad')).length, 1);

  rmSync(pointer);
  writeFileSync(pointer, 'file bytes');
  const second = switchPointer(pointer, generation, cache, now);
  assert.equal(second, join(cache, 'bad', '20260102T030405Z-1'));
  assert.equal(readFileSync(second, 'utf8'), 'file bytes');
  assert.equal(readFileSync(join(first, 'mine'), 'utf8'), 'directory bytes');
  assert.ok(lstatSync(pointer).isSymbolicLink());

  assert.equal(moveOccupant(join(dir, 'missing'), cache, now), null);
});

test('test-occupant-to-bad: when the move fails the occupant keeps its bytes', (t) => {
  const dir = scratch(t);
  const pointer = join(dir, 'pointer');
  writeFileSync(pointer, 'keep');
  writeFileSync(join(dir, 'cache'), 'not a directory');
  assert.throws(() => switchPointer(pointer, dir, join(dir, 'cache')));
  assert.equal(readFileSync(pointer, 'utf8'), 'keep');
  assert.deepEqual(readdirSync(dirname(pointer)).sort(), ['cache', 'pointer']);
});

test('test-occupant-to-bad: when the link fails the occupant is not moved', (t) => {
  const dir = scratch(t);
  const pointer = join(dir, 'pointer');
  writeFileSync(pointer, 'keep');
  t.mock.method(fs, 'symlinkSync', () => { throw Object.assign(new Error('ENOENT'), { code: 'ENOENT' }); });
  syncBuiltinESMExports();
  t.after(() => { t.mock.restoreAll(); syncBuiltinESMExports(); });
  assert.throws(() => switchPointer(pointer, join(dir, 'target'), join(dir, 'cache')), { code: 'ENOENT' });
  assert.equal(readFileSync(pointer, 'utf8'), 'keep');
  assert.deepEqual(readdirSync(dir), ['pointer']);
});

test('test-occupant-to-bad: when the final rename fails the occupant is restored and no link is left', (t) => {
  const dir = scratch(t);
  const pointer = join(dir, 'pointer');
  const cache = join(dir, 'cache');
  writeFileSync(pointer, 'keep');
  const rename = fs.renameSync;
  t.mock.method(fs, 'renameSync', (from, to) => {
    if (from.startsWith(`${pointer}.next-`)) throw Object.assign(new Error('EIO'), { code: 'EIO' });
    return rename(from, to);
  });
  syncBuiltinESMExports();
  t.after(() => { t.mock.restoreAll(); syncBuiltinESMExports(); });
  assert.throws(() => switchPointer(pointer, dir, cache), { code: 'EIO' });
  assert.equal(readFileSync(pointer, 'utf8'), 'keep');
  assert.deepEqual(readdirSync(dir).sort(), ['cache', 'pointer']);
  assert.deepEqual(readdirSync(join(cache, 'bad')), []);
});

const staged = join(here, 'staged-schema');
const migrations = join(root, 'scripts', 'telemetry', 'schema');

function compile(t, name, sql, before) {
  const db = new DatabaseSync(':memory:');
  t.after(() => db.close());
  db.exec('PRAGMA foreign_keys = ON');
  assert.equal(db.prepare('PRAGMA foreign_keys').get().foreign_keys, 1);
  before(db);
  db.exec(sql);
  assert.equal(db.prepare('PRAGMA integrity_check').get().integrity_check, 'ok', name);
  assert.equal(db.prepare('PRAGMA foreign_key_check').all().length, 0, name);
  return db;
}

test('staged control.sql compiles with foreign keys on and matches the reviewed bytes', (t) => {
  const sql = readFileSync(join(staged, 'control.sql'), 'utf8');
  assert.equal(createHash('sha256').update(sql).digest('hex'), '61f210f4b7007f7205a64376fd7c056f436eafb4599bd399ed320f5c61c49f5a');
  compile(t, 'control', sql, (db) => db.exec('CREATE TABLE events (id INTEGER PRIMARY KEY)'));
});

test('staged telemetry.sql compiles over migrations 001 to 004 and matches the reviewed bytes', (t) => {
  const sql = readFileSync(join(staged, 'telemetry.sql'), 'utf8');
  assert.equal(createHash('sha256').update(sql).digest('hex'), '5f67604aaa45d2c7591a8e4852719fbe9964516b6c198fabe9a7dfc2936a4f60');
  compile(t, 'telemetry', sql, (db) => {
    for (const file of readdirSync(migrations).filter((f) => /^00[1-4]-[^.]+\.sql$/.test(f)).sort()) {
      db.exec(readFileSync(join(migrations, file), 'utf8'));
    }
  });
});

const cli = (script, ...args) => spawnSync(process.execPath, [join(here, script), ...args], { encoding: 'utf8' });

test('test-optional-tools: the scan-root CLI accepts a real directory and refuses a symlinked one', (t) => {
  const dir = scratch(t);
  mkdirSync(join(dir, 'real'));
  symlinkSync(join(dir, 'real'), join(dir, 'link'));
  assert.equal(cli('scan-root.mjs', join(dir, 'real')).status, 0);
  const refused = cli('scan-root.mjs', join(dir, 'link'));
  assert.equal(refused.status, 1);
  assert.match(refused.stderr, /skipped: symlink/);
  writeFileSync(join(dir, 'file'), '');
  const file = cli('scan-root.mjs', join(dir, 'file'));
  assert.equal(file.status, 1);
  assert.match(file.stderr, /skipped: not a directory/);
  assert.equal(cli('scan-root.mjs').status, 2);
});

test('test-optional-tools: the installer-lock CLI switches a pointer and keeps a real occupant', (t) => {
  const dir = scratch(t);
  process.env.HIMMEL_INSTALLER_LOCK = join(dir, 'installer.lock');
  t.after(() => delete process.env.HIMMEL_INSTALLER_LOCK);
  const pointer = join(dir, 'current');
  mkdirSync(pointer);
  const done = cli('installer-lock.mjs', pointer, join(dir, 'v2'), join(dir, 'cache'));
  assert.equal(done.status, 0, done.stderr);
  assert.equal(readlinkSync(pointer), join(dir, 'v2'));
  assert.equal(readdirSync(join(dir, 'cache', 'bad')).length, 1);
  assert.equal(cli('installer-lock.mjs', pointer).status, 2);
});
