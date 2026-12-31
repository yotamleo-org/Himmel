// Promise: the committed chain file holds only the words other views read, and no committed file of the Status page says where a rule is weak.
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

test("no committed Status file says that a rule can be missed", () => {
  const files = [join(PUBLIC, "chain-w21.json"), ...readdirSync(PUBLIC).filter((f) => /^status.*\.js$/.test(f)).map((f) => join(PUBLIC, f)), join(PUBLIC, "status.css"), join(PUBLIC, "status-flow.css"), join(HERE, "status-model.ts")];
  expect(files.length).toBeGreaterThan(8);
  for (const f of files) { expect(existsSync(f)).toBe(true); expect([f.slice(HERE.length), weak(readFileSync(f, "utf8").replace(/<\/tspan><tspan[^>]*>/g, " "))]).toEqual([f.slice(HERE.length), []]); }
  expect(weak(JSON.stringify(UI.stepLabels))).toEqual([]);
  expect(weak("An agent can\n merge. The guard lets the change through, and nothing checks it.")).toEqual(["lets [^.]{0,60}? through", "can merge", "nothing checks"]);
  expect(weak("A proof is still owed.")).toEqual([]);
});
