// scripts/observability/session-run-hook.ts
// Writer side: the thin hook entrypoint that turns a Claude Code
// hook payload into one `session-runs.jsonl` row.
//
//   bun scripts/observability/session-run-hook.ts session-start   < SessionStart payload
//   bun scripts/observability/session-run-hook.ts session-end     < SessionEnd payload
//   bun scripts/observability/session-run-hook.ts subagent-start  < PreToolUse  (matcher "Agent")
//   bun scripts/observability/session-run-hook.ts subagent-end    < PostToolUse (matcher "Agent")
//   bun scripts/observability/session-run-hook.ts session-close --evidence <token>
//     NOT a hook payload verb. Called directly from a close-protocol
//     call site (e.g. scripts/handover/queue-lock.sh's release path) WHILE THE
//     SESSION IS STILL ALIVE, so it takes no stdin — the session id comes from
//     $CLAUDE_CODE_SESSION_ID and the evidence token from argv.
//
// FAIL-OPEN, ALWAYS. Every path exits 0 with empty stdout. This rides on
// existing hook chokepoints (piggyback, don't poll) and must never block, slow
// or fail the tool call it observes — a telemetry gap is always cheaper than a
// bricked session. It emits no permissionDecision and no additionalContext.
//
// It is also a PURE WRITER: it appends one line and exits. It controls no
// process and takes no decision. Its ONE read is the session transcript, at
// SessionEnd only, to derive the v2 fields the hook payload does not carry
// (model, effort, token usage, tool-call counts) — read-only, bounded, and
// discarded. The reader half lives in flow-exporter.ts and stays equally
// passive.
import { existsSync, readFileSync, statSync } from "node:fs";
import { hostname } from "node:os";
import {
  appendSessionRun,
  classifyAgentOutcome,
  logSessionRunError,
  normalizeCloseEvidence,
  normalizeEndReason,
  SESSION_RUN_SCHEMA_VERSION,
  subagentIdFor,
  truncateDescription,
  type SessionCloseRow,
  type SessionRunRow,
} from "./session-run-ledger";

export type HookEvent = "session-start" | "session-end" | "subagent-start" | "subagent-end" | "session-close";

export const HOOK_EVENTS: readonly HookEvent[] = [
  "session-start",
  "session-end",
  "subagent-start",
  "subagent-end",
  "session-close",
] as const;

function str(value: unknown): string | null {
  if (typeof value !== "string") return null;
  const trimmed = value.trim();
  return trimmed ? trimmed : null;
}

function num(value: unknown): number {
  return typeof value === "number" && Number.isFinite(value) ? value : 0;
}

export const TRANSCRIPT_MAX_BYTES = 200 * 1024 * 1024;

export type TranscriptStats = {
  model: string | null;
  effort: string | null;
  duration_s: number | null;
  tool_calls: number;
  tool_call_errors: number;
  input_tokens: number;
  output_tokens: number;
  cache_read_tokens: number;
  context_tokens: number | null;
};

export function readTranscriptStats(path: string | null): TranscriptStats | null {
  if (!path || !existsSync(path)) return null;
  if (statSync(path).size > TRANSCRIPT_MAX_BYTES) return null;
  const text = readFileSync(path, "utf8");

  let model: string | null = null;
  let effort: string | null = null;
  let firstTs: string | null = null;
  let lastTs: string | null = null;
  let toolCalls = 0;
  let toolCallErrors = 0;
  let inputTokens = 0;
  let outputTokens = 0;
  let cacheReadTokens = 0;
  let contextTokens: number | null = null;

  for (const line of text.split("\n")) {
    if (!line.includes('"type":"assistant"') && !line.includes('"tool_result"')) continue;
    let rec: Record<string, any>;
    try {
      rec = JSON.parse(line) as Record<string, any>;
    } catch {
      continue;
    }
    if (typeof rec?.timestamp === "string") {
      if (!firstTs) firstTs = rec.timestamp;
      lastTs = rec.timestamp;
    }
    const content = rec?.message?.content;
    if (Array.isArray(content)) {
      for (const block of content) {
        if (block?.type === "tool_use") toolCalls += 1;
        else if (block?.type === "tool_result" && block?.is_error === true) toolCallErrors += 1;
      }
    }
    if (rec?.type !== "assistant") continue;
    if (typeof rec.message?.model === "string") model = rec.message.model;
    if (typeof rec.effort === "string") effort = rec.effort;
    const usage = rec.message?.usage;
    if (usage && typeof usage === "object") {
      inputTokens += num(usage.input_tokens);
      outputTokens += num(usage.output_tokens);
      cacheReadTokens += num(usage.cache_read_input_tokens);
      contextTokens = num(usage.input_tokens) + num(usage.cache_read_input_tokens)
        + num(usage.cache_creation_input_tokens);
    }
  }

  const spanMs = firstTs && lastTs ? Date.parse(lastTs) - Date.parse(firstTs) : NaN;
  return {
    model,
    effort,
    duration_s: Number.isFinite(spanMs) ? Math.max(0, Math.round(spanMs / 1000)) : null,
    tool_calls: toolCalls,
    tool_call_errors: toolCallErrors,
    input_tokens: inputTokens,
    output_tokens: outputTokens,
    cache_read_tokens: cacheReadTokens,
    context_tokens: contextTokens,
  };
}

