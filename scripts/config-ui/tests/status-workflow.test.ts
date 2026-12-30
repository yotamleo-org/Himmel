// Promise: the Workflow view shows the way a change ships today, marks each open pull request where it stands and names a time only where one was measured.
import { test, expect, beforeAll, afterAll } from "bun:test";
import { workflow } from "../public/status-workflow.js";
import fixture from "./fixtures/status-model.json";

class El {
  attrs: Record<string, string> = {};
  dataset: Record<string, string> = {};
  children: (El | string)[] = [];
  className = "";
  constructor(public tag: string) {}
  setAttribute(k: string, v: string) { this.attrs[k] = v; }
  append(...kids: (El | string)[]) { this.children.push(...kids); }
  get textContent(): string { return this.children.map((c) => (typeof c === "string" ? c : c.textContent)).join(" "); }
  set textContent(text: string) { this.children = [String(text)]; }
  all(): El[] { return this.children.flatMap((c) => (typeof c === "string" ? [] : [c, ...c.all()])); }
}
const g = globalThis as any, before = g.document;
beforeAll(() => { g.document = { createElement: (tag: string) => new El(tag) }; });
afterAll(() => { g.document = before; });

const pr = (number: number, over: object = {}) => ({ repo: "o/n", number, draft: false, step: "checks/running", ci: "running", ticket: null, scope: "unlinked", ...over });
const draw = (over: object = {}): El => workflow({ ...structuredClone(fixture.model), prBase: "https://github.com/o/n", openPullRequests: [], shipped: null, ...over } as any) as any;
const steps = (root: El) => root.all().filter((e) => e.dataset.ship);
const at = (root: El, id: string) => steps(root).find((e) => e.dataset.ship === id)!.all().filter((e) => e.className === "w21-at");

test("the view shows today's steps in order, one sentence each, and nothing of the old way", () => {
  const root = draw();
  expect(steps(root).map((e) => e.dataset.ship)).toEqual(["ticket", "copy", "build", "reader", "repair", "judge", "upload", "checks", "merge"]);
  for (const step of steps(root)) expect(step.all().filter((e) => e.tag === "p")).toHaveLength(1);
  expect(root.textContent).not.toMatch(/\bsign|go signed|checklist|review limit|limit reached|desk|verdict|paper|critic/i);
  expect(root.textContent).toContain("every tenth merge");
});

test("an open pull request is marked at the step where it stands", () => {
  const root = draw({ openPullRequests: [pr(1), pr(2, { ci: "red", step: "checks/failing" }), pr(3, { ci: "green", step: "go/green" }), pr(4, { draft: true }), pr(5, { step: "review/conflict", ci: "green" }), pr(6, { ci: "unknown" })] });
  expect(at(root, "upload").map((e) => e.textContent)).toEqual(["Draft · 1 pull request PR #4"]);
  expect(at(root, "checks").map((e) => e.textContent)).toEqual(["Checks running · 1 pull request PR #1", "A check failed · 1 pull request PR #2", "Clashes with main · 1 pull request PR #5", "Checks not known · 1 pull request PR #6"]);
  expect(at(root, "checks").map((e) => e.dataset.bad ?? "")).toEqual(["", "1", "1", ""]);
  expect(at(root, "merge").map((e) => e.textContent)).toEqual(["Checks passed · 1 pull request PR #3"]);
  expect(root.textContent).toContain("6 open pull requests are marked where they stand now.");
});

test("an unread list is not shown as empty", () => {
  const github = (state: string) => ({ openPullRequests: null, sources: { ...fixture.model.sources, github: { state, stale: false } } });
  expect(draw(github("reading")).textContent).toContain("The open pull requests are still being read.");
  expect(draw(github("error")).textContent).toContain("The open pull requests cannot be read here.");
  expect(draw().textContent).toContain("No pull request is open now.");
});

test("a time stands only where the record measured one", () => {
  const took = (root: El) => steps(root).map((s) => s.all().find((e) => e.className === "w21-took")!.textContent);
  expect(new Set(took(draw()))).toEqual(new Set(["Time today: not measured."]));
  const measured = took(draw({ shipped: { minutes: 25, changes: 12 } }));
  expect(measured.at(-1)).toBe("From upload until Himmel saw it merged: typically 25 minutes, over 12 changes of the last 24 hours.");
  expect(new Set(measured.slice(0, -1))).toEqual(new Set(["Time today: not measured."]));
});
