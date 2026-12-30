// Promise: Workflow says nothing about weak spots by itself, and draws what this station's private file brings as plain text.
import { test, expect, beforeAll, afterAll } from "bun:test";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { workflow } from "../public/status-workflow.js";
import fixture from "./fixtures/status-model.json";

const PUBLIC = join(import.meta.dir, "../public");
const chain = JSON.parse(readFileSync(join(PUBLIC, "chain-w21.json"), "utf8"));

class El {
  attrs: Record<string, string> = {};
  dataset: Record<string, string> = {};
  style = { setProperty() {} };
  children: (El | string)[] = [];
  className = "";
  onclick: (() => void) | null = null;
  constructor(public tag: string) {}
  get classList() { return { add: (c: string) => { this.className += ` ${c}`; } }; }
  setAttribute(k: string, v: string) { this.attrs[k] = v; }
  append(...kids: (El | string)[]) { this.children.push(...kids); }
  get textContent(): string { return this.children.map((c) => (typeof c === "string" ? c : c.textContent)).join(""); }
  set textContent(text: string) { this.children = [String(text)]; }
  all(): El[] { return this.children.flatMap((c) => (typeof c === "string" ? [] : [c, ...c.all()])); }
  querySelector(selector: string) { const key = /data-k="([^"]+)"/.exec(selector)![1]; return this.all().find((e) => e.dataset.k === key) ?? null; }
}
const g = globalThis as any, before = { document: g.document, raf: g.requestAnimationFrame };
beforeAll(() => {
  g.document = { createElement: (tag: string) => new El(tag) };
  g.requestAnimationFrame = () => 0;
});
afterAll(() => { g.document = before.document; g.requestAnimationFrame = before.raf; });

const draw = (chainNotes: unknown, ui: object = {}, extra: object = {}): El =>
  workflow({ ...structuredClone(fixture.model), closed: fixture.closed.tickets, chain, chainNotes, ...extra } as any, { wv: "lanes", wn: "s8", ...ui }, () => {}) as any;
const has = (root: El, cls: string) => root.all().filter((e) => e.className.split(" ").includes(cls));

test("without the private file nothing hints at gaps", () => {
  const plain = draw(null);
  for (const empty of [undefined, {}, { legend: {}, marks: {}, sections: [] }]) expect(draw(empty).textContent).toBe(plain.textContent);
  expect(has(plain, "w21-mark")).toEqual([]);
  expect(has(plain, "w21-section")).toEqual([]);
  const said = [plain, ...["built", "lanes"].flatMap((wv) => Object.keys(chain.nodes).map((wn) => draw(null, { wv, wn })))].flatMap((r) => [r.textContent, ...r.all().map((e) => (e as any).title ?? "")]).join("\n");
  const code = ["status-live.js", "status-waves.js", "status-workflow.js", "status-flow.css"].map((f) => readFileSync(join(PUBLIC, f), "utf8")).join("\n");
  for (const text of [said, code]) {
    expect(text).not.toMatch(/\bgaps?\b(?!\s*:)|audit found|rules? (that )?breaks?|held (by(?! another agent)|only)|leaves? when|instructions only|only an instruction|only advises|not (blocked|enforced)|no rule|bypass|lets .{1,30} through|can merge|nothing (stops|checks|wires)|nobody is told|no route|your decision|found a fault|whether code\b|never ticked off|a ticket nobody started|can be closed while|looks like one/i);
  }
});

test("a supplied mark and section are drawn as text", () => {
  const notes = {
    legend: { m1: ["Mark <b>one</b>", "Tip <i>one</i>"] },
    marks: { Building: ["m1"] },
    sections: [{ step: "Building", title: "Title <u>two</u>", rows: [{ mark: "m<s>1</s>", text: "Row <img src=x onerror=alert(1)>" }] }, { step: null, title: "Page <em>three</em>", rows: [{ mark: "", text: "Last" }] }],
  };
  const plain = draw(null), root = draw(notes), card = root.all().find((e) => e.dataset.k === "s8")!;
  expect(card.textContent).toContain("Mark <b>one</b>");
  expect(has(root, "w21-wfsum")[0].textContent).toContain("Mark <b>one</b>");
  const [own, page] = has(root, "w21-section").map((s) => s.textContent);
  expect(own).toBe("Title <u>two</u>m<s>1</s>Row <img src=x onerror=alert(1)>");
  expect(page).toBe("Page <em>three</em>Last");
  expect(new Set(root.all().map((e) => e.tag))).toEqual(new Set(plain.all().map((e) => e.tag)));
});

