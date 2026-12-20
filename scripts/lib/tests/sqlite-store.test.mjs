// Promise: the three databases are created, migrated once, opened safely and stay isolated.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { chmodSync, copyFileSync, existsSync, mkdirSync, readdirSync, readFileSync, statSync, symlinkSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { DatabaseSync } from 'node:sqlite';
import { makeTmpDir } from '../test-tmpdir.mjs';
import { SCHEMAS, headVersion, migrate, migrations, openStore, verifyStore } from '../sqlite-store.mjs';
import { migrate as migrateLiveState } from '../../state/db.mjs';

const FILES = { state: 'state-fixture.db', review: 'review-fixture.db', telemetry: 'telemetry-fixture.db' };
const BUSY = { state: 10000, review: 5000, telemetry: 3000 };
const AUTO_VACUUM = { state: 0, review: 2, telemetry: 2 };
const HEAD = { state: 5, review: 2, telemetry: 9 };
const TABLE_COUNT = { state: 39, review: 11, telemetry: 35 };
const FLOOR = { state: '2', review: '1', telemetry: '1' };
const NEW_TABLES = {
  state: ['imports', 'leases', 'obligation_corrections', 'obligation_payloads', 'obligation_seq', 'obligations',
    'release_chains', 'release_lines', 'version_writes', 'version_writes_file'],
  review: ['imports', 'judge_verdicts', 'ledger', 'ledger_archive', 'ledger_archive_files', 'marker_clears', 'meta',
    'round_decisions', 'round_history', 'round_history_findings', 'round_history_heads'],
  telemetry: ['eval_runs', 'failure_routes', 'guard_events', 'hook_chains', 'hook_run_members', 'hook_runs', 'imports',
    'leg_digests', 'leg_failures', 'meta', 'ops_facts', 'route_facts', 'suite_runs', 'usage_ticket'],
};
const CONTROL_TABLES = new Set(['meta', 'imports']);

let standIn;
function authorityStandIn() {
  standIn ??= fixtureDir('authority', { '002-authority.sql': AUTHORITY_2 });
  return standIn;
}
function full(schema) {
  if (!Object.hasOwn(FILES, schema)) return undefined;
  const dirs = [...SCHEMAS[schema].dirs, `storage/schema-staged/${schema}`];
  return schema === 'state' ? [...dirs, authorityStandIn()] : dirs;
}
const open = (file, { schema, mode }) => openStore(file, { schema, mode, dirs: full(schema) });
const root = () => makeTmpDir('sqlite-store-');
const pathOf = (dir, schema) => join(dir, FILES[schema]);
const one = (db, sql, ...args) => Object.values(db.prepare(sql).get(...args))[0];
const tables = (db) => db.prepare("SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%' ORDER BY name")
  .all().map((r) => r.name);
const schemaText = (db) => db.prepare('SELECT type, name, sql FROM sqlite_master ORDER BY type, name').all()
  .map((r) => `${r.type} ${r.name} ${r.sql}`).join('\n');
const meta = (db) => Object.fromEntries(db.prepare('SELECT key, value FROM meta').all().map((r) => [r.key, r.value]));

function createAll(dir) {
  const dbs = {};
  for (const schema of Object.keys(FILES)) dbs[schema] = open(pathOf(dir, schema), { schema, mode: 'create' });
  return dbs;
}
const closeAll = (dbs) => Object.values(dbs).forEach((db) => db.close());

function stateEvent(db) {
  db.exec(`INSERT INTO event_kinds(kind, since_schema, owner, doc) VALUES ('test.kind', 1, 'test', 'fixture')
    ON CONFLICT(kind) DO NOTHING`);
  const n = one(db, 'SELECT count(*) FROM events') + 1;
  db.prepare(`INSERT INTO events(ts, kind, subject, actor, actor_role, trust, source, host, body, prev, hash)
    VALUES ('2026-12-19T00:00:00Z', 'test.kind', 's', 'a', 'system', 'system', 'test', 'h', '{}', 'p', ?)`).run(`hash-${n}`);
  return one(db, 'SELECT max(id) FROM events');
}

