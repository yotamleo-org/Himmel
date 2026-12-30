// Promise: the registry lint refuses unsafe input and the staged schemas compile.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { mkdirSync, mkdtempSync, readFileSync, readdirSync, realpathSync, rmSync, writeFileSync } from 'node:fs';
import { createHash } from 'node:crypto';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { DatabaseSync } from 'node:sqlite';
import { REGISTRY, autoBase, baseRegistry, lintCheckout, lintRegistry, namedByRegistries } from './optional-tools-lint.mjs';
import { gitClean } from '../lanes/git-clean.mjs';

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

const cli = (script, ...args) => spawnSync(process.execPath, [join(here, script), ...args], { encoding: 'utf8' });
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
