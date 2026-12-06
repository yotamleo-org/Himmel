// scripts/observability/session-run-ledger.ts
// Session/subagent lifecycle ledger — the substrate the war-room
// folds for "what is running right now, as a session".
//
// SIBLING, NOT REPLACEMENT. `flow-runs.jsonl` tracks the five
// pipeline-cadence workers; `spawn-glm.ts`/`spawn-claudex.ts` already keep a
// per-session `meta.json` for DISPATCHED lane workers. Neither covers the
// operator's own interactive/foreground Claude Code sessions and the Task-tool
// subagents fanned out inside them — that population is what this ledger is
// for, and the two others are deliberately left alone.
//
// Shape discipline is copied from `scripts/telegram/flow-run-ledger.ts`: a
// small FIXED field list in a FIXED order, hand-serialized, so two writers
// (and a future bash twin) produce byte-identical rows and a consumer can
// diff/dedupe them textually. Rotation at 10MB, `mkdir -p` on demand, single
// O_APPEND write, never blocking the hook it rides on.
//
// THE RECORD THAT NEVER GETS WRITTEN IS THE IMPORTANT ONE. SessionEnd is a
// graceful-exit hook: a crash, an OOM, a SIGKILL, or a wedged session the
// operator eventually closes the window on emits `session_start` and NO
// `session_end`, ever. Liveness is therefore NOT decided here — it is decided
// by the reader (flow-exporter.ts), from transcript mtime. See that file's
// `foldSessionLedger`.
import { appendFileSync, existsSync, mkdirSync, renameSync, rmSync, statSync } from "node:fs";
import { createHash } from "node:crypto";
import { dirname, join } from "node:path";
import { homedir } from "node:os";

export const SESSION_RUN_ROTATE_BYTES = 10 * 1024 * 1024;

export const SESSION_RUN_SCHEMA_VERSION = 2;
export type SessionRunSchemaVersion = 1 | 2;

export const SESSION_RUN_ERROR_LOG_MAX_BYTES = 256 * 1024;

export const SESSION_END_REASONS = ["clear", "logout", "prompt_input_exit", "other"] as const;
export type SessionEndReason = typeof SESSION_END_REASONS[number];

export const SESSION_CLOSE_EVIDENCE = ["queue_lock_release", "close_sentinel", "other"] as const;
export type SessionCloseEvidence = typeof SESSION_CLOSE_EVIDENCE[number];

export const SUBAGENT_OUTCOMES = ["success", "error", "unknown"] as const;
export type SubagentOutcome = typeof SUBAGENT_OUTCOMES[number];

export const DESCRIPTION_MAX_CHARS = 200;

export const SESSION_START_FIELDS = [
  "v", "kind", "ev", "session_id", "cwd", "transcript_path", "host", "started_at", "pid",
  "source", "permission_mode",
] as const;

export const SESSION_END_FIELDS = [
  "v", "kind", "ev", "session_id", "ended_at", "reason", "permission_mode",
  "model", "effort", "duration_s", "tool_calls", "tool_call_errors",
  "input_tokens", "output_tokens", "cache_read_tokens", "context_tokens",
] as const;

export const SESSION_CLOSE_FIELDS = [
  "v", "kind", "ev", "session_id", "closed_at", "evidence",
] as const;

export const SUBAGENT_START_FIELDS = [
  "v", "kind", "ev", "subagent_id", "parent_session_id", "subagent_type", "description", "started_at",
] as const;

export const SUBAGENT_END_FIELDS = [
  "v", "kind", "ev", "subagent_id", "parent_session_id", "ended_at", "outcome",
] as const;

export type SessionStartRow = {
  v: SessionRunSchemaVersion;
  kind: "session";
  ev: "start";
  session_id: string;
  cwd: string | null;
  transcript_path: string | null;
  host: string | null;
  started_at: string;
  pid: number | null;
  source?: string | null;
  permission_mode?: string | null;
};