test('creates the state, review and telemetry databases with every table of their schemas', () => {
  const dir = root();
  const dbs = createAll(dir);
  for (const [schema, db] of Object.entries(dbs)) {
    assert.ok(existsSync(pathOf(dir, schema)), `${schema} file exists`);
    const names = tables(db);
    assert.equal(names.length, TABLE_COUNT[schema], `${schema} table count: ${names.join(' ')}`);
    for (const t of NEW_TABLES[schema]) assert.ok(names.includes(t), `${schema} has ${t}`);
    assert.equal(headVersion(schema, full(schema)), HEAD[schema]);
    assert.equal(one(db, 'PRAGMA user_version'), HEAD[schema], `${schema} user_version`);
    const m = meta(db);
    assert.equal(m.schema_version, String(HEAD[schema]), `${schema} schema_version`);
    assert.equal(m.min_reader, FLOOR[schema], `${schema} min_reader`);
    assert.equal(m.min_writer, FLOOR[schema], `${schema} min_writer`);
    assert.deepEqual(verifyStore(db), { integrity: ['ok'], foreignKeyViolations: [], ok: true }, `${schema} verifies`);
  }
  assert.equal(meta(dbs.state).writer_min_version, meta(dbs.state).min_writer, "state keeps 8527's writer_min_version");
  assert.equal(meta(dbs.review).writer_min_version, undefined);
  for (const gone of ['alert_sentinels', 'verify_checks']) assert.ok(!tables(dbs.review).includes(gone), `review has no ${gone}`);
  const views = dbs.review.prepare("SELECT name FROM sqlite_master WHERE type = 'view' ORDER BY name").all().map((r) => r.name);
  assert.deepEqual(views, ['v_amends', 'v_comment_reviews', 'v_findings']);
  closeAll(dbs);
});

test('every created or write connection runs WAL, foreign keys, synchronous FULL and its busy_timeout', () => {
  const dir = root();
  closeAll(createAll(dir));
  for (const schema of Object.keys(FILES)) {
    for (const mode of ['create', 'write']) {
      const db = open(pathOf(dir, schema), { schema, mode });
      assert.equal(one(db, 'PRAGMA journal_mode'), 'wal', `${schema} ${mode} journal_mode`);
      assert.equal(one(db, 'PRAGMA foreign_keys'), 1, `${schema} ${mode} foreign_keys`);
      assert.equal(one(db, 'PRAGMA synchronous'), 2, `${schema} ${mode} synchronous`);
      assert.equal(one(db, 'PRAGMA busy_timeout'), BUSY[schema], `${schema} ${mode} busy_timeout`);
      assert.equal(one(db, 'PRAGMA auto_vacuum'), AUTO_VACUUM[schema], `${schema} ${mode} auto_vacuum`);
      db.close();
    }
  }
});

