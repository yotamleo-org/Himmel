// Promise: Now shows by phase what is stuck and what is under way, each open pull request in exactly one group, and says what it could not read.
import { afterAll, beforeAll, expect, test } from "bun:test";
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { nowView } from "../public/status-now.js";
import { phaseGroups } from "../public/status-phases.js";
import { readHandedIn } from "../status-reader";
import fixture from "./fixtures/status-model.json";

const kebab = (k: string) => `data-${k.replace(/[A-Z]/g, (c) => `-${c.toLowerCase()}`)}`;
class El {
  attrs = new Map<string, string>();
  children: (El | string)[] = [];
  value = ""; type = ""; href = ""; className = "";
  onclick?: () => void;
  style = { setProperty: () => {} };
  constructor(public tag: string) {}
  dataset = new Proxy({}, {
    get: (_, k: string) => this.attrs.get(kebab(k)),
    set: (_, k: string, v) => { this.attrs.set(kebab(k), String(v)); return true; },
  }) as Record<string, string>;
  setAttribute(k: string, v: unknown) { this.attrs.set(k, String(v)); }
  append(...kids: (El | string)[]) { this.children.push(...kids.filter((k) => k !== "")); }
  set innerHTML(_: string) { throw new Error("markup was set as HTML"); }
  get textContent(): string { return this.children.map((c) => (typeof c === "string" ? c : c.textContent)).join(""); }
  set textContent(text: string) { this.children = [String(text)]; }
  all(): El[] { return this.children.flatMap((c) => (typeof c === "string" ? [] : [c, ...c.all()])); }
  tags(tag: string) { return this.all().filter((e) => e.tag === tag); }
  marked(k: string, v?: string) { return this.all().filter((e) => e.attrs.has(kebab(k)) && (v === undefined || e.attrs.get(kebab(k)) === v)); }
}

const g = globalThis as any, before = g.document;
beforeAll(() => { g.document = { createElement: (tag: string) => new El(tag) }; });
afterAll(() => { g.document = before; });

const NOW = Date.parse("2026-01-15T12:00:00.000Z");
const ago = (h: number) => new Date(NOW - h * 3_600_000).toISOString();
const OK = { state: "ok", at: ago(0.1), stale: false };
const pr = (number: number, over: object = {}) => ({
  repo: "example/repo", number, draft: false, step: "checks/running", ci: "running", ticket: null, scope: "unlinked", title: `feat(calendar): [PROJ-${number}] change ${number}`, opened: ago(30), ...over,
});
const piece = (id: string, over: object = {}) => ({
  id, text: `Piece ${id}`, state: "running", who: "builder-1", next: "", waits: "", wakes: "", place: 0, rank: 0, busy: false, prs: [], ref: id, named: [], after: [], tags: [], key: null, version: null, since: ago(1), ...over,
});
const makeModel = (over: object = {}, work: object = {}) => ({
  ...structuredClone(fixture.model), version: null, tickets: [], otherLive: [], loosePrs: [], openPullRequests: [], order: null, top: null,
  sources: { ...fixture.model.sources, github: OK, db: OK, git: OK }, prBase: "https://example.com/example/repo",
  work: { total: 0, offRows: [], lists: { ledger: ago(0.1) }, lost: 0, unstarted: [], dropped: [], running: [], waiting: [], faster: [], merged: [], ...work }, ...over,
}) as any;
const draw = (m: any, ui: object = {}, went: object[] = []) => nowView(m, { all: "", ...ui }, (p: object) => went.push(p), NOW) as unknown as El;
const rowsOf = (el: El, id: string) => el.marked("phase", id)[0]?.tags("li").map((li) => li.textContent) ?? [];

const PRS = [
  pr(1, { ci: "red", step: "checks/failing", since: ago(3) }),
  pr(2, { ci: "green", step: "review/conflict" }),
  pr(3, { ci: "green", step: "checks/parked", pullStep: "On hold", hold: { reason: "Goes in after the release", who: "the chief", since: ago(5) }, since: ago(5) }),
  pr(4, { ci: "red", step: "checks/failing", awaitingApproval: true, since: ago(6) }),
  pr(5, { draft: true, step: "review/open" }),
  pr(6, { since: ago(0.5) }),
  pr(7, { ci: "none", step: "review/open" }),
  pr(8, { ci: "green", step: "go/green", since: ago(2) }),
  pr(9, { ci: "green", step: "go/green", since: ago(4) }),
  pr(10, { ci: "green", step: "go/green", since: ago(1), handedIn: true }),
  pr(11, { step: "done/merged", pullStep: "Merged" }),
];

