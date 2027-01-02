// ticket-use.ts: what the agents of every ticket have used so far, whichever provider they ran on. It reads T3 Code's finished
// turns with the Cost page's own reader and keeps sums only. Rules and limits: docs/internals/usage-records.md, "Use per ticket".
import { existsSync, mkdirSync, readFileSync, renameSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { Database } from "bun:sqlite";
import { openReadOnly } from "../state/open-readonly.mjs";
import { loadPrices } from "../lanes/model-price.mjs";
import { readT3Turns, storeFile, t3Dollars, t3File, type T3Turn } from "./cost";
import { mirroredProjects } from "./projects";
import { settingsEnv } from "./tracker-sources";

type Env = Record<string, string | undefined>;
export const NO_TICKET = "no ticket";
const HOUR = 3_600_000, BLOCK = 300_000, OPEN = HOUR / 4, FIRST_DAYS = 35;

/** silent: turns whose provider reported no use; unpriced: turns whose model has no price. Neither is 0 dollars. */
export type UseRow = { day: string; ticket: string; provider: string; usd: number; tokens: number; turns: number; unpriced: number; silent: number };
type Sums = { rows: Record<string, UseRow>; blocks: Record<string, number[]> };
/** closed holds every turn up to until and is never read again; open holds the last quarter of an hour and is counted anew at each run, so a late turn is not lost. */
type Store = { until: string; named: Record<string, string>; closed: Sums; open: Sums };

const empty = (): Sums => ({ rows: {}, blocks: {} });
export const useFile = (env: Env) => join(dirname(storeFile(env)), "ticket-use.json");

function load(env: Env): Store | null {
  try { return JSON.parse(readFileSync(useFile(env), "utf8")) as Store; }
  catch (e) {
    if ((e as NodeJS.ErrnoException).code === "ENOENT") return null;
    throw e;
  }
}

function save(env: Env, store: Store): void {
  const file = useFile(env), tmp = `${file}.${process.pid}.tmp`;
  mkdirSync(dirname(file), { recursive: true });
  writeFileSync(tmp, JSON.stringify(store));
  renameSync(tmp, file);
}

/** A ticket in a path (a worktree, a scratch folder) says more than one in a sentence; a message that names several says nothing. */
export function ticketNamer(keys: string[]): (text: string, fromUser: boolean) => string | null {
  if (!keys.length) return () => null;
  const key = `(?:${keys.join("|")})-\\d+`;
  const inPath = new RegExp(`/(${key})`, "g"), anywhere = new RegExp(`\\b(${key})`, "g");
  return (text, fromUser) => {
    const path = [...text.matchAll(inPath)].at(-1)?.[1];
    if (path) return path;
    const all = [...text.matchAll(anywhere)].map((m) => m[1]);
    return fromUser && new Set(all).size > 1 ? null : all.at(-1) ?? null;
  };
}

type Item = { turn: string | null; type: string; at: string; text: string | null };
const ITEMS = `SELECT provider_turn_id AS turn, type, coalesce(json_extract(payload_json, '$.startedAt'), updated_at) AS at,
    CASE type WHEN 'user_message' THEN json_extract(payload_json, '$.text') WHEN 'subagent' THEN json_extract(payload_json, '$.prompt')
      WHEN 'file_change' THEN json_extract(payload_json, '$.fileName') ELSE json_extract(payload_json, '$.input') END AS text
  FROM orchestration_v2_projection_turn_items
  WHERE run_id = ? AND type IN ('command_execution', 'dynamic_tool', 'file_change', 'subagent', 'user_message') ORDER BY ordinal`;

function addTurn(to: Sums, turn: T3Turn, usd: number | null, items: Item[], start: string, name: ReturnType<typeof ticketNamer>): string {
  const parts = new Map<string, number>();
  let now = start;
  for (const i of items) {
    if (i.turn != null && i.turn !== turn.id) continue;
    now = name(i.text ?? "", i.type === "user_message") ?? now;
    if (i.turn == null) continue;
    parts.set(now, (parts.get(now) ?? 0) + 1);
    const block = Math.floor(Date.parse(i.at) / BLOCK);
    if (now !== NO_TICKET && Number.isFinite(block)) {
      const seen = (to.blocks[now] ??= []);
      if (!seen.includes(block)) seen.push(block);
    }
  }
  if (!parts.size) parts.set(now, 1);
  const all = [...parts.values()].reduce((a, n) => a + n, 0);
  const tokens = turn.in + turn.out + turn.cache_read + turn.cache_write;
  for (const [ticket, n] of parts) {
    const row = (to.rows[`${turn.day}|${ticket}|${turn.driver}`] ??= { day: turn.day, ticket, provider: turn.driver, usd: 0, tokens: 0, turns: 0, unpriced: 0, silent: 0 });
    row.usd += ((usd ?? 0) * n) / all;
    row.tokens += (tokens * n) / all;
    row.turns += 1;
    if (!turn.avail) row.silent += 1;
    else if (usd == null) row.unpriced += 1;
  }
  return now;
}

export type Collected = { state: "ok" | "filling" | "nostore"; until: string };

export function collectTicketUse(env: Env, budgetMs = Infinity, now = Date.now()): Collected {
  const stop = performance.now() + budgetMs;
  const store = load(env) ?? { until: new Date(now - FIRST_DAYS * 24 * HOUR).toISOString(), named: {}, closed: empty(), open: empty() };
  const turns = readT3Turns(env, store.until);
  if (!turns) {
    if (existsSync(t3File(env))) throw new Error("T3 Code's store is there but could not be read; nothing was counted");
    return { state: "nostore", until: store.until };
  }
  turns.sort((a, b) => (a.ended < b.ended ? -1 : a.ended > b.ended ? 1 : 0));
  const keys = [...new Set([...mirroredProjects(env).map((p) => p.key), ...(env.JIRA_PROJECT_KEY ? [env.JIRA_PROJECT_KEY] : [])])];
  const name = ticketNamer(keys), prices = loadPrices();
  const closeUntil = new Date(now - OPEN).toISOString();
  const named = { ...store.named };
  const open = empty();
  const db = openReadOnly(Database, t3File(env)) as Database;
  let state: Collected["state"] = "ok";
  try {
    const items = db.query(ITEMS);
    for (const t of turns) {
      const closing = t.ended <= closeUntil;
      if (closing && t.ended !== store.until && performance.now() > stop) { state = "filling"; break; }
      const start = named[t.thread] ?? name(t.title, true) ?? NO_TICKET;
      named[t.thread] = addTurn(closing ? store.closed : open, t, t3Dollars(t, prices), t.run ? (items.all(t.run) as Item[]) : [], start, name);
      if (closing) { store.until = t.ended; store.named[t.thread] = named[t.thread]; }
    }
  } finally { db.close(); }
  store.open = open;
  save(env, store);
  return { state, until: store.until };
}

export type TicketUse = { usd: number; tokens: number; unpriced: number; silent: number; hours: number };

export function readTicketUse(env: Env): { rows: UseRow[]; tickets: Map<string, TicketUse> } | null {
  const store = load(env);
  if (!store) return null;
  const rows = [...Object.values(store.closed.rows), ...Object.values(store.open.rows)];
  const tickets = new Map<string, TicketUse>();
  for (const r of rows) {
    if (r.ticket === NO_TICKET) continue;
    const t = tickets.get(r.ticket) ?? { usd: 0, tokens: 0, unpriced: 0, silent: 0, hours: 0 };
    t.usd += r.usd; t.tokens += r.tokens; t.unpriced += r.unpriced; t.silent += r.silent;
    tickets.set(r.ticket, t);
  }
  for (const [key, t] of tickets) t.hours = new Set([...(store.closed.blocks[key] ?? []), ...(store.open.blocks[key] ?? [])]).size / (HOUR / BLOCK);
  return { rows, tickets };
}

if (import.meta.main) {
  const arg = (flag: string) => { const i = process.argv.indexOf(flag); return i < 0 ? undefined : process.argv[i + 1]; };
  const env = settingsEnv(join(import.meta.dir, "..", ".."), process.env), ticket = arg("--ticket");
  if (ticket) {
    const t = readTicketUse(env)?.tickets.get(ticket);
    const dollars = t && (t.usd || !(t.unpriced + t.silent) ? `${t.usd.toFixed(2)} dollars at list prices (not a bill)` : "dollars not known");
    console.log(t ? `${ticket}: ${dollars}, ${t.hours.toFixed(1)} hours with work, ${t.unpriced} turns without a price, ${t.silent} turns without use reported` : `${ticket}: nothing recorded`);
  } else {
    const r = collectTicketUse(env, Number(arg("--budget-seconds") ?? Infinity) * 1000);
    console.log(r.state === "nostore" ? "no T3 Code store on this computer" : `${r.state}, closed up to ${r.until}, ${readTicketUse(env)?.tickets.size ?? 0} tickets`);
  }
}