test('foreign keys refuse orphans in state and telemetry, and a cascade removes hook run members', () => {
  const dir = root();
  const { state, telemetry, review } = createAll(dir);
  const fk = /FOREIGN KEY constraint failed/;
  assert.throws(() => state.exec(`INSERT INTO obligations(bucket, id, kind, title, state, opened_at, row_json, event_id)
    VALUES ('b', 'o1', 'step', 't', 'open', 'now', '{}', 999)`), fk);
  assert.throws(() => state.exec(`INSERT INTO imports(store, epoch, source_sha256, rows, equal, archive, station, at, kind, event_id)
    VALUES ('owed:b', 1, 'none', 0, 1, 'none', 'st', 'now', 'empty', 999)`), fk);
  const ev = stateEvent(state);
  state.prepare(`INSERT INTO obligations(bucket, id, kind, title, state, opened_at, row_json, event_id)
    VALUES ('b', 'o1', 'step', 't', 'open', 'now', '{}', ?)`).run(ev);
  assert.throws(() => state.prepare(`INSERT INTO obligation_corrections(bucket, id, seq, row_json, event_id)
    VALUES ('b', 'o9', 1, '{}', ?)`).run(ev), fk);
  state.prepare(`INSERT INTO obligation_corrections(bucket, id, seq, row_json, event_id) VALUES ('b', 'o1', 1, '{}', ?)`).run(ev);
  assert.throws(() => state.prepare(`INSERT INTO obligations(bucket, id, kind, title, state, opened_at, row_json, payload_sha256, event_id)
    VALUES ('b', 'o2', 'step', 't', 'open', 'now', '{}', 'missing', ?)`).run(ev), fk);
  assert.throws(() => state.prepare(`INSERT INTO release_lines(version, file, seq, line, event_id)
    VALUES ('v1.1.3', 'requests', 1, x'7b7d', ?)`).run(ev), fk);
  assert.throws(() => state.exec("INSERT INTO obligations(bucket, id, kind, title, state, opened_at, row_json, event_id) VALUES ('b', 'x1', 'step', 't', 'open', 'now', '{}', 1)"),
    /CHECK constraint failed/, 'obligation ids are o<digits>');

  assert.throws(() => telemetry.exec(`INSERT INTO hook_runs(ts, day, harness, event, engine, engine_version, verdict,
    exit_code, elapsed_ms, slow, chain_sha, member_ms, member_outcome)
    VALUES ('t', 'd', 'claude', 'PreToolUse', 'node', '1', 'allow', 0, 1, 0, 'nochain', '[]', 'a')`), fk);
  assert.throws(() => telemetry.exec(`INSERT INTO hook_run_members(run_id, ord) VALUES (42, 0)`), fk);
  telemetry.exec(`INSERT INTO hook_chains(chain_sha, members) VALUES ('c1', '["a"]')`);
  telemetry.exec(`INSERT INTO hook_runs(id, ts, day, harness, event, engine, engine_version, verdict, exit_code, elapsed_ms,
    slow, chain_sha, member_ms, member_outcome)
    VALUES (1, 't', 'd', 'claude', 'PreToolUse', 'node', '1', 'allow', 0, 1, 0, 'c1', '[1]', 'a')`);
  telemetry.exec('INSERT INTO hook_run_members(run_id, ord) VALUES (1, 0)');
  telemetry.exec('DELETE FROM hook_runs WHERE id = 1');
  assert.equal(one(telemetry, 'SELECT count(*) FROM hook_run_members'), 0, 'ON DELETE CASCADE');
  assert.throws(() => telemetry.exec(`INSERT INTO ops_facts(ts, day, source, row_sha256, body) VALUES ('t', 'd', 'nope', 's', '{}')`),
    /CHECK constraint failed/);
  assert.throws(() => review.exec(`INSERT INTO ledger(kind, ts, body) VALUES ('finding', NULL, '{}')`), /CHECK constraint failed/);
  review.exec(`INSERT INTO ledger(kind, ts, body) VALUES ('lineage', NULL, '{}')`);
  assert.throws(() => review.exec(`INSERT INTO ledger(kind, ts, head, body) VALUES ('finding', 't', 'short', '{}')`), /CHECK constraint failed/);

  for (const db of [state, telemetry, review]) assert.equal(verifyStore(db).ok, true);
  for (const db of [state, telemetry, review]) db.close();
});

test('foreign_key_check reports an orphan that a connection without foreign keys let in', () => {
  const dir = root();
  closeAll(createAll(dir));
  const raw = new DatabaseSync(pathOf(dir, 'telemetry'), { enableForeignKeyConstraints: false });
  raw.exec('PRAGMA foreign_keys = OFF');
  raw.exec('INSERT INTO hook_run_members(run_id, ord) VALUES (77, 0)');
  raw.close();
  const db = open(pathOf(dir, 'telemetry'), { schema: 'telemetry', mode: 'read' });
  const result = verifyStore(db);
  assert.equal(result.ok, false);
  assert.deepEqual(result.integrity, ['ok']);
  assert.equal(result.foreignKeyViolations.length, 1);
  assert.equal(result.foreignKeyViolations[0].table, 'hook_run_members');
  db.close();
});

