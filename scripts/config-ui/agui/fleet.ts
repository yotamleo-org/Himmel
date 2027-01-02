// fleet.ts — every live session on one page, for GET /api/agui/fleet.
import { execFile, spawn } from "node:child_process";
import { createHash } from "node:crypto";
import { readFileSync, realpathSync, statSync } from "node:fs";
import { open, readdir, readFile, readlink, stat } from "node:fs/promises";
import { basename, dirname, join } from "node:path";
import { deserialize, serialize } from "node:v8";
import { Database } from "bun:sqlite";
import { openReadOnly } from "../../state/open-readonly.mjs";
import { isCopied } from "../../usage/copied-calls.mjs";
import { agentState, initialView, reduceInto, type View } from "../agui-web/src/reducer.ts";
import type { T3Counts, T3Node, T3Role, T3Tree } from "../agui-web/src/fleet-model.ts";
import { createJournalMapper, journalIds, SUITE } from "./journal-mapper.ts";
import { byTime, sessionFiles, stampLines, type Line } from "./journal-merge.ts";
import { backendModelOf, codexStartOf, costRowOf, evalRowOf, laneOf, readCodexBank, W, type CodexBank, type CostRow, type EvalRow, type Lane, type LaneFrom } from "./lane.ts";
import { registerConfigRoot, resolveJournals } from "./sse.ts";

export const RECENT_MS = 60 * 60 * 1000;
const SCRIPT_TIMEOUT_MS = 30_000;
const CONSOLE_DOC_CONCURRENCY = 16;
const SESSIONS_AT_ONCE = 2;

async function mapLimit<T, R>(items: T[], limit: number, fn: (x: T) => Promise<R>): Promise<R[]> {
  const out: R[] = new Array(items.length);
  let next = 0;
  await Promise.all(Array.from({ length: Math.min(limit, items.length) }, async () => {
    while (next < items.length) { const i = next++; out[i] = await fn(items[i]); }
  }));
  return out;
}

function atMost(limit: number) {
  const waiting: (() => void)[] = [];
  let running = 0;
  return async <T>(run: () => Promise<T>): Promise<T> => {
    if (running < limit) running++; else await new Promise<void>((ok) => waiting.push(ok));
    try { return await run(); } finally { const next = waiting.shift(); if (next) next(); else running--; }
  };
}

export type FleetState = "running" | "idle" | "waiting" | "waiting for GO" | "wrapped" | "unknown";
export type FleetRow = {
  run: string | null; pid: number | null; name: string; role: "console" | "worker" | "judge" | "consult" | "interactive"; model: string | null;
  ticket: string | null; pr: number | null; state: FleetState;
  activity: { tool: string; summary: string; at: number } | null; lastEventAt: number | null;
  subagents: { total: number; running: number }; failures: number;
  parent: string | null; predecessor: string | null; agents: { name: string; role: string; state: string }[];
  usage: Usage | null;
  runtime: { startedAt: number; endedAt: number | null } | null;
  console: string | null; live: boolean; lock: "held" | "released" | "unknown";
  cadence: string | null;
  lane: Lane; laneFrom: LaneFrom | null; backendModel: string | null; cost: CostRow | null; eval: EvalRow | null;
  marker: string | null; lastSeenAt: number | null; prUrl: string | null;
  description: string;
};
export type ProcessOrphan = { pid: number; owner: string; startedAt: number; kind: "orphan" | "wait" | "stuck" | "t3"; thread?: string | null };
export type T3Thread = {
  threadId: string; title: string; state: "running" | "waiting" | "blocked" | "finished" | "settled"; waitingOn: "thread" | "reply" | null;
  provider: string | null; model: string | null; createdAt: number | null; updatedAt: number | null; pullRequests: number; backgroundTasks: number; pids: number[];
  sharedPids?: number[];
};
export type Usage = {
  calls: number; input: number; output: number; cacheRead: number; cacheCreate: number; costEq: number | null;
  resident: number | null; ceiling: number; ceilingFrom: "autocompact" | "window"; fill: number | null;
};
export type Fleet = { census: "ok" | "degraded" | "unavailable"; generatedAt: number; sessions: FleetRow[]; processOrphans: ProcessOrphan[] | null; t3Threads: T3Thread[] | null; t3Tree: T3Tree | null; t3Counts: T3Counts | null; banks: { codex: CodexBank | null } };
type CensusRow = { pid: string; name: string; model: string; doc: string; status: string; autocompact?: string; startedAt?: number | null };
type Census = { census: Fleet["census"]; sessions: CensusRow[]; manifests?: string[]; consoleDocs?: string[] };

const SESSION = /^[A-Za-z0-9._+-]{1,160}$/;
const plain = (s: string | undefined) => (s && SESSION.test(s) ? s : null);

export function graphOf(role: FleetRow["role"], doc: string): { parent: string | null; predecessor: string | null } {
  if (role === "console") return { parent: null, predecessor: plain(/successor to `?([^\s`]+?)(?:\.md)?`?[\s(]/.exec(doc)?.[1]) };
  let parent = plain(/your (?:chief|console) is\W*`([^`]+)`/i.exec(doc)?.[1]);
  if (role === "judge" || role === "consult") parent ??= plain(/dispatched by\s*(?:>\s*)?`([^`]+)`/.exec(doc)?.[1]);
  if (role === "worker" || role === "judge" || role === "consult") {
    for (const m of doc.matchAll(/^- (?:[\d:]+ )?(?:LIVE — )?SUCCESSION accepted(?:: `?([^\s`]+)`? replaces| — relay from \S+, new (?:chief|console) `?([^\s`,]+))/gm)) parent = plain(m[1] ?? m[2]) ?? parent;
  }
  return { parent, predecessor: null };
}

const ownWrap = (doc: string) => {
  const at = doc.search(/^## Results/m);
  return at >= 0 && /^- (?:[\d:]+ )?WRAPPED —/m.test(doc.slice(at));
};

const WINDOW_1M = 1_000_000, WINDOW = 200_000;
type Tally = Omit<Usage, "costEq" | "ceiling" | "ceilingFrom" | "fill">;
const count = (x: unknown) => (Number.isSafeInteger(x) && (x as number) >= 0 ? (x as number) : 0);

const emptyTally = (): Tally => ({ calls: 0, input: 0, output: 0, cacheRead: 0, cacheCreate: 0, resident: null });
function tallyAdd(t: Tally, seen: Set<string>, line: string): void {
  let r: any;
  try { r = JSON.parse(line); } catch { return; }
  const u = r?.type === "assistant" ? r.message?.usage : undefined, id = r?.message?.id;
  if (!u || typeof u !== "object" || typeof id !== "string" || seen.has(id)) return;
  seen.add(id);
  if (!isCopied(r)) {
    t.calls++;
    t.input += count(u.input_tokens); t.output += count(u.output_tokens);
    t.cacheRead += count(u.cache_read_input_tokens); t.cacheCreate += count(u.cache_creation_input_tokens);
  }
  if (r.isSidechain !== true) t.resident = count(u.input_tokens) + count(u.cache_read_input_tokens) + count(u.cache_creation_input_tokens);
}
const measured = (t: Tally) => t.calls > 0 || t.resident !== null;
function tallyOf(lines: string[]): Tally | null {
  const t = emptyTally(), seen = new Set<string>();
  for (const line of lines) tallyAdd(t, seen, line);
  return measured(t) ? t : null;
}

export type TailState = { ino: number; offset: number; partial: Buffer[]; queue?: Promise<void> };
export type TailRead = { lines: string[]; reset: boolean; bytes: number; more: boolean };
const PIECE_BYTES = 256 * 1024;
export type TailSeam = (path: string, from: number) => Promise<{ ino: number; size: number; chunk: Buffer } | null>;
async function readPiece(path: string, from: number, buffer?: Buffer) {
  let fh;
  try {
    fh = await open(path, "r");
    const s = await fh.stat();
    if (s.size <= from) return { ino: s.ino, size: s.size, chunk: Buffer.alloc(0) };
    const length = Math.min(s.size - from, PIECE_BYTES);
    const chunk = buffer ?? Buffer.alloc(length);
    const { bytesRead } = await fh.read(chunk, 0, length, from);
    return { ino: s.ino, size: s.size, chunk: chunk.subarray(0, bytesRead) };
  } catch { return null; } finally { await fh?.close().catch(() => {}); }
}
export const realTail: TailSeam = readPiece;
function scanTail(): TailSeam {
  let buffer: Buffer | undefined;
  return async (path, from) => {
    const read = await readPiece(path, from, buffer);
    if (!buffer && read?.chunk.length === PIECE_BYTES) buffer = read.chunk;
    return read;
  };
}
export const newTail = (): TailState => ({ ino: -1, offset: 0, partial: [] });
export function tailRead(path: string, st: TailState, seam: TailSeam = realTail): Promise<TailRead | null> {
  const run = (st.queue ?? Promise.resolve()).then(() => tailReadOnce(path, st, seam));
  st.queue = run.then(() => {}, () => {});
  return run;
}
async function tailReadOnce(path: string, st: TailState, seam: TailSeam): Promise<TailRead | null> {
  let r = await seam(path, st.offset);
  if (!r) return null;
  let reset = false;
  if (st.ino !== -1 && (r.ino !== st.ino || r.size < st.offset)) {
    st.offset = 0; st.partial = []; reset = true;
    r = await seam(path, 0);
    if (!r) return null;
  }
  st.ino = r.ino;
  st.offset += r.chunk.length;
  const cut = r.chunk.lastIndexOf(10), bytes = r.chunk.length, more = bytes > 0 && st.offset < r.size;
  if (cut < 0) {
    if (bytes) st.partial.push(Buffer.from(r.chunk));
    return { lines: [], reset, bytes, more };
  }
  const first = st.partial.length ? r.chunk.indexOf(10) : -1;
  const lines = first < cut ? r.chunk.toString("utf8", first + 1, cut).split("\n") : [];
  if (first >= 0) lines.unshift(Buffer.concat([...st.partial, r.chunk.subarray(0, first)]).toString("utf8"));
  st.partial = cut + 1 < bytes ? [Buffer.from(r.chunk.subarray(cut + 1))] : [];
  return { lines: lines.filter((t) => t.trim()), reset, bytes, more };
}

const num = (s: string | undefined) => (s && /^\d+$/.test(s) ? Number(s) : 0);
const windowOf = (model: string) =>
  model === "" || /\[1m\]$/i.test(model) || /fable|^(?:opus|sonnet|haiku)$/i.test(model) || Number(/(?:opus|sonnet|haiku)-(\d+)/i.exec(model)?.[1]) >= 5 ? WINDOW_1M : WINDOW;
function finish(t: Tally | null, c: { autocompact: string; model: string; window?: string; priced?: boolean }): Usage | null {
  if (!t) return null;
  const declared = num(c.window), ac = num(c.autocompact);
  const claude = /claude|opus|sonnet|haiku|fable/i.test(c.model) || c.model === "";
  const ceiling = declared || (claude ? windowOf(c.model) : ac || WINDOW);
  const fill = t.resident === null || (!declared && !ac && !claude) ? null : Math.round((t.resident / ceiling) * 1000) / 10;
  return {
    ...t, costEq: c.priced === false ? null : Math.round(t.input * W.input + t.cacheRead * W.cacheRead + t.cacheCreate * W.cacheCreate + t.output * W.output),
    ceiling, ceilingFrom: !declared && !claude ? "autocompact" : "window",
    fill: fill !== null && fill > 100 ? null : fill,
  };
}
export const usageOf = (lines: string[], c: { autocompact: string; model: string; window?: string; priced?: boolean }) => finish(tallyOf(lines), c);

function runScript(script: string, env: Record<string, string | undefined>): Promise<Census> {
  return new Promise((ok) => {
    execFile("bash", [script], { env: env as NodeJS.ProcessEnv, timeout: SCRIPT_TIMEOUT_MS, maxBuffer: 4 * 1024 * 1024 }, (err, stdout) => {
      try { if (!err) return ok(JSON.parse(stdout)); } catch { }
      ok({ census: "unavailable", sessions: [] });
    });
  });
}

const SELF_PGREP = /(?:until\s+!\s+|while\s+)pgrep\s+((?:-\w+\s+)*?-\w*f\w*(?:\s+-\w+)*)\s+(?:(?:'\\''|'|\\?")([^'"]*)|(\S+))/g;
export const procRootOf = (env: Record<string, string | undefined>, platform: string = process.platform): string | null =>
  env.CLAUDE_SESSIONS_PROC || (platform === "darwin" ? null : "/proc");
