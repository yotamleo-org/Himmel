#!/usr/bin/env node
// stop-queue.mjs — a durable keyed queue plus ONE bounded worker for the
// end-of-session side-effect work Stop/SessionEnd hooks used to fire off
// themselves (P2 item 8 of the RAM program).
//
// WHY. Every end-side hook in this repo already returns instantly: each one
// spawns its real body DETACHED (scripts/lib/detach.sh) so it cannot trip the
// harness teardown budget. That fixed latency and created the opposite problem
// — the detached work is UNBOUNDED. A fleet of N children ending at once fans
// out N independent trees (bun, git, curl, node), each doing file-handle churn,
// and this box's kernel pool was measured leaking in proportion to
// exactly that churn. Nothing throttles them, nothing dedups a repeated
// session, and a session that dies mid-flight loses its work silently.
//
// WHAT THIS IS. A directory of entry files plus a single worker process:
//   enqueue  write one entry atomically (tmp + rename), spawn the worker if
//            none is live, exit. Well under a second, no work done inline.
//   work     take the singleton lock (mkdir), drain entries oldest-first ONE
//            AT A TIME, then exit. A second worker refuses to start.
//   status   report-only census: what is pending, what the log says ran,
//            expired or was abandoned. Never mutates.
//
// The bound is the point: concurrency is 1 by construction (one worker, one
// job at a time), so N ending children cost one drain, not N trees.
//
// DURABILITY. An entry is a file. It survives the enqueuer exiting, the worker
// being killed, and the session dying: the next enqueue starts a worker that
// finds it still there. Nothing is dropped silently — a TTL-expired entry, an
// entry that has failed its attempt budget and a malformed entry each write a
// log row before they are removed. That log is the census surface.
//
// SECRETS. An entry file records argv, so a caller must never enqueue a command
// whose ARGUMENTS carry a credential. This is why scripts/lib/detach.sh routes
// only the outer, self-re-exec detach through the queue (argv = a script path
// and a payload file) and leaves the inner relay calls — a curl whose URL holds
// a bot token — running inline inside the worker instead. The environment an
// entry carries is a narrow prefix allowlist with a secret denylist over it
// (see snapshotEnv): the gate and path variables a job needs to behave as its
// OWN session would, never the session's credentials, which every one of these
// hooks loads from a .env inside the job at run time.
//
// The third thing an entry stores is the hook PAYLOAD, and it is worth being
// explicit that this is not a conversational-content channel: an end-side hook
// payload is `{session_id, transcript_path, cwd, hook_event_name}` — the
// transcript arrives as a PATH the job opens for itself, never as text. So what
// lands on disk here is harness metadata, at 0600, under the operator's own
// home. A caller that ever pipes real content into an enqueue would be changing
// that contract and should redact first (the one exception is documented in docs/internals/enforcement.md).
//
// KNOWN CEILINGS, both consequences of a queue that can hold work for minutes:
//
// STDLIB ONLY, node 24. No deps, by design: this runs on every session end.

