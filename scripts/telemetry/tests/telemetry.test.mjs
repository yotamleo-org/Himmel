// Promise: Telemetry capture is atomic, archive proof is verified, and purges preserve history.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, realpathSync, mkdirSync, rmSync, statSync, symlinkSync, readFileSync, writeFileSync } from 'node:fs';
import { spawnSync } from 'node:child_process';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { findBin } from '../../where-are-we/lib/runtime.mjs';
import { DatabaseSync } from 'node:sqlite';
import { openTelemetryWriter, acquireIngestLock, backupTelemetryHistory } from '../db.mjs';
import { openTelemetryReader, telemetryPath } from '../read.mjs';
import { ingestT3, verifyThreadArchived } from '../ingest-t3.mjs';

const LOCK_HELPERS = ['flock', 'perl', 'python3'];
const NOW = '2026-12-10T12:00:00.000Z';
function fixture(t) {
  const root = realpathSync(mkdtempSync(join(tmpdir(), 'telemetry-')));
  t.after(() => rmSync(root, { recursive: true, force: true }));
  const env = { HOME: join(root, 'home'), HIMMEL_TMP_ROOT: root, HIMMEL_TELEMETRY_DB_DIR: join(root, 'telemetry') };
  mkdirSync(join(env.HOME, '.t3', 'userdata'), { recursive: true });
  const source = join(env.HOME, '.t3', 'userdata', 'statev2.sqlite');
  const db = new DatabaseSync(source);
  t.after(() => db.close());
  db.exec(`
    CREATE TABLE projection_projects(project_id TEXT PRIMARY KEY);
    CREATE TABLE orchestration_events(sequence INTEGER PRIMARY KEY AUTOINCREMENT, event_id TEXT UNIQUE,
      event_type TEXT, stream_id TEXT, aggregate_kind TEXT DEFAULT 'thread', stream_version INTEGER DEFAULT 1,
      application_event_version INTEGER DEFAULT 2, payload_json TEXT DEFAULT '{}', metadata_json TEXT DEFAULT '{}');
    CREATE TABLE orchestration_v2_projection_metadata(projection_name TEXT PRIMARY KEY, schema_version INTEGER, last_sequence INTEGER, updated_at TEXT);
    CREATE TABLE orchestration_v2_projection_threads(thread_id TEXT PRIMARY KEY, project_id TEXT, updated_at TEXT, deleted_at TEXT, provider_instance_id TEXT, payload_json TEXT);
    CREATE INDEX orchestration_v2_projection_threads_project_updated_idx ON orchestration_v2_projection_threads(project_id,updated_at);
    CREATE TABLE orchestration_v2_projection_turn_items(turn_item_id TEXT PRIMARY KEY, thread_id TEXT, run_id TEXT, provider_thread_id TEXT, ordinal INTEGER, type TEXT, status TEXT, updated_at TEXT, payload_json TEXT);
    CREATE INDEX orchestration_v2_projection_turn_items_thread_ordinal_idx ON orchestration_v2_projection_turn_items(thread_id,ordinal,turn_item_id);
    CREATE TABLE orchestration_v2_projection_runs(run_id TEXT PRIMARY KEY, thread_id TEXT, status TEXT);
    CREATE TABLE orchestration_v2_projection_provider_turns(provider_turn_id TEXT PRIMARY KEY, thread_id TEXT, status TEXT, payload_json TEXT);
    CREATE TABLE orchestration_v2_projection_provider_threads(provider_thread_id TEXT PRIMARY KEY, thread_id TEXT, payload_json TEXT);
    CREATE TABLE orchestration_v2_projection_thread_item_counts(thread_id TEXT PRIMARY KEY,item_count INTEGER);
    INSERT INTO orchestration_events(sequence,event_id,event_type,stream_id) VALUES(1,'create-1','thread.created','thread');
    INSERT INTO orchestration_v2_projection_metadata VALUES('thread-projections',1,1,'${NOW}');
    INSERT INTO orchestration_v2_projection_threads VALUES('thread','orphan-project','2026-01-01T12:00:00Z',NULL,'codex','{"settledAt":"${NOW}","modelSelection":{"model":"model"}}');
    INSERT INTO orchestration_v2_projection_turn_items VALUES('item','thread',NULL,'pt',1,'command_execution','completed','${NOW}','{}');
    INSERT INTO orchestration_v2_projection_turn_items VALUES('orphan-item','thread','missing-run','pt',2,'dynamic_tool','running','${NOW}','{"toolName":"tool"}');
    INSERT INTO orchestration_v2_projection_thread_item_counts VALUES('thread',1);
    INSERT INTO orchestration_v2_projection_provider_turns VALUES('turn','thread','completed','{"cost":1}');
    INSERT INTO orchestration_v2_projection_provider_threads VALUES('pt','thread','{"nativeThreadRef":{"nativeId":"session"}}');
  `);
  const ingest = () => ingestT3(env, { now: new Date(NOW) });
  const event = () => db.exec(`INSERT INTO orchestration_events(sequence,event_id,event_type,stream_id) SELECT last_sequence+1,'evt-'||(last_sequence+1),'turn-item.updated','thread' FROM orchestration_v2_projection_metadata;
    UPDATE orchestration_v2_projection_metadata SET last_sequence=last_sequence+1;`);
  const reader = new DatabaseSync(source, { readOnly: true });
  t.after(() => reader.close());
  return { root, env, db, reader, source, ingest, event };
}
test('isolated store, reader, lock and verified backup', t => {
  const { env, root } = fixture(t);
  assert.equal(openTelemetryReader(env), null);
  const db = openTelemetryWriter(env); db.close();
  const file = join(env.HIMMEL_TELEMETRY_DB_DIR, 'himmel-telemetry.db');
  assert.equal(statSync(env.HIMMEL_TELEMETRY_DB_DIR).mode & 0o777, 0o700);
  assert.equal(statSync(file).mode & 0o777, 0o600);
  const reader = openTelemetryReader(env);
  assert.throws(() => reader.exec('DELETE FROM ingest_cursors'), /readonly/i); reader.close();
  const lock = acquireIngestLock(env);
  try { assert.throws(() => acquireIngestLock(env), /running|busy/); } finally { lock.release(); }
  const backup = backupTelemetryHistory(env);
  const restored = new DatabaseSync(backup, { readOnly: true });
  assert.equal(restored.prepare('PRAGMA quick_check').get().quick_check, 'ok'); restored.close();
  const alias = join(root, 'alias'); symlinkSync(env.HIMMEL_TELEMETRY_DB_DIR, alias);
  assert.throws(() => openTelemetryWriter({ ...env, HIMMEL_TELEMETRY_DB_DIR: alias }), /symlink/i);
  assert.throws(() => openTelemetryWriter({ ...env, HIMMEL_STATE_DB_DIR: env.HIMMEL_TELEMETRY_DB_DIR }), /overlap/i);
  const other = join(root, 'other'); mkdirSync(other, { mode: 0o700 });
  symlinkSync(file, join(other, 'himmel-telemetry.db'));
  assert.throws(() => openTelemetryWriter({ ...env, HIMMEL_TELEMETRY_DB_DIR: other }), /symlink/i);
});
test('orphan project, eligible run counts, old-event correction, equal-count verification, rollback and freezing', t => {
  const { env, db, reader, source, ingest, event } = fixture(t);
  const before = readFileSync(source);
  ingest();
  assert.deepEqual(readFileSync(source), before);
  const tele = openTelemetryWriter(env); t.after(() => tele.close());
  const scalar = sql => Object.values(tele.prepare(sql).get())[0];
  assert.equal(scalar('SELECT count(*) FROM t3_turn_item_facts'), 2);
  assert.equal(scalar('SELECT last_sequence FROM ingest_cursors'), 1);
  assert.equal(ingest().skipped, true);
  assert.match(db.prepare('EXPLAIN QUERY PLAN SELECT thread_id FROM orchestration_v2_projection_threads WHERE project_id=? AND updated_at>=?').get('orphan-project', NOW).detail,
    /SEARCH .*orchestration_v2_projection_threads_project_updated_idx/);
  assert.match(db.prepare('EXPLAIN QUERY PLAN SELECT turn_item_id FROM orchestration_v2_projection_turn_items WHERE thread_id=? AND ordinal>=?').get('thread', 1).detail,
    /SEARCH .*orchestration_v2_projection_turn_items_thread_ordinal_idx.*ordinal>/);
  assert.equal(scalar('SELECT count(*) FROM t3_open_turn_items'), 1);
  assert.equal(verifyThreadArchived(tele, reader, 'thread').ok, false, 'running item is not settled evidence');
  db.exec("UPDATE orchestration_v2_projection_turn_items SET status='completed' WHERE turn_item_id='orphan-item'; INSERT INTO orchestration_v2_projection_runs VALUES('missing-run','thread','completed'); UPDATE orchestration_v2_projection_thread_item_counts SET item_count=2");
  event();
  assert.equal(verifyThreadArchived(tele, reader, 'thread').ok, false);
  tele.exec("CREATE TRIGGER break_cursor BEFORE UPDATE ON ingest_cursors BEGIN SELECT RAISE(ABORT,'crash'); END");
  assert.throws(ingest, /crash/);
  assert.equal(scalar("SELECT status FROM t3_turn_item_facts WHERE turn_item_id='orphan-item'"), 'running');
  assert.equal(scalar('SELECT last_sequence FROM ingest_cursors'), 1);
  tele.exec('DROP TRIGGER break_cursor');
  ingest();
  assert.equal(verifyThreadArchived(tele, reader, 'thread').ok, true);
  assert.equal(scalar('SELECT count(*) FROM t3_open_turn_items'), 0);
  assert.equal(scalar('SELECT count(*) FROM t3_archived_threads'), 1);
  db.exec("UPDATE orchestration_v2_projection_provider_turns SET payload_json='{\"cost\":2}'");
  assert.equal(verifyThreadArchived(tele, reader, 'thread').ok, false);
  assert.equal(scalar('SELECT count(*) FROM t3_archived_threads'), 0);
  event(); ingest();
  assert.equal(verifyThreadArchived(tele, reader, 'thread').ok, true);
  const backup = new DatabaseSync(backupTelemetryHistory(env), { readOnly: true });
  try {
    assert.equal(backup.prepare('SELECT last_sequence FROM ingest_cursors').get().last_sequence, scalar('SELECT last_sequence FROM ingest_cursors'));
    assert.equal(backup.prepare('SELECT count(*) AS n FROM t3_turn_item_facts').get().n, 2);
    assert.equal(backup.prepare('SELECT snapshot_sha256 FROM t3_archived_threads').get().snapshot_sha256, scalar('SELECT snapshot_sha256 FROM t3_archived_threads'));
  } finally { backup.close(); }
  db.exec("UPDATE orchestration_v2_projection_threads SET deleted_at=updated_at; DELETE FROM orchestration_v2_projection_turn_items; DELETE FROM orchestration_v2_projection_thread_item_counts");
  event(); ingest();
  assert.equal(verifyThreadArchived(tele, reader, 'thread').ok, false);
  db.exec('UPDATE orchestration_v2_projection_metadata SET last_sequence=1; DELETE FROM orchestration_events WHERE sequence>1');
  ingest();
  assert.equal(scalar('SELECT count(*) FROM t3_turn_item_facts'), 2);
  assert.equal(scalar('SELECT count(*) FROM t3_archived_threads'), 1);
  assert.equal(scalar('SELECT superseded_at FROM t3_archived_threads'), null);
});