test('re-opening with create applies nothing and leaves every schema byte for byte', () => {
  const dir = root();
  const first = createAll(dir);
  const before = Object.fromEntries(Object.entries(first).map(([s, db]) => [s, schemaText(db)]));
  first.review.exec(`INSERT INTO ledger(kind, ts, body) VALUES ('finding', 't', '{"a":1}')`);
  closeAll(first);
  const again = createAll(dir);
  for (const [schema, db] of Object.entries(again)) {
    assert.deepEqual(migrate(db, schema, full(schema)), [], `${schema} has nothing pending`);
    assert.equal(schemaText(db), before[schema], `${schema} schema unchanged`);
    assert.equal(one(db, 'PRAGMA user_version'), HEAD[schema]);
  }
  assert.equal(one(again.review, 'SELECT count(*) FROM ledger'), 1, 'rows survive a re-open');
  closeAll(again);
});

test('create refuses to upgrade a live state database and leaves it untouched', () => {
  const file = pathOf(root(), 'state');
  const raw = new DatabaseSync(file);
  raw.exec(migrations('state')[0].sql);
  raw.exec("INSERT INTO meta(key, value) VALUES ('schema_version', '1')");
  raw.close();
  const before = readFileSync(file);
  assert.throws(() => open(file, { schema: 'state', mode: 'create' }),
    (e) => e.code === 'unmigrated' && /db\.mjs/.test(e.message));
  assert.deepEqual(readFileSync(file), before, 'the refused file is byte for byte unchanged');
});

test('write and read opens never create a file and refuse an unmigrated or too-new database', () => {
  const dir = root();
  for (const schema of Object.keys(FILES)) {
    for (const mode of ['write', 'read']) {
      assert.throws(() => open(pathOf(dir, schema), { schema, mode }), (e) => e.code === 'unavailable');
      assert.equal(existsSync(pathOf(dir, schema)), false, `${mode} did not create ${schema}`);
    }
  }
  closeAll(createAll(dir));
  const raw = new DatabaseSync(pathOf(dir, 'review'));
  raw.exec("UPDATE meta SET value = '1' WHERE key = 'schema_version'; PRAGMA user_version = 1");
  raw.close();
  assert.throws(() => open(pathOf(dir, 'review'), { schema: 'review', mode: 'write' }), (e) => e.code === 'unmigrated');
  const reader = open(pathOf(dir, 'review'), { schema: 'review', mode: 'read' });
  assert.equal(one(reader, 'PRAGMA user_version'), 1, 'a read open never migrates');
  reader.close();
  const up = new DatabaseSync(pathOf(dir, 'review'));
  up.exec("UPDATE meta SET value = '2' WHERE key = 'schema_version'; PRAGMA user_version = 2");
  open(pathOf(dir, 'review'), { schema: 'review', mode: 'write' }).close();
  up.exec("UPDATE meta SET value = '99' WHERE key = 'min_writer'");
  up.close();
  assert.throws(() => open(pathOf(dir, 'review'), { schema: 'review', mode: 'write' }), (e) => e.code === 'schema-too-new');
  open(pathOf(dir, 'review'), { schema: 'review', mode: 'read' }).close();
  const raw2 = new DatabaseSync(pathOf(dir, 'review'));
  raw2.exec("UPDATE meta SET value = '99' WHERE key = 'min_reader'");
  raw2.close();
  assert.throws(() => open(pathOf(dir, 'review'), { schema: 'review', mode: 'read' }), (e) => e.code === 'schema-too-new');
  const raw3 = new DatabaseSync(pathOf(dir, 'telemetry'));
  raw3.exec("DELETE FROM meta WHERE key = 'min_reader'");
  raw3.close();
  assert.throws(() => open(pathOf(dir, 'telemetry'), { schema: 'telemetry', mode: 'read' }), (e) => e.code === 'unavailable');
});

