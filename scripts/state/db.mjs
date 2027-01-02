import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import crypto from 'node:crypto';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { DatabaseSync } from 'node:sqlite';
import { openReadOnly } from './open-readonly.mjs';
import { reducers as defaultReducers, StateDbError, CACHE_TABLES, META_EVENT_KEYS, validateBody, clean, PROOF_TARGETS, GO_STEPS, sortKeys } from './reducers.mjs';

export { StateDbError, CACHE_TABLES, META_EVENT_KEYS };
export const SCHEMA_MAX = 4;
export const SCHEMA_DIR = path.join(path.dirname(fileURLToPath(import.meta.url)), 'schema');
export const SHADOW_DURABLE_FIELDS = ['state', 'generation', 'clock_start', 'clean_since', 'roster_confirmed', 'roster_dirty', 'open', 'gaps', 'roster'];
export const SHADOW_LIVE_FIELDS = ['clean_days', 'active', 'pairs', 'pending', 'pending_losses', 'departures', 'holds_off'];

const DB_FILE = 'himmel-state.db';
export const GENESIS = '0'.repeat(64);
const POINTS = ['before-begin', 'after-begin', 'after-append', 'before-commit', 'after-commit', 'before-hint', 'hint-after-read', 'purge-after-read',
  'after-lease', 'after-read', 'before-tmp', 'before-rename', 'after-final-check', 'between-txn', 'after-claim', 'after-claim-line', 'after-marker-commit'];
const NOW_RE = /^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(\.\d{1,3})?Z$/;
const MONO_RE = /^[A-Za-z0-9-]{1,64}:\d{1,12}$/;
const BUDGET_RE = /^[1-9]\d*,[1-9]\d*$/;
const O = fs.constants;

export const hooks = {
  checkout: () => path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..', '..'),
  fstat: (fd) => fs.fstatSync(fd),
  lstat: (p) => fs.lstatSync(p),
  home: () => os.userInfo().homedir,
  uid: () => process.getuid(),
};

const contain = (msg) => new StateDbError('containment', msg);
const within = (child, parent) => child === parent || child.startsWith(parent.endsWith('/') ? parent : `${parent}/`);
const sleepSync = (ms) => Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, ms);
const sha256 = (s) => crypto.createHash('sha256').update(s).digest('hex');


export function realLoose(p) {
  let cur = p;
  const rest = [];
  for (;;) {
    try { return path.join(fs.realpathSync(cur), ...rest.reverse()); } catch (e) {
      if (e.code !== 'ENOENT' && e.code !== 'ENOTDIR') throw e;
      rest.push(path.basename(cur));
      const up = path.dirname(cur);
      if (up === cur) return p;
      cur = up;
    }
  }
}

function chainOf(base, target) {
  const rel = path.relative(base, target);
  const out = [base];
  let cur = base;
  for (const part of rel ? rel.split(path.sep) : []) { cur = path.join(cur, part); out.push(cur); }
  return out;
}

function checkChain(base, target, exact = {}) {
  for (const [i, p] of chainOf(base, target).entries()) {
    let st;
    try { st = hooks.lstat(p); } catch (e) { if (e.code === 'ENOENT') return; throw e; }
    if (st.isSymbolicLink()) throw contain(`${p} is a symlink`);
    if (!st.isDirectory()) throw contain(`${p} is not a directory`);
    if (st.uid !== hooks.uid()) throw contain(`${p} is not owned by the uid`);
    if (i > 0 && (st.mode & 0o022)) throw contain(`${p} is group or other writable`);
    if (exact[p] !== undefined && (st.mode & 0o777) !== exact[p]) throw contain(`${p} is not mode ${exact[p].toString(8)}`);
  }
}

function noGit(p) {
  for (let d = p; ; d = path.dirname(d)) {
    try { hooks.lstat(path.join(d, '.git')); throw contain(`${d} holds a .git entry`); } catch (e) {
      if (e instanceof StateDbError) throw e;
      if (e.code !== 'ENOENT' && e.code !== 'ENOTDIR') throw e;
    }
    if (path.dirname(d) === d) return;
  }
}

function checkFileChild(p) {
  let st;
  try { st = hooks.lstat(p); } catch (e) { if (e.code === 'ENOENT') return; throw e; }
  if (!st.isFile()) throw contain(`${p} is not a regular file`);
  if (st.uid !== hooks.uid()) throw contain(`${p} is not owned by the uid`);
  if ((st.mode & 0o777) !== 0o600) throw contain(`${p} is not mode 0600`);
}

const FILE_CHILDREN = [DB_FILE, `${DB_FILE}-wal`, `${DB_FILE}-shm`, 'active', 'chief-order.json', 'spool.lock', 'drain.lock', 'ingest.lock', 'ingest.err', 'ingest.err.1'];
const DIR_CHILDREN = ['spool', 'snap', 'test-release'];

function resolveOverrideSources(env, scratch) {
  const envHome = env.HOME;
  if (!envHome || !path.isAbsolute(envHome) || envHome === scratch || !within(realLoose(envHome), scratch)) throw contain('HOME is outside the scratch root');
  const srcHome = realLoose(envHome);
  let stateDir = null, mirror = null;
  for (const k of ['TICKET_STATUS_STATE_DIR', 'HIMMEL_JIRA_MIRROR']) {
    const v = env[k];
    if (!v) continue;
    const r = path.resolve(v);
    if (realLoose(r) !== r || r === scratch || !within(r, scratch)) throw contain(`${k} is outside the scratch root`);
    if (k === 'HIMMEL_JIRA_MIRROR') mirror = r; else stateDir = r;
  }
  return { srcHome, stateDir, mirror };
}

function resolveOverrideRoot(ov, home, env, create) {
  if (!path.isAbsolute(ov)) throw contain('HIMMEL_STATE_DB_DIR is not absolute');
  const scratch = path.resolve(env.HIMMEL_TMP_ROOT || path.join(home, 'himmel_tmp'));
  const rScratch = realLoose(scratch);
  if (rScratch !== scratch) throw contain(`the scratch root ${scratch} is a symlink or has one in its path`);
  checkChain(within(scratch, home) ? home : scratch, scratch);
  try { hooks.lstat(scratch); } catch { throw contain(`the scratch root ${scratch} does not exist`); }
  const root = path.resolve(ov);
  if (realLoose(root) !== root) throw contain(`${root} is a symlink or has one in its path`);
  if (root === scratch || !within(root, scratch)) throw contain(`${root} is outside the scratch root`);
  const hh = path.join(home, '.himmel');
  if (within(root, hh) || within(hh, root)) throw contain(`${root} overlaps ${hh}`);
  noGit(root);
  const { srcHome, stateDir, mirror } = resolveOverrideSources(env, scratch);
  checkChain(scratch, root, { [root]: 0o700 });
  if (create) { mkdirs(scratch, root); checkChain(scratch, root, { [root]: 0o700 }); }
  return { root, override: true, srcHome, stateDir, mirror };
}

function resolveDefaultRoot(home, env, create) {
  if (env.HOME !== home) throw contain(`HOME (${env.HOME}) is not the passwd home`);
  const root = path.join(home, '.himmel', 'state', 'db');
  noGit(root);
  checkChain(home, root, { [root]: 0o700 });
  if (create) { mkdirs(home, root); checkChain(home, root, { [root]: 0o700 }); }
  return { root, override: false, srcHome: home, stateDir: null, mirror: null };
}

export function resolveRoot({ create = false, env = process.env } = {}) {
  const home = hooks.home();
  const ov = env.HIMMEL_STATE_DB_DIR;
  let { root, override, srcHome, stateDir, mirror } = ov
    ? resolveOverrideRoot(ov, home, env, create)
    : resolveDefaultRoot(home, env, create);
  if (create) for (const d of ['spool', 'snap']) mkdir700(path.join(root, d));
  for (const f of FILE_CHILDREN) checkFileChild(path.join(root, f));
  for (const d of DIR_CHILDREN) checkChain(root, path.join(root, d), { [path.join(root, d)]: 0o700 });
  stateDir ??= path.join(srcHome, '.himmel', 'state');
  mirror ??= path.join(stateDir, 'jira-mirror', env.JIRA_PROJECT_KEY || 'HIMMEL');
  return {
    root, dbPath: path.join(root, DB_FILE), override, home,
    sources: { stateDir, statusLog: path.join(stateDir, 'status-events.jsonl'), workers: path.join(stateDir, 'workers'),
      holds: path.join(srcHome, '.himmel', 'state', 'holds'), mirror },
  };
}

