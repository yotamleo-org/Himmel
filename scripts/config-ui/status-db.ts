// The rows of the state database that the Status page needs, in one read-only pass (I6: never opens the database for writing).
// The database is opened through scripts/state/db.mjs openReader (readOnly + query_only), and its path comes from
// resolveRoot, so the containment rules of the state store apply here too. What the rows mean is decided in status-model.ts.
import { openReader, resolveRoot, rowLog } from "../state/db.mjs";
import { pilotLines } from "../state/chief-order.mjs";
import { stageOf, waitOf } from "../state/order-tables.mjs";
// @ts-ignore plain ESM
import { waiting } from "../state/tree-rows.mjs";

type Env = Record<string, string | undefined>;
export type Db = { prepare(sql: string): { all(...p: unknown[]): any[] }; exec(sql: string): void; close(): void };
export type DbRow = { id: string; type: string; state: string; owner: string | null; changed: string; body: Record<string, unknown> };
type Placed = { place: string; rank: number };
/** One write of the order of work: when, why, and each line it changed. */
export type OrderWrite = { ts: string; why: string; changes: { id: string; before: Placed | null; after: Placed }[] };
export type DbFacts = {
  /** null = a file owns the order, so what moved is not in the database. */
  orderLog?: OrderWrite[] | null;
  enabled: boolean; lastIngest: string | null;
  tickets: { key: string; state: string; malformed: boolean }[];
  prs: { repo: string; number: number; ticket: string | null; branch: string; author: string; head: string; draft: boolean }[];
  queue: { repo: string; pr: number; state: "intent" | "in_flight" | "unknown" }[];
  holds: { ticket: string; kind: string; reviewBy: string | null }[];
  openSubtasks: Map<string, number>; partial: Set<string>;
  rows: DbRow[]; orderUnread?: boolean;
  signed: { pr: number; head: string }[];
  parked: { repo: string; name: string; since?: string }[];
  gone: { repo: string; branch: string; number?: number; created?: string }[];
  /** When the present head of an open pull request was first seen, by owner/name#12. */
  headSince?: Map<string, string>;
  headSeen?: Map<string, string>;
  verdicts?: { repo: string | null; pr: number | null; branch: string | null; head: string | null; qid?: string | null; name?: string | null; role?: string | null; verdict: "GO" | "NO-GO"; cause: string | null; at: string | null }[];
  gates?: GateAnswer[];
  record?: DbRecord;
};
/** repo: null where it was read for the shown project alone. seconds: null where no time belongs to the answer. cause: why it failed, where that is written down. */
export type GateAnswer = { gate: string; repo: string | null; failed: boolean; seconds: number | null; at: number; cause?: string };
export type DbEvent = { at: string; kind: string; doc: string | null; subject: string; actor: string; body: Record<string, unknown> };
/** The events of one ticket or pull request, the newest first. */
export type DbRecord = { about: string; events: DbEvent[]; cut: boolean };

function signedOf(rows: { number: number; head: string; step: string }[]): DbFacts["signed"] {
  const last = new Map(rows.filter((r) => r.step !== "recorded").map((r) => [`${r.number}@${r.head}`, r]));
  return [...last.values()].filter((r) => r.step === "go-signed").map((r) => ({ pr: r.number, head: r.head }));
}

function visibleRows(db: Db, root?: string, onFile?: (file: string) => void): Pick<DbFacts, "rows" | "orderUnread"> {
  if (!db.prepare("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'rows'").all().length) return { rows: [] };
  const rows: DbRow[] = db.prepare(`SELECT id, type, state, owner, changed, body FROM rows WHERE type IN ('work','need','list','piece','line','heading','pull') AND (state <> 'done' OR (type = 'pull' AND (EXISTS (SELECT 1 FROM prs p WHERE p.gh_state = 'open' AND lower(p.repo) = lower(json_extract(rows.body, '$.repo')) AND p.number = CAST(json_extract(rows.body, '$.number') AS INTEGER)) OR julianday(rows.changed) >= COALESCE((SELECT max(julianday(ended)) FROM ingest_runs WHERE outcome = 'complete' AND ended IS NOT NULL), julianday('now')) - 1)) OR json_extract(body,'$.pieces') IS NOT NULL)
    OR type = 'alert' AND (state <> 'done' OR julianday(json_extract(body,'$.over')) > julianday('now','-1 day')) ORDER BY event_id`).all()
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
    const wait = waitOf(body.runs);
    const { stage, state, next } = stageOf(body.sentence, wait !== null);
    visible.push({ id, type: "work", state, owner: stage === "nobody" ? null : owner, changed,
      body: { src: "order:" + id, kind: "improve", place: i + 1, text: body.what, where: tickets, next, waits: wait ?? "", ...(stage ? { stage } : {}) } });
  }
  return { rows: visible, orderUnread: !order.length };
}