async function selfMatches(pid: number, env: Record<string, string | undefined>, platform?: string): Promise<boolean> {
  const root = procRootOf(env, platform);
  if (!root) return false;
  try {
    const argv = (await readFile(join(root, String(pid), "cmdline"), "utf8")).split("\0").join(" ");
    return [...argv.matchAll(SELF_PGREP)].some((m) => {
      const pat = (m[2] ?? m[3]).replace(/\\+$/, "");
      try { return new RegExp(/-\w*x/.test(m[1]) ? `^(?:${pat})$` : pat, /-\w*i/.test(m[1]) ? "i" : "").test(argv.trim()) !== /-\w*v/.test(m[1]); } catch { return false; }
    });
  } catch { return false; }
}
function startEarly<T>(p: Promise<T>): Promise<T> {
  p.catch(() => undefined);
  return p;
}
function orphanListOf(opts: { script: string; env: Record<string, string | undefined> }): Promise<string | null> {
  const script = opts.env.CONFIG_UI_ORPHAN_LOOPS || join(dirname(opts.script), "../handover/chief-kit/orphan-loops.sh");
  return new Promise<string | null>((ok) => {
    execFile("bash", [script, "--list"], { env: opts.env as NodeJS.ProcessEnv, timeout: 10_000, maxBuffer: 256 * 1024 }, (err, stdout) => ok(err ? null : stdout));
  });
}
const T3_TTL_MS = 15_000;
const T3_WAIT_MS = 2_000;
const T3_SETTLED_KEEP_MS = 24 * 60 * 60 * 1000;
type T3Read = { threads: any[]; owned: { pid: number; thread: string | null }[] };
type T3Cache<T> = Map<string, { at: number; read: T | null }>;
const t3Cache: T3Cache<T3Read> = new Map();
const t3Runs = new Map<string, Promise<void>>();
const t3CountsCache: T3Cache<T3Counts> = new Map();
const t3CountsRuns = new Map<string, Promise<void>>();
function t3Run(script: string, env: Record<string, string | undefined>): Promise<T3Read | null> {
  return new Promise((ok) => {
    execFile("bash", [script], { env: env as NodeJS.ProcessEnv, timeout: 20_000, maxBuffer: 16 * 1024 * 1024 }, (err, stdout) => {
      try {
        const r = err ? null : JSON.parse(stdout);
        ok(r && Array.isArray(r.threads) && Array.isArray(r.owned) ? r : null);
      } catch { ok(null); }
    });
  });
}
async function cachedT3<T>(script: string, env: Record<string, string | undefined>, cache: T3Cache<T>, runs: Map<string, Promise<void>>, read: () => Promise<T | null>, waitMs?: number): Promise<T | null> {
  const ttl = Number(env.HIMMEL_FLEET_T3_TTL_MS) || T3_TTL_MS;
  let hit = cache.get(script);
  if (!hit || Date.now() - hit.at >= ttl) {
    let run = runs.get(script);
    if (!run) {
      run = read().then((read) => { cache.set(script, { at: Date.now(), read }); }).finally(() => { runs.delete(script); });
      runs.set(script, run);
    }
    let t: ReturnType<typeof setTimeout> | undefined;
    await Promise.race([run, new Promise((ok) => { t = setTimeout(ok, waitMs ?? (Number(env.HIMMEL_FLEET_T3_WAIT_MS) || T3_WAIT_MS)); })]);
    clearTimeout(t);
    hit = cache.get(script);
  }
  return hit?.read ?? null;
}
function t3Of(opts: { script: string; env: Record<string, string | undefined> }, waitMs?: number): Promise<T3Read | null> {
  const script = opts.env.CONFIG_UI_T3_THREADS || join(dirname(opts.script), "../t3/thread-list.sh");
  return cachedT3(script, opts.env, t3Cache, t3Runs, () => t3Run(script, opts.env), waitMs);
}
const isCount = (n: unknown): n is number => typeof n === "number" && Number.isSafeInteger(n) && n >= 0;
const isRecord = (r: unknown): r is Record<string, unknown> => !!r && typeof r === "object" && !Array.isArray(r);
const isCountMap = (r: unknown): r is Record<string, number> => isRecord(r) && Object.values(r).every(isCount);
const sumCounts = (r: Record<string, number>) => Object.values(r).reduce((a, n) => a + n, 0);
function countsAgree(r: T3Counts): boolean {
  const grouped = Object.entries(r.byProviderRole);
  if (grouped.length !== Object.keys(r.byProvider).length || sumCounts(r.byProvider) !== r.total) return false;
  const roles = new Map<string, number>();
  for (const [provider, counts] of grouped) {
    if (r.byProvider[provider] !== sumCounts(counts)) return false;
    for (const [role, count] of Object.entries(counts)) roles.set(role, (roles.get(role) ?? 0) + count);
  }
  return roles.size === Object.keys(r.byRole).length && Object.entries(r.byRole).every(([role, count]) => roles.get(role) === count);
}
function t3CountsOf(opts: { script: string; env: Record<string, string | undefined> }): Promise<T3Counts | null> {
  const script = opts.env.CONFIG_UI_T3_COUNTS || join(dirname(opts.script), "../t3/thread-context-table.sh");
  return cachedT3(script, opts.env, t3CountsCache, t3CountsRuns, () => new Promise((ok) => {
    execFile("bash", [script, "--counts"], { env: opts.env as NodeJS.ProcessEnv, timeout: 20_000, maxBuffer: 256 * 1024 }, (err, stdout) => {
      try {
        const r = err ? null : JSON.parse(stdout);
        const counts = r && isCount(r.total) && isCountMap(r.byProvider) && isCountMap(r.byRole) &&
          isRecord(r.byProviderRole) && Object.values(r.byProviderRole).every(isCountMap)
          ? { total: r.total, byProvider: r.byProvider, byRole: r.byRole, byProviderRole: r.byProviderRole as T3Counts["byProviderRole"] } : null;
        ok(counts && countsAgree(counts) ? counts : null);
      } catch { ok(null); }
    });
  }));
}
const T3_STATES = new Set(["running", "waiting", "blocked", "settled"]);
const timeOf = (iso: unknown) => { const at = typeof iso === "string" ? Date.parse(iso) : NaN; return Number.isFinite(at) ? at : null; };
function t3ThreadsOf(read: T3Read | null, now: number, redact: (s: string) => string): T3Thread[] | null {
  if (!read) return null;
  const int = (x: unknown) => (Number.isSafeInteger(x) && (x as number) >= 0 ? (x as number) : 0);
  return read.threads.flatMap((t): T3Thread[] => {
    if (!t || typeof t.threadId !== "string" || !T3_STATES.has(t.state)) return [];
    const updatedAt = timeOf(t.updatedAt);
    if (t.state === "settled" && updatedAt !== null && now - updatedAt > T3_SETTLED_KEEP_MS) return [];
    return [{
      threadId: t.threadId, title: redact(String(t.title ?? "")).slice(0, 120), state: t.state,
      waitingOn: t.state === "waiting" && (t.waitingOn === "thread" || t.waitingOn === "reply") ? t.waitingOn : null,
      provider: typeof t.provider === "string" ? t.provider : null, model: typeof t.model === "string" ? t.model : null,
      createdAt: timeOf(t.createdAt), updatedAt, pullRequests: int(t.pullRequests), backgroundTasks: int(t.backgroundTasks),
      pids: Array.isArray(t.pids) ? t.pids.filter((p: unknown): p is number => Number.isSafeInteger(p)) : [],
    }];
  });
}

export const t3StoreFile = (env: Record<string, string | undefined>) => {
  const home = env.T3CODE_HOME || (env.HOME ? join(env.HOME, ".t3") : "");
  return home ? join(home, "userdata", "statev2.sqlite") : "";
};
export const t3StoreAbsent = (env: Record<string, string | undefined>) => {
  const file = t3StoreFile(env);
  if (!file) return true;
  try { statSync(file); return false; } catch (e) { return (e as NodeJS.ErrnoException).code === "ENOENT"; }
};
const UNSETTLED = `COALESCE(json_extract(t.payload_json, '$.settledOverride'), CASE WHEN json_extract(t.payload_json, '$.settledAt') IS NOT NULL THEN 'settled' END, '') <> 'settled'`;
const IN_PROJECT = `(? IS NULL OR t.project_id IN (SELECT value FROM json_each(?)))`;
const LINEAGE_QUERY = `SELECT t.thread_id AS id, t.title AS title, t.provider_instance_id AS instance, t.created_at AS createdAt, t.updated_at AS updatedAt,
    json_extract(t.payload_json, '$.lineage.parentThreadId') AS parent, json_extract(t.payload_json, '$.modelSelection.model') AS model,
    json_extract(t.payload_json, '$.pullRequests') AS prs, json_extract(t.payload_json, '$.worktreePath') AS worktree,
    (SELECT r.status FROM orchestration_v2_projection_runs r WHERE r.thread_id = t.thread_id ORDER BY r.ordinal DESC LIMIT 1) AS run
  FROM orchestration_v2_projection_threads t
  WHERE t.deleted_at IS NULL AND t.archived_at IS NULL AND ${UNSETTLED} AND ${IN_PROJECT}`;
const COUNTS_QUERY = `SELECT t.title AS title, COALESCE(pth.driver, pth.provider) AS driver,
    COALESCE(pth.provider_instance_id, json_extract(t.payload_json, '$.providerInstanceId'), pth.provider) AS instance,
    COALESCE((SELECT json_extract(l.payload_json, '$.model') FROM orchestration_v2_projection_provider_turns l WHERE l.provider_thread_id = t.active_provider_thread_id ORDER BY l.ordinal DESC LIMIT 1),
             json_extract(t.payload_json, '$.modelSelection.model'), 'unknown') AS model
  FROM orchestration_v2_projection_threads t
  LEFT JOIN orchestration_v2_projection_provider_threads pth ON pth.provider_thread_id = t.active_provider_thread_id
  WHERE t.deleted_at IS NULL AND t.thread_id NOT LIKE 'import:%' AND t.archived_at IS NULL AND ${UNSETTLED} AND ${IN_PROJECT}`;
type LineageRow = { id: string; title: string | null; instance: string | null; createdAt: string | null; updatedAt: string | null; parent: string | null; model: string | null; prs: string | null; worktree: string | null; run: string | null; queue?: T3Node["queue"] };
type CountRow = { title: string | null; driver: string | null; instance: string | null; model: string };
const RUNNING_RUN = new Set(["preparing", "running", "queued", "starting", "active"]), BLOCKED_RUN = new Set(["failed", "error", "blocked"]);

function t3RoleOf(r: { title: string; instance: string; depth: number; kids: boolean }): T3Role {
  if (r.depth === 0 && (r.kids || /chief/i.test(r.instance))) return "chief";
  if (/\b(critic|judge|reviewer?)\b/i.test(r.title)) return "judge";
  if (/maintain/i.test(r.title) || /maintain/i.test(r.instance)) return "maintainer";
  if (r.depth === 1 && (/chief/i.test(r.instance) || /sub-?chief/i.test(r.title))) return "sub-chief";
  return "builder";
}