test('a read-only open reads and verifies but refuses every write', () => {
  const dir = root();
  closeAll(createAll(dir));
  for (const schema of Object.keys(FILES)) {
    const db = open(pathOf(dir, schema), { schema, mode: 'read' });
    assert.equal(one(db, 'PRAGMA query_only'), 1);
    assert.equal(one(db, 'PRAGMA foreign_keys'), 1);
    assert.equal(one(db, 'PRAGMA busy_timeout'), BUSY[schema]);
    assert.equal(verifyStore(db).ok, true);
    assert.equal(tables(db).length, TABLE_COUNT[schema]);
    assert.throws(() => db.exec(`INSERT INTO meta(key, value) VALUES ('x', 'y')`), /readonly|read-only|query_only/i);
    db.close();
  }
});

test('the three databases share no table but their own meta and imports, and a write stays in its file', () => {
  const dir = root();
  const dbs = createAll(dir);
  const names = Object.fromEntries(Object.entries(dbs).map(([s, db]) => [s, new Set(tables(db))]));
  for (const [a, b] of [['state', 'review'], ['state', 'telemetry'], ['review', 'telemetry']]) {
    const shared = [...names[a]].filter((t) => names[b].has(t));
    assert.deepEqual(shared.filter((t) => !CONTROL_TABLES.has(t)), [], `${a} and ${b} share no mutable table`);
  }
  for (const db of Object.values(dbs)) {
    assert.deepEqual(db.prepare('PRAGMA database_list').all().map((r) => r.name), ['main'], 'no attached database');
  }
  dbs.review.exec(`INSERT INTO imports(store, epoch, source_sha256, rows, equal, archive, station, at)
    VALUES ('review-ledger', 1, 'none', 0, 1, 'none', 'st', 'now')`);
  dbs.telemetry.exec(`INSERT INTO meta(key, value) VALUES ('cutover:hook-runs', '1:now')`);
  assert.equal(one(dbs.state, 'SELECT count(*) FROM imports'), 0);
  assert.equal(one(dbs.telemetry, 'SELECT count(*) FROM imports'), 0);
  assert.equal(one(dbs.review, "SELECT count(*) FROM meta WHERE key LIKE 'cutover:%'"), 0);
  assert.equal(one(dbs.state, "SELECT count(*) FROM meta WHERE key LIKE 'cutover:%'"), 0);
  closeAll(dbs);
  for (const schema of Object.keys(FILES)) {
    const db = open(pathOf(dir, schema), { schema, mode: 'read' });
    assert.equal(verifyStore(db).ok, true, `${schema} verifies read-only after the others were written`);
    db.close();
  }
});

test('in WAL a reader reads while a writer holds BEGIN IMMEDIATE', () => {
  const dir = root();
  closeAll(createAll(dir));
  const writer = open(pathOf(dir, 'review'), { schema: 'review', mode: 'write' });
  const reader = open(pathOf(dir, 'review'), { schema: 'review', mode: 'read' });
  writer.exec('BEGIN IMMEDIATE');
  writer.exec(`INSERT INTO ledger(kind, ts, body) VALUES ('finding', 't', '{}')`);
  assert.equal(one(reader, 'SELECT count(*) FROM ledger'), 0, 'the reader sees the last commit');
  writer.exec('COMMIT');
  assert.equal(one(reader, 'SELECT count(*) FROM ledger'), 1);
  writer.close();
  reader.close();
});

