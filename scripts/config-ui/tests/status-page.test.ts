// Promise: what the page draws is what the answer holds: outside text stays text, and what nothing reports is a dash.
import { test, expect, beforeEach, afterEach } from "bun:test";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { STATUS_VIEWS, pctDone, sourceLine } from "../public/status.js";
import { breakdown } from "../public/status-breakdown.js";
import { ticketPage, ticketTop } from "../public/status-ticket.js";
import { bellPanel, fleetHealth, needsPage } from "../public/status-notes.js";
import { statusPage } from "../public/status-page.js";
import fixture from "./fixtures/status-model.json";

class El {
  children: (El | string)[] = []; dataset: Record<string, string> = {}; attrs: Record<string, string> = {}; styles: Record<string, string> = {}; className = "";
  value = ""; type = ""; href = ""; disabled = false; onclick?: (() => void) | null; onmouseenter?: () => void;
  readonly style = { setProperty: (k: string, v: string) => { this.styles[k] = v; } };
  constructor(readonly tag: string) {}
  append(...kids: (El | string)[]) { this.children.push(...kids.filter((k) => k !== "")); }
  replaceChildren(...kids: (El | string)[]) { this.children = kids; }
  setAttribute(k: string, v: string) { this.attrs[k] = v; }
  get lastChild() { return this.children.at(-1); }
  set innerHTML(_: string) { throw new Error("markup was set as HTML"); }
  set textContent(v: string) { this.children = [v]; }
  get textContent(): string { return this.children.map((c) => (typeof c === "string" ? c : c.textContent)).join(""); }
  find(want: (el: El) => boolean): El[] { return this.children.flatMap((c) => (typeof c === "string" ? [] : [...(want(c) ? [c] : []), ...c.find(want)])); }
  tags(tag: string) { return this.find((e) => e.tag === tag); }
  marked(key: string, value: string) { return this.find((e) => e.dataset[key] === value); }
}
const page = globalThis as unknown as { document: unknown };
const realDocument = page.document;
beforeEach(() => { page.document = { createElement: (tag: string) => new El(tag) }; });
afterEach(() => { page.document = realDocument; });

const model = { ...fixture.model, closed: fixture.closed.tickets, more: fixture.more, chain: null, chainNotes: null };
type Patch = Record<string, unknown>;
const draw = (ui: Patch, m: object = model) => {
  const went: Patch[] = [], go = (p: Patch) => { went.push(p); };
  return { el: (ui.t ? ticketPage(m, ui, go) : breakdown(m, ui, go)) as unknown as El, went };
};
const HOSTILE = "<img src=x onerror=alert(1)>";

test("a title with markup is text in Breakdown, on the ticket page and in the bell", () => {
  const tickets = model.tickets.map((t) => ({ ...t, title: HOSTILE, note: HOSTILE, area: HOSTILE, type: HOSTILE, labels: [HOSTILE], jira: HOSTILE, sessions: t.sessions.map((s) => ({ ...s, title: HOSTILE, model: HOSTILE })) }));
  const outside = Object.fromEntries(Object.entries(model.outside).map(([k, o]) => [k, { ...o, title: HOSTILE, version: HOSTILE }]));
  const more = { "PROJ-6": { ...fixture.more["PROJ-6"], merged: fixture.more["PROJ-6"].merged.map((p) => ({ ...p, title: HOSTILE })) }, "PROJ-900": { key: "PROJ-900", title: HOSTILE, type: HOSTILE, jira: HOSTILE, version: HOSTILE, done: false, merged: [{ number: 1, day: "2026-01-02", title: HOSTILE }] } };
  const hostile = { ...model, tickets, outside, more, promises: model.promises.map((p) => ({ ...p, part: HOSTILE, text: HOSTILE })) };
  const drawn = [draw({}, hostile), draw({ promise: "1" }, hostile), draw({ step: "todo/ready" }, hostile), ...["PROJ-4", "PROJ-6", "PROJ-8", "PROJ-900", "PROJ-101"].map((t) => draw({ t }, hostile))].map((d) => d.el);
  const top = new El("div");
  top.append(...(ticketTop(hostile, { t: "PROJ-8" }).sub as unknown as El[]));
  const hostileAsk = { id: "a", key: null, text: HOSTILE, due: "2026-01-20", todo: HOSTILE, why: HOSTILE, covers: [], also: [HOSTILE] };
  const fed = { asks: [hostileAsk], notReady: [{ id: "b", key: null, text: HOSTILE, reason: HOSTILE }], notes: [{ id: "n", tone: "warn", text: HOSTILE, refs: [HOSTILE] }], owed: { state: "ok" } };
  const bell = bellPanel(fed, null, () => {}) as unknown as El, needs = needsPage(fed) as unknown as El, health = fleetHealth(fed) as unknown as El;
  for (const el of [...drawn, top, bell, needs, health]) {
    expect(el.textContent).toContain(HOSTILE);
    expect(el.tags("img")).toEqual([]);
  }
});

