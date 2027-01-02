// cost.ts — the Cost page's data: the phase-cost rows usage-compute.sh keeps (docs/internals/usage-records.md), read through
// usage-read.sh --phase-cost, turned into one model: the day's dollars, and each phase of the work with the parts it is made of.
// Nothing is computed in the browser and nothing is written.
import { execFileSync } from "node:child_process";
import { closeSync, existsSync, openSync, readFileSync, readSync, readdirSync, statSync } from "node:fs";
import { open, stat, type FileHandle } from "node:fs/promises";
import { Worker, isMainThread, parentPort, workerData } from "node:worker_threads";
import { StringDecoder } from "node:string_decoder";
import { basename, dirname, join } from "node:path";
import { Database } from "bun:sqlite";
import { mayExist, openReadOnly } from "../state/open-readonly.mjs";
import { loadPrices, priceFor } from "../lanes/model-price.mjs";

type Env = Record<string, string | undefined>;
export type PhaseCostRow = {
  kind: "phase-cost"; day: string; session: string; parent: string | null; lane: string; class: string; model: string;
  phase: string; phase_rule: string; calls: number; in: number; out: number; cache_read: number; cc_5m: number; cc_1h: number;
  usd: number | null; mark: string; account?: string;
};
export type Mark = "counted" | "derived" | "unpriced" | "nocount" | "inphase";
export type CostPart = { id: string; name: string; note: string; usd: number | null; share: number | null; mark: Mark };
export type CostPhase = { id: string; name: string; usd: number | null; share: number | null; mark: Mark; made: string; parts: CostPart[] };
export type CostModel = {
  state: "ok" | "nodata" | "nostore"; day: string | null; days: string[]; usd: number | null; mark: Mark; calls: number;
  daily?: { usd: number | null; providers: { name: string; usd: number }[]; gaps: string[] };
  models: { model: string; usd: number | null }[]; phases: CostPhase[]; basis: string; coverageNote: string; t3?: T3Section; route?: RouteSection; fable?: FableSection; tooHigh?: string; roleNote?: string;
};

export const BASIS = "Claude transcript usage at list prices; not invoices. Native Codex and other provider stores are not included.";
export const COVERAGE_NOTE = "Collection freshness and completeness unknown";
const T3_COPIES_EARLIER_CALLS_SINCE = "2026-12-15";
export const TOO_HIGH = "The dollars and calls of this day can be too high: when T3 Code continues a thread, it copies the earlier calls into a new session file, and each copy is counted again";
const copiesMayRemain = (env: Env, day: string) => {
  try {
    const [last, covered] = readFileSync(join(dirname(storeFile(env)), "copies-counted-until"), "utf8").trim().split("\n");
    return day <= last && (!covered || !DAY_RE.test(covered) || day > covered);
  } catch { return true; }
};
const EMPTY = { usd: null, mark: "nocount" as Mark, calls: 0, models: [], phases: [], basis: BASIS, coverageNote: COVERAGE_NOTE };

const READ = join(import.meta.dir, "..", "usage", "usage-read.sh");
const DAY_RE = /^\d{4}-\d{2}-\d{2}$/;

const KEY_RE = /\[?\b[A-Z][A-Z0-9]*-\d+\b[^\s,\]]*\]?/g;
const plain = (s: string) => s.replace(KEY_RE, "").replace(/\s+/g, " ").trim();
const modelLabel = (m: string) => m.split(",").map(plain).filter(Boolean).join(", ") || "unknown model";

export function hasStore(env: Env): boolean {
  const file = storeFile(env);
  if (existsSync(file)) return true;
  try { return readdirSync(dirname(file)).some((n) => n.startsWith(`${basename(file)}.`)); }
  catch (e) { if ((e as NodeJS.ErrnoException).code === "ENOENT") return false; throw e; }
}

export function readPhaseCostRows(env: Env, day?: string): PhaseCostRow[] {
  let out: string;
  try {
    out = execFileSync("bash", [READ, "--phase-cost", ...(day ? ["--day", day] : [])], {
      env: { PATH: env.PATH, HOME: env.HOME, HIMMEL_USAGE_STORE: env.HIMMEL_USAGE_STORE },
      encoding: "utf8", timeout: 65_000, maxBuffer: 256 * 1024 * 1024, stdio: ["ignore", "pipe", "pipe"],
    });
  } catch (e) {
    if (!hasStore(env)) return [];
    throw new Error(`usage store unreadable: ${String((e as { stderr?: string }).stderr || (e as Error).message).trim()}`);
  }
  const rows: PhaseCostRow[] = [];
  for (const line of out.split("\n")) {
    let r;
    try { r = JSON.parse(line); } catch { continue; }
    if (r?.kind === "phase-cost" && typeof r.day === "string" && DAY_RE.test(r.day) && typeof r.phase === "string" && Number.isFinite(r.calls) && r.calls > 0)
      rows.push(r as PhaseCostRow);
  }
  return rows;
}

type PartDef = { id: string; name: string; note: string; of?: (r: PhaseCostRow) => boolean; whole?: boolean };
type GroupDef = { id: string; name: string; phases: string[]; says: string; parts: PartDef[] };
const phaseIs = (p: string) => (r: PhaseCostRow) => r.phase === p;
const GROUPS: GroupDef[] = [
  { id: "build", name: "Build and other work", phases: ["build", "agent", "compaction", "retrieval", "boot"], says: "reading, editing and everything between", parts: [
    { id: "build-edit", name: "reading and editing", note: "Read, Edit, Write and every other command", of: phaseIs("build") },
    { id: "build-agent", name: "Child sessions", note: "subagents a worker spawns, with their own calls", of: (r) => r.phase === "agent" && r.class === "subagent" },
    { id: "build-agent-followup", name: "Parent follow-ups after delegation", note: "the parent's own calls after it hands work to a subagent", of: (r) => r.phase === "agent" && r.class !== "subagent" },
    { id: "build-compaction", name: "After compaction", note: "follow-up calls after a compaction, up to the next tool", of: phaseIs("compaction") },
    { id: "build-retrieval", name: "retrieval", note: "notes and docs search", of: phaseIs("retrieval") },
    { id: "build-boot", name: "boot", note: "calls before the first tool", of: phaseIs("boot") }] },
  { id: "chief", name: "Chief turns", phases: ["chief-turns"], says: "chief sessions and the helpers they spawn", parts: [
    { id: "chief-sessions", name: "chief sessions", note: "a chief's own turns", of: (r) => r.class === "chief" },
    { id: "brief-drafting", name: "brief drafting", note: "brief-drafter subagents", of: (r) => r.class === "brief-drafter" },
    { id: "chief-helpers", name: "chief helpers", note: "other subagents a chief spawns", of: (r) => r.class !== "chief" && r.class !== "brief-drafter" },
    { id: "chief-steps", name: "chief sessions by step", note: "a chief session is one phase in the records; none splits it by step" }] },
  { id: "judge", name: "Judges", phases: ["judge"], says: "judge runs", parts: [
    { id: "judge-pr", name: "per PR", note: "judge runs do not record their PR", whole: true }] },
  { id: "review", name: "Review steps", phases: ["review"], says: "pr-check, verdicts, ready-check, thread resolve", parts: [
    { id: "review-step", name: "per step: pr-check, verdicts, ready-check, thread resolve", note: "one figure for all review steps; none is recorded apiece", whole: true }] },
  { id: "tests", name: "Tests", phases: ["tests"], says: "impacted suites, quiet-run", parts: [
    { id: "tests-run", name: "per suite run", note: "suite runs log seconds by head, not dollars", whole: true }] },
  { id: "relmgr", name: "Release manager", phases: ["release-mgr"], says: "headless release manager runs", parts: [
    { id: "relmgr-run", name: "release judges and the manager's own turns", note: "release judge launches and the runs are not reconciled", whole: true }] },
  { id: "comms", name: "Comms and handover", phases: ["comms"], says: "results bullets, messages, locks", parts: [
    { id: "comms-step", name: "per step: results bullets, messages, locks", note: "one figure for all comms steps", whole: true }] },
  { id: "critic", name: "Critic", phases: ["critic"], says: "critic runs", parts: [
    { id: "critic-pr", name: "per PR", note: "critic runs do not record their PR", whole: true }] },
  { id: "ship", name: "Ship", phases: ["ship"], says: "commit, push, PR open, merge", parts: [
    { id: "ship-step", name: "per step: commit, push, PR open, merge", note: "one figure for all ship steps", whole: true }] },
  { id: "tickets", name: "Tickets", phases: ["ticket-filing", "ticket-read"], says: "filing and reading tickets", parts: [
    { id: "tickets-filing", name: "filing", note: "workers and others; the chief's own are in Chief turns", of: phaseIs("ticket-filing") },
    { id: "tickets-reads", name: "reads", note: "workers and others; the chief's own are in Chief turns", of: phaseIs("ticket-read") }] },
  { id: "ci", name: "CI", phases: ["ci"], says: "check-ci waits and triage", parts: [
    { id: "ci-step", name: "waits and triage apart", note: "one figure for check-ci waits and triage", whole: true }] },
  { id: "skills", name: "Skill and tool calls", phases: ["tool-load", "skill"], says: "tool search and skills", parts: [
    { id: "skills-tool", name: "tool search", note: "calls after a tool search", of: phaseIs("tool-load") },
    { id: "skills-skill", name: "skills", note: "calls after a skill runs", of: phaseIs("skill") }] },
  { id: "vm", name: "VM", phases: ["vm"], says: "test VM steps", parts: [
    { id: "vm-run", name: "per VM run", note: "no record splits it by VM run", whole: true }] },
  { id: "other", name: "Other", phases: [], says: "phases the page does not know", parts: [
    { id: "other-phases", name: "other phases", note: "a phase this page has no row for", of: () => true },
    { id: "other-probes", name: "graph probes and bots", note: "their sessions are not told apart from other sessions yet" }] },
];

