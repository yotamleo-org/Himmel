// The Cost page's data module (cost.ts) and browser half (public/cost.js): phase-cost rows in, one page model out, each
// phase row opening to the parts it is made of. A part no record splits says "not countable yet"; it never gets a number.
import { test, expect, afterEach } from "bun:test";
import { spawnSync } from "node:child_process";
import { appendFileSync, chmodSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, utimesSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { Database } from "bun:sqlite";
import { TOO_HIGH, buildCostModel, buildFableByLogin, buildT3Section, buildLoginWeeks, buildRouteSection, readCost, readRouteCalls, readCostAsync, readPhaseCostRows, readRouteLedger, readRouteLedgerAsync, readT3Turns, readT3TurnsAsync, ledgerReads, t3Reads, storeScans, type LedgerRow, type PhaseCostRow, type RouteCallRow } from "../cost";
import { mountCost, renderCost } from "../public/cost.js";
import { telemetryWorld, type TelemetryWorld } from "./telemetry-fixture";

const cleanups: (() => void)[] = [];
afterEach(() => { while (cleanups.length) cleanups.pop()!(); });

const DAY = "2026-11-04";
const READER = join(import.meta.dir, "..", "..", "usage", "usage-read.sh");
const row = (o: Partial<PhaseCostRow> & { phase: string; usd: number | null }): PhaseCostRow => ({
  kind: "phase-cost", day: DAY, session: "s", parent: null, lane: "claude", class: "worker", model: "claude-sonnet-5-5",
  phase_rule: "v1", calls: 1, in: 100, out: 10, cache_read: 1000, cc_5m: 0, cc_1h: 0, mark: "derived", ...o,
});
const ROWS: PhaseCostRow[] = [
  row({ session: "w1", phase: "build", usd: 10 }), row({ session: "w1", phase: "agent", class: "subagent", usd: 4 }),
  row({ session: "w1", phase: "boot", usd: 1, model: "claude-opus-5-5" }),
  row({ session: "c1", phase: "chief-turns", class: "chief", usd: 20, mark: "counted" }),
  row({ session: "b1", phase: "chief-turns", class: "brief-drafter", usd: 5, mark: "counted" }),
  row({ session: "h1", phase: "chief-turns", class: "subagent", parent: "c1", usd: 3, mark: "counted" }),
  row({ session: "j1", phase: "judge", class: "judge", usd: 6, mark: "counted" }),
  row({ session: "w1", phase: "review", usd: 4, model: "claude-opus-5-5,ACME-9260-x" }),
  row({ session: "w1", phase: "tests", usd: null, mark: "unpriced", model: "gpt-9-unknown" }),
  row({ session: "w0", phase: "build", usd: 99, day: "2026-11-03" }),
];

test("cost counts sessions with unknown roles once, even across phases", () => {
  const unknown = row({ session: "a", class: "unknown", phase: "boot", usd: 1 });
  const rows = [unknown, { ...unknown, phase: "build" }, row({ session: "b", phase: "build", usd: 1 })];
  expect(renderCost(buildCostModel(rows))).not.toContain("Most session roles are unknown");
  rows.push({ ...unknown, session: "c" });
  expect(renderCost(buildCostModel(rows))).toContain("Most session roles are unknown (2 of 3)");
});

test("cost: phases come out biggest first with their share of the day, and the day's total is counted", () => {
  const m = buildCostModel(ROWS, DAY);
  expect(m.state).toBe("ok");
  expect(m.day).toBe(DAY);
  expect(m.days).toEqual(["2026-11-04", "2026-11-03"]);
  expect(m.usd).toBe(53);
  expect(m.phases.map((p) => [p.id, p.usd, p.share, p.mark])).toEqual([
    ["chief", 28, 52.8, "counted"], ["build", 15, 28.3, "derived"], ["judge", 6, 11.3, "counted"], ["review", 4, 7.5, "derived"], ["tests", null, null, "unpriced"],
  ]);
});

test("cost: a phase row opens to its parts; a part no record splits is 'not countable yet' with no number", () => {
  const m = buildCostModel(ROWS, DAY);
  const chief = m.phases.find((p) => p.id === "chief")!;
  expect(chief.parts.map((p) => [p.id, p.usd, p.share, p.mark])).toEqual([
    ["chief-sessions", 20, 71.4, "counted"], ["brief-drafting", 5, 17.9, "counted"], ["chief-helpers", 3, 10.7, "counted"], ["chief-steps", null, null, "nocount"],
  ]);
  expect(chief.made).toBe("chief sessions 20.0 · brief drafting 5.0 · chief helpers 3.0");
  expect(buildCostModel(ROWS, DAY).phases.find((p) => p.id === "build")!.parts.map((p) => [p.id, p.usd])).toEqual([["build-edit", 10], ["build-agent", 4], ["build-boot", 1]]);
  const judge = m.phases.find((p) => p.id === "judge")!;
  expect(judge.parts).toMatchObject([{ id: "judge-pr", usd: 6, share: 100, mark: "nocount" }]);
});

test("cost: a row with no price keeps its phase and says so; no dollar is invented for it", () => {
  const tests = buildCostModel(ROWS, DAY).phases.find((p) => p.id === "tests")!;
  expect(tests).toMatchObject({ usd: null, share: null, mark: "unpriced" });
  expect(tests.parts.every((p) => p.usd === null || p.mark === "nocount")).toBe(true);
});

test("cost: the day's total is counted only when every call is priced; a day with no priced call has no total, not $0", () => {
  expect(buildCostModel(ROWS, DAY)).toMatchObject({ usd: 53, mark: "unpriced" });
  expect(renderCost(buildCostModel(ROWS, DAY), { open: [] })).toContain("no price yet");
  const priced = buildCostModel(ROWS.filter((r) => r.phase !== "tests"), DAY);
  expect(priced).toMatchObject({ usd: 53, mark: "counted" });
  const none = buildCostModel([row({ phase: "build", usd: null, mark: "unpriced" })], DAY);
  expect(none).toMatchObject({ state: "ok", usd: null, mark: "unpriced" });
  expect(renderCost(none, { open: [] })).toContain("<span class=\"big\">— ");
});

test("cost: a day asked for that has no rows is that day with no data, never another day's costs", () => {
  const m = buildCostModel(ROWS, "2026-10-01");
  expect(m).toMatchObject({ state: "nodata", day: "2026-10-01", usd: null, phases: [] });
  expect(m.days).toEqual(["2026-11-04", "2026-11-03"]);
});

test("cost: no ticket key reaches the page model or the rendered page", () => {
  const m = buildCostModel(ROWS, DAY);
  expect(JSON.stringify(m)).not.toMatch(/[A-Z][A-Z0-9]*-\d+/);
  expect(m.models.map((x) => x.model)).toContain("claude-opus-5-5");
  const html = renderCost(m, { open: ["chief", "review"] });
  expect(html).not.toMatch(/[A-Z][A-Z0-9]*-\d+/);
  expect(html).not.toMatch(/mockup/i);
});

test("cost: the rendered table has every phase closed, and an open phase shows its parts", () => {
  const m = buildCostModel(ROWS, DAY);
  const closed = renderCost(m, { open: [] });
  expect(closed.match(/aria-expanded="false"/g)).toHaveLength(5);
  expect(closed).not.toContain("brief-drafter subagents");
  const open = renderCost(m, { open: ["chief"] });
  expect(open.match(/aria-expanded="true"/g)).toHaveLength(1);
  expect(open).toContain("brief-drafter subagents");
  expect(open).toContain("not countable yet");
});

test("cost: a click on a phase row opens it, a second click closes it", () => {
  const m = buildCostModel(ROWS, DAY);
  let click: (e: unknown) => void = () => {};
  const root = { innerHTML: "", querySelectorAll: () => [], addEventListener: (_t: string, f: (e: unknown) => void) => { click = f; } };
  mountCost(root, m);
  const on = (id: string) => click({ target: { closest: () => ({ getAttribute: () => id }) } });
  expect(root.innerHTML).not.toContain("brief-drafter subagents");
  on("chief");
  expect(root.innerHTML).toContain("brief-drafter subagents");
  on("chief");
  expect(root.innerHTML).not.toContain("brief-drafter subagents");
});

test("cost: a bar carries its share as data, and mounting the page gives it that width", () => {
  const m = buildCostModel(ROWS, DAY);
  const widths: Record<string, string>[] = [];
  let bars: { dataset: { w: string }; style: { setProperty: (k: string, v: string) => void } }[] = [];
  const root = {
    html: "", addEventListener() {},
    get innerHTML() { return this.html; },
    set innerHTML(html: string) {
      this.html = html;
      bars = [...html.matchAll(/class="bar" data-w="([^"]+)"/g)].map((x) => ({ dataset: { w: x[1] }, style: { setProperty: (k, v) => widths.push({ [k]: v }) } }));
    },
    querySelectorAll: (q: string) => (q === ".bar[data-w]" ? bars : []),
  };
  mountCost(root, m);
  expect(root.innerHTML).not.toContain("style=");
  expect(bars.length).toBeGreaterThan(0);
  expect(widths).toEqual(bars.map((b) => ({ width: `${b.dataset.w}%` })));
  expect(widths).toContainEqual({ width: "100.0%" });
});

test("cost: a row with a script tag in its model is shown as text", () => {
  const m = buildCostModel([row({ phase: "build", usd: 1, model: "<script>alert(1)</script>" })], DAY);
  expect(renderCost(m, { open: [] })).not.toContain("<script>");
});

test("cost: no rows is no data yet, never zeros", () => {
  const m = buildCostModel([], undefined);
  expect(m).toMatchObject({ state: "nodata", day: null, days: [], phases: [] });
  expect(renderCost(m, { open: [] })).toContain("no data yet");
});

test("cost: usage-read hands over the latest row per day, session and phase, and drops a closed (zero-call) one", () => {
  const dir = mkdtempSync(join(tmpdir(), "cost-"));
  cleanups.push(() => rmSync(dir, { recursive: true, force: true }));
  const store = join(dir, "usage");
  mkdirSync(store);
  const lines = [
    row({ session: "w1", phase: "build", usd: 1, calls: 1 }), row({ session: "w1", phase: "build", usd: 3, calls: 2 }),
    row({ session: "w1", phase: "boot", usd: 0, calls: 0 }), row({ session: "w2", phase: "build", usd: 5 }),
  ].map((r) => JSON.stringify(r));
  lines.splice(1, 0, JSON.stringify({ schema: 1, ticket: "ACME-1", totals: {} }));
  writeFileSync(join(store, "records.jsonl"), lines.join("\n") + "\n");
  const rows = readPhaseCostRows({ HIMMEL_USAGE_STORE: store, PATH: process.env.PATH });
  expect(rows.map((r) => [r.session, r.phase, r.usd])).toEqual([["w1", "build", 3], ["w2", "build", 5]]);
  expect(readPhaseCostRows({ HIMMEL_USAGE_STORE: join(dir, "absent"), PATH: process.env.PATH })).toEqual([]);
});

test("cost: a usage store that cannot be read is a failure, never an empty list", () => {
  const dir = mkdtempSync(join(tmpdir(), "cost-unreadable-"));
  cleanups.push(() => rmSync(dir, { recursive: true, force: true }));
  const read = () => readPhaseCostRows({ HIMMEL_USAGE_STORE: dir, PATH: process.env.PATH });
  const hot = join(dir, "records.jsonl");
  writeFileSync(hot, JSON.stringify(row({ session: "w1", phase: "build" })) + "\n");
  writeFileSync(`${hot}.g00000001-00000000-0000-0000-0000-000000000000.jsonl.zst`, "not an archive");
  expect(read).toThrow("usage store unreadable");
  rmSync(hot);
  expect(read).toThrow("usage store unreadable");
});

test("cost: no store says the usage store has not been built yet and names the command, never 'no data yet'", () => {
  const dir = mkdtempSync(join(tmpdir(), "cost-nostore-"));
  cleanups.push(() => rmSync(dir, { recursive: true, force: true }));
  const m = readCost({ HIMMEL_USAGE_STORE: join(dir, "absent"), PATH: process.env.PATH });
  expect(m).toMatchObject({ state: "nostore", usd: null, phases: [] });
  const html = renderCost(m, { open: [] });
  expect(html).toContain("the usage store has not been built yet");
  expect(html).toContain("scripts/usage/usage-compute.sh");
  expect(html).not.toContain("no data yet");
  expect(readCost({ HOME: join(dir, "home"), PATH: process.env.PATH }).state).toBe("nostore");
});

test("cost: a store with phase-cost rows gives the table", () => {
  const dir = mkdtempSync(join(tmpdir(), "cost-store-"));
  cleanups.push(() => rmSync(dir, { recursive: true, force: true }));
  const store = join(dir, "usage");
  mkdirSync(store);
  writeFileSync(join(store, "records.jsonl"), ROWS.map((r) => JSON.stringify(r)).join("\n") + "\n");
  const m = readCost({ HIMMEL_USAGE_STORE: store, PATH: process.env.PATH }, DAY);
  expect(m).toMatchObject({ state: "ok", day: DAY, usd: 53 });
  const html = renderCost(m, { open: [] });
  expect(html).toContain("Claude cost by phase, at list prices");
  expect(html).toContain("<table");
  expect(html).not.toContain("not been built");
});

test("cost: usage-read --phase-cost keeps one day with --day, every version with --all, and refuses --day alone or with --ticket", () => {
  const dir = mkdtempSync(join(tmpdir(), "cost-flags-"));
  cleanups.push(() => rmSync(dir, { recursive: true, force: true }));
  const store = join(dir, "usage");
  mkdirSync(store);
  const lines = [row({ phase: "build", usd: 1 }), row({ phase: "build", usd: 3, calls: 2 }), row({ phase: "build", usd: 7, day: "2026-11-03" })];
  writeFileSync(join(store, "records.jsonl"), lines.map((r) => JSON.stringify(r)).join("\n") + "\n");
  const read = (...args: string[]) => spawnSync("bash", [READER, "--store", store, ...args], { encoding: "utf8" });
  const usds = (args: string[]) => read(...args).stdout.trim().split("\n").map((l) => JSON.parse(l).usd);
  expect(usds(["--phase-cost", "--day", "2026-11-03"])).toEqual([7]);
  expect(usds(["--phase-cost", "--all"])).toEqual([1, 3, 7]);
  expect(usds(["--phase-cost"])).toEqual([7, 3]);
  expect(read("--day", DAY)).toMatchObject({ status: 1, stderr: expect.stringContaining("--day needs --phase-cost") });
  expect(read("--phase-cost", "--ticket", "ACME-1")).toMatchObject({ status: 1, stderr: expect.stringContaining("does not combine") });
});

const BASIS = "Claude transcript usage at list prices; not invoices. Native Codex and other provider stores are not included.";
const UNKNOWN = "Collection freshness and completeness unknown";

test("cost: basis is explicit in every state", () => {
  const dir = mkdtempSync(join(tmpdir(), "cost-basis-"));
  cleanups.push(() => rmSync(dir, { recursive: true, force: true }));
  const ok = buildCostModel(ROWS, DAY);
  const nodata = buildCostModel(ROWS, "2026-10-01");
  const empty = buildCostModel([], undefined);
  const nostore = readCost({ HIMMEL_USAGE_STORE: join(dir, "absent"), PATH: process.env.PATH });
  const other = { ...nodata, state: "error" } as unknown as typeof nodata;
  for (const m of [ok, nodata, empty, nostore, other]) {
    expect(m.basis).toBe(BASIS);
    expect(m.coverageNote).toBe(UNKNOWN);
    const html = renderCost(m, { open: [] });
    expect(html).toContain(BASIS);
    expect(html).toContain(UNKNOWN);
    expect(html).not.toMatch(/all[- ]provider|every provider|invoice(?:d| total)/i);
  }
});

test("cost: agent parts partition class and conserve total", () => {
  const sample = [
    row({ session: "w1", phase: "agent", class: "subagent", usd: 4, calls: 2 }), row({ session: "w1", phase: "agent", class: "worker", usd: 1, calls: 3 }),
    row({ session: "w2", phase: "agent", class: "other", usd: 2, calls: 5 }), row({ session: "w1", phase: "compaction", usd: 3, calls: 7 }),
  ];
  const m = buildCostModel(sample, DAY);
  const build = m.phases.find((p) => p.id === "build")!;
  expect(m).toMatchObject({ usd: 10, calls: 17 });
  expect(build).toMatchObject({ usd: 10 });
  expect(build.parts.map((p) => [p.id, p.usd]).sort()).toEqual([["build-agent", 4], ["build-agent-followup", 3], ["build-compaction", 3]]);
  expect(build.parts.reduce((a, p) => a + (p.usd ?? 0), 0)).toBe(build.usd);
});

test("cost: after-compaction label describes follow-up, and the build captions name child sessions apart from parent follow-ups", () => {
  const sample = [
    row({ phase: "agent", class: "subagent", usd: 4 }), row({ phase: "agent", class: "worker", usd: 1 }), row({ phase: "compaction", usd: 3 }),
  ];
  const html = renderCost(buildCostModel(sample, DAY), { open: ["build"] });
  expect(html).toContain("Build and other work");
  expect(html).toContain("Child sessions");
  expect(html).toContain("Parent follow-ups after delegation");
  expect(html).toContain("After compaction");
  expect(html).not.toContain("PR build");
  expect(html).not.toContain("worker subagents");
});

test("cost: before the first read lands the page says loading, and after a failed read it adds no 'no data yet' beside the failure note", () => {
  expect(renderCost(null, { open: [] })).toContain("loading");
  expect(renderCost(null, { open: [] })).not.toContain("no data yet");
  expect(renderCost(null, { open: [], err: true })).toBe("");
});

const T3_DAY = "2026-11-24";
type T3Turn = { thread: string; driver: string; model?: unknown; runModel?: unknown; session?: string; native?: string; at: string; usage?: Record<string, unknown>; live?: Record<string, unknown> };
function makeT3Home(turns: T3Turn[], titles: Record<string, string>, parent = tmpdir()): { home: string; env: Record<string, string | undefined> } {
  const dir = mkdtempSync(join(parent, "cost-t3-"));
  cleanups.push(() => rmSync(dir, { recursive: true, force: true }));
  mkdirSync(join(dir, "t3", "userdata"), { recursive: true });
  const db = new Database(join(dir, "t3", "userdata", "statev2.sqlite"));
  db.exec(`CREATE TABLE orchestration_v2_projection_provider_turns (provider_turn_id TEXT PRIMARY KEY, thread_id TEXT NOT NULL, provider_thread_id TEXT NOT NULL,
      node_id TEXT NOT NULL, run_attempt_id TEXT, ordinal INTEGER NOT NULL, status TEXT NOT NULL, started_at TEXT, completed_at TEXT, payload_json TEXT NOT NULL);
    CREATE TABLE orchestration_v2_projection_threads (thread_id TEXT PRIMARY KEY, project_id TEXT NOT NULL, title TEXT NOT NULL, default_provider TEXT NOT NULL,
      runtime_mode TEXT NOT NULL, interaction_mode TEXT NOT NULL, active_provider_thread_id TEXT, created_at TEXT NOT NULL, updated_at TEXT NOT NULL,
      archived_at TEXT, deleted_at TEXT, payload_json TEXT NOT NULL);
    CREATE TABLE orchestration_v2_projection_provider_threads (provider_thread_id TEXT PRIMARY KEY, thread_id TEXT, owner_node_id TEXT, provider TEXT NOT NULL,
      provider_session_id TEXT, status TEXT NOT NULL, first_run_ordinal INTEGER, last_run_ordinal INTEGER, updated_at TEXT NOT NULL, payload_json TEXT NOT NULL);
    CREATE TABLE orchestration_v2_projection_provider_sessions (provider_session_id TEXT PRIMARY KEY, thread_id TEXT, provider TEXT NOT NULL, status TEXT NOT NULL,
      model TEXT, updated_at TEXT NOT NULL, payload_json TEXT NOT NULL);
    CREATE TABLE orchestration_v2_projection_run_attempts (attempt_id TEXT PRIMARY KEY, run_id TEXT NOT NULL);
    CREATE TABLE orchestration_v2_projection_runs (run_id TEXT PRIMARY KEY, payload_json TEXT NOT NULL);`);
  for (const [id, title] of Object.entries(titles))
    db.run("INSERT INTO orchestration_v2_projection_threads VALUES (?,?,?,?,?,?,?,?,?,?,?,?)", [id, "p", title, "x", "r", "i", null, "t", "t", null, null, "{}"]);
  turns.forEach((t, i) => {
    const pt = `pt-${i}`, sess = `ps-${i}`;
    db.run("INSERT INTO orchestration_v2_projection_provider_sessions VALUES (?,?,?,?,?,?,?)", [sess, t.thread, t.driver, "ok", t.session ?? null, "t", "{}"]);
    db.run("INSERT INTO orchestration_v2_projection_provider_threads VALUES (?,?,?,?,?,?,?,?,?,?)", [pt, t.thread, null, t.driver, sess, "ok", 1, 1, "t",
      JSON.stringify(t.native ? { nativeThreadRef: { driver: t.driver, nativeId: t.native } } : {})]);
    if (t.runModel != null) {
      db.run("INSERT INTO orchestration_v2_projection_run_attempts VALUES (?,?)", [`attempt-${i}`, `run-${i}`]);
      db.run("INSERT INTO orchestration_v2_projection_runs VALUES (?,?)", [`run-${i}`, JSON.stringify({ modelSelection: { model: t.runModel } })]);
    }
    const payload = { id: `turn-${i}`, nativeTurnRef: { driver: t.driver }, ...(t.model ? { model: t.model } : {}), ...(t.usage ? { turnTokenUsage: t.usage } : {}), ...(t.live ? { tokenUsage: t.live } : {}) };
    db.run("INSERT INTO orchestration_v2_projection_provider_turns VALUES (?,?,?,?,?,?,?,?,?,?)", [`turn-${i}`, t.thread, pt, "n", t.runModel != null ? `attempt-${i}` : null, i, "completed", t.at, t.at, JSON.stringify(payload)]);
  });
  db.close();
  const usage = join(dir, "usage");
  mkdirSync(usage);
  const phased = [T3_DAY, "2026-11-23"].map((day) => JSON.stringify(row({ session: "p1", phase: "build", usd: 1, day, mark: "counted" }))).join("\n");
  writeFileSync(join(usage, "records.jsonl"), phased + "\n");
  return { home: join(dir, "t3"), env: { HIMMEL_USAGE_STORE: usage, T3CODE_HOME: join(dir, "t3"), HOME: join(dir, "nohome"), PATH: process.env.PATH } };
}
const use = (inputTokens: number, cachedInputTokens: number, cacheCreationTokens: number, outputTokens: number) =>
  ({ usageScope: "main_agent", usageStatus: "complete", inputTokens, cachedInputTokens, cacheCreationTokens, outputTokens, reasoningTokens: 0, hasSubagents: false });
const UNAVAILABLE = { usageScope: "main_agent", usageStatus: "unavailable", hasSubagents: false };
const T3_TURNS: T3Turn[] = [
  { thread: "th-claude", driver: "claudeAgent", native: "p1", model: "claude-opus-5-5", at: `${T3_DAY}T10:00:00.000Z`, usage: use(1_000_000, 800_000, 100_000, 10_000), live: { promptCacheTtlMs: 3_600_000 } },
  { thread: "th-claude", driver: "claudeAgent", native: "p1", model: "claude-opus-5-5", at: `${T3_DAY}T11:00:00.000Z`, usage: use(200_000, 100_000, 50_000, 5_000) },
  { thread: "th-codex", driver: "codex", session: "gpt-6.1-sol", at: `${T3_DAY}T12:00:00.000Z`, usage: use(500_000, 400_000, 0, 20_000) },
  { thread: "th-agy", driver: "antigravity", at: `${T3_DAY}T13:00:00.000Z`, usage: use(1_000_000, 900_000, 0, 10_000) },
  { thread: "th-cursor", driver: "cursor", at: `${T3_DAY}T14:00:00.000Z`, usage: use(200_000, 100_000, 0, 2_000) },
  { thread: "th-grok", driver: "grok", at: `${T3_DAY}T15:00:00.000Z`, usage: UNAVAILABLE },
  { thread: "th-acp", driver: "acpRegistry", at: `${T3_DAY}T16:00:00.000Z`, usage: UNAVAILABLE },
  { thread: "th-claude", driver: "claudeAgent", native: "p1", model: "claude-opus-5-5", at: "2026-11-23T10:00:00.000Z", usage: use(100_000, 0, 0, 1_000) },
];
const T3_TITLES = { "th-claude": "Build ACME-123 the thing", "th-codex": "Codex thread", "th-agy": "Antigravity thread", "th-cursor": "Grok Build thread", "th-grok": "Grok thread", "th-acp": "ACP thread" };

test("cost: Claude usage is incomplete, not missing, when the figure already holds Claude dollars", () => {
  const { env } = makeT3Home([{ thread: "extra", driver: "claudeAgent", native: "p2", model: "claude-opus-5-5", at: `${T3_DAY}T12:00:00Z`, usage: UNAVAILABLE }], {});
  const m = readCost(env, T3_DAY);
  expect(m.daily?.usd).toBe(1);
  expect(m.daily?.gaps).toContain("Claude usage incomplete");
  expect(m.daily?.gaps).not.toContain("Claude usage missing");
});

test("cost: GPT calls in Claude transcripts count toward Codex for the selected day", () => {
  const { env } = makeT3Home([T3_TURNS[2]], T3_TITLES);
  const gpt = row({ phase: "build", lane: "codex", model: "gpt-6.1-sol", usd: 2 });
  appendFileSync(join(env.HIMMEL_USAGE_STORE!, "records.jsonl"), [gpt, { ...gpt, day: T3_DAY }].map((r) => JSON.stringify(r) + "\n").join(""));

  const only = readCost(env, DAY).daily!;
  expect(only.usd).toBe(2);
  expect(only.providers).toEqual([{ name: "Codex", usd: 2 }]);
  expect(only.gaps).not.toContain("Codex usage missing");
  expect(only.gaps).toContain("Claude usage missing");

  const both = readCost(env, T3_DAY).daily!;
  expect(both.usd).toBe(3.44);
  expect(both.providers).toHaveLength(2);
  expect(both.providers).toContainEqual({ name: "Claude", usd: 1 });
  expect(both.providers).toContainEqual({ name: "Codex", usd: 2.44 });
});

test("cost: the first figure adds the day's providers and counts a shared Claude call once", async () => {
  const usage = use(200_000, 0, 0, 20_000);
  const at = `${T3_DAY}T12:00:00Z`;
  const { env } = makeT3Home([
    { thread: "shared", driver: "claudeAgent", native: "p1", model: "claude-opus-5-5", at, usage },
    { thread: "extra", driver: "claudeAgent", native: "p2", model: "claude-opus-5-5", at, usage },
    { thread: "gpt", driver: "codex", model: "gpt-6.1-sol", at, usage },
    { thread: "gemini", driver: "antigravity", model: "gemini-4-neon", at, usage },
  ], {});
  const m = await readCostAsync(env, T3_DAY);
  expect(m.usd).toBe(1);
  expect(m.t3?.usd).toBe(2.7);
  expect(m.daily?.usd).toBe(3.7);
  const head = renderCost(m).split("</section>")[0];
  expect(head).toContain('<span class="big">$3.7');
  for (const part of ["Claude $2.2", "Codex $0.6", "Antigravity $0.9", "at list prices, not invoices"]) expect(head).toContain(part);
});

test("cost: the daily figure names the coverage limits without changing an ordinary day's sum", () => {
  const { env } = makeT3Home([T3_TURNS[2]], T3_TITLES);
  const m = readCost(env, T3_DAY);
  expect(m.daily?.usd).toBe(1.44);
  const head = renderCost(m).split("</section>")[0];
  for (const limit of [
    "Native Codex and Antigravity usage outside T3 Code is excluded",
    "No 30-day total",
    "Unmarked copies can count twice",
    "Routing can include copied helper launches",
    "Calls without IDs or copied across differently named helper files can count twice",
    "If the original was never read and all copies moved, the call can be missing",
  ]) expect(head).toContain(limit);
});

test("cost: a newer T3-only day leads without borrowing yesterday's Claude dollars", () => {
  const day = "2026-11-25";
  const { env } = makeT3Home([{ ...T3_TURNS[2], at: `${day}T12:00:00Z` }], T3_TITLES);
  const m = readCost(env);
  expect(m).toMatchObject({ day, usd: null, daily: { usd: 0.44 } });
  const head = renderCost(m).split("</section>")[0];
  expect(head).toContain("Claude usage missing");
  expect(head).toContain("Codex $0.4");
  expect(readCost(env, T3_DAY).daily?.usd).toBe(1);
});

test("cost: missing usage and unpriced models are named beside the total, never priced at zero", () => {
  const { env, home } = makeT3Home([
    ...T3_TURNS, { ...T3_TURNS[2], model: "future-model" },
  ], T3_TITLES);
  const head = () => renderCost(readCost(env, T3_DAY)).split("</section>")[0];
  expect(head()).toContain("Grok usage missing");
  expect(head()).toContain("Future Model · Codex has no price");
  expect(head()).not.toContain("Grok $0");
  rmSync(join(home, "userdata", "statev2.sqlite"));
  expect(head()).toContain("Claude $1.0");
  expect(head()).toContain("Codex usage missing");
  expect(head()).toContain("Antigravity usage missing");
  expect(head()).toContain("No T3 Code usage recorded for this day");
  expect(readCost(env, T3_DAY).daily?.usd).toBe(1);
});

test("cost: a day with T3 Claude turns and no usage store rows says Claude work outside T3 Code is missing", () => {
  const day = "2026-11-25";
  const { env } = makeT3Home([{ ...T3_TURNS[0], at: `${day}T12:00:00Z` }], T3_TITLES);
  const head = renderCost(readCost(env, day)).split("</section>")[0];
  expect(head).toContain("Claude usage outside T3 Code is missing");
  expect(head).toContain("turns not yet collected are missing");
});

test("cost: a day with Claude work in T3 Code since the copies began says its sum can be too high; earlier days and Codex-only days do not", () => {
  const usage = use(100_000, 0, 0, 10_000);
  const days = { copied: "2026-12-15", codexOnly: "2026-12-16", before: "2026-12-14" };
  const { env } = makeT3Home([
    { thread: "a", driver: "claudeAgent", native: "p1", model: "claude-opus-5-5", at: `${days.copied}T10:00:00.000Z`, usage },
    { thread: "b", driver: "codex", model: "gpt-6.1-sol", at: `${days.codexOnly}T10:00:00.000Z`, usage },
    { thread: "a", driver: "claudeAgent", native: "p1", model: "claude-opus-5-5", at: `${days.before}T10:00:00.000Z`, usage },
  ], { a: "A", b: "B" });
  const store = join(env.HIMMEL_USAGE_STORE!, "records.jsonl");
  writeFileSync(store, Object.values(days).map((day) => JSON.stringify(row({ session: "p1", phase: "build", usd: 1, day, mark: "counted" }))).join("\n") + "\n");
  const page = (day: string) => renderCost(readCost(env, day), { open: [] });
  expect(readCost(env, days.copied).tooHigh).toBe(TOO_HIGH);
  expect(page(days.copied)).toContain(TOO_HIGH);
  for (const day of [days.codexOnly, days.before]) {
    expect(readCost(env, day)).toMatchObject({ state: "ok", usd: 1 });
    expect(page(day)).not.toContain(TOO_HIGH);
  }
  const until = join(env.HIMMEL_USAGE_STORE!, "copies-counted-until");
  writeFileSync(until, `${days.copied}\n`);
  expect(readCost(env, days.copied).tooHigh).toBe(TOO_HIGH);
  writeFileSync(until, "2026-12-27\n2026-12-14\n");
  expect(page(days.copied)).toContain(TOO_HIGH);
  writeFileSync(until, "2026-12-27\n2026-12-26\n");
  expect(page(days.copied)).not.toContain(TOO_HIGH);
  writeFileSync(until, `${days.before}\n`);
  expect(readCost(env, days.copied)).toMatchObject({ state: "ok", usd: 1 });
  expect(page(days.copied)).not.toContain(TOO_HIGH);
});

test("cost: an unreadable T3 store on a day since the copies began flags the day instead of reading as no copies", () => {
  const day = "2026-12-15";
  const { home, env } = makeT3Home([], {});
  writeFileSync(join(env.HIMMEL_USAGE_STORE!, "records.jsonl"), JSON.stringify(row({ session: "p1", phase: "build", usd: 1, day, mark: "counted" })) + "\n");
  writeFileSync(join(home, "userdata", "statev2.sqlite"), "not a database");
  expect(readCost(env, day).tooHigh).toBe(TOO_HIGH);
  expect(renderCost(readCost(env, day), { open: [] })).toContain(TOO_HIGH);
  writeFileSync(join(env.HIMMEL_USAGE_STORE!, "copies-counted-until"), "2026-12-14\n");
  expect(readCost(env, day).tooHigh).toBeUndefined();
});

test("cost: a computer with no T3 database on a day since the copies began does not flag tooHigh", () => {
  const day = "2026-12-15";
  const { home, env } = makeT3Home([], {});
  writeFileSync(join(env.HIMMEL_USAGE_STORE!, "records.jsonl"), JSON.stringify(row({ session: "p1", phase: "build", usd: 1, day, mark: "counted" })) + "\n");
  rmSync(join(home, "userdata", "statev2.sqlite"), { force: true });
  expect(readCost(env, day).tooHigh).toBeUndefined();
  expect(renderCost(readCost(env, day), { open: [] })).not.toContain(TOO_HIGH);
});

test("cost: bundled models are split by model and billing plan without losing the provider total", () => {
  const usage = use(100_000, 0, 0, 10_000);
  const { env } = makeT3Home([
    { thread: "mixed", driver: "antigravity", runModel: "claude-opus-5-5", session: "gemini-4-neon", at: T3_DAY, usage },
    { thread: "mixed", driver: "antigravity", model: "gemini-4-neon", runModel: "claude-opus-5-5", at: T3_DAY, usage },
    { thread: "mixed", driver: "antigravity", runModel: "gemini-4-neon", at: T3_DAY, usage: { ...usage, models: ["gpt-6.1-sol"] } },
    { thread: "native", driver: "claudeAgent", model: "claude-opus-5-5", at: T3_DAY, usage },
  ], { mixed: "Mixed", native: "Native" });
  const m = readCost(env, T3_DAY);
  const t3 = m.t3!;
  expect(t3.models).toMatchObject([
    { name: "Claude Opus 5.5 · Antigravity", turns: 1, in: 100_000, usd: 0.6 },
    { name: "Claude Opus 5.5 · Claude", turns: 1, in: 100_000, usd: 0.6 },
    { name: "Gemini 4 Neon · Antigravity", turns: 1, in: 100_000, usd: 0.45 },
    { name: "GPT 6.1 Sol · Antigravity", turns: 1, in: 100_000, usd: 0.3 },
  ]);
  expect(t3.providers.find((p) => p.id === "antigravity")).toMatchObject({ turns: 3, in: 300_000, usd: 1.35 });
  expect(t3.providers.find((p) => p.id === "claudeAgent")).toMatchObject({ turns: 1, usd: 0.6 });
  expect(t3.threads.find((t) => t.id === "mixed")?.note).toContain("Claude Opus 5.5 · Antigravity");
  expect(t3.usd).toBe(1.95);
  expect(renderCost(m, { open: [] })).toContain("<td>Claude Opus 5.5 · Antigravity</td>");
});

test("cost: usage rolls up by vendor across plans, so Claude on Antigravity is Claude usage billed to Antigravity", () => {
  const usage = use(100_000, 0, 0, 10_000);
  const { env } = makeT3Home([
    { thread: "agy", driver: "antigravity", model: "claude-opus-5-5", at: T3_DAY, usage },
    { thread: "agy", driver: "antigravity", model: "gemini-4-neon", at: T3_DAY, usage },
    { thread: "native", driver: "claudeAgent", model: "claude-opus-5-5", at: T3_DAY, usage },
    { thread: "gpt", driver: "codex", model: "gpt-6.1-sol", at: T3_DAY, usage },
  ], { agy: "Agy", native: "Native", gpt: "Gpt" });
  const m = readCost(env, T3_DAY);
  const t3 = m.t3!;
  expect(t3.vendors.map((v) => [v.name, v.turns, v.usd])).toEqual([["Claude", 2, 1.2], ["Gemini", 1, 0.45], ["GPT", 1, 0.3]]);
  expect(t3.vendors[0].note).toContain("Antigravity");
  expect(t3.vendors[0].note).toContain("Claude");
  expect(t3.providers.find((p) => p.id === "antigravity")).toMatchObject({ turns: 2, usd: 1.05 });
  expect(t3.providers.find((p) => p.id === "claudeAgent")).toMatchObject({ turns: 1, usd: 0.6 });
  const html = renderCost(m, { open: [] });
  expect(html).toContain('aria-label="T3 Code usage by vendor"');
  expect(html).toContain("<td>Claude</td>");
});

test("cost: a model with no known vendor or no model rolls up as unknown vendor, never into another vendor", () => {
  const { env } = makeT3Home([
    { thread: "a", driver: "antigravity", at: T3_DAY, usage: use(100_000, 0, 0, 10_000) },
    { thread: "b", driver: "acpRegistry", model: "auto", at: T3_DAY, usage: UNAVAILABLE },
  ], { a: "A", b: "B" });
  expect(readCost(env, T3_DAY).t3!.vendors.map((v) => [v.name, v.turns])).toEqual([["unknown vendor", 2]]);
});

test("cost: a multi-model turn keeps its tokens but is not priced at one model's rate", () => {
  const { env } = makeT3Home([
    { thread: "mixed", driver: "antigravity", model: "claude-opus-5-5", runModel: "claude-opus-5-5", at: T3_DAY,
      usage: { ...use(100_000, 0, 0, 10_000), models: ["claude-opus-5-5", "gemini-4-neon"] } },
  ], { mixed: "Mixed" });
  const t3 = readCost(env, T3_DAY).t3!;
  expect(t3.providers[0]).toMatchObject({ usd: null, in: 100_000, out: 10_000, mark: "unpriced" });
  expect(t3.models[0]).toMatchObject({ name: "unknown model · Antigravity", usd: null, turns: 1 });
});

test("cost: empty usage and run model fields fall through to the valid legacy session model", () => {
  const { env } = makeT3Home([
    { thread: "legacy", driver: "codex", session: "gpt-6.1-sol", runModel: "", at: T3_DAY, usage: { ...use(100_000, 0, 0, 10_000), models: [""] } },
  ], { legacy: "Legacy" });
  expect(readCost(env, T3_DAY).t3!.models[0]).toMatchObject({ name: "GPT 6.1 Sol · Codex", usd: 0.3, mark: "counted" });
});

test("cost: non-string model fields fall through to the valid legacy session model", () => {
  const { env } = makeT3Home([
    { thread: "legacy", driver: "codex", model: 17, runModel: { invalid: true }, session: "gpt-6.1-sol", at: T3_DAY,
      usage: { ...use(100_000, 0, 0, 10_000), models: [42] } },
  ], { legacy: "Legacy" });
  expect(readCost(env, T3_DAY).t3!.models[0]).toMatchObject({ name: "GPT 6.1 Sol · Codex", usd: 0.3, mark: "counted" });
});

test("cost: a partial T3 turn counts its tokens and dollars, and says it is partial", () => {
  const { env } = makeT3Home([
    { thread: "whole", driver: "codex", session: "gpt-6.1-sol", at: `${T3_DAY}T10:00:00.000Z`, usage: use(100_000, 0, 0, 10_000) },
    { thread: "cut", driver: "codex", session: "gpt-6.1-sol", at: `${T3_DAY}T11:00:00.000Z`, usage: { ...use(100_000, 0, 0, 10_000), usageStatus: "partial" } },
    { thread: "empty", driver: "codex", session: "gpt-6.1-sol", at: `${T3_DAY}T12:00:00.000Z`, usage: { usageScope: "main_agent", usageStatus: "partial", hasSubagents: false } },
  ], { whole: "Whole", cut: "Cut", empty: "Empty" });
  const codex = readCost(env, T3_DAY).t3!.providers[0];
  expect(codex).toMatchObject({ turns: 3, in: 200_000, out: 20_000, usd: 0.6, mark: "counted" });
  expect(codex.note).toContain("1 of 3 turns have partial usage");
  expect(codex.note).toContain("1 of 3 turns carry no usage");
});

test("cost: a partial T3 turn that carries only cache or helper tokens still counts", () => {
  const cut = { usageScope: "main_agent", usageStatus: "partial", hasSubagents: false };
  const { env } = makeT3Home([
    { thread: "read", driver: "codex", session: "gpt-6.1-sol", at: T3_DAY, usage: { ...cut, cachedInputTokens: 5_000 } },
    { thread: "write", driver: "codex", session: "gpt-6.1-sol", at: T3_DAY, usage: { ...cut, cacheCreationTokens: 3_000 } },
    { thread: "helper", driver: "codex", session: "gpt-6.1-sol", at: T3_DAY, usage: { ...cut, hasSubagents: true, otherUsage: { inputTokens: 2_000, outputTokens: 100 } } },
    { thread: "said", driver: "codex", session: "gpt-6.1-sol", at: T3_DAY, usage: { ...cut, hasSubagents: true, otherUsage: { inputTokens: 0, outputTokens: 40 } } },
  ], { read: "Read", write: "Write", helper: "Helper", said: "Said" });
  const codex = readCost(env, T3_DAY).t3!.providers[0];
  expect(codex).toMatchObject({ turns: 4, in: 2_000, out: 140, cache_read: 5_000, cache_write: 3_000 });
  expect(codex.note).toContain("4 of 4 turns have partial usage");
});

test("cost: a helper token count that is not whole never makes a negative count", () => {
  const { env } = makeT3Home([
    { thread: "frac", driver: "codex", session: "gpt-6.1-sol", at: T3_DAY,
      usage: { ...use(100_000, 100_000, 0, 0), hasSubagents: true, otherUsage: { inputTokens: 0.75, outputTokens: 0 } } },
  ], { frac: "Frac" });
  expect(readCost(env, T3_DAY).t3!.providers[0]).toMatchObject({ in: 0, cache_read: 100_000, cache_write: 0 });
});

test("cost: splitting helper input never adds a token that the turn did not record", () => {
  const { env } = makeT3Home([
    { thread: "odd", driver: "codex", session: "gpt-6.1-sol", at: T3_DAY,
      usage: { ...use(100_000, 50_000, 50_000, 0), hasSubagents: true, otherUsage: { inputTokens: 1_001, outputTokens: 0 } } },
  ], { odd: "Odd" });
  expect(readCost(env, T3_DAY).t3!.providers[0]).toMatchObject({ in: 0, cache_read: 50_501, cache_write: 50_500 });
});

test("cost: a T3 turn falls on the viewer's local day, not the UTC day", () => {
  const { env } = makeT3Home([
    { thread: "late", driver: "codex", session: "gpt-6.1-sol", at: `${T3_DAY}T23:30:00.000Z`, usage: use(100_000, 0, 0, 10_000) },
  ], { late: "Late" });
  expect(readT3Turns({ ...env, TZ: "Europe/Berlin" })!.map((t) => t.day)).toEqual(["2026-11-25"]);
  expect(readT3Turns({ ...env, TZ: "UTC" })!.map((t) => t.day)).toEqual([T3_DAY]);
});

test("cost: the helper usage a T3 turn records apart is added, split like the turn's own input and marked derived", () => {
  const { env } = makeT3Home([
    { thread: "helpers", driver: "codex", session: "gpt-6.1-sol", at: T3_DAY,
      usage: { ...use(100_000, 80_000, 0, 10_000), hasSubagents: true, otherUsage: { inputTokens: 50_000, outputTokens: 4_000 } } },
  ], { helpers: "Helpers" });
  const codex = readCost(env, T3_DAY).t3!.providers[0];
  expect(codex).toMatchObject({ in: 30_000, cache_read: 120_000, cache_write: 0, out: 14_000, mark: "derived" });
  expect(codex.note).toContain("1 of 1 turns include helper usage");
});

test("cost: a turn's price tier comes from its own input, not from the helper tokens added to it", () => {
  const { env } = makeT3Home([
    { thread: "tier", driver: "claudeAgent", model: "claude-haiku-5-5", at: T3_DAY,
      usage: { ...use(90_000, 0, 0, 0), hasSubagents: true, otherUsage: { inputTokens: 20_000, outputTokens: 0 } } },
  ], { tier: "Tier" });
  expect(readCost(env, T3_DAY).t3!.providers[0]).toMatchObject({ in: 110_000, usd: 0.011 });
});

test("cost: the card's total and the full total say derived when a turn has helper usage", () => {
  const { env } = makeT3Home([
    { thread: "helpers", driver: "codex", session: "gpt-6.1-sol", at: T3_DAY,
      usage: { ...use(100_000, 0, 0, 10_000), hasSubagents: true, otherUsage: { inputTokens: 1_000, outputTokens: 100 } } },
  ], { helpers: "Helpers" });
  const m = readCost(env, T3_DAY);
  expect(m.t3).toMatchObject({ mark: "derived", fullMark: "derived", fullUnpriced: 0 });
  const html = renderCost(m, { open: [] });
  expect(html).toMatch(/Full T3 total[^<]*\$[\d.]+ <span class="mk derived"/);
  expect(html).not.toContain("without a price row");
  expect(html).toContain("T3 helper input split between new and cached like the turn&#39;s own input");
});

test("cost: helper usage only in a Claude turn of the phase table marks the full total derived, not the card's total", () => {
  const usage = use(100_000, 0, 0, 10_000);
  const { env } = makeT3Home([
    { thread: "priced", driver: "codex", session: "gpt-6.1-sol", at: T3_DAY, usage },
    { thread: "phased", driver: "claudeAgent", native: "p1", model: "claude-opus-5-5", at: T3_DAY,
      usage: { ...usage, hasSubagents: true, otherUsage: { inputTokens: 1_000, outputTokens: 100 } } },
  ], { priced: "Priced", phased: "Phased" });
  expect(readCost(env, T3_DAY).t3).toMatchObject({ mark: "counted", fullMark: "derived" });
});

test("cost: the full total says how many turns without a price row it leaves out, phase-table sessions included", () => {
  const usage = use(100_000, 0, 0, 10_000);
  const { env } = makeT3Home([
    { thread: "priced", driver: "codex", session: "gpt-6.1-sol", at: T3_DAY, usage },
    { thread: "phased", driver: "claudeAgent", native: "p1", model: "claude-unpriced-9", at: T3_DAY, usage },
  ], { priced: "Priced", phased: "Phased" });
  const m = readCost(env, T3_DAY);
  expect(m.t3).toMatchObject({ mark: "counted", fullMark: "unpriced", fullUnpriced: 1 });
  const html = renderCost(m, { open: [] });
  expect(html).toMatch(/Full T3 total[^<]*\$[\d.]+ <span class="mk unpriced"/);
  expect(html).toContain("1 turn without a price row is left out");
});

test("cost: T3 Code rows list usage, tokens and cost per provider for the day, from T3's own store, and name every provider T3 reports", () => {
  const { env } = makeT3Home(T3_TURNS, T3_TITLES);
  const m = readCost(env);
  const t3 = m.t3!;
  expect(t3).toMatchObject({ state: "ok", day: T3_DAY, days: [T3_DAY, "2026-11-23"] });
  expect(t3.providers.map((p) => [p.id, p.turns, p.usd, p.mark])).toEqual([
    ["codex", 1, 0.44, "counted"], ["antigravity", 1, null, "unpriced"], ["claudeAgent", 2, null, "inphase"],
    ["cursor", 1, null, "unpriced"], ["acpRegistry", 1, null, "nocount"], ["grok", 1, null, "nocount"],
  ]);
  expect(t3.providers[2]).toMatchObject({ in: 150_000, out: 15_000, cache_read: 900_000, cache_write: 150_000 });
  expect(t3.providers[0]).toMatchObject({ in: 100_000, out: 20_000, cache_read: 400_000, cache_write: 0 });
  expect(t3.usd).toBe(0.44);
  expect(t3.mark).toBe("unpriced");
  expect(t3.providers.find((p) => p.id === "cursor")!.name).toBe("Grok Build");
  expect(t3.providers.find((p) => p.id === "grok")!.note).toContain("1 of 1 turns carry no usage");
});

test("cost: the T3 card also shows the full day total, with the Claude sessions the phase table already counts", () => {
  const { env } = makeT3Home(T3_TURNS, T3_TITLES);
  const model = readCost(env);
  const everything = buildT3Section(readT3Turns(env), T3_DAY).usd!;
  expect(model.t3!.usd).toBe(0.44);
  expect(everything).toBeGreaterThan(0.44);
  expect(model.t3!.full).toBe(everything);
  expect(renderCost(model, { open: [] })).toContain(`Full T3 total, with the Claude dollars the phase table already counts: $${everything.toFixed(1)}`);
});

test("cost: T3 Code rows list the day's threads biggest first, with the thread's title and no ticket key", () => {
  const { env } = makeT3Home(T3_TURNS, T3_TITLES);
  const t3 = readCost(env).t3!;
  expect(t3.threads.map((t) => [t.name, t.usd, t.turns])).toEqual([
    ["Codex thread", 0.44, 1], ["Antigravity thread", null, 1], ["Build the thing", null, 2], ["Grok Build thread", null, 1], ["ACP thread", null, 1], ["Grok thread", null, 1],
  ]);
  expect(JSON.stringify(t3)).not.toMatch(/[A-Z][A-Z0-9]*-\d+/);
});

test("cost: a day asked for picks that day's T3 rows, and a day T3 has no turns for is no data, not another day", () => {
  const { env } = makeT3Home(T3_TURNS, T3_TITLES);
  expect(readCost(env, "2026-11-23").t3).toMatchObject({ state: "ok", day: "2026-11-23", usd: null, mark: "inphase" });
  expect(readCost(env, "2026-10-01").t3).toMatchObject({ state: "nodata", day: "2026-10-01", usd: null, providers: [], threads: [] });
});

test("cost: no T3 Code store is no T3 rows, and the phase table still reads as before", () => {
  const dir = mkdtempSync(join(tmpdir(), "cost-not3-"));
  cleanups.push(() => rmSync(dir, { recursive: true, force: true }));
  const m = readCost({ HIMMEL_USAGE_STORE: join(dir, "absent"), T3CODE_HOME: join(dir, "no-t3"), HOME: join(dir, "h"), PATH: process.env.PATH });
  expect(m).toMatchObject({ state: "nostore", t3: { state: "nostore", providers: [], threads: [], usd: null } });
  expect(renderCost(m, { open: [] })).not.toContain("T3 Code");
});

test("cost: a T3 store that cannot be read is shown as an error, never a thrown page", () => {
  const { home, env } = makeT3Home(T3_TURNS, T3_TITLES);
  writeFileSync(join(home, "userdata", "statev2.sqlite"), "not a database");
  const m = readCost(env);
  expect(m.t3).toMatchObject({ state: "error", providers: [] });
  expect(renderCost(m, { open: [] })).toContain("the T3 Code database is there but cannot be read");
});

test("cost: the page renders the T3 Code card per provider and per thread, as text, beside the phase table", () => {
  const { env } = makeT3Home(T3_TURNS, { ...T3_TITLES, "th-codex": "<script>alert(1)</script>" });
  const html = renderCost(readCost(env), { open: [] });
  expect(html).toContain("T3 Code");
  expect(html).toContain("By provider");
  expect(html).toContain("By thread");
  const providerTable = html.match(/<table[^>]*aria-label="T3 Code usage by provider"[^>]*>[\s\S]*?<\/table>/);
  expect(providerTable).not.toBeNull();
  const providers = providerTable![0];
  for (const name of ["Claude", "Codex", "Antigravity", "Grok Build", "Grok", "ACP registry"]) expect(providers).toContain(`<td>${name}</td>`);
  expect(html).toContain("Build the thing");
  expect(html).toContain("$0.4");
  expect(html).toContain("Antigravity reads low here");
  expect(html).not.toContain("<script>");
  expect(html).not.toMatch(/[A-Z][A-Z0-9]*-\d+/);
});

test("cost: a provider that reports no usage shows no token numbers, not measured zeros", () => {
  const { env } = makeT3Home(T3_TURNS, T3_TITLES);
  const html = renderCost(readCost(env), { open: [] });
  const grok = html.match(/<tr><td>Grok<\/td>.*?<\/tr>/)![0];
  expect(grok).toContain("not countable yet");
  expect(grok).not.toContain('<td class="n">0</td>');
  expect(grok.match(/<td class="n">—<\/td>/g)!.length).toBeGreaterThanOrEqual(6);
});

test("cost: a Claude session in both the phase table and T3's store has its dollars in the phase table only, and T3 shows its tokens", () => {
  const { env } = makeT3Home(T3_TURNS, T3_TITLES);
  const store = env.HIMMEL_USAGE_STORE!;
  writeFileSync(join(store, "records.jsonl"), JSON.stringify(row({ session: "p1", phase: "build", usd: 5.5, day: T3_DAY, mark: "counted" })) + "\n");
  const m = readCost(env, T3_DAY);
  const claude = m.t3!.providers.find((p) => p.id === "claudeAgent")!;
  expect(m.usd).toBe(5.5);
  expect(claude).toMatchObject({ usd: null, mark: "inphase", in: 150_000, out: 15_000 });
  expect(claude.note).toContain("phase table");
  expect(m.t3!.usd).toBe(0.44);
  const html = renderCost(m, { open: [] });
  expect(html.match(/<tr><td>Claude<\/td>.*?<\/tr>/)![0]).toContain("in the phase table");
  expect(html).toContain("$5.5");
});

test("cost: T3 Claude turns are matched to the phase table by session, so a session the table lacks is priced on the T3 card and a session in both shows tokens only", () => {
  const turns: T3Turn[] = [
    { thread: "th-in", driver: "claudeAgent", native: "sess-in-phase", model: "claude-opus-5-5", at: `${T3_DAY}T10:00:00.000Z`, usage: use(1_000_000, 800_000, 100_000, 10_000) },
    { thread: "th-out", driver: "claudeAgent", native: "sess-not-in-phase", model: "claude-opus-5-5", at: `${T3_DAY}T11:00:00.000Z`, usage: use(200_000, 100_000, 50_000, 5_000) },
  ];
  const { env } = makeT3Home(turns, { "th-in": "In the phase table", "th-out": "Missing from the phase table" });
  writeFileSync(join(env.HIMMEL_USAGE_STORE!, "records.jsonl"), JSON.stringify(row({ session: "sess-in-phase", phase: "build", usd: 5.5, day: T3_DAY, mark: "counted" })) + "\n");
  const m = readCost(env, T3_DAY);
  const byName = (n: string) => m.t3!.threads.find((t) => t.name === n)!;
  expect(byName("In the phase table")).toMatchObject({ usd: null, mark: "inphase", in: 100_000, out: 10_000 });
  expect(byName("Missing from the phase table")).toMatchObject({ mark: "counted", turns: 1 });
  expect(byName("Missing from the phase table").usd).toBeGreaterThan(0);
  expect(m.t3!.usd).toBe(byName("Missing from the phase table").usd);
  expect(m.t3!.mark).toBe("counted");
  expect(m.t3!.providers.find((p) => p.id === "claudeAgent")).toMatchObject({ mark: "counted", turns: 2 });
});

test("cost: a session whose phase rows all carry no dollars is priced on the T3 card, and one with any priced row is not", () => {
  const turns: T3Turn[] = [
    { thread: "th-null", driver: "claudeAgent", native: "sess-null-usd", model: "claude-opus-5-5", at: `${T3_DAY}T10:00:00.000Z`, usage: use(200_000, 100_000, 50_000, 5_000) },
    { thread: "th-part", driver: "claudeAgent", native: "sess-part-usd", model: "claude-opus-5-5", at: `${T3_DAY}T11:00:00.000Z`, usage: use(200_000, 100_000, 50_000, 5_000) },
  ];
  const { env } = makeT3Home(turns, { "th-null": "Phase has no dollars", "th-part": "Phase has some dollars" });
  const rows = [
    row({ session: "sess-null-usd", phase: "build", usd: null, day: T3_DAY, mark: "unpriced" }),
    row({ session: "sess-part-usd", phase: "build", usd: null, day: T3_DAY, mark: "unpriced" }),
    row({ session: "sess-part-usd", phase: "tests", usd: 2, day: T3_DAY, mark: "counted" }),
  ];
  writeFileSync(join(env.HIMMEL_USAGE_STORE!, "records.jsonl"), rows.map((r) => JSON.stringify(r)).join("\n") + "\n");
  const t3 = readCost(env, T3_DAY).t3!;
  const byName = (n: string) => t3.threads.find((t) => t.name === n)!;
  expect(byName("Phase has no dollars")).toMatchObject({ mark: "counted", turns: 1 });
  expect(byName("Phase has no dollars").usd).toBeGreaterThan(0);
  expect(byName("Phase has some dollars")).toMatchObject({ usd: null, mark: "inphase" });
  expect(t3.usd).toBe(byName("Phase has no dollars").usd);
});

test("cost: the in-phase-table mark has its own pill style", () => {
  const css = readFileSync(join(import.meta.dir, "..", "public", "app.css"), "utf8");
  expect(css).toMatch(/\.tbl\.ph \.mk\.inphase\{[^}]*border:[^}]*\}/);
});