test("a hollow step is a dash in Breakdown and on the ticket page", () => {
  const { el } = draw({}), ticket = draw({ t: "PROJ-9" }).el;
  const steps = model.stages.flatMap((s) => s.steps), hollow = steps.filter((s) => !s.live);
  expect(hollow.length).toBeGreaterThan(10);
  for (const s of hollow) {
    const [cell] = el.marked("step", s.id);
    expect([s.id, cell.textContent]).toEqual([s.id, `–${s.label}`]);
    expect(cell.tag).toBe("div");
    expect(ticket.marked("step", s.id)[0].textContent).toBe(`– ${s.label}`);
  }
  const real = el.marked("step", "go/green")[0];
  expect(real.textContent).toBe("0CI passed");
  expect(el.marked("stage", "built").find((e) => e.className === "w21-sh")!.tags("b")[0].textContent).toBe("–");
});

test("the number in a cell is the length of the list behind it, in all four looks", () => {
  for (const look of ["fill", "heat", "num", "stack"]) {
    const { el, went } = draw({ prefs: { look, bar: "row", pct: false, per: 0 } });
    const [row] = el.marked("row", "2"), [cell] = row.marked("stage", "todo");
    expect(cell.textContent).toBe("3");
    cell.onclick!();
    expect(went[0]).toMatchObject({ promise: "2" });
    const rows = draw(went[0]).el.find((e) => e.className.includes("w21-cols"));
    expect(rows.map((r) => r.dataset.ticket).sort()).toEqual(["PROJ-4", "PROJ-5", "PROJ-7"]);
  }
});

test("until the merged tickets are read, their number is a dash and the page says why", () => {
  const { el } = draw({}, { ...model, closed: null });
  expect(el.marked("step", "done/merged")[0].textContent).toBe("–Merged");
  expect(el.textContent).toContain("The merged tickets are still being read.");
});

test("the ticket page says what is missing: no session, no title, no merged pull request", () => {
  expect(draw({ t: "PROJ-1" }).el.textContent).toContain("No live session.");
  expect(draw({ t: "PROJ-1" }).el.textContent).toMatch(/No pull request on main, as fetched \d+ \w+ ago\./);
  const unread = { ...model, sources: { ...model.sources, t3: { state: "error", reason: "no store", stale: false }, git: { state: "error", reason: "no main", stale: false } }, more: { "PROJ-6": "failed" } };
  expect(draw({ t: "PROJ-1" }, unread).el.textContent).toContain("Live sessions cannot be read: no store.");
  expect(draw({ t: "PROJ-1" }, unread).el.textContent).toContain("Merged pull requests cannot be read: no main.");
  expect(draw({ t: "PROJ-6" }, unread).el.textContent).toContain("they are listed by number");
  expect(draw({ t: "PROJ-4" }).el.textContent).toContain("PROJ-999 · not found, so it holds nothing");
});

test("a ticket of another version says where it is and what here needs it, and an unknown one is not found", () => {
  const { el, went } = draw({ t: "PROJ-101" });
  expect(el.textContent).toContain("This ticket is in v0.9.2, not in v0.9.1.");
  expect(el.find((e) => e.dataset.ticket === "PROJ-5")).toHaveLength(1);
  el.tags("button").find((b) => b.textContent === "Open in v0.9.2")!.onclick!();
  expect(went).toEqual([{ v: "v0.9.2", t: "PROJ-101" }]);
  expect(draw({ t: "PROJ-103" }).el.textContent).toContain("This ticket is in no version");
  expect(draw({ t: "PROJ-900" }, { ...model, more: { "PROJ-900": "missing" } }).el.textContent).toContain("Not found.");
});

