import { spawn } from "node:child_process";
import { createHash } from "node:crypto";
import { readFileSync } from "node:fs";
import { stat } from "node:fs/promises";
import { Database } from "bun:sqlite";
import { mayExist, openReadOnly } from "../state/open-readonly.mjs";

type Env = Record<string, string | undefined>;
export type JudgesRead = (args: string[]) => Promise<{ ok: true; out: string } | { ok: false; reason: string }>;
export type JudgePoint = { kind: string; text: string; state: "open" | "filed" | "closed" };
export type JudgePaper = { id: string; repo: string; pr: number | null; branch: string | null; ticket?: string | null; verdict: "GO" | "NO-GO"; cause: string | null; model: string | null; writtenAt: string | null; points: JudgePoint[] };

const CLI_TIMEOUT_MS = 8000;
const MAX_OUTPUT = 4 * 1024 * 1024;

export function spawnJudges(cli: string, env: Env, timeoutMs = CLI_TIMEOUT_MS): JudgesRead {
  return (args) => new Promise((resolve) => {
    let out = "", done = false;
    const child = spawn("node", ["--no-warnings", cli, ...args], { env: env as NodeJS.ProcessEnv, stdio: ["ignore", "pipe", "ignore"] });
    const finish = (r: Awaited<ReturnType<JudgesRead>>) => { if (!done) { done = true; clearTimeout(timer); resolve(r); } };
    const timer = setTimeout(() => { child.kill("SIGKILL"); finish({ ok: false, reason: "the database took too long to answer" }); }, timeoutMs);
    child.stdout.setEncoding("utf8");
    child.stdout.on("data", (d) => {
      out += d;
      if (out.length > MAX_OUTPUT) { child.kill("SIGKILL"); finish({ ok: false, reason: "the answer was too large" }); }
    });
    child.on("error", () => finish({ ok: false, reason: "the database reader did not start" }));
    child.on("close", (rc) => finish(rc === 0 ? { ok: true, out } : { ok: false, reason: `the database reader ended with ${rc}` }));
  });
}

type Count = { go: number; nogo: number };
export type JudgeNumbers = Count & { weeks: (Count & { from: string })[]; reasons: { cause: string | null; nogo: number; flipped: number }[]; models: (Count & { model: string | null })[] };
export type JudgeFaults = { note: string; rows: { kind: string; share: string; catch: string }[] };

export function readFaults(file: string): JudgeFaults | null {
  try {
    const r = JSON.parse(readFileSync(file, "utf8")) as { note?: unknown; rows?: unknown };
    if (typeof r.note !== "string" || !Array.isArray(r.rows)) return null;
    return { note: r.note, rows: r.rows.map((x: Record<string, unknown>) => ({ kind: String(x?.kind ?? ""), share: String(x?.share ?? ""), catch: String(x?.catch ?? "") })) };
  } catch {
    return null;
  }
}

async function readNumbers(run: JudgesRead): Promise<JudgeNumbers | null> {
  const r = await run(["numbers"]);
  if (!r.ok) return null;
  try { return JSON.parse(r.out); } catch { return null; }
}

export async function readJudges(run: JudgesRead): Promise<{ state: "ok"; papers: JudgePaper[]; numbers: JudgeNumbers | null } | { state: "absent" } | { state: "error"; reason: string }> {
  const [r, numbers] = await Promise.all([run(["list"]), readNumbers(run)]);
  if (!r.ok) return { state: "error", reason: r.reason };
  let papers: JudgePaper[] | null;
  try { papers = JSON.parse(r.out); } catch { return { state: "error", reason: "the database reader printed no answer" }; }
  return papers ? { state: "ok", papers, numbers } : { state: "absent" };
}

export async function readJudgePaper(run: JudgesRead, id: string): Promise<{ text: string } | null> {
  const r = await run(["text", id]);
  return r.ok && r.out ? { text: r.out } : null;
}

const statOne = (p: string) =>
  stat(p, { bigint: true }).then((s) => `${p}:${s.ino}:${s.size}:${s.mtimeNs}:${s.ctimeNs}`, () => `${p}:-`);

export const judgesFilesStamp = async (paths: string[]): Promise<string> =>
  (await Promise.all(paths.map(statOne))).join("|");

