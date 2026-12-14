import { test } from 'node:test';
import assert from 'node:assert/strict';
import { gitClean } from '../lanes/git-clean.mjs';
import { mkdirSync, mkdtempSync, rmSync, symlinkSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { preReservationPathScan } from './gemini-api.mjs';
import { readonlyTools, ToolRefusal } from './readonly-tools.mjs';

delete process.env.HIMMEL_API_KIND;

function fixture(t, { broad, marked, vault } = {}) {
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
  writeFileSync(join(root, 'lines'), 'one\ntwo\nthree\n');
  writeFileSync(join(root, 'binary'), 'first\n\0');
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
  if (vault) {
    mkdirSync(join(root, 'Documents/luna/.obsidian'), { recursive: true });
    mkdirSync(join(root, 'state'));
    writeFileSync(join(root, 'Documents/luna/diary'), 'private');
    writeFileSync(join(root, 'state/brief'), 'private');
    writeFileSync(join(root, 'hooks'), `example ~/Documents/luna/diary\n${root}/Documents/luna/Clippings/item\n${root}/state/brief`);
  }
  git('add', '-f', '.');
  git('-c', 'user.name=test', '-c', 'user.email=test@example.test', 'commit', '-qm', 'fixture');
  const toolRef = git('rev-parse', 'HEAD');
  writeFileSync(join(root, 'src/file.js'), 'dirty');
  if (marked) rmSync(join(root, 'private/.salus-profile'));
  writeFileSync(join(root, 'marked'), 'clean');
  writeFileSync(join(root, 'untracked'), 'needle');
  const env = { PATH: process.env.PATH, HOME: root };
  if (vault) env.HANDOVER_DIR = join(root, 'state');
  const guard = { env, stationEnv: env, provider: vault ? 'google-gemini-api' : 'openai-api', corpora: ['himmel-code'], purpose: 'inference' };
  const create = (over = {}) => readonlyTools({ tools: 'Read,Glob,Grep', toolRoot: root, toolRef, ...over },
    (input) => preReservationPathScan({ ...guard, ...input }));
  const call = (name, args) => create().run([{ name, args }])[0];
  return { create, call, guard, root };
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
  for (const path of ['/etc/passwd', 'C:/abs', '../file', 'a/../b', '-option', ':(glob)**', 'link', '.env.local', 'src/key-A.env', 'x.pem', 'link/child']) {
    assert.throws(() => call('Read', { path }), path);
    assert.throws(() => call('Glob', { pattern: path }), path);
  }
  assert.throws(() => call('Grep', { pattern: 'needle', path: '../' }));
  assert.throws(() => call('Read', { path: 'binary', limit: 1 }), ToolRefusal);
  assert.throws(() => call('Read', { path: '../file', extra: true }), ToolRefusal);
  assert.throws(() => call('Bash', { path: 'src/file.js' }));
  for (const toolRef of ['HEAD', 'a'.repeat(40), '--help']) assert.throws(() => create({ toolRef }));
});

test('model mistakes return tool errors and Read recovers with a bounded line range', t => {
  const { create } = fixture(t);
  const session = create();
  const path = 'lines';
  const bad = [{}, { path: 'missing' }, { path: 'untracked' }, { path: 3 }, { path, extra: true },
    { path, offset: 0 }, { path, offset: null }, { path, limit: 1.5 }, { path, limit: 0 }, { path, limit: '2' }];
  const outputs = session.run(bad.map(args => ({ name: 'Read', args })));
  for (const output of outputs) assert.match(output, /^TOOL-ERROR: .+/);
  assert.deepEqual(session.run([
    { name: 'Read', args: { path, offset: 2, limit: 1 } },
    { name: 'Read', args: { path, limit: 2 } },
    { name: 'Read', args: { path, offset: 3 } },
  ]), ['two', 'one\ntwo', 'three\n']);
  assert.equal(session.declarations[0].parameters.properties.limit.type, 'integer');
});

test('pinned code may mention vault paths while actual files, prompts and PHI stay protected', t => {
  const { call, guard, root, create } = fixture(t, { vault: true });
  assert.throws(() => create({ toolRoot: join(root, 'Documents/luna') }), /luna-personal/);
  assert.match(call('Read', { path: 'hooks' }), /Documents\/luna/);
  assert.match(call('Grep', { pattern: 'example' }), /hooks:1:example/);
  assert.throws(() => preReservationPathScan({ ...guard, texts: ['~/Documents/luna/diary'] }), /luna-personal/);
  for (const path of ['Documents/luna/diary', 'state/brief', 'protected', 'marked']) {
    assert.throws(() => call('Read', { path, limit: 1 }), ToolRefusal);
  }
  assert.throws(() => call('Grep', { pattern: 'private' }), ToolRefusal);
  writeFileSync(join(root, 'Documents/luna/.salus'), '');
  assert.throws(() => call('Read', { path: 'hooks' }), /salus/);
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
  session.run(Array(16).fill(calls[0]));
  for (let i = 1; i < 12; i++) session.run(calls);
  assert.throws(() => session.run(calls), /limit/);
  assert.throws(() => create().run(Array(17).fill(calls[0])), /limit/);
});

test('broad searches truncate on complete matches within the Git output buffer', (t) => {
  const { call } = fixture(t, { broad: true });
  const hits = call('Grep', { pattern: 'many' });
  assert.match(hits, /^broad:1:many/);
  assert.match(hits, /\[truncated\]$/);
  assert.ok(Buffer.byteLength(hits) <= 16384);
  assert.equal(call('Grep', { pattern: 'small hit' }), '[truncated]');
});
