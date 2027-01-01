import { afterAll, beforeAll, expect, test } from "bun:test";
import type { DbFacts, DbRow } from "../status-db";
import { buildStatus, type Facts, type Issue } from "../status-model";
import type { Src, SrcId } from "../status-types";
import { waves } from "../public/status-waves.js";
import fixture from "./fixtures/status-model.json";

const NOW = Date.parse("2026-01-15T12:00:00Z");
const SOURCES = Object.fromEntries(
  (["jira", "db", "git", "t3", "workers", "promises", "owed", "github"] as SrcId[]).map((id) => [
    id,
    { state: "ok", stale: false },
  ]),
) as Record<SrcId, Src>;

const issue = (k: number, x: Partial<Issue> = {}): Issue => ({
  k,
  p: "PROJ",
  sn: "To Do",
  cat: "To Do",
  res: "",
  fv: ["v0.9.1"],
  labels: [],
  sector: "Calendar",
  upd: "2026-01-12T09:00:00.000Z",
  title: `Ticket ${k}`,
  blockedBy: [],
  type: "Story",
  priority: "High",
  parent: null,
  created: "2026-01-05T09:00:00.000Z",
  ...x,
});

const db = (x: Partial<DbFacts> = {}): DbFacts => ({
  enabled: true,
  lastIngest: null,
  tickets: [],
  prs: [],
  queue: [],
  holds: [],
  openSubtasks: new Map(),
  partial: new Set(),
  rows: [],
  orderLog: [],
  signed: [],
  parked: [],
  gone: [],
  ...x,
});

const line = (id: string, state: "front" | "behind" | "parked", rank: number, tickets: string): DbRow => ({
  id,
  type: "line",
  state,
  owner: "lead",
  changed: "2026-01-15T11:00:00Z",
  body: { rank, what: id, tickets },
});

const world = (issues: Issue[], x: Partial<Facts> = {}): Facts => ({
  jira: {
    issues: new Map(issues.map((i) => [`${i.p}-${i.k}`, i])),
    current: "v0.9.1",
    versions: [
      { n: "v0.9.0", rel: true, date: "" },
      { n: "v0.9.1", rel: false, date: "" },
      { n: "v0.9.2", rel: false, date: "" },
      { n: "v0.9.3", rel: false, date: "" },
    ],
  },
  db: db(),
  git: new Map(),
  t3: [],
  workers: {},
  promises: null,
  owed: [],
  questions: [],
  specsRead: true,
  github: null,
  sources: SOURCES,
  slug: "Example/Repo",
  ...x,
});

