import { spawnSync } from "node:child_process";
import { existsSync, mkdirSync, mkdtempSync, realpathSync, rmSync, writeFileSync } from "node:fs";
import { userInfo } from "node:os";
import { join } from "node:path";
import { Database } from "bun:sqlite";

const TELEMETRY = join(import.meta.dir, "..", "..", "telemetry");
const REPO = join(import.meta.dir, "..", "..", "..");
const T3_NOW = new Date().toISOString();

export type TelemetryWorld = ReturnType<typeof telemetryWorld>;

export function telemetryWorld(mode: "telemetry" | "" = "telemetry") {
  const parent = process.env.HIMMEL_TMP_ROOT || join(userInfo().homedir, "himmel_tmp", "telemetry-tests");
  mkdirSync(parent, { recursive: true, mode: 0o700 });
  const root = realpathSync(mkdtempSync(join(realpathSync(parent), "ui-telemetry-")));
  const home = join(root, "home"), usage = join(root, "usage");
  mkdirSync(home); mkdirSync(usage); mkdirSync(join(root, "tmp"));
  const env: Record<string, string> = {
    PATH: process.env.PATH ?? "", HOME: home, HIMMEL_TMP_ROOT: root, HIMMEL_TELEMETRY_DB_DIR: join(root, "telemetry"), HIMMEL_USAGE_STORE: usage,
    HIMMEL_EVAL_RUNS_LEDGER: join(root, "eval-runs.jsonl"), HIMMEL_WORKER_SESSION_FAILURES_LEDGER: join(root, "none.jsonl"), CLAUDE_CONFIG_DIR: join(root, "cfg"),
    T3CODE_HOME: join(home, ".t3"), HIMMEL_UI_READ_MODEL: mode, TMPDIR: join(root, "tmp"), SQLITE_TMPDIR: join(root, "tmp"),
  };
  const files = { usage: join(usage, "records.jsonl"), evals: env.HIMMEL_EVAL_RUNS_LEDGER, source: join(env.T3CODE_HOME, "userdata", "statev2.sqlite") };
  const jsonl = (rows: unknown[]) => rows.map((r) => JSON.stringify(r)).join("\n") + "\n";
  const run = (args: string[]) => {
    const r = spawnSync("node", args, { env: { ...env, HIMMEL_UI_READ_MODEL: "" }, cwd: REPO, encoding: "utf8" });
    if (r.status !== 0) throw new Error(`${args.join(" ")}: ${r.stderr}`);
  };
  const world = {
    root, env, files,
    telemetryDir: env.HIMMEL_TELEMETRY_DB_DIR,
    writeUsage: (rows: unknown[]) => writeFileSync(files.usage, jsonl(rows), { mode: 0o600 }),
    writeEvals: (rows: unknown[]) => writeFileSync(files.evals, jsonl(rows), { mode: 0o600 }),
    seedT3(extra = "") {
      mkdirSync(join(env.T3CODE_HOME, "userdata"), { recursive: true });
      const db = new Database(files.source);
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
        INSERT INTO orchestration_v2_projection_metadata VALUES('thread-projections',2,1,'${T3_NOW}');
        INSERT INTO orchestration_v2_projection_threads VALUES('t','p','${T3_NOW}',NULL,'codex','{"modelSelection":{"model":"m"}}');
        INSERT INTO orchestration_v2_projection_provider_threads VALUES('pt','t','{"nativeThreadRef":{"nativeId":"session"}}');
        INSERT INTO orchestration_v2_projection_turn_items VALUES('i','t',NULL,'pt',1,'command_execution','completed','${T3_NOW}','{}');
        INSERT INTO orchestration_v2_projection_turn_items VALUES('j','t',NULL,'pt',2,'command_execution','failed','${T3_NOW}','{}');
        INSERT INTO orchestration_v2_projection_thread_item_counts VALUES('t',2);
        ${extra}
      `);
      db.close();
    },
    purgeT3Thread() {
      const db = new Database(files.source);
      db.exec(`DELETE FROM orchestration_v2_projection_turn_items; DELETE FROM orchestration_v2_projection_thread_item_counts;
        DELETE FROM orchestration_v2_projection_threads; INSERT INTO orchestration_events(sequence,event_id,event_type,stream_id) VALUES(2,'purge','thread.deleted','t');
        UPDATE orchestration_v2_projection_metadata SET last_sequence=2`);
      db.close();
    },
    ingestT3: () => run([join(TELEMETRY, "telemetry-cli.mjs"), "ingest-once"]),
    ingestLedgers() {
      const found: Record<string, string> = {};
      if (existsSync(files.usage)) found["usage-records"] = files.usage;
      if (existsSync(files.evals)) found["eval-runs"] = files.evals;
      const script = `import { ingestJsonl } from ${JSON.stringify(join(TELEMETRY, "ingest-jsonl.mjs"))}; const found = JSON.parse(process.argv[1]);
        const writers = { "usage-records": "scripts/usage/usage-compute.sh", "eval-runs": "scripts/eval/lib/eval_runs.py" };
        const registry = { ledgers: Object.entries(found).map(([id, path]) => ({ id, default_path: path, writer: writers[id], format: "jsonl", rotation: "key-latest-plus-window-zst" })) };
        ingestJsonl(process.env, { registry, cwd: ${JSON.stringify(root)}, ledgers: Object.keys(found) });`;
      run(["--input-type=module", "-e", script, JSON.stringify(found)]);
    },
    amend(sql: string) {
      const script = `import { openTelemetryWriter } from ${JSON.stringify(join(TELEMETRY, "db.mjs"))}; const db = openTelemetryWriter(process.env, { schema: 2 }); db.exec(process.argv[1]); db.close();`;
      const r = spawnSync("node", ["--input-type=module", "-e", script, sql], { env, encoding: "utf8" });
      if (r.status !== 0) throw new Error(r.stderr);
    },
    legacy: () => ({ ...env, HIMMEL_UI_READ_MODEL: "" }),
    storeCreated: () => existsSync(env.HIMMEL_TELEMETRY_DB_DIR),
    cleanup: () => rmSync(root, { recursive: true, force: true }),
  };
  return world;
}
