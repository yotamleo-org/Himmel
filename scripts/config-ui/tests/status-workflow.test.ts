// Promise: the Workflow view shows the short version, the gates, one change to follow and the full chart, all from the one list of steps, with live counts that open what stands behind them.
import { test, expect, beforeAll, afterAll } from "bun:test";
import { ENDS, GATES, STEPS, WRONG } from "../public/status-flow-list.js";
import { INTRO, STATES, workflow } from "../public/status-workflow.js";
import { CLEAR, breakdown } from "../public/status-breakdown.js";
import { prBucket } from "../public/status.js";
import fixture from "./fixtures/status-model.json";

const kebab = (k: string) => `data-${k.replace(/[A-Z]/g, (c) => `-${c.toLowerCase()}`)}`;
class El {
  attrs = new Map<string, string>();
  children: (El | string)[] = [];
  styles: Record<string, string> = {};
  value = "";
  type = "";
  href = "";
  tabIndex = 0;
  focused = false;
  scrolled = false;
  onclick?: (() => void) | null;
  onchange?: (() => void) | null;
  listeners: Record<string, ((ev: any) => void)[]> = {};
  style = { setProperty: (k: string, v: string) => { this.styles[k] = v; } };
  constructor(public tag: string) {}
  get className() { return this.attrs.get("class") ?? ""; }
  set className(v: string) { this.attrs.set("class", v); }
  get classList() {
    return {
      add: (c: string) => {
        const cur = this.className.split(" ").filter(Boolean);
        if (!cur.includes(c)) this.className = [...cur, c].join(" ");
      },
      contains: (c: string) => this.className.split(" ").filter(Boolean).includes(c),
    };
  }
  dataset = new Proxy({}, {
    get: (_, k: string) => this.attrs.get(kebab(k)),
    set: (_, k: string, v) => { this.attrs.set(kebab(k), String(v)); return true; },
  }) as Record<string, string>;
  setAttribute(k: string, v: unknown) { this.attrs.set(k, String(v)); }
  getAttribute(k: string) { return this.attrs.get(k) ?? null; }
  removeAttribute(k: string) { this.attrs.delete(k); }
  addEventListener(type: string, fn: (ev: any) => void) { (this.listeners[type] ??= []).push(fn); }
  focus() { this.focused = true; }
  scrollIntoView() { this.scrolled = true; }
  click() {
    this.onclick?.();
    for (const fn of this.listeners.click ?? []) fn({});
  }
  append(...kids: (El | string)[]) { this.children.push(...kids.filter((k) => k !== "")); }
  replaceChildren(...kids: (El | string)[]) { this.children = kids.filter((k) => k !== ""); }
  set innerHTML(_: string) { throw new Error("markup was set as HTML"); }
  get textContent(): string { return this.children.map((c) => (typeof c === "string" ? c : c.textContent)).join(" "); }
  set textContent(text: string) { this.children = [String(text)]; }
  all(): El[] { return this.children.flatMap((c) => (typeof c === "string" ? [] : [c, ...c.all()])); }
  byClass(cls: string) { return this.all().filter((e) => e.className.split(" ").includes(cls)); }
  querySelectorAll(selector: string) {
    const parts = selector.split(",").map((s) => s.trim());
    return this.all().filter((e) => parts.some((s) => {
      const m = /^\[([\w-]+)="([^"]+)"\]$/.exec(s);
      if (m) return e.attrs.get(m[1]) === m[2];
      return s[0] === "." ? e.className.split(" ").includes(s.slice(1)) : e.tag === s;
    }));
  }
  querySelector(selector: string) { return this.querySelectorAll(selector)[0] ?? null; }
}

const g = globalThis as any;
const prevDoc = g.document;
const prevRaf = g.requestAnimationFrame;
const prevCs = g.getComputedStyle;
let rafQueue: (() => void)[] = [];
beforeAll(() => {
  g.document = {
    createElement: (tag: string) => new El(tag),
    createElementNS: (_: string, tag: string) => new El(tag),
  };
  g.requestAnimationFrame = (fn: () => void) => { rafQueue.push(fn); return rafQueue.length; };
});
afterAll(() => {
  g.document = prevDoc;
  g.requestAnimationFrame = prevRaf;
  g.getComputedStyle = prevCs;
});

const pr = (number: number, over: object = {}) => ({
  repo: "example/repo", number, draft: false, step: "checks/running", ci: "running", ticket: null, scope: "unlinked", ...over,
});
const makeModel = (over: object = {}) => ({
  ...structuredClone(fixture.model),
  closed: structuredClone(fixture.closed.tickets),
  prBase: "https://github.com/example/repo",
  openPullRequests: [],
  reviewFindings: [],
  mainCi: { running: [], red: [] },
  shipped: null,
  ...over,
});
const ALL = { wm: "all" };
const draw = (over: object = {}, ui: Record<string, any> = ALL, go = (_p: any) => {}): El => workflow(makeModel(over) as any, { ...ALL, ...ui } as any, go as any) as any;
const numberOf = (root: El, id: string) => root.byClass("w21-way-n").find((e) => e.dataset.id === id);
const sayOf = (root: El, id: string) => numberOf(root, id)?.textContent ?? "";
const stepsOf = (root: El) => root.byClass("w21-way-step");
const cardOf = (root: El, id: string) => root.byClass("w21-way-card").find((e) => e.dataset.jump === id)!;
const buttons = (root: El, text: string) => root.all().filter((e) => e.tag === "button" && e.textContent.trim() === text);

test("the short version and the full chart show every step of the list in its order, and nothing of the old way", () => {
  const root = draw(), ids = STEPS.map((s) => s.id);
  expect(root.byClass("w21-way-card").map((e) => e.dataset.jump)).toEqual(ids);
  expect(stepsOf(root).map((e) => e.dataset.step)).toEqual(ids);
  for (const gone of ["Every state", "Who does what", "Who does it", "Where it runs", "Main line"]) expect(root.textContent).not.toContain(gone);
  expect(root.textContent).not.toMatch(/\bsignature|signed|go signed|waiting for go|checklist|review limit|limit reached|desk|verdict|paper|critic|merge queue|auto-merge/i);
  expect(INTRO).toBe("From a ticket to your next update in eight steps, with seven gates on the way.");
});

