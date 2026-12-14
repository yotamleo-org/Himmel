import {
  closeSync, constants, copyFileSync, fsyncSync, mkdirSync, openSync, readFileSync, readSync,
  readdirSync, realpathSync, renameSync, unlinkSync, writeFileSync
} from 'node:fs';
import { dirname, isAbsolute, join, resolve } from 'node:path';
import { createHash, randomUUID } from 'node:crypto';
import { DatabaseSync } from 'node:sqlite';
import { acquireIngestLock, SCHEMA_CATALOG, schemaVersion, supportsSchema } from './db.mjs';
import { checkPath, t3IngestInProgress, telemetryPath } from './read.mjs';

const JOURNAL = 'restore-journal.json';
const BACKUP_NAME = /^himmel-telemetry-(\d{4}-\d{2}-\d{2})(?:-(\d{12})-[a-f0-9-]{36})?\.db$/;
const UUID = /^[a-f0-9-]{36}$/;
const SHA = /^[a-f0-9]{64}$/;
const PROVENANCE_SCHEMA = 'CREATE TABLE IF NOT EXISTS telemetry_restore_provenance (restored_at TEXT NOT NULL, backup_sha256 TEXT NOT NULL)';
const tables = db => db.prepare("SELECT name FROM sqlite_master WHERE type='table' ORDER BY name").all().map(r => r.name);
const quote = name => '"' + name.replaceAll('"', '""') + '"';

function sync(path) {
  const fd = openSync(path, constants.O_RDONLY | constants.O_NOFOLLOW);
  try { fsyncSync(fd); } finally { closeSync(fd); }
}
function remove(path) {
  try { unlinkSync(path); } catch (error) { if (error.code !== 'ENOENT') throw error; }
}
function ensureFile(path) {
  closeSync(openSync(path, constants.O_CREAT | constants.O_EXCL | constants.O_WRONLY, 0o600));
}
function hashFile(path) {
  const fd = openSync(path, constants.O_RDONLY | constants.O_NOFOLLOW);
  try {
    const hash = createHash('sha256'), buffer = Buffer.alloc(1024 * 1024);
    for (let n; (n = readSync(fd, buffer, 0, buffer.length, null)) > 0;) hash.update(buffer.subarray(0, n));
    return hash.digest('hex');
  } finally { closeSync(fd); }
}

function digest(db, table) {
  const columns = db.prepare(`PRAGMA table_info(${quote(table)})`).all();
  const order = columns.map(c => quote(c.name) + ' COLLATE BINARY').join(',');
  const query = db.prepare(`SELECT * FROM ${quote(table)} ORDER BY ${order}`);
  query.setReadBigInts(true);
  const hash = createHash('sha256');
  for (const row of query.iterate()) {
    hash.update(JSON.stringify(row, (_, v) => typeof v === 'bigint' ? { integer: String(v) } : v) + '\n');
  }
  return hash.digest('hex');
}