test("flags dropped, no-version, later-version, other-version, and not-in-any-line blockers while leaving normal in-line and done blockers unflagged", () => {
  const issues = [
    issue(1, { title: "Main blocked task", blockedBy: ["PROJ-2", "PROJ-3", "PROJ-4", "PROJ-5", "PROJ-6", "PROJ-7", "PROJ-8", "PROJ-9", "PROJ-10"] }),
    issue(11, { title: "Second blocked task", blockedBy: ["PROJ-5", "PROJ-6"] }),
    issue(2, { title: "Dropped same-version blocker", sn: "Won't Do", cat: "Done", res: "Won't Do" }),
    issue(3, { title: "Unversioned blocker", fv: [] }),
    issue(4, { title: "Later-version blocker", fv: ["v0.9.2"] }),
    issue(5, { title: "In-version blocker outside lines", fv: ["v0.9.1"] }),
    issue(6, { title: "In-version blocker only parked", fv: ["v0.9.1"] }),
    issue(7, { title: "Normal front-line blocker", fv: ["v0.9.1"] }),
    issue(8, { title: "Normal behind-line blocker", fv: ["v0.9.1"] }),
    issue(9, { title: "Done blocker", sn: "Done", cat: "Done", res: "Done" }),
    issue(10, { title: "Earlier-version open blocker", fv: ["v0.9.0"] }),
  ];
  const rows = [
    line("f1", "front", 1, "PROJ-1,PROJ-7"),
    line("b1", "behind", 1, "PROJ-8,PROJ-11"),
    line("p1", "parked", 1, "PROJ-6"),
  ];
  const m = buildStatus(world(issues, { db: db({ rows }) }), null, NOW).model;
  expect(m.offTrackBlockers).toEqual([
    { key: "PROJ-2", title: "Dropped same-version blocker", reason: "dropped", version: "v0.9.1", jira: "Won't Do", blocks: ["PROJ-1"] },
    { key: "PROJ-3", title: "Unversioned blocker", reason: "no-version", version: null, jira: "To Do", blocks: ["PROJ-1"] },
    { key: "PROJ-4", title: "Later-version blocker", reason: "later-version", version: "v0.9.2", jira: "To Do", blocks: ["PROJ-1"] },
    { key: "PROJ-10", title: "Earlier-version open blocker", reason: "other-version", version: "v0.9.0", jira: "To Do", blocks: ["PROJ-1"] },
    { key: "PROJ-5", title: "In-version blocker outside lines", reason: "no-line", version: "v0.9.1", jira: "To Do", blocks: ["PROJ-1", "PROJ-11"] },
    { key: "PROJ-6", title: "In-version blocker only parked", reason: "no-line", version: "v0.9.1", jira: "To Do", blocks: ["PROJ-1", "PROJ-11"] },
  ]);
});

test("flags dropped blockers from another version or no version as dropped", () => {
  const issues = [
    issue(1, { blockedBy: ["PROJ-2", "PROJ-3"] }),
    issue(2, { title: "Dropped no-version", fv: [], sn: "Closed", cat: "Done", res: "Won't Do" }),
    issue(3, { title: "Dropped later-version", fv: ["v0.9.3"], sn: "Done", cat: "Done", res: "Duplicate" }),
  ];
  const m = buildStatus(world(issues), null, NOW).model;
  expect(m.offTrackBlockers).toEqual([
    { key: "PROJ-2", title: "Dropped no-version", reason: "dropped", version: null, jira: "Closed", blocks: ["PROJ-1"] },
    { key: "PROJ-3", title: "Dropped later-version", reason: "dropped", version: "v0.9.3", jira: "Done", blocks: ["PROJ-1"] },
  ]);
});

test("does not flag in-version blockers as no-line when no order lines are loaded, and omits field when clean", () => {
  const issues = [
    issue(1, { blockedBy: ["PROJ-2"] }),
    issue(2, { title: "Open in-version blocker" }),
  ];
  const m = buildStatus(world(issues), null, NOW).model;
  expect(m.offTrackBlockers).toBeUndefined();
});

test("also inspects current-version work row after-key dependencies", () => {
  const issues = [
    issue(1, { title: "Open work ticket" }),
    issue(2, { title: "Unversioned wake blocker", fv: [] }),
  ];
  const rows: DbRow[] = [
    line("f1", "front", 1, "PROJ-1"),
    {
      id: "w1",
      type: "work",
      state: "waiting",
      owner: "builder-1",
      changed: "2026-01-15T11:00:00Z",
      body: { src: "ledger:L1", text: "Wait on unversioned", where: "PROJ-1", wakes: "main:PROJ-2" },
    },
  ];
  const m = buildStatus(world(issues, { db: db({ rows }) }), null, NOW).model;
  expect(m.offTrackBlockers).toEqual([
    { key: "PROJ-2", title: "Unversioned wake blocker", reason: "no-version", version: null, jira: "To Do", blocks: ["PROJ-1"] },
  ]);
});

