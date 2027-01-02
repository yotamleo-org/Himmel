// AG-UI events -> view state, as a pure fold: the page dispatches every event from @ag-ui/client
// here, and the suite (tests/agui-reducer.test.ts) drives it with the recorded fixture stream.
// No runtime imports, so the CI suite runs without `bun install`.
import type { BaseEvent } from "@ag-ui/core";

export type Failure = "denied" | "suite" | "blocked" | "error";
export type Outcome = "ok" | "ok_blocked" | "error" | "denied" | "no_verdict" | "interrupted" | "unknown";
const OUTCOMES = new Set<string>(["ok", "ok_blocked", "error", "denied", "no_verdict", "interrupted", "unknown"]);
export type Role = "console" | "worker" | "judge" | "critic" | "subagent" | "agent";
export type Agent = {
  id: string; name: string; role: Role; model?: string; kind?: string; parentToolCallId?: string;
  calls: number; failures: number; lanes: number;
  last: number;
};
export type Text = { id: string; text: string; open: boolean; agent: string; role?: "user" | "assistant"; failure?: Failure };
export type ToolStatus = "running" | "done" | "error" | "not_run" | "interrupted" | "no_result";
export type Tool = {
  id: string; name: string; args: string; result?: string; status: ToolStatus; failure?: Failure; outcome?: Outcome;
  parentMessageId?: string; start: number; end?: number; lane: number; agent: string;
};
export type Entry = { kind: "turn"; id: string; n: number; at: number } | { kind: "text"; id: string } | { kind: "tools"; ids: string[] };
export type FailureRef = { kind: "tool" | "text"; id: string; at: number };
export type View = {
  status: "idle" | "running" | "finished" | "error";
  runId?: string; error?: string;
  t0?: number; elapsed: number; eventCount: number;
  entries: Entry[]; texts: Record<string, Text>; tools: Record<string, Tool>;
  agents: Record<string, Agent>; agentOrder: string[]; failures: FailureRef[];
  sideRun?: boolean;
  lanes: number; laneEnds: Record<string, (number | null)[]>;
  state: any;
};
type Ev = BaseEvent & Record<string, any>;

export const initialView = (): View => ({
  status: "idle", elapsed: 0, eventCount: 0, entries: [], texts: {}, tools: {},
  agents: {}, agentOrder: [], failures: [], lanes: 0, laneEnds: {}, state: {},
});

let inPlace = false;
const put = <T>(m: Record<string, T>, k: string, x: T): Record<string, T> => (inPlace ? ((m[k] = x), m) : { ...m, [k]: x });
const add = <T>(xs: T[], x: T): T[] => (inPlace ? (xs.push(x), xs) : [...xs, x]);
export function reduceInto(v: View, e: Ev): View {
  inPlace = true;
  try { return reduce(v, e); } finally { inPlace = false; }
}

const ROLES = new Set<Role>(["console", "worker", "judge", "critic", "subagent", "agent"]);
const FAILURES = new Set<Failure>(["denied", "suite", "blocked", "error"]);

function withAgent(v: View, e: Ev): { v: View; id: string } {
  const a = e.agent && typeof e.agent === "object" && typeof e.agent.id === "string" ? e.agent : { id: "main" };
  const prev = v.agents[a.id];
  const pick = (k: string) => (typeof a[k] === "string" ? { [k]: a[k] } : {});
  const agent: Agent = {
    ...(prev ?? { id: a.id, name: "agent", role: "agent", calls: 0, failures: 0, lanes: 0, last: v.elapsed }),
    ...pick("name"), ...pick("model"), ...pick("kind"), ...pick("parentToolCallId"),
    ...(ROLES.has(a.role) ? { role: a.role } : {}),
  };
  return {
    id: a.id,
    v: { ...v, agents: { ...v.agents, [a.id]: agent }, agentOrder: prev ? v.agentOrder : [...v.agentOrder, a.id] },
  };
}

