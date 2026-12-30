// test-nav-layers (plan Q11, spec 5.10): the bar keeps its three areas on every machine, and shows a Chief or
// Maintainer entry only when GET /api/layers says its page's source read is present.
import { afterEach, describe, expect, test } from "bun:test";
import { execFileSync } from "node:child_process";
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import * as nav from "../public/nav.js";
import { ledgerReads, t3Reads } from "../cost";
import { t3ToolScans } from "../t3-tool-health";
import { layersOf } from "../layers";
import { startServer } from "../server";

const STUB = join(import.meta.dir, "stub-himmelctl.js");
const TOKEN = "a".repeat(64);
const NOW = Date.parse("2026-11-01T09:30:00Z");
const DAY = "2026-10-31";
const KP = "ACME";
const TICKET = `${KP}-1`;
const cleanups: (() => void)[] = [];
afterEach(() => { while (cleanups.length) cleanups.pop()!(); });

const n = nav as any;
const areasOf = (html: string) => [...html.matchAll(/data-open-area="([^"]+)"/g)].map((m) => m[1]);
const AREA_IDS = ["status", "configuration", "telemetry"];
const idsOf = (html: string) => [...html.matchAll(/data-page="([^"]+)"/g)].map((m) => m[1]);
const ABSENT = { shift: false, report: false, fleet: false, toolhealth: false, workflow: false, cost: false };
const PRESENT = { shift: true, report: true, fleet: true, toolhealth: true, workflow: true, cost: true };

function machine(maintainer: boolean, extra?: (dir: string, env: Record<string, string | undefined>) => void) {
  const dir = mkdtempSync(join(tmpdir(), "nav-layers-"));
  const home = join(dir, "home"), root = join(dir, "root");
  mkdirSync(home); mkdirSync(root);
  execFileSync("git", ["init", "-q", root]);
  const env: Record<string, string | undefined> = { PATH: process.env.PATH, HOME: home, CONFIG_UI_HIMMELCTL: STUB, CONFIG_UI_IDLE_MS: "60000" };
  extra?.(dir, env);
  if (maintainer) {
    const handover = join(dir, "handover"), store = join(dir, "usage"), state = join(dir, "state");
    mkdirSync(handover); mkdirSync(store); mkdirSync(state);
    writeFileSync(join(store, "records.jsonl"), "");
    writeFileSync(join(state, "status-events.jsonl"), [
      { ts: `${DAY}T10:00:00Z`, event: "live", key: TICKET, pr: "" },
      { ts: `${DAY}T10:20:00Z`, event: "pr-open", key: TICKET, pr: "11" },
    ].map((e) => JSON.stringify(e)).join("\n") + "\n");
    const ledger = join(dir, "eval-runs.jsonl");
    writeFileSync(ledger, JSON.stringify({ kind: "eval-run", eval: "leg-trajectory", run_id: "leg-1", status: "ok", ts: `${DAY}T12:00:00Z`, lane: "native", model: "m", config: {},
      meta: { leg: true, started_ts: Date.parse(`${DAY}T12:00:00Z`), tool_health: [{ agent: { id: "main" }, tool: "Bash", calls: 3, failures: 0, errors: 0, denials: 0, day: DAY }] } }) + "\n");
    Object.assign(env, { HANDOVER_DIR: handover, HIMMEL_USAGE_STORE: store, TICKET_STATUS_STATE_DIR: state, HIMMEL_EVAL_RUNS_LEDGER: ledger });
  }
  const s = startServer({ onIdle: () => {}, port: 0, root, token: TOKEN, now: () => NOW, env });
  cleanups.push(() => { s.stop(); rmSync(dir, { recursive: true, force: true }); });
  return async () => {
    const r = await fetch(`http://127.0.0.1:${s.port}/api/layers`, { headers: { "x-himmel-token": TOKEN } });
    expect(r.status).toBe(200);
    return r.json();
  };
}

