// Tool health tracks T3 Code: tool calls, errors and guard refusals read (read-only) from T3's own store, rolled up
// under lane "t3", deduplicated against the journal, and degrading to "not integrated" when the store is absent.
import { test, expect, afterEach } from "bun:test";
import { mkdirSync, mkdtempSync, readFileSync, rmSync, statSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { Database } from "bun:sqlite";
import * as sources from "../health-sources";
import { readT3ToolRows, readT3ToolRowsAsync, t3ToolScans } from "../t3-tool-health";
import { guardOf, profileOf, toolName } from "../../eval/worker-digest/t3-tool-health.mjs";
import { startServer } from "../server";

const dirs: string[] = [];
afterEach(() => { for (const d of dirs.splice(0)) rmSync(d, { recursive: true, force: true }); });
const NOW = Date.parse("2026-10-07T23:59:00Z"), DAY = "2026-10-07";
const CLAUDE_SESSION = "11111111-1111-4111-8111-111111111111", OTHER_SESSION = "22222222-2222-4222-8222-222222222222";
const CHAIN = `[if [ -f "$CLAUDE_PROJECT_DIR/scripts/lib/run-node.sh" ]; then command -p sh "$CLAUDE_PROJECT_DIR/x" --chain; else node "$CLAUDE_PROJECT_DIR/x"; fi]: `;
const refusal = (guard: string) => `Error: PreToolUse:Bash hook error: ${CHAIN}⛔ ${guard}: refusing a command`;

type Item = { id: string; thread: string; pthread: string; type: string; status: string; name?: string; output?: unknown; day?: string };
function t3Home(items: Item[], threads: Record<string, { instance: string; model: string }>, sessions: Record<string, string>) {
  const home = mkdtempSync(join(tmpdir(), "tool-health-t3-")); dirs.push(home);
  mkdirSync(join(home, ".t3", "userdata"), { recursive: true });
  const db = new Database(join(home, ".t3", "userdata", "statev2.sqlite"));
  db.exec(`CREATE TABLE orchestration_v2_projection_turn_items (turn_item_id TEXT PRIMARY KEY, thread_id TEXT NOT NULL, run_id TEXT, node_id TEXT, provider_thread_id TEXT,
      provider_turn_id TEXT, parent_item_id TEXT, ordinal INTEGER NOT NULL, type TEXT NOT NULL, status TEXT NOT NULL, updated_at TEXT NOT NULL, payload_json TEXT NOT NULL);
    CREATE TABLE orchestration_v2_projection_provider_threads (provider_thread_id TEXT PRIMARY KEY, thread_id TEXT, payload_json TEXT NOT NULL);
    CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT PRIMARY KEY, provider_instance_id TEXT, payload_json TEXT NOT NULL);`);
  for (const [id, t] of Object.entries(threads)) db.run("INSERT INTO orchestration_v2_projection_threads VALUES (?,?,?)", [id, t.instance, JSON.stringify({ modelSelection: { model: t.model } })]);
  for (const [pt, native] of Object.entries(sessions)) db.run("INSERT INTO orchestration_v2_projection_provider_threads VALUES (?,?,?)", [pt, null, JSON.stringify({ nativeThreadRef: { nativeId: native } })]);
  items.forEach((it, i) => db.run("INSERT INTO orchestration_v2_projection_turn_items VALUES (?,?,?,?,?,?,?,?,?,?,?,?)",
    [it.id, it.thread, null, null, it.pthread, null, null, i, it.type, it.status, `${it.day ?? DAY}T12:00:00.000Z`,
      JSON.stringify({ nativeItemRef: { nativeId: it.id },...(it.name ? { toolName: it.name } : {}), ...(it.output !== undefined ? { output: it.output } : {}) })]));
  db.close();
  return home;
}
let n = 0;
const item = (o: Omit<Item, "id"> & { id?: string }): Item => ({ id: `i${n++}`, ...o });
function fixture() {
  const t = "thread-w", p = "pt-w";
  return t3Home([
    ...[0, 1, 2].map(() => item({ thread: t, pthread: p, type: "command_execution", status: "completed" })),
    item({ thread: t, pthread: p, type: "command_execution", status: "failed", output: "Error: Exit code 1\nboom" }),
    item({ thread: t, pthread: p, type: "command_execution", status: "failed", output: refusal("block-read-secrets") }),
    item({ thread: t, pthread: p, type: "command_execution", status: "failed", output: refusal("block-read-secrets") }),
    item({ thread: t, pthread: p, type: "dynamic_tool", status: "completed", name: "t3-code.pull_request_read" }),
    item({ thread: t, pthread: p, type: "command_execution", status: "completed", id: "native-item:workspace-preparation:1" }),
  ], { [t]: { instance: "claudeAgent_worker-impl", model: "claude-sonnet-5-5" } }, { [p]: CLAUDE_SESSION });
}
const journalRow = (run_id: string, lane: string, bash: number) => JSON.stringify({ eval: "leg-trajectory", run_id, status: "ok", lane, model: "claude-opus-5-5", ts: `${DAY}T10:00:00Z`,
  meta: { started_ts: Date.parse(`${DAY}T10:00:00Z`), tool_health: [{ agent: { id: "main", model: "claude-opus-5-5" }, tool: "Bash", calls: bash, failures: 0, errors: 0, denials: 0 }] } });
function journal(rows: string[]) {
  const dir = mkdtempSync(join(tmpdir(), "tool-health-t3j-")); dirs.push(dir);
  mkdirSync(join(dir, "cfg"));
  writeFileSync(join(dir, "evals.jsonl"), rows.join("\n") + "\n");
  return { HOME: dir, HIMMEL_EVAL_RUNS_LEDGER: join(dir, "evals.jsonl"), HIMMEL_WORKER_SESSION_FAILURES_LEDGER: join(dir, "none.jsonl"), CLAUDE_CONFIG_DIR: join(dir, "cfg") };
}
const read = (env: object, t3: unknown, q: Record<string, string> = {}) => (sources as any).readToolHealth(env, new URLSearchParams(q), NOW, { t3 });
const bash = (d: any) => d.tools.find((r: any) => r.tool === "Bash");

test("T3 tool calls, errors and guard refusals roll up under lane t3", () => {
  const rows = readT3ToolRows({ HOME: fixture() })!;
  const d = read(journal([]), rows);
  expect(d.state).toBe("ok");
  expect(bash(d)).toMatchObject({ calls: 6, failures: 3, errors: 1, denials: 2 });
  expect(bash(d).outcomes).toMatchObject({ ok: 3, error: 1, denied: 2 });
  expect(d.tools.find((r: any) => r.tool === "mcp__t3-code__pull_request_read")).toMatchObject({ calls: 1, failures: 0 });
  expect(d.hooks.find((r: any) => r.class === "denied/block-read-secrets")).toMatchObject({ failures: 2 });
  expect(d.daily.find((r: any) => r.tool === "Bash")).toMatchObject({ day: DAY, lane: "t3", calls: 6 });
  expect(d.filters.lanes).toContain("t3");
  expect(d.profiles.map((p: any) => p.profile)).toEqual(["worker-impl"]);
  expect(d.cross_tab[0]).toMatchObject({ team: "worker", lane: "t3", profile: "worker-impl", calls: 7, failures: 3, denials: 2 });
  expect(d.coverage).toMatchObject({ t3: { state: "ok", threads: 1, calls: 7, deduped_sessions: 0 } });
  expect(d.coverage.not_integrated.t3).toBeUndefined();
});

test("lane=t3 shows only T3, lane=native excludes it, no lane shows both", () => {
  const rows = readT3ToolRows({ HOME: fixture() })!, env = journal([journalRow(OTHER_SESSION, "native", 10)]);
  expect(bash(read(env, rows, { lane: "t3" })).calls).toBe(6);
  expect(bash(read(env, rows, { lane: "native" })).calls).toBe(10);
  expect(bash(read(env, rows)).calls).toBe(16);
  const cmp = read(env, rows).comparison.find((r: any) => r.metric === "calls_per_100" && r.key === "Bash");
  expect(Object.keys(cmp.values).sort()).toEqual(["native", "t3"].sort());
});

test("a T3 session the journal already digested is counted once, from the journal", () => {
  const rows = readT3ToolRows({ HOME: fixture() })!;
  const d = read(journal([journalRow(CLAUDE_SESSION, "native", 4)]), rows);
  expect(bash(d).calls).toBe(4);
  expect(read(journal([journalRow(CLAUDE_SESSION, "native", 4)]), rows, { lane: "t3" }).tools).toEqual([]);
  expect(d.coverage.t3).toMatchObject({ threads: 0, calls: 0, deduped_sessions: 1 });
});

test("an absent, garbled or unreadable T3 store leaves T3 not integrated and the journal intact", async () => {
  const env = journal([journalRow(OTHER_SESSION, "native", 10)]);
  expect(readT3ToolRows({ HOME: env.HOME })).toBeNull();
  expect(await readT3ToolRowsAsync({ HOME: env.HOME })).toBeNull();
  mkdirSync(join(env.HOME, ".t3", "userdata"), { recursive: true });
  writeFileSync(join(env.HOME, ".t3", "userdata", "statev2.sqlite"), "not a database");
  expect(readT3ToolRows({ HOME: env.HOME })).toBeNull();
  expect(await readT3ToolRowsAsync({ HOME: env.HOME })).toBeNull();
  const d = read(env, null);
  expect(bash(d).calls).toBe(10);
  expect(d.coverage.not_integrated).toEqual({ codex: { calls: null, rate: null }, t3: { calls: null, rate: null } });
  expect(d.coverage.t3).toBeUndefined();
  expect(read(env, null, { lane: "t3" }).tools).toEqual([]);
  const missingTable = join(env.HOME, ".t3x"); mkdirSync(join(missingTable, "userdata"), { recursive: true });
  const other = new Database(join(missingTable, "userdata", "statev2.sqlite"));
  other.exec("CREATE TABLE other (x)"); other.close();
  expect(readT3ToolRows({ HOME: env.HOME, T3CODE_HOME: missingTable })).toBeNull();
});

test("a journal row with no tool health does not hide the T3 thread behind it", () => {
  const rows = readT3ToolRows({ HOME: fixture() })!;
  const bare = JSON.stringify({ eval: "leg-trajectory", run_id: CLAUDE_SESSION, status: "ok", lane: "native", ts: `${DAY}T10:00:00Z`, meta: { started_ts: Date.parse(`${DAY}T10:00:00Z`) } });
  const d = read(journal([bare]), rows, { lane: "t3" });
  expect(bash(d).calls).toBe(6);
  expect(d.coverage.t3).toMatchObject({ threads: 1, deduped_sessions: 0 });
});

test("a changed store is rescanned once however many reads arrive, and a store that turns unreadable stops serving old counts", async () => {
  const home = fixture(), file = join(home, ".t3", "userdata", "statev2.sqlite");
  const first = await readT3ToolRowsAsync({ HOME: home });
  const grow = () => {
    const db = new Database(file);
    db.run("INSERT INTO orchestration_v2_projection_turn_items VALUES (?,?,?,?,?,?,?,?,?,?,?,?)", [`g${Math.random()}`, "thread-w", null, null, "pt-w", null, null, 99, "command_execution", "completed", `${DAY}T13:00:00.000Z`, JSON.stringify({ nativeItemRef: { nativeId: "x" } })]);
    db.close();
  };
  const a = t3ToolScans();
  grow();
  const burst = await Promise.all([readT3ToolRowsAsync({ HOME: home }), readT3ToolRowsAsync({ HOME: home }, { stale: true }), readT3ToolRowsAsync({ HOME: home })]);
  expect(t3ToolScans()).toBe(a + 1);
  expect(burst[0]).not.toBe(first);
  expect(burst[0]!.reduce((n, r) => n + r.n, 0)).toBe(first!.reduce((n, r) => n + r.n, 0) + 1);
  writeFileSync(file, "not a database");
  expect(await readT3ToolRowsAsync({ HOME: home }, { stale: true })).toEqual(burst[0]);
  expect(await readT3ToolRowsAsync({ HOME: home })).toBeNull();
  expect(await readT3ToolRowsAsync({ HOME: home }, { stale: true })).toBeNull();
});

test("the async read is cached on the store's stamp, runs off-thread, and never writes the store", async () => {
  const home = fixture(), file = join(home, ".t3", "userdata", "statev2.sqlite");
  const before = { bytes: readFileSync(file), mtime: statSync(file).mtimeMs };
  const a = t3ToolScans();
  const first = await readT3ToolRowsAsync({ HOME: home });
  expect(first!.length).toBeGreaterThan(0);
  expect(await readT3ToolRowsAsync({ HOME: home })).toBe(first);
  expect(await readT3ToolRowsAsync({ HOME: home }, { stale: true })).toBe(first);
  expect(t3ToolScans()).toBe(a + 1);
  expect(readFileSync(file).equals(before.bytes) && statSync(file).mtimeMs === before.mtime).toBe(true);
});

test("the route serves T3 rows under lane t3", async () => {
  const token = "b".repeat(64), env = journal([journalRow(OTHER_SESSION, "native", 10)]);
  const s = startServer({ onIdle: () => {}, port: 0, token, now: () => NOW, env: { PATH: process.env.PATH, HOME: env.HOME, ...env, T3CODE_HOME: join(fixture(), ".t3") } });
  try {
    const get = async (q: string) => (await fetch(`http://127.0.0.1:${s.port}/api/tool-health${q}`, { headers: { "X-Himmel-Token": token } })).json() as Promise<any>;
    expect(bash(await get("?lane=t3")).calls).toBe(6);
    expect(bash(await get("")).calls).toBe(16);
    const { renderToolHealth } = await import("../public/tool-health.js");
    const html = renderToolHealth({ data: await get("") }, token);
    expect(html).toContain("T3 Code: 1 threads, 7 calls");
    expect(html).toContain('<option value="t3"');
  } finally { s.stop(true); }
});

test("names: MCP tools, guards and profiles are normalised", () => {
  expect(toolName("dynamic_tool", "t3-code.ci_logs")).toBe("mcp__t3-code__ci_logs");
  expect(toolName("dynamic_tool", "mcp__t3-code__ci_logs")).toBe("mcp__t3-code__ci_logs");
  expect(toolName("dynamic_tool", "Read")).toBe("Read");
  expect(toolName("command_execution", null)).toBe("Bash");
  expect(toolName("reasoning", null)).toBeNull();
  expect(guardOf("⛔ block-edit-live-settings: refusing")).toBe("block-edit-live-settings");
  expect(guardOf("BLOCKED: guard-retask-channel: no block")).toBe("guard-retask-channel");
  expect(guardOf("[command -p sh weird")).toBe("other");
  expect(profileOf("claudeAgent_worker-impl")).toBe("worker-impl");
  expect(profileOf("claudeAgent_claude_chief")).toBe("chief");
  expect(profileOf("codex")).toBe("codex");
  expect(profileOf(null)).toBe("unknown");
});