test("a card of the short version names its way back to the worker and its gates, and a gate that comes twice says again", () => {
  const root = draw({ openPullRequests: [pr(1, { ci: "red", step: "checks/failing" }), pr(2, { step: "review/conflict" }), pr(3, { step: "review/conflict" })] });
  const backs = STEPS.map((s) => [s.id, cardOf(root, s.id).byClass("w21-way-back")[0]?.textContent]).filter(([, t]) => t);
  expect(backs).toEqual([["read", "A finding: back to the worker"], ["upload", "Refused: back to the worker"], ["checks", "1 red, 2 clash: back to the worker"], ["full", "Main is red: back to a worker"]]);
  for (const [id, at] of [["finding", "read"], ["refused", "upload"], ["red", "checks"], ["clash", "checks"], ["redmain", "full"]]) expect([id, WRONG.find((w) => w.id === id)?.at]).toEqual([id, at]);
  const gates = (id: string) => cardOf(root, id).byClass("w21-way-gates")[0]?.textContent;
  expect(gates("build")).toBe("Gates lint and secret scan, proof");
  expect(gates("upload")).toBe("Gate lint and secret scan again");
  expect(gates("checks")).toBe("Gate GitHub checks");
  expect(gates("ready")).toBeUndefined();
});

test("Major steps only keeps every step shut, Everything opens all, and one click turns a single step", () => {
  const shut = draw({}, { wm: "" }), open = draw();
  expect(stepsOf(shut).map((e) => e.byClass("w21-way-facts").length)).toEqual(STEPS.map(() => 0));
  expect(stepsOf(open).map((e) => e.byClass("w21-way-facts").length)).toEqual(STEPS.map(() => 1));
  const patches: any[] = [], root = draw({}, { wm: "" }, (p) => patches.push(p));
  buttons(root, "Checks").find((e) => e.className === "w21-way-tog")!.click();
  expect(patches.at(-1)).toEqual({ wx: "checks" });
  const one = draw({}, { wm: "", ...patches.at(-1) }, (p) => patches.push(p));
  expect(stepsOf(one).filter((e) => e.byClass("w21-way-facts").length).map((e) => e.dataset.step)).toEqual(["checks"]);
  expect(one.byClass("w21-way-tog").filter((e) => e.getAttribute("aria-expanded") === "true").map((e) => e.textContent)).toEqual(["Checks"]);
  buttons(one, "Checks").find((e) => e.className === "w21-way-tog")!.click();
  expect(patches.at(-1)).toEqual({ wx: "" });
  buttons(root, "Everything")[0].click();
  expect(patches.at(-1)).toMatchObject({ wm: "all", wx: "" });
});

test("an open step says who, where, how long and when it goes on, and shows each box and each thing that can go wrong of the list", () => {
  const root = draw({ shipped: { minutes: 25, changes: 12 }, prChecks: { pushes: 40, failed: 10, minutes: 7, within: 12 } });
  for (const s of STEPS) {
    const sec = stepsOf(root).find((e) => e.dataset.step === s.id)!, facts = sec.byClass("w21-way-facts")[0].textContent;
    for (const text of [s.who, s.where, s.out]) expect([s.id, facts.includes(text)]).toEqual([s.id, true]);
    expect(sec.byClass("w21-way-box")).toHaveLength(s.ins.flatMap((r: any) => [...r.n, ...(r.lane ?? [])]).length);
    expect(sec.byClass("w21-way-wrong").map((e) => e.dataset.wrong).sort()).toEqual(WRONG.filter((w) => w.at === s.id).map((w) => w.id).sort());
  }
  const factsOf = (id: string) => stepsOf(root).find((e) => e.dataset.step === id)!.byClass("w21-way-facts")[0].textContent;
  expect(factsOf("merge")).toContain("From the upload to main: half in 25 minutes, over 12 changes in 24 hours");
  expect(factsOf("checks")).toContain("Half are done in 7 minutes, nine of ten in 12");
  expect(factsOf("build")).toContain("(measured on 1 January)");
  for (const w of WRONG) {
    const el = root.byClass("w21-way-wrong").find((e) => e.dataset.wrong === w.id)!;
    expect([w.id, el.textContent.includes(w.d), el.textContent.includes(w.ret), el.textContent.includes("being repaired"), el.dataset.bad === "1"]).toEqual([w.id, true, true, w.fix === 1, w.bad === 1]);
  }
  for (const e of ENDS) expect(root.textContent).toContain(e.d);
});

test("exactly the rows of a gate have thick sides", () => {
  const root = draw(), marked = stepsOf(root).flatMap((s) => s.byClass("w21-way-box").filter((b) => b.dataset.gate === "1").map((b) => b.children[0] as El).map((b) => b.textContent));
  const names = GATES.flatMap((g) => g.rows).map((r) => { const [step, row] = r.split("."); return STEPS.find((s) => s.id === step)!.ins.flatMap((x: any) => x.n).find((n: string[]) => n[0] === row)[1]; });
  expect(marked.sort()).toEqual(names.sort());
});

test("a card and a gate open their step in the chart", () => {
  const patches: any[] = [], root = draw({}, { wm: "" }, (p) => patches.push(p));
  cardOf(root, "upload").click();
  expect(patches.at(-1)).toMatchObject({ wx: "upload" });
  root.byClass("w21-gates")[0].all().find((e) => e.tag === "button" && e.textContent.trim() === "Judge")!.click();
  expect(patches.at(-1)).toMatchObject({ wx: "read" });
});