test("Planned and Being built come from the Jira status of the ticket that adds the step", () => {
  const node = (key?: string) => ({ ...chain, nodes: { ...chain.nodes, z1: { t: "New step", c: "todo", id: null, o: 7, who: [], where: [], back: [], key } } });
  const cls = (c: unknown, extra: object = {}) => draw(null, { wn: "" }, { chain: c, ...extra }).all().find((e) => e.dataset.k === "z1")!.className;
  expect(cls(node())).toContain("w21-k-code");
  expect(cls(node("PROJ-104"))).toContain("w21-k-plan");
  expect(cls(node("PROJ-8"))).toContain("w21-k-wip");
  expect(cls(node("PROJ-13"))).toContain("w21-k-code");
});

test("a planned step is Planned without the private file, and the file brings its ticket and the planned changes", () => {
  const nodes = { ...chain.nodes, p1: { t: "New step", c: "todo", id: null, o: 7, who: [], where: [], back: [], planned: true } };
  const open = (chainNotes: unknown, wn = "p1", changes: object = {}) => draw(chainNotes, { wn }, { chain: { ...chain, nodes, changes } });
  const cls = (root: El) => root.all().find((e) => e.dataset.k === "p1")!.className, said = (root: El) => has(root, "w21-sd")[0].textContent;
  for (const none of [null, {}, { keys: {}, changes: {} }]) {
    expect(cls(open(none))).toContain("w21-k-plan");
    expect(said(open(none))).not.toContain("Open the ticket that adds it");
    expect(said(open(none, "s8"))).not.toContain("would change this step");
  }
  expect(said(open({ keys: { p1: "PROJ-104" } }))).toContain("Open the ticket that adds it");
  expect(cls(open({ keys: { p1: "PROJ-104" } }))).toContain("w21-k-plan");
  expect(cls(open({ keys: { p1: "PROJ-8" } }))).toContain("w21-k-wip");
  expect(cls(open({ keys: { p1: "PROJ-13" } }))).toContain("w21-k-code");
  const planned = (root: El) => has(root, "w21-planned").map((e) => e.textContent);
  expect(planned(open({ changes: { Building: ["PROJ-104", "PROJ-9"] } }, "s8"))).toEqual(["PROJ-104", "PROJ-9"].map((key) => expect.stringContaining(key)));
  expect(planned(open({ keys: {} }, "s8", { Building: ["PROJ-9"] }))).toEqual([expect.stringContaining("PROJ-9")]);
});

test("a step whose record was not read shows a dash and says so when it is opened", () => {
  const stages = (count: number | null) => ({ stages: structuredClone(fixture.model.stages).map((s) => ({ ...s, steps: s.steps.map((x) => (x.id === "todo/held" ? { ...x, count } : x)) })) });
  const said = (count: number | null) => { const root = draw(null, { wn: "x6" }, stages(count)); return [root.all().find((e) => e.dataset.k === "x6")!.textContent, has(root, "w21-sd")[0].textContent]; };
  expect(said(2)[0]).toStartWith("2 tickets");
  expect(said(null)[0]).toStartWith("–");
  expect(said(null)[1]).toContain("Its record could not be read");
  expect(said(0)[1]).not.toContain("could not be read");
});

test("a joined step counts its parts,and what is not read yet is a dash", () => {
  const nodes = { a: { t: "Both", c: "todo", id: "part", o: 1, back: [] }, b: { t: "Owed", c: "done", id: "owedDone", o: 2, back: [] } };
  const text = (closed: unknown) => draw(null, { wn: "" }, { chain: { ...chain, nodes }, closed }).all().filter((e) => e.dataset.k).map((e) => e.textContent);
  expect(text(null)).toEqual(["2 ticketsBoth", "–Owed"]);
  expect(text([{ ...fixture.closed.tickets[0], owed: 1 }])).toEqual(["2 ticketsBoth", "1 ticketOwed"]);
});
