// Promise: each answer of a reviewer, a judge or a security reviewer counts once, with its time, and so does each change that was ready to merge: merged or come back, with the cause.
import { test, expect } from "bun:test";
import { mkdtempSync, realpathSync, rmSync } from "node:fs";
import { DatabaseSync } from "node:sqlite";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { closeT3Stores, t3StoreStats } from "../agui/fleet";
import { foundSomething, gateOfTitle, gateTurns, mergeTurns } from "../gate-turns";
// @ts-ignore the fixture is plain ESM
import { noStateDb, seedSources, seedStatusDb } from "../../state/tests/status-fixture.mjs";

test("the first words of a title name the gate, with or without a name in front", () => {
  const of = (...titles: string[]) => titles.map(gateOfTitle);
  expect(of("Reader #12 calendar", "b1-77-reader", "builder-1: read the calendar change", "Code review #12")).toEqual(["review", "review", "review", "review"]);
  expect(of("Judge of #12", "b1-77-judge-recheck", "guard reader #12", "Guard look: hooks", "security review #12")).toEqual(["judge", "judge", "security", "security", "security"]);
  expect(of("Write the calendar", "b1: a judge may say none", "Readiness of the release", "guard against a lost month")).toEqual([null, null, null, null]);
});

test("none is no finding wherever the answer says it, and what is left over holds nothing", () => {
  for (const none of ["none", "**None.**\n\n- What I checked", "I read it all.\n\nnone\n\nleft over: a typo", "Commit `abc`: **none.** All is covered.", "abc — none.", "All is repaired.\nabc reader: none", "No findings: it does what the ticket asks.", "1 old finding is gone.\nabc judge: 0 findings"]) expect([none, foundSomething(none)]).toEqual([none, false]);
  for (const found of ["- a.ts:3: wrong month", "None of the tests covers this.\n1. a.ts:3", "none for the first part\nabc reader: 2 findings", "abc guard reader: findings"]) expect([found, foundSomething(found)]).toEqual([found, true]);
});

const moves = (id: string, ...steps: [number, string, string, string, (string | null)?][]) => steps.map(([minute, head, checks, conflict, state = null]) => (
  { id, repo: "o/n", ts: new Date(minute * 60_000).toISOString(), state, head, checks, conflict, merged: state === "merged" ? new Date(minute * 60_000 - 30_000).toISOString() : "" }));
const said = (list: ReturnType<typeof moves>) => mergeTurns(list).map((a) => [a.failed ? a.cause : "merged", a.seconds]);

test("a ready change is merged or comes back, once for each time it was ready", () => {
  expect(said(moves("p", [0, "a", "running", "no"], [5, "a", "passed", "no"], [10, "a", "passed", "no"], [15, "a", "passed", "yes"], [20, "b", "running", "no"], [25, "b", "passed", "no"], [30, "c", "passed", "no"], [35, "c", "passed", "no", "merged"], [40, "c", "passed", "no"])))
    .toEqual([["conflict", null], ["version", null], ["merged", 270]]);
  expect(said(moves("p", [0, "a", "passed", "no"], [5, "a", "failed", "no"]))).toEqual([["red", null]]);
  expect(said(moves("p", [0, "a", "running", "no"], [5, "a", "failed", "no"], [10, "b", "running", "yes"]))).toEqual([]);
  for (const end of ["closed", "gone"]) expect(said([...moves("p", [0, "a", "passed", "no"]), { id: "p", repo: "o/n", ts: new Date(300_000).toISOString(), state: end, head: null, checks: null, conflict: null, merged: null }])).toEqual([]);
  expect(said(moves("p", [5, "a", "running", "no", "merged"]))).toEqual([["merged", null]]);
});