test("deduplicates repeated blockers, skips self-links, and handles viewing the no-version bucket", () => {
  const issues = [
    issue(1, { fv: [], blockedBy: ["PROJ-1", "PROJ-2", "PROJ-2", "PROJ-3"] }),
    issue(2, { title: "Unversioned peer", fv: [] }),
    issue(3, { title: "Versioned peer", fv: ["v0.9.1"] }),
  ];
  const m = buildStatus(world(issues), "none", NOW).model;
  expect(m.offTrackBlockers).toEqual([
    { key: "PROJ-2", title: "Unversioned peer", reason: "no-version", version: null, jira: "To Do", blocks: ["PROJ-1"] },
    { key: "PROJ-3", title: "Versioned peer", reason: "other-version", version: "v0.9.1", jira: "To Do", blocks: ["PROJ-1"] },
  ]);
});

const kebab = (k: string) => `data-${k.replace(/[A-Z]/g, (c) => `-${c.toLowerCase()}`)}`;
class El {
  attrs = new Map<string, string>();
  children: (El | string)[] = [];
  style = { setProperty() {} };
  onclick?: (e?: unknown) => void;
  constructor(public tag: string) {}
  get className() { return this.attrs.get("class") ?? ""; }
  set className(v: string) { this.attrs.set("class", v); }
  get classList() { return { add: (c: string) => { this.className += ` ${c}`; }, toggle() {} }; }
  dataset = new Proxy({}, {
    get: (_, k: string) => this.attrs.get(kebab(k)),
    set: (_, k: string, v) => { this.attrs.set(kebab(k), String(v)); return true; },
  }) as Record<string, string>;
  setAttribute(k: string, v: unknown) { this.attrs.set(k, String(v)); }
  getAttribute(k: string) { return this.attrs.get(k) ?? null; }
  addEventListener() {}
  append(...kids: (El | string)[]) { this.children.push(...kids); }
  get textContent(): string { return this.children.map((c) => (typeof c === "string" ? c : c.textContent)).join(""); }
  set textContent(text: string) { this.children = [String(text)]; }
  all(): El[] { return this.children.flatMap((c) => (typeof c === "string" ? [] : [c, ...c.all()])); }
  querySelectorAll(selector: string) {
    const tests = selector.split(",").map((s) => s.trim()).map((s) => {
      const attr = /^\[([\w-]+)="([^"]+)"\]$/.exec(s);
      return attr ? (e: El) => e.attrs.get(attr[1]) === attr[2] : s[0] === "." ? (e: El) => e.className.split(" ").includes(s.slice(1)) : (e: El) => e.tag === s;
    });
    return this.all().filter((e) => tests.some((t) => t(e)));
  }
  querySelector(selector: string) { return this.querySelectorAll(selector)[0] ?? null; }
}

const g = globalThis as any;
const prev = { document: g.document, raf: g.requestAnimationFrame };
beforeAll(() => {
  g.document = { createElement: (tag: string) => new El(tag), createElementNS: (_: string, tag: string) => new El(tag) };
  g.requestAnimationFrame = () => 0;
});
afterAll(() => {
  g.document = prev.document;
  g.requestAnimationFrame = prev.raf;
});

const uiModel = (over: object = {}) => ({
  ...structuredClone(fixture.model),
  jiraBase: "https://jira.example.test",
  closed: fixture.closed.tickets,
  chain: null,
  ...over,
}) as any;

