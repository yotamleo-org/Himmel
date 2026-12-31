import { test, expect, afterEach } from "bun:test";
import { execFileSync } from "node:child_process";
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { PAGES, navLinks, parseLanding } from "../public/nav.js";
import { renderCost } from "../public/cost.js";
import { startServer } from "../server";
import { buildRouteSection, ledgerReads, readRouteLedgerAsync, type PhaseCostRow } from "../cost";
import { telemetryWorld } from "./telemetry-fixture";

const STUB = join(import.meta.dir, "stub-himmelctl.js");
const TOKEN = "t".repeat(64);
const DAY = "2026-11-04";
const cleanups: (() => void)[] = [];
afterEach(() => { while (cleanups.length) cleanups.pop()!(); });

const row = (o: Partial<PhaseCostRow> & { phase: string; usd: number | null }): PhaseCostRow => ({
  kind: "phase-cost", day: DAY, session: "s", parent: null, lane: "claude", class: "worker", model: "claude-sonnet-5-5",
  phase_rule: "v1", calls: 1, in: 100, out: 10, cache_read: 1000, cc_5m: 0, cc_1h: 0, mark: "derived", ...o,
});
const ROWS = [
  row({ session: "w1", phase: "build", usd: 10 }),
  row({ session: "c1", phase: "chief-turns", class: "chief", usd: 20, mark: "counted" }),
  row({ session: "w1", phase: "review", usd: 4, model: "claude-opus-5-5,ACME-9260-x" }),
];

function boot(ledgerLines = 0) {
  const dir = mkdtempSync(join(tmpdir(), "cost-route-"));
  const store = join(dir, "usage"), home = join(dir, "home"), root = join(dir, "root");
  mkdirSync(store); mkdirSync(home); mkdirSync(root);
  writeFileSync(join(store, "records.jsonl"), ROWS.map((r) => JSON.stringify(r)).join("\n") + "\n");
  if (ledgerLines) {
    const one = JSON.stringify({ event: 0, route_id: "aaaaaaaaaaaa", rule: "F-J1", time: `${DAY}T10:00:00.000Z`, asked: {}, pad: "x".repeat(200) }) + "\n";
    writeFileSync(join(store, "route-ledger.jsonl"), one.repeat(ledgerLines));
  }
  execFileSync("git", ["init", "-q", root]);
  const s = startServer({ onIdle: () => {}, port: 0, root, token: TOKEN, env: { PATH: process.env.PATH, CONFIG_UI_HIMMELCTL: STUB, CONFIG_UI_IDLE_MS: "60000", HOME: home, HIMMEL_USAGE_STORE: store } });
  cleanups.push(() => { s.stop(); rmSync(dir, { recursive: true, force: true }); });
  return `http://127.0.0.1:${s.port}`;
}

test("cost route: GET only, behind the token, answers the page model read from the phase-cost rows", async () => {
  const base = boot();
  const url = `${base}/api/cost`;
  expect((await fetch(url)).status).toBe(401);
  expect((await fetch(url, { method: "POST", headers: { "X-Himmel-Token": TOKEN } })).status).toBe(405);
  const r = await (await fetch(url, { headers: { "X-Himmel-Token": TOKEN } })).json();
  expect(r).toMatchObject({ state: "ok", day: DAY, usd: 34, calls: 3 });
  expect(r.phases.map((p: { id: string }) => p.id)).toEqual(["chief", "build", "review"]);
  expect(JSON.stringify(r)).not.toMatch(/HIMMEL-/);
});

test("cost route: the page's browser half is served, and what a visitor sees carries no ticket key", async () => {
  const base = boot();
  const js = await fetch(`${base}/cost.js`);
  expect(js.status).toBe(200);
  expect(js.headers.get("content-type")).toContain("javascript");
  const model = await (await fetch(`${base}/api/cost`, { headers: { "X-Himmel-Token": TOKEN } })).json();
  const html = renderCost(model, { open: model.phases.map((p: { id: string }) => p.id) });
  expect(html).toContain("Claude cost by phase, at list prices");
  expect(html).not.toMatch(/HIMMEL-/);
});

test("cost route: route-authorization: 401 without a token, 405 on POST, 200 on an authenticated GET", async () => {
  const base = boot();
  const url = `${base}/api/cost`;
  expect((await fetch(url)).status).toBe(401);
  expect((await fetch(url, { method: "POST", headers: { "X-Himmel-Token": TOKEN } })).status).toBe(405);
  expect((await fetch(url, { method: "PUT", headers: { "X-Himmel-Token": TOKEN } })).status).toBe(405);
  expect((await fetch(url, { headers: { "X-Himmel-Token": TOKEN } })).status).toBe(200);
});

