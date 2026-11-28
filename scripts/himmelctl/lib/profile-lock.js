'use strict';

const crypto = require('crypto');
const fs = require('fs');
const path = require('path');

const WAIT_MS = 10000;
const POLL_MS = 20;
const STALE_MS = 60000;

function sleep(ms) {
  Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, ms);
}

function staleOwner(lock) {
  let text;
  try {
    text = fs.readFileSync(lock, 'utf8');
  } catch (_e) {
    return null;
  }
  const pid = parseInt(text, 10);
  if (Number.isInteger(pid) && pid > 0) {
    try {
      process.kill(pid, 0);
      return null;
    } catch (e) {
      if (e.code === 'ESRCH') return text;
    }
  }
  try {
    return Date.now() - fs.statSync(lock).mtimeMs > STALE_MS ? text : null;
  } catch (_e) {
    return null;
  }
}

function takeOver(lock, stale) {
  const tomb = `${lock}.stale.${process.pid}.${crypto.randomBytes(4).toString('hex')}`;
  try {
    fs.renameSync(lock, tomb);
  } catch (_e) {
    return false;
  }
  let moved = null;
  try { moved = fs.readFileSync(tomb, 'utf8'); } catch (_e) { }
  if (moved !== stale) {
    try { fs.linkSync(tomb, lock); } catch (_e) { }
  }
  try { fs.unlinkSync(tomb); } catch (_e) { }
  return moved === stale;
}

function ownerOf(file) {
  try { return fs.readFileSync(file, 'utf8'); } catch (_e) { return null; }
}

function release(lock) {
  const own = String(process.pid);
  const drop = () => {
    if (ownerOf(lock) !== own) return false;
    try { fs.unlinkSync(lock); } catch (_e) { }
    return true;
  };
  const prefix = `${path.basename(lock)}.stale.`;
  const inFlight = () => {
    try {
      const dir = path.dirname(lock);
      return fs.readdirSync(dir).some((n) => n.startsWith(prefix) && ownerOf(path.join(dir, n)) === own);
    } catch (_e) {
      return false;
    }
  };
  const deadline = Date.now() + WAIT_MS;
  while (!drop()) {
    if (!inFlight()) { drop(); return; }
    if (Date.now() > deadline) return;
    sleep(5);
  }
}

function withProfileLock(profilePath, fn) {
  const lock = `${path.resolve(profilePath)}.lock`;
  const deadline = Date.now() + WAIT_MS;
  let fd;
  for (;;) {
    try {
      fd = fs.openSync(lock, 'wx');
      break;
    } catch (e) {
      if (e.code !== 'EEXIST') throw e;
      const stale = staleOwner(lock);
      if (stale !== null && takeOver(lock, stale)) continue;
      if (Date.now() > deadline) throw new Error(`the profile lock ${lock} is held by another himmelctl`);
      sleep(POLL_MS);
    }
  }
  try {
    fs.writeSync(fd, String(process.pid));
    fs.closeSync(fd);
    return fn();
  } finally {
    release(lock);
  }
}

module.exports = { withProfileLock };
