// Promise: The UI read model comes only from the telemetry store: it survives source loss, says stale/missing/incomplete, and never creates the store or reads a source.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { DatabaseSync } from 'node:sqlite';
import { openTelemetryWriter } from '../db.mjs';
import { ingestJsonl } from '../ingest-jsonl.mjs';
import { ingestT3 } from '../ingest-t3.mjs';
import { readFreshToolRows, readLegTrajectoryTelemetry, readPhaseCostTelemetry,readStoreCoverage, readT3ToolTelemetry, uiReadsTelemetry } from '../read.mjs';

const NOW = '2026-12-10T12:00:00.000Z';
const jsonl = rows => rows.map(r => JSON.stringify(r) + '\n').join('');
const WRITERS = { 'usage-records': 'scripts/usage/usage-compute.sh', 'eval-runs': 'scripts/eval/lib/eval_runs.py', 'hook-runs': 'scripts/hooks/run-hook-with-bash.js' };

function world(t) {
  const root = fs.realpathSync(fs.mkdtempSync(join(tmpdir(), 'telemetry-ui-')));
  t.after(() => fs.rmSync(root, { recursive: true, force: true }));
  fs.mkdirSync(join(root, 'home')); fs.mkdirSync(join(root, 'ledgers'));
  const env = { HOME: join(root, 'home'), HIMMEL_TMP_ROOT: root, HIMMEL_TELEMETRY_DB_DIR: join(root, 'telemetry') };
  const paths = {}, rows = [];
  for (const id of Object.keys(WRITERS)) {
    paths[id] = join(root, 'ledgers', id + '.jsonl');
    fs.writeFileSync(paths[id], '', { mode: 0o600 });
    rows.push({ id, default_path: paths[id], writer: WRITERS[id], format: 'jsonl', rotation: 'key-latest-plus-window-zst' });
  }
  const registry = { ledgers: rows };
  const source = join(env.HOME, '.t3', 'userdata', 'statev2.sqlite');
  return { root, env, paths, registry, source,
    append: (id, records) => fs.appendFileSync(paths[id], jsonl(records)),
    ingest: (ledgers, extra = {}) => ingestJsonl(env, { registry, cwd: root, ledgers, now: new Date(), ...extra }),
    amend: sql => { const db = openTelemetryWriter(env, { schema: 2 }); try { db.exec(sql); } finally { db.close(); } } };
}

