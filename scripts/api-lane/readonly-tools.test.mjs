import { test } from 'node:test';
import assert from 'node:assert/strict';
import { gitClean } from '../lanes/git-clean.mjs';
import { mkdirSync, mkdtempSync, rmSync, symlinkSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { preReservationPathScan } from './gemini-api.mjs';
import { readonlyTools } from './readonly-tools.mjs';

delete process.env.HIMMEL_API_KIND;

function fixture(t, { broad, marked } = {}) {
  const root = mkdtempSync(join(tmpdir(), 'pinned-'));
  t.after(() => rmSync(root, { force: true, recursive: true }));
  const git = (...args) => gitClean(['-c', 'commit.gpgsign=false', ...args], { cwd: root, encoding: 'utf8' }).trim();
  git('init', '-q');
  mkdirSync(join(root, 'src'));
  for (const path of ['src/file.js', '.env.local', 'src/key-A.env', 'x.pem', '-option', 'bad\nname']) {
    writeFileSync(join(root, path), 'needle pinned\n');
  }
  mkdirSync(join(root, '.config/himmel/phi'), { recursive: true });
  writeFileSync(join(root, '.config/himmel/phi/phi-roots'), '/private/patient-records');
  writeFileSync(join(root, 'protected'), '/private/patient-records/file');
  writeFileSync(join(root, 'marked'), 'corpus: salus\nother line\n');
  writeFileSync(join(root, 'large'), 'é'.repeat(20000));
  symlinkSync('src/file.js', join(root, 'link'));
  if (broad) {
    writeFileSync(join(root, 'broad'), 'many\n'.repeat(300000));
    writeFileSync(join(root, 'oversize'), 'small hit\n' + 'x'.repeat(16 * 1024 * 1024));
  }
  if (marked) {
    mkdirSync(join(root, 'private'));
    writeFileSync(join(root, 'private/.salus-profile'), '');
    writeFileSync(join(root, 'private/file'), 'offlimits');
  }
  git('add', '-f', '.');
  git('-c', 'user.name=test', '-c', 'user.email=test@example.test', 'commit', '-qm', 'fixture');
  const toolRef = git('rev-parse', 'HEAD');
  writeFileSync(join(root, 'src/file.js'), 'dirty');
  if (marked) rmSync(join(root, 'private/.salus-profile'));
  writeFileSync(join(root, 'marked'), 'clean');
  writeFileSync(join(root, 'untracked'), 'needle');
  const env = { PATH: process.env.PATH, HOME: root };
  const guard = { env, stationEnv: env, provider: 'openai-api', corpora: ['himmel-code'], purpose: 'inference' };
  const create = (over = {}) => readonlyTools({ tools: 'Read,Glob,Grep', toolRoot: root, toolRef, ...over },
    (input) => preReservationPathScan({ ...guard, ...input }));
  const call = (name, args) => create().run([{ name, args }])[0];
  return { create, call };
}

test('all three tools use only regular non-secret blobs at the pinned commit', (t) => {
  const { call } = fixture(t);
  assert.equal(call('Read', { path: 'src/file.js' }), 'needle pinned\n');
  assert.equal(call('Glob', { pattern: '**/*.js' }), 'src/file.js');
  assert.equal(call('Grep', { pattern: 'needle' }), 'src/file.js:1:needle pinned');
  assert.equal(call('Grep', { pattern: 'dirty' }), '');
  assert.doesNotMatch(call('Glob', { pattern: '**' }), /link|env|pem|option|untracked|bad/);
});

test('refuse unsafe paths, symlinks, secrets, other tools and unpinned reads', (t) => {
  const { call, create } = fixture(t);
  for (const path of ['/etc/passwd', 'C:/abs', '../file', 'a/../b', '-option', ':(glob)**', 'link', '.env.local', 'src/key-A.env', 'x.pem', 'untracked']) {
    assert.throws(() => call('Read', { path }), path);
    assert.throws(() => call('Glob', { pattern: path }), path);
  }
  assert.throws(() => call('Grep', { pattern: 'needle', path: '../' }));
  assert.throws(() => call('Bash', { path: 'src/file.js' }));
  for (const toolRef of ['HEAD', 'a'.repeat(40), '--help']) assert.throws(() => create({ toolRef }));
});

test('scan raw matches before adding line numbers, cap bytes and bound tool rounds', (t) => {
  const { call, create } = fixture(t, { marked: true });
  assert.throws(() => call('Read', { path: 'private/file' }), /salus/);
  assert.throws(() => call('Grep', { pattern: 'offlimits' }), /salus/);
  assert.throws(() => call('Read', { path: 'protected' }), /PHI/);
  assert.throws(() => call('Read', { path: 'marked' }), /salus/);
  assert.throws(() => call('Grep', { pattern: 'corpus' }), /salus/);
  assert.throws(() => call('Grep', { pattern: 'other line' }), /salus/);
  assert.ok(Buffer.byteLength(call('Read', { path: 'large' })) <= 16384);
  const session = create();
  const calls = [{ name: 'Glob', args: { pattern: 'src/*' } }];
  for (let i = 0; i < 4; i++) session.run(calls);
  assert.throws(() => session.run(calls), /limit/);
  assert.throws(() => create().run(Array(20).fill(calls[0])), /limit/);
});

test('broad searches truncate on complete matches within the Git output buffer', (t) => {
  const { call } = fixture(t, { broad: true });
  const hits = call('Grep', { pattern: 'many' });
  assert.match(hits, /^broad:1:many/);
  assert.match(hits, /\[truncated\]$/);
  assert.ok(Buffer.byteLength(hits) <= 16384);
  assert.equal(call('Grep', { pattern: 'small hit' }), '[truncated]');
});
