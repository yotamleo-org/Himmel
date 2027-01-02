import { existsSync, statSync } from "node:fs";
import { stat } from "node:fs/promises";
import { join } from "node:path";
import { Worker, isMainThread, parentPort, workerData } from "node:worker_threads";
import { Database } from "bun:sqlite";
import { openReadOnly } from "../state/open-readonly.mjs";
import { readPrivateFile, writePrivateFile } from "./token-file";
import { guardOf, toolName } from "../eval/worker-digest/t3-tool-health.mjs";

type Env = Record<string, string | undefined>;
export type T3ToolRow = { thread: string; session: string | null; day: string; tool: string; status: string; head: string | null; missing: boolean; n: number; instance: string | null; model: string | null; current?: number; lifetime?: number };

export const t3File = (env: Env) => {
  const home = env.T3CODE_HOME || (env.HOME ? join(env.HOME, ".t3") : "");
  return home ? join(home, "userdata", "statev2.sqlite") : "";
};

const OUT = "json_extract(payload_json, '$.output')";
const FAILED_TEXT = `status = 'failed' AND json_type(payload_json, '$.output') = 'text'`;
const AFTER_HOOK = `instr(${OUT}, 'hook error: ') + 12`;
const HEAD = `CASE WHEN NOT (${FAILED_TEXT}) THEN NULL
  WHEN ${OUT} LIKE 'Error: PreToolUse:%hook error: %'
    THEN substr(${OUT}, CASE WHEN instr(${OUT}, '; fi]: ') > 0 THEN instr(${OUT}, '; fi]: ') + 7
      WHEN substr(${OUT}, ${AFTER_HOOK}, 1) = '[' AND instr(substr(${OUT}, ${AFTER_HOOK}), '"]: ') > 0 THEN ${AFTER_HOOK} + instr(substr(${OUT}, ${AFTER_HOOK}), '"]: ') + 3
      ELSE ${AFTER_HOOK} END, 80)
  WHEN ${OUT} LIKE 'tool call denied by pre-tool hook: {%' AND instr(${OUT}, '"permissionDecisionReason":"') > 0
    THEN substr(${OUT}, instr(${OUT}, '"permissionDecisionReason":"') + 28, 80)
  WHEN ${OUT} LIKE 'tool call denied by pre-tool hook: %' THEN substr(${OUT}, 36, 80) END`;
const MISSING = `CASE WHEN ${FAILED_TEXT} AND (${OUT} LIKE 'Error: No such tool available: %' OR ${OUT} LIKE 'Tool ''%'' not found%'
  OR ${OUT} LIKE 'calling "tools/call": Tool ''%'' not found%') THEN 1 ELSE 0 END`;
const HOOK_TOOL = `CASE WHEN ${FAILED_TEXT} AND ${OUT} LIKE 'Error: PreToolUse:% hook error: %' THEN substr(${OUT}, 19, instr(${OUT}, ' hook error: ') - 19) END`;

const ITEMS = "orchestration_v2_projection_turn_items", OPEN = "('pending', 'running', 'waiting')";
const CALL = `type IN ('command_execution', 'dynamic_tool', 'file_change', 'web_search', 'file_search', 'subagent') AND turn_item_id NOT LIKE '%workspace-preparation%'`;
const counted = (which: string) => `SELECT thread_id AS thread, provider_thread_id AS provider, substr(updated_at, 1, 10) AS day, type, CASE WHEN type = 'dynamic_tool' THEN json_extract(payload_json, '$.toolName') END AS name,
    status, ${HEAD} AS head, ${MISSING} AS missing, ${HOOK_TOOL} AS hook_tool, count(*) AS n
  FROM ${ITEMS} WHERE ${CALL} AND updated_at >= $since AND ${which} GROUP BY 1, 2, 3, 4, 5, 6, 7, 8, 9`;
const PIECE = "rowid >= $from AND rowid < $to";
type Counted = { thread: string; provider: string | null; day: string; type: string; name: string | null; status: string; head: string | null; missing: number; hook_tool: string | null; n: number };
type Counts = Record<string, number>;
type Row = { row: number; id: string };

/** The finished calls in the rows oldest to newest, counted; open: the rows that were not finished. It holds names and numbers, no text of a call. */
type Kept = { v: 1; store: string; since: string; oldest: number; newest: number; newestId: string; open: number[]; counts: Counts };
const PIECE_ROWS = 20_000, KEPT_DAYS = 31;
const dayBefore = (day: string, days: number) => new Date(Date.parse(day) - days * 86_400_000).toISOString().slice(0, 10);

