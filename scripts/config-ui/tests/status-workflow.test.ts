// Promise: the Workflow view shows today's state chart with main line and side ways, live counts, clickable details and nothing of the old way.
import { test, expect, beforeAll, afterAll } from "bun:test";
import { WRONG } from "../public/status-flow-list.js";
import { STATES, workflow } from "../public/status-workflow.js";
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
const draw = (over: object = {}, ui: Record<string, any> = {}, go = (_p: any) => {}): El => workflow(makeModel(over) as any, ui as any, go as any) as any;
const svgNodes = (root: El) => root.byClass("pele-node");
const nodeById = (root: El, id: string) => svgNodes(root).find((e) => e.dataset.id === id);

test("the one chart draws today's 10 main-line states and 6 side ways, and nothing of the old way", () => {
  const root = draw();
  const ids = svgNodes(root).map((e) => e.dataset.id);
  expect(ids).toEqual([
    "backlog", "ready", "build", "review", "upload", "checks", "passed", "queue", "merged", "full-ci",
    "hold", "finding", "operator", "red-check", "conflict", "red-main",
  ]);
  expect(root.all().filter((e) => e.tag === "svg")).toHaveLength(1);
  expect(root.textContent).not.toMatch(/\bsignature|signed|go signed|waiting for go|checklist|review limit|limit reached|desk|verdict|paper|critic|merge queue|auto-merge/i);
  expect(nodeById(root, "passed")!.textContent).toContain("Green, not handed in");
  expect(nodeById(root, "queue")!.textContent).toContain("Handed in");
});

test("13213: only the operator is told to answer what is under Needs you", () => {
  expect(draw().textContent).toContain("Answer what is under Needs you");
  const plain = draw({ userView: true }).textContent;
  expect(plain).not.toContain("Answer what is under Needs you");
  expect(plain).toContain("Approve pull requests from outside authors or robot accounts");
});

test("there is no second row of tabs: the seven short steps stand on the chart, and a state says who does it and where it runs", () => {
  const root = draw({}, { wn: "build", wv: "built" });
  expect(svgNodes(root)).toHaveLength(16);
  expect(root.all().filter((e) => e.tag === "button").map((e) => e.textContent.trim()).filter((t) => /^(Whole chain|Main line|By short step|How built)$/.test(t))).toEqual([]);
  const chart = root.all().find((e) => e.tag === "svg")!;
  expect(chart.byClass("w21-st").map((e) => e.dataset.stage)).toEqual(["todo", "agent", "built", "review", "checks", "go", "done"]);
  expect(root.byClass("w21-st")).toHaveLength(7);
  const detail = root.byClass("w21-spop")[0].textContent;
  expect(detail).toContain("Who does it: Worker");
  expect(detail).toContain("Where it runs: Worktree, Test host");
  expect(detail).toContain("Not there yet: The worker changes the code again.");
  const back = draw({}, { wn: "conflict" }).byClass("w21-spop")[0].textContent;
  expect(back).toContain("To “Build and prove”: back to the worker");
  expect(back).toContain("This step is being repaired.");
});

test("the arrow to a side way leaves the box of the step that the list names for it", () => {
  const root = draw(), side = STATES.filter((s) => s.col === 1);
  const top = (id: string) => Number(/,([\d.]+)\)/.exec(nodeById(root, id)!.attrs.get("transform")!)![1]);
  const height = Number(nodeById(root, "checks")!.all().find((e) => e.tag === "rect")!.attrs.get("height"));
  expect(side.map((s) => s.id)).toEqual(["hold", "finding", "operator", "red-check", "conflict", "red-main"]);
  for (const s of side) {
    const path = root.all().find((e) => e.dataset.way === s.id)!.all().find((e) => e.tag === "path")!, y = Number(/^M[\d.]+,([\d.]+)/.exec(path.attrs.get("d")!)![1]);
    const from = STATES.filter((m) => m.col === 0).find((m) => y >= top(m.id) && y <= top(m.id) + height);
    expect([s.id, from?.step]).toEqual([s.id, WRONG.find((w) => w.id === s.at)!.at]);
  }
});

