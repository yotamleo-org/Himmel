// A directory lock with guarded reclaim. The lock is an empty directory beside which `<lock>.pid`
// names the holder; a lock is reclaimed only when it is empty, older than crashAfterS and its
// holder is not running, and only by the one taker that holds the reclaim guard for that lock.
import { execFileSync } from 'node:child_process';
import {
  closeSync, constants, fchmodSync, fstatSync, ftruncateSync, lstatSync, mkdirSync, openSync, readdirSync,
  readFileSync, rmdirSync, statSync, unlinkSync, writeFileSync, writeSync,
} from 'node:fs';

const holderPid = (lock) => {
  try { const pid = Number(readFileSync(`${lock}.pid`, 'utf8').trim()); return Number.isSafeInteger(pid) && pid > 0 ? pid : null; } catch { return null; }
};
const recordHolder = (lock, pid = process.pid) => {
  try { writeFileSync(`${lock}.pid`, `${pid}\n`, { mode: 0o600 }); } catch { }
};
function inspectPidFile(file, { holder, restoreWrite = false, expected } = {}) {
  const writing = holder !== undefined;
  let fd;
  try {
    let flags = writing ? constants.O_RDWR : constants.O_RDONLY;
    if (writing && !expected) flags |= constants.O_CREAT;
    fd = openSync(file, flags | constants.O_NOFOLLOW | constants.O_NONBLOCK, 0o600);
    const stat = fstatSync(fd);
    if (!writing && stat.nlink === 0) return null;
    if (!stat.isFile() || stat.nlink !== 1) throw new Error('must be a regular file with one name');
    if (expected && (stat.dev !== expected.dev || stat.ino !== expected.ino)) throw new Error('was replaced while taking the lock');
    const text = readFileSync(fd, 'utf8').trim();
    const pid = text === '' ? null : Number(text);
    if (pid !== null && (!/^\d+$/.test(text) || !Number.isSafeInteger(pid) || pid <= 0)) {
      throw new Error('holds something other than a process number');
    }
    const current = fstatSync(fd);
    if (!writing && current.nlink === 0) return null;
    if (current.nlink !== 1) throw new Error('must be a regular file with one name');
    if (writing) {
      ftruncateSync(fd);
      writeSync(fd, `${holder}\n`, 0);
    } else if (restoreWrite && !(current.mode & 0o200)) {
      fchmodSync(fd, (current.mode & 0o7777) | 0o200);
    }
    return { pid, stat: current };
  } catch (e) {
    if (!writing && e.code === 'ENOENT') return null;
    const why = e.code ? `cannot be read or written (${e.code})` : e.message;
    throw Object.assign(new Error(`the lock records its holder in ${file}, which ${why}`), { code: 'DIRLOCK_FOREIGN_FILE' });
  } finally { if (fd !== undefined) closeSync(fd); }
}
const running = (pid) => {
  try { process.kill(pid, 0); return true; } catch (e) { return e.code === 'EPERM'; }
};
const CLOCK_SLACK_MS = 60000;
function startTime(pid) {
  try {
    const text = execFileSync('ps', ['-o', 'lstart=', '-p', String(pid)], {
      encoding: 'utf8', timeout: 2000, stdio: ['ignore', 'pipe', 'ignore'],
      env: { ...process.env, LC_ALL: 'C', TZ: 'UTC0' },
    }).trim();
    return /^[A-Z][a-z]{2} [A-Z][a-z]{2} [ \d]\d \d\d:\d\d:\d\d \d{4}$/.test(text) ? Date.parse(`${text} UTC`) : NaN;
  } catch { return NaN; }
}
function lockFacts(lock, options) {
  let age = null, entries = null;
  try { age = Math.floor((Date.now() - statSync(lock).mtimeMs) / 1000); entries = readdirSync(lock).length; } catch {}
  const file = `${lock}.pid`;
  const pid = options.spareForeignFile ? inspectPidFile(file)?.pid ?? null : holderPid(lock);
  const alive = pid !== null && running(pid);
  let reused = false;
  if (options.spareForeignFile && alive && age > options.crashAfterS && entries === 0) {
    if (!options.starts.has(pid)) options.starts.set(pid, startTime(pid));
    try { reused = options.starts.get(pid) - statSync(file).mtimeMs > CLOCK_SLACK_MS; } catch {}
  }
  return { age, entries, pid, alive: alive && !reused, reused };
}
function isCrashedLock(f, crashAfterS) {
  return f.age !== null && f.age > crashAfterS && f.entries === 0 && !f.alive;
}
function removeSidecar(lock, spareForeignFile) {
  const file = `${lock}.pid`;
  if (spareForeignFile) {
    const seen = inspectPidFile(file)?.stat;
    if (!seen) return true;
    const current = lstatSync(file, { throwIfNoEntry: false });
    if (!current) return true;
    if (current.dev !== seen.dev || current.ino !== seen.ino || current.ctimeMs !== seen.ctimeMs) return false;
  }
  try { unlinkSync(file); } catch { }
  return true;
}
const lockId = (lock) => { const s = statSync(lock); return `${s.ino}-${Math.floor(s.mtimeMs)}`; };
function saveHolder(lock, holder = process.pid, spareForeignFile) {
  if (!spareForeignFile) return recordHolder(lock, holder);
  const file = `${lock}.pid`;
  try {
    const seen = inspectPidFile(file, { restoreWrite: true });
    inspectPidFile(file, { holder, expected: seen?.stat });
  } catch (e) { releaseDirLock(lock); throw e; }
}
function takeGuard(stem, options) {
  const spent = [];
  for (let n = 0; ; n += 1) {
    const guard = `${stem}.${n}`;
    if (options.spareForeignFile) inspectPidFile(`${guard}.pid`);
    try { mkdirSync(guard, { mode: 0o700 }); } catch {
      if (!isCrashedLock(lockFacts(guard, options), options.crashAfterS)) return null;
      spent.push(guard);
      continue;
    }
    saveHolder(guard, process.pid, options.spareForeignFile);
    return { guard, spent };
  }
}
function removeGuards(guards, spareForeignFile) {
  for (const g of guards) {
    try { if (!removeSidecar(g, spareForeignFile)) continue; } catch { continue; }
    try { rmdirSync(g); } catch { }
  }
}
function reclaim(lock, options, onReclaim) {
  let held = null;
  try {
    const seen = lockId(lock);
    held = takeGuard(`${lock}.reclaim.${seen}`, options);
    if (!held) return false;
    const f = lockFacts(lock, options);
    if (lockId(lock) !== seen || !isCrashedLock(f, options.crashAfterS)) return false;
    const unkeyed = `${lock}.reclaim`;
    const oldGuard = isCrashedLock(lockFacts(unkeyed, options), options.crashAfterS) ? [unkeyed] : [];
    if (lockId(lock) !== seen) return false;
    if (options.spareForeignFile) inspectPidFile(`${lock}.pid`, { restoreWrite: true });
    else removeSidecar(lock, false);
    rmdirSync(lock);
    onReclaim?.(f);
    removeGuards([...held.spent, ...oldGuard], options.spareForeignFile);
    return true;
  } catch (e) {
    if (e.code === 'DIRLOCK_FOREIGN_FILE') throw e;
    return false;
  } finally { if (held) removeGuards([held.guard], options.spareForeignFile); }
}