/** The writes of the database's lines. While a file owns the order they describe an order that is no longer the live one. */
function movesOf(db: Db): OrderWrite[] | null {
  if (!db.prepare("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'rows'").all().length) return [];
  if (db.prepare("SELECT 1 FROM rows WHERE type='chieforder' AND state='file'").all().length) return null;
  return rowLog(db, { type: "line" }) as OrderWrite[];
}

export const RECORD_LIMIT = 50;
/** A pull request as the database names it: owner/name#12. */
export const PR_REF = /^([\w.-]+\/[\w.-]+)#(\d+)$/;
const OF_TICKET = "e.subject = ?1 OR e.subject IN (SELECT repo || '#' || number FROM prs WHERE ticket = ?1)";
/** A merge step names a ticket and a number but no repository, so the ticket or a head of this pull request has to fit too. */
const OWN = "(SELECT ticket FROM prs WHERE repo = ?2 AND number = ?3)";
const SEEN = "json_extract(e.body, '$.head_sha') IN (SELECT json_extract(body, '$.head') FROM events WHERE subject = ?1 AND kind = 'pr.seen')";
const OF_PR = `e.subject = ?1 OR (e.kind = 'pr.go_step' AND json_extract(e.body, '$.number') = ?3 AND CASE
  WHEN EXISTS (SELECT 1 FROM prs WHERE number = ?3 AND repo <> ?2) THEN ${SEEN} AND (${OWN} IS NULL OR e.subject = ${OWN})
  ELSE e.subject = ${OWN} OR ${SEEN} END)`;

/** The shadow events compare the database with older files and say nothing about the ticket, so they stay out. */
function recordOf(all: (sql: string, ...p: unknown[]) => any[], about: string): DbRecord {
  const pr = PR_REF.exec(about), args = pr ? [about, pr[1], Number(pr[2])] : [about];
  const rows = all(`SELECT e.ts, e.kind, k.doc, e.subject, e.actor, e.body FROM events e LEFT JOIN event_kinds k ON k.kind = e.kind
    WHERE e.kind NOT LIKE 'shadow.%' AND (${pr ? OF_PR : OF_TICKET}) ORDER BY julianday(e.ts) DESC, e.id DESC LIMIT ${RECORD_LIMIT + 1}`, ...args);
  const events = rows.slice(0, RECORD_LIMIT).map((e) => ({ at: e.ts, kind: e.kind, doc: e.doc, subject: e.subject, actor: e.actor, body: JSON.parse(e.body) }));
  return { about, events, cut: rows.length > RECORD_LIMIT };
}

