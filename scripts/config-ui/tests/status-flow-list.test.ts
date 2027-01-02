// Promise: the picture of how a change ships is the way it really goes: a step, a workflow or a rule that changes makes this test fail.
import { test, expect } from "bun:test";
import { readFileSync, readdirSync } from "node:fs";
import { join } from "node:path";
import { ENDS, GATES, REQUIRED, STEPS, WORKFLOWS, WRONG, entry } from "../public/status-flow-list.js";
import { STATES } from "../public/status-workflow.js";

const REPO = join(import.meta.dir, "../../.."), FLOWS = ".github/workflows";
type Event = { branches?: string[]; tags?: string[]; workflows?: string[] } | null;
type Flow = { on: Record<string, Event>; jobs: Record<string, { name?: string; needs?: string | string[] }> };
type Place = { at?: string; beside?: string; starts?: string; jobs?: string };
type Row = { n: string[][]; lane?: string[][] };
type Tree = { flows: Record<string, string>; text: (file: string) => string };

const startsOf = (f: Flow) => Object.entries(f.on).map(([event, x]) => {
  const which = event === "push" ? x?.branches ?? x?.tags : event === "workflow_run" ? x?.workflows : undefined;
  return which ? `${event}:${which.join(",")}` : event;
}).join(" ");
const jobsOf = (f: Flow) => Object.entries(f.jobs).map(([id, j]) => (j.needs ? `${id}<${[j.needs].flat().join(",")}` : id)).join(" ");

/** What is wrong with the list against a tree of files. Each line says what to change in the list. */
function faults(tree: Tree): string[] {
  const out: string[] = [], places: Record<string, Place> = WORKFLOWS;
  for (const name of Object.keys(tree.flows)) if (!places[name]) out.push(`${name} has no place in WORKFLOWS`);
  for (const [name, place] of Object.entries(places)) {
    if (!tree.flows[name]) { out.push(`${name} is gone: take it out of WORKFLOWS`); continue; }
    if (place.beside) continue;
    const flow = Bun.YAML.parse(tree.flows[name]) as Flow, starts = startsOf(flow), jobs = jobsOf(flow);
    if (!STEPS.some((s) => s.id === place.at)) out.push(`${name} belongs to a step that does not exist: ${place.at}`);
    if (starts !== place.starts) out.push(`${name} starts another way: ${starts}`);
    if (place.jobs && jobs !== place.jobs) out.push(`${name} has other jobs: ${jobs}`);
  }
  for (const s of STEPS) for (const [file, text] of s.read) if (!tree.text(file).includes(text)) out.push(`${s.id}: ${file} no longer says ${text}`);
  return out;
}
const flows = Object.fromEntries(readdirSync(join(REPO, FLOWS)).filter((f) => /\.ya?ml$/.test(f)).map((f) => [f, readFileSync(join(REPO, FLOWS, f), "utf8")]));
const real: Tree = { flows, text: (file) => readFileSync(join(REPO, file), "utf8") };

test("each workflow has a place, its start and its jobs are the listed ones, and each quoted text still stands", () => {
  expect(faults(real)).toEqual([]);
});

test("a new workflow, a removed one, another start, another job and a lost text are each named", () => {
  const changed = (change: Record<string, string>) => faults({ ...real, flows: { ...flows, ...change } });
  const { "main-full.yml": full, ...rest } = flows;
  expect(changed({ "extra.yml": "on: push\njobs: {}\n" })).toEqual(["extra.yml has no place in WORKFLOWS"]);
  expect(faults({ ...real, flows: rest })).toEqual(["main-full.yml is gone: take it out of WORKFLOWS"]);
  expect(changed({ "main-full.yml": "on:\n  push:\n    branches: [next]\n  schedule: []\njobs:\n  count: {}\n" })).toEqual(["main-full.yml starts another way: push:next schedule"]);
  expect(changed({ "main-full.yml": "on:\n  push:\n    branches: [main]\n  schedule: []\njobs:\n  plan: {}\n  count:\n    needs: plan\n" })).toEqual(["main-full.yml has other jobs: plan count<plan"]);
  expect(faults({ ...real, text: (file) => (file.endsWith("main-full.yml") ? full.replace('"$count" -eq 0', '"$count" -lt 10') : real.text(file)) })).toEqual(['full: .github/workflows/main-full.yml no longer says if [ "$count" -eq 0 ]']);
});

test("each of the seven required checks is a row of the step Checks and the name of a job", () => {
  const rows = (STEPS.find((s) => s.id === "checks")!.ins as Row[]).flatMap((r) => [...r.n, ...(r.lane ?? [])]).map((n) => n[0]);
  expect(Object.keys(REQUIRED)).toHaveLength(7);
  for (const [check, file] of Object.entries(REQUIRED)) {
    const names = Object.entries((Bun.YAML.parse(flows[file]) as Flow).jobs).map(([id, j]) => j.name ?? id);
    expect([check, rows.includes(check), names.includes(check)]).toEqual([check, true, true]);
  }
});

test("each step can be reached and left, and each way back and each end starts and lands at a place that exists", () => {
  const byId = Object.fromEntries(STEPS.map((s) => [s.id, s])), ids = [...STEPS, ...WRONG, ...ENDS].map((x) => x.id);
  expect(new Set(ids).size).toBe(ids.length);
  for (const s of STEPS) expect([s.id, s.ins.length > 0, !!s.out, s === STEPS.at(-1) || !!s.go, s.read.length > 0 || s.fix === 1]).toEqual([s.id, true, true, true, true]);
  for (const w of WRONG) expect([w.id, !!byId[w.at]?.ins[w.row], !!byId[w.to]?.ins[w.toRow ?? 0], !!w.ret]).toEqual([w.id, true, true, true]);
  for (const e of ENDS) expect([e.id, e.from.filter((id) => !byId[id])]).toEqual([e.id, []]);
});

test("each gate stands in the steps, opens a box of the chart and comes in the order of the steps", () => {
  const boxes = STATES.map((s) => s.id);
  for (const g of GATES) {
    expect([g.id, g.rows.filter((r) => !entry(r))]).toEqual([g.id, []]);
    expect([g.id, [g.state, ...(Array.isArray(g.waits) ? [g.waits[0]] : [])].filter((id) => !boxes.includes(id))]).toEqual([g.id, []]);
  }
  const order = GATES.map((g) => STEPS.findIndex((s) => s.id === g.rows[0].split(".")[0]));
  expect(order).toEqual([...order].sort((a, b) => a - b));
});

test("the change is reviewed and judged before it is uploaded, as AGENTS.md says", () => {
  const rules = readFileSync(join(REPO, "AGENTS.md"), "utf8"), ids = STEPS.map((s) => s.id);
  expect(rules.indexOf("Start two sub-agents")).toBeLessThan(rules.indexOf("Push, open the pull request"));
  expect(ids.slice(ids.indexOf("build"), ids.indexOf("merge") + 1)).toEqual(["build", "read", "upload", "checks", "merge"]);
});

test("the chart draws only what the list holds, in the order of the list", () => {
  expect(STATES.filter((s) => !entry(s.at)).map((s) => s.id)).toEqual([]);
  const order = STATES.filter((s) => s.col === 0).sort((a, b) => a.row - b.row).map((s) => STEPS.findIndex((x) => x.id === s.step));
  expect(order).toEqual([...order].sort((a, b) => a - b));
  for (const s of STATES.filter((x) => x.col === 1)) expect([s.id, s.t, s.to]).toEqual([s.id, entry(s.at)!.t, WRONG.find((w) => w.id === s.at)!.to]);
});
