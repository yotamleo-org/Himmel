// Promise: the Status page reads the state database read-only, in one snapshot, and only at a path the state store allows.
import { test, expect, afterEach } from "bun:test";
import { createHash } from "node:crypto";
import { execFileSync } from "node:child_process";
import { chmodSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, rmSync, statSync, writeFileSync } from "node:fs";
import { tmpdir, userInfo } from "node:os";
import { join } from "node:path";
import { factsOf, readDbFacts } from "../status-db";
import { buildStatus } from "../status-model";
import { createStatusReader } from "../status-reader";
import type { Src, SrcId } from "../status-types";
import { openReader, openWriter, transact } from "../../state/db.mjs";
// @ts-ignore the fixture is plain ESM
import { addEvents, addVerdictPapers, HEAD, seedStatusDb } from "../../state/tests/status-fixture.mjs";

const dirs: string[] = [];
afterEach(() => { while (dirs.length) rmSync(dirs.pop()!, { recursive: true, force: true }); });
const scratch = () => { const d = mkdtempSync(join(realpathSync(tmpdir()), "status-")); dirs.push(d); return d; };
const seed = (o: Record<string, unknown> = {}) => seedStatusDb(scratch(), o);
const sha = (f: string) => createHash("sha256").update(readFileSync(f)).digest("hex");

test("a populated database gives its tickets, open pull requests, holds", () => {
  const now = new Date("2026-12-21T12:00:00Z"), f = readDbFacts(seed({ now }).env);
  expect(f).toMatchObject({ enabled: true, lastIngest: now.toISOString(), queue: [] });
  expect(f.tickets.map((t) => [t.key, t.state])).toEqual([["PROJ-1", "live"], ["PROJ-2", "live"], ["PROJ-3", "live"], ["PROJ-4", "IDLE-HELD"], ["PROJ-5", "wrapped"], ["PROJ-6", "parked"], ["PROJ-7", "none"]]);
  expect(f.prs).toEqual([
    { repo: "o/n", number: 12, ticket: "PROJ-2", branch: "proj-2-review", author: "human", head: HEAD, draft: false }, { repo: "o/n", number: 13, ticket: "PROJ-3", branch: "proj-3-draft", author: "human", head: "", draft: true },
    { repo: "o/n", number: 14, ticket: null, branch: "stray-branch-no-ticket", author: "human", head: "", draft: false },
  ]);
  expect(f.holds).toEqual([{ ticket: "PROJ-4", kind: "operator", reviewBy: "2026-12-22T12:00:00.000Z" }, { ticket: "PROJ-6", kind: "chain-order", reviewBy: "2026-12-20T12:00:00.000Z" }]);
});

function takeOrder(text: string) {
  const base = join(userInfo().homedir, "himmel_tmp");
  mkdirSync(base, { recursive: true, mode: 0o700 });
  const dir = mkdtempSync(join(base, "order-"));
  dirs.push(dir);
  const { env, root } = seedStatusDb(dir), file = join(dir, "order.md");
  writeFileSync(join(dir, "work-import.json"), JSON.stringify({ order: "order.md" }));
  writeFileSync(file, text);
  const lines = (...args: string[]) => execFileSync("node", [join(import.meta.dir, "../../state/lines.mjs"), ...args, "--by", "chief"], { env: { PATH: process.env.PATH, ...env } });
  lines("cutover", dir, "--owner", "desk");
  return { env, root, file, lines, dir };
}

test("the chief can end a wait and change owner without moving a ranked line", () => {
  const { env, lines } = takeOrder("### In front\n| What | Runs or waits |\n|---|---|\n| Bind | waits forever |\n| Print | waits for paper |\n### Behind\n| What |\n|---|\n| Mail |\n");
  const work = () => readDbFacts(env).rows.filter((r) => r.type === "work");
  const [bind, print] = work();
  expect(print).toMatchObject({ state: "waiting", owner: "desk", body: { text: "Print", waits: "paper", place: 2 } });
  lines("state", print.id, "Print it", "--runs", "now", "--owner", "mcp:printer");
  expect(work()[1]).toMatchObject({ id: print.id, state: "running", owner: "mcp:printer", body: { next: "Print it", waits: "", place: 2 } });
  expect(bind.body.waits).toBe("forever");
});