function addFailure(v: View, ref: Omit<FailureRef, "at">, agent: string): View {
  const a = v.agents[agent];
  const at = ref.kind === "tool" ? v.tools[ref.id].start : v.elapsed;
  return { ...v, failures: add(v.failures, { ...ref, at }), agents: a ? { ...v.agents, [agent]: { ...a, failures: a.failures + 1 } } : v.agents };
}
const failureOf = (e: Ev): Failure | undefined => (FAILURES.has(e.failure) ? e.failure
  : e.isError === true && e.outcome !== "no_verdict" && e.outcome !== "interrupted" ? "error" : undefined);
const outcomeOf = (e: Ev): Outcome => (OUTCOMES.has(e.outcome) ? e.outcome
  : e.isError === true ? (e.failure === "denied" ? "denied" : "error") : e.failure === "blocked" ? "ok_blocked" : "ok");

function clock(v: View, e: Ev): { t0?: number; at: number } {
  if (typeof e.timestamp !== "number") return { t0: v.t0, at: v.elapsed };
  const t0 = v.t0 ?? e.timestamp;
  return { t0, at: Math.max(v.elapsed, e.timestamp - t0) };
}

function freeLane(ends: (number | null)[], at: number): number {
  const i = ends.findIndex((end) => end !== null && end <= at);
  return i === -1 ? ends.length : i;
}

function finish(v: View, id: string, at: number, patch: Partial<Tool>): View {
  const t = v.tools[id];
  const ends = (v.laneEnds[t.agent] ?? []).slice();
  ends[t.lane] = at;
  const a = v.agents[t.agent];
  const out = {
    ...v, laneEnds: { ...v.laneEnds, [t.agent]: ends }, tools: put(v.tools, id, { ...t, ...patch, end: at }),
    agents: a ? { ...v.agents, [t.agent]: { ...a, last: Math.max(a.last ?? at, at) } } : v.agents,
  };
  return patch.failure && !t.failure ? addFailure(out, { kind: "tool", id }, t.agent) : out;
}

function closeTexts(v: View): View {
  const texts = inPlace ? v.texts : { ...v.texts };
  for (const m of Object.values(texts)) if (m.open) texts[m.id] = { ...m, open: false };
  return { ...v, texts };
}

export type ClockAnchor = { elapsed: number; status: View["status"]; wall: number; now?: number };
export function runClock(
  anchor: ClockAnchor | undefined, view: { elapsed: number; status: View["status"] }, wall: number,
  busy = view.status === "running",
): { anchor: ClockAnchor; now: number } {
  const a = anchor && anchor.elapsed === view.elapsed && anchor.status === view.status
    ? anchor : { elapsed: view.elapsed, status: view.status, wall };
  const now = busy ? view.elapsed + (wall - a.wall) : (a.now ?? view.elapsed);
  return { anchor: { ...a, now }, now };
}

export function reduce(prev: View, e: Ev): View {
  const v = fold(prev, e);
  const id = e.agent?.id ?? v.tools[e.toolCallId]?.agent ?? v.texts[e.messageId]?.agent;
  const a = typeof id === "string" ? v.agents[id] : undefined;
  return a ? { ...v, agents: { ...v.agents, [a.id]: { ...a, last: v.elapsed } } } : v;
}

function foldRunStarted(v: View, e: Ev, at: number): View {
  if (e.agent?.id && e.agent.id !== "main") return withAgent({ ...v, status: "running", runId: e.runId, sideRun: true }, e).v;
  const n = v.entries.filter((en) => en.kind === "turn").length + 1;
  return { ...v, status: "running", runId: e.runId, sideRun: false, entries: add(v.entries, { kind: "turn", id: String(e.runId ?? n), n, at }) };
}

function foldRunFinished(v: View, e: Ev, at: number): View {
  if (v.sideRun) return { ...v, status: "finished", sideRun: false };
  const cut = e.outcome?.type === "cancelled";
  for (const t of Object.values(v.tools)) if (t.status === "running" && t.agent === "main")
    v = finish(v, t.id, at, cut ? { status: "interrupted", outcome: "interrupted" } : { status: "no_result", outcome: "unknown" });
  return { ...closeTexts(v), status: "finished" };
}