test('incorrect count records pending reconciliation; rolling verification updates unchanged sequences', t => {
  const { env, db, ingest, event } = fixture(t);
  ingest();
  db.exec("DELETE FROM orchestration_v2_projection_turn_items WHERE turn_item_id='item'");
  event();
  ingest();
  const tele = openTelemetryWriter(env); t.after(() => tele.close());
  assert.equal(tele.prepare('SELECT last_sequence FROM ingest_cursors').get().last_sequence, 2);
  assert.match(tele.prepare('SELECT reason FROM t3_thread_verify').get().reason, /eligible item count mismatch/);
  db.exec("DELETE FROM orchestration_v2_projection_thread_item_counts");
  ingest();
  assert.equal(tele.prepare("SELECT present FROM t3_turn_item_facts WHERE turn_item_id='item'").get().present, 0);
  db.exec("UPDATE orchestration_v2_projection_turn_items SET status='completed' WHERE turn_item_id='orphan-item'");
  assert.equal(ingest().skipped, true);
  ingestT3(env, { now: new Date(Date.parse(NOW) + 60 * 60_000) });
  assert.equal(tele.prepare("SELECT status FROM t3_turn_item_facts WHERE turn_item_id='orphan-item'").get().status, 'completed');
});

test('deletion captures final facts, then physical purge hides live counts without erasing verified history', t => {
  const { env, db, reader, ingest, event } = fixture(t);
  ingest();
  const tele = openTelemetryWriter(env); t.after(() => tele.close());
  db.exec("UPDATE orchestration_v2_projection_turn_items SET status='completed' WHERE turn_item_id='orphan-item'");
  event(); ingest();
  assert.equal(verifyThreadArchived(tele, reader, 'thread').ok, true);
  db.exec(`UPDATE orchestration_v2_projection_turn_items SET status='failed' WHERE turn_item_id='item'; UPDATE orchestration_v2_projection_provider_turns SET payload_json='{"turnTokenUsage":{"inputTokens":42}}'; UPDATE orchestration_v2_projection_threads SET deleted_at=updated_at`);
  event(); ingest();
  assert.equal(tele.prepare("SELECT status FROM t3_turn_item_facts WHERE turn_item_id='item'").get().status, 'failed');
  assert.equal(tele.prepare("SELECT input_tokens FROM t3_provider_turn_facts WHERE provider_turn_id='turn'").get().input_tokens, 42);
  db.exec('DELETE FROM orchestration_v2_projection_turn_items; DELETE FROM orchestration_v2_projection_provider_turns; DELETE FROM orchestration_v2_projection_thread_item_counts; DELETE FROM orchestration_v2_projection_threads');
  event(); ingest();
  assert.equal(tele.prepare('SELECT count(*) AS n FROM t3_turn_item_facts').get().n, 2);
  assert.equal(tele.prepare('SELECT count(*) AS n FROM t3_archived_threads').get().n, 1);
  assert.ok(tele.prepare('SELECT superseded_at FROM t3_archived_threads').get().superseded_at);
  assert.equal(tele.prepare('SELECT sum(live_n) AS n FROM t3_thread_tool_rollups').get().n, 0);
  assert.equal(tele.prepare('SELECT sum(n) AS n FROM t3_thread_tool_rollups').get().n, 2);
});

