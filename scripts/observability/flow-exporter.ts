// Passive Prometheus exporter over local flow/quota ledgers.
// Pure reader: no ledger writes, no process control, no enforcement.
import { existsSync, readFileSync, readdirSync, readlinkSync, realpathSync, statSync } from "node:fs";
import { basename, dirname, join, resolve, sep } from "node:path";
import { execFile } from "node:child_process";
import { promisify } from "node:util";
import { homedir, hostname } from "node:os";
import type { FlowRunEnd, FlowRunRow, FlowRunStart } from "../telegram/flow-run-ledger";
import {
  SESSION_END_REASONS,
  SUBAGENT_OUTCOMES,
  type SessionCloseRow,
  type SessionEndRow,
  type SessionRunRow,
  type SessionStartRow,
  type SubagentEndRow,
  type SubagentStartRow,
} from "./session-run-ledger";
import { scanQuietRunOrphans } from "./quiet-run-orphans";
import { defaultClaudeCachePath, readClaudeBank, readCodexBank, readGlmBank, readLaneQuotaTargets, type BankId, type BankResult } from "./quota-sources";

type LedgerRegistryRow = { id: string; default_path: string; override_env?: string };

const FALLBACK_LEDGER_ROWS: LedgerRegistryRow[] = [
  { id: "flow-runs", default_path: "~/.himmel/flow-runs.jsonl", override_env: "HIMMEL_FLOW_RUNS_LEDGER" },
  { id: "quota-gauge", default_path: "~/.himmel/quota-gauge.jsonl", override_env: "HIMMEL_QUOTA_GAUGE_LEDGER" },
  { id: "session-runs", default_path: "~/.himmel/session-runs.jsonl", override_env: "HIMMEL_SESSION_RUNS_LEDGER" },
  { id: "tool-call-census", default_path: "~/.himmel/tool-call-census.jsonl", override_env: "HIMMEL_TOOL_CENSUS" },
  { id: "hook-chain-skips", default_path: "<repo>/.claude/logs/hook-chain-skips.jsonl", override_env: "RUN_HOOK_CHAIN_SKIP_LOG" },
  { id: "eval-runs", default_path: "~/.himmel/eval-runs.jsonl", override_env: "HIMMEL_EVAL_RUNS_LEDGER" },
];
const warnedRegistryFiles = new Set<string>();

export function registryLedgerPath(id: string, env: Record<string, string | undefined>, repoRoot: string = join(import.meta.dir, "..", "..")): string {
  const registryFile = env.HIMMEL_LEDGERS_JSON?.trim() || join(import.meta.dir, "ledgers.json");
  let rows: LedgerRegistryRow[];
  try {
    rows = (JSON.parse(readFileSync(registryFile, "utf-8")) as { ledgers: LedgerRegistryRow[] }).ledgers;
    if (!Array.isArray(rows) || rows.some((r) => !r || typeof r.id !== "string" || typeof r.default_path !== "string" || (r.override_env !== undefined && typeof r.override_env !== "string"))) throw new Error("ledgers is not an array of {id, default_path, override_env?} rows");
  } catch (e) {
    if (!warnedRegistryFiles.has(registryFile)) {
      warnedRegistryFiles.add(registryFile);
      console.error(`flow-exporter: ledger registry ${registryFile} unreadable (${(e as Error).message}); using built-in default paths`);
    }
    rows = FALLBACK_LEDGER_ROWS;
  }
  const row = rows.find((r) => r.id === id);
  if (!row) throw new Error(`ledger '${id}' has no row in ${registryFile}`);
  const override = row.override_env ? env[row.override_env] : undefined;
  if (override && override.trim()) return override;
  const home = (id === "tool-call-census" || id === "eval-runs")
    ? (env.USERPROFILE ?? env.HOME ?? homedir())
    : (env.HOME ?? env.USERPROFILE ?? homedir());
  if (row.default_path.startsWith("~/")) return join(home, row.default_path.slice(2));
  if (row.default_path.startsWith("<repo>/")) return join(repoRoot, row.default_path.slice("<repo>/".length));
  return row.default_path;
}

const LOOKBACK_MS = 14 * 24 * 60 * 60 * 1000;
const DEFAULT_STALL_DEADLINE_SECONDS = 6 * 60 * 60;
const DEFAULT_SESSION_STALE_AFTER_SECONDS = 15 * 60;
const SESSION_DEAD_ALERT_TTL_SECONDS = 24 * 60 * 60;
const FLOW_STALLED_ALERT_TTL_SECONDS = 24 * 60 * 60;
const CACHE_TTL_MS = 60 * 1000;
const GIT_QUERY_TIMEOUT_MS = 10 * 1000;
const DEFAULT_PORT = 9877;

type FlowConfig = {
  name: string;
  cadence_seconds?: number;
  stall_deadline_seconds?: number;
};

export type ObservabilityConfig = {
  flows?: FlowConfig[];
  vault_path?: string;
  quota_sources?: {
    claude_cache_path?: string;
    codex_sessions_dir?: string;
    glm_ledger_path?: string;
  };
  graphify_repos?: Array<{ corpus: string; repo_path: string; default_branch?: string }>;
  sessions?: { stale_after_seconds?: number };
};

export type GitDivergenceResult = { unpushed: number | null; uncommittedFiles: number };
export type GitRunner = (vaultPath: string) => GitDivergenceResult | Promise<GitDivergenceResult>;

export type PidLivenessRunner = (pids: number[]) => Set<number>;

export function defaultPidLiveness(pids: number[]): Set<number> {
  if (pids.length === 0) return new Set<number>();
  const alive = new Set<number>();
  for (const pid of pids) {
    try { process.kill(pid, 0); alive.add(pid); }
    catch (e) { if ((e as NodeJS.ErrnoException).code !== "ESRCH") alive.add(pid); }
  }
  return alive;
}

type Cached<T> = {
  key: string;
  fetchedAtMs: number;
  value: T;
};

export type ExporterCache = {
  luna?: Cached<{ samples: string[] }>;
  lunaGit?: Cached<GitDivergenceResult>;
  shippedGraphAge?: Record<string, Cached<ShippedGraphAgeResult>>;
};

export type RenderMetricsOptions = {
  env?: Record<string, string | undefined>;
  nowMs?: number;
  configPath?: string;
  flowLedgerPath?: string;
  quotaLedgerPath?: string;
  evalRunsLedgerPath?: string;
  evalThresholdsPath?: string;
  sessionLedgerPath?: string;
  lanesPath?: string;
  fetchHealthStatePath?: string;
  toolCensusPath?: string;
  hookChainSkipLogPath?: string;
  platform?: NodeJS.Platform;
  procRoot?: string;
  gitRunner?: GitRunner;
  pidLivenessRunner?: PidLivenessRunner;
  localHost?: string;
  graphAgeRunner?: ShippedGraphAgeRunner;
  graphAgeBudgetMs?: number;
  cache?: ExporterCache;
};

type FlowStats = {
  flow: string;
  observed: boolean;
  lastSuccessTimestamp?: number;
  outcomes: Record<"complete" | "truncated" | "error" | "stalled" | "abandoned", number>;
  lastFailureTimestamp: Partial<Record<"truncated" | "error", number>>;
  latestEndMs?: number;
  latestItemsProcessed?: number | null;
  itemsProcessedTotal: number;
  hasItemsProcessedTotal: boolean;
  inFlight: number;
};

export function configPath(env: Record<string, string | undefined>): string {
  const override = env.HIMMEL_OBSERVABILITY_CONFIG;
  if (override && override.trim()) return override;
  const home = env.HOME ?? homedir();
  return join(home, ".himmel", "observability.json");
}

export function readConfig(path: string): ObservabilityConfig {
  if (!existsSync(path)) return {};
  try {
    const parsed = JSON.parse(readFileSync(path, "utf8")) as ObservabilityConfig;
    return parsed && typeof parsed === "object" ? parsed : {};
  } catch {
    return {};
  }
}

function timestampOf(row: FlowRunRow): number {
  const ts = row.ev === "start" ? row.fired_at : row.ended_at;
  const ms = Date.parse(ts);
  return Number.isFinite(ms) ? ms : NaN;
}

function deadlineSeconds(flow: string, config: ObservabilityConfig): number {
  const declared = (config.flows ?? []).find((f) => f.name === flow);
  if (declared?.stall_deadline_seconds && declared.stall_deadline_seconds > 0) {
    return declared.stall_deadline_seconds;
  }
  if (declared?.cadence_seconds && declared.cadence_seconds > 0) {
    return declared.cadence_seconds * 2;
  }
  return DEFAULT_STALL_DEADLINE_SECONDS;
}

function emptyStats(flow: string): FlowStats {
  return {
    flow,
    observed: false,
    outcomes: { complete: 0, truncated: 0, error: 0, stalled: 0, abandoned: 0 },
    lastFailureTimestamp: {},
    itemsProcessedTotal: 0,
    hasItemsProcessedTotal: false,
    inFlight: 0,
  };
}

function parseFlowLedgerRows(path: string, nowMs: number): { rows: FlowRunRow[]; ledgerRows: number } {
  const cutoff = nowMs - LOOKBACK_MS;
  const rows: FlowRunRow[] = [];
  for (const p of [path + ".1", path]) {
    if (!existsSync(p)) continue;
    const lines = readFileSync(p, "utf8").split(/\r?\n/);
    for (const line of lines) {
      if (!line.trim()) continue;
      let row: FlowRunRow;
      try {
        row = JSON.parse(line) as FlowRunRow;
      } catch {
        continue;
      }
      if (row.v !== 1 || (row.ev !== "start" && row.ev !== "end") || typeof row.flow !== "string") continue;
      const ms = timestampOf(row);
      if (!Number.isFinite(ms) || ms < cutoff || ms > nowMs + 60_000) continue;
      rows.push(row);
    }
  }
  return { rows, ledgerRows: rows.length };
}