function bootTelemetry(seed: boolean) {
  const w = telemetryWorld();
  const root = join(w.root, "root");
  mkdirSync(root);
  execFileSync("git", ["init", "-q", root]);
  if (seed) { w.writeUsage(ROWS); w.ingestLedgers(); rmSync(w.files.usage); }
  const s = startServer({ onIdle: () => {}, port: 0, root, token: TOKEN, env: { ...w.env, CONFIG_UI_HIMMELCTL: STUB, CONFIG_UI_IDLE_MS: "60000" } });
  cleanups.push(() => { s.stop(); w.cleanup(); });
  return { w, base: `http://127.0.0.1:${s.port}` };
}

test("cost route: telemetry mode answers from the store with the ledger gone, GET only, and writes nothing", async () => {
  const { w, base } = bootTelemetry(true);
  const db = join(w.telemetryDir, "himmel-telemetry.db"), before = readFileSync(db);
  const url = `${base}/api/cost`;
  const model = await (await fetch(url, { headers: { "X-Himmel-Token": TOKEN } })).json();
  expect(model).toMatchObject({ state: "ok", day: DAY, usd: 34, calls: 3, telemetry: { mode: "telemetry", state: "ok" } });
  expect((await fetch(url, { method: "POST", headers: { "X-Himmel-Token": TOKEN } })).status).toBe(405);
  expect(readFileSync(db).equals(before)).toBe(true);
});

test("cost route: telemetry mode with no store answers 200 as an explicit missing, and creates no store", async () => {
  const { w, base } = bootTelemetry(false);
  const r = await fetch(`${base}/api/cost`, { headers: { "X-Himmel-Token": TOKEN } });
  expect(r.status).toBe(200);
  expect(await r.json()).toMatchObject({ state: "nostore", telemetry: { state: "missing" } });
  expect(w.storeCreated()).toBe(false);
});

test("cost route: partial source is never all-provider or invoices", async () => {
  const base = boot();
  const model = await (await fetch(`${base}/api/cost`, { headers: { "X-Himmel-Token": TOKEN } })).json();
  const basis = "Claude transcript usage at list prices; not invoices. Native Codex and other provider stores are not included.";
  expect(model.basis).toBe(basis);
  expect(model.coverageNote).toBe("Collection freshness and completeness unknown");
  const html = renderCost(model, { open: [] });
  expect(html).toContain(basis);
  expect(html).not.toMatch(/all[- ]provider|every provider/i);
});

test("cost route: ?day= is passed through and an invalid day is a 400", async () => {
  const base = boot();
  const get = (q: string) => fetch(`${base}/api/cost${q}`, { headers: { "X-Himmel-Token": TOKEN } });
  expect(await (await get("?day=2026-11-03")).json()).toMatchObject({ state: "nodata", day: "2026-11-03" });
  expect(await (await get(`?day=${DAY}`)).json()).toMatchObject({ state: "ok", day: DAY, calls: 3 });
  expect((await get("?day=yesterday")).status).toBe(400);
});

test("cost route: a slow cost read does not hold up another route", async () => {
  const base = boot(400_000);
  let busy = true, probes = 0;
  const cost = fetch(`${base}/api/cost`, { headers: { "X-Himmel-Token": TOKEN } }).then(async (r) => { expect(r.status).toBe(200); await r.json(); }).finally(() => { busy = false; });
  while (busy) {
    const probe = await fetch(`${base}/cost.js`);
    expect(probe.status).toBe(200);
    await probe.text();
    probes++;
  }
  await cost;
  expect(probes).toBeGreaterThan(3);
});

test("the cost ledger yields to the event loop as it reads each MiB", async () => {
  const dir = mkdtempSync(join(tmpdir(), "cost-ledger-"));
  cleanups.push(() => rmSync(dir, { recursive: true, force: true }));
  const file = join(dir, "route-ledger.jsonl");
  const chunks = 16;
  const line = JSON.stringify({ event: "ask", pad: "x".repeat(1024) }) + "\n";
  const count = Math.ceil(chunks * (1 << 20) / line.length);
  writeFileSync(file, line.repeat(count));
  const before = ledgerReads();
  let turns = 0;
  const tick = () => {
    if (ledgerReads() > before) turns++;
    timer = setImmediate(tick);
  };
  let timer = setImmediate(tick);
  try {
    expect(await readRouteLedgerAsync({ HIMMEL_ROUTE_LEDGER: file })).toHaveLength(count);
    expect(turns).toBeGreaterThan(chunks / 2);
  } finally { clearImmediate(timer); }
});