function mkdir700(p) {
  try { fs.mkdirSync(p, { mode: 0o700 }); fs.chmodSync(p, 0o700); } catch (e) { if (e.code !== 'EEXIST') throw e; }
}
function mkdirs(base, target) {
  for (const p of chainOf(base, target).slice(1)) mkdir700(p);
}

export function checkSourceDir(p, base) {
  const abs = path.resolve(p);
  const b = base ?? (seamState().ok && within(abs, seamState().scratch) ? seamState().scratch : hooks.home());
  if (!within(abs, b)) throw contain(`${abs} is outside ${b}`);
  for (const d of chainOf(b, abs)) {
    const st = hooks.lstat(d);
    if (st.isSymbolicLink()) throw contain(`${d} is a symlink`);
    if (!st.isDirectory()) throw contain(`${d} is not a directory`);
    if (st.uid !== hooks.uid()) throw contain(`${d} is not owned by the uid`);
  }
  return abs;
}

export function openChecked(p, maxBytes) {
  let fd;
  try { fd = fs.openSync(p, O.O_RDONLY | O.O_NOFOLLOW | O.O_NONBLOCK); } catch (e) {
    if (e.code === 'ENOENT') throw e;
    throw contain(`${p}: ${e.code}`);
  }
  try {
    const st = hooks.fstat(fd);
    if (!st.isFile()) throw contain(`${p} is not a regular file`);
    if (st.uid !== hooks.uid()) throw contain(`${p} is not owned by the uid`);
    if (st.size > maxBytes) throw contain(`${p} is over ${maxBytes} bytes`);
    const buf = Buffer.alloc(st.size);
    let n = 0;
    while (n < buf.length) {
      const r = fs.readSync(fd, buf, n, buf.length - n, n);
      if (r === 0) break;
      n += r;
    }
    return { bytes: buf.subarray(0, n), ident: { dev: st.dev, ino: st.ino, size: st.size, mtimeMs: st.mtimeMs, devIno: `${st.dev}:${st.ino}` } };
  } finally { fs.closeSync(fd); }
}

function checkDbFiles(dbPath) {
  for (const suffix of ['', '-wal', '-shm']) {
    let st;
    try { st = hooks.lstat(dbPath + suffix); } catch (e) {
      if (e.code === 'ENOENT') { if (suffix === '') return false; continue; }
      throw contain(`${dbPath + suffix}: ${e.code}`);
    }
    if (st.isSymbolicLink()) throw contain(`${dbPath + suffix}: ELOOP`);
    if (!st.isFile()) throw contain(`${dbPath + suffix} is not a regular file`);
    if (st.uid !== hooks.uid()) throw contain(`${dbPath + suffix} is not owned by the uid`);
    if ((st.mode & 0o777) !== 0o600) throw contain(`${dbPath + suffix} is not mode 0600`);
  }
  return true;
}


let seamCache = { key: null, val: null };
function seamState() {
  const key = [process.env.HIMMEL_STATE_DB_DIR, process.env.HOME, process.env.HIMMEL_TMP_ROOT, hooks.home()].join('\0');
  if (seamCache.key === key) return seamCache.val;
  let val = { ok: false, root: null, scratch: null };
  if (process.env.HIMMEL_STATE_DB_DIR) {
    try {
      const r = resolveRoot();
      val = { ok: r.override, root: r.root, scratch: path.resolve(process.env.HIMMEL_TMP_ROOT || path.join(hooks.home(), 'himmel_tmp')) };
    } catch { }
  }
  seamCache = { key, val };
  return val;
}

const validNow = () => { const v = process.env.HIMMEL_STATE_NOW; return v && NOW_RE.test(v) && Number.isFinite(Date.parse(v)) ? v : null; };

export function now() {
  const v = validNow();
  return v && seamState().ok ? new Date(v).toISOString() : new Date().toISOString();
}

let frozen = null;
function realWitness() {
  const boot = fs.readFileSync('/proc/sys/kernel/random/boot_id', 'utf8').trim();
  const up = fs.readFileSync('/proc/uptime', 'utf8').split(' ')[0];
  return { boot, mono: Math.floor(Number(up) * 100) };
}
export function witness() {
  const m = process.env.HIMMEL_STATE_MONO;
  if ((m || process.env.HIMMEL_STATE_NOW) && seamState().ok) {
    if (m && MONO_RE.test(m)) { const i = m.lastIndexOf(':'); return { boot: m.slice(0, i), mono: Number(m.slice(i + 1)) }; }
    if (validNow()) return (frozen ??= realWitness());
  }
  return realWitness();
}

export function testBudget() {
  const v = process.env.HIMMEL_STATE_TEST_BUDGET;
  if (!v || !BUDGET_RE.test(v) || !seamState().ok) return null;
  const [budgetMs, shareMs] = v.split(',').map(Number);
  return { budgetMs, shareMs };
}

export function seam(point) {
  if (!POINTS.includes(point)) throw new StateDbError('bad-call', `unknown seam point ${point}`);
  const fault = process.env.HIMMEL_STATE_TEST_FAULT, pause = process.env.HIMMEL_STATE_TEST_PAUSE;
  if (fault !== point && pause !== point) return;
  const st = seamState();
  if (!st.ok) return;
  if (fault === point) {
    process.kill(process.pid, 'SIGKILL');
    for (;;) sleepSync(1000);
  }
  const rel = path.join(st.root, 'test-release', point);
  if (fs.existsSync(rel)) return;
  mkdir700(path.dirname(rel));
  fs.writeFileSync(`${rel}.paused`, '', { flag: 'wx', mode: 0o600 });
  while (!fs.existsSync(rel)) sleepSync(10);
  fs.unlinkSync(`${rel}.paused`);
}


const writerFiles = new WeakMap();
const fileId = (p) => { const st = fs.lstatSync(p, { bigint: true, throwIfNoEntry: false }); return st && `${st.dev}:${st.ino}`; };

function refuseMovedDatabase(db) {
  const file = writerFiles.get(db);
  if (file && (!file.id || fileId(file.path) !== file.id)) throw new StateDbError('database-moved', `${file.path} is no longer the file this writer opened; the database there does not have this write; start the client again`);
}

export function openWriter(dbPath, { create = false } = {}) {
  if (!checkDbFiles(dbPath)) {
    if (!create) throw new StateDbError('bad-call', `no database at ${dbPath}`);
    try { fs.closeSync(fs.openSync(dbPath, O.O_WRONLY | O.O_CREAT | O.O_EXCL | O.O_NOFOLLOW, 0o600)); } catch (e) { if (e.code !== 'EEXIST') throw e; }
    fs.chmodSync(dbPath, 0o600);
    checkDbFiles(dbPath);
  }
  const id = fileId(dbPath);
  const db = new DatabaseSync(dbPath);
  db.exec('PRAGMA busy_timeout=10000');
  for (let i = 0; ; i++) {
    try { db.exec('PRAGMA journal_mode=WAL'); break; } catch (e) { if (i >= 50 || !/locked|busy/i.test(e.message)) throw e; sleepSync(20); }
  }
  db.exec('PRAGMA synchronous=FULL');
  db.exec('PRAGMA foreign_keys=ON');
  db.exec('PRAGMA recursive_triggers=ON');
  writerFiles.set(db, { path: dbPath, id });
  try { refuseMovedDatabase(db); } catch (e) { db.close(); throw e; }
  return db;
}

export function openReader(dbPath, { queryOnly = true } = {}) {
  if (!checkDbFiles(dbPath)) throw new StateDbError('bad-call', `no database at ${dbPath}`);
  const db = openReadOnly(DatabaseSync, dbPath);
  db.exec('PRAGMA busy_timeout=2000');
  if (queryOnly) db.exec('PRAGMA query_only=1');
  return db;
}

