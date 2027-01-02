import { test, expect, afterEach } from "bun:test";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { DOCS_URL, PAGES, fleetDot, healthDot, navLinks, pageHref, parseLanding } from "../public/nav.js";
import * as nav from "../public/nav.js";
import { landingOf, launchUrl, startServer } from "../server";

const TOKEN = "a".repeat(64);
const RUN = "0b6e1c2a-3f4d-4e5f-8a9b-0c1d2e3f4a5b";
const LAYERS = { fleet: true, toolhealth: true, cost: true };
const BASE = "http://127.0.0.1:4242";

test("the rail runs Project, Chief, Maintainer, System on every page, plus Run at the end of Chief when a run is open", () => {
  const rail = ["Status", "Configure", "Fleet", "Tool health", "Cost", "Health", "Checks", "Judges", "Agent setup", "Docs"];
  expect(navLinks({ here: "console", current: "config", layers: LAYERS }).map((l) => l.label)).toEqual(rail);
  expect(navLinks({ here: "agui", current: "fleet", layers: LAYERS }).map((l) => l.label)).toEqual(rail);
  expect(navLinks({ here: "agui", current: "run", run: RUN, layers: LAYERS }).map((l) => l.label)).toEqual([...rail.slice(0, 3), "Run", ...rail.slice(3)]);
});

test("the Board is gone from the rail on every page, and its old landings open the Breakdown of Status", () => {
  for (const here of ["console", "agui"] as const) {
    for (const p of PAGES) expect(navLinks({ here, current: p.id }).map((l) => l.label).filter((l) => /board|roadmap|kanban/i.test(l))).toEqual([]);
  }
  for (const page of ["board", "roadmap", "kanban"]) {
    expect(parseLanding(`#t=${TOKEN}&page=${page}`)).toEqual({ token: TOKEN, page: "status", q: "view=breakdown" });
  }
});

test("Settings and Setup are gone from the rail: Configure is the one entry, page id config", () => {
  const ids = navLinks({ here: "console", current: "config" }).map((l) => l.id);
  expect(ids.filter((i) => i === "config")).toHaveLength(1);
  expect(ids).not.toContain("setup");
  expect(PAGES.map((p) => p.label)).not.toContain("Settings");
  expect(PAGES.map((p) => p.label)).not.toContain("Setup");
});

test("the old Setup landing and page=configure resolve to Configure, Setup with the Secrets tile picked", () => {
  expect(parseLanding(`#t=${TOKEN}&page=setup`)).toEqual({ token: TOKEN, page: "config", tile: "secrets" });
  expect(parseLanding(`#t=${TOKEN}&page=configure`)).toEqual({ token: TOKEN, page: "config" });
  expect(parseLanding(`#t=${TOKEN}&page=config`)).toEqual({ token: TOKEN, page: "config" });
});

const APP_IMPORT_STUBS: Record<string, unknown> = {
  renderInventory: () => "", renderTriage: () => "", renderHeader: () => "", renderProbe: () => "", reviewGateDraft: () => [],
  renderHealth: () => "", verdict: () => ({ cls: "off", word: "No data" }), parseView: () => ({ mode: "project", project: null, tab: "broken", row: null }), projectVerdict: () => ({ word: "All clear" }), chiefLiveFor: () => undefined,
  renderToolHealth: () => "", toolHealthLoader: () => ({}), toolHealthHref: () => "",
  boardAddress: (q, v) => nav.boardAddress(q, v),
  renderCost: () => "", renderChecks: () => "", renderJudges: () => "", statusPage: () => ({ render: () => "", mount: () => () => {}, load: async () => {} }), newAsks: () => [], loadNeeds: async () => null, bellPanel: () => null, settingsPanel: () => null, sizeBars: () => {}, barControls: () => ({ set() {}, read() {}, stop() {} }), openArea: () => {}, shareKey: () => {}, scrollLinks: () => {}, renderAgentSetup: () => "",
  apiRolesDraft: () => null, render: () => "",
  lunaPage: () => ({}), addressOf: () => "", settingsPage: () => ({ html: () => "", drawn() {}, load: async () => {}, route() {}, tracker: () => null }),
  fleetDot: () => ({ cls: "off", title: "" }), healthDot: () => ({ cls: "off", title: "" }), navLinks: () => [], parseLanding: () => null, railMarkup: () => "",
  STALE_LINK: "", applyTheme: () => "dark", storedTheme: () => "dark", themeStorage: () => null, toggleTheme: () => "dark", landingPage: (p) => p,
};