const round = (n: number, dp: number) => Math.round(n * 10 ** dp) / 10 ** dp;
const sum = (rows: PhaseCostRow[]) => (rows.every((r) => r.usd == null) ? null : round(rows.reduce((a, r) => a + (r.usd ?? 0), 0), 4));
const pct = (part: number | null, whole: number | null) => (part == null || !whole ? null : round((part / whole) * 100, 1));
const markOf = (rows: PhaseCostRow[]): Mark => (rows.some((r) => r.mark === "unpriced") ? "unpriced" : rows.some((r) => r.mark === "derived") ? "derived" : "counted");
const money = (n: number) => n.toFixed(1);

export function buildCostModel(all: PhaseCostRow[], day?: string): CostModel {
  const days = [...new Set(all.filter((r) => DAY_RE.test(r.day)).map((r) => r.day))].sort().reverse();
  if (day && !days.includes(day)) return { state: "nodata", day, days, ...EMPTY };
  const picked = day ?? days[0];
  if (!picked) return { state: "nodata", day: null, days: [], ...EMPTY };
  const rows = all.filter((r) => r.day === picked && r.calls > 0);

  const sessions = new Set(rows.map((r) => r.session));
  const unknown = new Set(rows.filter((r) => !r.class || r.class === "unknown" || r.class === "other").map((r) => r.session));
  const roleNote = unknown.size * 2 > sessions.size ? `Most session roles are unknown (${unknown.size} of ${sessions.size}). Shares by role are incomplete.` : undefined;
  const known = new Set(GROUPS.flatMap((g) => g.phases));
  const inGroup = (g: GroupDef, r: PhaseCostRow) => (g.id === "other" ? !known.has(r.phase) : g.phases.includes(r.phase));
  const total = sum(rows);

  const phases = GROUPS.flatMap((g, order) => {
    const mine = rows.filter((r) => inGroup(g, r));
    if (!mine.length) return [];
    const usd = sum(mine);
    const parts: CostPart[] = g.parts.flatMap((d): CostPart[] => {
      if (!d.of) return [{ id: d.id, name: d.name, note: d.note, usd: d.whole ? usd : null, share: d.whole ? pct(usd, usd) : null, mark: "nocount" }];
      const own = mine.filter(d.of);
      if (!own.length) return [];
      const u = sum(own);
      return [{ id: d.id, name: d.name, note: d.note, usd: u, share: pct(u, usd), mark: markOf(own) }];
    });
    parts.sort((a, b) => (b.usd ?? -1) - (a.usd ?? -1));
    const made = parts.filter((p) => p.mark !== "nocount" && p.usd).map((p) => `${p.name} ${money(p.usd!)}`).join(" · ") || g.says;
    return [{ order, phase: { id: g.id, name: g.name, usd, share: pct(usd, total), mark: markOf(mine), made, parts } as CostPhase }];
  }).sort((a, b) => (b.phase.usd ?? -1) - (a.phase.usd ?? -1) || a.order - b.order).map((x) => x.phase);

  const byModel = new Map<string, PhaseCostRow[]>();
  for (const r of rows) { const k = modelLabel(r.model); byModel.set(k, [...(byModel.get(k) ?? []), r]); }
  const models = [...byModel].map(([model, rs]) => ({ model, usd: sum(rs) })).sort((a, b) => (b.usd ?? -1) - (a.usd ?? -1));
  return { state: "ok", day: picked, days, roleNote, usd: total, mark: rows.some((r) => r.mark === "unpriced") ? "unpriced" : "counted", calls: rows.reduce((a, r) => a + r.calls, 0), models, phases, basis: BASIS, coverageNote: COVERAGE_NOTE };
}

export const storeFile = (env: Env) => join(env.HIMMEL_USAGE_STORE || join(env.HOME ?? "", ".himmel", "state", "usage"), "records.jsonl");

export const T3_BASIS = "T3 Code's own stored turn usage, read-only, at list prices from scripts/lanes/lib/model-prices.tsv; not invoices. " +
  "Models come from the turn, then its run's model selection, then the session. The provider is the billing plan; the vendor is the maker of the model, whichever plan bills it. " +
  "A turn with multiple models, no model, or a model with no price row has tokens and no dollars; a provider that reports no usage has neither. " +
  "Partial usage is counted as far as the turn records it. Helper usage a turn records apart is added, split between new and cached input " +
  "like the turn's own input, so it is derived. Helper usage is priced at the turn's own model, so figures per model can be off. A T3 Claude session whose transcript the phase table already counts " +
  "shows tokens only, so no dollars are added twice; a Claude session absent from the phase table is priced here. " +
  "Days are this machine's local days, as in T3 Code's usage view. T3 Code also counts sessions it did not start; this card does not. Antigravity reads low here against T3 Code's own history.";
const T3_PLAN: Record<string, string> = { claudeAgent: "Claude", codex: "Codex", antigravity: "Antigravity", cursor: "Grok Build", grok: "Grok", acpRegistry: "ACP registry" };
const t3Plan = (driver: string) => Object.hasOwn(T3_PLAN, driver) ? T3_PLAN[driver] : plain(driver);
const t3ModelName = (model: string | null) => model ? modelLabel(model).replace(/(\d)-(\d)(?=-|$)/g, "$1.$2").replace(/-/g, " ").replace(/\b\w/g, (c) => c.toUpperCase()).replace(/\bGpt\b/g, "GPT") : "unknown model";
const T3_VENDORS: [RegExp, string][] = [[/^claude/i, "Claude"], [/^gemini/i, "Gemini"], [/^gpt/i, "GPT"], [/^grok/i, "Grok"]];
const t3Vendor = (model: string | null) => T3_VENDORS.find(([re]) => re.test(model ?? ""))?.[1] ?? "unknown vendor";
const t3ModelPlan = (t: T3Turn) => `${t3ModelName(t.model)} · ${t3Plan(t.driver)}`;
const T3_THREAD_CAP = 30;

export type T3Turn = { id: string; run: string | null; ended: string; day: string; thread: string; title: string; session: string | null; driver: string; model: string | null; avail: boolean; in: number; out: number; cache_read: number; cache_write: number; ttl1h: boolean; partial: boolean; helpers: boolean; ownInput: number };
export type T3Line = { id: string; name: string; note: string; turns: number; in: number; out: number; cache_read: number; cache_write: number; usd: number | null; share: number | null; mark: Mark; incomplete: boolean };
export type T3Section = {
  state: "ok" | "nodata" | "nostore" | "error"; day: string | null; days: string[]; usd: number | null; full: number | null; mark: Mark; fullMark: Mark; fullUnpriced: number; turns: number;
  providers: T3Line[]; vendors: T3Line[]; models: T3Line[]; threads: T3Line[]; moreThreads: number; basis: string; reason?: string;
};
const T3_EMPTY = { usd: null, full: null, mark: "nocount" as Mark, fullMark: "nocount" as Mark, fullUnpriced: 0, turns: 0, providers: [], vendors: [], models: [], threads: [], moreThreads: 0, basis: T3_BASIS };

