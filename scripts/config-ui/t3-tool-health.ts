import { existsSync } from "node:fs";
import { stat } from "node:fs/promises";
import { join } from "node:path";
import { Worker, isMainThread, parentPort, workerData } from "node:worker_threads";
import { Database } from "bun:sqlite";
import { openReadOnly } from "../state/open-readonly.mjs";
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

const query = (since: string | null) => `SELECT i.thread_id AS thread, pt.session AS session, i.day AS day, i.type AS type, i.name AS name, i.status AS status, i.head AS head, i.missing AS missing, i.hook_tool AS hook_tool, count(*) AS n,
    th.provider_instance_id AS instance, json_extract(th.payload_json, '$.modelSelection.model') AS model
  FROM (SELECT thread_id, provider_thread_id, substr(updated_at, 1, 10) AS day, type, status,
          CASE WHEN type = 'dynamic_tool' THEN json_extract(payload_json, '$.toolName') END AS name, ${HEAD} AS head, ${MISSING} AS missing, ${HOOK_TOOL} AS hook_tool
        FROM orchestration_v2_projection_turn_items
        WHERE type IN ('command_execution', 'dynamic_tool', 'file_change', 'web_search', 'file_search', 'subagent') AND turn_item_id NOT LIKE '%workspace-preparation%'${since ? " AND updated_at >= $since" : ""}) i
  LEFT JOIN (SELECT provider_thread_id, json_extract(payload_json, '$.nativeThreadRef.nativeId') AS session FROM orchestration_v2_projection_provider_threads) pt ON pt.provider_thread_id = i.provider_thread_id
  LEFT JOIN orchestration_v2_projection_threads th ON th.thread_id = i.thread_id
  GROUP BY 1, 2, 3, 4, 5, 6, 7, 8, 9`;

export function readT3ToolRows(env: Env, since: string | null = null): T3ToolRow[] | null {
  const file = t3File(env);
  if (!file || !existsSync(file)) return null;
  let db: Database | undefined;
  try {
    db = openReadOnly(Database, file) as Database;
    db.exec("PRAGMA busy_timeout = 3000");
    const rows = db.query(query(since)).iterate(...(since ? [{ $since: since }] : [])) as Iterable<{ thread: string; session: string | null; day: string; type: string; name: string | null; status: string; head: string | null; missing: number; hook_tool: string | null; n: number; instance: string | null; model: string | null }>;
    const out = new Map<string, T3ToolRow>();
    for (const r of rows) {
      const tool = toolName(r.type, r.name, r.hook_tool);
      if (!tool) continue;
      const row = { thread: r.thread, session: typeof r.session === "string" && r.session ? r.session : null, day: r.day, tool, status: r.status, head: r.head === null ? null : guardOf(r.head), missing: r.missing === 1,
        n: r.n, instance: r.instance, model: typeof r.model === "string" && r.model ? r.model : null };
      const key = JSON.stringify([row.thread, row.session, row.day, tool, row.status, row.head, row.missing]), same = out.get(key);
      if (same) same.n += row.n; else out.set(key, row);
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