test("a line set to a typed wait shows as waiting for it", () => {
  const { env, lines } = takeOrder("### In front\n| What |\n|---|\n| Bind |\n| Print |\n### Behind\n| What |\n|---|\n| Mail |\n");
  const work = () => readDbFacts(env).rows.filter((r) => r.type === "work");
  const [bind, print] = work();
  lines("state", bind.id, "Bind it", "--runs", "merged:PROJ-1");
  lines("state", print.id, "Print it", "--runs", "word:operator");
  expect(work().slice(0, 2).map((r) => [r.state, r.body.waits])).toEqual([["waiting", "merged:PROJ-1"], ["waiting", "word:operator"]]);
});

test("an order in the database keeps the word a chief wrote before the state sentence", () => {
  const { env } = takeOrder("### In front\n| What | State | Owner |\n|---|---|---|\n| Bind | MERGING: two checks left | printer |\n| Print | NOBODY: not begun | - |\n### Behind\n| What |\n|---|\n| Mail |\n");
  const [bind, print] = readDbFacts(env).rows.filter((r) => r.type === "work");
  expect(bind).toMatchObject({ state: "running", owner: "printer", body: { next: "two checks left", stage: "merging" } });
  expect(print).toMatchObject({ state: "open", owner: null, body: { next: "not begun", stage: "nobody" } });
});

test("a broken file after rollback hides only the order until the file is repaired", () => {
  const { env, root, file, lines, dir } = takeOrder("### In front\n| What |\n|---|\n| Print |\n### Behind\n| What |\n|---|\n| Bind |\n");
  lines("rollback", dir);
  const text = readFileSync(file, "utf8");
  const before = readDbFacts(env);
  expect(before.rows.filter((r) => r.type === "line")).toHaveLength(2);
  expect(before.orderLog).toBeNull();
  writeFileSync(file, text.replace("| 1 | Print", "| 0 | Print"));
  const broken = readDbFacts(env);
  expect(broken.rows).toEqual([]);
  expect(broken.tickets).toEqual(before.tickets);
  expect(broken.prs).toEqual(before.prs);
  expect(broken.holds).toEqual(before.holds);
  writeFileSync(file, text);
  expect(readDbFacts(env).rows).toEqual(before.rows);
  const pointer = join(root, "chief-order.json"), saved = readFileSync(pointer);
  rmSync(pointer);
  for (const damaged of [false, true]) {
    if (damaged) writeFileSync(pointer, "{}", { mode: 0o600 });
    const facts = readDbFacts(env);
    expect(facts.orderUnread).toBe(true);
    expect(facts.rows).toEqual([]);
    expect(facts.tickets).toEqual(before.tickets);
    expect(facts.prs).toEqual(before.prs);
    expect(facts.holds).toEqual(before.holds);
  }
  writeFileSync(pointer, saved);
  expect(readDbFacts(env).rows).toEqual(before.rows);
});

test("a cutover that stopped before its source row hides only the order", () => {
  const { env, root } = seed();
  const before = readDbFacts(env);
  writeFileSync(join(root, "chief-order.json"), "{}", { mode: 0o600 });
  const facts = readDbFacts(env);
  expect(facts.orderUnread).toBe(true);
  expect(facts.tickets).toEqual(before.tickets);
  expect(facts.prs).toEqual(before.prs);
  expect(facts.holds).toEqual(before.holds);
});

test("a pointer with a mode the store refuses still says that the order cannot be read", async () => {
  const { env, root } = seed(), pointer = join(root, "chief-order.json");
  writeFileSync(pointer, "{}");
  chmodSync(pointer, 0o644);
  const reader = createStatusReader({ env, senv: () => env, repo: env.HOME, now: () => Date.now(), redact: (s) => s });
  expect((await reader.read()).order).toEqual({ title: "The order of work", rows: [], unread: true });
});