function foldRunError(v: View, e: Ev, at: number): View {
  for (const t of Object.values(v.tools)) if (t.status === "running") v = finish(v, t.id, at, { status: "error", failure: "error", outcome: "unknown" });
  return { ...closeTexts(v), status: "error", error: e.message };
}

function foldTextStart(v: View, e: Ev): View {
  if (v.texts[e.messageId]) return v;
  const { v: w, id: agent } = withAgent(v, e);
  const failure = failureOf(e);
  const text: Text = {
    id: e.messageId, text: "", open: true, agent,
    ...(e.role === "user" || e.role === "assistant" ? { role: e.role } : {}), ...(failure ? { failure } : {}),
  };
  const out = { ...w, entries: add(w.entries, { kind: "text" as const, id: e.messageId }), texts: put(w.texts, e.messageId, text) };
  return failure ? addFailure(out, { kind: "text", id: e.messageId }, agent) : out;
}

function foldToolStart(v: View, e: Ev, at: number): View {
  if (v.tools[e.toolCallId]) return v;
  const { v: w, id: agent } = withAgent(v, e);
  const ends = (w.laneEnds[agent] ?? []).slice();
  const lane = freeLane(ends, at);
  ends[lane] = null;
  const tool: Tool = {
    id: e.toolCallId, name: e.toolCallName ?? "tool", args: "", status: "running",
    parentMessageId: e.parentMessageId, start: at, lane, agent,
  };
  const last = w.entries[w.entries.length - 1];
  const entries = last?.kind === "tools" && w.tools[last.ids[0]].agent === agent && last.ids.some((id) => w.tools[id].status === "running")
    ? inPlace ? (last.ids.push(tool.id), w.entries) : [...w.entries.slice(0, -1), { kind: "tools" as const, ids: [...last.ids, tool.id] }]
    : add(w.entries, { kind: "tools" as const, ids: [tool.id] });
  const a = w.agents[agent];
  const grown = Math.max(a.lanes, lane + 1);
  return {
    ...w, entries, laneEnds: { ...w.laneEnds, [agent]: ends }, lanes: w.lanes + grown - a.lanes,
    agents: { ...w.agents, [agent]: { ...a, calls: a.calls + 1, lanes: grown } }, tools: put(w.tools, tool.id, tool),
  };
}

function foldToolResult(v: View, e: Ev, at: number): View {
  const t = v.tools[e.toolCallId];
  if (!t) return v;
  if (e.subagent?.id) v = withAgent(v, { agent: e.subagent } as Ev).v;
  const failure = failureOf(e), outcome = outcomeOf(e);
  const status: ToolStatus = outcome === "no_verdict" ? "not_run" : outcome === "interrupted" ? "interrupted"
    : outcome === "unknown" ? "no_result" : outcome === "error" || outcome === "denied" ? "error" : "done";
  return finish(v, t.id, at, { status, outcome, result: String(e.content ?? ""), ...(failure ? { failure } : {}) });
}

function foldStateDelta(v: View, e: Ev): View {
  try { return { ...v, state: applyPatch(v.state, e.delta ?? []) }; }
  catch { return v; }
}