import { spawn } from 'node:child_process';
import {
  mkdirSync, writeFileSync, readFileSync, readdirSync, renameSync, rmSync, rmdirSync, unlinkSync,
  openSync, closeSync, writeSync, statSync, existsSync,
} from 'node:fs';
import { homedir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { randomUUID, createHash } from 'node:crypto';
import { createRequire } from 'node:module';
import { killTree, SPAWN_OWN_GROUP } from '../lib/kill-tree.mjs';

export const EXIT_NATURALLY = Symbol('exit-naturally');

const SELF_PATH = fileURLToPath(import.meta.url);

export const DEFAULT_TTL_MS = 60 * 60 * 1000;
export const DEFAULT_JOB_TIMEOUT_MS = 120 * 1000;
export const MAX_ATTEMPTS = 3;
export const STALE_LOCK_MS = 30 * 60 * 1000;
export const MAX_PAYLOAD_BYTES = 4 * 1024 * 1024;
const MAX_LOG_BYTES = 2 * 1024 * 1024;
const STDERR_CAP = 64 * 1024;
const REAP_GRACE_MS = 5 * 1000;
const LOG_KEEP_LINES = 2000;

export function queueDir(env = process.env) {
  if (env.HIMMEL_STOP_QUEUE_DIR) return env.HIMMEL_STOP_QUEUE_DIR;
  return join(env.HOME || homedir(), '.himmel', 'stop-queue');
}

const paths = (dir) => ({
  entries: join(dir, 'entries'),
  running: join(dir, 'running'),
  tmp: join(dir, 'tmp'),
  attempts: join(dir, 'attempts'),
  lock: join(dir, 'worker.lock'),
  lockPid: join(dir, 'worker.lock', 'pid'),
  log: join(dir, 'queue.jsonl'),
});

function validArgv(argv) {
  return Array.isArray(argv) && argv.length > 0 && argv.every((a) => typeof a === 'string');
}

function validCwd(cwd) {
  return typeof cwd === 'string' && cwd.length > 0;
}

export function sanitizeKey(key) {
  const raw = String(key || '');
  const clean = raw.replace(/[^A-Za-z0-9._-]/g, '_').replace(/^\.+/, '');
  if (!clean) return 'unkeyed';
  const safe = clean.slice(0, 100);
  if (safe === raw) return safe;
  return `${safe}-${createHash('sha256').update(raw).digest('hex').slice(0, 8)}`;
}

export function entryKey(name, payload) {
  let session = '';
  try {
    session = String(JSON.parse(payload || '{}').session_id || '');
  } catch { }
  const suffix = session || `${process.pid}-${randomUUID().slice(0, 8)}`;
  return sanitizeKey(`${name}.${suffix}`);
}

const ENV_PREFIXES = /^(HIMMEL_|CLAUDE_|WHERE_ARE_WE_|JIRA_NUDGE_|DETACH_)/;
const ENV_ALWAYS = ['PATH', 'Path', 'HOME', 'USERPROFILE', 'TMPDIR', 'TEMP', 'TMP'];

const ENV_SYSTEM = new Set([
  'SHELL',
  'TERM',
  'LOGNAME', 'USER', 'HOSTNAME',
  'LANG',
  'TZ',
  'BUN_INSTALL',
  'LC_ALL', 'LC_CTYPE', 'LC_COLLATE', 'LC_MESSAGES', 'LC_MONETARY', 'LC_NUMERIC', 'LC_TIME',
  'XDG_CACHE_HOME', 'XDG_CONFIG_HOME', 'XDG_DATA_HOME', 'XDG_STATE_HOME', 'XDG_RUNTIME_DIR',
  'NVM_DIR', 'NVM_BIN', 'NVM_INC', 'NVM_HOME', 'NVM_SYMLINK',
  'FNM_DIR', 'FNM_MULTISHELL_PATH', 'VOLTA_HOME', 'ASDF_DIR', 'ASDF_DATA_DIR',
]);
const ENV_EXTRA_VAR = 'HIMMEL_STOP_QUEUE_ENV_EXTRA';
function extraNames(env) {
  return new Set(String(env[ENV_EXTRA_VAR] || '')
    .split(',').map((n) => n.trim().toUpperCase()).filter(Boolean));
}
const SECRET_NAME_SHAPES = 'TOKEN|SECRET|KEY|PASSWORD|PASSWD|CREDENTIAL|COOKIE|AUTH|CHAT_ID|DSN|_URL|CONNECTION|PRIVATE|CERT|BEARER|SIGNATURE|SESSION_ID';
const ENV_SECRET = new RegExp(`(${SECRET_NAME_SHAPES}|(^|_)PAT($|_))`, 'i');
const NAMED_SECRET_ASSIGNMENT = new RegExp(
  `([A-Za-z0-9_]*(?:${SECRET_NAME_SHAPES})[A-Za-z0-9_]*\\s*[=:]\\s*)\\S+`, 'gi',
);

const ENV_NOT_SECRET = new Set(['JIRA_PROJECT_KEY', 'TICKET_ID_PATTERN']);

export function scrubSecrets(env = process.env) {
  const out = {};
  for (const [name, value] of Object.entries(env)) {
    if (typeof value !== 'string') continue;
    if (ENV_SECRET.test(name) && !ENV_NOT_SECRET.has(name)) continue;
    out[name] = value;
  }
  return out;
}

export function snapshotOwns(name) {
  const upper = name.toUpperCase();
  return ENV_ALWAYS.some((n) => n.toUpperCase() === upper) || ENV_NOT_SECRET.has(name)
    || ENV_SYSTEM.has(upper) || ENV_PREFIXES.test(name);
}

export function jobEnv(entryEnv = {}, workerEnv = process.env) {
  const authoritative = Object.keys(entryEnv).length > 0;
  const base = {};
  if (!authoritative) {
    for (const [name, value] of Object.entries(workerEnv)) {
      if (typeof value !== 'string') continue;
      const upper = name.toUpperCase();
      if (!ENV_SYSTEM.has(upper) && !ENV_ALWAYS.some((n) => n.toUpperCase() === upper)) continue;
      base[name] = value;
    }
  }
  return scrubSecrets({ ...base, ...entryEnv, HIMMEL_DETACH_INLINE: '1' });
}

export function snapshotEnv(env = process.env) {
  const extra = extraNames(env);
  const out = {};
  for (const [name, value] of Object.entries(env)) {
    if (typeof value !== 'string') continue;
    if (extra.has(name.toUpperCase()) && !ENV_SECRET.test(name)) { out[name] = value; continue; }
    if (!snapshotOwns(name)) continue;
    if (ENV_SECRET.test(name) && !ENV_NOT_SECRET.has(name)) continue;
    out[name] = value;
  }
  return out;
}

function readEntry(file) {
  try { return JSON.parse(readFileSync(file, 'utf8')); } catch { return null; }
}

export function ensureDirs(dir) {
  const p = paths(dir);
  for (const target of [p.entries, p.running, p.attempts, p.tmp]) {
    try { mkdirSync(target, { recursive: true, mode: 0o700 }); } catch { }
  }
  return p;
}

export function redactSecrets(text) {
  return String(text)
    .replace(NAMED_SECRET_ASSIGNMENT, '$1<redacted>')
    .replace(/(https?:\/\/[^\s/]*\/bot)[^\s/]+/gi, '$1<redacted>')
    .replace(/ghs_[A-Za-z0-9_.-]{100,}|\b(?:gh[pousr]|xox[baprs])_[A-Za-z0-9_-]{10,}/g, '<redacted>')
    .replace(/\b[A-Za-z0-9_-]{40,}\b/g, '<redacted>');
}

export function logRow(dir, row) {
  try {
    const p = paths(dir);
    mkdirSync(dir, { recursive: true, mode: 0o700 });
    const fd = openSync(p.log, 'a', 0o600);
    try {
      writeSync(fd, JSON.stringify({ ts: new Date().toISOString(), ...row }) + '\n');
    } finally {
      closeSync(fd);
    }
  } catch { }
}

function trimLog(dir) {
  try {
    const p = paths(dir);
    if (statSync(p.log).size <= MAX_LOG_BYTES) return;
    const lines = readFileSync(p.log, 'utf8').split('\n').filter(Boolean);
    const tmp = join(p.tmp, `queue.jsonl.${process.pid}.trim`);
    writeFileSync(tmp, lines.slice(-LOG_KEEP_LINES).join('\n') + '\n', { mode: 0o600 });
    renameSync(tmp, p.log);
  } catch { }
}

function resolveArgv0(argv0) {
  if (argv0 !== 'bash') return argv0;
  try {
    return createRequire(import.meta.url)('./run-hook-with-bash.js').resolveBash() || argv0;
  } catch {
    return argv0;
  }
}

function readStdin() {
  if (process.stdin.isTTY) return '';
  try {
    return readFileSync(0, 'utf8');
  } catch {
    return '';
  }
}

export function enqueue(dir, { name, argv, payload = '', cwd = process.cwd(), ttlMs = DEFAULT_TTL_MS, cleanup = [], id }) {
  const p = ensureDirs(dir);
  const key = entryKey(name, payload);
  if (Buffer.byteLength(payload, 'utf8') > MAX_PAYLOAD_BYTES) {
    logRow(dir, { ev: 'oversize', key, bytes: Buffer.byteLength(payload, 'utf8'), ...(id ? { id } : {}) });
    throw new Error(`payload ${Buffer.byteLength(payload, 'utf8')} bytes exceeds the ${MAX_PAYLOAD_BYTES}-byte cap`);
  }
  const target = join(p.entries, `${key}.json`);
  const replaced = existsSync(target);
  const superseded = replaced ? readEntry(target) : null;
  const carried = (superseded && Array.isArray(superseded.cleanup)) ? superseded.cleanup : [];
  const entry = {
    v: 1, key, name, gen: randomUUID(), created: Date.now(), ttl_ms: ttlMs,
    argv, cwd, payload, cleanup: [...cleanup, ...carried], env: snapshotEnv(),
  };
  const tmp = join(p.tmp, `${key}.${process.pid}.${Date.now()}.tmp`);
  writeFileSync(tmp, JSON.stringify(entry), { mode: 0o600 });
  renameSync(tmp, target);
  logRow(dir, { ev: replaced ? 'dedup' : 'enqueued', key, argv0: argv[0], ...(id ? { id } : {}) });
  return { key, dropped: false, replaced };
}

function pidAlive(pid) {
  if (!Number.isInteger(pid) || pid <= 0) return false;
  try {
    process.kill(pid, 0);
    return true;
  } catch (e) {
    return e.code === 'EPERM';
  }
}

export function lockIsStale(dir, now = Date.now()) {
  const p = paths(dir);
  let pid = '';
  let mtime = 0;
  try {
    pid = readFileSync(p.lockPid, 'utf8').trim();
    mtime = statSync(p.lockPid).mtimeMs;
  } catch {
    try { mtime = statSync(p.lock).mtimeMs; } catch { return true; }
    return now - mtime > 60_000;
  }
  if (!/^\d+$/.test(pid)) return now - mtime > 60_000;
  if (now - mtime > STALE_LOCK_MS) return true;
  return !pidAlive(Number(pid));
}

export function workerIsLive(dir) {
  return existsSync(paths(dir).lock) && !lockIsStale(dir);
}

const OWN_PREFIX = 'own.';

function ownId() {
  return `${process.pid}.${randomUUID()}`;
}

function readOwner(objDir) {
  let names = [];
  try { names = readdirSync(objDir); } catch { return null; }
  const name = names.filter((n) => n.startsWith(OWN_PREFIX)).sort()[0];
  if (!name) return null;
  const id = name.slice(OWN_PREFIX.length);
  return { id, pid: Number(id.split('.')[0]) || 0 };
}

function claimOwner(objDir, id) {
  try {
    renameSync(join(objDir, `${OWN_PREFIX}${id}`), join(objDir, `dead.${id}`));
    return true;
  } catch { return false; }
}

function publishFile(target, body) {
  const tmp = `${target}.${ownId()}.tmp`;
  try {
    writeFileSync(tmp, body, { mode: 0o600 });
    renameSync(tmp, target);
  } catch (e) {
    rmSync(tmp, { force: true });
    throw e;
  }
}

function createOwned(target, extra = {}) {
  const id = ownId();
  try { mkdirSync(target, { mode: 0o700 }); } catch { return null; }
  try {
    writeFileSync(join(target, `${OWN_PREFIX}${id}`), '', { mode: 0o600 });
    for (const [name, body] of Object.entries(extra)) {
      publishFile(join(target, name), body);
    }
    return id;
  } catch {
    try { rmSync(target, { recursive: true, force: true }); } catch { }
    return null;
  }
}

let heldLockId = null;

export function acquireLock(dir, hooks = {}) {
  const p = paths(dir);
  for (let attempt = 0; attempt < 2; attempt += 1) {
    const mine = createOwned(p.lock, { pid: String(process.pid) });
    if (mine) { heldLockId = mine; return true; }
    if (!existsSync(p.lock)) return false;
    if (!lockIsStale(dir)) return false;
    if (hooks.afterStaleCheck) hooks.afterStaleCheck();
    const gate = takeReclaimGate(p, hooks);
    if (!gate) return false;
    try {
      if (hooks.insideGate) hooks.insideGate();
      if (!existsSync(p.lock)) continue;
      if (hooks.beforeOwnerRead) hooks.beforeOwnerRead();
      let owner = readOwner(p.lock);
      if (!owner) {
        const adopted = ownId();
        try {
          writeFileSync(join(p.lock, `${OWN_PREFIX}${adopted}`), '', { mode: 0o600, flag: 'wx' });
        } catch { continue; }
        owner = { id: adopted };
      }
      if (!lockIsStale(dir)) return false;
      if (hooks.beforeReclaimRename) hooks.beforeReclaimRename();
      if (!claimOwner(p.lock, owner.id)) continue;
      try { rmSync(p.lock, { recursive: true, force: true }); } catch { }
    } finally {
      releaseGate(gate, hooks);
    }
  }
  return false;
}

const RECLAIM_STALE_MS = 30 * 1000;
function takeReclaimGate(p, hooks = {}) {
  const gate = `${p.lock}.reclaim`;
  for (let attempt = 0; attempt < 2; attempt += 1) {
    const mine = createOwned(gate);
    if (mine) return { dir: gate, id: mine };
    let age;
    try { age = Date.now() - statSync(gate).mtimeMs; } catch { continue; }
    if (age <= RECLAIM_STALE_MS) return null;
    if (hooks.afterGateAgeCheck) hooks.afterGateAgeCheck();
    const owner = readOwner(gate);
    if (!owner) {
      try { rmdirSync(gate); continue; } catch { }
      if (hooks.beforeResidueRead) hooks.beforeResidueRead();
      let residue;
      try {
        residue = readdirSync(gate).filter((n) => !n.startsWith(OWN_PREFIX)).sort()[0];
      } catch { return null; }
      if (!residue) continue;
      const adopted = ownId();
      try { renameSync(join(gate, residue), join(gate, `${OWN_PREFIX}${adopted}`)); } catch { return null; }
      return { dir: gate, id: adopted };
    }
    if (pidAlive(owner.pid)) return null;
    if (hooks.beforeGateEvict) hooks.beforeGateEvict();
    const adopted = ownId();
    try {
      renameSync(join(gate, `${OWN_PREFIX}${owner.id}`), join(gate, `${OWN_PREFIX}${adopted}`));
    } catch { return null; }
    return { dir: gate, id: adopted };
  }
  return null;
}

function releaseGate(gate, hooks = {}) {
  if (!claimOwner(gate.dir, gate.id)) return;
  if (hooks.beforeGateRemove) hooks.beforeGateRemove();
  try { unlinkSync(join(gate.dir, `dead.${gate.id}`)); } catch { }
  try { rmdirSync(gate.dir); } catch { }
}

export function releaseLock(dir, hooks = {}) {
  const id = heldLockId;
  heldLockId = null;
  if (!id) return;
  const lock = paths(dir).lock;
  try { unlinkSync(paths(dir).lockPid); } catch { }
  if (!claimOwner(lock, id)) return;
  if (hooks.beforeLockRemove) hooks.beforeLockRemove();
  try { unlinkSync(join(lock, `dead.${id}`)); } catch { }
  try { rmdirSync(lock); } catch { }
}

function heartbeat(dir) {
  try { publishFile(paths(dir).lockPid, String(process.pid)); } catch { }
}

function readEntries(dir, { prune = true } = {}) {
  const p = paths(dir);
  const out = [];
  let names = [];
  try { names = readdirSync(p.entries); } catch { return out; }
  for (const file of names) {
    if (!file.endsWith('.json')) continue;
    const full = join(p.entries, file);
    try {
      const entry = JSON.parse(readFileSync(full, 'utf8'));
      if (!validArgv(entry.argv)) throw new Error('no argv');
      if (!validCwd(entry.cwd)) throw new Error('no cwd');
      out.push({ ...entry, file: full });
    } catch (e) {
      if (!prune) { out.push({ key: file, file: full, corrupt: String(e.message || e) }); continue; }
      logRow(dir, { ev: 'corrupt', key: file, err: String(e.message || e) });
      try { rmSync(full, { force: true }); } catch { }
    }
  }
  return out.sort((a, b) => (a.created || 0) - (b.created || 0));
}

const attemptsFile = (dir, entry) => join(paths(dir).attempts, `${sanitizeKey(String(entry.gen || entry.key))}.n`);

function readAttempts(dir, entry) {
  try { return Number(readFileSync(attemptsFile(dir, entry), 'utf8').trim()) || 0; } catch { return 0; }
}

function writeAttempts(dir, entry, n) {
  try {
    mkdirSync(paths(dir).attempts, { recursive: true, mode: 0o700 });
    writeFileSync(attemptsFile(dir, entry), String(n), { mode: 0o600 });
    return true;
  } catch {
    return false;
  }
}

function clearAttempts(dir, entry) {
  try { rmSync(attemptsFile(dir, entry), { force: true }); } catch { }
}

function discard(dir, entry) {
  try { rmSync(entry.file, { force: true }); } catch { }
  clearAttempts(dir, entry);
  for (const path of Array.isArray(entry.cleanup) ? entry.cleanup : []) {
    try { rmSync(path, { force: true }); } catch { }
  }
}

export function isExpired(entry, now = Date.now()) {
  const ttl = Number(entry.ttl_ms) > 0 ? Number(entry.ttl_ms) : DEFAULT_TTL_MS;
  return now - Number(entry.created || 0) > ttl;
}

function runJob(entry, jobTimeoutMs) {
  return new Promise((resolve) => {
    let child;
    try {
      child = spawn(resolveArgv0(entry.argv[0]), entry.argv.slice(1), {
        cwd: entry.cwd,
        env: jobEnv(entry.env || {}),
        stdio: ['pipe', 'ignore', 'pipe'],
        ...SPAWN_OWN_GROUP,
        windowsHide: true,
      });
    } catch (e) {
      resolve({ error: e, status: null, signal: null, stderr: '', timedOut: false, reapFailed: '' });
      return;
    }
    let stderr = '';
    let timedOut = false;
    let settled = false;
    let reapFailed = '';
    let exited = false;
    let exitCode = null;
    let exitSignal = null;
    let graceTimer = null;
    child.stderr.on('data', (chunk) => {
      if (stderr.length < STDERR_CAP) stderr += chunk.toString('utf8');
    });
    child.stdin.on('error', () => { });
    child.stdin.end(entry.payload || '');
    const timer = setTimeout(() => {
      if (exited) {
        const reap = killTree(child.pid, (s) => child.kill(s), { exited: true });
        if (!reap.ok) reapFailed = String(reap.detail || 'unknown');
        done({ error: null, status: exitCode, signal: exitSignal, stderr, timedOut: false, reapFailed });
        return;
      }
      timedOut = true;
      const reap = killTree(child.pid, (s) => child.kill(s));
      if (!reap.ok) reapFailed = String(reap.detail || 'unknown');
      graceTimer = setTimeout(() => {
        done({
          error: null,
          status: null,
          signal: null,
          stderr,
          timedOut: true,
          reapFailed: reapFailed || 'the job did not close within the reap grace',
        });
      }, REAP_GRACE_MS);
    }, jobTimeoutMs);
    const done = (out) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      clearTimeout(graceTimer);
      try { child.stdin.destroy(); child.stderr.destroy(); child.unref(); } catch { }
      resolve(out);
    };
    child.on('error', (e) => done({ error: e, status: null, signal: null, stderr, timedOut, reapFailed }));
    child.on('exit', (code, signal) => { exited = true; exitCode = code; exitSignal = signal; });
    child.on('close', (code, signal) => done({ error: null, status: code, signal, stderr, timedOut, reapFailed }));
  });
}