/** Only for the same store, and only while its rows still have the numbers they had. */
function readKept(file: string, store: string, db: Database): Kept | null {
  let kept: Kept | null;
  try { kept = JSON.parse(readPrivateFile(file, "counted tool calls", "delete it") ?? "null"); } catch { return null; }
  if (kept?.v !== 1 || kept.store !== store) return null;
  const row = db.query(`SELECT turn_item_id AS id FROM ${ITEMS} WHERE rowid = ?`).get(kept.newest) as { id: string } | null;
  return row?.id === kept.newestId ? kept : null;
}

function add(counts: Counts, rows: Iterable<Counted>): void {
  for (const r of rows) {
    const tool = toolName(r.type, r.name, r.hook_tool);
    if (!tool) continue;
    const key = JSON.stringify([r.thread, r.provider, r.day, tool, r.status, r.head === null ? null : guardOf(r.head), r.missing === 1]);
    counts[key] = (counts[key] ?? 0) + r.n;
  }
}

/** The rows lie in the order in which they were written, so the first one of a day is found without reading the others. One day earlier, for a call that began then and ended later. */
function firstRow(db: Database, since: string, top: number): number {
  const at = db.query(`SELECT updated_at AS at FROM ${ITEMS} WHERE rowid >= ? ORDER BY rowid LIMIT 1`), from = dayBefore(since, 1);
  let low = 1, high = top + 1;
  while (low < high) {
    const middle = (low + high) >> 1;
    if ((at.get(middle) as { at: string }).at < from) low = middle + 1; else high = middle;
  }
  return low;
}

/** Reads what is not counted yet, in pieces and from the newest to the oldest. Each piece is kept at once, so a reading that is stopped goes on there. */
function count(db: Database, env: Env, store: string, since: string): { counts: Counts; unfinished: Counts } {
  const before = db.query(`SELECT rowid AS row, turn_item_id AS id FROM ${ITEMS} WHERE rowid <= ? ORDER BY rowid DESC LIMIT 1`);
  const top = before.get(Number.MAX_SAFE_INTEGER) as Row | null;
  if (!top) return { counts: {}, unfinished: {} };
  const file = env.HOME ? join(env.HOME, ".himmel", "state", "ui-t3-tools") : null, old = file && readKept(file, store, db);
  const kept: Kept = old && old.since <= since ? old : { v: 1, store, since, oldest: top.row + 1, newest: top.row, newestId: top.id, open: [], counts: {} };
  const keep = () => {
    if (!file) return;
    try { writePrivateFile(file, JSON.stringify(kept)); } catch (e) { console.error(`config-ui: the counted tool calls were not kept: ${(e as Error).message}`); }
  };
  const take = (which: string, into: Counts, place: Record<string, number | string>) => add(into, db.query(counted(which)).iterate({ $since: kept.since, ...place }) as Iterable<Counted>);
  const openRows = (which: string, place: Record<string, number | string>) => (db.query(`SELECT rowid AS row FROM ${ITEMS} WHERE ${CALL} AND status IN ${OPEN} AND ${which}`).all(place) as { row: number }[]).map((r) => r.row);
  /** One view of the store for both questions, or a call that ends between them is in neither answer. */
  const piece = db.transaction((from: number, to: number) => {
    take(`status NOT IN ${OPEN} AND ${PIECE}`, kept.counts, { $from: from, $to: to });
    kept.open.push(...openRows(PIECE, { $from: from, $to: to }));
  });
  const LISTED = "rowid IN (SELECT value FROM json_each($rows))";
  if (kept.open.length) db.transaction(() => {
    const place = { $rows: JSON.stringify(kept.open) };
    take(`status NOT IN ${OPEN} AND ${LISTED}`, kept.counts, place);
    kept.open = openRows(LISTED, place);
  })();
  while (kept.newest < top.row) {
    const to = before.get(Math.min(top.row, kept.newest + PIECE_ROWS)) as Row;
    /** A gap of deleted rows longer than a piece. */
    const last = to.row > kept.newest ? to : top;
    piece(kept.newest + 1, last.row + 1);
    kept.newest = last.row;
    kept.newestId = last.id;
    keep();
  }
  const oldest = firstRow(db, since, top.row);
  while (kept.oldest > oldest) {
    const from = Math.max(oldest, kept.oldest - PIECE_ROWS);
    piece(from, kept.oldest);
    kept.oldest = from;
    keep();
  }
  const limit = dayBefore(since, KEPT_DAYS);
  if (kept.since < limit) {
    kept.since = limit;
    for (const key of Object.keys(kept.counts)) if (JSON.parse(key)[2] < limit) delete kept.counts[key];
  }
  keep();
  const unfinished: Counts = {};
  if (kept.open.length) take(`status IN ${OPEN} AND ${LISTED}`, unfinished, { $rows: JSON.stringify(kept.open) });
  return { counts: kept.counts, unfinished };
}

