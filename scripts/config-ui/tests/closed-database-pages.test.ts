// Promise: the pages show the same data whether or not a writer has a database open, and tell a broken database from a missing one
import { afterEach, expect, test } from "bun:test";
import { Database } from "bun:sqlite";
import { spawn } from "node:child_process";
import { createHash } from "node:crypto";
import { chmodSync, existsSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { startServer } from "../server";
import { closeT3Stores } from "../agui/fleet";
import { rtkHistory } from "../rtk-history";
import { layersOf } from "../layers";
import { buildToolHealth } from "../tool-health-worker";
import { renderCost } from "../public/cost.js";
import { renderToolHealth } from "../public/tool-health.js";
// @ts-ignore the fixture is plain ESM
import { seedSources, seedStatusDb } from "../../state/tests/status-fixture.mjs";
// @ts-ignore plain ESM
import { openReader } from "../../state/db.mjs";

const TOKEN = "t".repeat(64), DAY = "2026-11-24", UNREADABLE = "the T3 Code database is there but cannot be read";
const undo: (() => void)[] = [];
afterEach(() => { closeT3Stores(); while (undo.length) undo.pop()!(); });
const hash = (file: string) => createHash("sha256").update(readFileSync(file)).digest("hex");

const T3_SQL = `
  ALTER TABLE orchestration_v2_projection_runs ADD COLUMN payload_json TEXT;
  CREATE TABLE orchestration_v2_projection_run_attempts (attempt_id TEXT PRIMARY KEY, run_id TEXT);
  CREATE TABLE orchestration_v2_projection_provider_sessions (provider_session_id TEXT PRIMARY KEY, model TEXT);
  CREATE TABLE orchestration_v2_projection_provider_threads (provider_thread_id TEXT PRIMARY KEY, provider_session_id TEXT, payload_json TEXT);
  CREATE TABLE orchestration_v2_projection_provider_turns (provider_turn_id TEXT PRIMARY KEY, thread_id TEXT, provider_thread_id TEXT, run_attempt_id TEXT, completed_at TEXT, payload_json TEXT);
  CREATE TABLE orchestration_v2_projection_turn_items (turn_item_id TEXT PRIMARY KEY, thread_id TEXT, provider_thread_id TEXT, type TEXT, status TEXT, updated_at TEXT, payload_json TEXT);
  INSERT INTO orchestration_v2_projection_provider_turns VALUES ('turn-1', 't-review', 'pt', NULL, '${DAY}T10:00:00.000Z', '${JSON.stringify({
    model: "claude-opus-5-5", nativeTurnRef: { driver: "claudeAgent" }, turnTokenUsage: { usageStatus: "complete", inputTokens: 1000000, cachedInputTokens: 0, cacheCreationTokens: 0, outputTokens: 10000 },
  })}');
  INSERT INTO orchestration_v2_projection_turn_items VALUES ('i1', 't-review', 'pt', 'command_execution', 'completed', '${DAY}T10:00:00.000Z', '{}');`;
const RTK_SQL = "CREATE TABLE hook_decisions (timestamp, session_id, tool_use_id, raw_cmd, decision, rewritten_cmd); INSERT INTO hook_decisions VALUES ('t', 's', 'a', 'rtk ls', 'allow', NULL);";

type Kind = "closed" | "open" | "broken" | "missing" | "shut";
async function world(kind: Kind) {
  const dir = mkdtempSync(join(realpathSync(tmpdir()), "closed-pages-"));
  undo.push(() => rmSync(dir, { recursive: true, force: true }));
  const state = seedStatusDb(dir), src = seedSources(dir), usage = join(dir, "usage");
  const rtk = join(state.home, ".local", "share", "rtk", "history.db");
  mkdirSync(dirname(rtk), { recursive: true }); mkdirSync(usage); mkdirSync(join(dir, "handover"));
  const files = [state.dbPath, src.store, rtk] as string[];
  for (const [file, sql] of [[state.dbPath, ""], [src.store, T3_SQL], [rtk, RTK_SQL]] as const) {
    const db = new Database(file);
    db.exec(`PRAGMA journal_mode=WAL; ${sql}`);
    db.query("PRAGMA wal_checkpoint(TRUNCATE)").get();
    db.close();
    for (const side of ["-wal", "-shm"]) rmSync(file + side, { force: true });
    if (kind === "missing") rmSync(file);
    if (kind === "broken") writeFileSync(file, "not a database");
    if (kind === "open") {
      const writer = new Database(file);
      writer.exec("CREATE TABLE held_by_a_writer (a)");
      expect(existsSync(file + "-wal")).toBe(true);
      undo.push(() => writer.close());
    }
  }
  if (kind === "shut") for (const d of [dirname(src.store), dirname(rtk)]) {
    chmodSync(d, 0o000);
    undo.push(() => chmodSync(d, 0o700));
  }
  const env: Record<string, string | undefined> = {
    PATH: process.env.PATH, HANDOVER_DIR: join(dir, "handover"), CONFIG_UI_IDLE_MS: "60000", HIMMEL_STATUS_OPERATOR_VIEW: "on", CONFIG_UI_HIMMELCTL: join(import.meta.dir, "stub-himmelctl.js"), HIMMEL_SECRETS_KEYRING: "off",
    HIMMEL_CONFIG_DIR: join(dir, "conf"), CLAUDE_CONFIG_DIR: join(dir, "cfg"), HIMMEL_USAGE_STORE: usage, HIMMEL_FLEET_T3_DB_TTL_MS: "0", ...state.env, ...src.env,
  };
  const s = startServer({ onIdle: () => {}, port: 0, token: TOKEN, env });
  undo.push(() => s.stop());
  const get = async (path: string) => (await fetch(`http://127.0.0.1:${s.port}${path}`, { headers: { "x-himmel-token": TOKEN } })).json() as Promise<any>;
  const before = kind === "missing" || kind === "shut" ? [] : files.map(hash);
  const status = await get("/api/status"), cost = await get("/api/cost");
  const tools: any = await buildToolHealth({ env, repoRoot: join(import.meta.dir, "../../.."), query: "", now: Date.parse(`${DAY}T12:00:00Z`) });
  const seen = {
    statusDb: status.sources.db.state, statusT3: status.sources.t3.state, cost: cost.t3.state, tools: tools.coverage.t3?.state, rtk: rtkHistory(env)(["a"]).state,
  };
  return { files, before, status, cost, seen, nav: layersOf(env), tools: renderToolHealth({ data: tools }) as string };
}

for (const kind of ["closed", "open"] as const)
  test(`databases a writer has ${kind === "closed" ? "closed" : "open"}: every page has its data, and the files keep their bytes`, async () => {
    const w = await world(kind);
    expect(w.seen).toEqual({ statusDb: "ok", statusT3: "ok", cost: "ok", tools: "ok", rtk: "ok" });
    expect(w.status.tickets.length).toBe(8);
    expect(w.cost.t3).toMatchObject({ day: DAY, turns: 1, mark: "counted" });
    expect(w.files.map(hash)).toEqual(w.before);
  });

test("files that are no database: every page says error, none says missing", async () => {
  const w = await world("broken");
  expect(w.seen).toEqual({ statusDb: "error", statusT3: "error", cost: "error", tools: "error", rtk: "error" });
  expect(renderCost(w.cost, { open: [] })).toContain(UNREADABLE);
  expect(w.tools).toContain(UNREADABLE);
  expect(w.files.map(hash)).toEqual(w.before);
});

test("databases that are not there: every page says missing, none says error, and none is created", async () => {
  const w = await world("missing");
  expect(w.seen).toEqual({ statusDb: "absent", statusT3: "absent", cost: "nostore", tools: undefined, rtk: "absent" });
  expect(renderCost(w.cost, { open: [] })).not.toContain(UNREADABLE);
  expect(w.tools).not.toContain(UNREADABLE);
  expect(w.files.filter((f) => existsSync(f))).toEqual([]);
});

test.if(process.getuid?.() !== 0)("databases in folders that may not be entered: the pages say error and stay in the menu", async () => {
  const w = await world("shut");
  expect(w.seen).toMatchObject({ statusT3: "error", cost: "error", tools: "error", rtk: "error" });
  expect(w.nav).toMatchObject({ cost: true, toolhealth: true });
  expect(renderCost(w.cost, { open: [] })).toContain(UNREADABLE);
  expect(w.tools).toContain(UNREADABLE);
});

function stateDb() {
  const dir = mkdtempSync(join(realpathSync(tmpdir()), "closed-state-"));
  undo.push(() => rmSync(dir, { recursive: true, force: true }));
  const file: string = seedStatusDb(dir).dbPath, db = new Database(file);
  db.exec("CREATE TABLE steps (a)");
  db.query("PRAGMA wal_checkpoint(TRUNCATE)").get();
  db.close();
  for (const side of ["-wal", "-shm"]) rmSync(file + side, { force: true });
  return file;
}

test("a write through the Status page's reader fails and the file keeps its bytes", () => {
  const file = stateDb(), before = hash(file), db = openReader(file);
  expect(db.prepare("SELECT count(*) AS n FROM tickets").get()).toEqual({ n: 7 });
  expect(() => db.exec("PRAGMA query_only=0; DELETE FROM tickets")).toThrow(/readonly/);
  db.close();
  expect(hash(file)).toBe(before);
});

test("the Status page's reader reads on while a writer starts, writes and stops", async () => {
  const file = stateDb();
  const writer = spawn("node", ["--disable-warning=ExperimentalWarning", "--input-type=module", "-e", `import { DatabaseSync } from "node:sqlite";
    for (let i = 0; i < 100; i++) {
      const db = new DatabaseSync(${JSON.stringify(file)});
      db.exec("PRAGMA busy_timeout=5000; INSERT INTO steps VALUES(1)");
      db.close();
    }`], { stdio: ["ignore", "ignore", "pipe"] });
  let stderr = "", done = false, last = 0;
  writer.stderr.on("data", (d) => { stderr += d; });
  const code = new Promise<number | null>((ok) => writer.on("close", (c) => { done = true; ok(c); }));
  const count = () => {
    const db = openReader(file);
    try { return (db.prepare("SELECT count(*) AS n FROM steps").get() as { n: number }).n; } finally { db.close(); }
  };
  while (!done) {
    const n = count();
    expect(n).toBeGreaterThanOrEqual(last);
    last = n;
    await new Promise((ok) => setImmediate(ok));
  }
  expect([await code, stderr, count()]).toEqual([0, "", 100]);
});