test("the answers of the gates come from the last seven days, and a gate without a yes or no counts neither way", () => {
  const at = (days: number) => new Date(Date.now() - days * 86_400_000).toISOString();
  const answer = (id: string, state: string, days: number, seconds: number) => [
    ["row.open", id, { id, type: "gate", data: { gate: "small", repo: "o/n", branch: "feat/x", head: "a".repeat(40), seconds, ...(state === "no" ? { cause: "lint" } : {}) } }, at(days)], ["row.close", id, { id, state }, at(days)],
  ];
  const { env } = seed({ events: [...answer("g-1", "yes", 8, 1), ...answer("g-2", "no", 6, 2), ...answer("g-3", "none", 1, 3), ...answer("g-4", "yes", 1, 4)] });
  const near = (days: number) => expect.closeTo(Date.now() - days * 86_400_000, -5);
  expect(readDbFacts(env).gates).toEqual([{ gate: "small", repo: "o/n", failed: true, seconds: 2, at: near(6), cause: "lint" }, { gate: "small", repo: "o/n", failed: false, seconds: 4, at: near(1) }]);
});

test("the open work rows come with their owner, and a database without the rows table has none", () => {
  const f = readDbFacts(seed({ work: true }).env), of = (type: string) => f.rows.filter((r) => r.type === type).map((r) => [r.body.text, r.state]);
  expect(of("work")).toEqual([["Draw the month faster", "running"], ["Import events from a phone", "waiting"], ["Print the calendar", "open"], ["Mail the weekly report", "running"], ["Cheaper checks", "running"]]);
  expect(of("list").map(([text]) => text)).toEqual(["ledger", "needs", "order"]);
  expect(f.rows[0].owner).toBeNull();
  const log: string[] = [];
  expect(factsOf(fake(EMPTY, log)).rows).toEqual([]);
  expect(log.some((s) => s.includes("FROM rows"))).toBe(false);
});

test("a go counts only while no step but a recording follows it on a head, a held number only while its list is active", () => {
  const dir = scratch(), s = seedStatusDb(dir, {}), step = (number: number, head_sha: string, name: string) => ["pr.go_step", "PROJ-2", { number, head_sha, step: name }];
  addEvents(dir, ({ pr }: any) => [
    ...["ready", "go-signed", "recorded"].map((name) => step(12, HEAD, name)), step(13, HEAD, "go-signed"), step(13, HEAD, "judge"),
    ["queue.doc", "old.md", { doc: "old.md", repo: "o/n", state: "active" }], ["queue.held", "old.md", { doc: "old.md", name: "13" }], ["queue.doc", "old.md", { doc: "old.md", repo: "o/n", state: "retired" }],
    ["pr.seen", "o/n#16", pr("o/n", 16, "proj-1-done")], ["pr.gone", "o/n#16", { repo: "o/n", number: 16 }],
  ]);
  const f = readDbFacts(s.env);
  expect([f.signed, f.parked, f.gone]).toEqual([[{ pr: 12, head: HEAD }], [{ repo: "o/n", name: "77", since: expect.any(String) }], [{ repo: "o/n", branch: "proj-1-done", number: 16, created: expect.any(String) }]]);
});

test("a database that is switched off says so, and a missing one is an error the reader can name", () => {
  expect(readDbFacts(seed({ populated: false, enabled: false }).env)).toMatchObject({ enabled: false, tickets: [], lastIngest: null });
  expect(() => readDbFacts(seed({ absent: true }).env)).toThrow(/no database/);
});

test("the goal, the lines and each write that moved one come from the same read", () => {
  const f = readDbFacts(seed({ work: true, top: true }).env), last = f.orderLog.at(-1)!;
  expect(f.rows.filter((r) => r.type === "heading").map((r) => r.body.text)).toEqual(["Get the calendar onto everybody's phone"]);
  expect(f.rows.filter((r) => r.type === "line").map((r) => r.state).sort()).toEqual(["behind", "behind", "front", "front", "front", "front", "parked"]);
  expect([last.why, last.changes.length, last.changes[0].after.rank]).toEqual(["phones first", 4, 1]);
  expect(readDbFacts(seed({ work: true }).env).orderLog).toEqual([]);
});