const followed = { ref: "example/repo#2", model: (over: object = {}) => ({ openPullRequests: [pr(2, { ci: "red", step: "checks/failing", title: "fix(x): [PROJ-11] one time zone" })], ...over }) };
test("a followed change marks where it stands, what it went through and what comes next", () => {
  const events = [
    { at: "2026-01-15T10:00:00.000Z", step: "upload", text: "Uploaded, the pull request is open" },
    { at: "2026-01-15T10:09:00.000Z", step: "checks", text: "A check is red", bad: true, went: "red" },
  ];
  const root = draw(followed.model({ follow: { events } }), { wf: followed.ref });
  const marks = (els: El[]) => els.map((e) => e.dataset.mark);
  expect(marks(stepsOf(root))).toEqual(["past", "past", "past", "past", "stuck", "next", "later", "later"]);
  expect(marks(root.byClass("w21-way-card"))).toEqual(marks(stepsOf(root)));
  expect(cardOf(root, "read").byClass("w21-way-mark")[0].textContent).toBe("not recorded");
  expect(cardOf(root, "upload").byClass("w21-way-mark")[0].textContent).toBe("✓ done");
  expect(root.byClass("w21-way-wrong").filter((e) => e.dataset.went).map((e) => e.dataset.wrong)).toEqual(["red"]);
  const bar = root.byClass("w21-way-follow")[0];
  expect(bar.textContent).toContain("Stuck. A check is red, the worker has to repair it.");
  expect(bar.all().filter((e) => e.tag === "li").map((e) => e.children.at(-1))).toEqual([...events.map((e) => e.text), "A repair, then the checks again."]);
});

test("a change that is held or handed in before its checks are green does not say that they are done", () => {
  const checks = (over: object) => cardOf(draw({ openPullRequests: [pr(2, over)] }, { wf: followed.ref }), "checks").byClass("w21-way-mark")[0].textContent;
  expect([checks({ step: "checks/parked", ci: "red" }), checks({ step: "checks/parked", ci: "none", draft: true }), checks({ step: "go/queue", ci: "running" })]).toEqual(["not recorded", "not recorded", "not recorded"]);
  expect([checks({ step: "checks/parked", ci: "green" }), checks({ step: "go/queue", ci: "green" })]).toEqual(["✓ done", "✓ done"]);
});

test("a change whose way was not read says so, and one that is not known is not followed", () => {
  const bar = (over: object, wf = followed.ref) => draw(followed.model(over), { wf }).byClass("w21-way-follow")[0];
  expect(bar({ follow: null }).textContent).toContain("Reading what it went through…");
  expect(bar({ follow: { events: null } }).textContent).toContain("What it went through could not be read here.");
  expect(bar({}, "example/repo#99").all().filter((e) => e.tag === "li")).toHaveLength(0);
  const patches: any[] = [], root = draw(followed.model(), {}, (p) => patches.push(p)), select = root.byClass("w21-way-follow")[0].all().find((e) => e.tag === "select")!;
  select.value = followed.ref;
  (select as any).onchange();
  expect(patches.at(-1)).toEqual({ wf: followed.ref });
  expect(root.all().filter((e) => e.dataset.mark)).toEqual([]);
});

test("one can follow the five newest changes on main, and they stand at the full test", () => {
  const merged = [1, 2, 3, 4, 5, 6, 7].map((number) => ({ number, title: `t ${number}` }));
  const root = draw({ work: { merged } }, { wf: "example/repo#7" });
  expect(root.byClass("w21-way-follow")[0].all().filter((e) => e.tag === "option").map((e) => e.value)).toEqual(["", ...[7, 6, 5, 4, 3].map((n) => `example/repo#${n}`)]);
  expect(stepsOf(root).find((e) => e.dataset.mark === "here")!.dataset.step).toBe("full");
});

test("the numbers count a finding, the full test, a red main, what is handed in and Ready without design tickets", () => {
  const openPullRequests = [
    pr(1, { ci: "running", step: "checks/running", ticket: "PROJ-10", scope: "here" }),
    pr(2, { ci: "red", step: "checks/failing", ticket: "PROJ-11", scope: "here" }),
    pr(3, { ci: "green", step: "go/green", ticket: "PROJ-12", scope: "here" }),
    pr(4, { draft: true, step: "review/open", ci: "unknown", ticket: "PROJ-9", scope: "here" }),
    pr(5, { step: "review/conflict", ci: "green" }),
    pr(6, { ci: "unknown", step: "checks/unknown" }),
    pr(7, { step: "checks/parked", ci: "green" }),
    pr(8, { step: "go/queue", ci: "unknown" }),
    pr(9, { step: "go/green", ci: "green", note: "Also in the merge queue" }),
    pr(10, { step: "checks/failing", ci: "red", awaitingApproval: true }),
  ];
  const root = draw({
    openPullRequests,
    reviewFindings: [{ pr: 2, repo: "example/repo", ticket: "PROJ-11", cause: "missing proof" }],
    mainCi: {
      running: [{ id: 501, workflow: "main-full.yml", status: "in_progress", at: "2026-01-15T11:55:00.000Z" }],
      red: [{ id: "e3", runId: 500, workflow: "ci.yml", commit: "abcdef123", checks: ["unit-shard"] }],
    },
  });
  expect(Object.fromEntries(STATES.map((s) => [s.id, sayOf(root, s.id)]))).toEqual({
    backlog: "1 now", ready: "4 tickets", build: "1 ticket", review: "1 being reviewed", upload: "1 not checked yet", checks: "2 run now",
    passed: "1 green, not handed in", queue: "2 handed in", merged: "1 ticket", "full-ci": "1 runs now", hold: "2 now", finding: "1 now",
    draft: "1 now", operator: "1 now", "red-check": "1 now", conflict: "1 now", "red-main": "1 now",
  });
  const zero = draw({ closed: [] });
  for (const id of ["finding", "red-main", "operator", "draft", "conflict", "merged"]) expect([id, numberOf(zero, id)]).toEqual([id, undefined]);
  expect([sayOf(zero, "full-ci"), sayOf(zero, "checks")]).toEqual(["0 run now", "0 run now"]);
});

test("Ready to start excludes in-design tickets such as PROJ-2 and matches its Breakdown drill-down", () => {
  const patches: any[] = [];
  const model = makeModel();
  const root = workflow(model as any, { ...ALL, wn: "ready" } as any, ((p: any) => patches.push(p)) as any) as unknown as El;
  expect(sayOf(root, "ready")).toBe("4 tickets");
  const pop = root.byClass("w21-spop")[0];
  expect(pop.byClass("w21-pop-item")).toHaveLength(4);
  expect(pop.textContent).not.toContain("PROJ-2");
  pop.all().find((e) => e.tag === "button" && e.textContent.includes("Open in Breakdown"))!.click();
  const bd = breakdown(model as any, patches.at(-1), () => {}) as unknown as El;
  const rows = bd.all().filter((e) => e.className.split(" ").includes("w21-cols")).map((e) => e.dataset.ticket).sort();
  expect(rows).toEqual(["PROJ-3", "PROJ-4", "PROJ-6", "PROJ-7"]);
});