async function landedOn(hash: string, search = "") {
  const src = readFileSync(join(import.meta.dir, "../public/app.js"), "utf8").replace(/^import .*$/gm, "");
  const urls: string[] = [];
  const painted: unknown[] = [];
  const el = () => ({ textContent: "", innerHTML: "", hidden: false, focus() {}, setSelectionRange() {} });
  const g = globalThis as Record<string, unknown>;
  const names = [...Object.keys(APP_IMPORT_STUBS), "document", "location", "history", "fetch", "addEventListener"];
  const saved = Object.fromEntries(names.map((n) => [n, g[n]]));
  Object.assign(g, {
    ...APP_IMPORT_STUBS,
    render: (_f: unknown, c: unknown) => { painted.push(c); return ""; },
    document: { querySelector: el, querySelectorAll: () => [], getElementById: el, activeElement: null, addEventListener() {} },
    location: { hash, pathname: "/", search, host: "x" }, history: { replaceState: (_a: unknown, _b: unknown, u: string) => urls.push(u) },
    fetch: () => new Promise(() => {}), addEventListener() {},
  });
  try { new Function("setInterval", src)(() => 0); } finally { for (const n of names) { if (saved[n] === undefined) delete g[n]; else g[n] = saved[n]; } }
  return { urls, tile: (painted.at(-1) as { tile?: string } | undefined)?.tile ?? null };
}

test("the old #/setup and #/configure routes land on Configure, #/setup with the Secrets tile open", async () => {
  expect(await landedOn("#/setup")).toEqual({ urls: ["/#/config?tile=secrets"], tile: "secrets" });
  expect(await landedOn("#/configure")).toEqual({ urls: ["/#/config"], tile: null });
  expect(await landedOn("#/config?tile=tracker")).toEqual({ urls: [], tile: "tracker" });
  expect(await landedOn("#/health")).toEqual({ urls: [], tile: null });
  expect((await landedOn("#/config?tile=__proto__")).tile).toBeNull();
  expect((await landedOn("#/config?tile=nope")).tile).toBeNull();
});

test("every old address of the Board leads to the part of Status that answers it, and keeps its version and ticket", async () => {
  for (const [from, to] of [
    ["#/board", "#/status?view=breakdown"],
    ["#/roadmap", "#/status?view=breakdown"],
    ["#/roadmap/v1.1.3", "#/status?view=breakdown&v=v1.1.3"],
    ["#/kanban", "#/status?view=breakdown"],
    ["#/board?v=all", "#/status?view=breakdown"],
    ["#/board?v=v1.1.3&at=PROJ-7", "#/status?view=breakdown&v=v1.1.3&t=PROJ-7"],
    ["#/board?tab=nv", "#/status?view=breakdown&v=none"],
    ["#/board/", "#/status?view=breakdown"],
    ["#/roadmap/v1.2.3+build.4", "#/status?view=breakdown&v=v1.2.3%2Bbuild.4"],
    ["#/roadmap/R%26D/", "#/status?view=breakdown&v=R%26D"],
    ["#/roadmap/50%", "#/status?view=breakdown&v=50%25"],
    ["#/board?tab=chains", "#/status?view=waves"],
    ["#/board?tab=chains&v=v1.1.3&at=PROJ-7", "#/status?view=waves&v=v1.1.3&t=PROJ-7"],
    ["#/board?tab=chains&why=PROJ-7.PROJ-8", "#/status?view=waves&t=PROJ-7"],
    ["#/board?v=all&tab=tidy", "#/health"],
  ]) expect([from, (await landedOn(from)).urls]).toEqual([from, ["/" + to]]);
});