test("a database path outside the scratch root is refused through env too", () => {
  const s = seed(), other = seed();
  expect(readDbFacts(s.env).tickets).toHaveLength(7);
  expect(() => readDbFacts({ ...other.env, HOME: s.env.HOME, HIMMEL_TMP_ROOT: s.env.HIMMEL_TMP_ROOT })).toThrow();
  const link = join(scratch(), "inner");
  mkdirSync(link);
  expect(() => readDbFacts({ ...s.env, HIMMEL_TMP_ROOT: link })).toThrow();
});

test("reading changes nothing: the database bytes and time are the same after a read", () => {
  const s = seed(), before = { sha: sha(s.dbPath), mtime: statSync(s.dbPath).mtimeMs };
  for (let i = 0; i < 3; i++) readDbFacts(s.env);
  expect({ sha: sha(s.dbPath), mtime: statSync(s.dbPath).mtimeMs }).toEqual(before);
});

type Rows = Record<string, any[]>;
const EMPTY: Rows = { sqlite_master: [], meta: [{ value: "1" }], ingest_runs: [], tickets: [], prs: [], merge_queue: [], ticket_holds: [], slices: [], v_partial_merges: [], events: [], queue_holds: [] };
const fake = (rows: Rows, log: string[] = []) => ({
  prepare: (sql: string) => ({ all: () => { log.push(sql); const t = /FROM (\w+)/.exec(sql)![1]; if (!(t in rows)) throw new Error(`no such table: ${t}`); return rows[t]; } }),
  exec: (sql: string) => { log.push(sql); },
  close() {},
});

test("the read is one snapshot: a read transaction opens before the first query and is closed after, also when a table cannot be read", () => {
  const log: string[] = [];
  factsOf(fake(EMPTY, log));
  expect([log[0], log.at(-1), log.slice(1, -1).every((s) => s.startsWith("SELECT"))]).toEqual(["BEGIN", "ROLLBACK", true]);
  const { tickets: _gone, ...broken } = EMPTY, after: string[] = [];
  expect(() => factsOf(fake(broken, after))).toThrow(/no such table/);
  expect(after.at(-1)).toBe("ROLLBACK");
});

test("a failed ingest does not make the data fresh, and only an open row is asked for", () => {
  const log: string[] = [];
  factsOf(fake(EMPTY, log));
  const of = (table: string) => log.find((s) => s.includes(`FROM ${table}`))!;
  expect(of("ingest_runs")).toContain("outcome = 'complete'");
  expect(of("prs")).toContain("gh_state = 'open'");
  expect(of("ticket_holds")).toContain("released_event IS NULL");
  expect(of("slices")).toContain("state = 'open'");
});

