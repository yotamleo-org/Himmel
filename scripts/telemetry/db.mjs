import { closeSync, constants, fsyncSync, linkSync, lstatSync, mkdirSync, openSync, readFileSync, readdirSync, unlinkSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { createHash, randomUUID } from 'node:crypto';
import { spawnSync } from 'node:child_process';
import { DatabaseSync } from 'node:sqlite';
import { findBin } from '../where-are-we/lib/runtime.mjs';
import { checkPath, telemetryPath } from './read.mjs';

function ensureDir(env) {
  const file = telemetryPath(env);
  mkdirSync(dirname(file), { recursive: true, mode: 0o700 });
  return telemetryPath(env);
}

export function loadSchemaCatalog(directory = new URL('./schema/', import.meta.url)) {
  const versions = new Map();
  for (const file of readdirSync(directory)) {
    const match = /^(\d{3})-([\w-]+)(?:\.(down|restore))?\.sql$/.exec(file);
    if (!match) continue;
    const version = Number(match[1]), name = match[2], kind = match[3] ?? 'up';
    const entry = versions.get(version) ?? { name };
    if (entry.name !== name || entry[kind]) throw new Error(`duplicate telemetry schema ${version} ${kind}`);
    const url = directory instanceof URL ? new URL(file, directory) : join(directory, file);
    entry[kind] = readFileSync(url, 'utf8');
    versions.set(version, entry);
  }
  if (!versions.size) throw new Error('empty telemetry schema catalog');
  return Array.from({ length: versions.size }, (_, i) => {
    const version = i + 1, entry = versions.get(version);
    if (!entry?.up || !entry.restore || (version >= 3 && !entry.down)) {
      throw new Error(`incomplete telemetry schema catalog at ${version}`);
    }
    return entry;
  });
}

export const SCHEMA_CATALOG = loadSchemaCatalog();
export const SUPPORTED_MAX = SCHEMA_CATALOG.length;
export const schemaVersion = db => db.prepare('PRAGMA user_version').get().user_version;
export const supportsSchema = (version, required = 1) => version >= required && version <= SUPPORTED_MAX;

/** Open a writer with at least the requested schema and migrate to the catalog head. */
export function openTelemetryWriter(env = process.env, { schema = 1 } = {}) {
  if (!supportsSchema(schema) || !Number.isInteger(schema)) throw new Error('unsupported telemetry schema');
  const file = ensureDir(env);
  closeSync(openSync(file, constants.O_CREAT | constants.O_RDWR | constants.O_NOFOLLOW, 0o600));
  checkPath(file, false, 0o600);
  const db = new DatabaseSync(file);
  try {
    db.exec('PRAGMA busy_timeout=3000');
    const initialVersion = schemaVersion(db);
    if (!supportsSchema(initialVersion, 0)) throw new Error('unsupported telemetry schema');
    db.exec('PRAGMA journal_mode=WAL; PRAGMA synchronous=FULL');
    if (initialVersion < SUPPORTED_MAX) {
      db.exec('BEGIN IMMEDIATE');
      try {
        const version = schemaVersion(db);
        if (!supportsSchema(version, 0)) throw new Error('unsupported telemetry schema');
        for (const { up } of SCHEMA_CATALOG.slice(version)) db.exec(up);
        db.exec('COMMIT');
      } catch (error) { db.exec('ROLLBACK'); throw error; }
    }
    return db;
  } catch (error) { db.close(); throw error; }
}

/** Acquire the kernel flock until release; no PID-file or stale unlink. */
export function acquireIngestLock(env = process.env, { allowPendingRestore = false } = {}) {
  const file = join(dirname(ensureDir(env)), 'ingest.lock');
  const flock = findBin(['flock']), perl = findBin(['perl']), python = findBin(['python3']);
  const invocation = flock ? [flock, ['-n', '-E', '75', '3']]
    : perl ? [perl, ['-MFcntl=:flock', '-e', 'open(my $f,"<&=",3) or exit 2; flock($f,LOCK_EX|LOCK_NB) or exit(($!{EWOULDBLOCK}||$!{EAGAIN})?75:2)']]
    : python ? [python, ['-I', '-c', 'import fcntl, sys\ntry: fcntl.flock(3,fcntl.LOCK_EX|fcntl.LOCK_NB)\nexcept BlockingIOError: sys.exit(75)']]
    : null;
  if (!invocation) throw new Error('telemetry lock unavailable');
  const fd = openSync(file, constants.O_CREAT | constants.O_RDWR | constants.O_NOFOLLOW, 0o600);
  const result = spawnSync(invocation[0], invocation[1], { stdio: ['ignore', 'pipe', 'pipe', fd], timeout: 1000 });
  if (result.status !== 0) {
    closeSync(fd);
    throw new Error(result.status === 75 ? 'telemetry ingester already running' : 'telemetry lock unavailable');
  }
  if (allowPendingRestore !== true) {
    try {
      lstatSync(join(dirname(file), 'restore-journal.json'));
      throw new Error('pending restore; run recover-restore under maintenance');
    } catch (error) {
      if (error.code !== 'ENOENT') { closeSync(fd); throw error; }
    }
  }
  return { release: () => closeSync(fd) };
}

function tableDigest(db, table) {
  const quoted = '"' + table.replaceAll('"', '""') + '"';
  const columns = db.prepare(`PRAGMA table_info(${quoted})`).all();
  const keys = columns.filter(c => c.pk).sort((a, b) => a.pk - b.pk);
  const order = (keys.length ? keys : columns).map(c => '"' + c.name.replaceAll('"', '""') + '"').join(',');
  const hash = createHash('sha256');
  for (const row of db.prepare(`SELECT * FROM ${quoted} ORDER BY ${order}`).iterate()) hash.update(JSON.stringify(row) + '\n');
  return hash.digest('hex');
}

export function backupTelemetryHistory(env = process.env) {
  const lock = acquireIngestLock(env);
  let db, temp;
  try {
    const dir = join(dirname(telemetryPath(env)), 'backup');
    if (!checkPath(dir, true, 0o700)) mkdirSync(dir, { mode: 0o700 });
    const target = join(dir, `himmel-telemetry-${new Date().toISOString().slice(0, 10)}.db`);
    temp = join(dir, `.${randomUUID()}.db`);
    db = openTelemetryWriter(env);
    closeSync(openSync(temp, constants.O_CREAT | constants.O_EXCL | constants.O_WRONLY, 0o600));
    db.prepare('VACUUM INTO ?').run(temp);
    const copy = new DatabaseSync(temp, { readOnly: true });
    try {
      if (copy.prepare('PRAGMA integrity_check').get().integrity_check !== 'ok') throw new Error('telemetry backup corrupt');
      for (const { name } of db.prepare("SELECT name FROM sqlite_master WHERE type='table'").all()) {
        if (tableDigest(copy, name) !== tableDigest(db, name)) throw new Error('telemetry backup incomplete');
      }
    } finally { copy.close(); }
    const fd = openSync(temp, constants.O_RDONLY);
    try { fsyncSync(fd); } finally { closeSync(fd); }
    linkSync(temp, target);
    const parent = openSync(dir, constants.O_RDONLY);
    try { fsyncSync(parent); } finally { closeSync(parent); }
    return target;
  } finally {
    try { if (temp) { try { unlinkSync(temp); } catch (e) { if (e.code !== 'ENOENT') throw e; } } }
    finally { db?.close(); lock.release(); }
  }
}