test("cost: with no phase table behind it, T3's Claude turns are priced on the T3 card, never dropped from both", () => {
  const { env } = makeT3Home(T3_TURNS, T3_TITLES);
  const m = readCost({ ...env, HIMMEL_USAGE_STORE: join(env.T3CODE_HOME!, "absent") });
  expect(m.state).toBe("nostore");
  expect(m.t3!.providers.find((p) => p.id === "claudeAgent")).toMatchObject({ usd: 2.13, mark: "counted" });
  expect(m.t3!.usd).toBe(2.57);
});

const call = (o: Partial<RouteCallRow>): RouteCallRow => ({
  kind: "route-call", day: DAY, session: "w1", tool_use_id: "toolu_1", call: "helper", ask_source: "ledger", route_id: "aaaaaaaaaaaa", rule: "F-J1",
  asked_model: "claude-opus-5-5", asked_effort: "high", effective_model: "claude-opus-5-5", effective_effort: "high", drift: "none", ...o,
});
const lrow = (o: Partial<LedgerRow>): LedgerRow => ({ event: "ask", route_id: "aaaaaaaaaaaa", rule: "F-J1", time: `${DAY}T10:00:00.000Z`, asked: {}, ...o });
const LEDGER: LedgerRow[] = [
  lrow({}), lrow({ route_id: "dddddddddddd", rule: "F-W1", asked: { kind: "build" } }), lrow({ route_id: "eeeeeeeeeeee", rule: "F-W1", asked: { kind: "build", estimate: "recorded" } }),
  lrow({ event: "step", authority: "evidence", pointer: "p1", session: "c1" }), lrow({ event: "step", authority: "evidence", pointer: "p2", session: "c2" }),
  lrow({ event: "step", authority: "tier-line", pointer: "design", session: "c1" }),
];