function foldFlowLedger(
  rows: FlowRunRow[],
  config: ObservabilityConfig,
  nowMs: number,
  pidLiveness: PidLivenessRunner = defaultPidLiveness,
  localHost: string = hostname(),
): Map<string, FlowStats> {
  const stats = new Map<string, FlowStats>();
  const starts = new Map<string, FlowRunStart>();
  const endedRunIds = new Set<string>();

  for (const flow of config.flows ?? []) {
    if (flow.name) stats.set(flow.name, emptyStats(flow.name));
  }

  const ensure = (flow: string): FlowStats => {
    let s = stats.get(flow);
    if (!s) {
      s = emptyStats(flow);
      stats.set(flow, s);
    }
    return s;
  };

  for (const row of rows) {
    const s = ensure(row.flow);
    s.observed = true;
    if (row.ev === "start") {
      starts.set(row.run_id, row);
      continue;
    }

    const end = row as FlowRunEnd;
    endedRunIds.add(end.run_id);
    if (end.outcome === "complete" || end.outcome === "truncated" || end.outcome === "error") {
      s.outcomes[end.outcome]++;
      const endedMs = Date.parse(end.ended_at);
      if ((end.outcome === "truncated" || end.outcome === "error") && Number.isFinite(endedMs)) {
        const epoch = Math.floor(endedMs / 1000);
        const prev = s.lastFailureTimestamp[end.outcome];
        if (prev === undefined || epoch > prev) s.lastFailureTimestamp[end.outcome] = epoch;
      }
      if (end.outcome === "complete" && Number.isFinite(endedMs)) {
        const epoch = Math.floor(endedMs / 1000);
        if (s.lastSuccessTimestamp === undefined || epoch > s.lastSuccessTimestamp) {
          s.lastSuccessTimestamp = epoch;
        }
      }
      if (Number.isFinite(endedMs) && (s.latestEndMs === undefined || endedMs >= s.latestEndMs)) {
        s.latestEndMs = endedMs;
        s.latestItemsProcessed = end.items_processed;
      }
      if (typeof end.items_processed === "number" && Number.isFinite(end.items_processed)) {
        s.itemsProcessedTotal += end.items_processed;
        s.hasItemsProcessedTotal = true;
      }
    }
  }

  const expired: Array<{ start: FlowRunStart; probePid: number | null }> = [];
  for (const start of starts.values()) {
    if (endedRunIds.has(start.run_id)) continue;
    const s = ensure(start.flow);
    const firedMs = Date.parse(start.fired_at);
    if (!Number.isFinite(firedMs)) continue;
    const ageS = (nowMs - firedMs) / 1000;
    const deadline = deadlineSeconds(start.flow, config);
    if (ageS <= deadline) { s.inFlight++; continue; }
    if (ageS - deadline > FLOW_STALLED_ALERT_TTL_SECONDS) continue;
    const sameHost = typeof start.host === "string" && start.host.toLowerCase() === localHost.toLowerCase();
    const probePid = sameHost && typeof start.pid === "number" && Number.isFinite(start.pid) && start.pid > 0 ? start.pid : null;
    expired.push({ start, probePid });
  }
  const probeable = expired.flatMap((e) => (e.probePid === null ? [] : [e.probePid]));
  const alive = probeable.length > 0 ? pidLiveness(probeable) : new Set<number>();
  for (const e of expired) {
    const s = ensure(e.start.flow);
    if (e.probePid !== null && !alive.has(e.probePid)) s.outcomes.abandoned++;
    else s.outcomes.stalled++;
  }

  return stats;
}

