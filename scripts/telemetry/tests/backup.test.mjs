// Promise: Verified daily copies survive failed backups and interrupted maintenance restores.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { syncBuiltinESMExports } from 'node:module';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { DatabaseSync } from 'node:sqlite';
import { acquireIngestLock, backupTelemetryHistory, openTelemetryWriter } from '../db.mjs';
import { ingestT3 } from '../ingest-t3.mjs';

const cli = fileURLToPath(new URL('../telemetry-cli.mjs', import.meta.url));
const schedule = fileURLToPath(new URL('../install-schedule.sh', import.meta.url));
const tables = ['ingest_cursors', 't3_thread_attrs', 't3_turn_item_facts', 't3_provider_turn_facts',
  't3_thread_tool_rollups', 't3_archived_threads', 't3_open_turn_items'];
function fixture(t) {
  const root = fs.realpathSync(fs.mkdtempSync(join(tmpdir(), 'telemetry-backup-')));
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  const dir = join(root, 'telemetry');
  const env = { ...process.env, HOME: join(root, 'home'), T3CODE_HOME: join(root, 't3'), HIMMEL_TMP_ROOT: root, HIMMEL_TELEMETRY_DB_DIR: dir };
  fs.mkdirSync(env.HOME);
  const db = openTelemetryWriter(env);
  db.exec(`
    INSERT INTO ingest_cursors VALUES('t3','identity',42,'anchor','2026-12-01','2026-12-01','2026-12-01');
    INSERT INTO t3_thread_attrs VALUES('thread','proj','2026-12-01','2026-12-01',NULL,0,1,1,'d','c','r','codex','model');
    INSERT INTO t3_turn_item_facts VALUES('item','thread','run','command_execution','shell','completed',NULL,NULL,'2026-12-01',1,'d',1,1,'session',NULL,0,'group');
    INSERT INTO t3_provider_turn_facts VALUES('turn','thread','completed','d',1,'model',10,20,0,0,'ok',NULL,NULL);
    INSERT INTO t3_thread_tool_rollups VALUES('thread','session','2026-12-01','shell','completed',NULL,0,1,1,'codex','model','group');
    INSERT INTO t3_archived_threads VALUES('thread','2026-12-01',1,'items',1,'2026-12-01',42,'identity','snapshot',NULL);
  `);
  db.close();
  return { root, dir, env, file: join(dir, 'himmel-telemetry.db'), backupDir: join(dir, 'backup') };
}
function snapshot(file) {
  const db = new DatabaseSync(file, { readOnly: true });
  try {
    assert.equal(db.prepare('PRAGMA integrity_check').get().integrity_check, 'ok');
    assert.equal(db.prepare('PRAGMA user_version').get().user_version, 1);
    return Object.fromEntries(tables.map(table => [table, db.prepare(`SELECT * FROM ${table}`).all()]));
  } finally { db.close(); }
}
function command(env, ...args) {
  return spawnSync(process.execPath, [cli, ...args], { env, encoding: 'utf8' });
}
function success(env, ...args) {
  const result = command(env, ...args);
  assert.equal(result.status, 0, result.stderr);
  return JSON.parse(result.stdout);
}
test('eight UTC dates, same-day rerun, exact table parity, and failed backup retains prior copies', async t => {
  const { env, file, backupDir } = fixture(t);
  const expected = snapshot(file);
  for (let day = 1; day <= 8; day++) {
    const { backupPath } = success(env, 'backup', '--now', `2026-12-0${day}T12:00:00Z`);
    assert.deepEqual(snapshot(backupPath), expected);
    assert.equal(fs.statSync(backupPath).mode & 0o777, 0o600);
  }
  const names = () => fs.readdirSync(backupDir).sort();
  assert.equal(names().length, 7);
  assert.match(names()[0], /2026-12-02/);
  const old = new Set(names());
  const { backupPath } = success(env, 'backup', '--now', '2026-12-08T13:00:00Z');
  assert.equal(names().length, 7);
  assert.ok(!old.has(backupPath.split('/').at(-1)));
  const backdated = success(env, 'backup', '--now', '2026-11-01T00:00:00Z').backupPath;
  assert.ok(fs.existsSync(backdated), 'newly published generation survives a clock rollback');
  assert.equal(names().length, 7);
  const before = names().map(name => [name, fs.readFileSync(join(backupDir, name))]);
  const { runDailyTelemetryBackup } = await import('../backup.mjs');
  const mock = t.mock.method(fs, 'renameSync', () => { throw Object.assign(new Error('disk full'), { code: 'ENOSPC' }); });
  syncBuiltinESMExports();
  try { assert.throws(() => runDailyTelemetryBackup(env), /disk full/); }
  finally { mock.mock.restore(); syncBuiltinESMExports(); }
  assert.deepEqual(names().map(name => [name, fs.readFileSync(join(backupDir, name))]), before);
  const db = openTelemetryWriter(env);
  db.exec('DROP TABLE t3_provider_turn_facts');
  db.close();
  assert.notEqual(command(env, 'backup').status, 0);
  assert.deepEqual(names().map(name => [name, fs.readFileSync(join(backupDir, name))]), before);
});
test('backup refuses a competing kernel lock', t => {
  const { env, backupDir } = fixture(t);
  const lock = acquireIngestLock(env);
  try {
    const result = command(env, 'backup');
    assert.notEqual(result.status, 0);
    assert.match(result.stderr, /already running/);
    assert.equal(fs.existsSync(backupDir), false);
  } finally { lock.release(); }
});
test('scratch restore preserves historical facts and a recoverable preimage; refusal leaves target unchanged', t => {
  const { env, file, root } = fixture(t);
  const initial = snapshot(file);
  assert.equal(fs.existsSync(join(env.T3CODE_HOME, 'userdata', 'statev2.sqlite')), false);
  const { backupPath } = success(env, 'backup');
  const db = openTelemetryWriter(env);
  db.exec('DELETE FROM t3_turn_item_facts; DELETE FROM t3_provider_turn_facts; DELETE FROM t3_thread_tool_rollups; UPDATE ingest_cursors SET last_sequence=43');
  db.close();
  const preimage = snapshot(file);
  const corrupt = join(root, 'corrupt.db');
  fs.writeFileSync(corrupt, 'not sqlite', { mode: 0o600 });
  assert.notEqual(command(env, 'restore', '--from', corrupt, '--maintenance').status, 0);
  assert.notEqual(command(env, 'restore', '--from', backupPath).status, 0);
  const alias = join(root, 'alias.db');
  fs.symlinkSync(backupPath, alias);
  assert.notEqual(command(env, 'restore', '--from', alias, '--maintenance').status, 0);
  fs.chmodSync(backupPath, 0o644);
  assert.notEqual(command(env, 'restore', '--from', backupPath, '--maintenance').status, 0);
  fs.chmodSync(backupPath, 0o600);
  for (const [name, ddl, diagnostic] of [
    ['missing-index', 'DROP INDEX facts_thread_ordinal_idx', 'invalid telemetry schema object: facts_thread_ordinal_idx'],
    ['unexpected-index', 'CREATE UNIQUE INDEX unexpected_unique ON t3_turn_item_facts (thread_id)', 'unexpected telemetry schema object: unexpected_unique'],
    ['unexpected-trigger', 'CREATE TRIGGER unexpected_trigger AFTER UPDATE ON t3_archived_threads BEGIN DELETE FROM t3_turn_item_facts; END', 'unexpected telemetry schema object: unexpected_trigger'],
    ['unexpected-view', 'CREATE VIEW unexpected_view AS SELECT * FROM t3_archived_threads', 'unexpected telemetry schema object: unexpected_view'],
    ['unexpected-table', 'CREATE TABLE unexpected_table (data TEXT)', 'unexpected telemetry schema object: unexpected_table'],
    ['malformed-provenance', 'CREATE TABLE telemetry_restore_provenance (restored_at TEXT)', 'invalid telemetry schema object: telemetry_restore_provenance']
  ]) {
    const malformed = join(root, name + '.db');
    fs.copyFileSync(backupPath, malformed);
    const invalidSchema = new DatabaseSync(malformed);
    invalidSchema.exec(ddl);
    invalidSchema.close();
    const refused = command(env, 'restore', '--from', malformed, '--maintenance');
    assert.notEqual(refused.status, 0, name);
    assert.ok(refused.stderr.includes(diagnostic), refused.stderr);
    assert.deepEqual(snapshot(file), preimage);
  }
  assert.deepEqual(snapshot(file), preimage);
  const restored = success(env, 'restore', '--from', backupPath, '--maintenance');
  const history = snapshot(file);
  for (const table of ['t3_turn_item_facts', 't3_provider_turn_facts', 't3_thread_tool_rollups', 't3_thread_attrs']) {
    assert.deepEqual(history[table], initial[table]);
  }
  assert.equal(history.ingest_cursors[0].last_sequence, 42);
  assert.equal(history.ingest_cursors[0].anchor, 'anchor');
  assert.equal(history.ingest_cursors[0].swept_at, '1970-01-01T00:00:00.000Z');
  assert.equal(restored.coverage, 'reconciliation-required');
  assert.ok(history.t3_archived_threads[0].superseded_at);
  assert.deepEqual(snapshot(restored.preimagePath), preimage);
  assert.match(restored.backup_sha256, /^[a-f0-9]{64}$/);
  assert.ok(restored.restored_at);
  const sourceDir = join(env.T3CODE_HOME, 'userdata');
  fs.mkdirSync(sourceDir, { recursive: true });
  const emptySource = new DatabaseSync(join(sourceDir, 'statev2.sqlite'));
  emptySource.exec(`
    CREATE TABLE projection_projects(project_id TEXT PRIMARY KEY);
    CREATE TABLE orchestration_v2_projection_threads(thread_id TEXT PRIMARY KEY, project_id TEXT, updated_at TEXT);
    CREATE TABLE orchestration_v2_events(sequence INTEGER PRIMARY KEY, event_id TEXT, event_type TEXT);
    CREATE TABLE orchestration_v2_projection_metadata(projection_name TEXT PRIMARY KEY, schema_version INTEGER, last_sequence INTEGER, updated_at TEXT);
    INSERT INTO orchestration_v2_projection_metadata VALUES('thread-projections',1,0,'2026-12-01T12:00:00Z');
  `);
  emptySource.close();
  const reconciled = success(env, 'ingest-once');
  assert.equal(reconciled.skipped, false);
  const after = snapshot(file);
  assert.equal(after.t3_turn_item_facts.length, 1);
  assert.equal(after.t3_turn_item_facts[0].present, 0);
  assert.equal(after.t3_provider_turn_facts.length, 1);
  assert.equal(after.t3_thread_tool_rollups[0].n, 1);
  assert.equal(after.t3_thread_tool_rollups[0].live_n, 0);
  assert.ok(after.t3_archived_threads[0].superseded_at);
  for (const args of [['backup','--now','bad-date'], ['recover-restore','--maintenance'], ['bad-command'], ['backup','--unknown']]) {
    const refused = command(env, ...args);
    assert.notEqual(refused.status, 0);
    assert.equal(JSON.parse(refused.stderr.trim().split('\n').find(line => line.startsWith('{'))).ok, false);
  }
});
for (const boundary of ['before-swap', 'after-swap']) {
test(`interrupted restore ${boundary} is recovered by journal`, async t => {
  const { env, file, dir } = fixture(t);
  const { backupPath } = success(env, 'backup');
  const { restoreTelemetryBackup } = await import('../backup.mjs');
  const db = openTelemetryWriter(env);
  db.exec('DELETE FROM t3_turn_item_facts');
  db.close();
  const before = snapshot(file);
  const rename = fs.renameSync;
  const mock = t.mock.method(fs, 'renameSync', (from, to) => {
    if ((boundary === 'before-swap' && to === file) ||
        (boundary === 'after-swap' && from === join(dir, 'restore-journal.json'))) throw new Error('interrupted swap');
    return rename(from, to);
  });
  syncBuiltinESMExports();
  try {
    assert.throws(() => restoreTelemetryBackup(env, { backupPath, maintenance: true }), /interrupted swap/);
  } finally { mock.mock.restore(); syncBuiltinESMExports(); }
  if (boundary === 'before-swap') assert.deepEqual(snapshot(file), before);
  else assert.equal(snapshot(file).t3_turn_item_facts.length, 1);
  assert.throws(() => {
    const lock = acquireIngestLock(env);
    lock.release();
  }, /pending restore/);
  assert.throws(() => ingestT3(env), /pending restore/);
  assert.throws(() => backupTelemetryHistory(env), /pending restore/);
  for (const name of ['backup', 'ingest-once']) {
    const refused = command(env, name);
    assert.notEqual(refused.status, 0);
    assert.match(refused.stderr, /pending restore/);
  }
  assert.equal(fs.statSync(join(dir, 'restore-journal.json')).mode & 0o777, 0o600);
  const restored = success(env, 'recover-restore', '--maintenance');
  assert.equal(snapshot(file).t3_turn_item_facts.length, 1);
  assert.deepEqual(snapshot(restored.preimagePath), before);
  assert.equal(fs.existsSync(join(dir, 'restore-journal.json')), false);
});
}
test('unexpected journal entries fail closed and refusal releases the kernel lock', t => {
  const { env, dir, root } = fixture(t);
  const journal = join(dir, 'restore-journal.json');
  fs.symlinkSync(join(root, 'missing-journal'), journal);
  assert.throws(() => {
    const lock = acquireIngestLock(env);
    lock.release();
  }, /pending restore/);
  fs.unlinkSync(journal);
  fs.writeFileSync(journal, '{}', { mode: 0o644 });
  assert.throws(() => {
    const lock = acquireIngestLock(env);
    lock.release();
  }, /pending restore/);
  fs.unlinkSync(journal);
  const lock = acquireIngestLock(env);
  lock.release();
});
test('opt-in Linux and Darwin schedule generation and missing runtime refusal', t => {
  const { root, env } = fixture(t);
  const run = (...args) => spawnSync('bash', [schedule, ...args], { env, encoding: 'utf8' });
  for (const platform of ['linux', 'darwin']) {
    const dest = join(root, platform);
    const result = run('--platform', platform, '--dest-dir', dest);
    assert.equal(result.status, 0, result.stderr);
    const files = fs.readdirSync(dest);
    const content = files.map(name => fs.readFileSync(join(dest, name), 'utf8')).join('\n');
    assert.match(content, /telemetry-cli\.mjs/);
    assert.match(content, /backup/);
    assert.match(content, /ingest-once/);
    if (platform === 'linux') {
      assert.ok(files.some(name => name.endsWith('.timer')));
      assert.match(content, /Nice=19/);
      assert.match(content, /IOSchedulingClass=idle/);
    } else {
      assert.ok(files.every(name => name.endsWith('.plist')));
      assert.match(content, /<key>LowPriorityIO<\/key>\s*<true\/>/);
    }
  }
  const printed = run('--platform', 'linux', '--print');
  assert.equal(printed.status, 0, printed.stderr);
  assert.match(printed.stdout, /himmel-telemetry-backup.timer/);
  assert.match(printed.stdout, /OnCalendar=daily UTC/);
  assert.notEqual(run('--platform', 'linux', '--print', '--node', join(root, 'missing')).status, 0);
  assert.notEqual(run('--platform', 'unknown', '--print').status, 0);
  assert.notEqual(run('--platform', 'linux', '--print', '--dest-dir', join(root, 'unused')).status, 0);
});