const heldLocks = new Map();
export function lockIngest(root) {
  if (heldLocks.has(root)) return 'ok';
  const p = path.join(root, 'ingest.lock');
  let fd;
  try { fd = fs.openSync(p, O.O_RDWR | O.O_CREAT | O.O_EXCL | O.O_NOFOLLOW, 0o600); fs.fchmodSync(fd, 0o600); } catch (e) {
    if (e.code !== 'EEXIST') throw contain(`${p}: ${e.code}`);
    checkFileChild(p);
    try { fd = fs.openSync(p, O.O_RDWR | O.O_NOFOLLOW); } catch (e2) { throw contain(`${p}: ${e2.code}`); }
  }
  const r = spawnSync('flock', ['-n', '-E', '75', '3'], { stdio: ['ignore', 'ignore', 'ignore', fd] });
  if (r.status === 0) { heldLocks.set(root, fd); return 'ok'; }
  fs.closeSync(fd);
  if (r.status === 75) return 'busy';
  throw new StateDbError('bad-call', `flock failed: ${r.error?.message ?? r.status}`);
}


const migrationCache = new Map();
function listMigrations(dir) {
  const stamp = fs.statSync(dir).mtimeMs;
  const hit = migrationCache.get(dir);
  if (hit?.stamp === stamp) return hit.files;
  const files = readMigrations(dir);
  migrationCache.set(dir, { stamp, files });
  return files;
}
function readMigrations(dir) {
  return fs.readdirSync(dir).map((f) => {
    const m = f.match(/^(\d{3})-.*\.sql$/);
    if (!m) return null;
    const sql = fs.readFileSync(path.join(dir, f), 'utf8');
    const min = sql.split('\n', 10).join('\n').match(/^--\s*writer_min_version:\s*(\d+)/m);
    const additive = /^--\s*additive:\s*1\b/m.test(sql.split('\n', 10).join('\n'));
    return { n: Number(m[1]), file: f, sql, min: min ? Number(min[1]) : 1, additive };
  }).filter(Boolean).sort((a, b) => a.n - b.n);
}

const SYSTEM = { actor: 'himmel-state', actor_role: 'system', trust: 'system', source: 'state' };

export function migrate(db, { dir = SCHEMA_DIR, reducers = defaultReducers } = {}) {
  const files = listMigrations(dir);
  refuseMovedDatabase(db);
  db.exec('BEGIN IMMEDIATE');
  try {
    const hasMeta = db.prepare("SELECT 1 x FROM sqlite_master WHERE type='table' AND name='meta'").get();
    const cur = hasMeta ? Number(db.prepare("SELECT value FROM meta WHERE key='schema_version'").get()?.value ?? 0) : 0;
    const todo = files.filter((f) => f.n > cur);
    const applied = [];
    if (todo.length) {
      const { tx, life } = makeTx(db, reducers);
      let from = cur;
      for (const f of todo) {
        db.exec(f.sql);
        db.prepare("INSERT INTO meta(key,value) VALUES ('schema_version',?) ON CONFLICT(key) DO UPDATE SET value=excluded.value").run(String(f.n));
        const minNow = Number(db.prepare("SELECT value FROM meta WHERE key='writer_min_version'").get()?.value ?? 0);
        db.prepare("INSERT INTO meta(key,value) VALUES ('writer_min_version',?) ON CONFLICT(key) DO UPDATE SET value=excluded.value").run(String(Math.max(minNow, f.min)));
        tx.append({ ...SYSTEM, kind: 'state.migrate', subject: 'state', body: { from, to: f.n, file: f.file } });
        applied.push(f.file);
        from = f.n;
      }
      db.exec("DELETE FROM cache_meta WHERE key='lease'");
      if (life.poisoned) throw new StateDbError('bad-call', 'a reducer failed during migration');
    }
    refuseMovedDatabase(db);
    db.exec('COMMIT');
    refuseMovedDatabase(db);
    return { applied };
  } catch (e) {
    rollback(db);
    throw wrap(e);
  }
}


export function cacheWrite(db, fn) {
  refuseMovedDatabase(db);
  db.exec('BEGIN IMMEDIATE');
  try {
    fn();
    refuseMovedDatabase(db);
    db.exec('COMMIT');
    refuseMovedDatabase(db);
  } catch (e) {
    rollback(db);
    throw wrap(e);
  }
}

function rollback(db) { try { if (db.isTransaction) db.exec('ROLLBACK'); } catch { } }
function wrap(e) {
  if (e instanceof StateDbError) return e;
  if (e?.code === 'ERR_SQLITE_ERROR' && (e.errcode & 0xff) === 19) return new StateDbError('bad-body', e.message);
  return e;
}

const argsOf = (p) => (p === undefined ? [] : Array.isArray(p) ? p : [p]);
const plain = (r) => (r ? { ...r } : undefined);
const CACHE_WRITE = /^\s*(?:INSERT(?:\s+OR\s+\w+)?\s+INTO|REPLACE\s+INTO|UPDATE(?:\s+OR\s+\w+)?|DELETE\s+FROM)\s+"?(\w+)"?/i;

export function prepareEvent(event, last, body = validateBody(event.kind, event.body)) {
  const row = {
    id: last ? last.id + 1 : 1, ts: event.ts ?? now(), kind: event.kind, subject: event.subject, actor: event.actor, actor_role: event.actor_role,
    trust: event.trust, source: event.source ?? 'state', source_key: event.source_key ?? null, writer_head: event.writer_head ?? null,
    pid: event.pid ?? process.pid, host: event.host ?? os.hostname(), body,
  };
  if (row.pid !== null && !Number.isSafeInteger(row.pid)) throw new StateDbError('bad-body', 'event.pid must be an integer');
  for (const k of ['ts', 'source', 'host']) if (typeof row[k] !== 'string') throw new StateDbError('bad-body', `event.${k} must be a string`);
  if (row.writer_head !== null && typeof row.writer_head !== 'string') throw new StateDbError('bad-body', 'event.writer_head must be a string');
  const prev = last ? last.hash : GENESIS;
  const hash = sha256(`${prev}\n${canonical(row)}`);
  return { ...row, prev, hash };
}

const CONFIG_KINDS = new Map([
  ['config.write', 'station config write made through config-audit'],
  ['config.drift', 'station config change detected by the watcher'],
  ['config.ack', 'operator accepted the live station config'],
]);
const LAZY_KINDS = new Map([
  ...CONFIG_KINDS,
  ['version.count', 'tickets of one version that came in, are done and are open at one time'],
]);
function registerLazyKind(db, kind) {
  const doc = LAZY_KINDS.get(kind);
  if (doc) db.prepare("INSERT OR IGNORE INTO event_kinds(kind,since_schema,owner,doc) VALUES (?,1,'state',?)").run(kind, doc);
}

