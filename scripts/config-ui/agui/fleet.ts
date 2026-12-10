// fleet.ts — every live session on one page, for GET /api/agui/fleet.
//
// The census is fleet.sh's (claude_sessions + each session's worker doc and its worker_tail_status); this joins each
// census pid to the harness's ~/.claude/sessions/<pid>.json (its sessionId and busy/idle status), finds the
// session's journal with sse.ts's resolveJournal, and folds the journal and its subagent transcripts through the
// same mapper and reducer the per-run page uses, so a row's subagents and failures are the counts that page shows.
// A session whose journal has not been written for RECENT_MS is not live and is left out; one with no journal
// yet is listed bare. Read-only: nothing here writes.
//
// a row also carries its place in the agent graph (graphOf: the parent chief its own handover doc
// names, and a chief's predecessor) with its in-process subagents, and its token usage (usageOf: the journal's
// API usage records, per call, priced with the worker-burn weights and filled against its --autocompact ceiling).
//
// cloud sessions join as rows of role "cloud" (fleet-cloud.ts: the chief bucket's cloud-route.jsonl
// plus one cached GitHub read), each under the chief its brief names, with its local shepherd worker under it.
//
// a row carries its lane and how it was found (laneOf: the launch record, never the model string), the
// backend model, a cost row (a claudex worker priced from the codex weekly bank delta, never at Claude weights) and an
// eval row (the per-lane quality measure); the fleet carries the one codex bank reading they were priced against.
//
// the himmel-bus traffic comes from the one collector (busEvents, metadata only): Fleet.edges counts the messages
// per from→to pair and a row's bus counts what is waiting on it (busOf). Read-only: no store is created.
//
import { execFile, spawn } from "node:child_process";
import { existsSync } from "node:fs";
import { readdir, readFile, stat } from "node:fs/promises";
import { basename, dirname, join } from "node:path";
import { Database } from "bun:sqlite";
import { agentState, initialView, reduce, type View } from "../agui-web/src/reducer.ts";
import type { T3Counts, T3Node, T3Role, T3Tree } from "../agui-web/src/fleet-model.ts";
import { readActiveChief } from "../shift.ts";
import { cloudRoutes, consoleOf, GH_WAIT_MS, readCloudPrs, type CloudPhase, type CloudRoute } from "./fleet-cloud.ts";
import { createJournalMapper } from "./journal-mapper.ts";
import { mergeJournalFiles, sessionFiles } from "./journal-merge.ts";
import { backendModelOf, codexStartOf, costRowOf, evalRowOf, laneOf, readCodexBank, W, type CodexBank, type CostRow, type EvalRow, type Lane, type LaneFrom } from "./lane.ts";
import { busRootOf, registerConfigRoot, resolveJournal } from "./sse.ts";
import { busEvents, EXPIRY_MS } from "../../../marketplace/plugins/himmel-bus/lib/agui.mjs";
import { loadPeers } from "../../../marketplace/plugins/himmel-bus/lib/identity.mjs";

export const RECENT_MS = 60 * 60 * 1000;
const SCRIPT_TIMEOUT_MS = 30_000;
const CONSOLE_DOC_CONCURRENCY = 16;

async function mapLimit<T, R>(items: T[], limit: number, fn: (x: T) => Promise<R>): Promise<R[]> {
  const out: R[] = new Array(items.length);
  let next = 0;
  await Promise.all(Array.from({ length: Math.min(limit, items.length) }, async () => {
    while (next < items.length) { const i = next++; out[i] = await fn(items[i]); }
  }));
  return out;
}