async function runEntry(dir, entry, jobTimeoutMs) {
  const attempt = readAttempts(dir, entry) + 1;
  const counted = writeAttempts(dir, entry, attempt);

  if (!existsSync(entry.cwd || '')) {
    logRow(dir, { ev: 'dropped', key: entry.key, reason: 'cwd-gone', cwd: String(entry.cwd || '') });
    discard(dir, entry);
    return null;
  }

  const started = Date.now();
  const result = await runJob(entry, jobTimeoutMs);
  const ms = Date.now() - started;
  const rc = result.error ? null : result.status;
  logRow(dir, {
    ev: (result.timedOut || result.signal) ? 'timeout' : 'ran',
    key: entry.key,
    rc,
    ms,
    attempt,
    ...(result.error ? { err: String(result.error.message || result.error) } : {}),
    ...(result.stderr ? { stderr: redactSecrets(String(result.stderr)).slice(0, 500) } : {}),
    ...(result.reapFailed ? { reap_failed: result.reapFailed } : {}),
  });
  if (result.timedOut || result.error || result.signal) {
    if (!counted) {
      logRow(dir, { ev: 'dropped', key: entry.key, reason: 'attempt-counter-unwritable' });
      discard(dir, entry);
      return rc;
    }
    logRow(dir, {
      ev: 'retained',
      key: entry.key,
      reason: result.timedOut ? 'timeout' : (result.error ? 'spawn-failed' : `signalled-${result.signal}`),
      attempt,
    });
    return rc;
  }
  try { rmSync(entry.file, { force: true }); } catch { }
  clearAttempts(dir, entry);
  for (const path of Array.isArray(entry.cleanup) ? entry.cleanup : []) {
    try { rmSync(path, { force: true }); } catch { }
  }
  return rc;
}