const WORKER_PROFILES = new Set(["worker-impl", "worker-eval", "worker-docs", "worker-bus", "worker-vm", "worker-e2e"]);
const DRIVER_ROLE: Record<string, string> = { codex: "codex_worker", antigravity: "antigravity_worker", grok: "grok_worker" };
function countRole(r: CountRow, profiles: Set<string>, chiefTitles: Set<string>): string {
  const title = (r.title ?? "").trim(), instance = r.instance ?? "";
  let profile = instance.startsWith("claudeAgent_") ? instance.slice("claudeAgent_".length) : "";
  if (!profiles.has(profile)) profile = "";
  if (/-(chief|console)$/i.test(title) || chiefTitles.has(title) || profile === "chief") return "chief";
  if (/(^|[^a-z0-9])coordinator([^a-z0-9]|$)/i.test(title)) return "coordinator";
  if (r.driver === "claudeAgent") return !r.model.startsWith("claude-haiku-") && WORKER_PROFILES.has(profile) ? "claude_worker" : "claude_standard";
  return (r.driver && Object.hasOwn(DRIVER_ROLE, r.driver) ? DRIVER_ROLE[r.driver] : null) ?? "default";
}
const profileNames = new Map<string, { mtime: number; names: Set<string> }>();
function profilesOf(file: string): Set<string> | null {
  try {
    const mtime = statSync(file).mtimeMs, hit = profileNames.get(file);
    if (hit?.mtime === mtime) return hit.names;
    const names = new Set(Object.keys(JSON.parse(readFileSync(file, "utf8")).profiles ?? {}));
    profileNames.set(file, { mtime, names });
    return names;
  } catch { return null; }
}
function countsOf(db: Database, scope: string | null, env: Record<string, string | undefined>, profilesFile: string): T3Counts | null {
  const profiles = profilesOf(profilesFile);
  if (!profiles) return null;
  try {
    const chiefTitles = new Set((env.HIMMEL_T3_CHIEF_TITLES ?? "Manage T3 Code Sync").split("\n").map((t) => t.trim()).filter(Boolean));
    const counts: T3Counts = { total: 0, byProvider: {}, byRole: {}, byProviderRole: {} };
    for (const r of db.query(COUNTS_QUERY).all(scope, scope) as CountRow[]) {
      const driver = r.driver || "unknown", role = countRole(r, profiles, chiefTitles);
      counts.total++;
      counts.byProvider[driver] = (counts.byProvider[driver] ?? 0) + 1;
      counts.byRole[role] = (counts.byRole[role] ?? 0) + 1;
      const by = (counts.byProviderRole[driver] ??= {});
      by[role] = (by[role] ?? 0) + 1;
    }
    return counts;
  } catch { return null; }
}

const STORE_TTL_MS = 4_000, STORE_BUSY_MS = 3_000, STORE_KEEP = 4;
export type ProviderLinks = {
  bound: { instance: string; thread: string }[];
  natives: { native: string; thread: string }[];
  sessions: { sid: string; thread: string | null }[];
};
const BOUND_QUERY = `SELECT s.provider_instance_id AS instance, b.thread_id AS thread FROM orchestration_v2_projection_provider_sessions s
  JOIN orchestration_v2_projection_provider_session_bindings b ON b.provider_session_id = s.provider_session_id
  WHERE s.status <> 'stopped' AND s.provider_instance_id IS NOT NULL AND b.thread_id IS NOT NULL`;
const NATIVE_QUERY = `SELECT json_extract(p.payload_json, '$.nativeThreadRef.nativeId') AS native,
    CASE WHEN p.thread_id LIKE 'thread:subagent:%' THEN COALESCE(up.thread_id, p.thread_id) ELSE p.thread_id END AS thread
  FROM orchestration_v2_projection_provider_threads p
  LEFT JOIN orchestration_v2_projection_provider_threads up ON up.provider_thread_id = json_extract(p.payload_json, '$.forkedFrom.providerThreadId')
  WHERE p.driver = 'codex' AND p.thread_id IS NOT NULL`;
const SESSION_QUERY = `SELECT sid, CASE WHEN COUNT(DISTINCT thread_id) = 1 THEN MIN(thread_id) END AS thread
  FROM (SELECT json_extract(payload_json, '$.nativeThreadRef.nativeId') AS sid, thread_id
    FROM orchestration_v2_projection_provider_threads
    WHERE driver = 'claudeAgent' AND thread_id IS NOT NULL AND sid <> '' LIMIT -1) GROUP BY sid`;
function linksOf(db: Database): ProviderLinks {
  const all = <T>(sql: string): T[] => { try { return db.query(sql).all() as T[]; } catch { return []; } };
  return { bound: all(BOUND_QUERY), natives: all(NATIVE_QUERY), sessions: all(SESSION_QUERY) };
}
const OF_THESE = "thread_id IN (SELECT value FROM json_each(?))";
const ASKS = ["secret_request", "link_request", "handoff_request", "feedback_request", "user_input_request", "approval_request"];
const QUESTIONS_QUERY = `SELECT thread_id AS id FROM orchestration_v2_projection_runtime_requests WHERE status = 'pending' AND kind NOT IN ('dynamic_tool_call', 'auth_refresh') AND ${OF_THESE}`;
const LATER_RUN = "SELECT 1 FROM orchestration_v2_projection_runs own JOIN orchestration_v2_projection_runs later ON later.thread_id = own.thread_id AND later.ordinal > own.ordinal AND later.status = 'completed' WHERE own.run_id =";
const ITEMS_QUERY = `SELECT thread_id AS id, type, payload_json AS payload, EXISTS (${LATER_RUN} i.run_id) AS earlier FROM orchestration_v2_projection_turn_items i WHERE status IN ('pending', 'running', 'waiting') AND ${OF_THESE}
  AND COALESCE(run_id, '') NOT IN (SELECT run_id FROM orchestration_v2_projection_runs WHERE status = 'rolled_back')`;
const TASKS_QUERY = `SELECT p.thread_id AS id, json_extract(p.payload_json, '$.pendingBackgroundTasks') AS tasks FROM orchestration_v2_projection_provider_threads p
  JOIN orchestration_v2_projection_threads t ON t.thread_id = p.thread_id
  WHERE p.${OF_THESE} AND (t.active_provider_thread_id IS NULL OR t.active_provider_thread_id = p.provider_thread_id)`;
type Waits = { of: Map<string, string>; unread: Set<string>; blind: boolean };
function waitsOf(db: Database, ids: string): Waits {
  const of = new Map<string, string>(), unread = new Set<string>();
  let blind = false;
  const all = <T>(sql: string): T[] => { try { return db.query(sql).all(ids) as T[]; } catch { blind = true; return []; } };
  const parsed = (s: string | null): any => { try { return JSON.parse(s ?? "null"); } catch { blind = true; return null; } };
  const set = (id: string, what: string) => { if (!of.has(id)) of.set(id, what); };
  const items = all<{ id: string; type: string; payload: string; earlier: number }>(ITEMS_QUERY);
  for (const q of all<{ id: string }>(QUESTIONS_QUERY)) set(q.id, "answer");
  for (const i of items) if (ASKS.includes(i.type) && !i.earlier) set(i.id, "answer");
  for (const i of items) {
    const p = parsed(i.payload) ?? {};
    if (i.type === "subagent") set(i.id, "subagent");
    else if (i.type === "command_execution") set(i.id, p.monitor === true ? "monitor" : "command");
    else if (i.type === "dynamic_tool" && p.input?.persistent !== true) set(i.id, "background task");
  }
  for (const r of all<{ id: string; tasks: string | null }>(TASKS_QUERY)) {
    let list: unknown;
    try { list = JSON.parse(r.tasks ?? "[]") ?? []; } catch { list = null; }
    if (!Array.isArray(list)) unread.add(r.id);
    else for (const t of list) set(r.id, String(t?.kind ?? "background_task").replaceAll("_", " "));
  }
  return { of, unread, blind };
}
type StoreRead = { rows: LineageRow[]; counts: T3Counts | null; links: ProviderLinks; waits: Waits };
type Store = { db: Database; ino: number; at: number; version: number | null; read: StoreRead | null; reads: number };
const stores = new Map<string, Store>();
function dropStore(file: string) {
  try { stores.get(file)?.db.close(); } catch { }
  stores.delete(file);
}
export function closeT3Stores(): void { for (const f of [...stores.keys()]) dropStore(f); }
export function t3StoreStats(file: string): { inTransaction: boolean; reads: number; version: number | null } | null {
  const s = stores.get(file);
  return s ? { inTransaction: s.db.inTransaction, reads: s.reads, version: s.version } : null;
}
const projectOf = (opts: { script: string; env: Record<string, string | undefined> }) => {
  const root = join(dirname(opts.script), "../..");
  try { return opts.env.T3_SEND_PROJECT || realpathSync(root); } catch { return root; }
};
function projectScope(db: Database, project: string): string | null {
  if (!project || !db.query("SELECT 1 FROM sqlite_master WHERE name = 'projection_projects'").get()) return null;
  const ids = (db.query("SELECT project_id FROM projection_projects WHERE deleted_at IS NULL AND workspace_root = ?").all(project) as { project_id: string }[]).map((r) => r.project_id);
  if (!ids.length) throw new Error("no project matches");
  return JSON.stringify(ids);
}
function lineageOf(db: Database, scope: string | null) {
  const rows = db.query(LINEAGE_QUERY).all(scope, scope) as LineageRow[];
  try {
    const queued = db.query(`SELECT thread_id, count(*) AS n, min(requested_at) AS oldest
      FROM orchestration_v2_projection_runs
      WHERE thread_id IN (SELECT value FROM json_each(?)) AND status = 'queued'
      GROUP BY thread_id`).all(JSON.stringify(rows.map((r) => r.id))) as { thread_id: string; n: number; oldest: string }[];
    const byId = new Map(queued.map((r) => [r.thread_id, r]));
    for (const row of rows) {
      const q = byId.get(row.id);
      row.queue = { count: q?.n ?? 0, oldest: timeOf(q?.oldest) };
    }
  } catch {
    for (const row of rows) row.queue = null;
  }
  return rows;
}

function t3StoreOf(opts: { script: string; env: Record<string, string | undefined> }): StoreRead | null {
  const file = t3StoreFile(opts.env);
  if (!file) return null;
  let ino = 0;
  try { ino = statSync(file).ino; } catch { dropStore(file); return null; }
  const ttl = opts.env.HIMMEL_FLEET_T3_DB_TTL_MS === undefined ? STORE_TTL_MS : Number(opts.env.HIMMEL_FLEET_T3_DB_TTL_MS) || 0;
  let s = stores.get(file);
  if (s && s.ino !== ino) { dropStore(file); s = undefined; }
  try {
    if (!s) {
      const db = openReadOnly(Database, file) as Database;
      db.exec(`PRAGMA busy_timeout = ${STORE_BUSY_MS}; PRAGMA temp_store = MEMORY`);
      s = { db, ino, at: 0, version: null, read: null, reads: 0 };
      stores.set(file, s);
      while (stores.size > STORE_KEEP) dropStore(stores.keys().next().value!);
    }
    if (s.read && Date.now() - s.at < ttl) return s.read;
    const db = s.db;
    db.exec("BEGIN");
    try {
      const version = (db.query("PRAGMA data_version").get() as { data_version: number }).data_version;
      if (!s.read || version !== s.version) {
        const scope = projectScope(db, projectOf(opts));
        const rows = lineageOf(db, scope);
        s.read = { rows, counts: countsOf(db, scope, opts.env, join(dirname(opts.script), "../lanes/plugin-profiles.json")), links: linksOf(db), waits: waitsOf(db, JSON.stringify(rows.map((r) => r.id))) };
        s.version = version;
        s.reads++;
      }
      s.at = Date.now();
      return s.read;
    } finally {
      try { db.exec("COMMIT"); } catch { try { db.exec("ROLLBACK"); } catch { } }
    }
  } catch { dropStore(file); return null; }
}