function toolInputOf(payload: Record<string, unknown>): Record<string, unknown> {
  const raw = payload.tool_input;
  return raw && typeof raw === "object" && !Array.isArray(raw) ? raw as Record<string, unknown> : {};
}

export function recordFromPayload(
  event: HookEvent,
  payload: Record<string, unknown>,
  nowIso: string,
  host: string | null,
  stats: TranscriptStats | null = null,
): SessionRunRow | null {
  const sessionId = str(payload.session_id);
  if (!sessionId) return null;

  if (event === "session-start") {
    const pid = typeof payload.pid === "number" && Number.isFinite(payload.pid) ? payload.pid : null;
    return {
      v: SESSION_RUN_SCHEMA_VERSION,
      kind: "session",
      ev: "start",
      session_id: sessionId,
      cwd: str(payload.cwd),
      transcript_path: str(payload.transcript_path),
      host,
      started_at: nowIso,
      pid,
      source: str(payload.source),
      permission_mode: str(payload.permission_mode),
    };
  }

  if (event === "session-end") {
    return {
      v: SESSION_RUN_SCHEMA_VERSION,
      kind: "session",
      ev: "end",
      session_id: sessionId,
      ended_at: nowIso,
      reason: normalizeEndReason(payload.reason),
      permission_mode: str(payload.permission_mode),
      model: str(payload.model) ?? stats?.model ?? null,
      effort: str(payload.effort) ?? stats?.effort ?? null,
      duration_s: stats?.duration_s ?? null,
      tool_calls: stats?.tool_calls ?? null,
      tool_call_errors: stats?.tool_call_errors ?? null,
      input_tokens: stats?.input_tokens ?? null,
      output_tokens: stats?.output_tokens ?? null,
      cache_read_tokens: stats?.cache_read_tokens ?? null,
      context_tokens: stats?.context_tokens ?? null,
    };
  }

  const toolInput = toolInputOf(payload);
  const subagentId = subagentIdFor(sessionId, toolInput, payload.tool_use_id);

  if (event === "subagent-start") {
    return {
      v: SESSION_RUN_SCHEMA_VERSION,
      kind: "subagent",
      ev: "start",
      subagent_id: subagentId,
      parent_session_id: sessionId,
      subagent_type: str(toolInput.subagent_type),
      description: truncateDescription(toolInput.description),
      started_at: nowIso,
    };
  }

  return {
    v: SESSION_RUN_SCHEMA_VERSION,
    kind: "subagent",
    ev: "end",
    subagent_id: subagentId,
    parent_session_id: sessionId,
    ended_at: nowIso,
    outcome: classifyAgentOutcome(payload.tool_response),
  };
}

export function recordSessionClose(
  env: Record<string, string | undefined>,
  argv: readonly string[],
  nowIso: string,
): SessionCloseRow | null {
  const sessionId = str(env.CLAUDE_CODE_SESSION_ID);
  if (!sessionId) return null;
  const flagIndex = argv.indexOf("--evidence");
  const rawEvidence = flagIndex !== -1 ? argv[flagIndex + 1] : undefined;
  return {
    v: SESSION_RUN_SCHEMA_VERSION,
    kind: "session",
    ev: "close",
    session_id: sessionId,
    closed_at: nowIso,
    evidence: normalizeCloseEvidence(rawEvidence),
  };
}

export function isHookEvent(value: string | undefined): value is HookEvent {
  return typeof value === "string" && (HOOK_EVENTS as readonly string[]).includes(value);
}

export function utcIso(nowMs: number = Date.now()): string {
  return new Date(nowMs).toISOString().replace(/\.\d{3}Z$/, "Z");
}

function main(): void {
  const event = process.argv[2];
  if (!isHookEvent(event)) return;

  if (event === "session-close") {
    const row = recordSessionClose(process.env, process.argv, utcIso());
    if (!row) return;
    try {
      appendSessionRun(row);
    } catch (err) {
      logSessionRunError(event, err);
    }
    return;
  }

  let payload: Record<string, unknown>;
  try {
    const parsed = JSON.parse(readFileSync(0, "utf8")) as unknown;
    if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) return;
    payload = parsed as Record<string, unknown>;
  } catch (err) {
    logSessionRunError(event, err);
    return;
  }
  let host: string | null = null;
  try {
    host = str(hostname());
  } catch {
    host = null;
  }
  let stats: TranscriptStats | null = null;
  if (event === "session-end") {
    try {
      stats = readTranscriptStats(str(payload.transcript_path));
    } catch (err) {
      logSessionRunError(event, err);
    }
  }
  const row = recordFromPayload(event, payload, utcIso(), host, stats);
  if (!row) return;
  appendSessionRun(row);
}

if (import.meta.main) {
  try {
    main();
  } catch (err) {
    logSessionRunError(process.argv[2] ?? "?", err);
  }
  process.exit(0);
}