function claim(dir, entry) {
  const p = paths(dir);
  const dest = join(p.running, `${sanitizeKey(String(entry.gen || entry.key))}.json`);
  try {
    mkdirSync(p.running, { recursive: true, mode: 0o700 });
    renameSync(entry.file, dest);
  } catch {
    return null;
  }
  try {
    const claimed = JSON.parse(readFileSync(dest, 'utf8'));
    if (!validArgv(claimed.argv)) throw new Error('no argv');
    if (!validCwd(claimed.cwd)) throw new Error('no cwd');
    return { ...claimed, file: dest };
  } catch (e) {
    logRow(dir, { ev: 'corrupt', key: entry.key, err: String(e.message || e) });
    try { rmSync(dest, { force: true }); } catch { }
    return null;
  }
}

function readRunning(dir, { prune = true } = {}) {
  const p = paths(dir);
  const out = [];
  let names = [];
  try { names = readdirSync(p.running); } catch { return out; }
  for (const file of names) {
    if (!file.endsWith('.json')) continue;
    const full = join(p.running, file);
    try {
      const entry = JSON.parse(readFileSync(full, 'utf8'));
      if (!validArgv(entry.argv)) throw new Error('no argv');
      if (!validCwd(entry.cwd)) throw new Error('no cwd');
      out.push({ ...entry, file: full });
    } catch (e) {
      if (!prune) { out.push({ key: file, file: full, corrupt: String(e.message || e) }); continue; }
      logRow(dir, { ev: 'corrupt', key: file, err: String(e.message || e) });
      try { rmSync(full, { force: true }); } catch { }
    }
  }
  return out.sort((a, b) => (a.created || 0) - (b.created || 0));
}

