// Promise: The catalog supports additive upgrades, exact downgrade and the previous binaries.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { chmodSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, rmSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { userInfo } from 'node:os';
import { fileURLToPath } from 'node:url';
import { DatabaseSync } from 'node:sqlite';
import { loadSchemaCatalog, openTelemetryWriter, SCHEMA_CATALOG, SUPPORTED_MAX } from '../db.mjs';
import { ingestJsonl } from '../ingest-jsonl.mjs';
import { ingestT3 } from '../ingest-t3.mjs';
import { readFreshToolRows, readStoreCoverage, readUsageTelemetry, sha, t3SourcePath } from '../read.mjs';

const cli = fileURLToPath(new URL('../telemetry-cli.mjs', import.meta.url));
const repo = fileURLToPath(new URL('../../../', import.meta.url));
const readSchema = readFileSync(new URL('./fixtures/t3-schema.sql', import.meta.url), 'utf8');
const history = ['t3_thread_attrs', 't3_turn_item_facts', 't3_provider_turn_facts', 't3_thread_tool_rollups', 't3_archived_threads',
  'jsonl_occurrence_facts', 'usage_phase_rollups', 'usage_daily_rollups', 'usage_ticket_rollups', 'eval_run_rollups',
  'hook_daily_rollups', 'hook_incident_rollups'];
const version = db => db.prepare('PRAGMA user_version').get().user_version;

function world(t) {
  const parent = process.env.HIMMEL_TMP_ROOT || join(userInfo().homedir, 'himmel_tmp', 'telemetry-tests');
  mkdirSync(parent, { recursive: true, mode: 0o700 });
  const root = realpathSync(mkdtempSync(join(realpathSync(parent), 'catalog-')));
  t.after(() => rmSync(root, { recursive: true, force: true }));
  const env = { PATH: process.env.PATH, HOME: join(root, 'home'), T3CODE_HOME: join(root, 't3'), HIMMEL_TMP_ROOT: root,
    HIMMEL_TELEMETRY_DB_DIR: join(root, 'store'), TMPDIR: join(root, 'tmp'), SQLITE_TMPDIR: join(root, 'tmp') };
  mkdirSync(env.HOME);
  mkdirSync(env.TMPDIR);
  const store = join(env.HIMMEL_TELEMETRY_DB_DIR, 'himmel-telemetry.db');
  return { root, env, store };
}

function tables(db) {
  return Object.fromEntries(db.prepare("SELECT name FROM sqlite_schema WHERE type='table' ORDER BY name").all()
    .map(({ name }) => [name, db.prepare(`PRAGMA table_info(${name})`).all()]));
}

test('the catalog rejects gaps and duplicate versions', t => {
  const { root } = world(t);
  for (const name of ['001-start.sql', '001-start.restore.sql', '003-later.sql', '003-later.restore.sql', '003-later.down.sql']) {
    writeFileSync(join(root, name), '-- fixture');
  }
  assert.throws(() => loadSchemaCatalog(root), /catalog at 2/);
  writeFileSync(join(root, '001-duplicate.sql'), '');
  assert.throws(() => loadSchemaCatalog(root), /duplicate telemetry schema 1/);
});

test('the S1 catalog head is additive and every reader refuses a later version', t => {
  const { env } = world(t);
  const db = openTelemetryWriter(env);
  const v2 = new DatabaseSync(':memory:');
  try {
    assert.equal(version(db), SUPPORTED_MAX);
    assert.equal(SUPPORTED_MAX, 4);
    for (const { up } of SCHEMA_CATALOG.slice(0, 2)) v2.exec(up);
    const before = tables(v2), after = tables(db);
    for (const name of Object.keys(before)) assert.deepEqual(after[name], before[name], name);
    assert.deepEqual(Object.keys(after).filter(name => !(name in before)).sort(),
      ['jsonl_consumed_segments', 'jsonl_ledger_state', 't3_baseline_work', 't3_conflicts', 't3_source_state', 't3_thread_verify']);
    db.exec(`PRAGMA user_version=${SUPPORTED_MAX + 1}`);
  } finally { db.close(); v2.close(); }
  assert.throws(() => openTelemetryWriter(env), /unsupported telemetry schema/);
  assert.equal(readFreshToolRows(env), null);
  const unavailable = { available: false, reason: 'schema-5' };
  assert.deepEqual(readUsageTelemetry(env), unavailable);
  assert.equal(readStoreCoverage(env).reason, unavailable.reason);
});

test('a negative schema version cannot skip the base migrations', t => {
  const { env, store } = world(t);
  mkdirSync(dirname(store), { mode: 0o700 });
  const invalid = new DatabaseSync(store);
  invalid.exec('PRAGMA user_version=-1');
  invalid.close();
  chmodSync(store, 0o600);

  assert.throws(() => openTelemetryWriter(env).close(), /unsupported telemetry schema/);
  const reopened = new DatabaseSync(store, { readOnly: true });
  try {
    assert.equal(version(reopened), -1);
    assert.deepEqual(tables(reopened), {});
  } finally { reopened.close(); }
});

