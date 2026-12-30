import assert from "node:assert/strict";
import { describe, it } from "node:test";
import type { Item, Judge } from "../src/land/build.js";
import { createJudge, damage, isSteering } from "../src/land/hold.js";
import type { Landed } from "../src/land/record.js";
import type { SecretScan } from "../src/write-policy.js";
import { plantedToken } from "./helpers.js";
import { request, stamped } from "./land-helpers.js";

const scan: SecretScan = { newFindings: async (oldText, newText) => (newText.includes(plantedToken()) && !oldText.includes(plantedToken()) ? ["rule"] : []) };

const body = (from: number, to: number, tag = "line"): string => Array.from({ length: to - from }, (_, i) => `${tag} ${String(from + i).padStart(4, "0")} ${"x".repeat(90)}`).join("\n");
const note = (...parts: string[]): string => stamped(`${parts.filter(Boolean).join("\n")}\n`);
const FULL = note(body(0, 100));
const lost = (share: number, text = FULL): string => {
  const lines = text.split("\n");
  const at = lines.findIndex((l) => l.startsWith("line "));
  lines.splice(at, share);
  return lines.join("\n");
};

interface Step {
  path?: string;
  from?: string | null;
  before: string | null;
  after: string;
  mode?: Item["mode"];
}

const itemOf = (s: Step): Item => ({
  request: request({ path: s.path ?? "a.md", from: s.from ?? null, result: s.after, action: s.from ? "move" : s.before === null ? "create" : "change" }),
  mode: s.mode ?? "go",
  reason: null,
});

const fresh = (history: readonly Landed[] = [], clippingsOpen = false): Judge => createJudge(history, scan, { clippingsOpen })();
const ask = (judge: Judge, s: Step) => judge(itemOf(s), s.before, s.after);
const stateOf = async (judge: Judge, s: Step): Promise<string> => (await ask(judge, s))?.state ?? "lands";

const past = (s: Step, at = Date.now(), yes = false): Landed => ({ requestId: "p", at, path: s.path ?? "a.md", from: s.from ?? null, before: s.before, after: s.after, yes });

async function both(steps: Step[]): Promise<string[][]> {
  const within = fresh();
  const one: string[] = [];
  for (const s of steps) one.push(await stateOf(within, s));
  const history: Landed[] = [];
  const through: string[] = [];
  for (const s of steps) {
    const state = await stateOf(fresh(history), s);
    through.push(state);
    if (state === "lands") history.push(past(s));
  }
  return [one, through];
}

describe("held files", () => {
  it("names what steers agents, in any folder and case", () => {
    for (const path of ["CLAUDE.md", "sub/claude.md", "x/_CLAUDE.md", "Agents.md", "g/GEMINI.md", "grok.md", "hermes.md", "a/Skill.md", "SOUL.md", "memory.md", "CLAUDE.local.md", "AGENTS.override.md", "sub/claude.LOCAL.md", "sub/_agents.md", "hot.md", "Index.md", "log.md", "\u017foul.md", "a/\u017fkill.md", "agent\u017f.md"]) assert.equal(isSteering(path), true, path);
    for (const path of ["claudette.md", "30-Resources/claude/x.md", "sub/hot.md", "sub/index.md", "sub/log.md"]) assert.equal(isSteering(path), false, path);
  });

  it("holds them at either end of a move, and Clippings until it is opened", async () => {
    assert.equal(await stateOf(fresh(), { path: "b.md", from: "AGENTS.md", before: FULL, after: FULL }), "held");
    assert.equal(await stateOf(fresh(), { path: "AGENTS.md", from: "b.md", before: FULL, after: FULL }), "held");
    const clip: Step = { path: "Clippings/x.md", before: null, after: note("clip") };
    assert.equal(await stateOf(fresh(), clip), "held");
    assert.equal(await stateOf(fresh([], true), clip), "lands");
  });
});

describe("damage of one write", () => {
  it("passes 29 percent, holds 31, junk of equal length and one long line", async () => {
    assert.equal(await stateOf(fresh(), { before: FULL, after: lost(29) }), "lands");
    assert.equal(await stateOf(fresh(), { before: FULL, after: lost(31) }), "held");
    assert.equal(await stateOf(fresh(), { before: FULL, after: note(body(0, 100, "junk")) }), "held");
    const long = note("y".repeat(5000));
    assert.equal(await stateOf(fresh(), { before: long, after: note("z".repeat(5000)) }), "held");
  });

  it("passes 499 characters and holds an emptied note", async () => {
    assert.ok(damage("x".repeat(499), "").characters === 499);
    assert.equal(await stateOf(fresh(), { before: note("y".repeat(499)), after: note("z") }), "lands");
    assert.equal(await stateOf(fresh(), { before: note("short"), after: stamped("") }), "held");
  });
});