test("both stores are read for the shown project, a second read counts nothing twice, and a store that is missing costs only its own gates", async () => {
  const dir = mkdtempSync(join(realpathSync(tmpdir()), "gate-turns-")), now = Date.parse("2026-01-15T12:00:00Z"), at = (minutes: number) => new Date(now - minutes * 60_000).toISOString();
  try {
    const pull = { repo: "o/n", number: 30, ticket: "PROJ-1", head: "a", step: "Checks passed", since: at(50), waits_for: "", hold_reason: "", checks: "passed", conflict: "no", queued: "no", merged_at: "" };
    const db = seedStatusDb(dir, { events: [["row.open", "pull-30", { id: "pull-30", type: "pull", data: pull }, at(50)], ["row.set", "pull-30", { id: "pull-30", state: "merged", data: { ...pull, checks: "none", merged_at: at(45) } }, at(44)]] }), src = seedSources(dir);
    const t3 = new DatabaseSync(src.store);
    t3.exec(`CREATE TABLE projection_projects (project_id TEXT PRIMARY KEY, workspace_root TEXT, deleted_at TEXT);
      CREATE TABLE orchestration_v2_projection_subagents (subagent_id TEXT PRIMARY KEY, child_thread_id TEXT, status TEXT, started_at TEXT, completed_at TEXT, payload_json TEXT);
      INSERT INTO projection_projects VALUES ('p', '/repo', NULL), ('q', '/other', NULL)`);
    const review = (id: string, project: string, title: string, minutes: number, result: string, status = "completed") => {
      t3.prepare("INSERT INTO orchestration_v2_projection_threads VALUES (?,?,?,NULL,?,?,NULL,NULL,'{}','worker')").run(id, project, title, at(minutes + 2), at(minutes));
      t3.prepare("INSERT INTO orchestration_v2_projection_subagents VALUES (?,?,?,?,?,?)").run(`s-${id}`, id, status, at(minutes + 2), at(minutes), JSON.stringify({ result }));
    };
    review("r1", "p", "Reader #30", 40, "none");
    review("j1", "p", "Judge #30", 3000, "- a.ts:1: wrong");
    review("j2", "p", "Judge #30", 30, "", "running");
    review("x", "q", "Judge #30", 20, "none");
    review("w", "p", "Write it", 20, "done");
    const store = src.env.T3CODE_HOME, env = { PATH: process.env.PATH, HIMMEL_FLEET_T3_DB_TTL_MS: "0", T3_SEND_PROJECT: "/repo", ...db.env, ...src.env }, read = gateTurns(() => ({ script: join(dir, "a", "b", "fleet.sh"), env: { ...env, ...src.env } }), () => now);
    const reviews = [{ gate: "review", repo: null, at: now - 40 * 60_000, seconds: 120, failed: false }, { gate: "judge", repo: null, at: now - 3000 * 60_000, seconds: 120, failed: true }];
    src.env.T3CODE_HOME = join(dir, "nowhere");
    expect((await read()).map((a) => a.gate)).toEqual(["merge"]);
    src.env.T3CODE_HOME = store;
    expect(await read()).toEqual([...reviews, { gate: "merge", repo: "o/n", at: now - 44 * 60_000, seconds: 300, failed: false }]);
    review("g1", "p", "Guard reader #30", 0, "none");
    expect((await read()).map((a) => a.gate)).toEqual(["review", "judge", "security", "merge"]);
    t3.close();
    const alone = gateTurns(() => ({ script: join(dir, "a", "b", "fleet.sh"), env: { ...env, ...noStateDb(dir) } }), () => now);
    expect((await alone()).map((a) => a.gate).sort()).toEqual(["judge", "review", "security"]);
  } finally {
    closeT3Stores();
    rmSync(dir, { recursive: true, force: true });
  }
});

test("the page's own thread reads no answer of a gate: it stays free while the store is read", async () => {
  const dir = mkdtempSync(join(realpathSync(tmpdir()), "gate-thread-"));
  try {
    const src = seedSources(dir), env = { PATH: process.env.PATH, T3_SEND_PROJECT: "/repo", ...noStateDb(dir), ...src.env };
    closeT3Stores();
    await gateTurns(() => ({ script: join(dir, "a", "b", "fleet.sh"), env }), () => Date.parse("2026-01-15T12:00:00Z"))();
    expect(t3StoreStats(src.store)).toBe(null);
  } finally {
    closeT3Stores();
    rmSync(dir, { recursive: true, force: true });
  }
});