describe("test-nav-layers", () => {
  test("an adopter machine (every maintainer source absent): no Chief or Maintainer entry, no Soaks", async () => {
    const layers = await machine(false)();
    expect(layers).toEqual(ABSENT);
    const html = n.railMarkup({ token: TOKEN, current: "config", layers });
    expect(areasOf(html)).toEqual(AREA_IDS);
    expect(idsOf(html)).toEqual(["status", "config", "board", "judges", "health", "agentsetup", "docs"]);
    expect(idsOf(html)).not.toContain("soaks");
  });

  test("a maintainer machine (the sources present): every entry, still no Soaks", async () => {
    const layers = await machine(true)();
    expect(layers).toEqual(PRESENT);
    const html = n.railMarkup({ token: TOKEN, current: "config", layers });
    expect(areasOf(html)).toEqual(AREA_IDS);
    expect(idsOf(html)).toEqual(["status", "config", "board", "judges", "shift", "report", "fleet", "toolhealth", "workflow", "cost", "health", "agentsetup", "docs"]);
    expect(idsOf(html)).not.toContain("soaks");
  });

  test("an entry shows only when present, and no area goes with it", () => {
    const only = (o: Record<string, boolean>) => n.navLinks({ here: "console", token: TOKEN, current: "config", layers: { ...ABSENT, ...o } }).map((l: { id: string }) => l.id);
    expect(only({ cost: true })).toEqual(["status", "config", "board", "judges", "cost", "health", "agentsetup", "docs"]);
    expect(areasOf(n.railMarkup({ token: TOKEN, current: "config", layers: { ...ABSENT, fleet: true } }))).toEqual(AREA_IDS);
    expect(areasOf(n.railMarkup({ token: TOKEN, current: "config" }))).toEqual(AREA_IDS);
  });

  test("one Board, and no console, config chief or preview label anywhere on the rail", () => {
    for (const here of ["console", "agui"]) {
      const labels = n.navLinks({ here, token: TOKEN, current: "fleet", run: "r1", layers: PRESENT }).map((l: { label: string }) => l.label);
      expect(labels.filter((l: string) => /board/i.test(l))).toEqual(["Board"]);
      for (const l of [...labels, ...n.GROUPS.map((g: { label: string }) => g.label)]) expect(l).not.toMatch(/console|config chief|preview/i);
    }
    expect(n.GROUPS.map((g: { label: string }) => g.label)).toEqual(["Project", "Chief", "Maintainer", "System"]);
    expect(readFileSync(join(import.meta.dir, "../public/index.html"), "utf8")).not.toMatch(/config chief/i);
  });

  test("the landing follows the layers: a hidden page lands on Configure", () => {
    expect(n.landingPage("shift", ABSENT)).toBe("config");
    expect(n.landingPage("cost", ABSENT)).toBe("config");
    expect(n.landingPage("health", ABSENT)).toBe("health");
    expect(n.landingPage("shift", PRESENT)).toBe("shift");
  });

  test("GET /api/layers only tests that each page's files exist: it scans no route ledger and no T3 store", async () => {
    const layers = machine(false, (dir, env) => {
      const store = join(dir, "usage"), t3 = join(dir, "t3", "userdata");
      mkdirSync(store); mkdirSync(t3, { recursive: true });
      writeFileSync(join(store, "records.jsonl"), "");
      writeFileSync(join(store, "route-ledger.jsonl"), JSON.stringify({ event: "launch", ts: `${DAY}T10:00:00Z` }) + "\n");
      writeFileSync(join(t3, "statev2.sqlite"), "");
      Object.assign(env, { HIMMEL_USAGE_STORE: store, T3CODE_HOME: join(dir, "t3") });
    });
    const before = [ledgerReads(), t3Reads(), t3ToolScans()];
    expect(await layers()).toEqual({ ...ABSENT, toolhealth: true, cost: true });
    expect([ledgerReads(), t3Reads(), t3ToolScans()]).toEqual(before);
  });

  test("Cost shows for the sources the Cost page reads: a rotated records segment or T3 turns, else it is hidden", () => {
    const dir = mkdtempSync(join(tmpdir(), "nav-layers-cost-"));
    cleanups.push(() => rmSync(dir, { recursive: true, force: true }));
    const cost = (env: Record<string, string>) => layersOf({ HOME: join(dir, "home"), ...env }, join(dir, "rounds")).cost;
    const store = join(dir, "usage"), t3 = join(dir, "t3", "userdata");
    mkdirSync(store); mkdirSync(t3, { recursive: true });
    expect(cost({ HIMMEL_USAGE_STORE: store, T3CODE_HOME: join(dir, "t3") })).toBe(false);
    writeFileSync(join(store, "records.jsonl.1"), "");
    expect(cost({ HIMMEL_USAGE_STORE: store })).toBe(true);
    writeFileSync(join(t3, "statev2.sqlite"), "");
    expect(cost({ T3CODE_HOME: join(dir, "t3") })).toBe(true);
  });

  test("Tool health shows on a station whose only tool rows are T3's, as GET /api/tool-health reads them", async () => {
    const layers = machine(false, (dir, env) => {
      mkdirSync(join(dir, "t3", "userdata"), { recursive: true });
      writeFileSync(join(dir, "t3", "userdata", "statev2.sqlite"), "");
      env.T3CODE_HOME = join(dir, "t3");
    });
    expect((await layers()).toolhealth).toBe(true);
  });

  test("the current page stays on the rail while the layers are unknown or say absent", () => {
    for (const layers of [undefined, ABSENT]) {
      expect(idsOf(n.railMarkup({ token: TOKEN, current: "shift", layers }))).toContain("shift");
      expect(idsOf(n.railMarkup({ here: "agui", token: TOKEN, current: "fleet", layers }))).toContain("fleet");
      expect(idsOf(n.railMarkup({ token: TOKEN, current: "config", layers }))).not.toContain("shift");
    }
  });

  test("a run page keeps Fleet on the rail while the layers are unknown", () => {
    expect(idsOf(n.railMarkup({ here: "agui", token: TOKEN, current: "run", run: "r1" }))).toContain("fleet");
    expect(idsOf(n.railMarkup({ here: "agui", token: TOKEN, current: "run", run: "r1", layers: ABSENT }))).not.toContain("fleet");
  });

  test("the AG-UI Shell keeps the layers unknown when GET /api/layers answers an error", () => {
    const shell = readFileSync(join(import.meta.dir, "../agui-web/src/Shell.tsx"), "utf8");
    expect(shell).toMatch(/fetch\("\/api\/layers"[^\n]*\.then\(\(r\) => \(r\.ok \? r\.json\(\) : undefined\)\)\.then\(setLayers\)/);
  });
});

const APP_IMPORT_STUBS: Record<string, unknown> = {
  renderInventory: () => "", renderTriage: () => "", renderHeader: () => "", renderProbe: () => "", reviewGateDraft: () => [],
  renderHealth: () => "", verdict: () => ({ cls: "off", word: "No data" }), parseView: () => ({ mode: "project", project: null, tab: "broken", row: null }), projectVerdict: () => ({ word: "All clear" }), chiefLiveFor: () => undefined,
  renderToolHealth: () => "", toolHealthLoader: () => ({}), toolHealthHref: () => "",
  boardRefreshDue: () => false, driftSince: () => null, placeRows: () => () => {}, renderBoard: () => "", pinsFromSearch: () => [], searchWithPins: () => "", togglePin: () => ({ pins: [], msg: "" }),
  renderWorkflow: () => "", parseWorkflowRoute: () => null, renderCost: () => "", renderSoaks: () => "", statusPage: () => ({ render: () => "", mount: () => () => {}, load: async () => {} }), newAsks: () => [], loadNeeds: async () => null, bellPanel: () => null, settingsPanel: () => null, sizeBars: () => {}, barControls: () => ({ set() {}, read() {}, stop() {} }), openArea: () => {}, scrollLinks: () => {}, renderAgentSetup: () => "",
  apiRolesDraft: () => null, render: () => "",
  renderShift: () => "",
  renderReport: () => "", reportBar: () => "",
  fleetDot: () => ({ cls: "off", title: "" }), healthDot: () => ({ cls: "off", title: "" }), navLinks: () => [], parseLanding: n.parseLanding, railMarkup: () => "",
  applyTheme: () => "dark", storedTheme: () => "dark", themeStorage: () => null, toggleTheme: () => "dark", landingPage: n.landingPage,
};

function landed(page: string) {
  const src = readFileSync(join(import.meta.dir, "../public/app.js"), "utf8").replace(/^import .*$/gm, "")
    .concat("\nglobalThis.__route = route;\nglobalThis.__page = () => currentPage.id;\n");
  const urls: string[] = [];
  let answer!: (layers: unknown) => void;
  const layersReply = new Promise((done) => { answer = done; });
  const el = () => ({ textContent: "", innerHTML: "", hidden: false, focus() {}, setSelectionRange() {}, querySelectorAll: () => [], addEventListener() {}, removeEventListener() {}, classList: { toggle() {} }, setAttribute() {} });
  const location = { hash: `#t=${TOKEN}&page=${page}`, pathname: "/", search: "", host: "x" };
  const g = globalThis as Record<string, unknown>;
  const names = [...Object.keys(APP_IMPORT_STUBS), "document", "location", "history", "fetch", "addEventListener", "__route", "__page"];
  const saved = names.map((k) => [k, k in g, g[k]] as const);
  cleanups.push(() => { for (const [k, had, v] of saved) { if (had) g[k] = v; else delete g[k]; } });
  Object.assign(g, {
    ...APP_IMPORT_STUBS,
    document: { querySelector: el, querySelectorAll: () => [], getElementById: el, activeElement: null, addEventListener() {}, documentElement: { dataset: {} } },
    location, history: { replaceState: (_a: unknown, _b: unknown, u: string) => { urls.push(u); location.hash = u.slice(u.indexOf("#")); } },
    fetch: (url: string) => url === "/api/layers" ? layersReply.then((j) => ({ ok: true, json: async () => j })) : new Promise(() => {}),
    addEventListener() {},
  });
  new Function("setInterval", src)(() => 0);
  return {
    urls, page: () => (g.__page as () => string)(),
    go: (hash: string) => { location.hash = hash; (g.__route as () => void)(); },
    answer: async (layers: unknown) => { answer(layers); await new Promise((r) => setTimeout(r, 20)); },
  };
}

describe("test-nav-layers landing", () => {
  test("a page= landing on a hidden page opens Configure once the layers answer", async () => {
    const app = landed("shift");
    expect(app.page()).toBe("shift");
    await app.answer(ABSENT);
    expect(app.page()).toBe("config");
    expect(app.urls.at(-1)).toBe("/#/config");
  });

  test("a user who moved to another page before GET /api/layers answered is never bounced to Configure", async () => {
    const app = landed("shift");
    app.go("#/cost");
    const seen = app.urls.length;
    await app.answer(ABSENT);
    expect(app.page()).toBe("cost");
    expect(app.urls.slice(seen)).toEqual([]);
  });
});

describe("test-nav-layers login", () => {
  test("a signed-out tab keeps Fleet on the rail, and signing in loads GET /api/layers again", async () => {
    const src = readFileSync(join(import.meta.dir, "../public/app.js"), "utf8").replace(/^import .*$/gm, "");
    let signedIn = false;
    const clicks: ((e: unknown) => void)[] = [];
    const els: Record<string, any> = {};
    const el = (k: string) => (els[k] ??= { textContent: "", innerHTML: "", hidden: false, focus() {}, querySelectorAll: () => [], addEventListener() {}, classList: { toggle() {} }, setAttribute() {} });
    const reply = (body: unknown) => Promise.resolve(signedIn ? { ok: true, status: 200, json: async () => body } : { ok: false, status: 401, json: async () => ({}) });
    const stubs: Record<string, unknown> = {
      ...APP_IMPORT_STUBS, parseLanding: n.parseLanding, navLinks: n.navLinks, railMarkup: n.railMarkup,
      document: { querySelector: el, querySelectorAll: () => [], getElementById: el, activeElement: null, documentElement: { dataset: {} }, addEventListener: (t: string, fn: (e: unknown) => void) => { if (t === "click") clicks.push(fn); } },
      location: { hash: "", pathname: "/", search: "", host: "x", assign() {} }, history: { replaceState() {} },
      fetch: (url: string) => url === "/api/layers" ? reply(PRESENT) : url === "/api/fleet-token" ? reply({ token: TOKEN }) : new Promise(() => {}),
      addEventListener() {},
    };
    const g = globalThis as Record<string, unknown>;
    const saved = Object.keys(stubs).map((k) => [k, k in g, g[k]] as const);
    cleanups.push(() => { for (const [k, had, v] of saved) { if (had) g[k] = v; else delete g[k]; } });
    Object.assign(g, stubs);
    const settle = () => new Promise((r) => setTimeout(r, 20));
    new Function("setInterval", src)(() => 0);
    await settle();
    expect(idsOf(el("#pages").innerHTML)).toContain("fleet");
    expect(idsOf(el("#pages").innerHTML)).not.toContain("cost");
    signedIn = true;
    const link = { getAttribute: () => "/agui/#t=" };
    for (const fn of clicks) fn({ type: "click", preventDefault() {}, target: { closest: (s: string) => (s === 'a[href^="/agui/"]' ? link : null) } });
    await settle();
    expect(idsOf(el("#pages").innerHTML)).toContain("cost");
    expect(idsOf(el("#pages").innerHTML)).toContain("shift");
  });

  test("a slow signed-out 401 that lands after the signed-in 200 does not overwrite it", async () => {
    const src = readFileSync(join(import.meta.dir, "../public/app.js"), "utf8").replace(/^import .*$/gm, "");
    let release!: () => void;
    const slow = new Promise<void>((done) => { release = done; });
    let calls = 0;
    const clicks: ((e: unknown) => void)[] = [];
    const els: Record<string, any> = {};
    const el = (k: string) => (els[k] ??= { textContent: "", innerHTML: "", hidden: false, focus() {}, querySelectorAll: () => [], addEventListener() {}, classList: { toggle() {} }, setAttribute() {} });
    const ok = (body: unknown) => ({ ok: true, status: 200, json: async () => body });
    const stubs: Record<string, unknown> = {
      ...APP_IMPORT_STUBS, parseLanding: n.parseLanding, navLinks: n.navLinks, railMarkup: n.railMarkup,
      document: { querySelector: el, querySelectorAll: () => [], getElementById: el, activeElement: null, documentElement: { dataset: {} }, addEventListener: (t: string, fn: (e: unknown) => void) => { if (t === "click") clicks.push(fn); } },
      location: { hash: "", pathname: "/", search: "", host: "x", assign() {} }, history: { replaceState() {} },
      fetch: (url: string) => url === "/api/layers"
        ? (calls++ === 0 ? slow.then(() => ({ ok: false, status: 401, json: async () => ({}) })) : Promise.resolve(ok(PRESENT)))
        : url === "/api/fleet-token" ? Promise.resolve(ok({ token: TOKEN })) : new Promise(() => {}),
      addEventListener() {},
    };
    const g = globalThis as Record<string, unknown>;
    const saved = Object.keys(stubs).map((k) => [k, k in g, g[k]] as const);
    cleanups.push(() => { for (const [k, had, v] of saved) { if (had) g[k] = v; else delete g[k]; } });
    Object.assign(g, stubs);
    const settle = () => new Promise((r) => setTimeout(r, 20));
    new Function("setInterval", src)(() => 0);
    await settle();
    const link = { getAttribute: () => "/agui/#t=" };
    for (const fn of clicks) fn({ type: "click", preventDefault() {}, target: { closest: (s: string) => (s === 'a[href^="/agui/"]' ? link : null) } });
    await settle();
    expect(calls).toBeGreaterThan(1);
    expect(idsOf(el("#pages").innerHTML)).toContain("cost");
    release();
    await settle();
    expect(idsOf(el("#pages").innerHTML)).toContain("cost");
    expect(idsOf(el("#pages").innerHTML)).toContain("shift");
  });
});