test("the old #/workflow routes land on the Status page's Workflow view", async () => {
  for (const hash of ["#/workflow", "#/workflow?phase=build", "#/workflow/eval", "#/workflow&w=w1&s=2", "#s-l.commit"]) {
    expect((await landedOn(hash)).urls).toEqual(["/#/status?view=workflow"]);
  }
  expect((await landedOn("", "?phase=build")).urls).toEqual(["/?phase=build#/status?view=workflow"]);
  expect((await landedOn("#/workflow", "?pins=PROJ-1")).urls).toEqual(["/?pins=PROJ-1#/status?view=workflow"]);
  expect(parseLanding(`#t=${TOKEN}&page=workflow`)).toEqual({ token: TOKEN, page: "status", q: "view=workflow" });
});

test("the retired Shift page is off the rail and its routes redirect to Status Live", async () => {
  expect(PAGES.map((p) => p.id)).not.toContain("shift");
  for (const hash of ["#/shift", "#/shift/2026-10-27T08%3A00%2B01%3A00", "#/shift?all=1"]) {
    expect((await landedOn(hash)).urls).toEqual(["/#/status?view=live"]);
  }
  expect((await landedOn("#/shift", "?pins=PROJ-1")).urls).toEqual(["/?pins=PROJ-1#/status?view=live"]);
  expect(parseLanding(`#t=${TOKEN}&page=shift`)).toEqual({ token: TOKEN, page: "status", q: "view=live" });
});

test("the retired Morning report page is off the rail and its routes redirect to Status Now", async () => {
  expect(PAGES.map((p) => p.id)).not.toContain("report");
  for (const hash of ["#/report", "#/report?day=2026-10-27", "#/report/2026-10-27"]) {
    expect((await landedOn(hash)).urls).toEqual(["/#/status?view=now"]);
  }
  expect((await landedOn("#/report", "?pins=PROJ-1")).urls).toEqual(["/?pins=PROJ-1#/status?view=now"]);
  expect(parseLanding(`#t=${TOKEN}&page=report`)).toEqual({ token: TOKEN, page: "status", q: "view=now" });
});

test("an old address of Soaks & Rollouts opens Health, and the page is gone", async () => {
  expect(PAGES.map((p) => p.id)).not.toContain("soaks");
  for (const hash of ["#/soaks", "#/soaks?all=1"]) expect((await landedOn(hash)).urls).toEqual(["/#/health"]);
  expect(parseLanding(`#t=${TOKEN}&page=soaks`)).toEqual({ token: TOKEN, page: "health" });
});

test("from the AG-UI pages the Configure link carries the token in the fragment", () => {
  expect(navLinks({ here: "agui", current: "fleet" }).find((l) => l.id === "config")!.href).toBe("/#/config");
});

test("the rail ends with Docs, an external link to DOCS_URL that is never the current page and carries no token", () => {
  for (const here of ["console", "agui"] as const) {
    const docs = navLinks({ here, current: "config" }).at(-1)!;
    expect(docs).toMatchObject({ id: "docs", label: "Docs", href: DOCS_URL, current: false, external: true });
    expect(docs.href).not.toContain(TOKEN);
  }
});

test("exactly the current page is marked current", () => {
  const links = navLinks({ here: "agui", current: "run", run: RUN });
  expect(links.filter((l) => l.current).map((l) => l.id)).toEqual(["run"]);
});

test("from the console, its own pages are in-document routes", () => {
  const by = Object.fromEntries(navLinks({ here: "console", current: "config", layers: LAYERS }).map((l) => [l.id, l.href]));
  expect(by.config).toBe("#/config");
  expect(by.health).toBe("#/health");
  expect(by.fleet).toBe("/agui/");
});

test("from the AG-UI page, every link names its page and nothing else, so an address that is copied or pictured opens nothing", () => {
  const links = navLinks({ here: "agui", current: "run", run: RUN, layers: LAYERS });
  const by = Object.fromEntries(links.map((l) => [l.id, l.href]));
  expect(by.config).toBe("/#/config");
  expect(by.health).toBe("/#/health");
  expect(by.fleet).toBe("/agui/");
  expect(by.run).toBe(`/agui/#run=${RUN}`);
  expect(pageHref({ here: "agui", id: "health" })).toBe(by.health);
});