function escLabel(value: string): string {
  return value.replace(/\\/g, "\\\\").replace(/\n/g, "\\n").replace(/"/g, '\\"');
}

function sample(name: string, labels: Record<string, string>, value: number): string {
  const entries = Object.entries(labels).sort(([a], [b]) => a.localeCompare(b));
  const labelText = entries.map(([k, v]) => `${k}="${escLabel(v)}"`).join(",");
  return labelText ? `${name}{${labelText}} ${formatNumber(value)}` : `${name} ${formatNumber(value)}`;
}

function formatNumber(value: number): string {
  return Number.isInteger(value) ? String(value) : value.toFixed(6).replace(/0+$/, "").replace(/\.$/, "");
}

function addFamily(lines: string[], name: string, help: string, type: "gauge" | "counter", samples: string[]): void {
  if (samples.length === 0) return;
  lines.push(`# HELP ${name} ${help}`);
  lines.push(`# TYPE ${name} ${type}`);
  lines.push(...samples);
}

function buildFlowMetrics(
  path: string,
  config: ObservabilityConfig,
  nowMs: number,
  pidLiveness?: PidLivenessRunner,
  localHost?: string,
): { lines: string[]; ledgerRows: number } {
  const { rows, ledgerRows } = parseFlowLedgerRows(path, nowMs);
  const stats = [...foldFlowLedger(rows, config, nowMs, pidLiveness, localHost).values()].sort((a, b) => a.flow.localeCompare(b.flow));
  const lines: string[] = [];

  addFamily(lines, "flow_run_last_success_timestamp", "Epoch seconds of the last complete run end row in the 14d ledger window.", "gauge",
    stats.flatMap((s) => s.lastSuccessTimestamp === undefined ? [] : [sample("flow_run_last_success_timestamp", { flow: s.flow }, s.lastSuccessTimestamp)]));

  const outcomes: Array<"complete" | "truncated" | "error" | "stalled" | "abandoned"> = ["complete", "truncated", "error", "stalled", "abandoned"];
  addFamily(lines, "flow_run_outcome_total", "Runs by outcome in the sliding 14d ledger window; exporter restarts and window slides can reset this counter. `stalled` = an unpaired start past its deadline whose process is alive or unprobeable; `abandoned` = the same, but the pid was confirmed dead on this host.", "counter",
    stats.flatMap((s) => s.observed ? outcomes.map((outcome) => sample("flow_run_outcome_total", { flow: s.flow, outcome }, s.outcomes[outcome])) : []));

  addFamily(lines, "flow_run_last_failure_timestamp", "Epoch seconds of the most recent truncated or error run end row per flow in the 14d ledger window; alert on recency, not on flow_run_outcome_total. Omitted when the window holds no such row.", "gauge",
    stats.flatMap((s) => (["truncated", "error"] as const).flatMap((outcome) =>
      s.lastFailureTimestamp[outcome] === undefined ? [] : [sample("flow_run_last_failure_timestamp", { flow: s.flow, outcome }, s.lastFailureTimestamp[outcome]!)])));

  addFamily(lines, "flow_run_stalled_current", "Unpaired starts past their stall deadline right now (pid alive or unprobeable, inside the stalled alert TTL); drops to 0 when the run ends or ages out.", "gauge",
    stats.flatMap((s) => s.observed ? [sample("flow_run_stalled_current", { flow: s.flow }, s.outcomes.stalled)] : []));

  addFamily(lines, "flow_run_items_processed", "Last ended run items_processed value; null is omitted.", "gauge",
    stats.flatMap((s) => typeof s.latestItemsProcessed === "number" ? [sample("flow_run_items_processed", { flow: s.flow }, s.latestItemsProcessed)] : []));

  addFamily(lines, "flow_run_items_processed_total", "Sum of non-null items_processed values in the sliding 14d ledger window.", "counter",
    stats.flatMap((s) => s.hasItemsProcessedTotal ? [sample("flow_run_items_processed_total", { flow: s.flow }, s.itemsProcessedTotal)] : []));

  addFamily(lines, "flow_run_in_flight", "Unpaired start rows still within the flow stall deadline.", "gauge",
    stats.map((s) => sample("flow_run_in_flight", { flow: s.flow }, s.inFlight)));

  addFamily(lines, "flow_cadence_seconds", "Declared cadence_seconds from observability.json, verbatim.", "gauge",
    [...(config.flows ?? [])]
      .filter((f) => f.name && f.cadence_seconds && f.cadence_seconds > 0)
      .sort((a, b) => a.name.localeCompare(b.name))
      .map((f) => sample("flow_cadence_seconds", { flow: f.name }, f.cadence_seconds!)));

  return { lines, ledgerRows };
}

export type SessionStatus = "running" | "dead" | "ended";

export type SessionView = {
  session_id: string;
  cwd: string | null;
  host: string;
  started_at: string;
  status: SessionStatus;
  end_reason: string | null;
  age_seconds: number;
  last_activity_seconds: number | null;
  subagents_started: number;
  subagents_active: number;
};

const SESSION_LABEL_MAX_CHARS = 64;

function sanitizeLabelValue(raw: unknown, fallback = "unknown"): string {
  if (typeof raw !== "string") return fallback;
  const cleaned = raw.replace(/[\u0000-\u001f\u007f]+/g, " ").trim();
  if (!cleaned) return fallback;
  return cleaned.length > SESSION_LABEL_MAX_CHARS ? cleaned.slice(0, SESSION_LABEL_MAX_CHARS) : cleaned;
}

function sessionStaleAfterSeconds(config: ObservabilityConfig): number {
  const declared = config.sessions?.stale_after_seconds;
  return typeof declared === "number" && Number.isFinite(declared) && declared > 0
    ? declared
    : DEFAULT_SESSION_STALE_AFTER_SECONDS;
}

function sessionRowTimestampMs(row: SessionRunRow): number {
  const ts = row.ev === "start"
    ? (row as SessionStartRow | SubagentStartRow).started_at
    : row.ev === "close"
    ? (row as SessionCloseRow).closed_at
    : (row as SessionEndRow | SubagentEndRow).ended_at;
  const ms = typeof ts === "string" ? Date.parse(ts) : NaN;
  return Number.isFinite(ms) ? ms : NaN;
}

function isSessionRunRow(raw: unknown): raw is SessionRunRow {
  if (!raw || typeof raw !== "object") return false;
  const r = raw as Record<string, unknown>;
  if (r.v !== 1 && r.v !== 2) return false;
  if (r.kind !== "session" && r.kind !== "subagent") return false;
  if (r.kind === "session") {
    if (r.ev !== "start" && r.ev !== "end" && r.ev !== "close") return false;
    return typeof r.session_id === "string" && r.session_id.length > 0;
  }
  if (r.ev !== "start" && r.ev !== "end") return false;
  return typeof r.subagent_id === "string" && r.subagent_id.length > 0
    && typeof r.parent_session_id === "string" && r.parent_session_id.length > 0;
}

export function parseSessionLedgerRows(path: string, nowMs: number): { rows: SessionRunRow[]; ledgerRows: number } {
  const cutoff = nowMs - LOOKBACK_MS;
  const rows: SessionRunRow[] = [];
  for (const p of [path + ".1", path]) {
    if (!existsSync(p)) continue;
    let text: string;
    try {
      text = readFileSync(p, "utf8");
    } catch {
      continue;
    }
    for (const line of text.split(/\r?\n/)) {
      if (!line.trim()) continue;
      let parsed: unknown;
      try {
        parsed = JSON.parse(line);
      } catch {
        continue;
      }
      if (!isSessionRunRow(parsed)) continue;
      const ms = sessionRowTimestampMs(parsed);
      if (!Number.isFinite(ms) || ms < cutoff || ms > nowMs + 60_000) continue;
      rows.push(parsed);
    }
  }
  return { rows, ledgerRows: rows.length };
}

function transcriptIdleSeconds(path: string | null, nowMs: number): number | null {
  if (!path) return null;
  try {
    const mtimeMs = statSync(path).mtimeMs;
    if (!Number.isFinite(mtimeMs)) return null;
    return Math.max(0, (nowMs - mtimeMs) / 1000);
  } catch {
    return null;
  }
}

type SessionFold = {
  sessions: SessionView[];
  endRows: SessionEndRow[];
  subagentStarts: SubagentStartRow[];
  subagentEndIds: Set<string>;
  subagentEnds: SubagentEndRow[];
  closedAtMsBySessionId: Map<string, number>;
};

export function foldSessionLedger(rows: SessionRunRow[], nowMs: number, staleAfterSeconds: number): SessionFold {
  const starts = new Map<string, SessionStartRow>();
  const ends = new Map<string, SessionEndRow>();
  const closes = new Map<string, SessionCloseRow>();
  const subagentStarts = new Map<string, SubagentStartRow>();
  const subagentEnds = new Map<string, SubagentEndRow>();

  for (const row of rows) {
    if (row.kind === "session") {
      if (row.ev === "start") starts.set(row.session_id, row);
      else if (row.ev === "end") ends.set(row.session_id, row);
      else closes.set(row.session_id, row);
      continue;
    }
    if (row.ev === "start") subagentStarts.set(row.subagent_id, row);
    else subagentEnds.set(row.subagent_id, row);
  }

  const statuses = new Map<string, SessionStatus>();
  const views: SessionView[] = [];
  for (const start of starts.values()) {
    const end = ends.get(start.session_id);
    const idle = transcriptIdleSeconds(start.transcript_path, nowMs);
    const startedMs = Date.parse(start.started_at);
    const ageSeconds = Number.isFinite(startedMs) ? Math.max(0, (nowMs - startedMs) / 1000) : 0;
    const activitySeconds = idle ?? ageSeconds;
    const status: SessionStatus = end ? "ended" : activitySeconds <= staleAfterSeconds ? "running" : "dead";
    statuses.set(start.session_id, status);
    views.push({
      session_id: start.session_id,
      cwd: start.cwd,
      host: sanitizeLabelValue(start.host),
      started_at: start.started_at,
      status,
      end_reason: end ? sanitizeLabelValue(end.reason, "other") : null,
      age_seconds: ageSeconds,
      last_activity_seconds: idle,
      subagents_started: 0,
      subagents_active: 0,
    });
  }

  const viewById = new Map(views.map((v) => [v.session_id, v]));
  for (const sub of subagentStarts.values()) {
    const view = viewById.get(sub.parent_session_id);
    if (!view) continue;
    view.subagents_started++;
    if (!subagentEnds.has(sub.subagent_id) && statuses.get(sub.parent_session_id) === "running") {
      view.subagents_active++;
    }
  }

  views.sort((a, b) => (b.started_at.localeCompare(a.started_at)) || a.session_id.localeCompare(b.session_id));

  const closedAtMsBySessionId = new Map<string, number>();
  for (const [sessionId, row] of closes) {
    const ms = Date.parse(row.closed_at);
    if (Number.isFinite(ms)) closedAtMsBySessionId.set(sessionId, ms);
  }

  return {
    sessions: views,
    endRows: [...ends.values()],
    subagentStarts: [...subagentStarts.values()],
    subagentEndIds: new Set(subagentEnds.keys()),
    subagentEnds: [...subagentEnds.values()],
    closedAtMsBySessionId,
  };
}

function buildSessionMetrics(path: string, config: ObservabilityConfig, nowMs: number): { lines: string[]; ledgerRows: number } {
  const { rows, ledgerRows } = parseSessionLedgerRows(path, nowMs);
  const staleAfterSeconds = sessionStaleAfterSeconds(config);
  const fold = foldSessionLedger(rows, nowMs, staleAfterSeconds);
  const lines: string[] = [];

  const strandedParents = new Set<string>();
  for (const sub of fold.subagentStarts) {
    if (!fold.subagentEndIds.has(sub.subagent_id)) strandedParents.add(sub.parent_session_id);
  }

  const byHost = new Map<string, { active: number; dead: number }>();
  for (const view of fold.sessions) {
    const bucket = byHost.get(view.host) ?? { active: 0, dead: 0 };
    if (view.status === "running") bucket.active++;
    if (view.status === "dead") {
      const activitySeconds = view.last_activity_seconds ?? view.age_seconds;
      if (activitySeconds - staleAfterSeconds <= SESSION_DEAD_ALERT_TTL_SECONDS) {
        const lastActivityMs = view.last_activity_seconds === null ? null : nowMs - view.last_activity_seconds * 1000;
        const closedAtMs = fold.closedAtMsBySessionId.get(view.session_id);
        const declaredClosed = lastActivityMs !== null && closedAtMs !== undefined && (lastActivityMs - closedAtMs) / 1000 <= staleAfterSeconds;
        const stranded = strandedParents.has(view.session_id);
        if (!declaredClosed || stranded) bucket.dead++;
      }
    }
    byHost.set(view.host, bucket);
  }
  const hosts = [...byHost.keys()].sort((a, b) => a.localeCompare(b));

  addFamily(lines, "session_active_total", "Claude Code sessions with an unpaired start row whose transcript is still advancing.", "gauge",
    hosts.map((host) => sample("session_active_total", { host }, byHost.get(host)!.active)));
  addFamily(lines, "session_dead_total", "Sessions with an unpaired start row whose transcript went stale — crashed, killed, or wedged. SessionEnd never fires for these, so a purely start/end-paired ledger cannot see them.", "gauge",
    hosts.map((host) => sample("session_dead_total", { host }, byHost.get(host)!.dead)));

  const reasonCounts = new Map<string, number>();
  for (const reason of SESSION_END_REASONS) reasonCounts.set(reason, 0);
  for (const end of fold.endRows) {
    const reason = sanitizeLabelValue(end.reason, "other");
    const key = reasonCounts.has(reason) ? reason : "other";
    reasonCounts.set(key, (reasonCounts.get(key) ?? 0) + 1);
  }
  addFamily(lines, "session_end_outcome_total", "Graceful session_end rows by reason in the sliding 14d ledger window; window slides read as counter resets, same caveat as flow_run_outcome_total.", "counter",
    fold.endRows.length > 0 ? SESSION_END_REASONS.map((reason) => sample("session_end_outcome_total", { reason }, reasonCounts.get(reason) ?? 0)) : []);

  const viewBySession = new Map(fold.sessions.map((v) => [v.session_id, v]));
  const typeBySubagent = new Map(fold.subagentStarts.map((s) => [s.subagent_id, sanitizeLabelValue(s.subagent_type)]));
  const activeByPair = new Map<string, number>();
  for (const sub of fold.subagentStarts) {
    const parent = viewBySession.get(sub.parent_session_id);
    const host = parent?.host ?? "unknown";
    const subagentType = typeBySubagent.get(sub.subagent_id) ?? "unknown";
    const key = `${host}\u0000${subagentType}`;
    const current = activeByPair.get(key) ?? 0;
    const active = !fold.subagentEndIds.has(sub.subagent_id) && parent?.status === "running";
    activeByPair.set(key, current + (active ? 1 : 0));
  }
  addFamily(lines, "subagent_active_total", "Task-tool subagents with an unpaired start row under a still-running parent session.", "gauge",
    [...activeByPair.entries()]
      .sort(([a], [b]) => a.localeCompare(b))
      .map(([key, count]) => {
        const [host, subagent_type] = key.split("\u0000");
        return sample("subagent_active_total", { host, subagent_type }, count);
      }));

  const outcomeByType = new Map<string, Map<string, number>>();
  for (const end of fold.subagentEnds) {
    const subagentType = typeBySubagent.get(end.subagent_id) ?? "unknown";
    const outcome = sanitizeLabelValue(end.outcome, "unknown");
    const key = (SUBAGENT_OUTCOMES as readonly string[]).includes(outcome) ? outcome : "unknown";
    let byOutcome = outcomeByType.get(subagentType);
    if (!byOutcome) {
      byOutcome = new Map(SUBAGENT_OUTCOMES.map((o) => [o as string, 0]));
      outcomeByType.set(subagentType, byOutcome);
    }
    byOutcome.set(key, (byOutcome.get(key) ?? 0) + 1);
  }
  addFamily(lines, "subagent_outcome_total", "Subagent end rows by coarse outcome in the sliding 14d ledger window. `unknown` means the tool response could not be classified, never an assumed success.", "counter",
    [...outcomeByType.entries()]
      .sort(([a], [b]) => a.localeCompare(b))
      .flatMap(([subagent_type, byOutcome]) => SUBAGENT_OUTCOMES.map((outcome) => sample("subagent_outcome_total", { subagent_type, outcome }, byOutcome.get(outcome) ?? 0))));

  return { lines, ledgerRows };
}

export function renderSessionsJson(options: RenderMetricsOptions = {}): string {
  const env = options.env ?? process.env;
  const nowMs = options.nowMs ?? Date.now();
  const cfg = readConfig(options.configPath ?? configPath(env));
  const staleAfterSeconds = sessionStaleAfterSeconds(cfg);
  const path = options.sessionLedgerPath ?? registryLedgerPath("session-runs", env);
  const { rows, ledgerRows } = parseSessionLedgerRows(path, nowMs);
  const fold = foldSessionLedger(rows, nowMs, staleAfterSeconds);
  return JSON.stringify({
    v: 1,
    generated_at: new Date(nowMs).toISOString(),
    stale_after_seconds: staleAfterSeconds,
    ledger_rows: ledgerRows,
    sessions: fold.sessions,
  });
}

const FETCH_HEALTH_STATUSES = [
  "ok",
  "auth-or-cookie-expired",
  "blocked-or-rate-limited",
  "transport-fail",
] as const;

type FetchHealthStatus = typeof FETCH_HEALTH_STATUSES[number];

function defaultFetchHealthStatePath(env: Record<string, string | undefined>): string {
  const override = env.HIMMEL_FETCH_HEALTH_STATE;
  if (override && override.trim()) return override;
  return join(env.USERPROFILE ?? env.HOME ?? homedir(), ".himmel", "fetch-health.json");
}

function fetchHealthMetrics(path: string): { lines: string[]; comments: string[] } {
  if (!existsSync(path)) return { lines: [], comments: [] };
  try {
    const parsed = JSON.parse(readFileSync(path, "utf8")) as unknown;
    if (!parsed || typeof parsed !== "object") throw new Error("state is not an object");
    const sources = (parsed as Record<string, unknown>).sources;
    if (!sources || typeof sources !== "object" || Array.isArray(sources)) {
      throw new Error("sources is not an object");
    }

    const statusSamples: string[] = [];
    const successSamples: string[] = [];
    for (const [source, value] of Object.entries(sources).sort(([a], [b]) => a.localeCompare(b))) {
      if (!source || /[\r\n]/.test(source) || !value || typeof value !== "object" || Array.isArray(value)) continue;
      const row = value as Record<string, unknown>;
      const status = row.status;
      if (typeof status !== "string" || !FETCH_HEALTH_STATUSES.includes(status as FetchHealthStatus)) continue;
      for (const candidate of FETCH_HEALTH_STATUSES) {
        statusSamples.push(sample("clip_fetch_source_status", { source, status: candidate }, candidate === status ? 1 : 0));
      }
      const lastSuccess = row.last_success_timestamp;
      if (typeof lastSuccess === "number" && Number.isFinite(lastSuccess) && lastSuccess >= 0) {
        successSamples.push(sample("clip_fetch_source_last_success_timestamp", { source }, lastSuccess));
      }
    }

    const lines: string[] = [];
    addFamily(lines, "clip_fetch_source_status", "One-hot daily fetch-health classification for each live Luna clip source.", "gauge", statusSamples);
    addFamily(lines, "clip_fetch_source_last_success_timestamp", "Epoch seconds of the last successful known-good fetch probe per Luna clip source.", "gauge", successSamples);
    return { lines, comments: [] };
  } catch (e) {
    const message = e instanceof Error && e.message ? e.message : "state parse failed";
    return { lines: [], comments: [`# clip_fetch_source_* omitted: ${message.replace(/\s+/g, " ").trim()}`] };
  }
}

const TOOL_CENSUS_WINDOW_MS = 24 * 60 * 60 * 1000;
const TOOL_CENSUS_FUTURE_GRACE_MS = 5 * 60 * 1000;

function defaultToolCensusPath(env: Record<string, string | undefined>): string {
  return registryLedgerPath("tool-call-census", env);
}

function bump(counts: Map<string, Map<string, number>>, project: string, key: string, by: number): void {
  let byKey = counts.get(project);
  if (!byKey) {
    byKey = new Map();
    counts.set(project, byKey);
  }
  byKey.set(key, (byKey.get(key) ?? 0) + by);
}

function nonNegativeInt(raw: unknown): number {
  return typeof raw === "number" && Number.isFinite(raw) && raw >= 0 ? Math.floor(raw) : 0;
}

function toolCensusMetrics(path: string, nowMs: number): { lines: string[]; comments: string[] } {
  if (!existsSync(path)) return { lines: [], comments: [] };
  let text: string;
  try {
    text = readFileSync(path, "utf8");
  } catch (e) {
    const message = e instanceof Error && e.message ? e.message : "census read failed";
    return { lines: [], comments: [`# himmel_tool_* omitted: ${message.replace(/\s+/g, " ").trim()}`] };
  }

  const calls = new Map<string, Map<string, number>>();
  const errors = new Map<string, Map<string, number>>();
  const denials = new Map<string, Map<string, number>>();
  const denialSessions = new Map<string, Map<string, number>>();
  const denialMax = new Map<string, Map<string, number>>();
  const sessions = new Map<string, Map<string, number>>();
  const cutoffMs = nowMs - TOOL_CENSUS_WINDOW_MS;
  let skipped = 0;

  for (const line of text.split("\n")) {
    const trimmed = line.trim();
    if (!trimmed) continue;
    let row: Record<string, unknown>;
    try {
      const parsed = JSON.parse(trimmed) as unknown;
      if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) throw new Error("not an object");
      row = parsed as Record<string, unknown>;
    } catch {
      skipped += 1;
      continue;
    }

    const endedAt = typeof row.ended_at === "string" ? Date.parse(row.ended_at) : NaN;
    if (!Number.isFinite(endedAt) || endedAt < cutoffMs || endedAt > nowMs + TOOL_CENSUS_FUTURE_GRACE_MS) continue;

    const project = sanitizeLabelValue(row.project);
    bump(sessions, project, "", 1);
    const toolCalls = row.tool_calls;
    if (toolCalls && typeof toolCalls === "object" && !Array.isArray(toolCalls)) {
      for (const [rawTool, value] of Object.entries(toolCalls as Record<string, unknown>)) {
        if (!value || typeof value !== "object" || Array.isArray(value)) continue;
        const stats = value as Record<string, unknown>;
        const tool = sanitizeLabelValue(rawTool);
        bump(calls, project, tool, nonNegativeInt(stats.calls));
        bump(errors, project, tool, nonNegativeInt(stats.errors));
      }
    }

    const rowDenials = row.denials;
    if (rowDenials && typeof rowDenials === "object" && !Array.isArray(rowDenials)) {
      for (const [rawClass, value] of Object.entries(rowDenials as Record<string, unknown>)) {
        const guard = sanitizeLabelValue(rawClass);
        const n = nonNegativeInt(value);
        bump(denials, project, guard, n);
        if (n > 0) {
          bump(denialSessions, project, guard, 1);
          const byGuard = denialMax.get(project) ?? new Map<string, number>();
          denialMax.set(project, byGuard);
          byGuard.set(guard, Math.max(byGuard.get(guard) ?? 0, n));
        }
      }
    }
  }

  const flatten = (counts: Map<string, Map<string, number>>, name: string, label: string): string[] =>
    [...counts.entries()]
      .sort(([a], [b]) => a.localeCompare(b))
      .flatMap(([project, byKey]) =>
        [...byKey.entries()]
          .sort(([a], [b]) => a.localeCompare(b))
          .map(([key, value]) => sample(name, { [label]: key, project }, value)));

  const lines: string[] = [];
  addFamily(lines, "himmel_tool_calls_total", "Tool calls per tool and project folded from the last 24h of the session tool-call census. WINDOW-FOLDED: the value drops as sessions age out, which reads as a counter reset.", "counter",
    flatten(calls, "himmel_tool_calls_total", "tool"));
  addFamily(lines, "himmel_tool_errors_total", "Errored tool results per tool and project over the same 24h census window; an explicit 0 means the tool ran without an error, never that the census is missing.", "counter",
    flatten(errors, "himmel_tool_errors_total", "tool"));
  addFamily(lines, "himmel_tool_denials_total", "Guardrail denials by class (hook name, `auto-mode-classifier`, `user-rejected`, or `hook-unclassified`) over the same 24h census window.", "counter",
    flatten(denials, "himmel_tool_denials_total", "class"));
  addFamily(lines, "himmel_tool_denial_sessions", "Distinct census sessions with at least one denial by a guard, per guard and project, over the same 24h census window; divide by himmel_tool_sessions for the share of sessions the guard hit.", "gauge",
    flatten(denialSessions, "himmel_tool_denial_sessions", "guard"));
  addFamily(lines, "himmel_tool_denial_max_per_session", "Most denials one session took from a guard, per guard and project, over the same 24h census window.", "gauge",
    flatten(denialMax, "himmel_tool_denial_max_per_session", "guard"));
  addFamily(lines, "himmel_tool_sessions", "Census sessions per project in the same 24h window: the denominator for himmel_tool_denial_sessions.", "gauge",
    [...sessions.entries()].sort(([a], [b]) => a.localeCompare(b)).map(([project, byKey]) =>
      sample("himmel_tool_sessions", { project }, byKey.get("") ?? 0)));

  const comments = skipped > 0 ? [`# himmel_tool_* partial: ${skipped} unparseable census row(s) skipped`] : [];
  return { lines, comments };
}