function makeTx(db, registry, narrow = null) {
  const ids = [];
  const life = { closed: false, poisoned: false };
  let savepoints = 0;
  const rtx = {
    get: (sql, p) => plain(db.prepare(sql).get(...argsOf(p))),
    all: (sql, p) => db.prepare(sql).all(...argsOf(p)).map(plain),
    run: (sql, p) => db.prepare(sql).run(...argsOf(p)),
  };
  const live = () => {
    if (life.closed) throw new StateDbError('bad-call', 'the transaction is over');
    if (life.poisoned) throw new StateDbError('bad-call', 'a reducer failed in this transaction; it can only roll back');
  };
  const readOnly = (fn, sql) => {
    if (!/^\s*(select|with|values)\b/i.test(sql)) throw new StateDbError('bad-call', 'tx.get and tx.all take a single read statement');
    db.exec('PRAGMA query_only=1');
    try { return fn(); } finally { db.exec('PRAGMA query_only=0'); }
  };
  const tx = {
    get(sql, p) { live(); return readOnly(() => rtx.get(sql, p), sql); },
    all(sql, p) { live(); return readOnly(() => rtx.all(sql, p), sql); },
    cache(sql, p) {
      live();
      if (narrow) throw new StateDbError('cache-only', 'this transaction writes no cache');
      const m = CACHE_WRITE.exec(sql);
      if (!m || !CACHE_TABLES.includes(m[1]) || /;\s*\S/.test(sql)) throw new StateDbError('cache-only', 'tx.cache writes cache tables only');
      return rtx.run(sql, p);
    },
    scoped(fn) {
      live();
      const name = `scoped_${++savepoints}`, n = ids.length, wasPoisoned = life.poisoned;
      db.exec(`SAVEPOINT ${name}`);
      try { return fn(tx); } finally {
        db.exec(`ROLLBACK TO ${name}`);
        db.exec(`RELEASE ${name}`);
        ids.length = n;
        life.poisoned = wasPoisoned;
      }
    },
    append(event) {
      live();
      if (!event || typeof event !== 'object') throw new StateDbError('bad-call', 'tx.append needs an event');
      if (narrow) {
        if (String(event.kind).startsWith('row.')) {
          if (narrow.schema < 2) throw new StateDbError('rows-not-ready', 'rows need schema 2; send it as a message');
        } else if (event.kind === 'merge.recorded' || event.kind === 'slice.added') {
          if (narrow.schema < 3) throw new StateDbError('migration-pending', 'merges and slices need schema 3; run himmel-state migrate');
        } else if (event.kind !== 'pr.go_step' && !CONFIG_KINDS.has(event.kind)) throw new StateDbError('bad-call', `${event.kind} is not written this way`);
      }
      const reducer = registry[event.kind];
      if (typeof reducer !== 'function' || (!LAZY_KINDS.has(event.kind) && !db.prepare('SELECT 1 x FROM event_kinds WHERE kind=?').get(event.kind))) throw new StateDbError('unknown-kind', `unknown kind ${event.kind}`);
      for (const k of ['subject', 'actor', 'actor_role', 'trust']) if (typeof event[k] !== 'string' || !event[k]) throw new StateDbError('bad-body', `event.${k} is required`);
      if (event.kind === 'ticket.proof_meta.set' || event.kind === 'pr.go_step') checkProofTicket(event.subject, 'bad-body');
      const body = validateBody(event.kind, event.body);
      const sourceKey = event.source_key ?? null;
      if (sourceKey !== null && typeof sourceKey !== 'string') throw new StateDbError('bad-body', 'event.source_key must be a string');
      if (sourceKey !== null && db.prepare('SELECT 1 x FROM events WHERE source_key=?').get(sourceKey)) return { duplicate: true };
      const last = db.prepare('SELECT id, hash FROM events ORDER BY id DESC LIMIT 1').get();
      const row = prepareEvent(event, last, body);
      const { prev, hash } = row;
      registerLazyKind(db, row.kind);
      db.prepare('INSERT INTO events(id,ts,kind,subject,actor,actor_role,trust,source,source_key,writer_head,pid,host,body,prev,hash) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)')
        .run(row.id, row.ts, row.kind, row.subject, row.actor, row.actor_role, row.trust, row.source, row.source_key, row.writer_head, row.pid, row.host,
          JSON.stringify(sortKeys(body)), prev, hash);
      try { reducer(rtx, row); } catch (e) { life.poisoned = true; throw e; }
      ids.push(row.id);
      seam('after-append');
      return { id: row.id, hash };
    },
  };
  return { tx, rtx, ids, life };
}

function readState(db) {
  let rows;
  try { rows = db.prepare('SELECT key, value FROM meta').all(); } catch (e) {
    if (/no such table/i.test(e.message)) throw new StateDbError('migration-pending', 'the database is not migrated');
    throw e;
  }
  const meta = Object.fromEntries(rows.map((r) => [r.key, r.value]));
  const lease = db.prepare("SELECT value FROM cache_meta WHERE key='lease'").get()?.value;
  return { meta, lease: lease ? JSON.parse(lease) : null };
}

function gateSchema(state, dir) {
  if (Number(state.meta.writer_min_version ?? 1) > SCHEMA_MAX) throw new StateDbError('schema-too-new', `writer_min_version ${state.meta.writer_min_version} is above ${SCHEMA_MAX}`);
  const cur = Number(state.meta.schema_version ?? 0);
  if (listMigrations(dir).some((f) => f.n > cur && !f.additive)) throw new StateDbError('migration-pending', 'a schema migration is pending');
}

function badFence(fence) {
  return !fence || !Number.isSafeInteger(fence.generation) || typeof fence.run !== 'string' || !fence.run;
}

function gateTransactState(state, lifecycle, rows, fence, schemaDir) {
  if (lifecycle || rows) {
    if (rows && state.meta.enabled !== '1') throw new StateDbError('disabled', 'state is disabled');
    if (Number(state.meta.writer_min_version ?? 1) > SCHEMA_MAX) throw new StateDbError('schema-too-new', `writer_min_version ${state.meta.writer_min_version} is above ${SCHEMA_MAX}`);
    return null;
  }
  gateSchema(state, schemaDir);
  return state.meta.enabled !== '1' ? 'disabled'
    : Number(state.meta.generation) !== fence.generation ? 'wrong-generation'
      : state.lease?.run !== fence.run ? 'fenced' : null;
}

function checkPullWatermark(db, rows, watermark) {
  if (!watermark) return { curWm: null, stale: false };
  if (!rows || typeof watermark.key !== 'string' || !watermark.key.startsWith('pull_sync:') || !Number.isFinite(Date.parse(watermark.ts))) {
    throw new StateDbError('bad-call', 'invalid pull watermark');
  }
  const curWm = db.prepare('SELECT value FROM cache_meta WHERE key=?').get(watermark.key)?.value ?? null;
  return { curWm, stale: Boolean(curWm && Date.parse(curWm) > Date.parse(watermark.ts)) };
}

function ensureBuiltInKinds(db, meta) {
  db.exec(`INSERT OR IGNORE INTO event_kinds(kind, since_schema, owner, doc) VALUES
      ('ticket.proof_meta.set', 1, 'state', 'live model requirement and proof execution target')`);
  db.exec(`INSERT OR IGNORE INTO event_kinds(kind, since_schema, owner, doc) VALUES
      ('pr.go_step', 1, 'state', 'GO pipeline step reached by one PR head')`);
  if (!meta.proof_kind_registered) db.exec("INSERT OR IGNORE INTO meta(key,value) VALUES ('proof_kind_registered','1')");
  if (!meta.go_step_kind_registered) db.exec("INSERT OR IGNORE INTO meta(key,value) VALUES ('go_step_kind_registered','1')");
}

function runTxBuild(tx, life, build) {
  let out;
  try { out = build(tx); } finally { life.closed = true; }
  if (out && typeof out.then === 'function') out.then(undefined, () => {});
  if (out && typeof out.then === 'function') throw new StateDbError('bad-call', 'build must be synchronous');
  if (life.poisoned) throw new StateDbError('bad-call', 'a reducer failed in this transaction; it can only roll back');
}

function savePullWatermark(db, watermark, curWm) {
  if (watermark && (!curWm || Date.parse(watermark.ts) > Date.parse(curWm))) {
    db.prepare('INSERT INTO cache_meta(key,value) VALUES (?,?) ON CONFLICT(key) DO UPDATE SET value=excluded.value')
      .run(watermark.key, watermark.ts);
  }
}

