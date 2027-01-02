// scripts/lib/sqlite-store.mjs: the shared opener and migration runner of the three Himmel SQLite databases
// (spec himmel-3db-sqlite-storage D1, amendment 1). Foundation only: no live caller opens a database through it yet.
// Each database reads its canonical directories only; no runner reads scripts/storage/schema-staged/.
import { closeSync, lstatSync, openSync, readdirSync, readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { DatabaseSync } from 'node:sqlite';
import { migrate as migrateState } from '../state/db.mjs';

const SCRIPTS = fileURLToPath(new URL('..', import.meta.url));

export const SCHEMAS = {
  state: { dirs: ['state/schema'], busyMs: 10000, autoVacuum: null, writerMinKey: true },
  review: { dirs: ['storage/schema/review'], busyMs: 5000, autoVacuum: 'INCREMENTAL', writerMinKey: false },
  telemetry: { dirs: ['storage/schema/telemetry'], busyMs: 3000, autoVacuum: 'INCREMENTAL', writerMinKey: false },
};

export class StoreError extends Error {
  constructor(code, message) {
    super(`${code}: ${message}`);
    this.code = code;
  }
}

function schemaOf(name) {
  const schema = SCHEMAS[name];
  if (!schema) throw new StoreError('unknown-schema', String(name));
  return schema;
}

/** The forward migration files of a schema, ordered by number; .down and .restore files are not migrations. */
export function migrations(name, dirs = schemaOf(name).dirs) {
  const seen = new Map();
  for (const dir of dirs) {
    for (const file of readdirSync(resolve(SCRIPTS, dir))) {
      const m = file.match(/^(\d{3})-[^.]+\.sql$/);
      if (!m) continue;
      const n = Number(m[1]);
      if (seen.has(n)) throw new StoreError('duplicate-migration', `${name} ${n}: ${seen.get(n).file} and ${file}`);
      const sql = readFileSync(resolve(SCRIPTS, dir, file), 'utf8');
      const head = sql.split('\n', 10).join('\n');
      const floor = (key) => {
        const hit = head.match(new RegExp(`^--\\s*${key}:\\s*(\\d+)`, 'm'));
        return hit ? Number(hit[1]) : null;
      };
      seen.set(n, { n, file, sql, minReader: floor('min_reader'), minWriter: floor('min_writer') });
    }
  }
  const files = [...seen.values()].sort((a, b) => a.n - b.n);
  for (let n = 1; n < (files.at(-1)?.n ?? 0); n++) {
    if (!seen.has(n)) throw new StoreError('migration-gap', `${name} has no migration ${n}`);
  }
  return files;
}

/** The schema version this code is built for: its newest migration. */
export const headVersion = (name, dirs) => migrations(name, dirs).at(-1).n;

const hasMeta = (db) => Boolean(db.prepare("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'meta'").get());
const metaValue = (db, key) => db.prepare('SELECT value FROM meta WHERE key = ?').get(key)?.value;
const setMeta = (db, key, value) => db.prepare(
  'INSERT INTO meta(key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value').run(key, String(value));

/** The applied version: user_version, or a base state file's meta schema_version when that is higher. */
export function appliedVersion(db) {
  const user = db.prepare('PRAGMA user_version').get().user_version;
  const meta = hasMeta(db) ? Number(metaValue(db, 'schema_version') ?? 0) : 0;
  return Math.max(user, meta);
}

/** Refuse a run that would write writer_min_version below the file's value, before anything is applied. */
function refuseLowering(db, name, pending) {
  if (!schemaOf(name).writerMinKey || !hasMeta(db)) return;
  let floor = Number(metaValue(db, 'writer_min_version') ?? 0);
  for (const f of pending) {
    if (f.minWriter === null) continue;
    if (f.minWriter < floor) {
      throw new StoreError('FLOOR-WOULD-LOWER', `${name} ${f.file} declares ${f.minWriter}, the file is at ${floor}`);
    }
    floor = f.minWriter;
  }
}

/** Apply every pending migration in one BEGIN IMMEDIATE; floors are raised to a file's declared values, never lowered. */
export function migrate(db, name, dirs) {
  const applied = [];
  db.exec('BEGIN IMMEDIATE');
  try {
    const current = appliedVersion(db);
    const pending = migrations(name, dirs).filter((f) => f.n > current);
    refuseLowering(db, name, pending);
    for (const f of pending) {
      db.exec(f.sql);
      db.exec(`PRAGMA user_version = ${f.n}`);
      if (hasMeta(db)) {
        setMeta(db, 'schema_version', f.n);
        for (const [key, value] of [['min_reader', f.minReader], ['min_writer', f.minWriter]]) {
          if (value !== null) setMeta(db, key, Math.max(value, Number(metaValue(db, key) ?? 0)));
        }
        const minWriter = metaValue(db, 'min_writer');
        if (schemaOf(name).writerMinKey && minWriter !== undefined) {
          setMeta(db, 'writer_min_version', Math.max(Number(minWriter), Number(metaValue(db, 'writer_min_version') ?? 0)));
        }
      }
      applied.push(f.file);
    }
    db.exec('COMMIT');
  } catch (error) {
    try { if (db.isTransaction !== false) db.exec('ROLLBACK'); } catch { }
    throw error;
  }
  return applied;
}

function checkFloors(db, name, mode, dirs) {
  const head = headVersion(name, dirs);
  if (!hasMeta(db)) throw new StoreError('unavailable', `${name} has no meta table`);
  const key = mode === 'read' ? 'min_reader' : 'min_writer';
  let floor = metaValue(db, key);
  if (floor === undefined && mode !== 'create') throw new StoreError('unavailable', `${name} meta has no ${key}`);
  floor = Number(floor ?? 0);
  if (mode !== 'read' && schemaOf(name).writerMinKey) floor = Math.max(floor, Number(metaValue(db, 'writer_min_version') ?? 0));
  if (floor > head) throw new StoreError('schema-too-new', `${name} floor ${floor} is above ${head}`);
  const current = appliedVersion(db);
  if (mode === 'write' && current < head) {
    refuseLowering(db, name, migrations(name, dirs).filter((f) => f.n > current));
    throw new StoreError('unmigrated', `${name} is at ${current}, code at ${head}`);
  }
}

/** True when path is absent; a symlink, a non-file, another owner's file or one others can write is refused. */
function checkFile(path) {
  const st = lstatSync(path, { throwIfNoEntry: false });
  if (!st) return true;
  if (!st.isFile() || (process.getuid && st.uid !== process.getuid()) || (st.mode & 0o022)) {
    throw new StoreError('unsafe-file', path);
  }
  return false;
}

function createFile(path) {
  try {
    closeSync(openSync(path, 'wx', 0o600));
  } catch (error) {
    if (error.code !== 'EEXIST') throw error;
    checkFile(path);
  }
}

function setWal(db) {
  for (let attempt = 0; ; attempt++) {
    try {
      db.exec('PRAGMA journal_mode = WAL');
      return;
    } catch (error) {
      if (attempt >= 50 || !/locked|busy/i.test(error.message)) throw error;
      Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 20);
    }
  }
}