const HOOK_CHAIN_WINDOW_MS = 10 * 60 * 1000;
const HOOK_CHAIN_FUTURE_GRACE_MS = 5 * 60 * 1000;
const HOOK_CHAIN_ACTIONS = ["deny", "skip"] as const;

export function defaultHookChainSkipLogPaths(env: Record<string, string | undefined>, repoRoot: string = join(import.meta.dir, "..", "..")): { paths: string[]; worktreesDirUnreadable: boolean } {
  const override = env.RUN_HOOK_CHAIN_SKIP_LOG;
  if (override && override.trim()) return { paths: [override], worktreesDirUnreadable: false };
  const repoLog = registryLedgerPath("hook-chain-skips", env, repoRoot);
  const paths = [repoLog];
  const insideRepo = repoLog.startsWith(repoRoot + sep);
  const relLog = insideRepo ? repoLog.slice(repoRoot.length + 1) : "";
  const worktreesDir = join(repoRoot, ".claude", "worktrees");
  let worktreesDirUnreadable = false;
  if (insideRepo && existsSync(worktreesDir)) {
    try {
      for (const name of readdirSync(worktreesDir)) {
        const dir = join(worktreesDir, name);
        try {
          if (!statSync(dir).isDirectory()) continue;
        } catch {
          continue;
        }
        paths.push(join(dir, relLog));
      }
    } catch {
      worktreesDirUnreadable = true;
    }
  }
  return { paths, worktreesDirUnreadable };
}