function readT3JudgesWatermark(file: string): string | null {
  if (!file || !mayExist(file)) return "t3:absent";
  let db: Database | undefined;
  try {
    db = openReadOnly(Database, file, 1000) as Database;
    db.exec("PRAGMA busy_timeout = 1000");
    const threads = db.query(`SELECT thread_id, updated_at, title,
        json_extract(payload_json, '$.settledAt') AS settled_at,
        json_extract(payload_json, '$.settledOverride') AS settled_ov,
        json_extract(payload_json, '$.modelSelection.model') AS model
      FROM orchestration_v2_projection_threads
      WHERE title LIKE 'judge%'
        AND json_extract(payload_json, '$.lineage.relationshipToParent') = 'subagent'
      ORDER BY thread_id`).all() as {
        thread_id: string; updated_at: string | null; title: string | null;
        settled_at: string | null; settled_ov: string | null; model: string | null;
      }[];
    const h = createHash("sha256");
    for (const t of threads) {
      h.update(`${t.thread_id}\0${t.updated_at ?? ""}\0${t.title ?? ""}\0${t.settled_at ?? ""}\0${t.settled_ov ?? ""}\0${t.model ?? ""}\n`);
    }
    if (threads.length > 0) {
      const items = db.query(`SELECT thread_id, count(*) AS n, coalesce(max(ordinal), -1) AS ord,
          coalesce(max(updated_at), '') AS at, coalesce(sum(length(payload_json)), 0) AS bytes
        FROM orchestration_v2_projection_turn_items
        WHERE thread_id IN (SELECT value FROM json_each(?))
          AND type IN ('user_message', 'assistant_message')
        GROUP BY thread_id
        ORDER BY thread_id`).all(JSON.stringify(threads.map((t) => t.thread_id))) as {
          thread_id: string; n: number; ord: number; at: string; bytes: number;
        }[];
      for (const it of items) {
        h.update(`i:${it.thread_id}\0${it.n}\0${it.ord}\0${it.at}\0${it.bytes}\n`);
      }
    }
    return `t3:sql:${threads.length}:${h.digest("hex")}`;
  } catch {
    return null;
  } finally {
    db?.close();
  }
}

export async function judgesT3Stamp(file: string): Promise<string> {
  const sql = readT3JudgesWatermark(file);
  return sql ?? `t3:raw:${await judgesFilesStamp([file, `${file}-wal`])}`;
}

function readStateDbJudgesWatermark(file: string): string | null {
  if (!file || !mayExist(file)) return "db:absent";
  let db: Database | undefined;
  try {
    db = openReadOnly(Database, file, 1000) as Database;
    db.exec("PRAGMA busy_timeout = 1000");
    const meta = db.query(`SELECT key, value FROM meta
      WHERE key IN ('enabled', 'schema_version', 'judge_threads_floor', 'judge_threads_read')
      ORDER BY key`).all() as { key: string; value: string }[];
    const m = Object.fromEntries(meta.map((r) => [r.key, r.value]));
    if (m.enabled !== "1" || Number(m.schema_version) < 4) {
      return `db:off:${m.enabled ?? ""}:${m.schema_version ?? ""}`;
    }
    const h = createHash("sha256");
    for (const r of meta) h.update(`m:${r.key}=${r.value}\n`);
    const agg = db.query(`SELECT
      (SELECT count(*) || ':' || coalesce(max(event_id), 0) FROM merges) AS merges,
      (SELECT count(*) || ':' || coalesce(max(event_id), 0) FROM prs) AS prs,
      (SELECT count(*) || ':' || coalesce(max(event_id), 0) FROM slices WHERE pr IS NOT NULL) AS slices,
      (SELECT count(*) || ':' || coalesce(max(event_id), 0) FROM tickets) AS tickets,
      (SELECT count(*) || ':' || coalesce(max(id), 0) FROM events WHERE kind = 'pr.go_step') AS steps,
      (SELECT count(*) || ':' || coalesce(max(event_id), 0) FROM rows WHERE type = 'run') AS runs`).get() as Record<string, string>;
    h.update(`a:${agg.merges}|${agg.prs}|${agg.slices}|${agg.tickets}|${agg.steps}|${agg.runs}\n`);
    const rows = db.query(`SELECT path, stamp, pr, repo, branch, head, verdict, model, written_at, cause, points
      FROM verdicts ORDER BY path`).iterate() as Iterable<{
        path: string; stamp: string; pr: number | null; repo: string | null; branch: string | null;
        head: string | null; verdict: string | null; model: string | null; written_at: string | null;
        cause: string | null; points: string;
      }>;
    let count = 0;
    for (const r of rows) {
      count++;
      h.update(`v:${r.path}\0${r.stamp}\0${r.pr ?? ""}\0${r.repo ?? ""}\0${r.branch ?? ""}\0${r.head ?? ""}\0${r.verdict ?? ""}\0${r.model ?? ""}\0${r.written_at ?? ""}\0${r.cause ?? ""}\0${r.points}\n`);
    }
    return `db:sql:${count}:${h.digest("hex")}`;
  } catch {
    return null;
  } finally {
    db?.close();
  }
}

export async function judgesDbStamp(file: string): Promise<string> {
  const sql = readStateDbJudgesWatermark(file);
  return sql ?? `db:raw:${await judgesFilesStamp([file, `${file}-wal`])}`;
}