function openVerdicts(db: Db): NonNullable<DbFacts["verdicts"]> {
  if (!db.prepare("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'verdicts'").all().length) return [];
  return db.prepare(`SELECT path, repo, pr, branch, head, qid, name, verdict, cause, written_at FROM verdicts
    WHERE verdict IS NOT NULL AND qid NOT LIKE 'go-pr-%' AND qid NOT GLOB 'dsk[0-9]*'
      AND coalesce(model, '') NOT IN ('auto-go', 'chief-delta-noop')
      AND name NOT LIKE 'bind-%' AND name NOT LIKE 'delta-noop-%'
      AND (pr IS NOT NULL OR (head IS NOT NULL AND head <> '') OR (branch IS NOT NULL AND branch <> ''))
      AND NOT (pr IS NOT NULL AND pr IN (SELECT number FROM prs WHERE gh_state = 'merged') AND pr NOT IN (SELECT number FROM prs WHERE gh_state = 'open')
        AND (repo IS NULL OR pr || ' ' || lower(repo) IN (SELECT number || ' ' || lower(repo) FROM prs WHERE gh_state = 'merged'
          UNION SELECT number || ' ' || lower(substr(repo, instr(repo, '/') + 1)) FROM prs WHERE gh_state = 'merged')))
      AND NOT (pr IS NULL AND (head IS NULL OR head = '') AND branch IS NOT NULL
        AND EXISTS (SELECT 1 FROM tickets t WHERE t.key = verdicts.branch AND t.state = 'wrapped')
        AND NOT EXISTS (SELECT 1 FROM prs p WHERE p.branch = verdicts.branch AND p.gh_state = 'open'))
    ORDER BY written_at DESC, path DESC`).all()
    .map((v) => ({
      repo: v.repo ?? null, pr: v.pr ?? null, branch: v.branch ?? null, head: v.head ?? null,
      qid: v.qid ?? null, name: v.name ?? null,
      role: String(v.path ?? "").startsWith("t3:") ? "judge" : null,
      verdict: v.verdict, cause: v.cause ?? null, at: v.written_at ?? null,
    }));
}

function gateAnswers(db: Db): GateAnswer[] {
  if (!db.prepare("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'rows'").all().length) return [];
  return db.prepare(`SELECT json_extract(body,'$.gate') AS gate, json_extract(body,'$.repo') AS repo, json_extract(body,'$.seconds') AS seconds, json_extract(body,'$.cause') AS cause, changed, state FROM rows
    WHERE type = 'gate' AND state IN ('yes','no') AND julianday(changed) > julianday('now','-7 days')`).all()
    .map((r) => ({ gate: r.gate, repo: r.repo, failed: r.state === "no", seconds: r.seconds, at: Date.parse(r.changed), ...(r.cause ? { cause: r.cause } : {}) }));
}

const seenAt = (seen: string, obsLo: unknown) =>
  typeof obsLo === "number" && Number.isFinite(obsLo) && !(Date.parse(seen) >= obsLo) ? new Date(obsLo).toISOString() : seen;

/** `about` asks for the record of one ticket or pull request in the same pass. */
export function factsOf(db: Db, root?: string, onFile?: (file: string) => void, about?: string): DbFacts {
  const all = (sql: string, ...p: unknown[]) => db.prepare(sql).all(...p);
  db.exec("BEGIN");
  try {
  const seenRows = all(`SELECT e.subject, min(e.ts) AS since, max(e.ts) AS seen, max(s.lo) AS obs_lo FROM events e JOIN prs p ON e.subject = p.repo || '#' || p.number
        LEFT JOIN scope_obs s ON lower(s.scope) = 'prs:' || lower(p.repo)
        WHERE p.gh_state = 'open' AND e.kind = 'pr.seen' AND json_extract(e.body, '$.head') = p.head GROUP BY e.subject`);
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
      orderLog: movesOf(db),
      partial: new Set(all("SELECT DISTINCT ticket FROM v_partial_merges").map((p) => p.ticket)),
      signed: signedOf(all("SELECT json_extract(body,'$.number') AS number, json_extract(body,'$.head_sha') AS head, json_extract(body,'$.step') AS step FROM events WHERE kind = 'pr.go_step' ORDER BY id")),
      parked: all("SELECT d.repo, h.name, e.ts AS since FROM queue_holds h JOIN queue_docs d ON d.doc = h.doc LEFT JOIN events e ON e.id = h.event_id WHERE d.state = 'active' ORDER BY d.repo, h.name")
        .map((h) => ({ repo: h.repo, name: h.name, ...(h.since ? { since: h.since } : {}) })),
      gone: all("SELECT repo, branch, number, created_at FROM prs WHERE gh_state <> 'open' ORDER BY repo, number").map((p) => ({ repo: p.repo, branch: p.branch, number: p.number, created: p.created_at })),
      headSince: new Map(seenRows.map((e) => [e.subject, e.since])),
      headSeen: new Map(seenRows.map((e) => [e.subject, seenAt(e.seen, e.obs_lo)])),
      verdicts: openVerdicts(db),
      gates: gateAnswers(db),
      ...(about ? { record: recordOf(all, about) } : {}),
    };
  } finally {
    db.exec("ROLLBACK");
  }
}

