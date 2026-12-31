// Promise: every row of the list stands on exactly one entry of Live and Waves, and no two cards of the chart share a place.
// Tests: scripts/config-ui/public/status-items.js
import { test, expect } from "bun:test";
import { inView, kindOf, says, weigh, whose, withItems } from "../public/status-items.js";
import { foldFans, layers, places } from "../public/status-waves.js";

const row = (ref: string, more: object = {}) => ({ ref, key: null, text: `Do ${ref}`, state: "waiting", tags: [], named: [], prs: [], after: [], wakes: "", waits: "", next: "", who: "ann", place: 0, rank: 0, ...more });
const ticket = (key: string, more: object = {}) => ({ key, title: `Ticket ${key}`, step: "todo/ready", blockedBy: [], prs: [], ...more });
const modelOf = (rows: any[], tickets: any[] = [], outside: object = {}) => {
  const of = (state: string) => rows.filter((r) => r.state === state);
  return { tickets, outside, prBase: "https://github.com/o/n", work: { dropped: of("dropped"), unstarted: of("unstarted"), running: of("running"), waiting: of("waiting"), prState: {} } };
};
const entry = (m: any, key: string) => withItems(m).tickets.find((t: any) => t.key === key);

test("a row joins the ticket it names, another row is an entry of its own, and the sum is rows plus tickets on no row", () => {
  const m = modelOf([row("L1", { key: "PROJ-1" }), row("L2", { key: "PROJ-1" }), row("L3")], [ticket("PROJ-1"), ticket("PROJ-2")]), { tickets } = withItems(m) as any;
  expect(tickets.map((t: any) => [t.key, t.rows?.length ?? 0]).sort()).toEqual([["L3", 1], ["PROJ-1", 2], ["PROJ-2", 0]]);
  expect(weigh(tickets)).toBe(4);
  expect(withItems(m)).toBe(withItems(m));
});

test("a model without a list stays as it is", () => {
  const m = { tickets: [ticket("PROJ-1")], outside: {} };
  expect(withItems(m) as any).toBe(m);
});

test("the step of a row without a ticket follows its pull request, its state and what it waits for", () => {
  const m = modelOf([row("L1", { prs: [5] }), row("L2", { state: "running" }), row("L3", { tags: ["waits for a judge"] }), row("L4", { state: "unstarted" }), row("L5", { state: "unstarted", after: [{ ref: "L4" }] })]);
  expect(["L1", "L2", "L3", "L4", "L5"].map((k) => entry(m, k).step)).toEqual(["review/open", "agent/building", "todo/waits", "todo/ready", "todo/waits"]);
  expect(entry(m, "L5").blockedBy).toEqual(["L4"]);
});

test("an awaited ticket that nobody has on the list becomes a card outside it", () => {
  const { outside } = withItems(modelOf([row("L1", { after: [{ key: "PROJ-77" }] })])) as any;
  expect(outside["PROJ-77"]).toMatchObject({ title: "PROJ-77", unlisted: true, done: false });
});

test("a place or a person leaves the rows that fit, and no ticket on no row", () => {
  const m = withItems(modelOf([row("L1", { place: 2 }), row("L2", { place: 3, who: "" })], [ticket("PROJ-2")])) as any, keys = (ui: object) => inView(m, ui).map((t: any) => t.key);
  expect([keys({}).length, keys({ place: "2" }), keys({ place: "3", who: "ann" }), keys({ who: "none" })]).toEqual([3, ["L1"], [], ["L2"]]);
});

test("a card says what it waits for and whose it is", () => {
  const m = modelOf([row("L1", { key: "PROJ-1", place: 2, tags: ["waits for a person: Ann"] }), row("L2", { key: "PROJ-1", who: "" })], [ticket("PROJ-1")]), t = entry(m, "PROJ-1");
  expect([says(t, "Ready to start"), whose(t)]).toEqual(["Waits for a person: Ann", "2 rows · Place 2, No place · ann, Nobody has it"]);
  expect([says(ticket("PROJ-2"), "Ready to start"), whose(ticket("PROJ-2"))]).toEqual(["Ready to start", ""]);
});

test("what is tied to nothing is grouped by what it waits for", () => {
  const of = (tag: string) => kindOf(ticket("X", { step: "todo/waits", rows: [row("L1", { tags: [tag] })] }));
  expect(["waits for a person: Ann", "waits for a test run", "waits for a judge", "waits until 1 May", "waits for a date", "ends when: done"].map(of)).toEqual(["person", "run", "judge", "date", "date", "other"]);
  expect([kindOf(ticket("X")), kindOf(ticket("X", { step: "review/open" })), kindOf(ticket("X", { step: "todo/backlog" }))]).toEqual(["free", "flight", "later"]);
});