test("cost route: a Haiku rule shows its share of calls over 100,000 prompt tokens and is flagged above 20 %", () => {
  const haiku = { effective_model: "claude-haiku-5-5", asked_model: "claude-haiku-5-5", effective_effort: "medium", asked_effort: "medium" };
  const ledger = [lrow({ route_id: "h10h10h10h10", rule: "H10" }), lrow({ route_id: "h11h11h11h11", rule: "H11" })];
  const s = buildRouteSection([
    call({ ...haiku, tool_use_id: "a", route_id: "h10h10h10h10", rule: "H10", calls: 10, calls_over_100k: 2 }),
    call({ ...haiku, tool_use_id: "b", route_id: "h10h10h10h10", rule: "H10", calls: 10, calls_over_100k: 0 }),
    call({ ...haiku, tool_use_id: "c", route_id: "h11h11h11h11", rule: "H11", calls: 10, calls_over_100k: 3 }),
  ], ledger, DAY);
  const by = (id: string) => s.lines.find((l) => l.id === id)!;
  expect(by("rule:H10")).toMatchObject({ calls: 20, over: 2, share: 0.1, flag: false });
  expect(by("rule:H11")).toMatchObject({ calls: 10, over: 3, share: 0.3, flag: true });
});

test("cost route: the flag reads only the Haiku launches of a rule, and a row's over count never exceeds its calls", () => {
  const ledger = [lrow({ route_id: "h10h10h10h10", rule: "H10" })];
  const haiku = (o: Partial<RouteCallRow>) => call({ route_id: "h10h10h10h10", rule: "H10", effective_model: "claude-haiku-5-5", ...o });
  const sonnet = (o: Partial<RouteCallRow>) => call({ route_id: "h10h10h10h10", rule: "H10", effective_model: "claude-sonnet-5-5", ...o });
  const mixed = buildRouteSection([haiku({ tool_use_id: "a", calls: 10, calls_over_100k: 0 }), sonnet({ tool_use_id: "b", calls: 10, calls_over_100k: 10 })], ledger, DAY);
  expect(mixed.lines[0]).toMatchObject({ calls: 20, over: 10, flag: false });
  const masked = buildRouteSection([haiku({ tool_use_id: "a", calls: 10, calls_over_100k: 5 }), sonnet({ tool_use_id: "b", calls: 100, calls_over_100k: 0 })], ledger, DAY);
  expect(masked.lines[0]).toMatchObject({ flag: true, haikuShare: 0.5 });
  expect(masked.lines[0].share).toBeCloseTo(5 / 110);
  expect(mixed.lines[0].haikuShare).toBe(0);
  const odd = buildRouteSection([haiku({ tool_use_id: "a", calls: 2, calls_over_100k: 9 })], ledger, DAY);
  expect(odd.lines[0]).toMatchObject({ calls: 2, over: 2, share: 1 });
});