export const t3File = (env: Env) => {
  const home = env.T3CODE_HOME || (env.HOME ? join(env.HOME, ".t3") : "");
  return home ? join(home, "userdata", "statev2.sqlite") : "";
};
const count = (v: unknown) => (typeof v === "number" && Number.isFinite(v) && v >= 0 ? v : 0);
function localDay(zone: string | undefined): (at: string) => string | null {
  const opts = { year: "numeric", month: "2-digit", day: "2-digit" } as const;
  let format: Intl.DateTimeFormat;
  try { format = new Intl.DateTimeFormat("en-CA", { ...opts, timeZone: zone || undefined }); }
  catch { format = new Intl.DateTimeFormat("en-CA", opts); }
  return (at) => {
    const t = Date.parse(at);
    if (Number.isNaN(t)) return null;
    const part = Object.fromEntries(format.formatToParts(t).map((p) => [p.type, p.value]));
    return `${part.year}-${part.month}-${part.day}`;
  };
}

/** One turn's tokens; what its helpers used is added, split between new and cached input like the turn's own. */
function tokensOf(usage: string | null) {
  let u: Record<string, unknown> | null = null;
  try { u = usage ? JSON.parse(usage) : null; } catch { u = null; }
  const partial = u?.usageStatus === "partial";
  let avail = u?.usageStatus === "complete";
  const helper = (u?.otherUsage ?? null) as { inputTokens?: unknown; outputTokens?: unknown } | null;
  if (partial && [u!.inputTokens, u!.outputTokens, u!.cachedInputTokens, u!.cacheCreationTokens, helper?.inputTokens, helper?.outputTokens].some((n) => count(n) > 0)) avail = true;
  const input = avail ? count(u!.inputTokens) : 0, cached = avail ? count(u!.cachedInputTokens) : 0, written = avail ? count(u!.cacheCreationTokens) : 0;
  let fresh = Math.max(0, input - cached - written), read = cached, wrote = written, out = avail ? count(u!.outputTokens) : 0;
  const other = avail ? helper : null;
  const otherIn = Math.floor(count(other?.inputTokens)), otherOut = Math.floor(count(other?.outputTokens));
  const own = fresh + cached + written;
  if (otherIn) {
    const moreRead = own ? Math.round((otherIn * cached) / own) : 0, moreWrote = own ? Math.min(Math.round((otherIn * written) / own), otherIn - moreRead) : 0;
    read += moreRead; wrote += moreWrote; fresh += otherIn - moreRead - moreWrote;
  }
  out += otherOut;
  return { avail, partial: avail && partial, helpers: otherIn + otherOut > 0, ownInput: own, in: fresh, out, cache_read: read, cache_write: wrote };
}

/** ids: only these turns, each read by its key. span: only the turns that ended between these two times. */
export function readT3Turns(env: Env, ids?: string[], span?: [from: string, to: string]): T3Turn[] | null {
  const file = t3File(env);
  if (!file || !existsSync(file)) return null;
  let db: Database | undefined;
  try {
    db = openReadOnly(Database, file) as Database;
    db.exec("PRAGMA busy_timeout = 3000");
    const rows = db.query(
      `SELECT t.provider_turn_id AS id, a.run_id AS run, t.thread_id AS thread, th.title AS title, json_extract(pt.payload_json, '$.nativeThreadRef.nativeId') AS session, json_extract(t.payload_json, '$.nativeTurnRef.driver') AS driver, t.completed_at AS at,
        CASE WHEN json_array_length(t.payload_json, '$.turnTokenUsage.models') > 1 THEN NULL ELSE
          coalesce(CASE WHEN json_type(t.payload_json, '$.model') = 'text' THEN nullif(json_extract(t.payload_json, '$.model'), '') END,
            CASE WHEN json_array_length(t.payload_json, '$.turnTokenUsage.models') = 1 AND json_type(t.payload_json, '$.turnTokenUsage.models[0]') = 'text'
              THEN nullif(json_extract(t.payload_json, '$.turnTokenUsage.models[0]'), '') END,
            CASE WHEN json_type(r.payload_json, '$.modelSelection.model') = 'text' THEN nullif(json_extract(r.payload_json, '$.modelSelection.model'), '') END,
            s.model) END AS model,
        json_extract(t.payload_json, '$.turnTokenUsage') AS usage, json_extract(t.payload_json, '$.tokenUsage.promptCacheTtlMs') AS ttl
       FROM orchestration_v2_projection_provider_turns t
       LEFT JOIN orchestration_v2_projection_threads th ON th.thread_id = t.thread_id
       LEFT JOIN orchestration_v2_projection_provider_threads pt ON pt.provider_thread_id = t.provider_thread_id
       LEFT JOIN orchestration_v2_projection_provider_sessions s ON s.provider_session_id = pt.provider_session_id
       LEFT JOIN orchestration_v2_projection_run_attempts a ON a.attempt_id = t.run_attempt_id
       LEFT JOIN orchestration_v2_projection_runs r ON r.run_id = a.run_id
       WHERE t.completed_at > ''${ids ? " AND t.provider_turn_id IN (SELECT value FROM json_each(?))" : ""}${span ? " AND t.completed_at BETWEEN ? AND ?" : ""}`,
    ).all(...(ids ? [JSON.stringify(ids)] : []), ...(span ?? [])) as { id: string; run: string | null; thread: string; title: string | null; session: string | null; driver: string | null; at: string; model: string | null; usage: string | null; ttl: number | null }[];
    const turns: T3Turn[] = [];
    const dayOf = localDay(env.TZ);
    for (const r of rows) {
      const day = dayOf(String(r.at));
      if (!day || !DAY_RE.test(day) || typeof r.driver !== "string" || !r.driver) continue;
      turns.push({
        id: r.id, run: r.run, ended: String(r.at), day, thread: r.thread, title: r.title ?? "", session: typeof r.session === "string" && r.session ? r.session : null, driver: r.driver, model: typeof r.model === "string" && r.model ? r.model : null,
        ...tokensOf(r.usage), ttl1h: (r.ttl ?? 0) >= 3_600_000,
      });
    }
    return turns;
  } catch { return null; } finally { db?.close(); }
}

export function t3Dollars(t: T3Turn, prices: ReturnType<typeof loadPrices>): number | null {
  const row = t.avail ? priceFor(t.model ?? "", prices, t.ownInput) : null;
  return row ? (t.in * row.input + t.out * row.output + t.cache_read * row.cacheRead + t.cache_write * (t.ttl1h ? row.cacheWrite1h : row.cacheWrite5m)) / 1e6 : null;
}

type Priced = T3Turn & { usd: number | null; full: number | null; unpriced: boolean; inphase: boolean };
const T3_RANK: Record<Mark, number> = { counted: 0, derived: 0, inphase: 1, unpriced: 1, nocount: 2 };