test("Waits for you separates approval-blocked PRs from a red check and ignores unrelated Needs you asks", () => {
  const openPullRequests = [
    pr(20, { ci: "red", step: "checks/failing", ticket: "PROJ-11", scope: "here" }),
    pr(21, { ci: "red", step: "checks/failing", awaitingApproval: true, ticket: null, scope: "unlinked" }),
    pr(22, { ci: "green", step: "go/green", awaitingApproval: true, ticket: "PROJ-101", scope: "elsewhere" }),
  ];
  const model = makeModel({ openPullRequests });
  const root = workflow(model as any, { ...ALL, wn: "operator" } as any, () => {}) as unknown as El;
  expect(sayOf(root, "red-check")).toBe("1 now");
  expect(sayOf(root, "operator")).toBe("2 now");
  expect(sayOf(root, "passed")).toBe("0 green, not handed in");
  const pop = root.byClass("w21-spop")[0];
  expect(pop.byClass("w21-pop-item")).toHaveLength(2);
  expect(pop.textContent).toContain("PR #21");
  expect(pop.textContent).toContain("PR #22");
  expect(pop.textContent).not.toContain("Confirm that a report from last January still opens");
  expect(pop.textContent).not.toContain("PR #20");
});

test("Handed in counts queued PRs across check states independently of what is only green without double-counting or losing any PR", () => {
  const openPullRequests = [
    pr(3, { ci: "green", step: "go/green", ticket: "PROJ-12", scope: "here" }),
    pr(8, { ci: "unknown", step: "go/queue" }),
    pr(9, { ci: "running", step: "checks/running", note: "Also in the merge queue" }),
    pr(10, { ci: "green", step: "go/green", autoMerge: true }),
    pr(11, { ci: "green", step: "go/queue" }),
    pr(12, { ci: "none", step: "review/open" }),
    pr(13, { ci: "running", step: "checks/running" }),
  ];
  const root = draw({ openPullRequests }, { wn: "queue" });
  expect(sayOf(root, "passed")).toBe("1 green, not handed in");
  expect(sayOf(root, "queue")).toBe("4 handed in");
  expect(sayOf(root, "upload")).toBe("1 not checked yet");
  expect(sayOf(root, "checks")).toBe("1 runs now");
  const pop = root.byClass("w21-spop")[0];
  expect(pop.byClass("w21-pop-item")).toHaveLength(4);
  for (const n of [8, 9, 10, 11]) expect(pop.textContent).toContain(`PR #${n}`);
  expect(pop.textContent).not.toContain("PR #3");
});

test("every short-step count equals the exact number of rows opened when clicked, including unlinked, out-of-version and blocked items", () => {
  const blockedTicket = {
    ...structuredClone(fixture.model.tickets[7]),
    key: "PROJ-88",
    title: "Blocked worker start",
    step: "agent/blocked",
    prs: [],
    sessions: [],
  };
  const openPullRequests = [
    pr(201, { draft: true, step: "review/open", ci: "none", ticket: "PROJ-9", scope: "here" }),
    pr(202, { step: "review/conflict", ci: "green", ticket: null, scope: "unlinked" }),
    pr(203, { step: "checks/running", ci: "running", ticket: "PROJ-10", scope: "here" }),
    pr(204, { step: "checks/failing", ci: "red", ticket: "PROJ-101", scope: "elsewhere" }),
    pr(205, { step: "checks/failing", ci: "red", ticket: null, scope: "unlinked" }),
    pr(206, { step: "go/green", ci: "green", ticket: "PROJ-12", scope: "here" }),
    pr(207, { step: "go/queue", ci: "running", ticket: null, scope: "unlinked" }),
    pr(208, { step: "checks/failing", ci: "red", awaitingApproval: true, ticket: "PROJ-102", scope: "elsewhere" }),
    pr(209, { step: "checks/parked", ci: "green", ticket: null, scope: "unlinked" }),
  ];
  const model = makeModel({
    tickets: [...structuredClone(fixture.model.tickets), blockedTicket],
    openPullRequests,
    reviewFindings: [{ pr: 205, repo: "example/repo", ticket: null, cause: "diff issue" }],
    mainCi: {
      running: [{ id: 700, workflow: "main-full.yml", status: "in_progress", at: "2026-01-15T11:50:00.000Z" }],
      red: [{ id: "e7", runId: 699, workflow: "ci.yml", commit: "123456789", checks: ["lint"] }],
    },
  });

  const counts: Record<string, number> = { backlog: 1, ready: 4, build: 1, review: 1, upload: 1, checks: 1, passed: 1, queue: 1, merged: 1, "full-ci": 1, hold: 3, finding: 1, draft: 1, operator: 1, "red-check": 2, conflict: 1, "red-main": 1 };
  for (const s of STATES) {
    const patches: any[] = [], root = workflow(model as any, { ...ALL, wn: s.id } as any, ((p: any) => patches.push(p)) as any) as unknown as El;
    expect([s.id, parseInt(sayOf(root, s.id), 10)]).toEqual([s.id, counts[s.id]]);
    const pop = root.byClass("w21-spop")[0];
    expect([s.id, pop.byClass("w21-pop-item").length]).toEqual([s.id, counts[s.id]]);
    const open = buttons(pop, "Open in Breakdown")[0];
    expect([s.id, !!open]).toEqual([s.id, s.steps.length > 0]);
    if (!open) continue;
    open.click();
    const bd = breakdown(model as any, patches.at(-1), () => {}) as unknown as El;
    expect([s.id, bd.byClass("w21-cols").length + bd.byClass("w21-pr-row").length]).toEqual([s.id, counts[s.id]]);
  }
});

