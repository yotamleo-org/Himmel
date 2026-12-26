// Projects type='run' rows from the state database into per-ticket test runs for the Status page. Pure: no file, clock or network.
import type { DbRow } from "./status-db";
import type { RunState, TestRun } from "./status-types";

const RUN_STATES = new Set<RunState>(["waiting", "running", "green", "red", "stopped", "noresult"]);
const SHA40 = /^[0-9a-f]{40}$/;
const SHA64 = /^[0-9a-f]{64}$/;
const text = (v: unknown) => (typeof v === "string" ? v : "");

function toRun(r: DbRow, plain: (s: string) => string): { ticket: string; run: TestRun } | null {
  if (r.type !== "run") return null;
  const ticket = text(r.body.ticket).trim();
  if (!ticket) return null;
  const state: RunState = RUN_STATES.has(r.state as RunState) ? (r.state as RunState) : "noresult";
  const commit = text(r.body.commit);
  const sha256 = text(r.body.sha256);
  const dirty = r.body.dirty === true;
  const suites = Array.isArray(r.body.suites) ? r.body.suites.filter((s): s is string => typeof s === "string" && s.length > 0) : [];
  const rawResults = r.body.results && typeof r.body.results === "object" && !Array.isArray(r.body.results) ? (r.body.results as Record<string, unknown>) : {};
  const results: Record<string, string> = {};
  for (const [k, v] of Object.entries(rawResults)) if (typeof v === "string") results[k] = v;
  const rc = typeof r.body.rc === "number" && Number.isSafeInteger(r.body.rc) ? r.body.rc : null;
  const proven = state === "green" && rc === 0 && r.body.dirty === false && SHA40.test(commit) && SHA64.test(sha256) && suites.length > 0 && suites.every((s) => results[s] === "PASS") && Object.values(rawResults).every((v) => v === "PASS");
  const started = text(r.body.started) || r.changed;
  const ended = text(r.body.ended) || null;
  return {
    ticket,
    run: {
      id: r.id,
      runId: plain(text(r.body.run_id) || r.id),
      state,
      proven,
      dirty,
      commit,
      place: plain(text(r.body.place)),
      owner: plain(r.owner ?? text(r.body.owner)),
      purpose: plain(text(r.body.for)),
      started,
      ended,
      rc,
      signal: plain(text(r.body.signal)),
      suites,
      results,
      sha256,
    },
  };
}

const newestFirst = (a: TestRun, b: TestRun) => b.started.localeCompare(a.started) || b.runId.localeCompare(a.runId);

/** Group all state-database run rows by ticket key, newest first. */
export function runsByTicket(rows: DbRow[], plain: (s: string) => string): Map<string, TestRun[]> {
  const by = new Map<string, TestRun[]>();
  for (const r of rows) {
    const parsed = toRun(r, plain);
    if (!parsed) continue;
    const list = by.get(parsed.ticket);
    if (list) list.push(parsed.run);
    else by.set(parsed.ticket, [parsed.run]);
  }
  for (const list of by.values()) list.sort(newestFirst);
  return by;
}

/** Return the test runs for one ticket key, newest first. */
export function runsFor(rows: DbRow[], key: string, plain: (s: string) => string): TestRun[] {
  return runsByTicket(rows, plain).get(key) ?? [];
}