test("readDbFacts returns active verdicts for GitHub PRs not yet in the local prs table and buildStatus matches them per reviewer role", () => {
  const dir = scratch();
  const s = seedStatusDb(dir);
  const head99 = "c".repeat(40);
  const head100 = "d".repeat(40);
  const papers = join(dir, "papers");
  const writePaper = (qid: string, name: string, lines: string[]) => {
    const qdir = join(papers, qid);
    mkdirSync(qdir, { recursive: true });
    const file = join(qdir, `${name}.md`);
    writeFileSync(file, lines.join("\n") + "\n");
    return file;
  };
  const p99Reader = writePaper("r99", "reader", [
    "# VERDICT r99 - reader", "", "written-at: 2026-12-21T10:00:00Z", "",
    "## Verdict", "", `**NO-GO** for head \`${head99}\`.`, "",
    "pr: 99", "repo: o/himmel", "branch: feat/proj-99", "nogo-cause: missing guard",
  ]);
  const p99Judge = writePaper("j99", "judge", [
    "# VERDICT j99 - judge", "", "written-at: 2026-12-21T11:00:00Z", "",
    "## Verdict", "", `**GO** for head \`${head99}\`.`, "",
    "pr: 99", "repo: o/himmel", "branch: feat/proj-99",
  ]);
  const p100Reader = writePaper("r100", "reader", [
    "# VERDICT r100 - reader", "", "written-at: 2026-12-21T11:00:00Z", "",
    "## Verdict", "", `**NO-GO** for head \`${head100}\`.`, "",
    "repo: o/himmel", "branch: feat/proj-100", "nogo-cause: missing test",
  ]);
  addVerdictPapers(dir, [p99Reader, p99Judge, p100Reader]);
  const t3File = join(dir, "t3-verdicts.sqlite");
  execFileSync("node", ["-e", `
    const { DatabaseSync } = require("node:sqlite");
    const db = new DatabaseSync(process.argv[1]);
    db.exec("CREATE TABLE orchestration_v2_projection_threads(thread_id TEXT PRIMARY KEY, title TEXT, updated_at TEXT, payload_json TEXT); CREATE TABLE orchestration_v2_projection_turn_items(thread_id TEXT, ordinal INTEGER, type TEXT, updated_at TEXT, payload_json TEXT)");
    const put = (id, title, at, text) => {
      db.prepare("INSERT INTO orchestration_v2_projection_threads VALUES (?,?,?,?)").run(id, title, at, JSON.stringify({ lineage: { relationshipToParent: "subagent" }, settledAt: at, modelSelection: { model: "gpt-6.3-astra" } }));
      db.prepare("INSERT INTO orchestration_v2_projection_turn_items VALUES (?,0,'user_message',?,?)").run(id, at, JSON.stringify({ text: "Judge PROJ-1010" }));
      db.prepare("INSERT INTO orchestration_v2_projection_turn_items VALUES (?,1,'assistant_message',?,?)").run(id, at, JSON.stringify({ text }));
    };
    put("mcp:launch:1111aaaa", "judge 1010", "2026-12-21T11:10:00Z", "NO-GO: one defect");
    put("mcp:launch:2222bbbb", "judge 1010", "2026-12-21T11:20:00Z", "GO\\n\\nBlocking findings: none.");
    db.close();
  `, t3File]);
  execFileSync("node", [join(import.meta.dir, "../../state/verdicts.mjs"), "threads", t3File], { env: { PATH: process.env.PATH, ...s.env } });
  const dbFacts = readDbFacts(s.env);
  expect(dbFacts.prs.some((p) => p.number === 99 || p.number === 100 || p.number === 1010)).toBe(false);
  expect(dbFacts.verdicts?.length).toBe(5);

  const sources = Object.fromEntries((["jira", "db", "git", "t3", "workers", "promises", "owed", "github"] as SrcId[]).map((id) => [id, { state: "ok", stale: false }])) as Record<SrcId, Src>;
  const github = new Map([
    [99, { ci: "green" as const, conflict: false, branch: "feat/proj-99", title: "feat: [PROJ-99] unrecorded PR", bot: false, draft: false, head: head99 }],
    [100, { ci: "running" as const, conflict: false, branch: "feat/proj-100", title: "feat: [PROJ-100] branch only verdict", bot: false, draft: false, head: head100 }],
    [1010, { ci: "green" as const, conflict: false, branch: "PROJ-1010", title: "feat: [PROJ-1010] re-judged in fresh thread", bot: false, draft: false, head: "e".repeat(40) }],
  ]);
  const m = buildStatus({
    jira: null, db: dbFacts, git: new Map(), t3: [], workers: {}, promises: null, owed: [],
    github, sources, slug: "o/himmel",
  }, null, Date.parse("2026-12-21T12:00:00Z")).model;
  expect(m.reviewFindings).toEqual([
    { pr: 99, repo: "o/himmel", ticket: null, cause: "missing guard" },
    { pr: 100, repo: "o/himmel", ticket: null, cause: "missing test" },
  ]);
});

test("I6: the feed opens the database only through the read-only reader and carries no write statement", () => {
  const src = readFileSync(join(import.meta.dir, "../status-db.ts"), "utf8");
  expect(src).toContain("openReader");
  expect(src).not.toMatch(/openWriter|DatabaseSync|new Database|\b(INSERT|UPDATE|DELETE|DROP|ALTER|CREATE|PRAGMA)\b|writeFile|appendFile|unlink|rename/);
});

