// The daily tool-health record (spec section 7): one UTC day's counts as an eval-run body, and the pooled rate over several days.
// Hand-built ledger rows only; nothing here reads or writes a real HOME, ledger or log.
import { test, expect } from "bun:test";
import { buildRecord, poolRate, poolRecords, recordRollup } from "../../eval/worker-digest/tool-health-record.mjs";

const agent = { id: "main", role: "agent", kind: null, model: "gpt-6.1-sol" };
const DAY = "2026-10-28";
const sid = (n: number) => "48160000-0000-4000-8000-0000000002" + String(n).padStart(2, "0");
const evalOn = (day: string, n: number, health: any[]) => ({ eval: "leg-trajectory", run_id: sid(n), status: "ok", ts: `${day}T12:00:00Z`, lane: "native", model: "gpt-6.1-sol", config: {},
  meta: { leg: true, started_ts: Date.parse(`${day}T12:00:00Z`), profile: "worker-impl", tool_health: health } });
const tool = (day: string, name: string, calls: number, classes: Record<string, number> = {}) => {
  const denials = Object.values(classes).reduce((n, v) => n + v, 0);
  const outcomes = { ok: calls - denials, ok_blocked: 0, error: 0, denied: denials, no_verdict: 0, interrupted: 0, unknown: 0 };
  return { agent, tool: name, calls, failures: denials, errors: 0, denials, classes, day, outcomes };
};
const fail = (n: number, cls: string, count: number, ids: string[] = [], at = `${DAY}T10:30:00Z`) => ({ session: sid(n), agent, class: cls, failure: cls.split("/")[0], count, recovered: null,
  tool_call_ids: ids, first_ts: Date.parse(at), last_ts: Date.parse(at) });
const WIRED = { "block-read-secrets": ["Bash", "PowerShell", "Read", "Grep"], "read-clamp": ["Bash", "Read", "Grep"] };
const CLEAN = { skip: { state: "ok", rows: [] }, run: { state: "ok", rows: [] } };
const SECRETS = "denied/block-read-secrets";
const qEvals = (day = DAY) => [evalOn(day, 1, [tool(day, "Bash", 4, { [SECRETS]: 1 }), tool(day, "Read", 3, { [SECRETS]: 1, "denied/read-clamp": 1 }), tool(day, "Grep", 2), tool(day, "PowerShell", 1, { [SECRETS]: 1 })])];
const qFails = () => [fail(1, SECRETS, 3), fail(1, "denied/read-clamp", 1)];
const day = (rollup: any, d = DAY) => buildRecord(rollup, { day: d });
const roll = (evals: any[], fails: any[], opts: any = {}, d = DAY) => recordRollup(evals, fails, d, { eligible: WIRED, chain: CLEAN, ...opts });

test("daily-record-shares-counts-and-suppresses-partial-learning", () => {
  const rec = day(roll(qEvals(), qFails()));
  expect(rec).toMatchObject({ status: "ok", n: 10 });
  expect(rec.metrics["guard.block-read-secrets.eligible_calls"]).toBe(10);
  expect(rec.metrics["guard.block-read-secrets.deny_rate"]).toBe(0.3);
  expect(rec.metrics["tool.Bash.calls"]).toBe(4);
  expect(rec.cases["guard:block-read-secrets"]).toMatchObject({ denials: 3, eligible_calls: 10, reason_rule: 0, reason_before_logging: 0, reason_not_joinable: 3, reason_not_established: 0 });
  expect(rec.cases["tool:Read"]).toMatchObject({ calls: 3, failures: 2, denials: 2 });
  for (const v of Object.values(rec.cases).flatMap((c: any) => Object.values(c))) expect(["number", "boolean", "object"]).toContain(typeof v);
  for (const v of Object.values(rec.metrics)) expect(v === null || typeof v === "number").toBe(true);
  expect(rec.meta.day).toBe(DAY);
  expect(JSON.stringify(rec.config)).not.toContain("2026-");
  const other = day(roll(qEvals("2026-10-27"), [fail(1, SECRETS, 3, [], "2026-10-27T10:30:00Z"), fail(1, "denied/read-clamp", 1, [], "2026-10-27T10:30:00Z")], {}, "2026-10-27"), "2026-10-27");
  expect(other.config).toEqual(rec.config);
});

