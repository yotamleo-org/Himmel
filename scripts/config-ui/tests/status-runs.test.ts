// Tests: scripts/config-ui/status-runs.ts
// Promise: type='run' rows are read from the state database, projected per ticket newest first with honest proven vs not-proven verdicts, and rendered safely on the ticket page.
import { test, expect, beforeEach, afterEach } from "bun:test";
import { mkdtempSync, realpathSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { readDbFacts, type DbRow } from "../status-db";
import { runsByTicket, runsFor } from "../status-runs";
import { buildStatus, ticketMore, type Facts } from "../status-model";
import { ticketPage } from "../public/status-ticket.js";
// @ts-ignore plain ESM modules
import { openWriter, transact } from "../../state/db.mjs";
// @ts-ignore plain ESM fixture
import { HEAD, seedStatusDb } from "../../state/tests/status-fixture.mjs";
import fixture from "./fixtures/status-model.json";

const SHA_B = "b".repeat(40);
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

function seedRunRows(dbPath: string, runs: { id: string; state: string; data: Record<string, unknown> }[]) {
  const db = openWriter(dbPath);
  try {
    transact(db, (tx: any) => {
      for (const r of runs) {
        const opened = tx.append({
          kind: "row.open", subject: r.id, actor: "import-runs", actor_role: "cron", trust: "exec", source: "row",
          source_key: `row-${r.id}-0-open`, body: { id: r.id, type: "run", data: r.data },
        });
        tx.append({
          kind: "row.set", subject: r.id, actor: "import-runs", actor_role: "cron", trust: "exec", source: "row",
          source_key: `row-${r.id}-${opened.id}-${r.state}`, body: { id: r.id, prev: opened.id, state: r.state },
        });
      }
    }, { rows: true });
  } finally { db.close(); }
}

test("status-db reads finished run rows from the state database", () => {
  const s = seedStatusDb(scratch(), { work: true });
  seedRunRows(s.dbPath, [
    { id: "r-901", state: "green", data: { run_id: "run-1", ticket: "PROJ-1", commit: HEAD, dirty: false, place: "vm-1", started: "2026-12-25T10:00:00.000Z", ended: "2026-12-25T10:02:00.000Z", rc: 0, suites: ["scripts/a.sh"], results: { "scripts/a.sh": "PASS" }, sha256: LOG_SUM, for: "builder: unit" } },
    { id: "r-902", state: "red", data: { run_id: "run-2", ticket: "PROJ-1", commit: SHA_B, dirty: true, place: "vm-2", started: "2026-12-25T11:00:00.000Z", ended: "2026-12-25T11:03:00.000Z", rc: 1, suites: ["scripts/a.sh"], results: { "scripts/a.sh": "FAIL" }, sha256: LOG_SUM, for: "builder: red" } },
  ]);
  const f = readDbFacts(s.env);
  const runRows = f.rows.filter((r) => r.type === "run");
  expect(runRows.map((r) => [r.id, r.state, r.body.run_id])).toEqual([["r-901", "green", "run-1"], ["r-902", "red", "run-2"]]);
});

test("runsByTicket sorts newest first, distinguishes proven green from dirty or missing-log green, and applies plain redaction", () => {
  const makeRow = (id: string, state: string, body: Record<string, unknown>): DbRow => ({ id, type: "run", state, owner: "thread-1", changed: "2026-12-25T12:00:00.000Z", body });
  const plain = (s: string) => s.replaceAll("/secret/path", "(file)");
  const map = runsByTicket([
    makeRow("r-1", "green", { run_id: "old-proven", ticket: "PROJ-1", commit: HEAD, dirty: false, suites: ["a.sh", "b.sh"], results: { "a.sh": "PASS", "b.sh": "PASS" }, sha256: LOG_SUM, started: "2026-12-25T09:00:00.000Z", ended: "2026-12-25T09:05:00.000Z", rc: 0, place: "vm-1", for: "check /secret/path" }),
    makeRow("r-2", "green", { run_id: "dirty-green", ticket: "PROJ-1", commit: HEAD, dirty: true, suites: ["a.sh"], results: { "a.sh": "PASS" }, sha256: LOG_SUM, started: "2026-12-25T10:00:00.000Z" }),
    makeRow("r-3", "green", { run_id: "nolog-green", ticket: "PROJ-1", commit: HEAD, dirty: false, suites: ["a.sh"], results: { "a.sh": "PASS" }, sha256: "", started: "2026-12-25T11:00:00.000Z" }),
    makeRow("r-4", "running", { run_id: "live-run", ticket: "PROJ-2", commit: SHA_B, dirty: false, suites: ["a.sh"], started: "2026-12-25T11:30:00.000Z", place: "vm-3" }),
    makeRow("r-5", "green", { run_id: "no-ticket", ticket: "", commit: HEAD, dirty: false, suites: ["a.sh"], results: { "a.sh": "PASS" }, sha256: LOG_SUM, started: "2026-12-25T11:40:00.000Z" }),
  ], plain);
  expect(map.get("PROJ-1")!.map((r) => [r.runId, r.proven, r.dirty])).toEqual([
    ["nolog-green", false, false],
    ["dirty-green", false, true],
    ["old-proven", true, false],
  ]);
  expect(map.get("PROJ-1")![2].purpose).toBe("check (file)");
  expect(runsFor([makeRow("r-4", "running", { run_id: "live-run", ticket: "PROJ-2", commit: SHA_B, suites: ["a.sh"], started: "2026-12-25T11:30:00.000Z" })], "PROJ-2", plain)[0].proven).toBe(false);
  expect(map.size).toBe(2);
});

test("buildStatus and ticketMore attach runs only to tickets that have them", () => {
  const s = seedStatusDb(scratch());
  seedRunRows(s.dbPath, [
    { id: "r-901", state: "green", data: { run_id: "run-1", ticket: "PROJ-1", commit: HEAD, dirty: false, place: "vm-1", started: "2026-12-25T10:00:00.000Z", ended: "2026-12-25T10:02:00.000Z", rc: 0, suites: ["a.sh"], results: { "a.sh": "PASS" }, sha256: LOG_SUM, for: "builder: green" } },
  ]);
  const db = readDbFacts(s.env);
  const ok = { state: "ok" as const, stale: false };
  const absent = { state: "absent" as const, stale: false };
  const f: Facts = {
    jira: null, db, git: null, t3: null, workers: null, promises: null, owed: null, github: null, slug: "o/n",
    sources: { jira: absent, db: ok, git: absent, t3: absent, workers: absent, promises: absent, owed: absent, github: absent },
  };
  const { model } = buildStatus(f, null, Date.parse("2026-12-25T12:00:00.000Z"));
  const p1 = model.tickets.find((t) => t.key === "PROJ-1")!;
  const p2 = model.tickets.find((t) => t.key === "PROJ-2")!;
  expect(p1.runs).toHaveLength(1);
  expect(p1.runs![0].proven).toBe(true);
  expect(p2.runs).toBeUndefined();
  expect(ticketMore(f, "PROJ-1")!.runs).toHaveLength(1);
  expect(ticketMore(f, "PROJ-2")!.runs).toBeUndefined();
});

test("ticketPage renders Test runs pane, shows not-proven when empty, and escapes hostile text", () => {
  const HOSTILE = "<img src=x onerror=alert(1)>";
  const runs = [
    { id: "r-1", runId: "run-1", state: "green", proven: true, dirty: false, commit: HEAD, place: "vm-1", owner: "t", purpose: HOSTILE, started: "2026-01-15T11:00:00.000Z", ended: "2026-01-15T11:05:00.000Z", rc: 0, signal: "", suites: ["a.sh"], results: { "a.sh": "PASS" }, sha256: LOG_SUM },
    { id: "r-2", runId: "run-2", state: "red", proven: false, dirty: true, commit: SHA_B, place: "vm-2", owner: "t", purpose: "red check", started: "2026-01-15T10:00:00.000Z", ended: "2026-01-15T10:02:00.000Z", rc: 1, signal: "", suites: ["a.sh", "b.sh"], results: { "a.sh": "FAIL", "b.sh": "PASS" }, sha256: LOG_SUM },
  ];
  const tickets = fixture.model.tickets.map((t) => (t.key === "PROJ-4" ? { ...t, runs } : t));
  const m = { ...fixture.model, tickets, closed: fixture.closed.tickets, more: fixture.more };
  const el = ticketPage(m, { t: "PROJ-4" }, () => {}) as unknown as El;
  const [pane] = el.marked("pane", "runs");
  expect(pane.textContent).toContain("Proven green");
  expect(pane.textContent).toContain("Red");
  expect(pane.textContent).toContain("uncommitted or patch");
  expect(pane.textContent).toContain("1/2 passed");
  expect(pane.textContent).toContain(HOSTILE);
  expect(pane.tags("img")).toEqual([]);
  const empty = ticketPage(m, { t: "PROJ-1" }, () => {}) as unknown as El;
  expect(empty.marked("pane", "runs")[0].textContent).toContain("No test runs recorded — not proven.");
});

test("a green run with nonzero or missing exit code is not proven", () => {
  const makeRow = (id: string, body: Record<string, unknown>): DbRow => ({ id, type: "run", state: "green", owner: "thread-1", changed: "2026-12-25T12:00:00.000Z", body });
  const base = { ticket: "PROJ-9", commit: HEAD, dirty: false, suites: ["a.sh"], results: { "a.sh": "PASS" }, sha256: LOG_SUM, started: "2026-12-25T12:00:00.000Z" };
  const runs = runsFor([
    makeRow("r-10", { ...base, run_id: "rc-nonzero", rc: 1, started: "2026-12-25T12:02:00.000Z" }),
    makeRow("r-11", { ...base, run_id: "rc-missing", started: "2026-12-25T12:01:00.000Z" }),
    makeRow("r-12", { ...base, run_id: "rc-zero", rc: 0, started: "2026-12-25T12:00:00.000Z" }),
  ], "PROJ-9", (s) => s);
  expect(runs.map((r) => [r.runId, r.rc, r.proven])).toEqual([
    ["rc-nonzero", 1, false],
    ["rc-missing", null, false],
    ["rc-zero", 0, true],
  ]);
});

test("a run is not proven without a clean flag, with a failure outside its suite list, or when it is not green", () => {
  const good = { ticket: "PROJ-9", commit: HEAD, dirty: false, rc: 0, suites: ["a.sh"], results: { "a.sh": "PASS" }, sha256: LOG_SUM, started: "2026-12-25T12:00:00.000Z" };
  const proven = (state: string, body: Record<string, unknown>) =>
    runsFor([{ id: "r-20", type: "run", state, owner: null, changed: "2026-12-25T12:00:00.000Z", body }], "PROJ-9", (s) => s)[0].proven;
  expect([
    proven("green", good),
    proven("green", { ...good, dirty: undefined }),
    proven("green", { ...good, results: { "a.sh": "PASS", "b.sh": "FAIL" } }),
    proven("red", good),
  ]).toEqual([true, false, false, false]);
});