test("the console reads its landing fragment: the token and the page, never an unknown page", () => {
  expect(parseLanding(`#t=${TOKEN}`)).toEqual({ token: TOKEN, page: "config" });
  expect(parseLanding(`#t=${TOKEN}&page=health`)).toEqual({ token: TOKEN, page: "health" });
  expect(parseLanding(`#t=${TOKEN}&page=fleet`)).toEqual({ token: TOKEN, page: "config" });
  expect(parseLanding(`#t=${TOKEN}&page=nope`)).toEqual({ token: TOKEN, page: "config" });
  expect(parseLanding("#/health")).toBeNull();
  expect(parseLanding("#t=not-hex")).toBeNull();
});

test("the Fleet status dot: ok, warn when degraded, fail when the fleet cannot be read", () => {
  expect(fleetDot({ census: "ok" }, null).cls).toBe("ok");
  expect(fleetDot({ census: "degraded" }, null).cls).toBe("warn");
  expect(fleetDot({ census: "unavailable" }, null).cls).toBe("fail");
  expect(fleetDot(null, "the token was refused").cls).toBe("fail");
  expect(fleetDot(null, null).cls).toBe("off");
  for (const d of [fleetDot({ census: "ok" }, null), fleetDot(null, "x")]) expect(d.title.length).toBeGreaterThan(0);
});

test("the Health status dot takes the verdict's ok, warn and fail, and is off until a verdict exists", () => {
  expect(healthDot({ cls: "ok", word: "All clear" }).cls).toBe("ok");
  expect(healthDot({ cls: "warn", word: "Needs a look" }).cls).toBe("warn");
  expect(healthDot({ cls: "fail", word: "Act now" }).cls).toBe("fail");
  expect(healthDot({ cls: "off", word: "No data" }).cls).toBe("off");
  expect(healthDot({ cls: "fail", word: "Act now" }).title).toBe("health: Act now");
});

test("himmelctl ui opens Status once a project is set up or a chief works here, else Configure", () => {
  const home = mkdtempSync(join(tmpdir(), "landing-")), env = { PATH: process.env.PATH, HOME: home, HIMMELCTL_CACHE_DIR: home };
  try {
    expect(landingOf(env)).toBe("config");
    expect(landingOf({ ...env, HANDOVER_DIR: home })).toBe("status");
    writeFileSync(join(home, "state.json"), JSON.stringify({ targets: {}, given: { [home]: { adoptedAt: "2026-12-31T10:00:00Z" } } }));
    expect(landingOf(env)).toBe("status");
  } finally { rmSync(home, { recursive: true, force: true }); }
  for (const landing of ["status", "config"] as const) {
    const url = launchUrl(BASE, TOKEN, { landing });
    expect(url).toBe(`${BASE}/#t=${TOKEN}&page=${landing}`);
    expect(parseLanding(new URL(url).hash)?.page).toBe(landing);
  }
  expect(launchUrl(BASE, TOKEN, { landing: "config", agui: "fleet" })).toBe(`${BASE}/agui/#t=${TOKEN}`);
  expect(launchUrl(BASE, TOKEN, { landing: "config", agui: RUN })).toBe(`${BASE}/agui/#t=${TOKEN}&run=${RUN}`);
});

const railIds = (html: string) => [...html.matchAll(/data-page="([^"]+)"/g)].map((m) => m[1]);
const railOf = (current: string) => (nav as any).railMarkup({ current, layers: LAYERS, dots: {}, waiting: 0 }) as string;

test("the console rail markup holds the same child ids on Health as on Judges, and no picker", () => {
  const health = railOf("health"), judges = railOf("judges");
  expect(railIds(health)).toEqual(railIds(judges));
  expect(railIds(health).length).toBeGreaterThan(0);
  expect(health).not.toContain("picker");
  expect(health).not.toContain("<select");
});