export type SessionEndRow = {
  v: SessionRunSchemaVersion;
  kind: "session";
  ev: "end";
  session_id: string;
  ended_at: string;
  reason: SessionEndReason;
  permission_mode?: string | null;
  model?: string | null;
  effort?: string | null;
  duration_s?: number | null;
  tool_calls?: number | null;
  tool_call_errors?: number | null;
  input_tokens?: number | null;
  output_tokens?: number | null;
  cache_read_tokens?: number | null;
  context_tokens?: number | null;
};

export type SessionCloseRow = {
  v: SessionRunSchemaVersion;
  kind: "session";
  ev: "close";
  session_id: string;
  closed_at: string;
  evidence: SessionCloseEvidence;
};

export type SubagentStartRow = {
  v: SessionRunSchemaVersion;
  kind: "subagent";
  ev: "start";
  subagent_id: string;
  parent_session_id: string;
  subagent_type: string | null;
  description: string | null;
  started_at: string;
};

export type SubagentEndRow = {
  v: SessionRunSchemaVersion;
  kind: "subagent";
  ev: "end";
  subagent_id: string;
  parent_session_id: string;
  ended_at: string;
  outcome: SubagentOutcome;
};

export type SessionRunRow = SessionStartRow | SessionEndRow | SessionCloseRow | SubagentStartRow | SubagentEndRow;

export function ledgerPath(env: Record<string, string | undefined> = process.env): string {
  const override = env.HIMMEL_SESSION_RUNS_LEDGER;
  if (override && override.trim()) return override;
  const home = env.HOME ?? homedir();
  return join(home, ".himmel", "session-runs.jsonl");
}