function fold(prev: View, e: Ev): View {
  const { t0, at } = clock(prev, e);
  const v: View = { ...prev, t0, elapsed: at, eventCount: prev.eventCount + 1 };
  switch (e.type) {
    case "RUN_STARTED": return foldRunStarted(v, e, at);
    case "RUN_FINISHED": return foldRunFinished(v, e, at);
    case "RUN_ERROR": return foldRunError(v, e, at);
    case "TEXT_MESSAGE_START": return foldTextStart(v, e);
    case "TEXT_MESSAGE_CONTENT": {
      const m = v.texts[e.messageId];
      return m ? { ...v, texts: put(v.texts, m.id, { ...m, text: m.text + (e.delta ?? "") }) } : v;
    }
    case "TEXT_MESSAGE_END": {
      const m = v.texts[e.messageId];
      return m ? { ...v, texts: put(v.texts, m.id, { ...m, open: false }) } : v;
    }
    case "TOOL_CALL_START": return foldToolStart(v, e, at);
    case "TOOL_CALL_ARGS": {
      const t = v.tools[e.toolCallId];
      return t ? { ...v, tools: put(v.tools, t.id, { ...t, args: t.args + (e.delta ?? "") }) } : v;
    }
    case "TOOL_CALL_RESULT": return foldToolResult(v, e, at);
    case "STATE_SNAPSHOT": return { ...v, state: e.snapshot };
    case "STATE_DELTA": return foldStateDelta(v, e);
    default: return v;
  }
}

export type AgentState = "running" | "done" | "failed";
export function agentState(v: View, id: string): AgentState {
  const parent = v.tools[v.agents[id]?.parentToolCallId ?? ""];
  if (parent?.status === "error") return "failed";
  if (Object.values(v.tools).some((t) => t.agent === id && t.status === "running")) return "running";
  if (Object.values(v.tools).some((t) => t.agent === id && t.failure === "error")) return "failed";
  if (parent) return parent.status === "running" ? "running" : "done";
  if (v.status === "error") return "failed";
  return id === "main" && v.status === "running" && !v.sideRun ? "running" : "done";
}
export const bandCollapsed = (v: View, id: string): boolean =>
  !!v.agents[id]?.parentToolCallId && agentState(v, id) === "done";
export const agentBadge = (index: number): string => String(index + 1);

export const runningCount = (v: View) => v.agentOrder.filter((id) => agentState(v, id) === "running").length;
export const currentCall = (v: View, id: string): Tool | undefined =>
  Object.values(v.tools).filter((t) => t.agent === id && t.status === "running").sort((a, b) => b.start - a.start)[0];
export const runningAgents = (v: View): { id: string; call: Tool }[] =>
  v.agentOrder.flatMap((id) => { const call = currentCall(v, id); return call ? [{ id, call }] : []; })
    .sort((a, b) => b.call.start - a.call.start);

export function liveness(v: View, src: { live: boolean; closed: boolean }, wall: number): { word: string; cls: View["status"] } {
  if (v.status === "error") return { word: "stopped", cls: "error" };
  if (v.status === "idle") return { word: "connecting", cls: "idle" };
  if (!src.live) return v.status === "running" ? { word: "streaming", cls: "running" } : { word: "finished", cls: "finished" };
  if (src.closed) return { word: "finished", cls: "finished" };
  if (v.status === "running" || runningCount(v) > 0) return { word: "live", cls: "running" };
  const s = Math.max(0, Math.round((wall - (v.t0 ?? wall) - v.elapsed) / 1000));
  return { word: `idle · last event ${s < 60 ? `${s}s` : `${Math.floor(s / 60)}m ${s % 60}s`} ago`, cls: "idle" };
}

export const turnEnded = (ended: boolean, type: string): boolean =>
  type === "RUN_STARTED" ? false : type === "RUN_FINISHED" || type === "RUN_ERROR" ? true : ended;

export const reduceAll = (events: Ev[], from: View = initialView()): View => events.reduce(reduce, from);

export function makeStamper(now: () => number) {
  let last: { ts: number; wall: number } | undefined;
  return <E extends { timestamp?: number }>(e: E): E => {
    const wall = now();
    const ts = typeof e.timestamp === "number" ? e.timestamp : last ? last.ts + (wall - last.wall) : wall;
    last = { ts, wall };
    return ts === e.timestamp ? e : { ...e, timestamp: ts };
  };
}

const TERMINAL = new Set(["agreed", "fixed", "disproved", "deferred"]);
export const settledCount = (findings: { verdict?: string }[]) => findings.filter((f) => TERMINAL.has(f.verdict ?? "")).length;