test("cost route: the counters survive a read from the store, and a stored row without them leaves the share unset", () => {
  const dir = mkdtempSync(join(tmpdir(), "cost-route-store-"));
  cleanups.push(() => rmSync(dir, { recursive: true, force: true }));
  const store = join(dir, "usage");
  mkdirSync(store);
  const haiku = { effective_model: "claude-haiku-5-5", route_id: "h10h10h10h10", rule: "H10" };
  const rows = [call({ ...haiku, tool_use_id: "a", calls: 4, calls_over_100k: 1 }), call({ ...haiku, tool_use_id: "b" })];
  writeFileSync(join(store, "records.jsonl"), rows.map((r) => JSON.stringify(r)).join("\n") + "\n");
  const stored = readRouteCalls({ HIMMEL_USAGE_STORE: store, PATH: process.env.PATH });
  expect(stored.map((r) => [r.calls, r.calls_over_100k])).toEqual([[4, 1], [undefined, undefined]]);
  const s = buildRouteSection(stored, [lrow({ route_id: "h10h10h10h10", rule: "H10" })], DAY);
  expect(s.lines[0]).toMatchObject({ launches: 2, calls: 4, over: 1, share: 0.25, flag: true });
});

test("cost route: a rule whose calls carry no prompt size shows no share and no flag, and a non-Haiku rule is never flagged", () => {
  const s = buildRouteSection([call({ tool_use_id: "t1" }), call({ tool_use_id: "t2", route_id: "dddddddddddd", rule: "F-W1", calls: 4, calls_over_100k: 4 })], LEDGER, DAY);
  expect(s.lines.find((l) => l.id === "rule:F-J1")).toMatchObject({ calls: 0, over: 0, share: null, flag: false });
  expect(s.lines.find((l) => l.id === "rule:F-W1")).toMatchObject({ share: 1, flag: false });
});