function t3Line(id: string, name: string, ts: Priced[], total: number | null, extra: string[]): T3Line {
  const usd = ts.some((t) => t.usd != null) ? round(ts.reduce((a, t) => a + (t.usd ?? 0), 0), 4) : null;
  const none = ts.filter((t) => !t.avail).length;
  const mark: Mark = none === ts.length ? "nocount" : ts.every((t) => t.inphase) ? "inphase" : ts.some((t) => t.unpriced) ? "unpriced" : ts.some((t) => t.helpers) ? "derived" : "counted";
  const models = [...new Set(ts.map((t) => t.model).filter(Boolean).map((m) => plain(m!)).filter(Boolean))].sort();
  const counted = ts.some((t) => t.inphase) ? "Claude dollars are in the phase table" : "";
  const part = ts.filter((t) => t.partial).length, helped = ts.filter((t) => t.helpers).length;
  const note = [...extra, models.join(", "), counted, part ? `${part} of ${ts.length} turns have partial usage` : "", helped ? `${helped} of ${ts.length} turns include helper usage` : "", none ? `${none} of ${ts.length} turns carry no usage` : ""].filter(Boolean).join(" · ");
  const sumOf = (k: "in" | "out" | "cache_read" | "cache_write") => ts.reduce((a, t) => a + t[k], 0);
  return { id, name, note, turns: ts.length, in: sumOf("in"), out: sumOf("out"), cache_read: sumOf("cache_read"), cache_write: sumOf("cache_write"), usd, share: pct(usd, total), mark, incomplete: ts.some((t) => !t.inphase && (!t.avail || t.partial)) };
}
export type T3Day = { turns: T3Turn[]; days: string[] };
/** The turns of one day, without a day those of the newest, and every day that has some. Whole turns are long, so only those of the day are read. */
export function readT3Day(env: Env, day?: string): T3Day | null {
  const file = t3File(env);
  if (!file || !existsSync(file)) return null;
  let db: Database | undefined, parts: { first: string; last: string }[];
  try {
    db = openReadOnly(Database, file) as Database;
    db.exec("PRAGMA busy_timeout = 3000");
    parts = db.query("SELECT min(completed_at) AS first, max(completed_at) AS last FROM orchestration_v2_projection_provider_turns WHERE completed_at > '' GROUP BY substr(completed_at, 1, 15) ORDER BY 1").all() as { first: string; last: string }[];
  } catch { return null; } finally { db?.close(); }
  const dayOf = localDay(env.TZ), spans = new Map<string, [string, string]>();
  for (const { first, last } of parts) for (const at of [first, last]) {
    const d = dayOf(at);
    if (d && DAY_RE.test(d)) spans.set(d, [spans.get(d)?.[0] ?? first, last]);
  }
  for (;;) {
    const days = [...spans.keys()].sort().reverse(), picked = day ?? days[0], span = spans.get(picked);
    if (!span) return { turns: [], days };
    const turns = readT3Turns(env, undefined, span)?.filter((t) => t.day === picked);
    if (!turns) return null;
    if (turns.length) return { turns, days };
    spans.delete(picked);
  }
}

const byBiggest = (a: T3Line, b: T3Line) => (b.usd ?? -1) - (a.usd ?? -1) || T3_RANK[a.mark] - T3_RANK[b.mark] || a.name.localeCompare(b.name);

export function buildT3Section(turns: T3Turn[] | null, day?: string, phaseSessions: ReadonlySet<string> = new Set(), days = [...new Set((turns ?? []).map((t) => t.day))].sort().reverse()): T3Section {
  if (!turns) return { state: "nostore", day: day ?? null, days: [], ...T3_EMPTY };
  const picked = day ?? days[0];
  if (!picked || !days.includes(picked)) return { state: "nodata", day: picked ?? null, days, ...T3_EMPTY };
  let prices: ReturnType<typeof loadPrices> = [];
  try { prices = loadPrices(); } catch { prices = []; }
  const mine: Priced[] = turns.filter((t) => t.day === picked).map((t) => {
    const inphase = t.driver === "claudeAgent" && t.session != null && phaseSessions.has(t.session);
    const full = t3Dollars(t, prices);
    return { ...t, usd: inphase ? null : full, full, unpriced: t.avail && !inphase && full == null, inphase };
  });
  const full = mine.some((t) => t.full != null) ? round(mine.reduce((a, t) => a + (t.full ?? 0), 0), 4) : null;
  const total = mine.some((t) => t.usd != null) ? round(mine.reduce((a, t) => a + (t.usd ?? 0), 0), 4) : null;
  const helped = mine.some((t) => t.helpers);
  const fullUnpriced = mine.filter((t) => t.avail && t.full == null).length;
  const helpedTotal = mine.some((t) => t.helpers && t.usd != null);
  const group = (key: (t: Priced) => string) => {
    const m = new Map<string, Priced[]>();
    for (const t of mine) {
      const list = m.get(key(t));
      if (list) list.push(t); else m.set(key(t), [t]);
    }
    return m;
  };
  const providers = [...group((t) => t.driver)].map(([id, ts]) => t3Line(id, t3Plan(id), ts, total, [])).sort(byBiggest);
  const vendors = [...group((t) => t3Vendor(t.model))].map(([id, ts]) => t3Line(id, id, ts, total, [`billed on ${[...new Set(ts.map((t) => t3Plan(t.driver)))].sort().join(", ")}`])).sort(byBiggest);
  const models = [...group((t) => JSON.stringify([t.driver, t.model]))].map(([id, ts]) => t3Line(plain(id), t3ModelPlan(ts[0]), ts, total, [])).sort(byBiggest);
  const threads = [...group((t) => t.thread)].map(([id, ts]) =>
    t3Line(id, plain(ts[0].title) || "untitled thread", ts, total, [...new Set(ts.map(t3ModelPlan))].sort())).sort(byBiggest);
  return {
    state: "ok", day: picked, days, usd: total, full, mark: mine.some((t) => t.unpriced) ? "unpriced" : mine.every((t) => !t.avail) ? "nocount" : total == null ? "inphase" : helpedTotal ? "derived" : "counted",
    fullMark: fullUnpriced ? "unpriced" : full == null ? "nocount" : helped ? "derived" : "counted", fullUnpriced,
    turns: mine.length, providers, vendors, models, threads: threads.slice(0, T3_THREAD_CAP), moreThreads: Math.max(0, threads.length - T3_THREAD_CAP), basis: T3_BASIS,
  };
}

export const ROUTE_BASIS = "What was asked is the route ledger's ask row, else the call's own model and effort, else the agent definition's pin; what ran is read from the transcripts. " +
  "A launch whose route id has no ledger row counts as no route. Launches before the ledger's first row are baseline and show the pin against what ran. A call that cannot be joined to its transcript is unknown, never no drift.";
const NOT_RECORDED = ["design and docs routes with kind drift"];

export type RouteCallRow = {
  kind: "route-call"; day: string; session: string; tool_use_id: string; call: "session" | "helper"; agent_type?: string; ask_source: string; route_id: string;
  rule?: string; asked_model?: string; asked_effort?: string; effective_model: string; effective_effort: string; drift: string;
  pin_tier?: string; pin_drift?: "over" | "under" | "none" | null;
  calls?: number; calls_over_100k?: number;
};
export const OVER_STEP_FLAG = 0.2;
export type LedgerRow = {
  event: string; route_id?: string; rule?: string; authority?: string; pointer?: string; session?: string; time?: string; refusal?: string; asked?: Record<string, string>; ranked?: boolean; class?: string;
  direction?: string; reason?: string; cost_delta?: number | null; ticket?: string; leg?: string; tool_use_id?: string;
  outcome?: string; spare?: { account?: string; at?: string };
};
export type T3OpusLine = { kind: string; session: string; threads: number };
export type RouteLine = {
  id: string; name: string; baseline: boolean; launches: number; asked: string; effective: string; drift: number; callDrift: number; pinDrift: number; pinned: number; pinUnknown: number; unknown: number;
  calls: number; over: number; share: number | null; haikuShare: number | null; flag: boolean;
};
export type RouteStep = { authority: string; steps: number; chiefs: number };
export type HaikuMiss = { asks: number; stepped: number; noSession: number; rate: number | null };
function haikuMisses(ledger: LedgerRow[], dayOf: (l: LedgerRow) => string, picked: string): HaikuMiss {
  const leafRules = new Set(ledger.filter((l) => l.event === "ask" && l.class === "leaf" && l.rule).map((l) => l.rule));
  const open = new Map<string, LedgerRow[]>();
  let asks = 0, stepped = 0, noSession = 0;
  const keyOf = (l: LedgerRow) => JSON.stringify([l.rule, l.session ?? null, l.ticket ?? null, l.leg ?? null]);
  const stronger = (l: LedgerRow) => ((l.event === "ask" || l.event === "step") && !!l.class && l.class !== "leaf") || (l.event === "deviation" && l.direction === "up");
  const launched = new Map<string, Set<string>>();
  const repeated = new Set<LedgerRow>();
  for (const l of [...ledger].reverse()) {
    const key = keyOf(l);
    const ids = launched.get(key) ?? new Set<string>();
    if (stronger(l) && l.tool_use_id) launched.set(key, ids.add(l.tool_use_id));
    else if (stronger(l) && l.event === "ask") {
      const [id] = ids;
      if (id !== undefined && ids.delete(id)) repeated.add(l);
    }
  }
  for (const l of ledger) {
    if (!l.rule || !leafRules.has(l.rule)) continue;
    const key = keyOf(l);
    if (l.event === "ask" && l.class === "leaf") {
      if (!l.session) {
        if (dayOf(l) === picked) noSession++;
        continue;
      }
      if (dayOf(l) === picked) asks++;
      const list = open.get(key);
      if (list) list.push(l); else open.set(key, [l]);
    } else if (stronger(l)) {
      if (repeated.has(l)) continue;
      const from = open.get(key)?.pop();
      if (from && dayOf(from) === picked) stepped++;
    }
  }
  return { asks, stepped, noSession, rate: asks > 0 ? stepped / asks : null };
}
function deviationSummary(rows: LedgerRow[]) {
  const reasons = new Map<string, number>();
  let up = 0, down = 0, delta = 0, priced = 0;
  for (const row of rows) {
    if (row.direction === "up") up++;
    if (row.direction === "down") down++;
    if (typeof row.cost_delta === "number" && Number.isFinite(row.cost_delta)) { delta += row.cost_delta; priced++; }
    if (typeof row.reason === "string") {
      const reason = row.reason;
      reasons.set(reason, (reasons.get(reason) ?? 0) + 1);
    }
  }
  const topReasons = [...reasons].sort((a, b) => b[1] - a[1]).slice(0, 5).map(([reason, count]) => ({ reason, count }));
  return { count: rows.length, up, down, topReasons, costDelta: priced && priced === rows.length ? delta / priced : "unpriced" };
}