test("a record with a missing source or denominator is partial and its unknowns are null, never zero", () => {
  const noWiring = day(roll(qEvals(), qFails(), { eligible: null }));
  expect(noWiring.status).toBe("partial");
  expect(noWiring.metrics["guard.block-read-secrets.eligible_calls"]).toBeNull();
  expect(noWiring.metrics["guard.block-read-secrets.deny_rate"]).toBeNull();
  expect(noWiring.meta.audit.missing_sources).toContain("wiring");
  const noChain = day(roll(qEvals(), qFails(), { chain: { skip: { state: "absent" }, run: { state: "absent" } } }));
  expect(noChain.status).toBe("partial");
  expect(noChain.cases["guard:block-read-secrets"].reason_rule).toBeNull();
  expect(noChain.meta.audit.missing_sources).toContain("hook-chain log");
  const legacy = { skip: { state: "ok", rows: [{ ts: `${DAY}T10:00:00.000Z`, action: "deny", member: "x.sh", reason: "ETIMEDOUT", sessionId: "s", callId: "toolu_1", invocation: "000000000001", occurrence: 0 }] }, run: { state: "ok", rows: [] } };
  expect(day(roll(qEvals(), qFails(), { chain: legacy })).status).toBe("partial");
});

test("a permission prompt is not a guard and gets no guard case or metric", () => {
  const evals = [evalOn(DAY, 1, [tool(DAY, "Bash", 4, { [SECRETS]: 1, "denied/permission-prompt": 2 }), tool(DAY, "Read", 3, { [SECRETS]: 1 }), tool(DAY, "Grep", 2), tool(DAY, "PowerShell", 1, { [SECRETS]: 1 })])];
  const rec = day(roll(evals, [fail(1, SECRETS, 3), fail(1, "denied/permission-prompt", 2)]));
  expect(Object.keys(rec.cases).filter((k) => k.includes("permission-prompt"))).toEqual([]);
  expect(Object.keys(rec.metrics).filter((k) => k.includes("permission-prompt"))).toEqual([]);
  expect(rec.cases["guard:block-read-secrets"]).toBeDefined();
});

test("a guard with refusals and no denominator makes the day partial even when the wiring and the call total are known", () => {
  const rec = day(roll(qEvals(), qFails(), { eligible: { "read-clamp": ["Bash", "Read", "Grep"] } }));
  expect(rec.cases["guard:block-read-secrets"].eligible_calls).toBeNull();
  expect(rec.status).toBe("partial");
  expect(rec.meta.audit.missing_sources).toContain("guard denominators");
  const outside = day(roll(qEvals(), qFails(), { eligible: { "block-read-secrets": ["Bash"], "read-clamp": ["Bash", "Read", "Grep"] } }));
  expect(outside.cases["guard:block-read-secrets"].eligible_calls).toBe(4);
  expect(outside.cases["guard:block-read-secrets"].outside_eligible).toBeGreaterThan(0);
  expect(outside.status).toBe("ok");
});

test("a complete day with no calls is inconclusive and every rate is null", () => {
  const rec = day(roll([evalOn(DAY, 1, [])], []));
  expect(rec.status).toBe("inconclusive");
  expect(rec.n).toBe(0);
  expect(rec.metrics.calls).toBe(0);
  expect(rec.metrics["guard.block-read-secrets.deny_rate"] ?? null).toBeNull();
});

test("a day nobody ran has no record", () => {
  expect(day(roll([], []))).toBeNull();
});