test("cost route: a launch on a model the lane list has not ranked counts as unranked, and a ranked one does not", () => {
  const ledger = [lrow({ ranked: true }), lrow({ route_id: "ffffffffffff", rule: "F-W1", ranked: false })];
  const s = buildRouteSection([call({ tool_use_id: "t1" }), call({ tool_use_id: "t2", route_id: "ffffffffffff", rule: "F-W1", effective_model: "gpt-6.2-sol" })], ledger, DAY);
  expect(s.unranked).toBe(1);
  expect(buildRouteSection([call({})], LEDGER, DAY).unranked).toBe(0);
});

test("cost route: a launch whose route id has no ledger row counts as no route, never as routed (I1)", () => {
  const s = buildRouteSection([call({ call: "session", tool_use_id: "", ask_source: "launch", route_id: "bbbbbbbbbbbb", rule: undefined, asked_model: undefined, asked_effort: undefined, drift: "unasked" })], LEDGER, DAY);
  expect(s).toMatchObject({ state: "ok", launches: 1, noRoute: 1 });
  expect(s.lines.map((l) => [l.id, l.baseline, l.launches])).toEqual([["none:session", false, 1]]);
});

test("cost route: one line per rule with asked against effective, a drift count, and unknown kept apart from drift", () => {
  const s = buildRouteSection([
    call({ tool_use_id: "t1" }), call({ tool_use_id: "t2", effective_effort: "low", drift: "effort" }),
    call({ tool_use_id: "t3", effective_model: "unknown", effective_effort: "unknown", drift: "unknown" }),
  ], LEDGER, DAY);
  const j1 = s.lines.find((l) => l.id === "rule:F-J1")!;
  expect(j1).toMatchObject({ launches: 3, drift: 1, unknown: 1, baseline: false, asked: "claude-opus-5-5/high" });
  expect(j1.effective).toContain("claude-opus-5-5/low");
  expect(s).toMatchObject({ noRoute: 0, drift: 1, unknown: 1 });
});

test("cost route: steps by authority (tier-line counted), the chiefs behind them, and builds with no estimate", () => {
  const s = buildRouteSection([call({})], LEDGER, DAY);
  expect(s.steps).toEqual([{ authority: "evidence", steps: 2, chiefs: 2 }, { authority: "tier-line", steps: 1, chiefs: 1 }]);
  expect(s.buildsNoEstimate).toBe(1);
  expect(s.notRecorded).toEqual(["design and docs routes with kind drift"]);
});

test("cost route: launches older than the ledger are baseline and show the pin against the effective; 25 brief-drafter runs on Opus are drift", () => {
  const old = "2026-11-03";
  const runs = Array.from({ length: 25 }, (_, i) => call({
    day: old, tool_use_id: `toolu_b${i}`, agent_type: "brief-drafter", ask_source: "pin", route_id: "none", rule: undefined,
    asked_model: "sonnet", asked_effort: "medium", effective_model: "claude-opus-5-5", effective_effort: "high", drift: "both",
  }));
  const s = buildRouteSection(runs, LEDGER, old);
  expect(s.lines).toHaveLength(1);
  expect(s.lines[0]).toMatchObject({ id: "baseline:brief-drafter", baseline: true, launches: 25, drift: 25, unknown: 0, asked: "sonnet/medium", effective: "claude-opus-5-5/high" });
  expect(s).toMatchObject({ launches: 25, drift: 25, noRoute: 25 });
  expect(buildRouteSection(runs, [], old).lines[0]).toMatchObject({ id: "baseline:brief-drafter", baseline: true });
});