export async function drain(dir, { jobTimeoutMs = DEFAULT_JOB_TIMEOUT_MS, maxPasses = 50, maxJobs = Infinity } = {}) {
  let ran = 0;
  let expired = 0;
  const seen = new Set();
  const idOf = (e) => `${e.key}@${e.gen || e.created}`;
  for (let pass = 0; pass < maxPasses; pass += 1) {
    const adopted = readRunning(dir).filter((e) => !seen.has(idOf(e)));
    const fresh = readEntries(dir).filter((e) => !seen.has(idOf(e)));
    if (!adopted.length && !fresh.length) return { ran, expired };
    for (const queued of [...adopted.map((e) => ({ e, claimed: true })),
                          ...fresh.map((e) => ({ e, claimed: false }))]) {
      const entry = queued.claimed ? queued.e : claim(dir, queued.e);
      if (!entry) continue;
      seen.add(idOf(entry));
      if (isExpired(entry)) {
        logRow(dir, { ev: 'expired', key: entry.key, age_ms: Date.now() - Number(entry.created || 0) });
        discard(dir, entry);
        expired += 1;
        continue;
      }
      const priorAttempts = readAttempts(dir, entry);
      if (priorAttempts >= MAX_ATTEMPTS) {
        logRow(dir, { ev: 'abandoned', key: entry.key, attempts: priorAttempts });
        discard(dir, entry);
        continue;
      }
      await runEntry(dir, entry, jobTimeoutMs);
      ran += 1;
      heartbeat(dir);
      if (ran >= maxJobs) return { ran, expired };
    }
  }
  return { ran, expired };
}