test("every open pull request stands in exactly one group, and the number of a group is the number of its rows", () => {
  const el = draw(makeModel({ openPullRequests: PRS, handIn: true }));
  const where = Object.fromEntries(el.marked("phase").map((b) => [b.dataset.phase, b.tags("li").map((li) => Number(li.dataset.row.split("#")[1]))]));
  expect(where).toEqual({ red: [1], clash: [2], hold: [3], approval: [4], build: [5], checks: [7, 6], green: [9, 8], queue: [10] });
  for (const b of el.marked("phase")) expect(b.tags("b")[0].textContent).toBe(String(b.tags("li").length));
  expect(el.tags("h2").map((h) => h.textContent).filter((t) => /^(Stuck|Under)/.test(t))).toEqual(["Stuck 4", "Under way 6"]);
});

test("a green pull request that is not handed in says how long it is green, and its title is in plain words", () => {
  const el = draw(makeModel({ openPullRequests: PRS, handIn: true }));
  expect(el.marked("phase", "green")[0].tags("h3")[0].textContent).toBe("Green, not handed in");
  expect(rowsOf(el, "green")).toEqual(["Change 9green for 4 hours · PR #9", "Change 8green for 2 hours · PR #8"]);
  expect(rowsOf(el, "hold")).toEqual(["Change 3Goes in after the releaseheld for 5 hours · PR #3"]);
  expect(rowsOf(el, "clash")).toEqual(["Change 2open for 30 hours · PR #2"]);
  expect(rowsOf(el, "checks")[0]).toBe("Change 7no checks yet · open for 30 hours · PR #7");
});

test("where nothing is handed in nothing speaks of handing in, and empty groups are left out", () => {
  const el = draw(makeModel({ openPullRequests: [pr(8, { ci: "green", step: "go/green", since: ago(2) })] }));
  expect(el.marked("phase").map((b) => b.tags("h3")[0].textContent)).toEqual(["All checks passed"]);
  expect(el.textContent).not.toMatch(/hand(ed)? in|merge service/i);
  expect(el.marked("side", "stuck")[0].textContent).toBe("Stuck 0Nothing is stuck.");
});

test("a piece of work stands beside its pull request only when the pull request does not say it already", () => {
  const work = {
    running: [piece("r1", { prs: [6] }), piece("r2"), piece("r3", { why: "silent", since: ago(9) })],
    waiting: [piece("w1", { state: "waiting", waits: "the palette" }), piece("w2", { state: "waiting", waits: "a hold", prs: [3] })],
    dropped: [piece("d1", { state: "open", who: "", why: "nobody" })],
  };
  const el = draw(makeModel({ openPullRequests: PRS, handIn: true }, work));
  expect(rowsOf(el, "build")).toEqual(["Piece r3nothing heard for 9 hours", "Piece r2", "Change 5draft · open for 30 hours · PR #5"]);
  expect(rowsOf(el, "waits")).toEqual(["Piece w1Waits for the palette"]);
  expect(rowsOf(el, "nobody")).toEqual(["Piece d1"]);
});

test("a piece that waits or has nobody gives its word to the row of its pull request and has no row of its own", () => {
  const work = {
    waiting: [piece("w1", { state: "waiting", waits: "the palette", prs: [8] }), piece("w2", { state: "waiting", waits: "a name", prs: [6] })],
    dropped: [piece("d1", { state: "open", who: "", why: "nobody", prs: [10] }), piece("d2", { state: "open", who: "", why: "nobody", prs: [5] })],
  };
  const el = draw(makeModel({ openPullRequests: PRS, handIn: true }, work));
  expect([rowsOf(el, "waits"), rowsOf(el, "nobody")]).toEqual([[], []]);
  expect(rowsOf(el, "green")[1]).toBe("Change 8Waits for the palettegreen for 2 hours · PR #8");
  expect(rowsOf(el, "checks")[1]).toBe("Change 6Waits for a namerunning for 30 minutes · PR #6");
  expect(rowsOf(el, "queue")).toEqual(["Change 10Nobody has itwaiting for 60 minutes · PR #10"]);
  expect(rowsOf(el, "build")).toEqual(["Change 5Nobody has itdraft · open for 30 hours · PR #5"]);
});

test("a hold on the ticket stops its pull request whatever the checks say, and a red one names the hold", () => {
  const hold = { reason: "Needs a decision", who: "the chief" };
  const el = draw(makeModel({ handIn: true, openPullRequests: [
    pr(1, { ci: "green", step: "go/green", since: ago(2), hold }),
    pr(2, { since: ago(1), hold: { ...hold, since: ago(4) } }),
    pr(3, { ci: "green", step: "go/green", handedIn: true, hold: { ...hold, who: "you" } }),
    pr(4, { ci: "red", step: "checks/failing", since: ago(3), hold }),
    pr(5, { draft: true, step: "review/open", hold }),
  ] }));
  expect(el.marked("phase").map((b) => b.dataset.phase)).toEqual(["red", "hold", "approval"]);
  expect(rowsOf(el, "hold")).toEqual(["Change 1Needs a decisionopen for 30 hours · PR #1", "Change 5Needs a decisiondraft · open for 30 hours · PR #5", "Change 2Needs a decisionheld for 4 hours · PR #2"]);
  expect(rowsOf(el, "approval")).toEqual(["Change 3Needs a decisionopen for 30 hours · PR #3"]);
  expect(rowsOf(el, "red")).toEqual(["Change 4On hold: Needs a decisionred for 3 hours · PR #4"]);
});

