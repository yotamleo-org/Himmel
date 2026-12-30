// The rows of the state database that the Status page needs, in one read-only pass (I6: never opens the database for writing).
// The database is opened through scripts/state/db.mjs openReader (readOnly + query_only), and its path comes from
// resolveRoot, so the containment rules of the state store apply here too. What the rows mean is decided in status-model.ts.
import { openReader, resolveRoot } from "../state/db.mjs";
import { pilotLines } from "../state/chief-order.mjs";
import { stageOf } from "../state/order-tables.mjs";

type Env = Record<string, string | undefined>;
export type Db = { prepare(sql: string): { all(...p: unknown[]): any[] }; exec(sql: string): void; close(): void };
export type DbRow = { id: string; type: string; state: string; owner: string | null; changed: string; body: Record<string, unknown> };
export type DbFacts = {
  enabled: boolean; lastIngest: string | null;
  tickets: { key: string; state: string; malformed: boolean }[];
  prs: { repo: string; number: number; ticket: string | null; branch: string; author: string; head: string; draft: boolean }[];
  queue: { repo: string; pr: number; state: "intent" | "in_flight" | "unknown" }[];
  holds: { ticket: string; kind: string; reviewBy: string | null }[];
  openSubtasks: Map<string, number>; partial: Set<string>;
  rows: DbRow[]; orderUnread?: boolean;
  signed: { pr: number; head: string }[];
  parked: { repo: string; name: string }[];
  gone: { repo: string; branch: string }[];
};

function signedOf(rows: { number: number; head: string; step: string }[]): DbFacts["signed"] {
  const last = new Map(rows.map((r) => [`${r.number}@${r.head}`, r]));
  return [...last.values()].filter((r) => r.step === "go-signed").map((r) => ({ pr: r.number, head: r.head }));
}

function visibleRows(db: Db, root?: string, onFile?: (file: string) => void): Pick<DbFacts, "rows" | "orderUnread"> {
  if (!db.prepare("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'rows'").all().length) return { rows: [] };
  const rows: DbRow[] = db.prepare("SELECT id, type, state, owner, changed, body FROM rows WHERE type IN ('work','need','list','piece','line') AND (state <> 'done' OR json_extract(body,'$.pieces') IS NOT NULL) ORDER BY event_id").all()
    .map((r) => ({ id: r.id, type: r.type, state: r.state, owner: r.owner, changed: r.changed, body: JSON.parse(r.body) }));
  let order;
  try {
    order = root && pilotLines(db, root, onFile);
  } catch (e) {
    if (db.prepare("SELECT 1 FROM rows WHERE type='chieforder' AND state<>'file'").all().length) throw e;
    order = [];
  }
  if (!order) return { rows };
  const visible = rows.filter((r) => r.type !== "line" && r.body.src !== "list:order" && !String(r.body.src).startsWith("order:"));
  for (const [i, line] of order.entries()) {
    const { id = "file-" + line.place + "-" + line.rank, place, owner, ...body } = line;
    const changed = body.sentence_at ?? "";
    const tickets = String(body.tickets ?? "").split(/[,\s]+/).filter((key) => /^[A-Z][A-Z0-9]+-\d+$/.test(key)).join(",");
    visible.push({ id, type: "line", state: place, owner, changed, body: { ...body, tickets } });
    if (place !== "front" && place !== "behind") continue;
    const waits = /^waits\b/i.test(body.runs ?? "");
    const { stage, state, next } = stageOf(body.sentence, waits);
    visible.push({ id, type: "work", state, owner: stage === "nobody" ? null : owner, changed,
      body: { src: "order:" + id, kind: "improve", place: i + 1, text: body.what, where: tickets, next, waits: waits ? body.runs.replace(/^waits( for\b)?\s*/i, "") : "", ...(stage ? { stage } : {}) } });
  }
  return { rows: visible, orderUnread: !order.length };
}

export function factsOf(db: Db, root?: string, onFile?: (file: string) => void): DbFacts {
  const all = (sql: string) => db.prepare(sql).all();
  db.exec("BEGIN");
  try {
    return {
      enabled: all("SELECT value FROM meta WHERE key = 'enabled'")[0]?.value === "1",
      lastIngest: all("SELECT ended FROM ingest_runs WHERE outcome = 'complete' AND ended IS NOT NULL ORDER BY ended DESC LIMIT 1")[0]?.ended ?? null,
      tickets: all("SELECT key, state, malformed FROM tickets ORDER BY key").map((t) => ({ key: t.key, state: t.state, malformed: !!t.malformed })),
      prs: all("SELECT repo, number, ticket, branch, author, head, is_draft FROM prs WHERE gh_state = 'open' ORDER BY repo, number")
        .map((p) => ({ repo: p.repo, number: p.number, ticket: p.ticket, branch: p.branch, author: p.author, head: p.head ?? "", draft: !!p.is_draft })),
      queue: all("SELECT repo, pr, state FROM merge_queue WHERE state IN ('intent','in_flight','unknown') ORDER BY repo, pr").map((q) => ({ repo: q.repo, pr: q.pr, state: q.state })),
      holds: all("SELECT ticket, kind, review_by FROM ticket_holds WHERE released_event IS NULL ORDER BY ticket, set_at").map((h) => ({ ticket: h.ticket, kind: h.kind, reviewBy: h.review_by })),
      openSubtasks: new Map(all("SELECT ticket, count(*) n FROM slices WHERE state = 'open' GROUP BY ticket").map((s) => [s.ticket, s.n])),
      ...visibleRows(db, root, onFile),
      partial: new Set(all("SELECT DISTINCT ticket FROM v_partial_merges").map((p) => p.ticket)),
      signed: signedOf(all("SELECT json_extract(body,'$.number') AS number, json_extract(body,'$.head_sha') AS head, json_extract(body,'$.step') AS step FROM events WHERE kind = 'pr.go_step' ORDER BY id")),
      parked: all("SELECT d.repo, h.name FROM queue_holds h JOIN queue_docs d ON d.doc = h.doc WHERE d.state = 'active' ORDER BY d.repo, h.name").map((h) => ({ repo: h.repo, name: h.name })),
      gone: all("SELECT repo, branch FROM prs WHERE gh_state <> 'open' ORDER BY repo, number").map((p) => ({ repo: p.repo, branch: p.branch })),
    };
  } finally {
    db.exec("ROLLBACK");
  }
}

export function readTicketRuns(env: Env, key: string, limit: number): { rows: DbRow[]; total: number } {
  const db = openReader(resolveRoot({ env }).dbPath) as Db;
  try {
    if (!db.prepare("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'rows'").all().length) return { rows: [], total: 0 };
    const where = "FROM rows WHERE type = 'run' AND json_extract(body, '$.ticket') = ?";
    db.exec("BEGIN");
    try {
      const rows: DbRow[] = db.prepare(`SELECT id, type, state, owner, changed, body ${where} ORDER BY json_extract(body, '$.started') DESC, event_id DESC LIMIT ?`).all(key, limit)
        .map((r) => ({ id: r.id, type: r.type, state: r.state, owner: r.owner, changed: r.changed, body: JSON.parse(r.body) }));
      return { rows, total: db.prepare(`SELECT count(*) n ${where}`).all(key)[0].n };
    } finally {
      db.exec("ROLLBACK");
    }
  } finally {
    db.close();
  }
}

export function readDbFacts(env: Env, onFile?: (file: string) => void): DbFacts {
  const { root, dbPath } = resolveRoot({ env });
  const db = openReader(dbPath) as Db;
  try { return factsOf(db, root, onFile); } finally { db.close(); }
}