test("a source that cannot be read shows a dash and why, never a zero, in the chart and in the short version", () => {
  const dash = (root: El, ids: string[]) => { for (const id of ids) expect([id, sayOf(root, id), !!(numberOf(root, id) as any)?.title]).toEqual([id, "–", true]); };
  const broken = (id: string) => ({ sources: { ...fixture.model.sources, [id]: { state: "error", stale: false } } });
  const reading = draw({ openPullRequests: null, sources: { ...fixture.model.sources, github: { state: "reading", stale: false } } });
  dash(reading, ["upload", "checks", "red-check", "conflict", "passed", "operator", "hold", "draft"]);
  expect(numberOf(reading, "queue")).toBeUndefined();
  expect(reading.textContent).toContain("The open pull requests are still being read.");
  const onCard = (root: El, id: string) => cardOf(root, id).children.filter((e): e is El => e instanceof El && e.tag === "i").map((e) => [e.textContent, (e as any).title]);
  for (const id of ["upload", "checks", "merge"]) expect([id, onCard(reading, id)]).toEqual([id, [["–", "The open pull requests are still being read."]]]);
  expect(onCard(draw(broken("t3")), "read")).toEqual([["–", "Live sessions cannot be read here."]]);
  expect(cardOf(reading, "checks").textContent).toContain("Red or a clash: back to the worker");
  dash(draw(broken("t3")), ["review"]);
  dash(draw({ reviewFindings: null, ...broken("db") }), ["finding", "hold"]);
  dash(draw({ mainCi: null }), ["full-ci", "red-main"]);
  dash(draw({ closed: null }), ["merged"]);
  dash(draw({ tickets: [], closed: [], sources: { ...broken("jira").sources, ...{ db: broken("db").sources.db } } }), ["backlog", "ready", "build", "merged"]);
});

test("details expand beyond 12 pull requests when Show all is clicked", () => {
  const openPullRequests = Array.from({ length: 15 }, (_, i) => pr(100 + i, { ci: "red", step: "checks/failing" }));
  const patches: any[] = [];
  const collapsed = draw({ openPullRequests }, { wn: "red-check" }, (p) => patches.push(p));
  const pop = collapsed.byClass("w21-spop")[0];
  expect(pop.byClass("w21-pop-item")).toHaveLength(12);
  const moreBtn = pop.all().find((e) => e.tag === "button" && e.textContent.includes("Show all 15 pull requests"))!;
  expect(moreBtn).toBeDefined();
  moreBtn.click();
  expect(patches.at(-1)).toEqual({ wa: "1" });

  const expanded = draw({ openPullRequests }, { wn: "red-check", wa: "1" }, (p) => patches.push(p));
  const expPop = expanded.byClass("w21-spop")[0];
  expect(expPop.byClass("w21-pop-item")).toHaveLength(15);
  expect(expPop.textContent).toContain("PR #114");
});

test("clicking a state opens its tickets, pull requests or runs and navigates cleanly", () => {
  const openPullRequests = [
    pr(2, { ci: "red", step: "checks/failing", ticket: "PROJ-11", scope: "here" }),
  ];
  const patches: any[] = [];
  const root = draw({ openPullRequests }, { wn: "red-check" }, (p) => patches.push(p));
  const pop = root.byClass("w21-spop")[0];
  expect(pop).toBeDefined();
  expect(pop.textContent).toContain("A check is red");
  expect(pop.textContent).toContain("PR #2");
  expect(pop.textContent).toContain("PROJ-11");
  const openBtn = pop.all().find((e) => e.tag === "button" && e.textContent.includes("Open in Breakdown"))!;
  openBtn.click();
  expect(patches.at(-1)).toEqual({ ...CLEAR, view: "breakdown", step: "wf/red-check" });

  const revPatches: any[] = [];
  const revRoot = draw({ openPullRequests }, { wn: "review" }, (p) => revPatches.push(p));
  const revPop = revRoot.byClass("w21-spop")[0];
  expect(revPop.textContent).toContain("PROJ-9");
  revPop.all().find((e) => e.tag === "button" && e.textContent.includes("PROJ-9"))!.click();
  expect(revPatches.at(-1)).toEqual({ t: "PROJ-9" });

  const findRoot = draw({ reviewFindings: [{ pr: 2, repo: "example/repo", ticket: "PROJ-11", cause: "bad check" }] }, { wn: "finding" });
  expect(findRoot.byClass("w21-spop")[0].textContent).toContain("PR #2");
  expect(findRoot.byClass("w21-spop")[0].textContent).toContain("bad check");

  const redMainRoot = draw({ mainCi: { running: [], red: [{ id: "e9", runId: 909, workflow: "ci.yml", commit: "deadbeef1", checks: ["shell-unit"] }] } }, { wn: "red-main" });
  expect(redMainRoot.byClass("w21-spop")[0].textContent).toContain("Run #909");
  expect(redMainRoot.byClass("w21-spop")[0].textContent).toContain("shell-unit");
});

test("on a phone layout opening a state scrolls and focuses the details panel", () => {
  rafQueue = [];
  g.getComputedStyle = () => ({ position: "relative" });
  const root = draw({}, { wn: "backlog" });
  const pop = root.byClass("w21-spop")[0];
  expect(pop).toBeDefined();
  for (const fn of rafQueue) fn();
  expect(pop.scrolled).toBe(true);
  expect(pop.focused).toBe(true);
});

test("a second click on a number closes what it opened", () => {
  const patches: any[] = [], over = { openPullRequests: [pr(42, { ci: "red", step: "checks/failing" })] };
  numberOf(draw(over, {}, (p) => patches.push(p)), "red-check")!.click();
  expect(patches.at(-1)).toEqual({ wn: "red-check", wa: "" });
  const open = draw(over, patches.at(-1), (p) => patches.push(p));
  expect(open.byClass("w21-spop")[0].textContent).toContain("PR #42");
  numberOf(open, "red-check")!.click();
  expect(patches.at(-1)).toEqual({ wn: "", wa: "" });
});