function exec(program, args, env, cwd = repo) {
  const result = spawnSync(program, args, { env, cwd, encoding: 'utf8', maxBuffer: 8 * 1024 * 1024 });
  assert.equal(result.status, 0, result.stderr || result.error?.message);
  return result.stdout;
}

function exportBase(root, env) {
  const base = join(root, 'base');
  mkdirSync(base);
  const tar = join(root, 'base.tar');
  const pinnedBase = '0757fa00af';
  const object = spawnSync('git', ['cat-file', '-e', `${pinnedBase}^{commit}`], { env, cwd: repo });
  assert.equal(object.status, 0, 'Rollback proof requires a checkout with the pinned pre-S1 commit in its Git history.');
  exec('git', ['archive', '--output', tar, pinnedBase, 'scripts'], env);
  exec('tar', ['-xf', tar, '-C', base], env);
  return base;
}

for (const fromV1 of [false, true]) {
  test(`downgrade preserves History and the previous executable works after ${fromV1 ? 'a v1 upgrade' : 'a fresh install'}`, t => {
    const { env, root, store } = world(t);
    const path = t3SourcePath(env);
    mkdirSync(dirname(path), { recursive: true });
    const source = new DatabaseSync(path);
    const now = new Date();
    const at = now.toISOString();
    source.exec(readSchema);
    source.exec(`
      INSERT INTO orchestration_v2_events (sequence,event_id,thread_id,event_type,occurred_at,payload_json)
      VALUES (1,'legacy','t','thread.created','${at}','{}');
      INSERT INTO orchestration_events
        (sequence,event_id,aggregate_kind,stream_id,stream_version,event_type,occurred_at,actor_kind,payload_json,metadata_json,application_event_version)
      VALUES (1,'shared','thread','t',1,'thread.created','${at}','system','{}','{}',2);
      INSERT INTO orchestration_v2_projection_metadata VALUES('thread-projections',2,1,'${at}');
      INSERT INTO orchestration_v2_projection_threads
        (thread_id,project_id,title,default_provider,runtime_mode,interaction_mode,created_at,updated_at,payload_json)
      VALUES ('t','p','title','codex','default','default','${at}','${at}','{}');
      INSERT INTO orchestration_v2_projection_turn_items (turn_item_id,thread_id,ordinal,type,status,updated_at,payload_json)
      VALUES ('item','t',1,'command_execution','completed','${at}','{}');
    `);
    source.close();
    if (fromV1) {
      mkdirSync(dirname(store), { mode: 0o700 });
      const legacy = new DatabaseSync(store);
      legacy.exec(SCHEMA_CATALOG[0].up);
      legacy.close();
      chmodSync(store, 0o600);
    }
    ingestT3(env, { now });
    const books = join(root, 'hook-runs.jsonl');
    writeFileSync(books, JSON.stringify({ ts: at, event: 'PreToolUse', chain: 'fixture', duration_ms: 1 }) + '\n', { mode: 0o600 });
    const registry = { ledgers: [{ id: 'hook-runs', default_path: books, writer: 'scripts/hooks/run-hook-with-bash.js',
      format: 'jsonl', rotation: 'key-latest-plus-window-zst' }] };
    ingestJsonl(env, { now, registry, ledgers: ['hook-runs'] });
    const digests = want => {
      const db = new DatabaseSync(store, { readOnly: true });
      try {
        assert.equal(version(db), want);
        return Object.fromEntries(history.map(name => [name, sha(db.prepare(`SELECT * FROM ${name} ORDER BY rowid`).all())]));
      } finally { db.close(); }
    };
    const before = digests(4);
    const down = JSON.parse(exec(process.execPath, [cli, 'downgrade', '--maintenance', '--to', '2'], env));
    assert.equal(down.from, 4);
    assert.equal(down.to, 2);
    assert.deepEqual(digests(2), before);
    const base = exportBase(root, env);
    const oldCli = join(base, 'scripts', 'telemetry', 'telemetry-cli.mjs');
    exec(process.execPath, [oldCli, 'backup'], env, base);
    exec(process.execPath, [oldCli, 'ingest-once'], env, base);
    const oldReader = join(base, 'scripts', 'telemetry', 'read.mjs');
    const script = `import { readFreshToolRows, readHookTelemetry } from ${JSON.stringify(oldReader)};
      const tools = readFreshToolRows(process.env);
      if (tools?.length !== 1 || !readHookTelemetry(process.env).available) process.exit(1);`;
    exec(process.execPath, ['--input-type=module', '-e', script], env, base);
    assert.equal(ingestT3(env).skipped, false);
    assert.deepEqual(digests(4), before);
  });
}