export function hookChainMetrics(paths: string[], nowMs: number): { lines: string[]; comments: string[]; unreadableCount: number } {
  const counts = new Map<string, number>(HOOK_CHAIN_ACTIONS.map((a) => [a, 0]));
  const cutoffMs = nowMs - HOOK_CHAIN_WINDOW_MS;
  let malformedRows = 0;
  let existingCount = 0;
  let readableCount = 0;
  const unreadableLogs: string[] = [];

  for (const path of paths) {
    if (!existsSync(path)) continue;
    existingCount += 1;
    let text: string;
    try {
      text = readFileSync(path, "utf8");
    } catch (e) {
      const message = e instanceof Error && e.message ? e.message : "skip log read failed";
      unreadableLogs.push(message.replace(/\s+/g, " ").trim());
      continue;
    }
    readableCount += 1;
    for (const line of text.split("\n")) {
      const trimmed = line.trim();
      if (!trimmed) continue;
      let row: Record<string, unknown>;
      try {
        const parsed = JSON.parse(trimmed) as unknown;
        if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) throw new Error("not an object");
        row = parsed as Record<string, unknown>;
      } catch {
        malformedRows += 1;
        continue;
      }
      const ts = typeof row.ts === "string" ? Date.parse(row.ts) : NaN;
      if (!Number.isFinite(ts)) {
        malformedRows += 1;
        continue;
      }
      if (ts < cutoffMs || ts > nowMs + HOOK_CHAIN_FUTURE_GRACE_MS) continue;
      const action = typeof row.action === "string" ? row.action : "";
      if (!counts.has(action)) {
        malformedRows += 1;
        continue;
      }
      counts.set(action, counts.get(action)! + 1);
    }
  }

  const comments: string[] = [];
  if (existingCount === 0) {
    comments.push("# hook_chain_budget_events_recent: skip log absent, reporting 0");
  } else if (readableCount === 0) {
    const detail = unreadableLogs.length === 1
      ? unreadableLogs[0]
      : `${unreadableLogs.length} skip logs unreadable (first: ${unreadableLogs[0]})`;
    return { lines: [], comments: [`# hook_chain_budget_events_recent omitted: ${detail}`], unreadableCount: unreadableLogs.length };
  } else {
    if (malformedRows > 0) comments.push(`# hook_chain_budget_events_recent partial: ${malformedRows} malformed or unrecognised skip-log row(s) skipped`);
    if (unreadableLogs.length > 0) comments.push(`# hook_chain_budget_events_recent partial: ${unreadableLogs.length} skip log(s) unreadable, counts from the rest still included (first: ${unreadableLogs[0]})`);
  }

  const lines: string[] = [];
  addFamily(lines, "hook_chain_budget_events_recent",
    "Hook-chain members that blew their time budget in the last 10 minutes, by action (`skip` = the guard silently did not evaluate the tool call, `deny` = the tool call was refused fail-closed). Folded from the skip log scripts/hooks/run-hook-with-bash.js writes. A GAUGE over a sliding window, deliberately NOT a window-folded counter: a folded counter reads its own window slide as a reset, which is how increase() invents phantom spikes. Both actions are always emitted, 0 included, so a quiet box renders Normal instead of Grafana NoData.",
    "gauge",
    HOOK_CHAIN_ACTIONS.map((action) => sample("hook_chain_budget_events_recent", { action }, counts.get(action)!)));
  return { lines, comments, unreadableCount: unreadableLogs.length };
}

export function hookChainSkipLogUnreadableMetrics(unreadableLogCount: number, worktreesDirUnreadable: boolean): string[] {
  const value = unreadableLogCount + (worktreesDirUnreadable ? 1 : 0);
  const lines: string[] = [];
  addFamily(lines, "hook_chain_skip_log_unreadable",
    "Count of hook-chain skip logs that exist but could not be read, plus 1 if the .claude/worktrees directory exists but could not be enumerated. Always emitted, 0 when healthy. Non-zero means this early-warning signal is degraded and hook_chain_budget_events_recent may be under-counting — the budget alerts cannot be trusted while this is set.",
    "gauge",
    [sample("hook_chain_skip_log_unreadable", {}, value)]);
  return lines;
}

function quietRunOrphanMetrics(platform: NodeJS.Platform, procRoot?: string): { lines: string[]; comments: string[] } {
  if (platform !== "linux") return { lines: [], comments: ["# quiet_run_orphan_count omitted: platform has no /proc"] };
  try {
    const counts = scanQuietRunOrphans(procRoot);
    const lines: string[] = [];
    addFamily(lines, "quiet_run_orphan_count", "quiet-run.sh suites whose owning session is gone (kind=suite) and tail -f followers of a quiet-run log with no remaining writer (kind=tail).", "gauge", [
      sample("quiet_run_orphan_count", { kind: "suite" }, counts.suite),
      sample("quiet_run_orphan_count", { kind: "tail" }, counts.tail),
    ]);
    return { lines, comments: [] };
  } catch (e) {
    const message = e instanceof Error && e.message ? e.message : "/proc scan failed";
    return { lines: [], comments: [`# quiet_run_orphan_count omitted: ${message.replace(/\s+/g, " ").trim()}`] };
  }
}

function frontmatter(text: string): string {
  if (!text.startsWith("---")) return "";
  const end = text.indexOf("\n---", 3);
  if (end < 0) return "";
  return text.slice(3, end);
}

function lunaMetrics(config: ObservabilityConfig, nowMs: number, cache: ExporterCache): string[] {
  const vault = config.vault_path;
  if (!vault) return [];
  const key = vault;
  if (cache.luna && cache.luna.key === key && nowMs - cache.luna.fetchedAtMs < CACHE_TTL_MS) {
    return cache.luna.value.samples;
  }

  const samples: string[] = [];
  const clippings = join(vault, "Clippings");
  if (!existsSync(clippings)) {
    cache.luna = { key, fetchedAtMs: nowMs, value: { samples } };
    return samples;
  }

  let unprocessed = 0;
  let unharvested = 0;
  for (const name of readdirSync(clippings)) {
    try {
      const path = join(clippings, name);
      if (!name.endsWith(".md") || !statSync(path).isFile()) continue;
      const fm = frontmatter(readFileSync(path, "utf8"));
      if (!/^processed:\s*true\s*$/m.test(fm)) unprocessed++;
      if (!/^harvested_at:\s*.+$/m.test(fm)) unharvested++;
    } catch {
      continue;
    }
  }

  addFamily(samples, "luna_inbox_backlog", "Luna clipping inbox backlog by processing stage.", "gauge", [
    sample("luna_inbox_backlog", { stage: "unprocessed" }, unprocessed),
    sample("luna_inbox_backlog", { stage: "unharvested" }, unharvested),
  ]);

  const month = new Date(nowMs).toISOString().slice(0, 7);
  const doneDir = join(clippings, "_done", month);
  if (existsSync(doneDir)) {
    try {
      let count = 0;
      for (const name of readdirSync(doneDir)) {
        try {
          if (name.endsWith(".md") && statSync(join(doneDir, name)).isFile()) count++;
        } catch {
          continue;
        }
      }
      addFamily(samples, "luna_done_graduations_month", "Count of Luna clippings graduated into the current YYYY-MM done folder.", "gauge", [
        sample("luna_done_graduations_month", {}, count),
      ]);
    } catch {
    }
  }

  cache.luna = { key, fetchedAtMs: nowMs, value: { samples } };
  return samples;
}

export type GitCommandResult = { exitCode: number; stdout: string; stderr: string };
export type GitCommandRunner = (args: string[], cwd: string, timeoutMs: number) => Promise<GitCommandResult>;

async function runGitCommand(args: string[], cwd: string, timeoutMs: number): Promise<GitCommandResult> {
  const proc = Bun.spawn(["git", ...args], { cwd, stdout: "pipe", stderr: "pipe" });
  const timer = setTimeout(() => {
    try { proc.kill(); } catch { }
  }, timeoutMs);
  try {
    const [exitCode, out, err] = await Promise.all([proc.exited, new Response(proc.stdout).text(), new Response(proc.stderr).text()]);
    clearTimeout(timer);
    return { exitCode, stdout: out, stderr: err };
  } catch (e) {
    clearTimeout(timer);
    throw e;
  }
}

