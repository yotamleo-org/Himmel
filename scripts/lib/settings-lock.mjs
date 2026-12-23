// scripts/lib/settings-lock.mjs — exclusive lock around .claude/settings.json
// writes, shared by the two sanctioned writers (wire-hook-bash, wire-trust-hooks).
//
// WHY. Each writer does read -> transform -> atomic-rename. Without coordination,
// a writer that replaces settings.json AFTER another's read and BEFORE its rename
// is silently overwritten — including a permissions change. The re-read inside
// writeAtomic narrows that window; it does not close it. This module holds ONE
// exclusive lock across the whole read -> transform -> write/rename sequence for
// BOTH writers, so they serialise rather than race.
//
// SCOPE. Local only — not a distributed lock. Atomic-create (openSync 'wx') is
// the exclusion primitive: O_CREAT|O_EXCL fails with EEXIST if the file exists,
// which is the test-and-set we need. A stale lock (holder crashed) is swept once
// the holder's pid is confirmed dead. Works on Windows (the repo's primary
// platform) and on POSIX: 'wx' and unlinkSync behave the same on both, and the
// fd is closed after writing the pid so the lockfile is never held open (Windows
// would otherwise refuse to unlink an open file).

import { closeSync, openSync, readFileSync, unlinkSync, writeFileSync } from 'node:fs';

const DEFAULT_TIMEOUT_MS = 5000;
const POLL_MS = 25;
const UNPARSEABLE_GRACE_MS = 1000;

function sleep(ms) {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

function pidAlive(pid) {
  try {
    process.kill(pid, 0);
    return true;
  } catch (e) {
    return e.code !== 'ESRCH';
  }
}

function tryCreate(lockPath, pid) {
  let fd;
  try {
    fd = openSync(lockPath, 'wx');
  } catch (e) {
    if (e.code === 'EEXIST') return false;
    throw e;
  }
  try {
    writeFileSync(fd, `${pid}\n`, 'utf8');
  } finally {
    closeSync(fd);
  }
  return true;
}

function releaseLock(lockPath, pid) {
  let held;
  try {
    held = readFileSync(lockPath, 'utf8').trim();
  } catch (e) {
    if (e.code === 'ENOENT') return;
    return;
  }
  if (held === String(pid)) {
    try { unlinkSync(lockPath); } catch {}
  }
}

export function lockPathFor(settingsPath) {
  return `${settingsPath}.lock`;
}

export async function acquireLock(settingsPath, opts = {}) {
  const timeoutMs = opts.timeoutMs ?? DEFAULT_TIMEOUT_MS;
  const lockPath = lockPathFor(settingsPath);
  const pid = process.pid;
  const start = Date.now();
  let unparseableSince = 0;
  for (;;) {
    if (tryCreate(lockPath, pid)) break;
    let holderPid = Number.NaN;
    try {
      holderPid = Number.parseInt(readFileSync(lockPath, 'utf8').trim(), 10);
    } catch (e) {
      if (e.code !== 'ENOENT') throw e;
    }
    if (Number.isNaN(holderPid) || holderPid <= 0) {
      if (unparseableSince === 0) {
        unparseableSince = Date.now();
      } else if (Date.now() - unparseableSince >= UNPARSEABLE_GRACE_MS) {
        try { unlinkSync(lockPath); } catch (e) { if (e.code !== 'ENOENT') throw e; }
        unparseableSince = 0;
        continue;
      }
    } else {
      unparseableSince = 0;
    }
    if (!Number.isNaN(holderPid) && holderPid > 0 && !pidAlive(holderPid)) {
      try { unlinkSync(lockPath); } catch (e) { if (e.code !== 'ENOENT') throw e; }
      continue;
    }
    if (Date.now() - start >= timeoutMs) {
      throw new Error(
        `could not acquire settings lock ${lockPath} within ${timeoutMs}ms`
        + (Number.isNaN(holderPid) ? '' : ` (held by pid ${holderPid})`)
        + '. Another sanctioned writer may be editing .claude/settings.json; if'
        + ' none is running the holder crashed and you can remove the stale lockfile.',
      );
    }
    await sleep(POLL_MS);
  }
  return () => releaseLock(lockPath, pid);
}

export async function withSettingsLock(settingsPath, fn, opts = {}) {
  const release = await acquireLock(settingsPath, opts);
  try {
    return await fn();
  } finally {
    release();
  }
}
