// The chief board on the Fleet page: himmel.board/1 (board.mjs --json, served by /api/agui/board) joined to the
// fleet rows by worker label, the drawer's keyboard reducer and the deep-link fragment. Dependency-free, like fleet-model.
import { fleetSections, type Filters, type Row } from "./fleet-model";

export const STAGES = ["dispatch", "live", "pr", "ready", "go", "merged"] as const;
export type Stage = (typeof STAGES)[number];
export const BOARD_URL = (console: string) => `/api/agui/board?console=${encodeURIComponent(console)}`;
export const BRIEF_URL = (worker: string) => `/api/agui/brief?worker=${encodeURIComponent(worker)}`;

export type Legend = Record<string, Record<string, { color: string; label: string }>>;
const FAILURE_KINDS = new Map([["denied", "denial"], ["error", "error"], ["traj", "traj"], ["suite", "suite"], ["blocked", "blocked"]]);
export const failKind = (cls: string): string => FAILURE_KINDS.get(cls.split("/", 1)[0]) ?? "other";
export const ciCount = (b: Board, c: "green" | "pending" | "no_checks" | "red"): number | null => b.ci?.[c] ?? null;
export type TimelineBullet = { at: string | null; stage: string; marker: string; text: string };
export type BoardWorker = {
  worker: string; ticket: string; goal: string; state: string; stage: Stage; stages: Record<Stage, string | null>;
  pr: { number: number; url: string | null } | null; links: { ticket: string | null; brief: string | null }; timeline: TimelineBullet[];
};
export type Need = { worker: string; verb: string; action: string; detail: string; command: string | null; since: string | null };
export type Succession = {
  tool: string; from: string; to: string; started: string | null; live_at: string | null; wall_min: number | null; turns: number; eq: number;
  legs_quoted: number; legs_silent: number; target: { eq: number; turns: number }; pass: boolean; recommendation: string;
};
export type Section = { id: string; title: string; body: string; tone: string; order?: number };
export type Board = {
  schema: "himmel.board/1"; generated_at: string; console: { name: string };
  sections: Section[]; sections_error?: string;
  headline: { live: number; cap: number | null; merged_today: number | null; needs_you: number; blocked: number };
  bank: { week_pct: number | null; five_hour_pct: number | null };
  ci: { open: number; green: number; pending: number; no_checks: number; red: number } | null;
  milestones: { version: string; unavailable?: boolean; done?: number; total?: number; open_blockers?: string[] }[];
  needs_you: Need[]; workers: BoardWorker[];
  trends: {
    worker_time: { unit: string; today: { worker: string; live_at: string | null; merged_at: string | null; live_to_merged_min: number | null; to_pr_min: number | null; ready_to_merged_min: number | null }[] };
    cost: { total: number; [k: string]: unknown } | null;
    console_cost: { unit: string; since: string; messages: number; eq: number; per_hour: number; hourly: { hour: string; eq: number }[]; fleet_eq: number | null } | null;
    exploration: { over_flag?: number; [k: string]: unknown } | null;
    failures: { classes: { class: string; sessions: number; route: string }[]; [k: string]: unknown } | null;
    tools: Succession[];
  };
  queue?: BoardQueue;
  legend: Legend; cards: Record<"velocity" | "health" | "tools" | "roadmap", { recommendation: string }>;
};

const sectionsOf = (raw: unknown): Section[] => !Array.isArray(raw) ? [] : raw.flatMap((s: any) =>
  typeof s?.id === "string" && typeof s.title === "string" && typeof s.body === "string" && typeof s.tone === "string"
    ? [{ id: s.id, title: s.title, body: s.body, tone: s.tone, ...(typeof s.order === "number" ? { order: s.order } : {}) }] : []);

export const QUEUE_DISPLAY_MAX = 50;
export type QueueItem = { n: number; key: string; priority: string; title: string };
export type BoardQueue = { version: string; total: number; doc: string; pline: string; state: "ok" | "unknown" | "unavailable"; reason: string; incoming_total: number; incoming: QueueItem[] };
export type IncomingQueueRow = QueueItem & { displayPriority: string; line: string };
export type IncomingQueueView =
  | { heading: string; kind: "ok"; rows: IncomingQueueRow[]; more: number; moreLine: string | null; emptyNote: string | null }
  | { heading: string; kind: "unknown" | "unavailable"; message: string; rows: []; more: 0; moreLine: null; emptyNote: null };

const isNonNegInt = (v: unknown): v is number => typeof v === "number" && Number.isInteger(v) && v >= 0;
const isPosInt = (v: unknown): v is number => isNonNegInt(v) && v >= 1;
const incompleteQueue = (): BoardQueue => ({ version: "", total: 0, doc: "", pline: "", state: "unavailable", reason: "incomplete", incoming_total: 0, incoming: [] });