test("visibleRows includes open pull rows and open-PR closed pull rows, excludes gone historical pull rows, and factsOf omits dead scans", () => {
  expect(readDbFacts(seed().env).rows.filter((r) => r.type === "pull")).toEqual([]);
  const now = new Date("2026-12-21T12:00:00Z");
  const p13 = { repo: "o/n", number: 13, ticket: "PROJ-3", head: HEAD, step: "Merged", since: "2026-12-21T11:00:00Z", waits_for: "", hold_reason: "", checks: "passed", conflict: "no", queued: "no", merged_at: "2026-12-21T11:30:00Z" };
  const p98 = { repo: "o/n", number: 98, ticket: "PROJ-8", head: HEAD, step: "Merged", since: "2026-12-21T11:00:00Z", waits_for: "", hold_reason: "", checks: "passed", conflict: "no", queued: "no", merged_at: "2026-12-21T11:55:00Z" };
  const p99 = { repo: "o/n", number: 99, ticket: "PROJ-9", head: HEAD, step: "Merged", since: "2026-12-10T00:00:00Z", waits_for: "", hold_reason: "", checks: "passed", conflict: "no", queued: "no", merged_at: "2026-12-10T01:00:00Z" };
  const dir = scratch(), withPull = seedStatusDb(dir, {
    now,
    events: [
      ["row.open", "pull-12", { id: "pull-12", type: "pull", data: { repo: "o/n", number: 12, ticket: "PROJ-2", head: HEAD, step: "Queued to merge", since: "2026-12-21T11:00:00Z", waits_for: "merge program", hold_reason: "", checks: "passed", conflict: "no", queued: "yes", merged_at: "" } }, "2026-12-21T11:00:00Z"],
      ["row.open", "pull-13", { id: "pull-13", type: "pull", data: p13 }, "2026-12-21T11:00:00Z"],
      ["pr.seen", "o/n#98", { repo: "o/n", number: 98, branch: "proj-8-recent", author: "human", is_draft: 0, is_fork: 0, created_at: "2026-12-20T00:00:00Z", head: HEAD }, "2026-12-21T11:00:00Z"],
      ["pr.gone", "o/n#98", { repo: "o/n", number: 98 }, "2026-12-21T11:55:00Z"],
      ["row.open", "pull-98", { id: "pull-98", type: "pull", data: p98 }, "2026-12-21T11:00:00Z"],
      ["pr.seen", "o/n#99", { repo: "o/n", number: 99, branch: "proj-9-old", author: "human", is_draft: 0, is_fork: 0, created_at: "2026-12-01T00:00:00Z", head: HEAD }, "2026-12-10T00:00:00Z"],
      ["pr.gone", "o/n#99", { repo: "o/n", number: 99 }, "2026-12-10T01:00:00Z"],
      ["row.open", "pull-99", { id: "pull-99", type: "pull", data: p99 }, "2026-12-10T00:00:00Z"],
    ],
  });
  const reader = openReader(withPull.dbPath) as { prepare(sql: string): { get(id: string): { event_id: number } }; close(): void };
  const prev13 = reader.prepare("SELECT event_id FROM rows WHERE id = ?").get("pull-13").event_id;
  const prev98 = reader.prepare("SELECT event_id FROM rows WHERE id = ?").get("pull-98").event_id;
  const prev99 = reader.prepare("SELECT event_id FROM rows WHERE id = ?").get("pull-99").event_id;
  reader.close();
  addEvents(dir, () => [
    ["row.close", "pull-13", { id: "pull-13", prev: prev13, state: "done", data: p13 }],
    ["row.close", "pull-98", { id: "pull-98", prev: prev98, state: "done", data: p98 }],
  ], new Date("2026-12-21T11:55:00Z"));
  addEvents(dir, () => [
    ["row.close", "pull-99", { id: "pull-99", prev: prev99, state: "done", data: p99 }],
  ], new Date("2026-12-10T01:00:00Z"));
  const pulls = readDbFacts(withPull.env).rows.filter((r) => r.type === "pull");
  expect(pulls.map((r) => r.id).sort()).toEqual(["pull-12", "pull-13", "pull-98"]);
  expect(pulls.find((r) => r.id === "pull-12")!.body).toMatchObject({ repo: "o/n", number: 12, head: HEAD, step: "Queued to merge", queued: "yes" });
  addEvents(dir, ({ pr }: any) => [
    ["pr.seen", "o/n#12", pr("o/n", 12, "proj-2-review", { head: "b".repeat(40) })],
  ], new Date("2026-12-21T12:10:00Z"));
  addEvents(dir, ({ pr }: any) => [
    ["pr.seen", "o/n#12", pr("o/n", 12, "proj-2-review", { head: HEAD })],
  ], new Date("2026-12-21T12:20:00Z"));
  const reread = readDbFacts(withPull.env);
  expect(reread.headSince!.get("o/n#12")).toBe("2026-12-21T12:00:00.000Z");
  expect(reread.headSeen!.get("o/n#12")).toBe("2026-12-21T12:20:00.000Z");
  const obsLo = Date.parse("2026-12-21T12:35:00.000Z");
  const writer = openWriter(withPull.dbPath);
  transact(writer, (tx: any) => tx.cache("INSERT INTO scope_obs(scope,obs,lo,hi) VALUES (?,?,?,?) ON CONFLICT(scope) DO UPDATE SET obs=excluded.obs, lo=excluded.lo, hi=excluded.hi", ["prs:o/n", "1-obs", obsLo, obsLo + 1000]), { fence: { generation: 1, run: "seed-run" } });
  writer.close();
  const observed = readDbFacts(withPull.env);
  expect(observed.headSince!.get("o/n#12")).toBe("2026-12-21T12:00:00.000Z");
  expect(observed.headSeen!.get("o/n#12")).toBe("2026-12-21T12:35:00.000Z");
  const log: string[] = [];
  factsOf(fake(EMPTY, log));
  expect(log.some((s) => s.includes("GROUP BY number HAVING"))).toBe(false);
  expect(log.filter((s) => s.includes("pr.go_step"))).toHaveLength(1);
  expect(log.filter((s) => s.includes("pr.seen"))).toHaveLength(1);
});