function validate(db) {
  const version = schemaVersion(db);
  const integrity = db.prepare('PRAGMA integrity_check').all();
  if (integrity.length !== 1 || integrity[0].integrity_check !== 'ok' ||
      !supportsSchema(version)) throw new Error('invalid telemetry backup integrity or version');
  const schema = new DatabaseSync(':memory:');
  try {
    for (const { up } of SCHEMA_CATALOG.slice(0, version)) schema.exec(up);
    const definitions = connection => connection.prepare(
      "SELECT type,name,tbl_name,sql FROM sqlite_master WHERE type IN ('table','index','trigger','view') ORDER BY type,name"
    ).all();
    const actual = new Map(definitions(db).map(row => [row.name, row]));
    if (actual.has('telemetry_restore_provenance')) schema.exec(PROVENANCE_SCHEMA);
    for (const expected of definitions(schema)) {
      if (JSON.stringify(actual.get(expected.name)) !== JSON.stringify(expected)) throw new Error(`invalid telemetry schema object: ${expected.name}`);
      actual.delete(expected.name);
    }
    if (actual.size) throw new Error('unexpected telemetry schema object: ' + actual.keys().next().value);
  } finally { schema.close(); }
}
function verifiedDigests(path) {
  if (!checkPath(path, false, 0o600)) throw new Error('missing telemetry backup');
  for (const suffix of ['-wal', '-shm', '-journal']) {
    if (checkPath(path + suffix, false, 0o600)) throw new Error('unexpected backup sidecar');
  }
  const db = new DatabaseSync(path, { readOnly: true });
  try {
    validate(db);
    return Object.fromEntries(tables(db).map(table => [table, digest(db, table)]));
  } finally { db.close(); }
}
function publishBackup(env, dir, date, temp) {
  const names = readdirSync(dir).filter(name => BACKUP_NAME.test(name));
  const generation = Math.max(0, ...names.map(name => Number(BACKUP_NAME.exec(name)[2] || 0))) + 1;
  const target = join(dir, `himmel-telemetry-${date}-${String(generation).padStart(12, '0')}-${randomUUID()}.db`);
  const db = new DatabaseSync(telemetryPath(env), { readOnly: true });
  try {
    validate(db);
    ensureFile(temp);
    db.prepare('VACUUM INTO ?').run(temp);
    const copied = verifiedDigests(temp);
    const original = Object.fromEntries(tables(db).map(table => [table, digest(db, table)]));
    if (JSON.stringify(copied) !== JSON.stringify(original)) throw new Error('telemetry backup content mismatch');
  } finally { db.close(); }
  sync(temp);
  if (checkPath(target, false, 0o600)) throw new Error('backup generation collision');
  renameSync(temp, target);
  sync(dir);
  return target;
}
function prune(dir) {
  const verified = [];
  const warnings = [];
  const order = name => Number(BACKUP_NAME.exec(name)[2] || 0);
  const names = readdirSync(dir).filter(name => BACKUP_NAME.test(name));
  names.sort((a, b) => order(b) - order(a) || b.localeCompare(a));
  for (const name of names) {
    const path = join(dir, name);
    try { verifiedDigests(path); verified.push(path); }
    catch (error) { warnings.push(`${name}: ${error.message}`); }
  }
  for (const path of verified.slice(7)) {
    try { unlinkSync(path); } catch (error) { warnings.push(error.message); }
  }
  sync(dir);
  return { retained: verified.slice(0, 7), warnings };
}
function backupUnderLock(env, now) {
  let temp;
  try {
    const file = telemetryPath(env), root = dirname(file);
    if (!checkPath(file, false, 0o600)) throw new Error('missing telemetry database');
    const date = new Date(now).toISOString().slice(0, 10);
    const dir = join(root, 'backup');
    if (!checkPath(dir, true, 0o700)) { mkdirSync(dir, { mode: 0o700 }); sync(root); }
    temp = join(dir, `.${randomUUID()}.db`);
    const backupPath = publishBackup(env, dir, date, temp);
    return { backupPath, ...prune(dir) };
  } finally {
    if (temp) remove(temp);
  }
}

export function runDailyTelemetryBackup(env = process.env, { now = new Date() } = {}) {
  const lock = acquireIngestLock(env);
  try { return backupUnderLock(env, now); } finally { lock.release(); }
}

export function downgradeTelemetry(env, { to, maintenance, now = new Date() }) {
  requireMaintenance(maintenance);
  if (!Number.isInteger(to) || !supportsSchema(to, 2)) throw new Error('unsupported telemetry downgrade target');
  const lock = acquireIngestLock(env);
  let db;
  try {
    const file = telemetryPath(env);
    if (!checkPath(file, false, 0o600)) throw new Error('missing telemetry database');
    db = new DatabaseSync(file);
    const from = schemaVersion(db);
    if (!supportsSchema(from, to)) throw new Error('unsupported telemetry downgrade');
    if (from === to) return { from, to };
    if (supportsSchema(from, 3) && t3IngestInProgress(db)) throw new Error('complete T3 ingest recovery before downgrade');
    const { backupPath } = backupUnderLock(env, now);
    db.exec('PRAGMA synchronous=FULL; BEGIN IMMEDIATE');
    try {
      for (let version = from; version > to; version--) db.exec(SCHEMA_CATALOG[version - 1].down);
      if (schemaVersion(db) !== to) throw new Error('unexpected telemetry downgrade version');
      validate(db);
      db.exec('COMMIT');
    } catch (error) { db.exec('ROLLBACK'); throw error; }
    return { from, to, backupPath };
  } finally { try { db?.close(); } finally { lock.release(); } }
}

