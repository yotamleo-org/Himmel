#!/usr/bin/env node
/*
# standalone-cli: operator — switching an install pointer by hand, keeping any real occupant
*/
import { spawn, spawnSync } from 'node:child_process';
import { closeSync, lstatSync, mkdirSync, openSync, renameSync, symlinkSync, unlinkSync } from 'node:fs';
import { randomUUID } from 'node:crypto';
import { homedir } from 'node:os';
import { dirname, join, resolve as resolvePath } from 'node:path';
import { pathToFileURL } from 'node:url';

export const FETCH_TIMEOUT_MS = 120_000;

function refusal(code) {
  return Object.assign(new Error(code), { code });
}

const FLOCK = ['-MFcntl=:flock', '-e',
  'open(my $f, "<&=", 3) or exit 2; exit(flock($f, LOCK_EX | $ARGV[0]) ? 0 : 75)'];
const BLOCK = '0';
const NO_BLOCK = '4';

function flockFailed(detail) {
  return Object.assign(refusal('installer-lock-failed'), { detail });
}

async function lockDescriptor(fd, waitMs) {
  const stdio = ['ignore', 'ignore', 'ignore', fd];
  const first = spawnSync('perl', [...FLOCK, NO_BLOCK], { stdio });
  if (first.status === 0) return;
  if (first.status !== 75) throw flockFailed(first.error?.message ?? `perl exit ${first.status}`);
  if (waitMs === 0) throw refusal('installer-lock-timeout');
  await new Promise((resolve, reject) => {
    const child = spawn('perl', [...FLOCK, BLOCK], { stdio });
    let expired = false;
    const timer = waitMs === undefined ? undefined : setTimeout(() => {
      expired = true;
      child.kill('SIGKILL');
    }, waitMs);
    child.on('error', (error) => {
      clearTimeout(timer);
      reject(flockFailed(error.message));
    });
    child.on('exit', (status, signal) => {
      clearTimeout(timer);
      if (expired) reject(refusal('installer-lock-timeout'));
      else if (status === 0) resolve();
      else reject(flockFailed(`perl exit ${status ?? signal}`));
    });
  });
}

export function installerLockPath() {
  return process.env.HIMMEL_INSTALLER_LOCK || join(homedir(), '.himmel', 'state', 'installer.lock');
}

export function createInstallerLock({ path = installerLockPath() } = {}) {
  return {
    async run(operation, { waitMs } = {}) {
      if (process.platform === 'win32') throw refusal('installer-lock-unsupported');
      mkdirSync(dirname(path), { recursive: true });
      const fd = openSync(path, 'a', 0o600);
      try {
        await lockDescriptor(fd, waitMs);
        return await operation();
      } finally {
        closeSync(fd);
      }
    },
  };
}

export async function boundedFetch(fetchObject, timeoutMs = FETCH_TIMEOUT_MS) {
  const controller = new AbortController();
  let timer;
  const expired = new Promise((_, reject) => {
    timer = setTimeout(() => {
      reject(refusal('fetch-timeout'));
      controller.abort();
    }, timeoutMs);
  });
  try {
    return await Promise.race([fetchObject(controller.signal), expired]);
  } finally {
    clearTimeout(timer);
  }
}

function entry(path) {
  return lstatSync(path, { throwIfNoEntry: false });
}

export function moveOccupant(managedPath, cacheDir, now = new Date()) {
  const stat = entry(managedPath);
  if (!stat || stat.isSymbolicLink()) return null;
  const bad = join(cacheDir, 'bad');
  mkdirSync(bad, { recursive: true });
  const ts = now.toISOString().replace(/\.\d+|[-:]/g, '');
  let k = 0;
  while (entry(join(bad, `${ts}-${k}`))) k += 1;
  const destination = join(bad, `${ts}-${k}`);
  renameSync(managedPath, destination);
  return destination;
}

export function switchPointer(pointer, target, cacheDir, now) {
  const next = `${pointer}.next-${randomUUID()}`;
  symlinkSync(target, next);
  let moved = null;
  try {
    moved = moveOccupant(pointer, cacheDir, now);
    renameSync(next, pointer);
  } catch (error) {
    try { unlinkSync(next); } catch {}
    if (moved) try { renameSync(moved, pointer); } catch {}
    throw error;
  }
  return moved;
}

if (process.argv[1] && import.meta.url === pathToFileURL(resolvePath(process.argv[1])).href) {
  const args = process.argv.slice(2);
  if (args.length !== 3) {
    console.error('usage: installer-lock.mjs <pointer> <target> <cache-dir>');
    process.exit(2);
  }
  const moved = await createInstallerLock().run(() => switchPointer(...args));
  console.log(moved ? `switched, occupant moved to ${moved}` : 'switched');
}