export type FleetState = "running" | "idle" | "waiting" | "waiting for GO" | "wrapped" | "unknown";
export type FleetRow = {
  run: string | null; pid: number | null; name: string; role: "console" | "worker" | "judge" | "consult" | "interactive" | "cloud"; model: string | null;
  ticket: string | null; pr: number | null; state: FleetState;
  activity: { tool: string; summary: string; at: number } | null; lastEventAt: number | null;
  subagents: { total: number; running: number }; failures: number;
  parent: string | null; predecessor: string | null; agents: { name: string; role: string; state: string }[];
  usage: Usage | null;
  cloud: { url: string | null; phase: CloudPhase } | null;
  runtime: { startedAt: number; endedAt: number | null; elapsedMs: number } | null;
  console: string | null; live: boolean; lock: "held" | "released" | "unknown";
  cadence: string | null;
  lane: Lane; laneFrom: LaneFrom | null; backendModel: string | null; cost: CostRow | null; eval: EvalRow | null;
  marker: string | null; lastSeenAt: number | null; prUrl: string | null;
  bus: BusCounts;
  description: string;
};
export type BusCounts = { unacked: number; undelivered: number; unbound: boolean };
export type BusEdge = { from: string; to: string; n: number; unacked: number; lastAt: number; kinds: Record<string, number> };
export type ProcessOrphan = { pid: number; owner: string; ageMin: number; kind: "orphan" | "wait" | "stuck" | "t3"; thread?: string | null };
export type T3Thread = {
  threadId: string; title: string; state: "running" | "waiting" | "blocked" | "settled"; waitingOn: "thread" | "reply" | null;
  provider: string | null; model: string | null; ageMin: number; idleMin: number; pullRequests: number; backgroundTasks: number; pids: number[];
};
export type Usage = {
  calls: number; input: number; output: number; cacheRead: number; cacheCreate: number; costEq: number | null;
  resident: number | null; ceiling: number; ceilingFrom: "autocompact" | "window"; fill: number | null;
};
export type Fleet = { census: "ok" | "degraded" | "unavailable"; generatedAt: number; sessions: FleetRow[]; edges: BusEdge[]; processOrphans: ProcessOrphan[] | null; t3Threads: T3Thread[] | null; t3Tree: T3Tree | null; t3Counts: T3Counts | null; banks: { codex: CodexBank | null } };
type CensusRow = { pid: string; name: string; model: string; doc: string; status: string; autocompact?: string; startedAt?: number | null };
type Census = { census: Fleet["census"]; sessions: CensusRow[]; cloudRoutes?: string[]; manifests?: string[]; consoleDocs?: string[] };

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