test("cost route: a baseline line shows the pin beside a call that named its own model", () => {
  const old = "2026-11-03";
  const run = (o: Partial<RouteCallRow>) => call({ day: old, agent_type: "brief-drafter", ask_source: "call", route_id: "none", rule: undefined, asked_model: "opus", asked_effort: undefined, effective_model: "claude-opus-5-5", effective_effort: "high", drift: "none", pin_tier: "sonnet", pin_drift: "over", ...o });
  const s = buildRouteSection([run({ tool_use_id: "t1" })], LEDGER, old);
  expect(s.lines[0]).toMatchObject({ baseline: true, asked: "opus/- (pin sonnet)", effective: "claude-opus-5-5/high", pinDrift: 1 });
  expect(buildRouteSection([run({ tool_use_id: "t2", day: DAY })], LEDGER, DAY).lines[0]).toMatchObject({ baseline: false, asked: "opus/-" });
});

test("cost route pin drift: the pin drift is counted apart from the call drift, and a row with no pin counts as neither", () => {
  const old = "2026-11-03";
  const run = (agent: string, o: Partial<RouteCallRow>) => call({ day: old, tool_use_id: `toolu_${agent}`, agent_type: agent, ask_source: "call", route_id: "none", rule: undefined, ...o });
  const s = buildRouteSection([
    run("differ", { asked_model: "opus", effective_model: "claude-opus-5-5", drift: "none", pin_tier: "sonnet", pin_drift: "over" }),
    run("both", { asked_model: "sonnet", effective_model: "claude-opus-5-5", drift: "model", pin_tier: "sonnet", pin_drift: "over" }),
    run("neither", { asked_model: "sonnet", effective_model: "claude-sonnet-5-5", drift: "none", pin_tier: "sonnet", pin_drift: "none" }),
    run("under", { asked_model: "sonnet", effective_model: "claude-sonnet-5-5", drift: "none", pin_tier: "opus", pin_drift: "under" }),
    run("nopin", { asked_model: "opus", effective_model: "claude-opus-5-5", drift: "none", pin_drift: null }),
    run("unjoined", { asked_model: "opus", effective_model: "unknown", effective_effort: "unknown", drift: "unknown", pin_tier: "sonnet", pin_drift: null }),
    run("oldrow", { asked_model: "opus", effective_model: "claude-opus-5-5", drift: "none" }),
  ], LEDGER, old);
  const by = (id: string) => s.lines.find((l) => l.id === `baseline:${id}`)!;
  expect(by("differ")).toMatchObject({ drift: 0, callDrift: 0, pinDrift: 1, pinned: 1 });
  expect(by("both")).toMatchObject({ drift: 1, callDrift: 1, pinDrift: 1, pinned: 1 });
  expect(by("neither")).toMatchObject({ drift: 0, callDrift: 0, pinDrift: 0, pinned: 1 });
  expect(by("under")).toMatchObject({ pinDrift: 1, pinned: 1 });
  expect(by("nopin")).toMatchObject({ pinDrift: 0, pinned: 0, pinUnknown: 0 });
  expect(by("unjoined")).toMatchObject({ pinDrift: 0, pinned: 0, pinUnknown: 1 });
  expect(by("oldrow")).toMatchObject({ pinDrift: 0, pinned: 0 });
  expect(s).toMatchObject({ drift: 1, callDrift: 1, pinDrift: 3 });
});

test("cost route: Opus T3 threads are counted per stated kind and per launching session, and a T3 launch with no route is counted (N4)", () => {
  const t3 = (o: Partial<LedgerRow>): LedgerRow => lrow({
    event: "t3-launch", route_id: undefined, rule: undefined, session: "chief-a", outcome: "allowed", asked: { kind: "design", model: "claude-opus-5-5", effort: "high" }, ...o,
  });
  const ledger = [
    ...LEDGER, t3({}), t3({}), t3({ session: "chief-b" }), t3({ asked: { kind: "audit", model: "claude-opus-5-5" } }),
    t3({ asked: { kind: "build", model: "claude-sonnet-5-5" } }), t3({ outcome: "refused" }),
    t3({ outcome: "bypass", asked: { kind: "build", model: "claude-opus-5-5" } }), t3({ outcome: "unchecked", asked: { model: "opus" } }),
    t3({ time: "2026-10-01T10:00:00.000Z" }),
  ];
  const s = buildRouteSection([call({})], ledger, DAY);
  expect(s.t3Opus).toEqual([
    { kind: "design", session: "chief-a", threads: 2 },
    { kind: "audit", session: "chief-a", threads: 1 },
    { kind: "build", session: "chief-a", threads: 1 },
    { kind: "design", session: "chief-b", threads: 1 },
    { kind: "none", session: "chief-a", threads: 1 },
  ]);
  expect(s.t3NoRoute).toBe(2);
  expect(buildRouteSection([call({})], LEDGER, DAY)).toMatchObject({ t3Opus: [], t3NoRoute: 0 });
  const html = renderCost({ ...buildCostModel([], DAY), route: s } as never, { open: [] });
  expect(html).toContain("Opus T3 threads");
  expect(html).toMatch(/<td>design<\/td><td>chief-a<\/td><td class="n">2<\/td>/);
  expect(html).toContain("2 T3 launches with no route");
});

test("cost route: a day with no route rows is nodata", () => {
  expect(buildRouteSection([call({})], LEDGER, "2026-10-01")).toMatchObject({ state: "nodata", lines: [], launches: 0 });
});

test("cost route: a day with ledger steps but no launch rows still shows its steps, and a row whose time is not text is ignored", () => {
  const odd = { ...lrow({}), time: 1764000000 } as unknown as LedgerRow;
  const s = buildRouteSection([], [...LEDGER, odd], DAY);
  expect(s).toMatchObject({ state: "ok", day: DAY, launches: 0, lines: [] });
  expect(s.steps).toEqual([{ authority: "evidence", steps: 2, chiefs: 2 }, { authority: "tier-line", steps: 1, chiefs: 1 }]);
  expect(buildRouteSection([], [odd], DAY)).toMatchObject({ state: "nodata" });
});

test("cost route: the Haiku miss rate counts a leaf ask that was stepped up, from ledger rows the router wrote", () => {
  const dir = mkdtempSync(join(tmpdir(), "cost-miss-"));
  cleanups.push(() => rmSync(dir, { recursive: true, force: true }));
  const ledgerPath = join(dir, "route-ledger.jsonl");
  const route = (...args: string[]) => {
    const r = spawnSync(process.execPath, [join(import.meta.dir, "..", "..", "lanes", "route.mjs"), ...args], {
      encoding: "utf8", env: { PATH: process.env.PATH, HOME: dir, HIMMEL_POLICY_FOLLOWS_HOME: "1", HIMMEL_ROUTE_LEDGER: ledgerPath },
    });
    expect(r.stderr).not.toContain("ledger not written");
    expect([0, 1]).toContain(r.status!);
  };
  const verify = (session: string, line: string, model: string, ...more: string[]) =>
    route("verify", "--helper", "--route-line", line, "--model", model, "--effort", "medium", "--session", session, "--tool-use-id", `${session}-${model}`, ...more);
  const why = ["--reason", "the Haiku extract came back incomplete"];
  verify("s1", "ROUTE: extract", "haiku", "--agent-type", "haiku-worker");
  verify("s1", "ROUTE: extract +1 check:out.txt", "sonnet", ...why);
  verify("s2", "ROUTE: extract", "haiku", "--agent-type", "haiku-worker");
  verify("s4", "ROUTE: extract +1 check:out.txt", "sonnet", ...why);
  const ask = ["ask", "--kind", "edit-list", "--no-lanes", "--record", "--session", "s3"];
  route(...ask, "--tool-use-id", "a1");
  route(...ask, "--tool-use-id", "a2", "--step", "+1", "--authority", "check:out.txt");

  const written = readRouteLedger({ HIMMEL_ROUTE_LEDGER: ledgerPath });
  const rows = written.map((r) => ({ ...r, time: written[0].time }));
  const asks = rows.filter((r) => r.event === "ask" && r.class === "leaf");
  const stepped = rows.find((r) => r.event === "ask" && r.class === "standard")!;
  expect(asks).toHaveLength(3);
  expect(rows.filter((r) => r.event === "deviation" && r.direction === "up")).toHaveLength(2);
  expect(stepped.route_id).not.toBe(asks.find((r) => r.rule === stepped.rule)!.route_id);

  const day = rows[0].time!.slice(0, 10);
  expect(buildRouteSection([], rows, day).haikuMiss).toEqual({ asks: 3, stepped: 2, noSession: 0, rate: 2 / 3 });
  expect(buildRouteSection([call({ tool_use_id: "t1" })], LEDGER, DAY).haikuMiss).toEqual({ asks: 0, stepped: 0, noSession: 0, rate: null });
  expect(buildRouteSection([], [], DAY).haikuMiss).toEqual({ asks: 0, stepped: 0, noSession: 0, rate: null });
});

test("cost route: a step asked by hand and the launch that follows it use up one Haiku ask, not two", () => {
  const dir = mkdtempSync(join(tmpdir(), "cost-pair-"));
  cleanups.push(() => rmSync(dir, { recursive: true, force: true }));
  const ledgerPath = join(dir, "route-ledger.jsonl");
  const route = (...args: string[]) => {
    const r = spawnSync(process.execPath, [join(import.meta.dir, "..", "..", "lanes", "route.mjs"), ...args], {
      encoding: "utf8", env: { PATH: process.env.PATH, HOME: dir, HIMMEL_POLICY_FOLLOWS_HOME: "1", HIMMEL_ROUTE_LEDGER: ledgerPath },
    });
    expect(r.stderr).not.toContain("ledger not written");
    expect([0, 1]).toContain(r.status!);
  };
  const verify = (line: string, model: string, id: string, ...more: string[]) =>
    route("verify", "--helper", "--route-line", line, "--model", model, "--effort", "medium", "--session", "s1", "--tool-use-id", id, ...more);
  verify("ROUTE: extract", "haiku", "h1", "--agent-type", "haiku-worker");
  verify("ROUTE: extract", "haiku", "h2", "--agent-type", "haiku-worker");
  route("ask", "--kind", "extract", "--no-lanes", "--session", "s1", "--step", "+1", "--authority", "check:out.txt");
  verify("ROUTE: extract +1 check:out.txt", "sonnet", "up", "--reason", "the Haiku extract came back incomplete");

  const written = readRouteLedger({ HIMMEL_ROUTE_LEDGER: ledgerPath });
  const rows = written.map((r) => ({ ...r, time: written[0].time }));
  expect(rows.filter((r) => r.event === "ask" && r.class === "standard" && !r.tool_use_id)).toHaveLength(1);
  const day = rows[0].time!.slice(0, 10);
  expect(buildRouteSection([], rows, day).haikuMiss).toMatchObject({ asks: 2, stepped: 1, rate: 0.5 });
});

test("cost route: a launch takes the earlier step asked by hand even with a new Haiku ask between them", () => {
  const leaf = () => lrow({ class: "leaf", rule: "H1", session: "s1" });
  const byHand = lrow({ class: "standard", rule: "H1", session: "s1" });
  const launch = lrow({ event: "step", class: "standard", rule: "H1", session: "s1", tool_use_id: "up" });
  expect(buildRouteSection([], [leaf(), byHand, leaf(), launch], DAY).haikuMiss).toMatchObject({ asks: 2, stepped: 1 });
  expect(buildRouteSection([], [leaf(), leaf(), byHand, launch], DAY).haikuMiss).toMatchObject({ asks: 2, stepped: 1 });
});

test("cost route: an ask of another day is in neither Haiku count, even when it is stepped up on the picked day", () => {
  const leaf = (o: Partial<LedgerRow>) => lrow({ class: "leaf", rule: "H1", ...o });
  const rows = [
    leaf({ session: "s1", time: "2026-11-03T10:00:00.000Z" }),
    lrow({ event: "step", class: "standard", rule: "H1", session: "s1" }),
    leaf({ session: "s2" }),
  ];
  expect(buildRouteSection([], rows, DAY).haikuMiss).toMatchObject({ asks: 1, stepped: 0, rate: 0 });
});

test("cost route: a Haiku ask without a session is left out of the rate and counted beside it", () => {
  const leaf = (o: Partial<LedgerRow>) => lrow({ class: "leaf", rule: "W9", ...o });
  const up = lrow({ event: "step", class: "standard", rule: "W9" });
  const s = buildRouteSection([], [leaf({}), up, leaf({ session: "s1" }), leaf({ time: "2026-11-03T10:00:00.000Z" })], DAY);
  expect(s.haikuMiss).toEqual({ asks: 1, stepped: 0, noSession: 1, rate: 0 });
  const page = (rows: LedgerRow[]) => renderCost({ ...buildCostModel([], DAY), route: buildRouteSection([], rows, DAY) } as never, { open: [] });
  expect(page([leaf({}), leaf({ session: "s1" })])).toContain("1 ask without a session is not counted; a relay launch also has a counted one");
  expect(page([leaf({}), leaf({})])).toContain("2 asks without a session are not counted");
  expect(page([leaf({ session: "s1" })])).not.toContain("without a session");
});