test('a failing migration rolls back whole; a duplicate number is refused', () => {
  const dir = root();
  const fixtures = join(dir, 'schema');
  mkdirSync(join(fixtures, 'bad'), { recursive: true });
  mkdirSync(join(fixtures, 'dup'), { recursive: true });
  writeFileSync(join(fixtures, 'bad', '001-v1.sql'), '-- min_reader: 1\n-- min_writer: 1\nCREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT NOT NULL);\nCREATE TABLE a(x);\n');
  writeFileSync(join(fixtures, 'bad', '002-broken.sql'), 'CREATE TABLE b(x);\nCREATE TABLE a(x);\n');
  writeFileSync(join(fixtures, 'dup', '001-one.sql'), 'CREATE TABLE a(x);\n');
  writeFileSync(join(fixtures, 'dup', '001-two.sql'), 'CREATE TABLE b(x);\n');
  SCHEMAS.fixtureBad = { dirs: [join(fixtures, 'bad')], busyMs: 100, autoVacuum: null, writerMinKey: false };
  SCHEMAS.fixtureDup = { dirs: [join(fixtures, 'dup')], busyMs: 100, autoVacuum: null, writerMinKey: false };
  try {
    const file = join(dir, 'bad.db');
    assert.throws(() => open(file, { schema: 'fixtureBad', mode: 'create' }), /already exists/);
    const db = new DatabaseSync(file);
    assert.deepEqual(tables(db), [], 'nothing of 001 or 002 survives');
    assert.equal(one(db, 'PRAGMA user_version'), 0);
    db.close();
    assert.throws(() => migrations('fixtureDup'), (e) => e.code === 'duplicate-migration');
    assert.throws(() => open(join(dir, 'x.db'), { schema: 'nope', mode: 'create' }), (e) => e.code === 'unknown-schema');
  } finally {
    delete SCHEMAS.fixtureBad;
    delete SCHEMAS.fixtureDup;
  }
});

test('default openers read the canonical directories only; staged files are reached by none of them', () => {
  const canonical = { state: ['001-v1.sql'], review: ['001-v1.sql'] };
  for (const [schema, files] of Object.entries(canonical)) assert.deepEqual(migrations(schema).map((m) => m.file), files, schema);
  assert.deepEqual(migrations('telemetry').map((m) => m.n), [1, 2, 3, 4, 5]);
  const staged = {
    state: ['003-obligations.sql', '004-leases.sql', '005-release-decisions.sql'],
    review: ['002-gate-state.sql'],
    telemetry: ['006-tool-health.sql', '007-usage-suite.sql', '008-eval-runs.sql', '009-ops-facts.sql'],
  };
  for (const [schema, files] of Object.entries(staged)) {
    const dir = fileURLToPath(new URL(`../../storage/schema-staged/${schema}/`, import.meta.url));
    assert.deepEqual(readdirSync(dir).sort(), files, `${schema} staged`);
    for (const file of files) {
      for (const d of SCHEMAS[schema].dirs) {
        assert.equal(existsSync(fileURLToPath(new URL(`../../${d}/${file}`, import.meta.url))), false, `${file} is not in ${d}`);
      }
    }
  }
});

test('canonical review and telemetry open at their own head; canonical state has no floor rows yet', () => {
  const dir = root();
  for (const schema of ['review', 'telemetry']) {
    openStore(pathOf(dir, schema), { schema, mode: 'create' }).close();
    for (const mode of ['create', 'write', 'read']) openStore(pathOf(dir, schema), { schema, mode }).close();
  }
  const state = openStore(pathOf(dir, 'state'), { schema: 'state', mode: 'create' });
  assert.equal(one(state, "SELECT value FROM meta WHERE key = 'schema_version'"), '1');
  state.close();
  openStore(pathOf(dir, 'state'), { schema: 'state', mode: 'create' }).close();
  for (const mode of ['write', 'read']) {
    assert.throws(() => openStore(pathOf(dir, 'state'), { schema: 'state', mode }), (e) => e.code === 'unavailable', mode);
  }
});

