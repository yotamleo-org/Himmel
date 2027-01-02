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
const HOUR = 3_600_000, BLOCK = 300_000, OPEN = HOUR / 4, FIRST_DAYS = 35, PAGE = 500;

/** silent: turns whose provider reported no use; unpriced: turns whose model has no price. Neither is 0 dollars. */
export type UseRow = { day: string; ticket: string; provider: string; usd: number; tokens: number; turns: number; unpriced: number; silent: number };
/** reached: when the ticket had used its first dollar. */
type Sums = { rows: Record<string, UseRow>; blocks: Record<string, number[]>; reached: Record<string, string> };
/** closed holds turns that are never read again. last is the newest turn looked at, by id too: compacting T3 Code's store can number its rows anew, and a new turn takes the number of a deleted last one.
 *  late names the turns up to there that are not in closed yet, because they had not ended, ended in the last quarter of an hour or the time was up: each run looks at them again and counts the ended ones in open. */
type Store = { until: string; last: { id: string; row: number }; late: string[]; named: Record<string, string>; closed: Sums; open: Sums };

const empty = (): Sums => ({ rows: {}, blocks: {}, reached: {} });
export const useFile = (env: Env) => join(dirname(storeFile(env)), "ticket-use.json");

function load(env: Env): Store | null {
  try {
    const store = JSON.parse(readFileSync(useFile(env), "utf8")) as Store;
    return store.last && store.closed.reached ? store : null;
  }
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
    const paths = [...text.matchAll(inPath)].map((m) => m[1]);
    if (paths.length && !(fromUser && new Set(paths).size > 1)) return paths.at(-1)!;
    const all = [...text.matchAll(anywhere)].map((m) => m[1]);
    return fromUser && new Set(all).size > 1 ? null : all.at(-1) ?? null;
  };
}

type Item = { turn: string | null; type: string; at: string; text: string | null };
const TURNS = "orchestration_v2_projection_provider_turns", ITEMS = "orchestration_v2_projection_turn_items";

/** T3 Code's index by run is a partial one in newer versions; a query without its condition would read the whole store for every turn. */
function itemsByRun(db: Database) {
  const partial = db.query("SELECT 1 FROM pragma_table_info(?) WHERE name = 'inline_work_output'").get(ITEMS);
  const sql = `SELECT provider_turn_id AS turn, type, coalesce(json_extract(payload_json, '$.startedAt'), updated_at) AS at,
    CASE type WHEN 'user_message' THEN json_extract(payload_json, '$.text') WHEN 'subagent' THEN json_extract(payload_json, '$.prompt')
      WHEN 'file_change' THEN json_extract(payload_json, '$.fileName') ELSE json_extract(payload_json, '$.input') END AS text
  FROM ${ITEMS}
  WHERE run_id = ?${partial ? " AND inline_work_output >= 0" : ""} AND type IN ('command_execution', 'dynamic_tool', 'file_change', 'subagent', 'user_message') ORDER BY ordinal`;
  const plan = db.query(`EXPLAIN QUERY PLAN ${sql}`).all("") as { detail: string }[];
  if (plan.some((p) => p.detail.startsWith("SCAN"))) throw new Error("T3 Code's store has no index by run that this step knows; nothing was counted");
  return db.query(sql);
}

function addTurn(to: Sums, turn: T3Turn, usd: number | null, items: Item[], start: string, name: ReturnType<typeof ticketNamer>, spent: Map<string, number>): string {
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
    const before = spent.get(ticket) ?? 0, after = before + ((usd ?? 0) * n) / all;
    spent.set(ticket, after);
    if (before < 1 && after >= 1) to.reached[ticket] = turn.ended;
  }
  return now;
}

export type Collected = { state: "ok" | "filling" | "nostore"; until: string };

type Key = { id: string; row: number; began: string | null; ended: string | null };
const UNREADABLE = "T3 Code's store is there but could not be read; nothing was counted";

/** The late turns with the first page of new ones, then page by page; each page in the order its turns ended. */
function* pagesOf(db: Database, env: Env, store: Store): Generator<[Key, T3Turn | undefined][]> {
  const key = `SELECT provider_turn_id AS id, rowid AS row, started_at AS began, completed_at AS ended FROM ${TURNS}`;
  const last = db.query(`${key} WHERE provider_turn_id = ?`).get(store.last.id) as Key | null;
  if (last) store.last.row = last.row;
  const next = db.query(`${key} WHERE rowid > ? ORDER BY rowid LIMIT ${PAGE}`);
  const more = next.all(last ? last.row : store.last.row - 1) as Key[];
  let page = [...(db.query(`${key} WHERE provider_turn_id IN (SELECT value FROM json_each(?))`).all(JSON.stringify(store.late)) as Key[]), ...more];
  let upTo = more.at(-1)?.row;
  while (page.length) {
    const read = readT3Turns(env, page.map((k) => k.id));
    if (!read) throw new Error(UNREADABLE);
    const turns = new Map(read.map((t) => [t.id, t]));
    page.sort((a, b) => (a.ended ?? "~").localeCompare(b.ended ?? "~") || a.row - b.row);
    yield page.map((k) => [k, k.ended ? turns.get(k.id) : undefined]);
    page = upTo === undefined ? [] : (next.all(upTo) as Key[]);
    upTo = page.at(-1)?.row;
  }
}

