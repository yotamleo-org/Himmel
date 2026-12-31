// Promise: the Workflow view shows today's state chart with main line and side ways, live counts, clickable details and nothing of the old way.
import { test, expect, beforeAll, afterAll } from "bun:test";
import { workflow } from "../public/status-workflow.js";
import { breakdown } from "../public/status-breakdown.js";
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
  shipped: null,
  ...over,
});
const draw = (over: object = {}, ui: Record<string, any> = {}, go = (_p: any) => {}): El => workflow(makeModel(over) as any, ui as any, go as any) as any;
const svgNodes = (root: El) => root.byClass("pele-node");
const nodeById = (root: El, id: string) => svgNodes(root).find((e) => e.dataset.id === id);

test("Whole chain draws today's 9 main-line states and 6 side ways, and nothing of the old way", () => {
  const root = draw();
  const ids = svgNodes(root).map((e) => e.dataset.id);
  expect(ids).toEqual([
    "backlog", "ready", "build", "review", "upload", "checks", "queue", "merged", "full-ci",
    "hold", "finding", "conflict", "red-check", "operator", "red-main",
  ]);
  expect(root.all().filter((e) => e.tag === "svg")).toHaveLength(1);
  expect(root.textContent).not.toMatch(/\bsignature|signed|go signed|waiting for go|checklist|review limit|limit reached|desk|verdict|paper|critic/i);
  expect(nodeById(root, "queue")!.textContent).toContain("Checks passed");
  expect(nodeById(root, "queue")!.textContent).not.toContain("Auto-merge queue");
  expect(root.textContent).toContain("Whole chain");
  expect(root.textContent).toContain("Main line");
  expect(root.textContent).toContain("By short step");
  expect(root.textContent).toContain("How built");
});

test("Main line, By short step and How built each draw their own look", () => {
  const main = draw({}, { wv: "main" });
  expect(svgNodes(main).map((e) => e.dataset.id)).toEqual([
    "backlog", "ready", "build", "review", "upload", "checks", "queue", "merged", "full-ci",
  ]);

  const lanes = draw({}, { wv: "lanes" });
  expect(lanes.byClass("w21-lnr").length).toBeGreaterThanOrEqual(6);
  expect(lanes.byClass("w21-kc")).toHaveLength(15);

  const built = draw({}, { wv: "built" });
  expect(built.byClass("w21-bdc")).toHaveLength(2);
  expect(built.byClass("w21-kc")).toHaveLength(15);
});

test("each state shows the live count including active review sessions and unreported states show a dash", () => {
  const openPullRequests = [
    pr(1, { ci: "running", step: "checks/running", ticket: "PROJ-10", scope: "here" }),
    pr(2, { ci: "red", step: "checks/failing", ticket: "PROJ-11", scope: "here" }),
    pr(3, { ci: "green", step: "go/green", ticket: "PROJ-12", scope: "here" }),
    pr(4, { draft: true, step: "review/open", ci: "unknown", ticket: "PROJ-9", scope: "here" }),
    pr(5, { step: "review/conflict", ci: "green" }),
    pr(6, { ci: "unknown", step: "checks/unknown" }),
    pr(7, { step: "checks/parked", ci: "green" }),
    pr(8, { step: "go/queue", ci: "unknown" }),
  ];
  const root = draw({ openPullRequests });
  expect(nodeById(root, "backlog")!.textContent).toContain("1 ticket");
  expect(nodeById(root, "ready")!.textContent).toContain("5 tickets");
  expect(nodeById(root, "build")!.textContent).toContain("1 ticket");
  expect(nodeById(root, "review")!.textContent).toContain("1 ticket");
  expect(nodeById(root, "review")!.classList.contains("w21-k-rep")).toBe(true);
  expect(nodeById(root, "hold")!.textContent).toContain("2 items");
  expect(nodeById(root, "upload")!.textContent).toContain("1 pull request");
  expect(nodeById(root, "checks")!.textContent).toContain("3 pull requests");
  expect(nodeById(root, "red-check")!.textContent).toContain("1 pull request");
  expect(nodeById(root, "conflict")!.textContent).toContain("1 pull request");
  expect(nodeById(root, "queue")!.textContent).toContain("1 pull request");
  expect(nodeById(root, "operator")!.textContent).toContain("1 item");
  expect(nodeById(root, "merged")!.textContent).toContain("1 ticket");
  for (const id of ["finding", "full-ci", "red-main"]) {
    const node = nodeById(root, id)!;
    expect(node.classList.contains("w21-k-code")).toBe(true);
    expect(node.textContent).toContain("–");
    expect(node.textContent).not.toMatch(/\b0\b/);
  }
  for (const id of ["red-check", "conflict", "red-main"]) {
    expect(nodeById(root, id)!.dataset.bad).toBe("1");
  }
});