export function transact(db, build, { lifecycle = false, rows = false, fence, watermark, reducers = defaultReducers, schemaDir = SCHEMA_DIR } = {}) {
  if (!lifecycle && !rows && badFence(fence)) throw new StateDbError('bad-call', 'a routine transaction needs fence {generation, run}');
  seam('before-begin');
  const t0 = performance.now();
  refuseMovedDatabase(db);
  db.exec('BEGIN IMMEDIATE');
  const t1 = performance.now();
  try {
    seam('after-begin');
    const state = readState(db);
    const skipped = gateTransactState(state, lifecycle, rows, fence, schemaDir);
    if (skipped) { db.exec('ROLLBACK'); const t = performance.now(); return { ids: [], txnMs: t - t0, lockMs: t1 - t0, bodyMs: t - t1, commitMs: 0, skipped }; }
    const { curWm, stale } = checkPullWatermark(db, rows, watermark);
    if (stale) {
      db.exec('ROLLBACK');
      const t = performance.now();
      return { ids: [], txnMs: t - t0, lockMs: t1 - t0, bodyMs: t - t1, commitMs: 0, skipped: 'stale' };
    }
    ensureBuiltInKinds(db, state.meta);
    const { tx, ids, life } = makeTx(db, reducers, rows ? { schema: Number(state.meta.schema_version ?? 0) } : null);
    runTxBuild(tx, life, build);
    if (lifecycle) db.exec("DELETE FROM cache_meta WHERE key='lease'");
    savePullWatermark(db, watermark, curWm);
    seam('before-commit');
    const t2 = performance.now();
    refuseMovedDatabase(db);
    db.exec('COMMIT');
    refuseMovedDatabase(db);
    const t3 = performance.now();
    seam('after-commit');
    return { ids, txnMs: t3 - t0, lockMs: t1 - t0, bodyMs: t2 - t1, commitMs: t3 - t2 };
  } catch (e) {
    rollback(db);
    throw wrap(e);
  }
}

export function write(db, events, opts = {}) {
  return transact(db, (tx) => { for (const e of events) tx.append(e); }, opts);
}

function checkProofTicket(ticket, code) {
  if (typeof ticket !== 'string' || !/^[A-Z][A-Z0-9]*-[0-9]+$/.test(ticket)) throw new StateDbError(code, 'invalid ticket key');
}

export function setTicketProofMeta(dbOrTx, { ticket, ...body }, { fence, actor, actor_role, trust, source }) {
  const event = { kind: 'ticket.proof_meta.set', subject: ticket, body, actor, actor_role, trust, source };
  if (typeof dbOrTx.append === 'function') return dbOrTx.append(event);
  return write(dbOrTx, [event], { fence });
}

export function ticketProofMeta(db, { ticket = null, needs_model_call, proof_target = null } = {}) {
  if (ticket !== null) checkProofTicket(ticket, 'bad-call');
  if (needs_model_call !== undefined && typeof needs_model_call !== 'boolean') throw new StateDbError('bad-call', 'needs_model_call must be boolean');
  if (proof_target !== null && !PROOF_TARGETS.includes(proof_target)) throw new StateDbError('bad-call', 'invalid proof_target');
  const need = needs_model_call === undefined ? null : Number(needs_model_call);
  const latest = ticket === null
    ? "SELECT max(id) FROM events WHERE kind='ticket.proof_meta.set' GROUP BY subject"
    : "SELECT id FROM events INDEXED BY events_subject WHERE subject=? AND kind='ticket.proof_meta.set' ORDER BY id DESC LIMIT 1";
  const args = ticket === null ? [] : [ticket];
  return db.prepare(`WITH latest(event_id) AS (${latest})
    SELECT subject AS ticket, json_extract(body, '$.needs_model_call') AS needs_model_call,
      json_extract(body, '$.proof_target') AS proof_target, ts AS updated_at, event_id
    FROM latest JOIN events ON id=event_id
    WHERE (? IS NULL OR needs_model_call=?) AND (? IS NULL OR proof_target=?)
    ORDER BY ticket`).all(...args, need, need, proof_target, proof_target);
}

export function readyRunNote(tx, ticket, head) {
  if (Number(tx.get("SELECT value FROM meta WHERE key='schema_version'").value) < 2) return undefined;
  const runs = tx.all(`SELECT json_extract(r.body,'$.run_id') AS run_id FROM rows r JOIN events e ON e.id=r.event_id
    WHERE r.type='run' AND e.actor='import-runs' AND e.actor_role='cron' AND e.trust='exec' AND e.source='row'
      AND json_extract(r.body,'$.ticket')=? AND json_extract(r.body,'$.commit')=?
      AND json_type(r.body,'$.dirty')='false' AND json_extract(r.body,'$.ended') IS NOT NULL
    ORDER BY r.event_id DESC`, [ticket, head]);
  const run_ids = [];
  for (const { run_id } of runs) {
    const note = JSON.stringify({ run_ids: [...run_ids, run_id], more: true });
    if (clean(note, 'note', 'pr.go_step') !== note) return JSON.stringify({ run_ids, more: true });
    run_ids.push(run_id);
  }
  return JSON.stringify({ run_ids });
}

export function setGoStep(dbOrTx, { ticket, number, head_sha, step, note }, { fence, actor, actor_role, trust, source, source_key }) {
  const event = { kind: 'pr.go_step', subject: ticket, body: { number, head_sha, step, note }, actor, actor_role, trust, source, source_key };
  if (typeof dbOrTx.append === 'function') return dbOrTx.append(event);
  return write(dbOrTx, [event], { fence });
}

export function goSteps(db, { ticket = null, number = null } = {}) {
  if (ticket !== null) checkProofTicket(ticket, 'bad-call');
  if (number !== null && !(Number.isSafeInteger(number) && number >= 0)) throw new StateDbError('bad-call', 'invalid pr number');
  const ownSnapshot = !db.isTransaction;
  if (ownSnapshot) db.exec('BEGIN');
  try { return readGoSteps(db, ticket, number); } finally { if (ownSnapshot) rollback(db); }
}

function readGoSteps(db, ticket, number) {
  const latest = db.prepare(`SELECT max(id) AS id FROM events WHERE kind='pr.go_step' AND (? IS NULL OR subject=?)
      AND (? IS NULL OR json_extract(body,'$.number')=?) GROUP BY subject, json_extract(body,'$.number')`)
    .all(ticket, ticket, number, number);
  const pick = db.prepare('SELECT id, subject, actor, ts, body FROM events WHERE id=?');
  const seen = db.prepare(`SELECT json_extract(body,'$.step') AS step FROM events WHERE kind='pr.go_step' AND subject=?
      AND json_extract(body,'$.number')=? AND json_extract(body,'$.head_sha')=? ORDER BY id`);
  return latest.map(({ id }) => {
    const e = pick.get(id);
    const b = JSON.parse(e.body);
    const done = new Set(seen.all(e.subject, b.number, b.head_sha).map(r => r.step));
    return { ticket: e.subject, pr: b.number, head_sha: b.head_sha, step: b.step, actor: e.actor, note: b.note ?? null,
      steps: GO_STEPS.filter(s => done.has(s)), updated_at: e.ts, event_id: e.id };
  }).sort((a, b) => a.ticket < b.ticket ? -1 : a.ticket > b.ticket ? 1 : a.pr - b.pr);
}

export function whereIs(db, ticket) {
  checkProofTicket(ticket, 'bad-call');
  const ownSnapshot = !db.isTransaction;
  if (ownSnapshot) db.exec('BEGIN');
  try { return readWhere(db, ticket); } finally { if (ownSnapshot) rollback(db); }
}

function readWhere(db, ticket) {
  const prs = db.prepare('SELECT repo, number, branch, head, gh_state FROM prs WHERE ticket=? ORDER BY number').all(ticket).map((r) => ({ ...r }));
  const merged = db.prepare('SELECT repo, number, sha, contract, remaining FROM merges WHERE ticket=? ORDER BY event_id').all(ticket).map((r) => ({ ...r }));
  const steps = db.prepare("SELECT ts, actor, body FROM events WHERE kind='pr.go_step' AND subject=? ORDER BY id").all(ticket)
    .map((e) => { const b = JSON.parse(e.body); return { step: b.step, pr: b.number, head_sha: b.head_sha, note: b.note ?? null, actor: e.actor, at: e.ts }; });
  const open = prs.filter((p) => p.head && p.gh_state === 'open' && !merged.some((m) => m.number === p.number));
  const head = open.at(-1)?.head ?? steps.at(-1)?.head_sha ?? null;
  const runs = db.prepare("SELECT state, body FROM rows WHERE type='run' AND json_extract(body,'$.ticket')=? AND json_extract(body,'$.commit')=? ORDER BY event_id").all(ticket, head)
    .map((r) => { const b = JSON.parse(r.body); return { run_id: b.run_id, state: r.state, place: b.place ?? null, suites: b.suites ?? [], results: b.results ?? {} }; });
  return { ticket, head, prs, merged, steps: steps.filter((s) => s.head_sha === head), older_steps: steps.filter((s) => s.head_sha !== head), runs };
}

