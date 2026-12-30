import type { DbRow } from "./status-db";
import type { RunState, TestRun, TicketRuns } from "./status-types";

export const RUNS_SHOWN = 10;
const TEXT_MAX = 200;
const RUN_STATES = new Set<RunState>(["waiting", "running", "green", "red", "stopped", "noresult"]);
const SHA40 = /^[0-9a-f]{40}$/;
const SHA64 = /^[0-9a-f]{64}$/;
const text = (v: unknown) => (typeof v === "string" ? v : "");

function toRun(r: DbRow, plain: (s: string) => string): TestRun {
  const redactedThenCut = (v: string) => plain(v).slice(0, TEXT_MAX);
  const state: RunState = RUN_STATES.has(r.state as RunState) ? (r.state as RunState) : "noresult";
  const commit = SHA40.test(text(r.body.commit)) ? text(r.body.commit) : "";
  const sha256 = SHA64.test(text(r.body.sha256)) ? text(r.body.sha256) : "";
  const suites = Array.isArray(r.body.suites) ? r.body.suites.filter((s): s is string => typeof s === "string" && s.length > 0) : [];
  const results = r.body.results && typeof r.body.results === "object" && !Array.isArray(r.body.results) ? (r.body.results as Record<string, unknown>) : {};
  const verdicts = Object.values(results);
  const proven = state === "green" && r.body.rc === 0 && r.body.dirty === false && commit !== "" && sha256 !== "" && suites.length > 0 && suites.every((s) => results[s] === "PASS") && verdicts.every((v) => v === "PASS");
  return {
    runId: redactedThenCut(text(r.body.run_id) || r.id),
    state,
    proven,
    dirty: r.body.dirty === true,
    commit,
    place: redactedThenCut(text(r.body.place)),
    purpose: redactedThenCut(text(r.body.for)),
    signal: redactedThenCut(text(r.body.signal)),
    started: text(r.body.started) || r.changed,
    ended: text(r.body.ended) || null,
    passed: (suites.length ? suites.map((s) => results[s]) : verdicts).filter((v) => v === "PASS").length,
    total: Math.max(suites.length, verdicts.length),
    log: sha256.slice(0, 8),
  };
}

export const ticketRuns = (rows: DbRow[], total: number, plain: (s: string) => string): TicketRuns =>
  ({ total, list: rows.map((r) => toRun(r, plain)) });
