// Promise: what a followed change went through is only what the state database recorded, each turn once, with its time.
import { test, expect, afterEach } from "bun:test";
import { mkdtempSync, realpathSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { followReader } from "../public/status-follow.js";
import type { PullState } from "../status-db";
import { eventsOf, readFollow } from "../status-follow";
// @ts-ignore the fixture is plain ESM
import { seedStatusDb } from "../../state/tests/status-fixture.mjs";

const dirs: string[] = [];
afterEach(() => { while (dirs.length) rmSync(dirs.pop()!, { recursive: true, force: true }); });
const scratch = () => { const d = mkdtempSync(join(realpathSync(tmpdir()), "follow-")); dirs.push(d); return d; };
const at = (minute: number) => new Date(Date.UTC(2026, 0, 15, 10, minute)).toISOString();
const state = (minute: number, over: Partial<PullState> = {}): PullState => ({ at: at(minute), head: "a", checks: "running", conflict: "no", queued: "no", step: "Checks running", merged_at: "", ...over });
const said = (events: ReturnType<typeof eventsOf>) => events.map((e) => [new Date(e.at).getUTCMinutes(), e.text, e.went ?? ""]);

test("each turn of a pull request is said once, in the order of time", () => {
  const green = { head: "b", checks: "passed" }, main = { ...green, step: "Merged", merged_at: at(19) };
  const states = [state(2), state(5, { checks: "failed" }), state(6, { checks: "failed" }), state(9, { head: "b" }), state(12, green), state(13, { ...green, queued: "yes" }), state(20, main), state(21, main)];
  const gates = [{ at: at(0), gate: "small", head: "a", state: "no" }, { at: at(0), gate: "small", head: "a", state: "yes" }, { at: at(1), gate: "proof", head: "a", state: "yes" }];
  expect(said(eventsOf(at(2), states, gates))).toEqual([
    [0, "Lint and secret scan failed", "still"], [1, "The proof passed", ""], [2, "Uploaded, the pull request is open", ""], [5, "A check is red", "red"],
    [9, "A new version, the checks start again", "new-version"], [12, "All checks are green", ""], [13, "Handed in", ""], [19, "On main", ""],
  ]);
});

test("a red check of a new version and a new clash are said again, a lasting one is not", () => {
  const red = { checks: "failed", conflict: "yes" };
  const states = [state(1, red), state(2, { ...red, head: "b" }), state(3, { head: "b", checks: "failed" }), state(4, { ...red, head: "b" })];
  expect(said(eventsOf("", states, []))).toEqual([
    [1, "A check is red", "red"], [1, "Main changed the same lines", "clash"], [2, "A new version, the checks start again", "new-version"], [2, "A check is red", "red"], [4, "Main changed the same lines", "clash"],
  ]);
});

test("the way is read from the state database of this pull request alone, whatever the case of the repository's name", () => {
  const head = "c".repeat(40);
  const pull = (id: string, number: number, checks: string) => ["row.open", id, { id, type: "pull", data: { repo: "O/n", number, ticket: "PROJ-2", head, step: "Checks running", since: at(3), waits_for: "", hold_reason: "", checks, conflict: "no", queued: "no", merged_at: "" } }, at(3)];
  const gate = (id: string, branch: string) => [["row.open", id, { id, type: "gate", data: { gate: "proof", repo: "O/n", branch, head, seconds: 9 } }, at(4)], ["row.close", id, { id, state: "no" }, at(4)]];
  const { env } = seedStatusDb(scratch(), { events: [pull("p12", 12, "failed"), pull("p13", 13, "passed"), ...gate("g1", "proj-2-review"), ...gate("g2", "proj-3-draft")] });
  expect(readFollow(env, "o/N#12").events!.map((e) => e.text).sort()).toEqual(["A check is red", "The proof failed", "Uploaded, the pull request is open"]);
  for (const other of ["o/n#999", "o/n", ""]) expect(readFollow(env, other)).toEqual({ events: null });
});

test("no database here gives no events and no error", () => {
  expect(readFollow(seedStatusDb(scratch(), { absent: true }).env, "o/n#12")).toEqual({ events: null });
});

test("a late answer of an earlier pick never replaces the newer one, and an answer that breaks off says that it could not be read", async () => {
  const real = globalThis.fetch, answers: ((r: unknown) => void)[] = [];
  const settled = () => new Promise((done) => setImmediate(done));
  let drawn = 0;
  globalThis.fetch = (() => new Promise((done) => { answers.push(done); })) as unknown as typeof fetch;
  try {
    const read = followReader(() => "t", () => { drawn += 1; }), body = (text: string) => ({ ok: true, json: async () => ({ events: [{ text }] }) });
    read("o/n#1");
    read("");
    read("o/n#1");
    answers[1](body("new"));
    await settled();
    answers[0](body("old"));
    await settled();
    expect([read("o/n#1"), drawn]).toEqual([{ events: [{ text: "new" }] }, 1]);
    read("o/n#2");
    answers[2]({ ok: true, json: async () => { throw new Error("cut off"); } });
    await settled();
    expect(read("o/n#2")).toEqual({ events: null });
  } finally { globalThis.fetch = real; }
});