test("PR drill-down hides ticket-only filters and keeps PR search working", () => {
  const openPullRequests = [
    pr(203, { step: "checks/running", ci: "running", ticket: "PROJ-10", scope: "here" }),
    pr(204, { step: "checks/failing", ci: "red", ticket: "PROJ-101", scope: "elsewhere" }),
    pr(205, { step: "checks/failing", ci: "red", ticket: null, scope: "unlinked" }),
  ];
  const model = makeModel({ openPullRequests });
  const patches: any[] = [];
  const bd = breakdown(model as any, { step: "wf/checks,wf/red-check" } as any, (p: any) => patches.push(p)) as unknown as El;
  expect(bd.byClass("w21-filters")[0].dataset.mode).toBe("pr");
  for (const label of ["Jira priority", "Ticket type", "Blocked", "Proof owed", "Jira status", "Jira label", "Area", "Promise", "Epic or area", "Group by"]) {
    expect(bd.textContent).not.toContain(label);
  }
  expect(bd.all().some((e) => e.tag === "input" && e.getAttribute("aria-label") === "Find a pull request")).toBe(true);
  expect(bd.byClass("w21-pr-row")).toHaveLength(3);

  const narrowed = breakdown(model as any, { step: "wf/checks,wf/red-check", q: "#204" } as any, () => {}) as unknown as El;
  expect(narrowed.byClass("w21-pr-row").map((e) => e.dataset.pr)).toEqual(["example/repo#204"]);

  bd.all().find((e) => e.tag === "button" && e.textContent.includes("Clear the step filter"))!.click();
  expect(patches.at(-1)).toEqual({ step: "" });
  const restored = breakdown(model as any, { step: "" } as any, () => {}) as unknown as El;
  expect(restored.textContent).toContain("Jira priority");
  expect(restored.textContent).toContain("Blocked");
  expect(restored.textContent).toContain("Proof owed");

  const heldModel = makeModel({
    openPullRequests: [
      pr(209, { step: "checks/parked", ci: "green", ticket: null, scope: "unlinked" }),
      pr(210, { step: "checks/parked", ci: "green", ticket: "PROJ-10", scope: "here" }),
      pr(211, { step: "checks/parked", ci: "green", ticket: "PROJ-5", scope: "here" }),
    ],
  });
  const holdPatches: any[] = [];
  const holdWf = workflow(heldModel as any, { ...ALL, wn: "hold" } as any, ((p: any) => holdPatches.push(p)) as any) as unknown as El;
  expect(sayOf(holdWf, "hold")).toBe("3 now");
  holdWf.byClass("w21-spop")[0].all().find((e) => e.tag === "button" && e.textContent.includes("Open in Breakdown"))!.click();
  const heldUnfiltered = breakdown(heldModel as any, holdPatches.at(-1), () => {}) as unknown as El;
  expect(heldUnfiltered.all().filter((e) => e.className.split(" ").includes("w21-cols")).map((e) => e.dataset.ticket)).toEqual(["PROJ-5"]);
  expect(heldUnfiltered.byClass("w21-pr-row").map((e) => e.dataset.pr)).toEqual(["example/repo#209", "example/repo#210"]);
  const heldFiltered = breakdown(heldModel as any, { step: "todo/waits,checks/parked,wf/hold", prio: "Highest" } as any, () => {}) as unknown as El;
  expect(heldFiltered.byClass("w21-pr-row")).toHaveLength(0);
  const heldBlocked = breakdown(heldModel as any, { step: "todo/waits,todo/held,todo/locked,agent/blocked,checks/parked,wf/hold", blocked: "1" } as any, () => {}) as unknown as El;
  expect(heldBlocked.all().filter((e) => e.className.split(" ").includes("w21-cols")).map((e) => e.dataset.ticket)).toEqual(["PROJ-5"]);
  expect(heldBlocked.byClass("w21-pr-row")).toHaveLength(0);
});

test("drilling down from Workflow clears prior search and ticket filters so Breakdown matches the clicked count", () => {
  const openPullRequests = [
    pr(203, { step: "checks/running", ci: "running", ticket: "PROJ-10", scope: "here" }),
    pr(204, { step: "checks/failing", ci: "red", ticket: "PROJ-101", scope: "elsewhere" }),
  ];
  const model = makeModel({ openPullRequests });
  const dirtyUi = {
    q: "does-not-match-anything",
    prio: "Highest",
    type: "Bug",
    blocked: "1",
    owed: "1",
    promise: "2",
    group: "area:Reports",
    jira: "To Do",
    label: "docs",
    area: "Platform",
    dropped: "1",
    hide: "todo,checks",
  };
  const detailPatches: any[] = [];
  const detailRoot = workflow(model as any, { ...dirtyUi, ...ALL, wn: "ready" } as any, ((p: any) => detailPatches.push(p)) as any) as unknown as El;
  detailRoot.byClass("w21-spop")[0].all().find((e) => e.tag === "button" && e.textContent.includes("Open in Breakdown"))!.click();
  const detailBd = breakdown(model as any, { ...dirtyUi, ...detailPatches.at(-1) }, () => {}) as unknown as El;
  expect(detailBd.all().filter((e) => e.className.split(" ").includes("w21-cols"))).toHaveLength(4);
});

test("outside text stays plain text and never parses as HTML", () => {
  const evil = "<img src=x onerror=alert(1)>";
  const m = makeModel();
  m.tickets[7].title = evil;
  m.reviewFindings = [{ pr: null, repo: "example/repo", ticket: "PROJ-8", cause: evil }];
  const root = workflow(m as any, { ...ALL, wn: "finding" } as any, () => {}) as unknown as El;
  expect(root.textContent).toContain(evil);
  expect(root.all().filter((e) => e.tag === "img")).toEqual([]);
});

test("merged pull requests are excluded from active Workflow buckets and Breakdown PR drill-downs", () => {
  const active = pr(301, { ci: "green", step: "go/green", ticket: "PROJ-12", scope: "here" });
  const mergedPullStep = pr(302, { ci: "green", step: "go/green", pullStep: "Merged", ticket: "PROJ-10", scope: "here" });
  const mergedStep = pr(303, { ci: "green", step: "done/merged", ticket: null, scope: "unlinked" });
  const mergedDoneQueued = pr(304, { ci: "green", step: "done", autoMerge: true, ticket: null, scope: "unlinked" });
  expect(prBucket(active)).toBe("passed");
  expect(prBucket(mergedPullStep)).toBeNull();
  expect(prBucket(mergedStep)).toBeNull();
  expect(prBucket(mergedDoneQueued)).toBeNull();

  const model = makeModel({ openPullRequests: [active, mergedPullStep, mergedStep, mergedDoneQueued] });
  const root = workflow(model as any, ALL as any, () => {}) as unknown as El;
  expect(sayOf(root, "passed")).toBe("1 green, not handed in");
  expect(sayOf(root, "queue")).toBe("0 handed in");

  const bd = breakdown(model as any, { step: "wf/passed,wf/queue" } as any, () => {}) as unknown as El;
  expect(bd.byClass("w21-pr-row").map((e) => e.dataset.pr)).toEqual(["example/repo#301"]);
});

