// three seeded digests exercise the real ledger writer and server rate math.
import { test, expect, afterEach } from "bun:test";
import { appendFileSync, chmodSync, existsSync, mkdirSync, mkdtempSync, readFileSync, renameSync, statSync, truncateSync, writeFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";
import * as sources from "../health-sources";
import { chainLogPaths, chainWindow, createChainReader, readChainLogs, rollupChain } from "../../eval/worker-digest/chain-incidents.mjs";
import { GUARD_FP_VERDICT, guardFpFromLogs, guardVerdict, rollupToolHealth } from "../../eval/worker-digest/tool-health.mjs";
import { buildRecord } from "../../eval/worker-digest/tool-health-record.mjs";
import { startServer } from "../server";
import { navLinks, parseLanding } from "../public/nav.js";
import { telemetryWorld, type TelemetryWorld } from "./telemetry-fixture";
import { readT3ToolRowsAsync } from "../t3-tool-health";
import { readStoreCoverage } from "../../telemetry/read.mjs";
import { Database } from "bun:sqlite";

const dirs: string[] = [];
afterEach(() => { for (const d of dirs.splice(0)) rmSync(d, { recursive: true, force: true }); });
const agent = { id: "main", role: "agent", kind: null, model: "gpt-6.1-sol" };
const isolated = (dir: string) => ({ ...process.env, HOME: dir, HIMMELCTL_CACHE_DIR: join(dir, "himmelctl-cache") });
function seed() {
  const dir = mkdtempSync(join(tmpdir(), "tool-health-")); dirs.push(dir);
  const evals = join(dir, "eval.jsonl"), failures = join(dir, "fail.jsonl");
  const samples = [
    { lane: "native", bash: 10, read: 10, errors: 2, denied: 1, recovered: true },
    { lane: "openrouter", bash: 30, read: 10, errors: 1, denied: 3, recovered: false },
    { lane: "native", bash: 10, read: 0, errors: 0, denied: 1, recovered: null },
  ];
  for (const [i, s] of samples.entries()) {
    const session = `48160000-0000-4000-8000-00000000000${i}`;
    const row = (cls: string, count: number, recovered: boolean | null) => ({ session, agent, class: cls, failure: cls.split("/")[0], count, recovered, identical_retry: null, first_ts: Date.parse("2026-10-07T12:00:00Z"), last_ts: Date.parse("2026-10-07T12:00:01Z"), tool_call_ids: [`toolu_${i}`] });
    const digest = { digest_v: 2, mapper_v: 1, trajectory_v: 1, session, status: "ok", model: agent.model,
      lane: s.lane, started_ts: Date.parse("2026-10-07T12:00:00Z"), agents: [agent],
      metrics: { tool_calls: s.bash + s.read, turns: 1, tool_calls_by_tool: { Bash: s.bash, Read: s.read }, tool_failures_by_tool: { Bash: s.errors + s.denied } },
      tool_health: [{ agent, lane: s.lane, tool: "Bash", calls: s.bash, failures: s.errors + s.denied, errors: s.errors, denials: s.denied, classes: { ...(s.denied ? { "denied/read-clamp": s.denied } : {}), ...(s.errors ? { "error/Bash": s.errors } : {}) } }, { agent, lane: s.lane, tool: "Read", calls: s.read, failures: 0, errors: 0, denials: 0, classes: {} }],
      failures: [row("denied/read-clamp", s.denied, s.recovered), ...(s.errors ? [row("error/Bash", s.errors, null)] : [])] };
    const file = join(dir, `digest${i}.json`); writeFileSync(file, JSON.stringify(digest));
    const r = Bun.spawnSync(["python3", resolve(import.meta.dir, "../../eval/worker-digest/worker_ledger.py"), "record", "--digest", file, "--lane", s.lane, "--worker", `N${i + 1}`, "--failures-ledger", failures, "--eval-ledger", evals, "--state-dir", join(dir, "state")], { env: isolated(dir) });
    expect(r.exitCode).toBe(0);
  }
  const config = join(dir, "claude-config"); mkdirSync(config);
  return { HOME: dir, HIMMEL_EVAL_RUNS_LEDGER: evals, HIMMEL_WORKER_SESSION_FAILURES_LEDGER: failures, CLAUDE_CONFIG_DIR: config };
}
const read = (env: object, query = new URLSearchParams()) => (sources as any).readToolHealth(env, query, Date.parse("2026-10-07T23:59:00Z"));

test("three digests use weighted calls, not the mean of session percentages", () => {
  expect(typeof (sources as any).readToolHealth).toBe("function");
  const data = read(seed());
  expect(data.state).toBe("ok");
  expect(data.tools.find((r: any) => r.tool === "Bash")).toMatchObject({ calls: 50, failures: 8, rate: 0.16, error_rate: 0.06, recovery_rate: 0.25 });
  expect(data.hooks.find((r: any) => r.class === "denied/read-clamp")).toMatchObject({ calls: 50, failures: 5, rate: 0.1 });
  expect(data.daily.find((r: any) => r.lane === "native" && r.tool === "Bash")).toMatchObject({ day: "2026-10-07", calls: 20, failures: 4, rate: 0.2 });
  expect(data.tools.find((r: any) => r.tool === "Bash").trend).toHaveLength(7);
});

test("a Claude journal's missing-tool calls and real tool names survive the digest, the ledger and the rollup", () => {
  const dir = mkdtempSync(join(tmpdir(), "tool-health-missing-")); dirs.push(dir);
  const session = "48160000-0000-4000-8000-0000000000aa", lines: string[] = [];
  const pair = (id: string, name: string, text: string) => {
    lines.push(JSON.stringify({ type: "assistant", uuid: `a-${id}`, message: { model: "claude-sonnet-5-5", id: `msg_${id}`, role: "assistant", content: [{ type: "tool_use", id, name, input: {} }] }, sessionId: session, timestamp: "2026-10-07T12:00:01.000Z", isSidechain: false }));
    lines.push(JSON.stringify({ type: "user", uuid: `u-${id}`, message: { role: "user", content: [{ type: "tool_result", tool_use_id: id, content: text, is_error: true }] }, sessionId: session, timestamp: "2026-10-07T12:00:02.000Z", isSidechain: false }));
  };
  pair("t1", "Grep", "<tool_use_error>Error: No such tool available: Grep. Grep is disabled for this session.</tool_use_error>");
  pair("t2", "Grep", "Error: No such tool available: Grep");
  pair("t3", "Glob", "Tool 'Glob' not found");
  pair("t4", "Monitor", "Monitor crashed: the runner is gone");
  const journalFile = join(dir, `${session}.jsonl`); writeFileSync(journalFile, lines.join("\n") + "\n");
  const dig = Bun.spawnSync(["bun", resolve(import.meta.dir, "../../eval/worker-digest/worker-digest.ts"), "--transcript", journalFile], { env: isolated(dir) });
  expect(dig.exitCode).toBe(0);
  const file = join(dir, "digest.json"); writeFileSync(file, dig.stdout.toString());
  const evals = join(dir, "eval.jsonl"), failures = join(dir, "fail.jsonl");
  const rec = Bun.spawnSync(["python3", resolve(import.meta.dir, "../../eval/worker-digest/worker_ledger.py"), "record", "--digest", file, "--lane", "native", "--worker", "N9", "--failures-ledger", failures, "--eval-ledger", evals, "--state-dir", join(dir, "state")], { env: isolated(dir) });
  expect(rec.exitCode).toBe(0);
  const data = read({ HOME: dir, HIMMEL_EVAL_RUNS_LEDGER: evals, HIMMEL_WORKER_SESSION_FAILURES_LEDGER: failures, CLAUDE_CONFIG_DIR: join(dir, "claude-config") });
  const tool = (n: string) => data.tools.find((r: any) => r.tool === n);
  expect(tool("Grep")).toMatchObject({ calls: 2, failures: 0, errors: 0, rate: 0, error_rate: 0 });
  expect(tool("Glob")).toMatchObject({ calls: 1, failures: 0, errors: 0, rate: 0 });
  expect(tool("Monitor")).toMatchObject({ calls: 1, failures: 1, errors: 1, rate: 1 });
  expect(tool("other")).toBeUndefined();
});

test("lane filters and comparisons use per-lane call totals; recovery excludes unknown rows", () => {
  const env = seed(), data = read(env, new URLSearchParams({ lane: "native", days: "30" }));
  expect(data.tools.find((r: any) => r.tool === "Bash")).toMatchObject({ calls: 20, failures: 4, rate: 0.2, recovery_rate: 1 });
  expect(data.tools.find((r: any) => r.tool === "Bash").trend).toHaveLength(30);
  const comparison = read(env).comparison.find((r: any) => r.metric === "calls_per_100" && r.key === "Bash");
  expect(comparison.values.native).toBeCloseTo(200 / 3);
  expect(comparison.values.openrouter).toBe(75);
  expect(comparison.delta.openrouter).toBeCloseTo(25 / 3);
  expect(read(env, new URLSearchParams({ model: "absent" })).tools).toEqual([]);
  expect(read(env, new URLSearchParams({ role: "console" })).tools).toEqual([]);
});

test("legacy digests keep failures visible without inventing a zero rate", () => {
  const env = seed();
  const lines = readFileSync(env.HIMMEL_EVAL_RUNS_LEDGER, "utf8").trim().split("\n").map((l: string) => JSON.parse(l));
  for (const r of lines) { delete r.meta.tool_health; r.config.digest_v = 1; }
  writeFileSync(env.HIMMEL_EVAL_RUNS_LEDGER, lines.map(JSON.stringify).join("\n") + "\n");
  const data = read(env);
  expect(data.tools.find((r: any) => r.tool === "Bash")).toMatchObject({ calls: null, failures: 3, rate: null });
  expect(data.tools.find((r: any) => r.tool === "(unknown)")).toMatchObject({ calls: null, failures: 5, denials: 5, rate: null });
  expect(data.hooks[0].rate).toBeNull();
});

test("recorded worker-doc lane overrides extractor provenance and stamps every persisted tool row", () => {
  const env = seed(), dir = dirs[dirs.length - 1];
  const doc = join(dir, "worker.md"), file = join(dir, "digest0.json"), evals = join(dir, "doc-eval.jsonl"), state = join(dir, "doc-state");
  writeFileSync(doc, "> Sibling N2 uses native lane.\n# N1 (gpt-6.1-sol, cloud lane, headed)\n");
  const r = Bun.spawnSync(["python3", resolve(import.meta.dir, "../../eval/worker-digest/worker_ledger.py"), "record", "--digest", file, "--doc", doc, "--worker", "N1", "--failures-ledger", join(dir, "doc-fail.jsonl"), "--eval-ledger", evals, "--state-dir", state], { env: isolated(dir) });
  expect(r.exitCode).toBe(0);
  const row = JSON.parse(readFileSync(evals, "utf8"));
  expect(row.lane).toBe("cloud");
  expect(row.meta.tool_health.every((h: any) => h.lane === "cloud")).toBe(true);
  const saved = JSON.parse(readFileSync(join(state, "48160000-0000-4000-8000-000000000000.json"), "utf8"));
  expect(saved.lane).toBe("cloud");
  expect(saved.tool_health.every((h: any) => h.lane === "cloud")).toBe(true);
  expect(read({ ...env, HIMMEL_EVAL_RUNS_LEDGER: evals }).daily[0].lane).toBe("cloud");
});

test("a native launch record in the caller's cache does not override the worker doc's cloud lane", () => {
  const parent = mkdtempSync(join(tmpdir(), "tool-health-parent-")); dirs.push(parent);
  mkdirSync(join(parent, "launch-logs"));
  writeFileSync(join(parent, "launch-logs", "worker.log"), "headed-arm-worker: profile=user lane=native model=opus role=resume session=worker launched=2026-11-28T06:41:13Z\n");
  const saved = { HOME: process.env.HOME, HIMMELCTL_CACHE_DIR: process.env.HIMMELCTL_CACHE_DIR };
  process.env.HOME = parent; process.env.HIMMELCTL_CACHE_DIR = parent;
  try {
    seed(); const dir = dirs[dirs.length - 1];
    const doc = join(dir, "worker.md"), evals = join(dir, "parent-eval.jsonl");
    writeFileSync(doc, "# N1 (gpt-6.1-sol, cloud lane, headed)\n");
    const r = Bun.spawnSync(["python3", resolve(import.meta.dir, "../../eval/worker-digest/worker_ledger.py"), "record", "--digest", join(dir, "digest0.json"), "--doc", doc, "--worker", "N1", "--failures-ledger", join(dir, "parent-fail.jsonl"), "--eval-ledger", evals, "--state-dir", join(dir, "parent-state")], { env: isolated(dir) });
    expect(r.exitCode).toBe(0);
    expect(JSON.parse(readFileSync(evals, "utf8")).lane).toBe("cloud");
  } finally {
    for (const [k, v] of Object.entries(saved)) { if (v === undefined) delete process.env[k]; else process.env[k] = v; }
  }
});

test("a session with no tool_health is left out of the denominators and counted, so the window keeps its numbers", () => {
  const env = seed();
  const rows = readFileSync(env.HIMMEL_EVAL_RUNS_LEDGER, "utf8").trim().split("\n").map((l: string) => JSON.parse(l));
  delete rows[0].meta.tool_health;
  writeFileSync(env.HIMMEL_EVAL_RUNS_LEDGER, rows.map(JSON.stringify).join("\n") + "\n");
  const data = read(env, new URLSearchParams({ days: "30" }));
  expect(data.tools.find((r: any) => r.tool === "Bash")).toMatchObject({ calls: 40, failures: 5, rate: 0.125 });
  expect(data.hooks.find((r: any) => r.class === "denied/read-clamp")).toMatchObject({ calls: 40, failures: 4, rate: 0.1 });
  expect(data.totalCalls).toBe(50);
  expect(data.coverage).toMatchObject({ sessions: 2, without_tool_health: 1 });
  expect(read(seed(), new URLSearchParams({ days: "30" })).coverage).toMatchObject({ sessions: 3, without_tool_health: 0 });
});

test("Bash command failures split by the exit code the digest kept", () => {
  const env = seed();
  const rows = readFileSync(env.HIMMEL_EVAL_RUNS_LEDGER, "utf8").trim().split("\n").map((l: string) => JSON.parse(l));
  for (const h of rows[0].meta.tool_health) if (h.tool === "Bash") h.bash_calls = [["toolu_a", "git", "command", 1], ["toolu_b", "git", "command", 2], ["toolu_c", "git", "command", 1], ["toolu_d", "cat", "guard"], ["toolu_e", "git", null]];
  writeFileSync(env.HIMMEL_EVAL_RUNS_LEDGER, rows.map(JSON.stringify).join("\n") + "\n");
  const data = read(env, new URLSearchParams({ days: "30" }));
  expect(data.bash.exit_codes).toEqual([{ code: 1, count: 2 }, { code: 2, count: 1 }]);
  expect(data.bash.commands.find((c: any) => c.head === "git")).toMatchObject({ calls: 4, failures: 3, exit: { "1": 2, "2": 1 } });
  expect(data.bash.commands.find((c: any) => c.head === "cat")).toMatchObject({ failures: 1, exit: {} });
});

test("coverage names the rtk sessions and Bash calls that no digest accounts for", () => {
  const env = seed();
  const digested = ["48160000-0000-4000-8000-000000000000", "48160000-0000-4000-8000-000000000001"];
  const sessions = new Map([[digested[0], 10], [digested[1], 30], ["99990000-0000-4000-8000-000000000009", 7], ["99990000-0000-4000-8000-00000000000a", 5]]);
  const rtk: any = () => ({ state: "absent" });
  rtk.coverage = (first: string, last: string) => ({ state: "ok", first, last, sessions });
  const data = (sources as any).readToolHealth(env, new URLSearchParams({ days: "30" }), Date.parse("2026-10-07T23:59:00Z"), { rtk });
  expect(data.coverage.rtk).toEqual({ state: "ok", undigested_sessions: 2, undigested_calls: 12 });
  expect(data.coverage.rtk.first).toBeUndefined();
  const plain = (sources as any).readToolHealth(env, new URLSearchParams(), Date.parse("2026-10-07T23:59:00Z"), { rtk: () => ({ state: "absent" }) });
  expect(plain.coverage.rtk).toEqual({ state: "not-read", undigested_sessions: null, undigested_calls: null });
});

test("a mixed legacy population leaves the legacy session out of every denominator and failure count", () => {
  const env = seed();
  const rows = readFileSync(env.HIMMEL_EVAL_RUNS_LEDGER, "utf8").trim().split("\n").map((l: string) => JSON.parse(l));
  delete rows[0].meta.tool_health;
  writeFileSync(env.HIMMEL_EVAL_RUNS_LEDGER, rows.map(JSON.stringify).join("\n") + "\n");
  const data = read(env);
  expect(data.tools.find((r: any) => r.tool === "Bash")).toMatchObject({ calls: 40, failures: 5, rate: 0.125 });
  expect(data.tools.find((r: any) => r.tool === "(unknown)")).toBeUndefined();
  expect(data.tools.reduce((n: number, t: any) => n + t.failures, 0)).toBe(5);
  expect(data.daily.find((r: any) => r.tool === "Bash" && r.lane === "native")).toMatchObject({ calls: 10, rate: 0.1 });
  expect(read(env, new URLSearchParams({ lane: "openrouter" })).tools.find((r: any) => r.tool === "Bash").calls).toBe(30);
});

test("a session spanning midnight assigns each call cohort to its actual UTC day", () => {
  const env = seed();
  const rows = readFileSync(env.HIMMEL_EVAL_RUNS_LEDGER, "utf8").trim().split("\n").map((l: string) => JSON.parse(l));
  for (const h of rows[0].meta.tool_health) h.day = "2026-10-06";
  writeFileSync(env.HIMMEL_EVAL_RUNS_LEDGER, rows.map(JSON.stringify).join("\n") + "\n");
  const data = read(env);
  expect(data.daily.find((r: any) => r.day === "2026-10-06" && r.tool === "Bash")).toMatchObject({ calls: 10, failures: 3 });
  expect(data.daily.find((r: any) => r.day === "2026-10-07" && r.lane === "native" && r.tool === "Bash")).toMatchObject({ calls: 10, failures: 1 });
});

test("since retains current-day tool cohorts from sessions started before the cutoff", () => {
  const env = seed();
  const rows = readFileSync(env.HIMMEL_EVAL_RUNS_LEDGER, "utf8").trim().split("\n").map((l: string) => JSON.parse(l));
  rows[0].meta.started_ts = Date.parse("2026-10-06T23:00:00Z");
  for (const h of rows[0].meta.tool_health) h.day = "2026-10-07";
  writeFileSync(env.HIMMEL_EVAL_RUNS_LEDGER, rows.map(JSON.stringify).join("\n") + "\n");
  const data = read(env, new URLSearchParams({ since: "2026-10-07T00:00:00Z" }));
  expect(data.tools.find((r: any) => r.tool === "Bash")).toMatchObject({ calls: 50, failures: 8 });
});

test("intraday since never presents whole-day calls as an exact shift denominator", () => {
  const data = read(seed(), new URLSearchParams({ since: "2026-10-07T13:00:00Z" }));
  expect(data.tools.find((r: any) => r.tool === "Bash")).toMatchObject({ calls: null, failures: 8, rate: null });
  expect(data.hooks[0]).toMatchObject({ calls: null, rate: null });
  expect(data.daily.find((r: any) => r.tool === "Bash").calls).toBeNull();
  expect(data.daily_hooks[0].calls).toBeNull();
});

test("a very old since keeps the trend to a year and the window honest", () => {
  const data = read(seed(), new URLSearchParams({ since: "1970-01-01T00:00:00Z" }));
  const trend = data.tools.find((r: any) => r.tool === "Bash").trend;
  expect(trend.length).toBe(366);
  expect(trend[365].day).toBe("2026-10-07");
  expect(data.window_days).toBeGreaterThan(20000);
});

function copiedPair(cls: string, failure: string, errors: number) {
  const row = { agent: { id: "main" }, day: "2026-10-07", tool: "Read", calls: 10, failures: 1, errors, denials: 0, classes: { [cls]: 1 } };
  return rollupToolHealth(["s0", "s1"].map((run_id) => ({ eval: "leg-trajectory", run_id, status: "ok", ts: "2026-10-07T08:00:00Z", lane: "native", config: { digest_v: 3 }, meta: { leg: "N1", tool_health: [row] } })),
    ["s0", "s1"].map((session) => ({ session, class: cls, failure, count: 1, agent: { id: "main" }, tool_call_ids: ["toolu_1"] })), new URLSearchParams("days=7"), Date.parse("2026-10-07T23:59:00Z"));
}

test("a rate that counts a left-out copy says so beside the count", async () => {
  const { renderToolHealth } = await import("../public/tool-health.js");
  const data = copiedPair("error/Read", "error", 1);
  const html = renderToolHealth({ data }, "t");
  expect(html).toContain("1 (+1 copied) of 20 calls");
  expect(html).toContain("Read · 1 (+1 copied) of 20 calls");
  expect(renderToolHealth({ data }, "t", { tool: "Read" })).toContain("1 (+1 copied)");
});

test("a blocked report two sessions hold is not taken off the failures twice", () => {
  expect(copiedPair("blocked/-", "blocked", 0).tools[0]).toMatchObject({ failures: 0, copied: 0, rate: 0, blocked: 2 });
});

test("the trend heading names the since window, not the days switch", async () => {
  const { renderToolHealth } = await import("../public/tool-health.js");
  const html = renderToolHealth({ data: read(seed(), new URLSearchParams({ since: "2026-09-27T00:00:00Z" })) }, "t", { tool: "Bash" });
  expect(html).toContain("11-day trend");
  expect(html).not.toContain("7-day trend");
});

test("daily charts draw no AFK shift band even if a caller passes a shift object", async () => {
  const { renderToolHealth } = await import("../public/tool-health.js");
  const html = renderToolHealth({ data: read(seed()), shift: { shift: { opened: "2026-10-07T00:00:00Z", closed: "2026-10-07T12:00:00Z" } } }, "t");
  expect(html).not.toContain("shiftband");
  expect(html).not.toContain("AFK shift");
});

test("v2 text-only subagent failures do not poison complete tool denominators", () => {
  const env = seed();
  const textFailure = { session: "48160000-0000-4000-8000-000000000000", agent: { ...agent, id: "child" }, class: "blocked/report", failure: "blocked", count: 1, recovered: null };
  writeFileSync(env.HIMMEL_WORKER_SESSION_FAILURES_LEDGER, readFileSync(env.HIMMEL_WORKER_SESSION_FAILURES_LEDGER, "utf8") + JSON.stringify(textFailure) + "\n");
  const data = read(env);
  expect(data.tools.find((r: any) => r.tool === "Bash")).toMatchObject({ calls: 50, rate: 0.16 });
  expect(data.hooks[0]).toMatchObject({ calls: 50, rate: 0.1 });
});

test("daily hook rates include successful sessions in the same lane population", () => {
  const data = read(seed());
  expect(data.daily_hooks.find((r: any) => r.lane === "native")).toMatchObject({ day: "2026-10-07", calls: 20, failures: 2, rate: 0.1 });
});

test("partial digests preserve observations without claiming complete denominators", () => {
  const env = seed();
  const rows = readFileSync(env.HIMMEL_EVAL_RUNS_LEDGER, "utf8").trim().split("\n").map((l: string) => JSON.parse(l));
  rows[0].status = "partial";
  writeFileSync(env.HIMMEL_EVAL_RUNS_LEDGER, rows.map(JSON.stringify).join("\n") + "\n");
  const data = read(env);
  expect(data.tools.find((r: any) => r.tool === "Bash")).toMatchObject({ calls: null, failures: 8, rate: null });
  expect(data.hooks[0].calls).toBeNull();
});

test("out-of-range numeric timestamps skip malformed rows instead of throwing", () => {
  const env = seed();
  const rows = readFileSync(env.HIMMEL_EVAL_RUNS_LEDGER, "utf8").trim().split("\n").map((l: string) => JSON.parse(l));
  rows[0].meta.started_ts = 1e30;
  writeFileSync(env.HIMMEL_EVAL_RUNS_LEDGER, rows.map(JSON.stringify).join("\n") + "\n");
  expect(read(env).tools.find((r: any) => r.tool === "Bash")).toMatchObject({ calls: 40, failures: 5 });
});

test("missing ledgers degrade to no data", () => {
  expect(read({ HIMMEL_EVAL_RUNS_LEDGER: "/no/evals", HIMMEL_WORKER_SESSION_FAILURES_LEDGER: "/no/failures" })).toMatchObject({ state: "absent", tools: [] });
});

test("authenticated read-only route renders the seeded rates and session drilldown", async () => {
  const token = "a".repeat(64), env = seed();
  const s = startServer({ onIdle: () => {}, port: 0, token, now: () => Date.parse("2026-10-07T23:59:00Z"), env: { PATH: process.env.PATH, CONFIG_UI_HIMMELCTL: join(import.meta.dir, "stub-himmelctl.js"), ...env } });
  try {
    const url = `http://127.0.0.1:${s.port}/api/tool-health`;
    const res = await fetch(url, { headers: { "X-Himmel-Token": token } });
    expect(res.status).toBe(200);
    expect((await fetch(url)).status).toBe(401);
    expect((await fetch(url, { method: "POST", headers: { "X-Himmel-Token": token } })).status).toBe(405);
    const { renderToolHealth } = await import("../public/tool-health.js");
    const data = await res.json();
    const html = renderToolHealth({ data }, token);
    expect(html).toContain("16.0%");
    expect(html).toContain("10.0%");
    expect(renderToolHealth({ data }, token, { tool: "Bash" })).toContain("48160000-0000-4000-8000-000000000000");
    expect(renderToolHealth(null, token)).toContain("No recorded tool observations in this window");
    expect(renderToolHealth({ data: { state: "absent", selected: { days: 7 } } }, token)).toContain('value="30"');
    data.tools[0].tool = '<img src=x onerror=alert(1)>';
    const escaped = renderToolHealth({ data }, token);
    expect(escaped).not.toContain('<img');
    expect(escaped).toContain('&lt;img');
  } finally { s.stop(); }
});

function seedProfiles() {
  const env = seed();
  const rows = readFileSync(env.HIMMEL_EVAL_RUNS_LEDGER, "utf8").trim().split("\n").map((l: string) => JSON.parse(l));
  rows.forEach((r: any, i: number) => { if (i < 2) for (const h of r.meta.tool_health) h.profile = i === 0 ? "worker-impl" : "judge"; });
  writeFileSync(env.HIMMEL_EVAL_RUNS_LEDGER, rows.map(JSON.stringify).join("\n") + "\n");
  const listing = join(dirs[dirs.length - 1], "listing.json");
  writeFileSync(listing, JSON.stringify({ "worker-impl": { Bash: 0, mcp__qmd__query: 900 }, judge: { Read: 0 } }));
  return { ...env, HIMMEL_PROFILE_LISTING: listing };
}

test("the payload carries a per-profile table, listing cost and drop candidates; unlabelled sessions stay unknown", () => {
  const data = read(seedProfiles());
  expect(data.profiles.map((p: any) => p.profile)).toEqual(["judge", "unknown", "worker-impl"]);
  expect(data.profiles.find((p: any) => p.profile === "worker-impl").tools.find((t: any) => t.tool === "Bash")).toMatchObject({ calls: 10, listing_tokens: 0, verdict: "keep" });
  expect(data.drop_candidates).toEqual([expect.objectContaining({ profile: "worker-impl", tool: "mcp__qmd__query", listing_tokens: 900, calls: 0, window_days: 7 })]);
  expect(read(seed()).drop_candidates).toEqual([]);
});

test("a profile whose other sessions have no tool_health never reads a listed tool as unused", () => {
  const env = seed();
  const rows = readFileSync(env.HIMMEL_EVAL_RUNS_LEDGER, "utf8").trim().split("\n").map((l: string) => JSON.parse(l));
  const [withData, bare] = rows;
  withData.meta.profile = "worker-impl"; for (const h of withData.meta.tool_health) h.profile = "worker-impl";
  bare.meta.profile = "worker-impl"; delete bare.meta.tool_health;
  const nine = Array.from({ length: 9 }, (_, i) => ({ ...structuredClone(bare), run_id: `48160000-0000-4000-8000-00000000010${i}` }));
  writeFileSync(env.HIMMEL_EVAL_RUNS_LEDGER, [withData, ...nine].map((r) => JSON.stringify(r)).join("\n") + "\n");
  const listing = join(dirs[dirs.length - 1], "listing.json");
  writeFileSync(listing, JSON.stringify({ "worker-impl": { Bash: 0, mcp__qmd__query: 900 } }));
  const data = read({ ...env, HIMMEL_PROFILE_LISTING: listing }, new URLSearchParams({ days: "30" }));
  const profile = data.profiles.find((p: any) => p.profile === "worker-impl");
  expect(data.coverage).toMatchObject({ sessions: 1, without_tool_health: 9 });
  expect(profile.tools.find((t: any) => t.tool === "mcp__qmd__query")).toMatchObject({ calls: null, verdict: "keep" });
  expect(data.drop_candidates).toEqual([]);
});

test("the default path prices the Skill listing of the real worker-impl, console-judge and chief profiles without a file or a claude run", async () => {
  const { loadRegistry, resolveProfile } = await import("../../lanes/plugin-profiles.mjs");
  const registry = loadRegistry(), profiles = ["worker-impl", "console-judge", "chief"];
  const env: any = seed();
  const rows = readFileSync(env.HIMMEL_EVAL_RUNS_LEDGER, "utf8").trim().split("\n").map((l: string) => JSON.parse(l));
  rows.forEach((r: any, i: number) => { for (const h of r.meta.tool_health) h.profile = profiles[i]; });
  writeFileSync(env.HIMMEL_EVAL_RUNS_LEDGER, rows.map(JSON.stringify).join("\n") + "\n");
  const ids = new Set<string>();
  for (const p of profiles) for (const [id, on] of Object.entries(resolveProfile(registry, p).enabledPlugins)) if (on) ids.add(id);
  for (const id of ids) {
    const dir = join(env.CLAUDE_CONFIG_DIR, "plugins", "cache", id.split("@")[1], id.split("@")[0], "1.0.0", "skills", "one");
    mkdirSync(dir, { recursive: true });
    writeFileSync(join(dir, "SKILL.md"), `---\nname: one\ndescription: ${"x".repeat(400)}\n---\nbody\n`);
  }
  expect(env.HIMMEL_PROFILE_LISTING).toBeUndefined();
  const data = read(env);
  const skill = (p: string) => data.profiles.find((x: any) => x.profile === p).tools.find((t: any) => t.tool === "Skill");
  for (const p of profiles) expect(skill(p).listing_tokens).toBeGreaterThan(0);
  expect(skill("chief").listing_tokens).toBeLessThanOrEqual(skill("worker-impl").listing_tokens);
  expect(data.drop_candidates.map((d: any) => d.profile).sort()).toEqual([...profiles].sort());
});

test("a same-named plugin from another marketplace does not inflate the profile's Skill listing", async () => {
  const { loadRegistry, resolveProfile } = await import("../../lanes/plugin-profiles.mjs");
  const enabled = Object.entries(resolveProfile(loadRegistry(), "worker-impl").enabledPlugins).filter(([, on]) => on).map(([id]) => id);
  const skillTokens = (decoy: boolean) => {
    const env: any = seed();
    const rows = readFileSync(env.HIMMEL_EVAL_RUNS_LEDGER, "utf8").trim().split("\n").map((l: string) => JSON.parse(l));
    rows.forEach((r: any) => { for (const h of r.meta.tool_health) h.profile = "worker-impl"; });
    writeFileSync(env.HIMMEL_EVAL_RUNS_LEDGER, rows.map(JSON.stringify).join("\n") + "\n");
    const put = (marketplace: string, plugin: string, chars: number) => {
      const dir = join(env.CLAUDE_CONFIG_DIR, "plugins", "cache", marketplace, plugin, "1.0.0", "skills", "one");
      mkdirSync(dir, { recursive: true });
      writeFileSync(join(dir, "SKILL.md"), `---\nname: one\ndescription: ${"x".repeat(chars)}\n---\nbody\n`);
    };
    for (const id of enabled) put(id.split("@")[1], id.split("@")[0], 400);
    if (decoy) put("not-enabled-marketplace", enabled[0].split("@")[0], 4000);
    return read(env).profiles.find((p: any) => p.profile === "worker-impl").tools.find((t: any) => t.tool === "Skill").listing_tokens;
  };
  expect(skillTokens(true)).toBe(skillTokens(false));
});

test("the page shows the per-profile table in plain words and labels the unknown bucket", async () => {
  const { renderToolHealth } = await import("../public/tool-health.js");
  const html = renderToolHealth({ data: read(seedProfiles()) }, "t");
  expect(html).toContain("Tools by launch profile");
  expect(html).toContain("worker-impl");
  expect(html).toContain("judge");
  expect(html).toContain("unknown (launch profile not recorded)");
  expect(html).toContain("mcp__qmd__query");
  expect(html).toContain("Move to on-demand (drop from default)");
  expect(html).toContain("Keep");
  const noCost = renderToolHealth({ data: read(seed()) }, "t");
  expect(noCost).toContain("not measured");
  expect(noCost).not.toContain("Move to on-demand");
  const empty = renderToolHealth({ data: { ...read(seed()), profiles: [] } }, "t");
  expect(empty).toContain("No per-profile data");
  const evil = read(seedProfiles());
  evil.profiles[0].profile = "<b>x</b>";
  expect(renderToolHealth({ data: evil }, "t")).not.toContain("<b>x</b>");
});

test("the page renders the role x lane x profile cross-tab and names the unknown remainder", async () => {
  const { renderToolHealth } = await import("../public/tool-health.js");
  const env = seedSplit();
  const rows = readFileSync(env.HIMMEL_EVAL_RUNS_LEDGER, "utf8").trim().split("\n").map((l: string) => JSON.parse(l));
  rows[2].lane = "unknown"; rows[2].meta.launch_gap = "release-manager";
  writeFileSync(env.HIMMEL_EVAL_RUNS_LEDGER, rows.map((r: any) => JSON.stringify(r)).join("\n") + "\n");
  const html = renderToolHealth({ data: read(env) }, "t");
  expect(html).toContain("Role, lane and profile");
  expect(html).toContain('data-cross-tab="worker native worker-impl"');
  expect(html).toContain('data-cross-tab="judge openrouter console-judge"');
  expect(html).toContain('data-cross-tab="unknown unknown unknown"');
  expect(html).toContain("Lane unknown: 14.3% of calls (1 of 3 sessions)");
  expect(html).toContain("release-manager (1 sessions, 10 calls)");
});

test("Tool health navigation carries tokens only in fragments", () => {
  const token = "a".repeat(64);
  const link = navLinks({ here: "agui", token, current: "fleet", layers: { toolhealth: true } }).find((r: any) => r.id === "toolhealth");
  expect(link?.href).toBe(`/#t=${token}&page=toolhealth`);
  expect(parseLanding(`#t=${token}&page=toolhealth`)?.page).toBe("toolhealth");
});

function seedSplit() {
  const env = seed();
  const rows = readFileSync(env.HIMMEL_EVAL_RUNS_LEDGER, "utf8").trim().split("\n").map((l: string) => JSON.parse(l));
  const profiles = ["worker-impl", "console-judge", undefined];
  const calls = [[["toolu_a", "git", null], ["toolu_b", "git", "command"], ["toolu_c", "cat", "guard"]], [["toolu_d", "gh", "classifier"]], [["toolu_e", "other", "other"]]];
  rows.forEach((r: any, i: number) => { for (const h of r.meta.tool_health) { if (profiles[i]) h.profile = profiles[i]; if (h.tool === "Bash") h.bash_calls = calls[i]; } });
  writeFileSync(env.HIMMEL_EVAL_RUNS_LEDGER, rows.map(JSON.stringify).join("\n") + "\n");
  return env;
}
const readRtk = (env: object, rtk: any, query = new URLSearchParams()) => (sources as any).readToolHealth(env, query, Date.parse("2026-10-07T23:59:00Z"), { rtk });

test("roles map from the launch profile, sum to the fleet, and an unmapped profile is other", async () => {
  const { teamOf } = await import("../../eval/worker-digest/tool-health.mjs");
  expect([teamOf("worker-impl"), teamOf("design-ui"), teamOf("console-judge"), teamOf("unknown"), teamOf("made-up")]).toEqual(["worker", "worker", "judge", "unknown", "other"]);
  const data = read(seedSplit());
  expect(data.teams).toEqual([
    { team: "worker", sessions: 1, calls: 20, failures: 3 },
    { team: "judge", sessions: 1, calls: 40, failures: 4 },
    { team: "unknown", sessions: 1, calls: 10, failures: 1 },
  ]);
  expect(data.teams.reduce((n: number, t: any) => n + t.calls, 0)).toBe(data.totalCalls);
  const one = read(seedSplit(), new URLSearchParams({ team: "judge" }));
  expect(one.tools.find((r: any) => r.tool === "Bash").calls).toBe(30);
  expect(one.teams).toHaveLength(3);
  expect(read(seedSplit(), new URLSearchParams({ team: "nonsense" })).selected.team).toBe("");
});

test("telemetry uses the recorded role even under a bare profile", async () => {
  const env = seedSplit();
  const rows = readFileSync(env.HIMMEL_EVAL_RUNS_LEDGER, "utf8").trim().split("\n").map((l: string) => JSON.parse(l));
  rows[0].meta.launch_role = "judge";
  for (const tool of rows[0].meta.tool_health) tool.profile = "bare";
  writeFileSync(env.HIMMEL_EVAL_RUNS_LEDGER, rows.map((r: any) => JSON.stringify(r)).join("\n") + "\n");
  expect(await page(read(env))).toContain('data-cross-tab="judge native bare"');
});

test("telemetry warns when most sessions have no recorded role", async () => {
  const env = seedSplit();
  expect(await page(read(env))).not.toContain("Most session roles are unknown");
  const rows = readFileSync(env.HIMMEL_EVAL_RUNS_LEDGER, "utf8").trim().split("\n").map((l: string) => JSON.parse(l));
  for (const tool of rows[0].meta.tool_health) delete tool.profile;
  writeFileSync(env.HIMMEL_EVAL_RUNS_LEDGER, rows.map((r: any) => JSON.stringify(r)).join("\n") + "\n");
  expect(await page(read(env))).toContain("Most session roles are unknown (2 of 3)");
});

test("the role x lane x profile cross-tab sums to the fleet and the unknown share is named, not inferred", async () => {
  const { teamOf } = await import("../../eval/worker-digest/tool-health.mjs");
  expect([teamOf("chief"), teamOf("chief-relay"), teamOf("worker-impl"), teamOf("worker-docs"), teamOf("worker-eval")]).toEqual(["chief", "chief-relay", "worker", "worker", "worker"]);
  const data = read(seedSplit());
  expect(data.cross_tab).toEqual([
    { team: "judge", lane: "openrouter", profile: "console-judge", sessions: 1, calls: 40, failures: 4, denials: 3 },
    { team: "unknown", lane: "native", profile: "unknown", sessions: 1, calls: 10, failures: 1, denials: 1 },
    { team: "worker", lane: "native", profile: "worker-impl", sessions: 1, calls: 20, failures: 3, denials: 1 },
  ]);
  expect(data.cross_tab.reduce((n: number, c: any) => n + c.calls, 0)).toBe(data.totalCalls);
  expect(data.attribution).toMatchObject({ calls: 70, lane_unknown_calls: 0, lane_unknown_share: 0, profile_unknown_calls: 10, remainder: [] });
  expect(data.attribution.profile_unknown_share).toBeCloseTo(10 / 70);
  const env = seedSplit();
  const rows = readFileSync(env.HIMMEL_EVAL_RUNS_LEDGER, "utf8").trim().split("\n").map((l: string) => JSON.parse(l));
  rows[2].lane = "unknown"; rows[2].meta.launch_gap = "release-manager";
  writeFileSync(env.HIMMEL_EVAL_RUNS_LEDGER, rows.map((r: any) => JSON.stringify(r)).join("\n") + "\n");
  const gap = read(env).attribution;
  expect(gap.remainder).toEqual([{ kind: "release-manager", sessions: 1, calls: 10 }]);
  expect(gap).toMatchObject({ lane_unknown_calls: 10, lane_unknown_sessions: 1, sessions: 3 });
  delete rows[2].meta.launch_gap;
  writeFileSync(env.HIMMEL_EVAL_RUNS_LEDGER, rows.map((r: any) => JSON.stringify(r)).join("\n") + "\n");
  expect(read(env).attribution.remainder).toEqual([{ kind: "not-restamped", sessions: 1, calls: 10 }]);
});

test("a PreToolUse deny on an mcp tool rolls up as a denial of that tool, not an error", () => {
  const env = seed();
  const rows = readFileSync(env.HIMMEL_EVAL_RUNS_LEDGER, "utf8").trim().split("\n").map((l: string) => JSON.parse(l));
  rows[0].meta.tool_health.push({ agent, lane: "native", tool: "mcp__himmel-bus__read", calls: 2, failures: 2, errors: 1, denials: 1, classes: { "denied/guard-leg-context-handoff": 1, "error/mcp": 1 } });
  writeFileSync(env.HIMMEL_EVAL_RUNS_LEDGER, rows.map((r: any) => JSON.stringify(r)).join("\n") + "\n");
  const mcp = read(env).tools.find((t: any) => t.tool === "mcp__himmel-bus__read");
  expect(mcp).toMatchObject({ calls: 2, failures: 2, errors: 1, denials: 1 });
});

test("Bash rolls up by command head and cause; rtk joins by call id and a missing history stays unread", async () => {
  const env = seedSplit();
  const byId = new Map([["toolu_a", { path: "rtk", deny: false }], ["toolu_c", { path: "bash", deny: true }], ["toolu_d", { path: "bash", deny: false }]]);
  const data = readRtk(env, () => ({ state: "ok", byId, duplicates: 1 }));
  expect(data.bash.commands).toEqual([
    { head: "git", calls: 2, failures: 1, cause: { command: 1, rtk_hook: 0, guard: 0, classifier: 0, other: 0 }, exit: {}, rtk: 1, bash: 0 },
    { head: "cat", calls: 1, failures: 1, cause: { command: 0, rtk_hook: 1, guard: 0, classifier: 0, other: 0 }, exit: {}, rtk: 0, bash: 1 },
    { head: "gh", calls: 1, failures: 1, cause: { command: 0, rtk_hook: 0, guard: 0, classifier: 1, other: 0 }, exit: {}, rtk: 0, bash: 1 },
    { head: "other", calls: 1, failures: 1, cause: { command: 0, rtk_hook: 0, guard: 0, classifier: 0, other: 1 }, exit: {}, rtk: 0, bash: 0 },
  ]);
  expect(data.bash).toMatchObject({ recorded: 5, unrecorded: 45, rtk: { state: "ok", matched: 3, unmatched: 2, duplicates: 1 },
    fleet: { rtk: { calls: 1, failures: 0 }, bash: { calls: 2, failures: 2 }, unmatched: { calls: 2, failures: 2 } } });
  const native = readRtk(env, () => ({ state: "ok", byId, duplicates: 0 }), new URLSearchParams({ lane: "native" }));
  expect(native.bash.commands.map((c: any) => c.head)).toEqual(["git", "cat", "other"]);
  expect(native.bash.fleet.bash.calls).toBe(2);
  expect(read(env).bash.rtk.state).toBe("absent");
  const { readToolHealth: rollupOnly } = await import("../../eval/worker-digest/tool-health.mjs");
  const unread = rollupOnly(env, new URLSearchParams(), Date.parse("2026-10-07T23:59:00Z"));
  expect(unread.bash.rtk).toEqual({ state: "not-read", matched: null, unmatched: null, duplicates: null });
  expect(unread.bash.fleet).toBeNull();
  expect(unread.bash.commands[0].rtk).toBeNull();
  expect(unread.bash.commands[0].bash).toBeNull();
  expect(readRtk(env, () => ({ state: "absent" })).bash.rtk.state).toBe("absent");
  expect(readRtk(env, () => { throw new Error("locked"); }).bash.rtk.state).toBe("error");
});

const P_NOW = Date.parse("2026-10-28T23:59:00Z");
function seedP(drop?: (rows: any[]) => void) {
  const env = seed();
  const days = ["2026-10-26", "2026-10-27", "2026-10-28"], profiles = ["worker-impl", "judge", "worker-impl"];
  const rows = readFileSync(env.HIMMEL_EVAL_RUNS_LEDGER, "utf8").trim().split("\n").map((l: string) => JSON.parse(l));
  rows.forEach((r: any, i: number) => { r.meta.started_ts = Date.parse(`${days[i]}T12:00:00Z`); for (const h of r.meta.tool_health) { h.day = days[i]; h.profile = profiles[i]; } });
  drop?.(rows);
  writeFileSync(env.HIMMEL_EVAL_RUNS_LEDGER, rows.map(JSON.stringify).join("\n") + "\n");
  const listing = join(dirs[dirs.length - 1], "listing.json");
  writeFileSync(listing, JSON.stringify({ "worker-impl": { mcp__qmd__query: 900 }, judge: { Read: 0 } }));
  return { ...env, HIMMEL_PROFILE_LISTING: listing };
}
const readP = (env: object, query = new URLSearchParams()) => (sources as any).readToolHealth(env, query, P_NOW, { rtk: () => ({ state: "absent" }) });
const LOADED = Date.parse("2026-10-28T23:59:30Z");
async function page(data: any, ui: any = {}, extra: any = {}) {
  const { renderToolHealth } = await import("../public/tool-health.js");
  return renderToolHealth({ data, loadedAt: LOADED, ...extra }, "t", ui) as string;
}
const kpi = (html: string, id: string) => (new RegExp(`data-kpi="${id}"[^>]*>[\\s\\S]*?<b class="kv">([^<]*)</b>`).exec(html) || [])[1];
const kpiSub = (html: string, id: string) => (new RegExp(`data-kpi="${id}"[^>]*>[\\s\\S]*?<span class="ks">([^<]*)</span>`).exec(html) || [])[1];
const recoveryNote = (html: string) => (/<p class="sub" data-note="recovery">([^<]*)</.exec(html) || [])[1] || "";
const cells = (html: string, attr: string) => [...html.matchAll(new RegExp(`<tr ${attr}="([^"]*)"[^>]*>([\\s\\S]*?)</tr>`, "g"))].map((m) => [m[1], [...m[2].matchAll(/<td[^>]*>([\s\S]*?)<\/td>/g)].map((c) => c[1].replace(/<[^>]*>/g, ""))]);

test("overview-call-total-is-the-tool-attempt-sum", async () => {
  const data = readP(seedP());
  expect(data.totalCalls).toBe(70);
  expect(data.tools.reduce((n: number, t: any) => n + t.calls, 0)).toBe(70);
  expect(kpi(await page(data), "calls")).toBe("70");
  const u = readP(seedP((rows) => { delete rows[0].meta.tool_health; }));
  expect(u.totalCalls).toBe(50);
  expect(u.coverage.without_tool_health).toBe(1);
});

test("overview-failure-rate-is-weighted", async () => {
  const html = await page(readP(seedP()));
  expect(kpi(html, "failed")).toBe("8");
  expect(kpiSub(html, "failed")).toContain("3 tool errors · 5 denied");
  expect(kpi(html, "rate")).toBe("11.4%");
  expect(kpiSub(html, "rate")).toContain("8 of 70 calls");
});

test("denied-attempts-are-not-hooks-plus-tools", async () => {
  const data = readP(seedP());
  expect(kpiSub(await page(data), "failed")).toContain("5 denied");
  data.tools.find((t: any) => t.tool === "Bash").denials = 60;
  const bad = await page(data);
  expect(bad).toContain("Count check failed");
  expect(kpi(bad, "rate")).toBe("—");
  expect(cells(bad, "data-tool-row").find(([k]) => k === "Bash")?.[1]).not.toContain("16.0%");
});

test("overview-recovery-keeps-unknown-class-outcomes-out", async () => {
  const data = readP(seedP());
  const html = await page(data);
  expect(recoveryNote(html)).toContain("25.0% (1 of 4 known · 4 unclassified)");
  for (const t of data.tools) { t.known = 0; t.recovered = 0; }
  expect(recoveryNote(await page(data))).toContain("Changed/stopped after refusal —");
});

test("overview-daily-failures-reconcile", async () => {
  const rows = cells(await page(readP(seedP())), "data-day");
  expect(rows.map(([d]) => d)).toEqual(["2026-10-22", "2026-10-23", "2026-10-24", "2026-10-25", "2026-10-26", "2026-10-27", "2026-10-28"]);
  for (const [, c] of rows.slice(0, 4)) expect(c.slice(1)).toEqual(["—", "—", "—"]);
  expect(rows.slice(4).map(([, c]) => c[2])).toEqual(["3", "4", "1"]);
});

test("daily-rate-sums-cohorts-before-dividing", async () => {
  const rows = cells(await page(readP(seedP())), "data-day").slice(4);
  expect(rows.map(([, c]) => c[3])).toEqual(["15.0%", "10.0%", "10.0%"]);
  expect(rows[1][1].join(" ")).not.toContain("6.7%");
});

test("tool-ranking-counts-not-percentages", async () => {
  const data = readP(seedP());
  const extra = (tool: string) => ({ ...data.tools.find((t: any) => t.tool === "Read"), tool, calls: 1, failures: 0 });
  data.tools.push(extra("<b>z</b>"), extra("a&b"));
  const html = await page(data);
  expect(cells(html, "data-tool-row").map(([k]) => k)).toEqual(["Bash", "&lt;b&gt;z&lt;/b&gt;", "Read", "a&amp;b"]);
  expect(html).not.toContain("<b>z</b>");
  expect(cells(html, "data-tool-row")[0][1]).toEqual(expect.arrayContaining(["50", "8", "3", "5", "16.0%"]));
});

test("tool-drill-retains-population-and-counts", async () => {
  const env = seedP();
  const stats = (html: string) => ["calls", "failed", "errors", "denied"].map((k) => (new RegExp(`data-stat="${k}"[^>]*>([^<]*)<`).exec(html) || [])[1]);
  expect(stats(await page(readP(env), { tool: "Bash" }))).toEqual(["50", "8", "3", "5"]);
  const native = await page(readP(env, new URLSearchParams({ lane: "native" })), { tool: "Read", filters: { days: "7", lane: "native" } });
  expect(stats(native)).toEqual(["10", "0", "0", "0"]);
  expect(stats(await page(readP(env, new URLSearchParams({ lane: "native" })), { tool: "Bash" }))).toEqual(["20", "4", "2", "2"]);
  const none = await page(readP(env), { tool: "Nope", filters: { days: "7", lane: "native" } });
  expect(none).toContain("No matching tool");
  expect(none).toMatch(/href="#\/toolhealth\?[^"]*lane=native[^"]*"[^>]*>Back to overview/);
});

test("full-trend-uses-rate-not-spark-height", async () => {
  const rows = cells(await page(readP(seedP()), { tool: "Bash" }), "data-trend-day").slice(4);
  expect(rows.map(([, c]) => c[3])).toEqual(["30.0%", "13.3%", "10.0%"]);
});

test("tool-class-rate-uses-own-denominator", async () => {
  const rows = Object.fromEntries(cells(await page(readP(seedP()), { tool: "Bash" }), "data-class").map(([k, c]) => [k, c.slice(1)]));
  expect(rows["denied/read-clamp"]).toEqual(["5", "10.0%"]);
  expect(rows["error/Bash"]).toEqual(["3", "6.0%"]);
});

test("evidence-is-sampled-and-session-ids-are-validated", async () => {
  const data = readP(seedP());
  data.tools.find((t: any) => t.tool === "Bash").sessions.push("not-a-uuid", data.tools[0].sessions[0]);
  const html = await page(data, { tool: "Bash" });
  expect(html.match(/href="\/agui\/#t=t&amp;run=48160000-[^"]*"/g)).toHaveLength(3);
  expect(html).not.toContain("run=not-a-uuid");
  expect(html).toContain("not-a-uuid");
  expect(html).not.toMatch(/\?t=/);
  expect(html).toContain("Sampled call ids");
  expect(html).toContain("3 sessions with observations");
});

test("every-guard-rate-names-the-legacy-denominator", async () => {
  const data = readP(seedP());
  data.hooks.push({ ...data.hooks[0], class: "denied/classifier:shell", failures: 1, rate: 0.02 });
  const html = await page(data);
  const guards = cells(html, "data-guard-row");
  expect(guards.map(([k]) => k)).toEqual(["denied/read-clamp"]);
  expect(guards[0][1]).toEqual(expect.arrayContaining(["5", "10.0%", "÷50 Bash calls (legacy)"]));
  const cls = cells(html, "data-classifier-row");
  expect(cls.map(([k]) => k)).toEqual(["denied/classifier:shell"]);
  expect(cls[0][1].join(" ")).toContain("category");
  expect(html).toContain("reason unverified");
});

test("guard-daily-chart-reconciles-with-guard-total", async () => {
  const html = await page(readP(seedP()), { guard: "denied/read-clamp" });
  const rows = cells(html, "data-guard-day").filter(([, c]) => c[1] !== "—");
  expect(rows.map(([, c]) => c[1])).toEqual(["1", "3", "1"]);
  expect(html).toMatch(/data-stat="refused"[^>]*>5</);
  expect(await page(readP(seedP()), { guard: "denied/nope" })).toContain("No matching guard");
});

test("lane-deltas-have-explicit-units", async () => {
  const rows = Object.fromEntries(cells(await page(readP(seedP())), "data-lane-metric").map(([k, c]) => [k, c]));
  expect(rows.calls_per_100).toEqual(expect.arrayContaining(["66.7", "75.0", "+8.3 calls/100"]));
  expect(rows.error_rate).toEqual(expect.arrayContaining(["10.0%", "3.3%", "−6.7 pp"]));
});

test("profile-drill-sessions-are-distinct", async () => {
  const data = readP(seedP());
  data.profiles.push({ profile: "unknown", sessions: 1, tools: [] });
  const html = await page(data);
  const rows = cells(html, "data-profile-tool").map(([k, c]) => [k, c.slice(1, 3)]);
  expect(rows).toEqual(expect.arrayContaining([["worker-impl Bash", ["2", "20"]], ["worker-impl Read", ["2", "10"]], ["judge Bash", ["1", "30"]], ["judge Read", ["1", "10"]]]));
  expect(html).toContain("unknown (launch profile not recorded)");
});

test("candidate-cost-is-per-listing-not-savings", async () => {
  const html = await page(readP(seedP()));
  const rows = cells(html, "data-candidate");
  expect(rows).toEqual([["worker-impl mcp__qmd__query", ["worker-impl", "mcp__qmd__query", "0 calls", "900 tokens per listing"]]]);
  expect(html).not.toMatch(/sav(e|ing)/i);
});

test("filters-use-api-enums-and-calendar-window", async () => {
  const data = readP(seedP());
  expect(data.window_days).toBe(7);
  const html = await page(data);
  expect(html).toContain("22–28 Oct 2026");
  expect(html).toContain('<option value="7" selected>7 UTC days</option>');
  const opts = (name: string) => [...((new RegExp(`data-tool-filter="${name}"[^>]*>([\\s\\S]*?)</select>`).exec(html) || [])[1] || "").matchAll(/value="([^"]*)"[^>]*>([^<]*)</g)].map((m) => `${m[1]}=${m[2]}`);
  expect(opts("team")).toEqual(["=All", "worker=workers", "judge=judge"]);
  expect(opts("profile")).toEqual(["=All", "judge=judge", "worker-impl=worker-impl"]);
  expect(opts("lane")[0]).toBe("=All");
});

test("latest-fetch-wins-with-stale-response-label", async () => {
  const { toolHealthLoader } = await import("../public/tool-health.js");
  const data = readP(seedP());
  const later: Record<string, (v: any) => void> = {};
  let clock = Date.parse("2026-10-28T09:12:00Z"), paints = 0;
  const loader = toolHealthLoader({ get: (q: string) => new Promise((ok, no) => { later[q] = (v) => v instanceof Error ? no(v) : ok(v); }), now: () => clock, onChange: () => { paints++; } });
  const a = loader.load("A"), b = loader.load("B");
  expect(loader.state.loading).toBe(true);
  later.B({ ...data, tag: "B" }); await b;
  later.A({ ...data, tag: "A" }); await a;
  expect(loader.state.data.tag).toBe("B");
  expect(loader.state.loadedAt).toBe(Date.parse("2026-10-28T09:12:00Z"));
  clock += 3600_000;
  const c = loader.load("C"); later.C(new Error("down")); await c;
  expect(loader.state.data.tag).toBe("B");
  const { renderToolHealth } = await import("../public/tool-health.js");
  const html = renderToolHealth(loader.state, "t", {});
  expect(html).toContain("Tool health could not load. Retry.");
  expect(html).toContain("stale since 09:12 UTC");
  expect(html).toContain("Loaded at 2026-10-28 09:12 UTC");
  expect(html).not.toMatch(/as of/i);
  expect(paints).toBeGreaterThan(0);
  expect(renderToolHealth({ loading: true }, "t", {})).toContain("Loading recorded observations…");
  expect(renderToolHealth({ data, loading: true, loadedAt: LOADED }, "t", {})).toContain("Refreshing; showing previous response");
});

const INVENTORY = {
  state: "ok", scanned_at: "2026-10-28T23:00:00.000Z",
  sources: [{ id: "plugins", reads: "~/.claude/plugins/installed_plugins.json", state: "ok", found: { on: 1, installed: 2 } }, { id: "core", reads: "a recorded session", state: "absent", reason: "needs a session record", found: null }],
  tools: [{ kind: "skill", source: "alpha@himmel", name: "alpha:one" }, { kind: "agent", source: "project", name: "judge" }, { kind: "mcp", source: "mcp-config", name: "qmd", configured_in: ["mcp-profiles"], loads_in_chief: true }],
  hooks: [{ kind: "hook", source: "project", name: "read-clamp.sh", wired: [["PreToolUse", "Bash"]], runs_twice: false }],
  clis: [{ name: "rtk", path: "~/bin/rtk", version: "9.9.9", state: "ok" }, { name: "qmd", path: null, version: null, state: "absent" }],
};

test("every tool row and map tile's tool opens a drill-in; none is a dead click", async () => {
  const data = readP(seedP());
  const overview = await page(data, { all: true }, { inventory: INVENTORY });
  const rows = cells(overview, "data-tool-row");
  expect(rows.map(([k]) => k).sort()).toEqual(["Agent:judge", "Bash", "Read", "Skill:alpha:one", "mcp__qmd"].sort());
  for (const [key] of rows) {
    const link = new RegExp(`<a [^>]*data-tool="${key.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")}"[^>]*href="#/toolhealth\\?[^"]*tool=`);
    expect(overview).toMatch(link);
    const drill = await page(data, { tool: key.replace(/&amp;/g, "&") }, { inventory: INVENTORY });
    expect(drill).not.toContain("No matching tool");
    expect(drill).toContain("Back to overview");
  }
  expect(await page(data, { tool: "Skill:alpha:one" }, { inventory: INVENTORY })).toContain("No recorded calls in this window");
  const map = await page(data, { tab: "map" }, { inventory: INVENTORY });
  const tiles = [...map.matchAll(/data-act="th-pick" data-src="([^"]*)" data-kind="([^"]*)"/g)].map((m) => [m[1], m[2]]);
  expect(tiles.length).toBeGreaterThan(0);
  for (const [src, kind] of tiles) {
    const picked = await page(data, { tab: "map", src, kind }, { inventory: INVENTORY });
    const listed = cells(picked, "data-tool-row");
    expect(listed.length).toBeGreaterThan(0);
    for (const [key] of listed) expect(picked).toContain(`data-tool="${key}"`);
  }
});

test("the page paints under the server CSP: widths ride data attributes, never an inline style", async () => {
  const data = readP(seedP());
  const html = (await page(data, {}, { inventory: INVENTORY })) + (await page(data, { tab: "map" }, { inventory: INVENTORY }));
  expect(html).not.toMatch(/\sstyle=/);
  expect(html).toMatch(/class="thbar" data-w="[0-9.]+"/);
  expect(html).toMatch(/class="thmap" data-cols="[0-9]+"/);
  const app = readFileSync(resolve(import.meta.dir, "../public/app.js"), "utf8");
  expect(app).toContain('setProperty("--w"');
  expect(app).toContain('setProperty("--cols"');
});

test("a failed rescan or reviewers refresh keeps the last answer and says it is stale", async () => {
  const data = readP(seedP());
  expect(await page(data, { tab: "station" }, { inventory: { ...INVENTORY, stale: "down" } })).toContain("Rescan failed (down); showing the scan from");
  const text = "# Reviewers\n\nCaught 8 of 10.\n";
  expect(await page(data, { tab: "reviewers" }, { reviewers: { state: "ok", writtenAt: "2026-10-26T03:00:00Z", text, stale: "down" } })).toContain("Refresh failed (down); showing the page read earlier");
  expect(await page(data, { tab: "reviewers" }, { reviewers: { state: "ok", writtenAt: "2026-10-26T03:00:00Z", text } })).not.toContain("Refresh failed");
  const app = readFileSync(resolve(import.meta.dir, "../public/app.js"), "utf8");
  expect(app).toContain("stale: inv.error");
  expect(app).toContain("stale: rv.error");
});

test("Reset filters clears the page-memory filters and repaints, also when its link is the current hash", () => {
  const app = readFileSync(resolve(import.meta.dir, "../public/app.js"), "utf8");
  const src = app.match(/function toolHealthClick\(b\) \{[\s\S]*?\n\}/)![0];
  const thUi: any = { kind: "mcp", src: "project", q: "git", group: "g", all: true, before: true, sorts: {} };
  let painted = 0;
  const click = new Function("thUi", "paint", "thLoaders", `${src}; return toolHealthClick;`)(thUi, () => { painted++; }, () => ({}));
  click({ dataset: { act: "th-reset" } });
  expect(thUi).toMatchObject({ kind: null, src: null, q: "", group: null, all: false, before: false });
  expect(painted).toBe(1);
});

test("a hook on a non-tool event has no derived runs, and a command's bash count leaves out unmatched calls", async () => {
  const data = readP(seedP());
  const bashCalls = data.tools.find((t: any) => t.tool === "Bash").calls;
  const inventory = { ...INVENTORY, hooks: [...INVENTORY.hooks, { kind: "hook", source: "alpha@himmel", name: "start.sh", wired: [["SessionStart", "*"]], runs_twice: false }] };
  const hooks = Object.fromEntries(cells(await page(data, { kind: "hook" }, { inventory }), "data-tool-row"));
  expect(hooks["hook:alpha@himmel:start.sh"][2]).toBe("— runs derived");
  expect(hooks["hook:project:read-clamp.sh"][2]).toBe(`${bashCalls} runs derived`);
  const bash = { ...data.bash, rtk: { state: "ok", matched: 2, unmatched: 1, duplicates: 0 }, commands: [{ head: "git", calls: 3, failures: 0, cause: {}, rtk: 1, bash: 1 }] };
  const cmds = Object.fromEntries(cells(await page({ ...data, bash }, { tool: "Bash" }), "data-command"));
  expect(cmds.git).toEqual(["git", "3", "1", "1", "0"]);
});

const B_NOW = Date.parse("2026-10-28T23:59:00Z");
const bSession = (n: number) => "48160000-0000-4000-8000-0000000001" + String(n).padStart(2, "0");
const bEval = (n: number, health?: any[], over: any = {}) => ({ eval: "leg-trajectory", run_id: bSession(n), status: "ok", ts: "2026-10-28T12:00:00Z", lane: "native", model: "gpt-6.1-sol", config: {},
  meta: { leg: true, started_ts: Date.parse("2026-10-28T12:00:00Z"), profile: "worker-impl", ...(health ? { tool_health: health } : {}) }, ...over });
const bTool = (tool: string, calls: number, classes: Record<string, number> = {}) => {
  const denials = Object.values(classes).reduce((n, v) => n + v, 0);
  return { agent, tool, calls, failures: denials, errors: 0, denials, classes, day: "2026-10-28" };
};
const bFail = (n: number, cls: string, count: number, ids: string[] = [], span: [string, string] | null = null) => ({ session: bSession(n), agent, class: cls, failure: cls.split("/")[0], count, recovered: null, tool_call_ids: ids,
  ...(span ? { first_ts: Date.parse(span[0]), last_ts: Date.parse(span[1]) } : {}) });
const roll = (evals: any[], failures: any[], opts: any = {}) => rollupToolHealth(evals, failures, new URLSearchParams(), B_NOW, {}, opts);
const guardOf = (d: any, cls: string) => d.hooks.find((h: any) => h.class === cls);
const readPE = (env: object, eligible: any) => (sources as any).readToolHealth(env, new URLSearchParams(), P_NOW, { rtk: () => ({ state: "absent" }), eligible });
const SECRETS = ["Bash", "PowerShell", "Read", "Grep"], CLAMP = ["Bash", "Read", "Grep"];
const WIRED = { "block-read-secrets": SECRETS, "read-clamp": CLAMP, "block-write-into-main-checkout": ["Bash"] };
const qEvals = () => [bEval(1, [bTool("Bash", 4, { "denied/block-read-secrets": 1, "denied/block-write-into-main-checkout": 1 }),
  bTool("Read", 3, { "denied/block-read-secrets": 1, "denied/read-clamp": 1 }), bTool("Grep", 2), bTool("PowerShell", 1, { "denied/block-read-secrets": 1 })])];
const qFails = () => [bFail(1, "denied/block-read-secrets", 3), bFail(1, "denied/read-clamp", 1), bFail(1, "denied/block-write-into-main-checkout", 1)];

test("eligible-tools-follow-effective-matchers", () => {
  const d = roll(qEvals(), qFails(), { eligible: WIRED });
  expect(guardOf(d, "denied/block-read-secrets")).toMatchObject({ failures: 3, eligible_calls: 10, eligible_rate: 0.3, eligible_by_tool: { Bash: 4, PowerShell: 1, Read: 3, Grep: 2 } });
  expect(guardOf(d, "denied/read-clamp")).toMatchObject({ eligible_calls: 9, eligible_rate: 1 / 9 });
  expect(guardOf(d, "denied/block-write-into-main-checkout")).toMatchObject({ eligible_calls: 4, eligible_rate: 0.25 });
  expect(d.totalCalls).toBe(10);
  const wider = roll(qEvals(), qFails(), { eligible: { ...WIRED, "block-write-into-main-checkout": ["Bash", "Edit"] } });
  expect(guardOf(wider, "denied/block-write-into-main-checkout")).toMatchObject({ eligible_calls: 4, eligible_by_tool: { Bash: 4, Edit: 0 } });
  expect(wider.eligible_fingerprint).not.toBe(d.eligible_fingerprint);
  expect(roll(qEvals(), qFails(), { eligible: { ...WIRED } }).eligible_fingerprint).toBe(d.eligible_fingerprint);
  const mcp = roll([bEval(1, [bTool("Bash", 4), bTool("mcp__qmd__query", 6, { "denied/block-mcp": 2 })])], [bFail(1, "denied/block-mcp", 2)], { eligible: { "block-mcp": ["mcp__.*"] } });
  expect(guardOf(mcp, "denied/block-mcp")).toMatchObject({ eligible_calls: 6, eligible_rate: 2 / 6 });
});

test("a guard wired to Agent or Skill counts the split Agent:<type> and Skill:<plugin>:<skill> calls", () => {
  const split = roll([bEval(1, [bTool("Bash", 4), bTool("Agent:judge", 3, { "denied/guard-subagent-model": 1 }), bTool("Agent:explore", 2),
    bTool("Skill:alpha:one", 2, { "denied/skill-guard": 1 })])], [bFail(1, "denied/guard-subagent-model", 1), bFail(1, "denied/skill-guard", 1)],
  { eligible: { "guard-subagent-model": ["Agent"], "skill-guard": ["Skill"] } });
  expect(guardOf(split, "denied/guard-subagent-model")).toMatchObject({ eligible_calls: 5, eligible_rate: 1 / 5, outside_eligible: 0, eligible_by_tool: { Agent: 5 } });
  expect(guardOf(split, "denied/skill-guard")).toMatchObject({ eligible_calls: 2, eligible_rate: 1 / 2, outside_eligible: 0, eligible_by_tool: { Skill: 2 } });
});

test("an unknown matcher or an incomplete cohort gives no eligible denominator, never a Bash fallback", () => {
  const none = roll(qEvals(), qFails(), { eligible: { "read-clamp": CLAMP } });
  expect(guardOf(none, "denied/block-read-secrets")).toMatchObject({ failures: 3, eligible_calls: null, eligible_rate: null, eligible_by_tool: null });
  const off = roll(qEvals(), qFails(), { eligible: null });
  expect(guardOf(off, "denied/read-clamp")).toMatchObject({ eligible_calls: null, eligible_rate: null });
  expect(off.eligible_fingerprint).toBeNull();
  expect(roll(qEvals(), qFails()).eligible_fingerprint).toBeNull();
  const partial = roll([bEval(1, (qEvals()[0].meta as any).tool_health, { status: "partial" })], qFails(), { eligible: WIRED });
  expect(guardOf(partial, "denied/block-read-secrets")).toMatchObject({ failures: 3, eligible_calls: null, eligible_rate: null });
  const stray = roll([bEval(1, [bTool("Bash", 4), bTool("Edit", 2, { "denied/read-clamp": 1 })])], [bFail(1, "denied/read-clamp", 1)], { eligible: { "read-clamp": CLAMP } });
  expect(guardOf(stray, "denied/read-clamp")).toMatchObject({ eligible_calls: 4, eligible_rate: null, outside_eligible: 1 });
});

test("denial-attribution-preserves-actual-tool-and-legacy-unknown", () => {
  const legacy = roll([bEval(1)], [bFail(1, "denied/read-clamp", 1)]);
  expect(legacy.tools.find((t: any) => t.tool === "Bash")).toBeUndefined();
  expect(legacy.tools.find((t: any) => t.tool === "(unknown)")).toMatchObject({ failures: 1, denials: 1, calls: null });
  expect(guardOf(legacy, "denied/read-clamp")).toMatchObject({ failures: 1, by_tool: { "(unknown)": 1 }, unattributed: 0, rate: null });
  const mixed = roll([bEval(1)], [bFail(1, "denied/read-clamp", 1), bFail(1, "error/Bash", 2)]);
  expect(mixed.tools.find((t: any) => t.tool === "Bash")).toMatchObject({ failures: 2, denials: 0 });
  const modern = roll([bEval(1, [bTool("Bash", 10), bTool("Read", 5, { "denied/read-clamp": 1 })])], [bFail(1, "denied/read-clamp", 1)]);
  expect(modern.tools.find((t: any) => t.tool === "Read")).toMatchObject({ calls: 5, denials: 1 });
  expect(modern.tools.find((t: any) => t.tool === "Bash")).toMatchObject({ calls: 10, denials: 0 });
  expect(guardOf(modern, "denied/read-clamp")).toMatchObject({ failures: 1, by_tool: { Read: 1 }, unattributed: 0 });
  const both = roll([bEval(1), bEval(2, [bTool("Bash", 10), bTool("Read", 5, { "denied/read-clamp": 2 })])], [bFail(1, "denied/read-clamp", 1), bFail(2, "denied/read-clamp", 2)]);
  const g = guardOf(both, "denied/read-clamp");
  expect(g.failures).toBe(2);
  expect(g.by_tool).toEqual({ Read: 2 });
  expect(both.coverage).toMatchObject({ sessions: 1, without_tool_health: 1 });
});

test("a guard table row shows the option-B rate beside the legacy rate", async () => {
  const row = (cells(await page(readPE(seedP(), { "read-clamp": CLAMP })), "data-guard-row")[0] as any)[1];
  expect(row).toEqual(expect.arrayContaining(["5", "7.14%", "÷70 eligible call attempts", "10.0%", "÷50 Bash calls (legacy)"]));
  const none = (cells(await page(readPE(seedP(), null)), "data-guard-row")[0] as any)[1];
  expect(none).toEqual(expect.arrayContaining(["5", "—", "eligible tools unknown", "10.0%", "÷50 Bash calls (legacy)"]));
});

test("the guard drill-in splits the refusals by tool and names the legacy-unknown bucket", async () => {
  const modern = roll([bEval(2, [bTool("Bash", 10), bTool("Read", 5, { "denied/read-clamp": 2 })])], [bFail(2, "denied/read-clamp", 2)], { eligible: { "read-clamp": CLAMP } });
  expect(Object.fromEntries(cells(await page(modern, { guard: "denied/read-clamp" }), "data-guard-tool").map(([k, c]: any) => [k, c.slice(1, 3)])).Read[0]).toBe("2");
  const data = roll([bEval(1)], [bFail(1, "denied/read-clamp", 1)], { eligible: { "read-clamp": CLAMP } });
  const rows = Object.fromEntries(cells(await page(data, { guard: "denied/read-clamp" }), "data-guard-tool").map(([k, c]: any) => [k, c.slice(1, 3)]));
  expect(rows["(unknown)"]).toEqual(["1", "tool not recorded (legacy)"]);
});

test("the guard drill-in calls a refused Agent:<type> row a wired tool for a guard wired to Agent", async () => {
  const data = roll([bEval(1, [bTool("Agent:judge", 3, { "denied/guard-subagent-model": 1 }), bTool("Edit", 2, { "denied/guard-subagent-model": 1 })])], [bFail(1, "denied/guard-subagent-model", 2)], { eligible: { "guard-subagent-model": ["Agent"] } });
  const rows = Object.fromEntries(cells(await page(data, { guard: "denied/guard-subagent-model" }), "data-guard-tool").map(([k, c]: any) => [k, c.slice(1, 3)]));
  expect(rows["Agent:judge"]).toEqual(["1", "a tool this guard is wired to check"]);
  expect(rows.Edit).toEqual(["1", "not a tool this guard is wired to check"]);
});

const INV = (n: number) => n.toString(16).padStart(12, "0");
const C_DAY = "2026-10-28";
const skipRow = (n: number, over: any = {}) => ({ ts: `${C_DAY}T10:00:${String(n % 60).padStart(2, "0")}.000Z`, action: "deny", member: "block-read-secrets.sh", budget: 15000, elapsed: 15072, reason: "ETIMEDOUT",
  sessionId: "sess-chain", toolCall: "Read /x", callId: `toolu_C${n}`, tool: "Read", event: "PreToolUse", invocation: INV(n), occurrence: 0, origin: "production", ...over });
const runMember = (over: any = {}) => ({ member: "block-read-secrets.sh", occurrence: 0, outcome: "deny", reason: "RULE", elapsed: 41, ...over });
const runRow = (n: number, members: any[], over: any = {}) => ({ ts: `${C_DAY}T10:00:${String(n % 60).padStart(2, "0")}.000Z`, v: 1, origin: "production", event: "PreToolUse", session: "sess-chain",
  callId: `toolu_C${n}`, tool: "Read", invocation: INV(n), exit: 2, elapsed: 20, members, ...over });
const WINDOW_LINE = "must-run guard did not evaluate this call within its 15000ms window; failing closed";
function chainT(session = "sess-chain") {
  const ss = (over: any = {}) => ({ sessionId: session, ...over }), rs = (over: any = {}) => ({ session, ...over });
  return {
    skip: { state: "ok", rows: [
      skipRow(2, ss({ denyLine: WINDOW_LINE })),
      skipRow(3, ss({ reason: "ENTRY_DEADLINE", elapsed: 0, budget: 0, starved: true, denyLine: "must-run guard was left no safe window before the entry deadline; failing closed" })),
      skipRow(4, ss({ action: "skip", member: "read-clamp.sh", reason: "ENOBUFS", elapsed: 321, budget: 8000 })),
    ] },
    run: { state: "ok", rows: [
      runRow(1, [runMember({ denyLine: "blocked: a secret-shaped path" })], rs()),
      runRow(2, [runMember({ reason: "ETIMEDOUT", elapsed: 15072, budget: 15000, denyLine: WINDOW_LINE })], rs()),
      runRow(3, [runMember({ reason: "ENTRY_DEADLINE", elapsed: 0, budget: 0, denyLine: "must-run guard was left no safe window before the entry deadline; failing closed" })], rs()),
      runRow(4, [runMember({ member: "read-clamp.sh", outcome: "skip", reason: "ENOBUFS", elapsed: 321, budget: 8000 })], rs({ exit: 0 })),
    ] },
  };
}
const rollChain = (chain: any) => rollupToolHealth([], [], new URLSearchParams(), B_NOW, {}, { chain }).chain;
const callEvent = (c: any, id: string) => c.events.find((e: any) => e.call_id === id);

test("chain-reasons-and-actions-are-not-all-timeouts", () => {
  const c = rollChain(chainT());
  expect(c.state).toBe("ok");
  expect(c.by_reason).toEqual({ rule: 1, timeout: 1, deadline: 1, buffer: 1, other: 0 });
  expect(c.by_action).toEqual({ deny: 3, skip: 1 });
  expect([c.infra, c.denials, c.events_total]).toEqual([3, 3, 4]);
  expect(c.members["block-read-secrets.sh"]).toMatchObject({ denials: 3, skips: 0, runs: 2, by_reason: { rule: 1, timeout: 1, deadline: 1, buffer: 0, other: 0 } });
  expect(c.members["read-clamp.sh"]).toMatchObject({ denials: 0, skips: 1, by_reason: { buffer: 1 } });
  expect(c.joined).toBe(3);
  expect(new Set(c.events.filter((e: any) => e.outcome === "deny").map((e: any) => e.call_id)).size).toBe(3);
  expect(callEvent(c, "toolu_C4")).toMatchObject({ outcome: "skip", reason: "ENOBUFS", member: "read-clamp.sh", session: "sess-chain" });
  expect(callEvent(c, "toolu_C4")).not.toHaveProperty("recovered");
});

test("incident-timing-uses-recorded-budget", () => {
  const c = rollChain(chainT());
  expect(callEvent(c, "toolu_C2")).toMatchObject({ elapsed_ms: 15072, budget_ms: 15000, not_started: false, ratio: 15072 / 15000 });
  expect(callEvent(c, "toolu_C3")).toMatchObject({ elapsed_ms: 0, not_started: true, ratio: null });
  const v = rollChain({ skip: { state: "ok", rows: [skipRow(5, { elapsed: 90, budget: 0 }), skipRow(6, { elapsed: 8100, budget: 8000, member: "other-guard.sh" })] }, run: { state: "ok", rows: [] } });
  expect(callEvent(v, "toolu_C5")).toMatchObject({ budget_ms: 0, ratio: null, not_started: false });
  expect(callEvent(v, "toolu_C6")).toMatchObject({ budget_ms: 8000, ratio: 8100 / 8000 });
  const missing = rollChain({ skip: { state: "ok", rows: [skipRow(7, { budget: undefined, elapsed: -3 })] }, run: { state: "ok", rows: [] } });
  expect(callEvent(missing, "toolu_C7")).toMatchObject({ budget_ms: null, elapsed_ms: null, ratio: null });
});

const unprintable = (s: string) => [...s].some((ch) => { const n = ch.codePointAt(0)!; return n < 0x20 || (n >= 0x7f && n <= 0x9f) || n === 0x2028 || n === 0x2029; });

test("deny-line-is-redacted-before-first-line-and-clip", () => {
  const sep = String.fromCharCode(0x2028), bell = String.fromCharCode(7), esc = String.fromCharCode(27);
  const lines = { long: "x".repeat(300), astral: "\u{1F600}".repeat(300), ctrl: `a${bell}b${esc}[31mred${sep}next`, markup: "<img src=x onerror=alert(1)> & \"q\"", notText: 42 };
  const rows = Object.entries(lines).map(([k, denyLine], i) => skipRow(20 + i, { denyLine, member: `m${k}.sh` }));
  const c = rollChain({ skip: { state: "ok", rows }, run: { state: "ok", rows: [] } });
  const line = (k: string) => callEvent(c, `toolu_C${20 + Object.keys(lines).indexOf(k)}`).deny_line;
  expect(Array.from(line("long")).length).toBe(240);
  expect(Array.from(line("astral")).length).toBe(240);
  expect(unprintable(line("ctrl"))).toBe(false);
  expect(line("markup")).toBe(lines.markup);
  expect(line("notText")).toBeNull();
  expect(new Set(c.events.map((e: any) => e.deny_line)).size).toBe(c.events.length);
  const skip = rollChain({ skip: { state: "ok", rows: [skipRow(30, { action: "skip", denyLine: "should not show" })] }, run: { state: "ok", rows: [] } });
  expect(callEvent(skip, "toolu_C30").deny_line).toBeNull();
});

const auditSum = (a: any) => a.accepted + a.excluded_fixture + a.unverified + a.non_tool + a.malformed + a.duplicates + a.outside_window;
function chainF() {
  const names = ["hang.sh", "hog.sh", "flood.sh", "block-read-secrets.sh"], rows: any[] = [];
  for (let i = 0; i < 270; i++) rows.push(skipRow(1000 + i, { origin: "test", member: names[i % 4] }));
  for (let i = 0; i < 387; i++) rows.push(skipRow(2000 + i, { ts: `${C_DAY}T11:${String(Math.floor(i / 60)).padStart(2, "0")}:${String(i % 60).padStart(2, "0")}.000Z` }));
  return rows;
}
const skipOnly = (rows: any[]) => rollChain({ skip: { state: "ok", rows }, run: { state: "ok", rows: [] } });

test("fixture-provenance-is-not-production-health", () => {
  const rows = chainF();
  let c = skipOnly(rows);
  expect(c.audit).toMatchObject({ total: 657, accepted: 387, excluded_fixture: 270, unverified: 0, duplicates: 0 });
  expect(c.state).toBe("ok");
  expect(c.events_total).toBe(387);
  expect(auditSum(c.audit)).toBe(c.audit.total);
  const legacy: any = skipRow(9000); delete legacy.origin;
  c = skipOnly([...rows, legacy]);
  expect(c.audit).toMatchObject({ total: 658, accepted: 387, excluded_fixture: 270, unverified: 1 });
  expect([c.state, c.events_total]).toEqual(["partial", 387]);
  c = skipOnly([...rows, rows[300]]);
  expect(c.audit).toMatchObject({ total: 658, accepted: 387, duplicates: 1 });
  expect(c.events_total).toBe(387);
  expect(auditSum(c.audit)).toBe(c.audit.total);
  const odd = [skipRow(9001, { ts: "2026-09-01T00:00:00.000Z" }), skipRow(9002, { event: "SessionStart", callId: null }), skipRow(9003, { ts: "not a time" }), skipRow(9004, { callId: null }), skipRow(9005, { invocation: "short" })];
  c = skipOnly(odd);
  expect(c.audit).toMatchObject({ total: 5, accepted: 0, outside_window: 1, non_tool: 1, malformed: 1, unverified: 2 });
  expect(auditSum(c.audit)).toBe(5);
  expect(c.events_total).toBe(0);
});

test("a missing chain source reads unknown, never zero", () => {
  const none = rollChain({ skip: { state: "absent" }, run: { state: "absent" } });
  expect(none).toMatchObject({ state: "absent", infra: null, denials: null, invocations: null, by_reason: { rule: null, timeout: null, deadline: null, buffer: null }, by_action: { deny: null, skip: null } });
  const only = rollChain({ skip: { state: "ok", rows: [skipRow(2)] }, run: { state: "absent" } });
  expect(only.state).toBe("partial");
  expect(only.by_reason).toMatchObject({ rule: null, timeout: 1 });
  expect([only.denials, only.invocations]).toEqual([null, null]);
  expect(only.members["block-read-secrets.sh"]).toMatchObject({ runs: null, run_ms: null });
  expect(rollupToolHealth([], [], new URLSearchParams(), B_NOW, {}, {}).chain).toEqual({ state: "not-read" });
  expect(rollChain({ skip: { state: "error" }, run: { state: "absent" } }).state).toBe("error");
});

test("chain logs are read from the override files or from the checkout and each worktree, and a damaged line makes the roll-up partial", () => {
  const env: any = seed(), repo = join(env.HOME, "repo");
  const put = (dir: string, name: string, rows: any[]) => { mkdirSync(dir, { recursive: true }); writeFileSync(join(dir, name), rows.map((r) => (typeof r === "string" ? r : JSON.stringify(r))).join("\n") + "\n"); };
  const main = join(repo, ".claude", "logs"), wt = join(repo, ".claude", "worktrees", "feat+x", ".claude", "logs");
  put(main, "hook-chain-skips.jsonl", [skipRow(2)]);
  put(wt, "hook-chain-skips.jsonl", [skipRow(3, { reason: "ENTRY_DEADLINE", elapsed: 0, budget: 0 })]);
  put(wt, "hook-runs.jsonl", [runRow(1, [runMember()])]);
  const run = (e: object, opts: object = {}) => (sources as any).readToolHealth(e, new URLSearchParams(), B_NOW, { rtk: () => ({ state: "absent" }), ...opts }).chain;
  const both = run(env, { repoRoot: repo });
  expect(both).toMatchObject({ state: "ok", events_total: 3, by_reason: { rule: 1, timeout: 1, deadline: 1 }, sources: { skip: { files: 2 }, run: { files: 1 } } });
  const one = run({ ...env, RUN_HOOK_CHAIN_SKIP_LOG: join(main, "hook-chain-skips.jsonl"), RUN_HOOK_CHAIN_RUN_LOG: join(wt, "hook-runs.jsonl") }, { repoRoot: repo });
  expect(one).toMatchObject({ events_total: 2, sources: { skip: { files: 1 }, run: { files: 1 } } });
  expect(run(env)).toMatchObject({ state: "absent", infra: null });
  put(main, "hook-chain-skips.jsonl", [skipRow(2), "{not json"]);
  const damaged = run(env, { repoRoot: repo });
  expect(damaged.state).toBe("partial");
  expect(damaged.audit).toMatchObject({ malformed: 1 });
});

const chainPage = (chain: any, ui: any, extra: any = {}) => page(roll([bEval(1, [bTool("Read", 5, { "denied/block-read-secrets": 3 })])], [bFail(1, "denied/block-read-secrets", 3, ["toolu_C1", "toolu_C2", "toolu_C3"], ["2026-10-28T10:00:00Z", "2026-10-28T10:00:09Z"])], { eligible: { "block-read-secrets": ["Read"] }, chain }), ui, extra);
const GUARD = { guard: "denied/block-read-secrets" };
const evCells = (html: string) => Object.fromEntries(cells(html, "data-chain-event").map(([k, c]: any) => [k, c]));
const stat = (html: string, id: string) => (new RegExp(`data-stat="${id}">([^<]*)<`).exec(html) || [])[1];

test("the guard drill-in says why it refused: a rule, a timeout and a guard that never started are separate rows", async () => {
  const html = await chainPage(chainT(bSession(1)), GUARD);
  const why = Object.fromEntries(cells(html, "data-chain-reason").map(([k, c]: any) => [k, c[1]]));
  expect(why).toEqual({ rule: "1", timeout: "1", deadline: "1", buffer: "0", other: "0", before_logged: "0", not_joinable: "0", not_established: "0" });
  const ev = evCells(html);
  expect(Object.keys(ev).sort()).toEqual(["toolu_C1", "toolu_C2", "toolu_C3"]);
  expect(ev.toolu_C2.slice(1, 6)).toEqual(["Refused the call", "Timeout", "block-read-secrets.sh", "Read", "15072 ms of 15000 ms (100.5%)"]);
  expect(ev.toolu_C2[6]).toBe(WINDOW_LINE);
  expect(ev.toolu_C3[2]).toBe("Never started");
  expect(ev.toolu_C3[5]).toBe("not started");
  expect(ev.toolu_C1[2]).toBe("Rule");
  expect(ev.toolu_C2[0]).toBe("2026-10-28 10:00:02 UTC");
  expect(html).not.toContain("toolu_C4");
  expect(html).toContain("model, lane, role and profile filters do not apply");
});

const G = "denied/block-read-secrets";
const gapData = (chain: any = chainT(bSession(2))) => roll([1, 2, 3, 4].map((n, i) => bEval(n, [bTool("Read", 5, { [G]: [2, 2, 1, 1][i] })]))
  , [bFail(1, G, 2, ["toolu_old1", "toolu_old2"], ["2026-10-28T08:00:00Z", "2026-10-28T08:05:00Z"]),
    bFail(2, G, 2, ["toolu_C1", "toolu_C2"], ["2026-10-28T10:30:00Z", "2026-10-28T10:31:00Z"]),
    bFail(3, G, 1, ["toolu_nochain"], ["2026-10-28T10:40:00Z", "2026-10-28T10:40:00Z"]),
    bFail(4, G, 1, [], ["2026-10-28T10:50:00Z", "2026-10-28T10:50:00Z"])], { eligible: { "block-read-secrets": ["Read"] }, chain });

test("guard-reason-rows-plus-no-reason-counts-equal-refused", async () => {
  const gap = guardOf(gapData(), G).reason_gap;
  expect(gap).toMatchObject({ refused: 6, with_reason: 2, before_reasons_logged: 2, not_joinable: 1, not_established: 1, unmatched_chain: 1, run_log_start: "2026-10-28T10:00:01.000Z" });
  expect(gap.by_reason).toEqual({ rule: 1, timeout: 1, deadline: 0, buffer: 0, other: 0 });
  expect(Object.values(gap.by_reason).reduce((n: number, v: any) => n + v, 0) + gap.before_reasons_logged + gap.not_joinable + gap.not_established).toBe(gap.refused);
  const html = await page(gapData(), GUARD);
  const why = Object.fromEntries(cells(html, "data-chain-reason").map(([k, c]: any) => [k, c[1]]));
  expect(why).toEqual({ rule: "1", timeout: "1", deadline: "0", buffer: "0", other: "0", before_logged: "2", not_joinable: "1", not_established: "1" });
  expect(Object.values(why).reduce((n: number, v: any) => n + Number(v), 0)).toBe(6);
  expect(html).toContain("Recorded before reasons were logged");
  expect(html).toContain("No reason row, cause not established");
  expect(html).toContain("1 chain row names a refusal this window does not count");
});

test("the reason split is unknown, never zero, when the run log cannot be read", async () => {
  const skipOnlyChain = { skip: { state: "ok", rows: [skipRow(2)] }, run: { state: "absent" } };
  expect(guardOf(gapData(skipOnlyChain), G).reason_gap).toBeNull();
  expect(guardOf(gapData({ skip: { state: "absent" }, run: { state: "absent" } }), G).reason_gap).toBeNull();
  expect(guardOf(gapData(null), G).reason_gap).toBeNull();
  const empty = guardOf(gapData({ skip: { state: "ok", rows: [] }, run: { state: "ok", rows: [] } }), G).reason_gap;
  expect(empty).toMatchObject({ refused: 6, with_reason: 0, before_reasons_logged: 0, not_joinable: 1, not_established: 5, run_log_start: null });
});

test("the recent-events table keeps a word whole in its narrow columns and lets the refusal line and call id take the wrapping", async () => {
  const html = await chainPage(chainT(), GUARD);
  expect(html).toContain('<table class="data events">');
  const row = /<tr data-chain-event="toolu_C2">([\s\S]*?)<\/tr>/.exec(html)![1];
  const cellsOf = [...row.matchAll(/<td( class="wrap")?>/g)].map((m) => !!m[1]);
  expect(cellsOf).toEqual([false, false, false, false, false, false, true, true]);
  const css = readFileSync(resolve(import.meta.dir, "../public/app.css"), "utf8");
  expect(css).toMatch(/\.data\.events th,\s*\.data\.events td\{overflow-wrap:normal\}/);
  expect(css).toMatch(/\.data\.events td\.wrap\{overflow-wrap:anywhere\}/);
});

test("the five Tool health tables keep a header and a short value whole and give the wrapping to their free-text columns", async () => {
  const data = readP(seedP());
  const wrapFlags = (html: string, row: RegExp) => [...row.exec(html)![1].matchAll(/<td( class="wrap")?>/g)].map((m) => !!m[1]);
  const tab = (html: string) => (html.match(/<table class="data thtab">/g) || []).length;
  const hooks = await page(data, { tab: "hooks" }, { inventory: INVENTORY });
  expect(tab(hooks)).toBe(1);
  expect(wrapFlags(hooks, /<tr>(<td[\s\S]*?)<\/tr>/)).toEqual([true, false, true, false, false, false, false]);
  const station = await page(data, { tab: "station" }, { inventory: INVENTORY });
  expect(tab(station)).toBe(3);
  expect(wrapFlags(station, /<tr>(<td[\s\S]*?)<\/tr>/)).toEqual([false, true, true, true]);
  const overview = await page(data, {}, { inventory: INVENTORY });
  expect(tab(overview)).toBe(2);
  expect(wrapFlags(overview, /<tr data-tool-row="[^"]*">([\s\S]*?)<\/tr>/)).toEqual([true, false, false, false, false, false, false, false]);
  expect(wrapFlags(overview, /<tr data-guard-row="[^"]*">([\s\S]*?)<\/tr>/)).toEqual([true, false, false, true, false, true]);
  const drill = await chainPage(chainT(), GUARD);
  expect(tab(drill)).toBe(1);
  expect(wrapFlags(drill, /<tr data-guard-tool="[^"]*">([\s\S]*?)<\/tr>/)).toEqual([true, false, true, false]);
  const css = readFileSync(resolve(import.meta.dir, "../public/app.css"), "utf8");
  expect(css).toMatch(/\.data\.thtab th,\s*\.data\.thtab td\{overflow-wrap:normal\}/);
  expect(css).toMatch(/\.data\.thtab th\{white-space:nowrap\}/);
  expect(css).toMatch(/\.data\.thtab td\.wrap\{overflow-wrap:anywhere;min-width:16ch\}/);
});

const timed = (tool: string, calls: number, timing: any) => ({ ...bTool(tool, calls), timing });
const timingOf = (d: any, tool: string) => d.tools.find((t: any) => t.tool === tool).timing;

test("time-to-result-headline-comes-from-single-calls-only", () => {
  const d = roll([bEval(1, [timed("Read", 6, { single: [300, 400, 500], batched: [490, 9000], missing: 1 })])], []);
  expect(timingOf(d, "Read")).toEqual({ n: 3, p50_ms: 400, p95_ms: 500, batched_n: 2, batched_p50_ms: 490, missing: 1, unknown_calls: 0, capped: false });
  expect(d.tools.find((t: any) => t.tool === "Read")).not.toHaveProperty("timing_raw");
  const mixed = roll([bEval(1, [timed("Read", 1, { single: [100], batched: [], missing: 0 })]), bEval(2, [bTool("Read", 4)])], []);
  expect(timingOf(mixed, "Read")).toMatchObject({ n: 1, p50_ms: 100, unknown_calls: 4 });
  expect(timingOf(roll([bEval(1, [bTool("Read", 2)])], []), "Read")).toMatchObject({ n: 0, p50_ms: null, p95_ms: null, batched_p50_ms: null, unknown_calls: 2 });
  expect(timingOf(roll([bEval(1, [timed("Grep", 1, { single: [], batched: [], missing: 1 })])], []), "Grep")).toMatchObject({ n: 0, p50_ms: null, missing: 1 });
});

test("the hook chain time per tool comes from the run log, and is unknown without it", () => {
  const rows = [20, 40, 60].map((ms, i) => runRow(60 + i, [], { elapsed: ms }));
  const c = rollChain({ skip: { state: "ok", rows: [] }, run: { state: "ok", rows } });
  expect(c.hook_ms_by_tool.Read).toEqual({ n: 3, p50_ms: 40, p95_ms: 60 });
  expect(rollChain({ skip: { state: "ok", rows: [] }, run: { state: "absent" } }).hook_ms_by_tool).toBeNull();
});

const ttr = (html: string, id: string) => (new RegExp(`data-stat="${id}">([^<]*)<`).exec(html) || [])[1];

test("the tool drill-in shows time to result for a single, a batched and a missing call, labelled as including waiting and hooks", async () => {
  const run = [20, 40, 60].map((ms, i) => runRow(60 + i, [], { elapsed: ms }));
  const chain = { skip: { state: "ok", rows: [] }, run: { state: "ok", rows: run } };
  const data = roll([bEval(1, [timed("Read", 3, { single: [400], batched: [490], missing: 1 }), timed("Grep", 1, { single: [], batched: [], missing: 1 })])], [], { chain });
  const html = await page(data, { tool: "Read" });
  expect(html).toContain("time to result (includes waiting and hooks)");
  expect(html).not.toMatch(/run time/i);
  expect(ttr(html, "ttr-p50")).toBe("400 ms");
  expect(ttr(html, "ttr-p95")).toBe("400 ms");
  expect(ttr(html, "ttr-n")).toBe("1");
  expect(ttr(html, "ttr-batched")).toBe("490 ms (1 batched call, kept out of the headline)");
  expect(ttr(html, "ttr-missing")).toBe("1");
  expect(ttr(html, "ttr-hook")).toBe("40 ms median over 3 runs of the hook chain");
  expect(html).toContain("Hook chain time covers every agent whose hook runs are logged in this checkout, its worktrees and the T3 Code worktrees, and ignores the filters.");
  const none = await page(data, { tool: "Grep" });
  expect(ttr(none, "ttr-p50")).toBe("—");
  expect(ttr(none, "ttr-p95")).toBe("—");
  expect(ttr(none, "ttr-n")).toBe("0");
  expect(ttr(none, "ttr-hook")).toBe("—");
  expect(none).not.toContain("0 ms");
});

test("a digest written before timing was kept says so, and a tool with no timing reads a dash", async () => {
  const html = await page(roll([bEval(1, [bTool("Read", 3)])], []), { tool: "Read" });
  expect(ttr(html, "ttr-p50")).toBe("—");
  expect(html).toContain("3 calls were recorded before time to result was kept");
});

test("a call drawer carries the exact call id, the session and what is not recorded", async () => {
  const sid = "48160000-0000-4000-8000-000000000199";
  const chain = { skip: { state: "ok", rows: [skipRow(2, { sessionId: sid, denyLine: WINDOW_LINE })] }, run: { state: "ok", rows: [] } };
  const html = await chainPage(chain, GUARD);
  const drawer = /<tr data-chain-event="toolu_C2"[\s\S]*?<details>([\s\S]*?)<\/details>/.exec(html)![1];
  expect(drawer).toContain("toolu_C2");
  expect(drawer).toContain(INV(2));
  expect(drawer).toContain(`href="/agui/#t=t&amp;run=${sid}"`);
  expect(drawer).toContain("Changed/stopped after refusal");
  expect(drawer).toMatch(/Changed\/stopped after refusal<\/dt><dd>[^<]*not recorded/);
  const odd = await chainPage({ skip: { state: "ok", rows: [skipRow(2, { sessionId: "sess-chain" })] }, run: { state: "ok", rows: [] } }, GUARD);
  expect(odd).toContain("<code>sess-chain</code>");
});

test("a timing with no budget shows no percentage, and one that never started says so", async () => {
  const chain = { skip: { state: "ok", rows: [skipRow(5, { elapsed: 90, budget: 0 }), skipRow(6, { elapsed: undefined, budget: undefined })] }, run: { state: "ok", rows: [] } };
  const ev = evCells(await chainPage(chain, GUARD));
  expect(ev.toolu_C5[5]).toBe("90 ms · no budget recorded");
  expect(ev.toolu_C6[5]).toBe("not recorded");
});

test("a refusal line is escaped on the page", async () => {
  const hostile = "<img src=x onerror=alert(1)> & \"q\" <script>alert(2)</script>";
  const html = await chainPage({ skip: { state: "ok", rows: [skipRow(2, { denyLine: hostile })] }, run: { state: "ok", rows: [] } }, GUARD);
  expect(html).not.toContain("<img src=x");
  expect(html).not.toContain("<script>alert(2)");
  expect(html).toContain("&lt;img src=x onerror=alert(1)&gt; &amp; &quot;q&quot; &lt;script&gt;alert(2)&lt;/script&gt;");
});

test("without chain logs the reason rows read — and unverified, never 0", async () => {
  for (const chain of [undefined, { skip: { state: "absent" }, run: { state: "absent" } }]) {
    const html = await chainPage(chain, GUARD);
    const why = Object.fromEntries(cells(html, "data-chain-reason").map(([k, c]: any) => [k, c[1]]));
    expect(why).toEqual({ rule: "—", timeout: "—", deadline: "—", buffer: "—", other: "—" });
    expect(html).toContain("unverified");
    expect(cells(html, "data-chain-event")).toEqual([]);
  }
  const half = Object.fromEntries(cells(await chainPage({ skip: { state: "ok", rows: [skipRow(2)] }, run: { state: "absent" } }, GUARD), "data-chain-reason").map(([k, c]: any) => [k, c[1]]));
  expect(half).toEqual({ rule: "—", timeout: "1", deadline: "0", buffer: "0", other: "—" });
});

test("the audit line counts the rows that were left out and why", async () => {
  const chain = { skip: { state: "ok", rows: [skipRow(2), skipRow(3, { origin: "test" }), skipRow(4, { origin: undefined })] }, run: { state: "ok", rows: [] } };
  const html = await chainPage(chain, GUARD);
  const audit = /data-chain-audit>([^<]*)</.exec(html)![1];
  expect(audit).toContain("accepted 1");
  expect(audit).toContain("test fixtures excluded 1");
  expect(audit).toContain("unverified 1");
  expect(html).toMatch(/Partial:/);
  expect(cells(html, "data-chain-event").map(([k]: any) => k)).toEqual(["toolu_C2"]);
});

test("a tool drill-in shows its timeouts and its recent events from the chain logs", async () => {
  const html = await chainPage(chainT(), { tool: "Read" });
  expect(stat(html, "timeouts")).toBe("1");
  expect(Object.keys(evCells(html)).sort()).toEqual(["toolu_C1", "toolu_C2", "toolu_C3", "toolu_C4"]);
  expect(html).not.toContain("needs new data (later build)");
});

test("a tool drill-in reads — for timeouts when the chain logs are missing, and for a skill or subagent row", async () => {
  expect(stat(await chainPage(undefined, { tool: "Read" }), "timeouts")).toBe("—");
  expect(stat(await chainPage({ skip: { state: "absent" }, run: { state: "absent" } }, { tool: "Read" }), "timeouts")).toBe("—");
  const data = roll([bEval(1, [bTool("Skill:alpha:one", 2)])], [], { chain: chainT() });
  const skill = await page(data, { tool: "Skill:alpha:one" }, { inventory: INVENTORY });
  expect(stat(skill, "timeouts")).toBe("needs new data");
  expect(skill).toContain("name the tool, not the skill or subagent");
  expect(skill).toContain("record which skill or subagent a call named");
  const none = roll([bEval(1, [bTool("Grep", 2)])], [], { chain: chainT() });
  expect(stat(await page(none, { tool: "Grep" }), "timeouts")).toBe("0");
});

test("the hook list shows measured runs where the chain logs them and derived runs elsewhere", async () => {
  const data = roll([bEval(1, [bTool("Bash", 4), bTool("Read", 3)])], [], { chain: chainT() });
  const inventory = { ...INVENTORY, hooks: [...INVENTORY.hooks, { kind: "hook", source: "project", name: "block-read-secrets.sh", wired: [["PreToolUse", "Read"]], runs_twice: false }, { kind: "hook", source: "project", name: "notchained.sh", wired: [["PreToolUse", "Bash"]], runs_twice: false }] };
  const hooks = Object.fromEntries(cells(await page(data, { kind: "hook" }, { inventory }), "data-tool-row"));
  expect(hooks["hook:project:read-clamp.sh"][2]).toBe("1 runs measured");
  expect(hooks["hook:project:block-read-secrets.sh"][2]).toBe("2 runs measured");
  expect(hooks["hook:project:notchained.sh"][2]).toBe("4 runs derived");
  const tab = await page(data, { tab: "hooks" }, { inventory });
  expect(tab).not.toContain("Runs derived");
  const unmeasured = await page(roll([bEval(1, [bTool("Bash", 4), bTool("Read", 3)])], [], { chain: { skip: { state: "absent" }, run: { state: "absent" } } }), { kind: "hook" }, { inventory });
  expect(Object.fromEntries(cells(unmeasured, "data-tool-row"))["hook:project:read-clamp.sh"][2]).toBe("4 runs derived");
});

test("a map tile that adds measured and derived hook runs says it mixes them", async () => {
  const data = roll([bEval(1, [bTool("Bash", 4), bTool("Read", 3)])], [], { chain: chainT() });
  const inventory = { ...INVENTORY, hooks: [...INVENTORY.hooks, { kind: "hook", source: "project", name: "notchained.sh", wired: [["PreToolUse", "Bash"]], runs_twice: false }] };
  const lines = [...(await page(data, { tab: "map" }, { inventory })).matchAll(/data-kind="hook" aria-pressed="[a-z]+"><b>[^<]*<\/b><span>([^<]*)<\/span>/g)].map((m) => m[1]);
  expect(lines.some((l) => /^5 runs measured and derived · /.test(l))).toBe(true);
  expect(lines.some((l) => /^\S+ runs derived · /.test(l))).toBe(false);
});

test("a guard that never started is a refusal or a skip but not a measured run", () => {
  const member = (over: any) => runMember({ member: "g.sh", ...over });
  const run = [
    runRow(60, [member({ outcome: "allow", reason: undefined, elapsed: 5 })]),
    runRow(61, [member({ outcome: "skip", reason: "INTEGRITY", elapsed: 0 })], { exit: 0 }),
    runRow(62, [member({ reason: "ENTRY_DEADLINE", elapsed: 0, budget: 0 })]),
    runRow(63, [member({ reason: "SPAWN", elapsed: 3 })]),
    runRow(64, [member({ reason: "ETIMEDOUT", elapsed: 15072, budget: 15000 })]),
  ];
  const c = rollChain({ skip: { state: "ok", rows: [] }, run: { state: "ok", rows: run } });
  expect(c.members["g.sh"]).toMatchObject({ runs: 2, denials: 3, skips: 1, run_ms: 15077, max_ms: 15072 });
  expect(c.invocations).toBe(5);
  expect([61, 62, 63, 64].map((n) => callEvent(c, `toolu_C${n}`).not_started)).toEqual([true, true, true, false]);
  expect(callEvent(c, "toolu_C61").ratio).toBeNull();
});

test("a count that only the run log can show reads unknown when the run log is missing", () => {
  const timeout = (n: number) => skipRow(n);
  const skipOnly = rollChain({ skip: { state: "ok", rows: [timeout(2)] }, run: { state: "absent" } });
  expect(skipOnly).toMatchObject({ infra: null, denials: null, by_action: { deny: null, skip: null }, by_reason: { rule: null, timeout: 1, deadline: 0, buffer: 0, other: null } });
  expect(skipOnly.members["block-read-secrets.sh"].by_reason).toMatchObject({ rule: null, timeout: 1, other: null });
  const runOnly = rollChain({ skip: { state: "absent" }, run: { state: "ok", rows: [runRow(2, [runMember({ reason: "ETIMEDOUT", elapsed: 15072, budget: 15000 })])] } });
  expect(runOnly).toMatchObject({ infra: 1, denials: 1, by_action: { deny: 1, skip: 0 }, by_reason: { rule: 0, timeout: 1, deadline: 0, buffer: 0, other: 0 } });
});

test("both hook views show the note about agents and filters only when runs were measured", async () => {
  const note = "Measured hook runs cover every agent whose hook runs are logged in this checkout, its worktrees and the T3 Code worktrees. Measured runs ignore the filters";
  const inventory = { ...INVENTORY, hooks: [...INVENTORY.hooks, { kind: "hook", source: "project", name: "block-read-secrets.sh", wired: [["PreToolUse", "Read"]], runs_twice: false }] };
  const data = roll([bEval(1, [bTool("Read", 3)])], [], { chain: chainT() });
  expect(await page(data, { kind: "hook" }, { inventory })).toContain(note);
  expect(await page(data, { tab: "hooks" }, { inventory })).toContain(note);
  const unmeasured = roll([bEval(1, [bTool("Read", 3)])], [], { chain: { skip: { state: "absent" }, run: { state: "absent" } } });
  expect(await page(unmeasured, { kind: "hook" }, { inventory })).not.toContain(note);
  expect(await page(unmeasured, { tab: "hooks" }, { inventory })).not.toContain(note);
});

test("a worktree folder that cannot be listed makes the roll-up partial and the page says so", async () => {
  const chain = { ...chainT(), worktreesUnreadable: true };
  expect(rollChain(chain)).toMatchObject({ state: "partial", worktrees_unreadable: true, events_total: 4 });
  expect(rollChain(chainT())).toMatchObject({ state: "ok", worktrees_unreadable: false });
  expect(await chainPage(chain, GUARD)).toMatch(/Partial:[^<]*worktree/);
});

test("a tool whose events fall outside the newest ones does not read as having none", async () => {
  const rows = Array.from({ length: 301 }, (_, i) => skipRow(100 + i, { tool: "Edit", callId: `toolu_E${i}`, invocation: INV(100 + i) }));
  const html = await chainPage({ skip: { state: "ok", rows }, run: { state: "ok", rows: [] } }, { tool: "Read" });
  expect(html).not.toContain("No guard refused or skipped a call to this tool");
  expect(html).toContain("newest 300");
  expect(stat(html, "timeouts")).toBe("at least 0");
  const reads = Array.from({ length: 301 }, (_, i) => skipRow(100 + i, { callId: `toolu_R${i}`, invocation: INV(100 + i) }));
  const some = await chainPage({ skip: { state: "ok", rows: reads }, run: { state: "ok", rows: [] } }, { tool: "Read" });
  expect(some).toContain("Showing the newest 20 of at least 300.");
});

(process.getuid?.() === 0 ? test.skip : test)("a worktree folder that cannot be inspected makes the roll-up partial", () => {
  const env: any = seed(), repo = join(env.HOME, "repo"), worktrees = join(repo, ".claude", "worktrees");
  mkdirSync(join(worktrees, "feat+x", ".claude", "logs"), { recursive: true });
  writeFileSync(join(worktrees, "feat+x", ".claude", "logs", "hook-chain-skips.jsonl"), JSON.stringify(skipRow(2)) + "\n");
  mkdirSync(join(repo, ".claude", "logs"), { recursive: true });
  writeFileSync(join(repo, ".claude", "logs", "hook-chain-skips.jsonl"), JSON.stringify(skipRow(3)) + "\n");
  writeFileSync(join(repo, ".claude", "logs", "hook-runs.jsonl"), JSON.stringify(runRow(1, [runMember()])) + "\n");
  const run = () => (sources as any).readToolHealth(env, new URLSearchParams(), B_NOW, { rtk: () => ({ state: "absent" }), repoRoot: repo }).chain;
  expect(run()).toMatchObject({ state: "ok", worktrees_unreadable: false, events_total: 3 });
  chmodSync(worktrees, 0o444);
  try { expect(run()).toMatchObject({ state: "partial", worktrees_unreadable: true }); } finally { chmodSync(worktrees, 0o755); }
});

const svgs = (html: string) => [...html.matchAll(/<svg class="thchart"[\s\S]*?<\/svg>/g)].map((m) => m[0]);
const count = (s: string, re: RegExp) => (s.match(re) || []).length;
const chartCases: [string, any, string, number][] = [
  ["overview", {}, "data-day", 2],
  ["bash", { tool: "Bash" }, "data-trend-day", 1],
  ["guard", { guard: "denied/read-clamp" }, "data-guard-day", 1],
];
for (const [name, ui, attr, n] of chartCases) {
  test(`chart-${name}-has-scale-and-one-day-label-per-day`, async () => {
    const html = await page(readP(seedP()), ui);
    const charts = svgs(html);
    expect(charts.length).toBeGreaterThanOrEqual(n);
    const days = count(html, new RegExp(`<tr ${attr}=`, "g"));
    expect(days).toBeGreaterThan(0);
    for (const c of charts.slice(0, n)) {
      expect(count(c, /<text class="ax"/g)).toBe(3);
      expect(count(c, /<text class="dl"/g)).toBe(days);
    }
  });
  test(`chart-${name}-markers-are-not-stretched`, async () => {
    for (const c of svgs(await page(readP(seedP()), ui))) expect(c).not.toContain('preserveAspectRatio="none"');
  });
}
const rateTicks = async (calls: number, failures: number) => {
  const data = readP(seedP());
  data.daily = [{ day: "2026-10-28", calls, failures }];
  const rate = svgs(await page(data))[1];
  return [...rate.matchAll(/<text class="ax" x="([^"]*)"[^>]*>([^<]*)<\/text>/g)].map((m) => ({ x: Number(m[1]), text: m[2] }));
};
test("chart-rate-ticks-stay-distinct-for-a-tiny-rate", async () => {
  const ticks = (await rateTicks(5000, 1)).map((t) => t.text);
  expect(ticks).toHaveLength(3);
  expect(new Set(ticks).size).toBe(3);
});
test("chart-rate-ticks-fit-the-left-margin-at-one-hundred-percent", async () => {
  const ticks = await rateTicks(1, 1);
  expect(ticks.map((t) => t.text)).toContain("100.0%");
  for (const t of ticks) expect(t.x - t.text.length * 6.7).toBeGreaterThanOrEqual(0);
});
test("chart-bars-have-no-line-or-stray-gap-mark", async () => {
  for (const ui of [{}, { guard: "denied/read-clamp" }]) {
    const html = await page(readP(seedP()), ui);
    expect(html).toMatch(/<rect[^>]*class="fb"/);
    const bar = svgs(html)[0];
    expect(bar).not.toContain('class="line"');
    expect(bar).not.toContain('class="gap"');
  }
});
test("chart-bars-use-the-failure-colour-token", () => {
  const css = readFileSync(resolve(import.meta.dir, "../public/app.css"), "utf8");
  expect(css).toMatch(/\.thchart \.fb\{[^}]*fill:var\(--crit\)/);
  expect(css).toMatch(/\.thchart\{[^}]*height:auto/);
  expect(css).toMatch(/\.thchart\{[^}]*max-width:480px/);
});

const SHAPE_INV = {
  ...INVENTORY,
  sources: [
    { id: "hooks-project", reads: "the project hooks", state: "ok", found: { wirings: 4, scripts: 3 } },
    { id: "hooks-user", reads: "the user hooks", state: "ok", found: { wirings: 2, scripts: 2 } },
    { id: "plugins", reads: "installed_plugins.json", state: "ok", found: { on: 2, installed: 9 } },
    { id: "plugin-items", reads: "<installPath>/skills", state: "ok", found: { skills: 1, commands: 0, agents: 0, hook_wirings: 3 } },
    { id: "mcp-user", reads: "~/.claude.json", state: "ok", found: { servers: 1, off_here: 0 } },
    { id: "mcp-runtime", reads: "a live session", state: "absent", reason: "source unknown", found: null },
    { id: "core", reads: "a recorded session", state: "absent", reason: "needs a session record", found: null },
    { id: "rtk-history", reads: "history.db", state: "ok", found: { bytes: 5 } },
  ],
  hooks: [...INVENTORY.hooks, { kind: "hook", source: "user", name: "read-clamp.sh", wired: [["PreToolUse", "Bash"]], runs_twice: true }, { kind: "hook", source: "project", name: "other.sh", wired: [["Stop", "*"]], runs_twice: false }],
};
const tile = (html: string, id: string) => ({ value: (new RegExp(`data-tile="${id}"[^>]*>[\\s\\S]*?<b class="kv">([^<]*)</b>`).exec(html) || [])[1], sub: (new RegExp(`data-tile="${id}"[^>]*>[\\s\\S]*?<span class="ks">([^<]*)</span>`).exec(html) || [])[1] });
const mapLabels = (html: string) => [...html.matchAll(/<span class="mr">(?:<button[^>]*>)?([^<]*)</g)].map((m) => m[1]);

test("the tab row is the mockup's plain text row with the active tab bold and underlined", () => {
  const css = readFileSync(resolve(import.meta.dir, "../public/app.css"), "utf8");
  const block = css.slice(css.indexOf("/* Tool health shape (mockup v9)"));
  expect(block).toMatch(/\.tabs \.tab\{[^}]*font-size:\.85rem/);
  expect(block).toMatch(/\.tabs \.tab\[aria-selected="true"\]\{[^}]*font-weight:700[^}]*text-decoration:underline/);
});

test("the overview shows the mockup's four cards: Calls, Failed, Failure rate, Highest rate", async () => {
  const html = await page(readP(seedP()));
  expect([...html.matchAll(/data-kpi="([a-z]+)"/g)].map((m) => m[1])).toEqual(["calls", "failed", "rate", "highest"]);
  expect(kpi(html, "highest")).toBe("16.0%");
  expect(kpiSub(html, "highest")).toContain("Bash");
  expect(kpiSub(html, "highest")).toContain("8 of 50 calls");
  const few = readP(seedP());
  few.tools = few.tools.filter((t: any) => t.tool !== "Bash");
  expect(kpi(await page(few), "highest")).toBe("—");
});

test("the Station tiles are Plugins, Skills, MCP servers, Hook wirings, Runs twice and CLIs", async () => {
  const html = await page(readP(seedP()), { tab: "station" }, { inventory: SHAPE_INV });
  expect([...html.matchAll(/data-tile="([a-z]+)"/g)].map((m) => m[1])).toEqual(["plugins", "skills", "mcp", "wirings", "twice", "clis"]);
  expect(tile(html, "plugins")).toMatchObject({ value: "2 / 9", sub: "on / installed" });
  expect(tile(html, "skills").value).toBe("1");
  expect(tile(html, "mcp").value).toBe("1");
  expect(tile(html, "wirings")).toMatchObject({ value: "9", sub: "2 scripts" });
  expect(tile(html, "twice").value).toBe("1");
  expect(tile(html, "clis")).toMatchObject({ value: "1 / 2", sub: "on PATH" });
  const absent = await page(readP(seedP()), { tab: "station" }, { inventory: { ...SHAPE_INV, sources: SHAPE_INV.sources.map((s) => (s.id === "plugins" || s.id.startsWith("hooks-") ? { ...s, state: "absent", found: null } : s)) } });
  expect(tile(absent, "plugins").value).toBe("—");
  expect(tile(absent, "wirings").value).toBe("—");
  expect(tile(absent, "twice").value).toBe("—");
});

test("the Station sources read with the mockup's human names, not the machine ids", async () => {
  const html = await page(readP(seedP()), { tab: "station" }, { inventory: SHAPE_INV });
  for (const name of ["Hooks · project", "Hooks · user", "Plugins", "Plugin items", "MCP · user config", "MCP · runtime", "Core tools", "rtk history"]) expect(html).toContain(`<td>${name}</td>`);
  expect(html).not.toContain("<td>hooks-project</td>");
  expect(html).not.toContain("<td>mcp-runtime</td>");
});

test("the Tool map has every kind as a column, an All column and row, sort headers, a loaded-never-used mark and phone source cards", async () => {
  const data = readP(seedP());
  const html = await page(data, { tab: "map" }, { inventory: SHAPE_INV });
  expect(html).toMatch(/class="thmap" data-cols="10"/);
  const heads = [...html.matchAll(/data-act="th-sort" data-table="map" data-col="(\d+)"[^>]*>([^<▴▾]*)/g)].map((m) => [m[1], m[2].trim()]);
  expect(heads).toEqual([["0", "Source"], ["1", "built-in"], ["2", "MCP"], ["3", "MCP resource"], ["4", "skill"], ["5", "command"], ["6", "subagent"], ["7", "workflow"], ["8", "hook"], ["9", "CLI"], ["10", "All"]]);
  expect(html).not.toMatch(/data-kind="res"/);
  expect(html).toContain("All sources");
  expect(html).toMatch(/data-act="th-pick" data-src="himmel" data-kind=""/);
  expect(html).toMatch(/data-src="himmel" data-kind="skill"[^>]*><b>1 skill<\/b>[\s\S]*?○ 1/);
  expect(html).toContain("loaded, never used");
  expect((html.match(/class="thcard"/g) || []).length).toBe(mapLabels(html).length);
  const labels = mapLabels(html);
  const desc = mapLabels(await page(data, { tab: "map", sorts: { map: { col: 0, desc: true } } }, { inventory: SHAPE_INV }));
  expect(desc).toEqual([...labels].sort((a, b) => b.localeCompare(a)));
  const css = readFileSync(resolve(import.meta.dir, "../public/app.css"), "utf8");
  expect(css.slice(css.indexOf("/* Tool health shape (mockup v9)"))).toMatch(/\.thcards\{display:none\}/);
});

test("the guard drill-in shows the This week cards: Refused, rate over eligible attempts, Busiest day, Days with none", async () => {
  const html = await page(readP(seedP()), { guard: "denied/read-clamp" });
  expect(html).toContain("<h3>This week</h3>");
  expect(stat(html, "refused")).toBe("5");
  expect(stat(html, "busiest")).toBe("27 Oct · 3");
  expect(stat(html, "none")).toBe("0");
  expect(html).toContain("Rate ÷ eligible call attempts");
  for (const id of ["rate", "eligible", "legacy-rate", "bash", "recovery"]) expect(html).toContain(`data-stat="${id}"`);
});

test("the Bash drill-in draws Failures by cause as a stacked bar over five cause cards, not a table", async () => {
  const data = readRtk(seedSplit(), () => ({ state: "absent" }), new URLSearchParams({ days: "30" }));
  const html = await page(data, { tool: "Bash" });
  const box = /<section class="box" id="th-bash-cause">([\s\S]*?)<\/section>/.exec(html)![1];
  expect(box).not.toContain("<table");
  expect([...box.matchAll(/data-cause-card="([a-z-]+)"/g)].map((m) => m[1])).toEqual(["command", "rtk-filter", "rtk-hook", "guard", "classifier"]);
  const seg = [...box.matchAll(/<rect [^>]*data-cause-seg="([a-z_]+)" [^>]*width="([0-9.]+)"/g)];
  expect(seg.map((m) => m[1])).toEqual(["command", "guard", "classifier", "other"]);
  expect(seg.every((m) => Math.abs(Number(m[2]) - 25) < 0.01)).toBe(true);
  expect(causeCards(box)).toEqual({ command: "1", "rtk-filter": "—", "rtk-hook": "—", guard: "1", classifier: "1" });
  expect(box).toMatch(/data-cause-card="rtk-hook"[\s\S]*?<b class="kv" title="rtk history could not be read/);
  const fill = (k: string) => new RegExp(`data-cause-seg="${k}"[^>]*fill="([^"]+)"`).exec(box)![1];
  expect([fill("command"), fill("guard"), fill("classifier")]).toEqual(["var(--crit)", "var(--road)", "var(--alpha)"]);
  expect(box).toContain("1 other");
  expect(box).toContain("Auto-mode classifier");
  expect(html).not.toMatch(/\sstyle=/);
});

const causeCards = (box: string) => Object.fromEntries([...box.matchAll(/data-cause-card="([a-z-]+)"><span class="k">[\s\S]*?<\/span><b class="kv"[^>]*>([^<]*)<\/b>/g)].map((m) => [m[1], m[2]]));
const causeBox = (html: string) => /<section class="box" id="th-bash-cause">([\s\S]*?)<\/section>/.exec(html)![1];

test("with rtk history read, the rtk hook card counts the refusals history.db says were rtk's", async () => {
  const byId = new Map([["toolu_a", { path: "rtk", deny: false }], ["toolu_c", { path: "bash", deny: true }], ["toolu_d", { path: "bash", deny: false }]]);
  const html = await page(readRtk(seedSplit(), () => ({ state: "ok", byId, duplicates: 0 }), new URLSearchParams({ days: "30" })), { tool: "Bash" });
  const box = causeBox(html);
  expect(causeCards(box)).toEqual({ command: "1", "rtk-filter": "—", "rtk-hook": "1", guard: "0", classifier: "1" });
  expect([...box.matchAll(/<rect [^>]*data-cause-seg="([a-z_]+)"/g)].map((m) => m[1])).toEqual(["command", "rtk_hook", "classifier", "other"]);
  expect(box).not.toContain("rtk history could not be read");
});

test("the cause view says when no cause was recorded, and how much of the window the causes cover", async () => {
  const none = await page(readRtk(seed(), () => ({ state: "absent" }), new URLSearchParams({ days: "30" })), { tool: "Bash" });
  expect(none).toMatch(/id="th-bash-cause">[\s\S]*?<p class="nodata">No failure cause recorded/);
  expect(causeBox(none)).not.toContain("data-cause-card");
  expect(causeBox(none)).not.toContain("thcausebar");
  const data = readRtk(seedSplit(), () => ({ state: "absent" }), new URLSearchParams({ days: "30" }));
  expect(data.bash).toMatchObject({ recorded: 5, unrecorded: 45 });
  expect(causeBox(await page(data, { tool: "Bash" }))).toContain("Failure causes cover 5 of 50 calls");
  expect(causeBox(await page({ ...data, bash: { ...data.bash, unrecorded: null } }, { tool: "Bash" }))).toContain("causes cover 5 of an unknown number of calls");
  expect(causeBox(await page({ ...data, bash: { ...data.bash, unrecorded: 0 } }, { tool: "Bash" }))).not.toContain("causes cover");
});

test("the guard drill-in puts Refusals per day beside a four-card This week; the other facts sit below", async () => {
  const html = await page(readP(seedP()), { guard: "denied/read-clamp" });
  const row = /<div class="th-charts">([\s\S]*?)<\/figure><\/div>/.exec(html)![1];
  expect(row.indexOf("Refusals per day")).toBeGreaterThan(-1);
  expect(row.indexOf("<h3>This week</h3>")).toBeGreaterThan(row.indexOf("Refusals per day"));
  const week = row.slice(row.indexOf("<h3>This week</h3>"));
  expect([...week.matchAll(/data-stat="([a-z-]+)"/g)].map((m) => m[1])).toEqual(["refused", "rate", "busiest", "none"]);
  expect((week.match(/class="kpi"/g) || []).length).toBe(4);
  expect(week).toContain('<div class="kpis th-cols">');
  for (const id of ["eligible", "legacy-rate", "bash", "recovery"]) { expect(html).toContain(`data-stat="${id}"`); expect(week).not.toContain(`data-stat="${id}"`); }
  expect(html.indexOf('id="th-guard-why"')).toBeGreaterThan(html.indexOf("<h3>This week</h3>"));
});

test("a phone Tool map tile carries its calls line and the failure-rate colour, as the desktop tile does", async () => {
  const html = await page(readP(seedP()), { tab: "map" }, { inventory: SHAPE_INV });
  const cards = html.slice(html.indexOf('<div class="thcards">'));
  expect(cards).toMatch(/<button class="mln mc (?:bad-t|warn-t|ok-t|good-t|zero)[^"]*" data-act="th-pick" data-src="core" data-kind="builtin"[^>]*>[\s\S]*?\d+ calls · \d+ failed/);
  expect(cards).toMatch(/class="thcard"[\s\S]*?<p class="sub">\d+ tools? · \d+ calls/);
  expect(cards).toMatch(/○ \d/);
  expect(cards).toMatch(/<button class="mln mc bad-t" data-act="th-pick" data-src="core" data-kind="builtin"[^>]*><span class="kl">built-in<\/span><b>2<\/b><span>70 calls · 8 failed<\/span>/);
});

test("a Tool map whose digest could not be read shows dashes, never zero calls or zero failed, on tiles and source cards", async () => {
  const html = await page(null, { tab: "map" }, { inventory: SHAPE_INV });
  const tiles = [...html.matchAll(/<button class="(?:mln )?mc[^"]*" data-act="th-pick"[^>]*>([\s\S]*?)<\/button>/g)].map((m) => m[1]);
  expect(tiles.length).toBeGreaterThan(0);
  for (const t of tiles) expect(t).not.toMatch(/\b0 (?:calls|failed|refused)\b/);
  expect(html).toMatch(/— calls · — failed/);
  expect(html).toMatch(/<p class="sub">\d+ tools? · — calls<\/p>/);
  expect(html).not.toMatch(/<p class="sub">\d+ tools? · 0 calls/);
});

test("a recorded window with no failures reads 0 failed and the quiet tint, not a dash", async () => {
  const data = readP(seedP());
  const quiet = { ...data, tools: data.tools.map((t: any) => ({ ...t, failures: 0, errors: 0, denials: 0, rate: 0 })) };
  const cards = (await page(quiet, { tab: "map" }, { inventory: SHAPE_INV })).split('<div class="thcards">')[1];
  expect(cards).toMatch(/<button class="mln mc good-t" data-act="th-pick" data-src="core" data-kind="builtin"[^>]*><span class="kl">built-in<\/span><b>2<\/b><span>70 calls · 0 failed<\/span>/);
});

test("a Tool map tile with calls and zero failures carries its own green tint, as in mockup v9", async () => {
  const data = readP(seedP());
  const quiet = { ...data, tools: data.tools.map((t: any) => ({ ...t, failures: 0, errors: 0, denials: 0, rate: 0 })) };
  const cards = (await page(quiet, { tab: "map" }, { inventory: SHAPE_INV })).split('<div class="thcards">')[1];
  expect(cards).toMatch(/<button class="mln mc good-t" data-act="th-pick" data-src="core" data-kind="builtin"[^>]*>[\s\S]*?70 calls · 0 failed/);
});

test("a Tool map tile under 5 percent failures stays neutral, not green", async () => {
  const data = readP(seedP());
  let done = false;
  const low = { ...data, tools: data.tools.map((t: any) => (!done && t.failures > 0 ? ((done = true), { ...t, failures: 1, errors: 1, denials: 0 }) : { ...t, failures: 0, errors: 0, denials: 0 })) };
  const cards = (await page(low, { tab: "map" }, { inventory: SHAPE_INV })).split('<div class="thcards">')[1];
  expect(cards).toMatch(/<button class="mln mc ok-t" data-act="th-pick" data-src="core" data-kind="builtin"[^>]*>[\s\S]*?70 calls · 1 failed/);
});

test("the Tool map legend colours 0 failed green and leaves under 5% neutral", async () => {
  const html = await page(readP(seedP()), { tab: "map" }, { inventory: SHAPE_INV });
  expect(html).toContain('<span class="tag ok">0 failed</span>');
  expect(html).toContain('<span class="tag">under 5%</span>');
});

test("a BLOCKED SendMessage is a blocked report, not a SendMessage failure", () => {
  const send = (calls: number, failures: number, errors: number, classes: Record<string, number>) => ({ agent, tool: "SendMessage", calls, failures, errors, denials: 0, classes, day: "2026-10-28" });
  const one = roll([bEval(1, [send(3, 1, 0, { "blocked/-": 1 })])], [bFail(1, "blocked/-", 1)]);
  expect(one.tools.find((t: any) => t.tool === "SendMessage")).toMatchObject({ calls: 3, failures: 0, errors: 0, rate: 0, blocked: 1 });
  expect(one.daily.find((t: any) => t.tool === "SendMessage")).toMatchObject({ failures: 0, blocked: 1 });
  const both = roll([bEval(1, [send(4, 2, 1, { "blocked/-": 1, "error/SendMessage": 1 })])], [bFail(1, "blocked/-", 1), bFail(1, "error/SendMessage", 1)]);
  expect(both.tools.find((t: any) => t.tool === "SendMessage")).toMatchObject({ calls: 4, failures: 1, errors: 1, rate: 0.25, blocked: 1 });
});

test("the Failed card names blocked reports apart from errors and denials", async () => {
  const data = readP(seedP());
  const shown = { ...data, tools: data.tools.map((t: any, i: number) => (i === 0 ? { ...t, blocked: 4 } : t)) };
  expect(kpiSub(await page(shown), "failed")).toContain("3 tool errors · 5 denied · 4 blocked reports (not failures)");
  expect(kpiSub(await page(data), "failed")).not.toContain("blocked");
});

function launchRow(over: any = {}) { return { v: 1, ts: "2026-10-07T12:00:00Z", host: "h", source: "headed-arm-worker", kind: "launch-refused", name: "ACME-1-N1", cause: "bus-register", rc: 2, line: null, ...over }; }
function seedLaunches(rows: any[], raw: string[] = []) {
  const env = seed(); mkdirSync(join(env.HOME, ".himmel"), { recursive: true });
  writeFileSync(join(env.HOME, ".himmel", "launch-refusals.jsonl"), [...rows.map((r) => JSON.stringify(r)), ...raw].join("\n") + "\n");
  return env;
}

test("launches refused are counted by cause", () => {
  const data = read(seedLaunches([
    launchRow({ ts: "2026-10-07T12:00:00Z" }), launchRow({ ts: "2026-10-07T13:00:00Z" }),
    launchRow({ ts: "2026-10-06T12:00:00Z", cause: "fleet-cap", rc: 10 }),
    launchRow({ ts: "2026-10-05T12:00:00Z", cause: "Bad Cause!", rc: 3 }),
    launchRow({ ts: "2026-10-04T12:00:00Z", cause: "fleet-cap", rc: 10, line: "bus register failed" }),
  ]));
  const l = data.launches_refused;
  expect(l).toMatchObject({ state: "ok", total: 5, skipped: 0 });
  expect(l.by_cause).toEqual([
    { cause: "bus-register", count: 2, rc: { "2": 2 } },
    { cause: "fleet-cap", count: 2, rc: { "10": 2 } },
    { cause: "other", count: 1, rc: { "3": 1 } },
  ]);
  expect(l.recent[0]).toEqual({ ts: "2026-10-07T13:00:00Z", name: "ACME-1-N1", cause: "bus-register", rc: 2, line: null });
});

const att = (id: string, outcome: string, over: any = {}) => ({ v: 2, ts: "2026-10-07T12:00:00Z", host: "h", source: "headed-arm-worker", kind: "launch-attempt", name: `W-${id}`,
  attempt_id: id, phase: outcome === "attempt-started" ? "unknown" : "handoff", outcome, cause: "headed-arm", rc: outcome === "attempt-started" ? null : 0, line: null, ...over });
test("launch-attempts-are-counted-by-attempt-id-not-by-row", () => {
  const rows = [
    att("a1", "attempt-started"), att("a1", "launched"),
    att("a2", "attempt-started"), att("a2", "already-running"),
    att("a3", "attempt-started"), att("a3", "refused", { phase: "bus-registration", cause: "bus-register", rc: 2 }),
    att("a3", "refused", { phase: "bus-registration", cause: "bus-register", rc: 2 }),
    att("a4", "attempt-started"), att("a4", "indeterminate", { cause: "konsole-up-claude-unseen", rc: 7 }),
    att("a5", "attempt-started"),
    att("a6", "attempt-started"), att("a6", "postlaunch-error", { phase: "manifest", cause: "manifest", rc: 1 }),
    launchRow({ ts: "2026-10-07T11:00:00Z", cause: "fleet-cap", rc: 10 }),
  ];
  const l = read(seedLaunches(rows)).launches_refused;
  expect(l.attempts).toEqual({ total: 6, by_outcome: { launched: 1, "already-running": 1, refused: 1, indeterminate: 1, "postlaunch-error": 1, unknown: 1 } });
  expect(l.legacy_rows).toBe(1);
  expect(l.total).toBe(2);
  expect(l.by_cause).toEqual([{ cause: "bus-register", count: 1, rc: { "2": 1 } }, { cause: "fleet-cap", count: 1, rc: { "10": 1 } }]);
  expect(l.skipped).toBe(0);
});
test("launch-attempt-rows-are-validated-too", () => {
  const bad = [JSON.stringify(att("x", "launched", { attempt_id: 7 })), JSON.stringify(att("x", "exploded")), JSON.stringify(att("x", "refused", { phase: "nowhere" })), JSON.stringify(att("x", "refused", { rc: "2" }))];
  expect(read(seedLaunches([], bad)).launches_refused).toMatchObject({ total: 0, skipped: bad.length });
});
test("launch-attempts-show-on-the-page-with-their-own-denominator", async () => {
  const html = await page(read(seedLaunches([att("a1", "attempt-started"), att("a1", "launched"), att("a2", "attempt-started")])));
  const note = (/<p class="sub" data-launch-attempts>([^<]*)</.exec(html) || [])[1] || "";
  expect(note).toContain("2 launch attempts");
  expect(note).toContain("1 launched");
  expect(note).toContain("1 unknown");
});

test("launch rows are validated field by field", () => {
  const good = JSON.stringify(launchRow());
  const bad = [
    "{not json", "[]", "7", JSON.stringify({ ...launchRow(), v: 2 }), JSON.stringify({ ...launchRow(), ts: "not a date" }),
    JSON.stringify({ ...launchRow(), ts: 5 }), JSON.stringify({ ...launchRow(), rc: 2.5 }), JSON.stringify({ ...launchRow(), rc: "2" }),
    JSON.stringify({ ...launchRow(), cause: 7 }), JSON.stringify({ ...launchRow(), name: 7 }), JSON.stringify({ ...launchRow(), line: 7 }),
    JSON.stringify({ ...launchRow(), rc: 1e300 }),
  ];
  expect(read(seedLaunches([], bad)).launches_refused).toMatchObject({ state: "ok", total: 0, skipped: bad.length });
  expect(read(seedLaunches([], [good, ...bad])).launches_refused).toMatchObject({ total: 1, skipped: bad.length });
});

test("launch rows respect the window edges", () => {
  const rows = [launchRow({ ts: "2026-10-01T00:00:00Z" }), launchRow({ ts: "2026-09-30T23:59:59Z" }), launchRow({ ts: "2026-10-08T00:00:00Z" })];
  expect(read(seedLaunches(rows)).launches_refused.total).toBe(1);
  const many = Array.from({ length: 25 }, (_, i) => launchRow({ ts: `2026-10-07T${String(i % 24).padStart(2, "0")}:00:00Z`, name: `N${i}` }));
  const l = read(seedLaunches(many)).launches_refused;
  expect(l.total).toBe(25);
  expect(l.recent).toHaveLength(20);
  expect(l.recent[0].ts >= l.recent[19].ts).toBe(true);
});

test("the launch ledger changes no other key", () => {
  const env = seed();
  const before = read(env);
  mkdirSync(join(env.HOME, ".himmel"), { recursive: true });
  writeFileSync(join(env.HOME, ".himmel", "launch-refusals.jsonl"), JSON.stringify(launchRow()) + "\n");
  const after = read(env);
  const strip = (d: any) => { const { launches_refused, ...rest } = d; return rest; };
  expect(strip(after)).toEqual(strip(before));
  expect(buildRecord(after, { day: "2026-10-07" })).toEqual(buildRecord(before, { day: "2026-10-07" }));
  expect(before.launches_refused.state).toBe("absent");
  expect(after.launches_refused.state).toBe("ok");
});

test("no ledger reads absent, and a rollup given no launches reads not-read", () => {
  expect(read(seed()).launches_refused).toEqual({ state: "absent", total: 0, by_cause: [], recent: [], skipped: 0 });
  expect(rollupToolHealth([], [], new URLSearchParams(), Date.parse("2026-10-07T12:00:00Z")).launches_refused).toEqual({ state: "not-read" });
});

test("a ledger that cannot be read reads not-read, never absent", () => {
  const env = seed(); mkdirSync(join(env.HOME, ".himmel", "launch-refusals.jsonl"), { recursive: true });
  expect(read(env).launches_refused).toEqual({ state: "not-read" });
});

function writeLaunches(env: any, rows: any[]) {
  mkdirSync(join(env.HOME, ".himmel"), { recursive: true });
  writeFileSync(join(env.HOME, ".himmel", "launch-refusals.jsonl"), rows.map((r) => JSON.stringify(r)).join("\n") + "\n");
  return env;
}
const SUB_LAUNCHES = "Worker launches not confirmed as started, by cause. Whole fleet: the filters above do not apply. Exit 7 and 9 may still have come up late.";

test("the overview shows launches refused after the Tools box", async () => {
  const env = writeLaunches(seedP(), [
    launchRow({ ts: "2026-10-27T12:00:00Z", cause: "bus-register", rc: 2, line: "name already registered" }),
    launchRow({ ts: "2026-10-26T09:00:00Z", cause: "fleet-cap", rc: 10, name: null }),
    launchRow({ ts: "2026-10-26T10:00:00Z", cause: "fleet-cap", rc: 10 }),
  ]);
  const html = await page(readP(env));
  const at = (s: string) => html.indexOf(s);
  expect(at('id="th-tools"')).toBeGreaterThan(-1);
  expect(at('id="th-launches"')).toBeGreaterThan(at('id="th-tools"'));
  expect(at('class="th-cols"')).toBeGreaterThan(at('id="th-launches"'));
  expect(html).toContain("Launches refused");
  expect(html).toContain(SUB_LAUNCHES);
  expect(cells(html, "data-launch-cause")).toEqual([["fleet-cap", ["fleet-cap", "2", "10 ×2"]], ["bus-register", ["bus-register", "1", "2 ×1"]]]);
  expect(html).toMatch(/<details data-launch-recent>/);
  expect(html).not.toMatch(/<details data-launch-recent open/);
  expect(cells(html, "data-launch-row")).toEqual([
    ["2026-10-27T12:00:00Z", ["2026-10-27 12:00:00 UTC", "ACME-1-N1", "bus-register", "2", "name already registered"]],
    ["2026-10-26T10:00:00Z", ["2026-10-26 10:00:00 UTC", "ACME-1-N1", "fleet-cap", "10", "see the launch log"]],
    ["2026-10-26T09:00:00Z", ["2026-10-26 09:00:00 UTC", "—", "fleet-cap", "10", "see the launch log"]],
  ]);
});

test("launches refused show with no session in the window", async () => {
  const none = { HIMMEL_EVAL_RUNS_LEDGER: "/no/evals", HIMMEL_WORKER_SESSION_FAILURES_LEDGER: "/no/fail", CLAUDE_CONFIG_DIR: "/no/config" };
  const dir = mkdtempSync(join(tmpdir(), "tool-health-")); dirs.push(dir);
  const noSessions = readP(writeLaunches({ ...none, HOME: dir }, [launchRow({ ts: "2026-10-27T12:00:00Z" })]));
  expect(noSessions.state).toBe("absent");
  const html = await page(noSessions);
  expect(html).toContain("No recorded tool observations in this window");
  expect(html).toContain('id="th-launches"');
  expect(cells(html, "data-launch-cause")).toEqual([["bus-register", ["bus-register", "1", "2 ×1"]]]);
  const env = writeLaunches(seedP(), [launchRow({ ts: "2026-10-27T12:00:00Z", cause: "brief-lint" })]);
  const filtered = await page(readP(env, new URLSearchParams({ model: "absent" })));
  expect(filtered).toContain("No observations match these filters");
  expect(cells(filtered, "data-launch-cause")).toEqual([["brief-lint", ["brief-lint", "1", "2 ×1"]]]);
});

test("the launches box says what it did not find", async () => {
  const base = readP(seedP());
  const box = (launches: any) => page({ ...base, launches_refused: launches });
  expect(await box({ state: "absent", total: 0, by_cause: [], recent: [], skipped: 0 })).toContain("No launch refusal recorded yet.");
  expect(await box({ state: "ok", total: 0, by_cause: [], recent: [], skipped: 0 })).toContain("No launch refused in this window.");
  const unread = await box({ state: "ok", total: 0, by_cause: [], recent: [], skipped: 3 });
  expect(unread).toContain("3 unreadable rows");
  expect(await box({ state: "ok", total: 0, by_cause: [], recent: [], skipped: 0 })).not.toContain("unreadable");
  expect(await box({ state: "not-read" })).toContain("Launch refusals were not read for this response.");
});

test("the launches box escapes every value", async () => {
  const evil = `<img src=x onerror=alert(1)>`;
  const html = await page({ ...readP(seedP()), launches_refused: { state: "ok", total: 1, by_cause: [{ cause: "other", count: 1, rc: { "2": 1 } }],
    recent: [{ ts: "2026-10-27T12:00:00Z", name: evil, cause: "other", rc: 2, line: `<b>"&` }], skipped: 0 } });
  expect(html).not.toContain(evil);
  expect(html).toContain("&lt;img src=x onerror=alert(1)&gt;");
  expect(html).not.toContain(`<b>"&`);
});

const OUTC = { ok: 5, ok_blocked: 1, error: 3, denied: 1, no_verdict: 1, interrupted: 2, unknown: 1 };
const oRow = (session: string, digest_v: number, health: any[]) => ({ eval: "leg-trajectory", run_id: session, status: "ok", lane: "native", model: "m",
  ts: "2026-11-09T12:00:00Z", config: { digest_v }, meta: { started_ts: Date.parse("2026-11-09T12:00:00Z"), tool_health: health } });
const oHealth = (outcomes?: Record<string, number>) => ({ agent: { id: "main", model: "m" }, tool: "Bash", calls: 14, failures: 4, errors: 3, denials: 1,
  classes: { "error/Bash": 3, "denied/read-clamp": 1 }, ...(outcomes ? { outcomes } : {}) });
const O_NOW = Date.parse("2026-11-09T23:00:00Z"), O_Q = new URLSearchParams({ since: "2026-11-09" });
test("outcome-partition-sums-to-calls-across-the-rollup", () => {
  const r = rollupToolHealth([oRow("s1", 3, [oHealth(OUTC)]), oRow("s2", 3, [oHealth(OUTC)])], [], O_Q, O_NOW);
  const bash = r.tools.find((t: any) => t.tool === "Bash");
  expect(bash.outcomes).toEqual({ ok: 10, ok_blocked: 2, error: 6, denied: 2, no_verdict: 2, interrupted: 4, unknown: 2 });
  expect(Object.values(bash.outcomes as Record<string, number>).reduce((a, b) => a + b, 0)).toBe(bash.calls);
  expect(r.outcomes).toEqual(bash.outcomes);
  expect(r.outcome_coverage).toEqual({ sessions: 2, with_partition: 2, without_partition: 0, comparable: true });
  expect(r.definitions).toEqual({ digest_v: { "3": 2 } });
  expect(bash).toMatchObject({ retry_known: bash.known, retry_changed_or_stopped: bash.recovered });
});
test("outcome-partition-legacy-rows-are-unknown-not-zero", () => {
  const r = rollupToolHealth([oRow("s1", 3, [oHealth(OUTC)]), oRow("s2", 2, [oHealth()])], [], O_Q, O_NOW);
  const bash = r.tools.find((t: any) => t.tool === "Bash");
  expect(bash.outcomes).toBeNull();
  expect(r.outcomes).toBeNull();
  expect(r.outcome_coverage).toEqual({ sessions: 2, with_partition: 1, without_partition: 1, comparable: false });
  expect(r.definitions).toEqual({ digest_v: { "2": 1, "3": 1 } });
  expect(bash.failures).toBe(8);
});
test("outcome-partition-a-row-whose-outcomes-do-not-sum-is-not-counted", () => {
  const r = rollupToolHealth([oRow("s1", 3, [oHealth({ ...OUTC, ok: 99 })])], [], O_Q, O_NOW);
  expect(r.tools.find((t: any) => t.tool === "Bash").outcomes).toBeNull();
  expect(r.outcome_coverage.comparable).toBe(false);
});
test("outcome-partition-the-daily-record-carries-it", () => {
  const rec = buildRecord(rollupToolHealth([oRow("s1", 3, [oHealth(OUTC)])], [], O_Q, O_NOW), { day: "2026-11-09" }) as any;
  expect(rec.config.count_definition_version).toBe(2);
  expect(rec.meta.record_version).toBe(2);
  expect(rec.cases["tool:Bash"]).toMatchObject(Object.fromEntries(Object.entries(OUTC).map(([k, v]) => [`outcome_${k}`, v])));
  expect(rec.metrics["outcome.no_verdict"]).toBe(1);
  expect(rec.metrics["tool.Bash.outcome.interrupted"]).toBe(2);
  const legacy = buildRecord(rollupToolHealth([oRow("s2", 2, [oHealth()])], [], O_Q, O_NOW), { day: "2026-11-09" }) as any;
  expect(legacy.cases["tool:Bash"].outcome_no_verdict).toBeNull();
  expect(legacy.metrics["outcome.no_verdict"]).toBeNull();
  expect(legacy.meta.audit.missing_sources).toContain("outcome partition");
});
test("outcome-partition-the-page-shows-not-run-and-changed-or-stopped", async () => {
  const html = await page(rollupToolHealth([oRow("s1", 3, [oHealth(OUTC)])], [], O_Q, O_NOW));
  const note = (/<p class="sub" data-note="outcomes">([^<]*)</.exec(html) || [])[1] || "";
  expect(note).toContain("1 not run (no verdict)");
  expect(note).toContain("2 interrupted");
  expect(note).toContain("1 no result");
  expect(note).toContain("3 tool errors");
  expect(html).toContain("Changed/stopped after refusal");
  expect(html).not.toContain(">Recovery<");
  const legacy = await page(rollupToolHealth([oRow("s2", 2, [oHealth()])], [], O_Q, O_NOW));
  expect((/<p class="sub" data-note="outcomes">([^<]*)</.exec(legacy) || [])[1]).toContain("not recorded for 1 of 1 sessions");
});

const pRow = (tf?: any[]) => { const r: any = bEval(9, [bTool("Bash", 10, { "error/Bash": 2 })]); if (tf) r.meta.tool_failures = tf; return r; };
const pFail = (cls: string, count: number) => ({ agent, class: cls, failure: cls.split("/")[0], count, recovered: null, identical_retry: null, first_ts: null, last_ts: null, tool_call_ids: [] });
test("paired-snapshot-the-eval-row-failures-win-over-the-ledger", () => {
  const ledger = [bFail(9, "error/Bash", 2), bFail(9, "error/TaskStop", 1)];
  const d = roll([pRow([pFail("error/Bash", 2)])], ledger);
  expect(d.class_counts["error/TaskStop"]).toBeUndefined();
  expect(d.class_counts["error/Bash"]).toBe(2);
});
test("paired-snapshot-an-empty-list-is-authoritative-absence", () => {
  const d = roll([pRow([])], [bFail(9, "error/Bash", 2)]);
  expect(d.class_counts["error/Bash"]).toBeUndefined();
});
test("paired-snapshot-a-row-without-the-field-falls-back-to-the-ledger", () => {
  const d = roll([pRow()], [bFail(9, "error/Bash", 2)]);
  expect(d.class_counts["error/Bash"]).toBe(2);
});

const J = "denied/block-read-secrets", JS = bSession(7);
const jIds = Array.from({ length: 10 }, (_, i) => `toolu_J${i}`);
const jTool = (ids: string[], omitted = 0) => ({ ...bTool("Read", 12, { [J]: ids.length + omitted }), denied_calls: ids.map((id) => [id, J, Date.parse("2026-10-28T10:30:00Z")]), denied_calls_captured: ids.length, denied_calls_omitted: omitted });
const jChain = (ids: string[], session = JS) => ({ skip: { state: "ok", rows: [] }, run: { state: "ok", rows: ids.map((id, i) => runRow(i + 1, [runMember()], { callId: id, session, invocation: INV(i + 1) })) } });
test("evidence-join-ten-refusals-with-ten-chain-rows-show-ten-reasons", () => {
  const d = roll([bEval(7, [jTool(jIds)])], [bFail(7, J, 10, jIds.slice(0, 5), ["2026-10-28T10:30:00Z", "2026-10-28T10:31:00Z"])], { eligible: { "block-read-secrets": ["Read"] }, chain: jChain(jIds) });
  expect(guardOf(d, J).reason_gap).toMatchObject({ refused: 10, with_reason: 10, not_established: 0, not_joinable: 0 });
});
test("evidence-join-a-reused-call-id-in-another-session-does-not-match", () => {
  const d = roll([bEval(7, [jTool(["toolu_R1"])])], [bFail(7, J, 1, ["toolu_R1"], ["2026-10-28T10:30:00Z", "2026-10-28T10:30:00Z"])], { eligible: { "block-read-secrets": ["Read"] }, chain: jChain(["toolu_R1"], bSession(8)) });
  expect(guardOf(d, J).reason_gap).toMatchObject({ refused: 1, with_reason: 0, not_established: 1, unmatched_chain: 1 });
});
test("evidence-join-a-capped-sample-is-not-joinable-not-a-missing-log-row", () => {
  const d = roll([bEval(7, [bTool("Read", 12, { [J]: 4 })])], [bFail(7, J, 4, ["toolu_J0", "toolu_J1"], ["2026-10-28T10:30:00Z", "2026-10-28T10:31:00Z"])], { eligible: { "block-read-secrets": ["Read"] }, chain: jChain(["toolu_J0"]) });
  const g = guardOf(d, J).reason_gap;
  expect(g).toMatchObject({ refused: 4, with_reason: 1, not_established: 1, not_joinable: 2 });
  expect(g.with_reason + g.before_reasons_logged + g.not_established + g.not_joinable).toBe(g.refused);
  const t = roll([bEval(7, [jTool(jIds.slice(0, 3), 7)])], [bFail(7, J, 10, jIds.slice(0, 3), ["2026-10-28T10:30:00Z", "2026-10-28T10:31:00Z"])], { eligible: { "block-read-secrets": ["Read"] }, chain: jChain(jIds) });
  expect(guardOf(t, J).reason_gap).toMatchObject({ refused: 10, with_reason: 3, not_joinable: 7 });
  expect(t.coverage.evidence).toMatchObject({ denied_calls_captured: 3, denied_calls_omitted: 7 });
});
test("evidence-join-a-duplicate-denied-call-tuple-counts-once", () => {
  const tool = { ...jTool(["toolu_D1"]), denied_calls: [["toolu_D1", J, 1], ["toolu_D1", J, 1]] };
  const d = roll([bEval(7, [tool])], [bFail(7, J, 1, ["toolu_D1"], ["2026-10-28T10:30:00Z", "2026-10-28T10:30:00Z"])], { eligible: { "block-read-secrets": ["Read"] }, chain: jChain(["toolu_D1"]) });
  expect(guardOf(d, J).reason_gap).toMatchObject({ refused: 1, with_reason: 1 });
});
test("source-coverage-names-the-measured-population-and-what-is-not-integrated", async () => {
  const d = roll([bEval(7, [jTool(jIds)])], [], {});
  expect(d.coverage.population).toBe("ingested Claude Code journal attempts");
  expect(d.coverage.not_integrated).toEqual({ codex: { calls: null, rate: null }, t3: { calls: null, rate: null } });
  expect(d.coverage.newest_session_ts).toBe("2026-10-28T12:00:00.000Z");
  const html = await page(d);
  const note = (/<p class="sub" data-note="coverage">([^<]*)</.exec(html) || [])[1] || "";
  expect(note).toContain("ingested Claude Code journal attempts");
  expect(note).toContain("native Codex and T3 not integrated");
});

const FP_FX = resolve(import.meta.dir, "../../eval/worker-digest/fixtures/guard-fp");
const fpWindow = { firstDay: "2026-12-01", lastDay: "2026-12-01", logs: [join(FP_FX, "fp-fixture-runs.jsonl")] };
const fpGuards = (r: any) => Object.fromEntries(r.guards.map((g: any) => [g.member, g]));
const fpFixture = () => guardFpFromLogs({ HOME: tmpdir(), CLAUDE_CONFIG_DIR: FP_FX }, null, fpWindow);

test("guard false-positive signals: the fixture log and transcript give the exact per-guard numbers", () => {
  const r = fpFixture();
  expect(r).toMatchObject({ state: "ok", denies: 4, joined: 3, sessions: 2, transcripts: 1, reaction_window: 6 });
  const g = fpGuards(r);
  expect(g["block-edit-live-settings.sh"]).toMatchObject({ refusals: 3, joined: 3, reached_anyway: 2, reshaped: 1, switched_tool: 1, stopped: 1,
    reaction_tokens: 29, reaction_cache_read_tokens: 660, bash_joined: 2, no_write_verb: 1, no_write_verb_rate: 0.5, verdict: "keep" });
  expect(g["block-edit-live-settings.sh"].reached_anyway_rate).toBeCloseTo(2 / 3, 10);
  expect(g["guard-pr-check-literal.sh"]).toMatchObject({ refusals: 1, joined: 1, reached_anyway: 1, reshaped: 1, reaction_tokens: 10, reaction_cache_read_tokens: 200, bash_joined: 1, no_write_verb: 0, no_write_verb_rate: 0 });
  expect(g["guard-bus-store.sh"]).toMatchObject({ refusals: 1, joined: 0, reached_anyway_rate: null, no_write_verb_rate: null });
  expect(g["read-clamp.sh"]).toBeUndefined();
});

test("guard false-positive signals: a broken callId join leaves every refusal unmatched", () => {
  const dir = mkdtempSync(join(tmpdir(), "guard-fp-")); dirs.push(dir);
  const proj = join(dir, "projects", "-proj"); mkdirSync(proj, { recursive: true });
  writeFileSync(join(proj, "sess-fp.jsonl"), readFileSync(join(FP_FX, "projects", "-proj", "sess-fp.jsonl"), "utf8").replaceAll("toolu_", "other_"));
  const r = guardFpFromLogs({ HOME: dir, CLAUDE_CONFIG_DIR: dir }, null, fpWindow);
  expect(r.joined).toBe(0);
  expect(r.guards.every((g: any) => g.joined === 0 && g.reached_anyway_rate === null)).toBe(true);
});

function fpTranscript(lines: any[]) {
  const dir = mkdtempSync(join(tmpdir(), "guard-fp-")); dirs.push(dir);
  const proj = join(dir, "projects", "-proj"); mkdirSync(proj, { recursive: true });
  writeFileSync(join(proj, "sess-fp.jsonl"), lines.map((l) => JSON.stringify(l)).join("\n") + "\n");
  return dir;
}
const fpUse = (id: string, mid: string, command: string) => ({ type: "assistant", message: { id: mid, usage: { output_tokens: 1 }, content: [{ type: "tool_use", id, name: "Bash", input: { command } }] } });
const fpResult = (id: string, over: any = {}) => ({ type: "user", message: { content: [{ type: "tool_result", tool_use_id: id, content: "ok", ...over }] } });
const fpRun = (dir: string) => guardFpFromLogs({ HOME: dir, CLAUDE_CONFIG_DIR: dir }, null, fpWindow).guards.find((g: any) => g.member === "block-edit-live-settings.sh");

test("a later call with no recorded result, or one issued in the refused call's own message, is not a reaction", () => {
  const cmd = "sed -i s/foo/bar/ /home/u/.claude/settings.json";
  const refused = [fpUse("toolu_A", "m1", cmd), fpResult("toolu_A", { is_error: true, content: "PreToolUse:Bash hook error: blocked" })];
  expect(fpRun(fpTranscript([...refused, fpUse("toolu_A2", "m2", cmd)]))).toMatchObject({ joined: 1, reached_anyway: 0, stopped: 1 });
  expect(fpRun(fpTranscript([...refused, fpUse("toolu_A2", "m2", cmd), fpResult("toolu_A2")]))).toMatchObject({ reached_anyway: 1 });
  expect(fpRun(fpTranscript([fpUse("toolu_A", "m1", cmd), fpUse("toolu_A2", "m1", cmd), fpResult("toolu_A", { is_error: true, content: "PreToolUse:Bash hook error: blocked" }), fpResult("toolu_A2")]))).toMatchObject({ reached_anyway: 0, stopped: 1 });
});

test("a missing or unreadable log set reads absent, and a write guard with no matched Bash call is never harmful", () => {
  expect(guardFpFromLogs({ HOME: tmpdir(), CLAUDE_CONFIG_DIR: tmpdir() }, null, { ...fpWindow, logs: [join(tmpdir(), "no-such-hook-runs.jsonl")] })).toEqual({ state: "absent", logs_unreadable: 0 });
  expect(guardFpFromLogs({ HOME: tmpdir(), CLAUDE_CONFIG_DIR: tmpdir() }, null, { ...fpWindow, logs: [tmpdir()] })).toEqual({ state: "absent", logs_unreadable: 1 });
  const bare = { refusals: 500, joined: 480, reached_anyway_rate: 0.6, no_write_verb_rate: null };
  expect(guardVerdict({ ...bare, member: "block-edit-live-settings.sh" })).toBe("keep");
  expect(guardVerdict({ ...bare, member: "block-tail-pipe-on-gates.sh" })).toBe("harmful");
});

test("a guard that fires often and mostly changes nothing is harmful, anything under the thresholds is keep", () => {
  const row = (over: any) => ({ refusals: 500, joined: 480, reached_anyway_rate: 0.6, no_write_verb_rate: null, ...over });
  expect(guardVerdict(row({}))).toBe("harmful");
  expect(guardVerdict(row({ refusals: 99 }))).toBe("keep");
  expect(guardVerdict(row({ joined: 29 }))).toBe("keep");
  expect(guardVerdict(row({ reached_anyway_rate: 0.39 }))).toBe("keep");
  expect(guardVerdict(row({ no_write_verb_rate: 0.1 }))).toBe("keep");
  expect(guardVerdict(row({ no_write_verb_rate: 0.8 }))).toBe("harmful");
  expect(GUARD_FP_VERDICT).toEqual({ minRefusals: 100, minJoined: 30, minReachedAnywayRate: 0.4, minNoWriteVerbRate: 0.4 });
});

test("chain logs also come from every T3 worktree, and one call seen in two logs counts once", () => {
  const env: any = seed(), repo = join(env.HOME, "repo");
  const put = (dir: string, rows: any[]) => { mkdirSync(dir, { recursive: true }); writeFileSync(join(dir, "hook-runs.jsonl"), rows.map((r) => JSON.stringify(r)).join("\n") + "\n"); };
  put(join(repo, ".claude", "logs"), [runRow(1, [runMember()])]);
  put(join(env.HOME, ".t3", "worktrees", "proj", "wt-a", ".claude", "logs"), [runRow(1, [runMember()]), runRow(2, [runMember()])]);
  put(join(env.HOME, ".t3", "worktrees", "proj", "wt-b", ".claude", "logs"), [runRow(3, [runMember()])]);
  const chain = (sources as any).readToolHealth(env, new URLSearchParams(), B_NOW, { rtk: () => ({ state: "absent" }), repoRoot: repo }).chain;
  expect(chain).toMatchObject({ sources: { run: { files: 3 } }, denials: 3 });
  expect(chain.audit.duplicates).toBe(1);
});

test("the page shows each guard's refusals, reached-anyway, no-write-verb, reaction tokens and verdict", async () => {
  const fp = fpFixture();
  const html = await page(roll([bEval(1, [bTool("Read", 5, {})])], [], { guardFp: () => fp }));
  const row = Object.fromEntries(cells(html, "data-guard-fp").map(([k, c]: any) => [k, c]));
  expect(row["block-edit-live-settings.sh"]).toEqual(["block-edit-live-settings", "3", "3", "66.7%", "50.0%", "29 (+660 cache reads)", "Keep (too few matched to judge)"]);
  expect(row["guard-bus-store.sh"].slice(1, 6)).toEqual(["1", "0", "—", "—", "0 (+0 cache reads)"]);
  const absent = await page(roll([bEval(1, [bTool("Read", 5, {})])], [], { guardFp: () => ({ state: "absent" }) }));
  expect(absent).toContain('data-guard-fp-state="absent"');
});

const tworlds: TelemetryWorld[] = [];
afterEach(() => { for (const w of tworlds.splice(0)) w.cleanup(); });
function evalWorld() {
  const w = telemetryWorld();
  tworlds.push(w);
  w.seedT3();
  w.writeEvals([bEval(1, [bTool("Bash", 10, { "denied/read-clamp": 2 })]), bEval(2, [bTool("Read", 5)]), bEval(1, [bTool("Bash", 10, { "denied/read-clamp": 2 })], { status: "partial" })]);
  return w;
}
const readAt = (env: object, now = B_NOW) => (sources as any).readToolHealth(env, new URLSearchParams(), now, { rtk: () => ({ state: "absent" }) });

test("I4/I5/I10 telemetry mode: the tool-health rollup from the store equals the raw ledger rollup and is the same after the ledger is deleted", () => {
  const w = evalWorld();
  const expected = readAt(w.legacy());
  expect(expected.state).toBe("ok");
  expect(expected.tools.map((t: any) => t.tool).sort()).toEqual(["Bash", "Read"]);
  w.ingestT3(); w.ingestLedgers();
  rmSync(w.files.evals);
  const { telemetry, ...actual } = readAt(w.env, B_NOW);
  expect(actual).toEqual(expected);
  expect(telemetry).toMatchObject({ mode: "telemetry", ledgers: { "eval-runs": { state: "ok" } } });
  expect(readAt(w.legacy()).state).toBe("absent");
});

test("I4/I10 telemetry mode: a missing store is absent data with a missing indicator, no store is created and the raw ledger is not read", () => {
  const w = evalWorld();
  const data = readAt(w.env);
  expect(data).toMatchObject({ state: "absent", tools: [], telemetry: { mode: "telemetry", state: "missing", ledgers: { "eval-runs": { state: "missing" } } } });
  expect(w.storeCreated()).toBe(false);
  expect(readAt(w.legacy()).state).toBe("ok");
});

test("I10 telemetry mode: the page says whether the store is current, stale, incomplete or missing, and says nothing in the legacy mode", async () => {
  const data = roll([bEval(1, [bTool("Read", 5, {})])], []);
  const said = async (state: string) => (await page({ ...data, telemetry: { mode: "telemetry", state, t3: { state, at: "2026-12-10T12:00:00.000Z" }, ledgers: {} } })).match(/data-note="telemetry">([^<]*)</)?.[1];
  expect(await said("ok")).toBe("Telemetry store: current, oldest ingest 2026-12-10 12:00:00 UTC.");
  expect(await said("stale")).toContain("stale");
  expect(await said("incomplete")).toContain("incomplete");
  expect(await said("missing")).toBe("Telemetry store: missing, so its rows are not shown, oldest ingest 2026-12-10 12:00:00 UTC.");
  expect(await page(data)).not.toContain('data-note="telemetry"');
});

test("I10 telemetry mode: leg rows stored before the upgrade read as incomplete, never as current", () => {
  const w = evalWorld();
  w.ingestT3(); w.ingestLedgers();
  w.amend("UPDATE jsonl_occurrence_facts SET data_json=json_remove(data_json,'$.row') WHERE ledger_id='eval-runs'");
  expect(readAt(w.env)).toMatchObject({ tools: [], telemetry: { state: "incomplete", ledgers: { "eval-runs": { state: "incomplete", reason: "rows-need-reingest" } } } });
});

test("I10 telemetry mode: capped leg rows are counted and the page says so", async () => {
  const w = evalWorld();
  w.ingestT3(); w.ingestLedgers();
  w.amend("UPDATE jsonl_occurrence_facts SET data_json=json_set(data_json,'$.truncated',json('true')) WHERE ledger_id='eval-runs'");
  const data = readAt(w.env);
  expect(data.telemetry.truncated).toBe(3);
  expect(await page(data)).toContain("3 stored rows were capped, so their counts are partial");
});

test("I10 telemetry mode: a missing store keeps its indicator on the page while the KPIs stay unknown", async () => {
  const w = evalWorld();
  const html = await page(readAt(w.env));
  expect(html).toContain("Telemetry store: missing, so its rows are not shown.");
  expect(html).not.toContain("Try the 30-day window");
});

test("I10 telemetry mode: a stale ledger keeps its rows and says stale; an incomplete one withholds them and says incomplete", () => {
  const w = evalWorld();
  w.ingestT3(); w.ingestLedgers();
  const expected = readAt(w.legacy());
  w.amend("UPDATE jsonl_ingest_cursors SET ingested_at='2026-10-28T20:00:00.000Z'");
  w.amend("UPDATE t3_source_state SET canary_at='2026-10-28T20:00:00.000Z', canary_due_at=1");
  const stale = readAt(w.env, B_NOW);
  expect(stale.telemetry).toMatchObject({ state: "stale", ledgers: { "eval-runs": { state: "stale" } } });
  expect(expected.tools.length).toBeGreaterThan(0);
  expect(stale.tools).toEqual(expected.tools);
  w.amend("UPDATE jsonl_ingest_cursors SET complete=0");
  expect(readAt(w.env)).toMatchObject({ state: "absent", tools: [], telemetry: { state: "incomplete", ledgers: { "eval-runs": { state: "incomplete" } } } });
});

test("telemetry mode: an ingest landing after the caller read its T3 rows cannot make the banner describe rows the response never used", async () => {
  const w = evalWorld();
  w.ingestT3(); w.ingestLedgers();
  const now = Date.now();
  const callerRows = await readT3ToolRowsAsync(w.env);
  const run = () => (sources as any).readToolHealth(w.env, new URLSearchParams(), now, { rtk: () => ({ state: "absent" }), t3: callerRows });
  const before = run();
  const src = new Database(w.files.source);
  src.exec(`INSERT INTO orchestration_v2_projection_turn_items VALUES('k','t',NULL,'pt',3,'command_execution','completed','${new Date().toISOString()}','{}');
    INSERT INTO orchestration_events(sequence,event_id,event_type,stream_id) VALUES(2,'e2','turn-item.updated','t'); UPDATE orchestration_v2_projection_metadata SET last_sequence=2;
    UPDATE orchestration_v2_projection_thread_item_counts SET item_count=3`);
  src.close();
  w.ingestT3();
  const ingested = (readStoreCoverage(w.env) as any).t3.ingested_at;
  expect(ingested).not.toBe(before.telemetry.t3.ingested_at);
  const after = run();
  expect(after.coverage.t3.calls).toBe(before.coverage.t3.calls + 1);
  expect(after.telemetry.t3.ingested_at).toBe(ingested);
});

function chainRepo() {
  const home = mkdtempSync(join(tmpdir(), "tool-health-chain-")); dirs.push(home);
  const repo = join(home, "repo");
  const env: Record<string, string> = { HOME: home };
  const logs = (name: string) => { const d = name ? join(repo, ".claude", "worktrees", name, ".claude", "logs") : join(repo, ".claude", "logs"); mkdirSync(d, { recursive: true }); return d; };
  return { home, repo, env, logs };
}
const jsonl = (rows: any[]) => rows.map((r) => (typeof r === "string" ? r : JSON.stringify(r))).join("\n") + "\n";
const WINDOW = chainWindow(new URLSearchParams(), B_NOW);
const rolled = (chain: any) => rollupChain(chain, WINDOW) as any;
function plainRead(paths: { skip: string[]; run: string[] }) {
  const source = (files: string[]) => {
    const rows: any[] = [];
    let malformed = 0, found = 0;
    for (const file of files) {
      if (!existsSync(file)) continue;
      found++;
      for (const line of readFileSync(file, "utf8").split("\n")) {
        if (!line.trim()) continue;
        try { rows.push(JSON.parse(line)); } catch { malformed++; }
      }
    }
    return { state: found ? "ok" : "absent", rows, malformed, files: found };
  };
  return rolled({ skip: source(paths.skip), run: source(paths.run) });
}
const matchesPlain = (chain: any, w: ReturnType<typeof chainRepo>) => expect(rolled(chain)).toEqual(plainRead(chainLogPaths(w.env, w.repo)));

test("a log past 16 MiB is read from its first row, and the answer matches a plain full-file read", async () => {
  const w = chainRepo(), dir = w.logs("");
  const filler = JSON.stringify(skipRow(9, { origin: "test", toolCall: "x".repeat(4000) }));
  writeFileSync(join(dir, "hook-chain-skips.jsonl"), jsonl([skipRow(1), ...Array(4400).fill(filler), skipRow(2)]));
  writeFileSync(join(dir, "hook-runs.jsonl"), jsonl([runRow(3, [runMember({ denyLine: "é".repeat(400) })]), runRow(3, [runMember()]), runRow(4, [runMember({ outcome: "allow" })]), runRow(5, [], { origin: "test" }), runRow(6, [], { event: "SessionStart" }), "{not json"]));
  expect(statSync(join(dir, "hook-chain-skips.jsonl")).size).toBeGreaterThan(16 * 1024 * 1024);
  const full = await createChainReader().read(w.env, w.repo, WINDOW);
  expect(rolled(full).events_total).toBe(3);
  expect(rolled(full).audit).toMatchObject({ excluded_fixture: 4401, duplicates: 1, malformed: 1, non_tool: 1 });
  expect(Array.from(rolled(full).events.find((e: any) => e.call_id === "toolu_C3").deny_line as string)).toHaveLength(240);
  matchesPlain(full, w);
  matchesPlain(readChainLogs(w.env, w.repo, WINDOW), w);
});

test("a warm read reuses the cached answer in under 10 ms and concurrent cold reads share one scan per file", async () => {
  const w = chainRepo();
  writeFileSync(join(w.logs(""), "hook-chain-skips.jsonl"), jsonl([skipRow(1)]));
  writeFileSync(join(w.logs("a"), "hook-runs.jsonl"), jsonl(Array.from({ length: 3000 }, (_, i) => runRow(100 + i, [runMember()]))));
  const reader = createChainReader();
  const cold = await Promise.all(Array.from({ length: 5 }, () => reader.read(w.env, w.repo, WINDOW)));
  expect(reader.stats().scans).toBe(2);
  expect(new Set(cold).size).toBe(1);
  const times: number[] = [];
  for (let i = 0; i < 5; i++) { const at = performance.now(); expect(await reader.read(w.env, w.repo, WINDOW)).toBe(cold[0]); times.push(performance.now() - at); }
  expect(times.sort((a, b) => a - b)[2]).toBeLessThan(10);
  expect(reader.stats().scans).toBe(2);
});

test("the per-file cache holds at most 256 entries and stays under its byte cap across repeated reads", async () => {
  const w = chainRepo();
  for (let i = 0; i < 300; i++) writeFileSync(join(w.logs(`w${i}`), "hook-runs.jsonl"), jsonl([runRow(i, [runMember()])]));
  const reader = createChainReader();
  expect(rolled(await reader.read(w.env, w.repo, WINDOW)).events_total).toBe(300);
  expect(reader.stats()).toMatchObject({ entries: 256, maxEntries: 256 });
  const small = createChainReader({ maxBytes: 20_000 });
  for (let i = 0; i < 3; i++) {
    writeFileSync(join(w.logs("w0"), "hook-runs.jsonl"), jsonl([runRow(1000 + i, [runMember()])]));
    expect(rolled(await small.read(w.env, w.repo, WINDOW)).events_total).toBe(300);
    const s = small.stats();
    expect(s.bytes).toBeLessThanOrEqual(20_000);
    expect(s.entries).toBeGreaterThan(0);
    expect(s.entries).toBeLessThan(300);
  }
});

test("append, a partial last line, bad UTF-8, truncation, rotation and replacement each read like the file on disk", async () => {
  const w = chainRepo(), dir = w.logs(""), run = join(dir, "hook-runs.jsonl"), reader = createChainReader();
  const next = async (n: number) => { const chain = await reader.read(w.env, w.repo, WINDOW); matchesPlain(chain, w); expect(rolled(chain).events_total).toBe(n); return rolled(chain); };
  writeFileSync(run, jsonl([runRow(1, [runMember()]), runRow(2, [runMember()])]));
  await next(2);
  appendFileSync(run, JSON.stringify(runRow(3, [runMember()])).slice(0, 40));
  expect((await next(2)).audit.malformed).toBe(1);
  appendFileSync(run, JSON.stringify(runRow(3, [runMember()])).slice(40) + "\n");
  expect((await next(3)).audit.malformed).toBe(0);
  appendFileSync(run, Buffer.concat([Buffer.from([0xff, 0xfe, 0x0a]), Buffer.from(jsonl([runRow(4, [runMember()])]))]));
  expect((await next(4)).audit.malformed).toBe(1);
  truncateSync(run, Buffer.byteLength(jsonl([runRow(1, [runMember()])])));
  await next(1);
  renameSync(run, `${run}.1`);
  writeFileSync(run, jsonl([runRow(5, [runMember()])]));
  await next(1);
  writeFileSync(`${run}.new`, jsonl([runRow(6, [runMember()])]));
  renameSync(`${run}.new`, run);
  expect((await next(1)).events[0].call_id).toBe("toolu_C6");
});

test("a log that was read and is gone, or cannot be read, stays visible", async () => {
  const w = chainRepo(), reader = createChainReader();
  const skip = join(w.logs("a"), "hook-chain-skips.jsonl");
  writeFileSync(skip, jsonl([skipRow(1)]));
  writeFileSync(join(w.logs(""), "hook-chain-skips.jsonl"), jsonl([skipRow(3)]));
  writeFileSync(join(w.logs(""), "hook-runs.jsonl"), jsonl([runRow(2, [runMember()])]));
  expect(rolled(await reader.read(w.env, w.repo, WINDOW)).state).toBe("ok");
  rmSync(join(w.repo, ".claude", "worktrees", "a"), { recursive: true });
  const gone = rolled(await reader.read(w.env, w.repo, WINDOW));
  expect(gone).toMatchObject({ state: "partial", events_total: 2 });
  expect(gone.sources.skip.missing).toBe(1);
  if (process.getuid?.() === 0) return;
  chmodSync(join(w.logs(""), "hook-runs.jsonl"), 0o000);
  try { expect(rolled(await reader.read(w.env, w.repo, WINDOW)).sources.run.state).toBe("error"); }
  finally { chmodSync(join(w.logs(""), "hook-runs.jsonl"), 0o644); }
});

test("the route answers with the full chain history", async () => {
  const w = chainRepo(), token = "c".repeat(64);
  writeFileSync(join(w.logs(""), "hook-runs.jsonl"), jsonl([runRow(1, [runMember()]), runRow(2, [runMember()])]));
  const s = startServer({ onIdle: () => {}, port: 0, token, now: () => B_NOW, env: { PATH: process.env.PATH, HIMMEL_REPO: w.repo, CONFIG_UI_HIMMELCTL: join(import.meta.dir, "stub-himmelctl.js"), ...w.env } });
  try {
    const res = await fetch(`http://127.0.0.1:${s.port}/api/tool-health`, { headers: { "X-Himmel-Token": token } });
    expect(res.status).toBe(200);
    expect(((await res.json()) as any).chain).toMatchObject({ events_total: 2, invocations: 2, sources: { run: { files: 1, truncated: false } } });
  } finally { s.stop(); }
});