test("cost route: a default-day answer is the same on a second call and with ?day= naming that day", async () => {
  const base = boot();
  const get = async (q: string) => (await fetch(`${base}/api/cost${q}`, { headers: { "X-Himmel-Token": TOKEN } })).text();
  const first = await get("");
  expect(await get("")).toBe(first);
  expect(await get(`?day=${DAY}`)).toBe(first);
});

test("cost nav: the rail lists Cost on both documents and the chief's landing opens it", () => {
  expect(PAGES.map((p: { id: string }) => p.id)).toContain("cost");
  for (const here of ["console", "agui"] as const)
    expect(navLinks({ here, token: TOKEN, current: "cost", layers: { cost: true } }).filter((l: { current: boolean }) => l.current).map((l: { label: string }) => l.label)).toEqual(["Cost"]);
  expect(parseLanding(`#t=${"a".repeat(8)}&page=cost`)).toEqual({ token: "a".repeat(8), page: "cost" });
});

const line = (o: Record<string, unknown>) => ({
  id: "rule:F-W1", name: "Rule F-W1", baseline: false, launches: 3, asked: "sonnet/medium", effective: "opus/high", drift: 2, unknown: 0,
  calls: 0, over: 0, share: null, haikuShare: null, flag: false, ...o,
});
const routeModel = (route: Record<string, unknown>) => ({
  state: "nodata", route: { state: "ok", day: DAY, launches: 5, noRoute: 0, drift: 0, unknown: 0, unranked: 0, lines: [], steps: [], haikuMiss: { asks: 0, stepped: 0, rate: null },
    buildsNoEstimate: 0, t3Opus: [], t3NoRoute: 0, notRecorded: ["design and docs routes with kind drift"], basis: "route basis text", ...route },
});

test("cost route table: a day with route rows draws asked, effective, drift and unknown per rule", () => {
  const html = renderCost(routeModel({ lines: [line({}), line({ id: "rule:H10", name: "Rule H10", launches: 1, asked: "haiku/low", effective: "haiku/low", drift: 0 })] }), {});
  expect(html).toContain("Rule F-W1");
  expect(html).toContain("sonnet/medium");
  expect(html).toContain("opus/high");
  expect(html).toMatch(/Rule F-W1.*?<td class="n">2<\/td>/s);
  expect(html).toContain("no drift");
  expect(html).toContain("route basis text");
});

test("cost route table: an unknown row is drawn as unknown, never as no drift", () => {
  const html = renderCost(routeModel({ unknown: 2, lines: [line({ id: "rule:Z", name: "Rule Z", drift: 0, unknown: 2 })] }), {});
  const row = html.match(/<tr[^>]*>(?:(?!<\/tr>).)*Rule Z(?:(?!<\/tr>).)*<\/tr>/s)![0];
  expect(row).toContain("unknown");
  expect(row).not.toContain("no drift");
});

test("cost route table: a launch with no ask is drawn as not asked, never as no drift", () => {
  const html = renderCost(routeModel({ noRoute: 2, lines: [line({ id: "none:brief-drafter", name: "No route: brief-drafter", asked: "not asked", drift: 0, unknown: 0 })] }), {});
  const row = html.match(/<tr[^>]*>(?:(?!<\/tr>).)*No route: brief-drafter(?:(?!<\/tr>).)*<\/tr>/s)![0];
  expect(row).toContain('<td class="n mute">not asked</td>');
  expect(row).not.toContain("no drift");
});

test("cost route table: a pin drift column counts what ran off the pin, and says no pin where none is known", () => {
  const html = renderCost(routeModel({ lines: [
    line({ id: "rule:P1", name: "Rule P1", drift: 0, callDrift: 0, pinDrift: 4, pinned: 4 }),
    line({ id: "rule:P2", name: "Rule P2", drift: 0, callDrift: 0, pinDrift: 0, pinned: 2 }),
    line({ id: "rule:P3", name: "Rule P3", drift: 0, callDrift: 0, pinDrift: 0, pinned: 0 }),
    line({ id: "rule:P4", name: "Rule P4", drift: 0, callDrift: 0, pinDrift: 0, pinned: 0, pinUnknown: 2 }),
  ] }), {});
  expect(html.match(/<tr[^>]*>(?:(?!<\/tr>).)*Rule P4(?:(?!<\/tr>).)*<\/tr>/s)![0]).toContain('<td class="n unk">unknown</td><td class="n">0</td></tr>');
  expect(html).toContain("pin drift</th>");
  const rowOf = (name: string) => html.match(new RegExp(`<tr[^>]*>(?:(?!</tr>).)*${name}(?:(?!</tr>).)*</tr>`, "s"))![0];
  expect(rowOf("Rule P1")).toContain('<td class="n">4</td><td class="n">0</td></tr>');
  expect(rowOf("Rule P2")).toContain('<td class="n mute">no pin drift</td>');
  expect(rowOf("Rule P3")).toContain('<td class="n mute">no pin</td>');
  expect(rowOf("Rule P3")).not.toContain("no pin drift");
});