test("100% means that every ticket is done", () => {
  expect([pctDone(3992, 4711), pctDone(4710, 4711), pctDone(4711, 4711), pctDone(0, 0)]).toEqual(["84.7%", "99.9%", "100%", "0%"]);
});

test("the line under the heading gives the age of the Jira copy and names each source that is missing or old", () => {
  const now = Date.parse("2026-01-15T15:00:00.000Z");
  const said = (sources: object, at = {}, failed = "") => (sourceLine({ ...model, sources: { ...model.sources, ...sources } }, at, now, failed) as unknown as El).textContent;
  expect(said({})).toBe("The Jira copy is 3 hours old.");
  expect(said({}, { jira: "2026-01-15T14:50:00.000Z" })).toBe("The Jira copy is 10 minutes old.");
  expect(said({ jira: { state: "ok", stale: true } })).toBe("The Jira copy does not say how old it is.");
  expect(said({ db: { state: "disabled", reason: "switched off here.", stale: false } })).toContain("The state database is switched off: switched off here.");
  expect(said({ owed: { state: "error", reason: "bad line", at: "2026-01-15T14:00:00.000Z", stale: false } })).toContain("The owed proofs could not be read: bad line. Shown as read 60 minutes ago.");
  expect(said({}, {}, "The server does not answer.")).toContain("The server does not answer. This is the last good read.");
});

/** Runs `body` with the globals the whole page needs. `reply` answers every read but the merged tickets. */
async function onPage(hash: string, reply: () => Promise<Response>, body: (host: El, serve: (next: typeof reply) => void) => Promise<void>) {
  class Host extends El {
    addEventListener() {}
    removeEventListener() {}
    contains() { return false; }
    querySelector() { return null; }
    querySelectorAll() { return []; }
  }
  const names = ["location", "history", "localStorage", "scrollX", "scrollY", "scrollTo", "addEventListener", "removeEventListener", "fetch"] as const;
  const world = globalThis as unknown as Record<string, unknown>, was = names.map((n) => [n, Object.getOwnPropertyDescriptor(world, n)] as const);
  const host = new Host("section");
  const put = (name: string, value: unknown) => Object.defineProperty(world, name, { value, configurable: true, writable: true });
  put("location", { hash, pathname: "/", search: "" });
  put("history", { replaceState() {}, pushState() {} });
  put("localStorage", { getItem: () => null, setItem() {} });
  put("scrollX", 0); put("scrollY", 0); put("scrollTo", () => {}); put("addEventListener", () => {}); put("removeEventListener", () => {});
  put("fetch", (url: string) => (url.includes("part=closed") ? Promise.resolve(Response.json(fixture.closed)) : reply()));
  page.document = { createElement: (tag: string) => new El(tag), getElementById: () => host, addEventListener() {}, removeEventListener() {}, visibilityState: "visible", activeElement: null };
  try {
    await body(host, (next) => { reply = next; });
  } finally {
    for (const [name, d] of was) { if (d) Object.defineProperty(world, name, d); else delete world[name]; }
  }
}