test("railItems(p) is the page ids plus the docs link for every page", () => {
  const ids = PAGES.map((x) => x.id);
  for (const p of PAGES) expect((nav as any).railItems(p.id, LAYERS)).toEqual([...ids, "docs"]);
  expect((nav as any).railItems("run", LAYERS)).toEqual([...ids.slice(0, 3), "run", ...ids.slice(3), "docs"]);
  for (const p of PAGES) expect(railIds(railOf(p.id))).toEqual((nav as any).railItems(p.id, LAYERS));
});

const AREA_PAGES = {
  status: ["status"],
  configuration: ["config", "checks", "agentsetup"],
  telemetry: ["fleet", "toolhealth", "cost", "health", "judges"],
};
const linksOf = (html: string) => [...html.matchAll(/<a [^>]*data-page="([^"]+)"[^>]*>/g)].map((m) => ({ id: m[1], hidden: / hidden\b/.test(m[0]) }));
const shownOf = (html: string) => linksOf(html).filter((l) => !l.hidden).map((l) => l.id);
const areasOf = (html: string) => [...html.matchAll(/<button [^>]*data-open-area="([^"]+)"[^>]*>/g)].map((m) => ({ id: m[1], open: m[0].includes('aria-current="true"') }));

test("three areas hold every page, only the links of the open one show, none where it has a single page, and Docs always does", () => {
  const n = nav as any;
  expect(n.AREAS).toEqual([{ id: "status", label: "Status" }, { id: "configuration", label: "Configuration" }, { id: "telemetry", label: "Telemetry" }]);
  for (const [area, pages] of Object.entries(AREA_PAGES)) {
    expect((PAGES as any[]).filter((p) => p.area === area).map((p) => p.id)).toEqual(pages);
    for (const p of pages) {
      const html = railOf(p);
      expect(areasOf(html)).toEqual(Object.keys(AREA_PAGES).map((id) => ({ id, open: id === area })));
      expect(linksOf(html).map((l) => l.id)).toEqual([...PAGES.map((x) => x.id), "docs"]);
      expect(shownOf(html)).toEqual([...(pages.length > 1 ? pages : []), "docs"]);
    }
  }
  const run = n.railMarkup({ here: "agui", current: "run", run: RUN, layers: LAYERS });
  expect(shownOf(run)).toEqual(["fleet", "run", "toolhealth", "cost", "health", "judges", "docs"]);
  for (const other of ["run", null]) expect(areasOf(n.railMarkup({ current: other, layers: LAYERS })).find((a) => a.open)?.id).toBe("telemetry");
});

test("a closed area shows the worst dot of its pages, and the open one leaves it to the links", () => {
  const dotOf = (current: string, dots: object) => {
    const html = (nav as any).railMarkup({ current, layers: LAYERS, dots }) as string;
    const button = html.split('data-open-area="telemetry"')[1].split("</button>")[0];
    return /class="st-dot (\w+)" title="([^"]*)"/.exec(button)?.slice(1) ?? null;
  };
  const health = { cls: "fail", title: "health: Act now" }, fleet = { cls: "warn", title: "fleet: some sessions could not be read" };
  expect(dotOf("status", { health, fleet })).toEqual(["fail", health.title]);
  expect(dotOf("status", { fleet, health: { cls: "ok", title: "health: All clear" } })).toEqual(["warn", fleet.title]);
  expect(dotOf("status", { fleet: { cls: "ok", title: "f" }, health: { cls: "off", title: "health: No data" } })).toEqual(["off", "health: No data"]);
  expect(dotOf("status", {})).toBeNull();
  expect(dotOf("health", { health, fleet })).toBeNull();
});

