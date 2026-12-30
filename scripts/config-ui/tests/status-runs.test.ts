// Tests: scripts/config-ui/status-runs.ts
// Promise: the ticket page gets the newest test runs of its own ticket, a bounded number of them, with honest proven vs not-proven verdicts, and the Status overview carries none.
import { test, expect, beforeEach, afterEach } from "bun:test";
import { mkdtempSync, realpathSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { readDbFacts, readTicketRuns, type DbRow } from "../status-db";
import { createStatusReader } from "../status-reader";
import { RUNS_SHOWN, ticketRuns } from "../status-runs";
import { ticketPage } from "../public/status-ticket.js";
// @ts-ignore plain ESM modules
import { openWriter, transact } from "../../state/db.mjs";
// @ts-ignore plain ESM fixture
import { HEAD, seedStatusDb } from "../../state/tests/status-fixture.mjs";
import fixture from "./fixtures/status-model.json";

const LOG_SUM = "c".repeat(64);
const dirs: string[] = [];
const scratch = () => { const d = mkdtempSync(join(realpathSync(tmpdir()), "status-runs-")); dirs.push(d); return d; };

class El {
  children: (El | string)[] = []; dataset: Record<string, string> = {}; attrs: Record<string, string> = {}; styles: Record<string, string> = {}; className = "";
  value = ""; type = ""; href = ""; disabled = false; onclick?: (() => void) | null; onmouseenter?: () => void;
  readonly style = { setProperty: (k: string, v: string) => { this.styles[k] = v; } };
  constructor(readonly tag: string) {}
  append(...kids: (El | string)[]) { this.children.push(...kids.filter((k) => k !== "")); }
  setAttribute(k: string, v: string) { this.attrs[k] = v; }
  get lastChild() { return this.children.at(-1); }
  set innerHTML(_: string) { throw new Error("markup was set as HTML"); }
  set textContent(v: string) { this.children = [v]; }
  get textContent(): string { return this.children.map((c) => (typeof c === "string" ? c : c.textContent)).join(""); }
  find(want: (el: El) => boolean): El[] { return this.children.flatMap((c) => (typeof c === "string" ? [] : [...(want(c) ? [c] : []), ...c.find(want)])); }
  tags(tag: string) { return this.find((e) => e.tag === tag); }
  marked(key: string, value: string) { return this.find((e) => e.dataset[key] === value); }
}

const page = globalThis as unknown as { document: unknown };
const realDocument = page.document;
beforeEach(() => { page.document = { createElement: (tag: string) => new El(tag) }; });
afterEach(() => {
  page.document = realDocument;
  while (dirs.length) rmSync(dirs.pop()!, { recursive: true, force: true });
});

const good = { ticket: "PROJ-1", commit: HEAD, dirty: false, place: "vm-1", rc: 0, suites: ["a.sh"], results: { "a.sh": "PASS" }, sha256: LOG_SUM, started: "2026-12-25T10:00:00.000Z", for: "unit" };
const makeRow = (state: string, body: Record<string, unknown>): DbRow => ({ id: "r-1", type: "run", state, owner: null, changed: "2026-12-25T12:00:00.000Z", body });
const one = (state: string, body: Record<string, unknown>, plain = (s: string) => s) => ticketRuns([makeRow(state, body)], 1, plain).list[0];

function seedRunRows(dbPath: string, runs: { id: string; state: string; data: Record<string, unknown> }[]) {
  const db = openWriter(dbPath);
  try {
    transact(db, (tx: any) => {
      for (const r of runs) {
        const row = { subject: r.id, actor: "import-runs", actor_role: "cron", trust: "exec", source: "row" };
        const opened = tx.append({ ...row, kind: "row.open", source_key: `row-${r.id}-0-open`, body: { id: r.id, type: "run", data: r.data } });
        tx.append({ ...row, kind: "row.set", source_key: `row-${r.id}-${opened.id}-${r.state}`, body: { id: r.id, prev: opened.id, state: r.state } });
      }
    }, { rows: true });
  } finally { db.close(); }
}

const many = (n: number) => Array.from({ length: n }, (_, i) => ({
  id: `r-${901 + i}`, state: "green", data: { ...good, run_id: `run-${i}`, started: `2026-12-25T10:${String(i).padStart(2, "0")}:00.000Z` },
}));

test("one ticket reads only its newest runs and the count of all of them, and the shared facts read none", () => {
  const s = seedStatusDb(scratch(), { work: true });
  seedRunRows(s.dbPath, [...many(RUNS_SHOWN + 3), { id: "r-990", state: "red", data: { ...good, run_id: "other", ticket: "PROJ-2" } }]);
  const got = readTicketRuns(s.env, "PROJ-1", RUNS_SHOWN);
  expect(got.total).toBe(RUNS_SHOWN + 3);
  expect(got.rows.map((r) => r.body.run_id)).toEqual(Array.from({ length: RUNS_SHOWN }, (_, i) => `run-${RUNS_SHOWN + 2 - i}`));
  expect(readDbFacts(s.env).rows.filter((r) => r.type === "run")).toEqual([]);
});

test("the ticket answer carries the runs, the overview does not", async () => {
  const s = seedStatusDb(scratch());
  seedRunRows(s.dbPath, many(RUNS_SHOWN + 1));
  const reader = createStatusReader({ env: s.env, senv: () => s.env, repo: s.env.HOME, now: () => Date.now(), redact: (x) => x });
  const more = await reader.ticket("PROJ-1");
  expect([more!.runs!.total, more!.runs!.list.length, more!.runs!.list[0].runId]).toEqual([RUNS_SHOWN + 1, RUNS_SHOWN, `run-${RUNS_SHOWN}`]);
  expect(JSON.stringify(await reader.read())).not.toContain("run-1");
});

test("a run carries suite counts and redacted, cut text, never its suite list", () => {
  const run = one("green", { ...good, suites: ["a.sh", "b.sh"], results: { "a.sh": "PASS" }, for: "check /secret/path " + "x".repeat(500) }, (s) => s.replaceAll("/secret/path", "(file)"));
  expect([run.passed, run.total, run.log]).toEqual([1, 2, "cccccccc"]);
  expect(run.purpose).toStartWith("check (file) x");
  expect(run.purpose).toHaveLength(200);
  expect(Object.keys(run)).not.toContain("suites");
});

test("a named suite list counts a pass only for an asked suite", () => {
  const run = one("green", { ...good, suites: ["a.sh", "b.sh"], results: { "a.sh": "PASS", "c.sh": "PASS" } });
  expect([run.passed, run.total, run.proven]).toEqual([1, 2, false]);
});

test("a result nobody asked for counts neither as passed nor in the total", () => {
  const run = one("green", { ...good, suites: ["a.sh"], results: { "a.sh": "PASS", "c.sh": "PASS" } });
  expect([run.passed, run.total]).toEqual([1, 1]);
});

test("only a green run of a clean commit with exit code 0, a log and no failure is proven", () => {
  expect([
    one("green", good),
    one("red", good),
    one("green", { ...good, dirty: true }),
    one("green", { ...good, dirty: undefined }),
    one("green", { ...good, rc: 1 }),
    one("green", { ...good, rc: undefined }),
    one("green", { ...good, sha256: "" }),
    one("green", { ...good, commit: "" }),
    one("green", { ...good, results: { "a.sh": "PASS", "b.sh": "FAIL" } }),
  ].map((r) => r.proven)).toEqual([true, false, false, false, false, false, false, false, false]);
});

test("the ticket page draws the runs, says how many are left out, and tells reading, unreadable and none apart", () => {
  const HOSTILE = "<img src=x onerror=alert(1)>";
  const list = [one("green", { ...good, for: HOSTILE }), one("red", { ...good, run_id: "run-2", dirty: true, suites: ["a.sh", "b.sh"], results: { "a.sh": "FAIL", "b.sh": "PASS" } })];
  const paneFor = (runs: unknown) => {
    const more = { ...fixture.more, "PROJ-4": runs === undefined ? undefined : { merged: [], runs } };
    const m = { ...fixture.model, closed: fixture.closed.tickets, more };
    return (ticketPage(m, { t: "PROJ-4" }, () => {}) as unknown as El).marked("pane", "runs")[0];
  };
  const drawn = paneFor({ total: 5, list });
  expect(drawn.textContent).toContain("Proven green");
  expect(drawn.textContent).toContain("Red");
  expect(drawn.textContent).toContain("uncommitted or patch");
  expect(drawn.textContent).toContain("1/2 passed");
  expect(drawn.textContent).toContain("3 older runs not shown.");
  expect(drawn.textContent).toContain(HOSTILE);
  expect(drawn.tags("img")).toEqual([]);
  expect(paneFor(undefined).textContent).toContain("Reading test runs…");
  expect(paneFor(null).textContent).toContain("Test runs cannot be read");
  expect(paneFor({ total: 0, list: [] }).textContent).toContain("No test runs recorded — not proven.");
});