function t3Source(w, t) {
  fs.mkdirSync(join(w.env.HOME, '.t3', 'userdata'), { recursive: true });
  const db = new DatabaseSync(w.source);
  t.after(() => { if (db.isOpen) db.close(); });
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
    CREATE TABLE orchestration_v2_projection_thread_item_counts(thread_id TEXT PRIMARY KEY, item_count INTEGER);
    INSERT INTO orchestration_events(sequence,event_id,event_type,stream_id) VALUES(1,'create-1','thread.created','t');
    INSERT INTO orchestration_v2_projection_metadata VALUES('thread-projections',2,1,'${NOW}');
    INSERT INTO orchestration_v2_projection_threads VALUES('t','p','${NOW}',NULL,'codex','{"settledAt":"${NOW}","modelSelection":{"model":"m"}}');
    INSERT INTO orchestration_v2_projection_provider_threads VALUES('pt','t','{"nativeThreadRef":{"nativeId":"session"}}');
    INSERT INTO orchestration_v2_projection_turn_items VALUES('i','t',NULL,'pt',1,'command_execution','completed','${NOW}','{}');
    INSERT INTO orchestration_v2_projection_turn_items VALUES('j','t',NULL,'pt',2,'command_execution','failed','${NOW}','{}');
    INSERT INTO orchestration_v2_projection_thread_item_counts VALUES('t',2);
  `);
  return db;
}
const phase = (day, session, name, extra = {}) => ({ kind: 'phase-cost', day, session, parent: null, lane: 'impl', class: 'worker', model: 'claude-sonnet-5-5',
  phase: name, phase_rule: 'r', calls: 2, in: 10, out: 5, cache_read: 3, cc_5m: 0, cc_1h: 0, usd: 0.5, mark: 'counted', ...extra });
const HEALTH = [{ tool: 'Bash', calls: 4, failures: 1, errors: 1, denials: 0, agent: { id: 'main' }, day: '2026-12-09' }];
const leg = (run_id, extra = {}) => ({ v: 1, ts: '2026-12-09T10:00:00Z', kind: 'eval-run', eval: 'leg-trajectory', run_id, status: 'ok', confighash: 'c', lane: 'cloud', model: 'm',
  metrics: { turns: 4 }, meta: { started_ts: Date.parse('2026-12-09T09:00:00Z'), leg: true, profile: 'worker-impl', launch_role: 'worker', tool_health: HEALTH,
    tool_failures: [{ class: 'error/Bash', count: 1, agent: { id: 'main' }, failure: 'error' }], prompt: 'never-stored-body' }, config: { digest_v: 3, profile: 'worker-impl' }, ...extra });
const tuples = rows => rows.map(r => [r.thread, r.tool, r.status, r.n, r.current]).sort();

test('a missing store reads as missing in every source, creates nothing and opens no source', t => {
  const w = world(t);
  const source = t3Source(w, t);
  const before = fs.readFileSync(w.source);
  assert.equal(uiReadsTelemetry({ HIMMEL_UI_READ_MODEL: 'telemetry' }), true);
  assert.equal(uiReadsTelemetry({}), false);
  for (const read of [readT3ToolTelemetry, readPhaseCostTelemetry, readLegTrajectoryTelemetry]) {
    const out = read({ ...w.env, T3CODE_HOME: join(w.env.HOME, '.t3') });
    assert.equal(out.state, 'missing');
    assert.deepEqual(out.rows, []);
  }
  assert.equal(readStoreCoverage(w.env).state, 'missing');
  assert.equal(fs.existsSync(join(w.root, 'telemetry')), false);
  assert.deepEqual(fs.readFileSync(w.source), before);
  source.close();
});

test('phase-cost rows read back from the store, identical after the source ledger is gone', t => {
  const w = world(t);
  w.append('usage-records', [phase('2026-12-09', 's1', 'build'), phase('2026-12-09', 's1', 'build', { calls: 3 }), phase('2026-12-08', 's2', 'judge', { usd: null, mark: 'unpriced' })]);
  w.ingest(['usage-records']);
  const first = readPhaseCostTelemetry(w.env);
  assert.equal(first.state, 'ok');
  assert.deepEqual(first.rows.map(r => [r.day, r.session, r.phase, r.calls, r.usd, r.mark, r.in, r.out]), [
    ['2026-12-08', 's2', 'judge', 2, null, 'unpriced', 10, 5], ['2026-12-09', 's1', 'build', 3, 0.5, 'counted', 10, 5]]);
  assert.equal(first.rows[0].kind, 'phase-cost');
  fs.rmSync(w.paths['usage-records'], { force: true });
  fs.rmSync(w.paths['usage-records'] + '.manifest.json', { force: true });
  const second = readPhaseCostTelemetry(w.env);
  assert.equal(second.state, 'ok');
  assert.deepEqual(second.rows, first.rows);
});

test('a T3 thread deleted at the source stays in lifetime history and leaves current; the store reads the same with the source gone', t => {
  const w = world(t);
  const source = t3Source(w, t);
  ingestT3(w.env, { now: new Date() });
  const live = readT3ToolTelemetry(w.env);
  assert.equal(live.state, 'ok');
  assert.deepEqual(tuples(live.rows), [['t', 'Bash', 'completed', 1, 1], ['t', 'Bash', 'failed', 1, 1]]);
  source.exec(`DELETE FROM orchestration_v2_projection_turn_items; DELETE FROM orchestration_v2_projection_thread_item_counts;
    DELETE FROM orchestration_v2_projection_threads; INSERT INTO orchestration_events(sequence,event_id,event_type,stream_id) VALUES(2,'purge','thread.deleted','t');
    UPDATE orchestration_v2_projection_metadata SET last_sequence=2`);
  ingestT3(w.env, { now: new Date() });
  source.close();
  fs.rmSync(w.source);
  const after = readT3ToolTelemetry(w.env);
  assert.equal(after.state, 'ok');
  assert.deepEqual(tuples(after.rows), [['t', 'Bash', 'completed', 1, 0], ['t', 'Bash', 'failed', 1, 0]]);
  assert.deepEqual(readT3ToolTelemetry(w.env, undefined, { scope: 'current' }).rows, []);
});

test('an old cursor reads stale with its rows kept and its age said; an incomplete cursor withholds rows; a missing ledger is missing', t => {
  const w = world(t);
  w.append('usage-records', [phase('2026-12-09', 's1', 'build')]);
  w.ingest(['usage-records']);
  const fresh = readPhaseCostTelemetry(w.env);
  assert.equal(fresh.state, 'ok');
  assert.equal(fresh.coverage['usage-records'].state, 'ok');
  const later = Date.now() + 3 * 3600_000;
  const stale = readPhaseCostTelemetry(w.env, undefined, { now: later });
  assert.equal(stale.state, 'stale');
  assert.equal(stale.rows.length, 1);
  assert.ok(stale.coverage['usage-records'].age_ms >= 3 * 3600_000 - 1000);
  w.amend('UPDATE jsonl_ingest_cursors SET complete=0');
  const incomplete = readPhaseCostTelemetry(w.env);
  assert.equal(incomplete.state, 'incomplete');
  assert.deepEqual(incomplete.rows, []);
  assert.equal(readLegTrajectoryTelemetry(w.env).state, 'missing');
  assert.equal(readStoreCoverage(w.env).ledgers['eval-runs'].state, 'missing');
});

test('leg-trajectory rows come back whole and in ledger order; text outside the whitelist is never stored; a row ingested before this shape is incomplete', t => {
  const w = world(t);
  w.append('eval-runs', [leg('a'), { v: 1, ts: '2026-12-09T10:00:00Z', kind: 'eval-run', eval: 'lane-quality', status: 'ok', confighash: 'c', metrics: { score: 1 } }, leg('a', { status: 'partial' }), leg('b')]);
  w.ingest(['eval-runs']);
  const out = readLegTrajectoryTelemetry(w.env);
  assert.equal(out.state, 'ok');
  assert.deepEqual(out.rows.map(r => [r.run_id, r.status]), [['a', 'ok'], ['a', 'partial'], ['b', 'ok']]);
  assert.deepEqual(out.rows[0].meta.tool_health, HEALTH);
  assert.equal(out.rows[0].meta.launch_role, 'worker');
  assert.equal(out.rows[0].config.digest_v, 3);
  assert.equal(out.rows[0].lane, 'cloud');
  assert.ok(!JSON.stringify(out.rows).includes('never-stored-body'));
  w.amend(`UPDATE jsonl_occurrence_facts SET data_json=json_remove(data_json,'$.row') WHERE ledger_id='eval-runs' AND ordinal=0`);
  assert.equal(readLegTrajectoryTelemetry(w.env).state, 'incomplete');
});

test('an over-cap leg row is stored capped and the read says how many rows were truncated', t => {
  const w = world(t);
  const long = leg('long');
  long.meta.launch_gap = 'x'.repeat(500);
  w.append('eval-runs', [leg('short'), long]);
  w.ingest(['eval-runs']);
  const out = readLegTrajectoryTelemetry(w.env);
  assert.equal(out.state, 'ok');
  assert.equal(out.truncated, 1);
  assert.equal(out.rows[1].meta.launch_gap.length, 200);
  assert.equal(out.rows[0].truncated, undefined);
});

test('a leg row whose run id or meta key is cut is counted as truncated', t => {
  const w = world(t);
  const longId = leg('a');
  longId.run_id = 'r'.repeat(201);
  const longKey = leg('b');
  longKey.meta.tool_health = { ['k'.repeat(101)]: 1 };
  w.append('eval-runs', [leg('plain'), longId, longKey]);
  w.ingest(['eval-runs']);
  const out = readLegTrajectoryTelemetry(w.env);
  assert.equal(out.state, 'ok');
  assert.equal(out.truncated, 2);
});

test('T3 coverage keeps the canary time that decides freshness apart from the last ingest time', t => {
  const w = world(t);
  const source = t3Source(w, t);
  ingestT3(w.env, { now: new Date() });
  source.close();
  w.amend("UPDATE ingest_cursors SET ingested_at='2026-12-10T12:05:00.000Z' WHERE source='t3'; UPDATE t3_source_state SET canary_at='2026-12-10T12:00:00.000Z', bound_ingested_at='2026-12-10T12:05:00.000Z' WHERE source='t3'");
  const { t3 } = readStoreCoverage(w.env, undefined, { now: Date.parse('2026-12-10T12:06:00.000Z') });
  assert.deepEqual([t3.state, t3.at, t3.ingested_at], ['ok', '2026-12-10T12:00:00.000Z', '2026-12-10T12:05:00.000Z']);
});

test('a store with just T3 ingested reports missing JSONL coverage', t => {
  const w = world(t);
  const source = t3Source(w, t);
  ingestT3(w.env, { now: new Date() });
  source.close();
  assert.equal(readPhaseCostTelemetry(w.env).state, 'missing');
  assert.equal(readT3ToolTelemetry(w.env).state, 'ok');
  assert.equal(readStoreCoverage(w.env).t3.state, 'ok');
});

test('a locked telemetry store does not hold up the freshness check', t => {
  const { env } = world(t);
  fs.mkdirSync(env.HIMMEL_TELEMETRY_DB_DIR, { mode: 0o700 });
  const file = join(env.HIMMEL_TELEMETRY_DB_DIR, 'himmel-telemetry.db');
  const writer = new DatabaseSync(file);
  try {
    fs.chmodSync(file, 0o600);
    writer.exec('CREATE TABLE t(a); BEGIN EXCLUSIVE');
    const started = performance.now();
    assert.equal(readFreshToolRows(env), null);
    assert.ok(performance.now() - started < 1000);
  } finally {
    writer.close();
  }
});
