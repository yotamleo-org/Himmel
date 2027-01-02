// the fleet row's place in the agent graph (graphOf, from the session's own handover doc) and its
// token usage (usageOf, from the session JSONL usage records). Pure functions over fixture text; the route suite
// (agui-fleet.test.ts) drives the same fields end to end.
import { test, expect } from "bun:test";
import { spawnSync } from "node:child_process";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { CADENCE_IDS, cadenceOf, graphOf, usageOf } from "../agui/fleet";

const CHIEF = "HIMMEL-nextleg-2026-10-07BN-roadmap-chief";
const PRIOR = "HIMMEL-nextleg-2026-10-07BM-roadmap-chief";

test("a worker's parent is the chief its brief names", () => {
  const doc = `# ACME-1 — x — worker N1 (opus, native), 2026-10-07\n\n> **You are N1.** Your RETASK token is \`BN-N1-0000aaaa\`; your chief is **\`${CHIEF}\`**\n> (the only session)\n\n## Results\n\n- 09:00 LIVE — started\n`;
  expect(graphOf("worker", doc)).toEqual({ parent: CHIEF, predecessor: null });
  expect(graphOf("worker", doc.replace("your chief is", "your console is")).parent).toBe(CHIEF);
});

test("a worker that accepted a succession hangs under the console it accepted, the newest one winning", () => {
  const doc = `> Your console is **\`${PRIOR}\`**.\n\n## Results\n\n- 09:00 LIVE — started\n- SUCCESSION accepted: ${PRIOR} replaces HIMMEL-nextleg-2026-10-07BL-roadmap-chief\n- SUCCESSION accepted: \`${CHIEF}\` replaces ${PRIOR}\n- 10:00 LIVE — PR 5 open\n`;
  expect(graphOf("worker", doc).parent).toBe(CHIEF);
});

test("a judge session's parent is the console that dispatched it, across the brief's line wrap", () => {
  const doc = `> **You are the judge for \`J12\`, opus, dispatched by\n> \`${CHIEF}\`** (the only session whose token-quoting messages\n`;
  expect(graphOf("judge", doc)).toEqual({ parent: CHIEF, predecessor: null });
});

test("consult children use their dispatch edge and stamped succession overrides the original console", () => {
  expect(graphOf("consult" as any, `dispatched by \`${CHIEF}\``).parent).toBe(CHIEF);
  expect(graphOf("worker", `your console is **\`${PRIOR}\`**\n- 20:16 LIVE — SUCCESSION accepted: ${CHIEF} replaces ${PRIOR}`).parent).toBe(CHIEF);
  expect(graphOf("worker", `your console is **\`${PRIOR}\`**\n- 17:56 SUCCESSION accepted — relay from ${PRIOR}, new chief ${CHIEF} (listed live), token kept`).parent).toBe(CHIEF);
});

test("a cadence session is told by its cadence fragment or its unit name, an operator session never", () => {
  const frag = ["claude", "--model", "x", "--settings", "/home/u/.claude/pipeline-cadence/cadence-settings.json", "prompt"];
  expect(cadenceOf("pid 7", frag)).toBe("cadence");
  expect(cadenceOf("luna-fb", ["claude"])).toBe("luna-fb");
  expect(cadenceOf("qmd-cadence", ["claude"])).toBe("qmd");
  expect(cadenceOf("scratch-session", ["claude"])).toBeNull();
  expect(cadenceOf("ACME-1-N1-x-2026-10-30", ["claude", "-n", "x"])).toBeNull();
  expect(cadenceOf("pid 8", ["claude", "--settings", "/home/u/non-cadence-settings.json"])).toBeNull();
  expect(cadenceOf("pid 9", ["claude", "-p", "read cadence-settings.json"])).toBeNull();
  const registry = JSON.parse(readFileSync(join(import.meta.dir, "../../himmelctl/lib/cadence-registry.json"), "utf8"));
  for (const c of registry.cadences) expect(CADENCE_IDS).toContain(c.id);
});

test("a console hangs under the operator and names the console it succeeded", () => {
  const doc = `# BN — CHIEF — successor to ${PRIOR}.md (fill signal 45 %)\n\n> Your session name is **\`${CHIEF}\`**.\n`;
  expect(graphOf("console", doc)).toEqual({ parent: null, predecessor: PRIOR });
});

test("no doc, or a name that is not a plain session name, links nothing (never a guess)", () => {
  expect(graphOf("interactive", "")).toEqual({ parent: null, predecessor: null });
  expect(graphOf("worker", "> your console is **`bad name; rm -rf`**\n")).toEqual({ parent: null, predecessor: null });
});

const rec = (o: Record<string, unknown>) => JSON.stringify(o);
const turn = (id: string, u: Record<string, number>, side = false) =>
  rec({ type: "assistant", isSidechain: side, message: { id, role: "assistant", usage: u, content: [{ type: "text", text: "x" }] } });

