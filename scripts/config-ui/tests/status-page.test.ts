// Promise: what the page draws is what the answer holds: outside text stays text, and what nothing reports is a dash.
import { test, expect, beforeEach, afterEach } from "bun:test";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { STATUS_VIEWS, pctDone, sourceLine } from "../public/status.js";
import { breakdown, depth, rowsOf, trailOf } from "../public/status-breakdown.js";
import { ticketPage, ticketTop } from "../public/status-ticket.js";
import { bellPanel, fleetHealth, needsPage } from "../public/status-notes.js";
import { statusPage } from "../public/status-page.js";
import { droppedRows } from "../public/status-dropped.js";
import { STALE_LINK } from "../public/nav.js";
import { ageWords, filterNowItems, heldPullRequests, listCounts, nowItems, nowSummary, nowView, nowWords, orderChanged, parseFrontNote, plainTitle, weighWork, writtenLine } from "../public/status-now.js";
import { droppedBlock } from "../public/status-dropped.js";
import { userAnswer } from "../status-model";
import fixture from "./fixtures/status-model.json";

class El {
  children: (El | string)[] = []; dataset: Record<string, string> = {}; attrs: Record<string, string> = {}; styles: Record<string, string> = {}; className = "";
  value = ""; type = ""; href = ""; disabled = false; onclick?: (() => void) | null; onmouseenter?: () => void;
  readonly style = { setProperty: (k: string, v: string) => { this.styles[k] = v; } };
  constructor(readonly tag: string) {}
  append(...kids: (El | string)[]) { this.children.push(...kids.filter((k) => k !== "")); }
  replaceChildren(...kids: (El | string)[]) { this.children = kids; }
  setAttribute(k: string, v: string) { this.attrs[k] = v; }
  addEventListener(type: string, fn: () => void) { if (type === "click") this.onclick = fn; }
  get lastChild() { return this.children.at(-1); }
  querySelector(want: string) {
    const [, id] = /^\[data-id="(.+)"\]$/.exec(want) ?? [];
    return this.find((e) => (id ? e.dataset.id === id : e.tag === want))[0] ?? null;
  }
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

const model = { ...fixture.model, closed: fixture.closed.tickets, more: fixture.more, chain: null };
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
  const built = (count: number | null) => {
    const stages = model.stages.map((s) => ({ ...s, steps: s.steps.map((x) => (x.id === "built/prepush" ? { ...x, live: true, count } : x)) }));
    return draw({}, { ...model, stages }).el.marked("stage", "built").find((e) => e.className === "w21-sh")!.tags("b")[0].textContent;
  };
  expect([built(0), built(null)]).toEqual(["0", "–"]);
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

test("a ticket shows who moved it from stage to stage, the newest first, and says when that could not be read", () => {
  const moves = [{ at: "2026-01-10T09:00:00.000+00:00", who: "Robin", from: "To Do", to: "In Progress" }, { at: "2026-01-11T09:00:00.000+00:00", who: "Kim", from: "In Progress", to: "In Review" }];
  const shown = (extra: object, t = "PROJ-1") => draw({ t }, { ...model, ...extra }).el.find((e) => e.dataset.list === "moves").map((e) => e.find((x) => x.className === "w21-ev").map((x) => x.children.map((c) => (typeof c === "string" ? c : c.textContent)).slice(1)).concat([[e.textContent]]));
  expect(shown({ moves: { "PROJ-1": moves } })[0].slice(0, 2)).toEqual([["In Progress → In Review", "Kim"], ["To Do → In Progress", "Robin"]]);
  expect(shown({ moves: { "PROJ-101": moves } }, "PROJ-101")[0]).toHaveLength(3);
  expect(shown({ moves: { "PROJ-1": "failed" } })[0][0][0]).toContain("could not be read from Jira");
  expect(shown({ moves: { "PROJ-1": [] } })[0][0][0]).toContain("It was never moved.");
  expect(shown({ tracker: "github" })).toEqual([]);
});

test("the stage history is asked once for each opening of a ticket, and never for a list", async () => {
  const settle = async () => { for (let i = 0; i < 5; i++) await new Promise((r) => setImmediate(r)); };
  const asked: string[] = [];
  const reply = async (url: string) => {
    if (url.includes("part=history")) { asked.push(new URL(url, "http://x").searchParams.get("t")!); return Response.json({ key: "PROJ-1", events: [] }); }
    return url.includes("part=ticket") ? Response.json(fixture.more["PROJ-1"]) : url.includes("chain") ? new Response("no", { status: 404 }) : Response.json(fixture.model);
  };
  for (const [hash, want] of [["#/status", []], ["#/status?t=PROJ-1", ["PROJ-1"]]] as [string, string[]][]) await onPage(hash, reply, async (host) => {
    const status = statusPage({ token: "t", onNeeds: () => {} }), unmount = status.mount();
    try {
      for (let i = 0; i < 3; i++) { await status.load(); await settle(); }
      expect(asked).toEqual(want);
      if (want.length) expect(host.textContent).toContain("It was never moved.");
    } finally { unmount(); }
  });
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

test("13711: the line under the heading gives the age of every source, and names each one that is missing or old", () => {
  const now = Date.parse("2026-01-15T15:00:00.000Z");
  const said = (sources: object, at = {}, failed = "") => (sourceLine({ ...model, sources: { ...model.sources, ...sources } }, at, now, failed) as unknown as El).textContent;
  const rest = "the live sessions, the CI records of the last hour, the list of what this version promises, the owed proofs and the GitHub check results are 3 hours old.";
  expect(said({})).toBe(`The Jira copy is 3 hours old.The state database, the git history, ${rest}`);
  const at = { jira: "2026-01-15T14:50:00.000Z", db: "2026-01-15T14:59:50.000Z", heard: "2026-01-15T14:59:55.000Z" };
  expect(said({}, at)).toBe(`The Jira copy is 10 minutes old.The state database is less than a minute old. The git history, ${rest} The server last answered less than a minute ago.`);
  expect(said({ jira: { state: "ok", stale: true } })).toStartWith("The Jira copy does not say how old it is.");
  expect(said({ db: { state: "disabled", reason: "switched off here.", stale: false } })).toContain("The state database is switched off: switched off here.");
  expect(said({ owed: { state: "error", reason: "bad line", at: "2026-01-15T14:00:00.000Z", stale: false } })).toContain("The owed proofs could not be read: bad line. Shown as read 60 minutes ago.");
  expect(said({ promises: { state: "ok", at: "2026-01-07T15:00:00.000Z", stale: true } })).toContain("The list of what this version promises is 8 days old.");
  expect(said({}, {}, "The server does not answer.")).toContain("The server does not answer. This is the last good read.");
});

/** Runs `body` with the globals the whole page needs. `reply` answers every read but the merged tickets. */
async function onPage(hash: string, reply: (url: string) => Promise<Response>, body: (host: El, serve: (next: typeof reply) => void) => Promise<void>) {
  class Host extends El {
    addEventListener() {}
    removeEventListener() {}
    contains() { return false; }
    querySelector() { return null; }
    querySelectorAll() { return []; }
    getBoundingClientRect() { return { top: 0 }; }
  }
  const names = ["location", "history", "localStorage", "scrollX", "scrollY", "scrollTo", "addEventListener", "removeEventListener", "fetch"] as const;
  const world = globalThis as unknown as Record<string, unknown>, was = names.map((n) => [n, Object.getOwnPropertyDescriptor(world, n)] as const);
  const host = new Host("section");
  const put = (name: string, value: unknown) => Object.defineProperty(world, name, { value, configurable: true, writable: true });
  put("location", { hash, pathname: "/", search: "" });
  put("history", { replaceState() {}, pushState() {} });
  put("localStorage", { getItem: () => null, setItem() {} });
  put("scrollX", 0); put("scrollY", 0); put("scrollTo", () => {}); put("addEventListener", () => {}); put("removeEventListener", () => {});
  put("fetch", (url: string) => (url === "/api/desk" ? Promise.resolve(Response.json({ desk: null })) : url === "/api/machines" ? Promise.resolve(Response.json({ listed: true, machines: [] })) : url.includes("part=closed") ? Promise.resolve(Response.json(fixture.closed)) : reply(url)));
  page.document = { createElement: (tag: string) => new El(tag), createElementNS: (_: string, tag: string) => new El(tag), getElementById: () => host, addEventListener() {}, removeEventListener() {}, visibilityState: "visible", activeElement: null };
  try {
    await body(host, (next) => { reply = next; });
  } finally {
    for (const [name, d] of was) { if (d) Object.defineProperty(world, name, d); else delete world[name]; }
  }
}

test("Status retries after two seconds across a remount", async () => {
  let reads = 0;
  const pending = { ...fixture.model, owed: { state: "ok", reading: ["github"] } };
  await onPage("#/status?view=needs&v=v0.9.1", async () => {
    reads++;
    return Response.json(reads < 3 ? pending : fixture.model);
  }, async () => {
    const status = statusPage({ token: "t", onNeeds: () => {} });
    const original = globalThis.setTimeout;
    const retries: (() => void)[] = [];
    let unmount = () => {};
    try {
      globalThis.setTimeout = ((fn: () => void, ms: number) => {
        if (ms === 2_000) retries.push(fn);
        else return original(fn, ms);
      }) as typeof setTimeout;
      unmount = status.mount();
      await status.load();
      expect(reads).toBe(1);
      unmount();
      retries.length = 0;
      unmount = status.mount();
      expect(reads).toBe(2);
      await status.load();
      expect(retries).toHaveLength(1);
      retries.pop()!();
      expect(reads).toBe(3);
      await status.load();
      expect(retries).toHaveLength(0);
    } finally {
      unmount();
      globalThis.setTimeout = original;
    }
  });
});

test("the closed Fleet health line says what this computer feels", async () => {
  await onPage("#/status?v=v0.9.1", async () => Response.json(fixture.model), async (host) => {
    const world = globalThis as unknown as { fetch: (url: string, init?: unknown) => Promise<Response> };
    const through = world.fetch;
    const desk = { processor: 12, memory: 0, startsPerS: 2300, from: ["git"], pushedOut: null };
    world.fetch = (url, init) => (url === "/api/desk" ? Promise.resolve(Response.json({ desk })) : through(url, init));
    const status = statusPage({ token: "t", onNeeds: () => {} }), unmount = status.mount();
    try {
      await status.load();
      while (!host.find((e) => !!e.dataset.desk).length) await new Promise((done) => setTimeout(done, 1));
      const box = host.find((e) => e.tag === "details" && !!e.dataset.health)[0];
      expect(box.find((e) => e.tag === "summary")[0].textContent).toContain("2,300 programs started per second.");
      expect(box.find((e) => !!e.dataset.desk).map((l) => l.dataset.desk)).toEqual(["waits", "starts"]);
    } finally {
      unmount();
    }
  });
});

test("a remount with a pending read cancels its retry and still asks for what the view needs", async () => {
  const pending = { ...fixture.model, owed: { state: "ok", reading: ["github"] } };
  await onPage("#/status?view=breakdown&v=v0.9.1", async () => Response.json(pending, { headers: { ETag: "e1" } }), async (_, serve) => {
    const world = globalThis as unknown as { fetch: (url: string, init?: unknown) => Promise<Response> };
    const through = world.fetch;
    let chains = 0;
    world.fetch = (url, init) => {
      return url === "/chain-w21.json" ? (chains++, Promise.resolve(new Response("", { status: 500 }))) : through(url, init);
    };
    const status = statusPage({ token: "t", onNeeds: () => {} });
    const original = globalThis.setTimeout, clear = globalThis.clearTimeout;
    const retry = {} as ReturnType<typeof setTimeout>, cleared: unknown[] = [];
    let unmount = () => {};
    try {
      globalThis.setTimeout = ((fn: () => void, ms: number) => (ms === 2_000 ? retry : original(fn, ms))) as typeof setTimeout;
      globalThis.clearTimeout = ((t: ReturnType<typeof setTimeout>) => { cleared.push(t); if (t !== retry) clear(t); }) as typeof clearTimeout;
      unmount = status.mount();
      await status.load();
      await new Promise((done) => original(done, 0));
      const before = chains;
      cleared.length = 0;
      unmount();
      expect(cleared).toContain(retry);
      serve(async () => new Response(null, { status: 304 }));
      unmount = status.mount();
      await status.load();
      expect(chains).toBe(before + 1);
    } finally {
      unmount();
      globalThis.setTimeout = original;
      globalThis.clearTimeout = clear;
    }
  });
});

test("13711: in Live the header bar and the column heads count the same tickets, also with a filter on", async () => {
  const seen: number[] = [];
  for (const hash of ["#/status?view=live&v=v0.9.1", "#/status?view=live&v=v0.9.1&q=PROJ-4"]) {
    await onPage(hash, async () => Response.json(fixture.model), async (host) => {
      const status = statusPage({ token: "t", onNeeds: () => {} });
      const unmount = status.mount();
      try {
        await status.load();
        const heads = host.find((e) => e.className === "w21-sh").map((h) => [h.dataset.s, Number(h.tags("b")[0].textContent) || 0] as const);
        const bar = new Map(host.tags("button").filter((b) => b.dataset.stage).map((b) => [b.dataset.stage, Number(b.attrs["aria-label"].split(": ")[1])]));
        expect(heads.length).toBeGreaterThan(0);
        for (const [stage, n] of heads) expect([stage, bar.get(stage!) ?? 0]).toEqual([stage, n]);
        seen.push([...bar.values()].reduce((a, b) => a + b, 0));
      } finally { unmount(); }
    });
  }
  expect(seen[1]).toBeGreaterThan(0);
  expect(seen[1]).toBeLessThan(seen[0]);
});

test("the Status page feeds the bar all four fields, and says so when a read is refused or the server is lost", async () => {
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

test("13711: a read that gets no answer ends after half a minute, the page says so, and the next read asks again", async () => {
  await onPage("#/status?view=breakdown&v=v0.9.1", async () => Response.json(fixture.model), async (host) => {
    const world = globalThis as unknown as { fetch: (url: string, init?: RequestInit) => Promise<Response> }, through = world.fetch;
    const timeout = AbortSignal.timeout, limits: number[] = [], stop = new AbortController();
    const status = statusPage({ token: "t", onNeeds: () => {} }), unmount = status.mount();
    try {
      await status.load();
      AbortSignal.timeout = (ms) => { limits.push(ms); return stop.signal; };
      world.fetch = (_, init) => new Promise((_, no) => init?.signal?.addEventListener("abort", () => no(init.signal!.reason)));
      const wait = globalThis.setTimeout, timers: { run: () => void; ms: number }[] = [];
      globalThis.setTimeout = ((run: () => void, ms: number) => { timers.push({ run, ms }); return 0; }) as unknown as typeof setTimeout;
      const hung = status.load();
      globalThis.setTimeout = wait;
      expect(limits).toEqual([30_000]);
      expect(host.textContent).not.toContain("The server does not answer.");
      const silent = timers.find((t) => t.ms > 20_000)!;
      expect(silent.ms).toBeLessThanOrEqual(30_000);
      silent.run();
      expect(host.textContent).toContain("The server does not answer. This is the last good read.");
      stop.abort(new Error("no answer"));
      await hung;
      expect(host.textContent).toContain("The server does not answer. This is the last good read. The last good answer came less than a minute ago.");
      world.fetch = through;
      await status.load();
      expect(host.textContent).not.toContain("The server does not answer.");
    } finally {
      AbortSignal.timeout = timeout;
      unmount();
    }
  });
});

test("14535:a refused key on the Status page says the link no longer works and how to open a new one", async () => {
  await onPage("#/status?view=needs", async () => new Response("unauthorized", { status: 401 }), async () => {
    const fed: { owed: { reason?: string } }[] = [];
    const status = statusPage({ token: "t", onNeeds: (n: (typeof fed)[number]) => fed.push(n) });
    const unmount = status.mount();
    try {
      await status.load();
      expect(fed.at(-1)!.owed.reason).toBe(`${STALE_LINK}.`);
      expect(STALE_LINK).toContain("run himmelctl ui in a terminal");
    } finally {
      unmount();
    }
  });
});

test("13481: Needs you says nothing about an old Jira copy or an item still being prepared, and the Status view does", async () => {
  const at = new Date(Date.now() - 53 * 60_000).toISOString();
  const quiet = { ...fixture.model, sources: { ...fixture.model.sources, jira: { state: "ok", stale: true, at } }, asks: [], notReady: [{ id: "b", key: "PROJ-8", text: "B", reason: "a step row" }], notes: [], owed: { state: "absent" } };
  for (const view of ["needs", "breakdown"]) {
    await onPage(`#/status?view=${view}`, async () => Response.json(quiet), async (host) => {
      const status = statusPage({ token: "t", onNeeds: () => {} }), unmount = status.mount();
      try {
        await status.load();
        const said = [/The Jira copy is 53 minutes old\./, /1 item is marked for you, but is not ready/];
        for (const words of said) if (view === "needs") expect(host.textContent).not.toMatch(words); else expect(host.textContent).toMatch(words);
        if (view === "needs") expect(host.textContent).toContain("Nothing needs you.");
      } finally {
        unmount();
      }
    });
  }
});

test("the link beside an unread list opens a view that has Fleet health, also where there is work to show", async () => {
  const work = { lists: { ledger: new Date().toISOString() }, lost: 0, unstarted: [], dropped: [], running: [], waiting: [], faster: [], merged: [] };
  const answer = { ...fixture.model, work, owed: { state: "failed", reason: "the database could not be read" } };
  const unread = { asks: [], notReady: [], notes: [], owed: answer.owed };
  const hrefs = ([bellPanel(unread, null, () => {}), needsPage(unread)] as unknown as El[]).flatMap((el) => el.tags("a").filter((a) => a.textContent === "See Fleet health").map((a) => String((a as unknown as { href: string }).href)));
  expect(hrefs).toHaveLength(2);
  for (const href of hrefs) {
    await onPage(href.replace(/^\//, ""), async () => Response.json(answer), async (host) => {
      const status = statusPage({ token: "t", onNeeds: () => {} }), unmount = status.mount();
      try {
        await status.load();
        expect(host.marked("health", "1").map((box) => (box as unknown as { open: boolean }).open)).toEqual([true]);
      } finally {
        unmount();
      }
    });
  }
});

test("the link to Fleet health finds it, with the reason, when the first read failed", async () => {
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

test("13271: a Needs you page left open past midnight says how late an item is, and is not drawn again before that", async () => {
  const due = { id: "o1", key: "PROJ-7", text: "Check the report", due: "2026-01-15", todo: "Open it", why: "It is yours.", covers: [], also: [] };
  const realNow = Date.now;
  await onPage("#/status?view=needs", async () => Response.json({ ...fixture.model, asks: [due], notReady: [], owed: { state: "ok" } }), async (host, serve) => {
    const status = statusPage({ token: "t", onNeeds: () => {} });
    let unmount = () => {};
    try {
      Date.now = () => Date.parse("2026-01-15T23:58:00Z");
      unmount = status.mount();
      await status.load();
      expect(host.textContent).toContain("Due 15 Jan, today");
      serve(async () => new Response(null, { status: 304 }));
      const drawn = host.children[0];
      Date.now = () => Date.parse("2026-01-15T23:59:00Z");
      await status.load();
      expect(host.children[0] === drawn).toBe(true);
      Date.now = () => Date.parse("2026-01-16T00:00:10Z");
      await status.load();
      expect(host.textContent).toContain("Due 15 Jan, 1 day late");
    } finally {
      Date.now = realNow;
      unmount();
    }
  });
});

test("an open ticket page reads its test runs again when the overview answers unchanged", async () => {
  const settle = async () => { for (let i = 0; i < 5; i++) await new Promise((r) => setImmediate(r)); };
  let total = 0, overview = () => Response.json(fixture.model);
  const reply = async (url: string) => (url.includes("part=ticket") ? Response.json({ ...fixture.more["PROJ-1"], runs: { total, list: [] } })
    : url.includes("chain") ? new Response("no", { status: 404 }) : overview());
  await onPage("#/status?t=PROJ-1", reply, async (host) => {
    const status = statusPage({ token: "t", onNeeds: () => {} }), unmount = status.mount();
    try {
      await status.load();
      await settle();
      expect(host.textContent).toContain("No test runs recorded — not proven.");
      total = 3;
      overview = () => new Response(null, { status: 304 });
      await status.load();
      await settle();
      expect(host.textContent).toContain("3 older runs not shown.");
    } finally {
      unmount();
    }
  });
});

test("13271: an address with an unknown version still feeds the bar", async () => {
  const good = { asks: [{ id: "o1", key: "PROJ-7", text: "Check the report", due: "2026-01-20", todo: "Open it", why: "It is yours.", covers: [], also: [] }], notReady: [], notes: [], owed: { state: "ok" } };
  const replies = [new Response("no", { status: 400 }), Response.json(good)], fed: object[] = [];
  await onPage("#/status?v=v9.9.9", async () => replies.shift()!, async (host) => {
    const status = statusPage({ token: "t", onNeeds: (n: object) => fed.push(n) }), unmount = status.mount();
    try {
      await status.load();
      expect(host.textContent).toContain("There is no version v9.9.9.");
      expect(fed).toEqual([good]);
    } finally {
      unmount();
    }
  });
});

const NOW = Date.parse("2026-01-15T12:00:00Z"), ago = (h: number) => new Date(NOW - h * 3_600_000).toISOString();
const piece = (id: string, x = {}) => ({ id, text: `Piece ${id}`, state: "running", who: "builder-1", next: "", waits: "", wakes: "", place: 0, rank: 0, busy: false, prs: [] as number[], key: null, since: ago(1), ...x });
const WORK = {
  lists: { ledger: ago(1), needs: ago(1), order: ago(1) }, dropped: [piece("d1", { why: "nobody", who: "", state: "open" }), piece("d2", { why: "nobody", who: "", since: ago(9) })],
  total: 4, offRows: [] as number[], lost: 0, unstarted: [], running: [piece("r1", { key: "PROJ-7", next: "measure it" })], waiting: [piece("w1", { state: "waiting", waits: "a turn" })], faster: [piece("f1")], merged: [{ number: 8, day: "2026-01-15", title: "feat(calendar): [PROJ-1] the month opens at once" }],
};
const withWork = (work: object, asks: object[] = []) => ({ ...model, tickets: [], closed: [], version: null, asks, work: { ...WORK, ...work }, sources: { ...model.sources, git: { state: "ok", at: ago(1), stale: false } } });

test("a silent improvement is in the answer about what is stuck, and is counted once", () => {
  const quiet = { ...WORK.faster[0], id: "quiet", why: "silent" };
  expect(nowWords(withWork({ dropped: [], running: [quiet], faster: [quiet] }), NOW).stuck).toBe("1 piece of work is marked as running, but nothing was heard for over three hours.");
  expect(nowWords(withWork({ dropped: [], running: [], faster: [quiet] }), NOW).stuck).toBe("1 piece of work is marked as running, but nothing was heard for over three hours.");
});

test("a list that could not be read gives no all-clear", () => {
  const quiet = { dropped: [], faster: [], merged: [], failed: { ledger: ago(3), needs: ago(3) } };
  expect(nowWords(withWork(quiet), NOW).you).toBe("Your own list could not be read again, so something may wait for you that is not here.");
  expect(nowWords(withWork(quiet), NOW).stuck).toStartWith("The list of open work could not be read again");
});

test("13885: a point of your own list that was left out is named, and the page does not say that nothing waits", () => {
  const said = (needsLost: number, asks: object[] = [], owed = {}) => nowWords({ ...withWork({ needsLost }, asks), owed: { state: "ok", outsideMissing: true, ...owed } }, NOW).you;
  expect(said(1)).toBe("1 point of your own list could not be taken in, so it is missing here or still shows its old text.");
  expect(said(2, [{ id: "a", text: "Swap the account", now: true }])).toBe("1 thing waits for you now. First: Swap the account. 2 points of your own list could not be taken in, so they are missing here or still show their old text.");
  expect(said(1, [], { state: "failed" })).toBe("This list could not be read.");
});

test.each([["order", "The order of work could not be read again"], ["audit:2026-01-01-made-up", "An audit could not be read again"]])("no all-clear while %s is not read", (id, said) => {
  const quiet = { dropped: [], running: [], faster: [], audit: { missing: 0, pieces: [{ state: "working" }] } };
  const { stuck } = nowWords(withWork({ ...quiet, failed: { [id]: ago(3) } }), NOW);
  expect(stuck).toStartWith(said);
  expect(stuck).not.toContain("Every piece of work has somebody");
});

test("no all-clear while the chief's order cannot be read", () => {
  const m = { ...withWork({ dropped: [], running: [], faster: [] }), order: { title: "The order of work", rows: [], unread: true as const } };
  expect(nowWords(m, NOW).stuck).toStartWith("The order of work could not be read, so it is not on this page.");
  expect(nowWords(m, NOW).stuck).not.toContain("Every piece of work has somebody");
});

test("a list and an audit that could not be read say since when", () => {
  const work = { ...WORK, failed: { ledger: ago(3), "audit:2026-01-01-made-up": ago(3) } };
  expect(writtenLine(work, "ledger", NOW).textContent).toContain("It could not be read since 3 hours ago");
  const pieces = [{ id: "a#K", audit: "2026-01-01-made-up", key: "K", text: "Piece K", worth: 3, state: "working", who: "x", waits: "", next: "", note: "" }];
  expect((droppedBlock({ ...work, audit: { missing: 0, pieces } }, { all: "" }, () => {}, NOW) as unknown as El).textContent).toContain("2026-01-01-made-up could not be read since 3 hours ago");
});

test("the first view answers three questions in sentences", () => {
  const asks = [{ id: "a", text: "Swap the account", now: true }, { id: "b", text: "Read it", now: false }];
  expect(nowWords(withWork({}, asks), NOW)).toEqual({
    now: "1 piece of work is being done, and 1 waits for something. First in line: Piece f1. 1 change was merged today, the last one: The month opens at once.",
    you: "1 thing waits for you now. First: Swap the account. 1 more can wait: steps that come later and questions.",
    stuck: "Nobody works on 2 pieces of work yet. The chief hands them out.",
  });
  expect(nowWords(withWork({ dropped: [], faster: [], merged: [] }), NOW)).toEqual({
    now: "1 piece of work is being done, and 1 waits for something. Nothing was merged today yet.", you: "Nothing waits for you right now.",
    stuck: "Nothing. Every piece of work has somebody, and nothing that runs was silent for over three hours.",
  });
  const blind = withWork({ merged: [] });
  blind.sources.git = { state: "error", stale: false } as never;
  expect(nowWords(blind, NOW).now).toEndWith("What was merged today cannot be read here.");
  expect((nowView(blind, { all: "", nb: "order" }, () => {}, NOW) as unknown as El).marked("block", "merged")[0].tags("h2")[0].textContent).toBe("Merged today –");
});

test("a list of open work that nobody keeps is neither missed nor called old", () => {
  const m = withWork({ lists: { ledger: "none" }, dropped: [], running: [], waiting: [], faster: [], merged: [] }), el = nowView(m, { all: "", nb: "order" }, () => {}, NOW) as unknown as El;
  expect(el.marked("now", "viz")[0].textContent).not.toMatch(/The list of open work|Open work not read/);
  expect(nowWords(m, NOW).now).not.toContain("The list of open work");
  const pieces = [{ id: "x#a", audit: "x", key: "a", text: "Share a month", worth: 3, state: "nobody", who: "", waits: "", next: "", note: "" }];
  expect((droppedBlock({ ...m.work, audit: { missing: 0, pieces } }, { all: "" }, () => {}, NOW) as unknown as El).textContent).not.toContain("The list of open work");
});

test("a list that is missing, not read or old never reads as good news", () => {
  const none = { dropped: [], running: [], waiting: [], faster: [], merged: [] }, fine = { ledger: ago(0.2) }, noLedger = "The list of open work cannot be read here.";
  const later = [{ id: "b", text: "Read it", now: false }], good = /Nothing waits|Nothing\. Every|0 pieces|Nothing was merged|Nothing yet/;
  const cases: [string, object, object, object[], string, Record<string, string>][] = [
    ["A no list of open work", { lists: { needs: ago(0.2) } }, {}, later, "", { viz: noLedger }],
    ["B the ledger cannot be read", { lists: fine }, { state: "failed" }, [], "", { you: "This list could not be read." }],
    ["C the questions are still being read", { lists: fine }, { state: "ok", reading: ["questions"] }, [], "", { you: "The open questions are still being read." }],
    ["D some places could not be read", { lists: fine }, { state: "ok", outsideMissing: true }, [], "", { you: "Some places could not be read, so this list may be incomplete." }],
    ["E the operator's list is nine days old", { lists: { ...fine, needs: ago(216) } }, { state: "ok" }, later, "you", {}],
    ["F main was read yesterday", { lists: fine }, { state: "absent" }, [], "", { you: "There is no list for you on this machine." }],
    ["the list of open work is old", { lists: { ...fine, ledger: ago(5) } }, { state: "ok" }, [], "viz", {}],
  ];
  for (const [name, work, owed, asks, old, words] of cases) {
    const m = { ...withWork({ ...none, ...work }, asks), owed } as ReturnType<typeof withWork>;
    m.sources.git = { state: "ok", at: ago(20), stale: false };
    const el = nowView(m, { all: "", nb: "order" }, () => {}, NOW) as unknown as El, part = (id: string) => el.marked("now", id)[0];
    for (const [id, text] of Object.entries(words)) {
      expect([name, id, part(id).textContent]).toEqual([name, id, expect.stringContaining(text)]);
      if (id === "you") expect([name, part(id).textContent]).toEqual([name, expect.not.stringMatching(good)]);
    }
    if (name.startsWith("A")) {
      expect(part("viz").textContent).toContain("Open work not read");
      expect(part("viz").textContent).not.toContain("100% done");
      expect(el.marked("block", "now-list")[0].tags("h2")[0].textContent).toBe("Work in order –");
    }
    if (old) expect([name, part(old).textContent]).toEqual([name, expect.stringContaining("It is old, so this may not be true any more.")]);
    expect([name, el.marked("block", "merged")[0].textContent]).toEqual([name, expect.stringContaining("Merged today –Not known")]);
  }
});

test("a database that can no longer be read gives no all-clear from what was read before", () => {
  const lost = "The list of open work could not be read again just now, so this is how it was before.";
  const calm = withWork({ dropped: [], faster: [] }), busy = withWork({});
  for (const m of [calm, busy]) m.sources = { ...m.sources, db: { state: "error", reason: "x", at: ago(0.1), stale: false } } as typeof m.sources;
  expect(nowWords(calm, NOW).stuck).toBe(`${lost} Nothing was stuck then.`);
  expect(nowWords(calm, NOW).now).toStartWith(`${lost} 1 piece of work is being done`);
  expect(nowWords(busy, NOW).stuck).toStartWith(`${lost} Nobody works on 2 pieces of work yet.`);
});

test("the order of work with rows that name nobody gives no all-clear", () => {
  expect(nowWords(withWork({ dropped: [], faster: [piece("f1", { who: "" }), piece("f2", { who: "" })] }), NOW).stuck).toBe("Nothing on the list of open work is stuck. The order of work names nobody for 2 pieces of work.");
});

test("a lost database with left-out rows does not say that nothing was stuck", () => {
  const m = withWork({ dropped: [], faster: [], lost: 2 });
  m.sources = { ...m.sources, db: { state: "error", reason: "x", at: ago(0.1), stale: false } } as typeof m.sources;
  expect(nowWords(m, NOW).stuck).not.toContain("Nothing was stuck then.");
});

test("rows that were left out give no all-clear for every piece of work", () => {
  expect(nowWords(withWork({ dropped: [], lost: 2 }), NOW).stuck).toBe("Nothing on this page is stuck. It is not known who has the 2 pieces of work that could not be taken in.");
});

const TOP = { heading: "Phones for everybody", front: [{ title: "Import events", note: "Two of three work." }, { title: "Draw the month" }], moved: ["Dark colours"], parked: ["Team calendar"], changed: { at: ago(1), why: "phones first" } };
const drawTop = (top: object = {}, asks: object[] = [], x: object = {}, work: object = {}, ui: Patch = {}) => {
  const went: Patch[] = [], el = nowView({ ...withWork(work, asks), top: { ...TOP, ...top }, ...x }, { all: "", nb: "order", ...ui }, (p: Patch) => went.push(p), NOW) as unknown as El;
  return { el, went, part: (id: string) => el.marked("now", id)[0], list: () => el.marked("block", "now-list")[0] };
};

test("without the history of the order the top drawing says that what moved back is not recorded", () => {
  expect(drawTop({ moved: null }).part("viz").textContent).toContain("What moved back is not recorded while a file owns the order of work.");
});

test("Now in order has the top drawing, Needs you, named holds, and one ordered list", () => {
  const { el, went, part, list } = drawTop({}, [{ id: "a", text: "Swap the account", now: true }, { id: "b", text: "Read it", now: false }]);
  expect(el.find((e) => !!e.dataset.now).map((e) => e.dataset.now)).toEqual(["viz", "you", "holds"]);
  expect(el.find((e) => !!e.dataset.answer)).toEqual([]);
  expect(list().tags("li").filter((li) => li.dataset.section === "front").map((li) => li.tags("b")[0].textContent)).toEqual(["Import events", "Draw the month"]);
  expect(part("you").textContent).toBe("Needs you 21 thing waits for you now. First: Swap the account.1 more can wait.Open your list (2)");
  expect(part("you").dataset.waits).toBe("1");
  part("you").tags("button")[0].onclick!();
  expect(went).toEqual([{ view: "needs" }]);
  const parkedView = drawTop({}, [], {}, {}, { nf: "parked" }).list();
  expect(parkedView.tags("li").filter((li) => li.dataset.work).map((li) => li.tags("b")[0].textContent)).toEqual(["Team calendar"]);
});

test("an order with nothing waiting for you says so and removes the amber mark", () => {
  const { part } = drawTop({ front: [], moved: [], parked: [] });
  expect([part("you").textContent, part("you").dataset.waits]).toEqual(["Needs you 0Nothing waits for you right now.", undefined]);
});

test("the top of the first view never reads as good news when something was not read, left out or is old", () => {
  const unread = drawTop({}, [], { owed: { state: "failed" } }).part("you").textContent;
  expect(unread).toBe("Needs you –This list could not be read.");
  const lost = drawTop({}, [], { sources: { ...withWork({}).sources, db: { state: "error", stale: false } } }, { lost: 2 }).part("viz").textContent;
  expect(lost).toContain("The list of open work could not be read again just now, so this is how it was before.");
  expect(lost).toContain("2 pieces of work of the list could not be taken in and are not on this page.");
  expect(drawTop({}, [], {}, { lists: { ...WORK.lists, needs: ago(216) } }).part("you").textContent).toContain("It is old, so this may not be true any more.");
  expect(drawTop().part("you").textContent).not.toContain("last written");
});

test("the list of done work says when it is still being read and when nothing matches", () => {
  const doneList = (closed: object[] | null, nq = "") => drawTop({}, [], { closed }, {}, { nf: "done", nq }).list().textContent;
  const one = { ...fixture.model.tickets[0], key: "PROJ-80", title: "Done item", step: "done/merged", merged: [200] };
  expect(doneList(null)).toContain("Reading done tickets…");
  expect(doneList([one])).toContain("Done item");
  expect(doneList([one], "something else")).toContain("No done ticket matches.");
});

test("the bar of the top drawing names each state that has work, and only those", () => {
  const bar = drawTop({}, [], { closed: null, counts: { ...model.counts, done: 3 } }, {}, { nf: "done" }).part("viz").find((e) => e.className === "w21-now-bar")[0];
  const parts = bar.find((e) => !!e.dataset.seg), done = parts.find((e) => e.dataset.seg === "done")!;
  expect(done.attrs["aria-label"]).toMatch(/^Done: 3 \(/);
  expect(bar.find((e) => e.className === "w21-now-bar-empty")).toEqual([]);
  const noWork = { dropped: [], running: [], waiting: [], faster: [] };
  const empty = drawTop({ front: [], parked: [] }, [], { closed: [], tickets: [] }, noWork).part("viz");
  expect(empty.find((e) => e.className === "w21-now-bar-empty")).toHaveLength(1);
  expect(empty.find((e) => !!e.dataset.seg)).toEqual([]);
});

test("text from outside is text in the top of the first view", () => {
  const { el, list } = drawTop({ front: [{ title: HOSTILE, note: HOSTILE }], moved: [HOSTILE], parked: [HOSTILE] }, [{ id: "a", text: HOSTILE, now: true }]);
  expect([list().tags("p")[0].textContent, el.tags("img")]).toEqual([HOSTILE, []]);
});

test("the last change of the order has its time, its day when that is not today, and its reason", () => {
  const at = new Date(2026, 0, 15, 14, 5), later = new Date(2026, 0, 15, 20).getTime(), next = new Date(2026, 0, 16, 9).getTime();
  expect(orderChanged({ at: at.toISOString(), why: "phones first" }, later)).toBe("The order last changed at 14:05: “phones first”.");
  expect(orderChanged({ at: at.toISOString(), why: "phones first" }, next)).toBe("The order last changed on 15 January at 14:05: “phones first”.");
});

test("the single unified list shows every piece once with its state mark, owner, details and merged list", () => {
  const drawNow = (work: object) => {
    const el = nowView(withWork(work), { all: "", nb: "order" }, () => {}, NOW) as unknown as El;
    return { el, list: el.marked("block", "now-list")[0], merged: el.marked("block", "merged")[0] };
  };
  const fresh = drawNow({});
  expect(fresh.el.find((e) => !!e.dataset.block).map((b) => b.dataset.block)).toEqual(["now-list", "merged"]);
  expect(fresh.list.tags("h2")[0].textContent).toBe("Work in order 5");
  expect(fresh.list.tags("li").filter((li) => li.dataset.work)).toHaveLength(5);
  expect(fresh.list.textContent).toContain("nobody has it");
  expect(fresh.list.textContent).toContain("last word 9 hours ago");
  expect(fresh.list.textContent).toContain("With builder-1");
  expect(fresh.list.textContent).toContain("waits for a turn");
  expect(fresh.list.tags("details").map((d) => d.textContent)).toEqual(["MoreNext: measure it"]);
  expect(fresh.merged.tags("a").map((a) => [a.href, a.textContent])).toEqual([[`${model.prBase}/pull/8`, "#8"]]);
  const moreRows = drawNow({ unstarted: [piece("u1", { state: "open" })], running: [piece("s1", { why: "silent" })], lost: 2 });
  expect(moreRows.list.textContent).toContain("not started");
  expect(moreRows.list.textContent).toContain("silent");
  expect(nowWords(withWork({ lost: 2 }), NOW).now).toContain("2 pieces of work of the list could not be taken in and are not on this page.");
});

test("a long unified list shows twenty-five rows by default, and one press shows all", () => {
  const running = Array.from({ length: 30 }, (_, i) => piece(`r${i}`)), went: Patch[] = [];
  const drawn = (all: string) => (nowView(withWork({ running, dropped: [], waiting: [], faster: [] }), { all, nb: "order" }, (p: Patch) => went.push(p), NOW) as unknown as El).marked("block", "now-list")[0];
  expect(drawn("").tags("li").filter((li) => li.dataset.work)).toHaveLength(25);
  const toggle = drawn("").tags("button").find((b) => b.textContent === "Show all 30")!;
  toggle.onclick!();
  expect(went).toEqual([{ nb: "order", all: "now-list" }]);
  expect(drawn("now-list").tags("li").filter((li) => li.dataset.work)).toHaveLength(30);
});

const sectionOf = (audits: string[], ui: Patch = {}) => {
  const found = audits.map((audit, i) => ({ id: `${audit}#K${i}`, audit, key: `K${i}`, text: `Piece K${i}`, worth: 3, state: "nobody", who: "", waits: "", next: "", note: "" }));
  return droppedBlock({ ...WORK, audit: { missing: 0, pieces: found } }, { all: "", ...ui }, () => {}, NOW) as unknown as El;
};

test("a chosen audit that is gone leaves every piece in sight", () => {
  const one = sectionOf(["2026-01-01-made-up"], { da: "2025-12-01-gone" });
  expect(one.tags("li")).toHaveLength(1);
  expect(one.textContent).not.toContain("No piece matches.");
  expect(sectionOf(["2026-01-01-made-up", "2026-01-02-later"], { da: "2025-12-01-gone" }).tags("li")).toHaveLength(2);
  expect(sectionOf(["2026-01-01-made-up", "2026-01-02-later"], { da: "2026-01-02-later" }).tags("li")).toHaveLength(1);
});

test("each audit is named with the date in its name and how long ago that was", () => {
  const text = sectionOf(["2026-01-01-made-up", "2026-01-15-later", "undated"]).textContent;
  expect(text).toContain("2026-01-01-made-up (dated 2026-01-01, 14 days ago)");
  expect(text).toContain("2026-01-15-later (dated 2026-01-15, today)");
  expect(text).not.toContain("undated (");
});

test("no answer says that every piece has somebody while a piece of an audit has nobody", () => {
  const stuck = (state: string) => nowWords(withWork({ dropped: [], faster: [], audit: { missing: 0, pieces: [{ state }] } }), NOW).stuck;
  expect(stuck("nobody")).toBe("Nothing that runs was silent for over three hours.");
  expect(stuck("working")).toBe("Nothing. Every piece of work has somebody, and nothing that runs was silent for over three hours.");
});

test("a row's More stays open when the page draws itself again", () => {
  const details = () => (nowView(withWork({}), { all: "", nb: "order" }, () => {}, NOW) as unknown as El).marked("block", "now-list")[0].tags("details")[0] as unknown as { open: boolean; ontoggle(): void };
  const press = (open: boolean) => { const d = details(); d.open = open; d.ontoggle(); return details().open; };
  expect([details().open, press(true), press(false)]).toEqual([false, true, false]);
});

test("outside text stays text in the first view, and ages and titles read as words", () => {
  const rows = [piece("x", { text: HOSTILE, who: HOSTILE, next: HOSTILE, waits: HOSTILE })];
  const el = nowView(withWork({ dropped: rows, running: rows, waiting: rows, faster: rows, merged: [{ number: 1, day: "", title: HOSTILE }] }, [{ id: "a", text: HOSTILE }]), { all: "", nb: "order" }, () => {}, NOW) as unknown as El;
  expect(el.textContent).toContain(HOSTILE);
  expect(el.tags("img")).toEqual([]);
  expect([0, 1, 59, 60, 47 * 60, 48 * 60].map((m) => ageWords(m * 60_000))).toEqual(["less than a minute", "1 minute", "59 minutes", "1 hour", "47 hours", "2 days"]);
  expect(["feat(ci): [PROJ-1] the page opens", "fix!: PROJ-2: a line", "Plain words"].map(plainTitle)).toEqual(["The page opens", "A line", "Plain words"]);
});

test("the page opens on Now where there is work to show, and on Breakdown where there are only tickets", async () => {
  for (const [work, title, other] of [[WORK, "Where things stand", "Outside the promises"], [null, "Outside the promises", "Where things stand"]] as const) {
    await onPage("#/status", async () => Response.json({ ...fixture.model, work }), async (host) => {
      const status = statusPage({ token: "t", onNeeds: () => {} }), unmount = status.mount();
      try {
        await status.load();
        expect(host.textContent).toContain(title);
        expect(host.textContent).not.toContain(other);
        expect(host.marked("stView", "now")).toHaveLength(1);
      } finally {
        unmount();
      }
    });
  }
});

test("without work and without a ticket the page opens on the start view, and reads it once", async () => {
  const bare = { ...fixture.model, work: null, tickets: [], versions: [], version: null }, asked: string[] = [];
  const first = { projects: [{ name: "shop", current: true, last: null }], changes: [], stopped: null, next: [] };
  await onPage("#/status", async (url: string) => { asked.push(url); return Response.json(url.includes("part=start") ? first : url.includes("part=closed") ? { tag: "", tickets: [] } : bare); }, async (host) => {
    const status = statusPage({ token: "t", onNeeds: () => {} }), unmount = status.mount();
    try {
      await status.load();
      await Bun.sleep(0);
      expect(host.textContent).toContain("Your projects 1shop");
      await status.load();
      expect(asked.filter((u) => u.includes("part=start"))).toHaveLength(1);
    } finally {
      unmount();
    }
  });
});

test("a view cleared from the address while a read lands is not put back", async () => {
  const at = () => (globalThis as any).location;
  const writes = () => {
    const written: string[] = [];
    (globalThis as any).history.replaceState = (_s: unknown, _t: string, to: string) => { written.push(to); };
    return written;
  };
  let release!: () => void;
  const held = new Promise<void>((done) => { release = done; });
  await onPage("#/status?view=needs", async () => { await held; return Response.json({ ...fixture.model, work: WORK }); }, async (host) => {
    const written = writes(), status = statusPage({ token: "t", onNeeds: () => {} }), unmount = status.mount();
    try {
      const loading = status.load();
      at().hash = "#/status";
      release();
      await loading;
      expect(host.textContent).toContain("Where things stand");
      expect(written.at(-1)).toContain("view=now");
    } finally {
      unmount();
    }
  });
});

test("a version cleared from the address while a read lands is not written back", async () => {
  let release!: () => void;
  const held = new Promise<void>((done) => { release = done; });
  await onPage("#/status?view=needs&v=v1.9.2", async () => { await held; return Response.json(fixture.model); }, async () => {
    const written: string[] = [];
    (globalThis as any).history.replaceState = (_s: unknown, _t: string, to: string) => { written.push(to); };
    const status = statusPage({ token: "t", onNeeds: () => {} }), unmount = status.mount();
    try {
      const loading = status.load();
      (globalThis as any).location.hash = "#/status?view=needs";
      release();
      await loading;
      expect(written).toEqual([]);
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
  for (const name of ["e2e/status-views.e2e.ts", "e2e/status-w21.e2e.ts", "e2e/status-stream.e2e.ts"]) expect(source(name)).not.toMatch(/\b(test|describe)\.(skip|fixme|only)\b/);
  const measured = /for \(const width of \[([\d, ]+)\]/.exec(source("e2e/w21-measure.ts"))![1].split(",").map(Number);
  expect(measured.sort()).toEqual(Object.keys(JSON.parse(source("fixtures/w21-metrics.json"))).map(Number).sort());
  expect(source("status-live-check.ts")).toContain("startServer({ readOnly: true, noIdle: true })");
});

const TODO = "todo/backlog,todo/design,todo/signed,todo/ready,todo/waits,todo/part,todo/last";
const rowsIn = (el: El) => el.find((e) => e.className === "w21-rowg").map((r) => r.dataset.row);
const ticketsIn = (el: El) => el.find((e) => e.className === "w21-tk w21-cols").map((r) => r.dataset.ticket.replace("PROJ-", "")).sort();
const foldOf = (g: El) => g.find((e) => e.className === "w21-fold")[0];
const listCount = (el: El) => el.find((e) => e.className === "w21-list")[0].find((e) => e.className === "w21-cap")[0].children[1];
const groupsIn = (el: El) => el.find((e) => e.className === "w21-grp").map((g) => [foldOf(g).tags("b")[0].textContent, foldOf(g).find((e) => e.className === "w21-n")[0].textContent, ...ticketsIn(g)]);
const moreIn = (el: El) => el.find((e) => e.className === "w21-grp").flatMap((g) => g.find((e) => e.className === "w21-more"));
const many = (n: number) => ({ ...model, tickets: Array.from({ length: n }, (_, i) => ({ ...model.tickets[1], key: `PROJ-${500 + i}`, priority: i % 2 ? "Highest" : "Low" })) });

test("a picked step keeps the board's rows and splits its list by priority, in their order", () => {
  const { el } = draw({ by: "prio", step: "todo/design" });
  expect(rowsIn(el)).toEqual(["Highest", "High", "Medium", "Low"]);
  expect(groupsIn(el)).toEqual([["High", "1", "2"]]);
  const all = draw({ by: "prio", step: TODO }).el;
  expect(groupsIn(all)).toEqual([["Highest", "1", "3"], ["High", "3", "2", "4", "6"], ["Medium", "2", "5", "7"], ["Low", "1", "1"]]);
  expect(listCount(all)).toBe("7");
});

test("the same for other steps, and grouped by promise and by epic or area", () => {
  expect(groupsIn(draw({ by: "prio", step: "todo/signed,go/queue" }).el)).toEqual([["Highest", "2", "12", "3"]]);
  expect(groupsIn(draw({ by: "prio", step: "checks/failing,review/open" }).el)).toEqual([["High", "2", "11", "9"]]);
  expect(groupsIn(draw({ step: TODO }).el)).toEqual([["Calendar", "3", "2", "3", "6"], ["Reports", "3", "4", "5", "7"], ["Outside the promises", "1", "1"]]);
  const inside = draw({ promise: "1", step: "todo/design,go/queue" }).el;
  expect(groupsIn(inside)).toEqual([["Calendar that people use every day", "1", "2"], ["Platform", "1", "12"]]);
  expect(listCount(inside)).toBe("2");
});

test("a dropped ticket has no row and is still in its group", () => {
  expect(groupsIn(draw({ by: "prio", step: "done/dropped" }).el)).toEqual([["Low", "1", "14"]]);
});

test("a cell opens the next level grouped by its field, and only the last level is flat", () => {
  const { el, went } = draw({ by: "prio" });
  el.marked("row", "High")[0].marked("stage", "todo")[0].onclick!();
  expect(went[0]).toMatchObject({ prio: "High" });
  const next = draw({ by: "prio", ...went[0] }).el;
  expect(groupsIn(next).map((g) => g.slice(0, 2))).toEqual([["Calendar", "2"], ["Reports", "1"]]);
  const last = draw({ by: "prio", prio: "High", promise: "1", step: "todo/design" }).el;
  expect(groupsIn(last)).toEqual([]);
  expect(ticketsIn(last)).toEqual(["2"]);
});

test("without a picked step there are rows and no list, and the last level is flat (control)", () => {
  for (const ui of [{}, { by: "prio" }, { promise: "1" }]) {
    const { el } = draw(ui);
    expect(rowsIn(el).length).toBeGreaterThan(1);
    expect(el.find((e) => e.className === "w21-list")).toEqual([]);
  }
  const last = draw({ by: "prio", prio: "High", promise: "1" }).el;
  expect(groupsIn(last)).toEqual([]);
  expect(ticketsIn(last)).toEqual(["13", "2", "6"]);
});

test("a group is a button that folds it, and every group is open at first", () => {
  const { el, went } = draw({ by: "prio", step: TODO });
  const folds = el.find((e) => e.className === "w21-fold");
  expect(folds.map((f) => [f.tag, f.attrs["aria-expanded"]])).toEqual(Array(4).fill(["button", "true"]));
  folds[1].onclick!();
  const shut = draw({ by: "prio", step: TODO, ...went[0] }).el;
  expect(groupsIn(shut)[1]).toEqual(["High", "3"]);
  expect(foldOf(shut.marked("group", "High")[0]).attrs["aria-expanded"]).toBe("false");
  expect(ticketsIn(shut)).toEqual(["1", "3", "5", "7"]);
});

test("each group shows its first five lines and its own Show more, so every heading is near the top", () => {
  const ui = { by: "prio", step: "todo/design" }, { el, went } = draw(ui, many(500));
  const sizes = (e: El) => groupsIn(e).map((g) => [g[0], g[1], g.length - 2]);
  const more = (e: El) => moreIn(e).map((b) => b.textContent);
  expect(sizes(el)).toEqual([["Highest", "250", 5], ["Low", "250", 5]]);
  expect(more(el)).toEqual(["Show more · 245 left", "Show more · 245 left"]);
  moreIn(el)[1].onclick!();
  expect(sizes(draw({ ...ui, ...went[0] }, many(500)).el)).toEqual([["Highest", "250", 5], ["Low", "250", 105]]);
});

test("with pages on a group still starts with five lines, and Show more adds a page", () => {
  const ui = { by: "prio", step: "todo/design", prefs: { look: "fill", bar: "row", pct: false, per: 25 } }, { el, went } = draw(ui, many(80));
  expect(groupsIn(el).map((g) => g.length - 2)).toEqual([5, 5]);
  expect(el.find((x) => x.className === "w21-pager")).toEqual([]);
  moreIn(el)[0].onclick!();
  expect(groupsIn(draw({ ...ui, ...went[0] }, many(80)).el).map((g) => g.length - 2)).toEqual([30, 5]);
});

test("a cell of the picked step's column says how many of its tickets are in the step, and the others stay", () => {
  const cellOf = (el: El, row: string, stage: string) => el.marked("row", row)[0].marked("stage", stage)[0];
  for (const look of ["fill", "heat", "num", "stack"]) {
    const prefs = { look, bar: "row", pct: false, per: 0 }, { el } = draw({ by: "prio", step: "todo/design", prefs });
    expect([look, cellOf(el, "High", "todo").textContent]).toEqual([look, "1 of 3"]);
    expect(cellOf(el, "High", "todo").attrs["aria-label"]).toBe("Not started, High: 1 of 3");
    expect(cellOf(el, "Highest", "todo").textContent).toBe("0 of 1");
    expect(cellOf(el, "High", "review").textContent).toBe("1");
  }
  const two = draw({ by: "prio", step: "todo/design,todo/part,review/open" }).el;
  expect(cellOf(two, "High", "todo").textContent).toBe("2 of 3");
  expect(cellOf(two, "High", "review").textContent).toBe("1 of 1");
  const share = draw({ by: "prio", step: "todo/design", prefs: { look: "fill", bar: "row", pct: true, per: 0 } }).el;
  expect(cellOf(share, "High", "todo").textContent).toEndWith("%");
  expect(cellOf(draw({ by: "prio" }).el, "High", "todo").textContent).toBe("3");
});

const headsIn = (el: El) => el.find((e) => e.className === "w21-grp").map((g) => g.attrs["aria-label"]);
const leadOf = (el: El) => el.find((e) => e.className === "w21-list")[0].find((e) => e.className === "w21-cap")[0].find((e) => e.className === "w21-same").map((e) => e.textContent).join("");
const colsIn = (el: El) => el.find((e) => e.className === "w21-tkh")[0].children.map((c) => (c as El).textContent).filter(Boolean);
const rowOf = (el: El, key: number | string) => el.marked("ticket", `PROJ-${key}`)[0];
const textsIn = (row: El, cls: string) => row.find((e) => e.className.split(" ")[0] === cls).map((e) => e.textContent);
const like = (n: number, change: (i: number) => object = () => ({})) => ({ ...model, tickets: Array.from({ length: n }, (_, i) => ({ ...model.tickets[1], key: `PROJ-${500 + i}`, priority: i % 2 ? "Highest" : "Low", jira: "Backlog", prs: [], merged: [], ...change(i) })) });
const DESIGN = { by: "prio", step: "todo/design" };

test("with a picked step whose stage is still being read, no group is given a total", () => {
  const unread = { ...like(8, (i) => (i % 2 ? { step: "review/open" } : {})) };
  unread.stages = unread.stages.map((s) => (s.id === "review" ? { ...s, unread: true as const } : s));
  const { el } = draw({ by: "prio", step: "todo/design,review/open" }, unread);
  expect(headsIn(el)).toHaveLength(2);
  for (const head of headsIn(el)) expect(head).not.toMatch(/\d of \d/);
  for (const g of el.find((e) => e.className === "w21-grp")) expect(foldOf(g).find((e) => e.className === "w21-n")[0].textContent).not.toMatch(/\d/);
  expect(el.find((e) => e.className === "w21-share")).toEqual([]);
});

test("with a picked step whose stage is still being read, Show more counts nothing left", () => {
  const unread = { ...like(500, (i) => (i % 2 ? { step: "review/open" } : {})), closed: [] };
  unread.stages = unread.stages.map((s) => (s.id === "review" ? { ...s, unread: true as const } : s));
  const said = (ui: Patch) => draw(ui, unread).el.find((e) => e.className === "w21-more").map((b) => b.textContent);
  expect(said({ by: "prio", step: "todo/design,review/open" })).toEqual(["Show more", "Show more"]);
  expect(said({ by: "prio", prio: "Low", promise: String(model.tickets[1].promise), step: "todo/design,review/open" })).toEqual(["Show more"]);
  const paged = draw({ by: "prio", prio: "Low", promise: String(model.tickets[1].promise), step: "todo/design,review/open", prefs: { look: "fill", bar: "row", pct: false, per: 25 } }, unread).el;
  expect(paged.find((e) => e.className === "w21-pager")[0].tags("span")[0].textContent).toBe("Page 1");
});

test("what every group shares stands once in the list's head, and its column is gone", () => {
  const { el } = draw(DESIGN, like(12));
  expect(leadOf(el)).toBe("Needs a design · Backlog · Calendar");
  expect(headsIn(el)).toEqual(["Highest 6 of 12", "Low 6 of 12"]);
  expect(foldOf(el.marked("group", "Low")[0]).textContent).toBe("Low6");
  expect(el.marked("group", "Low")[0].attrs.role).toBe("group");
  expect(colsIn(el)).toEqual(["Ticket", "Age", "Jira"]);
  for (const cls of ["w21-stp", "w21-jst", "w21-won", "w21-ms", "w21-wh"]) expect([cls, textsIn(rowOf(el, 500), cls)]).toEqual([cls, []]);
  expect(el.find((e) => e.className === "w21-list")[0].styles["--tk"]).toBe("9px 62px minmax(0,4.95fr) 44px 104px");
});

test("a group's heading has its share of the list as a bar beside its number", () => {
  const { el } = draw(DESIGN, like(8, (i) => ({ priority: i ? "High" : "Low" })));
  const bars = el.find((e) => e.className === "w21-share").map((e) => [e.attrs["aria-hidden"], e.tags("i")[0].styles.width]);
  expect(bars).toEqual([["true", "88%"], ["true", "13%"]]);
  expect(headsIn(el)).toEqual(["High 7 of 8", "Low 1 of 8"]);
});

test("one ticket beyond the fifth that differs keeps the column filled for its whole group", () => {
  const { el } = draw(DESIGN, like(24, (i) => (i === 22 ? { jira: "Selected" } : {})));
  expect(leadOf(el)).toBe("Needs a design · Calendar");
  expect(headsIn(el)).toEqual(["Highest 12 of 24 · Backlog", "Low 12 of 24"]);
  expect(colsIn(el)).toEqual(["Ticket", "Jira status", "Age", "Jira"]);
  expect(textsIn(rowOf(el, 500), "w21-jst")).toEqual(["Backlog"]);
  expect(textsIn(rowOf(el, 501), "w21-jst")).toEqual([""]);
  expect(ticketsIn(el)).not.toContain("522");
});

test("groups that disagree keep their columns, and only what differs stands in a group's heading", () => {
  const { el } = draw({ by: "prio", step: "todo/design,todo/ready" }, like(12, (i) => (i % 2 ? {} : { step: i % 4 ? "todo/ready" : "todo/design" })));
  expect(leadOf(el)).toBe("Backlog · Calendar");
  expect(headsIn(el)).toEqual(["Highest 6 of 12 · Needs a design", "Low 6 of 12"]);
  expect(colsIn(el)).toEqual(["Ticket", "Step", "Age", "Jira"]);
  expect([textsIn(rowOf(el, 501), "w21-stp"), textsIn(rowOf(el, 501), "w21-ms")]).toEqual([[""], []]);
  expect([textsIn(rowOf(el, 500), "w21-stp"), textsIn(rowOf(el, 500), "w21-ms")]).toEqual([["Needs a design"], ["Needs a design"]]);
});

test("the place line leaves out the group's own name", () => {
  const promises = draw({ step: "todo/design,todo/signed,go/queue" }).el;
  expect([textsIn(rowOf(promises, 2), "w21-wh"), textsIn(rowOf(promises, 12), "w21-wh")]).toEqual([["Calendar that people use every day"], ["Platform"]]);
  const inside = draw({ promise: "1", step: "todo/design,go/queue" }).el;
  expect([textsIn(rowOf(inside, 2), "w21-wh"), textsIn(rowOf(inside, 12), "w21-wh")]).toEqual([[], []]);
});

test("a lone ticket's place stays in its row, not in its group's heading", () => {
  const { el } = draw(DESIGN, like(3, (i) => ({ priority: i ? "High" : "Low", promise: i ? 1 : 2, parent: null, area: i ? "Calendar" : "Reports" })));
  expect(headsIn(el)).toEqual(["High 2 of 3 · Calendar", "Low 1 of 3"]);
  expect(textsIn(rowOf(el, 500), "w21-wh")).toEqual(["Reports"]);
});

test("a link to a blocker stays in its row", () => {
  const { el } = draw(DESIGN, like(4, () => ({ blockedBy: ["PROJ-503"] })));
  expect(textsIn(rowOf(el, 500), "w21-won")).toEqual(["PROJ-503"]);
  expect(leadOf(el)).not.toContain("waiting");
});

test("13213: for somebody who is not the operator Breakdown starts from the epics and areas and names no promise", () => {
  const user = { ...model, userView: true, promises: [], tickets: model.tickets.map((t) => ({ ...t, promise: 0, owed: 0 })) };
  const el = draw({ by: "promise", userView: true }, user).el, text = el.textContent;
  expect(text).not.toMatch(/promise|Proof owed/i);
  expect(rowsOf(user, { by: "promise", userView: true }).map((r) => r.field)).toEqual(rowsOf(user, { by: "promise", userView: true }).map(() => "group"));
  const [first] = rowsOf(user, { by: "promise", userView: true });
  expect([depth({ group: first.value, userView: true }), rowsOf(user, { group: first.value, userView: true })]).toEqual([2, []]);
  expect(trailOf(user, { group: first.value, userView: true })).toEqual([[first.name, { step: "" }]]);
  expect(draw({ by: "promise" }).el.textContent).toMatch(/promise/i);
});

test("13213: an old address of Needs you opens the tickets, and the page has no box for it", async () => {
  const { asks: _a, notReady: _r, notes: _n, owed: _o, sources: { owed: _l, promises: _p, ...sources }, ...rest } = fixture.model as unknown as Record<string, unknown> & { sources: Record<string, unknown> };
  await onPage("#/status?view=needs&promise=3", async () => Response.json({ ...rest, sources, promises: [], userView: true }), async (host) => {
    const told: { owed: { state: string } }[] = [], status = statusPage({ token: "t", onNeeds: (n: never) => { told.push(n); } }), unmount = status.mount();
    try {
      await status.load();
      expect(host.textContent).not.toMatch(/Needs you|Fleet health|promise/i);
      expect(told.at(-1)!.owed.state).toBe("off");
    } finally { unmount(); }
  });
});

test("14220: no open ticket leaves Waiting on empty", () => {
  const waits = (step: string, extra: object = {}) => textsIn(rowOf(draw({ by: "prio", prio: "Low", promise: "1" }, like(2, () => ({ step, blockedBy: [], note: undefined, owed: 0, ...extra }))).el, 500), "w21-won");
  const open = model.stages.filter((s) => s.id !== "done").flatMap((s) => s.steps).filter((s) => s.live).map((s) => s.id);
  expect(open.length).toBeGreaterThan(20);
  for (const step of open) expect([step, Boolean(waits(step)[0]) && waits(step)[0] !== "–"]).toEqual([step, true]);
  expect(waits("todo/ready")).toEqual(["A free agent"]);
  expect(waits("todo/backlog")).toEqual(["A place in the work"]);
  expect(waits("todo/held")).toEqual(["Reason not known"]);
  expect(waits("todo/held", { note: "Waiting for the chief’s decision" })).toEqual(["Waiting for the chief’s decision"]);
  expect(waits("todo/part", { owed: 1 })).toEqual(["A proof"]);
  expect(waits("done/merged")).toEqual(["–"]);
});

test("the sentence about the bars goes while a status is open", () => {
  const hints = (ui: Patch) => draw(ui).el.find((e) => e.className === "w21-hint").map((e) => e.textContent).join(" ");
  expect(hints({ by: "prio" })).toContain("share of its row");
  expect(hints(DESIGN)).not.toContain("share of");
});

test("a heading leaves out what the step already says, and keeps a go, a note and a proof", () => {
  const lead = (step: string, extra: object = {}) => leadOf(draw({ by: "prio", step }, like(4, () => ({ step, ...extra }))).el);
  expect(lead("review/open")).toBe("Waiting for review · Backlog · Calendar");
  expect(lead("go/green")).toBe("CI passed · Backlog · waiting on the chief’s go · Calendar");
  expect(lead("todo/waits", { note: "Held for the next version" })).toContain("Held for the next version");
  expect(lead("todo/ready", { owed: 1 })).toContain("waiting on a proof");
});

test("the pull request column goes when no ticket of the list has one, and stays for one beyond the fifth", () => {
  const none = draw(DESIGN, like(24)).el;
  expect(colsIn(none)).not.toContain("Pull request");
  expect(textsIn(rowOf(none, 500), "w21-prs")).toEqual([]);
  const one = draw(DESIGN, like(24, (i) => (i === 22 ? { prs: [{ number: 7 }] } : {}))).el;
  expect(colsIn(one)).toContain("Pull request");
  expect(textsIn(rowOf(one, 500), "w21-prs")).toEqual(["–"]);
});

test("a promise shows its short part with the sentence in a tip, and nothing twice when the name is the sentence", () => {
  const [first] = model.promises, parts = model.promises.map((p) => ({ ...p, part: "Also in this version" }));
  const shown = (m: object) => {
    const rows = draw({}, m).el, list = draw({ by: "prio", step: TODO }, m).el, promises = draw({ step: TODO }, m).el;
    const row = rows.marked("row", "1")[0].find((e) => e.className === "w21-rn")[0], head = foldOf(promises.marked("group", "1")[0]);
    const place = rowOf(list, 2), line = place.find((e) => e.className === "w21-wh")[0], title = place.find((e) => e.className === "w21-nm")[0];
    return [row.attrs["aria-description"], head.tags("b")[0].dataset.tip, head.attrs["aria-description"], line.dataset.tip, title.attrs["aria-description"]];
  };
  expect(first.part).not.toBe(first.text);
  expect(shown(model)).toEqual(Array(5).fill(first.text));
  expect(shown({ ...model, promises: parts })).toEqual(Array(5).fill(undefined));
});

test("a screen reader gets the whole list's promise sentence as text, once, and nothing when the name is the sentence", () => {
  const [first] = model.promises, place = model.tickets.find((t) => t.key === "PROJ-2");
  const tickets = Array.from({ length: 12 }, (_, i) => ({ ...place, key: `PROJ-${500 + i}`, priority: i % 2 ? "Highest" : "Low" }));
  const heard = (promises: object[]) => {
    const head = draw({ by: "prio", step: TODO }, { ...model, promises, tickets }).el.find((e) => e.className === "w21-list")[0].find((e) => e.className === "w21-cap")[0];
    return [head.find((e) => e.className === "w21-sr").map((e) => e.textContent), head.find((e) => !!e.attrs["aria-description"]).length];
  };
  expect(heard(model.promises)).toEqual([[first.text], 0]);
  expect(heard(model.promises.map((p) => ({ ...p, part: "Also in this version" })))).toEqual([[], 0]);
});

test("a check that finds nothing new leaves the cards of Needs you as they are", async () => {
  const work = { ...WORK, lists: { needs: new Date().toISOString() } }, asks = [{ id: "a", no: "1", part: "Now", now: true, text: "Try it", todo: "`run --month`", also: [], covers: [] }];
  await onPage("#/status?view=needs", async () => Response.json({ ...fixture.model, work, asks }), async (host, serve) => {
    const status = statusPage({ token: "t", onNeeds: () => {} }), unmount = status.mount();
    try {
      await status.load();
      const card = () => host.find((e) => e.dataset.ask === "a")[0], before = card();
      expect(before.tags("button")).toHaveLength(1);
      serve(async () => new Response(null, { status: 304 }));
      await status.load();
      expect(card() === before).toBe(true);
    } finally {
      unmount();
    }
  });
});

test("the Status page lists the order of work with a title, a state and a link per ticket", async () => {
  const order = { title: "What hurts most, in this order", rows: [{ title: "Counting is wrong", state: "in review", keys: ["PROJ-2", "PROJ-4"] }] };
  await onPage("#/status", async () => Response.json({ ...fixture.model, order }), async (host) => {
    const status = statusPage({ token: "t", onNeeds: () => {} });
    const unmount = status.mount();
    try {
      await status.load();
      const [box] = host.find((e) => e.className === "w21-order");
      for (const words of ["What hurts most, in this order", "Counting is wrong", "in review"]) expect(box.textContent).toContain(words);
      expect(box.tags("a").map((a) => a.href)).toEqual(["#/status?v=v0.9.1&view=breakdown&t=PROJ-2", "#/status?v=v0.9.1&view=breakdown&t=PROJ-4"]);
    } finally {
      unmount();
    }
  });
});

test("13085: placed lines stand in front, behind and parked, each with its title and sentence", async () => {
  const order = { title: "The order of work", rows: [{ title: "Check the page", keys: ["PROJ-2"], place: "front" }, { title: "Read the log", keys: [], place: "behind", note: "Waits for the reader." }, { title: "Keep old reports", keys: [], place: "parked" }] };
  await onPage("#/status", async () => Response.json({ ...fixture.model, order }), async (host) => {
    const status = statusPage({ token: "t", onNeeds: () => {} });
    const unmount = status.mount();
    try {
      await status.load();
      const [box] = host.find((e) => e.className === "w21-order");
      expect(box.tags("h2").map((h) => h.textContent)).toEqual(["In front", "Behind", "Parked"]);
      expect(box.tags("b").map((b) => b.textContent)).toEqual(["Check the page", "Read the log", "Keep old reports"]);
      expect(box.textContent).toContain("Waits for the reader.");
    } finally {
      unmount();
    }
  });
});

test("a flat list repeats everything in every row, as before (control)", () => {
  for (const ui of [{ by: "prio", prio: "Low", promise: "1", step: "todo/design" }, { by: "prio", prio: "Low", promise: "1" }]) {
    const { el } = draw(ui, like(12));
    expect(colsIn(el)).toEqual(["Ticket", "Step", "Jira status", "Waiting on", "Pull request", "Age", "Jira"]);
    expect([textsIn(rowOf(el, 500), "w21-stp"), textsIn(rowOf(el, 500), "w21-jst"), textsIn(rowOf(el, 500), "w21-won")]).toEqual([["Needs a design"], ["Backlog"], ["A design"]]);
    expect(leadOf(el)).toBe("");
  }
});

test("breakdown: a group of said waits shows a dash in Waiting on when another group keeps that column", () => {
  const mixed = like(6, (i) => (i % 2 ? { priority: "Highest", step: "review/open" } : { priority: "Low", step: "todo/design", blockedBy: ["PROJ-504"] }));
  const { el } = draw({ by: "prio", step: "review/open,todo/design" }, mixed);
  expect(colsIn(el)).toContain("Waiting on");
  expect(textsIn(rowOf(el, 501), "w21-won")).toEqual(["–"]);
  expect(textsIn(rowOf(el, 500), "w21-won")).toEqual(["PROJ-504"]);
});

test("the total, the groups and a place filter are the same rows", () => {
  const work = { running: [piece("r1", { place: 5, busy: true, prs: [41] })], waiting: [piece("w1", { state: "waiting", wakes: "main:#9000", place: 2 })], dropped: [], unstarted: [], faster: [], merged: [], offRows: [9] };
  expect(listCounts(withWork(work).work, { place: "" })).toEqual({ total: 2, parts: [["running", 1], ["waiting", 1], ["not started", 0], ["without an owner", 0]], busy: 1 });
  expect(listCounts(withWork(work).work, { place: "5" }).total).toBe(1);
  const el = nowView(withWork(work), { all: "", place: "", nb: "order" }, () => {}, NOW) as unknown as El;
  expect(el.marked("block", "now-list")[0].textContent).toContain("Place 5");
  expect(el.marked("block", "now-list")[0].textContent).toContain("A session works on it now");
  expect(el.marked("block", "offrows")[0].textContent).toContain("#9");
});

test("work rows with no order keep database place ordering in the single list", () => {
  const m = withWork({ running: [piece("r2", { place: 5 }), piece("r1", { place: 1 })], waiting: [], dropped: [], faster: [] });
  const el = nowView(m, { all: "", nb: "order" }, () => {}, NOW) as unknown as El;
  expect(el.marked("block", "now-list")[0].tags("li").filter((li) => li.dataset.work).map((li) => li.dataset.work)).toEqual(["r1", "r2"]);
});

test("the person filter narrows the row total too", () => {
  const work = withWork({ running: [piece("r1", { who: "ann" }), piece("r2", { who: "bo" })], waiting: [], unstarted: [], dropped: [] }).work;
  expect(listCounts(work, { who: "ann" }).total).toBe(1);
});

test("14220: the order of work holds the open dropped pieces, under their line or after the last one", async () => {
  const piece = (id: string, ticket: string | null, state: string, version: string | null = "none") => ({ id, ticket, version, audit: "2026-01-01-made-up", key: id, text: `Piece ${id}`, worth: 3, state, who: "", waits: "", next: "", note: "" });
  const pieces = [piece("on", "PROJ-1", "nobody"), piece("also", "PROJ-1", "waits"), piece("off", null, "waits"), { ...piece("twin", null, "nobody"), text: "Piece off" }, piece("far", null, "nobody", "v9.9.9"), piece("unplaced", "PROJ-9", "nobody"), piece("done", null, "main"), piece("gone", null, "letgo")];
  const order = { title: "The order of work", rows: [{ title: "First", keys: ["PROJ-1"] }, { title: "Second", keys: ["PROJ-1"] }] };
  const m = { ...fixture.model, order, work: { ...WORK, audit: { missing: 0, pieces } } };
  await onPage("#/status?view=breakdown", async () => Response.json(m), async (host) => {
    const status = statusPage({ token: "t", onNeeds: () => {} }), unmount = status.mount();
    try {
      await status.load();
      const [box] = host.find((e) => e.className === "w21-order");
      expect(box.tags("h2").map((h) => h.textContent)).toContain("Dropped work on no line");
      expect(box.textContent.split("Dropped: Piece on (nobody on it)")).toHaveLength(2);
      expect(box.textContent).toContain("Dropped: Piece also (waits)");
      expect(box.textContent).not.toContain("Piece far");
      expect(box.textContent).not.toContain("Piece unplaced");
      expect(box.textContent).toContain("Piece done");
      expect(host.textContent.split("Piece off")).toHaveLength(3);
    } finally {
      unmount();
    }
  });
  await onPage("#/status?view=breakdown&q=piece", async () => Response.json(m), async (host) => {
    const status = statusPage({ token: "t", onNeeds: () => {} }), unmount = status.mount();
    try {
      await status.load();
      const [box] = host.find((e) => e.className === "w21-order");
      expect(box.textContent).toContain("Dropped: Piece on (nobody on it)");
      expect(box.textContent).not.toContain("Dropped work on no line");
      expect(host.textContent).toContain("Piece off");
    } finally {
      unmount();
    }
  });
  const beside = (listed: boolean) => (droppedRows(m, { all: "" }, () => {}, listed) as unknown as El[]).map((e) => e.textContent).join("");
  expect(beside(false)).toContain("Piece off");
  expect(beside(true)).not.toContain("Piece off");
  expect(beside(true)).toContain("Piece gone");
  expect(beside(true)).toContain("2 more pieces of dropped work are in other versions.");
});

test("the status header counts unfinished work apart from review extras in Breakdown only, unfiltered and filtered", async () => {
  const base = fixture.model.tickets[0];
  const makeT = (key: string, labels: string[], priority = "High") => ({ ...base, key, labels, priority, step: "todo/ready" });
  const tickets = [makeT("PROJ-1", ["remainder"], "High"), makeT("PROJ-2", ["remainder", "residual"], "Low"), makeT("PROJ-3", ["residual"], "High"), makeT("PROJ-4", ["cr-residual"], "Low"), makeT("PROJ-5", [], "High")];
  const closed = [{ ...base, key: "PROJ-6", labels: ["remainder"], priority: "High", step: "done/merged" }];
  const m = { ...fixture.model, work: null, order: null, tickets, counts: { ...fixture.model.counts, total: 6, done: 1, open: 5, remainder: 2, residual: 2 } };
  const route = async (u: string) => Response.json(u.includes("part=closed") ? { tag: m.closedTag, tickets: closed } : m);
  await onPage("#/status?view=breakdown", route, async (host) => {
    const status = statusPage({ token: "t", onNeeds: () => {} }), unmount = status.mount();
    try {
      await status.load();
      const sub = host.find((e) => e.className === "w21-sub")[0].textContent;
      expect(sub).toContain("5 open tickets");
      expect(sub).toContain("2 with leftover work");
      expect(sub).toContain("2 found in review");
    } finally {
      unmount();
    }
  });
  await onPage("#/status?view=breakdown&prio=High", route, async (host) => {
    const status = statusPage({ token: "t", onNeeds: () => {} }), unmount = status.mount();
    try {
      await status.load();
      const sub = host.find((e) => e.className === "w21-sub")[0].textContent;
      expect(sub).toContain("3 open");
      expect(sub).toContain("1 with leftover work");
      expect(sub).toContain("1 found in review");
    } finally {
      unmount();
    }
  });
  for (const view of ["live", "waves"]) {
    await onPage(`#/status?view=${view}`, route, async (host) => {
      const status = statusPage({ token: "t", onNeeds: () => {} }), unmount = status.mount();
      try {
        await status.load();
        const sub = host.find((e) => e.className === "w21-sub")[0].textContent;
        expect(sub).not.toContain("with leftover work");
        expect(sub).not.toContain("found in review");
      } finally {
        unmount();
      }
    });
  }
});

test("no view shows API credit, also from data that holds it", async () => {
  const held = { credit: "API credit will lapse unused: made up.", creditAccounts: [{ account: "A", state: "no-reading" }] };
  for (const hash of ["#/status", "#/status?view=live", "#/status?view=needs"]) {
    await onPage(hash, async () => Response.json({ ...fixture.model, ...held }), async (host) => {
      const status = statusPage({ token: "t", onNeeds: () => {} });
      const unmount = status.mount();
      try {
        await status.load();
        expect(host.dataset.ready).toBe("true");
        expect(host.textContent).not.toContain("API credit");
      } finally { unmount(); }
    });
  }
});

test("Workflow load, state clicks and drill-downs add zero extra /api/status reads vs Breakdown", async () => {
  const callsFor = async (startHash: string, interact: (host: El) => void) => {
    const urls: string[] = [];
    const m = {
      ...fixture.model,
      openPullRequests: [
        { repo: "example/repo", number: 122, draft: false, step: "checks/failing", ci: "red", ticket: "PROJ-11", scope: "here" },
        { repo: "example/repo", number: 199, draft: false, step: "checks/running", ci: "running", ticket: null, scope: "unlinked" },
      ],
      reviewFindings: [],
      mainCi: { running: [], red: [] },
    };
    await onPage(startHash, async (url) => {
      urls.push(url);
      return Response.json(url.includes("part=closed") ? fixture.closed : m);
    }, async (host) => {
      const pushed: string[] = [];
      (globalThis as any).history.pushState = (_s: unknown, _t: string, to: string) => { pushed.push(to); };
      const status = statusPage({ token: "t", onNeeds: () => {} });
      const unmount = status.mount();
      try {
        await status.load();
        const statusReadsAfterLoad = urls.filter((u) => u.includes("/api/status")).length;
        interact(host);
        expect(urls.filter((u) => u.includes("/api/status")).length).toBe(statusReadsAfterLoad);
      } finally { unmount(); }
    });
    return urls;
  };

  const breakdownUrls = await callsFor("#/status?view=breakdown&v=v0.9.1", () => {});
  const workflowUrls = await callsFor("#/status?view=workflow&wm=all&v=v0.9.1&q=zzz&prio=Highest&type=Bug&blocked=1&owed=1", (host) => {
    host.find((e) => e.className === "w21-way-n" && e.dataset.id === "red-check")[0].onclick!();
    host.find((e) => e.tag === "button" && e.textContent === "Open in Breakdown")[0].onclick!();
    expect(host.dataset.view).toBe("breakdown");
    expect(host.find((e) => e.className.includes("w21-pr-row"))).toHaveLength(1);
    expect(host.textContent).not.toContain("Jira priority");
  });
  expect(workflowUrls.filter((u) => u.includes("/api/status"))).toEqual(breakdownUrls.filter((u) => u.includes("/api/status")));
  expect(workflowUrls.filter((u) => !u.includes("/api/status") && !u.includes("/chain-w21.json"))).toEqual([]);
});

test("14220: front line notes show plain state and priority labels without losing text", () => {
  expect(parseFrontNote("BEING BUILT: Highest, for users. Two checks run.")).toEqual({ state: "being built", priority: "Highest", text: "for users. Two checks run." });
  expect(parseFrontNote("BEING BUILT — High, final checks are running")).toEqual({ state: "being built", priority: "High", text: "final checks are running" });
  expect(parseFrontNote("MERGING – Medium, checks run.")).toEqual({ state: "merging", priority: "Medium", text: "checks run." });
  expect(parseFrontNote("NEXT - Low, queued.")).toEqual({ state: "next", priority: "Low", text: "queued." });
  expect(parseFrontNote("NEXT: High. Ready to start.")).toEqual({ state: "next", priority: "High", text: "Ready to start." });
  expect(parseFrontNote("WAITS FOR YOU: Medium — needs a pick.")).toEqual({ state: "waits for you", priority: "Medium", text: "needs a pick." });
  expect(parseFrontNote("MERGING: Low, final check.")).toEqual({ state: "merging", priority: "Low", text: "final check." });
  expect(parseFrontNote("NOT KNOWN: High, waiting on the status check.")).toEqual({ state: "not known", priority: "High", text: "waiting on the status check." });
  expect(parseFrontNote("NOT KNOWN")).toEqual({ state: "not known", priority: "", text: "" });
  expect(parseFrontNote("BEING BUILT: High traffic slows the month.")).toEqual({ state: "being built", priority: "", text: "High traffic slows the month." });
  expect(parseFrontNote("MERGING: Low-latency path is green.")).toEqual({ state: "merging", priority: "", text: "Low-latency path is green." });
  expect(parseFrontNote("BEING BUILT: Highest")).toEqual({ state: "being built", priority: "Highest", text: "" });
  expect(parseFrontNote("Two of three work.")).toEqual({ state: "", priority: "", text: "Two of three work." });
  expect(parseFrontNote("API: returns rows.")).toEqual({ state: "", priority: "", text: "API: returns rows." });
  expect(parseFrontNote("API — returns rows.")).toEqual({ state: "", priority: "", text: "API — returns rows." });
  expect(parseFrontNote("NEXT-DAY — ships tomorrow.")).toEqual({ state: "", priority: "", text: "NEXT-DAY — ships tomorrow." });
  expect(parseFrontNote("NEXT week we ship.")).toEqual({ state: "", priority: "", text: "NEXT week we ship." });

  const front = [
    { title: "Card one", note: "BEING BUILT: Highest, for users. Two checks run.", now: true },
    { title: "Card plain", note: "Two of three work.", now: true },
    { title: "Later one", note: `WAITS FOR YOU: High, confirm ${HOSTILE}` },
    { title: "Later plain", note: "Starts after the review." },
  ];
  const { list } = drawTop({ front }, [], {}, { dropped: [], running: [], waiting: [], faster: [] });
  const items = list().tags("li").filter((li) => li.dataset.section === "front");
  expect(items).toHaveLength(4);
  expect(items[0].find((e) => e.className.includes("w21-tag")).map((e) => [e.dataset.state, e.textContent])).toEqual([["being built", "being built"]]);
  expect(items[0].find((e) => e.className === "w21-prio").map((e) => [e.dataset.prio, e.textContent])).toEqual([["Highest", "Highest"]]);
  expect(items[0].tags("p").map((p) => p.textContent)).toEqual(["for users. Two checks run."]);
  expect(items[1].tags("p").map((p) => p.textContent)).toEqual(["Two of three work."]);
  expect(items[2].find((e) => e.className.includes("w21-tag")).map((e) => e.textContent)).toEqual(["waits for you"]);
  expect(items[2].find((e) => e.className === "w21-prio").map((e) => e.textContent)).toEqual(["High"]);
  expect(items[2].tags("p").map((p) => p.textContent)).toEqual([`confirm ${HOSTILE}`]);
  expect(items[2].tags("img")).toEqual([]);
  expect(items[3].tags("p").map((p) => p.textContent)).toEqual(["Starts after the review."]);
});

test("Parked lines move into the Parked / Let go filter instead of duplicating active work", () => {
  const eight = Array.from({ length: 8 }, (_, i) => `Parked ${i + 1}`);
  const active = drawTop({ parked: eight }, [], {}, { dropped: [], running: [], waiting: [], faster: [] });
  expect(active.list().tags("li").filter((li) => li.dataset.work && li.dataset.bucket === "parked")).toEqual([]);
  const parkedChip = active.list().tags("button").find((b) => b.dataset.nf === "parked")!;
  expect(parkedChip.textContent).toBe("Parked / Let go · 8");
  const filtered = drawTop({ parked: eight }, [], {}, { dropped: [], running: [], waiting: [], faster: [] }, { nf: "parked" });
  expect(filtered.list().tags("li").filter((li) => li.dataset.work).map((li) => li.tags("b")[0].textContent)).toEqual(eight);
});

test("Now deduplicates realistic order, synthetic faster mirror, cap, multi-piece audit, and version tickets into one list", () => {
  const capRow = piece("cap-1", { text: "Shared speed work", state: "running", place: 1 });
  const frontWork = piece("w-front", { text: "Import events from phone", state: "waiting", waits: "file reader", place: 2, key: "PROJ-2", prs: [12] });
  const auditRow = piece("row-p2", { text: "Row P2", state: "running", who: "builder-2", place: 4 });
  const multiRow = piece("row-multi", { text: "Bundle export fixes", state: "running", who: "builder-4", place: 6 });
  const sharedSliceWork = piece("slice-1", { text: "First slice of PROJ-20", state: "running", who: "builder-5", key: "PROJ-20", place: 2 });
  const m = {
    ...withWork({
      running: [capRow, auditRow, multiRow, sharedSliceWork],
      waiting: [frontWork],
      unstarted: [piece("u-1", { text: "Queued item", state: "open", who: "builder-3", place: 5 })],
      dropped: [piece("d-1", { text: "Unowned item", state: "open", who: "", why: "nobody", place: 3 })],
      faster: [
        capRow,
        piece("ord-1", { text: "Import events from phone", state: "running", who: "chief-desk", place: 1 }),
        piece("ord-2", { text: "Already shipped goal", state: "running", who: "chief-desk", place: 2 }),
        piece("ord-3", { text: "Ship cleanly", state: "running", who: "chief-desk", place: 3 }),
        piece("ord-4", { text: "Pick phone theme", state: "running", who: "chief-desk", place: 4 }),
        piece("ord-5", { text: "Translate menu", state: "running", who: "chief-desk", place: 5 }),
        piece("ord-6", { text: "Next slice", state: "running", who: "chief-desk", place: 6 }),
      ],
      audit: {
        missing: 0,
        pieces: [
          { id: "a#PROJ-32", audit: "a", key: "PROJ-32", ticket: "PROJ-32", version: "v0.9.1", text: "Repeat weekly events", worth: 4, state: "working", who: "builder-2", waits: "", next: "", note: "", rowId: "row-p2" },
          { id: "a#L1", audit: "a", key: "L1", ticket: null, version: "v0.9.1", text: "First export piece", worth: 3, state: "working", who: "builder-4", waits: "", next: "", note: "", rowId: "row-multi" },
          { id: "a#L2", audit: "a", key: "L2", ticket: null, version: "v0.9.1", text: "Second export piece", worth: 3, state: "working", who: "builder-4", waits: "", next: "", note: "", rowId: "row-multi" },
          { id: "a#non-ticket-gap", audit: "a", key: "non-ticket-gap", ticket: null, version: "v0.9.1", text: "Standalone audit gap", worth: 5, state: "nobody", who: "", waits: "", next: "", note: "" },
          { id: "a#PROJ-34", audit: "a", key: "PROJ-34", ticket: "PROJ-34", version: "v0.9.1", text: "Already merged piece", worth: 2, state: "main", who: "", waits: "", next: "", note: "PR #99" },
          { id: "a#PROJ-35", audit: "a", key: "PROJ-35", ticket: "PROJ-35", version: "v0.9.1", text: "Dropped old idea", worth: 1, state: "letgo", who: "", waits: "", next: "", note: "obsolete" },
        ],
      },
    }),
    order: {
      title: "The order of work",
      rows: [
        { title: "Import events from phone", place: "front", state: "waits", wait: "file reader", keys: ["PROJ-2"] },
        { title: "Already shipped goal", place: "front", state: "merged", keys: ["PROJ-1"] },
        { title: "Ship PROJ-50 cleanly", place: "front", state: "not known", note: "NEXT: High, queued.", keys: [] },
        { title: "Pick phone theme", place: "front", state: "not known", note: "WAITS FOR YOU: Medium, choose layout.", keys: [] },
        { title: "First slice of PROJ-20", place: "front", state: "not known", keys: ["PROJ-20"] },
        { title: "Second slice of PROJ-20", place: "front", state: "not known", note: "NEXT: Low, after slice one.", keys: ["PROJ-20"] },
        { title: "Merged by note", place: "front", state: "not known", note: "MERGED: landed yesterday.", keys: [] },
        { title: "Dropped by note", place: "front", state: "not known", note: "LET GO: superseded.", keys: [] },
        { title: "Translate menu", place: "behind", state: "not known", keys: [] },
        { title: "Old parked line", place: "parked", state: "not known", keys: [] },
      ],
    },
    top: { heading: "Goal", front: [{ title: "Import events from phone" }], moved: ["Translate menu"], parked: ["Old parked line"], changed: null },
  };
  const items = nowItems(m);
  const active = items.filter((x) => x.bucket !== "parked");
  const parked = items.filter((x) => x.bucket === "parked");
  expect(active.map((x) => [x.section, x.title, x.bucket])).toEqual([
    ["front", "Import events from phone", "waits"],
    ["front", "Ship PROJ-50 cleanly", "nobody"],
    ["front", "Pick phone theme", "waits"],
    ["front", "First slice of PROJ-20", "runs"],
    ["front", "Second slice of PROJ-20", "nobody"],
    ["behind", "Translate menu", "nobody"],
    ["work", "Shared speed work", "runs"],
    ["work", "Unowned item", "nobody"],
    ["work", "Repeat weekly events", "runs"],
    ["work", "Queued item", "waits"],
    ["work", "Bundle export fixes", "runs"],
    ["work", "Next slice", "runs"],
    ["audit", "Standalone audit gap", "nobody"],
  ]);
  expect(new Set(items.map((x) => x.id)).size).toBe(items.length);
  expect(active.find((x) => x.title === "Second slice of PROJ-20")!.who).toBe("");
  expect(active.find((x) => x.title === "Ship PROJ-50 cleanly")!.who).toBe("");
  expect(active.find((x) => x.title === "Translate menu")!.who).toBe("");
  expect(active.find((x) => x.title === "Ship PROJ-50 cleanly")!.place).toBe(0);
  expect(parked.map((x) => [x.title, x.stateLabel])).toEqual([
    ["Dropped by note", "let go"],
    ["Old parked line", "parked"],
    ["Dropped old idea", "let go"],
  ]);
  expect(filterNowItems(items, { nq: "non-ticket-gap" }).shown.map((x) => x.title)).toEqual(["Standalone audit gap"]);
  expect(filterNowItems(items, { nq: "L2" }).shown.map((x) => x.title)).toEqual(["Bundle export fixes"]);
});

test("14220: Now says why a line is let go or not known, and keeps a merged line until its ticket is closed", () => {
  const copies = ["Landed, source broken", "Rest not found", "Source broken, a chief has it"].map((text, i) => piece(`c${i}`, { text }));
  const m = { ...withWork({ running: copies, waiting: [], dropped: [], faster: [] }), tickets: [], top: null, order: { title: "The order of work", rows: [
    { title: "On main", place: "front", state: "merged", wait: "its ticket to be closed", keys: ["PROJ-1"] },
    { title: "Closed", place: "front", state: "merged", keys: ["PROJ-2"] },
    { title: "Chief wrote merged", place: "front", state: "merged", wait: "its ticket to be closed", note: "MERGED: today", keys: ["PROJ-8"] },
    { title: "Rest not seen", place: "front", state: "part on main", why: "GitHub could not be read, so more of it may be open", keys: ["PROJ-9"] },
    { title: "Rest blocked", place: "front", state: "part on main", wait: "PROJ-11 to be on main", keys: ["PROJ-10"] },
    { title: "Rest blocked, chief wrote", place: "front", state: "part on main", wait: "PROJ-11 to be on main", note: "PART ON MAIN: one half", keys: ["PROJ-12"] },
    { title: "Landed, source broken", place: "front", state: "not known", why: "GitHub could not be read", unread: true, landed: true, keys: ["PROJ-13"] },
    { title: "Landed, chief wrote merged", place: "front", state: "not known", why: "GitHub could not be read", unread: true, landed: true, note: "MERGED: today", keys: ["PROJ-15"] },
    { title: "Rest not found", place: "front", state: "part on main, rest not found", why: "1 of its 2 tickets was not found in the Jira copy", keys: ["PROJ-16", "PROJ-98"] },
    { title: "Rest not found, chief wrote merged", place: "front", state: "part on main, rest not found", why: "1 of its 2 tickets was not found in the Jira copy", wait: "a print", note: "MERGED: today", keys: ["PROJ-17", "PROJ-99"] },
    { title: "Source broken, a chief has it", place: "front", state: "not known", why: "GitHub could not be read", unread: true, keys: ["PROJ-14"] },
    { title: "Bare let go", place: "front", state: "not known", note: "LET GO", keys: [] },
    { title: "Source broken", place: "front", state: "not known", why: "the live sessions could not be read", unread: true, keys: ["PROJ-3"] },
    { title: "Source broken, chief wrote", place: "front", state: "not known", why: "the live sessions could not be read", unread: true, note: "NEXT: Low, after the print.", keys: ["PROJ-4"] },
    { title: "Quiet", place: "front", state: "not known", why: "no sign of work on it", keys: ["PROJ-5"] },
    { title: "Closed unbuilt", place: "front", state: "let go", why: "closed in Jira as Duplicate", note: "BEING BUILT: half done", keys: ["PROJ-6"] },
    { title: "Chief let it go", place: "front", state: "let go", why: "closed in Jira as Duplicate", note: "LET GO: superseded.", keys: ["PROJ-7"] },
  ] } };
  expect(nowItems(m).map((x) => [x.title, x.stateLabel, x.note, x.onMain])).toEqual([
    ["On main", "waits for its ticket to be closed", "", "on main"],
    ["Chief wrote merged", "waits for its ticket to be closed", "today", "on main"],
    ["Rest not seen", "part on main", "Part on main: GitHub could not be read, so more of it may be open", ""],
    ["Rest blocked", "part on main, waits for PROJ-11 to be on main", "", ""],
    ["Rest blocked, chief wrote", "part on main, waits for PROJ-11 to be on main", "one half", ""],
    ["Landed, source broken", "not known", "Not known: GitHub could not be read", ""],
    ["Landed, chief wrote merged", "not known", "today · Not known: GitHub could not be read", ""],
    ["Rest not found", "part on main, rest not found", "Not found: 1 of its 2 tickets was not found in the Jira copy", ""],
    ["Rest not found, chief wrote merged", "part on main, rest not found, waits for a print", "today · Not found: 1 of its 2 tickets was not found in the Jira copy", ""],
    ["Source broken, a chief has it", "runs", "", ""],
    ["Bare let go", "let go", "Let go: no reason is written down", ""],
    ["Source broken", "not known", "Not known: the live sessions could not be read", ""],
    ["Source broken, chief wrote", "next", "after the print.", ""],
    ["Quiet", "nobody has it", "", ""],
    ["Closed unbuilt", "let go", "half done · Let go: closed in Jira as Duplicate", ""],
    ["Chief let it go", "let go", "superseded.", ""],
  ]);
  const user = nowItems(userAnswer(m as never) as never);
  expect(user.map((x) => [x.title, x.stateLabel])).toEqual(nowItems(m).map((x) => [x.title, x.stateLabel]));
  expect(user.map((x) => x.note).join(" ")).not.toMatch(/today|one half|after the print|half done|superseded|let go/i);
  expect(user.find((x) => x.title === "Source broken")!.note).toBe("Not known: the live sessions could not be read");
});

test("Now names every pull request on hold across repos, running CI, otherLive, and unread sources", () => {
  const heldPr1 = { repo: "example/repo", number: 12, draft: false, step: "checks/running", ci: "running", ticket: "PROJ-2", pullStep: "Checks running", hold: { reason: "Waiting for schema migration", who: "the chief", since: ago(5) }, scope: "here" };
  const heldPr2 = { repo: "example/other", number: 12, draft: false, step: "checks/parked", ci: "green", ticket: "PROJ-3", pullStep: "Waiting for you", who: "you", since: ago(2), note: "Needs your approval on export format", scope: "elsewhere" };
  const normalPr = { repo: "example/repo", number: 14, draft: false, step: "checks/running", ci: "running", ticket: "PROJ-4", pullStep: "Checks running", scope: "here" };
  const m = {
    ...withWork({ running: [piece("r1", { key: "PROJ-2", prs: [12] })], waiting: [], dropped: [], faster: [], offRows: [12, 14] }),
    openPullRequests: null,
    tickets: [{ ...fixture.model.tickets[0], key: "PROJ-2", prs: [heldPr1] }],
    otherLive: [{ key: "PROJ-3", title: "Other repo work", version: "v0.9.2", step: "checks/parked", prs: [heldPr2], sessions: [], changed: ago(2) }],
    loosePrs: [normalPr],
  };
  expect(heldPullRequests(m).map((h) => [h.repo, h.number, h.reason])).toEqual([
    ["example/repo", 12, "Waiting for schema migration"],
    ["example/other", 12, "Needs your approval on export format"],
  ]);
  const el = nowView(m, { all: "", nb: "order" }, () => {}, NOW) as unknown as El;
  const holdsCard = el.marked("now", "holds")[0];
  expect(holdsCard.tags("h2")[0].textContent).toBe("Pull requests on hold 2");
  expect(holdsCard.textContent).toContain("PR #12");
  expect(holdsCard.textContent).toContain("Waiting for schema migration");
  expect(holdsCard.textContent).toContain("example/other#12");
  expect(holdsCard.textContent).toContain("Needs your approval on export format");
  expect(el.marked("block", "now-list")[0].textContent).toContain("PR #12 on hold: Waiting for schema migration");
  expect(el.marked("block", "offrows")[0].textContent).toContain("#14");
  expect(el.marked("block", "offrows")[0].textContent).not.toContain("#12");

  const unreadDb = { ...withWork({}), openPullRequests: [], sources: { ...model.sources, db: { state: "error", stale: false } } };
  const unreadHolds = (nowView(unreadDb, { all: "", nb: "order" }, () => {}, NOW) as unknown as El).marked("now", "holds")[0];
  expect(unreadHolds.tags("h2")[0].textContent).toBe("Pull requests on hold –");
  expect(unreadHolds.textContent).not.toContain("No pull requests on hold.");
});

test("14991: done and open are counted in tickets, so they add up to the version, and the work without a ticket stands beside them", () => {
  const ticket = fixture.model.tickets[0], of = (key: string) => ({ ...ticket, key, prs: [] });
  const m = {
    ...withWork({ running: [], waiting: [], dropped: [], faster: [], over: 511, lists: { ledger: ago(50) }, unstarted: [piece("a", { key: "PROJ-1", state: "open" }), piece("b", { state: "open" })] }),
    version: model.version, tickets: ["PROJ-1", "PROJ-2", "PROJ-3"].map(of), order: { title: "The order of work", rows: [{ title: "One line, two tickets", keys: ["PROJ-1", "PROJ-2"], place: "front", state: "waiting" }] },
    counts: { ...model.counts, done: 6, open: 3, total: 9 }, closed: null,
  };
  const s = nowSummary(m);
  expect([s.done + s.tickets, s.tickets, s.pieces]).toEqual([9, 3, 1]);
  expect(s.runs + s.waits + s.nobody).toBe(4);
  const viz = (nowView(m, { all: "", nb: "order" }, () => {}, NOW) as unknown as El).marked("now", "viz")[0];
  expect(viz.marked("vizLink", "open")[0].textContent).toBe("3 open and 1 piece of work without an open ticket");
  expect(viz.textContent).toContain("67% of the tickets done");
  expect(viz.textContent).toContain("The list of open work was last written 2 days ago. It is old, so this may not be true any more. The chief writes it by hand.");
  expect(viz.textContent).toContain("511 rows of that list name only closed tickets, so they are not shown.");
  const counted = filterNowItems(nowItems(m), {}, weighWork(m)).counts;
  expect([counted.all, counted.runs, counted.waits, counted.nobody]).toEqual([s.open, s.runs, s.waits, s.nobody]);
  expect((nowView(m, { all: "", nb: "order" }, () => {}, NOW) as unknown as El).marked("block", "now-list")[0].tags("h2")[0].textContent).toBe("Work in order 3 rows");
  const parkedToo = { ...m, order: { title: "The order of work", rows: [{ title: "Later", keys: ["PROJ-3"], place: "parked", state: "waiting" }, ...m.order.rows] } }, p = nowSummary(parkedToo);
  expect([p.done + p.tickets, p.parked]).toEqual([9, 1]);
});

test("every count in the top drawing and filter bar opens the exact number of matching rows and keeps Now place separate from Live", () => {
  const closedDone = Array.from({ length: 6 }, (_, i) => ({ ...fixture.model.tickets[0], key: `PROJ-${80 + i}`, title: `Done item ${i + 1}`, step: "done/merged", merged: [200 + i] }));
  const m = {
    ...withWork({
      running: [piece("r1", { place: 1 }), piece("r2", { place: 2 })],
      waiting: [piece("w1", { state: "waiting", waits: "review", place: 2 })],
      unstarted: [piece("u1", { state: "open", who: "builder-2", place: 5 })],
      dropped: [piece("d1", { state: "open", who: "", why: "nobody", place: 1 }), piece("d2", { state: "open", who: "", why: "nobody", place: 5 }), piece("d3", { state: "open", who: "", why: "nobody", place: 5 })],
      faster: [],
    }),
    closed: closedDone,
    counts: { ...model.counts, done: 6, open: 7, total: 13 },
    top: { heading: "Goal", front: [{ title: "Front goal" }], moved: [], parked: ["Later A", "Later B"], changed: null },
  };
  const items = nowItems(m), summary = nowSummary(m, items);
  expect(summary).toMatchObject({ done: 6, runs: 2, waits: 2, nobody: 4, parked: 2, open: 8, total: 14 });

  const clicks: Patch[] = [];
  const root = nowView(m, { all: "", nb: "order" }, (p: Patch) => clicks.push(p), NOW) as unknown as El;
  const viz = root.marked("now", "viz")[0];
  for (const [bucket, expected] of [["done", 6], ["runs", 2], ["waits", 2], ["nobody", 4]] as const) {
    const tile = viz.marked("bucket", bucket)[0];
    expect(tile.tags("b")[0].textContent).toBe(String(expected));
    clicks.length = 0;
    tile.onclick!();
    const afterTile = nowView(m, clicks[0], () => {}, NOW) as unknown as El;
    expect(afterTile.marked("block", "now-list")[0].tags("li").filter((li) => li.dataset.work)).toHaveLength(expected);

    const seg = viz.marked("seg", bucket)[0];
    clicks.length = 0;
    seg.onclick!();
    const afterSeg = nowView(m, clicks[0], () => {}, NOW) as unknown as El;
    expect(afterSeg.marked("block", "now-list")[0].tags("li").filter((li) => li.dataset.work)).toHaveLength(expected);
  }

  for (const [vizLink, expected] of [["open", 8], ["parked", 2], ["done", 6]] as const) {
    clicks.length = 0;
    viz.marked("vizLink", vizLink)[0].onclick!();
    const afterLink = nowView(m, clicks[0], () => {}, NOW) as unknown as El;
    expect(afterLink.marked("block", "now-list")[0].tags("li").filter((li) => li.dataset.work)).toHaveLength(expected);
  }

  const filterBar = root.marked("block", "now-list")[0];
  for (const [nf, expected] of [["all", 8], ["runs", 2], ["waits", 2], ["nobody", 4], ["parked", 2], ["done", 6]] as const) {
    const chip = filterBar.marked("nf", nf)[0];
    expect(chip.textContent).toContain(`· ${expected}`);
    clicks.length = 0;
    chip.onclick!();
    const afterChip = nowView(m, clicks[0], () => {}, NOW) as unknown as El;
    expect(afterChip.marked("block", "now-list")[0].tags("li").filter((li) => li.dataset.work)).toHaveLength(expected);
  }

  clicks.length = 0;
  filterBar.marked("placeChip", "front")[0].onclick!();
  expect(clicks[0]).toEqual({ nb: "order", np: "front", all: "now-list" });
  expect("place" in clicks[0]).toBe(false);

  const released = {
    ...m,
    version: { name: "v1.9.0", released: true },
    versions: [{ name: "v1.9.0", released: true, total: 1, done: 1 }, { name: "v1.9.1", released: false, total: 9, done: 1 }],
    tickets: [],
    closed: [closedDone[0]],
    counts: { ...model.counts, done: 1, open: 0, total: 1 },
  };
  expect(nowSummary(released)).toMatchObject({ done: 1, runs: 0, waits: 0, nobody: 0, open: 0, total: 1 });

  const withNoneOnly = nowView(withWork({ running: [piece("r1", { place: 1 })], waiting: [], dropped: [], faster: [] }), { np: "none" }, () => {}, NOW) as unknown as El;
  expect(withNoneOnly.marked("block", "now-list")[0].marked("placeChip", "none")).toHaveLength(1);
});

test("Now classifies version tickets using open blockers only, matches runningVersion, preserves cross-version audit pieces, and flags unreadable ledgers with parked lines", () => {
  const readyMergedBlocker = { ...fixture.model.tickets[0], key: "PROJ-3", title: "Ready after merged blocker", step: "todo/ready", blockedBy: ["PROJ-13", "PROJ-999"], prs: [], sessions: [] };
  const activeBlocked = { ...fixture.model.tickets[0], key: "PROJ-4", title: "Blocked by open ticket", step: "todo/backlog", blockedBy: ["PROJ-3"], prs: [], sessions: [] };
  const openSlicedTicket = { ...fixture.model.tickets[0], key: "PROJ-5", title: "Still open after slice merged", step: "todo/ready", blockedBy: [], prs: [], sessions: [] };
  const noFixVerTicket = { ...fixture.model.tickets[0], key: "PROJ-8", title: "Unversioned live ticket", version: "none", step: "todo/ready", blockedBy: [], prs: [], sessions: [] };
  const closedDone = [{ ...fixture.model.tickets[0], key: "PROJ-13", title: "Merged blocker", step: "done/merged", merged: [101] }];
  const base = {
    ...model,
    version: { name: "v1.9.1", released: false },
    versions: [
      { name: "v1.9.0", released: false, total: 2, done: 2 },
      { name: "v1.9.1", released: false, total: 4, done: 1 },
      { name: "v1.9.2", released: false, total: 2, done: 0 },
      { name: "none", released: false, total: 0, done: 0 },
    ],
    tickets: [readyMergedBlocker, activeBlocked, openSlicedTicket],
    otherLive: [noFixVerTicket],
    closed: closedDone,
    outside: {},
    order: {
      title: "The order of work",
      rows: [
        { title: "Slice one of PROJ-5", place: "front", state: "not known", note: "MERGED: slice one landed.", keys: ["PROJ-5"] },
        { title: "Unkeyed project goal", place: "front", state: "not known", keys: [] },
        { title: "Unversioned live goal", place: "front", state: "not known", keys: ["PROJ-8"] },
      ],
    },
    work: {
      ...WORK,
      running: [
        piece("other-ver-row", { version: "v1.9.2", key: null }),
        piece("unver-live-row", { version: "none", key: "PROJ-8", text: "Unversioned live goal" }),
      ],
      waiting: [], unstarted: [], dropped: [], faster: [],
      audit: {
        missing: 0,
        pieces: [{ id: "a#here", audit: "a", key: "here", ticket: null, version: "v1.9.1", text: "Piece in v1.9.1", worth: 4, state: "nobody", who: "", waits: "", next: "", note: "", rowId: "other-ver-row" }],
      },
    },
  };
  const items = nowItems(base);
  expect(items.find((x) => x.keys.includes("PROJ-3"))).toMatchObject({ bucket: "nobody", waits: "" });
  expect(items.find((x) => x.keys.includes("PROJ-4"))).toMatchObject({ bucket: "waits", stateLabel: "waits for PROJ-3" });
  expect(items.find((x) => x.keys.includes("PROJ-5"))).toMatchObject({ title: "Still open after slice merged" });
  expect(items.some((x) => x.title === "Unkeyed project goal")).toBe(true);
  expect(items.some((x) => x.title === "Piece in v1.9.1")).toBe(true);
  expect(items.filter((x) => x.keys.includes("PROJ-8"))).toHaveLength(1);
  expect(items.find((x) => x.keys.includes("PROJ-8"))).toMatchObject({ section: "front", who: "builder-1" });

  const noVerItems = nowItems({ ...base, version: { name: "none", released: false }, tickets: [] });
  expect(noVerItems.some((x) => x.title === "Unkeyed project goal")).toBe(false);

  const allNamedDone = {
    ...base,
    versions: [
      { name: "v1.9.0", released: true, total: 2, done: 2 },
      { name: "v1.9.1", released: false, total: 4, done: 4 },
      { name: "none", released: false, total: 0, done: 0 },
    ],
    tickets: [],
  };
  expect(nowItems({ ...allNamedDone, version: { name: "none", released: false } }).some((x) => x.title === "Unkeyed project goal")).toBe(true);
  expect(nowItems({ ...allNamedDone, version: { name: "v1.9.1", released: false } }).some((x) => x.title === "Unkeyed project goal")).toBe(false);

  const futureVer = {
    ...base,
    version: { name: "v1.9.2", released: false },
    tickets: [{ ...fixture.model.tickets[0], key: "PROJ-90", title: "Future order item", step: "todo/ready", blockedBy: [], prs: [], sessions: [] }],
    otherLive: [],
    order: { title: "The order of work", rows: [{ title: "Future order item", place: "front", state: "not known", keys: ["PROJ-90"] }] },
    work: {
      ...WORK,
      running: [piece("future-row", { version: "none", key: null, text: "Future order item" })],
      waiting: [], unstarted: [], dropped: [], faster: [],
      audit: {
        missing: 0,
        pieces: [{ id: "a#fut", audit: "a", key: "fut", ticket: null, version: "v1.9.2", text: "Future audit", worth: 4, state: "working", who: "builder-1", waits: "", next: "", note: "", rowId: "future-row" }],
      },
    },
  };
  const futureItems = nowItems(futureVer);
  expect(futureItems.filter((x) => x.keys.includes("PROJ-90"))).toHaveLength(1);
  expect(futureItems.find((x) => x.keys.includes("PROJ-90"))).toMatchObject({ section: "front", who: "builder-1" });

  const unreadWithParked = {
    ...withWork({ lists: { needs: ago(1) }, running: [], waiting: [], dropped: [], faster: [] }),
    closed: closedDone,
    counts: { ...model.counts, done: 1, open: 0, total: 1 },
    top: { heading: "Goal", front: [], moved: [], parked: ["Parked only"], changed: null },
  };
  const vizText = (nowView(unreadWithParked, { all: "", nb: "order" }, () => {}, NOW) as unknown as El).marked("now", "viz")[0].textContent;
  expect(vizText).toContain("Open work not read");
  expect(vizText).not.toContain("100% done");

  const ownedFront = {
    ...withWork({
      running: [], waiting: [], dropped: [],
      faster: [
        piece("ord-run", { text: "Read the report", state: "running", who: "desk", place: 1 }),
        piece("ord-wait", { text: "Print the report", state: "waiting", who: "mcp:builder-1", waits: "word:operator", place: 2 }),
        piece("ord-back", { text: "Read the notes", state: "running", who: "desk", place: 3 }),
      ],
    }),
    order: {
      title: "The order of work",
      rows: [
        { title: "Read the report", place: "front", state: "not known", keys: [] },
        { title: "Print the report", place: "front", state: "waits", wait: "word from operator", keys: [] },
        { title: "Read the notes", place: "behind", state: "not known", keys: [] },
      ],
    },
    top: { heading: "Goal", front: [{ title: "Read the report" }, { title: "Print the report" }], moved: [], parked: [], changed: null },
  };
  const ownedItems = nowItems(ownedFront);
  expect(ownedItems.find((x) => x.title === "Read the report")).toMatchObject({ bucket: "runs", stateLabel: "running", who: "desk" });
  expect(ownedItems.find((x) => x.title === "Print the report")).toMatchObject({ bucket: "waits", stateLabel: "waits for word from operator", who: "mcp:builder-1" });
  expect(ownedItems.find((x) => x.title === "Read the notes")).toMatchObject({ bucket: "nobody", stateLabel: "nobody has it", who: "" });

  const letGoWithOpenWork = {
    ...base,
    tickets: [
      { ...fixture.model.tickets[0], key: "PROJ-20", title: "Keep open ticket", step: "checks/running", blockedBy: [], prs: [{ repo: "example/repo", number: 55, draft: false, step: "checks/running", ci: "running", ticket: "PROJ-20" }], sessions: [] },
      { ...fixture.model.tickets[0], key: "PROJ-88", title: "Title matched ticket", step: "agent/building", blockedBy: [], prs: [], sessions: [] },
    ],
    otherLive: [],
    order: {
      title: "The order of work",
      rows: [
        { title: "Old dropped slice", place: "front", state: "in review", note: "LET GO: superseded.", keys: ["PROJ-20"] },
        { title: "Active slice", place: "front", state: "in review", keys: ["PROJ-20"] },
        { title: "Title matched work", place: "front", state: "not known", keys: [] },
      ],
    },
    work: {
      ...WORK,
      running: [
        piece("w-open-20", { key: "PROJ-20", text: "Live work on PROJ-20", who: "builder-1", version: "v1.9.1" }),
        piece("w-unkeyed-88", { key: "PROJ-88", text: "Title matched work", who: "builder-2", version: "v1.9.1" }),
      ],
      waiting: [], unstarted: [], dropped: [], faster: [],
      audit: {
        missing: 0,
        pieces: [
          { id: "a#PROJ-20", audit: "a", key: "PROJ-20", ticket: "PROJ-20", version: "v1.9.1", text: "Audit for PROJ-20", worth: 4, state: "nobody", who: "", waits: "", next: "", note: "" },
          { id: "a#PROJ-88", audit: "a", key: "PROJ-88", ticket: "PROJ-88", version: "v1.9.1", text: "Audit for PROJ-88", worth: 3, state: "nobody", who: "", waits: "", next: "", note: "" },
        ],
      },
    },
  };
  const lgItems = nowItems(letGoWithOpenWork);
  expect(lgItems.find((x) => x.title === "Old dropped slice")).toMatchObject({ section: "parked", bucket: "parked", orderRank: 0, who: "", prs: [] });
  expect(lgItems.find((x) => x.title === "Active slice")).toMatchObject({ section: "front", bucket: "runs", stateLabel: "in review", orderRank: 1, who: "builder-1", audit: "a", prs: [{ repo: "example/repo", number: 55 }] });
  expect(lgItems.find((x) => x.title === "Title matched work")).toMatchObject({ section: "front", bucket: "runs", orderRank: 2, who: "builder-2", audit: "a" });
  expect(lgItems.filter((x) => x.keys.includes("PROJ-88"))).toHaveLength(1);
  expect(lgItems.filter((x) => x.section === "audit")).toEqual([]);

  const opHoldPr = { repo: "example/repo", number: 17, draft: false, step: "checks/parked", ci: "green", ticket: "PROJ-7", pullStep: "On hold", who: "the chief", note: "Confirm rollout plan", hold: { reason: "Confirm rollout plan", who: "you", since: ago(2) } };
  const inNoteYouPr = { repo: "example/repo", number: 18, draft: false, step: "checks/parked", ci: "green", ticket: "PROJ-8", pullStep: "On hold", who: "you", note: "Confirm rollout plan", since: ago(1) };
  const holds = heldPullRequests({ ...model, openPullRequests: [opHoldPr, inNoteYouPr], tickets: [], otherLive: [], loosePrs: [] });
  expect(holds).toMatchObject([
    { number: 17, reason: "Confirm rollout plan", who: "you", waitingYou: true },
    { number: 18, reason: "Confirm rollout plan", who: "you", waitingYou: true },
  ]);
});

test("Live header counts only what its list shows with the version named, and opens rows in other versions", async () => {
  const one = fixture.model.tickets.find((t) => t.key === "PROJ-7")!;
  const manyTickets = Array.from({ length: 35 }, (_, i) => ({ ...one, key: `PROJ-${300 + i}`, title: `Item ${i}` }));
  const row = (id: string, key: string | null, version: string, state: "running" | "waiting" | "open" = "running") => ({
    id, text: `Work ${id}`, state, who: "builder-1", next: "", waits: "", wakes: "", place: 1, rank: 1, busy: false,
    prs: [], ref: id, named: [], after: [], tags: [], key, version, since: ago(1),
  });
  const work = {
    ...WORK,
    total: 4,
    running: [row("r-here", "PROJ-300", "v0.9.1"), row("r-other-1", "PROJ-901", "v0.9.2")],
    waiting: [row("w-other-2", "PROJ-902", "v0.9.2", "waiting")],
    unstarted: [row("u-none", null, "none", "open")],
    dropped: [],
  };
  const m = { ...fixture.model, tickets: manyTickets, work };
  await onPage("#/status?view=live&v=v0.9.1", async () => Response.json(m), async (host) => {
    const status = statusPage({ token: "t", onNeeds: () => {} }), unmount = status.mount();
    try {
      await status.load();
      const sub = host.find((e) => e.className === "w21-sub")[0];
      expect(sub.textContent).toContain("30 of 35 rows of open work in v0.9.1");
      expect(host.find((e) => e.className === "w21-live-count")[0].tags("b")[0].textContent).toBe("30");
      const bandSum = host.find((e) => e.className === "w21-band").reduce((n, b) => n + (Number(b.find((e) => e.className === "w21-n")[0]?.textContent) || 0), 0);
      expect(bandSum).toBe(35);
      expect(host.find((e) => e.className === "w21-rowg")).toHaveLength(30);
      const moreBtn = host.find((e) => e.className === "w21-more w21-wide")[0];
      expect(moreBtn.textContent).toBe("Show more · 5 left");
      moreBtn.onclick!();
      expect(host.find((e) => e.className === "w21-rowg")).toHaveLength(35);
      expect(host.find((e) => e.className === "w21-live-count")[0].textContent).toBe("35 rows of open work in v0.9.1");
      const otherBtn = host.tags("button").find((b) => b.textContent === "in other versions: 3")!;
      expect(otherBtn).toBeDefined();
      expect(host.find((e) => e.className.includes("w21-other-list"))).toHaveLength(0);
      otherBtn.onclick!();
      const panel = host.find((e) => e.className.includes("w21-other-list"))[0];
      expect(panel.tags("li")).toHaveLength(3);
      expect(panel.textContent).toContain("Work r-other-1");
      expect(panel.textContent).toContain("Work w-other-2");
      expect(panel.textContent).toContain("Work u-none");
    } finally { unmount(); }
  });
});

test("Live pull request list and tracks show derived steps, responsible actor and since timestamp", async () => {
  const pr201 = { repo: "example/repo", number: 201, draft: false, step: "checks/parked", ci: "green", ticket: "PROJ-2", scope: "here", pullStep: "On hold", who: "the chief", since: ago(2) };
  const pr202 = { repo: "example/repo", number: 202, draft: false, step: "checks/parked", ci: "green", ticket: "PROJ-3", scope: "here", pullStep: "Waiting for you", who: "you", since: ago(4) };
  const pr203 = { repo: "example/repo", number: 203, draft: false, step: "go/green", ci: "green", ticket: "PROJ-4", scope: "here", pullStep: "Merged" };
  const pr204 = { repo: "example/repo", number: 204, draft: true, step: "review/open", ci: "none", ticket: "PROJ-5", scope: "here", pullStep: "Draft", who: "the assigned agent", since: ago(1) };
  const tickets = fixture.model.tickets.map((t) => (t.key === "PROJ-2" ? { ...t, step: "checks/parked", prs: [pr201] } : t));
  const m = {
    ...fixture.model,
    tickets,
    openPullRequests: [pr201, pr202, pr203, pr204],
  };
  await onPage("#/status?view=live&v=v0.9.1", async () => Response.json(m), async (host) => {
    const status = statusPage({ token: "t", onNeeds: () => {} }), unmount = status.mount();
    try {
      await status.load();
      const trackMeta = host.marked("ticket", "PROJ-2")[0].find((e) => e.className === "w21-pr-meta")[0].textContent;
      expect(trackMeta).toContain("On hold");
      expect(trackMeta).toContain("waits for the chief");
      expect(trackMeta).toContain("since ");
      host.tags("button").find((b) => b.textContent.includes("open pull requests"))!.onclick!();
      const items = host.find((e) => e.attrs["aria-label"] === "Open pull requests")[0].tags("li").map((li) => li.textContent);
      expect(items[0]).toContain("On hold");
      expect(items[0]).toContain("for the chief");
      expect(host.find((e) => e.attrs["aria-label"] === "Open pull requests")[0].tags("li")[0].find((e) => e.dataset.since === pr201.since)).toHaveLength(1);
      expect(items[1]).toContain("Waiting for you");
      expect(items[1]).toContain("for you");
      expect(items[0]).not.toEqual(items[1]);
      expect(items[2]).toContain("Merged");
      expect(items[2]).not.toContain("CI passed");
      expect(items[3].split("Draft")).toHaveLength(2);
    } finally { unmount(); }
  });
});

test("without a work ledger, in other versions excludes backlog tickets and matches the rows that open", async () => {
  const m = {
    ...fixture.model,
    work: null,
    versions: [
      { name: "v0.9.1", released: false, total: 13, done: 1 },
      { name: "v0.9.2", released: false, total: 4, done: 0 },
    ],
    otherLive: [
      { key: "PROJ-201", title: "Active in next version", version: "v0.9.2", step: "agent/building", prs: [], sessions: [], changed: ago(1) },
    ],
  };
  await onPage("#/status?view=live&v=v0.9.1", async () => Response.json(m), async (host) => {
    const status = statusPage({ token: "t", onNeeds: () => {} }), unmount = status.mount();
    try {
      await status.load();
      const otherBtn = host.tags("button").find((b) => b.className.includes("w21-other-versions"))!;
      expect(otherBtn.textContent).toBe("in other versions: 1");
      otherBtn.onclick!();
      const panel = host.find((e) => e.className.includes("w21-other-list"))[0];
      expect(panel.tags("li")).toHaveLength(1);
      expect(panel.textContent).toContain("Active in next version");
    } finally { unmount(); }
  });
});

test("On hold row wins over draft in the Live pull request list, and in other versions applies type and stage zoom filters", async () => {
  const m = {
    ...fixture.model,
    work: null,
    openPullRequests: [
      { repo: "example/repo", number: 301, draft: true, step: "checks/parked", ci: "none", ticket: "PROJ-2", scope: "here", pullStep: "On hold" },
    ],
    otherLive: [
      { key: "PROJ-301", title: "Bug in CI", version: "v0.9.2", type: "Bug", step: "checks/running", prs: [], sessions: [], changed: ago(1) },
      { key: "PROJ-302", title: "Story in CI", version: "v0.9.2", type: "Story", step: "checks/running", prs: [], sessions: [], changed: ago(1) },
      { key: "PROJ-303", title: "Bug building", version: "v0.9.2", type: "Bug", step: "agent/building", prs: [], sessions: [], changed: ago(1) },
    ],
  };
  await onPage("#/status?view=live&v=v0.9.1&type=Bug", async () => Response.json(m), async (host) => {
    const status = statusPage({ token: "t", onNeeds: () => {} }), unmount = status.mount();
    try {
      await status.load();
      host.tags("button").find((b) => b.textContent.includes("open pull request"))!.onclick!();
      const prRow = host.find((e) => e.attrs["aria-label"] === "Open pull requests")[0].tags("li")[0].textContent;
      expect(prRow).toContain("On hold");
      expect(prRow).not.toContain("Draft");
      const otherBtn = host.tags("button").find((b) => b.className.includes("w21-other-versions"))!;
      expect(otherBtn.textContent).toBe("in other versions: 2");
      otherBtn.onclick!();
      expect(host.find((e) => e.className.includes("w21-other-list"))[0].tags("li")).toHaveLength(2);
      host.tags("button").find((b) => b.attrs["aria-label"] === "Look inside In CI")!.onclick!();
      expect(host.tags("button").find((b) => b.className.includes("w21-other-versions"))!.textContent).toBe("in other versions: 1");
      expect(host.find((e) => e.className.includes("w21-other-list"))[0].tags("li")).toHaveLength(1);
    } finally { unmount(); }
  });
});

test("work rows pointing only at a merged red PR stay visible without CI failure warnings", async () => {
  const row = (id: string, key: string | null) => ({
    id, text: `Work ${id}`, state: "running", who: "builder-1", next: "", waits: "", wakes: "", place: 1, rank: 1, busy: false,
    prs: [50], ref: id, named: [50], after: [], tags: [], key, version: "v0.9.1", since: ago(1),
  });
  const m = {
    ...fixture.model,
    openPullRequests: [
      { repo: "example/repo", number: 50, draft: false, step: "done/merged", ci: "red", ticket: "PROJ-7", scope: "here", pullStep: "Merged" },
    ],
    work: { ...WORK, total: 2, running: [row("bare-merged", null), row("linked-merged", "PROJ-7")], waiting: [], unstarted: [], dropped: [] },
  };
  await onPage("#/status?view=live&v=v0.9.1", async () => Response.json(m), async (host) => {
    const status = statusPage({ token: "t", onNeeds: () => {} }), unmount = status.mount();
    try {
      await status.load();
      expect(host.marked("ticket", "bare-merged")).toHaveLength(1);
      expect(host.marked("ticket", "PROJ-7")[0].textContent).not.toContain("Failing in CI");
    } finally { unmount(); }
  });
});

test("Live header matches rendered tracks when one ticket groups multiple rows, and work-mode in other versions obeys stage, hidden and type filters", async () => {
  const row = (id: string, key: string | null, version: string, state: "running" | "waiting" | "open" = "running", prs: number[] = [], after: object[] = [], wakes = "") => ({
    id, text: `Work ${id}`, state, who: "builder-1", next: "", waits: "", wakes, place: 1, rank: 1, busy: false,
    prs, ref: id, named: prs, after, tags: [], key, version, since: ago(1),
  });
  const t1 = { ...fixture.model.tickets.find((t) => t.key === "PROJ-7")!, key: "PROJ-501", type: "Bug", step: "agent/building" };
  const t2 = { ...fixture.model.tickets.find((t) => t.key === "PROJ-7")!, key: "PROJ-502", type: "Story", step: "checks/running" };
  const pr601 = { repo: "example/repo", number: 601, draft: false, step: "checks/running", ci: "running", ticket: "PROJ-601", pullStep: "Checks running" };
  const pr777 = { repo: "example/repo", number: 777, draft: false, step: "review/open", ci: "none", ticket: null, scope: "unlinked" };
  const m = {
    ...fixture.model,
    tickets: [t1, t2],
    openPullRequests: [{ ...pr601, scope: "elsewhere" }, pr777],
    otherLive: [
      { key: "PROJ-601", title: "Other CI bug", version: "v0.9.2", type: "Bug", step: "checks/running", prs: [pr601], sessions: [], changed: ago(1) },
      { key: "PROJ-602", title: "Other agent story", version: "v0.9.2", type: "Story", step: "agent/building", prs: [], sessions: [], changed: ago(1) },
    ],
    work: {
      ...WORK,
      total: 8,
      running: [
        row("r1", "PROJ-501", "v0.9.1"),
        row("r2", "PROJ-501", "v0.9.1"),
        row("r3", "PROJ-502", "v0.9.1"),
        row("o1", "PROJ-601", "v0.9.2", "running", [601]),
        row("o2", "PROJ-602", "v0.9.2", "running"),
      ],
      waiting: [],
      unstarted: [
        row("o3", null, "none", "open", [], [{ pr: 999 }], "main:#999"),
        row("o4", null, "none", "open", [], [{ pr: 777 }], "main:#777"),
        row("o5", null, "none", "open", [], [{ key: "PROJ-13" }], "main:PROJ-13"),
      ],
      faster: [row("f1", null, "none", "running", [777])],
      dropped: [],
      offRows: [],
    },
  };
  const route = async (u: string) => Response.json(u.includes("part=closed") ? { tag: m.closedTag, tickets: fixture.closed.tickets } : m);
  await onPage("#/status?view=live&v=v0.9.1", route, async (host) => {
    const status = statusPage({ token: "t", onNeeds: () => {} }), unmount = status.mount();
    try {
      await status.load();
      expect(host.find((e) => e.className === "w21-rowg")).toHaveLength(2);
      expect(host.find((e) => e.className === "w21-live-count")[0].textContent).toBe("2 tracks · 3 rows of open work in v0.9.1");
      expect(host.tags("button").find((b) => b.className.includes("w21-other-versions"))!.textContent).toBe("in other versions: 5");
      host.tags("button").find((b) => b.attrs["aria-label"] === "Look inside In CI")!.onclick!();
      expect(host.find((e) => e.className === "w21-rowg")).toHaveLength(1);
      expect(host.tags("button").find((b) => b.className.includes("w21-other-versions"))!.textContent).toBe("in other versions: 1");
      host.tags("button").find((b) => b.className.includes("w21-other-versions"))!.onclick!();
      expect(host.find((e) => e.className.includes("w21-other-list"))[0].textContent).toContain("Work o1");
      expect(host.find((e) => e.className.includes("w21-other-list"))[0].textContent).not.toContain("Work o2");
    } finally { unmount(); }
  });
  await onPage("#/status?view=live&v=v0.9.1&type=Bug&hide=agent&promise=1", route, async (host) => {
    const status = statusPage({ token: "t", onNeeds: () => {} }), unmount = status.mount();
    try {
      await status.load();
      expect(host.tags("button").find((b) => b.className.includes("w21-other-versions"))!.textContent).toBe("in other versions: 1");
    } finally { unmount(); }
  });
  await onPage("#/status?view=live&v=v0.9.1&step=todo/ready", route, async (host) => {
    const status = statusPage({ token: "t", onNeeds: () => {} }), unmount = status.mount();
    try {
      await status.load();
      expect(host.tags("button").find((b) => b.className.includes("w21-other-versions"))!.textContent).toBe("in other versions: 2");
      host.tags("button").find((b) => b.className.includes("w21-other-versions"))!.onclick!();
      const panel = host.find((e) => e.className.includes("w21-other-list"))[0].textContent;
      expect(panel).toContain("Work o3");
      expect(panel).toContain("Work o5");
      expect(panel).not.toContain("Work o4");
    } finally { unmount(); }
  });
});

test("in other versions includes backlog and waiting in To do zoom and uses each ticket's own parent epic for group filter", async () => {
  const m = {
    ...fixture.model,
    work: null,
    otherLive: [
      { key: "PROJ-401", title: "Under other epic", version: "v0.9.2", step: "todo/ready", area: "Calendar", parent: "PROJ-400", prs: [], sessions: [], changed: ago(1) },
      { key: "PROJ-402", title: "Direct in Calendar", version: "v0.9.2", step: "todo/ready", area: "Calendar", parent: null, prs: [], sessions: [], changed: ago(1) },
      { key: "PROJ-403", title: "Backlog in Calendar", version: "v0.9.2", step: "todo/backlog", area: "Calendar", parent: null, prs: [], sessions: [], changed: ago(1) },
      { key: "PROJ-404", title: "Waiting in Calendar", version: "v0.9.2", step: "todo/waits", area: "Calendar", parent: null, prs: [], sessions: [], changed: ago(1) },
    ],
  };
  await onPage("#/status?view=live&v=v0.9.1&group=area%3ACalendar", async () => Response.json(m), async (host) => {
    const status = statusPage({ token: "t", onNeeds: () => {} }), unmount = status.mount();
    try {
      await status.load();
      expect(host.tags("button").find((b) => b.className.includes("w21-other-versions"))!.textContent).toBe("in other versions: 1");
      host.tags("button").find((b) => b.attrs["aria-label"] === "Look inside Not started")!.onclick!();
      expect(host.tags("button").find((b) => b.className.includes("w21-other-versions"))!.textContent).toBe("in other versions: 3");
    } finally { unmount(); }
  });
});