export const FAILURE_WORD: Record<Failure, string> = { denied: "denied", suite: "suite failed", blocked: "blocked", error: "error" };
export type FailureItem = { n: number; ref: FailureRef; kind: Failure; word: string; agentId: string; agent: string; at: number };
export function failureList(v: View): FailureItem[] {
  const started = Object.keys(v.tools);
  const rank = (ref: FailureRef, i: number) => (ref.kind === "tool" ? started.indexOf(ref.id) : started.length + i);
  return v.failures
    .map((ref, i) => ({ ref, o: rank(ref, i) }))
    .sort((a, b) => a.ref.at - b.ref.at || a.o - b.o)
    .map(({ ref }, k) => {
      const src = ref.kind === "tool" ? v.tools[ref.id] : v.texts[ref.id];
      const kind = src.failure ?? "error";
      return { n: k + 1, ref, kind, word: FAILURE_WORD[kind], agentId: src.agent, agent: v.agents[src.agent]?.name ?? "agent", at: ref.at };
    });
}
export function failureStep(cur: number, total: number, dir: 1 | -1): { to: number; wrapped: boolean } {
  if (cur < 0) return { to: dir > 0 ? 0 : total - 1, wrapped: false };
  const to = (cur + dir + total) % total;
  return { to, wrapped: dir > 0 ? to <= cur : to >= cur };
}
export const failureSentence = (f: FailureItem, total: number, call: string, wrapped: boolean): string =>
  `Failure ${f.n} of ${total}: ${f.word}, in ${f.agent}, at ${call}${wrapped ? ` (back to the ${f.n === 1 ? "first" : "last"})` : ""}`;

type Op = { op: string; path: string; value?: unknown };
const unescape = (s: string) => s.replace(/~1/g, "/").replace(/~0/g, "~");

export function applyPatch<T>(doc: T, ops: Op[]): T {
  let out: any = doc;
  for (const o of ops) {
    if (typeof o.path !== "string" || (o.path !== "" && !o.path.startsWith("/"))) throw new Error(`not a JSON Pointer: ${o.path}`);
    out = applyOp(out, o.path.split("/").slice(1).map(unescape), o);
  }
  return out;
}

function applyOp(node: any, keys: string[], o: Op): any {
  if (keys.length === 0) {
    if (o.op === "add" || o.op === "replace") return o.value;
    throw new Error(`cannot ${o.op} the document root`);
  }
  if (node === null || typeof node !== "object") throw new Error(`no container at ${o.path}`);
  const [k, ...rest] = keys;
  if (Array.isArray(node)) {
    const copy = node.slice();
    const i = k === "-" ? copy.length : Number(k);
    if (!Number.isInteger(i) || i < 0 || i > copy.length) throw new Error(`bad index ${k} at ${o.path}`);
    if (rest.length) {
      if (i >= copy.length) throw new Error(`no element ${k} at ${o.path}`);
      copy[i] = applyOp(copy[i], rest, o);
    } else if (o.op === "add") copy.splice(i, 0, o.value);
    else if (i >= copy.length) throw new Error(`no element ${k} at ${o.path}`);
    else if (o.op === "remove") copy.splice(i, 1);
    else if (o.op === "replace") copy[i] = o.value;
    else throw new Error(`unsupported op ${o.op}`);
    return copy;
  }
  const copy = { ...node };
  if (rest.length) {
    if (!Object.hasOwn(copy, k)) throw new Error(`no member ${k} at ${o.path}`);
    copy[k] = applyOp(copy[k], rest, o);
  } else if (o.op === "add") copy[k] = o.value;
  else if (!Object.hasOwn(copy, k)) throw new Error(`no member ${k} at ${o.path}`);
  else if (o.op === "remove") delete copy[k];
  else if (o.op === "replace") copy[k] = o.value;
  else throw new Error(`unsupported op ${o.op}`);
  return copy;
}