test('frozen provider content corrections surface as conflicts and preserve retained facts', t => {
  const { env, db, ingest, event } = fixture(t);
  ingest();
  db.exec("UPDATE orchestration_v2_projection_threads SET deleted_at=updated_at");
  event(); ingest();
  db.exec(`UPDATE orchestration_v2_projection_provider_turns SET payload_json='{"turnTokenUsage":{"inputTokens":99}}'`);
  event();
  ingest();
  const tele = openTelemetryWriter(env); t.after(() => tele.close());
  assert.equal(tele.prepare('SELECT last_sequence FROM ingest_cursors').get().last_sequence, 3);
  assert.match(tele.prepare('SELECT reason FROM t3_conflicts').get().reason, /frozen provider/);
  assert.equal(tele.prepare("SELECT input_tokens FROM t3_provider_turn_facts WHERE provider_turn_id='turn'").get().input_tokens, null);
});

test('frozen membership rollups exclude workspace preparation from live tool counts', t => {
  const { env, db, ingest, event } = fixture(t);
  db.exec(`INSERT INTO orchestration_v2_projection_turn_items SELECT 'workspace-preparation:1',thread_id,run_id,provider_thread_id,3,type,status,updated_at,payload_json FROM orchestration_v2_projection_turn_items WHERE turn_item_id='item';
    UPDATE orchestration_v2_projection_thread_item_counts SET item_count=2`);
  ingest();
  db.exec("UPDATE orchestration_v2_projection_threads SET deleted_at=updated_at");
  event(); ingest();
  event(); ingest();
  const tele = openTelemetryWriter(env); t.after(() => tele.close());
  assert.equal(tele.prepare('SELECT sum(live_n) AS n FROM t3_thread_tool_rollups').get().n, 2);
});