function openReadOnlyApple(path, busyMs) {
  const first = new DatabaseSync(path);
  try {
    first.exec(`PRAGMA busy_timeout = ${busyMs}`);
    hasMeta(first);
    const db = new DatabaseSync(path, { readOnly: true });
    try {
      hasMeta(db);
      return db;
    } catch (error) {
      db.close();
      throw error;
    }
  } finally {
    first.close();
  }
}

/**
 * Open one database. mode: 'create' (create and migrate), 'write' or 'read' (read-only, query_only).
 * dirs overrides the canonical schema directories (relative to scripts/); no live caller passes it.
 */
export function openStore(path, { schema: name, mode = 'read', dirs } = {}) {
  const schema = schemaOf(name);
  if (!['create', 'write', 'read'].includes(mode)) throw new StoreError('bad-mode', String(mode));
  const fresh = checkFile(path);
  for (const side of [`${path}-wal`, `${path}-shm`]) checkFile(side);
  if (fresh && mode !== 'create') throw new StoreError('unavailable', `${path} does not exist`);
  if (fresh) createFile(path);
  const db = mode === 'read' && process.platform === 'darwin' && process.versions.bun
    ? openReadOnlyApple(path, schema.busyMs)
    : new DatabaseSync(path, { readOnly: mode === 'read' });
  try {
    db.exec(`PRAGMA busy_timeout = ${schema.busyMs}`);
    db.exec('PRAGMA foreign_keys = ON');
    if (mode === 'create') {
      const current = appliedVersion(db);
      if (current > 0 && current < headVersion(name, dirs)) {
        throw new StoreError('unmigrated', `${path} is a live ${name} database at ${current}; create will not upgrade it, db.mjs or migrate-all.sh migrates it`);
      }
    }
    if (mode === 'read') {
      db.exec('PRAGMA query_only = 1');
    } else {
      // auto_vacuum only takes on an empty database, or through VACUUM once a header page exists (https://sqlite.org/pragma.html#pragma_auto_vacuum).
      const empty = mode === 'create' && schema.autoVacuum && !db.prepare('SELECT 1 FROM sqlite_master').get();
      if (empty) db.exec(`PRAGMA auto_vacuum = ${schema.autoVacuum}; VACUUM`);
      setWal(db);
      db.exec('PRAGMA synchronous = FULL');
      db.exec('PRAGMA recursive_triggers = ON');
    }
    if (mode === 'create') {
      if (name === 'state' && appliedVersion(db) === 0) migrateState(db);
      migrate(db, name, dirs);
    }
    checkFloors(db, name, mode, dirs);
    return db;
  } catch (error) {
    db.close();
    throw error;
  }
}

/** integrity_check rows and foreign_key_check violations of an open database. */
export function verifyStore(db) {
  const integrity = db.prepare('PRAGMA integrity_check').all().map((r) => r.integrity_check);
  const foreignKeyViolations = db.prepare('PRAGMA foreign_key_check').all();
  return { integrity, foreignKeyViolations, ok: integrity.length === 1 && integrity[0] === 'ok' && foreignKeyViolations.length === 0 };
}
