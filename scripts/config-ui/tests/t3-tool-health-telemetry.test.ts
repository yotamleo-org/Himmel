// Promise: Fresh telemetry preserves tool-health results without source scans and stale telemetry falls back.
import { test, expect } from "bun:test";
import { chmodSync, copyFileSync, mkdtempSync, mkdirSync, realpathSync, rmSync, unlinkSync, writeFileSync } from "node:fs";
import { userInfo } from "node:os";
import { join } from "node:path";
import { spawnSync } from "node:child_process";
import { Database } from "bun:sqlite";
import { readFreshToolRows } from "../../telemetry/read.mjs";
import { readT3ToolRows, readT3ToolRowsAsync, t3ToolScans } from "../t3-tool-health";

test("fresh telemetry preserves legacy tool rows, avoids the worker, and falls back on source change", async () => {
  const parent = process.env.HIMMEL_TMP_ROOT || join(userInfo().homedir, "himmel_tmp", "telemetry-tests");
  mkdirSync(parent, { recursive: true, mode: 0o700 });
  const root = realpathSync(mkdtempSync(join(realpathSync(parent), "t3-telemetry-ui-")));
  const env = { HOME: join(root, "home"), HIMMEL_TMP_ROOT: root, HIMMEL_TELEMETRY_DB_DIR: join(root, "telemetry"),
    T3CODE_HOME: join(root, "home", ".t3"), TMPDIR: join(root, "tmp"), SQLITE_TMPDIR: join(root, "tmp") };
  mkdirSync(env.TMPDIR);
  const now = new Date().toISOString();
  const path = join(env.HOME, ".t3", "userdata");
  mkdirSync(path, { recursive: true });
  const file = join(path, "statev2.sqlite");
  const db = new Database(file);
  try {
    db.exec("PRAGMA busy_timeout=3000; PRAGMA journal_mode=WAL");
    db.exec(`
      CREATE TABLE projection_projects(project_id TEXT PRIMARY KEY);
      CREATE TABLE orchestration_events(sequence INTEGER PRIMARY KEY AUTOINCREMENT, event_id TEXT UNIQUE,
      event_type TEXT, stream_id TEXT, aggregate_kind TEXT DEFAULT 'thread', stream_version INTEGER DEFAULT 1,
      application_event_version INTEGER DEFAULT 2, payload_json TEXT DEFAULT '{}', metadata_json TEXT DEFAULT '{}');
      CREATE TABLE orchestration_v2_projection_metadata(projection_name TEXT PRIMARY KEY,schema_version INTEGER,last_sequence INTEGER,updated_at TEXT);
      CREATE TABLE orchestration_v2_projection_threads(thread_id TEXT PRIMARY KEY,project_id TEXT,updated_at TEXT,deleted_at TEXT,provider_instance_id TEXT,payload_json TEXT);
      CREATE INDEX orchestration_v2_projection_threads_project_updated_idx ON orchestration_v2_projection_threads(project_id,updated_at);
      CREATE TABLE orchestration_v2_projection_turn_items(turn_item_id TEXT PRIMARY KEY,thread_id TEXT,run_id TEXT,provider_thread_id TEXT,ordinal INTEGER,type TEXT,status TEXT,updated_at TEXT,payload_json TEXT);
      CREATE INDEX orchestration_v2_projection_turn_items_thread_ordinal_idx ON orchestration_v2_projection_turn_items(thread_id,ordinal,turn_item_id);
      CREATE TABLE orchestration_v2_projection_runs(run_id TEXT PRIMARY KEY,thread_id TEXT,status TEXT);
      CREATE TABLE orchestration_v2_projection_provider_turns(provider_turn_id TEXT PRIMARY KEY,thread_id TEXT,status TEXT,payload_json TEXT);
      CREATE TABLE orchestration_v2_projection_provider_threads(provider_thread_id TEXT PRIMARY KEY,thread_id TEXT,payload_json TEXT);
      CREATE TABLE orchestration_v2_projection_thread_item_counts(thread_id TEXT PRIMARY KEY,item_count INTEGER);
      INSERT INTO orchestration_events(sequence,event_id,event_type,stream_id) VALUES(1,'create','thread.created','t');
      INSERT INTO orchestration_v2_projection_metadata VALUES('thread-projections',2,1,'${now}');
      INSERT INTO orchestration_v2_projection_threads VALUES('t','p','${now}',NULL,'codex','{"modelSelection":{"model":"test"}}');
      INSERT INTO orchestration_v2_projection_provider_threads VALUES('pt','t','{"nativeThreadRef":{"nativeId":"session"}}');
      INSERT INTO orchestration_v2_projection_turn_items VALUES('i','t',NULL,'pt',1,'command_execution','completed','${now}','{}');
      INSERT INTO orchestration_v2_projection_turn_items VALUES('j','t',NULL,'pt',2,'dynamic_tool','failed','${now}','{"toolName":"t3-code.example","output":"Error: No such tool available: example"}');
      INSERT INTO orchestration_v2_projection_thread_item_counts VALUES('t',2);
    `);
    const expected = readT3ToolRows(env);
    expect(expected?.length).toBe(2);
    const imported = spawnSync("node", [join(import.meta.dir, "../../telemetry/ingest-t3.mjs")], { env: { ...process.env, ...env, T3CODE_HOME: join(env.HOME, ".t3") }, encoding: "utf8" });
    expect(imported.status).toBe(0);
    const scans = t3ToolScans();
    const ordered = (values: unknown[] | null) => values?.map(v => JSON.stringify(v)).sort();
    db.exec("INSERT INTO orchestration_v2_projection_turn_items SELECT 'k',thread_id,run_id,provider_thread_id,3,type,status,updated_at,payload_json FROM orchestration_v2_projection_turn_items WHERE turn_item_id='j'");
    const legacy = readT3ToolRows(env);
    expect(legacy?.length).toBeGreaterThanOrEqual(2);
    expect(ordered(legacy)).not.toEqual(ordered(expected));
    const median = (samples: number[]) => samples.sort((a, b) => a - b)[Math.floor(samples.length / 2)]!;
    const plain: number[] = [], cold: number[] = [], warm: number[] = [];
    for (let n = 1; n <= 5; n++) {
      const dir = join(root, `cold-${n}`);
      mkdirSync(dir, { mode: 0o700 });
      const dest = join(dir, "himmel-telemetry.db");
      copyFileSync(join(env.HIMMEL_TELEMETRY_DB_DIR, "himmel-telemetry.db"), dest);
      chmodSync(dest, 0o600);
      copyFileSync(dest, join(dir, "plain.db"));
      let started = performance.now();
      const own = new Database(join(dir, "plain.db"), { readonly: true });
      own.query("SELECT * FROM t3_thread_tool_rollups").all();
      own.close();
      plain.push(performance.now() - started);
      started = performance.now();
      const actual = await readT3ToolRowsAsync({ ...env, HIMMEL_TELEMETRY_DB_DIR: dir });
      cold.push(performance.now() - started);
      expect(ordered(actual)).toEqual(ordered(expected));
    }
    const limit = Math.max(5, 20 * median(plain));
    expect(median(cold)).toBeLessThan(limit);
    expect(t3ToolScans()).toBe(scans);
    expect(ordered(await readT3ToolRowsAsync(env))).toEqual(ordered(expected));
    const held = await readT3ToolRowsAsync(env);
    expect(ordered(held)).toEqual(ordered(expected));
    for (let n = 0; n < 20; n++) {
      const started = performance.now();
      const again = await readT3ToolRowsAsync(env);
      warm.push(performance.now() - started);
      expect(again).toBe(held);
    }
    expect(median(warm)).toBeLessThan(limit);
    console.log(`telemetry reads, ms: plain ${median(plain).toFixed(2)}, cold ${median(cold).toFixed(2)}, warm ${median(warm).toFixed(2)}, limit ${limit.toFixed(2)}`);
    expect(t3ToolScans()).toBe(scans);
    const journal = join(env.HIMMEL_TELEMETRY_DB_DIR, "restore-journal.json");
    writeFileSync(journal, "{}", { mode: 0o600 });
    expect(readFreshToolRows(env, Database)).toBeNull();
    unlinkSync(journal);
    db.exec("UPDATE orchestration_v2_projection_turn_items SET status='completed' WHERE turn_item_id='j'; INSERT INTO orchestration_events(sequence,event_id,event_type,stream_id) VALUES(2,'update','turn-item.updated','t'); UPDATE orchestration_v2_projection_metadata SET last_sequence=2");
    expect(await readT3ToolRowsAsync(env)).toEqual(readT3ToolRows(env));
    expect(t3ToolScans()).toBe(scans + 1);
    db.exec("DELETE FROM orchestration_v2_projection_turn_items; DELETE FROM orchestration_v2_projection_thread_item_counts; DELETE FROM orchestration_v2_projection_threads; INSERT INTO orchestration_events(sequence,event_id,event_type,stream_id) VALUES(3,'purge','thread.deleted','t'); UPDATE orchestration_v2_projection_metadata SET last_sequence=3");
    const recaptured = spawnSync("node", [join(import.meta.dir, "../../telemetry/ingest-t3.mjs")], { env: { ...process.env, ...env, T3CODE_HOME: join(env.HOME, ".t3") }, encoding: "utf8" });
    expect(recaptured.status).toBe(0);
    expect(await readT3ToolRowsAsync(env)).toEqual(readT3ToolRows(env));
    expect(t3ToolScans()).toBe(scans + 1);

    const stale = { ...env, HIMMEL_TELEMETRY_DB_DIR: join(root, "stale") };
    const module = join(import.meta.dir, "../../telemetry/ingest-t3.mjs");
    const command = `import { ingestT3 } from ${JSON.stringify(module)};
      ingestT3(process.env, { now: new Date(Date.now() - 3 * 60 * 60_000) });`;
    const captured = spawnSync("node", ["--input-type=module", "-e", command],
      { env: { ...process.env, ...stale }, encoding: "utf8" });
    if (captured.status !== 0) throw new Error(captured.stderr);
    expect(await readT3ToolRowsAsync(stale)).toEqual(readT3ToolRows(stale));
    expect(t3ToolScans()).toBe(scans + 2);
  } finally {
    db.close();
    rmSync(root, { recursive: true, force: true });
  }
});

test("a locked telemetry store does not hold up the freshness check", () => {
  const parent = process.env.HIMMEL_TMP_ROOT || join(userInfo().homedir, "himmel_tmp", "telemetry-tests");
  mkdirSync(parent, { recursive: true, mode: 0o700 });
  const root = realpathSync(mkdtempSync(join(realpathSync(parent), "t3-telemetry-lock-")));
  const env = { HOME: join(root, "home"), HIMMEL_TMP_ROOT: root, HIMMEL_TELEMETRY_DB_DIR: join(root, "telemetry") };
  mkdirSync(env.HOME);
  mkdirSync(env.HIMMEL_TELEMETRY_DB_DIR, { mode: 0o700 });
  const file = join(env.HIMMEL_TELEMETRY_DB_DIR, "himmel-telemetry.db");
  const writer = new Database(file);
  try {
    chmodSync(file, 0o600);
    writer.exec("CREATE TABLE t(a); BEGIN EXCLUSIVE");
    const started = performance.now();
    expect(readFreshToolRows(env, Database)).toBeNull();
    expect(performance.now() - started).toBeLessThan(1000);
  } finally {
    writer.close();
    rmSync(root, { recursive: true, force: true });
  }
});
