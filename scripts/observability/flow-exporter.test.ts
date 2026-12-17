import { afterEach, beforeEach, expect, test } from "bun:test";
import { spawnSync } from "node:child_process";
import { appendFileSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, realpathSync, rmSync, statSync, symlinkSync, utimesSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { renderMetrics, createExporterCache, runGitDivergence, readShippedGraphCommitTime, renderSessionsJson, defaultPidLiveness, hookChainMetrics, defaultHookChainSkipLogPaths, hookChainSkipLogUnreadableMetrics, registryLedgerPath } from "./flow-exporter";
import { serializeSessionRun, type SessionCloseEvidence, type SessionEndReason, type SessionRunRow, type SubagentOutcome } from "./session-run-ledger";
import { serializeFlowRunEnd, serializeFlowRunStart, type FlowRunEnd, type FlowRunStart } from "../telegram/flow-run-ledger";
import { serializeQuotaGauge, type QuotaGaugeRecord } from "../telegram/quota-gauge";

let tmp: string;
let previousFetchHealthState: string | undefined;
let previousSessionLedger: string | undefined;
let previousToolCensus: string | undefined;
let previousHookChainSkipLog: string | undefined;
let previousEvalRuns: string | undefined;
beforeEach(() => {
  tmp = mkdtempSync(join(tmpdir(), "flow-exporter-"));
  previousFetchHealthState = process.env.HIMMEL_FETCH_HEALTH_STATE;
  process.env.HIMMEL_FETCH_HEALTH_STATE = join(tmp, "missing-fetch-health.json");
  previousToolCensus = process.env.HIMMEL_TOOL_CENSUS;
  process.env.HIMMEL_TOOL_CENSUS = join(tmp, "missing-tool-census.jsonl");
  previousSessionLedger = process.env.HIMMEL_SESSION_RUNS_LEDGER;
  process.env.HIMMEL_SESSION_RUNS_LEDGER = join(tmp, "missing-session-runs.jsonl");
  previousHookChainSkipLog = process.env.RUN_HOOK_CHAIN_SKIP_LOG;
  process.env.RUN_HOOK_CHAIN_SKIP_LOG = join(tmp, "missing-hook-chain-skips.jsonl");
  previousEvalRuns = process.env.HIMMEL_EVAL_RUNS_LEDGER;
  process.env.HIMMEL_EVAL_RUNS_LEDGER = join(tmp, "missing-eval-runs.jsonl");
});
afterEach(() => {
  if (previousFetchHealthState === undefined) delete process.env.HIMMEL_FETCH_HEALTH_STATE;
  else process.env.HIMMEL_FETCH_HEALTH_STATE = previousFetchHealthState;
  if (previousSessionLedger === undefined) delete process.env.HIMMEL_SESSION_RUNS_LEDGER;
  else process.env.HIMMEL_SESSION_RUNS_LEDGER = previousSessionLedger;
  if (previousToolCensus === undefined) delete process.env.HIMMEL_TOOL_CENSUS;
  else process.env.HIMMEL_TOOL_CENSUS = previousToolCensus;
  if (previousHookChainSkipLog === undefined) delete process.env.RUN_HOOK_CHAIN_SKIP_LOG;
  else process.env.RUN_HOOK_CHAIN_SKIP_LOG = previousHookChainSkipLog;
  if (previousEvalRuns === undefined) Reflect.deleteProperty(process.env, "HIMMEL_EVAL_RUNS_LEDGER");
  else process.env.HIMMEL_EVAL_RUNS_LEDGER = previousEvalRuns;
  rmSync(tmp, { recursive: true, force: true });
});

const NOW = Date.parse("2026-07-13T12:00:00Z");

function epoch(iso: string): number {
  return Math.floor(Date.parse(iso) / 1000);
}

function flowStart(flow: string, runId: string, firedAt: string): FlowRunStart {
  return {
    v: 1,
    ev: "start",
    flow,
    run_id: runId,
    fired_at: firedAt,
    host: "test-host",
    lane: "claude",
    model: "opus",
    task_name: null,
    log_path: null,
    pid: 123,
  };
}

function flowEnd(flow: string, runId: string, endedAt: string, outcome: FlowRunEnd["outcome"], items: number | null): FlowRunEnd {
  return {
    v: 1,
    ev: "end",
    flow,
    run_id: runId,
    ended_at: endedAt,
    exit_code: outcome === "error" ? 1 : 0,
    outcome,
    items_processed: items,
    note: null,
  };
}

function quota(partial: Partial<QuotaGaugeRecord>): QuotaGaugeRecord {
  return {
    v: 1,
    ts: "2026-07-13T11:59:30Z",
    lane: "glm",
    source: "test",
    used_pct: 62,
    window: "5h",
    reset_at: null,
    tier: null,
    glm_peak: false,
    note: null,
    ...partial,
  };
}

function writeLines(path: string, lines: string[]): void {
  writeFileSync(path, lines.join("\n") + "\n");
}

function normalizeMetrics(body: string): string {
  return body.replace(/^flow_exporter_scrape_duration_seconds .+$/m, "flow_exporter_scrape_duration_seconds 0");
}

test("golden scrape folds active and rotated flow ledgers", async () => {
  const ledger = join(tmp, "flow-runs.jsonl");
  const config = join(tmp, "observability.json");
  writeFileSync(config, JSON.stringify({
    flows: [
      { name: "pipeline-harvest", cadence_seconds: 86400, stall_deadline_seconds: 7200 },
      { name: "pipeline-synthesize", cadence_seconds: 3600 },
      { name: "pipeline-silent", cadence_seconds: 60 },
    ],
  }));
  writeLines(ledger + ".1", [
    serializeFlowRunStart(flowStart("pipeline-harvest", "h1", "2026-07-12T09:00:00Z")),
    serializeFlowRunEnd(flowEnd("pipeline-harvest", "h1", "2026-07-12T10:00:00Z", "complete", 17)),
    serializeFlowRunStart(flowStart("pipeline-synthesize", "s1", "2026-07-12T11:00:00Z")),
    serializeFlowRunEnd(flowEnd("pipeline-synthesize", "s1", "2026-07-12T11:05:00Z", "truncated", null)),
  ]);
  writeLines(ledger, [
    serializeFlowRunStart(flowStart("pipeline-harvest", "h2", "2026-07-13T08:00:00Z")),
    serializeFlowRunEnd(flowEnd("pipeline-harvest", "h2", "2026-07-13T08:15:00Z", "error", 3)),
    serializeFlowRunStart(flowStart("pipeline-harvest", "h3", "2026-07-13T11:50:00Z")),
  ]);

  const body = normalizeMetrics(await renderMetrics({
    nowMs: NOW,
    configPath: config,
    flowLedgerPath: ledger,
    quotaLedgerPath: join(tmp, "missing-quota.jsonl"),
    lanesPath: join(tmp, "empty-lanes.json"),
    platform: "linux",
    procRoot: mkdtempSync(join(tmp, "empty-proc-")),
  }));

  expect(body).toBe(`# HELP flow_run_last_success_timestamp Epoch seconds of the last complete run end row in the 14d ledger window.
# TYPE flow_run_last_success_timestamp gauge
flow_run_last_success_timestamp{flow="pipeline-harvest"} ${epoch("2026-07-12T10:00:00Z")}
# HELP flow_run_outcome_total Runs by outcome in the sliding 14d ledger window; exporter restarts and window slides can reset this counter. \`stalled\` = an unpaired start past its deadline whose process is alive or unprobeable; \`abandoned\` = the same, but the pid was confirmed dead on this host.
# TYPE flow_run_outcome_total counter
flow_run_outcome_total{flow="pipeline-harvest",outcome="complete"} 1
flow_run_outcome_total{flow="pipeline-harvest",outcome="truncated"} 0
flow_run_outcome_total{flow="pipeline-harvest",outcome="error"} 1
flow_run_outcome_total{flow="pipeline-harvest",outcome="stalled"} 0
flow_run_outcome_total{flow="pipeline-harvest",outcome="abandoned"} 0
flow_run_outcome_total{flow="pipeline-synthesize",outcome="complete"} 0
flow_run_outcome_total{flow="pipeline-synthesize",outcome="truncated"} 1
flow_run_outcome_total{flow="pipeline-synthesize",outcome="error"} 0
flow_run_outcome_total{flow="pipeline-synthesize",outcome="stalled"} 0
flow_run_outcome_total{flow="pipeline-synthesize",outcome="abandoned"} 0
# HELP flow_run_last_failure_timestamp Epoch seconds of the most recent truncated or error run end row per flow in the 14d ledger window; alert on recency, not on flow_run_outcome_total. Omitted when the window holds no such row.
# TYPE flow_run_last_failure_timestamp gauge
flow_run_last_failure_timestamp{flow="pipeline-harvest",outcome="error"} ${epoch("2026-07-13T08:15:00Z")}
flow_run_last_failure_timestamp{flow="pipeline-synthesize",outcome="truncated"} ${epoch("2026-07-12T11:05:00Z")}
# HELP flow_run_stalled_current Unpaired starts past their stall deadline right now (pid alive or unprobeable, inside the stalled alert TTL); drops to 0 when the run ends or ages out.
# TYPE flow_run_stalled_current gauge
flow_run_stalled_current{flow="pipeline-harvest"} 0
flow_run_stalled_current{flow="pipeline-synthesize"} 0
# HELP flow_run_items_processed Last ended run items_processed value; null is omitted.
# TYPE flow_run_items_processed gauge
flow_run_items_processed{flow="pipeline-harvest"} 3
# HELP flow_run_items_processed_total Sum of non-null items_processed values in the sliding 14d ledger window.
# TYPE flow_run_items_processed_total counter
flow_run_items_processed_total{flow="pipeline-harvest"} 20
# HELP flow_run_in_flight Unpaired start rows still within the flow stall deadline.
# TYPE flow_run_in_flight gauge
flow_run_in_flight{flow="pipeline-harvest"} 1
flow_run_in_flight{flow="pipeline-silent"} 0
flow_run_in_flight{flow="pipeline-synthesize"} 0
# HELP flow_cadence_seconds Declared cadence_seconds from observability.json, verbatim.
# TYPE flow_cadence_seconds gauge
flow_cadence_seconds{flow="pipeline-harvest"} 86400
flow_cadence_seconds{flow="pipeline-silent"} 60
flow_cadence_seconds{flow="pipeline-synthesize"} 3600
# hook_chain_budget_events_recent: skip log absent, reporting 0
# HELP hook_chain_budget_events_recent Hook-chain members that blew their time budget in the last 10 minutes, by action (\`skip\` = the guard silently did not evaluate the tool call, \`deny\` = the tool call was refused fail-closed). Folded from the skip log scripts/hooks/run-hook-with-bash.js writes. A GAUGE over a sliding window, deliberately NOT a window-folded counter: a folded counter reads its own window slide as a reset, which is how increase() invents phantom spikes. Both actions are always emitted, 0 included, so a quiet box renders Normal instead of Grafana NoData.
# TYPE hook_chain_budget_events_recent gauge
hook_chain_budget_events_recent{action="deny"} 0
hook_chain_budget_events_recent{action="skip"} 0
# HELP hook_chain_skip_log_unreadable Count of hook-chain skip logs that exist but could not be read, plus 1 if the .claude/worktrees directory exists but could not be enumerated. Always emitted, 0 when healthy. Non-zero means this early-warning signal is degraded and hook_chain_budget_events_recent may be under-counting — the budget alerts cannot be trusted while this is set.
# TYPE hook_chain_skip_log_unreadable gauge
hook_chain_skip_log_unreadable 0
# HELP quiet_run_orphan_count quiet-run.sh suites whose owning session is gone (kind=suite) and tail -f followers of a quiet-run log with no remaining writer (kind=tail).
# TYPE quiet_run_orphan_count gauge
quiet_run_orphan_count{kind="suite"} 0
quiet_run_orphan_count{kind="tail"} 0
# HELP flow_exporter_scrape_duration_seconds Wall-clock duration of this exporter scrape.
# TYPE flow_exporter_scrape_duration_seconds gauge
flow_exporter_scrape_duration_seconds 0
# HELP flow_exporter_ledger_rows Parsed flow-run ledger rows inside the 14d window.
# TYPE flow_exporter_ledger_rows gauge
flow_exporter_ledger_rows 7
# HELP session_runs_ledger_rows Parsed session-run ledger rows inside the 14d window; exporter self-health parity with flow_exporter_ledger_rows.
# TYPE session_runs_ledger_rows gauge
session_runs_ledger_rows 0
`);
  expect(body).not.toContain('flow_run_last_success_timestamp{flow="pipeline-silent"');
  expect(body).not.toContain('flow_run_items_processed{flow="pipeline-synthesize"');
});

test("flow_cadence_seconds omits flows with no declared cadence_seconds, never fabricates one", async () => {
  const ledger = join(tmp, "flow-runs.jsonl");
  const config = join(tmp, "observability.json");
  writeFileSync(config, JSON.stringify({
    flows: [
      { name: "has-cadence", cadence_seconds: 43200 },
      { name: "no-cadence" },
    ],
  }));
  writeLines(ledger, [
    serializeFlowRunStart(flowStart("has-cadence", "a1", "2026-07-13T11:00:00Z")),
    serializeFlowRunEnd(flowEnd("has-cadence", "a1", "2026-07-13T11:05:00Z", "complete", 1)),
  ]);
  const body = await renderMetrics({
    nowMs: NOW,
    configPath: config,
    flowLedgerPath: ledger,
    quotaLedgerPath: join(tmp, "none"),
    lanesPath: join(tmp, "no-lanes.json"),
  });
  expect(body).toContain('flow_cadence_seconds{flow="has-cadence"} 43200');
  expect(body).not.toContain('flow_cadence_seconds{flow="no-cadence"}');
});

test("fetch-health probe runner state roundtrips through exporter metrics", async () => {
  const ledger = join(tmp, "flow-runs.jsonl");
  const state = join(tmp, "fetch-health.json");
  const producer = join(import.meta.dir, "..", "luna", "fetch-health.py");
  const fixture = `
import importlib.util
import sys
from datetime import datetime, timezone

spec = importlib.util.spec_from_file_location("fetch_health", sys.argv[1])
module = importlib.util.module_from_spec(spec)
sys.modules[spec.name] = module
spec.loader.exec_module(module)
module.utc_now = lambda: datetime(2026, 8, 1, tzinfo=timezone.utc)
module.run_probes = lambda env: {"reddit": module.ProbeResult("ok", "known-good")}
assert module.main(["--state", sys.argv[2]]) == 0
module.utc_now = lambda: datetime(2026, 8, 2, tzinfo=timezone.utc)
module.run_probes = lambda env: {
    "reddit": module.ProbeResult("auth-or-cookie-expired", "secret payload must not render"),
    "x-fxtwitter": module.ProbeResult("ok", "known-good"),
}
raise SystemExit(module.main(["--state", sys.argv[2]]))
`;
  let probe = spawnSync(process.env.PYTHON ?? "python3", ["-c", fixture, producer, state], { encoding: "utf8" });
  if (probe.error && !process.env.PYTHON) {
    probe = spawnSync("python", ["-c", fixture, producer, state], { encoding: "utf8" });
  }
  expect(probe.error).toBeUndefined();
  expect(probe.status).toBe(1);
  writeLines(ledger, []);

  const body = await renderMetrics({
    nowMs: NOW,
    configPath: join(tmp, "missing-observability.json"),
    flowLedgerPath: ledger,
    quotaLedgerPath: join(tmp, "none"),
    lanesPath: join(tmp, "no-lanes.json"),
    platform: "linux",
    fetchHealthStatePath: state,
  });

  expect(body).toContain('# HELP clip_fetch_source_status One-hot daily fetch-health classification for each live Luna clip source.');
  expect(body).toContain('clip_fetch_source_status{source="reddit",status="auth-or-cookie-expired"} 1');
  expect(body).toContain('clip_fetch_source_status{source="reddit",status="ok"} 0');
  expect(body).toContain('clip_fetch_source_status{source="x-fxtwitter",status="ok"} 1');
  expect(body).toContain('clip_fetch_source_last_success_timestamp{source="reddit"} 1785542400');
  expect(body).not.toContain("secret payload must not render");
});

test("fetch-health state is passive and fail-soft", async () => {
  const ledger = join(tmp, "flow-runs.jsonl");
  const malformed = join(tmp, "fetch-health.json");
  writeLines(ledger, []);
  writeFileSync(malformed, "{not-json");

  const failed = await renderMetrics({
    nowMs: NOW,
    configPath: join(tmp, "missing-observability.json"),
    flowLedgerPath: ledger,
    quotaLedgerPath: join(tmp, "none"),
    lanesPath: join(tmp, "no-lanes.json"),
    platform: "linux",
    fetchHealthStatePath: malformed,
  });
  expect(failed).toContain("# clip_fetch_source_* omitted:");
  expect(failed).not.toContain("clip_fetch_source_status{");

  const missing = await renderMetrics({
    nowMs: NOW,
    configPath: join(tmp, "missing-observability.json"),
    flowLedgerPath: ledger,
    quotaLedgerPath: join(tmp, "none"),
    lanesPath: join(tmp, "no-lanes.json"),
    platform: "linux",
    fetchHealthStatePath: join(tmp, "absent.json"),
  });
  expect(missing).not.toContain("clip_fetch_source_");
});

test("tool-call census exports per-guard distinct-session denial series", async () => {
  const ledger = join(tmp, "flow-runs.jsonl");
  const census = join(tmp, "tool-call-census.jsonl");
  writeLines(ledger, []);
  const session = (id: string, project: string, endedAt: string, denials: Record<string, number>) =>
    JSON.stringify({
      session_id: id, project, started_at: "2026-07-13T09:00:00.000Z", ended_at: endedAt,
      tool_calls: { Bash: { calls: 1, errors: 0 } }, total_calls: 1, total_errors: 0, denials,
    });
  writeLines(census, [
    session("s1", "himmel", "2026-07-13T11:00:00.000Z", { guardA: 1 }),
    session("s2", "himmel", "2026-07-13T11:10:00.000Z", { guardA: 3 }),
    session("s3", "himmel", "2026-07-13T11:20:00.000Z", { guardB: 1 }),
    session("s4", "himmel", "2026-07-09T11:00:00.000Z", { guardA: 9 }),
  ]);

  const body = await renderMetrics({
    nowMs: NOW,
    configPath: join(tmp, "missing-observability.json"),
    flowLedgerPath: ledger,
    quotaLedgerPath: join(tmp, "none"),
    lanesPath: join(tmp, "no-lanes.json"),
    platform: "linux",
    toolCensusPath: census,
  });

  expect(body).toContain('himmel_tool_denial_sessions{guard="guardA",project="himmel"} 2');
  expect(body).toContain('himmel_tool_denial_sessions{guard="guardB",project="himmel"} 1');
  expect(body).toContain('himmel_tool_denial_max_per_session{guard="guardA",project="himmel"} 3');
  expect(body).toContain('himmel_tool_denial_max_per_session{guard="guardB",project="himmel"} 1');
  expect(body).toContain('himmel_tool_sessions{project="himmel"} 3');
  expect(body).toContain('himmel_tool_denials_total{class="guardA",project="himmel"} 4');
});

test("tool-call census exports per-tool call/error and per-class denial counters", async () => {
  const ledger = join(tmp, "flow-runs.jsonl");
  const census = join(tmp, "tool-call-census.jsonl");
  writeLines(ledger, []);
  writeLines(census, [
    JSON.stringify({
      session_id: "s1", project: "himmel",
      started_at: "2026-07-13T09:00:00.000Z", ended_at: "2026-07-13T11:00:00.000Z",
      tool_calls: { Bash: { calls: 7, errors: 2 }, mcp__qmd__query: { calls: 3, errors: 0 } },
      total_calls: 10, total_errors: 2, denials: { "block-read-secrets": 1 },
    }),
    JSON.stringify({
      session_id: "s2", project: "himmel",
      started_at: "2026-07-13T10:00:00.000Z", ended_at: "2026-07-13T11:30:00.000Z",
      tool_calls: { Bash: { calls: 5, errors: 0 } },
      total_calls: 5, total_errors: 0, denials: { "auto-mode-classifier": 2 },
    }),
    JSON.stringify({
      session_id: "s3", project: "luna",
      started_at: "2026-07-09T10:00:00.000Z", ended_at: "2026-07-09T11:00:00.000Z",
      tool_calls: { Bash: { calls: 99, errors: 9 } },
      total_calls: 99, total_errors: 9, denials: {},
    }),
    JSON.stringify({
      session_id: "s4", project: "future",
      started_at: "2026-07-13T20:00:00.000Z", ended_at: "2026-07-13T21:00:00.000Z",
      tool_calls: { Bash: { calls: 41, errors: 4 } },
      total_calls: 41, total_errors: 4, denials: {},
    }),
    "{not-json",
  ]);

  const body = await renderMetrics({
    nowMs: NOW,
    configPath: join(tmp, "missing-observability.json"),
    flowLedgerPath: ledger,
    quotaLedgerPath: join(tmp, "none"),
    lanesPath: join(tmp, "no-lanes.json"),
    platform: "linux",
    toolCensusPath: census,
  });

  expect(body).toContain("# TYPE himmel_tool_calls_total counter");
  expect(body).toContain('himmel_tool_calls_total{project="himmel",tool="Bash"} 12');
  expect(body).toContain('himmel_tool_calls_total{project="himmel",tool="mcp__qmd__query"} 3');
  expect(body).toContain('himmel_tool_errors_total{project="himmel",tool="Bash"} 2');
  expect(body).toContain('himmel_tool_errors_total{project="himmel",tool="mcp__qmd__query"} 0');
  expect(body).toContain('himmel_tool_denials_total{class="auto-mode-classifier",project="himmel"} 2');
  expect(body).toContain('himmel_tool_denials_total{class="block-read-secrets",project="himmel"} 1');
  expect(body).not.toContain('project="luna"');
  expect(body).not.toContain('project="future"');
  expect(body).toContain("# himmel_tool_* partial: 1 unparseable census row(s) skipped");

  const missing = await renderMetrics({
    nowMs: NOW,
    configPath: join(tmp, "missing-observability.json"),
    flowLedgerPath: ledger,
    quotaLedgerPath: join(tmp, "none"),
    lanesPath: join(tmp, "no-lanes.json"),
    platform: "linux",
    toolCensusPath: join(tmp, "absent-census.jsonl"),
  });
  expect(missing).not.toContain("himmel_tool_");
});

test("hook-chain budget events count skip/deny rows in the trailing 10m window, dropping stale/future rows silently and counting malformed/unparseable/unknown-action rows as partial", async () => {
  const ledger = join(tmp, "flow-runs.jsonl");
  const skipLog = join(tmp, "hook-chain-skips.jsonl");
  writeLines(ledger, []);
  writeLines(skipLog, [
    JSON.stringify({ ts: "2026-07-13T11:55:00.000Z", action: "skip", member: "block-edit-live-settings.sh", budget: 3043, elapsed: 3054, reason: "ETIMEDOUT" }),
    JSON.stringify({ ts: "2026-07-13T11:56:30.000Z", action: "skip", member: "check-worktree-isolation.sh", budget: 3000, elapsed: 3100, reason: "ETIMEDOUT" }),
    JSON.stringify({ ts: "2026-07-13T11:59:59.000Z", action: "deny", member: "block-read-secrets.sh", budget: 3043, elapsed: 3200, reason: "ETIMEDOUT" }),
    JSON.stringify({ ts: "2026-07-13T11:00:00.000Z", action: "skip", member: "old.sh", budget: 3000, elapsed: 3050, reason: "ETIMEDOUT" }),
    JSON.stringify({ ts: "2026-07-13T12:10:00.000Z", action: "skip", member: "future.sh", budget: 3000, elapsed: 3050, reason: "ETIMEDOUT" }),
    "{not-json",
    JSON.stringify({ ts: "not-a-date", action: "skip", member: "badts.sh", budget: 3000, elapsed: 3050, reason: "ETIMEDOUT" }),
    JSON.stringify({ ts: "2026-07-13T11:57:00.000Z", action: "warn", member: "weird.sh", budget: 3000, elapsed: 3050, reason: "ETIMEDOUT" }),
  ]);

  const body = await renderMetrics({
    nowMs: NOW,
    configPath: join(tmp, "missing-observability.json"),
    flowLedgerPath: ledger,
    quotaLedgerPath: join(tmp, "none"),
    lanesPath: join(tmp, "no-lanes.json"),
    platform: "linux",
    hookChainSkipLogPath: skipLog,
  });

  expect(body).toContain("# TYPE hook_chain_budget_events_recent gauge");
  expect(body).toContain('hook_chain_budget_events_recent{action="deny"} 1');
  expect(body).toContain('hook_chain_budget_events_recent{action="skip"} 2');
  expect(body).toContain("# hook_chain_budget_events_recent partial: 3 malformed or unrecognised skip-log row(s) skipped");
  expect(body).toContain("hook_chain_skip_log_unreadable 0");
});

test("hook-chain budget events emit both actions at 0 plus the absent-log comment when the skip log does not exist", async () => {
  const ledger = join(tmp, "flow-runs.jsonl");
  writeLines(ledger, []);

  const body = await renderMetrics({
    nowMs: NOW,
    configPath: join(tmp, "missing-observability.json"),
    flowLedgerPath: ledger,
    quotaLedgerPath: join(tmp, "none"),
    lanesPath: join(tmp, "no-lanes.json"),
    platform: "linux",
    hookChainSkipLogPath: join(tmp, "absent-hook-chain-skips.jsonl"),
  });

  expect(body).toContain("# hook_chain_budget_events_recent: skip log absent, reporting 0");
  expect(body).toContain('hook_chain_budget_events_recent{action="deny"} 0');
  expect(body).toContain('hook_chain_budget_events_recent{action="skip"} 0');
  expect(body).toContain("hook_chain_skip_log_unreadable 0");
});

test("hook-chain budget events omit the whole family (no series, only the omitted comment) when the skip log exists but cannot be read", async () => {
  const ledger = join(tmp, "flow-runs.jsonl");
  writeLines(ledger, []);
  const skipLog = join(tmp, "unreadable-hook-chain-skips.jsonl");
  mkdirSync(skipLog, { recursive: true });

  const body = await renderMetrics({
    nowMs: NOW,
    configPath: join(tmp, "missing-observability.json"),
    flowLedgerPath: ledger,
    quotaLedgerPath: join(tmp, "none"),
    lanesPath: join(tmp, "no-lanes.json"),
    platform: "linux",
    hookChainSkipLogPath: skipLog,
  });

  expect(body).toMatch(/# hook_chain_budget_events_recent omitted: /);
  expect(body).not.toMatch(/^hook_chain_budget_events_recent\{/m);
  expect(body).toContain("hook_chain_skip_log_unreadable 1");
});

test("hook-chain budget events fold the primary checkout's log with every worktree's own log (finding 1)", () => {
  const repoRoot = join(tmp, "fake-checkout");
  const primaryLog = join(repoRoot, ".claude", "logs", "hook-chain-skips.jsonl");
  const wtALog = join(repoRoot, ".claude", "worktrees", "wt-a", ".claude", "logs", "hook-chain-skips.jsonl");
  const wtBLog = join(repoRoot, ".claude", "worktrees", "wt-b", ".claude", "logs", "hook-chain-skips.jsonl");
  mkdirSync(join(repoRoot, ".claude", "logs"), { recursive: true });
  mkdirSync(join(repoRoot, ".claude", "worktrees", "wt-a", ".claude", "logs"), { recursive: true });
  mkdirSync(join(repoRoot, ".claude", "worktrees", "wt-b", ".claude", "logs"), { recursive: true });
  writeLines(primaryLog, [
    JSON.stringify({ ts: "2026-07-13T11:55:00.000Z", action: "skip", member: "primary.sh", budget: 3000, elapsed: 3050, reason: "ETIMEDOUT" }),
  ]);
  writeLines(wtALog, [
    JSON.stringify({ ts: "2026-07-13T11:56:00.000Z", action: "skip", member: "wt-a.sh", budget: 3000, elapsed: 3050, reason: "ETIMEDOUT" }),
    JSON.stringify({ ts: "2026-07-13T11:57:00.000Z", action: "deny", member: "wt-a-2.sh", budget: 3000, elapsed: 3200, reason: "ETIMEDOUT" }),
  ]);
  writeLines(wtBLog, [
    JSON.stringify({ ts: "2026-07-13T11:58:00.000Z", action: "deny", member: "wt-b.sh", budget: 3000, elapsed: 3200, reason: "ETIMEDOUT" }),
  ]);

  const { paths, worktreesDirUnreadable } = defaultHookChainSkipLogPaths({}, repoRoot);
  expect(paths.sort()).toEqual([primaryLog, wtALog, wtBLog].sort());
  expect(worktreesDirUnreadable).toBe(false);

  const { lines } = hookChainMetrics(paths, NOW);
  expect(lines).toContain('hook_chain_budget_events_recent{action="deny"} 2');
  expect(lines).toContain('hook_chain_budget_events_recent{action="skip"} 2');
});

test("hook-chain budget events explicit path option reads exactly that file, never a sibling log (finding 1)", async () => {
  const ledger = join(tmp, "flow-runs.jsonl");
  writeLines(ledger, []);
  const targetLog = join(tmp, "target-hook-chain-skips.jsonl");
  const siblingLog = join(tmp, "sibling-hook-chain-skips.jsonl");
  writeLines(targetLog, [
    JSON.stringify({ ts: "2026-07-13T11:55:00.000Z", action: "skip", member: "target.sh", budget: 3000, elapsed: 3050, reason: "ETIMEDOUT" }),
  ]);
  writeLines(siblingLog, [
    JSON.stringify({ ts: "2026-07-13T11:56:00.000Z", action: "deny", member: "sibling.sh", budget: 3000, elapsed: 3200, reason: "ETIMEDOUT" }),
    JSON.stringify({ ts: "2026-07-13T11:57:00.000Z", action: "deny", member: "sibling-2.sh", budget: 3000, elapsed: 3200, reason: "ETIMEDOUT" }),
  ]);

  const body = await renderMetrics({
    nowMs: NOW,
    configPath: join(tmp, "missing-observability.json"),
    flowLedgerPath: ledger,
    quotaLedgerPath: join(tmp, "none"),
    lanesPath: join(tmp, "no-lanes.json"),
    platform: "linux",
    hookChainSkipLogPath: targetLog,
  });

  expect(body).toContain('hook_chain_budget_events_recent{action="skip"} 1');
  expect(body).toContain('hook_chain_budget_events_recent{action="deny"} 0');
});

test("hook-chain budget events keep the other logs' counts when one log in the fold is unreadable (finding 1)", () => {
  const readableA = join(tmp, "readable-a-hook-chain-skips.jsonl");
  const readableC = join(tmp, "readable-c-hook-chain-skips.jsonl");
  const unreadableB = join(tmp, "unreadable-b-hook-chain-skips.jsonl");
  writeLines(readableA, [
    JSON.stringify({ ts: "2026-07-13T11:55:00.000Z", action: "skip", member: "a.sh", budget: 3000, elapsed: 3050, reason: "ETIMEDOUT" }),
  ]);
  writeLines(readableC, [
    JSON.stringify({ ts: "2026-07-13T11:56:00.000Z", action: "deny", member: "c.sh", budget: 3000, elapsed: 3200, reason: "ETIMEDOUT" }),
  ]);
  mkdirSync(unreadableB, { recursive: true });

  const { lines, comments, unreadableCount } = hookChainMetrics([readableA, unreadableB, readableC], NOW);

  expect(lines).toContain('hook_chain_budget_events_recent{action="skip"} 1');
  expect(lines).toContain('hook_chain_budget_events_recent{action="deny"} 1');
  expect(comments.some((c) => c.includes("1 skip log(s) unreadable"))).toBe(true);
  expect(unreadableCount).toBe(1);
});

test("hook_chain_skip_log_unreadable gauge is 1 when the worktrees directory exists but cannot be enumerated, not when it is simply absent (CR follow-up)", () => {
  const unreadableRoot = join(tmp, "fake-checkout-unreadable-worktrees");
  mkdirSync(join(unreadableRoot, ".claude", "logs"), { recursive: true });
  writeFileSync(join(unreadableRoot, ".claude", "worktrees"), "not a directory");

  const unreadable = defaultHookChainSkipLogPaths({}, unreadableRoot);
  expect(unreadable.worktreesDirUnreadable).toBe(true);
  expect(unreadable.paths).toEqual([join(unreadableRoot, ".claude", "logs", "hook-chain-skips.jsonl")]);
  expect(hookChainSkipLogUnreadableMetrics(0, unreadable.worktreesDirUnreadable)).toContain("hook_chain_skip_log_unreadable 1");

  const absentRoot = join(tmp, "fake-checkout-no-worktrees");
  mkdirSync(join(absentRoot, ".claude", "logs"), { recursive: true });

  const absent = defaultHookChainSkipLogPaths({}, absentRoot);
  expect(absent.worktreesDirUnreadable).toBe(false);
  expect(absent.paths).toEqual([join(absentRoot, ".claude", "logs", "hook-chain-skips.jsonl")]);
  expect(hookChainSkipLogUnreadableMetrics(0, absent.worktreesDirUnreadable)).toContain("hook_chain_skip_log_unreadable 0");
});

test("stall inference separates expired unpaired starts from in-flight starts", async () => {
  const ledger = join(tmp, "flow-runs.jsonl");
  const config = join(tmp, "observability.json");
  writeFileSync(config, JSON.stringify({ flows: [{ name: "short-flow", cadence_seconds: 100 }] }));
  writeLines(ledger, [
    serializeFlowRunStart(flowStart("short-flow", "old", "2026-07-13T11:55:00Z")),
    serializeFlowRunStart(flowStart("short-flow", "new", "2026-07-13T11:58:20Z")),
  ]);
  const body = await renderMetrics({ nowMs: NOW, configPath: config, flowLedgerPath: ledger, quotaLedgerPath: join(tmp, "none"), lanesPath: join(tmp, "no-lanes.json") });
  expect(body).toContain('flow_run_outcome_total{flow="short-flow",outcome="stalled"} 1');
  expect(body).toContain('flow_run_in_flight{flow="short-flow"} 1');
});

test("active ledger without config uses default six-hour stall deadline", async () => {
  const ledger = join(tmp, "flow-runs.jsonl");
  writeLines(ledger, [
    serializeFlowRunStart(flowStart("unconfigured-flow", "old", "2026-07-13T04:59:00Z")),
  ]);
  const body = await renderMetrics({
    nowMs: NOW,
    configPath: join(tmp, "missing-observability.json"),
    flowLedgerPath: ledger,
    quotaLedgerPath: join(tmp, "none"),
    lanesPath: join(tmp, "no-lanes.json"),
  });
  expect(body).toContain('flow_run_outcome_total{flow="unconfigured-flow",outcome="stalled"} 1');
  expect(body).toContain('flow_run_in_flight{flow="unconfigured-flow"} 0');
});

test("a stalled run past FLOW_STALLED_ALERT_TTL_SECONDS drops out of flow_run_outcome_total{outcome=stalled}", async () => {
  const ledger = join(tmp, "flow-runs.jsonl");
  writeLines(ledger, [
    serializeFlowRunStart(flowStart("hermes-invoke", "recent", "2026-07-13T05:00:00Z")),
    serializeFlowRunStart(flowStart("hermes-invoke", "old", "2026-07-12T05:00:00Z")),
  ]);
  const body = await renderMetrics({
    nowMs: NOW,
    configPath: join(tmp, "missing-observability.json"),
    flowLedgerPath: ledger,
    quotaLedgerPath: join(tmp, "none"),
    lanesPath: join(tmp, "no-lanes.json"),
  });
  expect(body).toContain('flow_run_outcome_total{flow="hermes-invoke",outcome="stalled"} 1');
});

test("the stall alert TTL is measured from when a run BECAME stalled, not from raw age — a stall deadline >= the TTL must still let a recently-stalled run count", async () => {
  const ledger = join(tmp, "flow-runs.jsonl");
  const config = join(tmp, "observability.json");
  writeFileSync(config, JSON.stringify({ flows: [{ name: "slow-flow", stall_deadline_seconds: 25 * 60 * 60 }] }));
  writeLines(ledger, [
    serializeFlowRunStart(flowStart("slow-flow", "just-stalled", "2026-07-12T10:00:00Z")),
  ]);
  const body = await renderMetrics({ nowMs: NOW, configPath: config, flowLedgerPath: ledger, quotaLedgerPath: join(tmp, "none"), lanesPath: join(tmp, "no-lanes.json") });
  expect(body).toContain('flow_run_outcome_total{flow="slow-flow",outcome="stalled"} 1');
});

test("last-failure timestamp keeps the newest truncated/error end per flow and outcome", async () => {
  const ledger = join(tmp, "flow-runs.jsonl");
  writeLines(ledger, [
    serializeFlowRunEnd(flowEnd("f", "a", "2026-07-13T09:00:00Z", "error", null)),
    serializeFlowRunEnd(flowEnd("f", "b", "2026-07-13T10:00:00Z", "error", null)),
    serializeFlowRunEnd(flowEnd("f", "c", "2026-07-13T09:30:00Z", "error", null)),
    serializeFlowRunEnd(flowEnd("f", "d", "2026-07-13T08:00:00Z", "truncated", null)),
    serializeFlowRunEnd(flowEnd("f", "e", "2026-07-13T11:00:00Z", "complete", null)),
    serializeFlowRunEnd(flowEnd("ok-only", "g", "2026-07-13T11:00:00Z", "complete", null)),
  ]);
  const body = await renderMetrics({ nowMs: NOW, configPath: join(tmp, "missing-observability.json"), flowLedgerPath: ledger, quotaLedgerPath: join(tmp, "none"), lanesPath: join(tmp, "no-lanes.json") });
  expect(body).toContain(`flow_run_last_failure_timestamp{flow="f",outcome="error"} ${epoch("2026-07-13T10:00:00Z")}`);
  expect(body).toContain(`flow_run_last_failure_timestamp{flow="f",outcome="truncated"} ${epoch("2026-07-13T08:00:00Z")}`);
  expect(body).not.toContain('flow_run_last_failure_timestamp{flow="ok-only"');
});

test("a failure that aged out of the ledger window leaves no last-failure series", async () => {
  const ledger = join(tmp, "flow-runs.jsonl");
  writeLines(ledger, [serializeFlowRunEnd(flowEnd("f", "old", "2026-06-01T09:00:00Z", "error", null))]);
  const body = await renderMetrics({ nowMs: NOW, configPath: join(tmp, "missing-observability.json"), flowLedgerPath: ledger, quotaLedgerPath: join(tmp, "none"), lanesPath: join(tmp, "no-lanes.json") });
  expect(body).not.toContain("flow_run_last_failure_timestamp{");
});

test("stalled-current counts expired unpaired starts and falls to 0 once the run ends", async () => {
  const ledger = join(tmp, "flow-runs.jsonl");
  const config = join(tmp, "observability.json");
  writeFileSync(config, JSON.stringify({ flows: [{ name: "short-flow", cadence_seconds: 100 }] }));
  writeLines(ledger, [serializeFlowRunStart(flowStart("short-flow", "old", "2026-07-13T11:55:00Z"))]);
  const args = { nowMs: NOW, configPath: config, flowLedgerPath: ledger, quotaLedgerPath: join(tmp, "none"), lanesPath: join(tmp, "no-lanes.json") };
  expect(await renderMetrics(args)).toContain('flow_run_stalled_current{flow="short-flow"} 1');
  writeLines(ledger, [
    serializeFlowRunStart(flowStart("short-flow", "old", "2026-07-13T11:55:00Z")),
    serializeFlowRunEnd(flowEnd("short-flow", "old", "2026-07-13T11:59:00Z", "complete", null)),
  ]);
  expect(await renderMetrics(args)).toContain('flow_run_stalled_current{flow="short-flow"} 0');
});

test("a ghost row (confirmed-dead pid, same host) becomes abandoned, not stalled", async () => {
  const ledger = join(tmp, "flow-runs.jsonl");
  writeLines(ledger, [
    serializeFlowRunStart({ ...flowStart("hermes-invoke", "ghost", "2026-07-13T05:00:00Z"), pid: 3242214 }),
  ]);
  const probed: number[] = [];
  const body = await renderMetrics({
    nowMs: NOW,
    configPath: join(tmp, "missing-observability.json"),
    flowLedgerPath: ledger,
    quotaLedgerPath: join(tmp, "none"),
    lanesPath: join(tmp, "no-lanes.json"),
    localHost: "test-host",
    pidLivenessRunner: (pids) => { probed.push(...pids); return new Set(); },
  });
  expect(body).toContain('flow_run_outcome_total{flow="hermes-invoke",outcome="abandoned"} 1');
  expect(body).toContain('flow_run_outcome_total{flow="hermes-invoke",outcome="stalled"} 0');
  expect(probed).toEqual([3242214]);
});

test("positive control — a real stall (confirmed-alive pid) still pages", async () => {
  const ledger = join(tmp, "flow-runs.jsonl");
  writeLines(ledger, [
    serializeFlowRunStart({ ...flowStart("hermes-invoke", "real-stall", "2026-07-13T05:00:00Z"), pid: 4242214 }),
  ]);
  const body = await renderMetrics({
    nowMs: NOW,
    configPath: join(tmp, "missing-observability.json"),
    flowLedgerPath: ledger,
    quotaLedgerPath: join(tmp, "none"),
    lanesPath: join(tmp, "no-lanes.json"),
    localHost: "test-host",
    pidLivenessRunner: (pids) => new Set(pids),
  });
  expect(body).toContain('flow_run_outcome_total{flow="hermes-invoke",outcome="stalled"} 1');
  expect(body).toContain('flow_run_outcome_total{flow="hermes-invoke",outcome="abandoned"} 0');
});

test("fail-safe — a row from another host stays stalled and is never probed", async () => {
  const ledger = join(tmp, "flow-runs.jsonl");
  writeLines(ledger, [
    serializeFlowRunStart({ ...flowStart("hermes-invoke", "foreign", "2026-07-13T05:00:00Z"), host: "other-host", pid: 3242214 }),
  ]);
  const probed: number[] = [];
  const body = await renderMetrics({
    nowMs: NOW,
    configPath: join(tmp, "missing-observability.json"),
    flowLedgerPath: ledger,
    quotaLedgerPath: join(tmp, "none"),
    lanesPath: join(tmp, "no-lanes.json"),
    localHost: "test-host",
    pidLivenessRunner: (pids) => { probed.push(...pids); return new Set(); },
  });
  expect(body).toContain('flow_run_outcome_total{flow="hermes-invoke",outcome="stalled"} 1');
  expect(body).toContain('flow_run_outcome_total{flow="hermes-invoke",outcome="abandoned"} 0');
  expect(probed).toEqual([]);
});

test("fail-safe — a start row with no pid stays stalled", async () => {
  const ledger = join(tmp, "flow-runs.jsonl");
  writeLines(ledger, [
    serializeFlowRunStart({ ...flowStart("hermes-invoke", "nopid", "2026-07-13T05:00:00Z"), pid: null }),
  ]);
  const body = await renderMetrics({
    nowMs: NOW,
    configPath: join(tmp, "missing-observability.json"),
    flowLedgerPath: ledger,
    quotaLedgerPath: join(tmp, "none"),
    lanesPath: join(tmp, "no-lanes.json"),
    localHost: "test-host",
    pidLivenessRunner: () => new Set(),
  });
  expect(body).toContain('flow_run_outcome_total{flow="hermes-invoke",outcome="stalled"} 1');
  expect(body).toContain('flow_run_outcome_total{flow="hermes-invoke",outcome="abandoned"} 0');
});

test("an in-flight start is never probed for liveness", async () => {
  const ledger = join(tmp, "flow-runs.jsonl");
  writeLines(ledger, [
    serializeFlowRunStart({ ...flowStart("hermes-invoke", "fresh", "2026-07-13T11:58:00Z"), pid: 3242214 }),
  ]);
  const probed: number[] = [];
  const body = await renderMetrics({
    nowMs: NOW,
    configPath: join(tmp, "missing-observability.json"),
    flowLedgerPath: ledger,
    quotaLedgerPath: join(tmp, "none"),
    lanesPath: join(tmp, "no-lanes.json"),
    localHost: "test-host",
    pidLivenessRunner: (pids) => { probed.push(...pids); return new Set(pids); },
  });
  expect(body).toContain('flow_run_in_flight{flow="hermes-invoke"} 1');
  expect(probed).toEqual([]);
});

test("defaultPidLiveness treats ESRCH as dead and every other outcome (EPERM, an unprobeable error, or no throw) as alive", () => {
  const realKill = process.kill;
  try {
    process.kill = ((pid: number) => {
      if (pid === 1) throw { code: "EINVAL" };
      if (pid === 2) throw { code: "EPERM" };
      if (pid === 3) throw { code: "ESRCH" };
      return true;
    }) as typeof process.kill;
    const alive = defaultPidLiveness([1, 2, 3, 4]);
    expect(alive.has(1)).toBe(true);
    expect(alive.has(2)).toBe(true);
    expect(alive.has(3)).toBe(false);
    expect(alive.has(4)).toBe(true);
  } finally {
    process.kill = realKill;
  }
});

test("lane quota fanout emits real bank readings per lanes.json lane and omits sourceless lanes", async () => {
  const flowLedger = join(tmp, "flow-runs.jsonl");
  const quotaLedger = join(tmp, "quota-gauge.jsonl");
  const lanes = join(tmp, "lanes.json");
  const config = join(tmp, "observability.json");
  const claudeCache = join(tmp, "statusline-usage-cache.json");
  const sessions = join(tmp, "codex-sessions");
  writeLines(flowLedger, []);
  const futureEpoch = Math.floor(NOW / 1000) + 3600;
  writeFileSync(claudeCache, JSON.stringify({
    five_hour: { utilization: 17, resets_at: String(futureEpoch) },
    seven_day: { utilization: 56, resets_at: String(futureEpoch) },
  }));
  const day = join(sessions, "2026", "07", "13");
  mkdirSync(day, { recursive: true });
  writeFileSync(join(day, "rollout-2026-07-13T08-00-03-x.jsonl"), JSON.stringify({
    timestamp: "t", type: "event_msg",
    payload: { type: "token_count", rate_limits: { primary: { used_percent: 76, window_minutes: 10080, resets_at: futureEpoch } } },
  }) + "\n");
  writeLines(quotaLedger, [serializeQuotaGauge(quota({ lane: "glm", used_pct: 3, reset_at: new Date(NOW + 3600_000).toISOString() }))]);
  writeFileSync(lanes, JSON.stringify({ lanes: [
    { id: "sonnet", quota: { bank: "claude" } },
    { id: "codex-t3", quota: { bank: "codex" } },
    { id: "glm", quota: { bank: "glm" } },
    { id: "ollama-local" },
  ] }));
  writeFileSync(config, JSON.stringify({ quota_sources: { claude_cache_path: claudeCache, codex_sessions_dir: sessions } }));

  const body = await renderMetrics({ nowMs: NOW, configPath: config, flowLedgerPath: flowLedger, quotaLedgerPath: quotaLedger, lanesPath: lanes, platform: "linux" });
  expect(body).toContain('# HELP lane_quota_used_pct Bank quota used percent per lanes.json lane and governing window, from live local sources.');
  expect(body).toContain('lane_quota_used_pct{bank="claude",lane="sonnet",window="5h"} 17');
  expect(body).toContain('lane_quota_used_pct{bank="claude",lane="sonnet",window="weekly"} 56');
  expect(body).toContain('lane_quota_used_pct{bank="codex",lane="codex-t3",window="weekly"} 76');
  expect(body).toContain('lane_quota_used_pct{bank="glm",lane="glm",window="5h"} 3');
  expect(body).toContain("# lane_quota_used_pct omitted: lane ollama-local has no machine-readable quota source");
});

test("lane quota fanout fans one bank read across every lane sharing that bank", async () => {
  const flowLedger = join(tmp, "flow-runs.jsonl");
  const lanes = join(tmp, "lanes.json");
  const config = join(tmp, "observability.json");
  const claudeCache = join(tmp, "statusline-usage-cache.json");
  writeLines(flowLedger, []);
  const futureEpoch = Math.floor(NOW / 1000) + 3600;
  writeFileSync(claudeCache, JSON.stringify({
    five_hour: { utilization: 17, resets_at: String(futureEpoch) },
    seven_day: { utilization: 56, resets_at: String(futureEpoch) },
  }));
  writeFileSync(lanes, JSON.stringify({ lanes: [
    { id: "haiku", quota: { bank: "claude" } },
    { id: "sonnet", quota: { bank: "claude" } },
    { id: "opus", quota: { bank: "claude" } },
    { id: "fable", quota: { bank: "claude" } },
  ] }));
  writeFileSync(config, JSON.stringify({ quota_sources: { claude_cache_path: claudeCache, codex_sessions_dir: join(tmp, "absent-sessions") } }));
  const body = await renderMetrics({ nowMs: NOW, configPath: config, flowLedgerPath: flowLedger, quotaLedgerPath: join(tmp, "absent-quota.jsonl"), lanesPath: lanes, platform: "linux" });
  for (const lane of ["haiku", "sonnet", "opus", "fable"]) {
    expect(body).toContain(`lane_quota_used_pct{bank="claude",lane="${lane}",window="5h"} 17`);
    expect(body).toContain(`lane_quota_used_pct{bank="claude",lane="${lane}",window="weekly"} 56`);
  }
});

test("lane quota fanout emits one omit comment per lane when a shared bank has no live reading", async () => {
  const flowLedger = join(tmp, "flow-runs.jsonl");
  const lanes = join(tmp, "lanes.json");
  const config = join(tmp, "observability.json");
  writeLines(flowLedger, []);
  writeFileSync(lanes, JSON.stringify({ lanes: [
    { id: "haiku", quota: { bank: "claude" } },
    { id: "sonnet", quota: { bank: "claude" } },
  ] }));
  writeFileSync(config, JSON.stringify({ quota_sources: { claude_cache_path: join(tmp, "absent-cache.json"), codex_sessions_dir: join(tmp, "absent-sessions") } }));
  const body = await renderMetrics({ nowMs: NOW, configPath: config, flowLedgerPath: flowLedger, quotaLedgerPath: join(tmp, "absent-quota.jsonl"), lanesPath: lanes, platform: "linux" });
  expect(body).toContain("# lane_quota_used_pct omitted: lane haiku (bank claude): statusline cache not found");
  expect(body).toContain("# lane_quota_used_pct omitted: lane sonnet (bank claude): statusline cache not found");
  expect(body).not.toContain('lane_quota_used_pct{');
});

test("luna backlog counts inbox stages and monthly graduations, read-only", async () => {
  const ledger = join(tmp, "flow-runs.jsonl");
  const config = join(tmp, "observability.json");
  const vault = join(tmp, "vault");
  const clippings = join(vault, "Clippings");
  const month = new Date(NOW).toISOString().slice(0, 7);
  const done = join(clippings, "_done", month);
  writeLines(ledger, []);
  writeFileSync(config, JSON.stringify({ vault_path: vault }));
  mkdirSync(done, { recursive: true });
  writeFileSync(join(clippings, "a.md"), "---\nprocessed: true\nharvested_at: 2026-07-01\n---\nbody\n");
  writeFileSync(join(clippings, "b.md"), "---\nharvested_at: 2026-07-02\n---\nbody\n");
  writeFileSync(join(clippings, "c.md"), "---\ntitle: raw\n---\nbody\n");
  writeFileSync(join(done, "old.md"), "graduated\n");

  const body = await renderMetrics({ nowMs: NOW, configPath: config, flowLedgerPath: ledger, quotaLedgerPath: join(tmp, "none"), lanesPath: join(tmp, "no-lanes.json"), platform: "linux", gitRunner: async () => ({ unpushed: null, uncommittedFiles: 0 }) });
  expect(body).toContain('luna_inbox_backlog{stage="unprocessed"} 2');
  expect(body).toContain('luna_inbox_backlog{stage="unharvested"} 1');
  expect(body).toContain("luna_done_graduations_month 1");
});

test("luna git divergence renders unpushed commits and uncommitted files from an injected runner", async () => {
  const ledger = join(tmp, "flow-runs.jsonl");
  const config = join(tmp, "observability.json");
  const vault = join(tmp, "vault");
  writeLines(ledger, []);
  writeFileSync(config, JSON.stringify({ vault_path: vault }));

  const body = await renderMetrics({
    nowMs: NOW, configPath: config, flowLedgerPath: ledger,
    quotaLedgerPath: join(tmp, "none"), lanesPath: join(tmp, "no-lanes.json"),
    platform: "linux",
    gitRunner: async () => ({ unpushed: 9, uncommittedFiles: 2 }),
  });
  expect(body).toContain('# HELP luna_git_unpushed_commits');
  expect(body).toContain("luna_git_unpushed_commits 9");
  expect(body).toContain("luna_git_uncommitted_files 2");
});

test("luna git divergence omits only the unpushed sample when the branch has no upstream", async () => {
  const ledger = join(tmp, "flow-runs.jsonl");
  const config = join(tmp, "observability.json");
  const vault = join(tmp, "vault");
  writeLines(ledger, []);
  writeFileSync(config, JSON.stringify({ vault_path: vault }));

  const body = await renderMetrics({
    nowMs: NOW, configPath: config, flowLedgerPath: ledger,
    quotaLedgerPath: join(tmp, "none"), lanesPath: join(tmp, "no-lanes.json"),
    platform: "linux",
    gitRunner: async () => ({ unpushed: null, uncommittedFiles: 0 }),
  });
  expect(body).not.toContain("luna_git_unpushed_commits ");
  expect(body).toContain("luna_git_uncommitted_files 0");
});

test("luna git divergence family is omitted, fail-soft, when the git runner errors or times out", async () => {
  const ledger = join(tmp, "flow-runs.jsonl");
  const config = join(tmp, "observability.json");
  const vault = join(tmp, "vault");
  writeLines(ledger, []);
  writeFileSync(config, JSON.stringify({ vault_path: vault }));

  const body = await renderMetrics({
    nowMs: NOW, configPath: config, flowLedgerPath: ledger,
    quotaLedgerPath: join(tmp, "none"), lanesPath: join(tmp, "no-lanes.json"),
    platform: "linux",
    gitRunner: async () => { throw new Error("git status timed out"); },
  });
  expect(body).toContain("# luna_git_* omitted: git status timed out");
  expect(body).not.toContain("luna_git_unpushed_commits");
  expect(body).not.toContain("luna_git_uncommitted_files");
});

test("luna git divergence is omitted with no vault_path configured, without invoking the runner", async () => {
  const ledger = join(tmp, "flow-runs.jsonl");
  writeLines(ledger, []);
  let called = false;

  const body = await renderMetrics({
    nowMs: NOW, configPath: join(tmp, "missing-observability.json"), flowLedgerPath: ledger,
    quotaLedgerPath: join(tmp, "none"), lanesPath: join(tmp, "no-lanes.json"),
    gitRunner: async () => { called = true; return { unpushed: 0, uncommittedFiles: 0 }; },
  });
  expect(called).toBe(false);
  expect(body).not.toContain("luna_git_");
});

test("shipped-graph age is omitted entirely with no graphify_repos configured, without invoking the runner", async () => {
  const ledger = join(tmp, "flow-runs.jsonl");
  writeLines(ledger, []);
  let called = false;

  const body = await renderMetrics({
    nowMs: NOW, configPath: join(tmp, "missing-observability.json"), flowLedgerPath: ledger,
    quotaLedgerPath: join(tmp, "none"), lanesPath: join(tmp, "no-lanes.json"),
    graphAgeRunner: async () => { called = true; return { epochSeconds: 0 }; },
  });
  expect(called).toBe(false);
  expect(body).not.toContain("graphify_shipped_graph_");
});

test("shipped-graph age renders age + commit timestamp per corpus from an injected runner", async () => {
  const ledger = join(tmp, "flow-runs.jsonl");
  const config = join(tmp, "observability.json");
  writeLines(ledger, []);
  writeFileSync(config, JSON.stringify({ graphify_repos: [{ corpus: "himmel", repo_path: "C:/himmel" }] }));
  const commitEpoch = Math.floor(NOW / 1000) - 3600;

  const body = await renderMetrics({
    nowMs: NOW, configPath: config, flowLedgerPath: ledger,
    quotaLedgerPath: join(tmp, "none"), lanesPath: join(tmp, "no-lanes.json"),
    graphAgeRunner: async () => ({ epochSeconds: commitEpoch }),
  });
  expect(body).toContain('# HELP graphify_shipped_graph_age_seconds');
  expect(body).toContain(`graphify_shipped_graph_age_seconds{corpus="himmel"} 3600`);
  expect(body).toContain(`graphify_shipped_graph_commit_timestamp{corpus="himmel"} ${commitEpoch}`);
});

test("shipped-graph age omits one corpus (never tracked there) while still rendering another", async () => {
  const ledger = join(tmp, "flow-runs.jsonl");
  const config = join(tmp, "observability.json");
  writeLines(ledger, []);
  writeFileSync(config, JSON.stringify({
    graphify_repos: [
      { corpus: "himmel", repo_path: "C:/himmel" },
      { corpus: "luna", repo_path: "C:/luna" },
    ],
  }));

  const body = await renderMetrics({
    nowMs: NOW, configPath: config, flowLedgerPath: ledger,
    quotaLedgerPath: join(tmp, "none"), lanesPath: join(tmp, "no-lanes.json"),
    graphAgeRunner: async (repoPath) => (repoPath === "C:/luna" ? null : { epochSeconds: Math.floor(NOW / 1000) }),
  });
  expect(body).toContain('graphify_shipped_graph_age_seconds{corpus="himmel"}');
  expect(body).not.toContain('corpus="luna"');
  expect(body).toContain("# graphify_shipped_graph_age_seconds omitted (corpus=luna): graphify-out/graph.json has no commit history on main in this repo (never tracked, or wrong default_branch)");
});

test("shipped-graph age passes each entry's default_branch through to the runner (falls back to main when absent)", async () => {
  const ledger = join(tmp, "flow-runs.jsonl");
  const config = join(tmp, "observability.json");
  writeLines(ledger, []);
  writeFileSync(config, JSON.stringify({
    graphify_repos: [
      { corpus: "himmel", repo_path: "C:/himmel", default_branch: "release/9.9" },
      { corpus: "luna", repo_path: "C:/luna" },
    ],
  }));
  const seenRefs: Record<string, string> = {};

  await renderMetrics({
    nowMs: NOW, configPath: config, flowLedgerPath: ledger,
    quotaLedgerPath: join(tmp, "none"), lanesPath: join(tmp, "no-lanes.json"),
    graphAgeRunner: async (repoPath, ref) => { seenRefs[repoPath] = ref; return { epochSeconds: Math.floor(NOW / 1000) }; },
  });
  expect(seenRefs["C:/himmel"]).toBe("release/9.9");
  expect(seenRefs["C:/luna"]).toBe("main");
});

test("shipped-graph age keys the cache by repo_path+ref: two corpora on the same repo, different branches, render independently", async () => {
  const ledger = join(tmp, "flow-runs.jsonl");
  const config = join(tmp, "observability.json");
  writeLines(ledger, []);
  writeFileSync(config, JSON.stringify({
    graphify_repos: [
      { corpus: "himmel-main", repo_path: "C:/himmel", default_branch: "main" },
      { corpus: "himmel-release", repo_path: "C:/himmel", default_branch: "release/9.9" },
    ],
  }));
  const calls: Array<{ repoPath: string; ref: string }> = [];
  const epochByRef: Record<string, number> = {
    main: Math.floor(NOW / 1000) - 100,
    "release/9.9": Math.floor(NOW / 1000) - 9999,
  };

  const body = await renderMetrics({
    nowMs: NOW, configPath: config, flowLedgerPath: ledger,
    quotaLedgerPath: join(tmp, "none"), lanesPath: join(tmp, "no-lanes.json"),
    graphAgeRunner: async (repoPath, ref) => { calls.push({ repoPath, ref }); return { epochSeconds: epochByRef[ref] }; },
  });
  expect(calls.length).toBe(2);
  expect(body).toContain(`graphify_shipped_graph_age_seconds{corpus="himmel-main"} 100`);
  expect(body).toContain(`graphify_shipped_graph_age_seconds{corpus="himmel-release"} 9999`);
});

test("shipped-graph age cache: a repeat scrape with the SAME repo_path+ref reuses the cache (still just one runner call each)", async () => {
  const ledger = join(tmp, "flow-runs.jsonl");
  const config = join(tmp, "observability.json");
  writeLines(ledger, []);
  writeFileSync(config, JSON.stringify({
    graphify_repos: [
      { corpus: "himmel-main", repo_path: "C:/himmel", default_branch: "main" },
      { corpus: "himmel-release", repo_path: "C:/himmel", default_branch: "release/9.9" },
    ],
  }));
  let calls = 0;
  const cache = createExporterCache();
  const runner = async () => { calls++; return { epochSeconds: Math.floor(NOW / 1000) }; };

  await renderMetrics({ nowMs: NOW, configPath: config, flowLedgerPath: ledger, quotaLedgerPath: join(tmp, "none"), lanesPath: join(tmp, "no-lanes.json"), cache, graphAgeRunner: runner });
  await renderMetrics({ nowMs: NOW + 1000, configPath: config, flowLedgerPath: ledger, quotaLedgerPath: join(tmp, "none"), lanesPath: join(tmp, "no-lanes.json"), cache, graphAgeRunner: runner });
  expect(calls).toBe(2);
});

test("shipped-graph age runs per-repo queries CONCURRENTLY: total wall time stays near one slow call, not the sum of several", async () => {
  const ledger = join(tmp, "flow-runs.jsonl");
  const config = join(tmp, "observability.json");
  writeLines(ledger, []);
  const DELAY_MS = 150;
  writeFileSync(config, JSON.stringify({
    graphify_repos: [
      { corpus: "a", repo_path: "C:/a" },
      { corpus: "b", repo_path: "C:/b" },
      { corpus: "c", repo_path: "C:/c" },
    ],
  }));

  const start = performance.now();
  const body = await renderMetrics({
    nowMs: NOW, configPath: config, flowLedgerPath: ledger,
    quotaLedgerPath: join(tmp, "none"), lanesPath: join(tmp, "no-lanes.json"),
    platform: "linux", gitRunner: async () => ({ unpushed: null, uncommittedFiles: 0 }),
    graphAgeRunner: async () => { await new Promise((r) => setTimeout(r, DELAY_MS)); return { epochSeconds: Math.floor(NOW / 1000) }; },
  });
  const elapsedMs = performance.now() - start;

  expect(elapsedMs).toBeLessThan(DELAY_MS * 2.5);
  expect(body).toContain('graphify_shipped_graph_age_seconds{corpus="a"}');
  expect(body).toContain('graphify_shipped_graph_age_seconds{corpus="b"}');
  expect(body).toContain('graphify_shipped_graph_age_seconds{corpus="c"}');
});

test("shipped-graph age: a query exceeding the total budget is omitted with a budget-specific comment, without blocking a faster sibling", async () => {
  const ledger = join(tmp, "flow-runs.jsonl");
  const config = join(tmp, "observability.json");
  writeLines(ledger, []);
  writeFileSync(config, JSON.stringify({
    graphify_repos: [
      { corpus: "fast", repo_path: "C:/fast" },
      { corpus: "hung", repo_path: "C:/hung" },
    ],
  }));

  const start = performance.now();
  const body = await renderMetrics({
    nowMs: NOW, configPath: config, flowLedgerPath: ledger,
    quotaLedgerPath: join(tmp, "none"), lanesPath: join(tmp, "no-lanes.json"),
    platform: "linux", gitRunner: async () => ({ unpushed: null, uncommittedFiles: 0 }),
    graphAgeBudgetMs: 40,
    graphAgeRunner: async (repoPath) => {
      if (repoPath === "C:/hung") {
        return new Promise(() => {});
      }
      return { epochSeconds: Math.floor(NOW / 1000) };
    },
  });
  const elapsedMs = performance.now() - start;

  expect(elapsedMs).toBeLessThan(2000);
  expect(body).toContain('graphify_shipped_graph_age_seconds{corpus="fast"}');
  expect(body).not.toContain('corpus="hung"');
  expect(body).toContain("# graphify_shipped_graph_age_seconds omitted (corpus=hung): exceeded the 40ms shipped-graph query budget");
});

test("shipped-graph age omits with a comment (not a crash) when graphify_repos is not an array", async () => {
  const ledger = join(tmp, "flow-runs.jsonl");
  const config = join(tmp, "observability.json");
  writeLines(ledger, []);
  writeFileSync(config, JSON.stringify({ graphify_repos: { corpus: "himmel", repo_path: "C:/himmel" } }));

  const body = await renderMetrics({
    nowMs: NOW, configPath: config, flowLedgerPath: ledger,
    quotaLedgerPath: join(tmp, "none"), lanesPath: join(tmp, "no-lanes.json"),
    graphAgeRunner: async () => ({ epochSeconds: Math.floor(NOW / 1000) }),
  });
  expect(body).toContain("# graphify_shipped_graph_age_seconds omitted: config.graphify_repos is not an array");
  expect(body).not.toContain("graphify_shipped_graph_age_seconds{");
});

test("shipped-graph age skips an entry missing corpus/repo_path while still rendering a valid sibling", async () => {
  const ledger = join(tmp, "flow-runs.jsonl");
  const config = join(tmp, "observability.json");
  writeLines(ledger, []);
  writeFileSync(config, JSON.stringify({
    graphify_repos: [
      { corpus: "", repo_path: "C:/himmel" },
      { repo_path: "C:/no-corpus" },
      "not-even-an-object",
      { corpus: "luna", repo_path: "C:/luna" },
    ],
  }));

  const body = await renderMetrics({
    nowMs: NOW, configPath: config, flowLedgerPath: ledger,
    quotaLedgerPath: join(tmp, "none"), lanesPath: join(tmp, "no-lanes.json"),
    graphAgeRunner: async () => ({ epochSeconds: Math.floor(NOW / 1000) }),
  });
  expect(body).toContain('graphify_shipped_graph_age_seconds{corpus="luna"}');
  expect(body).toContain("# graphify_shipped_graph_age_seconds omitted: graphify_repos[0] needs non-empty string corpus + repo_path");
  expect(body).toContain("# graphify_shipped_graph_age_seconds omitted: graphify_repos[1] needs non-empty string corpus + repo_path");
  expect(body).toContain("# graphify_shipped_graph_age_seconds omitted: graphify_repos[2] is not an object");
});

test("shipped-graph age skips a duplicate corpus label (second occurrence) rather than emitting two samples", async () => {
  const ledger = join(tmp, "flow-runs.jsonl");
  const config = join(tmp, "observability.json");
  writeLines(ledger, []);
  writeFileSync(config, JSON.stringify({
    graphify_repos: [
      { corpus: "himmel", repo_path: "C:/himmel-a" },
      { corpus: "himmel", repo_path: "C:/himmel-b" },
    ],
  }));
  let calls = 0;

  const body = await renderMetrics({
    nowMs: NOW, configPath: config, flowLedgerPath: ledger,
    quotaLedgerPath: join(tmp, "none"), lanesPath: join(tmp, "no-lanes.json"),
    graphAgeRunner: async () => { calls++; return { epochSeconds: Math.floor(NOW / 1000) }; },
  });
  expect(calls).toBe(1);
  const matches = body.match(/graphify_shipped_graph_age_seconds\{corpus="himmel"\}/g) ?? [];
  expect(matches.length).toBe(1);
  expect(body).toContain('# graphify_shipped_graph_age_seconds omitted: graphify_repos[1] duplicate corpus="himmel" (first occurrence wins)');
});

test("shipped-graph age rejects only line breaks in corpus; quotes/backslashes render as escaped labels", async () => {
  const ledger = join(tmp, "flow-runs.jsonl");
  const config = join(tmp, "observability.json");
  writeLines(ledger, []);
  writeFileSync(config, JSON.stringify({
    graphify_repos: [
      { corpus: "with\nnewline", repo_path: "C:/nl" },
      { corpus: "with\rreturn", repo_path: "C:/cr" },
      { corpus: 'with"quote', repo_path: "C:/dq" },
      { corpus: "with\\backslash", repo_path: "C:/bs" },
      { corpus: "luna", repo_path: "C:/luna" },
    ],
  }));

  const body = await renderMetrics({
    nowMs: NOW, configPath: config, flowLedgerPath: ledger,
    quotaLedgerPath: join(tmp, "none"), lanesPath: join(tmp, "no-lanes.json"),
    graphAgeRunner: async () => ({ epochSeconds: Math.floor(NOW / 1000) }),
  });

  expect(body).toContain("# graphify_shipped_graph_age_seconds omitted: graphify_repos[0] corpus contains a line break (newline or carriage return) that would inject a new Prometheus exposition line in a comment");
  expect(body).toContain("# graphify_shipped_graph_age_seconds omitted: graphify_repos[1] corpus contains a line break (newline or carriage return) that would inject a new Prometheus exposition line in a comment");

  expect(body).toContain('graphify_shipped_graph_age_seconds{corpus="with\\"quote"}');
  expect(body).toContain('graphify_shipped_graph_age_seconds{corpus="with\\\\backslash"}');

  expect(body).toContain('graphify_shipped_graph_age_seconds{corpus="luna"}');

  const expoLines = body.split(/\r\n|\r|\n/);
  expect(expoLines.some((line) => line.startsWith("newline") || line.startsWith("return"))).toBe(false);
});

test("shipped-graph age family is omitted, fail-soft, when the runner errors or times out", async () => {
  const ledger = join(tmp, "flow-runs.jsonl");
  const config = join(tmp, "observability.json");
  writeLines(ledger, []);
  writeFileSync(config, JSON.stringify({ graphify_repos: [{ corpus: "himmel", repo_path: "C:/himmel" }] }));

  const body = await renderMetrics({
    nowMs: NOW, configPath: config, flowLedgerPath: ledger,
    quotaLedgerPath: join(tmp, "none"), lanesPath: join(tmp, "no-lanes.json"),
    graphAgeRunner: async () => { throw new Error("git log timed out"); },
  });
  expect(body).toContain("# graphify_shipped_graph_age_seconds omitted (corpus=himmel): git log timed out");
  expect(body).not.toContain('graphify_shipped_graph_age_seconds{corpus="himmel"}');
  expect(body).not.toContain('graphify_shipped_graph_commit_timestamp{corpus="himmel"}');
});

test("readShippedGraphCommitTime: happy path returns the last commit's epoch seconds", async () => {
  const result = await readShippedGraphCommitTime("C:/himmel", "main", gitCmd({
    log: { exitCode: 0, stdout: "1752400000\n" },
  }));
  expect(result).toEqual({ epochSeconds: 1752400000 });
});

test("readShippedGraphCommitTime: empty output (path never committed here) returns null", async () => {
  const result = await readShippedGraphCommitTime("C:/himmel", "main", gitCmd({
    log: { exitCode: 0, stdout: "" },
  }));
  expect(result).toBeNull();
});

test("readShippedGraphCommitTime: nonzero git exit propagates (not read as null-clean)", async () => {
  await expect(readShippedGraphCommitTime("C:/himmel", "main", gitCmd({
    log: { exitCode: 128, stderr: "fatal: not a git repository\n" },
  }))).rejects.toThrow();
});

test("readShippedGraphCommitTime: non-numeric output propagates (ambiguous, not null-clean)", async () => {
  await expect(readShippedGraphCommitTime("C:/himmel", "main", gitCmd({
    log: { exitCode: 0, stdout: "not-a-number\n" },
  }))).rejects.toThrow();
});

test("readShippedGraphCommitTime: passes the given ref explicitly (CR round 1, codex-adv-1) rather than reading the current checkout", async () => {
  let seenArgs: string[] = [];
  const run = async (args: string[]) => { seenArgs = args; return { exitCode: 0, stdout: "1700000000\n", stderr: "" }; };
  await readShippedGraphCommitTime("C:/himmel", "release/9.9", run);
  expect(seenArgs).toContain("release/9.9");
  expect(seenArgs.indexOf("release/9.9")).toBeLessThan(seenArgs.indexOf("--"));
});

type GitCmdResult = { exitCode: number; stdout?: string; stderr?: string };
function gitCmd(responses: Record<string, GitCmdResult>) {
  return async (args: string[]) => {
    const r = responses[args[0]];
    if (!r) throw new Error(`unexpected git ${args.join(" ")}`);
    return { exitCode: r.exitCode, stdout: r.stdout ?? "", stderr: r.stderr ?? "" };
  };
}

test("runGitDivergence: happy path reports the unpushed count and uncommitted file count", async () => {
  const result = await runGitDivergence("C:/vault", gitCmd({
    status: { exitCode: 0, stdout: " M a.md\n M b.md\n" },
    "rev-list": { exitCode: 0, stdout: "9\n" },
  }));
  expect(result).toEqual({ unpushed: 9, uncommittedFiles: 2 });
});

test("runGitDivergence: genuine 'no upstream configured' omits ONLY the unpushed sample (null)", async () => {
  const result = await runGitDivergence("C:/vault", gitCmd({
    status: { exitCode: 0, stdout: "" },
    "rev-list": { exitCode: 128, stderr: "fatal: no upstream configured for branch 'main'\n" },
  }));
  expect(result).toEqual({ unpushed: null, uncommittedFiles: 0 });
});

test("runGitDivergence: a rev-list nonzero exit that is NOT no-upstream propagates (family omitted, not null-clean)", async () => {
  await expect(runGitDivergence("C:/vault", gitCmd({
    status: { exitCode: 0, stdout: "" },
    "rev-list": { exitCode: 128, stderr: "fatal: bad revision '@{u}..HEAD'\n" },
  }))).rejects.toThrow();
});

test("runGitDivergence: a thrown rev-list (spawn error / timeout) propagates rather than reading clean", async () => {
  const run = async (args: string[]) => {
    if (args[0] === "status") return { exitCode: 0, stdout: "", stderr: "" };
    throw new Error("spawn git ENOENT");
  };
  await expect(runGitDivergence("C:/vault", run)).rejects.toThrow(/ENOENT/);
});

test("runGitDivergence: exit 0 but non-numeric rev-list output propagates (ambiguous, not null-clean)", async () => {
  await expect(runGitDivergence("C:/vault", gitCmd({
    status: { exitCode: 0, stdout: "" },
    "rev-list": { exitCode: 0, stdout: "not-a-number\n" },
  }))).rejects.toThrow();
});

test("the Windows-only scheduled_task_* and agent_tree_*/orphan_* families are gone", async () => {
  const config = join(tmp, "observability.json");
  const ledger = join(tmp, "flow-runs.jsonl");
  writeFileSync(config, JSON.stringify({ expected_tasks: ["himmel-pipeline-harvest"], expected_disabled_tasks: ["himmel-pipeline-harvest"] }));
  writeLines(ledger, []);
  for (const platform of ["linux", "darwin"] as const) {
    const body = await renderMetrics({ nowMs: NOW, configPath: config, flowLedgerPath: ledger, quotaLedgerPath: join(tmp, "none"), lanesPath: join(tmp, "no-lanes.json"), platform, cache: createExporterCache() });
    expect(body).not.toContain("scheduled_task_");
    expect(body).not.toContain("agent_tree_");
    expect(body).not.toContain("orphan_process_count");
  }
});

test("quiet-run orphan gauge is linux-only, reads the injected proc root, and fails soft", async () => {
  const ledger = join(tmp, "flow-runs.jsonl");
  writeLines(ledger, []);
  const procRoot = join(tmp, "proc");
  const put = (pid: number, comm: string, ppid: number, args: string[]) => {
    mkdirSync(join(procRoot, String(pid)), { recursive: true });
    writeFileSync(join(procRoot, String(pid), "stat"), `${pid} (${comm}) S ${ppid} ${pid} ${pid} 0 -1 0\n`);
    writeFileSync(join(procRoot, String(pid), "cmdline"), args.join("\0") + "\0");
  };
  put(1, "systemd", 0, ["/sbin/init"]);
  put(100, "bash", 1, ["bash", "scripts/quiet-run.sh", "suite", "--", "bash", "scripts/test-a.sh"]);
  const base = { nowMs: NOW, flowLedgerPath: ledger, quotaLedgerPath: join(tmp, "none"), lanesPath: join(tmp, "no-lanes.json"), procRoot };

  const linux = await renderMetrics({ ...base, platform: "linux" });
  expect(linux).toContain("# TYPE quiet_run_orphan_count gauge");
  expect(linux).toContain('quiet_run_orphan_count{kind="suite"} 1');
  expect(linux).toContain('quiet_run_orphan_count{kind="tail"} 0');

  const mac = await renderMetrics({ ...base, platform: "darwin" });
  expect(mac).not.toContain("quiet_run_orphan_count{");
  expect(mac).toContain("# quiet_run_orphan_count omitted: platform has no /proc");

  const missing = await renderMetrics({ ...base, platform: "linux", procRoot: join(tmp, "no-proc") });
  expect(missing).toContain("# quiet_run_orphan_count omitted:");
  expect(missing).not.toContain("quiet_run_orphan_count{");
});

function sessionStart(sessionId: string, startedAt: string, transcriptPath: string | null, host = "test-host"): SessionRunRow {
  return { v: 1, kind: "session", ev: "start", session_id: sessionId, cwd: "C:\\repo", transcript_path: transcriptPath, host, started_at: startedAt, pid: null };
}

function sessionEndRow(sessionId: string, endedAt: string, reason: SessionEndReason): SessionRunRow {
  return { v: 1, kind: "session", ev: "end", session_id: sessionId, ended_at: endedAt, reason };
}

function subagentStart(subagentId: string, parent: string, subagentType: string | null, startedAt: string): SessionRunRow {
  return { v: 1, kind: "subagent", ev: "start", subagent_id: subagentId, parent_session_id: parent, subagent_type: subagentType, description: "a task", started_at: startedAt };
}

function subagentEndRow(subagentId: string, parent: string, endedAt: string, outcome: SubagentOutcome): SessionRunRow {
  return { v: 1, kind: "subagent", ev: "end", subagent_id: subagentId, parent_session_id: parent, ended_at: endedAt, outcome };
}

function sessionCloseRow(sessionId: string, closedAt: string, evidence: SessionCloseEvidence = "queue_lock_release"): SessionRunRow {
  return { v: 1, kind: "session", ev: "close", session_id: sessionId, closed_at: closedAt, evidence };
}

function transcriptWithMtime(name: string, mtimeIso: string): string {
  const path = join(tmp, name);
  writeFileSync(path, "{}\n");
  const when = new Date(Date.parse(mtimeIso));
  utimesSync(path, when, when);
  return path;
}

function sessionScrape(ledger: string, config: string): Promise<string> {
  return renderMetrics({
    nowMs: NOW,
    configPath: config,
    flowLedgerPath: join(tmp, "missing-flow-runs.jsonl"),
    quotaLedgerPath: join(tmp, "missing-quota.jsonl"),
    lanesPath: join(tmp, "empty-lanes.json"),
    sessionLedgerPath: ledger,
    platform: "linux",
  });
}

test("session liveness: a stale transcript makes an unpaired start DEAD, a fresh one keeps it RUNNING, an end row makes it ENDED", async () => {
  const ledger = join(tmp, "session-runs.jsonl");
  const config = join(tmp, "observability.json");
  writeFileSync(config, "{}");
  const live = transcriptWithMtime("live.jsonl", "2026-07-13T11:55:00Z");
  const dead = transcriptWithMtime("dead.jsonl", "2026-07-13T09:00:00Z");
  const ended = transcriptWithMtime("ended.jsonl", "2026-07-13T10:30:00Z");
  writeLines(ledger, [
    sessionStart("live-1", "2026-07-13T09:00:00Z", live),
    sessionStart("dead-1", "2026-07-13T08:00:00Z", dead),
    sessionStart("ended-1", "2026-07-13T07:00:00Z", ended),
    sessionEndRow("ended-1", "2026-07-13T10:30:00Z", "prompt_input_exit"),
  ].map(serializeSessionRun));

  const body = await sessionScrape(ledger, config);

  expect(body).toContain('session_active_total{host="test-host"} 1');
  expect(body).toContain('session_dead_total{host="test-host"} 1');
  expect(body).toContain('session_end_outcome_total{reason="clear"} 0');
  expect(body).toContain('session_end_outcome_total{reason="prompt_input_exit"} 1');
  expect(body).toContain("session_runs_ledger_rows 4");
  expect(body).not.toContain("live-1");
  expect(body).not.toContain("session_id=");
});

test("a session whose transcript cannot be read ages into dead rather than counting as live forever", async () => {
  const ledger = join(tmp, "session-runs.jsonl");
  const config = join(tmp, "observability.json");
  writeFileSync(config, "{}");
  writeLines(ledger, [
    sessionStart("young-1", "2026-07-13T11:58:00Z", join(tmp, "gone-young.jsonl")),
    sessionStart("old-1", "2026-07-13T06:00:00Z", null),
  ].map(serializeSessionRun));

  const body = await sessionScrape(ledger, config);

  expect(body).toContain('session_active_total{host="test-host"} 1');
  expect(body).toContain('session_dead_total{host="test-host"} 1');
});

test("staleness threshold is operator-tunable via sessions.stale_after_seconds", async () => {
  const ledger = join(tmp, "session-runs.jsonl");
  const config = join(tmp, "observability.json");
  writeFileSync(config, JSON.stringify({ sessions: { stale_after_seconds: 4 * 60 * 60 } }));
  const idle = transcriptWithMtime("idle.jsonl", "2026-07-13T09:00:00Z");
  writeLines(ledger, [sessionStart("idle-1", "2026-07-13T08:00:00Z", idle)].map(serializeSessionRun));

  const body = await sessionScrape(ledger, config);

  expect(body).toContain('session_active_total{host="test-host"} 1');
  expect(body).toContain('session_dead_total{host="test-host"} 0');
});

test("a session dead past SESSION_DEAD_ALERT_TTL_SECONDS drops out of session_dead_total", async () => {
  const ledger = join(tmp, "session-runs.jsonl");
  const config = join(tmp, "observability.json");
  writeFileSync(config, "{}");
  writeLines(ledger, [
    sessionStart("recent-dead-1", "2026-07-13T11:00:00Z", null),
    sessionStart("stale-dead-1", "2026-07-12T06:00:00Z", null),
  ].map(serializeSessionRun));

  const body = await sessionScrape(ledger, config);

  expect(body).toContain('session_dead_total{host="test-host"} 1');
});

test("CR fix (codex-1): the alert TTL is measured from when a session BECAME dead, not from raw activity — a staleness threshold >= the TTL must still let a recently-dead session count", async () => {
  const ledger = join(tmp, "session-runs.jsonl");
  const config = join(tmp, "observability.json");
  writeFileSync(config, JSON.stringify({ sessions: { stale_after_seconds: 25 * 60 * 60 } }));
  writeLines(ledger, [
    sessionStart("just-dead-1", "2026-07-12T10:00:00Z", null),
  ].map(serializeSessionRun));

  const body = await sessionScrape(ledger, config);

  expect(body).toContain('session_dead_total{host="test-host"} 1');
});

test("a close-evidence row suppresses a stale unpaired session from session_dead_total", async () => {
  const ledger = join(tmp, "session-runs.jsonl");
  const config = join(tmp, "observability.json");
  writeFileSync(config, "{}");
  const idleBeforeClose = transcriptWithMtime("idle-before-close.jsonl", "2026-07-13T09:03:00Z");
  writeLines(ledger, [
    sessionStart("closed-1", "2026-07-13T09:00:00Z", idleBeforeClose),
    sessionCloseRow("closed-1", "2026-07-13T09:05:00Z"),
  ].map(serializeSessionRun));

  const body = await sessionScrape(ledger, config);

  expect(body).toContain('session_dead_total{host="test-host"} 0');
});

test("a close-evidence row does NOT suppress the alert when it stranded a subagent", async () => {
  const ledger = join(tmp, "session-runs.jsonl");
  const config = join(tmp, "observability.json");
  writeFileSync(config, "{}");
  const idleBeforeClose = transcriptWithMtime("idle-before-close-2.jsonl", "2026-07-13T09:03:00Z");
  writeLines(ledger, [
    sessionStart("closed-2", "2026-07-13T09:00:00Z", idleBeforeClose),
    sessionCloseRow("closed-2", "2026-07-13T09:05:00Z"),
    subagentStart("sub-stranded", "closed-2", "explorer", "2026-07-13T09:01:00Z"),
  ].map(serializeSessionRun));

  const body = await sessionScrape(ledger, config);

  expect(body).toContain('session_dead_total{host="test-host"} 1');
});

test("CR fix (codex-1): a close row whose session went idle shortly after closed_at is still suppressed", async () => {
  const ledger = join(tmp, "session-runs.jsonl");
  const config = join(tmp, "observability.json");
  writeFileSync(config, "{}");
  const idleSoonAfterClose = transcriptWithMtime("idle-soon-after-close.jsonl", "2026-07-13T09:07:00Z");
  writeLines(ledger, [
    sessionStart("close-grace-1", "2026-07-13T09:00:00Z", idleSoonAfterClose),
    sessionCloseRow("close-grace-1", "2026-07-13T09:05:00Z"),
  ].map(serializeSessionRun));

  const body = await sessionScrape(ledger, config);

  expect(body).toContain('session_dead_total{host="test-host"} 0');
});

test("CR fix (codex-1): a close row whose session kept advancing well past closed_at + staleAfterSeconds is COUNTED again", async () => {
  const ledger = join(tmp, "session-runs.jsonl");
  const config = join(tmp, "observability.json");
  writeFileSync(config, "{}");
  const keptWorking = transcriptWithMtime("kept-working-past-close.jsonl", "2026-07-13T09:30:00Z");
  writeLines(ledger, [
    sessionStart("close-stale-1", "2026-07-13T09:00:00Z", keptWorking),
    sessionCloseRow("close-stale-1", "2026-07-13T09:05:00Z"),
  ].map(serializeSessionRun));

  const body = await sessionScrape(ledger, config);

  expect(body).toContain('session_dead_total{host="test-host"} 1');
});

test("CR fix (codex-1): a close row with a malformed/missing closed_at is not valid evidence — session is COUNTED (fail-closed)", async () => {
  const ledger = join(tmp, "session-runs.jsonl");
  const config = join(tmp, "observability.json");
  writeFileSync(config, "{}");
  writeLines(ledger, [
    serializeSessionRun(sessionStart("close-malformed-1", "2026-07-13T09:00:00Z", null)),
    JSON.stringify({ v: 1, kind: "session", ev: "close", session_id: "close-malformed-1", closed_at: "not-a-date", evidence: "queue_lock_release" }),
  ]);

  const body = await sessionScrape(ledger, config);

  expect(body).toContain('session_dead_total{host="test-host"} 1');
});

test("CR fix (codex-1) round 2: a close row is not valid evidence when last_activity_seconds is null (missing/unreadable transcript) — session is COUNTED (fail-closed)", async () => {
  const ledger = join(tmp, "session-runs.jsonl");
  const config = join(tmp, "observability.json");
  writeFileSync(config, "{}");
  writeLines(ledger, [
    sessionStart("close-no-transcript-1", "2026-07-13T09:00:00Z", null),
    sessionCloseRow("close-no-transcript-1", "2026-07-13T09:05:00Z"),
  ].map(serializeSessionRun));

  const body = await sessionScrape(ledger, config);

  expect(body).toContain('session_dead_total{host="test-host"} 1');
});

test("regression: a dead session with no close row is counted exactly as before this ticket", async () => {
  const ledger = join(tmp, "session-runs.jsonl");
  const config = join(tmp, "observability.json");
  writeFileSync(config, "{}");
  writeLines(ledger, [
    sessionStart("no-close-1", "2026-07-13T09:00:00Z", null),
  ].map(serializeSessionRun));

  const body = await sessionScrape(ledger, config);

  expect(body).toContain('session_dead_total{host="test-host"} 1');
});

test("a close row does not change the dashboard-facing SessionView.status", async () => {
  const ledger = join(tmp, "session-runs.jsonl");
  const config = join(tmp, "observability.json");
  writeFileSync(config, "{}");
  writeLines(ledger, [
    sessionStart("closed-3", "2026-07-13T09:00:00Z", null),
    sessionCloseRow("closed-3", "2026-07-13T09:05:00Z"),
  ].map(serializeSessionRun));

  const view = JSON.parse(renderSessionsJson({ nowMs: NOW, configPath: config, sessionLedgerPath: ledger }));
  const closed3 = view.sessions.find((s: { session_id: string }) => s.session_id === "closed-3");

  expect(closed3.status).toBe("dead");
});

test("subagents count as active only under a running parent; outcomes fold by subagent_type", async () => {
  const ledger = join(tmp, "session-runs.jsonl");
  const config = join(tmp, "observability.json");
  writeFileSync(config, "{}");
  const live = transcriptWithMtime("live.jsonl", "2026-07-13T11:55:00Z");
  const dead = transcriptWithMtime("dead.jsonl", "2026-07-13T09:00:00Z");
  writeLines(ledger, [
    sessionStart("live-1", "2026-07-13T09:00:00Z", live),
    sessionStart("dead-1", "2026-07-13T08:00:00Z", dead),
    subagentStart("sub-a", "live-1", "explorer", "2026-07-13T11:50:00Z"),
    subagentStart("sub-b", "live-1", "explorer", "2026-07-13T10:00:00Z"),
    subagentEndRow("sub-b", "live-1", "2026-07-13T10:05:00Z", "success"),
    subagentStart("sub-c", "dead-1", "planner", "2026-07-13T08:30:00Z"),
  ].map(serializeSessionRun));

  const body = await sessionScrape(ledger, config);

  expect(body).toContain('subagent_active_total{host="test-host",subagent_type="explorer"} 1');
  expect(body).toContain('subagent_active_total{host="test-host",subagent_type="planner"} 0');
  expect(body).toContain('subagent_outcome_total{outcome="success",subagent_type="explorer"} 1');
  expect(body).toContain('subagent_outcome_total{outcome="error",subagent_type="explorer"} 0');
  expect(body).toContain('subagent_outcome_total{outcome="unknown",subagent_type="explorer"} 0');
});

test("session families are omitted entirely when no ledger exists (missing data stays missing)", async () => {
  const config = join(tmp, "observability.json");
  writeFileSync(config, "{}");

  const body = await sessionScrape(join(tmp, "no-such-session-runs.jsonl"), config);

  expect(body).not.toContain("session_active_total");
  expect(body).not.toContain("subagent_active_total");
  expect(body).toContain("session_runs_ledger_rows 0");
});

test("malformed and out-of-window session rows are skipped without failing the scrape", async () => {
  const ledger = join(tmp, "session-runs.jsonl");
  const config = join(tmp, "observability.json");
  writeFileSync(config, "{}");
  const live = transcriptWithMtime("live.jsonl", "2026-07-13T11:55:00Z");
  writeLines(ledger, [
    "not json at all",
    JSON.stringify({ v: 99, kind: "session", ev: "start", session_id: "wrong-version", started_at: "2026-07-13T11:00:00Z" }),
    JSON.stringify({ v: 1, kind: "session", ev: "start", started_at: "2026-07-13T11:00:00Z" }),
    serializeSessionRun(sessionStart("ancient-1", "2026-06-01T00:00:00Z", live)),
    serializeSessionRun(sessionStart("live-1", "2026-07-13T09:00:00Z", live)),
  ]);

  const body = await sessionScrape(ledger, config);

  expect(body).toContain('session_active_total{host="test-host"} 1');
  expect(body).toContain("session_runs_ledger_rows 1");
});

test("v1 and v2 rows coexist in one ledger — v2 only ADDS fields", async () => {
  const ledger = join(tmp, "session-runs.jsonl");
  const config = join(tmp, "observability.json");
  writeFileSync(config, "{}");
  const live = transcriptWithMtime("live.jsonl", "2026-07-13T11:55:00Z");
  writeLines(ledger, [
    serializeSessionRun(sessionStart("v1-legacy", "2026-07-13T09:00:00Z", live)),
    serializeSessionRun({ ...sessionStart("v2-enriched", "2026-07-13T09:30:00Z", live), v: 2, source: "startup", permission_mode: "auto" }),
  ]);

  const body = await sessionScrape(ledger, config);

  expect(body).toContain("session_runs_ledger_rows 2");
  expect(body).toContain('session_active_total{host="test-host"} 2');
});

test("hostile host / subagent_type values cannot inject an exposition line", async () => {
  const ledger = join(tmp, "session-runs.jsonl");
  const config = join(tmp, "observability.json");
  writeFileSync(config, "{}");
  const live = transcriptWithMtime("live.jsonl", "2026-07-13T11:55:00Z");
  writeLines(ledger, [
    sessionStart("live-1", "2026-07-13T09:00:00Z", live, "evil\r\nsession_active_total 999"),
    subagentStart("sub-a", "live-1", "bad\ntype", "2026-07-13T11:50:00Z"),
  ].map(serializeSessionRun));

  const body = await sessionScrape(ledger, config);

  expect(body).not.toMatch(/^session_active_total 999$/m);
  expect(body).toContain('session_active_total{host="evil session_active_total 999"} 1');
  expect(body).toContain('subagent_type="bad type"');
});

test("renderSessionsJson serves per-session detail Prometheus labels cannot carry", () => {
  const ledger = join(tmp, "session-runs.jsonl");
  const config = join(tmp, "observability.json");
  writeFileSync(config, "{}");
  const live = transcriptWithMtime("live.jsonl", "2026-07-13T11:55:00Z");
  const dead = transcriptWithMtime("dead.jsonl", "2026-07-13T09:00:00Z");
  writeLines(ledger, [
    sessionStart("live-1", "2026-07-13T09:00:00Z", live),
    sessionStart("dead-1", "2026-07-13T08:00:00Z", dead),
    subagentStart("sub-a", "live-1", "explorer", "2026-07-13T11:50:00Z"),
    subagentStart("sub-b", "live-1", "explorer", "2026-07-13T10:00:00Z"),
    subagentEndRow("sub-b", "live-1", "2026-07-13T10:05:00Z", "success"),
  ].map(serializeSessionRun));

  const view = JSON.parse(renderSessionsJson({ nowMs: NOW, configPath: config, sessionLedgerPath: ledger }));

  expect(view.v).toBe(1);
  expect(view.stale_after_seconds).toBe(900);
  expect(view.ledger_rows).toBe(5);
  const live1 = view.sessions.find((s: { session_id: string }) => s.session_id === "live-1");
  expect(live1.status).toBe("running");
  expect(live1.subagents_started).toBe(2);
  expect(live1.subagents_active).toBe(1);
  expect(live1.last_activity_seconds).toBe(300);
  const dead1 = view.sessions.find((s: { session_id: string }) => s.session_id === "dead-1");
  expect(dead1.status).toBe("dead");
  expect(dead1.end_reason).toBeNull();
});

function evalRow(over: Record<string, unknown>): string {
  return JSON.stringify({
    v: 1, ts: "2026-07-10T00:00:00Z", host: "h", source: "s", kind: "eval-run", run_id: "r", eval: "lane-quality",
    status: "ok", gitsha: null, git_dirty: null, config: {}, confighash: "aaaa", model: null, lane: null, n: 10, reps: 1,
    metrics: {}, ci: {}, ci_level: null, ci_method: null, cases: null, artifact: null, meta: {}, ...over,
  });
}

async function evalBody(lines: string[]): Promise<string> {
  const ledger = join(tmp, "eval-runs.jsonl");
  writeFileSync(ledger, lines.join("\n") + "\n");
  return renderMetrics({
    nowMs: NOW,
    configPath: join(tmp, "missing-observability.json"),
    flowLedgerPath: join(tmp, "none"),
    quotaLedgerPath: join(tmp, "none"),
    lanesPath: join(tmp, "no-lanes.json"),
    platform: "linux",
    evalRunsLedgerPath: ledger,
  });
}

test("eval-runs ledger exports latest ok value, CI bounds, n, delta and age per eval and metric", async () => {
  const body = await evalBody([
    evalRow({ run_id: "a1", ts: "2026-07-10T00:00:00Z", model: "opus", metrics: { accept_rate: 0.8, cost_usd: 1.0, gone: null } }),
    evalRow({ run_id: "a2", ts: "2026-07-12T00:00:00Z", model: "opus", metrics: { accept_rate: 0.5, cost_usd: 1.2, gone: null } }),
    evalRow({ run_id: "q1", eval: "qmd-quality", confighash: "bbbb", ts: "2026-07-10T00:00:00Z", metrics: { "hybrid.mrr": 0.6 }, ci: { "hybrid.mrr": { lo: 0.5, hi: 0.7 } } }),
    evalRow({ run_id: "q2", eval: "qmd-quality", confighash: "bbbb", ts: "2026-07-12T00:00:00Z", metrics: { "hybrid.mrr": 0.62 }, ci: { "hybrid.mrr": { lo: 0.55, hi: 0.68 } } }),
    evalRow({ run_id: "q3", eval: "qmd-quality", confighash: "bbbb", ts: "2026-07-12T11:00:00Z", status: "partial", metrics: { "hybrid.mrr": 0.1 } }),
    evalRow({ run_id: "g1", eval: "guard-corpus", confighash: "cccc", ts: "2026-07-12T06:00:00Z", metrics: { regressions: 0 } }),
    "{nope",
  ]);

  expect(body).toContain("# TYPE himmel_eval_metric_value gauge");
  expect(body).toContain('himmel_eval_metric_value{eval="lane-quality",metric="accept_rate"} 0.5');
  expect(body).toContain('himmel_eval_metric_value{eval="lane-quality",metric="cost_usd"} 1.2');
  expect(body).not.toContain('metric="gone"');
  expect(body).toContain('himmel_eval_metric_value{eval="qmd-quality",metric="hybrid.mrr"} 0.62');
  expect(body).toContain('himmel_eval_metric_ci_lower{eval="qmd-quality",metric="hybrid.mrr"} 0.55');
  expect(body).toContain('himmel_eval_metric_ci_upper{eval="qmd-quality",metric="hybrid.mrr"} 0.68');
  expect(body).not.toContain('himmel_eval_metric_ci_lower{eval="lane-quality"');
  expect(body).toContain('himmel_eval_run_samples{eval="lane-quality"} 10');
  expect(body).toContain('himmel_eval_metric_baseline_delta{eval="lane-quality",metric="accept_rate"} -0.3');
  expect(body).toContain('himmel_eval_metric_baseline_delta{eval="qmd-quality",metric="hybrid.mrr"} 0.02');
  expect(body).not.toContain('himmel_eval_metric_baseline_delta{eval="guard-corpus"');
  expect(body).not.toContain('himmel_eval_metric_regression{eval="guard-corpus"');
  expect(body).toContain('himmel_eval_last_run_age_seconds{eval="lane-quality"} 129600');
  expect(body).toContain('himmel_eval_last_run_age_seconds{eval="qmd-quality"} 90000');
  expect(body).toContain('himmel_eval_last_run_ok{eval="qmd-quality"} 0');
  expect(body).toContain('himmel_eval_last_run_ok{eval="lane-quality"} 1');
  expect(body).toContain("# himmel_eval_* partial: 1 unparseable");
});

test("eval-runs regression gauge follows eval-compare's noise bands", async () => {
  const body = await evalBody([
    evalRow({ run_id: "a1", ts: "2026-07-10T00:00:00Z", metrics: { accept_rate: 0.8, cost_usd: 1.0, peeked: 0, unlisted: 5 } }),
    evalRow({ run_id: "a2", ts: "2026-07-12T00:00:00Z", metrics: { accept_rate: 0.5, cost_usd: 1.2, peeked: 0, unlisted: 1 } }),
    evalRow({ run_id: "q1", eval: "qmd-quality", confighash: "bbbb", ts: "2026-07-10T00:00:00Z", metrics: { "hybrid.mrr": 0.6 }, ci: { "hybrid.mrr": { lo: 0.5, hi: 0.7 } } }),
    evalRow({ run_id: "q2", eval: "qmd-quality", confighash: "bbbb", ts: "2026-07-12T00:00:00Z", metrics: { "hybrid.mrr": 0.3 }, ci: { "hybrid.mrr": { lo: 0.25, hi: 0.35 } } }),
  ]);
  expect(body).toContain('himmel_eval_metric_regression{eval="lane-quality",metric="accept_rate"} 1');
  expect(body).toContain('himmel_eval_metric_regression{eval="lane-quality",metric="cost_usd"} 0');
  expect(body).toContain('himmel_eval_metric_regression{eval="lane-quality",metric="peeked"} 0');
  expect(body).not.toContain('himmel_eval_metric_regression{eval="lane-quality",metric="unlisted"}');
  expect(body).toContain('himmel_eval_metric_regression{eval="qmd-quality",metric="hybrid.mrr"} 1');
});

test("eval-runs observational rows export values but no baseline delta or regression", async () => {
  const thresholds = join(tmp, "obs-thresholds.json");
  writeFileSync(thresholds, JSON.stringify({ "worker-trajectory": { fail_denied: { higher_is_better: false, band: 0 } } }));
  const ledger = join(tmp, "eval-runs.jsonl");
  writeFileSync(ledger, [
    evalRow({ run_id: "s1", eval: "worker-trajectory", confighash: "dddd", ts: "2026-07-10T00:00:00Z", metrics: { fail_denied: 1 }, meta: { observational: true } }),
    evalRow({ run_id: "s2", eval: "worker-trajectory", confighash: "dddd", ts: "2026-07-12T00:00:00Z", metrics: { fail_denied: 9 }, meta: { observational: true } }),
    evalRow({ run_id: "a1", ts: "2026-07-10T00:00:00Z", metrics: { accept_rate: 0.8 } }),
    evalRow({ run_id: "a2", ts: "2026-07-12T00:00:00Z", metrics: { accept_rate: 0.5 } }),
  ].join("\n") + "\n");
  const body = await renderMetrics({
    nowMs: NOW,
    configPath: join(tmp, "missing-observability.json"),
    flowLedgerPath: join(tmp, "none"),
    quotaLedgerPath: join(tmp, "none"),
    lanesPath: join(tmp, "no-lanes.json"),
    platform: "linux",
    evalRunsLedgerPath: ledger,
    evalThresholdsPath: thresholds,
  });
  expect(body).toContain('himmel_eval_metric_value{eval="worker-trajectory",metric="fail_denied"} 9');
  expect(body).toContain('himmel_eval_last_run_ok{eval="worker-trajectory"} 1');
  expect(body).not.toContain('himmel_eval_metric_baseline_delta{eval="worker-trajectory"');
  expect(body).not.toContain('himmel_eval_metric_regression{eval="worker-trajectory"');
  expect(body).toContain('himmel_eval_metric_baseline_delta{eval="lane-quality",metric="accept_rate"} -0.3');
});

test("eval-runs families are absent without a ledger", async () => {
  const body = await renderMetrics({
    nowMs: NOW,
    configPath: join(tmp, "missing-observability.json"),
    flowLedgerPath: join(tmp, "none"),
    quotaLedgerPath: join(tmp, "none"),
    lanesPath: join(tmp, "no-lanes.json"),
    platform: "linux",
    evalRunsLedgerPath: join(tmp, "missing-eval-runs.jsonl"),
  });
  expect(body).not.toContain("himmel_eval_");
});

test("eval-runs scrape survives a thresholds file that is valid JSON but not an object", async () => {
  const thresholds = join(tmp, "null-thresholds.json");
  writeFileSync(thresholds, "null");
  const ledger = join(tmp, "eval-runs.jsonl");
  writeFileSync(ledger, evalRow({ run_id: "a1", metrics: { accept_rate: 0.8 } }) + "\n");
  const body = await renderMetrics({
    nowMs: NOW,
    configPath: join(tmp, "missing-observability.json"),
    flowLedgerPath: join(tmp, "none"),
    quotaLedgerPath: join(tmp, "none"),
    lanesPath: join(tmp, "no-lanes.json"),
    platform: "linux",
    evalRunsLedgerPath: ledger,
    evalThresholdsPath: thresholds,
  });
  expect(body).toContain('himmel_eval_metric_value{eval="lane-quality",metric="accept_rate"} 0.8');
  expect(body).not.toContain("himmel_eval_metric_regression{");
  expect(body).toContain("# himmel_eval_metric_regression omitted: eval-compare.json unreadable");
});

test("eval-runs regression gauge skips a metric whose eval-compare.json band is not a finite non-negative number", async () => {
  const thresholds = join(tmp, "bad-band-thresholds.json");
  writeFileSync(thresholds, JSON.stringify({
    "lane-quality": {
      as_string: { higher_is_better: true, band: "0.15" },
      negative: { higher_is_better: true, band: -0.1 },
      not_a_number: { higher_is_better: true, band: "NaN" },
      negative_rel: { higher_is_better: false, band_rel: -0.5 },
      null_rel: { higher_is_better: false, band_rel: null },
      valid: { higher_is_better: true, band: 0.15 },
    },
  }));
  const ledger = join(tmp, "eval-runs.jsonl");
  const metrics = (v: number) => ({ as_string: v, negative: v, not_a_number: v, negative_rel: 1 - v, null_rel: 1 - v, valid: v });
  writeFileSync(ledger, [
    evalRow({ run_id: "a1", ts: "2026-07-10T00:00:00Z", metrics: metrics(0.8) }),
    evalRow({ run_id: "a2", ts: "2026-07-12T00:00:00Z", metrics: metrics(0.5) }),
  ].join("\n") + "\n");
  const body = await renderMetrics({
    nowMs: NOW,
    configPath: join(tmp, "missing-observability.json"),
    flowLedgerPath: join(tmp, "none"),
    quotaLedgerPath: join(tmp, "none"),
    lanesPath: join(tmp, "no-lanes.json"),
    platform: "linux",
    evalRunsLedgerPath: ledger,
    evalThresholdsPath: thresholds,
  });
  for (const m of ["as_string", "negative", "not_a_number", "negative_rel", "null_rel"]) {
    expect(body).not.toContain(`himmel_eval_metric_regression{eval="lane-quality",metric="${m}"}`);
    expect(body).toContain(`# himmel_eval_metric_regression skipped: eval=lane-quality metric=${m} `);
  }
  expect(body).toContain('himmel_eval_metric_regression{eval="lane-quality",metric="valid"} 1');
  expect(body).not.toContain("metric=valid ");
});

function registryWithPaths(paths: Record<string, string>): string {
  const reg = JSON.parse(readFileSync(join(import.meta.dir, "ledgers.json"), "utf-8"));
  for (const row of reg.ledgers) if (paths[row.id]) row.default_path = paths[row.id];
  const out = join(tmp, "ledgers.json");
  writeFileSync(out, JSON.stringify(reg));
  return out;
}

test("exporter follows a moved ledgers.json default_path for flow-runs, session-runs, tool-call-census and eval-runs", async () => {
  const flow = join(tmp, "moved", "flow.jsonl");
  const session = join(tmp, "moved", "session.jsonl");
  const census = join(tmp, "moved", "census.jsonl");
  const evalRuns = join(tmp, "moved", "eval.jsonl");
  mkdirSync(join(tmp, "moved"));
  writeLines(flow, [
    serializeFlowRunStart(flowStart("moved-flow", "m1", "2026-07-13T11:00:00Z")),
    serializeFlowRunEnd(flowEnd("moved-flow", "m1", "2026-07-13T11:05:00Z", "complete", 1)),
  ]);
  writeLines(session, [serializeSessionRun(sessionStart("moved-s1", "2026-07-13T11:00:00Z", null, "moved-host"))]);
  writeLines(census, ["not json"]);
  writeLines(evalRuns, ["not json"]);
  const registry = registryWithPaths({ "flow-runs": flow, "session-runs": session, "tool-call-census": census, "eval-runs": evalRuns });
  const env = { HOME: join(tmp, "no-home"), HIMMEL_LEDGERS_JSON: registry };
  const body = await renderMetrics({
    nowMs: NOW,
    env,
    configPath: join(tmp, "missing-observability.json"),
    lanesPath: join(tmp, "no-lanes.json"),
    platform: "linux",
    procRoot: mkdtempSync(join(tmp, "empty-proc-")),
  });
  expect(body).toContain('flow="moved-flow"');
  expect(body).toContain("moved-host");
  expect(body).toContain("himmel_tool_* partial: 1 unparseable census row");
  expect(body).toContain("himmel_eval_* partial: 1 unparseable eval-runs row");
});

test("registryLedgerPath keeps USERPROFILE-first home for census and eval-runs, HOME-first for flow-runs", () => {
  const env = { HOME: "/h", USERPROFILE: "/u" };
  expect(registryLedgerPath("tool-call-census", env)).toBe(join("/u", ".himmel", "tool-call-census.jsonl"));
  expect(registryLedgerPath("eval-runs", env)).toBe(join("/u", ".himmel", "eval-runs.jsonl"));
  expect(registryLedgerPath("flow-runs", env)).toBe(join("/h", ".himmel", "flow-runs.jsonl"));
});

test("hook-chain-skips outside the repo root scans no worktree paths", () => {
  mkdirSync(join(tmp, "repo", ".claude", "worktrees", "wt1"), { recursive: true });
  const { paths } = defaultHookChainSkipLogPaths({ HOME: "/h", HIMMEL_LEDGERS_JSON: registryWithPaths({ "hook-chain-skips": "~/skips/skips.jsonl" }) }, join(tmp, "repo"));
  expect(paths).toEqual([join("/h", "skips", "skips.jsonl")]);
});

test("exporter follows a moved ledgers.json hook-chain-skips path", () => {
  const { paths } = defaultHookChainSkipLogPaths({ HIMMEL_LEDGERS_JSON: registryWithPaths({ "hook-chain-skips": "<repo>/moved-logs/skips.jsonl" }) }, join(tmp, "repo"));
  expect(paths[0]).toBe(join(tmp, "repo", "moved-logs", "skips.jsonl"));
});

test("renderMetrics and renderSessionsJson still render when the ledgers registry is missing", async () => {
  const flow = join(tmp, "flow.jsonl");
  writeLines(flow, [
    serializeFlowRunStart(flowStart("reg-flow", "r1", "2026-07-13T11:00:00Z")),
    serializeFlowRunEnd(flowEnd("reg-flow", "r1", "2026-07-13T11:05:00Z", "complete", 1)),
  ]);
  const env = { HOME: join(tmp, "no-home"), HIMMEL_LEDGERS_JSON: join(tmp, "absent-ledgers.json"), HIMMEL_FLOW_RUNS_LEDGER: flow };
  const opts = { nowMs: NOW, env, configPath: join(tmp, "missing-observability.json"), lanesPath: join(tmp, "no-lanes.json"), platform: "linux" as const, procRoot: mkdtempSync(join(tmp, "empty-proc-")) };
  expect(await renderMetrics(opts)).toContain('flow="reg-flow"');
  expect(typeof (await renderSessionsJson(opts))).toBe("string");
});

for (const [label, text] of [["invalid JSON", "{not json"], ["a null row", '{"ledgers":[null]}'], ["a row without default_path", '{"ledgers":[{"id":"flow-runs"}]}']] as const) test(`renderMetrics and renderSessionsJson still render when the ledgers registry is malformed (${label})`, async () => {
  const bad = join(tmp, "bad-ledgers.json");
  writeFileSync(bad, text);
  const flow = join(tmp, "flow.jsonl");
  writeLines(flow, [
    serializeFlowRunStart(flowStart("reg-flow", "r1", "2026-07-13T11:00:00Z")),
    serializeFlowRunEnd(flowEnd("reg-flow", "r1", "2026-07-13T11:05:00Z", "complete", 1)),
  ]);
  const env = { HOME: join(tmp, "no-home"), HIMMEL_LEDGERS_JSON: bad, HIMMEL_FLOW_RUNS_LEDGER: flow };
  const opts = { nowMs: NOW, env, configPath: join(tmp, "missing-observability.json"), lanesPath: join(tmp, "no-lanes.json"), platform: "linux" as const, procRoot: mkdtempSync(join(tmp, "empty-proc-")) };
  expect(await renderMetrics(opts)).toContain('flow="reg-flow"');
  expect(typeof (await renderSessionsJson(opts))).toBe("string");
});

function archivedEvalWorld() {
  const root = realpathSync(tmp);
  mkdirSync(join(root, "home"));
  const ledger = join(root, "eval-runs.jsonl");
  const registry = join(root, "registry.json");
  const shipped = JSON.parse(readFileSync(join(import.meta.dir, "ledgers.json"), "utf8")) as { ledgers: Array<Record<string, unknown>> };
  writeFileSync(registry, JSON.stringify({ ledgers: shipped.ledgers.filter((r) => r.id === "eval-runs").map((r) => ({ ...r, rotation_active: true })) }));
  writeLines(ledger, [
    evalRow({ run_id: "a1", eval: "guard-corpus", confighash: "c", ts: "2026-07-01T00:00:00Z", metrics: { regressions: 2 } }),
    evalRow({ run_id: "a2", eval: "guard-corpus", confighash: "c", ts: "2026-07-12T00:00:00Z", metrics: { regressions: 1 } }),
  ]);
  const scrape = async (evalPath = ledger) => normalizeMetrics(await renderMetrics({
    nowMs: NOW,
    configPath: join(root, "missing-observability.json"),
    flowLedgerPath: join(root, "none"),
    quotaLedgerPath: join(root, "none"),
    lanesPath: join(root, "no-lanes.json"),
    platform: "linux",
    evalRunsLedgerPath: evalPath,
  }));
  const compact = () => {
    const script = `
      const { compactLedger } = await import(${JSON.stringify(join(import.meta.dir, "ledger-archive.mjs"))});
      const registry = JSON.parse((await import('node:fs')).readFileSync(${JSON.stringify(registry)}, 'utf8'));
      compactLedger({ registry, id: 'eval-runs', writer: registry.ledgers[0].writer, policyOverride: (r) => r.ts >= '2026-07-10' });`;
    const out = spawnSync("node", ["--input-type=module", "-e", script], {
      encoding: "utf8",
      env: { ...process.env, HOME: join(root, "home"), HIMMEL_TMP_ROOT: root, HIMMEL_EVAL_RUNS_LEDGER: ledger },
    });
    expect(out.stderr).toBe("");
    expect(out.status).toBe(0);
    expect(readFileSync(ledger, "utf8")).not.toContain('"run_id":"a1"');
  };
  const listing = () => readdirSync(root).sort().map((n) => {
    const s = statSync(join(root, n));
    return `${n} ${s.size} ${s.mtimeMs}`;
  });
  const archive = () => join(root, readdirSync(root).find((n) => n.endsWith(".jsonl.zst")) as string);
  return { root, ledger, scrape, compact, listing, archive };
}

test("archived eval-runs: exporter output is identical after a compaction and the scrape writes nothing", async () => {
  const w = archivedEvalWorld();
  const before = await w.scrape();
  expect(before).toContain('himmel_eval_metric_baseline_delta{eval="guard-corpus",metric="regressions"} -1');
  w.compact();
  const files = w.listing();
  expect(await w.scrape()).toBe(before);
  expect(w.listing()).toEqual(files);
});

test("archived eval-runs: a symlink whose target lost its hot file reports an error state", async () => {
  const w = archivedEvalWorld();
  w.compact();
  const alias = join(w.root, "home", "eval-runs.jsonl");
  symlinkSync(w.ledger, join(w.root, "home", "shared.jsonl"));
  symlinkSync("shared.jsonl", alias);
  rmSync(w.ledger);
  const body = await w.scrape(alias);
  expect(body).toContain("himmel_eval_ledger_read_error 1");
  expect(body).not.toContain("himmel_eval_metric_value{");
});

for (const [name, damage] of [
  ["corrupt archive", (w: ReturnType<typeof archivedEvalWorld>) => appendFileSync(w.archive(), "x")],
  ["missing archive", (w: ReturnType<typeof archivedEvalWorld>) => rmSync(w.archive())],
  ["missing manifest", (w: ReturnType<typeof archivedEvalWorld>) => rmSync(w.ledger + ".manifest.json")],
  ["missing hot file", (w: ReturnType<typeof archivedEvalWorld>) => rmSync(w.ledger)],
] as const) {
  test(`archived eval-runs: a ${name} reports an error state, not metrics`, async () => {
    const w = archivedEvalWorld();
    w.compact();
    damage(w);
    const body = await w.scrape();
    expect(body).toContain("himmel_eval_ledger_read_error 1");
    expect(body).toContain("# himmel_eval_* omitted:");
    expect(body).not.toContain("himmel_eval_metric_value{");
    expect(body).not.toContain("himmel_eval_last_run_ok{");
  });
}