test("the bar's controls show a count only once it was read, and Needs you is a link that keeps the token in the fragment", () => {
  const tools = (nav as any).barTools as (o: object) => string;
  const text = (html: string) => html.replace(/<[^>]+>/g, " ").replace(/\s+/g, " ").trim();
  expect(text(tools({ open: 3, asks: 1 }))).toBe("Notifications 3 Needs you 1 View settings");
  expect(text(tools({ open: 0, asks: 0 }))).toBe("Notifications Needs you 0 View settings");
  expect(text(tools({ open: null, asks: null }))).toBe("Notifications Needs you View settings");
  expect([...tools({ open: 0, asks: 0 }).matchAll(/ id="([^"]+)"/g)].map((m) => m[1])).toEqual(["w21-bell", "w21-needs", "w21-view"]);
  expect(tools({ open: 0, asks: 0, panel: "w21-view" }).match(/aria-expanded="\w+"/g)).toEqual(['aria-expanded="false"', 'aria-expanded="true"']);
  expect(tools({ open: 0, asks: 0 })).toContain('href="#/status?view=needs"');
  const href = /id="w21-needs" href="([^"]+)"/.exec(tools({ open: 0, asks: 0, here: "agui" }))![1];
  expect(href).toBe("/#/status?view=needs");
  expect(parseLanding(`#t=${TOKEN}&page=status&view=<b>`)).toEqual({ token: TOKEN, page: "status" });
  expect(parseLanding(`#t=${TOKEN}&page=health&view=needs`)).toEqual({ token: TOKEN, page: "health" });
});

let stops: (() => void)[] = [];
afterEach(() => { for (const f of stops) f(); stops = []; });

test("a tab without a key gets one that still works from another open tab, one that has a key or has lost it later does not", async () => {
  const DEAD = "d".repeat(64);
  const share = (nav as any).shareKey as (key: () => string, take: (k: string) => void, works: (k: string) => Promise<boolean>) => () => void;
  const settle = () => new Promise((r) => setTimeout(r, 50));
  const tab = (key: string) => { const t = { key, took: [] as string[] }; stops.push(share(() => t.key, (k) => { t.took.push(k); t.key = k; }, async (k) => k !== DEAD)); return t; };
  const alone = tab(""), old = tab(DEAD);
  await settle();
  expect(alone.took).toEqual([]);
  const signedIn = tab(TOKEN), other = tab("b".repeat(64));
  await settle();
  other.key = "";
  const fresh = tab("");
  await settle();
  expect([old.took, signedIn.took, other.took, fresh.took]).toEqual([[], [], [], [TOKEN]]);
});

test("a page takes a shared key with one reload, and does not reload in a browser that keeps nothing", () => {
  const src = readFileSync(join(import.meta.dir, "../public/app.js"), "utf8");
  const keep = /^const keepToken = .*$/m.exec(src)![0], take = /^shareKey\(.*$/m.exec(src)![0];
  const reloads = (setItem: () => void) => {
    let n = 0;
    new Function("sessionStorage", "TAB_KEY", "token", "shareKey", "location", `${keep}\n${take}`)({ setItem }, "k", "", (_: unknown, got: (k: string) => void) => got(TOKEN), { reload: () => { n++; } });
    return n;
  };
  expect([reloads(() => {}), reloads(() => { throw new Error("storage is off"); })]).toEqual([1, 0]);
});

test("the shared rail files are served like every other page: same headers, no token", async () => {
  const home = mkdtempSync(join(tmpdir(), "nav-home-"));
  const s = startServer({ onIdle: () => {}, port: 0, token: TOKEN, env: { PATH: process.env.PATH, HOME: home, CONFIG_UI_HIMMELCTL: join(import.meta.dir, "stub-himmelctl.js"), CONFIG_UI_IDLE_MS: "60000" } });
  stops.push(() => { s.stop(); rmSync(home, { recursive: true, force: true }); });
  for (const [path, type] of [["/nav.js", "application/javascript; charset=utf-8"], ["/theme.css", "text/css; charset=utf-8"], ["/tokens.css", "text/css; charset=utf-8"]]) {
    const r = await fetch(`http://127.0.0.1:${s.port}${path}`);
    expect(r.status).toBe(200);
    expect(r.headers.get("content-type")).toBe(type);
    expect(r.headers.get("content-security-policy")).toBe("default-src 'self'");
    expect(r.headers.get("x-frame-options")).toBe("DENY");
  }
});
