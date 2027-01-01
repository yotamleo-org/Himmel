import { closeSync, mkdirSync, openSync, rmSync, rmdirSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';

function removeEmptyLock(dir) {
  try { rmdirSync(dir); }
  catch (error) {
    // A concurrent mkdir winner can claim the directory after the PID was removed.
    if (error.code !== 'ENOTEMPTY' && error.code !== 'ENOENT') throw error;
  }
}

export function releaseUsageStoreLock(dir) {
  rmSync(join(dir, 'pid'), { force: true });
  removeEmptyLock(dir);
}

export function takeUsageStoreLock(dir, busy) {
  try { mkdirSync(dir, { mode: 0o700 }); }
  catch (error) {
    if (error.code === 'EEXIST') throw new Error(busy);
    throw error;
  }
  // The shell readers and writers use noclobber on this same file.
  let fd;
  try { fd = openSync(join(dir, 'pid'), 'wx', 0o600); }
  catch (error) {
    if (error.code === 'EEXIST') throw new Error(busy);
    removeEmptyLock(dir);
    throw error;
  }
  try {
    try { writeFileSync(fd, `${process.pid}\n`); }
    finally { closeSync(fd); }
  } catch (error) {
    releaseUsageStoreLock(dir);
    throw error;
  }
  let held = true;
  return () => {
    if (!held) return;
    held = false;
    releaseUsageStoreLock(dir);
  };
}