const awaited = (p: any) => !!p?.watch && p.source !== "stack-dismissed" && (p.watch.checksPending !== false || p.watch.until === "merged" || p.snapshot?.state === "merged");
function waitsOnPrs(list: any[]): string | undefined {
  const open = list.filter((p) => p?.snapshot?.state === "open"), at = (checks: string, ready = false) => open.some((p) => Number.isSafeInteger(p.number) && p.snapshot.checksState === checks && (!ready || p.snapshot.isDraft === false));
  return at("passing", true) ? "GO" : at("pending") ? "CI" : open.length ? "unknown" : undefined;
}
function stateOfRun(id: string, run: string, prs: any[], waits: Waits): Pick<T3Node, "state" | "waits"> {
  if (RUNNING_RUN.has(run)) return waits.of.get(id) === "answer" ? { state: "waiting", waits: "answer" } : { state: "running" };
  if (BLOCKED_RUN.has(run)) return { state: "blocked" };
  const on = waits.of.get(id) ?? (prs.some(awaited) ? "monitor" : waitsOnPrs(prs) ?? (waits.blind || waits.unread.has(id) || run === "waiting" ? "unknown" : undefined));
  return on ? { state: "waiting", waits: on } : { state: "finished" };
}

export type ActiveChief = { id: string; threadId: string | null; doc: string | null; registeredAt: number | null };

export function readActiveChief(env: Record<string, string | undefined>): ActiveChief | null {
  const dir = env.CP_STATE_DIR || (env.HOME ? join(env.HOME, ".himmel", "state", "cp") : "");
  if (!dir) return null;
  try {
    const reg = JSON.parse(readFileSync(join(dir, "chief-target.json"), "utf8"));
    if (!reg || reg.v !== 1 || !reg.chiefs || typeof reg.chiefs !== "object") return null;
    const at = (e: Record<string, unknown>) => { const t = Date.parse(String(e.registered_at ?? "")); return Number.isFinite(t) ? t : null; };
    const top = Object.entries(reg.chiefs as Record<string, Record<string, unknown>>)
      .filter(([, e]) => e && typeof e === "object" && e.state === "active")
      .sort(([, a], [, b]) => Number(b.primary === true) - Number(a.primary === true) || (at(b) ?? 0) - (at(a) ?? 0))[0];
    if (!top) return null;
    const [id, e] = top;
    return {
      id,
      threadId: typeof e.threadId === "string" && e.threadId ? e.threadId : null,
      doc: typeof e.doc === "string" && e.doc ? basename(e.doc).replace(/\.md$/, "") : null,
      registeredAt: at(e),
    };
  } catch { return null; }
}

function t3TreeOf({ rows, waits }: StoreRead, env: Record<string, string | undefined>, redact: (s: string) => string): T3Tree | null {
  try {
    const ids = new Set(rows.map((r) => r.id));
    const parentOf = new Map(rows.map((r) => [r.id, r.parent && ids.has(r.parent) && r.parent !== r.id ? r.parent : null]));
    const parents = new Set([...parentOf.values()].filter((p): p is string => p !== null));
    const depthOf = (id: string) => { let d = 0; for (let p = parentOf.get(id), n = 0; p && n < 16; p = parentOf.get(p), n++) d++; return d; };
    const chief = readActiveChief(env);
    const chiefThread = chief?.threadId && ids.has(chief.threadId) ? chief.threadId : null;
    const within = (id: string) => { for (let p: string | null | undefined = id, n = 0; p && n < 16; p = parentOf.get(p), n++) if (p === chiefThread) return true; return false; };
    const roleDepth = (id: string) => chiefThread && within(id) ? depthOf(id) - depthOf(chiefThread) : depthOf(id);
    const nodes = rows.map((r): T3Node => {
      let prs: T3Node["prs"] = [], links: any[] = [];
      try {
        const list = r.prs == null ? [] : JSON.parse(String(r.prs));
        if (!Array.isArray(list)) waits.unread.add(r.id);
        links = Array.isArray(list) ? list : [];
        prs = Array.isArray(list) ? list.flatMap((p: any) => Number.isSafeInteger(p?.number) ? [{ number: p.number as number, url: typeof p.url === "string" && p.url.startsWith("https://") ? p.url : null, open: p.snapshot?.state === "open" }] : []) : [];
      } catch { waits.unread.add(r.id); }
      const title = redact(String(r.title ?? "")).slice(0, 120), instance = r.instance ?? "";
      return {
        threadId: r.id, parent: parentOf.get(r.id) ?? null, title, instance: r.instance, model: typeof r.model === "string" && r.model ? r.model : null,
        queue: r.queue,
        role: r.id === chiefThread ? "chief" : t3RoleOf({ title, instance, depth: roleDepth(r.id), kids: parents.has(r.id) }),
        ...stateOfRun(r.id, r.run ?? "", links, waits),
        createdAt: timeOf(r.createdAt), updatedAt: timeOf(r.updatedAt), ticket: /\b([A-Z][A-Z0-9]+-\d+)\b/.exec(title)?.[1] ?? null, prs,
      };
    });
    return { chief: chief ? { id: chief.id, threadId: chief.threadId, doc: chief.doc } : null, nodes };
  } catch { return null; }
}

export function readT3Tree(opts: { script: string; env: Record<string, string | undefined>; redact: (s: string) => string }): T3Tree | null {
  const store = t3StoreOf(opts);
  return store ? t3TreeOf(store, opts.env, opts.redact) : null;
}

export function t3Nodes(opts: { script: string; env: Record<string, string | undefined> }, redact: (s: string) => string): T3Node[] | null {
  const read = t3StoreOf(opts);
  return read ? t3TreeOf(read, opts.env, redact)?.nodes ?? null : null;
}

/** For one ticket: each thread's Claude session id, and when the last thread whose title names the ticket ended a run, settled threads too. */
export function t3TicketRuns(opts: { script: string; env: Record<string, string | undefined> }, key: string, threads: string[]): { runs: Map<string, string>; since: number | null } | null {
  if (!t3StoreOf(opts)) return null;
  const db = stores.get(t3StoreFile(opts.env))!.db, scope = projectScope(db, projectOf(opts));
  const bound = db.query(`SELECT t.thread_id AS id, json_extract(p.payload_json, '$.nativeThreadRef.nativeId') AS run
    FROM orchestration_v2_projection_threads t JOIN orchestration_v2_projection_provider_threads p ON p.provider_thread_id = t.active_provider_thread_id
    WHERE p.driver = 'claudeAgent' AND t.thread_id IN (SELECT value FROM json_each(?))`).all(JSON.stringify(threads)) as { id: string; run: string | null }[];
  const ended = db.query(`SELECT t.title AS title, MAX(r.completed_at) AS at FROM orchestration_v2_projection_threads t
    JOIN orchestration_v2_projection_runs r ON r.thread_id = t.thread_id
    WHERE t.deleted_at IS NULL AND instr(t.title, ?) > 0 AND ${IN_PROJECT} GROUP BY t.thread_id`).all(key, scope, scope) as { title: string; at: string | null }[];
  const named = new RegExp(`\\b${key}\\b`), ends = ended.filter((r) => named.test(r.title)).map((r) => timeOf(r.at)).filter((t): t is number => t !== null);
  return { runs: new Map(bound.flatMap((r) => (r.run ? [[r.id, r.run] as const] : []))), since: ends.length ? Math.max(...ends) : null };
}

export type T3Result = { id: string; title: string; started: number; ended: number; result: string };
/** What delegated threads of this project answered that last changed in this time: the start and the end of each answer. */
export function t3Results(opts: { script: string; env: Record<string, string | undefined> }, from: string, to: string): T3Result[] | null {
  if (!t3StoreOf(opts)) return null;
  const db = stores.get(t3StoreFile(opts.env))!.db, scope = projectScope(db, projectOf(opts));
  if (!scope) return null;
  const rows = db.query(`SELECT s.subagent_id AS id, t.title AS title, s.started_at AS started, s.completed_at AS ended, json_extract(s.payload_json, '$.result') AS result
    FROM orchestration_v2_projection_threads t JOIN orchestration_v2_projection_subagents s ON s.child_thread_id = t.thread_id
    WHERE t.project_id IN (SELECT value FROM json_each(?)) AND t.updated_at > ? AND t.updated_at <= ? AND s.status = 'completed'`).all(scope, from, to) as { id: string; title: string | null; started: string; ended: string; result: string | null }[];
  return rows.flatMap((r) => {
    const started = timeOf(r.started), ended = timeOf(r.ended);
    return started === null || ended === null || !r.result ? [] : [{ id: r.id, title: r.title ?? "", started, ended, result: r.result.length > 900 ? `${r.result.slice(0, 600)}\n${r.result.slice(-300)}` : r.result }];
  });
}

export async function t3Owners(opts: { script: string; env: Record<string, string | undefined> } & OwnedSeams, redact: (s: string) => string): Promise<Pick<Fleet, "t3Tree" | "t3Threads">> {
  const store = t3StoreOf(opts);
  const tree = store ? t3TreeOf(store, opts.env, redact) : null;
  return { t3Tree: tree, t3Threads: store && tree ? t3ThreadsOfTree(tree, await ownedOf(opts, store)) : null };
}

const pidsOf = (owned: OwnedPid[]) => {
  const shared = owned.filter((o) => o.shared).map((o) => o.pid);
  return { pids: owned.map((o) => o.pid), ...(shared.length ? { sharedPids: shared } : {}) };
};

function t3ThreadsOfTree(tree: T3Tree, read: T3Read | null): T3Thread[] {
  return tree.nodes.map((n) => ({
    threadId: n.threadId, title: n.title, state: n.state, waitingOn: null, provider: n.instance, model: n.model, createdAt: n.createdAt, updatedAt: n.updatedAt,
    pullRequests: n.prs.length, backgroundTasks: 0, ...pidsOf((read?.owned ?? []).filter((o) => o.thread === n.threadId)),
  }));
}

export type FsLike = { read(path: string): Promise<string>; list(path: string): Promise<string[]>; link(path: string): Promise<string>; mtime(path: string): Promise<number>; tail?: TailSeam };
export const realFs: FsLike = {
  read: (p) => readFile(p, "utf8"), list: (p) => readdir(p), link: (p) => readlink(p), mtime: (p) => stat(p).then((s) => s.mtimeMs), tail: realTail,
};
export type OwnedDeps = {
  platform: string; fs: FsLike; run: (cmd: string, args: string[]) => Promise<string | null>;
  proc: string; userdata: string; appSlice: string;
};
export type OwnedThread = { id: string; worktree: string | null };
export type OwnedPid = { pid: number; thread: string | null; shared?: boolean };
export const runCmd = (cmd: string, args: string[]) => new Promise<string | null>((ok) => {
  execFile(cmd, args, { timeout: 5_000, maxBuffer: 8 * 1024 * 1024 }, (err, stdout) => ok(err && (err.killed || err.signal || typeof err.code === "string") ? null : stdout || (err ? null : "")));
});
function ownedDepsOf(env: Record<string, string | undefined>): OwnedDeps {
  const uid = process.getuid?.() ?? 0, store = t3StoreFile(env);
  return {
    platform: process.platform, fs: realFs, run: runCmd, proc: env.T3_PROC || "/proc",
    userdata: env.T3_USERDATA || (store ? dirname(store) : ""),
    appSlice: env.T3_CGROUP_APP_SLICE || `/sys/fs/cgroup/user.slice/user-${uid}.slice/user@${uid}.service/app.slice`,
  };
}