/** Takes the lock or throws DIRLOCK with its facts, or DIRLOCK_FOREIGN_FILE in sparing mode. */
export function acquireDirLock(lock, { waitMs, crashAfterS, onReclaim, holderPid: holder, spareForeignFile = false }) {
  const sleeper = new Int32Array(new SharedArrayBuffer(4));
  const deadline = Date.now() + waitMs;
  const options = { crashAfterS, spareForeignFile, starts: new Map() };
  for (let pause = 5; ; pause = Math.min(pause * 2, 50)) {
    if (spareForeignFile) {
      inspectPidFile(`${lock}.pid`);
      inspectPidFile(`${lock}.reclaim.pid`);
    }
    try { mkdirSync(lock, { mode: 0o700 }); } catch (e) {
      if (e.code === 'EEXIST' && reclaim(lock, options, onReclaim)) continue;
      if (e.code !== 'EEXIST' || Date.now() >= deadline) {
        throw Object.assign(new Error(`${lock} could not be locked`), { code: 'DIRLOCK', facts: lockFacts(lock, options) });
      }
      Atomics.wait(sleeper, 0, 0, pause + Math.floor(Math.random() * pause));
      continue;
    }
    saveHolder(lock, holder, spareForeignFile);
    return;
  }
}

export function releaseDirLock(lock) {
  try { rmdirSync(lock); } catch { }
}

/** Runs the synchronous fn under the lock. */
export function withDirLock(lock, options, fn) {
  acquireDirLock(lock, options);
  try { return fn(); } finally { releaseDirLock(lock); }
}