export async function runGitDivergence(vaultPath: string, run: GitCommandRunner = runGitCommand): Promise<GitDivergenceResult> {
  const status = await run(["status", "--porcelain"], vaultPath, GIT_QUERY_TIMEOUT_MS);
  if (status.exitCode !== 0) throw new Error(`git status exited ${status.exitCode}`);
  const uncommittedFiles = status.stdout.split(/\r?\n/).filter((l) => l.trim().length > 0).length;

  const rev = await run(["rev-list", "--count", "@{u}..HEAD"], vaultPath, GIT_QUERY_TIMEOUT_MS);
  let unpushed: number | null;
  if (rev.exitCode === 0 && /^\d+$/.test(rev.stdout.trim())) {
    unpushed = Number(rev.stdout.trim());
  } else if (/no upstream configured/i.test(rev.stderr)) {
    unpushed = null;
  } else {
    const detail = (rev.stderr.trim() || rev.stdout.trim() || "no output").slice(0, 200);
    throw new Error(`git rev-list @{u}..HEAD exited ${rev.exitCode}: ${detail}`);
  }

  return { unpushed, uncommittedFiles };
}

function lunaGitOmitComment(reason: string): string {
  return `# luna_git_* omitted: ${reason.replace(/\s+/g, " ").trim() || "git query failed"}`;
}

function buildLunaGitLines(result: GitDivergenceResult): string[] {
  const lines: string[] = [];
  addFamily(lines, "luna_git_unpushed_commits", "Commits on HEAD not yet pushed to @{u} (git rev-list --count @{u}..HEAD; no fetch). Omitted when the vault has no upstream configured — a true 'behind' count would need a fetch and is intentionally not implemented (passivity invariant).", "gauge",
    result.unpushed !== null ? [sample("luna_git_unpushed_commits", {}, result.unpushed)] : []);
  addFamily(lines, "luna_git_uncommitted_files", "Line count of `git status --porcelain` in the luna vault clone.", "gauge",
    [sample("luna_git_uncommitted_files", {}, result.uncommittedFiles)]);
  return lines;
}

async function lunaGitMetrics(
  config: ObservabilityConfig,
  opts: Required<Pick<RenderMetricsOptions, "nowMs" | "cache">> & { gitRunner?: GitRunner },
): Promise<{ lines: string[]; comments: string[] }> {
  const vault = config.vault_path;
  if (!vault) return { lines: [], comments: [] };

  const key = vault;
  if (opts.cache.lunaGit && opts.cache.lunaGit.key === key && opts.nowMs - opts.cache.lunaGit.fetchedAtMs < CACHE_TTL_MS) {
    return { lines: buildLunaGitLines(opts.cache.lunaGit.value), comments: [] };
  }

  const runner = opts.gitRunner ?? runGitDivergence;
  try {
    const result = await runner(vault);
    opts.cache.lunaGit = { key, fetchedAtMs: opts.nowMs, value: result };
    return { lines: buildLunaGitLines(result), comments: [] };
  } catch (e) {
    delete opts.cache.lunaGit;
    const message = e instanceof Error && e.message ? e.message : "git query failed";
    return { lines: [], comments: [lunaGitOmitComment(message)] };
  }
}

export type ShippedGraphAgeResult = { epochSeconds: number } | null;
export type ShippedGraphAgeRunner = (repoPath: string, ref: string) => Promise<ShippedGraphAgeResult>;

const SHIPPED_GRAPH_PATH = "graphify-out/graph.json";
const DEFAULT_SHIPPED_GRAPH_REF = "main";

export async function readShippedGraphCommitTime(repoPath: string, ref: string = DEFAULT_SHIPPED_GRAPH_REF, run: GitCommandRunner = runGitCommand): Promise<ShippedGraphAgeResult> {
  const res = await run(["log", "-1", "--format=%ct", ref, "--", SHIPPED_GRAPH_PATH], repoPath, GIT_QUERY_TIMEOUT_MS);
  if (res.exitCode !== 0) {
    const detail = (res.stderr.trim() || res.stdout.trim() || "no output").slice(0, 200);
    throw new Error(`git log -1 ${ref} -- ${SHIPPED_GRAPH_PATH} exited ${res.exitCode}: ${detail}`);
  }
  const out = res.stdout.trim();
  if (!out) return null;
  const epochSeconds = Number(out);
  if (!Number.isFinite(epochSeconds)) {
    throw new Error(`git log produced a non-numeric commit time: ${out.slice(0, 80)}`);
  }
  return { epochSeconds };
}

function shippedGraphAgeOmitComment(corpus: string, reason: string): string {
  return `# graphify_shipped_graph_age_seconds omitted (corpus=${corpus}): ${reason.replace(/\s+/g, " ").trim() || "shipped-graph query failed"}`;
}

type GraphifyRepoEntry = { corpus: string; repo_path: string; default_branch?: string };

function validateGraphifyRepos(raw: unknown): { valid: GraphifyRepoEntry[]; comments: string[] } {
  if (raw === undefined) return { valid: [], comments: [] };
  if (!Array.isArray(raw)) {
    return { valid: [], comments: ["# graphify_shipped_graph_age_seconds omitted: config.graphify_repos is not an array"] };
  }
  const comments: string[] = [];
  const seenCorpus = new Set<string>();
  const valid: GraphifyRepoEntry[] = [];
  raw.forEach((entry, i) => {
    if (!entry || typeof entry !== "object") {
      comments.push(`# graphify_shipped_graph_age_seconds omitted: graphify_repos[${i}] is not an object`);
      return;
    }
    const e = entry as Record<string, unknown>;
    const corpus = typeof e.corpus === "string" ? e.corpus.trim() : "";
    const repo_path = typeof e.repo_path === "string" ? e.repo_path.trim() : "";
    const default_branch = typeof e.default_branch === "string" && e.default_branch.trim() ? e.default_branch.trim() : undefined;
    if (!corpus || !repo_path) {
      comments.push(`# graphify_shipped_graph_age_seconds omitted: graphify_repos[${i}] needs non-empty string corpus + repo_path`);
      return;
    }
    if (/[\r\n]/.test(corpus)) {
      comments.push(`# graphify_shipped_graph_age_seconds omitted: graphify_repos[${i}] corpus contains a line break (newline or carriage return) that would inject a new Prometheus exposition line in a comment`);
      return;
    }
    if (seenCorpus.has(corpus)) {
      comments.push(`# graphify_shipped_graph_age_seconds omitted: graphify_repos[${i}] duplicate corpus="${corpus}" (first occurrence wins)`);
      return;
    }
    seenCorpus.add(corpus);
    valid.push({ corpus, repo_path, default_branch });
  });
  return { valid, comments };
}

const DEFAULT_SHIPPED_GRAPH_AGE_BUDGET_MS = 8000;

const BUDGET_EXCEEDED = Symbol("shipped-graph-age budget exceeded");

async function raceBudget<T>(promise: Promise<T>, budgetMs: number): Promise<T | typeof BUDGET_EXCEEDED> {
  if (budgetMs <= 0) return BUDGET_EXCEEDED;
  let timer: ReturnType<typeof setTimeout> | undefined;
  try {
    return await Promise.race([
      promise,
      new Promise<typeof BUDGET_EXCEEDED>((resolve) => {
        timer = setTimeout(() => resolve(BUDGET_EXCEEDED), budgetMs);
      }),
    ]);
  } finally {
    if (timer) clearTimeout(timer);
  }
}

async function shippedGraphAgeMetrics(
  config: ObservabilityConfig,
  opts: Required<Pick<RenderMetricsOptions, "nowMs" | "cache">> & { graphAgeRunner?: ShippedGraphAgeRunner; budgetMs?: number },
): Promise<{ lines: string[]; comments: string[] }> {
  const { valid: repos, comments: validationComments } = validateGraphifyRepos(config.graphify_repos);
  if (repos.length === 0) return { lines: [], comments: validationComments };

  const runner = opts.graphAgeRunner ?? readShippedGraphCommitTime;
  const cacheMap = opts.cache.shippedGraphAge ?? (opts.cache.shippedGraphAge = {});
  const budgetMs = opts.budgetMs ?? DEFAULT_SHIPPED_GRAPH_AGE_BUDGET_MS;
  const started = performance.now();

  const perRepo = await Promise.all(repos.map(async (entry) => {
    const { corpus, repo_path, default_branch } = entry;
    const ref = default_branch ?? DEFAULT_SHIPPED_GRAPH_REF;
    const cacheKey = `${repo_path}\0${ref}`;
    const cached = cacheMap[cacheKey];
    if (cached && opts.nowMs - cached.fetchedAtMs < CACHE_TTL_MS) {
      return { corpus, ref, ok: true as const, result: cached.value };
    }
    const remainingMs = Math.max(0, budgetMs - (performance.now() - started));
    try {
      const outcome = await raceBudget(runner(repo_path, ref), remainingMs);
      if (outcome === BUDGET_EXCEEDED) {
        return { corpus, ref, ok: false as const, message: `exceeded the ${budgetMs}ms shipped-graph query budget` };
      }
      cacheMap[cacheKey] = { key: cacheKey, fetchedAtMs: opts.nowMs, value: outcome };
      return { corpus, ref, ok: true as const, result: outcome };
    } catch (e) {
      delete cacheMap[cacheKey];
      const message = e instanceof Error && e.message ? e.message : "shipped-graph query failed";
      return { corpus, ref, ok: false as const, message };
    }
  }));

  const ageSamples: string[] = [];
  const tsSamples: string[] = [];
  const comments: string[] = [...validationComments];

  for (const entry of perRepo) {
    if (!entry.ok) {
      comments.push(shippedGraphAgeOmitComment(entry.corpus, entry.message));
      continue;
    }
    if (entry.result === null) {
      comments.push(shippedGraphAgeOmitComment(entry.corpus, `${SHIPPED_GRAPH_PATH} has no commit history on ${entry.ref} in this repo (never tracked, or wrong default_branch)`));
      continue;
    }
    const ageSeconds = Math.max(0, opts.nowMs / 1000 - entry.result.epochSeconds);
    ageSamples.push(sample("graphify_shipped_graph_age_seconds", { corpus: entry.corpus }, ageSeconds));
    tsSamples.push(sample("graphify_shipped_graph_commit_timestamp", { corpus: entry.corpus }, entry.result.epochSeconds));
  }

  const lines: string[] = [];
  addFamily(lines, "graphify_shipped_graph_age_seconds",
    "Seconds since the last commit touching the tracked graphify-out/graph.json — the SHIPPED graph's real age, from git commit time, NOT file mtime (a pulled checkout's mtime is checkout time, always reading FRESH regardless of content age).",
    "gauge", ageSamples);
  addFamily(lines, "graphify_shipped_graph_commit_timestamp",
    "Epoch seconds of the last commit touching the tracked graphify-out/graph.json.",
    "gauge", tsSamples);
  return { lines, comments };
}