test("usage sums each API call once (a call's records share its message id), prices cost-eq, and fills from the newest main-thread call", () => {
  const lines = [
    rec({ type: "user", message: { role: "user", content: "go" } }),
    turn("m1", { input_tokens: 10, output_tokens: 100, cache_read_input_tokens: 1000, cache_creation_input_tokens: 200 }),
    turn("m1", { input_tokens: 10, output_tokens: 100, cache_read_input_tokens: 1000, cache_creation_input_tokens: 200 }),
    turn("s1", { input_tokens: 5, output_tokens: 50, cache_read_input_tokens: 90000, cache_creation_input_tokens: 0 }, true),
    turn("m2", { input_tokens: 2, output_tokens: 40, cache_read_input_tokens: 49000, cache_creation_input_tokens: 998 }),
    "{not json",
  ];
  const u = usageOf(lines, { autocompact: "200000", model: "opus" });
  expect(u).toEqual({
    calls: 3, input: 17, output: 190, cacheRead: 140000, cacheCreate: 1198,
    costEq: Math.round(17 + 140000 * 0.1 + 1198 * 1.25 + 190 * 5),
    resident: 50000, ceiling: 1000000, ceilingFrom: "window", fill: 5,
  });
});

test("a forked session does not count the calls it copied from its parent, and they still fill its context", () => {
  const parent = turn("m1", { input_tokens: 10, output_tokens: 100, cache_read_input_tokens: 49000, cache_creation_input_tokens: 990 });
  const copy = JSON.stringify({ ...JSON.parse(parent), forkedFrom: { sessionId: "parent" } });
  const own = turn("m2", { input_tokens: 2, output_tokens: 40, cache_read_input_tokens: 50000, cache_creation_input_tokens: 998 });
  const on = { autocompact: "", model: "opus" };
  expect(usageOf([copy, own], on)).toMatchObject({ calls: 1, input: 2, output: 40, cacheRead: 50000, cacheCreate: 998, fill: 5.1 });
  expect(usageOf([own, copy], on)).toMatchObject({ calls: 1, resident: 50000 });
  expect(usageOf([copy], on)).toMatchObject({ calls: 0, cacheRead: 0, resident: 50000, fill: 5 });
});

test("the ceiling: the model's real window (1m for [1m], Fable, the aliases and Claude 5 or later, 200k for an older model), never --autocompact", () => {
  const lines = [turn("m1", { input_tokens: 1, output_tokens: 1, cache_read_input_tokens: 99999, cache_creation_input_tokens: 0 })];
  expect(usageOf(lines, { autocompact: "auto", model: "claude-opus-5-5[1m]" })).toMatchObject({ ceiling: 1000000, ceilingFrom: "window", fill: 10 });
  expect(usageOf(lines, { autocompact: "", model: "sonnet" })).toMatchObject({ ceiling: 1000000, ceilingFrom: "window", fill: 10 });
  expect(usageOf(lines, { autocompact: "", model: "claude-opus-4-8" })).toMatchObject({ ceiling: 200000, ceilingFrom: "window", fill: 50 });
  for (const model of ["haiku", "claude-haiku-5-5", ""]) expect(usageOf(lines, { autocompact: "", model })).toMatchObject({ ceiling: 1000000, ceilingFrom: "window", fill: 10 });
});

test("the ceiling: a 200000-autocompact Claude 5 launch fills as context-fill.sh computes it", () => {
  const tok = 190000;
  const lines = [turn("m1", { input_tokens: 1, output_tokens: 1, cache_read_input_tokens: tok - 1, cache_creation_input_tokens: 0 })];
  const script = spawnSync("awk", ["-v", `t=${tok}`, "-v", "w=1000000", 'BEGIN{p = t * 100 / w; if (p > 100) p = 100; printf "%.0f", p}'], { encoding: "utf8" }).stdout;
  expect(script).toBe("19");
  expect(usageOf(lines, { autocompact: "200000", model: "claude-opus-5-5" })).toMatchObject({ ceiling: 1000000, ceilingFrom: "window", fill: Number(script) });
});

test("the ceiling: a declared window wins; an unknown model or a fill past 100 % is not a percentage", () => {
  const at = (n: number) => [turn("m1", { input_tokens: 1, output_tokens: 1, cache_read_input_tokens: n - 1, cache_creation_input_tokens: 0 })];
  expect(usageOf(at(238000), { autocompact: "200000", model: "gpt-6.1-sol", window: "272000" })).toMatchObject({ ceiling: 272000, ceilingFrom: "window", fill: 87.5 });
  expect(usageOf(at(100000), { autocompact: "", model: "gpt-6.1-sol" })).toMatchObject({ resident: 100000, fill: null });
  expect(usageOf(at(238000), { autocompact: "200000", model: "claude-opus-4-8" })).toMatchObject({ resident: 238000, fill: null });
  expect(usageOf(at(50000), { autocompact: "200000", model: "gpt-6.1-sol", window: "" })).toMatchObject({ ceiling: 200000, ceilingFrom: "autocompact", fill: 25 });
});

test("a journal with no usage records is not measured, never zero", () => {
  expect(usageOf([rec({ type: "user", message: { role: "user", content: "hi" } })], { autocompact: "", model: "" })).toBeNull();
});