test("13230: the Status page feeds the bar all four fields, and says so when a read is refused or the server is lost", async () => {
  const good = { asks: [{ id: "o1", key: "PROJ-7", text: "Check the report", due: "2026-01-20", todo: "Open it", why: "It is yours.", covers: [], also: [] }], notReady: [], notes: model.notes, owed: { state: "ok" } };
  await onPage("#/status?view=needs", async () => Response.json({ ...fixture.model, ...good }), async (host, serve) => {
  const fed: typeof good[] = [];
  const status = statusPage({ token: "t", onNeeds: (n: typeof good) => fed.push(n) });
  let unmount = () => {};
  try {
    unmount = status.mount();
    await status.load();
    expect(fed.at(-1)).toEqual(good);
    expect(host.textContent).toContain("1 thing only you can do. It is ready.");
    for (const [bad, reason] of [[async () => new Response("no", { status: 500 }), "the server answered 500"], [() => Promise.reject(new TypeError("gone")), "The server does not answer"]] as const) {
      serve(bad);
      await status.load();
      expect(fed.at(-1)!.owed.state).toBe("failed");
      expect(fed.at(-1)!.asks).toEqual(good.asks);
      expect(host.textContent).toContain("This list could not be read. See Fleet health");
      expect(host.textContent).toContain("Check the report");
      expect(host.textContent).not.toContain(reason);
      expect(host.textContent).not.toContain("only you can do");
    }
    serve(async () => new Response("no", { status: 500 }));
    const cold: typeof good[] = [], fresh = statusPage({ token: "u", onNeeds: (n: typeof good) => cold.push(n) });
    unmount();
    unmount = fresh.mount();
    await fresh.load();
    expect(cold.at(-1)).toEqual({ asks: [], notReady: [], notes: [], owed: { state: "failed", reason: "The status could not be read: the server answered 500." } });
    expect(host.textContent).toContain("This list could not be read. See Fleet health");
    expect(host.textContent).not.toContain("Nothing needs you");
  } finally {
    unmount();
  }
  });
});

test("13481: Needs you says nothing about an old Jira copy, a missing ledger or an item still being prepared, and the Status view does", async () => {
  const at = new Date(Date.now() - 53 * 60_000).toISOString();
  const quiet = { ...fixture.model, sources: { ...fixture.model.sources, jira: { state: "ok", stale: true, at } }, asks: [], notReady: [{ id: "b", key: "PROJ-8", text: "B", reason: "a step row" }], notes: [], owed: { state: "absent" } };
  for (const view of ["needs", "breakdown"]) {
    await onPage(`#/status?view=${view}`, async () => Response.json(quiet), async (host) => {
      const status = statusPage({ token: "t", onNeeds: () => {} }), unmount = status.mount();
      try {
        await status.load();
        const said = [/The Jira copy is 53 minutes old\./, /There is no owed ledger on this machine\./, /1 item is marked for you, but is not ready/];
        for (const words of said) if (view === "needs") expect(host.textContent).not.toMatch(words); else expect(host.textContent).toMatch(words);
        if (view === "needs") expect(host.textContent).toContain("Nothing needs you.");
      } finally {
        unmount();
      }
    });
  }
});

test("13481: the link to Fleet health finds it, with the reason, when the first read failed", async () => {
  await onPage("#/status?health=1", async () => new Response("no", { status: 500 }), async (host) => {
    const status = statusPage({ token: "t", onNeeds: () => {} }), unmount = status.mount();
    try {
      await status.load();
      expect(host.textContent).toContain("Fleet health 1 thing for the chief.");
      expect(host.textContent).toContain("This list could not be read: The status could not be read: the server answered 500.");
    } finally {
      unmount();
    }
  });
});

test("the browser test drives every view the page offers", () => {
  const e2e = readFileSync(join(import.meta.dir, "e2e/status.e2e.ts"), "utf8");
  for (const [id] of STATUS_VIEWS) expect(e2e).toMatch(new RegExp(`view\\(page, ["']${id}["']\\)`));
  expect(e2e).not.toMatch(/\b(test|describe)\.(skip|fixme|only)\b/);
});

test("no w21 browser test is switched off, the measure covers each width on file, and the live check only reads", () => {
  const source = (name: string) => readFileSync(join(import.meta.dir, name), "utf8");
  for (const name of ["e2e/status-views.e2e.ts", "e2e/status-w21.e2e.ts"]) expect(source(name)).not.toMatch(/\b(test|describe)\.(skip|fixme|only)\b/);
  const measured = /for \(const width of \[([\d, ]+)\]/.exec(source("e2e/w21-measure.ts"))![1].split(",").map(Number);
  expect(measured.sort()).toEqual(Object.keys(JSON.parse(source("fixtures/w21-metrics.json"))).map(Number).sort());
  expect(source("status-live-check.ts")).toContain("startServer({ readOnly: true, noIdle: true })");
});