test("each thing that can go wrong says in every step window that it is being repaired, and only when the list says so", () => {
  for (const [wn, step] of [["upload", "upload"], ["checks", "checks"], ["queue", "merge"], ["full-ci", "full"]]) {
    const detail = draw({}, { wn }).byClass("w21-spop")[0].textContent;
    for (const w of WRONG.filter((x) => x.at === step)) expect([w.id, detail.includes(`${w.t}: ${w.d}`), detail.includes(`${w.d} This is being repaired.`)]).toEqual([w.id, true, w.fix === 1]);
  }
});

test("all 16 states show real numeric live counts including a finding, the full test, a red main, what is handed in and Ready without design tickets", () => {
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
  expect(nodeById(root, "backlog")!.textContent).toContain("1 ticket");
  expect(nodeById(root, "ready")!.textContent).toContain("4 tickets");
  expect(nodeById(root, "build")!.textContent).toContain("1 ticket");
  expect(nodeById(root, "review")!.textContent).toContain("1 ticket");
  expect(nodeById(root, "finding")!.textContent).toContain("1 finding");
  expect(nodeById(root, "hold")!.textContent).toContain("2 items");
  expect(nodeById(root, "upload")!.textContent).toContain("1 pull request");
  expect(nodeById(root, "checks")!.textContent).toContain("2 pull requests");
  expect(nodeById(root, "red-check")!.textContent).toContain("1 pull request");
  expect(nodeById(root, "conflict")!.textContent).toContain("1 pull request");
  expect(nodeById(root, "passed")!.textContent).toContain("1 pull request");
  expect(nodeById(root, "queue")!.textContent).toContain("2 pull requests");
  expect(nodeById(root, "operator")!.textContent).toContain("1 pull request");
  expect(nodeById(root, "merged")!.textContent).toContain("1 ticket");
  expect(nodeById(root, "full-ci")!.textContent).toContain("1 run");
  expect(nodeById(root, "red-main")!.textContent).toContain("1 run");
  for (const id of ["red-check", "conflict", "red-main"]) {
    expect(nodeById(root, id)!.dataset.bad).toBe("1");
  }

  const zero = draw();
  expect(nodeById(zero, "finding")!.textContent).toContain("0 findings");
  expect(nodeById(zero, "full-ci")!.textContent).toContain("0 runs");
  expect(nodeById(zero, "red-main")!.textContent).toContain("0 runs");
  expect(nodeById(zero, "operator")!.textContent).toContain("0 pull requests");
});