test("Checks passed uses GitHub checks, keeps queued PRs with unknown checks in PR checks, and never drills into go/green", () => {
  const openPullRequests = [
    pr(3, { ci: "green", step: "go/green", ticket: "PROJ-12", scope: "here" }),
    pr(8, { ci: "unknown", step: "go/queue" }),
    pr(9, { ci: "none", step: "go/signed" }),
    pr(10, { ci: "unknown", step: "go/signed" }),
    pr(11, { ci: "green", step: "go/queue" }),
  ];
  const patches: any[] = [];
  const root = draw({ openPullRequests }, { wn: "queue" }, (p) => patches.push(p));
  expect(nodeById(root, "queue")!.textContent).toContain("2 pull requests");
  expect(nodeById(root, "upload")!.textContent).toContain("1 pull request");
  expect(nodeById(root, "checks")!.textContent).toContain("2 pull requests");
  const pop = root.byClass("w21-spop")[0];
  expect(pop.textContent).toContain("Checks passed");
  expect(pop.textContent).toContain("1 in merge queue");
  const rows = pop.byClass("w21-pop-item");
  expect(rows[0].textContent).toContain("PR #3");
  expect(rows[0].textContent).toContain("Checks passed");
  expect(rows[0].textContent).not.toContain("In merge queue");
  expect(rows[1].textContent).toContain("PR #11");
  expect(rows[1].textContent).toContain("In merge queue");
  expect(pop.all().filter((e) => e.tag === "button" && e.textContent.includes("Open in Breakdown"))).toHaveLength(0);
  const goStage = root.byClass("w21-st").find((e) => e.dataset.stage === "go")!;
  goStage.click();
  expect(patches.at(-1)).toEqual({ wn: "queue", wa: "" });
});

test("unread sources, failed questions and unreadable ticket sources show dashes on states and stage sums", () => {
  const readingGh = draw({
    openPullRequests: null,
    sources: { ...fixture.model.sources, github: { state: "reading", stale: false } },
  });
  for (const id of ["upload", "checks", "red-check", "conflict", "queue", "hold"]) {
    expect(nodeById(readingGh, id)!.textContent).toContain("–");
    expect(nodeById(readingGh, id)!.textContent).not.toContain("0 ");
  }
  const stripOf = (root: El, stageId: string) => root.byClass("w21-st").find((e) => e.dataset.stage === stageId)!.textContent;
  expect(stripOf(readingGh, "todo")).toContain("–");
  expect(stripOf(readingGh, "go")).toContain("–");
  expect(readingGh.textContent).toContain("The open pull requests are still being read.");

  const readingQuestions = draw({
    asks: [],
    owed: { state: "ok", reading: ["questions"] },
  });
  expect(nodeById(readingQuestions, "operator")!.textContent).toContain("–");
  expect(nodeById(readingQuestions, "operator")!.textContent).not.toContain("0 item");
  expect(stripOf(readingQuestions, "go")).toContain("–");

  const failedQuestions = draw({
    asks: [],
    owed: { state: "ok", outsideMissing: true },
  });
  expect(nodeById(failedQuestions, "operator")!.textContent).toContain("–");
  expect(nodeById(failedQuestions, "operator")!.textContent).not.toContain("0 item");
  expect(stripOf(failedQuestions, "go")).toContain("–");

  const t3Err = draw({
    sources: { ...fixture.model.sources, t3: { state: "error", stale: false } },
  });
  expect(nodeById(t3Err, "review")!.textContent).toContain("–");
  expect(stripOf(t3Err, "built")).toContain("–");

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

  for (const state of ["absent", "error"]) {
    const ownNeeds = draw({
      work: { lists: { needs: "2026-01-15T11:00:00Z" } },
      sources: { ...fixture.model.sources, owed: { state, stale: false } },
      owed: { state: "ok", reading: ["questions"] },
      asks: [{ id: "n1", key: null, text: "Approve the release", due: "", todo: "", why: "", covers: [], also: [] }],
    });
    expect(nodeById(ownNeeds, "operator")!.textContent).toContain("1 item");
    expect(stripOf(ownNeeds, "go")).toContain("1");
  }
});