describe("damage over several writes", () => {
  it("holds the third write of 15 percent, in one run and through the history", async () => {
    const steps = [{ before: FULL, after: lost(15) }, { before: lost(15), after: lost(30) }, { before: lost(30), after: lost(45) }];
    for (const states of await both(steps)) assert.deepEqual(states, ["lands", "lands", "held"]);
  });

  it("follows a note through moves", async () => {
    const junk = note("junk");
    const rewritten = await both([{ path: "b.md", from: "a.md", before: FULL, after: FULL }, { path: "b.md", before: FULL, after: junk }]);
    const replaced = await both([{ path: "b.md", from: "a.md", before: FULL, after: FULL }, { path: "a.md", before: null, after: junk }]);
    const cased = await both([{ path: "b.md", from: "a.md", before: FULL, after: FULL }, { path: "A.md", before: null, after: junk }]);
    const movedOnto = await both([{ path: "b.md", from: "a.md", before: FULL, after: FULL }, { path: "a.md", from: "s.md", before: junk, after: junk }]);
    for (const states of [...rewritten, ...replaced, ...cased, ...movedOnto]) assert.deepEqual(states, ["lands", "held"]);
  });

  it("starts afresh from an approved text and from a text someone else wrote", async () => {
    const small = lost(31).replace("line 0050", "line XXXX");
    assert.equal(await stateOf(fresh([past({ before: FULL, after: lost(31) }, Date.now(), true)]), { before: lost(31), after: small }), "lands");
    const rewritten = note(body(200, 300));
    assert.equal(await stateOf(fresh([past({ before: FULL, after: lost(1) })]), { before: rewritten, after: rewritten.replace("line 0250", "line XXXX") }), "lands");
    const added = note(body(0, 100), body(500, 600));
    const touched = added.replace("line 0500", "line XXXX");
    const history = [past({ before: FULL, after: lost(1) }), past({ before: added, after: touched })];
    assert.equal(await stateOf(fresh(history), { before: touched, after: FULL }), "held");
  });

  it("counts the loss from before an earlier write of the day", async () => {
    const second = lost(29, lost(29));
    const third = lost(29, second);
    const history = [past({ before: lost(29), after: second }, Date.now() - 2 * 3600_000)];
    assert.equal(await stateOf(fresh(history), { before: second, after: third }), "held");
  });
});

describe("volume and the other checks", () => {
  const made = (i: number): Landed => past({ path: `n${i}.md`, before: null, after: note(`n${i}`) });
  const changed = (i: number): Step => ({ path: `n${i}.md`, before: note("a"), after: note("b") });

  it("holds the 201st write", async () => {
    const history = Array.from({ length: 199 }, (_, i) => made(i));
    const judge = fresh(history);
    assert.equal(await stateOf(judge, { path: "one.md", before: null, after: note("x") }), "lands");
    assert.equal(await stateOf(judge, { path: "two.md", before: null, after: note("x") }), "held");
  });

  it("holds the 41st changed or moved note, and counts no new note", async () => {
    const judge = fresh(Array.from({ length: 60 }, (_, i) => made(100 + i)));
    for (let i = 0; i < 40; i++) assert.equal(await stateOf(judge, changed(i)), "lands", String(i));
    assert.equal(await stateOf(judge, changed(0)), "lands");
    assert.equal(await stateOf(judge, changed(40)), "held");
    assert.equal(await stateOf(judge, { path: "m.md", from: "n41.md", before: note("a"), after: note("a") }), "held");
  });

  it("lets an approved write past the held rules and still refuses a secret", async () => {
    assert.equal(await stateOf(fresh(), { path: "AGENTS.md", before: FULL, after: note("x"), mode: "approved" }), "lands");
    assert.equal(await stateOf(fresh(), { before: note("a"), after: note(plantedToken()), mode: "approved" }), "refused");
    assert.equal(await stateOf(fresh(), { before: note("a"), after: note("a\u001bb"), mode: "approved" }), "refused");
    assert.equal(await stateOf(fresh(), { before: note("a"), after: "no stamp\n", mode: "approved" }), "refused");
  });
});