function unavailableQueue(q: Record<string, unknown>, emptyIncoming: boolean): BoardQueue {
  if (q.version !== "" || q.doc !== "" || q.pline !== "" || q.total !== 0 || !emptyIncoming) return incompleteQueue();
  if (typeof q.reason !== "string" || !q.reason.trim()) return incompleteQueue();
  return { version: "", total: 0, doc: "", pline: "", state: "unavailable", reason: q.reason.trim(), incoming_total: 0, incoming: [] };
}

function parseQueueItems(rawItems: unknown[], total: number): QueueItem[] | null {
  const seenKeys = new Set<string>();
  const seenNums = new Set<number>();
  const incoming: QueueItem[] = [];
  for (const item of rawItems as any[]) {
    if (!item || typeof item !== "object" || Array.isArray(item)) return null;
    if (!isPosInt(item.n) || item.n > total || seenNums.has(item.n)) return null;
    if (typeof item.key !== "string" || !item.key.trim() || seenKeys.has(item.key)) return null;
    if (typeof item.title !== "string") return null;
    if (item.priority !== undefined && item.priority !== null && typeof item.priority !== "string") return null;
    seenNums.add(item.n);
    seenKeys.add(item.key);
    incoming.push({ n: item.n, key: item.key, priority: typeof item.priority === "string" ? item.priority : "", title: item.title });
  }
  return incoming;
}

function queueOf(raw: unknown): BoardQueue | undefined {
  if (raw === undefined) return undefined;
  if (raw === null || typeof raw !== "object" || Array.isArray(raw)) return incompleteQueue();
  const q = raw as Record<string, unknown>;
  const emptyIncoming = q.incoming_total === 0 && Array.isArray(q.incoming) && q.incoming.length === 0;
  if (q.state === "unavailable") return unavailableQueue(q, emptyIncoming);
  if (q.state !== "ok" && q.state !== "unknown") return incompleteQueue();
  if (typeof q.version !== "string" || typeof q.doc !== "string" || typeof q.pline !== "string" || q.reason !== "" || !isNonNegInt(q.total)) return incompleteQueue();
  const { version, doc, pline, total } = q as { version: string; doc: string; pline: string; total: number };
  if (q.state === "unknown") return emptyIncoming ? { version, total, doc, pline, state: "unknown", reason: "", incoming_total: 0, incoming: [] } : incompleteQueue();
  const count = q.incoming_total;
  if (!isNonNegInt(count) || count > total || !Array.isArray(q.incoming)) return incompleteQueue();
  const len = q.incoming.length;
  if (count <= QUEUE_DISPLAY_MAX ? len !== count : len < QUEUE_DISPLAY_MAX || len > count) return incompleteQueue();
  const incoming = parseQueueItems(q.incoming, total);
  return incoming ? { version, total, doc, pline, state: "ok", reason: "", incoming_total: count, incoming } : incompleteQueue();
}

export function incomingQueueView(queue: BoardQueue | undefined, boardError: string | null = null): IncomingQueueView | null {
  const failure = typeof boardError === "string" ? boardError.trim() : "";
  if (failure) return { heading: "Incoming, in queue order", kind: "unavailable", message: `queue unavailable — ${failure}`, rows: [], more: 0, moreLine: null, emptyNote: null };
  if (!queue) return null;
  if (queue.state === "unavailable") return { heading: "Incoming, in queue order", kind: "unavailable", message: `queue unavailable — ${queue.reason || "incomplete"}`, rows: [], more: 0, moreLine: null, emptyNote: null };
  const heading = `Incoming, in queue order — ${queue.version || "current"}, ${queue.total} numbered (Epics and Sub-tasks unnumbered), order of ${queue.doc || "none"}`;
  if (queue.state === "unknown") return { heading, kind: "unknown", message: "incoming unknown: a worker or open-PR read failed", rows: [], more: 0, moreLine: null, emptyNote: null };
  const rows = queue.incoming.slice(0, QUEUE_DISPLAY_MAX).map((r) => {
    const displayPriority = r.priority.trim() || "no priority";
    return { ...r, displayPriority, line: `#${r.n} of ${queue.total} · ${r.key} · ${displayPriority} · ${r.title}` };
  });
  const more = Math.max(0, queue.incoming_total - rows.length);
  return {
    heading, kind: "ok", rows, more,
    moreLine: more > 0 ? `+${more} more incoming: the full order is on the tracker page` : null,
    emptyNote: rows.length === 0 && more === 0 ? "No incoming tickets in queue." : null,
  };
}

export function normalizeBoard(raw: any): Board {
  const { sections: rawSections, sections_error: rawError, queue: rawQueue, ...rest } = raw;
  const queue = queueOf(rawQueue);
  return {
    ...rest,
    sections: sectionsOf(rawSections),
    ...(typeof rawError === "string" ? { sections_error: rawError } : {}),
    ...(queue ? { queue } : {}),
    trends: { ...raw.trends, worker_time: raw.trends.worker_time ?? { unit: "min", today: [] } },
  };
}