function fixtureDir(name, files) {
  const dir = join(root(), name);
  mkdirSync(dir);
  for (const [file, sql] of Object.entries(files)) writeFileSync(join(dir, file), sql);
  return dir;
}

const META_SQL = '-- min_reader: 1\n-- min_writer: 1\nCREATE TABLE meta(key TEXT PRIMARY KEY, value TEXT NOT NULL);\n';

test('a migration SQLite already rolled back reports its own error, not the failed ROLLBACK', () => {
  const dir = fixtureDir('auto', {
    '001-v1.sql': `${META_SQL}CREATE TABLE a(x UNIQUE);\nINSERT INTO a VALUES (1);\nINSERT OR ROLLBACK INTO a VALUES (1);\n`,
  });
  SCHEMAS.fixtureAuto = { dirs: [dir], busyMs: 100, autoVacuum: null, writerMinKey: false };
  try {
    assert.throws(() => open(join(dir, 'auto.db'), { schema: 'fixtureAuto', mode: 'create' }), /UNIQUE constraint failed/);
  } finally {
    delete SCHEMAS.fixtureAuto;
  }
});

test('state.migrate history of the canonical files is db.mjs\'s own', () => {
  const db = open(pathOf(root(), 'state'), { schema: 'state', mode: 'create' });
  const events = db.prepare("SELECT body FROM events WHERE kind = 'state.migrate' ORDER BY id").all().map((r) => JSON.parse(r.body));
  assert.deepEqual(events.map((b) => [b.from, b.to, b.file]), [[0, 1, '001-v1.sql']]);
  assert.equal(meta(db).source, 'files', 'the state.migrate reducer seeds meta');
  db.close();
});

const AUTHORITY_2 = '-- writer_min_version: 2\n-- min_reader: 2\n-- min_writer: 2\nCREATE TABLE IF NOT EXISTS meta(key TEXT PRIMARY KEY, value TEXT NOT NULL);\n';
const scripts = (path) => fileURLToPath(new URL(`../../${path}`, import.meta.url));
const FLOORS_2 = { schema_version: '3', writer_min_version: '2', min_reader: '2', min_writer: '2' };
const floorsOf = (db) => Object.fromEntries(Object.keys(FLOORS_2).map((k) => [k, meta(db)[k]]));

test('the staged state files cannot be applied over the missing migration 2', () => {
  const dirs = [...SCHEMAS.state.dirs, 'storage/schema-staged/state'];
  assert.throws(() => openStore(pathOf(root(), 'state'), { schema: 'state', mode: 'create', dirs }), (e) => e.code === 'migration-gap');
});

test('001 to 002 to 003 ends at floor 2 under the state runner and under openStore create', () => {
  const chain = fixtureDir('chain', { '002-authority.sql': AUTHORITY_2 });
  copyFileSync(scripts('state/schema/001-v1.sql'), join(chain, '001-v1.sql'));
  copyFileSync(scripts('storage/schema-staged/state/003-obligations.sql'), join(chain, '003-obligations.sql'));
  const created = openStore(join(root(), 'new.db'), { schema: 'state', mode: 'create', dirs: [chain] });
  assert.deepEqual(floorsOf(created), FLOORS_2, 'openStore create');
  created.close();

  const live = openStore(join(root(), 'live.db'), { schema: 'state', mode: 'create' });
  assert.deepEqual(migrateLiveState(live, { dir: chain }).applied, ['002-authority.sql', '003-obligations.sql']);
  assert.deepEqual(floorsOf(live), FLOORS_2, 'the state runner');
  writeFileSync(join(chain, '004-low.sql'), '-- writer_min_version: 1\n-- min_reader: 1\n-- min_writer: 1\nCREATE TABLE low(x);\n');
  assert.deepEqual(migrateLiveState(live, { dir: chain }).applied, ['004-low.sql']);
  assert.equal(meta(live).writer_min_version, '2', 'the state runner never lowers');
  live.close();
});