test('containment checks the scratch HOME and T3 override independently of the store', t => {
  const { root, env } = fixture(t);
  const scratch = join(root, 'scratch');
  mkdirSync(scratch, { mode: 0o700 });
  const home = join(scratch, 'home');
  mkdirSync(home);
  const scope = { ...env, HOME: home, HIMMEL_TMP_ROOT: scratch, HIMMEL_TELEMETRY_DB_DIR: join(scratch, 'store') };
  assert.equal(telemetryPath(scope), join(scope.HIMMEL_TELEMETRY_DB_DIR, 'himmel-telemetry.db'));
  const alias = join(scratch, 'alias');
  symlinkSync(env.HOME, alias);
  assert.throws(() => telemetryPath({ ...scope, HOME: alias }), /canonical scratch root/);
  assert.throws(() => telemetryPath({ ...scope, HOME: undefined }), /HOME/);
  assert.throws(() => telemetryPath({ ...scope, T3CODE_HOME: env.HOME }), /T3CODE_HOME/);
  const rootAlias = join(root, 'root-alias');
  symlinkSync(scratch, rootAlias);
  assert.throws(() => telemetryPath({ ...scope, HIMMEL_TMP_ROOT: rootAlias }), /canonical scratch root/);
  assert.throws(() => telemetryPath({ HOME: home }), /passwd HOME/);
});

