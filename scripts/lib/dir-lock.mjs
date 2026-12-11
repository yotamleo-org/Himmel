// A directory lock with guarded reclaim. The lock is an empty directory beside which `<lock>.pid`
// names the holder; a lock is reclaimed only when it is empty, older than crashAfterS and its
// holder is not running, and only by the one taker that holds the reclaim guard for that lock.
import { mkdirSync, readdirSync, readFileSync, rmdirSync, statSync, unlinkSync, writeFileSync } from 'node:fs';

const holderPid = (lock) => {
  try { const pid = Number(readFileSync(`${lock}.pid`, 'utf8').trim()); return Number.isSafeInteger(pid) && pid > 0 ? pid : null; } catch { return null; }
};
const recordHolder = (lock) => {
  try { writeFileSync(`${lock}.pid`, `${process.pid}\n`, { mode: 0o600 }); } catch { }
};
const running = (pid) => {
  try { process.kill(pid, 0); return true; } catch (e) { return e.code === 'EPERM'; }
};
function lockFacts(lock) {
  let age = null, entries = null;
  try { age = Math.floor((Date.now() - statSync(lock).mtimeMs) / 1000); entries = readdirSync(lock).length; } catch {}
  const pid = holderPid(lock);
  return { age, entries, pid, alive: pid !== null && running(pid) };
}
function isCrashedLock(f, crashAfterS) {
  return f.age !== null && f.age > crashAfterS && f.entries === 0 && !f.alive;
}
function removeLock(lock, f, onReclaim) {
  try { unlinkSync(`${lock}.pid`); } catch { }
  rmdirSync(lock);
  onReclaim?.(f);
  return true;
}
const lockId = (lock) => { const s = statSync(lock); return `${s.ino}-${Math.floor(s.mtimeMs)}`; };
function takeGuard(stem, crashAfterS) {
  const spent = [];
  for (let n = 0; ; n += 1) {
    const guard = `${stem}.${n}`;
    try { mkdirSync(guard, { mode: 0o700 }); } catch {
      if (!isCrashedLock(lockFacts(guard), crashAfterS)) return null;
      spent.push(guard);
      continue;
    }
    recordHolder(guard);
    return { guard, spent };
  }
}
function removeGuards(guards) {
  for (const g of guards) {
    try { unlinkSync(`${g}.pid`); } catch { }
    try { rmdirSync(g); } catch { }
  }
}
function reclaim(lock, crashAfterS, onReclaim) {
  let held = null;
  try {
    const seen = lockId(lock);
    held = takeGuard(`${lock}.reclaim.${seen}`, crashAfterS);
    if (!held) return false;
    const f = lockFacts(lock);
    if (lockId(lock) !== seen || !isCrashedLock(f, crashAfterS)) return false;
    removeLock(lock, f, onReclaim);
    const unkeyed = `${lock}.reclaim`;
    removeGuards([...held.spent, ...(isCrashedLock(lockFacts(unkeyed), crashAfterS) ? [unkeyed] : [])]);
    return true;
  } catch { return false; } finally { if (held) removeGuards([held.guard]); }
}

/** Takes the lock or throws an error with code DIRLOCK and the lock's facts. */
export function acquireDirLock(lock, { waitMs, crashAfterS, onReclaim }) {
  const sleeper = new Int32Array(new SharedArrayBuffer(4));
  const deadline = Date.now() + waitMs;
  for (let pause = 5; ; pause = Math.min(pause * 2, 50)) {
    try { mkdirSync(lock, { mode: 0o700 }); } catch (e) {
      if (e.code === 'EEXIST' && reclaim(lock, crashAfterS, onReclaim)) continue;
      if (e.code !== 'EEXIST' || Date.now() >= deadline) {
        throw Object.assign(new Error(`${lock} could not be locked`), { code: 'DIRLOCK', facts: lockFacts(lock) });
      }
      Atomics.wait(sleeper, 0, 0, pause + Math.floor(Math.random() * pause));
      continue;
    }
    recordHolder(lock);
    return;
  }
}

export function releaseDirLock(lock) {
  const mine = holderPid(lock) === process.pid;
  try { rmdirSync(lock); } catch { }
  try { if (mine && holderPid(lock) === process.pid) unlinkSync(`${lock}.pid`); } catch {}
}

/** Runs the synchronous fn under the lock. */
export function withDirLock(lock, options, fn) {
  acquireDirLock(lock, options);
  try { return fn(); } finally { releaseDirLock(lock); }
}