export const rowKey = (b) => `row-${b.id}-${b.prev}-${b.state}`;

export function listRows(db, { type = null, id = null, ticket = null, commit = null, asker = null, states = null } = {}) {
  return db.prepare(`SELECT * FROM rows WHERE (? IS NULL OR type=?) AND (? IS NULL OR id=?)
    AND (? IS NULL OR json_extract(body,'$.ticket')=?) AND (? IS NULL OR json_extract(body,'$.commit')=?)
    AND (? IS NULL OR json_extract(body,'$.asker')=?) AND (? IS NULL OR state IN (SELECT value FROM json_each(?)))
    ORDER BY opened, event_id`)
    .all(type, type, id, id, ticket, ticket, commit, commit, asker, asker, states ? 1 : null, JSON.stringify(states)).map((r) => ({ ...r, body: JSON.parse(r.body) }));
}

const WAITING = ['open', 'claimed'];

function scan(check, tx, id) {
  if (typeof check(tx, id)?.then === 'function') throw new StateDbError('bad-call', 'the secret check of a row write must finish before the write does');
}

const SPECIAL_OPEN_ERRORS = new Map([
  ['chieforder', 'use lines.mjs cutover'],
  ['line', 'a line is written with row line'],
  ['heading', 'the heading is written with row heading'],
  ['run', 'only scripts/state/import-runs.mjs can write run rows'],
  ['branch', 'only scripts/state/tree-rows.mjs can write branch and worktree rows'],
  ['worktree', 'only scripts/state/tree-rows.mjs can write branch and worktree rows'],
  ['pull', 'only the state feed can write pull rows'],
]);
const DIRECT_ROW_ERRORS = new Map([
  ['run', 'only scripts/state/import-runs.mjs can write run rows'],
  ['branch', 'only scripts/state/tree-rows.mjs can write branch and worktree rows'],
  ['worktree', 'only scripts/state/tree-rows.mjs can write branch and worktree rows'],
  ['pull', 'only the state feed can write pull rows'],
]);
const ORDER_ROW_ERRORS = new Map([
  ['chieforder', 'use lines.mjs rollback'],
  ['line', 'a line is written with row line'],
  ['heading', 'the heading is written with row heading'],
]);

function checkOpenRow(type, data) {
  const special = SPECIAL_OPEN_ERRORS.get(type);
  if (special) throw new StateDbError('bad-call', special);
  if (['answer', 'answered_by', 'tries'].some((k) => Object.hasOwn(data, k))) throw new StateDbError('bad-call', 'a new row cannot carry an answer or attempts');
  if (typeof type !== 'string' || !/^[a-z]{1,64}$/.test(type) || !data.text) throw new StateDbError('bad-call', 'open needs a type and a text');
}

function findExistingOpenRow(tx, type, actor, data) {
  return tx.get(`SELECT id FROM rows WHERE type=? AND state IN ('open','claimed')
        AND json_extract(body,'$.asker') IS ? AND json_extract(body,'$.text')=?
        AND json_extract(body,'$.ticket') IS ? AND json_extract(body,'$.commit') IS ?
        AND json_extract(body,'$.sha256') IS ?`,
  [type, actor, data.text, data.ticket ?? null, data.commit ?? null, data.sha256 ?? null]);
}

function readTargetRow(tx, id, type) {
  const cur = tx.get('SELECT * FROM rows WHERE id=?', [id ?? null]);
  if (!cur) throw new StateDbError('row-conflict', `no row ${id}`);
  const direct = DIRECT_ROW_ERRORS.get(cur.type);
  if (direct) throw new StateDbError('bad-call', direct);
  if (type && cur.type !== type) throw new StateDbError('bad-call', 'wrong row type');
  const orderErr = ORDER_ROW_ERRORS.get(cur.type);
  if (orderErr) throw new StateDbError('bad-call', orderErr);
  return cur;
}

function deliverOrMissRow(op, prev, cur, old, change) {
  if (op === 'miss' && prev === undefined) throw new StateDbError('bad-call', 'miss needs the previous event');
  if (cur.state !== 'answered') throw new StateDbError('row-conflict', `row ${cur.id} is ${cur.state}`);
  if (op === 'deliver') change('row.close', 'delivered');
  else change('row.set', 'answered', { tries: (old.tries ?? 0) + 1 });
}

export function writeRow(db, op, { actor, role, id, prev, type, level, data = {} }, { check } = {}) {
  if (typeof actor !== 'string' || !actor || clean(actor, 'actor', 'row') !== actor) throw new StateDbError('bad-call', 'invalid row actor');
  data = clean(data, 'data', 'row');
  if (!['worker', 'chief', 'cron'].includes(role)) throw new StateDbError('bad-call', 'role must be worker, chief or cron');
  if (typeof check !== 'function') throw new StateDbError('bad-call', 'a row write needs its secret check');
  const who = { actor, actor_role: role, trust: role === 'cron' ? 'exec' : 'claim', source: 'row' };
  let out;
  transact(db, (tx) => {
    if (Number(tx.get("SELECT value FROM meta WHERE key='schema_version'").value) < 2) throw new StateDbError('rows-not-ready', 'rows need schema 2; send it as a message');
    const append = (kind, body) => {
      const r = tx.append({ ...who, kind, subject: body.id, body, source_key: rowKey(kind === 'row.open' ? { id: body.id, prev: 0, state: 'open' } : body) });
      if (r.duplicate) throw new StateDbError('row-conflict', `row ${body.id} already had this change`);
      scan(check, tx, r.id);
      return r;
    };
    if (op === 'open') {
      checkOpenRow(type, data);
      const same = findExistingOpenRow(tx, type, actor, data);
      if (same) { out = { id: same.id, existing: true }; return; }
      const rowId = `${type[0]}-${tx.get('SELECT coalesce(max(id),0)+1 AS n FROM events').n}`;
      append('row.open', { id: rowId, type, level, data: { ...data, asker: actor } });
      out = { id: rowId };
      return;
    }
    const cur = readTargetRow(tx, id, type);
    const refuse = (why) => { throw new StateDbError('row-conflict', `row ${id} is ${why}`); };
    if (prev !== undefined && prev !== cur.event_id) refuse(`${cur.state}; it changed after event ${prev}`);
    const old = JSON.parse(cur.body);
    const held = cur.state === 'claimed' && cur.owner !== actor && Date.parse(cur.claim_until) > Date.parse(now());
    const change = (kind, state, extra) => {
      const r = append(kind, { id, prev: cur.event_id, state, ...(extra ? { data: extra } : {}) });
      out = { id, state, event_id: r.id };
    };
    if (op === 'claim') {
      if (!WAITING.includes(cur.state)) refuse(cur.state);
      if (held) refuse(`held by ${cur.owner} until ${cur.claim_until}`);
      change('row.claim', 'claimed');
    } else if (op === 'release') {
      if (cur.state === 'open') { out = { id, state: 'open' }; return; }
      if (cur.state !== 'claimed') refuse(cur.state);
      if (held) refuse(`held by ${cur.owner} until ${cur.claim_until}`);
      change('row.set', 'open');
    } else if (op === 'answer') {
      if (held) refuse(`held by ${cur.owner} until ${cur.claim_until}`);
      if (!data.answer) throw new StateDbError('bad-call', 'answer needs a text');
      if (!WAITING.includes(cur.state)) {
        if (old.answer === data.answer && old.answered_by === actor) { out = { id, state: cur.state, existing: true }; return; }
        refuse(`already ${cur.state} by ${old.answered_by}`);
      }
      if (held) refuse(`held by ${cur.owner} until ${cur.claim_until}`);
      change('row.set', 'answered', { answer: data.answer, answered_by: actor });
    } else if (op === 'miss' || op === 'deliver') {
      deliverOrMissRow(op, prev, cur, old, change);
    } else throw new StateDbError('bad-call', `unknown row op ${op}`);
  }, { rows: true });
  return out;
}