test("a pull request whose checks cannot be read does not say that they run", () => {
  expect(rowsOf(draw(makeModel({ openPullRequests: [pr(1, { ci: "unknown", step: "checks/unknown", since: ago(1) })] })), "checks")).toEqual(["Change 1checks not known · open for 30 hours · PR #1"]);
});

test("a long group opens with one press and keeps the phase view", () => {
  const many = Array.from({ length: 7 }, (_, i) => pr(20 + i, { ci: "red", step: "checks/failing", since: ago(i + 1) })), went: object[] = [];
  const el = draw(makeModel({ openPullRequests: many }), {}, went), more = el.marked("phase", "red")[0].tags("button")[0];
  expect([rowsOf(el, "red").length, more.textContent]).toEqual([4, "Show all 7"]);
  more.onclick!();
  expect(went).toEqual([{ all: "ph-red" }]);
  expect(rowsOf(draw(makeModel({ openPullRequests: many }), { all: "ph-red" }), "red")).toHaveLength(7);
});

test("the switch changes between both views, and a filter or a number of the drawing opens the list", () => {
  const went: object[] = [], el = draw(makeModel({}, { running: [piece("r1")] }), {}, went), press = (name: string) => el.tags("button").find((b) => b.textContent === name)!.onclick!();
  expect([el.marked("phase").length, el.marked("block", "now-list").length, el.marked("now", "holds").length]).toEqual([1, 0, 0]);
  press("In order");
  press("By phase");
  el.marked("bucket", "runs")[0].onclick!();
  expect(went).toEqual([{ nb: "order", nf: "", np: "", nq: "", all: "" }, { nb: "", nf: "", np: "", nq: "", all: "" }, { nb: "order", nf: "runs", np: "", nq: "", all: "now-list" }]);
  for (const ui of [{ nb: "order" }, { nf: "runs" }, { nq: "x" }, { all: "now-list" }]) expect([draw(makeModel(), ui).marked("phase").length, draw(makeModel(), ui).marked("block", "now-list").length]).toEqual([0, 1]);
});

test("pull requests that cannot be read are said, never shown as a quiet day", () => {
  const unread = draw(makeModel({ openPullRequests: null, sources: { ...fixture.model.sources, github: { state: "error", stale: false }, db: OK, git: OK } }));
  expect(unread.textContent).toContain("The pull requests cannot be read here, so only pieces of work stand below.");
  expect(unread.marked("side").map((s) => s.textContent)).toEqual(["Stuck –Not known, because the pull requests cannot be read.", "Under way –Not known, because the pull requests cannot be read."]);
  const old = draw(makeModel({ openPullRequests: PRS, sources: { ...fixture.model.sources, github: { state: "error", stale: false }, db: { state: "error", stale: false }, git: OK } }));
  expect(old.textContent).toContain("the pull requests are as they were before.");
  expect(old.textContent).toContain("so a hold may be missing.");
  expect(rowsOf(old, "red")).toHaveLength(1);
});

test("a version that is not being built shows its own pull requests and counts the rest", () => {
  const prs = [pr(1, { scope: "here", ticket: "PROJ-1" }), pr(2), pr(3, { scope: "elsewhere" })];
  expect(phaseGroups(makeModel({ openPullRequests: prs }), [], [], false)).toMatchObject({ elsewhere: 2, going: [{ id: "checks", rows: [{ key: "PROJ-1" }] }] });
  expect(phaseGroups(makeModel({ openPullRequests: prs }), [], [], true)).toMatchObject({ elsewhere: 0, going: [{ id: "checks", rows: [{}, {}, {}] }] });
});

test("text from outside stays text", () => {
  const bad = "<img src=x onerror=alert(1)>", el = draw(makeModel({ openPullRequests: [pr(1, { title: bad })] }, { dropped: [piece("d", { text: bad, who: "", state: "open" })] }));
  expect(el.textContent).toContain(bad);
  expect(el.tags("img")).toEqual([]);
});

test("the folder of the merge service gives the version of each handed-in pull request and nothing else", () => {
  const dir = mkdtempSync(join(tmpdir(), "status-phases-")), box = join(dir, "merge-green");
  try {
    expect(readHandedIn({ TICK_STATE_DIR: dir })).toBeNull();
    mkdirSync(join(box, "done"), { recursive: true });
    mkdirSync(join(box, "13"));
    for (const [name, text] of [["12", "abc123\nmore\n"], ["14.new", "x"], ["held", "x"], [".15", "x"]]) writeFileSync(join(box, name), text);
    expect([...readHandedIn({ TICK_STATE_DIR: dir })!].sort(([a], [b]) => a - b)).toEqual([[12, "abc123"], [13, ""]]);
  } finally { rmSync(dir, { recursive: true, force: true }); }
});