test("cost route: readCost carries the route table read from records.jsonl and the ledger beside it", () => {
  const dir = mkdtempSync(join(tmpdir(), "cost-route-"));
  cleanups.push(() => rmSync(dir, { recursive: true, force: true }));
  const store = join(dir, "usage");
  mkdirSync(store);
  writeFileSync(join(store, "records.jsonl"), [...ROWS, call({ tool_use_id: "t1" }), call({ tool_use_id: "t1", effective_effort: "low", drift: "effort" }), call({ tool_use_id: "t2" })].map((r) => JSON.stringify(r)).join("\n") + "\n");
  writeFileSync(join(store, "route-ledger.jsonl"), LEDGER.map((r) => JSON.stringify(r)).join("\n") + "\n");
  const m = readCost({ HIMMEL_USAGE_STORE: store, PATH: process.env.PATH }, DAY);
  expect(m.route).toMatchObject({ state: "ok", launches: 2, drift: 1 });
  expect(m.route!.lines[0].id).toBe("rule:F-J1");
  expect(readCost({ HIMMEL_USAGE_STORE: join(dir, "absent"), PATH: process.env.PATH }).route).toMatchObject({ state: "nostore" });
});

test("the cost page shows the Haiku miss rate, and no Routing card with no Haiku ask", () => {
  const leaf = (o: Partial<LedgerRow>) => lrow({ event: "ask", class: "leaf", model: "claude-haiku-5-5", session: "c1", ...o });
  const stepped = lrow({ event: "step", class: "standard", model: "claude-sonnet-5-5", authority: "evidence", route_id: "h1h1h1h1h1h1", rule: "H1", session: "c1" });
  const ledger = [leaf({ route_id: "h1h1h1h1h1h1", rule: "H1" }), leaf({ route_id: "h1h1h1h1h1h2", rule: "H1" }), leaf({ route_id: "h1h1h1h1h1h3", rule: "H1" }), leaf({ route_id: "h1h1h1h1h1h4", rule: "H1" }), stepped];
  const { store, env } = seedStore([call({ tool_use_id: "t1" })]);
  writeFileSync(join(store, "route-ledger.jsonl"), ledger.map((r) => JSON.stringify(r)).join("\n") + "\n");
  const html = renderCost(readCost(env, DAY));
  expect(html).toContain("1 of 4 Haiku asks sent again as the same kind of job to a stronger model in the same session (25.0%); a redo under another kind isn't seen");
  expect(html).not.toContain("Haiku misses");
  expect(renderCost(readCost(seedStore([call({ tool_use_id: "t1" })]).env, DAY))).not.toContain("to a stronger model");
});

function seedStore(rows: object[]) {
  const dir = mkdtempSync(join(tmpdir(), "cost-once-"));
  cleanups.push(() => rmSync(dir, { recursive: true, force: true }));
  const store = join(dir, "usage");
  mkdirSync(store);
  writeFileSync(join(store, "records.jsonl"), rows.map((r) => JSON.stringify(r)).join("\n") + "\n");
  return { store, env: { HIMMEL_USAGE_STORE: store, PATH: process.env.PATH, HOME: join(dir, "h") } };
}

test("the cost page shows one unranked codex launch", () => {
  const launch = call({
    session: "codex-fixture", call: "session", tool_use_id: "",
    asked_model: "gpt-6.2-sol", effective_model: "gpt-6.2-sol",
    asked_effort: "medium", effective_effort: "unknown", drift: "unknown",
  });
  const { store, env } = seedStore([launch]);
  writeFileSync(join(store, "route-ledger.jsonl"), JSON.stringify(lrow({ ranked: false })) + "\n");

  const model = readCost(env, DAY);
  expect(model.route).toMatchObject({ launches: 1, unranked: 1 });
  const html = renderCost(model);
  expect(html).toContain("1 unranked launch</p>");
  expect(html).not.toMatch(/HIMMEL-\d+/);
});

test("cost once: one call reads the store once, the same day again reads nothing, a changed store is read again", () => {
  const { store, env } = seedStore(ROWS);
  const before = storeScans();
  const first = readCost(env, DAY);
  expect(storeScans() - before).toBe(1);
  expect(readCost(env, DAY)).toEqual(first);
  expect(readCost(env, "2026-11-03").day).toBe("2026-11-03");
  expect(storeScans() - before).toBe(1);
  appendFileSync(join(store, "records.jsonl"), JSON.stringify(row({ session: "w9", phase: "build", usd: 1 })) + "\n");
  expect(readCost(env, DAY).usd).toBe(54);
  expect(storeScans() - before).toBe(2);
});

test("cost once: the model is the one the usage-read rows build, and the async read gives the same answer", async () => {
  const { env } = seedStore([...ROWS, row({ session: "w1", phase: "build", usd: 12 })]);
  const viaReader = buildCostModel(readPhaseCostRows(env));
  const m = readCost(env);
  expect(m.daily?.usd).toBe(viaReader.usd);
  expect({ ...m, daily: undefined, t3: undefined, route: undefined, fable: undefined }).toEqual({ ...viaReader, daily: undefined, t3: undefined, route: undefined, fable: undefined });
  expect(await readCostAsync(env)).toEqual(m);
});

test.skipIf(!process.env.CI)("cost once: a 50 MiB fixture store is read once, the second call is near instant", () => {
  const dir = mkdtempSync(join(tmpdir(), "cost-big-"));
  cleanups.push(() => rmSync(dir, { recursive: true, force: true }));
  const store = join(dir, "usage");
  mkdirSync(store);
  const line = JSON.stringify(row({ session: "w1", phase: "build", usd: 1 })) + "\n";
  const pad = JSON.stringify({ kind: "tool-call", pad: "x".repeat(900) }) + "\n";
  const big = Buffer.from(line + pad.repeat(Math.ceil((50 * 1024 * 1024) / pad.length)));
  writeFileSync(join(store, "records.jsonl"), big);
  const env = { HIMMEL_USAGE_STORE: store, PATH: process.env.PATH, HOME: join(dir, "h") };
  const t0 = performance.now();
  expect(readCost(env, DAY).state).toBe("ok");
  const first = performance.now() - t0;
  const t1 = performance.now();
  readCost(env, DAY);
  const second = performance.now() - t1;
  console.log(`cost once timing: first ${first.toFixed(0)} ms, second ${second.toFixed(0)} ms on ${(big.length / 1048576).toFixed(0)} MiB`);
  expect(first).toBeLessThan(15_000);
  expect(second).toBeLessThan(250);
});

test("cost async: the route ledger is read off the event loop, once per change", async () => {
  const { store, env } = seedStore([row({ session: "w1", phase: "build", usd: 1 })]);
  writeFileSync(join(store, "route-ledger.jsonl"), [lrow({ route_id: "a" }), lrow({ route_id: "b" })].map((r) => JSON.stringify(r)).join("\n") + "\n");
  const before = ledgerReads();
  const first = await readRouteLedgerAsync(env);
  expect(first).toEqual(readRouteLedger(env));
  expect(first).toHaveLength(2);
  expect(await readRouteLedgerAsync(env)).toEqual(first);
  expect(ledgerReads() - before).toBe(1);
  appendFileSync(join(store, "route-ledger.jsonl"), JSON.stringify(lrow({ route_id: "c" })) + "\n");
  expect(await readRouteLedgerAsync(env)).toHaveLength(3);
  expect(ledgerReads() - before).toBe(2);
});

test.skipIf(process.getuid?.() === 0)("cost async: a ledger that could not be read is read again once it can, never kept as empty", async () => {
  const { store, env } = seedStore([row({ session: "w1", phase: "build", usd: 1 })]);
  const file = join(store, "route-ledger.jsonl");
  writeFileSync(file, JSON.stringify(lrow({ route_id: "a" })) + "\n");
  chmodSync(file, 0o000);
  const blocked = await readRouteLedgerAsync(env);
  chmodSync(file, 0o644);
  expect(await readRouteLedgerAsync(env)).toHaveLength(1);
  expect(blocked).toEqual([]);
});

test("cost async: a missing ledger is no rows", async () => {
  const { env } = seedStore([row({ session: "w1", phase: "build", usd: 1 })]);
  expect(await readRouteLedgerAsync(env)).toEqual([]);
});

test("cost async: T3 turns are read off the event loop, once per change, and match the sync read", async () => {
  const { env, home } = makeT3Home(T3_TURNS, T3_TITLES);
  const before = t3Reads();
  const first = await readT3TurnsAsync(env);
  expect(first).toEqual(readT3Turns(env));
  expect(first!.length).toBeGreaterThan(0);
  expect(await readT3TurnsAsync(env)).toEqual(first);
  expect(t3Reads() - before).toBe(1);
  const when = new Date(Date.now() + 5000);
  utimesSync(join(home, "userdata", "statev2.sqlite"), when, when);
  expect(await readT3TurnsAsync(env)).toEqual(first);
  expect(t3Reads() - before).toBe(2);
});

test("cost async: no T3 database is null and an unreadable one is null", async () => {
  const { env, home } = makeT3Home([], {});
  expect(await readT3TurnsAsync({ ...env, T3CODE_HOME: join(home, "nowhere") })).toBeNull();
  writeFileSync(join(home, "userdata", "statev2.sqlite"), "not a database");
  expect(await readT3TurnsAsync(env)).toBeNull();
});

test("cost async: the async read answers the same as the sync read with a T3 database", async () => {
  const { env } = makeT3Home(T3_TURNS, T3_TITLES);
  expect(await readCostAsync(env, T3_DAY)).toEqual(readCost(env, T3_DAY));
});

const worlds: TelemetryWorld[] = [];
afterEach(() => { for (const w of worlds.splice(0)) w.cleanup(); });
function costWorld(mode: "telemetry" | "" = "telemetry") {
  const w = telemetryWorld(mode);
  worlds.push(w);
  w.writeUsage([...ROWS, row({ session: "w1", phase: "build", usd: 12 }), { ...ROWS[0], calls: 0, session: "closed" }]);
  return w;
}
const pageOf = (m: any) => ({ state: m.state, day: m.day, days: m.days, usd: m.usd, mark: m.mark, calls: m.calls, models: m.models, phases: m.phases });

test("I4/I5/I10 telemetry mode: the Cost page model from the store equals the ledger read and is the same after the ledger is gone", async () => {
  const w = costWorld();
  w.ingestLedgers();
  const expected = pageOf(readCost(w.legacy(), DAY));
  expect(expected.state).toBe("ok");
  const scans = storeScans(), turns = t3Reads(), ledger = ledgerReads();
  expect(pageOf(await readCostAsync(w.env, DAY))).toEqual(expected);
  rmSync(w.files.usage);
  rmSync(w.files.usage + ".manifest.json", { force: true });
  expect(pageOf(await readCostAsync(w.env, DAY))).toEqual(expected);
  expect(storeScans()).toBe(scans);
  expect(t3Reads()).toBe(turns);
  expect(ledgerReads()).toBe(ledger);
});

test("cost: telemetry keeps mixed transcript costs separate from Codex dollars", async () => {
  const w = costWorld();
  w.writeUsage([
    row({ phase: "build", lane: "codex", model: "gpt-6.1-sol", usd: 2 }),
    row({ phase: "review", lane: "other", model: "claude-sonnet-5-5,gpt-6.1-sol", calls: 2, usd: 3 }),
  ]);
  w.ingestLedgers();
  const daily = (await readCostAsync(w.env, DAY)).daily!;
  expect(daily.usd).toBe(5);
  expect(daily.providers).toContainEqual({ name: "Codex", usd: 2 });
  expect(daily.providers).toContainEqual({ name: "Other", usd: 3 });
});

test("I10 telemetry mode: the sections the store does not carry yet say so, and no T3 database is opened for them", async () => {
  const w = costWorld();
  const { home } = makeT3Home(T3_TURNS, T3_TITLES, w.root);
  w.env.T3CODE_HOME = home;
  w.ingestLedgers();
  const turns = t3Reads();
  const m = await readCostAsync(w.env, DAY);
  expect(m.state).toBe("ok");
  expect(m.t3).toMatchObject({ state: "nostore", providers: [], reason: expect.stringContaining("telemetry store") });
  expect(m.route).toMatchObject({ state: "nostore", lines: [], reason: expect.stringContaining("telemetry store") });
  expect(t3Reads()).toBe(turns);
});

test("I4/I10 telemetry mode: a missing store is no store, says the telemetry store is missing, creates nothing and reads no ledger", async () => {
  const w = costWorld();
  const scans = storeScans();
  const m = await readCostAsync(w.env, DAY);
  expect(m).toMatchObject({ state: "nostore", usd: null, phases: [], telemetry: { state: "missing" } });
  expect(m.coverageNote).toContain("missing");
  expect(w.storeCreated()).toBe(false);
  expect(storeScans()).toBe(scans);
  expect(readCost(w.legacy(), DAY).state).toBe("ok");
});

test("I10 telemetry mode: the page names a missing store and every section the store does not carry", async () => {
  const w = costWorld();
  const missing = renderCost(await readCostAsync(w.env, DAY), { open: [] });
  expect(missing).toContain("Telemetry store is missing");
  expect(missing).not.toContain("usage-compute.sh");
  w.ingestLedgers();
  const page = renderCost(await readCostAsync(w.env, DAY), { open: [] });
  expect(page).toContain("T3 turn usage is not in the telemetry store yet");
  expect(page).toContain("Route calls and the route ledger are not in the telemetry store yet");
  expect(renderCost(readCost(w.legacy(), DAY), { open: [] })).not.toContain("telemetry store");
});