test("cost route table: steps by authority, launches with no route and the baseline label", () => {
  const html = renderCost(routeModel({
    noRoute: 4, steps: [{ authority: "tier-line", steps: 7, chiefs: 2 }],
    lines: [line({ id: "baseline:brief-drafter", name: "Before the ledger: brief-drafter", baseline: true, asked: "not asked", effective: "opus/high", drift: 1 })],
  }), {});
  expect(html).toContain("tier-line");
  expect(html).toMatch(/4 launches with no route/);
  expect(html).toContain("baseline");
  expect(html).toContain("design and docs routes with kind drift");
  expect(html).toContain("not recorded");
});

test("cost route table: no route rows and no steps draw no route table", () => {
  expect(renderCost(routeModel({ launches: 0 }), {})).not.toContain("Asked against effective");
});

test("cost route table: each rule shows launches, the over-100k share, the Haiku share and the over-20% mark", () => {
  const call = (id: string, model: string, over: number) => ({
    kind: "route-call" as const, day: DAY, session: "s", tool_use_id: id, call: "helper" as const, ask_source: "ledger", route_id: id,
    effective_model: model, effective_effort: "low", drift: "none", calls: 8, calls_over_100k: over,
  });
  const route = buildRouteSection(
    [call("a", "claude-haiku-5-5", 3), call("b", "claude-haiku-5-5", 1), call("c", "claude-sonnet-5-6", 1)],
    [{ event: "ask", route_id: "a", rule: "H1" }, { event: "ask", route_id: "b", rule: "H1" }, { event: "ask", route_id: "c", rule: "S1" }],
  );
  const html = renderCost({ state: "nodata", route }, {});
  const rowOf = (name: string) => html.match(new RegExp(`<tr[^>]*>(?:(?!</tr>).)*${name}(?:(?!</tr>).)*</tr>`, "s"))![0];
  expect(html).toContain('<th class="n">over 100k</th><th class="n">Haiku over 100k</th>');
  expect(rowOf("Rule H1")).toContain('<td class="n">2</td><td class="n">25.0%</td><td class="n">25.0% <b class="mk over"');
  expect(rowOf("Rule H1")).toContain(">over 20%</b></td>");
  expect(rowOf("Rule S1")).toContain('<td class="n">1</td><td class="n">12.5%</td><td class="n">—</td>');
  expect(rowOf("Rule S1")).not.toContain("over 20%");
});

test("cost route table: exactly 20% is not flagged, and steps with no rule lines draw no share columns", () => {
  const route = buildRouteSection(
    [{ kind: "route-call", day: DAY, session: "s", tool_use_id: "a", call: "helper", ask_source: "ledger", route_id: "a",
      effective_model: "claude-haiku-5-5", effective_effort: "low", drift: "none", calls: 5, calls_over_100k: 1 }],
    [{ event: "ask", route_id: "a", rule: "H1" }],
  );
  const at = renderCost({ state: "nodata", route }, {});
  expect(at).toContain('<td class="n">20.0%</td><td class="n">20.0%</td>');
  const none = renderCost(routeModel({ steps: [{ authority: "tier-line", steps: 1, chiefs: 1 }] }), {});
  expect(none).not.toContain("Haiku over 100k");
});

test("daily and weekly deviations exclude historical mismatch refusals and flag missing prices", () => {
  const event = "deviation";
  const time = DAY + "T12:00:00Z";
  const reason = "The change spans provider APIs";
  const ledger = [
    { time, event: "refusal", refusal: "mismatch" },
    { time, event, reason, direction: "up", cost_delta: 0.5 },
    { time, event, reason, direction: "down", cost_delta: -0.2 },
    { time: "2026-10-29T12:00:00Z", event, direction: "up" },
    { time: "2026-10-28T12:00:00Z", event, direction: "up" },
  ];
  const section = buildRouteSection([], ledger, DAY);
  expect(section.deviations).toEqual({ count: 2, up: 1, down: 1, topReasons: [{ reason, count: 2 }], costDelta: 0.15 });
  const shared = "a".repeat(60);
  const samePrefix = ["alpha", "beta"].map((suffix) => ({ time, event, reason: shared + suffix }));
  expect(buildRouteSection([], samePrefix, DAY).deviations?.topReasons).toEqual(samePrefix.map(({ reason }) => ({ reason, count: 1 })));
  expect(section.weeklyDeviations).toContain("3 (2 up, 1 down)");
  expect(buildRouteSection([], [...ledger, { time, event }], DAY).deviations?.costDelta).toBe("unpriced");
});
