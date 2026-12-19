#!/usr/bin/env node
/*
# standalone-cli: operator — switching an install pointer by hand, keeping any real occupant
*/
import { lstatSync, mkdirSync, renameSync, symlinkSync, unlinkSync } from 'node:fs';
import { randomUUID } from 'node:crypto';
import { join, resolve as resolvePath } from 'node:path';
import { pathToFileURL } from 'node:url';

export const FETCH_TIMEOUT_MS = 120_000;

function refusal(code) {
  return Object.assign(new Error(code), { code });
}

export function createInstallerLock() {
  let held = false;
  const waiters = [];

  function acquire(waitMs) {
    if (!held) {
      held = true;
      return Promise.resolve();
    }
    return new Promise((resolve, reject) => {
      const waiter = { resolve, timer: undefined };
      if (waitMs !== undefined) {
        waiter.timer = setTimeout(() => {
          waiters.splice(waiters.indexOf(waiter), 1);
          reject(refusal('installer-lock-timeout'));
        }, waitMs);
      }
      waiters.push(waiter);
    });
  }

  function release() {
    const next = waiters.shift();
    if (!next) {
      held = false;
      return;
    }
    clearTimeout(next.timer);
    next.resolve();
  }

  return {
    async run(operation, { waitMs } = {}) {
      await acquire(waitMs);
      try {
        return await operation();
      } finally {
        release();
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
  const moved = switchPointer(...args);
  console.log(moved ? `switched, occupant moved to ${moved}` : 'switched');
}