test("Ready to start excludes in-design tickets such as PROJ-2 and matches its Breakdown drill-down", () => {
  const patches: any[] = [];
  const model = makeModel();
  const root = workflow(model as any, { wn: "ready" } as any, ((p: any) => patches.push(p)) as any) as unknown as El;
  expect(nodeById(root, "ready")!.textContent).toContain("4 tickets");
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
  const root = workflow(model as any, { wn: "operator" } as any, () => {}) as unknown as El;
  expect(nodeById(root, "red-check")!.textContent).toContain("1 pull request");
  expect(nodeById(root, "operator")!.textContent).toContain("2 pull requests");
  expect(nodeById(root, "passed")!.textContent).toContain("0 pull requests");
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
  expect(nodeById(root, "passed")!.textContent).toContain("1 pull request");
  expect(nodeById(root, "queue")!.textContent).toContain("4 pull requests");
  expect(nodeById(root, "upload")!.textContent).toContain("1 pull request");
  expect(nodeById(root, "checks")!.textContent).toContain("1 pull request");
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

  const stageCounts = (root: El) => Object.fromEntries(
    root.byClass("w21-st").map((e) => [e.dataset.stage, parseInt(e.querySelector(".w21-mk")!.textContent.replaceAll(",", ""), 10)]),
  );
  const root = workflow(model as any, {} as any, () => {}) as unknown as El;
  const counts = stageCounts(root);
  expect(counts).toEqual({ todo: 8, agent: 1, built: 2, review: 2, checks: 3, go: 3, done: 3 });

  for (const stageId of ["todo", "agent", "built", "review", "checks", "go", "done"]) {
    const patches: any[] = [];
    const w = workflow(model as any, {} as any, ((p: any) => patches.push(p)) as any) as unknown as El;
    w.byClass("w21-st").find((e) => e.dataset.stage === stageId)!.click();
    const patch = patches.at(-1);
    if (patch.view === "breakdown") {
      const bd = breakdown(model as any, patch, () => {}) as unknown as El;
      const ticketRows = bd.all().filter((e) => e.className.split(" ").includes("w21-cols"));
      const prRows = bd.all().filter((e) => e.className.split(" ").includes("w21-pr-row"));
      expect(ticketRows.length + prRows.length).toBe(counts[stageId]);
      if (stageId === "review") expect(prRows.map((r) => r.dataset.pr)).toEqual(["example/repo#201", "example/repo#202"]);
      if (stageId === "checks") expect(prRows.map((r) => r.dataset.pr)).toEqual(["example/repo#203", "example/repo#204", "example/repo#205"]);
      if (stageId === "go") expect(prRows.map((r) => r.dataset.pr)).toEqual(["example/repo#206", "example/repo#207", "example/repo#208"]);
      if (stageId === "todo") {
        expect(ticketRows.map((r) => r.dataset.ticket)).toContain("PROJ-88");
        expect(ticketRows.map((r) => r.dataset.ticket)).not.toContain("PROJ-2");
        expect(prRows.map((r) => r.dataset.pr)).toEqual(["example/repo#209"]);
      }
    } else {
      const reopened = workflow(model as any, patch as any, () => {}) as unknown as El;
      const pop = reopened.byClass("w21-spop")[0];
      expect(pop.byClass("w21-pop-item")).toHaveLength(counts[stageId]);
    }
  }

  const quietDoneModel = makeModel({ openPullRequests });
  const quietPatches: any[] = [];
  const quietRoot = workflow(quietDoneModel as any, {} as any, ((p: any) => quietPatches.push(p)) as any) as unknown as El;
  expect(stageCounts(quietRoot).done).toBe(1);
  quietRoot.byClass("w21-st").find((e) => e.dataset.stage === "done")!.click();
  const quietBd = breakdown(quietDoneModel as any, quietPatches.at(-1), () => {}) as unknown as El;
  expect(quietBd.all().filter((e) => e.className.split(" ").includes("w21-cols"))).toHaveLength(1);
});