export type RouteSection = {
  deviations?: ReturnType<typeof deviationSummary>; weeklyDeviations?: string;
  state: "ok" | "nodata" | "nostore"; day: string | null; launches: number; noRoute: number; drift: number; callDrift: number; pinDrift: number; unknown: number; unranked: number;
  lines: RouteLine[]; steps: RouteStep[]; haikuMiss: HaikuMiss; buildsNoEstimate: number; t3Opus: T3OpusLine[]; t3NoRoute: number; notRecorded: string[]; basis: string; reason?: string;
};
const ROUTE_EMPTY = { launches: 0, noRoute: 0, drift: 0, callDrift: 0, pinDrift: 0, unknown: 0, unranked: 0, lines: [], steps: [], haikuMiss: { asks: 0, stepped: 0, noSession: 0, rate: null }, buildsNoEstimate: 0, t3Opus: [], t3NoRoute: 0, notRecorded: NOT_RECORDED, basis: ROUTE_BASIS };

function t3Counts(rows: LedgerRow[]): { t3Opus: T3OpusLine[]; t3NoRoute: number } {
  const started = rows.filter((l) => l.event === "t3-launch" && l.outcome !== "refused");
  const opus = new Map<string, T3OpusLine>();
  for (const l of started) {
    if (!/opus/i.test(l.asked?.model ?? "")) continue;
    const kind = l.asked?.kind || "none", session = l.session || "none";
    const line = opus.get(`${kind}|${session}`) ?? { kind, session, threads: 0 };
    line.threads++;
    opus.set(`${kind}|${session}`, line);
  }
  const t3Opus = [...opus.values()].sort((a, b) => b.threads - a.threads || a.kind.localeCompare(b.kind) || a.session.localeCompare(b.session));
  return { t3Opus, t3NoRoute: started.filter((l) => l.outcome === "bypass" || l.outcome === "unchecked").length };
}

const jsonLines = (file: string, keep: (line: string) => boolean): unknown[] => {
  let text: string;
  try { text = readFileSync(file, "utf8"); } catch { return []; }
  const out: unknown[] = [];
  for (const line of text.split("\n")) {
    if (!line || !keep(line)) continue;
    try { out.push(JSON.parse(line)); } catch { continue; }
  }
  return out;
};

export function readRouteCalls(env: Env): RouteCallRow[] {
  const latest = new Map<string, RouteCallRow>();
  for (const r of jsonLines(storeFile(env), (l) => l.includes('"route-call"')) as RouteCallRow[])
    if (r?.kind === "route-call" && typeof r.session === "string" && typeof r.day === "string" && DAY_RE.test(r.day)) latest.set(`${r.session}|${r.tool_use_id ?? ""}`, r);
  return [...latest.values()];
}
export const ledgerFile = (env: Env) => env.HIMMEL_ROUTE_LEDGER || join(dirname(storeFile(env)), "route-ledger.jsonl");
export const readRouteLedger = (env: Env): LedgerRow[] => (jsonLines(ledgerFile(env), () => true) as LedgerRow[]).filter((r) => r && typeof r.event === "string");

const seen = (values: string[]) => {
  const uniq = [...new Set(values)].sort();
  return uniq.length > 3 ? `${uniq.slice(0, 3).join(", ")} +${uniq.length - 3} more` : uniq.join(", ");
};

export function buildRouteSection(calls: RouteCallRow[], ledger: LedgerRow[], day?: string): RouteSection {
  const dayOf = (l: LedgerRow) => (typeof l.time === "string" ? l.time.slice(0, 10) : "");
  const ledgerDays = ledger.map(dayOf).filter((d) => DAY_RE.test(d));
  const days = [...new Set([...calls.map((r) => r.day), ...ledgerDays])].sort().reverse();
  const picked = day ?? days[0] ?? null;
  const mine = picked ? calls.filter((r) => r.day === picked) : [];
  if (!picked || !days.includes(picked)) return { state: "nodata", day: picked, ...ROUTE_EMPTY };

  const weekStart = Date.parse(picked) - 6 * 86400000;
  const recent = ledger.filter((l) => l.event === "deviation" && dayOf(l) <= picked && Date.parse(dayOf(l)) >= weekStart);
  const deviations = deviationSummary(recent.filter((l) => dayOf(l) === picked));
  const week = deviationSummary(recent);
  const weeklyDeviations = `Deviations in seven days: ${week.count} (${week.up} up, ${week.down} down)`;
  const ruleOf = new Map<string, string>();
  for (const l of ledger) if ((l.event === "ask" || l.event === "step" || l.event === "deviation") && l.route_id && l.rule) ruleOf.set(l.route_id, l.rule);
  const unrankedRoutes = new Set(ledger.filter((l) => l.event === "ask" && l.ranked === false && l.route_id).map((l) => l.route_id));
  const firstDay = [...ledgerDays].sort()[0] ?? null;
  type Group = { line: RouteLine; asked: string[]; effective: string[]; haikuCalls: number; haikuOver: number };
  const groups = new Map<string, Group>();
  let noRoute = 0;
  for (const r of mine) {
    const routed = r.route_id !== "none" && ruleOf.has(r.route_id);
    const who = plain(r.agent_type || r.call) || r.call;
    if (!routed) noRoute++;
    const baseline = !routed && (firstDay == null || r.day < firstDay);
    const id = routed ? `rule:${ruleOf.get(r.route_id)}` : `${baseline ? "baseline" : "none"}:${who}`;
    const name = routed ? `Rule ${ruleOf.get(r.route_id)}` : baseline ? `Before the ledger: ${who}` : `No route: ${who}`;
    let g = groups.get(id);
    if (!g) { g = { line: { id, name, baseline, launches: 0, asked: "", effective: "", drift: 0, callDrift: 0, pinDrift: 0, pinned: 0, pinUnknown: 0, unknown: 0, calls: 0, over: 0, share: null, haikuShare: null, flag: false }, asked: [], effective: [], haikuCalls: 0, haikuOver: 0 }; groups.set(id, g); }
    g.line.launches++;
    const calls = count(r.calls), over = Math.min(count(r.calls_over_100k), calls);
    g.line.calls += calls;
    g.line.over += over;
    if (/haiku/i.test(r.effective_model)) { g.haikuCalls += calls; g.haikuOver += over; }
    if (["model", "effort", "both"].includes(r.drift)) { g.line.drift++; g.line.callDrift++; }
    if (r.pin_drift === "over" || r.pin_drift === "under") g.line.pinDrift++;
    if (r.pin_drift === "over" || r.pin_drift === "under" || r.pin_drift === "none") g.line.pinned++;
    else if (r.pin_tier) g.line.pinUnknown++;
    if (r.drift === "unknown") g.line.unknown++;
    const pin = baseline && r.ask_source !== "pin" && r.pin_tier ? ` (pin ${plain(r.pin_tier)})` : "";
    if (r.asked_model || r.asked_effort) g.asked.push(`${plain(r.asked_model ?? "") || "-"}/${r.asked_effort ?? "-"}${pin}`);
    g.effective.push(`${plain(r.effective_model) || "unknown"}/${r.effective_effort || "unknown"}`);
  }
  const lines = [...groups.values()].map((g) => {
    const share = g.line.calls > 0 ? g.line.over / g.line.calls : null;
    const haikuShare = g.haikuCalls > 0 ? g.haikuOver / g.haikuCalls : null;
    return { ...g.line, asked: seen(g.asked) || "not asked", effective: seen(g.effective), share, haikuShare, flag: haikuShare !== null && haikuShare > OVER_STEP_FLAG };
  })
    .sort((a, b) => b.launches - a.launches || a.id.localeCompare(b.id));

  const stepRows = ledger.filter((l) => l.event === "step" && dayOf(l) === picked && l.authority);
  const byAuthority = new Map<string, { steps: number; chiefs: Set<string> }>();
  for (const l of stepRows) {
    const a = byAuthority.get(l.authority!) ?? { steps: 0, chiefs: new Set<string>() };
    a.steps++;
    if (l.session) a.chiefs.add(l.session);
    byAuthority.set(l.authority!, a);
  }
  const steps = [...byAuthority].map(([authority, a]) => ({ authority, steps: a.steps, chiefs: a.chiefs.size })).sort((a, b) => b.steps - a.steps || a.authority.localeCompare(b.authority));
  const haikuMiss = haikuMisses(ledger, dayOf, picked);
  const buildsNoEstimate = ledger.filter((l) => l.event === "ask" && dayOf(l) === picked && l.asked?.kind === "build" && !l.asked.estimate).length;
  return {
    state: "ok", day: picked, deviations, weeklyDeviations, launches: mine.length, noRoute, drift: lines.reduce((a, l) => a + l.drift, 0),
    callDrift: lines.reduce((a, l) => a + l.callDrift, 0), pinDrift: lines.reduce((a, l) => a + l.pinDrift, 0), unknown: lines.reduce((a, l) => a + l.unknown, 0),
    unranked: mine.filter((r) => unrankedRoutes.has(r.route_id)).length, lines, steps, haikuMiss, buildsNoEstimate,
    ...t3Counts(ledger.filter((l) => dayOf(l) === picked)), notRecorded: NOT_RECORDED, basis: ROUTE_BASIS,
  };
}