function tallyOf(lines: string[]): Tally | null {
  const t: Tally = { calls: 0, input: 0, output: 0, cacheRead: 0, cacheCreate: 0, resident: null };
  const seen = new Set<string>();
  for (const line of lines) {
    let r: any;
    try { r = JSON.parse(line); } catch { continue; }
    const u = r?.type === "assistant" ? r.message?.usage : undefined, id = r?.message?.id;
    if (!u || typeof u !== "object" || typeof id !== "string" || seen.has(id)) continue;
    seen.add(id);
    t.calls++;
    t.input += count(u.input_tokens); t.output += count(u.output_tokens);
    t.cacheRead += count(u.cache_read_input_tokens); t.cacheCreate += count(u.cache_creation_input_tokens);
    if (r.isSidechain !== true) t.resident = count(u.input_tokens) + count(u.cache_read_input_tokens) + count(u.cache_creation_input_tokens);
  }
  return t.calls ? t : null;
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
async function selfMatches(pid: number, env: Record<string, string | undefined>): Promise<boolean> {
  try {
    const argv = (await readFile(join(env.CLAUDE_SESSIONS_PROC || "/proc", String(pid), "cmdline"), "utf8")).split("\0").join(" ");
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
function t3ThreadsOf(read: T3Read | null, now: number, redact: (s: string) => string): T3Thread[] | null {
  if (!read) return null;
  const minutes = (iso: unknown) => { const at = typeof iso === "string" ? Date.parse(iso) : NaN; return Number.isFinite(at) ? Math.max(0, Math.floor((now - at) / 60_000)) : 0; };
  const int = (x: unknown) => (Number.isSafeInteger(x) && (x as number) >= 0 ? (x as number) : 0);
  return read.threads.flatMap((t): T3Thread[] => {
    if (!t || typeof t.threadId !== "string" || !T3_STATES.has(t.state)) return [];
    const idleMin = minutes(t.updatedAt);
    if (t.state === "settled" && idleMin * 60_000 > T3_SETTLED_KEEP_MS) return [];
    return [{
      threadId: t.threadId, title: redact(String(t.title ?? "")).slice(0, 120), state: t.state,
      waitingOn: t.state === "waiting" && (t.waitingOn === "thread" || t.waitingOn === "reply") ? t.waitingOn : null,
      provider: typeof t.provider === "string" ? t.provider : null, model: typeof t.model === "string" ? t.model : null,
      ageMin: minutes(t.createdAt), idleMin, pullRequests: int(t.pullRequests), backgroundTasks: int(t.backgroundTasks),
      pids: Array.isArray(t.pids) ? t.pids.filter((p: unknown): p is number => Number.isSafeInteger(p)) : [],
    }];
  });
}

const t3StoreFile = (env: Record<string, string | undefined>) => {
  const home = env.T3CODE_HOME || (env.HOME ? join(env.HOME, ".t3") : "");
  return home ? join(home, "userdata", "statev2.sqlite") : "";
};
const LINEAGE_QUERY = `SELECT t.thread_id AS id, t.title AS title, t.provider_instance_id AS instance, t.created_at AS createdAt, t.updated_at AS updatedAt,
    json_extract(t.payload_json, '$.lineage.parentThreadId') AS parent, json_extract(t.payload_json, '$.modelSelection.model') AS model,
    json_extract(t.payload_json, '$.pullRequests') AS prs,
    (SELECT r.status FROM orchestration_v2_projection_runs r WHERE r.thread_id = t.thread_id ORDER BY r.ordinal DESC LIMIT 1) AS run
  FROM orchestration_v2_projection_threads t
  WHERE t.deleted_at IS NULL AND t.archived_at IS NULL
    AND COALESCE(json_extract(t.payload_json, '$.settledOverride'), CASE WHEN json_extract(t.payload_json, '$.settledAt') IS NOT NULL THEN 'settled' END, '') <> 'settled'`;
type LineageRow = { id: string; title: string | null; instance: string | null; createdAt: string | null; updatedAt: string | null; parent: string | null; model: string | null; prs: string | null; run: string | null };
const RUNNING_RUN = new Set(["running", "queued", "starting", "active"]), BLOCKED_RUN = new Set(["failed", "error", "blocked"]);

function t3RoleOf(r: { title: string; instance: string; depth: number; kids: boolean }): T3Role {
  if (r.depth === 0 && (r.kids || /chief/i.test(r.instance))) return "chief";
  if (/\b(critic|judge|reviewer?)\b/i.test(r.title)) return "judge";
  if (/maintain/i.test(r.title) || /maintain/i.test(r.instance)) return "maintainer";
  if (r.depth === 1 && (/chief/i.test(r.instance) || /sub-?chief/i.test(r.title))) return "sub-chief";
  return "builder";
}

export function readT3Tree(env: Record<string, string | undefined>, now: number, redact: (s: string) => string): T3Tree | null {
  const file = t3StoreFile(env);
  if (!file || !existsSync(file)) return null;
  let db: Database | undefined;
  try {
    db = new Database(file, { readonly: true });
    db.exec("PRAGMA busy_timeout = 3000");
    const rows = db.query(LINEAGE_QUERY).all() as LineageRow[];
    const ids = new Set(rows.map((r) => r.id));
    const parentOf = new Map(rows.map((r) => [r.id, r.parent && ids.has(r.parent) && r.parent !== r.id ? r.parent : null]));
    const parents = new Set([...parentOf.values()].filter((p): p is string => p !== null));
    const depthOf = (id: string) => { let d = 0; for (let p = parentOf.get(id), n = 0; p && n < 16; p = parentOf.get(p), n++) d++; return d; };
    const chief = readActiveChief(env);
    const chiefThread = chief?.threadId && ids.has(chief.threadId) ? chief.threadId : null;
    const within = (id: string) => { for (let p: string | null | undefined = id, n = 0; p && n < 16; p = parentOf.get(p), n++) if (p === chiefThread) return true; return false; };
    const roleDepth = (id: string) => chiefThread && within(id) ? depthOf(id) - depthOf(chiefThread) : depthOf(id);
    const minutes = (iso: string | null) => { const at = iso ? Date.parse(iso) : NaN; return Number.isFinite(at) ? Math.max(0, Math.floor((now - at) / 60_000)) : 0; };
    const nodes = rows.map((r): T3Node => {
      let prs: T3Node["prs"] = [];
      try {
        const list = r.prs ? JSON.parse(r.prs) : [];
        prs = Array.isArray(list) ? list.flatMap((p: any) => Number.isSafeInteger(p?.number) ? [{ number: p.number as number, url: typeof p.url === "string" && p.url.startsWith("https://") ? p.url : null, open: p.snapshot?.state === "open" }] : []) : [];
      } catch { }
      const title = redact(String(r.title ?? "")).slice(0, 120), instance = r.instance ?? "";
      return {
        threadId: r.id, parent: parentOf.get(r.id) ?? null, title, instance: r.instance, model: typeof r.model === "string" && r.model ? r.model : null,
        role: r.id === chiefThread ? "chief" : t3RoleOf({ title, instance, depth: roleDepth(r.id), kids: parents.has(r.id) }),
        state: RUNNING_RUN.has(r.run ?? "") ? "running" : BLOCKED_RUN.has(r.run ?? "") ? "blocked" : "waiting",
        ageMin: minutes(r.createdAt), idleMin: minutes(r.updatedAt), ticket: /\b([A-Z][A-Z0-9]+-\d+)\b/.exec(title)?.[1] ?? null, prs,
      };
    });
    return { chief: chief ? { id: chief.id, threadId: chief.threadId, doc: chief.doc } : null, nodes };
  } catch { return null; } finally { db?.close(); }
}

function t3ThreadsOfTree(tree: T3Tree, read: T3Read | null): T3Thread[] {
  return tree.nodes.map((n) => ({
    threadId: n.threadId, title: n.title, state: n.state, waitingOn: null, provider: n.instance, model: n.model, ageMin: n.ageMin, idleMin: n.idleMin,
    pullRequests: n.prs.length, backgroundTasks: 0, pids: (read?.owned ?? []).filter((o) => o.thread === n.threadId).map((o) => o.pid),
  }));
}

async function processOrphansOf(opts: { script: string; env: Record<string, string | undefined> }, live: Set<string> = new Set(), listing: Promise<string | null> = orphanListOf(opts), owned: Map<number, string | null> = new Map()): Promise<ProcessOrphan[] | null> {
  const listed = await listing;
  if (listed === null) return null;
  return Promise.all(listed.split("\n").flatMap((l) => {
    const m = /^pid=(\d+) owner=(\S+) age=(\d+)m$/.exec(l.trim());
    const owner = m && plain(m[2]);
    return m && owner ? [{ pid: Number(m[1]), owner, ageMin: Number(m[3]) }] : [];
  }).map(async (p): Promise<ProcessOrphan> => {
    if (await selfMatches(p.pid, opts.env)) return { ...p, kind: "stuck" };
    if (owned.has(p.pid)) return { ...p, kind: "t3", thread: owned.get(p.pid) ?? null };
    return { ...p, kind: live.has(p.owner) ? "wait" : "orphan" };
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

const CLOUD_STATE: Record<CloudPhase, FleetState> = { working: "running", done: "idle", blocked: "idle", merged: "wrapped", closed: "wrapped", unknown: "unknown" };
async function cloudRows(logs: string[], env: Record<string, string | undefined>, now: number): Promise<FleetRow[]> {
  const read: { lines: string[]; bucket: string }[] = [];
  for (const log of logs) {
    try { read.push({ lines: (await readFile(log, "utf8")).split("\n"), bucket: dirname(log) }); } catch { }
  }
  const routes: CloudRoute[] = cloudRoutes(read, now);
  if (!routes.length) return [];
  const prs = await readCloudPrs(routes.map((r) => r.ticket), { gh: env.CONFIG_UI_GH || "gh", env, now, waitMs: GH_WAIT_MS });
  return Promise.all(routes.map(async (r): Promise<FleetRow> => {
    const p = prs?.get(r.ticket) ?? { pr: null, phase: "unknown" as const, url: null };
    return {
      run: null, pid: null, name: `cloud-${r.ticket}`, role: "cloud", model: null, ticket: r.ticket, pr: p.pr, state: CLOUD_STATE[p.phase],
      activity: null, lastEventAt: null, subagents: { total: 0, running: 0 }, failures: 0,
      parent: await consoleOf(r), predecessor: null, agents: [], usage: null, cloud: { url: p.url, phase: p.phase },
      runtime: p.phase === "merged" || p.phase === "closed" ? null : { startedAt: r.at, endedAt: null, elapsedMs: Math.max(0, now - r.at) },
      console: await consoleOf(r), live: p.phase !== "merged" && p.phase !== "closed", lock: "unknown", cadence: null, lane: "cloud", laneFrom: null, backendModel: null, cost: null, eval: null,
      marker: null, lastSeenAt: null, prUrl: null, bus: NO_BUS, description: "",
    };
  }));
}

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

const NO_BUS: BusCounts = { unacked: 0, undelivered: 0, unbound: false };
const BUS_KINDS = new Set(["ruling", "report", "proposal", "data"]);

const BUS_WAIT_MS = 500;
type BusRead = { edges: BusEdge[]; rows: Map<string, BusCounts>; until: number };
const busCache = new Map<string, { sig: string; read: BusRead }>();
const busRuns = new Map<string, Promise<void>>();
async function busSig(root: string): Promise<string> {
  const parts: string[] = [];
  for (const dir of ["log", "ack", "cur"]) {
    let names: string[] = [];
    try { names = (await readdir(join(root, dir))).sort(); } catch {}
    const stats = await mapLimit(names, 64, (f) => stat(join(root, dir, f)).then((s) => `${f}:${s.size}:${s.mtimeMs}`, () => f));
    parts.push(stats.join(","));
  }
  return parts.join("|");
}
async function busRead(root: string): Promise<BusRead | null> {
  type Msg = { f?: string | null; r?: string | null; t?: number; c?: number; kind?: string; delivered?: boolean; acked?: boolean; expired?: boolean };
  const msgs = new Map<string, Msg>();
  const now = Date.now();
  try {
    for await (const e of busEvents(root, { now })) {
      const d = e.delta[0], m = /^\/bus\/msgs\/([^/]+)(?:\/(delivered|acked|expired))?$/.exec(d.path);
      if (!m) continue;
      const msg = msgs.get(m[1]) ?? {};
      msgs.set(m[1], msg);
      if (m[2]) msg[m[2] as "delivered" | "acked" | "expired"] = true;
      else Object.assign(msg, { f: plain(d.value.f), r: plain(d.value.r), t: d.value.t, c: d.value.c, kind: d.value.kind });
    }
  } catch { return null; }
  const edges = new Map<string, BusEdge>(), rows = new Map<string, BusCounts>();
  for (const msg of msgs.values()) {
    if (!msg.f || !msg.r || msg.t === undefined) continue;
    const ruling = msg.c === 1 && !msg.acked && !msg.expired;
    const edge = edges.get(`${msg.f}\0${msg.r}`) ?? { from: msg.f, to: msg.r, n: 0, unacked: 0, lastAt: 0, kinds: {} };
    edges.set(`${msg.f}\0${msg.r}`, edge);
    const kind = BUS_KINDS.has(msg.kind ?? "") ? msg.kind! : "data";
    edge.n++; edge.unacked += ruling ? 1 : 0; edge.lastAt = Math.max(edge.lastAt, msg.t); edge.kinds[kind] = (edge.kinds[kind] ?? 0) + 1;
    const row = rows.get(msg.r) ?? { ...NO_BUS };
    rows.set(msg.r, row);
    row.undelivered += msg.delivered || msg.acked || msg.expired ? 0 : 1; row.unacked += ruling ? 1 : 0;
  }
  let until = Infinity;
  for (const msg of msgs.values()) if (msg.c === 1 && !msg.acked && !msg.expired && msg.t !== undefined) until = Math.min(until, msg.t + EXPIRY_MS);
  return { edges: [...edges.values()], rows, until };
}
async function busOf(root: string, env: Record<string, string | undefined>): Promise<{ edges: BusEdge[]; of: (name: string) => BusCounts }> {
  const sig = await busSig(root);
  let hit = busCache.get(root);
  if (hit?.sig !== sig || Date.now() >= (hit?.read.until ?? 0)) {
    let run = busRuns.get(root);
    if (!run) {
      run = busRead(root).then((read) => { if (read) busCache.set(root, { sig, read }); else busCache.delete(root); }).finally(() => { busRuns.delete(root); });
      busRuns.set(root, run);
    }
    let t: ReturnType<typeof setTimeout> | undefined;
    await Promise.race([run, new Promise((ok) => { t = setTimeout(ok, Number(env.HIMMEL_FLEET_BUS_WAIT_MS) || BUS_WAIT_MS); })]);
    clearTimeout(t);
    hit = busCache.get(root);
  }
  const { edges, rows } = hit?.read ?? { edges: [], rows: new Map<string, BusCounts>() };
  let peers: Record<string, { pid?: number }> = {};
  try { peers = await loadPeers(root); } catch {}
  return { edges, of: (name) => ({ ...(rows.get(name) ?? NO_BUS), unbound: !!peers[name] && peers[name].pid === undefined }) };
}

const RECORDED_LOCK = [/^- .*\b(?:lock|release-token)\b.*`[^`]+`/m, /release token is:\s*\n\s*```[^\n]*\n\s*[^\s`]+\s*\n\s*```/i];

const roleOf = (name: string, doc: string): FleetRow["role"] =>
  /-(console|chief)$/.test(name) ? "console" : /(^|-)consult(-|$)/i.test(name) ? "consult" : /(^|-)judge(-|$)|(^|-)J\d+(-|$)/i.test(name) ? "judge" : doc ? "worker" : "interactive";

export const CADENCE_IDS = ["pipeline", "qmd", "graphmap", "drift-fix", "upstream-watch", "security-audit", "doctor", "pull-cadence", "vault-stall", "rollup", "luna-fb"];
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
  return { startedAt, endedAt, elapsedMs: Math.max(0, (endedAt ?? now) - startedAt) };
}

function stateOf(status: string, sessionStatus: unknown): FleetState {
  if (status === "WRAPPED") return "wrapped";
  if (status === "READY") return "waiting for GO";
  if (sessionStatus === "shell") return "waiting";
  return sessionStatus === "busy" ? "running" : "idle";
}

function summarize(args: string): string {
  let a: Record<string, unknown> | null = null;
  try { const v = JSON.parse(args); a = v && typeof v === "object" ? v : null; } catch { }
  if (!a) return args;
  for (const k of ["description", "command", "file_path", "pattern", "url", "query"]) if (typeof a[k] === "string") return a[k] as string;
  const first = Object.values(a).find((x) => typeof x === "string");
  return typeof first === "string" ? first : "";
}

type Folded = { view: View; tally: Tally | null; rounds: number[] };
const folds = new Map<string, { key: string } & Folded>();
async function fold(journal: string): Promise<Folded> {
  const { paths } = await sessionFiles(journal);
  const sizes = await Promise.all(paths.map((p) => stat(p).then((s) => s.size, () => -1)));
  const key = paths.map((p, i) => `${p}:${sizes[i]}`).join("|");
  const hit = folds.get(journal);
  if (hit?.key === key) return hit;
  const { lines } = await mergeJournalFiles(paths);
  const mapper = createJournalMapper();
  let view = initialView();
  const rounds: number[] = [];
  for (const l of lines) for (const e of mapper.pushLine(l)) {
    const review = e.type === "STATE_SNAPSHOT" ? (e.snapshot as { review?: { findings?: unknown[] } } | undefined)?.review : undefined;
    if (review) rounds.push(review.findings?.length ?? 0);
    view = reduce(view, e as never);
  }
  const out = { key, view, tally: tallyOf(lines), rounds };
  folds.set(journal, out);
  return out;
}

export async function readFleet(opts: { script: string; env: Record<string, string | undefined>; home: string; now: number; redact: (s: string) => string }): Promise<Fleet> {
  const tree = readT3Tree(opts.env, opts.now, opts.redact);
  const t3P = startEarly(t3Of(opts, tree ? 0 : undefined));
  const t3List = (read: T3Read | null) => (tree ? t3ThreadsOfTree(tree, read) : t3ThreadsOf(read, opts.now, opts.redact));
  const t3CountsP = startEarly(t3CountsOf(opts));
  const census = await runScript(opts.script, opts.env);
  const t3Read = async () => ({ read: await t3P, owned: new Map<number, string | null>((await t3P)?.owned.map((o) => [o.pid, o.thread]) ?? []) });
  const ttl = Number(opts.env.CODEX_USAGE_CACHE_TTL_SECONDS);
  let codex: CodexBank | null = null;
  try {
    codex = readCodexBank(await readFile(opts.env.CODEX_USAGE_CACHE || join(opts.home, ".himmel", "cache", "codex-bank.json"), "utf8"), opts.now, ttl > 0 ? ttl : undefined);
  } catch { }
  const banks = { codex };
  if (census.census === "unavailable") {
    const t3 = await t3Read();
    return { census: "unavailable", generatedAt: opts.now, sessions: [], edges: [], processOrphans: await processOrphansOf(opts, new Set(), undefined, t3.owned), t3Threads: t3List(t3.read), t3Tree: tree, t3Counts: await t3CountsP, banks };
  }
  const lockOf = (file: string, doc: string): Promise<FleetRow["lock"]> => {
    if (!RECORDED_LOCK.some((re) => re.test(doc))) return Promise.resolve("unknown");
    return new Promise((ok) => {
      execFile("bash", [join(dirname(opts.script), "../handover/queue-lock.sh"), "status", file],
        { env: opts.env as NodeJS.ProcessEnv, timeout: 3000, maxBuffer: 64 * 1024 }, (err, stdout) => {
          if (!err && stdout.trim() === "free") return ok("released");
          ok(/status: FRESH/.test(stdout) ? "held" : "unknown");
        });
    });
  };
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
  const busP = startEarly(busOf(busRootOf(opts.env, opts.home), opts.env)), orphanListP = startEarly(orphanListOf(opts)), cloudP = startEarly(cloudRows(census.cloudRoutes ?? [], opts.env, opts.now));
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
        agents: [], usage: null, cloud: null, runtime: null, console: name, live: false,
        lock, cadence: null, lane: "native", laneFrom: null, backendModel: null, cost: null, eval: null,
        marker: wrapped ? "WRAPPED" : null, lastSeenAt: s.mtimeMs, prUrl: null, bus: NO_BUS, description: "",
      };
    } catch { return null; }
  }));
  const seen = new Set<string>();
  const rows = await Promise.all(census.sessions.map(async (c): Promise<FleetRow | null> => {
    let launch: Record<string, string> = {};
    try {
      const env = (await readFile(join(opts.env.CLAUDE_SESSIONS_PROC || "/proc", c.pid, "environ"), "utf8")).split("\0");
      launch = Object.fromEntries(env.filter((v) => v.includes("=")).map((v) => { const i = v.indexOf("="); return [v.slice(0, i), v.slice(i + 1)]; }));
    } catch { }
    if (launch.CLAUDE_CONFIG_DIR) await registerConfigRoot(launch.CLAUDE_CONFIG_DIR);
    let argv: string[] = [];
    try { argv = (await readFile(join(opts.env.CLAUDE_SESSIONS_PROC || "/proc", c.pid, "cmdline"), "utf8")).split("\0"); } catch { }
    let rec: { sessionId?: unknown; status?: unknown; name?: unknown; startedAt?: unknown } = {};
    const configs = launch.CLAUDE_CONFIG_DIR ? [launch.CLAUDE_CONFIG_DIR] : [join(opts.home, ".claude"), join(opts.home, ".claude-codex")];
    for (const config of configs) {
      try { rec = JSON.parse(await readFile(join(config, "sessions", `${c.pid}.json`), "utf8")); break; } catch { }
    }
    const run = typeof rec.sessionId === "string" ? rec.sessionId : null;
    const found = run ? await resolveJournal(opts.home, run) : null;
    const journal = found && "path" in found ? found.path : null;
    let view: View | null = null, tally: Tally | null = null, rounds: number[] = [];
    if (journal) {
      const { paths } = await sessionFiles(journal);
      const mtimes = await Promise.all(paths.map((p) => stat(p).then((s) => s.mtimeMs, () => 0)));
      if (opts.now - Math.max(0, ...mtimes) > RECENT_MS && roleOf(c.name, c.doc) === "interactive") return null;
      seen.add(journal);
      ({ view, tally, rounds } = await fold(journal));
    }
    let doc = "", docAt = opts.now;
    if (c.doc) try { doc = await readFile(c.doc, "utf8"); docAt = (await stat(c.doc)).mtimeMs; } catch { }
    const name = c.name || (typeof rec.name === "string" ? rec.name : "") || `pid ${c.pid}`;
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
      lane, laneFrom, backendModel, marker: status || null, lastSeenAt: c.doc && doc ? docAt : null, prUrl: null, bus: NO_BUS, description: "",
      agents: subs.map((id) => ({ name: opts.redact(view!.agents[id]?.name ?? id).slice(0, 80), role: view!.agents[id]?.role ?? "subagent", state: agentState(view!, id) })),
      usage: finish(tally, { autocompact: c.autocompact ?? "", model: c.model, window: launch.CLAUDE_CODE_MAX_CONTEXT_TOKENS, priced: lane === "native" }), cloud: null,
      cost: tally ? costRowOf({ ...ids, lane, tally, codexStart: codexStartOf(launch), codexNow: lane === "claudex" && !wrapped ? codex : null }) : null,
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
  const cloud = await cloudP;
  for (const r of rows) {
    const c = r?.role === "worker" && cloud.find((x) => x.ticket === r.ticket);
    if (r && c && r.console === c.console) r.parent = c.name;
  }
  for (const journal of folds.keys()) if (!seen.has(journal)) folds.delete(journal);
  const sessions = [...rows.filter((r): r is FleetRow => r !== null), ...cloud];
  const slug = await repoSlugOf(join(dirname(opts.script), "../.."), opts.env);
  const bus = await busP;
  for (const r of sessions) { r.prUrl = prUrlOf(slug, r.pr); r.bus = bus.of(r.name); }
  const liveOwners = new Set(sessions.filter((r) => r.live && r.role !== "cloud").map((r) => r.name.replace(/[^A-Za-z0-9_.-]/g, "_")));
  const t3 = await t3Read();
  return { census: census.census, generatedAt: opts.now, sessions, edges: bus.edges, processOrphans: await processOrphansOf(opts, liveOwners, orphanListP, t3.owned), t3Threads: t3List(t3.read), t3Tree: tree, t3Counts: await t3CountsP, banks };
}