test("Red check notes that approval-only blocks cannot be separated from failing checks yet", () => {
  const root = draw({ openPullRequests: [pr(2, { ci: "red", step: "checks/failing" })] }, { wn: "red-check" });
  expect(root.byClass("w21-spop")[0].textContent).toMatch(/approval/i);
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

test("clicking a state opens its tickets or pull requests and navigates to them", () => {
  const openPullRequests = [
    pr(2, { ci: "red", step: "checks/failing", ticket: "PROJ-11", scope: "here" }),
  ];
  const patches: any[] = [];
  const root = draw({ openPullRequests }, { wn: "red-check" }, (p) => patches.push(p));
  const pop = root.byClass("w21-spop")[0];
  expect(pop).toBeDefined();
  expect(pop.textContent).toContain("Red check");
  expect(pop.textContent).toContain("PR #2");
  expect(pop.textContent).toContain("PROJ-11");
  const openBtn = pop.all().find((e) => e.tag === "button" && e.textContent.includes("Open in Breakdown"))!;
  openBtn.click();
  expect(patches.at(-1)).toEqual({ view: "breakdown", step: "checks/failing" });

  const revPatches: any[] = [];
  const revRoot = draw({ openPullRequests }, { wn: "review" }, (p) => revPatches.push(p));
  const revPop = revRoot.byClass("w21-spop")[0];
  expect(revPop.textContent).toContain("PROJ-9");
  revPop.all().find((e) => e.tag === "button" && e.textContent.includes("PROJ-9"))!.click();
  expect(revPatches.at(-1)).toEqual({ t: "PROJ-9" });

  const opPatches: any[] = [];
  const opRoot = draw({ openPullRequests }, { wn: "operator" }, (p) => opPatches.push(p));
  const opPop = opRoot.byClass("w21-spop")[0];
  expect(opPop.textContent).toContain("Confirm that a report from last January still opens");
  opPop.all().find((e) => e.tag === "button" && e.textContent.includes("Open Needs you"))!.click();
  expect(opPatches.at(-1)).toEqual({ view: "needs" });
});

test("Open in Breakdown from PR checks and Pull request opened matches the count including queued PRs", () => {
  const mkTicket = (key: string, step: string, p: any) => ({
    ...structuredClone(fixture.model.tickets[9]),
    key,
    title: `Ticket ${key}`,
    step,
    prs: [p],
  });
  const p9 = pr(120, { draft: true, step: "review/open", ci: "unknown", ticket: "PROJ-9", scope: "here" });
  const p10 = pr(121, { step: "checks/running", ci: "running", ticket: "PROJ-10", scope: "here" });
  const p12 = pr(124, { step: "go/queue", ci: "unknown", ticket: "PROJ-12", scope: "here" });
  const p15 = pr(125, { step: "go/queue", ci: "green", ticket: "PROJ-15", scope: "here" });
  const p16 = pr(126, { draft: true, step: "go/queue", ci: "unknown", ticket: "PROJ-16", scope: "here" });
  const p17 = pr(127, { step: "go/queue", ci: "none", ticket: "PROJ-17", scope: "here" });
  const model = makeModel({
    tickets: [
      mkTicket("PROJ-9", "review/open", p9),
      mkTicket("PROJ-10", "checks/running", p10),
      mkTicket("PROJ-12", "go/queue", p12),
      mkTicket("PROJ-15", "go/queue", p15),
      mkTicket("PROJ-16", "go/queue", p16),
      mkTicket("PROJ-17", "go/queue", p17),
    ],
    openPullRequests: [p9, p10, p12, p15, p16, p17],
  });

  const drill = (stateId: string) => {
    const patches: any[] = [];
    const root = workflow(model as any, { wn: stateId } as any, ((p: any) => patches.push(p)) as any) as unknown as El;
    const countText = nodeById(root, stateId)!.textContent;
    const pop = root.byClass("w21-spop")[0];
    pop.all().find((e) => e.tag === "button" && e.textContent.includes("Open in Breakdown"))!.click();
    const patch = patches.at(-1);
    const bd = breakdown(model as any, patch, () => {}) as unknown as El;
    const rows = bd.all().filter((e) => e.className.split(" ").includes("w21-cols")).map((e) => e.dataset.ticket).sort();
    return { countText, rows };
  };

  const checksDrill = drill("checks");
  expect(checksDrill.countText).toContain("2 pull requests");
  expect(checksDrill.rows).toEqual(["PROJ-10", "PROJ-12"]);

  const uploadDrill = drill("upload");
  expect(uploadDrill.countText).toContain("3 pull requests");
  expect(uploadDrill.rows).toEqual(["PROJ-16", "PROJ-17", "PROJ-9"]);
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

test("single-argument workflow(model) updates looks and opens details in place", () => {
  const root = workflow(makeModel({ openPullRequests: [pr(42, { ci: "red", step: "checks/failing" })] }) as any) as unknown as El;
  expect(svgNodes(root)).toHaveLength(15);
  nodeById(root, "red-check")!.click();
  expect(root.byClass("w21-spop")).toHaveLength(1);
  expect(root.byClass("w21-spop")[0].textContent).toContain("PR #42");
  const mainBtn = root.all().find((e) => e.tag === "button" && e.textContent.trim() === "Main line")!;
  mainBtn.click();
  expect(svgNodes(root)).toHaveLength(9);
  const wholeBtn = root.all().find((e) => e.tag === "button" && e.textContent.trim() === "Whole chain")!;
  wholeBtn.click();
  expect(svgNodes(root)).toHaveLength(15);
});

test("filters dim states that do not match kind, who or where", () => {
  const byKind = draw({}, { wk: "code" });
  expect(nodeById(byKind, "backlog")!.classList.contains("w21-dim")).toBe(true);
  expect(nodeById(byKind, "finding")!.classList.contains("w21-dim")).toBe(false);

  const byWho = draw({}, { ww: "GitHub Actions" });
  expect(nodeById(byWho, "checks")!.classList.contains("w21-dim")).toBe(false);
  expect(nodeById(byWho, "full-ci")!.classList.contains("w21-dim")).toBe(false);
  expect(nodeById(byWho, "build")!.classList.contains("w21-dim")).toBe(true);
});

test("measured ship time appears only when model.shipped is set", () => {
  expect(draw().byClass("w21-took")).toHaveLength(0);
  const measured = draw({ shipped: { minutes: 25, changes: 12 } });
  expect(measured.byClass("w21-took").map((e) => e.textContent.trim())).toEqual([
    "From upload to merged: typically 25 minutes, over 12 changes merged in the last 24 hours.",
  ]);
});

test("outside text stays plain text and never parses as HTML", () => {
  const evil = "<img src=x onerror=alert(1)>";
  const m = makeModel();
  m.tickets[7].title = evil;
  m.asks[0].text = evil;
  const root = workflow(m as any, { wn: "build" } as any, () => {}) as unknown as El;
  expect(root.textContent).toContain(evil);
  expect(root.all().filter((e) => e.tag === "img")).toEqual([]);
});
