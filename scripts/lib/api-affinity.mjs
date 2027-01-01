// The account pin store: affinity.json beside roles.json. One pin per kind and full model ID.
// It holds no secret. `set` checks the store before replacing it and uses a lock without a PID sidecar.
import { randomUUID } from 'node:crypto';
import {
  closeSync, constants, fstatSync, fsyncSync, lstatSync, mkdirSync, openSync, readFileSync, realpathSync,
  renameSync, rmdirSync, statSync, unlinkSync, writeFileSync,
} from 'node:fs';
import { basename, dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { ACCOUNTS, configPathFor, creditPaths, lockReclaimAge, realPathOf } from './api-credit-state.mjs';
import { rolesPathFor } from './api-roles.mjs';
import supportedModels from './supported-models.cjs';

const HOLD_S = 3600;
const LOCK_WAIT_MS = 2000;
const LOCK_MTIME_SLACK_MS = 1000;
const TTLS = ['300', '3600'];
const KIND = /^[A-Za-z0-9._-]+$/;

const object = (v) => v !== null && typeof v === 'object' && !Array.isArray(v);
const note = (text) => console.error(`api-affinity: ${text}`);
const reason = (e) => e.code ?? e.message;
const stop = (text) => { throw Object.assign(new Error(text), { stop: true }); };
const storePath = (env) => join(dirname(configPathFor(env)), 'affinity.json');

const fold = (name) => name.toUpperCase().toLowerCase();
function sameFolder(a, b) {
  let x, y;
  try { x = statSync(a, { bigint: true }); y = statSync(b, { bigint: true }); } catch (e) {
    if (e.code !== 'ENOENT') throw e;
    return samePlace(a, b);
  }
  return x.dev === y.dev && x.ino === y.ino;
}
export function samePlace(a, b) {
  return fold(basename(a)) === fold(basename(b)) && sameFolder(dirname(a), dirname(b));
}

const validPin = (p) => object(p) && ACCOUNTS.includes(p.account)
  && Number.isSafeInteger(p.since) && p.since >= 0 && Number.isSafeInteger(p.until) && p.until >= 0;
const live = (p, now) => now < p.until;

function readStore(path) {
  let fd;
  try { fd = openSync(path, constants.O_RDONLY | constants.O_NOFOLLOW | constants.O_NONBLOCK); } catch (e) {
    return e.code === 'ENOENT' ? { absent: true } : { problem: `cannot be opened (${reason(e)})` };
  }
  try {
    const stat = fstatSync(fd);
    if (!stat.isFile() || stat.nlink !== 1) return { problem: 'is not a regular file with one link' };
    const doc = JSON.parse(readFileSync(fd, 'utf8'));
    if (!object(doc) || Object.keys(doc).sort().join() !== 'pins,version' || doc.version !== 1 || !object(doc.pins)) {
      return { problem: 'is not a pin store' };
    }
    return { pins: doc.pins };
  } catch (e) {
    return { problem: e instanceof SyntaxError ? 'is not a pin store' : `cannot be read (${reason(e)})` };
  } finally {
    closeSync(fd);
  }
}

function get(env, key, now) {
  const path = storePath(env);
  const read = readStore(path);
  if (read.problem) { note(`no pin read: ${path} ${read.problem}`); return; }
  if (!read.pins || !Object.hasOwn(read.pins, key)) return;
  const pin = read.pins[key];
  if (!validPin(pin)) { note(`no pin read: ${path} has a bad entry for ${key}`); return; }
  if (live(pin, now) && now - pin.since <= HOLD_S) console.log(pin.account);
}

function checkPaths(env, lockParent, temporary) {
  let paths, roles;
  try {
    paths = creditPaths(env);
    roles = realPathOf(rolesPathFor(env));
  } catch (e) {
    stop(`no pin written: cannot check the credit paths of ${configPathFor(env)} (${e.path ?? ''} ${reason(e)})`);
  }
  const store = realPathOf(storePath(env));
  const lock = `${store}.lock`;
  const temp = join(lockParent ?? lock, 'pin.json');
  const protectedPaths = [[paths.roster, 'roster'], [paths.ledger, 'ledger'], [paths.snapshot, 'credit snapshot'], [roles, 'role map']];
  for (const [path, what] of protectedPaths) {
    if ([store, lock, temp, temporary].some((mine) => mine && samePlace(mine, path))) stop(`no pin written: ${path} is the configured ${what}`);
  }
  for (const [path, what] of protectedPaths) {
    let stat;
    try { stat = lstatSync(path); } catch (e) {
      if (e.code === 'ENOENT') continue;
      stop(`no pin written: cannot check ${path}, the configured ${what} (${reason(e)})`);
    }
    if (stat.isSymbolicLink()) stop(`no pin written: ${path} is a link and is the configured ${what}`);
  }
  return { store, lock };
}

function takeLock(lock) {
  const sleeper = new Int32Array(new SharedArrayBuffer(4));
  const deadline = Date.now() + LOCK_WAIT_MS;
  for (;;) {
    const asked = Date.now();
    const started = performance.now();
    try { mkdirSync(lock, { mode: 0o700 }); return { asked, started }; } catch (e) {
      if (e.code !== 'EEXIST') stop(`no pin written: ${lock} cannot be made (${reason(e)})`);
      if (Date.now() >= deadline) stop(`no pin written: the lock ${lock} is held`);
      Atomics.wait(sleeper, 0, 0, 50);
    }
  }
}

const sameFile = (seen, held) => seen?.dev === held.dev && seen.ino === held.ino;

function set(env, key, account, ttl, kept, now) {
  const { store, lock } = checkPaths(env);
  const { asked, started } = takeLock(lock);
  const returned = Date.now();
  const reclaimMs = lockReclaimAge(env) * 1000;
  const lost = () => stop(`no pin written: the lock ${lock} this write took is gone or is now another folder`);
  const madeHere = (folder) => folder?.isDirectory()
    && performance.now() - started < reclaimMs
    && returned >= asked && returned - asked < reclaimMs
    && Number(folder.mtimeMs) >= asked - LOCK_MTIME_SLACK_MS
    && Number(folder.mtimeMs) <= returned + LOCK_MTIME_SLACK_MS;
  let held;
  try { held = openSync(lock, constants.O_RDONLY | constants.O_DIRECTORY | constants.O_NOFOLLOW); } catch (e) {
    if (e.code === 'ENOENT') lost();
    try { if (madeHere(lstatSync(lock))) rmdirSync(lock); } catch {}
    throw e;
  }
  const identity = (path) => lstatSync(path, { bigint: true, throwIfNoEntry: false });
  let directory, temp, written;
  try {
    const opened = fstatSync(held, { bigint: true });
    if (!madeHere(opened)) lost();
    directory = opened;
    if (!sameFile(identity(lock), directory)) lost();
    const inside = realpathSync(lock);
    if (inside !== lock) stop(`no pin written: ${lock} moved while it was taken`);
    temp = join(inside, `pin-${randomUUID()}.tmp`);
    if (checkPaths(env, inside, temp).store !== store) stop(`no pin written: ${store} moved while the lock was taken`);
    const recognized = () => {
      const found = readStore(store);
      if (found.problem) stop(`no pin written: ${store} ${found.problem}`);
      return found;
    };
    const read = recognized();
    const pins = read.pins ?? {};
    const own = Object.hasOwn(pins, key) && validPin(pins[key]) ? pins[key] : null;
    if (kept && !own) stop(`no pin written: the kept pin for ${key} is gone`);
    if (kept && now - own.since > HOLD_S) stop(`no pin written: the kept pin for ${key} is past its one-hour hold`);
    const next = Object.fromEntries(Object.entries(pins).filter(([, p]) => validPin(p) && live(p, now)));
    next[key] = { account, since: kept && own.account === account ? own.since : now, until: now + ttl };
    if (!sameFile(identity(lock), directory)) lost();
    const fd = openSync(temp, constants.O_WRONLY | constants.O_CREAT | constants.O_EXCL | constants.O_NOFOLLOW, 0o600);
    try {
      written = fstatSync(fd, { bigint: true });
      if (!sameFile(identity(lock), directory)) lost();
      writeFileSync(fd, `${JSON.stringify({ version: 1, pins: next })}\n`);
      fsyncSync(fd);
    } finally { closeSync(fd); }
    if (!sameFile(identity(lock), directory)) lost();
    recognized();
    if (checkPaths(env, inside, temp).store !== store) stop(`no pin written: ${store} moved while it was written`);
    if (!sameFile(identity(lock), directory)) lost();
    if (!sameFile(identity(temp), written)) stop(`no pin written: ${temp} moved while it was written`);
    try { renameSync(temp, store); } catch (e) {
      if (!sameFile(identity(lock), directory)) lost();
      throw e;
    }
    written = undefined;
  } finally {
    try { if (written && sameFile(identity(temp), written)) unlinkSync(temp); } catch {}
    try { if (directory && sameFile(identity(lock), directory)) rmdirSync(lock); } catch {}
    try { closeSync(held); } catch {}
  }
}

function parse([command, ...args]) {
  const valued = command === 'get' ? ['--kind', '--model']
    : command === 'set' ? ['--kind', '--model', '--account', '--ttl'] : null;
  if (!valued) return null;
  const out = { command, kept: false };
  for (let i = 0; i < args.length; i += 1) {
    if (command === 'set' && args[i] === '--kept' && !out.kept) { out.kept = true; continue; }
    const name = args[i].slice(2);
    if (!valued.includes(args[i]) || Object.hasOwn(out, name) || !args[i + 1]) return null;
    out[name] = args[i += 1];
  }
  if (!valued.every((flag) => Object.hasOwn(out, flag.slice(2))) || !KIND.test(out.kind)) return null;
  if (command === 'set' && (!ACCOUNTS.includes(out.account) || !TTLS.includes(out.ttl))) return null;
  return out;
}

function main() {
  const a = parse(process.argv.slice(2));
  if (!a) {
    note('usage: get --kind <k> --model <id> | set --kind <k> --model <id> --account <letter> --ttl 300|3600 [--kept]');
    process.exitCode = 2;
    return;
  }
  const raw = process.env.HIMMEL_API_AFFINITY_NOW;
  const now = /^[0-9]+$/.test(raw ?? '') ? Number(raw) : Math.floor(Date.now() / 1000);
  const verb = a.command === 'get' ? 'read' : 'written';
  if (!Number.isSafeInteger(now + Number(a.ttl ?? 0))) { note(`no pin ${verb}: clock out of range`); return; }
  try {
    const current = supportedModels.list({ current: true });
    if (!current.ok || !current.ids.includes(a.model)) { note(`no pin ${verb}: ${a.model} is not a current model ID`); return; }
    const key = `${a.kind}|${a.model}`;
    if (a.command === 'get') get(process.env, key, now);
    else set(process.env, key, a.account, Number(a.ttl), a.kept, now);
  } catch (e) {
    note(e.stop ? e.message : `no pin ${verb}: ${storePath(process.env)} (${reason(e)})`);
  }
}
const isEntry = () => { try { return realpathSync(fileURLToPath(import.meta.url)) === realpathSync(process.argv[1]); } catch { return false; } };
if (process.argv[1] && isEntry()) main();