const chain = (links: Record<string, string[]>) => Object.entries(links).map(([key, blockedBy]) => ({ key, blockedBy, step: "todo/waits" }));
const names = (n: number) => Array.from({ length: n }, (_, i) => `W${i}`);
const draw = (links: Record<string, string[]>, open: string[] = []) => {
  const { layer, loops, edges } = layers(chain(links), {}) as any, nodes = new Set<string>(edges.flat()), under = foldFans(nodes, edges, layer, loops, open), folds = new Map(), holds = new Map();
  for (const [a] of edges) holds.set(a, (holds.get(a) ?? 0) + 1);
  for (const a of under.values()) folds.set(a, (folds.get(a) ?? 0) + 1);
  const shown = [...nodes].filter((k) => !under.has(k));
  return { under, shown, folds, ...places([shown], edges.filter(([a, b]: string[]) => !under.has(a) && !under.has(b)), layer, folds, holds) };
};

test("a blocker with many waiting keeps three and folds the rest, a short row of them stays whole, and an opened one shows all", () => {
  const fan = (n: number) => ({ A: [], ...Object.fromEntries(names(n).map((k) => [k, ["A"]])) });
  expect([4, 5, 54].map((n) => draw(fan(n)).under.size)).toEqual([0, 2, 51]);
  expect(draw(fan(54), ["A"]).under.size).toBe(0);
});

test("a folded card takes what waits only for it, and one that another drawn card leads to stays", () => {
  const { under } = draw({ A: [], B: [], ...Object.fromEntries(names(6).map((k) => [k, ["A"]])), W0a: ["W0"], W1a: ["W1"], W2a: ["W2"], X: ["W5"], W4: ["A", "B"] });
  expect(Object.fromEntries(under)).toEqual({ W3: "A", W5: "A", X: "A" });
});

test("a work row adding a running PR to an existing ticket advances its step into CI", () => {
  const m = {
    version: { name: "v0.9.1", released: false },
    tickets: [ticket("PROJ-1", { step: "todo/ready" })],
    outside: {},
    prBase: "https://github.com/o/n",
    openPullRequests: [{ repo: "o/n", number: 42, draft: false, step: "checks/running", ci: "running", ticket: null, scope: "unlinked", pullStep: "Checks running" }],
    work: {
      dropped: [], unstarted: [],
      running: [row("L1", { key: "PROJ-1", version: "v0.9.1", prs: [42] })],
      waiting: [], prState: {}, offRows: [],
    },
  };
  const full = withItems(m) as any;
  expect(full.tickets.find((t: any) => t.key === "PROJ-1")).toMatchObject({ step: "checks/running" });
});

test("a current-version row keeps its dependency on an open PR owned by an other-version row", () => {
  const m = {
    version: { name: "v0.9.1", released: false },
    tickets: [ticket("PROJ-1")],
    outside: {},
    prBase: "https://github.com/o/n",
    work: {
      dropped: [], unstarted: [], running: [row("L2", { version: "v0.9.2", prs: [55] })],
      waiting: [row("L1", { key: "PROJ-1", version: "v0.9.1", after: [{ pr: 55 }] })],
      prState: {}, offRows: [],
    },
  };
  const full = withItems(m) as any;
  expect(full.tickets.find((t: any) => t.key === "PROJ-1").blockedBy).toContain("#55");
  expect(full.outside["#55"]).toMatchObject({ title: "Pull request #55", unlisted: true, done: false });
});

test("no two cards share a place, each stands in the column of its wave, and the one that holds back the most is on top beside its first waiter", () => {
  const links = { S: [], T: ["S"], A: [], ...Object.fromEntries(names(9).map((k) => [k, ["A"]])), D: ["W0", "T"], L: ["M"], M: ["L", "D"] };
  const { pos, shown, folds, height } = draw(links), at = [...pos.values()].map((p: any) => `${p.x},${p.y}`), y = (k: string) => (pos.get(k) as any).y;
  expect(pos.size).toBe(shown.length + folds.size);
  expect(new Set(at).size).toBe(at.length);
  expect([y("A") < y("S"), y("A") === y("W0"), y("W0") === y("D")]).toEqual([true, true, true]);
  expect(height).toBeGreaterThan(Math.max(...[...pos.values()].map((p: any) => p.y)) + 86);
});