export async function work(dir, opts = {}) {
  ensureDirs(dir);
  if (!acquireLock(dir)) return { started: false, ran: 0, expired: 0 };
  let ran = 0;
  let expired = 0;
  const ROUNDS = 3;
  for (let round = 0; round < ROUNDS; round += 1) {
    try {
      const result = await drain(dir, opts);
      ran += result.ran;
      expired += result.expired;
      trimLog(dir);
    } finally {
      releaseLock(dir);
    }
    if (round === ROUNDS - 1) break;
    if (!readEntries(dir, { prune: false }).length) break;
    if (!acquireLock(dir)) break;
  }
  if (readEntries(dir, { prune: false }).length || readRunning(dir).length) {
    try { ensureWorker(dir, SELF_PATH); } catch { }
  }
  return { started: true, ran, expired };
}

function ensureWorker(dir, selfPath) {
  if (workerIsLive(dir)) return false;
  const child = spawn(process.execPath, [selfPath, 'work'], {
    detached: true,
    windowsHide: true,
    stdio: 'ignore',
    cwd: process.cwd(),
    env: process.env,
  });
  child.on('error', (e) => {
    logRow(dir, { ev: 'worker-spawn-failed', err: String(e.message || e) });
    work(dir, { jobTimeoutMs: 10_000, maxPasses: 1, maxJobs: 1 }).catch(() => { });
  });
  child.unref();
  return true;
}

