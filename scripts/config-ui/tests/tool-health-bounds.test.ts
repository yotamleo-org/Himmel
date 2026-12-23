// Promise: one slow or huge tool-health read blocks the config server, never answers, or drops data without saying so.
import { afterAll, afterEach, beforeAll, expect, test } from "bun:test";
import { spawnSync } from "node:child_process";
import { closeSync, mkdirSync, mkdtempSync, openSync, readFileSync, rmSync,unlinkSync, writeFileSync, writeSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { Database } from "bun:sqlite";
import { eachLine, guardFalsePositives } from "../../eval/worker-digest/tool-health.mjs";
import { loadErrorText, renderToolHealth, toolHealthLoader } from "../public/tool-health.js";
import { startServer } from "../server";
import { readT3ToolRows } from "../t3-tool-health";
import { MAX_JOBS, WAIT_MS, createToolHealthRunner, toolHealthRunner } from "../tool-health-runner";

const undo: (() => void)[] = [];
afterEach(() => { for (const f of undo.splice(0).reverse()) f(); });
const NOW = Date.parse("2026-12-23T12:00:00Z"), DAY = "2026-12-20", TOKEN = "c".repeat(64), MB = 1024 * 1024;

function world(extra: Record<string, string> = {}, cleanup = undo) {
  const root = mkdtempSync(join(tmpdir(), "tool-health-bounds-")), home = join(root, "home"), repo = join(root, "repo");
  cleanup.push(() => rmSync(root, { recursive: true, force: true }));
  mkdirSync(join(home, ".himmel"), { recursive: true }); mkdirSync(join(repo, ".claude", "logs"), { recursive: true });
  const env: Record<string, string | undefined> = { PATH: process.env.PATH, HOME: home, HIMMEL_REPO: repo, HIMMELCTL_CACHE_DIR: join(root, "cache"),
    CONFIG_UI_HIMMELCTL: join(import.meta.dir, "stub-himmelctl.js"), ...extra };
  return { root, home, repo, env, ledger: join(home, ".himmel", "eval-runs.jsonl") };
}
const leg = (id: string, calls: number) => JSON.stringify({ eval: "leg-trajectory", run_id: id, status: "ok", lane: "native", model: "m", ts: `${DAY}T10:00:00Z`,
  meta: { started_ts: Date.parse(`${DAY}T10:00:00Z`), tool_health: [{ agent: { id: "main", model: "m" }, tool: "Bash", calls, failures: 0, errors: 0, denials: 0 }] } });
function serve(env: Record<string, string | undefined>) {
  const s = startServer({ onIdle: () => {}, port: 0, token: TOKEN, now: () => NOW, env });
  undo.push(() => { s.stop(); toolHealthRunner.stop(); });
  return (path: string) => fetch(`http://127.0.0.1:${s.port}${path}`, { headers: { "X-Himmel-Token": TOKEN } });
}
const blockedLedger = (w: ReturnType<typeof world>) => { expect(spawnSync("mkfifo", [w.ledger]).status).toBe(0); };

const call = (id: string, mid: string, command: string) => JSON.stringify({ type: "assistant", message: { id: mid, usage: { input_tokens: 1, output_tokens: 2, cache_read_input_tokens: 10 }, content: [{ type: "tool_use", id, name: "Bash", input: { command } }] } });
const result = (id: string, content: string, is_error = false) => JSON.stringify({ type: "user", message: { content: [{ type: "tool_result", tool_use_id: id, is_error, content }] } });

const FILES = 16, chain: string[] = [], shared: (() => void)[] = [];
let large: ReturnType<typeof world>;
beforeAll(() => {
  large = world({}, shared);
  const project = join(large.home, ".claude", "projects", "p"), pad = "é x".repeat(4000);
  mkdirSync(project, { recursive: true });
  for (let s = 0; s < FILES; s++) {
    const fd = openSync(join(project, `s${s}.jsonl`), "w");
    for (let size = 0, i = 0; size < 8 * MB; i++) {
      const id = `toolu_${s}_${i}`, deny = i % 50 === 0;
      size += writeSync(fd, `${call(id, `m${i}`, `git show /repo/file${i % 9}.ts ${"y".repeat(200)}`)}\n${result(id, (deny ? "PreToolUse hook error " : "ok ") + pad, deny)}\n`);
      if (deny) chain.push(JSON.stringify({ ts: `${DAY}T10:00:00.000Z`, v: 1, origin: "production", event: "PreToolUse", session: `s${s}`, callId: id, tool: "Bash", invocation: (s * 100000 + i).toString(16).padStart(12, "0"), elapsed: 5,
        members: [{ member: "block-read-secrets.sh", occurrence: 0, outcome: "deny", reason: "RULE", elapsed: 2 }] }));
    }
    closeSync(fd);
  }
  writeFileSync(join(large.repo, ".claude", "logs", "hook-runs.jsonl"), chain.join("\n") + "\n");
});
afterAll(() => { for (const f of shared.splice(0)) f(); });

test("large session transcripts leave the server small and responsive, and the answer still joins every refusal", async () => {
  const get = serve(large.env);
  Bun.gc(true);
  const before = process.memoryUsage().rss;
  let last = performance.now(), stall = 0;
  const tick = setInterval(() => { const t = performance.now(); stall = Math.max(stall, t - last); last = t; }, 10);
  const body: any = await (await get("/api/tool-health")).json();
  clearInterval(tick);
  const grown = (process.memoryUsage().rss - before) / MB;
  expect(body.guard_fp).toMatchObject({ state: "ok", denies: chain.length, joined: chain.length, transcripts: FILES });
  expect(grown).toBeLessThan(100);
  expect(stall).toBeLessThan(1000);
  const child = Number(spawnSync("ps", ["-o", "rss=", "-p", String(toolHealthRunner.stats().pid)], { encoding: "utf8" }).stdout) / 1024;
  expect(child).toBeGreaterThan(0);
  expect(child).toBeLessThan(600);
});

test("a source that never answers gives a 504 in time, other routes still answer, and the stuck reader is killed and replaced", async () => {
  const w = world({ HIMMEL_TOOL_HEALTH_WAIT_MS: "400", HIMMEL_TOOL_HEALTH_LIMIT_MS: "1500" });
  blockedLedger(w);
  const get = serve(w.env), stuck = get("/api/tool-health");
  expect(await Promise.race([stuck.then(() => "tool health"), get("/api/mode").then(() => "the other route")])).toBe("the other route");
  const res = await stuck, body: any = await res.json();
  expect(res.status).toBe(504);
  expect(body).toMatchObject({ state: "error", error: "tool-health-timeout" });
  expect(body.reason).toContain("did not finish");
  const first = toolHealthRunner.stats();
  expect(first).toMatchObject({ jobs: 1 });
  expect(first.pid).toBeGreaterThan(0);
  w.env.HIMMEL_TOOL_HEALTH_WAIT_MS = "20000";
  const joined = await get("/api/tool-health");
  expect(joined.status).toBe(504);
  expect(((await joined.json()) as any).reason).toContain("was stopped");
  expect(toolHealthRunner.stats()).toMatchObject({ jobs: 0, pid: null, spawns: first.spawns });
  unlinkSync(w.ledger); writeFileSync(w.ledger, leg("a", 7) + "\n");
  w.env.HIMMEL_TOOL_HEALTH_LIMIT_MS = "20000";
  const next = await get("/api/tool-health");
  expect(next.status).toBe(200);
  expect(((await next.json()) as any).tools[0]).toMatchObject({ tool: "Bash", calls: 7 });
  expect(toolHealthRunner.stats().spawns).toBe(first.spawns + 1);
});

test("repeated clicks share one job, and only a few different views may wait at once", async () => {
  const w = world({ HIMMEL_TOOL_HEALTH_WAIT_MS: "500", HIMMEL_TOOL_HEALTH_LIMIT_MS: "5000" });
  blockedLedger(w);
  const runner = createToolHealthRunner();
  undo.push(() => runner.stop());
  const read = (q: string) => runner.read(w.env, w.repo, new URLSearchParams(q), NOW);
  const same = Array.from({ length: 20 }, (_, i) => read(`days=7&nonce=${i}`));
  expect(runner.stats()).toMatchObject({ jobs: 1, spawns: 1 });
  const others = Array.from({ length: MAX_JOBS + 2 }, (_, i) => read(`profile=p${i}`));
  expect(runner.stats()).toMatchObject({ jobs: MAX_JOBS, spawns: 1 });
  expect((await Promise.all(same)).map((r) => r.status)).toEqual(Array(20).fill(504));
  expect((await Promise.all(others)).map((r) => r.status).sort()).toEqual([503, 503, 503, ...Array(MAX_JOBS - 1).fill(504)]);
});

test("a reader process that dies is a 503, never an endless wait, and the default wait is under the server's idle limit", async () => {
  const w = world(), entry = join(w.root, "dies.ts");
  writeFileSync(entry, "process.exit(3);\n");
  const runner = createToolHealthRunner(entry);
  undo.push(() => runner.stop());
  const r = await runner.read(w.env, w.repo, new URLSearchParams(), NOW);
  expect(r).toMatchObject({ status: 503, body: { state: "error", error: "tool-health-failed" } });
  expect(WAIT_MS).toBeLessThan(60_000);
});

(process.platform === "win32" ? test.skip : test)("the hard limit also ends a subprocess the reader is blocked on", async () => {
  const w = world({ HIMMEL_TOOL_HEALTH_WAIT_MS: "20000", HIMMEL_TOOL_HEALTH_LIMIT_MS: "2000" }), entry = join(w.root, "blocked.ts"), nap = `37.${process.pid}`;
  writeFileSync(entry, `import { spawnSync } from "node:child_process";\nprocess.on("message", () => spawnSync("sleep", ["${nap}"]));\n`);
  const runner = createToolHealthRunner(entry);
  undo.push(() => runner.stop());
  const napping = () => spawnSync("pgrep", ["-f", `^sleep ${nap}$`]).status === 0;
  const reply = runner.read(w.env, w.repo, new URLSearchParams(), NOW);
  let started = false;
  for (let i = 0; i < 40 && !(started = napping()); i++) await Bun.sleep(100);
  expect(started).toBe(true);
  expect((await reply).status).toBe(504);
  await Bun.sleep(200);
  expect(napping()).toBe(false);
}, 20_000);

(process.platform === "win32" ? test.skip : test)("a slow read that failed is not reused: the next request reads again", async () => {
  const w = world(), bin = join(w.root, "bin"), reads = join(w.root, "reads.log");
  mkdirSync(bin);
  writeFileSync(join(bin, "node"), `#!/bin/sh\necho read >> '${reads}'\nsleep 2.5\necho "archive gone" >&2\nexit 1\n`, { mode: 0o755 });
  writeFileSync(w.ledger, leg("a", 1) + "\n"); writeFileSync(`${w.ledger}.manifest.json`, "{}");
  w.env.PATH = `${bin}:${w.env.PATH}`;
  const runner = createToolHealthRunner();
  undo.push(() => runner.stop());
  for (let i = 0; i < 2; i++) {
    const r: any = await runner.read(w.env, w.repo, new URLSearchParams(), NOW);
    expect(r.body).toMatchObject({ state: "incomplete", reason: "eval-runs archive unreadable: archive gone" });
  }
  expect(readFileSync(reads, "utf8")).toBe("read\nread\n");
  expect(runner.stats().cached).toBe(0);
}, 20_000);

test("the T3 read takes only the asked window from the store and folds equal rows into one", () => {
  const w = world(), dir = join(w.home, ".t3", "userdata");
  mkdirSync(dir, { recursive: true });
  const db = new Database(join(dir, "statev2.sqlite"));
  db.exec(`CREATE TABLE orchestration_v2_projection_turn_items (turn_item_id TEXT PRIMARY KEY, thread_id TEXT, provider_thread_id TEXT, type TEXT, status TEXT, updated_at TEXT, payload_json TEXT);
    CREATE TABLE orchestration_v2_projection_provider_threads (provider_thread_id TEXT PRIMARY KEY, thread_id TEXT, payload_json TEXT);
    CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT PRIMARY KEY, provider_instance_id TEXT, payload_json TEXT);`);
  db.transaction(() => { for (let i = 0; i < 400; i++) db.run("INSERT INTO orchestration_v2_projection_turn_items VALUES (?,?,?,?,?,?,?)", [`i${i}`, "t", "p", "command_execution", "failed", `${i < 300 ? "2026-10-01" : DAY}T10:00:00.000Z`,
    i < 300 ? "not json, so reading an old payload fails the query" : JSON.stringify({ output: `Error: PreToolUse:Bash hook error: read-clamp: refused file ${i}` })]); })();
  db.close();
  expect(readT3ToolRows({ HOME: w.home })).toBeNull();
  expect(readT3ToolRows({ HOME: w.home }, "2026-12-17")).toEqual([{ thread: "t", session: null, day: DAY, tool: "Bash", status: "failed", head: "read-clamp", missing: false, n: 100, instance: null, model: null }]);
});

test("lines come out whole across read chunks", () => {
  const w = world(), file = join(w.root, "lines.txt"), lines = ["é".repeat(700_000), "b", "x".repeat(2 * MB + 5), "", "é last"];
  for (const end of ["", "\n"]) {
    writeFileSync(file, lines.join("\n") + end);
    const got: string[] = [];
    eachLine(file, (l: string) => got.push(l));
    expect(got.filter(Boolean).map((l) => [l.length, l.slice(0, 3), l.slice(-3)])).toEqual(lines.filter(Boolean).map((l) => [l.length, l.slice(0, 3), l.slice(-3)]));
  }
});

test("a read budget leaves out the oldest transcripts and says how many; the page says it too", () => {
  const w = world(), file = join(w.root, "a.jsonl");
  writeFileSync(file, [call("d1", "m1", "cat /repo/a.ts"), result("d1", "PreToolUse hook error", true), call("c2", "m2", "cat /repo/a.ts"), result("c2", "fine")].join("\n"));
  const denies = new Map([["d1", { members: new Set(["read-clamp.sh"]), session: "s", tool: "Bash", ts: `${DAY}T10:00:00Z` }]]), transcripts = new Map([["s", [file]]]);
  const cut = guardFalsePositives(denies, transcripts, { maxBytes: 10 });
  expect(cut).toMatchObject({ joined: 0, transcripts_skipped: 1 });
  const full = guardFalsePositives(denies, transcripts);
  expect(full).toMatchObject({ joined: 1, guards: [{ reached_anyway: 1, reshaped: 1, reaction_tokens: 3, reaction_cache_read_tokens: 10 }] });
  expect(full).not.toHaveProperty("transcripts_skipped");
  const page = (fp: object) => renderToolHealth({ data: { state: "ok", tools: [{ tool: "Bash", calls: 1, failures: 0, errors: 0, denials: 0, classes: [], trend: [], sessions: [], tool_call_ids: [] }], hooks: [], daily: [], filters: {}, selected: {}, guard_fp: { state: "ok", ...fp } } }, "", { tab: "overview" });
  expect(page(cut)).toContain("1 older session transcripts were left out");
  expect(page(full)).not.toContain("left out of this read");
});

test("the page stops loading and names the failure on a 504, a 503 and a server that never answers", async () => {
  for (const [get, words] of [
    [async () => { throw new Error("/api/tool-health failed (504)"); }, "took too long"],
    [async () => { throw new Error("/api/tool-health failed (503)"); }, "could not build the page"],
    [() => new Promise(() => {}), "did not answer in time"],
  ] as [() => Promise<unknown>, string][]) {
    const loader = toolHealthLoader({ get, limitMs: 50 } as any);
    await loader.load("");
    expect(loader.state).toMatchObject({ loading: false, data: null });
    expect(loadErrorText(loader.state.error)).toContain(words);
    const html = renderToolHealth(loader.state, "");
    expect(html).toContain("Tool health could not load. Retry.");
    expect(html).toContain(words);
    expect(html).not.toContain("Loading recorded observations");
  }
});