export function collectTicketUse(env: Env, budgetMs = Infinity, now = Date.now()): Collected {
  const stop = performance.now() + budgetMs;
  const store = load(env) ?? { until: "", last: { id: "", row: 0 }, late: [], named: {}, closed: empty(), open: empty() };
  if (!existsSync(t3File(env))) return { state: "nostore", until: store.until };
  const keys = [...new Set([...mirroredProjects(env).map((p) => p.key), ...(env.JIRA_PROJECT_KEY ? [env.JIRA_PROJECT_KEY] : [])])];
  const name = ticketNamer(keys), prices = loadPrices();
  const first = new Date(now - FIRST_DAYS * 24 * HOUR).toISOString(), closeUntil = new Date(now - OPEN).toISOString();
  const named = { ...store.named }, late = new Set(store.late), open = empty(), spent = new Map<string, number>();
  for (const r of Object.values(store.closed.rows)) spent.set(r.ticket, (spent.get(r.ticket) ?? 0) + r.usd);
  let inTime = true;
  const db = openReadOnly(Database, t3File(env)) as Database;
  try {
    if (!readT3Turns(env, [])) throw new Error(UNREADABLE);
    const items = itemsByRun(db), recent: T3Turn[] = [];
    const add = (to: Sums, t: T3Turn) => {
      const start = named[t.thread] ?? name(t.title, true) ?? NO_TICKET;
      named[t.thread] = addTurn(to, t, t3Dollars(t, prices), t.run ? (items.all(t.run) as Item[]) : [], start, name, spent);
    };
    for (const page of pagesOf(db, env, store)) {
      for (const [k, t] of page) {
        if (k.row >= store.last.row) store.last = { id: k.id, row: k.row };
        late.add(k.id);
        inTime &&= performance.now() <= stop;
        if (!inTime) continue;
        if ((k.ended ?? k.began ?? first) < first || (k.ended && !t)) late.delete(k.id);
        else if (t && t.ended > closeUntil) recent.push(t);
        else if (t) {
          add(store.closed, t);
          late.delete(k.id);
          store.named[t.thread] = named[t.thread];
          if (t.ended > store.until) store.until = t.ended;
        }
      }
      if (!inTime) break;
    }
    for (const t of recent.sort((a, b) => a.ended.localeCompare(b.ended))) add(open, t);
    store.open = open;
    store.late = [...late];
    save(env, store);
    return { state: inTime ? "ok" : "filling", until: store.until };
  } finally { db.close(); }
}

export type TicketUse = { usd: number; tokens: number; unpriced: number; silent: number; hours: number; reached: string | null };

/** leadOf names the ticket that several tickets finished in one piece count under. */
export function readTicketUse(env: Env, leadOf: (ticket: string) => string = (t) => t): { rows: UseRow[]; tickets: Map<string, TicketUse> } | null {
  const store = load(env);
  if (!store) return null;
  const rows = [...Object.values(store.closed.rows), ...Object.values(store.open.rows)];
  const tickets = new Map<string, TicketUse>();
  for (const r of rows) {
    if (r.ticket === NO_TICKET) continue;
    const lead = leadOf(r.ticket);
    const t = tickets.get(lead) ?? { usd: 0, tokens: 0, unpriced: 0, silent: 0, hours: 0, reached: null };
    t.usd += r.usd; t.tokens += r.tokens; t.unpriced += r.unpriced; t.silent += r.silent;
    tickets.set(lead, t);
  }
  const blocks = new Map<string, Set<number>>();
  for (const sums of [store.closed, store.open]) {
    for (const [key, list] of Object.entries(sums.blocks)) {
      const lead = leadOf(key), all = blocks.get(lead) ?? new Set();
      for (const b of list) all.add(b);
      blocks.set(lead, all);
    }
    for (const [key, at] of Object.entries(sums.reached)) {
      const t = tickets.get(leadOf(key));
      if (t && (!t.reached || at < t.reached)) t.reached = at;
    }
  }
  for (const [key, t] of tickets) t.hours = (blocks.get(key)?.size ?? 0) / (HOUR / BLOCK);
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