export function status(dir) {
  const p = paths(dir);
  const lines = [`stop-queue — dir=${dir}`];
  const live = existsSync(p.lock);
  lines.push(`worker: ${live ? (lockIsStale(dir) ? 'lock present but STALE' : 'running') : 'idle'}`);
  const entries = readEntries(dir, { prune: false });
  const running = readRunning(dir, { prune: false });
  lines.push(`pending: ${entries.length}${running.length ? ` (+${running.length} unfinished)` : ''}`);
  for (const e of entries) {
    if (e.corrupt) { lines.push(`  ${e.key}\tCORRUPT (${e.corrupt}) — left in place`); continue; }
    lines.push(`  ${e.key}\tage=${Math.round((Date.now() - Number(e.created || 0)) / 1000)}s\tattempts=${readAttempts(dir, e)}\t${isExpired(e) ? 'EXPIRED' : 'ready'}`);
  }
  for (const e of running) {
    if (e.corrupt) { lines.push(`  ${e.key}	CORRUPT (${e.corrupt}) — left in place`); continue; }
    lines.push(`  ${e.key}\tage=${Math.round((Date.now() - Number(e.created || 0)) / 1000)}s\tattempts=${readAttempts(dir, e)}\tUNFINISHED (claimed, awaiting retry)`);
  }
  const counts = {};
  let tail = [];
  try {
    const rows = readFileSync(p.log, 'utf8').split('\n').filter(Boolean);
    for (const line of rows) {
      try { counts[JSON.parse(line).ev] = (counts[JSON.parse(line).ev] || 0) + 1; } catch { }
    }
    tail = rows.slice(-10);
  } catch { }
  lines.push(`log: ${Object.entries(counts).map(([k, v]) => `${k}=${v}`).join(' ') || '(empty)'}`);
  for (const line of tail) lines.push(`  ${line}`);
  return lines.join('\n');
}

