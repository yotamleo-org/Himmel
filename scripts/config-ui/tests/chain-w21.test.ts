// Promise: the committed chain file holds only the words other views read, every name of a step, stage or role comes from the one list, and no committed file of the Status page says where a rule is weak.
import { test, expect } from "bun:test";
import { existsSync, readdirSync, readFileSync } from "node:fs";
import { join } from "node:path";
import UI from "../../lib/ui-names.json";

const HERE = join(import.meta.dir, ".."), PUBLIC = join(HERE, "public");
const chain = JSON.parse(readFileSync(join(PUBLIC, "chain-w21.json"), "utf8"));

const WEAK = [
  "only advises", "not blocked", "not enforced", "no rule", "instructions only", "only an instruction", "bypass", "lets [^.]{0,60}? through", "can merge", "nothing stops", "nothing checks", "nobody is told",
  "rules? breaks?", "gaps the", "no route", "nothing wires", "your decision", "a gap", "found a fault", "whether code", "never ticked off", "a ticket nobody started", "can be closed while", "looks like one",
];
const weak = (s: string) => WEAK.filter((p) => new RegExp(`\\b${p}\\b`, "i").test(s.replace(/\s+/g, " ")));

test("the chain file holds the step and gate words and nothing of the old drawing", () => {
  expect(Object.keys(chain)).toEqual(["tips"]);
  expect(Object.keys(chain.tips)).toEqual(["steps", "gates"]);
  expect(Object.keys(chain.tips.steps)).not.toContain("built/limit");
  expect(Object.keys(UI.stepLabels)).not.toContain("built/limit");
});

const ROOT = join(HERE, "..");
/** The drawing of the workflow names its own steps and has its own test. "On hold" is also the state of a pull request. */
const OWN_NAMES = new Set(["status-flow-list.js"]), ALSO_ELSEWHERE = new Set(["On hold"]);
const typedNames = (source: string) => {
  const names = [...Object.values(UI.stageLabels), ...Object.values(UI.stepLabels), ...UI.words.map((w) => w.ui)].filter((n) => n.includes(" ") && !ALSO_ELSEWHERE.has(n));
  return [...new Set(names)].filter((n) => ['"', "'", "`"].some((q) => source.includes(q + n + q) || source.includes(`${q}the ${n}${q}`)));
};

test("the list of names and the meanings have the same steps", () => {
  expect(Object.keys(chain.tips.steps).sort()).toEqual(Object.keys(UI.stepLabels).sort());
  for (const meaning of Object.values(chain.tips.steps)) expect(typeof meaning).toBe("string");
});

test("no page and no report types a name of the list itself", () => {
  const files = [
    ...readdirSync(PUBLIC).filter((f) => /^(status.*\.js|chain-w21\.json)$/.test(f) && !OWN_NAMES.has(f)).map((f) => join(PUBLIC, f)),
    ...readdirSync(HERE).filter((f) => /^status.*\.ts$/.test(f)).map((f) => join(HERE, f)),
    ...readdirSync(join(ROOT, "state")).filter((f) => f.endsWith(".mjs")).map((f) => join(ROOT, "state", f)),
    join(ROOT, "handover/worker-timeline.sh"),
  ];
  expect(files.length).toBeGreaterThan(20);
  expect(files.flatMap((f) => typedNames(readFileSync(f, "utf8")).map((n) => `${f.slice(ROOT.length + 1)}: ${n}`))).toEqual([]);
  expect(typedNames("said: 'Go signed', who: 'the assigned agent'")).toEqual(["Go signed", "assigned agent"]);
});

test("no committed Status file says that a rule can be missed", () => {
  const files = [join(PUBLIC, "chain-w21.json"), ...readdirSync(PUBLIC).filter((f) => /^status.*\.js$/.test(f)).map((f) => join(PUBLIC, f)), join(PUBLIC, "status.css"), join(PUBLIC, "status-flow.css"), join(HERE, "status-model.ts")];
  expect(files.length).toBeGreaterThan(8);
  for (const f of files) { expect(existsSync(f)).toBe(true); expect([f.slice(HERE.length), weak(readFileSync(f, "utf8").replace(/<\/tspan><tspan[^>]*>/g, " "))]).toEqual([f.slice(HERE.length), []]); }
  expect(weak(JSON.stringify(UI.stepLabels))).toEqual([]);
  expect(weak("An agent can\n merge. The guard lets the change through, and nothing checks it.")).toEqual(["lets [^.]{0,60}? through", "can merge", "nothing checks"]);
  expect(weak("A proof is still owed.")).toEqual([]);
});