test("I10 telemetry mode: a stale store keeps its rows and says how old it is; an incomplete one withholds them", async () => {
  const w = costWorld();
  w.ingestLedgers();
  const stale = await readCostAsync(w.env, DAY, { now: Date.now() + 3 * 3600_000 });
  expect(stale).toMatchObject({ state: "ok", usd: readCost(w.legacy(), DAY).usd, telemetry: { state: "stale" } });
  expect(stale.coverageNote).toContain("stale");
  expect(renderCost(stale, { open: [] })).toContain("stale");
  w.amend("UPDATE jsonl_ingest_cursors SET complete=0");
  const incomplete = await readCostAsync(w.env, DAY);
  expect(incomplete).toMatchObject({ state: "nostore", phases: [], telemetry: { state: "incomplete" } });
  expect(incomplete.coverageNote).toContain("incomplete");
});

const LA = "aaaaaaaaaaaaaaaa", LB = "bbbbbbbbbbbbbbbb";
const FABLE = "claude-fable-5-2";
const vrow = (ts: string, account: string, fable_used: string, reset: string) => ({ ts, account, fable_used, seven_day_reset: reset });
const VERDICT = [
  vrow("2026-11-04T08:00:00Z", LA, "20", "2026-11-08T00:00:00Z"), vrow("2026-11-07T20:00:00Z", LA, "40", "2026-11-08T00:00:00Z"),
  vrow("2026-11-08T01:00:00Z", LA, "3", "2026-11-15T00:00:00Z"), vrow("2026-11-04T14:00:00Z", LB, "10", "2026-11-10T00:00:00Z"),
];
const noRoutes = { calls: [], ledger: [] };
const rcall = (o: Partial<RouteCallRow> & { session: string; route_id: string }): RouteCallRow => ({
  kind: "route-call", day: DAY, tool_use_id: "", call: "session", ask_source: "ledger", effective_model: FABLE, effective_effort: "high", drift: "none", ...o,
});

test("fable by login: two logins switched mid-day render one row per login and week", () => {
  const rows = [row({ session: "w1", phase: "build", usd: 4, calls: 2, model: FABLE, account: LA }), row({ session: "w1", phase: "build", usd: 6, calls: 3, model: FABLE, account: LB })];
  const s = buildFableByLogin(rows, VERDICT, noRoutes, null);
  expect(s.rows.map((r) => [r.account, r.week, r.fable_usd, r.fable_calls])).toEqual([[LB, "2026-11-10T00:00:00Z", 6, 3], [LA, "2026-11-08T00:00:00Z", 4, 2]]);
});

test("fable by login: a row mixing Fable and Opus is shown apart and not priced as Fable", () => {
  const rows = [row({ session: "w1", phase: "build", usd: 4, model: FABLE, account: LA }), row({ session: "w1", phase: "review", usd: 9, calls: 5, model: `${FABLE},claude-opus-5-5`, account: LA })];
  const [r] = buildFableByLogin(rows, VERDICT, noRoutes, null).rows;
  expect([r.fable_usd, r.mixed_usd, r.mixed_calls]).toEqual([4, 9, 5]);
});

test("fable by login: a worker run and a helper run are each counted in exactly one of the spare, routed and unrouted counts", () => {
  const rows = [
    row({ session: "w1", phase: "build", usd: 3, model: FABLE, account: LA }), row({ session: "agent-h1", parent: "w1", phase: "agent", class: "subagent", usd: 2, model: FABLE, account: LA }),
    row({ session: "w3", phase: "build", usd: 1, model: FABLE, account: LA }),
  ];
  const routes = {
    calls: [rcall({ session: "w1", route_id: "r1" }), rcall({ session: "w1", route_id: "r2", call: "helper", tool_use_id: "t1" }), rcall({ session: "w3", route_id: "none" })],
    ledger: [{ event: "ask", route_id: "r1", rule: "W5", spare: { account: LA } }, { event: "ask", route_id: "r2", rule: "H1" }] as LedgerRow[],
  };
  const s = buildFableByLogin(rows, VERDICT, routes, null);
  const sum = (k: "spare_runs" | "routed_runs" | "unrouted_runs") => s.rows.reduce((a, r) => a + r[k], 0);
  expect([sum("spare_runs"), sum("routed_runs"), sum("unrouted_runs")]).toEqual([1, 1, 1]);
});

test("fable by login: the allowance used at the reset is the last ledger reading before the login's reset", () => {
  const rows = [row({ session: "w1", phase: "build", usd: 4, model: FABLE, account: LA })];
  const [r] = buildFableByLogin(rows, VERDICT, noRoutes, null).rows;
  expect([r.week, r.used_at_reset, r.window]).toEqual(["2026-11-08T00:00:00Z", 40, "fable"]);
});

test("fable by login: a day that starts at the login's reset belongs to the next week, and a reset eight days out is not this day's week", () => {
  const verdict = [vrow("2026-11-04T08:00:00Z", LA, "20", "2026-11-08T00:00:00Z"), vrow("2026-11-08T01:00:00Z", LA, "3", "2026-11-15T00:00:00Z")];
  const rows = [row({ session: "w1", phase: "build", usd: 1, model: FABLE, account: LA, day: "2026-11-07" }), row({ session: "w1", phase: "build", usd: 2, model: FABLE, account: LA, day: "2026-11-08" }), row({ session: "w1", phase: "build", usd: 4, model: FABLE, account: LA, day: "2026-10-31" })];
  expect(buildFableByLogin(rows, verdict, noRoutes, null).rows.map((r) => [r.week, r.fable_usd])).toEqual([["2026-11-15T00:00:00Z", 2], ["2026-11-08T00:00:00Z", 1], [null, 4]]);
});

test("fable by login: a worker run takes its own calls' login, not its helper's, and dollars are rounded once", () => {
  const rows = [
    row({ session: "w1", phase: "build", usd: 0.01004, model: FABLE, account: LA, calls: 5 }), row({ session: "agent-h1", parent: "w1", phase: "agent", class: "subagent", usd: 0.01004, model: FABLE, account: LA, calls: 1 }),
    row({ session: "agent-h2", parent: "w1", phase: "agent", class: "subagent", usd: 1, model: FABLE, account: LB, calls: 9 }),
  ];
  const s = buildFableByLogin(rows, VERDICT, { calls: [rcall({ session: "w1", route_id: "none" })], ledger: [] }, null);
  expect(s.rows.find((r) => r.account === LA)?.unrouted_runs).toBe(1);
  expect(s.rows.find((r) => r.account === LB)?.unrouted_runs).toBe(0);
  expect(s.rows.find((r) => r.account === LA)?.fable_usd).toBe(0.0201);
});

test("fable by login: launches routed on the reading and their Fable spend count only runs whose route id names a spare row", () => {
  const rows = [row({ session: "w1", phase: "build", usd: 3, model: FABLE, account: LA }), row({ session: "w2", phase: "build", usd: 5, model: FABLE, account: LA }), row({ session: "w3", phase: "build", usd: 7, model: "claude-opus-5-5", account: LA })];
  const routes = {
    calls: [rcall({ session: "w1", route_id: "r1" }), rcall({ session: "w2", route_id: "r2" })],
    ledger: [{ event: "ask", route_id: "r1", rule: "W5", spare: { account: LA } }, { event: "ask", route_id: "r2", rule: "W5" }] as LedgerRow[],
  };
  const [r] = buildFableByLogin(rows, VERDICT, routes, { value: "yes", account: LA, left: "30.0" }).rows;
  expect([r.fable_usd, r.spare_usd, r.spare_runs, r.routed_runs, r.reading?.value]).toEqual([8, 3, 1, 1, "yes"]);
});

const NOW_S = Date.parse("2026-12-18T12:00:00Z") / 1000;
const iso = (h: number) => new Date((NOW_S + h * 3600) * 1000).toISOString().replace(".000Z", "Z");
const wrow = (ts: string, account: string, weekly: string, resetIn: number, fable?: string) =>
  ({ ts, account, seven_day: weekly, seven_day_reset: iso(resetIn), ...(fable === undefined ? {} : { fable_used: fable, fable_reset: iso(resetIn) }) });

test("login weeks: each login's latest reading with a future reset gives one row, sorted by reset", () => {
  const verdict = [wrow(iso(-30), LA, "50", 52, "10"), wrow(iso(-2), LA, "60", 52, "20"), wrow(iso(-1), LB, "80", 3, "40")];
  expect(buildLoginWeeks(verdict, NOW_S).map((x) => [x.account, x.weekly_used, x.fable_used, x.reset_at, x.fable_reset_at, x.seen_at])).toEqual([
    [LB, 80, 40, iso(3), iso(3), iso(-1)], [LA, 60, 20, iso(52), iso(52), iso(-2)],
  ]);
});

test("login weeks: a login whose last reset is past, or whose account is `?` or `unknown`, is left out", () => {
  const verdict = [wrow(iso(-5), LA, "50", -1, "10"), wrow(iso(-5), "?", "50", 5, "10"), wrow(iso(-5), "unknown", "50", 5, "10"), wrow(iso(-5), LB, "50", 5, "10")];
  expect(buildLoginWeeks(verdict, NOW_S).map((x) => x.account)).toEqual([LB]);
});

test("login weeks: a row with no `fable_used` shows Fable as null, not 0", () => {
  const [x] = buildLoginWeeks([wrow(iso(-1), LA, "50", 5)], NOW_S);
  expect([x.fable_used, x.fable_reset_at, x.weekly_used]).toEqual([null, null, 50]);
});

const nowIso = (h: number) => new Date(Date.now() + h * 3600_000).toISOString();
const loginsModel = (fable: unknown) => ({ ...buildCostModel(ROWS, DAY), fable });
const fableOf = (logins: unknown[], state = "nodata") => ({ state, reading: null, rows: [], basis: "b", logins });

test("cost page: the Fable card lists each current login with Fable used, weekly used and `resets in Nh`", () => {
  const html = renderCost(loginsModel(fableOf([
    { account: LA, reset_at: nowIso(3), weekly_used: 61, fable_used: 17, fable_reset_at: nowIso(3), seen_at: nowIso(-2) },
    { account: LB, reset_at: nowIso(52), weekly_used: 88, fable_used: 46, fable_reset_at: nowIso(52), seen_at: nowIso(-1) },
  ])), { open: [] });
  expect(html).toContain("Fable by login");
  for (const s of ["aaaaaaaa", "bbbbbbbb", "resets in 3h", "resets in 52h", "61%", "17%", "88%", "46%", "2h ago"]) expect(html).toContain(s);
  expect(html).not.toContain(LA);
});

test("cost page: a nostore or empty Fable section renders no card and no error", () => {
  for (const fable of [fableOf([], "nostore"), fableOf([]), undefined])
    expect(renderCost(loginsModel(fable), { open: [] })).not.toMatch(/Fable by login|undefined|NaN/);
});

function costEnv(verdict: unknown[]) {
  const dir = mkdtempSync(join(tmpdir(), "cost-logins-"));
  cleanups.push(() => rmSync(dir, { recursive: true, force: true }));
  const store = join(dir, "usage");
  mkdirSync(store);
  writeFileSync(join(store, "records.jsonl"), ROWS.map((r) => JSON.stringify(r)).join("\n") + "\n");
  writeFileSync(join(dir, "verdict.jsonl"), verdict.map((r) => JSON.stringify(r)).join("\n") + "\n");
  return { dir, env: { HIMMEL_USAGE_STORE: store, CADENCE_USAGE_LEDGER: join(dir, "verdict.jsonl"), PATH: process.env.PATH ?? "" } };
}
const liveVerdict = () => [{ ts: nowIso(-1), account: LA, seven_day: "40", seven_day_reset: nowIso(30), fable_used: "5", fable_reset: nowIso(30) }];

test("cost model: readCost never runs the usage preflight", () => {
  const { dir, env } = costEnv(liveVerdict());
  const bin = join(dir, "bin"), marker = join(dir, "spawned"), cache = join(dir, "cache.json");
  mkdirSync(bin);
  for (const n of ["bash", "sh", "node", "bun"]) { writeFileSync(join(bin, n), `#!/bin/sh\necho ${n} >> ${marker}\n`); chmodSync(join(bin, n), 0o755); }
  writeFileSync(cache, "{}");
  const m = readCost({ ...env, PATH: bin, CADENCE_USAGE_CACHE: cache }, DAY);
  expect(m.fable!.logins.length).toBe(1);
  expect(existsSync(marker)).toBe(false);
  expect(readFileSync(cache, "utf8")).toBe("{}");
});

test("cost model: `fable.logins` is an array on every path", async () => {
  const { env } = costEnv(liveVerdict());
  const sync = readCost(env, DAY), viaAsync = await readCostAsync(env, DAY);
  expect(sync.fable!.logins.map((x) => x.account)).toEqual([LA]);
  expect(viaAsync.fable!.logins).toEqual(sync.fable!.logins);
  const bare = mkdtempSync(join(tmpdir(), "cost-nostore-logins-"));
  cleanups.push(() => rmSync(bare, { recursive: true, force: true }));
  expect(readCost({ HIMMEL_USAGE_STORE: join(bare, "absent"), PATH: process.env.PATH }).fable!.logins).toEqual([]);
  const w = costWorld();
  w.ingestLedgers();
  const tel = await readCostAsync(w.env, DAY);
  expect(tel.telemetry).toBeDefined();
  expect(tel.fable!.logins).toEqual([]);
});