test("the open reviewer results leave out a merged pull request of the same repository, and thousands of closed and merged pull requests cost next to nothing", () => {
  const s = seed(), MANY = 12_000, w = openWriter(s.dbPath);
  w.exec("BEGIN");
  const addPull = w.prepare("INSERT INTO prs(repo,number,branch,author,is_draft,is_fork,created_at,gh_state,event_id) VALUES (?,?,?,?,0,0,?,?,(SELECT max(id) FROM events))");
  const addResult = w.prepare("INSERT INTO verdicts(path,qid,name,stamp,repo,pr,verdict) VALUES (?,?,?,?,?,?,?)");
  const pull = (repo: string, number: number, state: string) => addPull.run(repo, number, `b-${number}`, "human", "2026-12-01T00:00:00Z", state);
  const result = (path: string, repo: string | null, number: number) => addResult.run(path, "q", "judge", "1", repo, number, "NO-GO");
  pull("o/n", 501, "merged"); pull("o/n", 502, "merged"); pull("o/other", 502, "open"); pull("o/n", 503, "gone");
  result("merged", "o/n", 501); result("merged, short name", "n", 501); result("merged, no name", null, 501); result("merged elsewhere", "o/third", 501);
  result("open elsewhere", "o/n", 502); result("gone", "o/n", 503); result("unknown", "o/n", 504);
  for (let i = 0; i < MANY; i++) {
    pull("o/n", 10_000 + i, "gone"); result(`many-${i}`, "o/n", 50_000 + i);
    pull("o/n", 30_000 + i, "merged"); result(`many-merged-${i}`, "o/n", 30_000 + i);
  }
  w.exec("COMMIT");
  w.close();
  const from = performance.now(), found = readDbFacts(s.env).verdicts!, took = performance.now() - from;
  expect(found.length).toBe(MANY + 4);
  expect(found.filter((v) => v.pr! < 1000).map((v) => `${v.repo}#${v.pr}`).sort()).toEqual(["o/n#502", "o/n#503", "o/n#504", "o/third#501"]);
  expect(took).toBeLessThan(1_000);
});