function quotaMetrics(
  cfg: ObservabilityConfig,
  env: Record<string, string | undefined>,
  quotaLedgerPath: string,
  lanesPath: string,
  platform: NodeJS.Platform,
  nowMs: number,
): { lines: string[]; comments: string[] } {
  const targets = readLaneQuotaTargets(lanesPath);
  const comments: string[] = targets.without.map(
    (lane) => `# lane_quota_used_pct omitted: lane ${lane} has no machine-readable quota source`,
  );
  const home = env.HOME ?? homedir();
  const src = cfg.quota_sources ?? {};
  const readers: Record<BankId, () => BankResult> = {
    claude: () => readClaudeBank(src.claude_cache_path ?? defaultClaudeCachePath(env, platform), nowMs),
    codex: () => readCodexBank(src.codex_sessions_dir ?? join(home, ".codex", "sessions"), nowMs),
    glm: () => readGlmBank(src.glm_ledger_path ?? quotaLedgerPath, nowMs),
  };
  const banks = new Map<BankId, BankResult>();
  const samples: string[] = [];
  for (const { lane, bank } of targets.withBank) {
    let result = banks.get(bank);
    if (!result) {
      result = readers[bank]();
      banks.set(bank, result);
    }
    if (result.readings.length === 0) {
      comments.push(`# lane_quota_used_pct omitted: lane ${lane} (bank ${bank}): ${result.omitReason ?? "no live reading"}`);
      continue;
    }
    for (const reading of result.readings) {
      samples.push(sample("lane_quota_used_pct", { lane, bank, window: reading.window }, reading.usedPct));
    }
  }
  const lines: string[] = [];
  addFamily(lines, "lane_quota_used_pct", "Bank quota used percent per lanes.json lane and governing window, from live local sources.", "gauge", samples);
  return { lines, comments };
}

function defaultLanesPath(): string {
  return join(import.meta.dir, "..", "lanes", "lanes.json");
}

type EvalRunRow = {
  eval: string;
  status: string;
  confighash: string | null;
  tsMs: number;
  n: number | null;
  metrics: Record<string, number | null>;
  ci: Record<string, { lo: number; hi: number }>;
  observational: boolean;
};
type EvalSpec = { higher_is_better?: boolean; band?: number; band_rel?: number };
type EvalBound = { lo: number; hi: number };

function defaultEvalRunsLedgerPath(env: Record<string, string | undefined>): string {
  return registryLedgerPath("eval-runs", env);
}

function defaultEvalThresholdsPath(env: Record<string, string | undefined>): string {
  const override = env.HIMMEL_EVAL_COMPARE_THRESHOLDS;
  if (override && override.trim()) return override;
  return join(import.meta.dir, "..", "eval", "eval-compare.json");
}

function finiteNumber(x: unknown): x is number {
  return typeof x === "number" && Number.isFinite(x);
}

function parseEvalRunRow(raw: unknown): EvalRunRow | null {
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) return null;
  const r = raw as Record<string, unknown>;
  const tsMs = typeof r.ts === "string" ? Date.parse(r.ts) : NaN;
  if (r.kind !== "eval-run" || typeof r.eval !== "string" || !r.eval || typeof r.status !== "string" || !Number.isFinite(tsMs)) return null;
  if (!r.metrics || typeof r.metrics !== "object" || Array.isArray(r.metrics)) return null;
  const metrics: Record<string, number | null> = {};
  for (const [k, v] of Object.entries(r.metrics as Record<string, unknown>)) metrics[k] = finiteNumber(v) ? v : null;
  const ci: Record<string, EvalBound> = {};
  if (r.ci && typeof r.ci === "object" && !Array.isArray(r.ci)) {
    for (const [k, b] of Object.entries(r.ci as Record<string, unknown>)) {
      const bound = b as { lo?: unknown; hi?: unknown } | null;
      if (bound && finiteNumber(bound.lo) && finiteNumber(bound.hi)) ci[k] = { lo: bound.lo, hi: bound.hi };
    }
  }
  return {
    eval: r.eval,
    status: r.status,
    confighash: typeof r.confighash === "string" ? r.confighash : null,
    tsMs,
    n: typeof r.n === "number" && Number.isInteger(r.n) && r.n >= 0 ? r.n : null,
    metrics,
    ci,
    observational: !!r.meta && typeof r.meta === "object" && (r.meta as Record<string, unknown>).observational === true,
  };
}

function evalSpecFor(table: Record<string, EvalSpec>, metric: string): EvalSpec | null {
  if (Object.prototype.hasOwnProperty.call(table, metric)) return table[metric];
  for (const [pat, spec] of Object.entries(table)) {
    if (pat.startsWith("_")) continue;
    const re = new RegExp("^" + pat.split("*").map((part) => part.replace(/[.+?^${}()|[\]\\]/g, "\\$&")).join(".*") + "$");
    if (re.test(metric)) return spec;
  }
  return null;
}

function evalRegressed(spec: EvalSpec | null, base: number | null, cand: number | null, bci?: EvalBound, cci?: EvalBound): boolean | null | string {
  const EPS = 1e-9;
  if (base === null || cand === null || !spec || typeof spec.higher_is_better !== "boolean") return null;
  const hi = spec.higher_is_better;
  if (bci && cci) return hi ? cci.hi < bci.lo - EPS : cci.lo > bci.hi + EPS;
  if (bci) return hi ? cand < bci.lo - EPS : cand > bci.hi + EPS;
  if (cci) return hi ? base > cci.hi + EPS : base < cci.lo - EPS;
  const band = spec.band !== undefined;
  const key = band ? "band" : "band_rel";
  const raw: unknown = band ? spec.band : spec.band_rel === undefined ? 0 : spec.band_rel;
  if (!finiteNumber(raw) || raw < 0) return `${key} ${JSON.stringify(raw)} is not a finite non-negative number`;
  const width = band ? raw : Math.abs(base) * raw;
  return (hi ? base - cand : cand - base) > width + EPS;
}

function canonical(path: string): string {
  let at = path;
  for (let hop = 0; hop < 40; hop++) {
    try { return realpathSync(at); } catch { try { at = resolve(dirname(at), readlinkSync(at)); } catch { break; } }
  }
  return at;
}

function hasArchives(path: string): boolean {
  const real = canonical(path);
  if (existsSync(real + ".journal.json")) return true;
  const manifest = real + ".manifest.json";
  if (existsSync(manifest) && (existsSync(real) || JSON.parse(readFileSync(manifest, "utf8")).generation > 0)) return true;
  const prefix = basename(real) + ".";
  try {
    return readdirSync(dirname(real)).some((n) => n.startsWith(prefix) && n.endsWith(".jsonl.zst"));
  } catch (e) {
    if ((e as NodeJS.ErrnoException).code === "ENOENT") return false;
    throw e;
  }
}

async function archivedEvalRuns(path: string, env: Record<string, string | undefined>): Promise<string> {
  const registry = env.HIMMEL_LEDGER_REGISTRY || join(import.meta.dir, "ledgers.json");
  const args = [join(import.meta.dir, "compact-ledgers.mjs"), "--registry", registry, "--id", "eval-runs", "--read"];
  for (let attempt = 0; ; attempt++) {
    try {
      const out = await promisify(execFile)("node", args, {
        env: { ...env, HIMMEL_EVAL_RUNS_LEDGER: resolve(path) } as NodeJS.ProcessEnv,
        encoding: "utf8", maxBuffer: 512 * 1024 * 1024, timeout: 60_000,
      });
      return out.stdout;
    } catch (e) {
      const stderr = String((e as { stderr?: string }).stderr || (e as Error).message);
      if (attempt >= 20 || !stderr.includes("ledger lock busy")) throw new Error(`archived eval-runs unreadable: ${stderr}`);
      await Bun.sleep(250);
    }
  }
}