test("the reason split is carried, and rows plus residuals equal refused", () => {
  const hit = { ts: `${DAY}T10:00:00.000Z`, v: 1, origin: "production", event: "PreToolUse", session: sid(1), callId: "toolu_a", tool: "Read", invocation: "00000000000a", exit: 2, elapsed: 5,
    members: [{ member: "block-read-secrets.sh", occurrence: 0, outcome: "deny", reason: "RULE", elapsed: 4, denyLine: "no" }] };
  const rec = day(roll(qEvals(), [fail(1, SECRETS, 3, ["toolu_a", "toolu_b"]), fail(1, "denied/read-clamp", 1)], { chain: { skip: { state: "ok", rows: [] }, run: { state: "ok", rows: [hit] } } }));
  const g = rec.cases["guard:block-read-secrets"];
  expect(g).toMatchObject({ denials: 3, reason_rule: 1, reason_not_joinable: 1, reason_not_established: 1, reason_before_logging: 0 });
  expect(g.reason_rule + g.reason_timeout + g.reason_deadline + g.reason_buffer + g.reason_other + g.reason_before_logging + g.reason_not_joinable + g.reason_not_established).toBe(g.denials);
  expect(rec.status).toBe("ok");
});

test("a pooled rate sums the counts before dividing: 1/10 and 9/30 pool to 10/40 = 25%, not the 20% mean of the daily rates", () => {
  expect(poolRate([[1, 10], [9, 30]])).toBe(0.25);
  expect(poolRate([[1, 10], [9, 30]])).not.toBe((1 / 10 + 9 / 30) / 2);
  expect(poolRate([[0, 0]])).toBeNull();
  expect(poolRate([[1, 10], [2, null]])).toBeNull();
  expect(poolRate([])).toBeNull();
  const d1 = day(roll([evalOn("2026-10-27", 1, [tool("2026-10-27", "Read", 10, { "denied/read-clamp": 1 })])], [fail(1, "denied/read-clamp", 1, [], "2026-10-27T10:30:00Z")], {}, "2026-10-27"), "2026-10-27");
  const d2 = day(roll([evalOn(DAY, 2, [tool(DAY, "Read", 30, { "denied/read-clamp": 9 })])], [fail(2, "denied/read-clamp", 9)]));
  expect(poolRecords([d1, d2], "guard:read-clamp", "denials", "eligible_calls")).toBe(0.25);
  expect(poolRecords([d1, { ...d2, status: "partial" }], "guard:read-clamp", "denials", "eligible_calls")).toBe(0.1);
});

import { spawnSync } from "node:child_process";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join, resolve } from "node:path";

const CLI = resolve(import.meta.dir, "../tool-health-record.ts");
function cliEnv() {
  const dir = mkdtempSync(join(tmpdir(), "th-record-"));
  mkdirSync(join(dir, "repo"), { recursive: true });
  writeFileSync(join(dir, "eval.jsonl"), qEvals().map((r) => JSON.stringify(r)).join("\n") + "\n");
  writeFileSync(join(dir, "fail.jsonl"), qFails().map((r) => JSON.stringify(r)).join("\n") + "\n");
  const env = { PATH: process.env.PATH!, HOME: dir, HIMMEL_REPO: join(dir, "repo"), HIMMEL_EVAL_RUNS_LEDGER: join(dir, "eval.jsonl"), HIMMEL_WORKER_SESSION_FAILURES_LEDGER: join(dir, "fail.jsonl"),
    RUN_HOOK_CHAIN_SKIP_LOG: join(dir, "none-skips.jsonl"), RUN_HOOK_CHAIN_RUN_LOG: join(dir, "none-runs.jsonl") };
  return { dir, env };
}
const cli = (env: any, ...args: string[]) => spawnSync("bun", [CLI, ...args], { env, encoding: "utf8", timeout: 60000 });