test('kernel lock contends across processes and fails closed without a helper', t => {
  const { env, root } = fixture(t);
  const original = process.env.PATH;
  const lockPath = join(env.HIMMEL_TELEMETRY_DB_DIR, 'ingest.lock');
  const child = `import { acquireIngestLock } from ${JSON.stringify(new URL('../db.mjs', import.meta.url).href)};
    try { acquireIngestLock().release(); } catch (e) { console.error(e.message); process.exitCode = 1; }`;
  const installed = LOCK_HELPERS.map(helper => [helper, findBin([helper])]).filter(([, binary]) => binary);
  if (!installed.length) t.diagnostic('No lock helper is installed. Only the no-helper refusal was exercised.');
  for (const [helper, binary] of installed) {
    const bin = join(root, helper);
    mkdirSync(bin);
    symlinkSync(binary, join(bin, helper));
    process.env.PATH = bin;
    try {
      const lock = acquireIngestLock(env);
      try {
        const competitor = spawnSync(process.execPath, ['--input-type=module', '-e', child],
          { env: { ...env, PATH: bin }, encoding: 'utf8' });
        assert.equal(competitor.status, 1);
        assert.match(competitor.stderr, /already running/);
      } finally { lock.release(); }
      if (helper === 'perl') {
        writeFileSync(join(bin, 'BadLock.pm'), 'package BadLock; BEGIN { *CORE::GLOBAL::flock = sub { $! = 9; 0 } } 1;');
        const broken = spawnSync(process.execPath, ['--input-type=module', '-e', child],
          { env: { ...env, PATH: bin, PERL5OPT: `-I${bin} -MBadLock` }, encoding: 'utf8' });
        assert.equal(broken.status, 1);
        assert.match(broken.stderr, /telemetry lock unavailable/);
      }
    } finally { process.env.PATH = original; }
    assert.ok(statSync(lockPath).isFile());
  }
  const empty = join(root, 'empty');
  mkdirSync(empty);
  process.env.PATH = empty;
  try { assert.throws(() => acquireIngestLock(env), /lock unavailable/); }
  finally { process.env.PATH = original; }
});

test('lock portability suite accepts a PATH missing optional helpers', t => {
  const { root, env } = fixture(t);
  const bin = join(root, 'private-bin');
  mkdirSync(bin);
  const helper = LOCK_HELPERS.find(name => findBin([name]));
  if (helper) symlinkSync(findBin([helper]), join(bin, helper));
  const result = spawnSync(process.execPath, ['--test', '--test-name-pattern=^kernel lock contends', fileURLToPath(import.meta.url)], {
    env: { ...env, TMPDIR: root, SQLITE_TMPDIR: root, PATH: bin }, encoding: 'utf8'
  });
  assert.equal(result.status, 0, result.stdout + result.stderr);
});