export const FABLE_BASIS = "Fable dollars are phase-cost rows whose every model is Fable, at list prices, split by the login the verdict ledger says was in use at each call; a row that mixes Fable with another model is shown apart and not priced as Fable. " +
  "A run counts once, as spare (its route id names a route ledger row with a spare field), routed on the ledger without one, or unrouted. A helper's dollars are in the Fable total but not joined to its route row. " +
  "The allowance used at a reset is the last verdict ledger reading of that login before it.";
export type VerdictRow = { ts?: string; account?: string; seven_day?: string; seven_day_reset?: string; fable_used?: string; fable_reset?: string };
export type SpareReading = { value: "yes" | "no" | "unknown" | "idle"; account?: string; left?: string; reset_in?: string };
export type RouteJoin = { calls: RouteCallRow[]; ledger: LedgerRow[] };
export type FableLogin = {
  account: string; week: string | null; used_at_reset: number | null; window: "fable" | "weekly" | null;
  fable_usd: number | null; fable_calls: number; mixed_usd: number | null; mixed_calls: number;
  spare_runs: number; routed_runs: number; unrouted_runs: number; spare_usd: number | null; reading?: SpareReading;
};
export type LoginWeek = { account: string; reset_at: string; weekly_used: number | null; fable_used: number | null; fable_reset_at: string | null; seen_at: string };
export type FableSection = { state: "ok" | "nodata" | "nostore"; reading: SpareReading | null; rows: FableLogin[]; logins: LoginWeek[]; basis: string; reason?: string };

const DAY_S = 86_400;
const epoch = (iso: unknown): number | null => {
  const t = typeof iso === "string" ? Date.parse(iso) : NaN;
  return Number.isNaN(t) ? null : t / 1000;
};
const isFable = (m: string) => /fable/i.test(m);
const fableKind = (r: PhaseCostRow): "fable" | "mixed" | null => {
  const ms = r.model.split(",").filter(Boolean);
  return ms.length && ms.every(isFable) ? "fable" : ms.some(isFable) ? "mixed" : null;
};
const num = (v: unknown) => (typeof v === "string" && v !== "" && Number.isFinite(Number(v)) ? Number(v) : null);

const isoOf = (s: number) => new Date(s * 1000).toISOString().replace(".000Z", "Z");

export function buildLoginWeeks(verdictLedger: VerdictRow[], nowS: number): LoginWeek[] {
  const latest = new Map<string, { t: number; v: VerdictRow; reset: number }>();
  for (const v of verdictLedger) {
    const t = epoch(v.ts), reset = epoch(v.seven_day_reset);
    if (t === null || reset === null || reset <= nowS || !v.account || !/^[0-9a-f]{16}$/.test(v.account)) continue;
    if (t >= (latest.get(v.account)?.t ?? -Infinity)) latest.set(v.account, { t, v, reset });
  }
  return [...latest].sort((a, b) => a[1].reset - b[1].reset || a[0].localeCompare(b[0])).map(([account, { t, v, reset }]) => {
    const fableReset = epoch(v.fable_reset);
    return { account, reset_at: isoOf(reset), weekly_used: num(v.seven_day), fable_used: num(v.fable_used), fable_reset_at: fableReset === null ? null : isoOf(fableReset), seen_at: isoOf(t) };
  });
}

export function buildFableByLogin(phaseRows: PhaseCostRow[], verdictLedger: VerdictRow[], routeRows: RouteJoin, reading: SpareReading | null): FableSection {
  const resets = new Map<string, number[]>();
  const readings = new Map<string, { t: number; used: number; window: "fable" | "weekly" }[]>();
  for (const v of verdictLedger) {
    const t = epoch(v.ts), a = v.account;
    if (t === null || !a || a === "?") continue;
    const reset = epoch(v.seven_day_reset);
    if (reset !== null) { const list = resets.get(a) ?? []; list.push(reset); resets.set(a, list); }
    const fable = num(v.fable_used), weekly = num(v.seven_day);
    const used = fable ?? weekly;
    if (used !== null) { const list = readings.get(a) ?? []; list.push({ t, used, window: fable !== null ? "fable" : "weekly" }); readings.set(a, list); }
  }
  for (const [a, list] of resets) resets.set(a, [...new Set(list)].sort((x, y) => x - y));
  const weekOf = (account: string, day: string): number | null => {
    const start = epoch(`${day}T00:00:00Z`);
    return start === null ? null : (resets.get(account) ?? []).find((r) => r > start && r - 7 * DAY_S < start + DAY_S) ?? null;
  };

  const groups = new Map<string, FableLogin>();
  const at = (account: string, week: number | null): FableLogin => {
    const k = `${account}|${week}`;
    let g = groups.get(k);
    if (!g) {
      g = { account, week: week === null ? null : new Date(week * 1000).toISOString().replace(".000Z", "Z"), used_at_reset: null, window: null, fable_usd: null, fable_calls: 0, mixed_usd: null, mixed_calls: 0, spare_runs: 0, routed_runs: 0, unrouted_runs: 0, spare_usd: null };
      groups.set(k, g);
    }
    return g;
  };
  const add = (a: number | null, b: number | null) => (b === null ? a : (a ?? 0) + b);

  const spareOf = new Map<string, string>(), routed = new Set<string>();
  for (const l of routeRows.ledger) {
    if (!(l.event === "ask" || l.event === "step" || l.event === "deviation") || !l.route_id) continue;
    routed.add(l.route_id);
    if (l.spare && typeof l.spare === "object") spareOf.set(l.route_id, l.spare.account ?? "unknown");
  }
  const routeOfSession = new Map<string, string>();
  for (const c of routeRows.calls) if (c.call === "session" && c.route_id) routeOfSession.set(c.session, c.route_id);

  const ownCalls = new Map<string, Map<string, number>>(), kidCalls = new Map<string, Map<string, number>>();
  for (const r of phaseRows) {
    const kind = fableKind(r);
    if (!kind || r.calls <= 0) continue;
    const account = r.account ?? "unknown";
    const g = at(account, weekOf(account, r.day));
    if (kind === "fable") {
      g.fable_calls += r.calls;
      g.fable_usd = add(g.fable_usd, r.usd);
      const [calls, owner] = r.parent === null ? [ownCalls, r.session] : [kidCalls, r.parent];
      const per = calls.get(owner) ?? new Map<string, number>();
      per.set(account, (per.get(account) ?? 0) + r.calls);
      calls.set(owner, per);
      if (r.parent === null && spareOf.has(routeOfSession.get(r.session) ?? "")) g.spare_usd = add(g.spare_usd, r.usd);
    } else {
      g.mixed_calls += r.calls;
      g.mixed_usd = add(g.mixed_usd, r.usd);
    }
  }

  const runDay = new Map<string, string>();
  const runs = new Map<string, { session: string; route: string; helper: boolean }>();
  for (const r of phaseRows) if (fableKind(r) === "fable" && r.parent === null && r.calls > 0) { runs.set(r.session, { session: r.session, route: routeOfSession.get(r.session) ?? "none", helper: false }); runDay.set(r.session, [runDay.get(r.session) ?? r.day, r.day].sort()[0]); }
  for (const c of routeRows.calls) {
    if (!isFable(c.effective_model)) continue;
    const key = c.call === "session" ? c.session : `${c.session}|${c.tool_use_id}`;
    runs.set(key, { session: c.session, route: c.route_id, helper: c.call !== "session" });
    runDay.set(key, [runDay.get(key) ?? c.day, c.day].sort()[0]);
  }
  for (const [key, run] of runs) {
    const spare = spareOf.get(run.route);
    const per = run.helper ? kidCalls.get(run.session) ?? ownCalls.get(run.session) : ownCalls.get(run.session) ?? kidCalls.get(run.session);
    const account = spare ?? (per ? [...per].sort((a, b) => b[1] - a[1] || a[0].localeCompare(b[0]))[0][0] : "unknown");
    const g = at(account, weekOf(account, runDay.get(key)!));
    if (spare !== undefined) g.spare_runs++;
    else if (routed.has(run.route)) g.routed_runs++;
    else g.unrouted_runs++;
  }

  for (const g of groups.values()) {
    for (const k of ["fable_usd", "mixed_usd", "spare_usd"] as const) if (g[k] !== null) g[k] = round(g[k]!, 4);
    if (g.week === null) continue;
    const reset = epoch(g.week)!;
    const last = (readings.get(g.account) ?? []).filter((x) => x.t <= reset).sort((a, b) => a.t - b.t).at(-1);
    if (last) { g.used_at_reset = last.used; g.window = last.window; }
    if (reading && reading.account === g.account) g.reading = reading;
  }
  const rows = [...groups.values()].sort((a, b) => (b.week ?? "").localeCompare(a.week ?? "") || a.account.localeCompare(b.account));
  return { state: rows.length ? "ok" : "nodata", reading, rows, logins: [], basis: FABLE_BASIS };
}