export function readT3ToolRows(env: Env, since: string | null = null): T3ToolRow[] | null {
  const file = t3File(env);
  if (!file || !existsSync(file)) return null;
  let db: Database | undefined;
  try {
    db = openReadOnly(Database, file) as Database;
    db.exec("PRAGMA busy_timeout = 3000");
    const first = since ?? "1970-01-02", { counts, unfinished } = count(db, env, `${file}|${statSync(file).ino}`, first);
    const threads = new Map((db.query("SELECT thread_id AS id, provider_instance_id AS instance, json_extract(payload_json, '$.modelSelection.model') AS model FROM orchestration_v2_projection_threads").all() as { id: string; instance: string | null; model: unknown }[]).map((t) => [t.id, t]));
    const sessions = new Map((db.query("SELECT provider_thread_id AS id, json_extract(payload_json, '$.nativeThreadRef.nativeId') AS session FROM orchestration_v2_projection_provider_threads").all() as { id: string; session: unknown }[]).map((p) => [p.id, p.session]));
    const out = new Map<string, T3ToolRow>();
    for (const [key, n] of [...Object.entries(counts), ...Object.entries(unfinished)]) {
      const [thread, provider, day, tool, status, head, missing] = JSON.parse(key) as [string, string | null, string, string, string, string | null, boolean];
      if (day < first) continue;
      const session = provider === null ? null : sessions.get(provider), t = threads.get(thread);
      const row = { thread, session: typeof session === "string" && session ? session : null, day, tool, status, head, missing, n, instance: t?.instance ?? null, model: typeof t?.model === "string" && t.model ? t.model : null };
      const as = JSON.stringify([thread, row.session, day, tool, status, head, missing]), same = out.get(as);
      if (same) same.n += n; else out.set(as, row);
    }
    return [...out.values()];
  } catch { return null; } finally { db?.close(); }
}

const stampKey = async (file: string): Promise<string | null> => {
  try { const st = await stat(file); return `${st.size}|${st.mtimeMs}|${st.ino}`; } catch { return null; }
};
let scans = 0;
export const t3ToolScans = () => scans;
let slot: { key: string; val: T3ToolRow[] } | null = null;
let flight: { scope: string; p: Promise<T3ToolRow[] | null> } | null = null;
const inWorker = (env: Env, since: string | null) => new Promise<T3ToolRow[] | null>((done, fail) => {
  scans++;
  try {
    const w = new Worker(new URL(import.meta.url), { workerData: { t3tool: { T3CODE_HOME: env.T3CODE_HOME, HOME: env.HOME }, since } });
    w.once("message", (m) => done(m as T3ToolRow[] | null));
    w.once("error", fail);
    w.once("exit", () => fail(new Error("t3 tool worker ended without an answer")));
  } catch (e) { fail(e); }
});
export async function readT3ToolRowsAsync(env: Env, { stale = false, since = null }: { stale?: boolean; since?: string | null } = {}): Promise<T3ToolRow[] | null> {
  const file = t3File(env);
  if (!file) return null;
  const [main, wal] = await Promise.all([stampKey(file), stampKey(`${file}-wal`)]);
  if (!main) return null;
  const part = `${file}|${since}|`, key = `${part}${main}|${wal}`;
  if (slot?.key === key) return slot.val;
  let p = flight?.scope === part ? flight.p : null;
  if (!p) {
    const mine = inWorker(env, since).then((val) => { slot = val ? { key, val } : null; return val; }).catch(() => { slot = null; return null; }).finally(() => { if (flight?.p === mine) flight = null; });
    flight = { scope: part, p: mine }; p = mine;
  }
  return stale && slot && slot.key.startsWith(part) ? slot.val : p;
}

if (!isMainThread && workerData?.t3tool) parentPort!.postMessage(readT3ToolRows(workerData.t3tool, workerData.since));