export function versionCounts(db, version) {
  return db.prepare(`SELECT id, source, body FROM events WHERE kind='version.count' AND subject=? ORDER BY json_extract(body,'$.at'), id`).all(version)
    .map((e) => { const { at, came_in, done, open } = JSON.parse(e.body); return { version, at, came_in, done, open, source: e.source, event_id: e.id }; });
}

const PLACES = ['front', 'behind', 'parked', 'dropped'];
const LINE_KEYS = ['what', 'place', 'rank', 'owner', 'sentence', 'tickets', 'branch', 'runs', 'why', 'reverses'];
const SHOWN = ['what', 'rank', 'tickets', 'jira', 'main', 'sentence', 'sentence_at', 'branch', 'runs', 'since'];

const lineView = (l) => l && Object.fromEntries(['place', 'owner', ...SHOWN].filter((k) => l[k] !== undefined).map((k) => [k, l[k]]));

function parseLineData(data, id) {
  const unknown = Object.keys(data).filter((k) => !LINE_KEYS.includes(k));
  if (unknown.length) throw new StateDbError('bad-call', `a line has no ${unknown.join(', ')}`);
  const { why, reverses, rank, place, ...fields } = data;
  if (!why) throw new StateDbError('bad-call', 'a line change needs why');
  if (place !== undefined && !PLACES.includes(place)) throw new StateDbError('bad-call', `place must be one of ${PLACES.join(', ')}`);
  if (rank !== undefined && !/^[1-9][0-9]{0,3}$/.test(rank)) throw new StateDbError('bad-call', 'rank must be a number from 1');
  if (id === undefined && !(fields.what && place && fields.owner)) throw new StateDbError('bad-call', 'a new line needs what, place and owner');
  if (['what', 'owner'].some((k) => fields[k] === '')) throw new StateDbError('bad-call', 'what and owner cannot be emptied');
  return { why, reverses, rank, place, fields };
}

function placeLines(lines, target, to, rank, back) {
  const old = lines.get(target);
  const order = Object.fromEntries(PLACES.map((p) => [p, [...lines].filter(([, l]) => l.place === p).sort((a, b) => a[1].rank - b[1].rank).map(([k]) => k)]));
  const at = old ? order[old.place].indexOf(target) : -1;
  if (old) order[old.place].splice(at, 1);
  if (back !== undefined) {
    const front = order.front.map((k) => `${k} ${lines.get(k).what}`).join('; ');
    if (!order.front.includes(back)) throw new StateDbError('row-conflict', `${back} is not another line in front: ${front}`);
    order.front.splice(order.front.indexOf(back), 1);
    order.behind.unshift(back);
  }
  let index = order[to].length;
  if (rank !== undefined) index = Math.min(Number(rank) - 1, index);
  else if (old?.place === to) index = at;
  order[to].splice(index, 0, target);
  const next = new Map();
  for (const p of PLACES) order[p].forEach((k, i) => next.set(k, { ...lines.get(k), place: p, rank: i + 1 }));
  return next;
}

export function writeLine(db, { actor, role, id, back, data: input = {} }, { check } = {}) {
  if (typeof actor !== 'string' || !actor) throw new StateDbError('bad-call', 'a row write needs an actor');
  if (!['worker', 'chief', 'cron'].includes(role)) throw new StateDbError('bad-call', 'role must be worker, chief or cron');
  if (typeof check !== 'function') throw new StateDbError('bad-call', 'a row write needs its secret check');
  const who = { actor, actor_role: role, trust: role === 'cron' ? 'exec' : 'claim', source: 'row' };
  const put = (tx, data) => {
    const { why, reverses, rank, place, fields } = parseLineData(data, id);
    const lines = new Map(tx.all("SELECT * FROM rows WHERE type='line'").map((r) => [r.id, { ...JSON.parse(r.body), place: r.state, owner: r.owner, event_id: r.event_id }]));
    if (id !== undefined && !lines.has(id)) throw new StateDbError('row-conflict', `no line ${id}`);
    const write = tx.get('SELECT coalesce(max(id),0)+1 AS n FROM events').n;
    const target = id ?? `l-${write}`;
    const old = lines.get(target);
    const to = place ?? old.place;
    const next = placeLines(lines, target, to, rank, back);
    Object.assign(next.get(target), fields, fields.sentence === undefined || fields.sentence === old?.sentence ? {} : { sentence_at: ts });
    const changed = [...next].filter(([k, l]) => JSON.stringify(lineView(l)) !== JSON.stringify(lineView(lines.get(k))));
    if (!changed.length) return { id: target, place: to, rank: old.rank, existing: true };
    changed.sort(([a], [b]) => (a === target ? -1 : b === target ? 1 : 0));
    for (const [k, l] of changed) {
      const before = lines.get(k);
      const log = { write, why, ...(reverses ? { reverses } : {}), ...(before ? { before: lineView(before) } : {}) };
      const { place: state, ...rest } = lineView(l);
      const body = before ? { id: k, prev: before.event_id, state, data: rest, log } : { id: k, type: 'line', state, data: rest, log };
      const kind = before ? 'row.set' : 'row.open';
      const r = tx.append({ ...who, ts, kind, subject: k, body, source_key: rowKey(before ? body : { id: k, prev: 0, state: 'open' }) });
      if (r.duplicate) throw new StateDbError('row-conflict', `line ${k} already had this change`);
      if (k === changed[0][0]) scan(check, tx, r.id);
    }
    const mine = next.get(target);
    return { id: target, place: mine.place, rank: mine.rank, event_id: write };
  };
  let out, ts;
  transact(db, (tx) => {
    if (Number(tx.get("SELECT value FROM meta WHERE key='schema_version'").value) < 2) throw new StateDbError('rows-not-ready', 'rows need schema 2; send it as a message');
    ts = now();
    const source = tx.get("SELECT state FROM rows WHERE type='chieforder'");
    const file = tx.get("SELECT file FROM pragma_database_list WHERE name='main'").file;
    if (!source && file && fs.existsSync(path.join(path.dirname(file), 'chief-order.json'))) throw new StateDbError('row-conflict', 'unfinished cutover or missing order source');
    if (source && (source.state !== 'database' || role !== 'chief' || Array.isArray(input))) throw new StateDbError('row-conflict', 'the order is frozen, file-owned or chief-only');
    if (source && Object.values(input).some((v) => typeof v !== 'string' || !v || v.trim() !== v || /[\u0000-\u001f\u007f]/.test(v))) {
      throw new StateDbError('bad-body', 'use single-line fields without outer whitespace');
    }
    if (!Array.isArray(input)) { out = put(tx, input); return; }
    if (!input.length || id !== undefined || back !== undefined) throw new StateDbError('bad-call', 'import needs new lines');
    if (tx.get("SELECT 1 FROM rows WHERE type='line' LIMIT 1")) throw new StateDbError('row-conflict', 'there are lines already; import-lines runs once');
    out = input.map((data) => put(tx, data));
  }, { rows: true });
  return out;
}