function jsonStr(s: string): string {
  return '"' + s
    .replace(/\\/g, "\\\\")
    .replace(/"/g, '\\"')
    .replace(/\n/g, "\\n")
    .replace(/\r/g, "\\r")
    .replace(/\t/g, "\\t") + '"';
}

function jsonVal(v: number | string | null | undefined): string {
  if (v === null || v === undefined) return "null";
  if (typeof v === "number") return String(v);
  return jsonStr(v);
}

function serializeFields(fields: readonly string[], vals: string[]): string {
  return "{" + fields.map((k, i) => `"${k}":${vals[i]}`).join(",") + "}";
}

export function serializeSessionRun(row: SessionRunRow): string {
  if (row.kind === "session" && row.ev === "start") {
    return serializeFields(SESSION_START_FIELDS, [
      jsonVal(row.v),
      jsonStr(row.kind),
      jsonStr(row.ev),
      jsonStr(row.session_id),
      jsonVal(row.cwd),
      jsonVal(row.transcript_path),
      jsonVal(row.host),
      jsonStr(row.started_at),
      jsonVal(row.pid),
      jsonVal(row.source),
      jsonVal(row.permission_mode),
    ]);
  }
  if (row.kind === "session" && row.ev === "end") {
    return serializeFields(SESSION_END_FIELDS, [
      jsonVal(row.v),
      jsonStr(row.kind),
      jsonStr(row.ev),
      jsonStr(row.session_id),
      jsonStr(row.ended_at),
      jsonStr(row.reason),
      jsonVal(row.permission_mode),
      jsonVal(row.model),
      jsonVal(row.effort),
      jsonVal(row.duration_s),
      jsonVal(row.tool_calls),
      jsonVal(row.tool_call_errors),
      jsonVal(row.input_tokens),
      jsonVal(row.output_tokens),
      jsonVal(row.cache_read_tokens),
      jsonVal(row.context_tokens),
    ]);
  }
  if (row.kind === "session") {
    return serializeFields(SESSION_CLOSE_FIELDS, [
      jsonVal(row.v),
      jsonStr(row.kind),
      jsonStr(row.ev),
      jsonStr(row.session_id),
      jsonStr(row.closed_at),
      jsonStr(row.evidence),
    ]);
  }
  if (row.ev === "start") {
    return serializeFields(SUBAGENT_START_FIELDS, [
      jsonVal(row.v),
      jsonStr(row.kind),
      jsonStr(row.ev),
      jsonStr(row.subagent_id),
      jsonStr(row.parent_session_id),
      jsonVal(row.subagent_type),
      jsonVal(row.description),
      jsonStr(row.started_at),
    ]);
  }
  return serializeFields(SUBAGENT_END_FIELDS, [
    jsonVal(row.v),
    jsonStr(row.kind),
    jsonStr(row.ev),
    jsonStr(row.subagent_id),
    jsonStr(row.parent_session_id),
    jsonStr(row.ended_at),
    jsonStr(row.outcome),
  ]);
}

export function normalizeEndReason(raw: unknown): SessionEndReason {
  if (typeof raw !== "string") return "other";
  const trimmed = raw.trim();
  return (SESSION_END_REASONS as readonly string[]).includes(trimmed) ? trimmed as SessionEndReason : "other";
}

export function normalizeCloseEvidence(raw: unknown): SessionCloseEvidence {
  if (typeof raw !== "string") return "other";
  const trimmed = raw.trim();
  return (SESSION_CLOSE_EVIDENCE as readonly string[]).includes(trimmed) ? trimmed as SessionCloseEvidence : "other";
}

export function classifyAgentOutcome(toolResponse: unknown): SubagentOutcome {
  if (toolResponse === undefined || toolResponse === null) return "unknown";
  if (typeof toolResponse === "string") return toolResponse.trim() ? "success" : "unknown";
  if (typeof toolResponse === "object") {
    const r = toolResponse as Record<string, unknown>;
    if (r.is_error === true || r.isError === true) return "error";
    if (typeof r.error === "string" && r.error.trim()) return "error";
    return "success";
  }
  return "unknown";
}

export function subagentIdFor(sessionId: string, toolInput: unknown, toolUseId?: unknown): string {
  if (typeof toolUseId === "string" && toolUseId.trim()) return toolUseId.trim();
  let inputText: string;
  try {
    inputText = JSON.stringify(toolInput ?? null) ?? "null";
  } catch {
    inputText = "null";
  }
  return createHash("sha256").update(`${sessionId}\x00${inputText}`).digest("hex").slice(0, 12);
}

export function truncateDescription(raw: unknown): string | null {
  if (typeof raw !== "string") return null;
  const trimmed = raw.trim();
  if (!trimmed) return null;
  return trimmed.length > DESCRIPTION_MAX_CHARS ? trimmed.slice(0, DESCRIPTION_MAX_CHARS) : trimmed;
}

export function sessionRunErrorLogPath(env: Record<string, string | undefined> = process.env): string {
  const override = env.HIMMEL_SESSION_RUNS_ERROR_LOG;
  if (override && override.trim()) return override;
  return ledgerPath(env).replace(/\.jsonl$/, "") + ".errors.log";
}

export function logSessionRunError(event: string, err: unknown, path?: string): void {
  try {
    const p = path ?? sessionRunErrorLogPath();
    if (existsSync(p) && statSync(p).size >= SESSION_RUN_ERROR_LOG_MAX_BYTES) return;
    const dir = dirname(p);
    if (!existsSync(dir)) mkdirSync(dir, { recursive: true });
    const msg = err instanceof Error ? `${err.name}: ${err.message}` : String(err);
    appendFileSync(p, `${new Date().toISOString()} ${event} ${msg.replace(/[\r\n\t]+/g, " ").slice(0, 500)}\n`, "utf8");
  } catch {
  }
}

export function appendSessionRun(row: SessionRunRow, path?: string): void {
  const p = path ?? ledgerPath();
  const dir = dirname(p);
  if (!existsSync(dir)) mkdirSync(dir, { recursive: true });
  if (existsSync(p) && statSync(p).size >= SESSION_RUN_ROTATE_BYTES) {
    try {
      rmSync(p + ".1", { force: true });
      renameSync(p, p + ".1");
    } catch {
    }
  }
  appendFileSync(p, serializeSessionRun(row) + "\n", "utf8");
}