export type PullMove = { id: string; repo: string; ts: string; state: string | null; head: string | null; checks: string | null; conflict: string | null; merged: string | null };
/** Every change of the pull request rows since then, in order. */
export function readPullMoves(env: Env, since: string): PullMove[] {
  const db = openReader(resolveRoot({ env }).dbPath) as Db;
  try {
    if (!db.prepare("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'rows'").all().length) return [];
    return db.prepare(`SELECT e.subject AS id, json_extract(r.body, '$.repo') AS repo, e.ts AS ts, json_extract(e.body, '$.state') AS state, json_extract(e.body, '$.data.head') AS head,
        json_extract(e.body, '$.data.checks') AS checks, json_extract(e.body, '$.data.conflict') AS conflict, json_extract(e.body, '$.data.merged_at') AS merged
      FROM rows r JOIN events e ON e.subject = r.id WHERE r.type = 'pull' AND r.changed > ? AND e.ts > ? AND e.kind IN ('row.open', 'row.set', 'row.close') ORDER BY e.id`).all(since, since) as PullMove[];
  } finally { db.close(); }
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

export function readDbFacts(env: Env, onFile?: (file: string) => void, about?: string): DbFacts {
  const { root, dbPath } = resolveRoot({ env });
  const db = openReader(dbPath) as Db;
  try { return factsOf(db, root, onFile, about); } finally { db.close(); }
}

/** who = who does the next step, holder = the thread that has the branch. */
export type BranchRow = { wait: string; who: string; holder: string; since: string; name: string; ticket: string; head: string; host: string; pr: string };

/** null = no branch rows to show: no database, it is switched off, or the first pass has not run here. "unread" = there is a database and reading it failed. */
export function readBranches(env: Record<string, string | undefined>): BranchRow[] | "unread" | null {
  try {
    const root = resolveRoot({ env }), db = openReader(root.dbPath);
    try {
      if (!(db.prepare("SELECT 1 FROM meta WHERE key = 'enabled' AND value = '1'").all().length
        && db.prepare("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'rows'").all().length
        && db.prepare("SELECT 1 FROM rows WHERE type = 'branch' LIMIT 1").all().length)) return null;
    } finally { db.close(); }
    return waiting(root) as BranchRow[];
  } catch (e) {
    return (e as { code?: string }).code === "bad-call" && /no database/.test(String((e as Error).message)) ? null : "unread";
  }
}

export type PullState = { at: string; head: string; checks: string; conflict: string; queued: string; step: string; merged_at: string };
export type GateLine = { at: string; gate: string; head: string; state: string };
/** What was written down about one pull request, oldest first. null = nobody knows it here, or the database could not be read. */
export function pullPast(env: Env, about: string): { created: string; states: PullState[]; gates: GateLine[] } | null {
  const m = PR_REF.exec(about);
  if (!m) return null;
  const repo = m[1].toLowerCase(), number = Number(m[2]);
  let db: Db | null = null;
  try {
    db = openReader(resolveRoot({ env }).dbPath) as Db;
    const pr = db.prepare("SELECT branch, created_at FROM prs WHERE lower(repo) = ? AND number = ?").all(repo, number)[0];
    if (!pr) return null;
    const states = db.prepare(`SELECT ts, body FROM events WHERE kind IN ('row.open','row.set') AND subject IN
        (SELECT id FROM rows WHERE type = 'pull' AND lower(json_extract(body,'$.repo')) = ? AND CAST(json_extract(body,'$.number') AS INTEGER) = ?) ORDER BY id`).all(repo, number)
      .map((e) => ({ at: e.ts, ...JSON.parse(e.body).data }));
    const gates = db.prepare(`SELECT state, changed AS at, json_extract(body,'$.gate') AS gate, json_extract(body,'$.head') AS head FROM rows
        WHERE type = 'gate' AND json_extract(body,'$.branch') = ? AND lower(json_extract(body,'$.repo')) = ? ORDER BY changed`).all(pr.branch, repo) as GateLine[];
    return { created: pr.created_at, states, gates };
  } catch {
    return null;
  } finally {
    db?.close();
  }
}