test("Waiting for you and awaitingApproval precede checks/parked while genuinely held pull requests stay in On hold", () => {
  const prWait = pr(311, { step: "checks/parked", ci: "green", pullStep: "Waiting for you", ticket: "PROJ-10", scope: "here" });
  const prHeld = pr(312, { step: "checks/parked", ci: "green", pullStep: "On hold", ticket: "PROJ-11", scope: "here" });
  const prApprovalParked = pr(313, { step: "checks/parked", ci: "green", awaitingApproval: true, ticket: null, scope: "unlinked" });
  expect(prBucket(prWait)).toBe("operator");
  expect(prBucket(prApprovalParked)).toBe("operator");
  expect(prBucket(prHeld)).toBe("hold");

  const tickets = structuredClone(fixture.model.tickets).map((t) => (
    t.key === "PROJ-10" ? { ...t, step: "checks/parked", prs: [prWait] }
      : t.key === "PROJ-11" ? { ...t, step: "checks/parked", prs: [prHeld] }
        : t
  ));
  const model = makeModel({ tickets, openPullRequests: [prWait, prHeld, prApprovalParked] });

  const opPatches: any[] = [];
  const opRoot = workflow(model as any, { ...ALL, wn: "operator" } as any, ((p: any) => opPatches.push(p)) as any) as unknown as El;
  expect(sayOf(opRoot, "operator")).toBe("2 now");
  expect(sayOf(opRoot, "hold")).toBe("2 now");
  const opPop = opRoot.byClass("w21-spop")[0];
  expect(opPop.textContent).toContain("PR #311");
  expect(opPop.textContent).toContain("PR #313");
  expect(opPop.textContent).not.toContain("PR #312");
  opPop.all().find((e) => e.tag === "button" && e.textContent.includes("Open in Breakdown"))!.click();
  const opBd = breakdown(model as any, opPatches.at(-1), () => {}) as unknown as El;
  expect(opBd.byClass("w21-pr-row").map((e) => e.dataset.pr)).toEqual(["example/repo#311", "example/repo#313"]);

  const holdPatches: any[] = [];
  const holdRoot = workflow(model as any, { ...ALL, wn: "hold" } as any, ((p: any) => holdPatches.push(p)) as any) as unknown as El;
  const holdPop = holdRoot.byClass("w21-spop")[0];
  expect(holdPop.textContent).toContain("PROJ-5");
  expect(holdPop.textContent).toContain("PROJ-11");
  expect(holdPop.textContent).not.toContain("PROJ-10");
  expect(holdPop.textContent).not.toContain("PR #313");
  holdPop.all().find((e) => e.tag === "button" && e.textContent.includes("Open in Breakdown"))!.click();
  const holdBd = breakdown(model as any, holdPatches.at(-1), () => {}) as unknown as El;
  expect(holdBd.all().filter((e) => e.className.split(" ").includes("w21-cols")).map((e) => e.dataset.ticket).sort()).toEqual(["PROJ-11", "PROJ-5"]);
  expect(holdBd.byClass("w21-pr-row")).toHaveLength(0);
});

test("a ticket whose only pull request is a parked draft stays in On hold and in its Breakdown drill-down", () => {
  const draftParked = pr(321, { step: "checks/parked", ci: "none", draft: true, ticket: "PROJ-11", scope: "here" });
  const draftOnHold = pr(322, { step: "review/open", ci: "none", draft: true, pullStep: "On hold", ticket: null, scope: "unlinked" });
  const draftWaiting = pr(323, { step: "checks/parked", ci: "none", draft: true, pullStep: "Waiting for you", ticket: null, scope: "unlinked" });
  const draftPlain = pr(324, { step: "review/open", ci: "none", draft: true, ticket: null, scope: "unlinked" });
  expect(prBucket(draftParked)).toBe("hold");
  expect(prBucket(draftOnHold)).toBe("hold");
  expect(prBucket(draftWaiting)).toBe("upload");
  expect(prBucket(draftPlain)).toBe("upload");

  const tickets = structuredClone(fixture.model.tickets).map((t) => (t.key === "PROJ-11" ? { ...t, step: "checks/parked", prs: [draftParked] } : t));
  const model = makeModel({ tickets, openPullRequests: [draftParked] });
  const holdPatches: any[] = [];
  const holdRoot = workflow(model as any, { ...ALL, wn: "hold" } as any, ((p: any) => holdPatches.push(p)) as any) as unknown as El;
  expect(sayOf(holdRoot, "hold")).toBe("2 now");
  expect(sayOf(holdRoot, "upload")).toBe("0 not checked yet");
  const holdPop = holdRoot.byClass("w21-spop")[0];
  expect(holdPop.textContent).toContain("PROJ-11");
  holdPop.all().find((e) => e.tag === "button" && e.textContent.includes("Open in Breakdown"))!.click();
  const holdBd = breakdown(model as any, holdPatches.at(-1), () => {}) as unknown as El;
  expect(holdBd.all().filter((e) => e.className.split(" ").includes("w21-cols")).map((e) => e.dataset.ticket).sort()).toEqual(["PROJ-11", "PROJ-5"]);
  expect(holdBd.byClass("w21-pr-row")).toHaveLength(0);
});

const gateRow = (root: El, id: string) => root.byClass("w21-gates")[0].all().find((e) => e.dataset.gate === id)!;
const gateCells = (root: El, id: string) => gateRow(root, id).byClass("w21-gv").map((e) => e.textContent.replace(/\s+/g, " ").trim());