type StoreRows = { phase: PhaseCostRow[]; calls: RouteCallRow[] };
type Stamp = { size: number; mtimeMs: number; ino: number };
const CHUNK = 1 << 20;
const NONE: StoreRows = { phase: [], calls: [] };
const cached = new Map<string, Stamp & { rows: StoreRows }>();
const inflight = new Map<string, Promise<StoreRows>>();
let scans = 0, bytesRead = 0;
export const storeScans = () => scans;
export const storeBytes = () => bytesRead;

const KINDS = [Buffer.from('"phase-cost"'), Buffer.from('"route-call"')], NEWLINE = 10;
/** Keeps the last row of each call. Most lines are of other kinds, so the kinds are looked for in the bytes and only their lines become text. */
function folder() {
  const phase = new Map<string, PhaseCostRow>(), routes = new Map<string, RouteCallRow>();
  let rest: Buffer = Buffer.alloc(0);
  const line = (l: string) => {
    let r;
    try { r = JSON.parse(l); } catch { return; }
    if (r?.kind === "phase-cost") phase.set(`${r.day}|${r.session}|${r.phase}|${r.account ?? "unknown"}`, r);
    if (r?.kind === "route-call" && typeof r.session === "string" && typeof r.day === "string" && DAY_RE.test(r.day)) routes.set(`${r.session}|${r.tool_use_id ?? ""}`, r);
  };
  const lines = (buf: Buffer) => {
    for (const kind of KINDS) for (let at = buf.indexOf(kind); at >= 0;) {
      const end = buf.indexOf(NEWLINE, at), stop = end < 0 ? buf.length : end;
      line(buf.toString("utf8", buf.lastIndexOf(NEWLINE, at) + 1, stop));
      at = buf.indexOf(kind, stop);
    }
  };
  return {
    feed(buf: Buffer) {
      const all = rest.length ? Buffer.concat([rest, buf]) : buf, whole = all.lastIndexOf(NEWLINE) + 1;
      lines(all.subarray(0, whole));
      rest = Buffer.from(all.subarray(whole));
    },
    /** What is known so far; more can be fed afterwards. */
    done(): StoreRows {
      lines(rest);
      return {
        phase: [...phase.keys()].sort().map((k) => phase.get(k)!)
          .filter((r) => typeof r.day === "string" && DAY_RE.test(r.day) && typeof r.phase === "string" && Number.isFinite(r.calls) && r.calls > 0),
        calls: [...routes.values()],
      };
    },
  };
}

const stampOf = (file: string): Stamp | null => {
  try { const st = statSync(file); return { size: st.size, mtimeMs: st.mtimeMs, ino: st.ino }; } catch { return null; }
};
const hit = (file: string, st: Stamp) => {
  const c = cached.get(file);
  return c && c.size === st.size && c.mtimeMs === st.mtimeMs && c.ino === st.ino ? c.rows : null;
};

function readStore(env: Env): StoreRows {
  const file = storeFile(env), st = stampOf(file);
  if (!st) return NONE;
  const known = hit(file, st);
  if (known) return known;
  scans++;
  const f = folder();
  try {
    const fd = openSync(file, "r");
    try {
      const buf = Buffer.allocUnsafe(CHUNK);
      for (let n = readSync(fd, buf, 0, CHUNK, null); n > 0; n = readSync(fd, buf, 0, CHUNK, null)) f.feed(buf.subarray(0, n));
    } finally { closeSync(fd); }
  } catch { return NONE; }
  const rows = f.done();
  cached.set(file, { ...st, rows });
  return rows;
}

/** Where the last read of a store ended, and its last bytes there: a store that only grew is read on from that place. */
const ended = new Map<string, { ino: number; at: number; end: Buffer; f: ReturnType<typeof folder> }>();
const END_BYTES = 256;
async function readOn(file: string, ino: number, h: FileHandle): Promise<StoreRows> {
  let from = ended.get(file);
  ended.delete(file);
  if (from) {
    const same = Buffer.alloc(from.end.length), got = await h.read(same, 0, same.length, from.at - same.length);
    if (from.ino !== ino || got.bytesRead !== same.length || !same.equals(from.end)) from = undefined;
  }
  const f = from?.f ?? folder(), buf = Buffer.allocUnsafe(CHUNK);
  let at = from?.at ?? 0, end: Buffer = from?.end ?? Buffer.alloc(0);
  for (let n = (await h.read(buf, 0, CHUNK, at)).bytesRead; n > 0; n = (await h.read(buf, 0, CHUNK, at)).bytesRead) {
    const part = buf.subarray(0, n);
    f.feed(part);
    at += n;
    bytesRead += n;
    end = Buffer.concat([end, part.subarray(-END_BYTES)]).subarray(-END_BYTES);
  }
  ended.set(file, { ino, at, end, f });
  return f.done();
}

async function readStoreAsync(env: Env): Promise<StoreRows> {
  const file = storeFile(env), st = stampOf(file);
  if (!st) return NONE;
  const known = hit(file, st);
  if (known) return known;
  const key = `${file}|${st.size}|${st.mtimeMs}|${st.ino}`;
  let p = inflight.get(key);
  if (!p) {
    scans++;
    p = (async () => {
      let h, rows;
      try {
        h = await open(file, "r");
        rows = await readOn(file, st.ino, h);
      } catch { return NONE; } finally { await h?.close(); }
      cached.set(file, { ...st, rows });
      return rows;
    })().finally(() => inflight.delete(key));
    inflight.set(key, p);
  }
  return p;
}

const verdictFile = (env: Env) => env.CADENCE_USAGE_LEDGER || join(env.HOME ?? "", ".himmel", "cadence-ledger.jsonl");
export const readVerdictLedger = (env: Env): VerdictRow[] => (jsonLines(verdictFile(env), () => true) as VerdictRow[]).filter((r) => r && typeof r.ts === "string");