test("the command prints a day's record without writing, refuses a day that has not finished, and writes once", () => {
  const { dir, env } = cliEnv();
  try {
    const dry = cli(env, "--day", DAY, "--dry-run");
    expect(dry.status).toBe(0);
    const body = JSON.parse(dry.stdout);
    expect(body).toMatchObject({ day: DAY, status: "partial", n: 10 });
    expect(body.meta.audit.missing_sources).toContain("wiring");
    expect(existsSync(join(dir, "out.jsonl"))).toBe(false);
    const today = cli(env, "--day", new Date().toISOString().slice(0, 10), "--dry-run");
    expect(today.status).toBe(2);
    expect(today.stderr).toContain("has not finished");
    const fake = cli(env, "--day", "2026-02-30", "--dry-run");
    expect(fake.status).toBe(2);
    expect(fake.stderr).toContain("real YYYY-MM-DD date");
    const ledger = join(dir, "out.jsonl");
    expect(cli(env, "--day", DAY, "--ledger", ledger).status).toBe(0);
    const again = cli(env, "--day", DAY, "--ledger", ledger);
    expect(again.stdout).toContain("exists");
    expect(readFileSync(ledger, "utf8").trim().split("\n").length).toBe(1);
    expect(JSON.parse(readFileSync(ledger, "utf8")).eval).toBe("tool-health");
    expect(cli(env, "--day", "2026-01-01", "--dry-run").stdout).toContain("nothing recorded");
  } finally { rmSync(dir, { recursive: true, force: true }); }
});

import { readToolHealth } from "../../eval/worker-digest/tool-health.mjs";
import { telemetryWorld } from "./telemetry-fixture";

const WRITER = resolve(import.meta.dir, "../../eval/worker-digest/tool_health_record.py");
function recordWorld() {
  const w = telemetryWorld();
  const failures = join(w.root, "fail.jsonl");
  writeFileSync(failures, qFails().map((r) => JSON.stringify(r)).join("\n") + "\n");
  w.writeEvals(qEvals());
  w.ingestLedgers();
  const env = { ...w.env, HIMMEL_WORKER_SESSION_FAILURES_LEDGER: failures, HIMMEL_REPO: join(w.root, "repo"), RUN_HOOK_CHAIN_SKIP_LOG: join(w.root, "none-skips.jsonl"), RUN_HOOK_CHAIN_RUN_LOG: join(w.root, "none-runs.jsonl") };
  mkdirSync(env.HIMMEL_REPO);
  const record = () => buildRecord(readToolHealth(env, new URLSearchParams({ since: DAY }), Date.parse(`${DAY}T23:59:59.999Z`), { eligible: WIRED, chain: CLEAN }), { day: DAY });
  return { w, env, record };
}

test("telemetry mode: a day is recorded ok only once the ingest has passed the day's end, and stays open for a later record", () => {
  const { w, env, record } = recordWorld();
  try {
    expect(record()).toMatchObject({ status: "ok", n: 10 });
    w.amend(`UPDATE jsonl_ingest_cursors SET ingested_at='${DAY}T18:00:00.000Z'`);
    const early = record();
    expect(early.status).toBe("partial");
    expect(early.meta.audit.missing_sources).toContain("telemetry coverage of the day");
    const ledger = join(w.root, "out.jsonl");
    const write = (body: unknown) => spawnSync("python3", [WRITER, "write", "--body", "-", "--ledger", ledger], { input: JSON.stringify(body), encoding: "utf8", env }).stdout;
    expect(write(early)).toContain("written");
    w.amend("UPDATE jsonl_ingest_cursors SET ingested_at='2026-10-29T00:00:01.000Z'");
    expect(write(record())).toContain("written");
    expect(readFileSync(ledger, "utf8").trim().split("\n").map((l) => JSON.parse(l).status)).toEqual(["partial", "ok"]);
  } finally { w.cleanup(); }
});

test("the command reports an uncovered day instead of recording it final, or instead of calling it empty", () => {
  const { w, env } = recordWorld();
  try {
    w.amend(`UPDATE jsonl_ingest_cursors SET ingested_at='${DAY}T18:00:00.000Z'`);
    const early = cli(env, "--day", DAY, "--dry-run");
    expect(early.status).toBe(0);
    expect(JSON.parse(early.stdout).meta.audit.missing_sources).toContain("telemetry coverage of the day");
    w.amend("DELETE FROM jsonl_ingest_cursors");
    expect(cli(env, "--day", DAY, "--dry-run").stdout).toContain("has not ingested past");
  } finally { w.cleanup(); }
});