export function writeHeading(db, { actor, role, data = {} }, { check } = {}) {
  if (typeof actor !== 'string' || !actor || clean(actor, 'actor', 'row') !== actor) throw new StateDbError('bad-call', 'invalid row actor');
  if (!['worker', 'chief', 'cron'].includes(role)) throw new StateDbError('bad-call', 'role must be worker, chief or cron');
  if (typeof check !== 'function') throw new StateDbError('bad-call', 'a row write needs its secret check');
  const unknown = Object.keys(data).filter((k) => !['text', 'why'].includes(k));
  if (unknown.length) throw new StateDbError('bad-call', `the heading has no ${unknown.join(', ')}`);
  const { text, why } = clean(data, 'data', 'row');
  if (!text?.trim() || !why?.trim()) throw new StateDbError('bad-call', 'the heading needs a text and why');
  const id = 'heading', who = { actor, actor_role: role, trust: role === 'cron' ? 'exec' : 'claim', source: 'row' };
  let out;
  transact(db, (tx) => {
    if (Number(tx.get("SELECT value FROM meta WHERE key='schema_version'").value) < 2) throw new StateDbError('rows-not-ready', 'rows need schema 2; send it as a message');
    const cur = tx.get('SELECT event_id, body FROM rows WHERE id=?', [id]);
    const before = cur && { text: JSON.parse(cur.body).text };
    if (before?.text === text) { out = { id, existing: true }; return; }
    const log = { write: tx.get('SELECT coalesce(max(id),0)+1 AS n FROM events').n, why, ...(before ? { before } : {}) };
    const body = { id, ...(cur ? { prev: cur.event_id, state: 'open' } : { type: 'heading' }), data: { text }, log };
    const r = tx.append({ ...who, kind: cur ? 'row.set' : 'row.open', subject: id, body, source_key: rowKey({ id, prev: cur?.event_id ?? 0, state: 'open' }) });
    if (r.duplicate) throw new StateDbError('row-conflict', 'the heading already had this change');
    scan(check, tx, r.id);
    out = { id, event_id: r.id };
  }, { rows: true });
  return out;
}

export function rowLog(db, { type = null, id = null } = {}) {
  const writes = new Map();
  for (const e of db.prepare("SELECT ts, actor, actor_role, body FROM events WHERE kind IN ('row.open','row.set') AND json_extract(body,'$.log') IS NOT NULL ORDER BY id").all()) {
    const b = JSON.parse(e.body);
    const { write, why, reverses, before = null } = b.log;
    if (!writes.has(write)) writes.set(write, { event_id: write, ts: e.ts, actor: e.actor, role: e.actor_role, why, ...(reverses ? { reverses } : {}), changes: [] });
    writes.get(write).changes.push({ id: b.id, before, after: { ...before, ...b.data, place: b.state } });
  }
  const kind = db.prepare('SELECT type FROM rows WHERE id=?');
  return [...writes.values()].filter((w) => (id === null || w.changes.some((c) => c.id === id)) && (type === null || w.changes.some((c) => kind.get(c.id)?.type === type)));
}

function leaseTx(db, fn, schemaDir = SCHEMA_DIR) {
  refuseMovedDatabase(db);
  db.exec('BEGIN IMMEDIATE');
  try {
    const state = readState(db);
    gateSchema(state, schemaDir);
    fn(state);
    refuseMovedDatabase(db);
    db.exec('COMMIT');
    refuseMovedDatabase(db);
  } catch (e) { rollback(db); throw wrap(e); }
}

export function acquireLease(db, run, { schemaDir } = {}) {
  if (typeof run !== 'string' || !run) throw new StateDbError('bad-call', 'acquireLease needs a run id');
  leaseTx(db, () => {
    db.prepare("INSERT INTO cache_meta(key,value) VALUES ('lease',?) ON CONFLICT(key) DO UPDATE SET value=excluded.value")
      .run(JSON.stringify({ run, pid: process.pid, host: os.hostname() }));
    db.prepare("INSERT INTO ingest_runs(run,started,kind) VALUES (?,?,'incremental') ON CONFLICT(run) DO UPDATE SET started=excluded.started").run(run, now());
  }, schemaDir);
}

export function releaseLease(db, run) {
  leaseTx(db, (state) => { if (state.lease?.run === run) db.exec("DELETE FROM cache_meta WHERE key='lease'"); });
}


export function canonical(row) {
  const body = typeof row.body === 'string' ? JSON.parse(row.body) : row.body;
  return JSON.stringify([row.id, row.ts, row.kind, row.subject, row.actor, row.actor_role, row.trust, row.source, row.source_key ?? null,
    row.writer_head ?? null, row.pid ?? null, row.host, sortKeys(body)]);
}

export function verifyChain(db) {
  let prev = GENESIS;
  for (const r of db.prepare('SELECT * FROM events ORDER BY id').iterate()) {
    let good = r.prev === prev;
    if (good) { try { good = r.hash === sha256(`${r.prev}\n${canonical(r)}`); } catch { good = false; } }
    if (!good) return { ok: false, firstBad: r.id };
    prev = r.hash;
  }
  return { ok: true, firstBad: null };
}

export function writerMinFor(version, dir = SCHEMA_DIR) {
  return String(Math.max(0, ...listMigrations(dir).filter((f) => f.n <= version).map((f) => f.min)) || 1);
}

export function replayRows(ddb, { version, writerMin, rows }, { dir = SCHEMA_DIR, reducers = defaultReducers } = {}) {
  if (ddb.prepare("SELECT count(*) c FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%'").get().c) throw new StateDbError('bad-call', 'replay needs an empty destination');
  let began = false;
  try {
    ddb.exec('BEGIN IMMEDIATE');
    began = true;
    for (const f of listMigrations(dir)) if (f.n <= version) ddb.exec(f.sql);
    const setMeta = ddb.prepare('INSERT INTO meta(key,value) VALUES (?,?) ON CONFLICT(key) DO UPDATE SET value=excluded.value');
    setMeta.run('schema_version', String(version));
    setMeta.run('writer_min_version', writerMin);
    replayEvents(ddb, rows, reducers);
    ddb.exec('COMMIT');
  } catch (e) { if (began) rollback(ddb); throw wrap(e); }
}

function replayEvents(db, rows, reducers) {
  const { rtx } = makeTx(db, reducers);
  const ins = db.prepare('INSERT INTO events(id,ts,kind,subject,actor,actor_role,trust,source,source_key,writer_head,pid,host,body,prev,hash) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)');
  for (const r of rows) {
    registerLazyKind(db, r.kind);
    ins.run(r.id, r.ts, r.kind, r.subject, r.actor, r.actor_role, r.trust, r.source, r.source_key, r.writer_head, r.pid, r.host, r.body, r.prev, r.hash);
    const reducer = reducers[r.kind];
    if (typeof reducer !== 'function') throw new StateDbError('unknown-kind', `no reducer for ${r.kind}`);
    reducer(rtx, { ...r, body: JSON.parse(r.body) });
  }
}

export function replayAfterBackup(db, rows) {
  const applied = [];
  db.exec('BEGIN IMMEDIATE');
  try {
    const has = db.prepare("SELECT 1 x FROM sqlite_master WHERE type='table' AND name=?");
    for (const t of CACHE_TABLES) if (has.get(t)) db.exec(`DELETE FROM ${t}`);
    let from = 0;
    for (const [at, r] of rows.entries()) {
      if (r.kind !== 'state.migrate') continue;
      const migration = listMigrations(SCHEMA_DIR).find(f => f.file === JSON.parse(r.body).file);
      replayEvents(db, rows.slice(from, at), defaultReducers);
      db.exec(migration.sql);
      db.prepare("UPDATE meta SET value=? WHERE key='schema_version'").run(String(migration.n));
      db.prepare("UPDATE meta SET value=? WHERE key='writer_min_version'").run(writerMinFor(migration.n));
      applied.push(migration.file);
      from = at;
    }
    replayEvents(db, rows.slice(from), defaultReducers);
    db.exec('COMMIT');
    return applied;
  } catch (e) { rollback(db); throw wrap(e); }
}

export function replay(src, dst, { dir = SCHEMA_DIR, reducers = defaultReducers } = {}) {
  const sdb = typeof src === 'string' ? openReader(src) : src;
  const ddb = typeof dst === 'string' ? openWriter(dst, { create: true }) : dst;
  const metaOf = (k) => sdb.prepare('SELECT value FROM meta WHERE key=?').get(k)?.value;
  const ownSnapshot = !sdb.isTransaction;
  if (ownSnapshot) sdb.exec('BEGIN');
  try {
    replayRows(ddb, { version: Number(metaOf('schema_version')), writerMin: metaOf('writer_min_version') ?? '1', rows: sdb.prepare('SELECT * FROM events ORDER BY id').iterate() }, { dir, reducers });
  } finally { if (ownSnapshot) rollback(sdb); }
}