const posInt = (x: unknown): number | null => {
  const n = typeof x === "number" ? x : typeof x === "string" && /^\d+$/.test(x) ? Number(x) : NaN;
  return Number.isSafeInteger(n) && n > 0 ? n : null;
};
const jqUri = (s: string) => [...Buffer.from(s)].map((b) => (/[A-Za-z0-9\-_.~]/.test(String.fromCharCode(b)) ? String.fromCharCode(b) : "%" + b.toString(16).toUpperCase().padStart(2, "0"))).join("");

const SESSION_MISS_MS = 60_000, SESSION_LOGS = 24, LOG_LINES_KEPT = 4000;
const sessions = new Map<string, { at: number; thread: string | null }>();
const logTails = new Map<string, { st: TailState; lines: string[]; trimmed: boolean }>();
function ownershipMarkers(line: string): string {
  const ids = line.match(/"sessionId":"[0-9A-Za-z-]+"/g) ?? [];
  const threads = line.match(/:thread:[A-Za-z0-9%_.~-]*(?=:)/g) ?? [];
  return [...ids, ...threads.map((t) => t + ":")].join(" ");
}

async function olderOwnership(file: string, needle: string, tail: TailSeam): Promise<string | undefined> {
  const st = newTail();
  for (;;) {
    const got = await tailRead(file, st, tail);
    if (!got) return;
    const match = got.lines.find((l) => l.includes(needle) && l.includes(":thread:"));
    if (match) return match;
    if (!got.more) {
      const last = Buffer.concat(st.partial).toString();
      return last.includes(needle) && last.includes(":thread:") ? last : undefined;
    }
  }
}
async function sessionThread(deps: OwnedDeps, sid: string, bare: OwnedThread[]): Promise<string | null> {
  const key = `${deps.userdata}\0${sid}\0${bare.map((t) => t.id).sort().join(",")}`, hit = sessions.get(key);
  if (hit && (hit.thread || Date.now() - hit.at < SESSION_MISS_MS)) return hit.thread;
  let found: string | null = null;
  const dir = join(deps.userdata, "logs", "provider");
  const names = (await deps.fs.list(dir).catch(() => [] as string[])).filter((n) => /^events\..+\.log$/.test(n));
  const dated = await Promise.all(names.map(async (n) => ({ n, at: await deps.fs.mtime(join(dir, n)).catch(() => 0) })));
  const needle = `"sessionId":"${sid}"`;
  for (const { n } of dated.sort((a, b) => b.at - a.at).slice(0, SESSION_LOGS)) {
    const file = join(dir, n);
    let line: string | undefined;
    if (deps.fs.tail) {
      let t = logTails.get(file);
      if (!t) logTails.set(file, t = { st: newTail(), lines: [], trimmed: false });
      let got: TailRead | null;
      do {
        got = await tailRead(file, t.st, deps.fs.tail);
        if (!got) break;
        if (got.reset) { t.lines = []; t.trimmed = false; }
        for (const l of got.lines) if (l.includes(`"sessionId":"`) && l.includes(":thread:")) t.lines.push(ownershipMarkers(l));
        if (t.lines.length > LOG_LINES_KEPT) { t.lines.splice(0, t.lines.length - LOG_LINES_KEPT); t.trimmed = true; }
      } while (got.more);
      if (!got) { logTails.delete(file); continue; }
      line = t.lines.find((l) => l.includes(needle));
      if (!line && !t.trimmed) continue;
      if (!line && t.st.offset > PIECE_BYTES) {
        line = await olderOwnership(file, needle, deps.fs.tail);
        if (!line) continue;
      }
    }
    if (!line) {
      let text = "";
      try { text = await deps.fs.read(file); } catch { continue; }
      line = text.split("\n").find((l) => l.includes(needle) && l.includes(":thread:"));
    }
    if (!line) continue;
    found = bare.find((t) => line.includes(`:thread:${jqUri(t.id)}:`))?.id ?? null;
    if (found) break;
  }
  if (logTails.size > 64) for (const k of [...logTails.keys()].slice(0, logTails.size - 64)) logTails.delete(k);
  sessions.set(key, { at: Date.now(), thread: found });
  return found;
}

type RegistryFile = { owner: { pid: number; start: string }; processes: { pid: number; start: string; thread: string | null }[] };
async function registryOf(deps: OwnedDeps): Promise<RegistryFile[]> {
  const out: RegistryFile[] = [];
  const dir = join(deps.userdata, "provider-processes");
  for (const name of (await deps.fs.list(dir).catch(() => [] as string[])).filter((n) => n.endsWith(".json")).sort()) {
    let rec: any;
    try { rec = JSON.parse(await deps.fs.read(join(dir, name))); } catch { continue; }
    const owner = posInt(rec?.owner?.pid);
    if (owner === null || typeof rec.owner.startTime !== "string") continue;
    const processes: RegistryFile["processes"] = [];
    for (const p of Array.isArray(rec.processes) ? rec.processes : []) {
      const pid = posInt(p?.pid);
      if (pid === null || typeof p.startTime !== "string") continue;
      processes.push({ pid, start: p.startTime, thread: typeof p.threadId === "string" && p.threadId && !/[\s=]/.test(p.threadId) ? p.threadId : null });
    }
    out.push({ owner: { pid: owner, start: rec.owner.startTime }, processes });
  }
  return out;
}

type AgentScope = { name: string; members: number[] };
async function cgroupScopes(deps: OwnedDeps): Promise<AgentScope[]> {
  const scopes: AgentScope[] = [];
  const walk = async (dir: string, agents: boolean, depth: number): Promise<void> => {
    for (const n of await deps.fs.list(dir).catch(() => [] as string[])) {
      if (agents && /^t3code-(?:claude|acp|codex)-[^/]+\.scope$/.test(n)) {
        const raw = await deps.fs.read(join(dir, n, "cgroup.procs")).catch(() => "");
        scopes.push({ name: n, members: raw.split("\n").flatMap((l) => (/^\d+$/.test(l.trim()) ? [Number(l.trim())] : [])) });
      } else if (depth < 4 && /^app-t3code[^/]*\.slice$/.test(n)) await walk(join(dir, n), agents || n.startsWith("app-t3code-agents"), depth + 1);
    }
  };
  await walk(deps.appSlice, false, 0);
  return scopes;
}

type Proc = { ppid: number; start: string; cmd: string[] };
const LOADED_THREAD = /\/thread-writer-locks\/([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})\.lock$/;
async function loadedNatives(deps: OwnedDeps, pids: number[]): Promise<Set<string>> {
  const out = new Set<string>();
  for (const pid of pids) {
    const dir = join(deps.proc, String(pid), "fd");
    await mapLimit(await deps.fs.list(dir).catch(() => [] as string[]), 32, async (fd) => {
      const id = LOADED_THREAD.exec(await deps.fs.link(join(dir, fd)).catch(() => ""))?.[1];
      if (id) out.add(id);
    });
  }
  return out;
}

function sessionIdOf(argv: string[]): string {
  for (const flag of ["--session-id", "--resume"]) {
    const i = argv.findIndex((a) => a === flag || a.startsWith(flag + "="));
    if (i < 0) continue;
    const id = argv[i] === flag ? argv[i + 1] ?? "" : argv[i].slice(flag.length + 1);
    if (/^[0-9A-Za-z][0-9A-Za-z-]*$/.test(id)) return id;
  }
  return "";
}

export async function ownedPids(deps: OwnedDeps, threads: OwnedThread[], links: ProviderLinks = { bound: [], natives: [], sessions: [] }): Promise<OwnedPid[]> {
  const linux = deps.platform !== "darwin";
  const reg = await registryOf(deps);
  const bare = threads.filter((t) => !t.worktree);

  const table = new Map<number, Proc>();
  const lookups = new Map<number, Promise<Proc | null>>();
  let boot = "";
  if (linux) boot = (await deps.fs.read(join(deps.proc, "sys/kernel/random/boot_id")).catch(() => "")).trim();
  else {
    const listing = await deps.run("ps", ["-axo", "pid=,ppid=,command="]);
    if (listing === null) throw new Error("ps unavailable");
    for (const l of listing.split("\n")) {
      const m = /^\s*(\d+)\s+(\d+)\s+(.*)$/.exec(l);
      if (m) table.set(Number(m[1]), { ppid: Number(m[2]), start: "", cmd: m[3].split(/\s+/) });
    }
  }
  const procOf = (pid: number): Promise<Proc | null> => {
    if (!linux) return Promise.resolve(table.get(pid) ?? null);
    let p = lookups.get(pid);
    if (!p) {
      p = deps.fs.read(join(deps.proc, String(pid), "stat")).then((line) => {
        const at = line.lastIndexOf(") ");
        const rest = at < 0 ? [] : line.slice(at + 2).trim().split(" ");
        return rest.length > 19 ? { ppid: Number(rest[1]), start: rest[19], cmd: [] } : null;
      }, () => null);
      lookups.set(pid, p);
    }
    return p;
  };
  const same = async (pid: number, stamp: string) => {
    const p = await procOf(pid);
    return !!p && (linux ? !!boot && !!p.start && stamp === `${boot}:${p.start}` : true);
  };

  const roots = new Set<number>(), tags = new Map<number, string>();
  for (const f of reg) {
    if (!(await same(f.owner.pid, f.owner.start))) continue;
    for (const p of f.processes) if (await same(p.pid, p.start)) { roots.add(p.pid); if (p.thread) tags.set(p.pid, p.thread); }
  }

  const scopes = linux ? await cgroupScopes(deps) : [];
  const owned = new Map<number, number>();
  scopes.forEach(({ members }, i) => { for (const pid of members) owned.set(pid, i); });
  const outside = [...roots].filter((pid) => !owned.has(pid));
  for (const pid of outside) owned.set(pid, -1);
  if (outside.length) {
    const kids = new Map<number, number[]>();
    if (linux) {
      const pids = (await deps.fs.list(deps.proc).catch(() => [] as string[])).flatMap((n) => (/^\d+$/.test(n) ? [Number(n)] : []));
      await mapLimit(pids, 64, async (pid) => { const p = await procOf(pid); if (p) kids.set(p.ppid, [...(kids.get(p.ppid) ?? []), pid]); });
    } else for (const [pid, p] of table) kids.set(p.ppid, [...(kids.get(p.ppid) ?? []), pid]);
    const queue = [...outside];
    for (let pid = queue.shift(); pid !== undefined; pid = queue.shift()) {
      for (const kid of kids.get(pid) ?? []) if (!owned.has(kid)) { owned.set(kid, -1); queue.push(kid); }
    }
  }

  const cwds = new Map<number, string>();
  if (linux) await mapLimit([...owned.keys()], 32, async (pid) => { const c = await deps.fs.link(join(deps.proc, String(pid), "cwd")).catch(() => ""); if (c) cwds.set(pid, c); });
  else if (owned.size) {
    let cur = 0;
    for (const l of (await deps.run("lsof", ["-a", "-d", "cwd", "-Fpn", "-p", [...owned.keys()].join(",")]) ?? "").split("\n")) {
      if (l.startsWith("p")) cur = Number(l.slice(1));
      else if (l.startsWith("n") && cur) cwds.set(cur, l.slice(1));
    }
  }
  const ancestors = async (pid: number): Promise<number[]> => {
    const out: number[] = [];
    for (let cur: number | undefined = pid, n = 0; cur && n < 64; n++) { out.push(cur); cur = (await procOf(cur))?.ppid; }
    return out;
  };
  const argvOf = async (pid: number): Promise<string[]> =>
    linux ? (await deps.fs.read(join(deps.proc, String(pid), "cmdline")).catch(() => "")).split("\0") : table.get(pid)?.cmd ?? [];
  const own = new Map<number, string | null>();
  const sessionLookups = new Map<string, Promise<string | null>>();
  const sessionOwners = new Map(links.sessions.map(({ sid, thread }) => [sid, thread]));
  const bareIds = new Set(bare.map((t) => t.id));
  await mapLimit([...owned.keys()], 16, async (pid) => {
    const chain = await ancestors(pid);
    let thread: string | null = null;
    for (const cur of chain) if (tags.has(cur)) { thread = tags.get(cur)!; break; }
    const cwd = cwds.get(pid);
    if (!thread && cwd) {
      const hits = threads.filter((t) => t.worktree === cwd);
      if (hits.length === 1) thread = hits[0].id;
    }
    if (!thread && bare.length) {
      for (const cur of chain) {
        const sid = sessionIdOf(await argvOf(cur));
        if (!sid) continue;
        const owner = sessionOwners.get(sid);
        if (owner !== undefined) {
          if (owner && bareIds.has(owner)) thread = owner;
          break;
        }
        let lookup = sessionLookups.get(sid);
        if (!lookup) {
          lookup = sessionThread(deps, sid, bare);
          sessionLookups.set(sid, lookup);
        }
        thread = await lookup;
        if (thread) break;
      }
    }
    own.set(pid, thread);
  });
  const byScope = new Map<number, Set<string>>();
  for (const [pid, scope] of owned) {
    const t = own.get(pid);
    if (scope >= 0 && t) byScope.set(scope, (byScope.get(scope) ?? new Set()).add(t));
  }
  const instanceOf = new Map(links.bound.map((b) => [createHash("sha256").update(b.instance).digest("hex"), b.instance]));
  const acpInstance = await Promise.all(scopes.map(async ({ name, members }) => {
    if (!name.startsWith("t3code-acp-")) return null;
    for (const pid of members) {
      const argv = await argvOf(pid), at = argv.indexOf("--gemini-dir");
      const found = at < 0 ? undefined : instanceOf.get(basename(argv[at + 1] ?? ""));
      if (found) return found;
    }
    return null;
  }));
  const threadOfNative = new Map(links.natives.map((n) => [n.native, n.thread]));
  const listed = new Set(threads.map((t) => t.id));
  const linked = await Promise.all(scopes.map(async ({ name, members }, i): Promise<Set<string> | null> => {
    const tagged = members.flatMap((pid) => tags.get(pid) ?? []);
    if (name.startsWith("t3code-codex-")) return new Set([...tagged, ...[...await loadedNatives(deps, members)].map((id) => threadOfNative.get(id) ?? `native:${id}`)]);
    const instance = acpInstance[i];
    if (!instance || acpInstance.filter((x) => x === instance).length !== 1) return null;
    return new Set([...tagged, ...links.bound.filter((b) => b.instance === instance).map((b) => b.thread)]);
  }));
  return [...owned.keys()].sort((a, b) => a - b).flatMap((pid): OwnedPid[] => {
    const scope = owned.get(pid)!, set = linked[scope];
    if (set) {
      const mine = [...set].filter((t) => listed.has(t));
      return mine.length ? mine.map((thread) => ({ pid, thread, ...(set.size > 1 ? { shared: true } : {}) })) : [{ pid, thread: null }];
    }
    const siblings = byScope.get(scope);
    return [{ pid, thread: own.get(pid) ?? (siblings?.size === 1 ? [...siblings][0] : null) }];
  });
}

