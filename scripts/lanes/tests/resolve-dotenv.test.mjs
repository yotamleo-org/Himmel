// scripts/lanes/tests/resolve-dotenv.test.mjs
// Promise: an unreadable .env is skipped with one warning, and an unreadable himmel.conf still fails.
// Read errors are injected by a preload: a mode-000 file is still readable by root.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { cpSync, mkdirSync, realpathSync, rmSync, writeFileSync } from 'node:fs';
import { execFileSync, spawnSync } from 'node:child_process';
import { basename, dirname, join } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { makeTmpDir } from '../../lib/test-tmpdir.mjs';

const SCRIPTS = join(dirname(fileURLToPath(import.meta.url)), '..', '..');
const root = realpathSync(makeTmpDir('lanes-dotenv-'));
const baseEnv = { PATH: process.env.PATH, SystemRoot: process.env.SystemRoot };

const preload = join(root, 'fault.mjs');
writeFileSync(preload, `
import fs from 'node:fs';
import { syncBuiltinESMExports } from 'node:module';
const faults = JSON.parse(process.env.FAULTS || '{}');
const real = fs.readFileSync;
fs.readFileSync = (path, ...args) => {
  const code = faults[path];
  if (code) throw Object.assign(new Error(code + ': injected, open ' + path), { code });
  return real(path, ...args);
};
syncBuiltinESMExports();
`);

const primary = join(root, 'primary');
const linked = join(root, 'linked');
mkdirSync(primary);
const git = (...args) => execFileSync('git', ['-C', primary, '-c', 'user.name=t', '-c', 'user.email=t@invalid', ...args], { env: { ...baseEnv, GIT_CONFIG_NOSYSTEM: '1' }, stdio: 'ignore' });
git('init', '-q');
git('commit', '-q', '--allow-empty', '--no-verify', '-m', 'fixture');
git('worktree', 'add', '-q', '--detach', linked);
for (const dir of ['lanes', 'lib', 'himmelctl/lib']) {
  cpSync(join(SCRIPTS, dir), join(linked, 'scripts', dir), { recursive: true, filter: (f) => basename(f) !== 'lanes.local.json' });
}

let cases = 0;
function run({ checkout = null, main = null, conf = null, faults = {} }) {
  const home = join(root, `home-${++cases}`);
  mkdirSync(join(home, '.himmel'), { recursive: true });
  const files = { checkout: join(linked, '.env'), main: join(primary, '.env'), conf: join(home, '.himmel', 'himmel.conf') };
  for (const [name, body] of Object.entries({ checkout, main, conf })) {
    rmSync(files[name], { recursive: true, force: true });
    if (body === 'dir') mkdirSync(files[name]);
    else if (body !== null) writeFileSync(files[name], body);
  }
  const res = spawnSync(process.execPath, ['--import', pathToFileURL(preload).href, join(linked, 'scripts', 'lanes', 'resolve.mjs'), '--json'], {
    encoding: 'utf8',
    env: {
      ...baseEnv,
      HOME: home,
      HIMMEL_POLICY_FOLLOWS_HOME: '1',
      USERPROFILE: home,
      HIMMELCTL_CACHE_DIR: join(home, 'cache'),
      FAULTS: JSON.stringify(Object.fromEntries(Object.entries(faults).map(([name, code]) => [files[name], code]))),
    },
  });
  return { ...res, files };
}

const PAID = 'CR_PROFILE=paid\n';
const skipped = (res, name, code) => `lanes: skipping unreadable ${res.files[name]} (${code})\n`;
const ids = (res) => {
  assert.equal(res.status, 0, res.stderr);
  return JSON.parse(res.stdout).map((l) => l.id);
};

for (const code of ['EACCES', 'EPERM']) {
  test(`${code} on the checkout .env: skipped, one stderr line, the primary .env still applies`, () => {
    const res = run({ checkout: 'SECRET_FIXTURE=hunter2\n', main: PAID, faults: { checkout: code } });
    assert.ok(ids(res).includes('codex'));
    assert.equal(res.stderr, skipped(res, 'checkout', code));
  });
}

test('EACCES on the primary checkout .env of a linked worktree: skipped, the checkout .env still applies', () => {
  const res = run({ checkout: PAID, main: PAID, faults: { main: 'EACCES' } });
  assert.ok(ids(res).includes('codex'));
  assert.equal(res.stderr, skipped(res, 'main', 'EACCES'));
});

test('readable control: only the unreadable file loses its values', () => {
  const both = run({ checkout: PAID });
  assert.ok(ids(both).includes('codex'));
  assert.equal(both.stderr, '');
  const res = run({ checkout: PAID, faults: { checkout: 'EACCES' } });
  assert.ok(!ids(res).includes('codex'));
  assert.equal(res.stderr, skipped(res, 'checkout', 'EACCES'));
});

test('a .env that is gone when it is read, and an absent .env, are silent', () => {
  const raced = run({ checkout: PAID, faults: { checkout: 'ENOENT' } });
  assert.ok(!ids(raced).includes('codex'));
  assert.equal(raced.stderr, '');
  const absent = run({ main: PAID, faults: { main: 'EACCES' } });
  assert.ok(!ids(absent).includes('codex'));
  assert.equal(absent.stderr, skipped(absent, 'main', 'EACCES'));
});

test('a .env whose permission error hides it from an existence check is still reported', () => {
  const res = run({ main: PAID, faults: { checkout: 'EACCES' } });
  assert.ok(ids(res).includes('codex'));
  assert.equal(res.stderr, skipped(res, 'checkout', 'EACCES'));
});

test('an unreadable himmel.conf still fails after .env is skipped', () => {
  const res = run({ checkout: PAID, conf: PAID, faults: { checkout: 'EACCES', conf: 'EACCES' } });
  assert.notEqual(res.status, 0);
  assert.equal(res.stdout, '');
  assert.ok(res.stderr.includes(skipped(res, 'checkout', 'EACCES')), res.stderr);
  assert.ok(res.stderr.includes(`injected, open ${res.files.conf}`), res.stderr);
});

test('a directory named .env still fails', () => {
  const res = run({ checkout: 'dir', main: PAID, faults: { main: 'EACCES' } });
  assert.notEqual(res.status, 0);
  assert.equal(res.stdout, '');
  assert.ok(res.stderr.includes(skipped(res, 'main', 'EACCES')), res.stderr);
  assert.match(res.stderr, /EISDIR/);
});