test("Waves renders off-track blockers callout with all 4 reasons, Board/Jira links, holds-up targets, and DAG card marks", () => {
  const m = uiModel({
    offTrackBlockers: [
      { key: "PROJ-50", title: "Dropped dependency", reason: "dropped", version: "v0.9.1", jira: "Won't Do", blocks: ["PROJ-5"] },
      { key: "PROJ-51", title: "Unversioned dependency", reason: "no-version", version: null, jira: "To Do", blocks: ["PROJ-8"] },
      { key: "PROJ-101", title: "Future release gate", reason: "later-version", version: "v0.9.2", jira: "To Do", blocks: ["PROJ-3"] },
      { key: "PROJ-12", title: "Unlined foundation", reason: "no-line", version: "v0.9.1", jira: "In Progress", blocks: ["PROJ-8"] },
    ],
  });
  const patches: object[] = [];
  const root: El = waves(m, {}, (p: object) => patches.push(p)) as any;
  const panel = root.querySelector(".w21-offtrack");
  expect(panel).not.toBeNull();
  expect(panel!.dataset.hasDropped).toBe("1");

  const rows = panel!.querySelectorAll(".w21-ot-row");
  expect(rows).toHaveLength(4);
  expect(rows.map((r) => [r.dataset.blocker, r.dataset.reason, r.querySelector(".w21-ot-badge")!.textContent])).toEqual([
    ["PROJ-50", "dropped", "dropped"],
    ["PROJ-51", "no-version", "no version"],
    ["PROJ-101", "later-version", "later version (v0.9.2)"],
    ["PROJ-12", "no-line", "not in any line"],
  ]);

  const firstBoard = rows[0].querySelector(".w21-ot-board")!;
  expect(firstBoard.getAttribute("href")).toBe("#/status?t=PROJ-50");
  firstBoard.onclick?.();
  expect(patches).toEqual([{ t: "PROJ-50" }]);

  const firstJira = rows[0].querySelector(".w21-ot-jira")!;
  expect(firstJira.getAttribute("href")).toBe("https://jira.example.test/browse/PROJ-50");

  const held = rows[0].querySelector(".w21-ot-held")!;
  expect(held.textContent).toBe("PROJ-5");
  held.onclick?.();
  expect(patches).toEqual([{ t: "PROJ-50" }, { t: "PROJ-5" }]);

  const unlinedCard = root.querySelector('[data-ticket="PROJ-12"]')!;
  expect(unlinedCard.dataset.offtrackReason).toBe("no-line");
  expect(unlinedCard.textContent).toContain("not in any line");
});

test("Waves omits the off-track callout when there are no off-track blockers and escapes markup safely", () => {
  const clean: El = waves(uiModel(), {}, () => {}) as any;
  expect(clean.querySelector(".w21-offtrack")).toBeNull();

  const evil = "<img src=x onerror=alert(1)>";
  const dirty: El = waves(uiModel({
    offTrackBlockers: [
      { key: "PROJ-60", title: evil, reason: "later-version", version: evil, jira: evil, blocks: ["PROJ-5"] },
    ],
  }), {}, () => {}) as any;
  expect(dirty.querySelector(".w21-offtrack")!.textContent).toContain(evil);
  expect(dirty.querySelectorAll("img")).toEqual([]);
  expect(dirty.all().filter((e) => e.attrs.has("onerror"))).toEqual([]);
});

test("Waves off-track callout respects active search filters and paginates beyond 15 blockers", () => {
  const many = Array.from({ length: 18 }, (_, i) => ({
    key: `PROJ-${300 + i}`,
    title: `Blocker ${i}`,
    reason: "no-line",
    version: "v0.9.1",
    jira: "To Do",
    blocks: ["PROJ-5"],
  }));
  const patches: object[] = [];
  const full: El = waves(uiModel({ offTrackBlockers: many }), {}, (p: object) => patches.push(p)) as any;
  expect(full.querySelector(".w21-offtrack")!.querySelectorAll(".w21-ot-row")).toHaveLength(15);
  const moreBtn = full.querySelector(".w21-offtrack")!.querySelector(".w21-more")!;
  expect(moreBtn.textContent).toBe("Show more · 3 left");
  moreBtn.onclick?.();
  expect(patches).toEqual([{ woff: 55 }]);

  const expanded: El = waves(uiModel({ offTrackBlockers: many }), patches[0], () => {}) as any;
  expect(expanded.querySelector(".w21-offtrack")!.querySelectorAll(".w21-ot-row")).toHaveLength(18);

  const bySelf: El = waves(uiModel({ offTrackBlockers: many }), { q: "Blocker 17" }, () => {}) as any;
  expect(bySelf.querySelector(".w21-offtrack")!.querySelectorAll(".w21-ot-row").map((r) => r.dataset.blocker)).toEqual(["PROJ-317"]);
});
