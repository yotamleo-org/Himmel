// Promise: the committed chain file holds the 55 steps and nothing that says where a rule is weak, and neither does any other committed file of the Status page.
import { test, expect } from "bun:test";
import { existsSync, readdirSync, readFileSync } from "node:fs";
import { join } from "node:path";
import UI from "../public/ui-names.json";

const HERE = join(import.meta.dir, ".."), PUBLIC = join(HERE, "public");
const text = readFileSync(join(PUBLIC, "chain-w21.json"), "utf8");
type Chain = Record<string, any>;
const chain = JSON.parse(text) as Chain;

const NODE = ["t", "c", "id", "o", "who", "where", "back", "why", "planned"], CHART = ["W", "H", "NW", "nodes", "labels", "paths"], CHART_NODE = ["t", "c", "id", "x", "y", "h"];
function extraKeys(c: Chain): string[] {
  const out: string[] = [], only = (at: string, o: object, allowed: string[]) => out.push(...Object.keys(o).filter((k) => !allowed.includes(k)).map((k) => `${at}.${k}`));
  only("file", c, ["nodes", "looks", "inner", "tips", "chart", "changes"]);
  for (const [id, n] of Object.entries(c.nodes)) only(`nodes.${id}`, n as object, NODE);
  only("looks", c.looks, ["all", "main"]);
  only("tips", c.tips, ["steps", "gates"]);
  only("chart", c.chart, CHART);
  for (const n of c.chart.nodes) only(`chart.${n.t}`, n, CHART_NODE);
  const steps = new Set(Object.values(c.nodes).map((n: any) => n.t));
  only("inner", c.inner, [...steps]);
  only("changes", c.changes, []);
  for (const [step, list] of Object.entries(c.inner) as [string, any[]][]) for (const x of list) {
    if (!(x.length === 4 && typeof x[0] === "string" && typeof x[1] === "string" && (x[2] === 0 || x[2] === 1) && typeof x[3] === "string")) out.push(`inner.${step}: ${x[0]}`);
  }
  return out;
}

const WEAK = [
  "only advises", "not blocked", "not enforced", "no rule", "instructions only", "only an instruction", "bypass", "lets [^.]{0,60}? through", "can merge", "nothing stops", "nothing checks", "nobody is told",
  "rules? breaks?", "gaps the", "no route", "nothing wires", "your decision", "a gap", "found a fault", "whether code", "never ticked off", "a ticket nobody started", "can be closed while", "looks like one",
];
const weak = (s: string) => WEAK.filter((p) => new RegExp(`\\b${p}\\b`, "i").test(s.replace(/\s+/g, " ")));

test("the chain has 55 steps and 6 planned changes, each with a name, a stage and links that exist", () => {
  const nodes = Object.entries(chain.nodes) as [string, any][];
  const planned = nodes.filter(([, n]) => n.c === "across");
  expect([nodes.length - planned.length, planned.length]).toEqual([55, 6]);
  expect(planned.every(([, n]) => n.planned === true)).toBe(true);
  expect(text).not.toMatch(/\b[A-Z]{2,}-\d+/);
  expect(nodes.map(([, n]) => n.o)).toEqual(nodes.map((_, i) => i));
  for (const [id, n] of nodes) {
    expect([id, n.t.length > 2, ["todo", "agent", "built", "review", "checks", "go", "done", "across"].includes(n.c)]).toEqual([id, true, true]);
    for (const [to] of n.back) expect([id, to in chain.nodes]).toEqual([id, true]);
    expect([id, typeof (n.why ?? chain.tips.steps[n.id]?.[1])]).toEqual([id, "string"]);
  }
});

test("only the allowed keys", () => {
  expect(extraKeys(chain)).toEqual([]);
  const planted = structuredClone(chain);
  planted.nodes.s8.gap = ["x"];
  planted.chart.nodes[0].bad = 1;
  planted.inner.Building[0] = ["Read the ticket", "agent", "written", 1, "worktree"];
  expect(extraKeys(planted)).toEqual(["nodes.s8.gap", "chart.Backlog.bad", "inner.Building: Read the ticket"]);
});

test("the drawing has no inline style, script or address, and draws every step", () => {
  expect(text).not.toMatch(/style=|<script|javascript:|https?:|data:|\son\w+=|xmlns/i);
  const drawn = (look: string) => [...look.matchAll(/<g class="pele-node[^>]*data-id="(\w+)"/g)].map((m) => m[1]);
  expect(drawn(chain.looks.all).sort()).toEqual(Object.keys(chain.nodes).filter((id) => chain.nodes[id].c !== "across").sort());
  expect(drawn(chain.looks.main).length).toBeGreaterThan(10);
  const rects = (chain.looks.all + chain.looks.main).match(/<rect [^>]*class="pele-r"/g)!;
  expect(rects.length).toBe(drawn(chain.looks.all).length + drawn(chain.looks.main).length);
  expect(chain.looks.all).toMatch(/^<svg class="[^"]*\bpele-root"/);
  expect(chain.looks.main).toMatch(/^<svg class="[^"]*\bpele-root-main"/);
});

test("no committed Status file says that a rule can be missed", () => {
  const files = [join(PUBLIC, "chain-w21.json"), ...readdirSync(PUBLIC).filter((f) => /^status.*\.js$/.test(f)).map((f) => join(PUBLIC, f)), join(PUBLIC, "status.css"), join(PUBLIC, "status-flow.css"), join(HERE, "status-model.ts")];
  expect(files.length).toBeGreaterThan(8);
  for (const f of files) { expect(existsSync(f)).toBe(true); expect([f.slice(HERE.length), weak(readFileSync(f, "utf8").replace(/<\/tspan><tspan[^>]*>/g, " "))]).toEqual([f.slice(HERE.length), []]); }
  expect(weak(JSON.stringify(UI.stepLabels))).toEqual([]);
  expect(weak("An agent can\n merge. The guard lets the change through, and nothing checks it.")).toEqual(["lets [^.]{0,60}? through", "can merge", "nothing checks"]);
  expect(weak("A proof is still owed.")).toEqual([]);
});
