// Promise: Shared-log capture binds a bounded watermark and preserves history across source changes.
import { createHash } from 'node:crypto';
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { mkdirSync, mkdtempSync, readFileSync, realpathSync, renameSync, rmSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { userInfo } from 'node:os';
import { DatabaseSync } from 'node:sqlite';
import { downgradeTelemetry } from '../backup.mjs';
import { checkT3Gate, ingestT3, verifyThreadArchived } from '../ingest-t3.mjs';
import { openTelemetryReader, T3_ANCHOR_SQL, T3_METADATA_SQL, readFreshToolRows, readStoreCoverage, readT3ToolTelemetry, readToolHealthTelemetry } from '../read.mjs';

const schema = readFileSync(new URL('./fixtures/t3-schema.sql', import.meta.url), 'utf8');
const now = new Date('2026-12-10T12:00:00Z');
const minute = 60_000;
const t3 = 'orchestration_v2_projection_';
const GATE_MAX_KEY_READS = 300;
const scalar = (db, sql) => Object.values(db.prepare(sql).get())[0];

function world(t) {
  const parent = process.env.HIMMEL_TMP_ROOT || join(userInfo().homedir, 'himmel_tmp', 'telemetry-tests');
  mkdirSync(parent, { recursive: true, mode: 0o700 });
  const root = realpathSync(mkdtempSync(join(realpathSync(parent), 't3-log-')));
  const env = { HOME: join(root, 'home'), T3CODE_HOME: join(root, 't3'), HIMMEL_TMP_ROOT: root,
    HIMMEL_TELEMETRY_DB_DIR: join(root, 'store'), TMPDIR: join(root, 'tmp'), SQLITE_TMPDIR: join(root, 'tmp') };
  const path = join(env.T3CODE_HOME, 'userdata', 'statev2.sqlite');
  const store = join(env.HIMMEL_TELEMETRY_DB_DIR, 'himmel-telemetry.db');
  mkdirSync(env.HOME);
  mkdirSync(env.TMPDIR);
  mkdirSync(dirname(path), { recursive: true });
  const db = new DatabaseSync(path);
  t.after(() => { db.close(); rmSync(root, { recursive: true, force: true }); });
  db.exec('PRAGMA journal_mode=WAL');
  db.exec(schema);
  db.prepare(`INSERT INTO ${t3}metadata VALUES('thread-projections',2,0,?)`).run(now.toISOString());
  const append = (thread, { kind = 'thread', at = now, type = 'turn-item.updated' } = {}) => {
    const { lastInsertRowid: sequence } = db.prepare(`INSERT INTO orchestration_events
      (event_id,aggregate_kind,stream_id,stream_version,event_type,occurred_at,actor_kind,payload_json,metadata_json,application_event_version)
      VALUES (lower(hex(randomblob(16))),?,?,(SELECT ifnull(max(stream_version),0)+1 FROM orchestration_events
        WHERE aggregate_kind=? AND stream_id=?),?,?,'system','{}','{}',2)`)
      .run(kind, thread, kind, thread, type, at.toISOString());
    db.prepare(`UPDATE ${t3}metadata SET last_sequence=?, updated_at=?`).run(sequence, at.toISOString());
    return sequence;
  };
  const seed = (threads, items) => {
    db.exec(`BEGIN;
      WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM n WHERE i<${threads})
      INSERT INTO ${t3}threads (thread_id,project_id,title,default_provider,runtime_mode,interaction_mode,created_at,updated_at,payload_json)
      SELECT 't'||i, 'p','fixture','codex','default','default','${now.toISOString()}','${now.toISOString()}','{"settledAt":"${now.toISOString()}"}' FROM n;
      WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM n WHERE i<${items})
      INSERT INTO ${t3}turn_items (turn_item_id,thread_id,ordinal,type,status,updated_at,payload_json)
      SELECT thread_id||':'||i,thread_id,i,'dynamic_tool','completed',updated_at,'{"toolName":"fixture.tool"}'
      FROM ${t3}threads CROSS JOIN n;
      COMMIT;`);
    return append('t1', { type: 'thread.created' });
  };
  const ingest = options => ingestT3(env, { now, ...options });
  const query = sql => {
    const tele = openTelemetryReader(env);
    try { return scalar(tele, sql); } finally { tele.close(); }
  };
  const amend = sql => {
    const tele = new DatabaseSync(store);
    try { tele.exec(sql); } finally { tele.close(); }
  };
  return { root, db, env, path, store, append, seed, ingest, query, amend };
}

test('lock-free gate uses source PKs on 750,000 turn items and bypasses every write on a skip', t => {
  const w = world(t);
  assert.equal(w.seed(2000, 375), 1);
  assert.equal(scalar(w.db, `SELECT count(*) FROM ${t3}turn_items`), 750_000);
  w.ingest();
  for (const [sql, pattern, args] of [[T3_METADATA_SQL, /SEARCH.*(sqlite_autoindex_.*metadata_1|PRIMARY KEY)/, []],
    [T3_ANCHOR_SQL, /SEARCH.*INTEGER PRIMARY KEY/, [1]]]) {
    const plan = w.db.prepare('EXPLAIN QUERY PLAN ' + sql).all(...args).map(r => r.detail).join('; ');
    assert.match(plan, pattern);
    assert.doesNotMatch(plan, /SCAN/);
  }
  const storeStarted = performance.now();
  const tele = openTelemetryReader(w.env);
  const storeOpenMs = performance.now() - storeStarted;
  try {
    const paths = { source: w.path, store: w.store };
    const keyRead = w.db.prepare(T3_ANCHOR_SQL);
    const inKeyReads = (source, count) => {
      const reads = [], gates = [];
      const time = (into, fn) => {
        const start = performance.now();
        assert.ok(fn());
        into.push(performance.now() - start);
      };
      for (let i = 0; i < count; i++) {
        time(reads, () => keyRead.get(1));
        time(gates, () => checkT3Gate(tele, source, paths, +now));
      }
      const median = list => list.sort((a, b) => a - b)[count >> 1];
      return median(gates) / median(reads);
    };
    const scanning = { exec: sql => w.db.exec(sql), prepare: sql => {
      const read = w.db.prepare(sql);
      if (sql !== T3_ANCHOR_SQL) return read;
      const scan = w.db.prepare(`SELECT count(*) FROM ${t3}turn_items WHERE +status='running'`);
      return { get: (...args) => { scan.get(); return read.get(...args); } };
    } };
    inKeyReads(w.db, 50);
    const gate = inKeyReads(w.db, 1000), gateWithScan = inKeyReads(scanning, 20);
    t.diagnostic(`gate=${gate.toFixed(1)} key reads, with a table scan=${gateWithScan.toFixed(1)}, store open=${storeOpenMs.toFixed(3)} ms`);
    assert.ok(gate < GATE_MAX_KEY_READS, `the gate took as long as ${gate.toFixed(1)} key reads`);
    assert.ok(gateWithScan > GATE_MAX_KEY_READS, 'the limit does not catch a gate that scans the table');
  } finally { tele.close(); }
  const before = createHash('sha256').update(readFileSync(w.store)).digest('hex');
  const forbidden = () => assert.fail('skip attempted a writer or ingest lock');
  const statement = Object.getPrototypeOf(w.db.prepare('SELECT 1'));
  const runs = t.mock.method(statement, 'run', forbidden);
  try {
    assert.equal(w.ingest({ acquireLock: forbidden, openWriter: forbidden }).skipped, true);
    assert.equal(runs.mock.callCount(), 0);
  } finally { runs.mock.restore(); }
  assert.equal(createHash('sha256').update(readFileSync(w.store)).digest('hex'), before);
  assert.equal(w.db.prepare('PRAGMA wal_checkpoint(TRUNCATE)').get().busy, 0);
});

test('missing state, foreign binding, due work, restore provenance and changed file bypass the gate', t => {
  const w = world(t);
  w.seed(1, 1);
  w.ingest();
  const deny = () => { throw new Error('gate miss'); };
  const miss = () => assert.throws(() => w.ingest({ acquireLock: deny }), /gate miss/);
  for (const sql of [
    "UPDATE t3_source_state SET bound_ingested_at='foreign'",
    'UPDATE t3_source_state SET canary_due_at=0',
    'UPDATE t3_source_state SET next_verify_due_at=0',
    'UPDATE t3_source_state SET pending_reconcile=1',
    'UPDATE t3_source_state SET ino=ino+1',
    "DELETE FROM t3_source_state",
    "CREATE TABLE telemetry_restore_provenance (restored_at TEXT NOT NULL, backup_sha256 TEXT NOT NULL); INSERT INTO telemetry_restore_provenance VALUES ('2026-12-11','fixture')"
  ]) {
    w.amend(sql);
    miss();
    w.ingest();
  }
  const journal = join(dirname(w.store), 'restore-journal.json');
  writeFileSync(journal, '{}', { mode: 0o600 });
  assert.throws(w.ingest, /pending restore/);
});

test('the shared log binds the cursor, ignores legacy and non-thread rows, and treats pruning as continuity', t => {
  const w = world(t);
  w.seed(2, 1);
  w.db.exec(`INSERT INTO orchestration_v2_events (sequence,event_id,thread_id,event_type,occurred_at,payload_json)
    VALUES (1,'legacy','unrelated','thread.created','${now.toISOString()}','{}')`);
  assert.equal(w.ingest().last_sequence, 1);
  const generation = w.query('SELECT generation_id FROM t3_source_state');
  w.db.exec(`UPDATE orchestration_events SET event_type='thread.purged',payload_json='{"rewritten":true}' WHERE sequence=1`);
  assert.equal(w.ingest().skipped, true);
  const pruned = w.append('t1');
  w.append('project-only', { kind: 'project' });
  const end = w.append('t1');
  w.db.prepare('DELETE FROM orchestration_events WHERE stream_id=? AND sequence<?').run('t1', end);
  assert.ok(pruned > 1);
  assert.equal(w.ingest().last_sequence, end);
  assert.equal(w.query('SELECT generation_id FROM t3_source_state'), generation);
  assert.equal(w.query('SELECT canary_threads FROM t3_source_state'), 2);
  w.db.exec(`DELETE FROM orchestration_events; UPDATE sqlite_sequence SET seq=0 WHERE name='orchestration_events';
    UPDATE ${t3}metadata SET last_sequence=0`);
  w.ingest();
  assert.notEqual(w.query('SELECT generation_id FROM t3_source_state'), generation);
});

test('post-header appends remain beyond the committed watermark; a reset or replacement aborts a batch', t => {
  const w = world(t);
  const seq = w.seed(20, 1);
  let ran = false;
  const first = w.ingest({ beforeCommit() {
    if (ran) return;
    ran = true;
    w.db.exec(`UPDATE ${t3}turn_items SET status='failed' WHERE turn_item_id='t20:1'`);
    w.append('t20');
  } });
  assert.equal(first.last_sequence, seq);
  assert.equal(w.ingest({ now: new Date(+now + minute) }).last_sequence, seq + 1);
  assert.equal(w.query('SELECT canary_at FROM t3_source_state'), now.toISOString());
  assert.equal(w.query("SELECT status FROM t3_turn_item_facts WHERE turn_item_id='t20:1'"), 'failed');
  const original = w.query("SELECT digest FROM t3_turn_item_facts WHERE turn_item_id='t1:1'");
  w.db.exec(`UPDATE ${t3}turn_items SET status='failed' WHERE turn_item_id='t1:1'`);
  w.append('t1');
  assert.throws(() => w.ingest({ beforeCommit() { throw new Error('simulated crash'); } }), /simulated crash/);
  assert.equal(w.query("SELECT digest FROM t3_turn_item_facts WHERE turn_item_id='t1:1'"), original);
  assert.throws(() => w.ingest({ beforeCommit() {
    w.db.exec(`UPDATE ${t3}metadata SET last_sequence=1`);
  } }), /lineage changed/);
  assert.equal(w.query('SELECT last_sequence FROM ingest_cursors'), seq + 1);
  const generation = w.query('SELECT generation_id FROM t3_source_state');
  w.ingest();
  assert.notEqual(w.query('SELECT generation_id FROM t3_source_state'), generation);
});

test('an interrupted incremental pass hides committed batches and replays after the source rewinds', t => {
  const w = world(t);
  const fresh = new Date();
  w.seed(20, 1);
  w.ingest({ now: fresh });
  assert.equal(readFreshToolRows(w.env).length, 20);
  w.db.exec(`UPDATE ${t3}turn_items SET status='failed'`);
  w.append('t1');
  let batches = 0;
  let committed;
  assert.throws(() => w.ingest({ now: fresh, beforeCommit() {
    if (++batches !== 2) return;
    committed = w.query("SELECT count(*) FROM t3_turn_item_facts WHERE status='failed'");
    w.db.exec(`UPDATE ${t3}turn_items SET status='completed'; UPDATE ${t3}metadata SET last_sequence=1`);
  } }), /lineage changed/);
  assert.equal(committed, 16);
  assert.equal(w.query('SELECT last_sequence FROM ingest_cursors'), 1);
  assert.equal(readFreshToolRows(w.env), null);
  const view = readT3ToolTelemetry(w.env, undefined, { now: +fresh });
  assert.equal(view.state, 'incomplete');
  assert.deepEqual(view.rows, []);
  assert.equal(readToolHealthTelemetry(w.env, undefined, { now: +fresh }).t3, null);
  const writable = new DatabaseSync(w.store);
  try { assert.deepEqual(verifyThreadArchived(writable, w.db, 't1'), { ok: false, reason: 'ingest-in-progress' }); }
  finally { writable.close(); }
  assert.throws(() => downgradeTelemetry(w.env, { to: 2, maintenance: true }), /complete T3 ingest recovery/);

  w.db.exec(`UPDATE ${t3}thread_item_counts SET item_count=7 WHERE thread_id='t1'`);
  w.ingest({ now: fresh });
  assert.equal(w.query('SELECT pending_reconcile FROM t3_source_state'), 1);
  assert.equal(readT3ToolTelemetry(w.env, undefined, { now: +fresh }).state, 'incomplete');
  assert.equal(readFreshToolRows(w.env), null);
  w.db.exec(`UPDATE ${t3}thread_item_counts SET item_count=1 WHERE thread_id='t1'`);

  assert.equal(w.ingest({ now: fresh }).skipped, false);
  assert.equal(w.query("SELECT count(*) FROM t3_turn_item_facts WHERE status='failed'"), 0);
  assert.equal(readFreshToolRows(w.env).length, 20);
});

test('a rewind below a later capture rolls back that batch even when the header still matches', t => {
  const w = world(t);
  const sequence = w.seed(20, 1);
  let batches = 0;
  let laterThread;
  assert.throws(() => w.ingest({ beforeCommit(ids) {
    if (++batches === 1) {
      w.db.exec(`UPDATE ${t3}turn_items SET status='failed'`);
      w.append('t20');
    } else {
      laterThread = ids[0];
      w.db.exec(`UPDATE ${t3}turn_items SET status='completed'; UPDATE ${t3}metadata SET last_sequence=${sequence}`);
    }
  } }), /lineage changed/);
  assert.equal(w.query('SELECT count(*) FROM t3_turn_item_facts'), 16);
  assert.equal(w.query(`SELECT count(*) FROM t3_turn_item_facts WHERE thread_id='${laterThread}'`), 0);
  assert.equal(w.query('SELECT count(*) FROM ingest_cursors'), 0);
  assert.equal(w.ingest().last_sequence, sequence);
  assert.equal(w.query("SELECT count(*) FROM t3_turn_item_facts WHERE status!='completed'"), 0);
});

test('a rewind after publication cannot reuse a header below the committed capture', t => {
  const w = world(t);
  const fresh = new Date();
  w.seed(20, 1);
  w.ingest({ now: fresh });
  const sequence = w.append('t1');
  let batches = 0;
  assert.equal(w.ingest({ now: fresh, beforeCommit() {
    if (++batches !== 1) return;
    w.db.exec(`UPDATE ${t3}turn_items SET status='failed'`);
    w.append('t20');
  } }).last_sequence, sequence);
  assert.ok(w.query("SELECT count(*) FROM t3_turn_item_facts WHERE status='failed'") > 0);
  w.db.exec(`UPDATE ${t3}turn_items SET status='completed'; UPDATE ${t3}metadata SET last_sequence=${sequence}`);
  assert.equal(readFreshToolRows(w.env), null);
  assert.equal(w.ingest({ now: fresh }).skipped, false);
  assert.equal(w.query("SELECT count(*) FROM t3_turn_item_facts WHERE status='failed'"), 0);
  assert.equal(readFreshToolRows(w.env).length, 20);
});

test('coverage withholds the previous lineage as soon as a replacement baseline starts', t => {
  const w = world(t);
  w.seed(20, 1);
  w.ingest();
  w.append('t1');
  w.ingest();
  w.db.exec(`UPDATE ${t3}metadata SET last_sequence=1`);
  assert.throws(() => w.ingest({ beforeCommit() { throw new Error('test interruption'); } }), /test interruption/);
  assert.equal(w.query('SELECT last_sequence FROM ingest_cursors'), 2);
  assert.equal(readT3ToolTelemetry(w.env, undefined, { now: +now }).state, 'incomplete');
  assert.equal(w.ingest().last_sequence, 1);
});

test('a metadata clock change invalidates an otherwise unchanged watermark', t => {
  const w = world(t);
  w.seed(1, 2);
  w.db.exec(`UPDATE ${t3}turn_items SET status='running' WHERE turn_item_id='t1:1'`);
  w.ingest();
  const next = new Date(+now + minute);
  w.db.exec(`UPDATE ${t3}turn_items SET status='completed' WHERE turn_item_id='t1:1';
    UPDATE ${t3}metadata SET updated_at='${next.toISOString()}'`);
  assert.equal(w.ingest({ now: next }).skipped, false);
  assert.equal(w.query('SELECT last_sequence FROM ingest_cursors'), 1);
  assert.equal(w.query("SELECT status FROM t3_turn_item_facts WHERE turn_item_id='t1:1'"), 'completed');
});

test('coverage withholds rows while a replacement baseline is only partially committed', t => {
  const w = world(t);
  w.seed(20, 1);
  w.ingest();
  w.append('t1');
  w.ingest();
  w.db.exec(`UPDATE ${t3}metadata SET last_sequence=1`);
  let batches = 0;
  assert.throws(() => w.ingest({ beforeCommit() {
    if (++batches === 2) throw new Error('test interruption');
  } }), /test interruption/);
  assert.equal(w.query('SELECT last_sequence FROM ingest_cursors'), 2);
  const read = () => readStoreCoverage(w.env, undefined, { now: +now, sources: ['t3'] }).t3;
  assert.deepEqual(read(), { state: 'incomplete', reason: 'ingest-in-progress' });
  assert.equal(w.ingest().last_sequence, 1);
  assert.equal(read().state, 'ok');
});

test('an ingester that races past the precheck re-reads the winner cursor under the lock', t => {
  const w = world(t);
  w.seed(3, 1);
  let winner;
  const result = w.ingest({ beforeLock() { winner = w.ingest(); } });
  assert.equal(winner.skipped, false);
  assert.deepEqual(result, { skipped: true, last_sequence: winner.last_sequence });
  assert.equal(w.query('SELECT count(*) FROM t3_turn_item_facts'), 3);
});

test('the locked gate reads the file installed after the unlocked precheck', t => {
  const w = world(t);
  w.seed(1, 1);
  w.db.exec('PRAGMA journal_mode=DELETE');
  w.ingest();
  w.amend('UPDATE t3_source_state SET next_verify_due_at=0');
  const replacement = join(w.root, 'replacement.sqlite');
  w.db.prepare('VACUUM INTO ?').run(replacement);
  const pass = w.ingest({ beforeLock() {
    renameSync(replacement, w.path);
    assert.equal(w.ingest().last_sequence, 1);
    const current = new DatabaseSync(w.path);
    try {
      current.exec(`UPDATE ${t3}turn_items SET status='failed';
        INSERT INTO orchestration_events
          (event_id,aggregate_kind,stream_id,stream_version,event_type,occurred_at,actor_kind,payload_json,metadata_json,application_event_version)
        VALUES ('later','thread','t1',2,'turn-item.updated','${now.toISOString()}','system','{}','{}',2);
        UPDATE ${t3}metadata SET last_sequence=2`);
    } finally { current.close(); }
  } });
  assert.equal(pass.skipped, false);
  assert.equal(pass.last_sequence, 2);
  assert.equal(w.query('SELECT status FROM t3_turn_item_facts'), 'failed');
});

test('canary reconciles count and timestamp drift, and verification checks unchanged payload clocks', t => {
  const w = world(t);
  w.seed(2, 2);
  w.ingest();
  const hour = new Date(+now + 60 * minute);
  w.db.exec(`UPDATE ${t3}thread_item_counts SET item_count=7 WHERE thread_id='t1';
    UPDATE ${t3}threads SET updated_at='${hour.toISOString()}' WHERE thread_id='t2';
    UPDATE ${t3}turn_items SET status='failed' WHERE turn_item_id='t2:1'`);
  assert.equal(w.ingest({ now: hour }).last_sequence, 1);
  assert.equal(w.query("SELECT status FROM t3_turn_item_facts WHERE turn_item_id='t2:1'"), 'failed');
  assert.equal(w.query("SELECT failures FROM t3_thread_verify WHERE thread_id='t1'"), 1);
  const coverage = readStoreCoverage(w.env, undefined, { now: +hour + 61 * minute, sources: ['t3'] }).t3;
  assert.equal(coverage.state, 'incomplete');
  assert.equal(coverage.pending_reconcile, 1);
  assert.equal(coverage.canary_age, 61 * minute);
  assert.equal(coverage.canary_mismatches, 2);
  w.db.exec(`UPDATE ${t3}thread_item_counts SET item_count=2 WHERE thread_id='t1';
     UPDATE ${t3}turn_items SET payload_json='{"toolName":"new.tool"}' WHERE turn_item_id='t2:1'`);
  w.amend('UPDATE t3_source_state SET next_verify_due_at=0');
  w.ingest({ now: new Date(+hour + minute) });
  assert.equal(w.query("SELECT tool_name FROM t3_turn_item_facts WHERE turn_item_id='t2:1'"), 'mcp__new__tool');
  assert.equal(w.query('SELECT pending_reconcile FROM t3_source_state'), 0);
  w.amend(`UPDATE t3_thread_verify SET verified_at=${+now}; UPDATE t3_source_state SET canary_at='${new Date(+now + 36 * 60 * minute).toISOString()}'`);
  const status = offset => readStoreCoverage(w.env, undefined, { now: +now + offset * 60 * minute, sources: ['t3'] }).state;
  assert.equal(status(36), 'ok');
  assert.equal(status(36.01), 'stale');
});

test('a known pending capture is hidden from the default tool reader immediately', t => {
  const w = world(t);
  const fresh = new Date();
  w.seed(1, 1);
  w.ingest({ now: fresh });
  assert.equal(readFreshToolRows(w.env).length, 1);
  w.db.exec(`UPDATE ${t3}thread_item_counts SET item_count=7 WHERE thread_id='t1'`);
  w.append('t1');
  w.ingest({ now: fresh });
  assert.equal(w.query('SELECT pending_reconcile FROM t3_source_state'), 1);
  assert.equal(readStoreCoverage(w.env, undefined, { now: +fresh, sources: ['t3'] }).state, 'ok');
  assert.equal(readFreshToolRows(w.env), null);
});

test('replacement refuses differing ids, keeps equal facts, and inode replacement interrupts a capture', t => {
  const w = world(t);
  w.seed(2, 1);
  w.ingest();
  const before = w.query("SELECT digest FROM t3_turn_item_facts WHERE turn_item_id='t1:1'");
  const equal = w.query("SELECT digest FROM t3_turn_item_facts WHERE turn_item_id='t2:1'");
  w.append('t1');
  const replacement = join(w.root, 'replacement.sqlite');
  w.db.prepare('VACUUM INTO ?').run(replacement);
  const db = new DatabaseSync(replacement);
  db.exec(`UPDATE ${t3}turn_items SET status='failed' WHERE turn_item_id='t1:1'`);
  db.close();
  assert.throws(() => w.ingest({ beforeCommit() { renameSync(replacement, w.path); } }), /source path changed/);
  assert.equal(w.query('SELECT last_sequence FROM ingest_cursors'), 1);
  for (const suffix of ['-wal', '-shm']) rmSync(w.path + suffix, { force: true });
  w.ingest();
  assert.equal(w.query("SELECT digest FROM t3_turn_item_facts WHERE turn_item_id='t1:1'"), before);
  assert.equal(w.query("SELECT digest FROM t3_turn_item_facts WHERE turn_item_id='t2:1'"), equal);
  assert.equal(w.query('SELECT count(*) FROM t3_conflicts'), 1);
  assert.equal(readStoreCoverage(w.env, undefined, { now: +now, sources: ['t3'] }).state, 'incomplete');
  const current = new DatabaseSync(w.path);
  try {
    current.exec(`UPDATE ${t3}turn_items SET status='completed' WHERE turn_item_id='t1:1';
      UPDATE ${t3}turn_items SET status='failed' WHERE turn_item_id='t2:1';
      INSERT INTO orchestration_events
        (event_id,aggregate_kind,stream_id,stream_version,event_type,occurred_at,actor_kind,payload_json,metadata_json,application_event_version)
      VALUES ('reconcile','thread','t1',3,'turn-item.updated','${now.toISOString()}','system','{}','{}',2),
        ('update','thread','t2',1,'turn-item.updated','${now.toISOString()}','system','{}','{}',2);
      UPDATE ${t3}metadata SET last_sequence=4`);
  } finally { current.close(); }
  assert.equal(w.ingest().last_sequence, 4);
  assert.equal(w.query("SELECT status FROM t3_turn_item_facts WHERE turn_item_id='t2:1'"), 'failed');
  assert.equal(w.query('SELECT count(*) FROM t3_conflicts'), 0);
  assert.equal(readStoreCoverage(w.env, undefined, { now: +now, sources: ['t3'] }).state, 'ok');
});

test('loss of the open-item cache is repaired and archive proof rejects changed facts', t => {
  const w = world(t);
  w.seed(1, 2);
  w.db.exec(`UPDATE ${t3}turn_items SET status='running' WHERE turn_item_id='t1:1'`);
  w.ingest();
  for (const lose of ['DELETE FROM t3_open_turn_items', 'DROP TABLE t3_open_turn_items']) {
    w.amend(lose);
    assert.equal(w.ingest().skipped, false);
    assert.equal(w.query('SELECT count(*) FROM t3_open_turn_items'), 1);
  }
  w.db.exec(`UPDATE ${t3}turn_items SET status='completed' WHERE turn_item_id='t1:1'`);
  w.append('t1');
  w.ingest();
  const tele = new DatabaseSync(w.store);
  try {
    assert.equal(verifyThreadArchived(tele, w.db, 't1').ok, true);
    tele.exec("UPDATE t3_turn_item_facts SET digest='changed'");
    assert.equal(verifyThreadArchived(tele, w.db, 't1').ok, false);
  } finally { tele.close(); }
});

for (const n of [7000, 20_000]) {
  test(`rolling verification covers ${n} threads within 24 hours with missed ticks`, t => {
    const w = world(t);
    w.seed(n, 2);
    w.ingest();
    w.amend("UPDATE t3_thread_verify SET verified_at=NULL,due_at=0 WHERE thread_id='t1'");
    w.amend('UPDATE t3_source_state SET next_verify_due_at=0');
    w.ingest({ now: new Date(+now + 15 * minute) });
    assert.equal(w.query("SELECT verified_at FROM t3_thread_verify WHERE thread_id='t1'"), +now + 15 * minute);
    let random = 211;
    for (let tick = 2; tick < 96; tick++) {
      random = (Math.imul(random, 1664525) + 1013904223) >>> 0;
      if (random >>> 30 === 0) continue;
      w.ingest({ now: new Date(+now + tick * 15 * minute) });
    }
    assert.equal(w.query(`SELECT count(*) FROM t3_thread_verify WHERE verified_at<=${+now} OR verified_at IS NULL`), 0);
  });
}