async function evalRunsMetrics(path: string, thresholdsPath: string, nowMs: number, env: Record<string, string | undefined>): Promise<{ lines: string[]; comments: string[] }> {
  let text: string;
  try {
    let hot: string | null = null;
    if (!hasArchives(path)) {
      if (!existsSync(path)) return { lines: [], comments: [] };
      hot = readFileSync(path, "utf8");
    }
    text = hot !== null && !hasArchives(path) ? hot : await archivedEvalRuns(path, env);
  } catch (e) {
    const message = e instanceof Error && e.message ? e.message : "eval ledger read failed";
    const failed: string[] = [];
    addFamily(failed, "himmel_eval_ledger_read_error", "1 when the eval-runs ledger or one of its archive generations could not be read; every himmel_eval_* metric is then absent, not zero.", "gauge", [
      sample("himmel_eval_ledger_read_error", {}, 1),
    ]);
    return { lines: failed, comments: [`# himmel_eval_* omitted: ${message.replace(/\s+/g, " ").trim()}`] };
  }
  const byEval = new Map<string, EvalRunRow[]>();
  let skipped = 0;
  for (const line of text.split("\n")) {
    const trimmed = line.trim();
    if (!trimmed) continue;
    let row: EvalRunRow | null = null;
    try {
      row = parseEvalRunRow(JSON.parse(trimmed) as unknown);
    } catch {
      row = null;
    }
    if (!row) {
      skipped += 1;
      continue;
    }
    const list = byEval.get(row.eval) ?? [];
    list.push(row);
    byEval.set(row.eval, list);
  }

  let thresholds: Record<string, Record<string, EvalSpec>> = {};
  let thresholdsOk = true;
  try {
    const parsed: unknown = JSON.parse(readFileSync(thresholdsPath, "utf8"));
    if (parsed === null || typeof parsed !== "object" || Array.isArray(parsed)) throw new Error("not an object");
    thresholds = parsed as Record<string, Record<string, EvalSpec>>;
  } catch {
    thresholdsOk = false;
  }

  const value: string[] = [];
  const lower: string[] = [];
  const upper: string[] = [];
  const delta: string[] = [];
  const regress: string[] = [];
  const samples: string[] = [];
  const age: string[] = [];
  const lastOk: string[] = [];
  const bandSkips: string[] = [];
  for (const [evalId, rows] of [...byEval.entries()].sort(([a], [b]) => a.localeCompare(b))) {
    const evalLabel = sanitizeLabelValue(evalId);
    const newest = rows[rows.length - 1];
    age.push(sample("himmel_eval_last_run_age_seconds", { eval: evalLabel }, Math.max(0, Math.floor((nowMs - newest.tsMs) / 1000))));
    lastOk.push(sample("himmel_eval_last_run_ok", { eval: evalLabel }, newest.status === "ok" ? 1 : 0));
    const oks = rows.filter((r) => r.status === "ok");
    if (oks.length === 0) continue;
    const cand = oks[oks.length - 1];
    const base = oks.slice(0, -1).reverse().find((r) => r.confighash === cand.confighash) ?? null;
    if (cand.n !== null) samples.push(sample("himmel_eval_run_samples", { eval: evalLabel }, cand.n));
    const table = thresholds[evalId] ?? {};
    for (const [m, v] of Object.entries(cand.metrics).sort(([a], [b]) => a.localeCompare(b))) {
      if (v === null) continue;
      const labels = { eval: evalLabel, metric: sanitizeLabelValue(m) };
      value.push(sample("himmel_eval_metric_value", labels, v));
      const bound = cand.ci[m];
      if (bound) {
        lower.push(sample("himmel_eval_metric_ci_lower", labels, bound.lo));
        upper.push(sample("himmel_eval_metric_ci_upper", labels, bound.hi));
      }
      if (cand.observational || base?.observational) continue;
      const bv = base ? base.metrics[m] ?? null : null;
      if (bv === null) continue;
      delta.push(sample("himmel_eval_metric_baseline_delta", labels, v - bv));
      if (!thresholdsOk) continue;
      const bad = evalRegressed(evalSpecFor(table, m), bv, v, base?.ci[m], bound);
      if (typeof bad === "string") bandSkips.push(`# himmel_eval_metric_regression skipped: eval=${evalLabel} metric=${sanitizeLabelValue(m)} ${bad}`);
      else if (bad !== null) regress.push(sample("himmel_eval_metric_regression", labels, bad ? 1 : 0));
    }
  }

  const lines: string[] = [];
  addFamily(lines, "himmel_eval_metric_value", "Latest ok eval run value per eval and metric, from the eval-runs ledger.", "gauge", value);
  addFamily(lines, "himmel_eval_metric_ci_lower", "Lower confidence bound of the latest ok eval run's metric; absent when the run recorded no interval.", "gauge", lower);
  addFamily(lines, "himmel_eval_metric_ci_upper", "Upper confidence bound of the latest ok eval run's metric; absent when the run recorded no interval.", "gauge", upper);
  addFamily(lines, "himmel_eval_run_samples", "Cases scored (n) in the latest ok eval run.", "gauge", samples);
  addFamily(lines, "himmel_eval_metric_baseline_delta", "Latest ok run value minus the newest earlier ok run with the same confighash; absent with no such baseline.", "gauge", delta);
  addFamily(lines, "himmel_eval_metric_regression", "1 when the metric is worse than its baseline beyond the noise band (CI bounds, else scripts/eval/eval-compare.json), 0 when within it; absent when the metric is not gated.", "gauge", regress);
  addFamily(lines, "himmel_eval_last_run_age_seconds", "Seconds since the newest eval-runs row of any status, per eval.", "gauge", age);
  addFamily(lines, "himmel_eval_last_run_ok", "1 when the newest eval-runs row of the eval has status ok, else 0.", "gauge", lastOk);
  const comments: string[] = [];
  if (skipped > 0) comments.push(`# himmel_eval_* partial: ${skipped} unparseable eval-runs row(s) skipped`);
  if (!thresholdsOk) comments.push("# himmel_eval_metric_regression omitted: eval-compare.json unreadable");
  comments.push(...bandSkips);
  return { lines, comments };
}

export function createExporterCache(): ExporterCache {
  return {};
}

export async function renderMetrics(options: RenderMetricsOptions = {}): Promise<string> {
  const started = performance.now();
  const env = options.env ?? process.env;
  const nowMs = options.nowMs ?? Date.now();
  const cache = options.cache ?? createExporterCache();
  const cfg = readConfig(options.configPath ?? configPath(env));
  const flowPath = options.flowLedgerPath ?? registryLedgerPath("flow-runs", env);
  const quotaPath = options.quotaLedgerPath ?? registryLedgerPath("quota-gauge", env);
  const evalRunsPath = options.evalRunsLedgerPath ?? defaultEvalRunsLedgerPath(env);
  const lanesPath = options.lanesPath ?? defaultLanesPath();

  const lines: string[] = [];
  const flow = buildFlowMetrics(flowPath, cfg, nowMs, options.pidLivenessRunner, options.localHost);
  lines.push(...flow.lines);

  const sessionPath = options.sessionLedgerPath ?? registryLedgerPath("session-runs", env);
  const sessions = buildSessionMetrics(sessionPath, cfg, nowMs);
  lines.push(...sessions.lines);

  const fetchHealth = fetchHealthMetrics(options.fetchHealthStatePath ?? defaultFetchHealthStatePath(env));
  lines.push(...fetchHealth.comments);
  lines.push(...fetchHealth.lines);

  const toolCensus = toolCensusMetrics(options.toolCensusPath ?? defaultToolCensusPath(env), nowMs);
  lines.push(...toolCensus.comments);
  lines.push(...toolCensus.lines);

  const hookChainPaths = options.hookChainSkipLogPath
    ? { paths: [options.hookChainSkipLogPath], worktreesDirUnreadable: false }
    : defaultHookChainSkipLogPaths(env);
  const hookChain = hookChainMetrics(hookChainPaths.paths, nowMs);
  lines.push(...hookChain.comments);
  lines.push(...hookChain.lines);
  lines.push(...hookChainSkipLogUnreadableMetrics(hookChain.unreadableCount, hookChainPaths.worktreesDirUnreadable));

  const quietRun = quietRunOrphanMetrics(options.platform ?? process.platform, options.procRoot);
  lines.push(...quietRun.comments);
  lines.push(...quietRun.lines);

  lines.push(...lunaMetrics(cfg, nowMs, cache));
  const lunaGit = await lunaGitMetrics(cfg, { nowMs, cache, gitRunner: options.gitRunner });
  lines.push(...lunaGit.comments);
  lines.push(...lunaGit.lines);

  const shippedGraph = await shippedGraphAgeMetrics(cfg, { nowMs, cache, graphAgeRunner: options.graphAgeRunner, budgetMs: options.graphAgeBudgetMs });
  lines.push(...shippedGraph.comments);
  lines.push(...shippedGraph.lines);

  const quota = quotaMetrics(cfg, env, quotaPath, lanesPath, options.platform ?? process.platform, nowMs);
  lines.push(...quota.comments);
  lines.push(...quota.lines);

  const evalRuns = await evalRunsMetrics(evalRunsPath, options.evalThresholdsPath ?? defaultEvalThresholdsPath(env), nowMs, env);
  lines.push(...evalRuns.comments);
  lines.push(...evalRuns.lines);

  const durationS = (performance.now() - started) / 1000;
  addFamily(lines, "flow_exporter_scrape_duration_seconds", "Wall-clock duration of this exporter scrape.", "gauge", [
    sample("flow_exporter_scrape_duration_seconds", {}, durationS),
  ]);
  addFamily(lines, "flow_exporter_ledger_rows", "Parsed flow-run ledger rows inside the 14d window.", "gauge", [
    sample("flow_exporter_ledger_rows", {}, flow.ledgerRows),
  ]);
  addFamily(lines, "session_runs_ledger_rows", "Parsed session-run ledger rows inside the 14d window; exporter self-health parity with flow_exporter_ledger_rows.", "gauge", [
    sample("session_runs_ledger_rows", {}, sessions.ledgerRows),
  ]);

  return lines.join("\n") + "\n";
}

export function startFlowExporter(options: RenderMetricsOptions = {}): { stop: () => void; port: number } {
  const env = options.env ?? process.env;
  const portRaw = env.HIMMEL_FLOW_EXPORTER_PORT;
  const port = portRaw && /^\d+$/.test(portRaw) ? Number(portRaw) : DEFAULT_PORT;
  const cache = options.cache ?? createExporterCache();
  const server = Bun.serve({
    hostname: "127.0.0.1",
    port,
    async fetch(req) {
      const url = new URL(req.url);
      if (req.method !== "GET" || (url.pathname !== "/metrics" && url.pathname !== "/sessions.json")) {
        return new Response("not found\n", { status: 404 });
      }
      try {
        if (url.pathname === "/sessions.json") {
          return new Response(renderSessionsJson({ ...options, env }) + "\n", {
            headers: { "content-type": "application/json; charset=utf-8" },
          });
        }
        const body = await renderMetrics({ ...options, env, cache });
        return new Response(body, {
          headers: { "content-type": "text/plain; version=0.0.4; charset=utf-8" },
        });
      } catch {
        return new Response("metrics render failed\n", { status: 500 });
      }
    },
  });
  return { stop: () => server.stop(true), port: server.port };
}

if (import.meta.main) {
  const server = startFlowExporter();
  console.log(`flow-exporter listening on 127.0.0.1:${server.port}`);
}
