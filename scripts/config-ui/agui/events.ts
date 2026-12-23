// events.ts — the AG-UI events the journal mapper emits.
//
// Plain object types, pinned by hand to the @ag-ui/core 1.0.2 schemas
// (dist/schemas.mjs, PROTOCOL_VERSION "1.0"): the type names, the required
// fields, and `timestamp` as an integer of epoch milliseconds. Only the
// subset the mapper produces is declared. No runtime import of @ag-ui/core:
// the mapper stays dependency-free, and tests/agui-schema.ts checks every
// emitted event against these same required fields.

export const AGUI_PROTOCOL_VERSION = "1.0";

type Base = { timestamp?: number; metadata?: Record<string, unknown> };

export type AgentRole = "console" | "worker" | "judge" | "critic" | "subagent" | "agent";
export type AgentInfo = {
  id: string; name: string; role: AgentRole;
  model?: string; kind?: string;
  parentToolCallId?: string;
};
export type Failure = "denied" | "suite" | "blocked" | "error";
export type ToolOutcome = "ok" | "ok_blocked" | "error" | "denied" | "no_verdict" | "interrupted" | "unknown";
export const TOOL_OUTCOMES: readonly ToolOutcome[] = ["ok", "ok_blocked", "error", "denied", "no_verdict", "interrupted", "unknown"];

export type RunStartedEvent = Base & { type: "RUN_STARTED"; threadId: string; runId: string };
export type RunFinishedEvent = Base & {
  type: "RUN_FINISHED";
  threadId: string;
  runId: string;
  outcome?: { type: "success" } | { type: "cancelled" };
};
export type RunErrorEvent = Base & { type: "RUN_ERROR"; message: string; code?: string };

export type TextMessageStartEvent = Base & {
  type: "TEXT_MESSAGE_START";
  messageId: string;
  role: "assistant" | "user";
  agent?: AgentInfo;
  failure?: "blocked" | "error";
};
export type TextMessageContentEvent = Base & { type: "TEXT_MESSAGE_CONTENT"; messageId: string; delta: string };
export type TextMessageEndEvent = Base & { type: "TEXT_MESSAGE_END"; messageId: string };

export type ToolCallStartEvent = Base & {
  type: "TOOL_CALL_START";
  toolCallId: string;
  toolCallName: string;
  parentMessageId?: string;
  apiMessageId?: string;
  agent?: AgentInfo;
};
export type ToolCallArgsEvent = Base & { type: "TOOL_CALL_ARGS"; toolCallId: string; delta: string };
export type ToolCallEndEvent = Base & { type: "TOOL_CALL_END"; toolCallId: string };
export type ToolCallResultEvent = Base & {
  type: "TOOL_CALL_RESULT";
  messageId: string;
  toolCallId: string;
  content: string;
  role: "tool";
  isError?: true;
  failure?: Failure;
  outcome?: ToolOutcome;
  subagent?: AgentInfo;
};

export type JsonPatchOp = { op: "add" | "replace"; path: string; value: unknown };
export type StateSnapshotEvent = Base & { type: "STATE_SNAPSHOT"; snapshot: unknown };
export type StateDeltaEvent = Base & { type: "STATE_DELTA"; delta: JsonPatchOp[] };

export type AguiEvent =
  | RunStartedEvent
  | RunFinishedEvent
  | RunErrorEvent
  | TextMessageStartEvent
  | TextMessageContentEvent
  | TextMessageEndEvent
  | ToolCallStartEvent
  | ToolCallArgsEvent
  | ToolCallEndEvent
  | ToolCallResultEvent
  | StateSnapshotEvent
  | StateDeltaEvent;

export type AguiEventType = AguiEvent["type"];