test("the seven quality gates stand above the chart, and a gate without a run says so for the chosen span", () => {
  const root = draw();
  expect(root.byClass("w21-gates")[0].all().filter((e) => e.dataset.gate).map((e) => e.querySelector("button")!.textContent)).toEqual([
    "Lint and secret scan", "Proof", "Code review", "Judge", "Security review", "GitHub checks", "Merge",
  ]);
  for (const id of ["small", "proof", "checks", "review", "judge", "security", "merge"]) {
    const none = id === "checks" ? "the newest pushes are not read" : "no run in 24 hours";
    expect([id, ...gateCells(root, id).slice(1, 3)]).toEqual([id, `How long ${none}`, `Failed ${none}`]);
  }
  expect(gateCells(draw({ gateRuns: { reading: true, day: {}, week: {} } }), "judge")[2]).toBe("Failed still being counted");
  expect(gateCells(root, "small")[3]).toBe("Waiting now counted with the proof");
  expect(gateCells(root, "judge")[3]).toBe("Waiting now counted with the code review");
});

test("the GitHub checks show their measured time and how many pushes failed", () => {
  const root = draw({ prChecks: { pushes: 40, failed: 10, minutes: 7, within: 12 } });
  expect(gateCells(root, "checks").slice(1, 3)).toEqual(["How long 7 min nine of ten within 12 min", "Failed 25 of 100 10 of the last 40 pushes"]);
  expect(gateRow(root, "checks").byClass("w21-gbar")[0].querySelector("i")!.styles.width).toBe("25%");
  expect(gateCells(root, "merge")[2]).toBe("Failed no run in 24 hours");
});

test("what waits at a gate is what stands in the chart, and an unread source is a dash with its reason", () => {
  const openPullRequests = [
    pr(1), pr(2), pr(3, { ci: "red", step: "checks/failing" }), pr(4, { ci: "green", step: "go/green" }), pr(5, { ci: "green", step: "go/queue" }),
  ];
  const root = draw({ openPullRequests });
  expect(gateCells(root, "checks")[3]).toBe("Waiting now 2 running, 1 more is red");
  expect(gateCells(root, "review")[3]).toBe("Waiting now 1 being reviewed");
  expect(gateCells(root, "merge")[3]).toBe("Waiting now 1 handed in");
  const unread = draw({ openPullRequests: null, sources: { ...fixture.model.sources, github: { state: "reading", at: null, stale: false } } });
  for (const id of ["checks", "merge"]) expect(gateCells(unread, id)[3]).toBe("Waiting now – The open pull requests are still being read.");
  const noSessions = draw({ sources: { ...fixture.model.sources, t3: { state: "error", at: null, stale: false } } });
  expect(gateCells(noSessions, "review")[3]).toBe("Waiting now – Live sessions cannot be read here.");
});

test("14992: the gates show the last 24 hours with the causes, and the week is one click away and stays chosen", () => {
  const since = new Date(new Date().setHours(0, 0, 0, 0)).toISOString();
  const gateRuns = {
    day: { small: { runs: 20, failed: 5, middle: 45, within: 130, causes: { text: 3, secret: 1 } }, judge: { runs: 1, failed: 0, middle: 240, within: 240, since }, merge: { runs: 10, failed: 4, middle: 90, within: 300, causes: { version: 3, conflict: 1 } } },
    week: { small: { runs: 40, failed: 4, middle: 30, within: 50 }, proof: { runs: 2, failed: 2, middle: null, within: null, since: "2026-01-14T13:05:00" } },
  };
  const root = draw({ gateRuns });
  expect(gateCells(root, "small").slice(1, 3)).toEqual(["How long 45 s nine of ten within 2 min", "Failed 25 of 100 5 of 20 runs in 24 hours 3 pull request text, 1 secret or private words, 1 without a written cause"]);
  expect(gateCells(root, "proof").slice(1, 3)).toEqual(["How long no run in 24 hours", "Failed no run in 24 hours"]);
  expect(gateCells(root, "judge")[2]).toBe("Failed 0 of 100 0 of 1 run since 00:00 today");
  expect(gateCells(root, "merge").slice(1, 3)).toEqual(["How long 2 min nine of ten within 5 min", "Came back 40 of 100 4 of 10 ready changes came back in 24 hours 3 new version, 1 conflict with main"]);
  const choice = (el: El) => el.byClass("w21-gspan")[0].querySelectorAll("button"), pressed = (el: El) => choice(el).map((b) => b.getAttribute("aria-pressed"));
  expect([choice(root).map((b) => b.textContent), pressed(root)]).toEqual([["Last 24 hours", "Last 7 days"], ["true", "false"]]);
  choice(root)[1].click();
  expect(pressed(root)).toEqual(["false", "true"]);
  expect(gateCells(root, "small")[2]).toBe("Failed 10 of 100 4 of 40 runs in 7 days 4 without a written cause");
  expect(gateCells(root, "proof").slice(1, 3)).toEqual(["How long no time known", "Failed 100 of 100 2 of 2 runs since 14 January, 13:05"]);
  const again = draw({ gateRuns });
  expect(pressed(again)).toEqual(["false", "true"]);
  choice(again)[0].click();
  expect(gateCells(again, "small")[2]).toContain("in 24 hours");
});

test("a gate opens its step in the chart and brings it into view once, and so does a number with what it opens", () => {
  const went: any[] = [];
  gateRow(draw({}, { wm: "" }, (p) => went.push(p)), "checks").querySelector("button")!.click();
  expect(went).toEqual([{ wx: "checks", wn: "", wa: "" }]);
  const shown = () => {
    rafQueue = [];
    const root = draw({}, { wm: "", wx: "checks" });
    for (const fn of rafQueue) fn();
    return stepsOf(root).filter((e) => e.scrolled).map((e) => e.dataset.step);
  };
  expect([shown(), shown()]).toEqual([["checks"], []]);
  g.getComputedStyle = () => ({ position: "absolute" });
  const scrolled = () => {
    rafQueue = [];
    const root = draw({}, { wn: "review" }), pop = root.byClass("w21-spop")[0];
    for (const el of root.all()) (el as any).getBoundingClientRect = () => ({ left: 0, top: 0, bottom: 0, width: 400 });
    for (const fn of rafQueue) fn();
    return Boolean(pop.scrolled);
  };
  expect([scrolled(), scrolled()]).toEqual([true, false]);
});