const OWNED_TTL_MS = 4_000;
const ownedCache = new Map<string, { at: number; rows: StoreRead; value: OwnedPid[] }>();
type OwnedSeams = { platform?: string; fsx?: FsLike; run?: OwnedDeps["run"] };
async function ownedOf(opts: { env: Record<string, string | undefined> } & OwnedSeams, store: StoreRead): Promise<T3Read> {
  const deps = { ...ownedDepsOf(opts.env), ...(opts.platform ? { platform: opts.platform } : {}), ...(opts.fsx ? { fs: opts.fsx } : {}), ...(opts.run ? { run: opts.run } : {}) };
  const ttl = opts.env.HIMMEL_FLEET_T3_DB_TTL_MS === undefined ? OWNED_TTL_MS : Number(opts.env.HIMMEL_FLEET_T3_DB_TTL_MS) || 0;
  const key = `${deps.userdata}\0${deps.platform}\0${deps.proc}\0${deps.appSlice}`, hit = ownedCache.get(key);
  if (hit && hit.rows === store && Date.now() - hit.at < ttl) return { threads: [], owned: hit.value };
  let value: OwnedPid[] = hit?.value ?? [];
  try { value = await ownedPids(deps, store.rows.map((r) => ({ id: r.id, worktree: r.worktree || null })), store.links); } catch { }
  ownedCache.set(key, { at: Date.now(), rows: store, value });
  return { threads: [], owned: value };
}

type OwnerNames = { sessions: Map<number, string>; threads: Map<string, string> };
function ownerNamesOf(threads: T3Thread[] | null, sessions: Pick<FleetRow, "pid" | "name">[]): OwnerNames {
  return {
    sessions: new Map(sessions.flatMap((r): [number, string][] => (r.pid === null || r.name === "orphan" ? [] : [[r.pid, r.name]]))),
    threads: new Map((threads ?? []).flatMap((t): [string, string][] => (t.title === "orphan" ? [] : [[t.threadId, t.title]]))),
  };
}

const orphanStarts = new WeakMap<object, Map<number, number>>();
function startedAtOf(env: object, pid: number, ageMin: number, now: number): number {
  const known = orphanStarts.get(env) ?? new Map<number, number>();
  orphanStarts.set(env, known);
  const at = now - ageMin * 60_000, seen = known.get(pid);
  if (seen !== undefined && Math.abs(seen - at) < 90_000) return seen;
  known.set(pid, at);
  return at;
}
async function processOrphansOf(opts: { script: string; env: Record<string, string | undefined>; platform?: string; now: number }, names: OwnerNames = ownerNamesOf(null, []), listing: Promise<string | null> = orphanListOf(opts), owned: Map<number, string | null> = new Map()): Promise<ProcessOrphan[] | null> {
  const listed = await listing;
  if (listed === null) return null;
  return Promise.all(listed.split("\n").flatMap((l) => {
    const m = /^pid=(\d+) owner=(\S+) age=(\d+)m(?: session=(\d+))?$/.exec(l.trim());
    const owner = m && plain(m[2]);
    return m && owner ? [{ session: m[4] ? Number(m[4]) : null, row: { pid: Number(m[1]), owner, startedAt: startedAtOf(opts.env, Number(m[1]), Number(m[3]), opts.now) } }] : [];
  }).map(async ({ session, row }): Promise<ProcessOrphan> => {
    const thread = owned.get(row.pid);
    const named = session === null ? undefined : names.sessions.get(session) ?? (thread ? names.threads.get(thread) : undefined);
    const p = { ...row, owner: named ?? row.owner };
    if (await selfMatches(p.pid, opts.env, opts.platform)) return { ...p, kind: "stuck" };
    if (p.owner !== "orphan") return { ...p, kind: "wait", ...(thread ? { thread } : {}) };
    if (thread !== undefined) return { ...p, kind: "t3", thread };
    return { ...p, kind: "orphan" };
  }));
}

const slugs = new Map<string, string | null>();
async function repoSlugOf(checkout: string, env: Record<string, string | undefined>): Promise<string | null> {
  const SLUG = /^[\w.-]+\/[\w.-]+$/;
  if (env.CONFIG_UI_GITHUB_REPO) return SLUG.test(env.CONFIG_UI_GITHUB_REPO) ? env.CONFIG_UI_GITHUB_REPO : null;
  if (!slugs.has(checkout)) slugs.set(checkout, await new Promise<string | null>((ok) => {
    execFile("git", ["-C", checkout, "remote", "get-url", "origin"], { timeout: 3000 }, (err, stdout) => {
      const s = !err && /github\.com[:/]([^/\s]+\/[^/\s]+?)(?:\.git)?\s*$/.exec(stdout)?.[1];
      ok(s && SLUG.test(s) ? s : null);
    });
  }));
  return slugs.get(checkout) ?? null;
}
const prUrlOf = (slug: string | null, pr: number | null) => (slug && pr !== null ? `https://github.com/${slug}/pull/${pr}` : null);

const DESC_TIMEOUT_MS = 10_000;
const DESC_WAIT_MS = 2_000;
const DESC_BATCH = 8;
const descs = new Map<string, { mtime: number; text: string }>();
const inflight = new Map<string, Promise<void>>();
function lookup(doc: string, mtime: number, lib: string, env: Record<string, string | undefined>): Promise<void> {
  return new Promise((done) => {
    const child = spawn("bash", ["-c", 'source "$1" || exit 1; worker_description "$2" | tr -s "\\t\\n" "  "', "bash", lib, doc],
      { env: env as NodeJS.ProcessEnv, detached: true, stdio: ["ignore", "pipe", "ignore"] });
    let out = "";
    child.stdout.setEncoding("utf8");
    child.stdout.on("data", (b) => { if (out.length < 64 * 1024) out += b; });
    const timer = setTimeout(() => { try { process.kill(-child.pid!, "SIGKILL"); } catch { } }, Number(env.HIMMEL_FLEET_DESC_TIMEOUT_MS) || DESC_TIMEOUT_MS);
    timer.unref();
    let settled = false;
    const finish = (text: string) => {
      if (settled) return;
      settled = true;
      clearTimeout(timer);
      descs.set(doc, { mtime, text });
      inflight.delete(doc);
      done();
    };
    child.on("error", () => finish(""));
    child.on("close", (code) => finish(code === 0 ? out.trim() : ""));
  });
}
async function describe(docs: string[], script: string, env: Record<string, string | undefined>): Promise<(doc: string) => string> {
  const wanted = new Set(docs.filter(Boolean));
  for (const f of descs.keys()) if (!wanted.has(f)) descs.delete(f);
  const lib = join(dirname(script), "../lib/worker-identity.sh");
  const waiting: Promise<void>[] = [];
  const mtimes = new Map<string, number>();
  let started = 0;
  for (const f of wanted) {
    const m = await stat(f).then((s) => s.mtimeMs, () => 0);
    mtimes.set(f, m);
    if (descs.get(f)?.mtime === m) continue;
    let p = inflight.get(f);
    if (!p) {
      if (started >= DESC_BATCH) continue;
      started++;
      p = lookup(f, m, lib, env);
      inflight.set(f, p);
    }
    waiting.push(p);
  }
  if (waiting.length) {
    let t: ReturnType<typeof setTimeout> | undefined;
    await Promise.race([Promise.all(waiting), new Promise((ok) => { t = setTimeout(ok, DESC_WAIT_MS); })]);
    clearTimeout(t);
  }
  return (doc) => {
    const d = descs.get(doc);
    return d && d.mtime === mtimes.get(doc) ? d.text : "";
  };
}


const RECORDED_LOCK = [/^- .*\b(?:lock|release-token)\b.*`[^`]+`/m, /release token is:\s*\n\s*```[^\n]*\n\s*[^\s`]+\s*\n\s*```/i];

const roleOf = (name: string, doc: string): FleetRow["role"] =>
  /-(console|chief)$/.test(name) ? "console" : /(^|-)consult(-|$)/i.test(name) ? "consult" : /(^|-)judge(-|$)|(^|-)J\d+(-|$)/i.test(name) ? "judge" : doc ? "worker" : "interactive";