export type Joined = { worker: BoardWorker; row: Row | null; need: Need | null };
export function joinBoard(rows: Row[], board: Board): Joined[] {
  const label = (name: string) => /-(N\d+)[a-z]?-/.exec(name)?.[1] ?? name;
  const byLabel = new Map<string, Row>();
  const start = (r: Row) => r.runtime?.startedAt ?? 0;
  for (const r of rows) {
    const cur = byLabel.get(label(r.name));
    if (!cur || (r.live !== false && (cur.live === false || start(r) >= start(cur)))) byLabel.set(label(r.name), r);
  }
  const need = new Map(board.needs_you.map((n) => [n.worker, n]));
  return board.workers.map((worker) => ({ worker, row: byLabel.get(worker.worker) ?? null, need: need.get(worker.worker) ?? null }));
}

export function needsShown(joined: Joined[], rows: Row[], filters: Filters): Joined[] {
  const needing = joined.filter((j) => j.need);
  if (!filters.lanes.length && !filters.states.length && !filters.text.trim()) return needing;
  const s = fleetSections(rows, null, filters);
  const on = new Set([...s.running.flatMap((g) => [...(g.showConsole && g.console ? [g.console] : []), ...g.rows]), ...[...s.attention.operator, ...s.attention.chief].map((a) => a.row), ...s.orphans.map((a) => a.row)].map((r) => r.name));
  return needing.filter((j) => j.row && on.has(j.row.name));
}

export type BriefState = { text: string | null; err: string | null };
export const BRIEF_IDLE: BriefState = { text: null, err: null };
export function briefNext(s: BriefState, a: { kind: "start" } | { kind: "text"; text: string } | { kind: "error"; err: string }): BriefState {
  return a.kind === "start" ? BRIEF_IDLE : a.kind === "text" ? { ...s, text: a.text } : { ...s, err: a.err };
}

const ms = (iso: string | null) => (iso ? Date.parse(iso) : NaN);
export function stageSegments(l: BoardWorker, now: number): { stage: Stage; from: number; to: number }[] {
  const reached = STAGES.filter((s) => Number.isFinite(ms(l.stages[s]))).map((s) => ({ stage: s, from: ms(l.stages[s]) }));
  return reached.map((r, i) => ({ ...r, to: i + 1 < reached.length ? reached[i + 1].from : r.stage === "merged" ? r.from : Math.max(r.from, now) }));
}

export type Drawer = { worker: string; stage: Stage; back: { worker: string; stage: Stage }[] };
export const openAt = (from: Drawer | null, worker: string, stage: Stage): Drawer =>
  from && (from.worker !== worker || from.stage !== stage) ? { worker, stage, back: [...from.back, { worker: from.worker, stage: from.stage }].slice(-20) } : from ?? { worker, stage, back: [] };

export function applyKey(d: Drawer, key: string, workers: string[]): Drawer | null {
  if (key === "Escape") return null;
  if (key === "Backspace") {
    const p = d.back[d.back.length - 1];
    return p ? { worker: p.worker, stage: p.stage, back: d.back.slice(0, -1) } : d;
  }
  const si = STAGES.indexOf(d.stage), li = workers.indexOf(d.worker);
  const to = key === "ArrowRight" ? { worker: d.worker, stage: STAGES[Math.min(STAGES.length - 1, si + 1)] }
    : key === "ArrowLeft" ? { worker: d.worker, stage: STAGES[Math.max(0, si - 1)] }
      : key === "ArrowDown" && li >= 0 ? { worker: workers[Math.min(workers.length - 1, li + 1)], stage: d.stage }
        : key === "ArrowUp" && li >= 0 ? { worker: workers[Math.max(0, li - 1)], stage: d.stage } : null;
  return to ? openAt(d, to.worker, to.stage) : d;
}

export function viewHash(console: string | null, tab: "fleet" | "trends", k: { worker: string; stage: Stage } | null): string {
  const p = new URLSearchParams();
  if (console) p.set("console", console);
  if (tab === "trends") p.set("tab", "trends");
  if (k) p.set("k", `s.${k.worker}.${k.stage}`);
  return p.size ? `#${p}` : "";
}
export function parseView(hash: string): { tab: "fleet" | "trends"; k: { worker: string; stage: Stage } | null } {
  const p = new URLSearchParams(hash.replace(/^#/, ""));
  const m = /^s\.(.+)\.([a-z]+)$/.exec(p.get("k") ?? "");
  const stage = m && (STAGES as readonly string[]).includes(m[2]) ? (m[2] as Stage) : null;
  return { tab: p.get("tab") === "trends" ? "trends" : "fleet", k: m && stage ? { worker: m[1], stage } : null };
}

export const ROLLUP_URL = "/api/rollup";
export type RollupCompared = { key: string; value: number; delta: number | null; partial: boolean };
export type RollupCard = {
  id: "velocity" | "cost" | "health"; title: string; metric: string; unit: string; state: "ok" | "nodata";
  spark: { key: string; value: number }[]; week: RollupCompared | null; version: RollupCompared | null; sentence: string;
};
export type Rollup = { state: "ok"; cards: RollupCard[] } | { state: "absent"; reason: string } | { state: "off" };