test('a run that would lower writer_min_version refuses with FLOOR-WOULD-LOWER and migrates nothing', () => {
  const file = join(root(), 'floor.db');
  const db = openStore(file, { schema: 'state', mode: 'create' });
  db.exec("INSERT INTO meta(key, value) VALUES ('min_writer', '2'), ('min_reader', '2')");
  db.exec("UPDATE meta SET value = '2' WHERE key = 'writer_min_version'");
  const dir = fixtureDir('floor', {
    '001-v1.sql': META_SQL,
    '002-two.sql': 'CREATE TABLE two(x);\n',
    '003-low.sql': '-- min_reader: 1\n-- min_writer: 1\nCREATE TABLE low(x);\n',
  });
  assert.throws(() => migrate(db, 'state', [dir]), (e) => e.code === 'FLOOR-WOULD-LOWER');
  assert.equal(db.isTransaction, false);
  assert.ok(!tables(db).includes('two') && !tables(db).includes('low'), 'the earlier pending file is not applied either');
  assert.equal(meta(db).writer_min_version, '2');
  assert.equal(meta(db).schema_version, '1');
  db.close();
  assert.throws(() => openStore(file, { schema: 'state', mode: 'write', dirs: [dir] }), (e) => e.code === 'FLOOR-WOULD-LOWER');
});

test('an undeclared number gap is refused', () => {
  const gap = fixtureDir('gap', { '001-v1.sql': META_SQL, '003-c.sql': 'CREATE TABLE c(x);\n' });
  SCHEMAS.fixtureGap = { dirs: [gap], busyMs: 100, autoVacuum: null, writerMinKey: false };
  try {
    assert.throws(() => migrations('fixtureGap'), (e) => e.code === 'migration-gap');
  } finally {
    delete SCHEMAS.fixtureGap;
  }
});

test('create refuses to upgrade a live review or telemetry database', () => {
  for (const schema of ['review', 'telemetry']) {
    const file = pathOf(root(), schema);
    const raw = new DatabaseSync(file);
    raw.exec('PRAGMA user_version = 1');
    raw.close();
    const before = readFileSync(file);
    assert.throws(() => open(file, { schema, mode: 'create' }), (e) => e.code === 'unmigrated', schema);
    assert.deepEqual(readFileSync(file), before, `${schema} is untouched`);
  }
});

test('create over an empty file left behind by an interrupted create still sets auto_vacuum', () => {
  for (const schema of ['review', 'telemetry']) {
    const file = pathOf(root(), schema);
    writeFileSync(file, '');
    const db = openStore(file, { schema, mode: 'create' });
    assert.equal(one(db, 'PRAGMA auto_vacuum'), 2, schema);
    db.close();
  }
});

test('an open refuses a symlink or a file others can write, and creates with mode 0600', () => {
  const dir = root();
  const real = pathOf(dir, 'review');
  openStore(real, { schema: 'review', mode: 'create' }).close();
  assert.equal(statSync(real).mode & 0o777, 0o600);
  const link = join(dir, 'link.db');
  symlinkSync(real, link);
  for (const mode of ['create', 'write', 'read']) {
    assert.throws(() => openStore(link, { schema: 'review', mode }), (e) => e.code === 'unsafe-file', `symlink ${mode}`);
  }
  chmodSync(real, 0o622);
  assert.throws(() => openStore(real, { schema: 'review', mode: 'write' }), (e) => e.code === 'unsafe-file');
});

test('a state writer cannot replace an event past the append-only triggers', () => {
  const file = pathOf(root(), 'state');
  open(file, { schema: 'state', mode: 'create' }).close();
  const db = open(file, { schema: 'state', mode: 'write' });
  assert.equal(one(db, 'PRAGMA recursive_triggers'), 1);
  const id = stateEvent(db);
  assert.throws(() => db.exec(`INSERT OR REPLACE INTO events SELECT * FROM events WHERE id = ${id}`), /append-only/);
  db.close();
});