function dailyCost(base: CostModel, t3: T3Section, phaseRows: PhaseCostRow[]): CostModel["daily"] {
  if (base.state !== "ok" && t3.state !== "ok") return undefined;
  const amounts = new Map<string, number>();
  const phasePlans = new Set<string>();
  for (const r of phaseRows) {
    if (r.day !== base.day || base.state !== "ok") continue;
    const id = r.lane === "claude" ? "claudeAgent" : r.lane === "codex" ? "codex" : "Other";
    phasePlans.add(id);
    if (r.usd != null) amounts.set(id, (amounts.get(id) ?? 0) + r.usd);
  }
  const gaps: string[] = [];
  if (t3.state !== "ok") gaps.push(t3.reason ?? "No T3 Code usage recorded for this day");
  if (base.mark === "unpriced") gaps.push("Some transcript calls have no price");
  if (!phasePlans.has("claudeAgent") && t3.providers.some((p) => p.id === "claudeAgent")) gaps.push("Claude usage outside T3 Code is missing");
  if (t3.providers.some((p) => p.id === "antigravity")) gaps.push("Antigravity reads low against T3 Code's own history");
  for (const id of ["claudeAgent", "codex", "antigravity"]) {
    if (!phasePlans.has(id) && !t3.providers.some((p) => p.id === id)) gaps.push(`${t3Plan(id)} usage missing`);
  }
  for (const p of t3.providers) {
    if (p.usd != null) amounts.set(p.id, (amounts.get(p.id) ?? 0) + p.usd);
    if (p.incomplete) gaps.push(`${p.name} usage ${p.mark === "nocount" && !amounts.has(p.id) ? "missing" : "incomplete"}`);
  }
  for (const m of t3.models) if (m.mark === "unpriced") gaps.push(`${m.name} has no price`);
  const providers = [...amounts].map(([id, usd]) => ({ name: t3Plan(id), usd: round(usd, 4) }));
  const usd = base.usd == null && t3.usd == null ? null : round((base.usd ?? 0) + (t3.usd ?? 0), 4);
  return { usd, providers, gaps };
}

function costFrom(env: Env, day: string | undefined, rows: StoreRows, stored: boolean, ledger: LedgerRow[], used: T3Day | null, verdict: VerdictRow[]): CostModel {
  const turns = used?.turns ?? null;
  if (!day) {
    for (const r of rows.phase) if (!day || r.day > day) day = r.day;
    for (const d of used?.days ?? []) if (!day || d > day) day = d;
  }
  const base: CostModel = stored
    ? buildCostModel(rows.phase, day)
    : { state: "nostore", day: day ?? null, days: [], ...EMPTY };
  const route: RouteSection = stored
    ? buildRouteSection(rows.calls, ledger, base.day ?? day)
    : { state: "nostore", day: day ?? null, ...ROUTE_EMPTY };
  const phaseSessions = new Set(rows.phase.filter((r) => r.day === base.day && r.usd != null).map((r) => r.session));
  const fable: FableSection = stored
    ? { ...buildFableByLogin(rows.phase, verdict, { calls: rows.calls, ledger }, null), logins: buildLoginWeeks(verdict, Date.now() / 1000) }
    : { state: "nostore", reading: null, rows: [], logins: [], basis: FABLE_BASIS };
  let t3: T3Section = buildT3Section(turns, base.day ?? day, phaseSessions, used?.days);
  const t3Db = t3File(env);
  if (!turns && t3Db && mayExist(t3Db)) t3 = { ...t3, state: "error", reason: "the T3 Code database is there but cannot be read" };
  const copied = base.state === "ok" && base.day! >= T3_COPIES_EARLIER_CALLS_SINCE && copiesMayRemain(env, base.day!) && (turns === null ? (!!t3Db && mayExist(t3Db)) : t3.providers.some((p) => p.id === "claudeAgent"));
  return {
    ...base, days: [...new Set([...base.days, ...t3.days])].sort().reverse(), daily: dailyCost(base, t3, rows.phase), t3, route, fable,
    ...(copied ? { tooHigh: TOO_HIGH } : {}),
  };
}

export const readCost = (env: Env, day?: string): CostModel =>
  costFrom(env, day, readStore(env), existsSync(storeFile(env)), readRouteLedger(env), readT3Day(env, day), readVerdictLedger(env));

const slots = new Map<string, { key: string; val: unknown }>();
const flights = new Map<string, Promise<unknown>>();
function once<T>(slot: string, key: string, load: () => Promise<T>): Promise<T> {
  const c = slots.get(slot);
  if (c && c.key === key) return Promise.resolve(c.val as T);
  const fk = `${slot}|${key}`;
  let p = flights.get(fk) as Promise<T> | undefined;
  if (!p) {
    p = load().then((val) => { if (val !== null) slots.set(slot, { key, val }); return val; }).finally(() => flights.delete(fk));
    flights.set(fk, p);
  }
  return p;
}
const stampKey = async (file: string): Promise<string | null> => {
  try { const st = await stat(file); return `${st.size}|${st.mtimeMs}|${st.ino}`; } catch { return null; }
};

let ledgerScans = 0;
export const ledgerReads = () => ledgerScans;
const loadLedger = (file: string): Promise<LedgerRow[]> => { ledgerScans++; return loadRows<LedgerRow>(file, (r) => typeof r.event === "string"); };
async function loadRows<T>(file: string, keep: (r: Record<string, unknown>) => boolean): Promise<T[]> {
  const out: T[] = [];
  const dec = new StringDecoder("utf8");
  let rest = "";
  const take = (l: string) => {
    if (!l) return;
    let r;
    try { r = JSON.parse(l); } catch { return; }
    if (r && typeof r === "object" && keep(r)) out.push(r as T);
  };
  let h;
  try {
    h = await open(file, "r");
    const buf = Buffer.allocUnsafe(CHUNK);
    for (let r = await h.read(buf, 0, CHUNK, null); r.bytesRead > 0; r = await h.read(buf, 0, CHUNK, null)) {
      const parts = (rest + dec.write(buf.subarray(0, r.bytesRead))).split("\n");
      rest = parts.pop() ?? "";
      for (const l of parts) take(l);
    }
  } finally { await h?.close(); }
  take(rest + dec.end());
  return out;
}
async function readVerdictLedgerAsync(env: Env): Promise<VerdictRow[]> {
  const file = verdictFile(env), key = await stampKey(file);
  return key ? once("verdict", `${file}|${key}`, () => loadRows<VerdictRow>(file, (r) => typeof r.ts === "string")).catch(() => []) : [];
}
export async function readRouteLedgerAsync(env: Env): Promise<LedgerRow[]> {
  const file = ledgerFile(env), key = await stampKey(file);
  return key ? once("ledger", `${file}|${key}`, () => loadLedger(file)).catch(() => []) : [];
}

let t3Scans = 0;
export const t3Reads = () => t3Scans;
const t3InWorker = (env: Env, day?: string) => new Promise<T3Day | null>((done, fail) => {
  t3Scans++;
  try {
    const w = new Worker(new URL(import.meta.url), { workerData: { t3env: { T3CODE_HOME: env.T3CODE_HOME, HOME: env.HOME, TZ: env.TZ }, day } });
    w.once("message", (m) => done(m as T3Day | null));
    w.once("error", fail);
    w.once("exit", () => fail(new Error("t3 worker ended without an answer")));
  } catch (e) { fail(e); }
});
export async function readT3DayAsync(env: Env, day?: string): Promise<T3Day | null> {
  const file = t3File(env);
  if (!file) return null;
  const [main, wal] = await Promise.all([stampKey(file), stampKey(`${file}-wal`)]);
  return main ? once("t3", `${file}|${main}|${wal}|${day ?? ""}`, () => t3InWorker(env, day)).catch(() => null) : null;
}

export async function readCostAsync(env: Env, day?: string): Promise<CostModel> {
  const stored = (await stampKey(storeFile(env))) !== null;
  const [rows, ledger, used, verdict] = await Promise.all([readStoreAsync(env), stored ? readRouteLedgerAsync(env) : [], readT3DayAsync(env, day), stored ? readVerdictLedgerAsync(env) : []]);
  return costFrom(env, day, rows, stored, ledger, used, verdict);
}

if (!isMainThread && workerData?.t3env) parentPort!.postMessage(readT3Day(workerData.t3env, workerData.day));