export const CADENCE_IDS = ["pipeline", "qmd", "drift-fix", "upstream-watch", "security-audit", "doctor", "pull-cadence", "vault-stall", "t3-notes", "rollup", "state-pulse", "himmel-update", "luna-fb"];
const CADENCE_NAME = new RegExp("^(" + CADENCE_IDS.join("|") + ")(?:-cadence|-[a-z]+)?$");
export function cadenceOf(name: string, argv: string[]): string | null {
  const id = CADENCE_NAME.exec(name)?.[1];
  if (id) return id;
  const settings = argv[argv.indexOf("--settings") + 1];
  return settings?.split("/").pop() === "cadence-settings.json" ? "cadence" : null;
}

function prOf(text: string): number | null {
  let pr: number | null = null;
  for (const m of text.matchAll(/^- .*?\b(?:READY|PR) #?(\d+)\b/gm)) pr = Number(m[1]);
  return pr;
}

function runtimeOf(start: unknown, fallback: number | undefined, doc: string, wrapped: boolean, now: number, docAt: number): FleetRow["runtime"] {
  const parsed = typeof start === "string" ? Date.parse(start) : typeof start === "number" ? start : NaN;
  const startedAt = Number.isFinite(parsed) ? parsed : fallback;
  if (startedAt === undefined || !Number.isFinite(startedAt)) return null;
  let endedAt: number | null = null;
  if (wrapped) {
    const time = [...doc.matchAll(/^- (\d\d):(\d\d) WRAPPED\b/gm)].at(-1);
    if (!time) return null;
    const end = new Date(docAt);
    end.setHours(Number(time[1]), Number(time[2]), 0, 0);
    endedAt = end.getTime();
    if (endedAt < startedAt || endedAt > now) return null;
  }
  return { startedAt, endedAt };
}

function stateOf(status: string, sessionStatus: unknown): FleetState {
  if (status === "WRAPPED") return "wrapped";
  if (status === "READY") return "waiting for GO";
  if (sessionStatus === "shell") return "waiting";
  return sessionStatus === "busy" ? "running" : "idle";
}

function argsOf(args: string): Record<string, unknown> | null {
  try { const v = JSON.parse(args); return v && typeof v === "object" ? v : null; } catch { return null; }
}
const summaryKey = (a: Record<string, unknown>) =>
  ["description", "command", "file_path", "pattern", "url", "query"].find((k) => typeof a[k] === "string") ?? Object.keys(a).find((k) => typeof a[k] === "string");
function summarize(args: string): string {
  const a = argsOf(args);
  if (!a) return args;
  const k = summaryKey(a);
  return k === undefined ? "" : (a[k] as string);
}
function keptArgs(args: string): string {
  const a = argsOf(args);
  if (!a) return args;
  const k = summaryKey(a), suite = typeof a.command === "string" ? SUITE.exec(a.command)?.[0] : undefined;
  return JSON.stringify({ ...(k === undefined ? {} : { [k]: a[k] }), ...(suite && k !== "command" ? { command: suite } : {}) });
}

type Folded = { view: View; tally: Tally | null; rounds: number[] };
type FoldFile = { st: TailState; lines: Line[]; last: { ts: number } };
function reader() {
  const ids = { ...journalIds(), usage: new Set<string>() };
  return { ids, mapper: createJournalMapper({}, ids) };
}
type FoldState = ReturnType<typeof reader> & {
  files: Map<string, FoldFile>; order: number; maxTs: number; view: View; rounds: number[];
  tally: Tally; replayLimit: number; lean: boolean; held: number;
  packed?: { view: Uint8Array; ids: Uint8Array };
};
const SCAN_BATCH = 8 * 1024 * 1024;
let scanned = 0;
function accountScan(bytes: number) {
  scanned += bytes;
  if (scanned >= SCAN_BATCH) {
    scanned = 0;
    Bun.gc(true);
  }
}
const pack = (value: unknown) => Bun.deflateSync(serialize(value), { level: 1 });
const unpack = (data: Uint8Array) => deserialize(Buffer.from(Bun.inflateSync(data)));
const folds = new Map<string, FoldState>();
export const foldStats = { bytes: 0, rebuilds: 0, resets: 0, rereads: 0, held: 0 };
function feed(f: FoldState, text: string): void {
  for (const e of f.mapper.pushLine(text)) {
    const review = e.type === "STATE_SNAPSHOT" ? (e.snapshot as { review?: { findings?: unknown[] } } | undefined)?.review : undefined;
    if (review) f.rounds.push(review.findings?.length ?? 0);
    let kept = e;
    if (e.type === "TEXT_MESSAGE_CONTENT") kept = { ...e, delta: "" };
    if (e.type === "TOOL_CALL_RESULT") kept = { ...e, content: "" };
    if (e.type === "TOOL_CALL_ARGS") kept = { ...e, delta: keptArgs(e.delta) };
    if (e.type === "RUN_FINISHED" || e.type === "RUN_ERROR") {
      const texts = f.view.texts;
      f.view = reduceInto({ ...f.view, texts: {} }, kept as never);
      f.view.texts = texts;
    } else f.view = reduceInto(f.view, kept as never);
    f.view.entries.length = 0;
    f.held += EVENT_BYTES + CHAR_BYTES * ((kept as { delta?: { length: number } }).delta?.length ?? 0);
  }
  tallyAdd(f.tally, f.ids.usage, text);
}
const ownCopy = (v: View): View => ({
  ...v, texts: { ...v.texts }, tools: { ...v.tools }, failures: [...v.failures],
  entries: [],
});
function rebuild(f: FoldState): void {
  foldStats.rebuilds++;
  Object.assign(f, reader());
  f.packed = undefined; f.view = initialView(); f.rounds = []; f.tally = emptyTally(); f.maxTs = -Infinity; f.held = 0;
  let order = 0;
  const all: Line[] = [];
  for (const file of f.files.values()) { file.lines = file.lines.map((l) => ({ ...l, order: order++ })); all.push(...file.lines); }
  f.order = order;
  all.sort(byTime);
  for (const l of all) { feed(f, l.text); f.maxTs = Math.max(f.maxTs, l.ts); }
}
const FOLD_LIMIT = 160 * 1024 * 1024, RAW_LIMIT = 80 * 1024 * 1024, REPLAY_LIMIT = 2 * 1024 * 1024, CHAR_BYTES = 2, EVENT_BYTES = 240;
const linesHeld = (f: FoldState): number => (f.lean ? 0 : CHAR_BYTES * [...f.files.values()].reduce((n, file) => n + file.st.offset, 0));
function dropReplay(f: FoldState): void {
  f.lean = true;
  for (const file of f.files.values()) file.lines = [];
}
function shed(limit: number): void {
  const rawLimit = Math.min(limit, RAW_LIMIT);
  let total = 0;
  for (const f of folds.values()) total += linesHeld(f) + f.held;
  if (total > rawLimit) {
    const oldest = [...folds].sort(([, a], [, b]) => a.maxTs - b.maxTs);
    for (const [, f] of oldest) {
      if (total <= rawLimit) break;
      total -= linesHeld(f);
      dropReplay(f);
    }
    for (const [journal, f] of oldest.slice(0, -1)) {
      if (total <= limit) break;
      total -= f.held;
      folds.delete(journal);
    }
  }
  foldStats.held = total;
}
const foldQueue = new Map<string, Promise<unknown>>();
export function fold(journal: string, seam: TailSeam = realTail, limit = FOLD_LIMIT): Promise<Folded> {
  const run = (foldQueue.get(journal) ?? Promise.resolve()).then(() => foldOnce(journal, seam, limit));
  const tail = run.catch(() => {}).finally(() => { if (foldQueue.get(journal) === tail) foldQueue.delete(journal); });
  foldQueue.set(journal, tail);
  return run;
}
async function foldOnce(journal: string, seam: TailSeam, limit: number, replayLimit = REPLAY_LIMIT): Promise<Folded> {
  if (seam === realTail) seam = scanTail();
  const { paths } = await sessionFiles(journal);
  const f: FoldState = folds.get(journal)
    ?? { files: new Map(), order: 0, maxTs: -Infinity, ...reader(), view: initialView(), rounds: [], tally: emptyTally(), replayLimit, lean: false, held: 0 };
  let regress = false;
  for (const p of [...f.files.keys()]) if (!paths.includes(p)) { f.files.delete(p); regress = true; }
  const again = () => { foldStats.rereads++; folds.delete(journal); return foldOnce(journal, seam, limit, RAW_LIMIT); };
  type Head = { path: string; file: FoldFile; lines: Line[]; i: number; more: boolean };
  const take = (h: Head, got: TailRead) => {
    foldStats.bytes += got.bytes;
    accountScan(got.bytes);
    h.more = got.more; h.i = 0;
    h.lines = stampLines(got.lines, h.file.last, () => f.order++);
    if (!f.lean && linesHeld(f) > Math.min(limit, f.replayLimit)) dropReplay(f);
    if (!f.lean) h.file.lines.push(...h.lines);
  };
  const refill = async (h: Head): Promise<boolean> => {
    while (h.more && h.i >= h.lines.length) {
      const got = await tailRead(h.path, h.file.st, seam);
      if (!got) { h.more = false; break; }
      if (got.reset) return false;
      take(h, got);
    }
    return true;
  };
  const heads: Head[] = [];
  for (const p of paths) {
    let file = f.files.get(p);
    if (!file) f.files.set(p, file = { st: newTail(), lines: [], last: { ts: -Infinity } });
    const got = await tailRead(p, file.st, seam);
    if (!got) { if (file.lines.length || file.st.offset) { file.lines = []; file.st = newTail(); file.last = { ts: -Infinity }; regress = true; } continue; }
    if (got.reset) { foldStats.resets++; file.lines = []; file.last = { ts: -Infinity }; regress = true; }
    const h: Head = { path: p, file, lines: [], i: 0, more: false };
    take(h, got);
    if (!(await refill(h))) return again();
    if (h.lines.length) heads.push(h);
  }
  if (regress || heads.length) {
    if (regress || heads.some((h) => h.lines[0].ts < f.maxTs)) {
      if (f.lean) return again();
      for (const h of heads) while (h.more) { h.i = h.lines.length; if (!(await refill(h))) return again(); }
      if (f.lean) return again();
      rebuild(f);
    }
    else {
      if (f.packed) {
        f.view = unpack(f.packed.view);
        Object.assign(f.ids, unpack(f.packed.ids));
        f.packed = undefined;
      }
      for (;;) {
        let next: Head | undefined;
        for (const h of heads) if (h.i < h.lines.length && (!next || h.lines[h.i].ts < next.lines[next.i].ts)) next = h;
        if (!next) break;
        const l = next.lines[next.i++];
        feed(f, l.text); f.maxTs = Math.max(f.maxTs, l.ts);
        if (next.i >= next.lines.length && !(await refill(next))) return again();
      }
    }
  }
  folds.set(journal, f);
  shed(limit);
  let view: View;
  if (f.packed) {
    accountScan(f.held);
    view = unpack(f.packed.view);
  } else if (f.lean || f.held >= PIECE_BYTES) {
    view = f.view;
    f.packed = { view: pack(view), ids: pack(f.ids) };
    f.view = initialView();
    Object.assign(f.ids, journalIds(), { usage: new Set<string>() });
  } else view = ownCopy(f.view);
  return { view, tally: measured(f.tally) ? { ...f.tally } : null, rounds: [...f.rounds] };
}
export const resetFolds = (): void => { folds.clear(); logTails.clear(); };

function queueLockOf(opts: { script: string; env: Record<string, string | undefined> }, file: string, doc: string): Promise<FleetRow["lock"]> {
  if (!RECORDED_LOCK.some((re) => re.test(doc))) return Promise.resolve("unknown");
  return new Promise((ok) => {
    execFile("bash", [join(dirname(opts.script), "../handover/queue-lock.sh"), "status", file],
      { env: opts.env as NodeJS.ProcessEnv, timeout: 3000, maxBuffer: 64 * 1024 }, (err, stdout) => {
        if (!err && stdout.trim() === "free") return ok("released");
        ok(/status: FRESH/.test(stdout) ? "held" : "unknown");
      });
  });
}

export type Chiefs = { census: Fleet["census"]; sessions: Pick<FleetRow, "name" | "role" | "live" | "lock">[] };
/** What the navigation and Health need of the fleet: whether the sessions could be read, and which chiefs run. It opens no agent's log. */
export async function readChiefs(opts: { script: string; env: Record<string, string | undefined> }): Promise<Chiefs> {
  const { census, sessions } = await runScript(opts.script, opts.env);
  const chiefs = sessions.filter((c) => c.doc && roleOf(c.name, c.doc) === "console");
  return { census, sessions: await mapLimit(chiefs, CONSOLE_DOC_CONCURRENCY, async (c) => {
    const lock = await queueLockOf(opts, c.doc, await readFile(c.doc, "utf8").catch(() => ""));
    return { name: c.name, role: "console" as const, live: lock === "held", lock };
  }) };
}

export async function readFleet(opts: { script: string; env: Record<string, string | undefined>; home: string; now: number; redact: (s: string) => string } & OwnedSeams): Promise<Fleet> {
  const store = t3StoreOf(opts);
  const tree = store ? t3TreeOf(store, opts.env, opts.redact) : null;
  const t3P = startEarly(store ? ownedOf(opts, store) : t3Of(opts));
  const t3List = (read: T3Read | null) => (tree ? t3ThreadsOfTree(tree, read) : t3ThreadsOf(read, opts.now, opts.redact));
  const t3CountsP = startEarly(store ? Promise.resolve(store.counts) : t3CountsOf(opts));
  const census = await runScript(opts.script, opts.env);
  const t3Read = async () => ({ read: await t3P, owned: new Map<number, string | null>((await t3P)?.owned.map((o) => [o.pid, o.thread]) ?? []) });
  const ttl = Number(opts.env.CODEX_USAGE_CACHE_TTL_SECONDS);
  let codex: CodexBank | null = null;
  try {
    codex = readCodexBank(await readFile(opts.env.CODEX_USAGE_CACHE || join(opts.home, ".himmel", "cache", "codex-bank.json"), "utf8"), opts.now, ttl > 0 ? ttl : undefined);
  } catch { }
  const banks = { codex };
  if (census.census === "unavailable") {
    const t3 = await t3Read(), t3Threads = t3List(t3.read);
    return { census: "unavailable", generatedAt: opts.now, sessions: [], processOrphans: await processOrphansOf(opts, ownerNamesOf(t3Threads, []), undefined, t3.owned), t3Threads, t3Tree: tree, t3Counts: await t3CountsP, banks };
  }
  const lockOf = (file: string, doc: string) => queueLockOf(opts, file, doc);
  const edges = new Map<string, { console: string; at: number | undefined }>();
  for (const file of census.manifests ?? []) {
    const console = plain(basename(file, ".fleet.json"));
    if (!console) continue;
    try {
      const m = JSON.parse(await readFile(file, "utf8"));
      const list = m.workers;
      if (m.schema !== 1 || !Array.isArray(list)) continue;
      for (const l of list) if (typeof l.doc === "string") {
        const at = Date.parse(l.added);
        edges.set(l.doc, { console, at: Number.isFinite(at) ? at : undefined });
      }
    } catch { }
  }
  const orphanListP = startEarly(orphanListOf(opts));
  const archived: [string, string][] = [];
  for (const file of census.consoleDocs ?? []) {
    const name = plain(basename(file, ".md"));
    if (name) archived.push([file, name]);
  }
  const builtP = startEarly(mapLimit(archived, CONSOLE_DOC_CONCURRENCY, async ([file, name]): Promise<FleetRow | null> => {
    try {
      const s = await stat(file);
      if (opts.now - s.mtimeMs > 72 * RECENT_MS) return null;
      const doc = await readFile(file, "utf8");
      const lock = await lockOf(file, doc);
      const wrapped = ownWrap(doc) && lock === "released";
      return {
        name, role: "console", pid: null, run: null, model: null, ticket: null, pr: null,
        state: wrapped ? "wrapped" : "unknown", activity: null, lastEventAt: null,
        subagents: { total: 0, running: 0 }, failures: 0, ...graphOf("console", doc),
        agents: [], usage: null, runtime: null, console: name, live: false,
        lock, cadence: null, lane: "native", laneFrom: null, backendModel: null, cost: null, eval: null,
        marker: wrapped ? "WRAPPED" : null, lastSeenAt: s.mtimeMs, prUrl: null, description: "",
      };
    } catch { return null; }
  }));
  const seen = new Set<string>();
  const procRoot = procRootOf(opts.env, opts.platform);
  const inTurn = atMost(SESSIONS_AT_ONCE);
  const heard: { pid: number; name: string }[] = [];
  const launches = await Promise.all(census.sessions.map(async (c) => {
    let launch: Record<string, string> = {};
    if (procRoot) try {
      const env = (await readFile(join(procRoot, c.pid, "environ"), "utf8")).split("\0");
      launch = Object.fromEntries(env.filter((v) => v.includes("=")).map((v) => { const i = v.indexOf("="); return [v.slice(0, i), v.slice(i + 1)]; }));
    } catch { }
    if (launch.CLAUDE_CONFIG_DIR) await registerConfigRoot(launch.CLAUDE_CONFIG_DIR);
    let argv: string[] = [];
    if (procRoot) try { argv = (await readFile(join(procRoot, c.pid, "cmdline"), "utf8")).split("\0"); } catch { }
    let rec: { sessionId?: unknown; status?: unknown; name?: unknown; startedAt?: unknown } = {};
    const configs = launch.CLAUDE_CONFIG_DIR ? [launch.CLAUDE_CONFIG_DIR] : [join(opts.home, ".claude")];
    for (const config of configs) {
      try { rec = JSON.parse(await readFile(join(config, "sessions", `${c.pid}.json`), "utf8")); break; } catch { }
    }
    const name = c.name || (typeof rec.name === "string" ? rec.name : "") || `pid ${c.pid}`;
    heard.push({ pid: Number(c.pid), name });
    const run = typeof rec.sessionId === "string" ? rec.sessionId : null;
    return { c, launch, argv, rec, run, name };
  }));
  const journals = await resolveJournals(opts.home, launches.map((s) => s.run));
  const rows = await Promise.all(launches.map(async ({ c, launch, argv, rec, run, name }): Promise<FleetRow | null> => {
    const found = run ? journals.get(run) : null;
    const journal = found && "path" in found ? found.path : null;
    let view: View | null = null, tally: Tally | null = null, rounds: number[] = [];
    if (journal) {
      const { paths } = await sessionFiles(journal);
      const mtimes = await Promise.all(paths.map((p) => stat(p).then((s) => s.mtimeMs, () => 0)));
      if (opts.now - Math.max(0, ...mtimes) > RECENT_MS && roleOf(c.name, c.doc) === "interactive") return null;
      seen.add(journal);
      ({ view, tally, rounds } = await inTurn(() => fold(journal, opts.fsx?.tail)));
    }
    let doc = "", docAt = opts.now;
    if (c.doc) try { doc = await readFile(c.doc, "utf8"); docAt = (await stat(c.doc)).mtimeMs; } catch { }
    const role = roleOf(name, c.doc);
    const { lane, laneFrom } = laneOf(launch, role === "console" ? "" : doc);
    const backendModel = backendModelOf(lane, launch, c.model || null);
    const tools = view ? Object.values(view.tools).sort((a, b) => b.start - a.start) : [];
    const subs = view ? view.agentOrder.filter((id) => id !== "main") : [];
    const t0 = view?.t0;
    const ticket = /^([A-Z][A-Z0-9]+-\d+)\b/.exec(name)?.[1] ?? null;
    const ids = { session: run ?? `pid ${c.pid}`, worker: name, ticket, model: backendModel };
    const graph = graphOf(role, doc);
    const lock = role === "console" ? await lockOf(c.doc, doc) : "unknown";
    const wrapped = role === "console" ? ownWrap(doc) && lock === "released" : c.status === "WRAPPED";
    const live = role === "console" ? lock === "held" : !wrapped;
    const status = role === "console" ? (wrapped ? "WRAPPED" : live && c.status !== "WRAPPED" ? c.status : "") : c.status;
    const parent = role === "console" ? null : graph.parent ?? plain(launch.HIMMEL_CONSOLE_NAME) ?? edges.get(c.doc)?.console ?? null;
    return {
      run, pid: Number(c.pid), name, role, model: c.model || null,
      ticket, pr: role === "worker" ? prOf(doc) : null,
      state: role === "console" && !live && !wrapped ? "unknown" : stateOf(status, rec.status),
      activity: tools[0] && t0 !== undefined ? { tool: tools[0].name, summary: opts.redact(summarize(tools[0].args)).slice(0, 120), at: t0 + tools[0].start } : null,
      lastEventAt: view && t0 !== undefined ? t0 + view.elapsed : null,
      subagents: { total: subs.length, running: view ? subs.filter((id) => agentState(view!, id) === "running").length : 0 },
      failures: view?.failures.length ?? 0,
      ...graph, parent, console: role === "console" ? name : parent, live, lock, cadence: role === "interactive" ? cadenceOf(name, argv) : null,
      lane, laneFrom, backendModel, marker: status || null, lastSeenAt: c.doc && doc ? docAt : null, prUrl: null, description: "",
      agents: subs.map((id) => ({ name: opts.redact(view!.agents[id]?.name ?? id).slice(0, 80), role: view!.agents[id]?.role ?? "subagent", state: agentState(view!, id) })),
      usage: finish(tally, { autocompact: c.autocompact ?? "", model: c.model, window: launch.CLAUDE_CODE_MAX_CONTEXT_TOKENS, priced: lane === "native" }),
      cost: tally ? costRowOf({ ...ids, lane, tally, codexStart: codexStartOf(launch), codexNow: null }) : null,
      eval: role === "worker" || role === "judge" ? evalRowOf({ ...ids, lane, rounds, view, doc }) : null,
      runtime: runtimeOf(rec.startedAt ?? c.startedAt, edges.get(c.doc)?.at ?? t0, doc, wrapped, opts.now, docAt),
    };
  }));
  const described: [FleetRow, string][] = [];
  census.sessions.forEach((c, i) => { const r = rows[i]; if (r && c.doc) described.push([r, c.doc]); });
  const taken = new Set(rows.map((r) => r?.name));
  const built = await builtP;
  built.forEach((row, i) => { if (row && !taken.has(row.name)) { taken.add(row.name); rows.push(row); described.push([row, archived[i][0]]); } });
  const descOf = await describe(described.map(([, f]) => f), opts.script, opts.env);
  for (const [r, f] of described) {
    const text = descOf(f);
    r.description = text === basename(f, ".md") ? text : opts.redact(text);
  }
  for (const journal of folds.keys()) if (!seen.has(journal)) folds.delete(journal);
  const sessions = rows.filter((r): r is FleetRow => r !== null);
  const slug = await repoSlugOf(join(dirname(opts.script), "../.."), opts.env);
  for (const r of sessions) { r.prUrl = prUrlOf(slug, r.pr); }
  const t3 = await t3Read(), t3Threads = t3List(t3.read);
  return { census: census.census, generatedAt: opts.now, sessions, processOrphans: await processOrphansOf(opts, ownerNamesOf(t3Threads, heard), orphanListP, t3.owned), t3Threads, t3Tree: tree, t3Counts: await t3CountsP, banks };
}
