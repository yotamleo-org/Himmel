// Promise: the Status page reads the state database read-only, in one snapshot, and only at a path the state store allows.
import { test, expect, afterEach } from "bun:test";
import { createHash } from "node:crypto";
import { mkdirSync, mkdtempSync, readFileSync, realpathSync, rmSync, statSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { factsOf, readDbFacts } from "../status-db";
// @ts-ignore the fixture is plain ESM
import { addEvents, HEAD, seedStatusDb } from "../../state/tests/status-fixture.mjs";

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

test("the open work rows come with their owner, and a database without the rows table has none", () => {
  const f = readDbFacts(seed({ work: true }).env), of = (type: string) => f.rows.filter((r) => r.type === type).map((r) => [r.body.text, r.state]);
  expect(of("work")).toEqual([["Draw the month faster", "running"], ["Import events from a phone", "waiting"], ["Print the calendar", "open"], ["Mail the weekly report", "running"], ["Cheaper checks", "running"]]);
  expect(of("list").map(([text]) => text)).toEqual(["ledger", "needs", "order"]);
  expect(f.rows[0].owner).toBeNull();
  const log: string[] = [];
  expect(factsOf(fake(EMPTY, log)).rows).toEqual([]);
  expect(log.some((s) => s.includes("FROM rows"))).toBe(false);
});

test("a go counts only while it is the last word on a head, a held number only while its list is active", () => {
  const dir = scratch(), s = seedStatusDb(dir, {}), step = (number: number, head_sha: string, name: string) => ["pr.go_step", "PROJ-2", { number, head_sha, step: name }];
  addEvents(dir, ({ pr }: any) => [
    ...["ready", "go-signed"].map((name) => step(12, HEAD, name)), step(13, HEAD, "go-signed"), step(13, HEAD, "judge"),
    ["queue.doc", "old.md", { doc: "old.md", repo: "o/n", state: "active" }], ["queue.held", "old.md", { doc: "old.md", name: "13" }], ["queue.doc", "old.md", { doc: "old.md", repo: "o/n", state: "retired" }],
    ["pr.seen", "o/n#16", pr("o/n", 16, "proj-1-done")], ["pr.gone", "o/n#16", { repo: "o/n", number: 16 }],
  ]);
  const f = readDbFacts(s.env);
  expect([f.signed, f.parked, f.gone]).toEqual([[{ pr: 12, head: HEAD }], [{ repo: "o/n", name: "77" }], [{ repo: "o/n", branch: "proj-1-done" }]]);
});

test("a database that is switched off says so, and a missing one is an error the reader can name", () => {
  expect(readDbFacts(seed({ populated: false, enabled: false }).env)).toMatchObject({ enabled: false, tickets: [], lastIngest: null });
  expect(() => readDbFacts(seed({ absent: true }).env)).toThrow(/no database/);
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

test("I6: the feed opens the database only through the read-only reader and carries no write statement", () => {
  const src = readFileSync(join(import.meta.dir, "../status-db.ts"), "utf8");
  expect(src).toContain("openReader");
  expect(src).not.toMatch(/openWriter|DatabaseSync|new Database|\b(INSERT|UPDATE|DELETE|DROP|ALTER|CREATE|PRAGMA)\b|writeFile|appendFile|unlink|rename/);
});