function copyPrivate(from, to) {
  ensureFile(to);
  copyFileSync(from, to);
  if (!checkPath(to, false, 0o600)) throw new Error('missing staged database');
  sync(to);
}
function restorePaths(dir, id) {
  return {
    stage: join(dir, `restore-${id}.stage.db`),
    preimagePath: join(dir, `restore-${id}.preimage.db`),
    receipt: join(dir, `restore-${id}.json`)
  };
}
function checkpoint(file) {
  const db = new DatabaseSync(file);
  try {
    db.exec('PRAGMA busy_timeout=3000');
    const result = db.prepare('PRAGMA wal_checkpoint(TRUNCATE)').get();
    if (result.busy !== 0) throw new Error('telemetry readers/writers must be stopped for restore');
    if (db.prepare('PRAGMA journal_mode=DELETE').get().journal_mode !== 'delete') throw new Error('cannot close telemetry WAL');
  } finally { db.close(); }
  for (const suffix of ['-wal', '-shm', '-journal']) {
    if (checkPath(file + suffix, false, 0o600)) throw new Error('telemetry sidecars remain; stop all readers and writers');
  }
}
function prepareStage(stage, restoredAt, backupHash) {
  const db = new DatabaseSync(stage);
  try {
    db.exec('PRAGMA journal_mode=DELETE; PRAGMA synchronous=FULL; BEGIN IMMEDIATE');
    db.prepare('UPDATE t3_archived_threads SET superseded_at=? WHERE superseded_at IS NULL').run(restoredAt);
    for (const { restore } of SCHEMA_CATALOG.slice(0, schemaVersion(db))) db.exec(restore);
    db.exec(PROVENANCE_SCHEMA);
    db.prepare('INSERT INTO telemetry_restore_provenance VALUES (?,?)').run(restoredAt, backupHash);
    db.exec('COMMIT');
  } finally { db.close(); }
  verifiedDigests(stage);
  sync(stage);
}
function readJournal(dir) {
  const path = join(dir, JOURNAL);
  if (!checkPath(path, false, 0o600)) throw new Error('no pending restore journal');
  const record = JSON.parse(readFileSync(path, 'utf8'));
  if (!UUID.test(record.id) || !SHA.test(record.stage_sha256) || !SHA.test(record.backup_sha256) ||
      !(record.preimage_sha256 === null || SHA.test(record.preimage_sha256)) ||
      !Number.isFinite(Date.parse(record.restored_at))) throw new Error('invalid restore journal');
  return record;
}
function completeRestore(file, record) {
  const dir = dirname(file), { stage, preimagePath, receipt } = restorePaths(dir, record.id);
  const currentHash = checkPath(file, false, 0o600) ? hashFile(file) : null;
  if (record.preimage_sha256 !== null &&
      (!checkPath(preimagePath, false, 0o600) || hashFile(preimagePath) !== record.preimage_sha256)) throw new Error('restore preimage proof mismatch');
  for (const suffix of ['-wal', '-shm', '-journal']) {
    if (checkPath(file + suffix, false, 0o600)) throw new Error('restore target has sidecars; stop all readers and writers');
  }
  if (checkPath(stage, false, 0o600)) {
    if (currentHash !== record.preimage_sha256 || hashFile(stage) !== record.stage_sha256) throw new Error('restore stage or target proof mismatch');
    verifiedDigests(stage);
    renameSync(stage, file);
    sync(dir);
  } else if (currentHash !== record.stage_sha256) throw new Error('restore replacement proof mismatch');
  verifiedDigests(file);
  sync(file);
  sync(dir);
  renameSync(join(dir, JOURNAL), receipt);
  sync(dir);
  return {
    restored_at: record.restored_at, backup_sha256: record.backup_sha256,
    preimagePath: record.preimage_sha256 === null ? null : preimagePath,
    receipt, coverage: 'reconciliation-required'
  };
}
function requireMaintenance(maintenance) {
  if (maintenance !== true) throw new Error('explicit maintenance required; stop all telemetry readers and writers first');
}
export function restoreTelemetryBackup(env = process.env, { backupPath, maintenance, now = new Date() } = {}) {
  requireMaintenance(maintenance);
  const lock = acquireIngestLock(env);
  let stage, preimagePath, pending = false, journalTemp;
  try {
    const file = telemetryPath(env), dir = dirname(file);
    if (typeof backupPath !== 'string' || !isAbsolute(backupPath) || realpathSync(backupPath) !== resolve(backupPath) ||
        resolve(backupPath) === file) throw new Error('backup must be a separate canonical absolute file');
    verifiedDigests(backupPath);
    const backupHash = hashFile(backupPath);
    const id = randomUUID(), paths = restorePaths(dir, id);
    ({ stage, preimagePath } = paths);
    copyPrivate(backupPath, stage);
    if (hashFile(stage) !== backupHash) throw new Error('backup changed during staging');
    prepareStage(stage, new Date(now).toISOString(), backupHash);
    let preimageHash = null;
    if (checkPath(file, false, 0o600)) {
      checkpoint(file);
      sync(file);
      copyPrivate(file, preimagePath);
      preimageHash = hashFile(preimagePath);
    }
    const record = { id, restored_at: new Date(now).toISOString(), backup_sha256: backupHash,
      stage_sha256: hashFile(stage), preimage_sha256: preimageHash };
    journalTemp = join(dir, `.${id}.journal`);
    writeFileSync(journalTemp, JSON.stringify(record) + '\n', { flag: 'wx', mode: 0o600 });
    sync(journalTemp);
    sync(dir);
    renameSync(journalTemp, join(dir, JOURNAL));
    pending = true;
    sync(dir);
    return completeRestore(file, record);
  } finally {
    try {
      if (!pending) {
        if (stage) remove(stage);
        if (preimagePath) remove(preimagePath);
        if (journalTemp) remove(journalTemp);
      }
    } finally { lock.release(); }
  }
}
export function recoverTelemetryRestore(env = process.env, { maintenance } = {}) {
  requireMaintenance(maintenance);
  const lock = acquireIngestLock(env, { allowPendingRestore: true });
  try {
    const file = telemetryPath(env);
    return completeRestore(file, readJournal(dirname(file)));
  } finally { lock.release(); }
}
