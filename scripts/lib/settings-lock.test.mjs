import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync, rmSync, writeFileSync, existsSync, openSync, writeSync, closeSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { spawn } from 'node:child_process';
import { makeTmpDir } from './test-tmpdir.mjs';

import { acquireLock, withSettingsLock, lockPathFor } from './settings-lock.mjs';

function tmpSettings(initial) {
  const dir = makeTmpDir('settings-lock-');
  const settings = join(dir, 'settings.json');
  writeFileSync(settings, JSON.stringify(initial));
  return { dir, settings };
}

async function deadPid() {
  const child = spawn(process.execPath, ['-e', 'process.exit(0)']);
  const pid = child.pid;
  await new Promise((res) => child.on('exit', res));
  return pid;
}

test('runs the section and releases the lock', async () => {
  const { dir, settings } = tmpSettings({ value: 0 });
  try {
    const lockPath = lockPathFor(settings);
    const result = await withSettingsLock(settings, () => {
      const cur = JSON.parse(readFileSync(settings, 'utf8'));
      writeFileSync(settings, JSON.stringify({ value: cur.value + 1 }));
      return 'done';
    });
    assert.equal(result, 'done');
    assert.equal(JSON.parse(readFileSync(settings, 'utf8')).value, 1);
    assert.ok(!existsSync(lockPath), 'lockfile removed after the section');
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('two writers serialise: the second reads the first commit, no lost update', async () => {
  const { dir, settings } = tmpSettings({ value: 0 });
  try {
    const releaseA = await acquireLock(settings);
    const aRead = JSON.parse(readFileSync(settings, 'utf8'));

    const writerB = withSettingsLock(settings, () => {
      const bRead = JSON.parse(readFileSync(settings, 'utf8'));
      writeFileSync(settings, JSON.stringify({ value: bRead.value + 1 }));
    });
    await new Promise((r) => setTimeout(r, 0));

    writeFileSync(settings, JSON.stringify({ value: aRead.value + 100 }));
    releaseA();

    await writerB;
    const final = JSON.parse(readFileSync(settings, 'utf8'));
    assert.equal(final.value, 101, 'A=100 and B=+1 both applied; B read A commit');
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('sweeps a stale lock left by a dead holder', async () => {
  const { dir, settings } = tmpSettings({ value: 0 });
  try {
    const lockPath = lockPathFor(settings);
    const pid = await deadPid();
    const fd = openSync(lockPath, 'w');
    writeSync(fd, `${pid}\n`);
    closeSync(fd);
    assert.ok(existsSync(lockPath));

    const release = await acquireLock(settings, { timeoutMs: 1000 });
    assert.ok(existsSync(lockPath), 'a fresh lockfile now exists (ours)');
    release();
    assert.ok(!existsSync(lockPath), 'released');
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('times out with a clear message when the lock is held by a live process', async () => {
  const { dir, settings } = tmpSettings({ value: 0 });
  try {
    const releaseA = await acquireLock(settings);
    let caught;
    try {
      await acquireLock(settings, { timeoutMs: 200 });
    } catch (err) {
      caught = err;
    }
    releaseA();
    assert.ok(caught, 'a held lock times out and throws');
    assert.match(caught.message, /could not acquire settings lock .* within 200ms/);
    assert.match(caught.message, /held by pid/);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('sweeps an orphaned lockfile that carries no usable pid', async () => {
  const { dir, settings } = tmpSettings({ value: 0 });
  try {
    const lockPath = lockPathFor(settings);
    writeFileSync(lockPath, '');
    const release = await acquireLock(settings, { timeoutMs: 4000 });
    release();
    assert.ok(!existsSync(lockPath), 'orphaned lockfile swept and the lock reclaimed');
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

test('a throwing section still releases the lock', async () => {
  const { dir, settings } = tmpSettings({ value: 0 });
  try {
    const lockPath = lockPathFor(settings);
    await assert.rejects(
      withSettingsLock(settings, () => { throw new Error('boom'); }),
      /boom/,
    );
    assert.ok(!existsSync(lockPath), 'lock released in finally despite the throw');
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
});

const REPO_ROOT = join(dirname(fileURLToPath(import.meta.url)), '..', '..');

function runCli(relPath, settingsPath) {
  return new Promise((res) => {
    const child = spawn(process.execPath, [join(REPO_ROOT, relPath), '--check', settingsPath]);
    let stderr = '';
    child.stderr.on('data', (d) => { stderr += d; });
    child.on('close', (code) => res({ code, stderr }));
  });
}

for (const cli of ['scripts/hooks/wire-hook-bash.mjs', 'scripts/trust/wire-trust-hooks.mjs']) {
  test(`${cli} acquires the shared settings lock before touching the file`, async () => {
    const { dir, settings } = tmpSettings({ hooks: {} });
    try {
      const release = await acquireLock(settings);
      const { code, stderr } = await runCli(cli, settings);
      release();
      assert.equal(code, 1, `${cli} must refuse while another writer holds the lock`);
      assert.match(stderr, /could not acquire settings lock/);
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  });
}