export function parseEnqueueArgs(argv) {
  let name = null;
  let ttlMs = null;
  const cleanup = [];
  let i = 0;
  for (; i < argv.length; i += 1) {
    if (argv[i] === '--key') { name = argv[i + 1]; i += 1; continue; }
    if (argv[i] === '--ttl') { ttlMs = Number(argv[i + 1]) * 1000; i += 1; continue; }
    if (argv[i] === '--cleanup') { cleanup.push(argv[i + 1]); i += 1; continue; }
    if (argv[i] === '--') { i += 1; break; }
    throw new Error(`unknown argument: ${argv[i]}`);
  }
  const command = argv.slice(i);
  if (!name) throw new Error('enqueue needs --key <name>');
  if (!command.length) throw new Error('enqueue needs -- <command...>');
  if (ttlMs !== null && !(ttlMs > 0)) throw new Error('--ttl needs a positive number of seconds');
  return { name, ttlMs: ttlMs === null ? DEFAULT_TTL_MS : ttlMs, command, cleanup };
}

export function main(argv, selfPath) {
  const dir = queueDir();
  const sub = argv[0];
  if (sub === 'enqueue') {
    let parsed;
    try {
      parsed = parseEnqueueArgs(argv.slice(1));
    } catch (e) {
      process.stderr.write(`stop-queue: ${e.message}\n`);
      return 1;
    }
    const attemptId = randomUUID();
    logRow(dir, { ev: 'attempt', key: parsed.name, id: attemptId });
    const payload = readStdin();
    try {
      enqueue(dir, {
        name: parsed.name,
        argv: parsed.command,
        payload,
        cleanup: parsed.cleanup,
        cwd: process.cwd(),
        ttlMs: parsed.ttlMs,
        id: attemptId,
      });
    } catch (e) {
      logRow(dir, { ev: 'enqueue-failed', key: parsed.name, id: attemptId, err: String(e.message || e) });
      process.stderr.write(`stop-queue: enqueue failed: ${e.message} — running it inline instead\n`);
      let started = false;
      try {
        const fb = spawn(resolveArgv0(parsed.command[0]), parsed.command.slice(1), {
          detached: true,
          windowsHide: true,
          stdio: ['pipe', 'ignore', 'ignore'],
          env: { ...process.env, HIMMEL_DETACH_INLINE: '1' },
        });
        fb.on('error', () => { });
        fb.stdin.on('error', () => { });
        fb.stdin.end(payload);
        fb.unref();
        started = typeof fb.pid === 'number';
      } catch { started = false; }
      logRow(dir, { ev: 'detached-fallback', key: parsed.name, started });
      process.exitCode = started ? 0 : 1;
      return EXIT_NATURALLY;
    }
    try {
      ensureWorker(dir, selfPath);
    } catch (e) {
      logRow(dir, { ev: 'worker-spawn-failed', key: parsed.name, err: String(e.message || e) });
      process.stderr.write(`stop-queue: worker spawn failed (entry is queued): ${e.message}\n`);
    }
    process.exitCode = 0;
    return EXIT_NATURALLY;
  }
  if (sub === 'work') {
    work(dir).catch((e) => logRow(dir, { ev: 'worker-failed', err: String(e.message || e) }));
    process.exitCode = 0;
    return EXIT_NATURALLY;
  }
  if (sub === 'status') {
    process.stdout.write(status(dir) + '\n');
    return 0;
  }
  process.stderr.write('usage: stop-queue.mjs enqueue --key NAME [--ttl SECONDS] -- COMMAND... | work | status\n');
  return 1;
}

if (process.argv[1] && fileURLToPath(import.meta.url) === process.argv[1]) {
  const code = main(process.argv.slice(2), fileURLToPath(import.meta.url));
  if (code !== EXIT_NATURALLY) process.exit(code);
}