test("unread sources show dashes on affected states and stage sums", () => {
  const readingGh = draw({
    openPullRequests: null,
    sources: { ...fixture.model.sources, github: { state: "reading", stale: false } },
  });
  for (const id of ["upload", "checks", "red-check", "conflict", "passed", "queue", "operator", "hold"]) {
    expect(nodeById(readingGh, id)!.textContent).toContain("–");
    expect(nodeById(readingGh, id)!.textContent).not.toContain("0 ");
  }
  const stripOf = (root: El, stageId: string) => root.byClass("w21-st").find((e) => e.dataset.stage === stageId)!.textContent;
  expect(stripOf(readingGh, "todo")).toContain("–");
  expect(stripOf(readingGh, "go")).toContain("–");
  expect(readingGh.textContent).toContain("The open pull requests are still being read.");

  const t3Err = draw({
    sources: { ...fixture.model.sources, t3: { state: "error", stale: false } },
  });
  expect(nodeById(t3Err, "review")!.textContent).toContain("–");
  expect(stripOf(t3Err, "built")).toContain("–");

  const dbErr = draw({
    reviewFindings: null,
    sources: { ...fixture.model.sources, db: { state: "error", stale: false } },
  });
  expect(nodeById(dbErr, "finding")!.textContent).toContain("–");
  expect(stripOf(dbErr, "built")).toContain("–");

  const mainCiErr = draw({ mainCi: null });
  expect(nodeById(mainCiErr, "full-ci")!.textContent).toContain("–");
  expect(nodeById(mainCiErr, "red-main")!.textContent).toContain("–");
  expect(stripOf(mainCiErr, "done")).toContain("–");

  const closedReading = draw({ closed: null });
  expect(nodeById(closedReading, "merged")!.textContent).toContain("–");
  expect(stripOf(closedReading, "done")).toContain("–");

  const noTicketSources = draw({
    tickets: [],
    closed: [],
    sources: { ...fixture.model.sources, jira: { state: "error", stale: false }, db: { state: "error", stale: false } },
  });
  for (const id of ["backlog", "ready", "build", "merged"]) {
    expect(nodeById(noTicketSources, id)!.textContent).toContain("–");
    expect(nodeById(noTicketSources, id)!.textContent).not.toContain("0 ");
  }
  expect(stripOf(noTicketSources, "done")).toContain("–");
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

test("single-argument workflow(model) opens details in place", () => {
  const root = workflow(makeModel({ openPullRequests: [pr(42, { ci: "red", step: "checks/failing" })] }) as any) as unknown as El;
  expect(svgNodes(root)).toHaveLength(16);
  nodeById(root, "red-check")!.click();
  expect(root.byClass("w21-spop")).toHaveLength(1);
  expect(root.byClass("w21-spop")[0].textContent).toContain("PR #42");
});

test("filters dim states that do not match who or where", () => {
  const byWho = draw({}, { ww: "GitHub" });
  expect(nodeById(byWho, "checks")!.classList.contains("w21-dim")).toBe(false);
  expect(nodeById(byWho, "full-ci")!.classList.contains("w21-dim")).toBe(false);
  expect(nodeById(byWho, "build")!.classList.contains("w21-dim")).toBe(true);

  const byWhere = draw({}, { wp: "host" });
  expect(nodeById(byWhere, "build")!.classList.contains("w21-dim")).toBe(false);
  expect(nodeById(byWhere, "checks")!.classList.contains("w21-dim")).toBe(true);
});

test("measured ship time appears only when model.shipped is set", () => {
  expect(draw().byClass("w21-took")).toHaveLength(0);
  const measured = draw({ shipped: { minutes: 25, changes: 12 } });
  expect(measured.byClass("w21-took").map((e) => e.textContent.trim())).toEqual([
    "From upload to merged: typically 25 minutes, over 12 changes merged in the last 24 hours.",
  ]);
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
  const holdWf = workflow(heldModel as any, { wn: "hold" } as any, ((p: any) => holdPatches.push(p)) as any) as unknown as El;
  expect(nodeById(holdWf, "hold")!.textContent).toContain("3 items");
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
  for (const [stageId, expectedCount] of [["todo", 6], ["checks", 2], ["done", 1]] as const) {
    const patches: any[] = [];
    const w = workflow(model as any, dirtyUi as any, ((p: any) => patches.push(p)) as any) as unknown as El;
    w.byClass("w21-st").find((e) => e.dataset.stage === stageId)!.click();
    const merged = { ...dirtyUi, ...patches.at(-1) };
    const bd = breakdown(model as any, merged, () => {}) as unknown as El;
    const count = bd.all().filter((e) => e.className.split(" ").includes("w21-cols")).length + bd.byClass("w21-pr-row").length;
    expect(count).toBe(expectedCount);
  }
  const detailPatches: any[] = [];
  const detailRoot = workflow(model as any, { ...dirtyUi, wn: "ready" } as any, ((p: any) => detailPatches.push(p)) as any) as unknown as El;
  detailRoot.byClass("w21-spop")[0].all().find((e) => e.tag === "button" && e.textContent.includes("Open in Breakdown"))!.click();
  const detailBd = breakdown(model as any, { ...dirtyUi, ...detailPatches.at(-1) }, () => {}) as unknown as El;
  expect(detailBd.all().filter((e) => e.className.split(" ").includes("w21-cols"))).toHaveLength(4);
});

test("outside text stays plain text and never parses as HTML", () => {
  const evil = "<img src=x onerror=alert(1)>";
  const m = makeModel();
  m.tickets[7].title = evil;
  m.reviewFindings = [{ pr: null, repo: "example/repo", ticket: "PROJ-8", cause: evil }];
  const root = workflow(m as any, { wn: "finding" } as any, () => {}) as unknown as El;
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
  const root = workflow(model as any, {} as any, () => {}) as unknown as El;
  expect(nodeById(root, "passed")!.textContent).toContain("1 pull request");
  expect(nodeById(root, "queue")!.textContent).toContain("0 pull requests");
  expect(root.textContent).toContain("1 open pull request stands in the chart now.");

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
  const opRoot = workflow(model as any, { wn: "operator" } as any, ((p: any) => opPatches.push(p)) as any) as unknown as El;
  expect(nodeById(opRoot, "operator")!.textContent).toContain("2 pull requests");
  expect(nodeById(opRoot, "hold")!.textContent).toContain("2 tickets");
  const opPop = opRoot.byClass("w21-spop")[0];
  expect(opPop.textContent).toContain("PR #311");
  expect(opPop.textContent).toContain("PR #313");
  expect(opPop.textContent).not.toContain("PR #312");
  opPop.all().find((e) => e.tag === "button" && e.textContent.includes("Open in Breakdown"))!.click();
  const opBd = breakdown(model as any, opPatches.at(-1), () => {}) as unknown as El;
  expect(opBd.byClass("w21-pr-row").map((e) => e.dataset.pr)).toEqual(["example/repo#311", "example/repo#313"]);

  const holdPatches: any[] = [];
  const holdRoot = workflow(model as any, { wn: "hold" } as any, ((p: any) => holdPatches.push(p)) as any) as unknown as El;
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
  const holdRoot = workflow(model as any, { wn: "hold" } as any, ((p: any) => holdPatches.push(p)) as any) as unknown as El;
  expect(nodeById(holdRoot, "hold")!.textContent).toContain("2 tickets");
  expect(nodeById(holdRoot, "upload")!.textContent).toContain("0 pull requests");
  const holdPop = holdRoot.byClass("w21-spop")[0];
  expect(holdPop.textContent).toContain("PROJ-11");
  holdPop.all().find((e) => e.tag === "button" && e.textContent.includes("Open in Breakdown"))!.click();
  const holdBd = breakdown(model as any, holdPatches.at(-1), () => {}) as unknown as El;
  expect(holdBd.all().filter((e) => e.className.split(" ").includes("w21-cols")).map((e) => e.dataset.ticket).sort()).toEqual(["PROJ-11", "PROJ-5"]);
  expect(holdBd.byClass("w21-pr-row")).toHaveLength(0);
});

const gateRow = (root: El, id: string) => root.all().find((e) => e.dataset.gate === id)!;
const gateCells = (root: El, id: string) => gateRow(root, id).byClass("w21-gv").map((e) => e.textContent.replace(/\s+/g, " ").trim());

test("the seven quality gates stand above the chart, and a gate without a run says so for the chosen span", () => {
  const root = draw();
  expect(root.all().filter((e) => e.dataset.gate).map((e) => e.querySelector("button")!.textContent)).toEqual([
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

test("a gate opens its box in the chart, and the box is brought into view", () => {
  const went: any[] = [];
  gateRow(draw({}, {}, (p) => went.push(p)), "checks").querySelector("button")!.click();
  expect(went).toEqual([{ wn: "checks", ws: "", wa: "" }]);
  g.getComputedStyle = () => ({ position: "absolute" });
  const scrolled = () => {
    rafQueue = [];
    const root = draw({}, { wn: "review" }), pop = root.byClass("w21-spop")[0];
    for (const el of root.all()) (el as any).getBoundingClientRect = () => ({ left: 0, top: 0, bottom: 0, width: 400 });
    for (const fn of rafQueue) fn();
    return Boolean(pop.scrolled);
  };
  expect([scrolled(), scrolled()]).toEqual([true, false]);
  gateRow(draw({}, { wn: "review" }), "judge").querySelector("button")!.click();
  expect(scrolled()).toBe(true);
});
